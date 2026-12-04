defmodule Cybernetic.VSM.Node.ProposalsTest do
  @moduledoc """
  Step 4 of the node foundation: meta-recursion as
  proposals. Parent S4 proposes spawn/retire against the
  fleet's DynamicSupervisor; only the parent path settles,
  and only through the existing seams. Proven here:

  - a proposal by itself changes nothing in the fleet;
  - the proposer cannot settle (:parent_s4 is refused as a
    settler, and the refusal is recorded);
  - an approved spawn lands through spawn_node (grant
    validation + Lifecycle) with its config intact;
  - an approved retirement lands through kill_child with
    cause :policy_directive, visible in the audit record;
  - a proposal settles exactly once;
  - evaluate/0 applies the standing R1/R2 policy over the
    recorded state and is idempotent.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Proposals
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered by
    # the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "proposals_test_#{suffix}")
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
    start_supervised!(Proposals)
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

  defp audit_entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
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

  test "a spawn proposal spawns nothing until the parent path settles it" do
    feed = scripted_feed([snap(0)])
    assert {:ok, proposal_id} = Proposals.propose_spawn(config("sdlc/proposed", feed))

    # Proposed is not spawned.
    assert NodeSupervisor.list_nodes() == []
    assert [open] = Proposals.list_proposals()
    assert open.status == :proposed
    assert eventually(fn -> length(audit_entries("s4_spawn_proposal")) == 1 end)

    # The proposer cannot settle its own proposal.
    assert {:error, :invalid_settler} = Proposals.settle(proposal_id, :approve, :parent_s4)
    assert NodeSupervisor.list_nodes() == []
    assert eventually(fn -> length(audit_entries("s4_proposal_settlement_rejected")) == 1 end)

    # The parent path settles: the node lands, config intact.
    assert {:ok, :approved} = Proposals.settle(proposal_id, :approve, :operator)
    assert [%{id: "sdlc/proposed"}] = NodeSupervisor.list_nodes()
    assert {:ok, spawned_config} = NodeSupervisor.node_config("sdlc/proposed")
    assert spawned_config.purpose == "sdlc:sdlc/proposed"

    # Exactly once.
    assert {:error, :already_settled} = Proposals.settle(proposal_id, :approve, :parent_s5)

    assert eventually(fn -> length(audit_entries("s4_proposal_settled")) == 1 end)
    settled = audit_entries("s4_proposal_settled")
    assert hd(settled)["payload"]["outcome"] == "approved"
    assert hd(settled)["payload"]["settler"] == "operator"

    assert :ok = NodeSupervisor.retire_node("sdlc/proposed")
  end

  test "retire proposals: refusal retires nothing; approval retires via :policy_directive" do
    feed = scripted_feed([snap(0)])
    {:ok, _pid, _} = NodeSupervisor.spawn_node(config("sdlc/doomed-by-policy", feed))

    assert {:ok, refused_id} = Proposals.propose_retire("sdlc/doomed-by-policy", :rotation)
    assert {:ok, :refused} = Proposals.settle(refused_id, :refuse, :parent_s3)
    assert NodeSupervisor.whereis("sdlc/doomed-by-policy", :root)

    assert {:ok, approved_id} = Proposals.propose_retire("sdlc/doomed-by-policy", :rotation)
    assert {:ok, :approved} = Proposals.settle(approved_id, :approve, :parent_s5)

    assert eventually(fn -> is_nil(NodeSupervisor.whereis("sdlc/doomed-by-policy", :root)) end)

    assert eventually(fn ->
             audit_entries("child_terminated_confirmed")
             |> Enum.count(&(&1["payload"]["child_id"] == "sdlc/doomed-by-policy"))
             |> Kernel.==(1)
           end)

    confirmed =
      audit_entries("child_terminated_confirmed")
      |> Enum.filter(&(&1["payload"]["child_id"] == "sdlc/doomed-by-policy"))

    assert hd(confirmed)["payload"]["cause"] == "policy_directive"
  end

  test "evaluate: R1 proposes a sibling for a twice-amended node, idempotently" do
    # Demands 1 -> 5 -> 5 across three cycles: cycles 2 and 3
    # both settle as amendment proposals.
    feed = scripted_feed([snap(1), snap(1), snap(5), snap(5), snap(5), snap(5)])
    {:ok, _pid, _} = NodeSupervisor.spawn_node(config("sdlc/hot", feed, %{workers: 3}))
    workload = NodeSupervisor.whereis("sdlc/hot", :workload)

    for _ <- 1..3, do: SDLC.run_cycle(workload)
    assert eventually(fn -> length(audit_entries("s4_amendment_proposal")) == 2 end)

    assert {:ok, [proposal]} = Proposals.evaluate()
    assert proposal.kind == :spawn
    assert proposal.body.config.node_id == "sdlc/hot/sibling"
    # Budgets carry the latest amendment ask (cycle 3's
    # forecast predicted 7 against history [1, 5, 5]).
    assert proposal.body.config.s3_budgets.workers == 7

    # Idempotent over an unchanged record.
    assert {:ok, []} = Proposals.evaluate()

    # And the proposed sibling can actually be settled live.
    assert {:ok, :approved} = Proposals.settle(proposal.id, :approve, :parent_s3)
    assert NodeSupervisor.whereis("sdlc/hot/sibling", :root)

    assert :ok = NodeSupervisor.retire_node("sdlc/hot")
    assert :ok = NodeSupervisor.retire_node("sdlc/hot/sibling")
  end

  test "evaluate: R2 proposes retiring a node idle across its last three forecasts" do
    feed = scripted_feed([snap(0)])
    {:ok, _pid, _} = NodeSupervisor.spawn_node(config("sdlc/idle", feed))
    workload = NodeSupervisor.whereis("sdlc/idle", :workload)

    for _ <- 1..3, do: SDLC.run_cycle(workload)

    assert {:ok, [proposal]} = Proposals.evaluate()
    assert proposal.kind == :retire
    assert proposal.body.node_id == "sdlc/idle"
    assert proposal.body.reason == :idle

    assert {:ok, []} = Proposals.evaluate()

    assert {:ok, :approved} = Proposals.settle(proposal.id, :approve, :operator)
    assert eventually(fn -> is_nil(NodeSupervisor.whereis("sdlc/idle", :root)) end)
  end
end
