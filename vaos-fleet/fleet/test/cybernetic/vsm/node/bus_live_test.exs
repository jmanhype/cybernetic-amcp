defmodule Cybernetic.VSM.Node.BusLiveTest do
  @moduledoc """
  Track E, live proof (tagged `:amqp_required` — excluded
  by default so the suite stays hermetic; run only with
  explicit operator approval via
  `mix test --include amqp_required` against a disposable
  broker): with a real RabbitMQ, a work item
  published over AMQP through `Bus.publish_work_item/3`
  (the real Publisher, the real Topology declarations) is
  consumed by the node's own bus consumer and triaged by
  the node's cycle; and the node's algedonic escalation,
  published over the bus, is observed on the parent's S3
  queue (`cyb.s3.control`) carrying the contract envelope
  and the node's attribution.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Core.Transport.AMQP.Publisher
  alias Cybernetic.Core.Transport.AMQP.Topology
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Transport.AMQP.Connection
  alias Cybernetic.VSM.Node.Bus
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag :amqp_required
  @moduletag timeout: 180_000

  @node_id "sdlc/bus-live"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "bus_live_test_#{suffix}")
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

    # The real AMQP stack, in the application's own order:
    # connection, topology (the single declaration site),
    # publisher. The URL comes from AMQP_URL; the rest of
    # the :amqp env (the exchange map Topology declares
    # from) is the runtime config's, merged — not replaced.
    amqp_config = Application.get_env(:cybernetic, :amqp, [])

    Application.put_env(
      :cybernetic,
      :amqp,
      Keyword.merge(amqp_config,
        url: System.get_env("AMQP_URL", "amqp://guest:guest@localhost:5672"),
        enabled: true
      )
    )

    start_supervised!(Connection)
    start_supervised!(Topology)
    start_supervised!(Publisher)
    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)

    assert eventually(fn -> match?({:ok, _chan}, Connection.get_channel()) end),
           "AMQP connection never came up"

    :ok
  end

  defp eventually(fun, timeout \\ 30_000) do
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
        Process.sleep(100)
        do_eventually(fun, deadline)
    end
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  test "work arrives over the bus and is triaged; the escalation is seen on the parent S3 queue" do
    snapshot = %{demand: 0, quota_headroom: 0.9, items: []}

    config = %Config{
      node_id: @node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{@node_id}",
      target: %{repo: "test/bus-live", feed: fn -> {:ok, snapshot} end, bus: :amqp}
    }

    assert {:ok, _pid, @node_id} = NodeSupervisor.spawn_node(config)
    assert is_pid(NodeSupervisor.whereis(@node_id, :bus))

    # The consumer connects, Topology declares the node's
    # queue, and the subscription lands.
    assert eventually(fn -> Bus.drain(@node_id) == {:ok, []} end)

    item = %{id: "issue-live-1", kind: :issue, number: 21, age_days: 2, labels: ["bug"]}

    # The test env's configured transport is InMemory; the
    # live proof names the real AMQP transport explicitly.
    assert :ok = Bus.publish_work_item(config, item, transport: Cybernetic.Transport.AMQP)

    # Wait until the delivery has been consumed + buffered
    # (the consumer's audit record is the observable trace),
    # then let the cycle drain it.
    assert eventually(fn -> audit_entries(:node_bus_work_item, @node_id) != [] end),
           "bus delivery was never consumed"

    workload = NodeSupervisor.whereis(@node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.new_items == 1
    assert report.admitted == 1

    assert [triage] = audit_entries(:sdlc_triage, @node_id)
    assert triage["payload"]["item_id"] == "issue-live-1"
    assert triage["payload"]["priority"] == "high"

    # The escalation: published over the bus, observed by
    # a raw pull from the parent's S3 queue.
    {:ok, channel} = Connection.get_channel()
    {:ok, _} = AMQP.Queue.declare(channel, "cyb.s3.control", passive: true)
    drain_queue(channel, "cyb.s3.control")

    assert :ok =
             Bus.publish_algedonic(
               config,
               %{
                 kind: :planted_pain,
                 intensity: 7,
                 signal_id: "sig_bus_live_planted"
               },
               transport: Cybernetic.Transport.AMQP
             )

    assert eventually(fn -> parent_s3_saw_escalation?(channel) end),
           "the node's escalation never appeared on cyb.s3.control"
  end

  defp drain_queue(channel, queue) do
    case AMQP.Basic.get(channel, queue) do
      {:ok, _payload, _meta} -> drain_queue(channel, queue)
      {:empty, _meta} -> :ok
    end
  end

  defp parent_s3_saw_escalation?(channel) do
    case AMQP.Basic.get(channel, "cyb.s3.control") do
      {:ok, payload, _meta} ->
        case Jason.decode(payload) do
          # Publisher wrapper: the contract envelope rides
          # under "payload"; the algedonic payload rides
          # under the envelope's own "payload".
          {:ok, %{"payload" => %{"payload" => inner}}} ->
            inner["node_id"] == @node_id and
              inner["signal_id"] == "sig_bus_live_planted" and
              inner["type"] == "algedonic.pain"

          _other ->
            parent_s3_saw_escalation?(channel)
        end

      {:empty, _meta} ->
        false
    end
  end
end
