defmodule Cybernetic.VSM.Node.BusConsumer do
  @moduledoc """
  The receiving end of a node's AMQP bindings
  (`Cybernetic.VSM.Node.Bus`): one consumer per bus-enabled
  node, started by the node's own supervisor
  (`Cybernetic.VSM.Recursive.ChildVSM`) under the registry
  name `{:via, Registry, {Cybernetic.VSM.Registry,
  {node_id, :bus}}}`.

  It consumes the node's work queue — declared for it by
  `Cybernetic.Core.Transport.AMQP.Topology`, the single
  declaration site — and buffers decoded items in arrival
  order. The node's workload drains the buffer inside its
  cycle (`Bus.drain/1`, called from the workload's snapshot
  fetch), so a bus-delivered item reaches the cycle exactly
  as an injected-feed item does: same snapshot, same dedup
  by id, same ChildS3 admission valve, same audit records.

  Broker behaviour mirrors the parent's VSM consumer
  (`Cybernetic.VSM.AMQPConsumer`): connect through the
  shared AMQP Connection, ack after the item is buffered,
  reject undecodable or invalid deliveries without
  requeue (they dead-letter), and retry the connection on
  a 5-second timer when the channel is unavailable — the
  consumer idles, it never crash-loops the node's
  `:one_for_all` tree over a missing broker.

  The decode step is a public function,
  `decode_delivery/1`, so the delivery → item routing is
  testable without a broker, and `deliver/2` feeds a raw
  wire payload through the same path the AMQP handler
  uses — the hermetic seam the test suite drives.
  """

  use GenServer
  require Logger

  alias AMQP.Basic
  alias Cybernetic.Core.Transport.AMQP.Topology
  alias Cybernetic.Transport.AMQP.Connection
  alias Cybernetic.VSM.Node.Bus

  @reconnect_delay_ms 5_000

  # Client API

  @doc """
  Child specification: one consumer per node, restarted
  with the node's tree.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :node_id)},
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc """
  Start the consumer for one node. Required options:
  `:node_id` and `:name` (the node's `:bus` via tuple).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Take every buffered item, in arrival order, clearing the
  buffer. Called by `Cybernetic.VSM.Node.Bus.drain/1` from
  the node's workload inside its cycle.
  """
  @spec drain(GenServer.server()) :: [map()]
  def drain(server), do: GenServer.call(server, :drain)

  @doc """
  Feed one raw wire payload (the JSON body of an AMQP
  delivery) through the consumer's decode-and-buffer path,
  exactly as a broker delivery is handled, minus the
  ack. Returns `:ack` when an item was buffered and
  `:reject` when the payload was undecodable or carried
  no valid work item. This is the seam hermetic tests and
  in-process relays drive; production deliveries arrive
  through the AMQP handler below.
  """
  @spec deliver(GenServer.server(), binary()) :: :ack | :reject
  def deliver(server, payload) when is_binary(payload) do
    GenServer.call(server, {:deliver, payload})
  end

  @doc """
  Decode one raw wire payload into a feed-shaped item.

  The wire body is the publisher's secured envelope: the
  contract envelope (`Cybernetic.VSM.Node.Bus.envelope/3`)
  rides under the `"payload"` key, and the item rides in
  the envelope's payload under `"item"`. Returns
  `{:ok, item}`, `{:error, :undecodable}` for a body that
  is not JSON, or `{:error, :invalid_work_item}` for JSON
  that carries no valid item (see `Bus.decode_work_item/1`
  — only whitelisted fields cross, so a delivery can
  never smuggle arbitrary keys into a cycle).
  """
  @spec decode_delivery(binary()) ::
          {:ok, map()} | {:error, :undecodable | :invalid_work_item}
  def decode_delivery(payload) when is_binary(payload) do
    case Jason.decode(payload) do
      {:ok, decoded} -> Bus.decode_work_item(contract_payload(decoded))
      {:error, _reason} -> {:error, :undecodable}
    end
  end

  # Two wrappers stand between the wire and the item: the
  # publisher's secured body (%{"headers" => _, "payload"
  # => envelope, ...}) and the contract envelope itself
  # (%{"type" => _, "payload" => payload}). Strip both,
  # keyed on their distinguishing fields; a body that is
  # already the envelope's payload passes through.
  defp contract_payload(%{"headers" => _headers, "payload" => envelope})
       when is_map(envelope),
       do: contract_payload(envelope)

  defp contract_payload(%{"type" => _type, "payload" => payload})
       when is_map(payload),
       do: payload

  defp contract_payload(decoded) when is_map(decoded), do: decoded
  defp contract_payload(_other), do: %{}

  # Server

  @impl true
  def init(opts) do
    state = %{
      node_id: Keyword.fetch!(opts, :node_id),
      channel: nil,
      consumer_tag: nil,
      buffer: :queue.new()
    }

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state), do: connect(state)

  @impl true
  def handle_info(:connect, state), do: connect(state)

  def handle_info({:basic_deliver, payload, meta}, state) do
    case decode_delivery(payload) do
      {:ok, item} ->
        Basic.ack(state.channel, meta.delivery_tag)
        {:noreply, buffer(state, item)}

      {:error, reason} ->
        Logger.warning("Node bus consumer for #{state.node_id}: rejecting delivery (#{reason})")

        Basic.reject(state.channel, meta.delivery_tag, requeue: false)
        {:noreply, state}
    end
  end

  def handle_info({:basic_consume_ok, %{consumer_tag: tag}}, state) do
    Logger.debug("Node bus consumer for #{state.node_id} registered: #{tag}")
    {:noreply, %{state | consumer_tag: tag}}
  end

  def handle_info({:basic_cancel, _meta}, state) do
    Logger.warning("Node bus consumer for #{state.node_id} cancelled by broker")
    {:noreply, schedule_reconnect(%{state | channel: nil, consumer_tag: nil})}
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state) do
    {:noreply, schedule_reconnect(%{state | channel: nil, consumer_tag: nil})}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:drain, _from, state) do
    items = :queue.to_list(state.buffer)
    {:reply, items, %{state | buffer: :queue.new()}}
  end

  def handle_call({:deliver, payload}, _from, state) do
    case decode_delivery(payload) do
      {:ok, item} -> {:reply, :ack, buffer(state, item)}
      {:error, _reason} -> {:reply, :reject, state}
    end
  end

  # Buffer one decoded item and leave its trace in the
  # node's audit record, beside the records an injected
  # feed's items produce. Best-effort: the audit log is not
  # this consumer's supervisor concern.
  defp buffer(state, item) do
    if Process.whereis(Cybernetic.Audit.Log) do
      Cybernetic.Audit.Log.record(:node_bus_work_item, %{
        node_id: state.node_id,
        item_id: item[:id]
      })
    end

    %{state | buffer: :queue.in(item, state.buffer)}
  end

  defp connect(state) do
    with :ok <- Topology.ensure_node_topology(state.node_id),
         {:ok, channel} <- get_channel(),
         {:ok, consumer_tag} <- Basic.consume(channel, Bus.work_queue(state.node_id)) do
      Process.monitor(channel.conn.pid)

      Logger.info(
        "Node bus consumer for #{state.node_id} consuming #{Bus.work_queue(state.node_id)}"
      )

      {:noreply, %{state | channel: channel, consumer_tag: consumer_tag}}
    else
      {:error, reason} ->
        Logger.debug(
          "Node bus consumer for #{state.node_id} not connected (#{inspect(reason)}); retrying"
        )

        {:noreply, schedule_reconnect(state)}
    end
  end

  # The shared Connection process exists only when AMQP is
  # enabled; its absence is a retry, never a crash.
  defp get_channel do
    Connection.get_channel()
  catch
    :exit, _ -> {:error, :connection_unavailable}
  end

  defp schedule_reconnect(state) do
    Process.send_after(self(), :connect, @reconnect_delay_ms)
    state
  end
end
