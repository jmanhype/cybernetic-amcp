defmodule Cybernetic.VSM.Node.InterventionContinuityTest do
  @moduledoc """
  Episode-restore repair (2026-12-07): the algedonic
  ladder's episodes survive the boundaries the fleet
  actually crosses.

  The gap this build closes, from the live record of
  a reference change's proof run: ChildS3 holds re-derive from the
  audit record at node spawn, so a hold survives every
  fleet run — but the ladder's episodes were rebuilt only
  by an init-time replay, and the ladder boots before
  the audit log in the real tree, so the replay found
  nothing and every run opened with an empty ladder.
  The Dec-7 record shows five fresh
  witness→attenuate→suspend climbs for one node in a
  day, and the two standing holds had no episode left to
  release them.

  The proving bar, mapped:

  - **(a) the episode rides the snapshot** — a suspended
    episode mid-cooldown is persisted to the belief
    store, the store and the ladder are killed, the
    Step 5 snapshot restores the store, and the resumed
    episode finishes its cooldown where it left off and
    opens its probe — it does not re-climb from witness.
  - **(b) the bare hold reconciles** — a node held by a
    placement whose episode no source restores (here:
    the ladder restarts against a store that never
    carried it, in a log whose ladder records are gone)
    is given a minimal suspended episode at the first
    evaluation; it does not clear at restore, it ages
    through the cooldown, the probe opens, and a clean
    gate inside the window clears it.
  - **(c) a reconciled episode re-trips** — a fresh
    runaway inside the reconciled episode's probe
    re-engages the hold and stands as its failed probe;
    persistence past the fresh cooldown then retires
    the unit, exactly as for a born-live episode.
  - **(d) exact-or-refused** — the persisted map's
    validation accepts only the exact shape; corrupt
    values restore as no episodes, through the store
    seam as through the pure function — the discipline
    the other snapshot pieces (SeenSet, the improvement
    organ) are held to.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Continuity
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Intervention.Episodes
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.Supervisor

  @moduletag timeout: 120_000

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered
    # by the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "episode_restore_test_#{suffix}")
    File.mkdir_p!(dir)

    clock_agent = start_supervised!({Agent, fn -> seconds_to_today_at(3) end})

    clock = fn ->
      DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
    end

    start_supervised!({Log, dir: dir, name: Log, clock: clock})
    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)

    {:ok, clock_agent: clock_agent, clock: clock, dir: dir}
  end

  # Seconds from real now to today at the given UTC hour.
  defp seconds_to_today_at(hour) do
    now = DateTime.utc_now()
    target = DateTime.new!(DateTime.to_date(now), Time.new!(hour, 0, 0))
    DateTime.diff(target, now)
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        do_eventually(fun, deadline)
    end
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == Atom.to_string(type)))
  end

  defp interventions_for(child_id) do
    entries(:algedonic_intervention)
    |> Enum.filter(&(&1["payload"]["child_id"] == child_id))
    |> Enum.map(& &1["payload"])
  end

  defp cleared_for(child_id) do
    entries(:algedonic_cleared)
    |> Enum.filter(&(&1["payload"]["child_id"] == child_id))
    |> Enum.map(& &1["payload"])
  end

  defp reconciled_for(child_id) do
    entries(:algedonic_episode_reconciled)
    |> Enum.filter(&(&1["payload"]["child_id"] == child_id))
    |> Enum.map(& &1["payload"])
  end

  defp plant_burn(node_id, count) do
    before = count_acceptances(node_id)

    for i <- 1..count do
      Log.record(:s1_task_accepted, %{
        node_id: node_id,
        item_id: "planted-#{i}",
        kind: :coder,
        mandate: %{node_id: node_id, kind: :coder}
      })
    end

    assert eventually(fn -> count_acceptances(node_id) == before + count end)
  end

  defp plant_items(node_id, item_ids) do
    before = count_acceptances(node_id)

    for item_id <- item_ids do
      Log.record(:s1_task_accepted, %{
        node_id: node_id,
        item_id: item_id,
        item_version: "v1",
        kind: :coder,
        mandate: %{node_id: node_id, kind: :coder}
      })
    end

    assert eventually(fn -> count_acceptances(node_id) == before + length(item_ids) end)
  end

  defp count_acceptances(node_id) do
    entries(:s1_task_accepted)
    |> Enum.count(&(&1["payload"]["node_id"] == node_id))
  end

  defp start_store! do
    {:ok, pid} = BeliefSet.start_link(node_id: "episode-restore-test")
    pid
  end

  defp start_ladder!(clock) do
    {:ok, pid} = Intervention.start_link(clock: clock)
    pid
  end

  defp stop_process(name) do
    if pid = Process.whereis(name), do: GenServer.stop(pid)
    :ok
  end

  defp evaluate! do
    {:ok, report} = Intervention.evaluate()
    report
  end

  # Spawn a legacy child and climb its spend episode to
  # the suspend rung under the running ladder. The child
  # is live and held at the end.
  defp climb_to_suspend(node_id) do
    {:ok, _pid, ^node_id} =
      Supervisor.spawn_child(%{purpose: "ladder:#{node_id}", id: node_id}, %{})

    s3 = NodeSupervisor.whereis(node_id, :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :triage)

    plant_burn(node_id, 6)
    evaluate!()
    evaluate!()
    evaluate!()

    assert [_, _, suspend] = interventions_for(node_id)
    assert suspend["rung"] == "suspend"
    assert Supervisor.get_child_metrics(node_id).held == true
    s3
  end

  # Plant a bare hold: the placement record and the
  # ChildS3 flag, with NO ladder episode anywhere — the
  # shape the Dec-7 fleet runs left standing. Done by
  # driving the hold seam directly, before any ladder
  # incarnation exists in this test.
  defp plant_bare_hold(node_id) do
    {:ok, _pid, ^node_id} =
      Supervisor.spawn_child(%{purpose: "ladder:#{node_id}", id: node_id}, %{})

    s3 = NodeSupervisor.whereis(node_id, :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :triage)

    assert :ok = Cybernetic.VSM.Recursive.Lifecycle.set_hold(node_id, true)

    assert eventually(fn ->
             Enum.any?(entries(:node_hold_placed), &(&1["payload"]["child_id"] == node_id))
           end)

    assert Supervisor.get_child_metrics(node_id).held == true
    s3
  end

  defp plant_gate_verdict(node_id) do
    Log.record(:s1_patch_gated, %{
      node_id: node_id,
      item_id: "issue-1",
      item_version: "v1",
      status: :verified,
      gates: %{},
      files_changed: []
    })

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(
               &(&1["type"] == "s1_patch_gated" and &1["payload"]["node_id"] == node_id)
             )
           end)
  end

  # ----------------------------------------------------------------
  # (a) — the episode rides the snapshot
  # ----------------------------------------------------------------

  test "a suspended episode mid-cooldown survives a snapshot kill/restore and resumes aging",
       %{clock: clock, dir: dir} do
    node_id = "resume-cooldown-1"
    start_store!()
    start_ladder!(clock)
    _s3 = climb_to_suspend(node_id)

    # One cooldown evaluation lands and persists: the
    # episode now stands at cooldown 1 in the store.
    report = evaluate!()
    assert report.interventions == []
    assert %{^node_id => stored} = Episodes.restore()
    assert stored.rung == 2
    assert stored.cooldown == 1

    # The kill: ladder and store both die; the Step 5
    # snapshot is the only carry across.
    assert :ok = Continuity.write_snapshot(dir)
    stop_process(Intervention)
    stop_process(BeliefSet)

    start_store!()
    assert :ok = Continuity.restore_snapshot(dir)
    start_ladder!(clock)

    # The first evaluation after the restart resumes the
    # episode at suspend — no re-climb (the intervention
    # record still holds exactly the original three
    # rungs), and the cooldown completes silently.
    report = evaluate!()
    assert report.open_episodes == %{node_id => :suspend}
    assert report.interventions == []
    assert length(interventions_for(node_id)) == 3
    assert Supervisor.get_child_metrics(node_id).held == true

    # The next evaluation opens the probe where the
    # pre-kill episode left off: the hold lifts.
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :opened}}}] = report.interventions
    assert Supervisor.get_child_metrics(node_id).held == false

    assert :ok = Supervisor.kill_child(node_id)
  end

  # ----------------------------------------------------------------
  # (b) — the bare hold reconciles, ages, probes, clears
  # ----------------------------------------------------------------

  test "a bare restored hold reconciles, ages through cooldown, and clears on a clean probe",
       %{clock: clock} do
    node_id = "bare-hold-1"
    s3 = plant_bare_hold(node_id)

    # The ladder's first incarnation in this test starts
    # against a store that never carried an episode for
    # the node, and the record holds no ladder records
    # for it at all — the hold is bare in every source.
    start_store!()
    start_ladder!(clock)

    # The first evaluation reconciles it: a minimal
    # episode at suspend, on the record — and NOT a
    # clear: the hold still stands, nothing is lifted at
    # restore.
    report = evaluate!()
    assert report.open_episodes == %{node_id => :suspend}
    assert [reconciled] = reconciled_for(node_id)
    assert reconciled["from"] == "standing_hold"
    assert reconciled["signal"] == "spend_runaway"
    assert Supervisor.get_child_metrics(node_id).held == true
    assert {:error, :suspended} = ChildS3.admit(s3, fn -> :ok end, :coder)
    assert cleared_for(node_id) == []

    # The cooldown's second evaluation is silent; the
    # hold stands throughout.
    report = evaluate!()
    assert report.interventions == []
    assert Supervisor.get_child_metrics(node_id).held == true

    # The probe opens: the hold lifts, admissions pass.
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :opened}}}] = report.interventions
    assert Supervisor.get_child_metrics(node_id).held == false
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :coder)

    # A clean gate inside the window clears the episode
    # by the probe's verdict.
    plant_gate_verdict(node_id)
    evaluate!()
    assert [cleared] = cleared_for(node_id)
    assert cleared["probe"] == "passed"
    assert cleared["from_rung"] == "suspend"
    assert Supervisor.get_child_metrics(node_id).held == false

    assert :ok = Supervisor.kill_child(node_id)
  end

  # ----------------------------------------------------------------
  # (c) — a reconciled episode re-trips, then retires
  # ----------------------------------------------------------------

  test "a fresh runaway inside a reconciled episode's probe re-trips it, and persistence retires",
       %{clock: clock} do
    node_id = "bare-hold-retrip-1"
    s3 = plant_bare_hold(node_id)

    start_store!()
    start_ladder!(clock)

    # Reconcile, serve the cooldown, open the probe.
    evaluate!()
    assert [reconciled] = reconciled_for(node_id)
    assert reconciled["child_id"] == node_id
    evaluate!()
    evaluate!()
    assert Supervisor.get_child_metrics(node_id).held == false

    # A fresh burst inside the window re-trips the
    # probe: the hold re-engages and the episode stands
    # with its one failed probe spent.
    plant_items(node_id, ["burst-1", "burst-2", "burst-3", "burst-4", "burst-5", "burst-6"])
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :retripped}}}] = report.interventions
    assert Supervisor.get_child_metrics(node_id).held == true
    assert {:error, :suspended} = ChildS3.admit(s3, fn -> :ok end, :coder)

    # Persistence past the fresh cooldown retires the
    # unit — the reconciled episode climbs the same last
    # step a born-live episode does.
    evaluate!()
    evaluate!()
    report = evaluate!()
    assert [%{payload: %{rung: :retire}}] = report.interventions
    assert eventually(fn -> NodeSupervisor.whereis(node_id, :root) == nil end)
  end

  # ----------------------------------------------------------------
  # (a′) — the replay itself: a ladder restarted against
  # a record whose rung evidence carries the stored
  # (JSON) attenuation shape rebuilds the episode in the
  # internal shape and evaluates without dying. This is
  # the exact failure of live run 47975634129: the
  # replay carried the string-keyed evidence map raw,
  # and the first persist after the restore crashed the
  # ladder on it — every evaluation, all run.
  # ----------------------------------------------------------------

  test "a ladder restarted against the record rebuilds the episode and persists it without dying",
       %{clock: clock} do
    node_id = "replay-shape-1"
    start_store!()
    start_ladder!(clock)
    _s3 = climb_to_suspend(node_id)

    # The fleet boundary, faithfully: the ladder dies
    # and the store restarts EMPTY (the Dec-7 snapshot
    # carried no episodes — the old code never wrote
    # them), so the episode can only come back through
    # the record replay. The audit log needs no restart
    # for the evidence to change shape: its
    # entries_between/2 re-reads the JSONL files from
    # disk on every call, so the rung evidence the
    # replay sees is exactly what JSON left on disk.
    # Anything less faithful hides the shape fault this
    # test exists to catch: leaving the store populated
    # lets the snapshot's restore quietly outrank the
    # replay in the merge and mask it.
    stop_process(Intervention)
    stop_process(BeliefSet)
    start_store!()
    start_ladder!(clock)

    # The first evaluation of the new incarnation
    # replays the record, and the persist that follows
    # the evaluation must not take the ladder down: the
    # rebuilt episode is in the store, in the internal
    # shape, attenuation decoded.
    report = evaluate!()
    assert report.open_episodes == %{node_id => :suspend}
    assert %{^node_id => stored} = Episodes.restore()
    assert stored.attenuation.result in [:adopted, :refused, :error]
    assert Process.whereis(Intervention) != nil

    # And it keeps aging from where the record left it.
    evaluate!()
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :opened}}}] = report.interventions
    assert Supervisor.get_child_metrics(node_id).held == false

    assert :ok = Supervisor.kill_child(node_id)
  end

  # ----------------------------------------------------------------
  # (d) — exact-or-refused
  # ----------------------------------------------------------------

  test "the persisted episode map validates exactly, round-trips, and refuses corruption" do
    valid = %{
      "node-1" => %{
        "signal" => "spend_runaway",
        "rung" => 2,
        "attenuation" => %{
          "result" => "refused",
          "reason" => "subnode_commitments"
        },
        "clear" => 0,
        "cooldown" => 1,
        "probe" => nil,
        "probe_failed" => false,
        "started_seq" => 42,
        "reconciled" => false
      },
      "node-2" => %{
        "signal" => "crash_loop",
        "rung" => 0,
        "attenuation" => nil,
        "clear" => 1,
        "cooldown" => 0,
        "probe" => %{"opened_seq" => 99, "window" => 1},
        "probe_failed" => true,
        "started_seq" => 7,
        "reconciled" => true
      }
    }

    assert {:ok, episodes} = Episodes.validate(valid)

    assert episodes["node-1"].signal == :spend_runaway
    assert episodes["node-1"].attenuation == %{result: :refused, reason: :subnode_commitments}
    assert episodes["node-2"].probe == %{opened_seq: 99, window: 1}
    assert episodes["node-2"].probe_failed == true
    assert episodes["node-2"].reconciled == true

    # Not the exact shape: refused, every time.
    assert :error = Episodes.validate(%{"node-1" => %{"rung" => 2}})
    assert :error = Episodes.validate(%{"node-1" => %{valid["node-1"] | "rung" => 3}})
    assert :error = Episodes.validate(%{"node-1" => %{valid["node-1"] | "signal" => "bogus"}})
    assert :error = Episodes.validate(%{"node-1" => %{valid["node-1"] | "cooldown" => -1}})
    assert :error = Episodes.validate(%{"node-1" => %{valid["node-1"] | "probe" => %{"x" => 1}}})
    assert :error = Episodes.validate("not a map")
    assert {:ok, %{}} = Episodes.validate(%{})

    # Through the store seam: a corrupt stored value
    # restores as no episodes; a persisted map restores
    # as itself.
    start_store!()
    :ok = BeliefSet.add("fleet:algedonic-episodes", %{"node-9" => %{"rung" => 9}})
    assert Episodes.restore() == %{}

    assert :ok = Episodes.persist(episodes)
    assert Episodes.restore() == episodes
  end
end
