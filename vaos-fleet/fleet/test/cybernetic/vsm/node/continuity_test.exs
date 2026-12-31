defmodule Cybernetic.VSM.Node.ContinuityTest.Workload do
  @moduledoc "A contract-only workload for continuity tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Node.ContinuityTest do
  @moduledoc """
  Pedram-route redesign, step 5 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §8 + §10 step 5): Stage 2
  continuity — a node's governing state survives a restart
  that is not its termination.

  The §10 step-5 proving bar, mapped:

  - **(a) mid-window restart, scored close** — "a
    mid-window restart resumes envelope, parameters,
    calibration, and the open window; the window closes
    with a score": the node self-amends its envelope,
    applies a parameter improvement (window opens), is
    killed mid-window (a crash — no Lifecycle
    termination), respawns, and every piece of governing
    state is verified back in force before the window is
    driven to its scored close.
  - **(b) restore failure is recorded** — "a restore
    failure is recorded and the unit starts at grant": a
    recorded envelope widened past the constitutional
    ceiling (the kill criterion's shape) is refused, the
    refusal is in the record, and the unit runs at its
    founding envelope. A first start records the same
    failure with reason `:not_found` — never a silent
    revert.
  - **(c) cross-restart calibration** — proven inside (a)
    in its restoration half (the resumed forecaster's
    history is non-empty and scores the resumed window);
    the multi-day half is a daemon-window measurement the
    record does not yet hold, stated in the step's
    evidence summary rather than claimed here.

  Plus the step's supporting seams: a placed hold resumes
  across a crash and closes at a deliberate retirement;
  a Lifecycle termination closes open windows finally
  (step 3's `:incarnation_ended`, now written by the
  survivor); the intervention ladder rebuilds its
  episodes and witnessed set from the record; sub-node
  parentage survives a Lifecycle restart; the belief
  snapshot round-trips through the Continuity carry; and
  legacy children gain none of this (the kill test).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Continuity
  alias Cybernetic.VSM.Node.Improvement
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS4
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  alias Cybernetic.VSM.Node.ContinuityTest.Workload

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered
    # by the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "continuity_test_#{suffix}")
    File.mkdir_p!(dir)

    # The ladder and the log share one controllable clock,
    # opened at 03:00 UTC — inside the spend signal's
    # first-quarter window (the ladder test plants a burn).
    clock_agent = start_supervised!({Agent, fn -> seconds_to_today_at(3) end})

    clock = fn ->
      DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
    end

    start_supervised!({Log, dir: dir, name: Log, clock: clock})
    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({BeliefSet, node_id: "continuity-test"})
    start_supervised!({Intervention, clock: clock})

    {:ok, clock_agent: clock_agent}
  end

  # -- Helpers -------------------------------------------------

  defp seconds_to_today_at(hour) do
    now = DateTime.utc_now()
    target = DateTime.new!(DateTime.to_date(now), Time.new!(hour, 0, 0))
    DateTime.diff(target, now)
  end

  defp scripted_feed(demands) do
    snapshots =
      demands
      |> Enum.with_index(1)
      |> Enum.map(fn {d, n} ->
        %{
          demand: d,
          quota_headroom: 0.9,
          items: [CycleGate.hint(%{id: "issue-#{n}", kind: :issue, number: n, labels: []})]
        }
      end)

    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end
  end

  defp spawn_direct_node(node_id, opts \\ []) do
    config = %Config{
      node_id: node_id,
      parent_id: Keyword.get(opts, :parent_id, "root"),
      workload: Workload,
      purpose: "continuity test node #{node_id}",
      s3_budgets: Keyword.get(opts, :s3_budgets, %{}),
      worker_kinds: Keyword.get(opts, :worker_kinds),
      cohesion_ceiling: Keyword.get(opts, :cohesion_ceiling),
      cohesion_kinds: Keyword.get(opts, :cohesion_kinds),
      target: %{feed: Keyword.get(opts, :feed)}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    config
  end

  defp organ(node_id), do: Supervisor.whereis(node_id, :improvement)
  defp s3(node_id), do: Supervisor.whereis(node_id, :s3)
  defp s4(node_id), do: Supervisor.whereis(node_id, :s4)
  defp s5(node_id), do: Supervisor.whereis(node_id, :s5)

  defp forecast(node_id) do
    assert {:ok, _forecast} = ChildS4.forecast(s4(node_id))
    :ok
  end

  defp envelope_of(node_id) do
    node_id |> s5() |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  defp node_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and
        (e["payload"]["child_id"] == node_id or e["payload"]["node_id"] == node_id)
    end)
  end

  defp wait_until(fun, attempts \\ 60)
  defp wait_until(_fun, 0), do: :timeout

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(100)
      wait_until(fun, attempts - 1)
    end
  end

  # Kill the node's whole tree the way a crash or a host
  # death does: no Lifecycle termination, no records from
  # the unit itself — Lifecycle's DOWN handling is the
  # only witness.
  defp crash_node(node_id) do
    root = NodeSupervisor.whereis(node_id, :root)
    assert is_pid(root)
    Process.exit(root, :kill)
    assert :ok = wait_until(fn -> NodeSupervisor.whereis(node_id, :root) == nil end)
    assert :ok = wait_until(fn -> s4(node_id) == nil end)
    # Lifecycle's DOWN handling is the respawn gate: the row
    # must be gone before the same id can be admitted again.
    assert :ok = wait_until(fn -> Lifecycle.child_state(node_id) == :unknown end)
  end

  defp plant_burn(node_id, count) do
    for i <- 1..count do
      Log.record(:s1_task_accepted, %{
        node_id: node_id,
        item_id: "planted-#{i}",
        kind: :coder,
        mandate: %{node_id: node_id, kind: :coder}
      })
    end

    assert :ok =
             wait_until(fn ->
               Log.entries_between()
               |> Enum.count(fn e ->
                 e["type"] == "s1_task_accepted" and e["payload"]["node_id"] == node_id
               end)
               |> Kernel.>=(count)
             end)
  end

  defp interventions_for(child_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == "algedonic_intervention" and e["payload"]["child_id"] == child_id
    end)
    |> Enum.map(& &1["payload"])
  end

  defp evaluate! do
    {:ok, report} = Intervention.evaluate()
    report
  end

  # Restart the ladder process under its test supervisor:
  # the supervisor brings it back with the same spec, and
  # its init rebuilds state from the record.
  defp restart_ladder! do
    pid = Process.whereis(Intervention)
    assert is_pid(pid)
    GenServer.stop(pid)

    assert :ok =
             wait_until(fn ->
               case Process.whereis(Intervention) do
                 nil -> false
                 new_pid -> new_pid != pid
               end
             end)
  end

  # -- Bar (a): the mid-window restart ---------------------------

  describe "bar (a): mid-window restart" do
    test "envelope, parameters, calibration, and the open window resume; the window closes scored" do
      node_id = "cont/midwindow"
      feed = scripted_feed(List.duplicate(3, 14))

      # Driven through the production cycle seam (the SDLC
      # workload): each cycle forecasts, settles, persists
      # the forecaster's state, and invokes the improvement
      # organ — the path whose state the restart must carry.
      config = %Config{
        node_id: node_id,
        parent_id: "root",
        workload: SDLC,
        purpose: "continuity test node #{node_id}",
        s3_budgets: %{workers: 10},
        target: %{repo: "test/sandbox", feed: feed}
      }

      config = CycleGate.enabled(config, initialize: false)
      assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
      workload = NodeSupervisor.whereis(node_id, :workload)

      # Calibration: three calm cycles (constant demand,
      # forecast skill 1.0) — the baseline the application
      # below is measured against.
      for _ <- 1..3 do
        assert {:ok, _report} = SDLC.run_cycle(workload)
      end

      # The envelope moves, on the unit's own authority
      # (inside its cohesion frame): workers 10 -> 6. The
      # adoption is also the continuity write.
      assert {:ok, _envelope} = Supervisor.self_scale_child(node_id, %{workers: 6})
      assert envelope_of(node_id).workers == 6
      assert {:ok, %{workers: 6}} = Beliefs.read_ns(node_id, "s5:envelope")

      # A parameter improvement opens its scoring window.
      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 4)
      assert {:ok, improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)
      assert Improvement.read_params(config).history_window == 4

      assert {:ok, %{windows: [persisted]}} = Beliefs.read_ns(node_id, "improvement:windows")
      assert persisted.id == improvement_id

      # The restart: the tree dies mid-window. No
      # termination executes, so nothing closes the window.
      crash_node(node_id)
      assert node_entries(:improvement_unscored, node_id) == []

      # Respawn under the same id, same founding config.
      assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
      workload = NodeSupervisor.whereis(node_id, :workload)

      # The envelope restored — exactly the recorded one,
      # not the founding one — and the valve agrees.
      assert envelope_of(node_id).workers == 6
      assert ChildS3.metrics(s3(node_id)).bounds.workers == 6

      assert [restored] = node_entries(:envelope_restored, node_id)
      assert restored["payload"]["envelope"]["workers"] == 6
      assert restored["payload"]["founding_envelope"]["workers"] == 10

      # Parameters and the open window resumed.
      metrics = Improvement.metrics(organ(node_id))
      assert metrics.params.history_window == 4
      assert [%{id: ^improvement_id}] = metrics.windows
      assert node_entries(:improvement_restored, node_id) != []

      # Calibration resumed: hydration is lazy (the
      # forecaster recovers its state at its first scan),
      # so after one post-respawn cycle the history is the
      # predecessor's three demands plus the new one — not
      # a cold start's single entry.
      assert {:ok, _report} = SDLC.run_cycle(workload)
      assert ChildS4.metrics(s4(node_id)).history == [3, 3, 3, 3]

      # Drive the window to its close: cycles 5..6 remain
      # (the window opened at cycle 3, three cycles long).
      for _ <- 5..6 do
        assert {:ok, _report} = SDLC.run_cycle(workload)
      end

      # The headline: the window closed WITH A SCORE.
      scored =
        node_entries(:improvement_scored, node_id)
        |> Enum.filter(&(&1["payload"]["improvement_id"] == improvement_id))

      assert [scored_entry] = scored
      assert scored_entry["payload"]["window_score"] >= scored_entry["payload"]["baseline_score"]

      unscored_for_window =
        node_entries(:improvement_unscored, node_id)
        |> Enum.filter(&(&1["payload"]["improvement_id"] == improvement_id))

      assert unscored_for_window == []

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- Bar (b): restore failure ----------------------------------

  describe "bar (b): restore failure is recorded; the unit starts at grant" do
    test "a recorded envelope past the constitutional ceiling is refused, never silently widened into" do
      node_id = "cont/corrupt"
      feed = scripted_feed(List.duplicate(3, 6))
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      assert {:ok, _envelope} = Supervisor.self_scale_child(node_id, %{workers: 6})
      assert {:ok, %{workers: 6}} = Beliefs.read_ns(node_id, "s5:envelope")

      # Corrupt the record: an envelope no adoption could
      # have produced (workers past the constitutional
      # ceiling of 100).
      :ok =
        Beliefs.put_ns(node_id, "s5:envelope", %{workers: 500, rate_limit: 100, memory_mb: 256})

      crash_node(node_id)
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      # The unit runs at its founding envelope, and the
      # refusal is in the record.
      assert envelope_of(node_id).workers == 10

      failures =
        node_entries(:envelope_restore_failed, node_id)
        |> Enum.filter(&(&1["payload"]["reason"] == "invalid_recorded_envelope"))

      assert failures != []
      assert node_entries(:envelope_restored, node_id) == []

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a first start records :not_found and runs at its founding envelope" do
      node_id = "cont/first"
      feed = scripted_feed(List.duplicate(3, 4))
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      assert envelope_of(node_id).workers == 10

      assert [failure] = node_entries(:envelope_restore_failed, node_id)
      assert failure["payload"]["reason"] == "not_found"
      assert node_entries(:envelope_restored, node_id) == []

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- Holds ------------------------------------------------------

  describe "holds across restarts" do
    test "a placed hold resumes across a crash; a deliberate retirement closes it" do
      node_id = "cont/hold"
      feed = scripted_feed(List.duplicate(3, 6))
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      assert :ok = Lifecycle.set_hold(node_id, true)
      assert ChildS3.metrics(s3(node_id)).held == true

      crash_node(node_id)
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      # The hold stands in the new incarnation, and the
      # valve answers as a held valve answers.
      assert ChildS3.metrics(s3(node_id)).held == true
      assert {:error, :suspended} = ChildS3.admit(s3(node_id), fn -> :ok end)

      # A deliberate retirement is the unit's death: the
      # flag dies with it, and the next incarnation starts
      # unheld.
      assert :ok = NodeSupervisor.retire_node(node_id)
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})
      assert ChildS3.metrics(s3(node_id)).held == false

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- Termination finality ---------------------------------------

  describe "termination closes windows finally" do
    test "retirement closes the open window unscored; a respawn resumes parameters but no window" do
      node_id = "cont/retire-close"
      feed = scripted_feed(List.duplicate(3, 8))
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      for _ <- 1..3, do: forecast(node_id)

      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 4)
      assert {:ok, improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)

      assert :ok = NodeSupervisor.retire_node(node_id)

      # Step 3's final close, now written by the survivor:
      # the window is unscored with :incarnation_ended.
      assert :ok =
               wait_until(fn ->
                 node_entries(:improvement_unscored, node_id)
                 |> Enum.any?(fn e ->
                   e["payload"]["improvement_id"] == improvement_id and
                     e["payload"]["reason"] == "incarnation_ended"
                 end)
               end)

      # The persisted bookkeeping was closed with it.
      assert {:ok, %{windows: []}} = Beliefs.read_ns(node_id, "improvement:windows")

      # A respawn resumes the parameters (step 3) and no
      # window.
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})
      metrics = Improvement.metrics(organ(node_id))
      assert metrics.params.history_window == 4
      assert metrics.windows == []
      _ = config

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- The ladder rebuild ------------------------------------------

  describe "the intervention ladder across its own restart" do
    test "an open episode resumes at its rung; a witnessed self-stop is not witnessed twice" do
      id = "cont/runaway"

      assert {:ok, _pid, ^id} =
               Supervisor.spawn_child(%{purpose: "continuity ladder", id: id}, %{workers: 10})

      plant_burn(id, 6)

      # L0 witness, then L1 attenuate (envelope 10 -> 5).
      evaluate!()
      evaluate!()
      assert Supervisor.get_child_metrics(id).envelope.workers == 5

      assert interventions_for(id) |> Enum.map(& &1["rung"]) == ["witness", "attenuate"]

      # The ladder restarts. Its episode must resume at
      # attenuate: with the signal persisting, the next
      # evaluation escalates to suspend — it does not open
      # a second witness.
      restart_ladder!()
      evaluate!()

      assert interventions_for(id) |> Enum.map(& &1["rung"]) ==
               ["witness", "attenuate", "suspend"]

      assert ChildS3.metrics(s3(id)).held == true

      # Self-stop witnessing survives the same restart: a
      # death witnessed before it is not witnessed again.
      Log.record(:child_terminated_confirmed, %{child_id: "cont/ghost", cause: :self_stop})
      evaluate!()

      ghost_witnesses =
        interventions_for("cont/ghost")
        |> Enum.filter(&(&1["signal"] == "self_stop"))

      assert length(ghost_witnesses) == 1

      restart_ladder!()
      evaluate!()

      ghost_witnesses =
        interventions_for("cont/ghost")
        |> Enum.filter(&(&1["signal"] == "self_stop"))

      assert length(ghost_witnesses) == 1

      # Cleanup: the runaway may already be retired by the
      # ladder's own L3 (its termination then conflicts,
      # which is the ladder's verdict standing, not a
      # failure of this test).
      if Lifecycle.child_state(id) == :live do
        assert :ok = Supervisor.kill_child(id)
      end
    end
  end

  # -- Parentage ----------------------------------------------------

  describe "sub-node parentage" do
    test "parentage and commitments survive a Lifecycle restart" do
      parent = spawn_direct_node("cont/parent", s3_budgets: %{workers: 10})

      sub = %Config{
        node_id: "cont/parent/child-a",
        parent_id: "cont/parent",
        workload: Workload,
        purpose: "continuity sub-node",
        s3_budgets: %{workers: 4, rate_limit: 20, memory_mb: 64},
        worker_kinds: [:triage],
        target: %{}
      }

      assert {:ok, _pid, sub_id} = Spawner.spawn_subnode(parent, sub)
      assert sub_id == "cont/parent/child-a"

      children_before = Lifecycle.children_of("cont/parent")
      commitments_before = Lifecycle.subnode_commitments("cont/parent")
      assert children_before == ["cont/parent/child-a"]
      assert commitments_before.workers == 4

      lifecycle_pid = Process.whereis(Lifecycle)
      assert is_pid(lifecycle_pid)
      Process.exit(lifecycle_pid, :kill)

      assert :ok =
               wait_until(fn ->
                 case Process.whereis(Lifecycle) do
                   nil -> false
                   pid -> pid != lifecycle_pid
                 end
               end)

      assert Lifecycle.children_of("cont/parent") == children_before
      assert Lifecycle.subnode_commitments("cont/parent") == commitments_before
      assert Lifecycle.child_state(sub_id) == :live

      assert :ok = Spawner.retire_subnode(parent, sub_id)
      assert :ok = NodeSupervisor.retire_node("cont/parent")
    end
  end

  # -- The belief snapshot carry -------------------------------------

  defp snapshot_dir(name) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "continuity_#{name}_#{suffix}")
    File.mkdir_p!(dir)
    dir
  end

  defp start_store(server, node_id) do
    start_supervised!(
      Elixir.Supervisor.child_spec({BeliefSet, node_id: node_id, name: server}, id: server)
    )

    server
  end

  defp audit_count(type) do
    Log.entries_between() |> Enum.count(&(&1["type"] == type))
  end

  # The anchor record the writer (or daemon-down adoption,
  # proven in the operator-checks CLI test) appends, as a
  # fixture: shape validation behind the anchor gate stays
  # reachable in tests the writer itself can never produce.
  defp anchor_fixture!(binary, format \\ 2, origin \\ "adopted") do
    {:ok, _seq} =
      Log.record_sync(:belief_state_snapshot, %{
        sha256: :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower),
        format: format,
        entries: 0,
        bytes: byte_size(binary),
        origin: origin
      })

    :ok
  end

  describe "the belief snapshot carry" do
    test "a stale snapshot never resurrects a newer tombstone; a corrupt snapshot fails recorded" do
      dir = snapshot_dir("snapshot")

      # Cold: no file, no record.
      assert :cold = Continuity.restore_snapshot(dir)
      assert audit_count("belief_state_restored") == 0

      :ok = Beliefs.put_ns("cont/snap", "answer", %{workers: 6, note: "carried"})
      assert :ok = Continuity.write_snapshot(dir)
      assert File.exists?(Continuity.snapshot_path(dir))

      # Format 2: the removal after the snapshot carries the
      # greater stamp, so the stale file changes nothing and
      # records nothing — the format-1 resurrection bound is
      # gone.
      :ok = BeliefSet.remove("cont/snap:answer")
      settled = BeliefSet.stats()
      assert :ok = Continuity.restore_snapshot(dir)
      assert {:error, :not_found} = Beliefs.read_ns("cont/snap", "answer")
      assert BeliefSet.stats() == settled
      assert audit_count("belief_state_restored") == 0

      # A corrupt snapshot is a recorded failure, never a
      # fabricated state — and now an anchor mismatch: bytes
      # no anchor carries are refused undecoded.
      File.write!(Continuity.snapshot_path(dir), "not a snapshot")
      assert {:error, :snapshot_anchor_mismatch} = Continuity.restore_snapshot(dir)
      assert audit_count("belief_state_restore_failed") == 1
    end

    test "a current store restores as a repeated no-op; newer database writes win" do
      dir = snapshot_dir("idempotent")
      server = start_store(:continuity_idempotent_store, "idempotent")

      :ok = BeliefSet.add("idem/a", %{"n" => 42}, server: server, confidence: 0.9)
      :ok = BeliefSet.add("idem/b", "second", server: server, confidence: 0.75)
      :ok = BeliefSet.add("idem/gone", "gone", server: server)
      :ok = BeliefSet.remove("idem/gone", server: server)
      assert :ok = Continuity.write_snapshot(dir, server: server)

      # State beyond the file never blocks the no-op and is
      # never deleted: the file is a carry, not a deletion
      # list.
      :ok = BeliefSet.add("idem/extra", 7, server: server)
      before = BeliefSet.stats(server: server)
      assert before.tombstones == 1

      for _ <- 1..3 do
        assert :ok = Continuity.restore_snapshot(dir, server: server)
      end

      assert BeliefSet.stats(server: server) == before
      assert audit_count("belief_state_restored") == 0
      assert {:error, :not_found} = BeliefSet.get("idem/gone", server: server)

      # A newer database value and a newer tombstone both
      # outrank the stale file: still a no-op, no record.
      :ok = BeliefSet.add("idem/a", %{"n" => 43}, server: server, confidence: 0.9)
      :ok = BeliefSet.remove("idem/b", server: server)
      changed = BeliefSet.stats(server: server)
      assert :ok = Continuity.restore_snapshot(dir, server: server)
      assert {:ok, %{value: %{"n" => 43}}} = BeliefSet.get("idem/a", server: server)
      assert {:error, :not_found} = BeliefSet.get("idem/b", server: server)
      assert BeliefSet.stats(server: server) == changed
      assert audit_count("belief_state_restored") == 0
    end

    test "an empty store adopts the file exactly — tombstones, stamps, index, counters" do
      dir = snapshot_dir("file_only")
      source = start_store(:continuity_file_only_source, "file-only")
      fresh = start_store(:continuity_file_only_fresh, "file-only")
      other = start_store(:continuity_file_only_other, "another-node")

      :ok = BeliefSet.add("only/a", %{"list" => [1, 2, 3]}, server: source, confidence: 0.9)
      :ok = BeliefSet.add("only/b", "second", server: source, confidence: 1.0)
      :ok = BeliefSet.add("only/gone", "gone", server: source)
      :ok = BeliefSet.remove("only/gone", server: source)
      :ok = BeliefSet.add("only/a", %{"list" => [4]}, server: source, confidence: 0.5)
      assert :ok = Continuity.write_snapshot(dir, server: source)

      # The wiped-database shape under the snapshot's own
      # node id: verbatim, the whole persisted state.
      assert :ok = Continuity.restore_snapshot(dir, server: fresh)
      assert BeliefSet.export_state(server: fresh) === BeliefSet.export_state(server: source)
      assert BeliefSet.stats(server: fresh).tombstones == 1
      assert {:error, :not_found} = BeliefSet.get("only/gone", server: fresh)
      assert audit_count("belief_state_restored") == 1

      settled = BeliefSet.stats(server: fresh)
      assert :ok = Continuity.restore_snapshot(dir, server: fresh)
      assert BeliefSet.stats(server: fresh) == settled
      assert audit_count("belief_state_restored") == 1

      # The next local write continues the counters; no stamp
      # is reused.
      :ok = BeliefSet.add("only/c", 1, server: fresh)
      assert BeliefSet.stats(server: fresh).write_version == settled.write_version + 1
      assert BeliefSet.stats(server: fresh).index_seq == settled.index_seq + 1

      # An empty store under a different node id merges
      # instead: entries and stamps exact, its own write
      # version untouched, a rebuilt local index.
      assert :ok = Continuity.restore_snapshot(dir, server: other)
      exported = BeliefSet.export_state(server: other)
      assert exported.beliefs === BeliefSet.export_state(server: source).beliefs
      assert exported.write_version == 0
      assert exported.index_seq == 3
      assert exported.version_clock == %{"file-only" => 5}
    end

    test "a newer file merges by stamp into an older store; a stamp conflict refuses whole" do
      dir = snapshot_dir("merge")
      source = start_store(:continuity_merge_source, "f2")
      store = start_store(:continuity_merge_store, "f2")

      # File: x tombstoned at 4, y rewritten at 5, z at 3.
      :ok = BeliefSet.add("f2/x", 1, server: source)
      :ok = BeliefSet.add("f2/y", 1, server: source)
      :ok = BeliefSet.add("f2/z", "file", server: source)
      :ok = BeliefSet.remove("f2/x", server: source)
      :ok = BeliefSet.add("f2/y", 2, server: source, confidence: 0.8)
      assert :ok = Continuity.write_snapshot(dir, server: source)

      # Store: x and y old, an extra the file never carried,
      # z newer than the file at 4.
      :ok = BeliefSet.add("f2/x", "old", server: store)
      :ok = BeliefSet.add("f2/y", "old", server: store)
      :ok = BeliefSet.add("f2/extra", 7, server: store)
      :ok = BeliefSet.add("f2/z", "store", server: store)

      assert :ok = Continuity.restore_snapshot(dir, server: store)

      # The file's newer tombstone kills the active copy, its
      # newer y wins, the store's newer z and its extra stand.
      assert {:error, :not_found} = BeliefSet.get("f2/x", server: store)
      assert {:ok, %{value: 2, confidence: 0.8}} = BeliefSet.get("f2/y", server: store)
      assert {:ok, %{value: "store"}} = BeliefSet.get("f2/z", server: store)
      assert {:ok, %{value: 7}} = BeliefSet.get("f2/extra", server: store)
      stats = BeliefSet.stats(server: store)
      assert stats.tombstones == 1
      # Write version raised to the file's; the two learned
      # entries appended to the local delta index.
      assert stats.write_version == 5
      assert stats.index_seq == 6
      assert audit_count("belief_state_restored") == 1

      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.stats(server: store) == stats
      assert audit_count("belief_state_restored") == 1

      # The same write claimed two ways — a legitimately
      # written (and so anchored) snapshot whose z carries
      # the store's z stamp with a different value, beside a
      # belief that would otherwise be learned — refuses the
      # whole restore, recorded, with no partial apply.
      conflict = start_store(:continuity_merge_conflict, "f2")
      :ok = BeliefSet.add("f2/c1", 1, server: conflict)
      :ok = BeliefSet.add("f2/c2", 1, server: conflict)
      :ok = BeliefSet.add("f2/c3", 1, server: conflict)
      :ok = BeliefSet.add("f2/z", "conflicting", server: conflict)
      :ok = BeliefSet.add("f2/new", 1, server: conflict)
      assert :ok = Continuity.write_snapshot(dir, server: conflict)

      assert {:error, :stamp_conflict} = Continuity.restore_snapshot(dir, server: store)
      assert {:error, :not_found} = BeliefSet.get("f2/new", server: store)
      assert {:ok, %{value: "store"}} = BeliefSet.get("f2/z", server: store)
      assert BeliefSet.stats(server: store) == stats
      assert audit_count("belief_state_restore_failed") == 1
    end

    test "a format-1 file still restores active-only, with its old semantics" do
      dir = snapshot_dir("format1")
      store = start_store(:continuity_format1_store, "format1")

      entries = [
        %{id: "old/a", value: %{"n" => 42}, confidence: 0.9},
        %{id: "old/b", value: "second", confidence: 0.75}
      ]

      binary =
        :erlang.term_to_binary(%{format: 1, written_at: DateTime.utc_now(), entries: entries})

      File.write!(Continuity.snapshot_path(dir), binary)

      # Pre-anchoring: boot refuses rather than blessing it;
      # the operator's adoption (fixture record here, the
      # daemon-down command in the CLI test) is the way in.
      assert {:error, :snapshot_unanchored} = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.get_all(server: store) == %{}
      :ok = anchor_fixture!(binary, 1)

      assert :ok = Continuity.restore_snapshot(dir, server: store)

      assert {:ok, %{value: %{"n" => 42}, confidence: 0.9}} =
               BeliefSet.get("old/a", server: store)

      assert BeliefSet.stats(server: store).tombstones == 0
      assert audit_count("belief_state_restored") == 1

      # Exact coverage is still a no-op.
      settled = BeliefSet.stats(server: store)
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.stats(server: store) == settled
      assert audit_count("belief_state_restored") == 1

      # And the accepted format-1 bound stands: no stamps in
      # the file, so a difference re-asserts in full under
      # fresh stamps, resurrecting a tombstone.
      :ok = BeliefSet.remove("old/a", server: store)
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert {:ok, %{value: %{"n" => 42}}} = BeliefSet.get("old/a", server: store)
      assert audit_count("belief_state_restored") == 2
    end

    test "truncated, trailing, unknown, and malformed files are refused whole and recorded" do
      dir = snapshot_dir("refusals")
      source = start_store(:continuity_refusals_source, "refusals")
      store = start_store(:continuity_refusals_store, "refusals")

      :ok = BeliefSet.add("r/a", 1, server: source)
      :ok = BeliefSet.add("r/gone", 1, server: source)
      :ok = BeliefSet.remove("r/gone", server: source)
      assert :ok = Continuity.write_snapshot(dir, server: source)
      valid = File.read!(Continuity.snapshot_path(dir))
      payload = :erlang.binary_to_term(valid)
      settled = BeliefSet.stats(server: store)

      refusals = [
        {binary_part(valid, 0, div(byte_size(valid), 2)), :corrupt_snapshot},
        {valid <> "trailing", :corrupt_snapshot},
        {:erlang.term_to_binary(%{payload | format: 3}), {:unsupported_format, 3}},
        {:erlang.term_to_binary(Map.put(payload, :surprise, true)), :malformed_snapshot},
        {:erlang.term_to_binary(%{payload | index: %{1 => "r/missing"}}), :malformed_snapshot},
        {:erlang.term_to_binary(%{payload | index_seq: 1}), :malformed_snapshot},
        {:erlang.term_to_binary(put_in(payload, [:beliefs, "r/gone", :removed_at], nil)),
         :malformed_snapshot},
        {:erlang.term_to_binary(put_in(payload, [:beliefs, "r/a", :confidence], 2.0)),
         :malformed_snapshot},
        {:erlang.term_to_binary(%{format: 1, entries: [%{id: "x"}]}), :bad_entry}
      ]

      # Anchored as fixtures, so the shape gate behind the
      # anchor gate is what refuses them; unanchored, every
      # one would be a mismatch before a byte was decoded.
      for {binary, reason} <- refusals do
        :ok = anchor_fixture!(binary)
        File.write!(Continuity.snapshot_path(dir), binary)
        assert {:error, ^reason} = Continuity.restore_snapshot(dir, server: store)
        assert BeliefSet.stats(server: store) == settled
        assert BeliefSet.get_all(server: store) == %{}
      end

      assert audit_count("belief_state_restore_failed") == length(refusals)
      assert audit_count("belief_state_restored") == 0

      # The valid file still restores after every refusal.
      File.write!(Continuity.snapshot_path(dir), valid)
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.export_state(server: store) === BeliefSet.export_state(server: source)
    end

    test "the writer anchors hash-only, unchanged is a no-op, forged high stamps refuse, the crash window stands" do
      dir = snapshot_dir("anchored")
      source = start_store(:continuity_anchor_source, "anchored")
      store = start_store(:continuity_anchor_store, "anchored")

      :ok = BeliefSet.add("a/one", %{"n" => 1}, server: source, confidence: 0.9)
      assert :ok = Continuity.write_snapshot(dir, server: source)
      first = File.read!(Continuity.snapshot_path(dir))

      # One anchor, hash and counts only — no belief content.
      assert [anchor] =
               Enum.filter(Log.entries_between(), &(&1["type"] == "belief_state_snapshot"))

      assert anchor["payload"] == %{
               "sha256" => :crypto.hash(:sha256, first) |> Base.encode16(case: :lower),
               "format" => 2,
               "entries" => 1,
               "bytes" => byte_size(first),
               "origin" => "writer"
             }

      # The unchanged pass: no rewrite (the wall clock in the
      # file would change the bytes), no second record.
      assert :ok = Continuity.write_snapshot(dir, server: source)
      assert File.read!(Continuity.snapshot_path(dir)) == first
      assert audit_count("belief_state_snapshot") == 1

      # A changed pass anchors again, intent-first.
      :ok = BeliefSet.add("a/two", 2, server: source)
      assert :ok = Continuity.write_snapshot(dir, server: source)
      assert audit_count("belief_state_snapshot") == 2
      second = File.read!(Continuity.snapshot_path(dir))
      assert second != first

      # The crash window, constructed: the newer anchor
      # landed, the rename never did, so the old file stands
      # beside it. Restore accepts any anchored hash and the
      # older legitimate state comes back — no brick, and
      # the stated rollback bound is exactly this.
      File.write!(Continuity.snapshot_path(dir), first)
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert {:ok, %{value: %{"n" => 1}}} = BeliefSet.get("a/one", server: store)
      assert {:error, :not_found} = BeliefSet.get("a/two", server: store)

      # A hand-forged well-shaped file with stamps far past
      # anything the store holds: shape would merge it, the
      # anchor refuses it undecoded, recorded, untouched.
      payload = :erlang.binary_to_term(second)

      forged_entry = %{
        payload.beliefs["a/one"]
        | value: "forged",
          added_at: {999_999, "anchored"}
      }

      forged =
        :erlang.term_to_binary(%{
          payload
          | beliefs: Map.put(payload.beliefs, "a/one", forged_entry),
            write_version: 999_999,
            version_clock: %{"anchored" => 999_999}
        })

      settled = BeliefSet.stats(server: store)
      File.write!(Continuity.snapshot_path(dir), forged)

      assert {:error, :snapshot_anchor_mismatch} =
               Continuity.restore_snapshot(dir, server: store)

      assert BeliefSet.stats(server: store) == settled
      assert {:ok, %{value: %{"n" => 1}}} = BeliefSet.get("a/one", server: store)
      assert audit_count("belief_state_restore_failed") == 1

      # Corrupt bytes beside existing anchors are the same
      # mismatch, never a parse.
      File.write!(Continuity.snapshot_path(dir), binary_part(second, 0, 20))

      assert {:error, :snapshot_anchor_mismatch} =
               Continuity.restore_snapshot(dir, server: store)

      # The valid newest file still restores.
      File.write!(Continuity.snapshot_path(dir), second)
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert {:ok, %{value: 2}} = BeliefSet.get("a/two", server: store)
    end

    test "a pre-anchoring file refuses at boot and the first pass self-heals it" do
      dir = snapshot_dir("upgrade")
      source = start_store(:continuity_upgrade_source, "upgrade")
      store = start_store(:continuity_upgrade_store, "upgrade")

      # A format-2 file no anchor carries (the older kit's
      # writer, or a forgery — boot cannot tell, so it does
      # not bless either).
      :ok = BeliefSet.add("u/one", 1, server: source)

      legacy =
        :erlang.term_to_binary(
          Map.merge(
            %{format: 2, written_at: DateTime.utc_now()},
            BeliefSet.export_state(server: source)
          )
        )

      File.write!(Continuity.snapshot_path(dir), legacy)
      assert {:error, :snapshot_unanchored} = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.get_all(server: store) == %{}
      assert audit_count("belief_state_restore_failed") == 1

      # The database-current upgrade: the first pass rewrites
      # from the store and anchors, no operator step, and the
      # next boot reads it.
      assert :ok = Continuity.write_snapshot(dir, server: source)
      assert audit_count("belief_state_snapshot") == 1
      assert :ok = Continuity.restore_snapshot(dir, server: store)
      assert BeliefSet.export_state(server: store) === BeliefSet.export_state(server: source)
    end
  end

  # -- Kill test ------------------------------------------------------

  describe "kill test: legacy children are untouched" do
    test "a legacy child writes no envelope belief and no restore records" do
      assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "continuity legacy"})
      assert Supervisor.whereis(child_id, :s5) != nil

      # Amend it: the parent path works exactly as before,
      # and nothing is persisted for a legacy child.
      assert {:ok, _envelope} = Supervisor.scale_child(child_id, %{workers: 8})
      assert {:error, :not_found} = BeliefSet.get("#{child_id}:s5:envelope")

      assert :ok = Supervisor.kill_child(child_id)

      assert {:ok, _pid, ^child_id} =
               Supervisor.spawn_child(%{purpose: "continuity legacy", id: child_id})

      assert node_entries(:envelope_restored, child_id) == []
      assert node_entries(:envelope_restore_failed, child_id) == []

      assert :ok = Supervisor.kill_child(child_id)
    end
  end
end
