defmodule Cybernetic.Archeology.DynamicCollector do
  @moduledoc """
  Ephemeral dynamic trace collector for runtime execution flow analysis.

  This module captures execution traces using :telemetry events to identify
  dynamic dispatch patterns and dependencies that static analysis cannot detect.

  ## Overview

  The collector spans from HTTP/AMQP entry points through VSM message handlers
  and internal service bridges, correlating disjoint events via trace IDs.

  ## Architecture

  * **GenServer**: Manages trace collection lifecycle
  * **ETS Table**: In-memory span buffering (type: :bag for multiple spans per trace_id)
  * **Trace ID Correlation**: Groups spans by trace_id from OpenTelemetry context
  * **LRU Eviction**: Maintains max trace count to prevent memory exhaustion

  ## Usage

  Start the collector:

      {:ok, pid} = DynamicCollector.start_link()

  Collect traces:

      # Generate some traffic...
      DynamicCollector.get_traces()
      #=> [%{trace_id: "abc123", spans: [...], ...}]

  Stop and export:

      DynamicCollector.stop_and_export("dynamic-traces.json")

  ## Data Format

  Spans are stored with the following structure:

      %{
        trace_id: "trace_id_from_context_or_generated",
        span_id: "unique_span_id",
        parent_span_id: "parent_span_id_or_nil",
        module: "Elixir.Cybernetic.VSM.System1.MessageHandler",
        function: "handle_message",
        arity: 3,
        file: "lib/cybernetic/vsm/system1/message_handler.ex",
        line: 11,
        timestamp: System.system_time(:microsecond),
        duration_us: 1234,
        metadata: %{
          operation: "operation",
          system: :s1,
          entry_point_type: :amqp
        }
      }

  ## Memory Management

  * Max traces: 1000 (configurable via `:max_traces` option)
  * ETS table: In-memory only, ephemeral
  * Auto-eviction: LRU when limit reached

  ## Example

      # Start collector
      {:ok, pid} = DynamicCollector.start_link(max_traces: 500)

      # Generate synthetic traffic (HTTP + AMQP)
      Cybernetic.Archeology.TrafficGenerator.generate_http()
      Cybernetic.Archeology.TrafficGenerator.generate_amqp()

      # Export traces to JSON
      DynamicCollector.export_traces("dynamic-traces.json")

      # Stop collector
      DynamicCollector.stop()

  """
  use GenServer
  require Logger

  @default_max_traces 1000
  @table_name :dynamic_traces

  defstruct [
    :trace_table,
    :active_traces,
    :max_traces,
    :handlers,
    :pending,
    :pending_seq,
    :collector_name
  ]

  # Client API

  @doc """
  Start the DynamicCollector GenServer.

  ## Options

  * `:max_traces` - Maximum number of traces to store (default: 1000)
  * `:name` - Registered name for the GenServer (default: __MODULE__)

  Note: telemetry handlers bind to the name passed here, but the
  zero-arity client API (`stop/0`, `get_traces/0`, `export_traces/1`,
  `attach_handler/2`) always addresses the default name
  (`__MODULE__`). A collector started under a custom `:name` must be
  driven through `GenServer` calls to that name directly.

  ## Example

      {:ok, pid} = DynamicCollector.start_link(max_traces: 500)
  """
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Stop the collector.
  """
  def stop do
    GenServer.stop(__MODULE__)
  end

  @doc """
  Get all collected traces grouped by trace_id.

  ## Returns

  List of trace maps with grouped spans:

      [
        %{
          trace_id: "abc123",
          entry_point: %{type: :amqp, module: "...", function: "..."},
          spans: [%{span_id: "...", module: "...", function: "...", ...}],
          span_count: 5
        },
        ...
      ]

  """
  def get_traces do
    GenServer.call(__MODULE__, :get_traces)
  end

  @doc """
  Export traces to JSON file.

  ## Options

  * `:output` - Output file path (default: "dynamic-traces.json")

  ## Returns

  `:ok` on success, `{:error, reason}` on failure.

  """
  def export_traces(output \\ "dynamic-traces.json") do
    GenServer.call(__MODULE__, {:export, output})
  end

  @doc """
  Stop collector and export traces to JSON file.

  ## Options

  * `:output` - Output file path (default: "dynamic-traces.json")

  ## Returns

  `:ok` on success, `{:error, reason}` on failure.

  """
  def stop_and_export(output \\ "dynamic-traces.json") do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) ->
        ref = Process.monitor(pid)
        result = GenServer.call(__MODULE__, {:stop_and_export, output}, :infinity)

        # The server replies before it stops; wait for the process to
        # actually terminate so callers can rely on it being stopped
        # (and its telemetry handlers detached) when this returns.
        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          5_000 -> :ok
        end

        result

      _ ->
        GenServer.call(__MODULE__, {:stop_and_export, output}, :infinity)
    end
  end

  @doc """
  Attach a custom telemetry event handler.

  Custom handlers are owned by the collector: they are detached when
  the collector terminates (see `terminate/2`).

  ## Parameters

  * `event_name` - Telemetry event name (e.g., `[:my_app, :custom_event]`)
  * `handler_fun` - Function of arity 4: `(event_name, measurements, metadata, config) -> :ok`

  ## Example

      DynamicCollector.attach_handler(
        [:my_app, :custom_event],
        &MyModule.handle_event/4
      )
  """
  def attach_handler(event_name, handler_fun) when is_function(handler_fun, 4) do
    GenServer.call(__MODULE__, {:attach_handler, event_name, handler_fun})
  end

  # Server Callbacks

  @impl true
  def init(opts) do
    max_traces = Keyword.get(opts, :max_traces, @default_max_traces)
    collector_name = Keyword.get(opts, :name, __MODULE__)

    # Create ETS table for span buffering (bag type allows multiple spans per trace_id)
    trace_table = :ets.new(@table_name, [:named_table, :public, :bag])

    # Attach to span telemetry events. Attach results are handled per
    # the lifecycle contract: {:error, :already_exists} is benign (a
    # handler persisted from a previous incarnation under the same
    # registered name already delivers to this name); any other error
    # is logged and the collector starts degraded.
    attach_span_handlers(collector_name)

    state = %__MODULE__{
      trace_table: trace_table,
      active_traces: %{},
      max_traces: max_traces,
      handlers: %{},
      pending: %{},
      pending_seq: 0,
      collector_name: collector_name
    }

    Logger.info(
      "Dynamic trace collector started: max_traces=#{max_traces}, table=#{inspect(trace_table)}"
    )

    {:ok, state}
  end

  @impl true
  def terminate(_reason, state) do
    # Detach every handler this collector owns: the span attach_many
    # handler, the three converted-event handlers, and every custom
    # handler attached via attach_handler/2. A killed collector runs
    # no terminate/2; its handlers persist and are adopted by the
    # next incarnation under the same registered name.
    :telemetry.detach({:dynamic_tracer, :span})

    Enum.each([:amqp_publish, :amqp_consume, :phoenix_request], fn type ->
      :telemetry.detach({:dynamic_tracer, type})
    end)

    Enum.each(state.handlers, fn {handler_id, _} ->
      :telemetry.detach(handler_id)
    end)

    :ok
  end

  @impl true
  def handle_call(:get_traces, _from, state) do
    traces = build_trace_list(state)
    {:reply, traces, state}
  end

  @impl true
  def handle_call({:export, output}, _from, state) do
    result = do_export(state, output)
    {:reply, result, state}
  end

  @impl true
  def handle_call({:stop_and_export, output}, from, state) do
    # Export first
    result = do_export(state, output)

    # Then stop
    GenServer.reply(from, result)
    {:stop, :normal, state}
  end

  @impl true
  def handle_call({:attach_handler, event_name, handler_fun}, _from, state) do
    handler_id = {:custom, event_name}

    case :telemetry.attach(handler_id, event_name, handler_fun, nil) do
      :ok ->
        new_handlers = Map.put(state.handlers, handler_id, {event_name, handler_fun})
        {:reply, :ok, %{state | handlers: new_handlers}}

      {:error, reason} ->
        Logger.error("Failed to attach handler to #{inspect(event_name)}: #{inspect(reason)}")
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info({:span_event, span_data}, state) do
    {:noreply, store_span(state, span_data)}
  end

  @impl true
  def handle_info({:span_start, ctx, start_record}, state) do
    pending = Map.put(state.pending, ctx, {state.pending_seq, start_record})

    state = %{state | pending: pending, pending_seq: state.pending_seq + 1}

    {:noreply, maybe_evict_pending(state)}
  end

  @impl true
  def handle_info({:span_complete, ctx, _kind, measurements, event_metadata}, state) do
    {entry, pending} = Map.pop(state.pending, ctx)
    state = %{state | pending: pending}

    span = build_completed_span(entry, measurements, event_metadata)

    {:noreply, store_span(state, span)}
  end

  @impl true
  def handle_info(_message, state) do
    {:noreply, state}
  end

  # Private Functions

  defp store_span(state, span_data) do
    # Store span in ETS table
    :ets.insert(state.trace_table, {span_data.trace_id, span_data})

    # Update active traces with LRU timestamp
    new_active_traces =
      Map.put(state.active_traces, span_data.trace_id, System.system_time(:millisecond))

    # Check if we need to evict old traces
    maybe_evict_traces(%{state | active_traces: new_active_traces})
  end

  # Pending spans (started, not yet completed) are capped at
  # max_traces entries, oldest first dropped. A completion that then
  # finds no pending entry takes the degraded path in
  # build_completed_span/3.
  defp maybe_evict_pending(state) do
    if map_size(state.pending) > state.max_traces do
      evict_count = map_size(state.pending) - state.max_traces

      evicted_keys =
        state.pending
        |> Enum.sort_by(fn {_ctx, {seq, _record}} -> seq end)
        |> Enum.take(evict_count)
        |> Enum.map(fn {ctx, _} -> ctx end)

      Logger.debug("Evicted #{evict_count} pending spans (cap #{state.max_traces})")

      %{state | pending: Map.drop(state.pending, evicted_keys)}
    else
      state
    end
  end

  defp build_completed_span({_seq, start}, measurements, event_metadata) do
    # Start metadata merged under the completion event's metadata
    # (event wins on conflict). For :exception events the event
    # metadata already contains the start metadata plus
    # kind/reason/stacktrace, so the merge is lossless either way.
    metadata =
      start.metadata
      |> Map.merge(event_metadata)
      |> sanitise_metadata()

    %{
      trace_id: start.trace_id,
      span_id: start.span_id,
      parent_span_id: start.parent_span_id,
      module: start.module,
      function: start.function,
      arity: start.arity,
      file: start.file,
      line: start.line,
      timestamp: start.timestamp_us,
      duration_us: duration_us(measurements),
      metadata: metadata
    }
  end

  defp build_completed_span(nil, measurements, event_metadata) do
    # Degraded path: no pending start entry (pending dropped under
    # the cap, or the collector restarted mid-span). Record the span
    # from the completion event alone rather than dropping it.
    Logger.debug(
      "DynamicCollector: span completion without a pending start; recording degraded span"
    )

    {module, function, arity, file, line} =
      case Map.get(event_metadata, :caller_info) do
        {mod, fun, ar, file, line} -> {mod, fun, ar, file, line}
        _ -> {"unknown", "unknown", 0, "unknown", 0}
      end

    duration = duration_us(measurements)

    %{
      trace_id: get_trace_id(event_metadata),
      span_id: generate_span_id(),
      parent_span_id: get_parent_span_id(event_metadata),
      module: module,
      function: function,
      arity: arity,
      file: file,
      line: line,
      timestamp: System.system_time(:microsecond) - duration,
      duration_us: duration,
      metadata: sanitise_metadata(event_metadata)
    }
  end

  defp duration_us(measurements) do
    case Map.get(measurements, :duration) do
      duration when is_integer(duration) ->
        System.convert_time_unit(duration, :native, :microsecond)

      _ ->
        0
    end
  end

  # Gate 4 metadata policy: stored span metadata must survive
  # Jason.encode!/1 in do_export/2. :stacktrace is dropped (unbounded,
  # tuple-bearing); :telemetry_span_context is dropped (it is the
  # pairing key, consumed by the collector, and its make_ref() value
  # is not JSON-encodable); an exception :reason becomes a bounded
  # string; every remaining value passes the json_safe/1 walk.
  defp sanitise_metadata(metadata) do
    metadata
    |> Map.delete(:stacktrace)
    |> Map.delete(:telemetry_span_context)
    |> sanitise_reason()
    |> Map.new(fn {key, value} -> {json_safe_key(key), json_safe(value)} end)
  end

  defp sanitise_reason(metadata) do
    case Map.fetch(metadata, :reason) do
      {:ok, reason} -> Map.put(metadata, :reason, reason |> inspect() |> truncate_string())
      :error -> metadata
    end
  end

  defp json_safe(value)
       when is_binary(value) or is_number(value) or is_boolean(value) or is_atom(value),
       do: value

  defp json_safe(value) when is_map(value) do
    Map.new(value, fn {key, val} -> {json_safe_key(key), json_safe(val)} end)
  end

  defp json_safe(value) when is_list(value), do: Enum.map(value, &json_safe/1)

  defp json_safe(value), do: value |> inspect() |> truncate_string()

  defp json_safe_key(key) when is_atom(key) or is_binary(key) or is_number(key), do: key
  defp json_safe_key(key), do: key |> inspect() |> truncate_string()

  defp truncate_string(string) when byte_size(string) <= 200, do: string
  defp truncate_string(string), do: String.slice(string, 0, 200)

  defp attach_span_handlers(collector_name) do
    # :telemetry.span/3 emits <prefix> ++ [:start | :stop | :exception];
    # the bare prefix is never emitted. Attach to the three real
    # events and pair start -> completion on the per-call
    # telemetry_span_context (see handle_span_event/4).
    span_events = [
      [:cybernetic, :archeology, :span, :start],
      [:cybernetic, :archeology, :span, :stop],
      [:cybernetic, :archeology, :span, :exception]
    ]

    handle_attach_result(
      :telemetry.attach_many(
        {:dynamic_tracer, :span},
        span_events,
        &__MODULE__.handle_span_event/4,
        collector_name
      ),
      "span events"
    )

    # Also attach to existing telemetry events we want to capture
    # These will be converted to spans
    existing_events = [
      {[:cyb, :amqp, :publish], :amqp_publish},
      {[:cyb, :amqp, :consume], :amqp_consume},
      {[:cybernetic, :edge, :endpoint, :stop], :phoenix_request}
    ]

    Enum.each(existing_events, fn {event_name, type} ->
      handle_attach_result(
        :telemetry.attach(
          {:dynamic_tracer, type},
          event_name,
          &__MODULE__.handle_telemetry_event/4,
          {type, collector_name}
        ),
        inspect(event_name)
      )
    end)

    Logger.debug("Attached dynamic tracer to telemetry events")
  end

  defp handle_attach_result(:ok, _what), do: :ok

  defp handle_attach_result({:error, :already_exists}, what) do
    # Benign by design: telemetry handlers are global and survive a
    # killed collector; a persisted handler with the same fun and
    # config already delivers to this collector's registered name.
    Logger.debug("DynamicCollector: handler for #{what} already exists; adopting it")
    :ok
  end

  defp handle_attach_result({:error, reason}, what) do
    Logger.error(
      "DynamicCollector: failed to attach handler for #{what}: #{inspect(reason)}; collector starting degraded"
    )

    {:error, reason}
  end

  # Deliver a message to the collector process registered under
  # `name`. The pid is resolved at delivery time; if no collector is
  # registered the message is dropped. Handlers run synchronously in
  # the emitting process, so this never raises into a producer: no
  # send to an unregistered atom is ever attempted, and a message to
  # a pid that dies mid-flight is dropped by the VM.
  defp deliver(name, message) when is_atom(name) do
    case Process.whereis(name) do
      pid when is_pid(pid) -> send(pid, message)
      _ -> :ok
    end
  end

  defp deliver(_name, _message), do: :ok

  @doc false
  def handle_span_event(event, measurements, metadata, collector_name) do
    ctx = Map.get(metadata, :telemetry_span_context)

    case List.last(event) do
      :start ->
        # Resolve ids and caller attribution here, in the producer
        # process, where the OTEL context and the caller's stack
        # live. The span is recorded once, at completion.
        {module, function, arity, file, line} = get_caller_info(metadata)

        start_record = %{
          trace_id: get_trace_id(metadata),
          span_id: generate_span_id(),
          parent_span_id: get_parent_span_id(metadata),
          module: module,
          function: function,
          arity: arity,
          file: file,
          line: line,
          timestamp_us:
            System.convert_time_unit(
              Map.get(measurements, :system_time, System.system_time(:native)),
              :native,
              :microsecond
            ),
          metadata: metadata
        }

        deliver(collector_name, {:span_start, ctx, start_record})

      kind when kind in [:stop, :exception] ->
        deliver(collector_name, {:span_complete, ctx, kind, measurements, metadata})
    end

    :ok
  end

  @doc false
  def handle_telemetry_event(event_name, measurements, metadata, {type, collector_name}) do
    # Convert existing telemetry events to spans
    trace_id = get_trace_id(metadata)
    span_id = generate_span_id()

    # Extract relevant info based on event type
    {module, function, arity, file, line} = extract_event_info(event_name, metadata, type)

    span = %{
      trace_id: trace_id,
      span_id: span_id,
      parent_span_id: nil,
      module: module,
      function: function,
      arity: arity,
      file: file,
      line: line,
      timestamp: Map.get(metadata, :time, System.system_time(:microsecond)),
      duration_us: Map.get(measurements, :duration, 0),
      metadata: Map.put(metadata, :event_type, type)
    }

    # Send to collector
    deliver(collector_name, {:span_event, span})

    :ok
  end

  defp get_trace_id(metadata) do
    # Try to get trace_id from OpenTelemetry context
    case Cybernetic.Telemetry.OTEL.current_ids() do
      %{trace_id: trace_id} when is_binary(trace_id) and trace_id != "" ->
        trace_id

      _ ->
        # Fallback: generate trace_id from metadata or random
        Map.get(metadata, :trace_id) || generate_trace_id()
    end
  end

  defp get_parent_span_id(metadata) do
    # Try to get parent span_id from metadata first
    case Map.get(metadata, :parent_span_id) do
      parent_id when is_binary(parent_id) and parent_id != "" ->
        parent_id

      _ ->
        # Try to get current OTEL span ID as parent
        case Cybernetic.Telemetry.OTEL.current_ids() do
          %{span_id: span_id} when is_binary(span_id) and span_id != "" ->
            span_id

          _ ->
            nil
        end
    end
  end

  defp generate_trace_id do
    # Generate a unique trace ID (16 bytes, hex encoded)
    :crypto.strong_rand_bytes(16)
    |> Base.encode16(case: :lower)
  end

  defp generate_span_id do
    # Generate a unique span ID (8 bytes, hex encoded)
    :crypto.strong_rand_bytes(8)
    |> Base.encode16(case: :lower)
  end

  defp get_caller_info(metadata) do
    # Try to get caller info from metadata, or extract from stacktrace
    case Map.get(metadata, :caller_info) do
      {module, function, arity, file, line} ->
        {module, function, arity, file, line}

      _ ->
        # Fallback to stacktrace
        case Process.info(self(), :current_stacktrace) do
          {:current_stacktrace, stacktrace} when is_list(stacktrace) ->
            # Skip the first few frames (this function, GenServer, etc.)
            caller_frame =
              stacktrace
              |> Enum.drop(5)
              |> Enum.find(fn
                {m, _f, _a, _loc} when is_atom(m) -> not (m == __MODULE__ or m == GenServer)
                _ -> false
              end)

            case caller_frame do
              {module, function, arity, [file: file, line: line]} ->
                {inspect(module), Atom.to_string(function), arity, file, line}

              _ ->
                {"unknown", "unknown", 0, "unknown", 0}
            end

          _ ->
            {"unknown", "unknown", 0, "unknown", 0}
        end
    end
  end

  defp extract_event_info(_event_name, metadata, type) do
    case type do
      :amqp_publish ->
        module = Map.get(metadata, :module, "Elixir.Cybernetic.Core.Transport.AMQP")
        function = "publish"
        arity = 2
        file = "lib/cybernetic/core/transport/amqp.ex"
        line = 0
        {module, function, arity, file, line}

      :amqp_consume ->
        module = Map.get(metadata, :module, "Elixir.Cybernetic.VSM.AMQPConsumer")
        function = "handle_info"
        arity = 2
        file = "lib/cybernetic/vsm/amqp_consumer.ex"
        line = 0
        {module, function, arity, file, line}

      :phoenix_request ->
        # Extract from conn struct
        conn = Map.get(metadata, :conn)
        _route = Map.get(conn || %{}, :route_path, "/unknown")
        module = "Elixir.Cybernetic.Edge.Gateway.Endpoint"
        function = "call"
        arity = 2
        file = "lib/cybernetic/edge/gateway/endpoint.ex"
        line = 0
        {module, function, arity, file, line}

      _ ->
        {"unknown", "unknown", 0, "unknown", 0}
    end
  end

  defp build_trace_list(state) do
    # Group spans by trace_id
    :ets.tab2list(state.trace_table)
    |> Enum.group_by(fn {trace_id, _span} -> trace_id end, fn {_trace_id, span} -> span end)
    |> Enum.map(fn {trace_id, spans} ->
      # Sort spans by timestamp
      sorted_spans = Enum.sort_by(spans, & &1.timestamp)

      # Find entry point (first span with entry_point_type metadata)
      entry_point =
        Enum.find(sorted_spans, fn span ->
          Map.get(span.metadata, :entry_point_type)
        end)

      %{
        trace_id: trace_id,
        entry_point: extract_entry_point(entry_point),
        spans: sorted_spans,
        span_count: length(sorted_spans)
      }
    end)
    |> Enum.sort_by(& &1.trace_id)
  end

  defp extract_entry_point(nil), do: nil

  defp extract_entry_point(span) do
    %{
      type: Map.get(span.metadata, :entry_point_type, :unknown),
      module: span.module,
      function: span.function,
      arity: span.arity
    }
  end

  defp maybe_evict_traces(state) do
    trace_count = map_size(state.active_traces)

    if trace_count > state.max_traces do
      # Evict oldest traces (LRU)
      evict_count = trace_count - state.max_traces

      evicted =
        state.active_traces
        |> Enum.sort_by(fn {_trace_id, timestamp} -> timestamp end)
        |> Enum.take(evict_count)

      Enum.each(evicted, fn {trace_id, _timestamp} ->
        :ets.delete(state.trace_table, trace_id)
      end)

      new_active_traces =
        Enum.reduce(evicted, state.active_traces, fn {trace_id, _}, acc ->
          Map.delete(acc, trace_id)
        end)

      Logger.debug("Evicted #{evict_count} old traces (LRU)")

      %{state | active_traces: new_active_traces}
    else
      state
    end
  end

  defp do_export(state, output) do
    traces = build_trace_list(state)

    entry_points =
      traces
      |> Enum.map(fn t ->
        case t.entry_point do
          nil -> :unknown
          entry -> Map.get(entry, :type, :unknown)
        end
      end)
      |> Enum.uniq()

    output_data = %{
      summary: %{
        trace_count: length(traces),
        total_spans: Enum.sum(Enum.map(traces, & &1.span_count)),
        entry_points_covered: entry_points
      },
      traces: traces
    }

    case File.write(output, Jason.encode!(output_data, pretty: true)) do
      :ok ->
        Logger.info("Exported #{length(traces)} traces to #{output}")
        :ok

      {:error, reason} ->
        Logger.error("Failed to export traces: #{inspect(reason)}")
        {:error, reason}
    end
  end
end
