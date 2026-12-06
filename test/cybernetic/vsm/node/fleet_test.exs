defmodule Cybernetic.VSM.Node.FleetTest do
  @moduledoc """
  The standing fleet: configured nodes are ensured spawned
  and cycled on each pass, and each pass closes with the
  intervention ladder's evaluation over the record the
  passes produce (Pedram-route step 4 — settlement is
  gone: a pass full of amendment pressure produces no
  proposal and no spawn; the ask is decided inside the
  unit, and a healthy fleet draws zero interventions).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered by
    # the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "fleet_test_#{suffix}")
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
    start_supervised!(Intervention)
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

  defp snap(demand, items \\ []), do: %{demand: demand, quota_headroom: 0.9, items: items}

  defp item(id, kind \\ :issue), do: %{id: id, kind: kind, number: 1, age_days: 1, labels: []}

  defp config(node_id, feed, budgets \\ %{}) do
    %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      s3_budgets: budgets,
      target: %{repo: "test/#{node_id}", feed: feed}
    }
  end

  defp start_fleet(nodes) do
    start_supervised!({Fleet, nodes: nodes, interval_ms: :manual})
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

  test "a pass spawns the configured nodes and cycles each of them" do
    a = config("sdlc/fleet-a", scripted_feed([snap(2, [item("a-1"), item("a-2")])]))
    b = config("sdlc/fleet-b", scripted_feed([snap(1, [item("b-1", :pr)])]))
    start_fleet([a, b])

    assert %{nodes: [%{live: false}, %{live: false}]} = Fleet.status()

    report = Fleet.run_once()
    assert Enum.sort(report.spawned) == ["sdlc/fleet-a", "sdlc/fleet-b"]
    assert report.already_live == []
    assert {:ok, %{admitted: 2}} = report.cycles["sdlc/fleet-a"]
    assert {:ok, %{admitted: 1}} = report.cycles["sdlc/fleet-b"]
    assert report.interventions == 0

    assert %{nodes: [%{live: true}, %{live: true}]} = Fleet.status()

    # Second pass: nodes already live, queues deduped.
    report2 = Fleet.run_once()
    assert report2.spawned == []
    assert Enum.sort(report2.already_live) == ["sdlc/fleet-a", "sdlc/fleet-b"]
    assert {:ok, %{admitted: 0, new_items: 0}} = report2.cycles["sdlc/fleet-a"]

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.count(&(&1["type"] == "fleet_pass"))
             |> Kernel.==(2)
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/fleet-a")
    assert :ok = NodeSupervisor.retire_node("sdlc/fleet-b")
  end

  test "passes settle nothing: amendment pressure is decided inside the unit, never above it" do
    feed = scripted_feed([snap(1), snap(1), snap(5), snap(5), snap(5), snap(5)])
    start_fleet([config("sdlc/pressured", feed, %{workers: 3})])

    assert %{interventions: 0} = Fleet.run_once()
    assert %{interventions: 0} = Fleet.run_once()
    assert %{interventions: 0} = Fleet.run_once()

    # The fleet is still one node. Under the retired
    # settlement layer the third pass would have created a
    # sibling spawn proposal from this record; the proposal
    # queue is abolished, so the record carries none — the
    # pressure is real (the unit's amendment asks are in
    # the record, decided inside the unit or escalated as
    # cohesion data), and nothing above the unit acted.
    assert [%{id: "sdlc/pressured"}] = NodeSupervisor.list_nodes()

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(&(&1["type"] == "s4_amendment_proposal"))
           end)

    entries = Log.entries_between()
    refute Enum.any?(entries, &(&1["type"] == "s4_spawn_proposal"))
    refute Enum.any?(entries, &(&1["type"] == "s4_proposal_settled"))

    assert :ok = NodeSupervisor.retire_node("sdlc/pressured")
  end

  test "a repo spec's worker_kinds and paths reach the node's envelope and target" do
    start_fleet([
      %{
        repo: "test/producing-sandbox",
        worker_kinds: [:triage, :reviewer, :tester, :coder],
        repo_path: "/tmp/fleet-test-checkout",
        evidence_dir: "/tmp/fleet-test-evidence"
      },
      %{repo: "test/triage-only"}
    ])

    # Both nodes spawn from their repo specs. Their cycles
    # run against the real GitHubFeed for repos that do not
    # exist, so each cycle is an honest feed error — the
    # grant and target assertions below are what this test
    # is about, not the cycles.
    report = Fleet.run_once()
    assert Enum.sort(report.spawned) == ["sdlc/producing-sandbox", "sdlc/triage-only"]
    assert {:error, :feed_unavailable} = report.cycles["sdlc/producing-sandbox"]

    # The producing spec's grant is the node's founding
    # ChildS5 envelope, and its checkout/evidence paths
    # ride the target the producing kinds work from.
    assert {:ok, config} = NodeSupervisor.node_config("sdlc/producing-sandbox")
    assert config.worker_kinds == [:triage, :reviewer, :tester, :coder]
    assert config.target.repo_path == "/tmp/fleet-test-checkout"
    assert config.target.evidence_dir == "/tmp/fleet-test-evidence"

    assert NodeSupervisor.node_metrics("sdlc/producing-sandbox").envelope.worker_kinds ==
             [:triage, :reviewer, :tester, :coder]

    # A bare repo spec keeps the triage-only default and
    # no paths: the widening is per-node, never global.
    assert {:ok, triage} = NodeSupervisor.node_config("sdlc/triage-only")
    assert triage.worker_kinds == [:triage]
    refute Map.has_key?(triage.target, :repo_path)
    refute Map.has_key?(triage.target, :evidence_dir)
    assert NodeSupervisor.node_metrics("sdlc/triage-only").envelope.worker_kinds == [:triage]

    assert :ok = NodeSupervisor.retire_node("sdlc/producing-sandbox")
    assert :ok = NodeSupervisor.retire_node("sdlc/triage-only")
  end
end
