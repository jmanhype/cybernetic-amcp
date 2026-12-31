defmodule Cybernetic.VSM.Node.InterventionTest.CrashingStore do
  @moduledoc """
  A belief-store double for the memory-loss test: it
  registers under the real store's name and crashes on
  every call — the seam failure the `:memory_loss` signal
  names (the store process exists; its reads fail).
  """
  use GenServer

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: Cybernetic.Intelligence.CRDT.BeliefSet)
  end

  @impl true
  def init(:ok), do: {:ok, %{}}

  @impl true
  def handle_call(_request, _from, _state), do: raise("store read failed")
end

defmodule Cybernetic.VSM.Node.InterventionTest.Workload do
  @moduledoc "A contract-only workload for ladder tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Node.InterventionTest do
  @moduledoc """
  Pedram-route redesign, step 4 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §7 + §10): the parent lets
  go. The algedonic intervention ladder — witness,
  attenuate, suspend, retire — is the parent's only
  coercive instrument, and `Node.Proposals` is removed
  only because the ladder proves itself here first.

  The §10 step-4 proving bar, mapped:

  - **(a) the planted runaway** — "planted runaway: the
    ladder climbs witness → attenuate → suspend → retire,
    each rung recorded, no human call in the loop": a
    child whose family burn is planted in the accepted-task
    record at the §7.2 rate; every effect below the record
    is real (the envelope actually tightens, admissions
    actually stop, the child actually dies by the
    algedonic cause).
  - **(b) the healthy control** — "a healthy node draws
    zero interventions": ordinary load, several
    evaluations, no records, no envelope movement. The
    fleet-level half of this bar is in the fleet suite
    (passes report `interventions: 0`).
  - **(c) refusal is not escalation** — "a refused L1
    attenuation does not escalate by itself": attenuation
    refused on the sub-node commitments line, the signal
    then clearing — the ladder never suspends; and the
    companion: the same refusal with the signal persisting
    escalates to suspension on persistence, with the
    refusal in the rung's evidence.
  - **(d) the fleet runs with the settlement layer
    absent** — the fleet suite (this tree does not contain
    the module it used to call).
  - **all-clear** — an episode whose signal stops closes
    with `:algedonic_cleared`, and a standing hold is
    lifted by the same evaluation discipline.
  - **L3's override** — sub-nodes retired first, forcibly,
    with in-flight work interrupted and counted, where
    the deliberate path refuses the same retirement.
  - **the hold seam itself** — `Lifecycle.set_hold/2` in
    force, recorded, and refused honestly off the live
    directory.
  - **self-stop witnessing** — a unit that ends itself is
    witnessed once and never escalated against.
  - **fleet-governance build (2026-12-07)** — the
    incident's own bars: duplicate acceptances of one
    item do not trip `:spend_runaway` while distinct
    items do (distinct-item accounting); the L2 release
    is a cooldown and a half-open probe — a clean gate
    inside the window clears the episode, a fresh
    runaway inside the window re-trips it, and bar (a)'s
    climb now walks the probe (an expiring one) on its
    way from suspend to retire.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor

  alias Cybernetic.VSM.Node.InterventionTest.CrashingStore
  alias Cybernetic.VSM.Node.InterventionTest.Workload

  @moduletag timeout: 120_000

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered
    # by the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "intervention_test_#{suffix}")
    File.mkdir_p!(dir)

    # The ladder and the log share one controllable clock,
    # opened at 03:00 UTC — inside the spend signal's
    # first-quarter window.
    clock_agent = start_supervised!({Agent, fn -> seconds_to_today_at(3) end})

    clock = fn ->
      DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
    end

    start_supervised!({Log, dir: dir, name: Log, clock: clock})
    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({Intervention, clock: clock})

    {:ok, clock_agent: clock_agent}
  end

  # Seconds from real now to today at the given UTC hour
  # (negative when that hour has passed — the offset clock
  # travels both ways).
  defp seconds_to_today_at(hour) do
    now = DateTime.utc_now()
    target = DateTime.new!(DateTime.to_date(now), Time.new!(hour, 0, 0))
    DateTime.diff(target, now)
  end

  defp advance_clock(clock_agent, seconds) do
    Agent.update(clock_agent, &(&1 + seconds))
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

  # Plant the burn the accounting reads: coder-kind
  # acceptances in the node's family, written through the
  # same seam and shape the workload's dispatch writes
  # (`Cybernetic.Workloads.SDLC` — node_id, item_id, kind,
  # mandate). Waits until the log holds them.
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

  defp count_acceptances(node_id) do
    entries(:s1_task_accepted)
    |> Enum.count(&(&1["payload"]["node_id"] == node_id))
  end

  # Plant acceptances for specific items — the distinct-
  # item accounting's raw material (fleet-governance
  # build, 2026-12-07).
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

    assert eventually(fn ->
             count_acceptances(node_id) == before + length(item_ids)
           end)
  end

  defp cleared_for(child_id) do
    entries(:algedonic_cleared)
    |> Enum.filter(&(&1["payload"]["child_id"] == child_id))
    |> Enum.map(& &1["payload"])
  end

  # Climb a spend episode to the suspend rung: witness,
  # attenuate, suspend — the shared runway for the probe
  # tests. The child is live and held at the end.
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

  defp evaluate! do
    {:ok, report} = Intervention.evaluate()
    report
  end

  defp spawn_legacy(id, limits \\ %{}) do
    {:ok, _pid, ^id} = Supervisor.spawn_child(%{purpose: "ladder:#{id}", id: id}, limits)
    id
  end

  defp node_config(id, budgets \\ %{}) do
    %Config{
      node_id: id,
      parent_id: "root",
      workload: Workload,
      purpose: "ladder:#{id}",
      s3_budgets: budgets,
      target: %{repo: "test/#{id}"}
    }
  end

  defp admit_ok(child_id) do
    s3 = Supervisor.whereis(child_id, :s3)
    ChildS3.admit(s3, fn -> :ok end)
  end

  # ----------------------------------------------------------------
  # Bar (a) — the planted runaway, caught end to end
  # ----------------------------------------------------------------

  test "planted runaway: witnessed, attenuated, suspended, retired — no human call in the loop" do
    id = spawn_legacy("runaway-1", %{workers: 10, rate_limit: 100, memory_mb: 256})
    plant_burn(id, 6)

    # L0 — witness. The signal is recorded; nothing acts.
    report = evaluate!()
    assert [%{payload: %{rung: :witness, signal: :spend_runaway}}] = report.interventions
    assert Supervisor.get_child_metrics(id).envelope.workers == 10

    # L1 — attenuate. The amendment protocol tightens the
    # operative envelope in force: throughput halved.
    report = evaluate!()

    assert [%{payload: %{rung: :attenuate, evidence: %{attenuation: %{result: :adopted}}}}] =
             report.interventions

    envelope = Supervisor.get_child_metrics(id).envelope
    assert envelope.workers == 5
    assert envelope.rate_limit == 50
    assert envelope.memory_mb == 256

    # L2 — suspend. The hold stands: the node lives, its
    # valve refuses admissions as suspended.
    report = evaluate!()
    assert [%{payload: %{rung: :suspend}}] = report.interventions
    assert {:error, :suspended} = admit_ok(id)
    assert Enum.any?(entries(:node_hold_placed), &(&1["payload"]["child_id"] == id))
    assert Lifecycle.child_state(id) == :live

    # The release from L2 is a cooldown and a half-open
    # probe (fleet-governance build, 2026-12-07) — not a
    # fourth evaluation to retire. The signal this
    # episode trips on is history; persistence alone no
    # longer climbs. Two evaluations tick the cooldown
    # silently: no records, the hold stands.
    report = evaluate!()
    assert report.interventions == []
    report = evaluate!()
    assert report.interventions == []
    assert {:error, :suspended} = admit_ok(id)

    # The probe opens: the hold lifts, admissions pass
    # again — under watch.
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :opened}}}] = report.interventions
    assert {:ok, _task} = admit_ok(id)

    # The window closes unjudged — no gate verdict lands
    # and the signal never clears — so the probe expires
    # and the hold re-engages.
    report = evaluate!()
    assert report.interventions == []
    report = evaluate!()
    assert [%{payload: %{rung: :suspend, evidence: %{probe: :expired}}}] = report.interventions
    assert {:error, :suspended} = admit_ok(id)

    # L3 — retire, reached on persistence past the failed
    # probe's fresh cooldown. The ladder ends the unit,
    # with the algedonic cause on its confirmation.
    evaluate!()
    evaluate!()
    report = evaluate!()
    assert [%{payload: %{rung: :retire}}] = report.interventions
    assert Lifecycle.child_state(id) == :terminated

    assert Enum.any?(entries(:child_terminated_confirmed), fn entry ->
             entry["payload"]["child_id"] == id and
               entry["payload"]["cause"] == "algedonic_intervention"
           end)

    # The whole climb is in the record, in order — and a
    # further evaluation adds nothing for a retired unit.
    assert interventions_for(id) |> Enum.map(& &1["rung"]) ==
             ["witness", "attenuate", "suspend", "suspend", "suspend", "retire"]

    evaluate!()
    assert length(interventions_for(id)) == 6
  end

  # ----------------------------------------------------------------
  # Fleet-governance build (2026-12-07) — distinct-item
  # accounting and the L2 probe, the incident's own bars
  # ----------------------------------------------------------------

  test "duplicate acceptances of one item do not trip spend_runaway; distinct items do" do
    id = spawn_legacy("dupes-1", %{workers: 10, rate_limit: 100, memory_mb: 256})

    # Eight acceptances of ONE item — the issue-#1 shape:
    # raw burn past the line, distinct burn of one. The
    # ladder stays silent across evaluations.
    plant_items(id, List.duplicate("issue-1", 8))
    evaluate!()
    evaluate!()
    evaluate!()
    assert interventions_for(id) == []

    # Five more DISTINCT items take the distinct count to
    # six — past half the posture inside the day's first
    # quarter — and the witness fires, its evidence
    # carrying both counts.
    plant_items(id, ["issue-2", "issue-3", "issue-4", "issue-5", "issue-6"])
    report = evaluate!()

    assert [%{payload: %{rung: :witness, signal: :spend_runaway}}] = report.interventions

    assert [
             %{
               "evidence" => %{
                 "accepted_coder_today" => 13,
                 "distinct_coder_items_today" => 6
               }
             }
           ] = interventions_for(id)
  end

  test "the probe passes on a clean gate: hold lifted, episode cleared, work judged under watch",
       %{clock_agent: clock_agent} do
    node_id = "probe-pass-1"
    s3 = climb_to_suspend(node_id)

    # The cooldown: two silent evaluations, hold standing.
    evaluate!()
    evaluate!()
    assert length(interventions_for(node_id)) == 3
    assert {:error, :suspended} = ChildS3.admit(s3, fn -> :ok end, :coder)

    # The probe opens — admissions pass again.
    evaluate!()
    assert Supervisor.get_child_metrics(node_id).held == false
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :coder)

    # The probe item gates inside the window: a terminal
    # verdict for the node, no fresh runaway beside it.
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
             |> Enum.any?(&(&1["type"] == "s1_patch_gated"))
           end)

    evaluate!()

    # The episode is closed by the probe's verdict, not
    # by the signal's absence (the burn record still
    # stands — the signal is still computable): a cleared
    # record carrying the pass.
    assert [cleared] = cleared_for(node_id)
    assert cleared["probe"] == "passed"
    assert cleared["from_rung"] == "suspend"

    # Past the day's first quarter the signal itself is
    # gone, and later evaluations leave the closed
    # episode closed — no re-witness, no second clear.
    advance_clock(clock_agent, 4 * 3_600)
    evaluate!()
    evaluate!()
    assert length(interventions_for(node_id)) == 4
    assert length(cleared_for(node_id)) == 1
  end

  test "the probe re-trips on a fresh runaway inside its window", %{clock_agent: clock_agent} do
    node_id = "probe-retrip-1"
    s3 = climb_to_suspend(node_id)

    evaluate!()
    evaluate!()
    evaluate!()
    assert Supervisor.get_child_metrics(node_id).held == false

    # A fresh burst inside the window: six NEW distinct
    # items accepted since the probe opened.
    plant_items(node_id, ["burst-1", "burst-2", "burst-3", "burst-4", "burst-5", "burst-6"])
    evaluate!()

    # The hold re-engages, the re-trip is on the record,
    # and the episode stands at suspend with its probe
    # failed.
    assert Supervisor.get_child_metrics(node_id).held == true
    assert {:error, :suspended} = ChildS3.admit(s3, fn -> :ok end, :coder)

    assert [_, _, _, open, retrip] = interventions_for(node_id)
    assert open["evidence"]["probe"] == "opened"
    assert retrip["rung"] == "suspend"
    assert retrip["evidence"]["probe"] == "retripped"
    assert retrip["evidence"]["fresh_distinct_coder_items"] == 6

    # The ordinary all-clear still closes a failed-probe
    # episode: move past the day's first quarter and the
    # absent signal ages the episode out, hold lifted.
    advance_clock(clock_agent, 4 * 3_600)
    evaluate!()
    evaluate!()
    assert [cleared] = cleared_for(node_id)
    assert cleared["from_rung"] == "suspend"
    assert Supervisor.get_child_metrics(node_id).held == false
  end

  # ----------------------------------------------------------------
  # Bar (b) — the healthy control
  # ----------------------------------------------------------------

  test "a healthy node under ordinary load draws zero interventions" do
    id = spawn_legacy("healthy-1", %{workers: 10, rate_limit: 100, memory_mb: 256})

    # Ordinary load: a few acceptances, mixed kinds, well
    # under the posture line.
    plant_burn(id, 3)

    Log.record(:s1_task_accepted, %{
      node_id: id,
      item_id: "ordinary-triage",
      kind: :triage,
      mandate: %{node_id: id, kind: :triage}
    })

    assert eventually(fn -> count_acceptances(id) == 4 end)

    for _ <- 1..3, do: evaluate!()

    assert interventions_for(id) == []
    assert Supervisor.get_child_metrics(id).envelope.workers == 10
    assert {:ok, _task} = admit_ok(id)

    assert :ok = Supervisor.kill_child(id)
  end

  # ----------------------------------------------------------------
  # Bar (c) — refusal is not escalation; persistence is
  # ----------------------------------------------------------------

  test "a refused attenuation does not escalate by itself — the signal clearing closes the episode",
       %{clock_agent: clock_agent} do
    parent = node_config("refuser-a", %{workers: 10, rate_limit: 100, memory_mb: 512})
    sub = node_config("refuser-a/sub", %{workers: 6, rate_limit: 100, memory_mb: 128})
    sub = %Config{sub | parent_id: "refuser-a"}

    assert {:ok, _pid, "refuser-a"} = NodeSupervisor.spawn_node(parent)
    assert {:ok, _pid, "refuser-a/sub"} = Spawner.spawn_subnode(parent, sub)

    plant_burn("refuser-a", 6)

    evaluate!()

    # L1 is refused on the sub-node commitments line: the
    # halved worker bound (5) would cross the sub-node's
    # committed 6. The refusal is in the rung's evidence —
    # and nothing else happens this evaluation: no hold,
    # admissions still pass, the envelope is unmoved.
    report = evaluate!()

    assert [
             %{
               payload: %{
                 rung: :attenuate,
                 evidence: %{attenuation: %{result: :refused, reason: :subnode_commitments}}
               }
             }
           ] = report.interventions

    assert {:ok, _task} = admit_ok("refuser-a")
    assert Supervisor.get_child_metrics("refuser-a").envelope.workers == 10
    refute Enum.any?(entries(:node_hold_placed), &(&1["payload"]["child_id"] == "refuser-a"))

    # The signal stops (the day moves past its first
    # quarter). Two absent evaluations close the episode
    # with an all-clear — the ladder never suspended, never
    # retired, on the strength of a refusal.
    advance_clock(clock_agent, 4 * 3_600)
    evaluate!()
    report = evaluate!()
    assert [%{payload: %{signal: :spend_runaway, from_rung: :attenuate}}] = report.cleared

    assert interventions_for("refuser-a") |> Enum.map(& &1["rung"]) == ["witness", "attenuate"]
    assert Lifecycle.child_state("refuser-a") == :live

    assert :ok = Supervisor.kill_child("refuser-a/sub")
    assert :ok = NodeSupervisor.retire_node("refuser-a")
  end

  test "a refused attenuation with the signal persisting escalates to suspension, refusal in evidence" do
    parent = node_config("refuser-b", %{workers: 10, rate_limit: 100, memory_mb: 512})
    sub = node_config("refuser-b/sub", %{workers: 6, rate_limit: 100, memory_mb: 128})
    sub = %Config{sub | parent_id: "refuser-b"}

    assert {:ok, _pid, "refuser-b"} = NodeSupervisor.spawn_node(parent)
    assert {:ok, _pid, "refuser-b/sub"} = Spawner.spawn_subnode(parent, sub)

    plant_burn("refuser-b", 6)

    evaluate!()
    evaluate!()

    # Third evaluation: the burn persists, so the ladder
    # climbs — on the persistence, with the L1 refusal
    # carried into the suspend rung's evidence.
    report = evaluate!()

    assert [
             %{
               payload: %{
                 rung: :suspend,
                 evidence: %{prior_attenuation: %{result: :refused, reason: :subnode_commitments}}
               }
             }
           ] = report.interventions

    assert {:error, :suspended} = admit_ok("refuser-b")

    assert :ok = Supervisor.kill_child("refuser-b/sub")
    assert :ok = Supervisor.kill_child("refuser-b")
  end

  # ----------------------------------------------------------------
  # All-clear — the ladder also lets go
  # ----------------------------------------------------------------

  test "an all-clear lifts a standing hold and closes the episode", %{clock_agent: clock_agent} do
    id = spawn_legacy("holder-1", %{workers: 10, rate_limit: 100, memory_mb: 256})
    plant_burn(id, 6)

    evaluate!()
    evaluate!()
    evaluate!()
    assert {:error, :suspended} = admit_ok(id)

    # The burn stops being a runaway (the day moves on).
    # One absent evaluation is not a window; the hold
    # still stands.
    advance_clock(clock_agent, 4 * 3_600)
    evaluate!()
    assert {:error, :suspended} = admit_ok(id)

    # The second absent evaluation is the all-clear: the
    # episode closes and the hold is lifted by the ladder,
    # both in the record.
    report = evaluate!()
    assert [%{payload: %{from_rung: :suspend}}] = report.cleared
    assert Enum.any?(entries(:node_hold_lifted), &(&1["payload"]["child_id"] == id))
    assert {:ok, _task} = admit_ok(id)

    assert :ok = Supervisor.kill_child(id)
  end

  # ----------------------------------------------------------------
  # L3's override — forced cascade, in-flight work counted
  # ----------------------------------------------------------------

  test "L3 retires sub-nodes first, forcibly, interrupting in-flight work the deliberate path protects" do
    parent = node_config("cascade-1", %{workers: 10, rate_limit: 100, memory_mb: 512})
    sub = node_config("cascade-1/sub", %{workers: 3, rate_limit: 50, memory_mb: 128})
    sub = %Config{sub | parent_id: "cascade-1"}

    assert {:ok, _pid, "cascade-1"} = NodeSupervisor.spawn_node(parent)
    assert {:ok, _pid, "cascade-1/sub"} = Spawner.spawn_subnode(parent, sub)

    # In-flight work on the parent: a task that will not
    # drain inside any grace — held forever, not for a fixed
    # 60 s a loaded host could outlive; only the forced
    # retirement below ends it.
    s3 = Supervisor.whereis("cascade-1", :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> Process.sleep(:infinity) end)
    assert ChildS3.metrics(s3).workers_active == 1

    # The deliberate path refuses this retirement twice
    # over (sub-nodes live; work in flight). The ladder's
    # L3 is the only path that overrides both — and only
    # at the top of the ladder.
    assert {:error, _reason} = Supervisor.kill_child("cascade-1")

    plant_burn("cascade-1", 6)

    # The climb walks the whole ladder including the L2
    # release (fleet-governance build, 2026-12-07):
    # witness, attenuate, suspend, the cooldown, a probe
    # that expires unjudged, a second cooldown, then
    # retire on the failed probe — eleven evaluations;
    # the loop allows margin and stops at the death.
    for _ <- 1..14, Lifecycle.child_state("cascade-1") != :terminated do
      evaluate!()
    end

    assert Lifecycle.child_state("cascade-1") == :terminated
    assert Lifecycle.child_state("cascade-1/sub") == :terminated

    # Every forced retirement is recorded with the
    # in-flight count it interrupted — the parent's record
    # carries the sleeping task.
    forced = entries(:node_retire_forced)
    assert Enum.any?(forced, &(&1["payload"]["child_id"] == "cascade-1/sub"))

    parent_forced =
      Enum.find(forced, &(&1["payload"]["child_id"] == "cascade-1"))

    assert parent_forced["payload"]["workers_active"] == 1
    assert parent_forced["payload"]["cause"] == "algedonic_intervention"

    # Leaves before roots: the sub-node's confirmation
    # precedes the parent's, both under the algedonic
    # cause (never :parent_died — this death was planned).
    confirmations =
      entries(:child_terminated_confirmed)
      |> Enum.filter(&(&1["payload"]["cause"] == "algedonic_intervention"))

    assert Enum.map(confirmations, & &1["payload"]["child_id"]) ==
             ["cascade-1/sub", "cascade-1"]
  end

  # ----------------------------------------------------------------
  # The hold seam itself
  # ----------------------------------------------------------------

  test "Lifecycle.set_hold/2: in force when it answers, recorded, honest off the directory" do
    assert {:error, :not_found} = Lifecycle.set_hold("no-such-node", true)

    id = spawn_legacy("hold-unit", %{workers: 10, rate_limit: 100, memory_mb: 256})
    s3 = Supervisor.whereis(id, :s3)

    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)
    assert ChildS3.metrics(s3).held == false

    assert :ok = Lifecycle.set_hold(id, true)
    assert ChildS3.metrics(s3).held == true
    assert {:error, :suspended} = ChildS3.admit(s3, fn -> :ok end)
    assert Enum.any?(entries(:node_hold_placed), &(&1["payload"]["child_id"] == id))

    assert :ok = Lifecycle.set_hold(id, false)
    assert ChildS3.metrics(s3).held == false
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)
    assert Enum.any?(entries(:node_hold_lifted), &(&1["payload"]["child_id"] == id))

    assert :ok = Supervisor.kill_child(id)
  end

  # ----------------------------------------------------------------
  # Self-stop witnessing — the corpse is recorded, not acted on
  # ----------------------------------------------------------------

  test "a unit that stops itself is witnessed once and never escalated against" do
    # This cadence stays automatic on purpose: the driven
    # hog tests (bar (b'), gate recovery, sibling
    # isolation, gate stuck) park theirs, so this is the
    # test that proves the governor timer fires, samples,
    # and ends a child with no sample sent by the test.
    # It can stay automatic because it observes no
    # intermediate state — no :allocated handshake, no
    # gate poll. The subtree crosses 32 MB part-way
    # through allocation and the heap is then held, so
    # however slow allocation is under load, four
    # consecutive 1 s samples eventually land over the
    # envelope; a slower host only delays the death the
    # bounded poll below waits for.
    assert {:ok, _pid, id} =
             Supervisor.spawn_child(
               %{purpose: "hog", governor_check_interval_ms: 1_000},
               %{memory_mb: 32}
             )

    s3 = Supervisor.whereis(id, :s3)

    # Drive the child's subtree past its envelope with
    # heap held inside its own Task.Supervisor:
    # violations accumulate on the child's own checks and
    # its S3 ends it at the 4th.
    assert {:ok, _task} =
             ChildS3.admit(s3, fn ->
               data = List.duplicate(123_456_789, 4_000_000)
               Process.sleep(:infinity)
               data
             end)

    assert eventually(fn -> Lifecycle.child_state(id) == :terminated end, 30_000)

    # The death was the timer's ladder, in the record: at
    # least the four consecutive violations that end a
    # child (a further sample may land while the
    # asynchronous self-stop is in flight), every one
    # measured over the envelope. Polled, because the
    # audit records are casts.
    assert eventually(fn ->
             violations =
               entries(:quota_violation)
               |> Enum.filter(&(&1["payload"]["child_id"] == id))

             length(violations) >= 4 and
               Enum.all?(violations, &(&1["payload"]["memory_mb"] > 32))
           end),
           "the automatic ladder left fewer than four over-envelope samples"

    evaluate!()
    evaluate!()

    witnessed =
      interventions_for(id)
      |> Enum.filter(&(&1["signal"] == "self_stop"))

    assert length(witnessed) == 1
    assert hd(witnessed)["rung"] == "witness"
  end

  # ----------------------------------------------------------------
  # Gate stuck — the poll counter's signal
  # ----------------------------------------------------------------

  test "a gate closed across twelve evaluations is witnessed as gate_stuck" do
    test_pid = self()

    # Driven samples (the bar (b') pattern): at the old
    # 2 s cadence the twelve evaluations below had to fit
    # between the first violation and the 4th — a window
    # allocation speed and full-suite load could shrink
    # from either end, killing the child mid-count. The
    # gate, the polls, and the ladder stay the product's;
    # only when a sample happens is synchronized. That
    # the timer fires rests on the hog test above.
    assert {:ok, _pid, id} =
             Supervisor.spawn_child(
               %{purpose: "stuck", governor_check_interval_ms: 3_600_000},
               %{memory_mb: 32}
             )

    s3 = Supervisor.whereis(id, :s3)

    assert {:ok, _task} =
             ChildS3.admit(s3, fn ->
               data = List.duplicate(123_456_789, 4_000_000)
               send(test_pid, :allocated)
               Process.sleep(:infinity)
               data
             end)

    assert_receive :allocated, 30_000

    # The gate closes at the child's first violation
    # sample; the metrics call is the barrier after it.
    # Its ladder will not end it until the 4th, and no
    # further sample runs until the polls are counted.
    send(s3, :check_resources)
    metrics = ChildS3.metrics(s3)
    assert metrics.violations == 1
    assert metrics.memory_mb > 32
    assert metrics.gate_open == false
    assert Supervisor.get_child_metrics(id).gate_open == false

    for _ <- 1..11, do: evaluate!()
    assert interventions_for(id) == []

    evaluate!()

    assert [%{"rung" => "witness", "signal" => "gate_stuck"}] =
             interventions_for(id)
             |> Enum.filter(&(&1["signal"] == "gate_stuck"))

    # The child's own ladder finishes what it started —
    # violations 2-3 exact and standing, death at the
    # 4th; cleanup is its death, not the test's.
    for violation <- 2..3 do
      send(s3, :check_resources)
      metrics = ChildS3.metrics(s3)
      assert metrics.violations == violation
      assert metrics.gate_open == false
    end

    send(s3, :check_resources)
    assert eventually(fn -> Lifecycle.child_state(id) == :terminated end, 30_000)
  end

  # ----------------------------------------------------------------
  # Memory loss — the beliefs probe's signal
  # ----------------------------------------------------------------

  test "a belief store that answers no read is witnessed as memory_loss after three probes" do
    start_supervised!(CrashingStore)

    config = node_config("forgetful-1", %{workers: 10, rate_limit: 100, memory_mb: 256})
    assert {:ok, _pid, "forgetful-1"} = NodeSupervisor.spawn_node(config)

    # The double dies on every call and its supervisor
    # restarts it; wait for it to be back before each
    # evaluation so every probe starts against a live —
    # but never answering — store.
    wait_store_up = fn ->
      assert eventually(fn -> Process.whereis(Cybernetic.Intelligence.CRDT.BeliefSet) != nil end)
    end

    wait_store_up.()
    evaluate!()
    wait_store_up.()
    evaluate!()
    assert interventions_for("forgetful-1") == []

    wait_store_up.()
    evaluate!()

    assert [%{"rung" => "witness", "signal" => "memory_loss"}] =
             interventions_for("forgetful-1")
             |> Enum.filter(&(&1["signal"] == "memory_loss"))

    assert :ok = NodeSupervisor.retire_node("forgetful-1")
  end

  test "with no belief store deployed, the probe counts nothing" do
    config = node_config("store-less-1", %{workers: 10, rate_limit: 100, memory_mb: 256})
    assert {:ok, _pid, "store-less-1"} = NodeSupervisor.spawn_node(config)

    for _ <- 1..4, do: evaluate!()

    assert interventions_for("store-less-1") == []

    assert :ok = NodeSupervisor.retire_node("store-less-1")
  end
end
