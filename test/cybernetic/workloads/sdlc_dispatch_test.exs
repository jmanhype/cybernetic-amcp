defmodule Cybernetic.Workloads.SDLCDispatchTest do
  @moduledoc """
  Producing-S1 build, step 1: the SDLC workload dispatches
  each queue item to a worker kind under a per-task mandate.
  Triage is the `:triage` worker kind — same classification,
  same `:sdlc_triage` record as before — but admission now
  carries the kind, so the node's ChildS5 kind allowance
  governs what the node may run: a node whose envelope does
  not allow `:triage` admits nothing, and every dispatch
  outcome (accepted or denied) is audit-recorded with its
  mandate.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_dispatch_test_#{suffix}")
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

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp items do
    [
      %{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]},
      %{id: "pr-2", kind: :pr, number: 2, age_days: 2, labels: []}
    ]
  end

  defp spawn_sdlc(node_id, worker_kinds) do
    snapshot = %{demand: 2, quota_headroom: 0.9, items: items()}

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: worker_kinds,
      target: %{repo: "test/sandbox", feed: fn -> {:ok, snapshot} end}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    NodeSupervisor.whereis(node_id, :workload)
  end

  test "with :triage allowed, the cycle dispatches under mandates and triage is unchanged" do
    workload = spawn_sdlc("sdlc/dispatch-ok", [:triage])

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 2
    assert report.denied == 0

    accepted = audit_entries(:s1_task_accepted, "sdlc/dispatch-ok")
    assert length(accepted) == 2

    for entry <- accepted do
      assert entry["payload"]["kind"] == "triage"
      assert entry["payload"]["mandate"]["node_id"] == "sdlc/dispatch-ok"
      assert entry["payload"]["mandate"]["budget"]["max_turns"] == 40
    end

    assert length(audit_entries(:sdlc_triage, "sdlc/dispatch-ok")) == 2
    assert audit_entries(:s1_task_denied, "sdlc/dispatch-ok") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-ok")
  end

  test "without :triage in the allowance, the cycle admits nothing and records the denials" do
    workload = spawn_sdlc("sdlc/dispatch-denied", [:reviewer])

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 0
    assert report.denied == 2

    denied = audit_entries(:s1_task_denied, "sdlc/dispatch-denied")
    assert length(denied) == 2

    for entry <- denied do
      assert entry["payload"]["kind"] == "triage"
      assert entry["payload"]["denial"] =~ "worker_kind"
    end

    assert audit_entries(:sdlc_triage, "sdlc/dispatch-denied") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-denied")
  end
end
