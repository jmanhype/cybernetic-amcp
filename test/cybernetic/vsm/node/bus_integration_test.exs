defmodule Cybernetic.VSM.Node.BusIntegrationTest do
  @moduledoc """
  Track E, hermetic integration: a bus-enabled SDLC node
  spawns with its bus consumer in its own tree; a work item
  delivered through the consumer (the same decode path a
  broker delivery takes) is drained by the workload's
  cycle and admitted exactly as an injected-feed item —
  same `:s1_task_accepted` and `:sdlc_triage` records. A
  node without the bus opt-in has no consumer and its
  cycle is unchanged. No broker is involved: the consumer
  idles its reconnect timer, and `BusConsumer.deliver/2`
  is the delivery seam.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Bus
  alias Cybernetic.VSM.Node.BusConsumer
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "bus_integration_test_#{suffix}")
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

  defp spawn_node(node_id, target_extra) do
    snapshot = %{demand: 0, quota_headroom: 0.9, items: []}

    target =
      Map.merge(
        %{repo: "test/bus", feed: fn -> {:ok, snapshot} end},
        target_extra
      )

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      target: target
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    config
  end

  # The wire body of a delivery, shaped exactly as the
  # AMQP Publisher emits it: the contract envelope under
  # "payload", security fields alongside.
  defp wire_body(node_id, item) do
    envelope =
      Bus.envelope(node_id, "vsm.s1.node.work_item", %{
        "node_id" => node_id,
        "item" => %{
          "id" => item.id,
          "kind" => to_string(item.kind),
          "number" => item.number,
          "age_days" => item.age_days,
          "labels" => item.labels
        }
      })

    Jason.encode!(%{"headers" => %{}, "payload" => envelope, "_nonce" => "test"})
  end

  test "a bus-delivered item is triaged by the node's cycle like a feed item" do
    node_id = "sdlc/bus-fed"
    spawn_node(node_id, %{bus: :amqp})

    consumer = NodeSupervisor.whereis(node_id, :bus)
    assert is_pid(consumer)

    item = %{id: "issue-bus-1", kind: :issue, number: 11, age_days: 40, labels: []}
    assert :ack = BusConsumer.deliver(consumer, wire_body(node_id, item))
    assert :reject = BusConsumer.deliver(consumer, "not json at all")
    assert :reject = BusConsumer.deliver(consumer, Jason.encode!(%{"payload" => %{}}))

    workload = NodeSupervisor.whereis(node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.new_items == 1
    assert report.admitted == 1
    assert report.denied == 0

    assert [_accepted] = audit_entries(:s1_task_accepted, node_id)
    assert [triage] = audit_entries(:sdlc_triage, node_id)
    assert triage["payload"]["item_id"] == "issue-bus-1"
    # age_days 40 > 30: the standing triage rule says :high.
    assert triage["payload"]["priority"] == "high"
    assert [_bus_record] = audit_entries(:node_bus_work_item, node_id)

    # The buffer drained: a second cycle sees nothing new.
    assert {:ok, second} = SDLC.run_cycle(workload)
    assert second.new_items == 0
  end

  test "without the opt-in there is no consumer and the cycle is the pre-bus cycle" do
    node_id = "sdlc/bus-less"
    spawn_node(node_id, %{})

    assert NodeSupervisor.whereis(node_id, :bus) == nil
    assert {:error, :bus_unavailable} = Bus.drain(node_id)

    workload = NodeSupervisor.whereis(node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.new_items == 0
    assert audit_entries(:node_bus_work_item, node_id) == []
  end
end
