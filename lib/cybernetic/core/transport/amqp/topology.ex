defmodule Cybernetic.Core.Transport.AMQP.Topology do
  @moduledoc """
  AMQP topology setup for Cybernetic framework.

  This module is the SINGLE declaration site for the AMQP topology
  (coupling #6 consolidation). The canonical addressing scheme for
  inter-system VSM traffic is `sN.<channel>` routing keys published
  on the `cyb.commands` exchange; each system's queue is bound with
  the `sN.#` pattern so every key for that system routes to it:

    * `cyb.s1.ops`     <- `cyb.commands`, `s1.#`
    * `cyb.s2.coord`   <- `cyb.commands`, `s2.#`
    * `cyb.s3.control` <- `cyb.commands`, `s3.#`
    * `cyb.s4.llm`     <- `cyb.commands`, `s4.#`
    * `cyb.s5.policy`  <- `cyb.commands`, `s5.#`

  No other module declares VSM queues or bindings: the AMQP
  Connection only connects, and the Publisher only publishes.

  Per-node bindings (Track E) are declared here too, at
  runtime: a bus-enabled node's work queue
  (`cyb.node.<slug>.work`, see
  `Cybernetic.VSM.Node.Bus`) is declared and bound through
  `ensure_node_topology/1` / `declare_node_topology/2` —
  dynamic in count, but still declared by this module and
  no other.
  """

  use GenServer
  require Logger
  alias AMQP.{Exchange, Queue}
  alias Cybernetic.Core.Transport.AMQP.Connection
  alias Cybernetic.VSM.Node.Bus

  # @exchanges attribute was unused - commented out for now
  # Static exchanges are managed in config/runtime.exs instead
  # @exchanges [
  #   # Core event bus for all systems
  #   {:events, :topic, durable: true, auto_delete: false},
  #
  #   # Telemetry data from all components
  #   {:telemetry, :topic, durable: true, auto_delete: false},
  #
  #   # MCP tool invocations and results
  #   {:mcp, :direct, durable: true, auto_delete: false},
  #
  #   # VSM inter-system communication
  #   {:vsm, :topic, durable: true, auto_delete: false},
  #
  #   # Priority messages (algedonic channel)
  #   {:priority, :direct, durable: true, auto_delete: false},
  #
  #   # Dead letter exchange for failed messages (use vsm.dlx to match existing)
  #   {:dlx, :fanout, durable: true, auto_delete: false},
  #   {"vsm.dlx", :fanout, durable: true, auto_delete: false}
  # ]

  @queues [
    # VSM system queues - the canonical addressing scheme (see
    # moduledoc). Argument profiles mirror the retired vsm.sN.*
    # queues they replace.
    {"cyb.s1.ops",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
       {"x-max-length", :long, 10_000},
       {"x-message-ttl", :long, 300_000},
       {"x-overflow", :longstr, "drop-head"}
     ]},
    {"cyb.s2.coord",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
       {"x-max-length", :long, 5000},
       {"x-message-ttl", :long, 600_000},
       {"x-single-active-consumer", :bool, true}
     ]},
    {"cyb.s3.control",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
       {"x-max-length", :long, 3000},
       {"x-max-priority", :byte, 10},
       {"x-message-ttl", :long, 900_000}
     ]},
    {"cyb.s4.llm",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
       {"x-max-length", :long, 20_000},
       {"x-message-ttl", :long, 3_600_000}
     ]},
    {"cyb.s5.policy",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
       {"x-max-length", :long, 1000},
       {"x-message-ttl", :long, 86_400_000}
     ]},

    # Telemetry aggregation
    {"telemetry.metrics", durable: true},
    {"telemetry.logs", durable: true},
    {"cyb.telemetry.q", durable: true},

    # Event processing
    {"events.stream", durable: true},

    # Priority/algedonic messages
    {"priority.alerts", durable: true, arguments: [{"x-priority", :byte, 10}]},

    # Dead letter queue
    {"dlq", durable: true},

    # Retry queue with TTL and dead-letter back to main exchange
    {"cyb.events.retry",
     durable: true,
     arguments: [
       {"x-dead-letter-exchange", :longstr, "cyb.events"},
       # 15 second retry delay
       {"x-message-ttl", :signedint, 15_000}
     ]},

    # Failed messages after max retries
    {"cyb.events.failed", durable: true}
  ]

  @bindings [
    # VSM bindings - canonical scheme: every sN.* key published on
    # cyb.commands routes to that system's queue
    {"cyb.commands", "cyb.s1.ops", "s1.#"},
    {"cyb.commands", "cyb.s2.coord", "s2.#"},
    {"cyb.commands", "cyb.s3.control", "s3.#"},
    {"cyb.commands", "cyb.s4.llm", "s4.#"},
    {"cyb.commands", "cyb.s5.policy", "s5.#"},

    # Telemetry bindings
    {"cyb.telemetry", "telemetry.metrics", "metrics.#"},
    {"cyb.telemetry", "telemetry.logs", "logs.#"},
    {"cyb.telemetry", "cyb.telemetry.q", "#"},

    # Event stream binding
    {"cyb.events", "events.stream", "#"},

    # Dead letter bindings
    {"vsm.dlx", "dlq", ""},

    # Retry queue binding to DLX
    {"vsm.dlx", "cyb.events.retry", "retry"}
  ]

  @doc """
  The queue declarations this module owns, as `{name, opts}` data.
  Exposed so the consolidated topology can be verified without a
  running broker.
  """
  @spec queues() :: [{String.t(), keyword()}]
  def queues, do: @queues

  @doc """
  The bindings this module owns, as `{exchange, queue, routing_key}`
  data. Exposed for broker-free verification (see `queues/0`).
  """
  @spec bindings() :: [{String.t(), String.t(), String.t()}]
  def bindings, do: @bindings

  # Per-node topology (Track E): the queue profile for a
  # node's work queue mirrors the S1 ops queue (dead-letter
  # to vsm.dlx, bounded, short TTL — a work item is a
  # trigger, not a record; the audit log is the record).
  @node_queue_opts [
    durable: true,
    arguments: [
      {"x-dead-letter-exchange", :longstr, "vsm.dlx"},
      {"x-max-length", :long, 10_000},
      {"x-message-ttl", :long, 300_000},
      {"x-overflow", :longstr, "drop-head"}
    ]
  ]

  @doc """
  The queue declaration for one node's work queue, as
  `{name, opts}` data (see `queues/0`).
  """
  @spec node_queue(String.t()) :: {String.t(), keyword()}
  def node_queue(node_id) do
    {Bus.work_queue(node_id), @node_queue_opts}
  end

  @doc """
  The bindings for one node, as `{exchange, queue,
  routing_key}` data: exactly one binding — the node's
  work key to its own queue. There is deliberately no
  binding toward any System 4 queue and no node-to-node
  binding (Child System 4 spec §7: no S4-to-S4 channel);
  a node's upward traffic is published, not bound, and
  rides the standing `s3.#` binding to the parent's S3
  queue.
  """
  @spec node_bindings(String.t()) :: [{String.t(), String.t(), String.t()}]
  def node_bindings(node_id) do
    [{Bus.exchange(), Bus.work_queue(node_id), Bus.work_routing_key(node_id)}]
  end

  @doc """
  Declare one node's work queue and binding on an open
  channel. Idempotent — AMQP queue/binding declaration
  already is — so a consumer may call it on every
  (re)connect.
  """
  @spec declare_node_topology(AMQP.Channel.t(), String.t()) :: :ok | {:error, term()}
  def declare_node_topology(channel, node_id) do
    {queue, opts} = node_queue(node_id)
    [{exchange, _queue, routing_key}] = node_bindings(node_id)

    case Queue.declare(channel, queue, opts) do
      {:ok, _info} -> Queue.bind(channel, queue, exchange, routing_key: routing_key)
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Ask the running Topology process to declare one node's
  queue and binding on its own channel — the runtime
  entry point node consumers use, so the declaration
  still happens inside this module (the single
  declaration site) even though nodes are dynamic.
  Returns `{:error, :topology_unavailable}` when the
  Topology process is not running or has no channel yet
  (AMQP disabled, broker down): the caller retries, and
  nothing about the node depends on the answer.
  """
  @spec ensure_node_topology(String.t()) :: :ok | {:error, :topology_unavailable}
  def ensure_node_topology(node_id) do
    GenServer.call(__MODULE__, {:ensure_node_topology, node_id})
  catch
    :exit, _ -> {:error, :topology_unavailable}
  end

  # GenServer callbacks

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @max_retries 10
  @retry_delay 500

  def init(_opts) do
    # Setup topology with retries since connection is async
    case get_channel_with_retry(@max_retries) do
      {:ok, channel} ->
        case setup(channel) do
          :ok -> {:ok, %{channel: channel}}
          error -> {:stop, error}
        end

      {:error, reason} ->
        Logger.warning(
          "Failed to get AMQP channel for topology setup after retries: #{inspect(reason)}"
        )

        # Schedule a delayed retry instead of failing
        Process.send_after(self(), :retry_setup, 5_000)
        {:ok, %{channel: nil}}
    end
  end

  def handle_call({:ensure_node_topology, node_id}, _from, %{channel: nil} = state) do
    {:reply, {:error, :topology_unavailable}, state}
  end

  def handle_call({:ensure_node_topology, node_id}, _from, %{channel: channel} = state) do
    case declare_node_topology(channel, node_id) do
      :ok -> {:reply, :ok, state}
      {:error, _reason} -> {:reply, {:error, :topology_unavailable}, state}
    end
  end

  def handle_info(:retry_setup, state) do
    case get_channel_with_retry(@max_retries) do
      {:ok, channel} ->
        case setup(channel) do
          :ok ->
            Logger.info("Topology setup completed on retry")
            {:noreply, %{state | channel: channel}}

          error ->
            Logger.error("Topology setup failed on retry: #{inspect(error)}")
            Process.send_after(self(), :retry_setup, 5_000)
            {:noreply, state}
        end

      {:error, _reason} ->
        Logger.warning("Still waiting for AMQP connection, will retry...")
        Process.send_after(self(), :retry_setup, 5_000)
        {:noreply, state}
    end
  end

  defp get_channel_with_retry(0), do: {:error, :max_retries_exceeded}

  defp get_channel_with_retry(retries_left) do
    case Connection.get_channel() do
      {:ok, channel} ->
        {:ok, channel}

      {:error, _reason} ->
        Process.sleep(@retry_delay)
        get_channel_with_retry(retries_left - 1)
    end
  end

  @doc """
  Set up the complete AMQP topology - legacy entry point
  """
  def declare(chan) do
    setup(chan)
  end

  @doc """
  Set up the complete AMQP topology
  """
  def setup(channel) do
    Logger.info("Setting up AMQP topology...")

    with :ok <- declare_exchanges(channel),
         :ok <- declare_queues(channel),
         :ok <- create_bindings(channel) do
      Logger.info("AMQP topology setup complete")
      :ok
    else
      {:error, reason} = error ->
        Logger.error("Failed to set up AMQP topology: #{inspect(reason)}")
        error
    end
  end

  @doc """
  Declare all exchanges using standardized config
  """
  def declare_exchanges(channel) do
    exchanges = Application.get_env(:cybernetic, :amqp)[:exchanges] || %{}

    # Exchange types - telemetry is fanout, rest are topic
    exchange_types = %{
      telemetry: :fanout,
      events: :topic,
      commands: :topic
    }

    Enum.reduce_while(exchanges, :ok, fn {key, exchange_name}, _acc ->
      type = Map.get(exchange_types, key, :topic)
      safe_declare_exchange(channel, exchange_name, type, key)
    end)
    |> handle_exchange_result(channel)
  end

  defp safe_declare_exchange(channel, name, type, key) do
    case Exchange.declare(channel, name, type, durable: true, auto_delete: false) do
      :ok ->
        Logger.debug("Declared exchange: #{key}=#{name} (#{type})")
        {:cont, :ok}

      {:error, {:resource_locked, _}} ->
        Logger.debug("Exchange already exists: #{name}")
        {:cont, :ok}

      {:error, reason} ->
        Logger.error("Failed to declare exchange #{key}=#{name}: #{inspect(reason)}")
        {:halt, {:error, reason}}
    end
  end

  defp handle_exchange_result(:ok, channel) do
    # Hardcoded special exchanges not in config
    special_exchanges = [
      {"vsm.dlx", :fanout}
    ]

    Enum.reduce_while(special_exchanges, :ok, fn {name, type}, _acc ->
      safe_declare_exchange(channel, name, type, name)
    end)
  end

  defp handle_exchange_result(error, _channel), do: error

  @doc """
  Declare all queues
  """
  def declare_queues(channel) do
    Enum.reduce_while(@queues, :ok, fn queue_spec, _acc ->
      {name, opts} =
        case queue_spec do
          {n, opts} -> {n, opts}
          n -> {n, []}
        end

      safe_declare_queue(channel, name, opts)
    end)
  end

  defp safe_declare_queue(channel, name, opts) do
    case Queue.declare(channel, name, opts) do
      {:ok, _} ->
        Logger.debug("Declared queue: #{name}")
        {:cont, :ok}

      {:error, {:resource_locked, _}} ->
        # Queue exists with different args, try passive declare
        case Queue.declare(channel, name, passive: true) do
          {:ok, _} ->
            Logger.debug("Queue already exists: #{name}")
            {:cont, :ok}

          _error ->
            Logger.warning("Queue exists with different args: #{name}")
            # Continue anyway since queue exists
            {:cont, :ok}
        end

      {:error, reason} = error ->
        Logger.error("Failed to declare queue #{name}: #{inspect(reason)}")
        {:halt, error}
    end
  end

  @doc """
  Create all bindings between exchanges and queues
  """
  def create_bindings(channel) do
    Enum.reduce_while(@bindings, :ok, fn {exchange, queue, routing_key}, _acc ->
      case Queue.bind(channel, queue, exchange, routing_key: routing_key) do
        :ok ->
          Logger.debug("Bound #{queue} to #{exchange} with key: #{routing_key}")
          {:cont, :ok}

        {:error, reason} = error ->
          Logger.error("Failed to bind #{queue} to #{exchange}: #{inspect(reason)}")
          {:halt, error}
      end
    end)
  end

  @doc """
  Get exchange name for a given component from config
  """
  def exchange_for(key) when is_atom(key) do
    exchanges = Application.get_env(:cybernetic, :amqp)[:exchanges] || %{}
    Map.get(exchanges, key, "cyb.events")
  end

  @doc """
  Get queue name for a VSM system
  """
  def queue_for_system(1), do: "cyb.s1.ops"
  def queue_for_system(2), do: "cyb.s2.coord"
  def queue_for_system(3), do: "cyb.s3.control"
  def queue_for_system(4), do: "cyb.s4.llm"
  def queue_for_system(5), do: "cyb.s5.policy"
  def queue_for_system(_), do: "events.stream"

  @doc """
  Get routing key for VSM system messages
  """
  def routing_key_for_system(system_num, action \\ "update") do
    "s#{system_num}.#{action}"
  end
end
