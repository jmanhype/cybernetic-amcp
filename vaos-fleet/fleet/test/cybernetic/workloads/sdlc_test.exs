defmodule Cybernetic.Workloads.SDLCTest do
  @moduledoc """
  Step 2 of the node foundation: one SDLC node end-to-end —
  Trigger (feed snapshot) → Goldrush (rule registered,
  evaluated per cycle) → Child S4 (forecast) → ChildS3
  settlement → Plan Board (one plan per cycle) → S1 (triage
  work admitted through the valve, recorded to the audit
  log).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!(["test/sandbox", "test/dark"])
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_test_#{suffix}")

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
    :ok
  end

  defp scripted_feed(snapshots) do
    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end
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

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  test "one node, two cycles: triage flows, the second cycle dedupes, the plan is ready" do
    items = [
      %{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]},
      %{id: "pr-2", kind: :pr, number: 2, age_days: 2, labels: []}
    ]

    snapshot = %{demand: 2, quota_headroom: 0.9, items: CycleGate.hints(items)}
    feed = scripted_feed([snapshot, snapshot])

    config = %Config{
      node_id: "sdlc/sandbox",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:sandbox",
      target: %{repo: "test/sandbox", feed: feed}
    }

    assert {:ok, _pid, "sdlc/sandbox"} = NodeSupervisor.spawn_node(CycleGate.enabled(config))

    workload = NodeSupervisor.whereis("sdlc/sandbox", :workload)
    assert is_pid(workload), "expected the SDLC workload process to be running"

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.new_items == 2
    assert report.admitted == 2
    assert report.denied == 0
    assert report.settlement == {:settled, :hold}

    triage = audit_entries(:sdlc_triage, "sdlc/sandbox")
    assert length(triage) == 2

    by_id = Map.new(triage, fn e -> {e["payload"]["item_id"], e["payload"]["priority"]} end)
    assert by_id == %{"issue-1" => "high", "pr-2" => "medium"}

    plans = PlanBoard.list_plans()
    assert length(plans) == 1
    assert hd(plans).state == :ready
    assert length(hd(plans).contributions) == 2

    rules = Engine.get_rules()
    assert Map.has_key?(rules, "sdlc-burst-sdlc/sandbox")

    assert {:ok, second} = SDLC.run_cycle(workload)
    assert second.new_items == 0
    assert second.admitted == 0
    assert length(audit_entries(:sdlc_triage, "sdlc/sandbox")) == 2
    assert length(audit_entries(:sdlc_cycle, "sdlc/sandbox")) == 2

    assert :ok = NodeSupervisor.retire_node("sdlc/sandbox")
  end

  test "a dark feed fails the cycle cleanly and the node survives" do
    config = %Config{
      node_id: "sdlc/dark",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:dark",
      target: %{repo: "test/dark", feed: fn -> {:error, :offline} end}
    }

    assert {:ok, _pid, "sdlc/dark"} = NodeSupervisor.spawn_node(config)
    workload = NodeSupervisor.whereis("sdlc/dark", :workload)

    assert {:error, :feed_unavailable} = SDLC.run_cycle(workload)
    assert Process.alive?(workload)
    assert eventually(fn -> length(audit_entries(:sdlc_cycle, "sdlc/dark")) == 1 end)

    assert :ok = NodeSupervisor.retire_node("sdlc/dark")
  end
end
