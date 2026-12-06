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

  alias Cybernetic.VSM.Node.ContinuityTest.Workload

  @moduletag timeout: 120_000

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
      Enum.map(demands, fn d -> %{demand: d, quota_headroom: 0.9, items: []} end)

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

  describe "the belief snapshot carry" do
    test "beliefs round-trip through the snapshot file; a corrupt snapshot fails recorded" do
      suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
      dir = Path.join(System.tmp_dir!(), "continuity_snapshot_#{suffix}")
      File.mkdir_p!(dir)

      # Cold: no file, no record.
      assert :cold = Continuity.restore_snapshot(dir)
      assert node_entries(:belief_state_restored, "continuity-test") == []

      :ok = Beliefs.put_ns("cont/snap", "answer", %{workers: 6, note: "carried"})
      assert :ok = Continuity.write_snapshot(dir)
      assert File.exists?(Continuity.snapshot_path(dir))

      # The belief leaves the store; the snapshot carries it back.
      :ok = BeliefSet.remove("cont/snap:answer")
      assert {:error, :not_found} = Beliefs.read_ns("cont/snap", "answer")

      assert :ok = Continuity.restore_snapshot(dir)
      assert {:ok, %{workers: 6, note: "carried"}} = Beliefs.read_ns("cont/snap", "answer")

      restored_records =
        Log.entries_between()
        |> Enum.filter(&(&1["type"] == "belief_state_restored"))

      assert restored_records != []

      # A corrupt snapshot is a recorded failure, never a
      # fabricated state.
      File.write!(Continuity.snapshot_path(dir), "not a snapshot")
      assert {:error, _reason} = Continuity.restore_snapshot(dir)

      failed_records =
        Log.entries_between()
        |> Enum.filter(&(&1["type"] == "belief_state_restore_failed"))

      assert failed_records != []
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
