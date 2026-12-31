defmodule Cybernetic.Workloads.SDLCStandingTest do
  @moduledoc """
  B4 wiring leg (2026-12-28): the demotion machine,
  wired into the workload. The node holds a standing,
  standing events transition it through the public API
  and land on the audit record, malformed events are
  refused at the boundary without touching the state,
  and the standing persists across incarnations
  sharing a belief namespace. Harness mirrors
  `sdlc_drain_test.exs`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.TestSupport.CycleGate
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/standing")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_standing_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({Cybernetic.Intelligence.CRDT.BeliefSet, node_id: "standing-test"})

    %{suffix: suffix}
  end

  defp spawn_node(node_id, namespace) do
    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage],
      belief_namespace: namespace,
      target: %{
        repo: "test/standing",
        feed: fn -> {:ok, %{demand: 0, quota_headroom: 1.0, items: []}} end,
        workers: %{triage: Cybernetic.Workloads.SDLC.Workers.Triage}
      }
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  defp clean_cycle(id) do
    %{
      cycle_id: id,
      admitted: true,
      gate_complete: true,
      hygiene: :pass,
      escapes: 0,
      human_rescues: 0
    }
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) >= deadline -> false
      true -> Process.sleep(50) && do_eventually(fun, deadline)
    end
  end

  test "an escape quarantines the node, lands on the audit record, and persists across incarnations",
       ctx do
    namespace = "standing-ns-#{ctx.suffix}"
    a = spawn_node("sdlc/standing-a-#{ctx.suffix}", namespace)

    assert SDLC.standing(a).standing == :graduated

    assert {:ok, summary} = SDLC.record_standing_event(a, {:escape, "esc-1"})
    assert summary.standing == :quarantined
    assert summary.effects == [:quarantine, :incident_required]
    assert summary.incident_owed == true
    assert summary.demotions == 1

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(fn e ->
               e["type"] == "s1_standing_event" and
                 e["payload"]["node_id"] == "sdlc/standing-a-#{ctx.suffix}" and
                 e["payload"]["event"] == "escape" and
                 e["payload"]["effects"] == ["quarantine", "incident_required"] and
                 e["payload"]["standing"] == "quarantined"
             end)
           end)

    # A second incarnation under the same belief
    # namespace resumes the quarantine — the demotion
    # does not evaporate on a restart.
    b = spawn_node("sdlc/standing-b-#{ctx.suffix}", namespace)

    assert eventually(fn ->
             standing = SDLC.standing(b)
             standing.standing == :quarantined and standing.demotions == 1 and
               standing.incident_owed == true
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/standing-a-#{ctx.suffix}")
    assert :ok = NodeSupervisor.retire_node("sdlc/standing-b-#{ctx.suffix}")
  end

  test "the full arc: incident plus ten clean cycles re-graduates; nine do not; malformed events change nothing",
       ctx do
    namespace = "standing-arc-#{ctx.suffix}"
    node = spawn_node("sdlc/standing-arc-#{ctx.suffix}", namespace)

    assert {:ok, _} = SDLC.record_standing_event(node, {:escape, "esc-1"})
    assert {:ok, %{effects: []}} = SDLC.record_standing_event(node, {:incident_recorded, "inc-1"})

    # A malformed cycle record is refused at the
    # boundary: error reply, state untouched.
    assert {:error, {:invalid_standing_event, _message}} =
             SDLC.record_standing_event(node, {:cycle, %{cycle_id: 7}})

    assert SDLC.standing(node).window == []

    for n <- 1..9 do
      assert {:ok, %{effects: [], standing: :quarantined}} =
               SDLC.record_standing_event(node, {:cycle, clean_cycle("c#{n}")})
    end

    assert {:ok, summary} = SDLC.record_standing_event(node, {:cycle, clean_cycle("c10")})
    assert summary.effects == [:regraduated]
    assert summary.standing == :graduated
    assert SDLC.standing(node).standing == :graduated

    assert :ok = NodeSupervisor.retire_node("sdlc/standing-arc-#{ctx.suffix}")
  end

  test "a persisted standing that cannot be restored resumes fail-closed: quarantined, on the record",
       ctx do
    namespace = "standing-corrupt-#{ctx.suffix}"

    # A belief exists under the standing key but is not
    # the serialized form — corrupt, foreign, or written
    # in a superseded shape. Seeded before the node
    # spawns, so init reads exactly this.
    :ok =
      Cybernetic.VSM.Node.Beliefs.put_ns(namespace, "sdlc:standing", %{"foreign" => "shape"})

    node = spawn_node("sdlc/standing-corrupt-#{ctx.suffix}", namespace)

    standing = SDLC.standing(node)
    assert standing.standing == :quarantined
    assert standing.incident_owed == true
    assert standing.window == []

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(fn e ->
               e["type"] == "s1_standing_restore_failed" and
                 e["payload"]["node_id"] == "sdlc/standing-corrupt-#{ctx.suffix}" and
                 e["payload"]["restored_as"] == "quarantined" and
                 e["payload"]["reason"] == "unrestorable"
             end)
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/standing-corrupt-#{ctx.suffix}")
  end

  test "the fail-closed fallback has a way out: incident, then the full bar, re-graduates", ctx do
    namespace = "standing-fallback-#{ctx.suffix}"
    :ok = Cybernetic.VSM.Node.Beliefs.put_ns(namespace, "sdlc:standing", %{"foreign" => "shape"})
    node = spawn_node("sdlc/standing-fallback-#{ctx.suffix}", namespace)

    assert SDLC.standing(node).standing == :quarantined

    # The fallback's owed incident is discharged by an
    # incident record like any other (delta cure, Opus
    # seat basis 3: the way out is exercised, not just
    # asserted of the state's shape).
    assert {:ok, summary} = SDLC.record_standing_event(node, {:incident_recorded, "inc-fb"})
    assert summary.incident_owed == false
    assert summary.standing == :quarantined

    for n <- 1..9 do
      assert {:ok, summary} =
               SDLC.record_standing_event(node, {:cycle, clean_cycle("fb#{n}")})

      assert summary.standing == :quarantined
    end

    assert {:ok, summary} =
             SDLC.record_standing_event(node, {:cycle, clean_cycle("fb10")})

    assert summary.standing == :graduated
    assert :ok = NodeSupervisor.retire_node("sdlc/standing-fallback-#{ctx.suffix}")
  end

  test "a flake demotes a graduated node on the same terms as an escape", ctx do
    namespace = "standing-flake-#{ctx.suffix}"
    node = spawn_node("sdlc/standing-flake-#{ctx.suffix}", namespace)

    assert {:ok, summary} = SDLC.record_standing_event(node, {:flake, "flake-1"})
    assert summary.standing == :quarantined
    assert summary.effects == [:quarantine, :incident_required]
    assert SDLC.standing(node).last_demotion == %{kind: :flake, ref: "flake-1"}

    assert :ok = NodeSupervisor.retire_node("sdlc/standing-flake-#{ctx.suffix}")
  end
end
