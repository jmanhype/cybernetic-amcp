defmodule Cybernetic.VSM.System2.MessageHandler do
  @moduledoc """
  Message handler for VSM System 2 (Coordination).
  Handles coordination messages and inter-system communication.
  """
  require Logger

  def handle_message(operation, payload, meta) do
    handle_message(operation, payload, meta, [])
  end

  @doc """
  Handle a message with build-time options (Q-34).

  The `:allocations` option carries an ordered outcome list
  `[{lane, :ok | :backpressure}]` precomputed by the Coordinator
  inside its own transport cast. When present, the `"coordinate"`
  operation consumes those outcomes in order instead of calling
  `Coordinator.reserve_slot/1` — the injected path contains no
  `reserve_slot/1` call in any form, and a lane requested beyond
  the list's end is a logged `:backpressure` denial, never a
  fallback to the fatal call. When the option is absent, behaviour
  is exactly `handle_message/3`.
  """
  @spec handle_message(String.t(), map(), map(), keyword()) :: :ok | {:error, term()}
  def handle_message(operation, payload, meta, opts) do
    # Wrap in telemetry span for dynamic tracing
    :telemetry.span(
      [:cybernetic, :archeology, :span],
      %{
        system: :s2,
        operation: operation,
        caller_info:
          {Atom.to_string(__MODULE__), Atom.to_string(:handle_message), 3, __ENV__.file,
           __ENV__.line}
      }
      |> Map.merge(trace_meta(meta)),
      fn ->
        Logger.debug("System2 received #{operation}: #{inspect(payload)}")

        result = do_handle_message(operation, payload, meta, opts)

        {result, %{payload_size: byte_size(inspect(payload))}}
      end
    )
  end

  defp do_handle_message(operation, payload, meta, opts) do
    case operation do
      "coordination" ->
        handle_coordination(payload, meta)

      "coordinate" ->
        handle_coordinate(payload, meta, opts)

      "coordination_complete" ->
        handle_coordination_complete(payload, meta)

      "sync" ->
        handle_sync(payload, meta)

      "status_request" ->
        handle_status_request(payload, meta)

      "priority_update" ->
        handle_priority_update(payload, meta)

      "default" ->
        handle_default(payload, meta)

      _ ->
        Logger.warning("Unknown operation for System2: #{operation}")
        {:error, :unknown_operation}
    end
  rescue
    error ->
      Logger.error("Error in System2 message handler: #{inspect(error)}")
      {:error, error}
  end

  defp handle_coordination(payload, meta) do
    # Check if action is present
    unless Map.has_key?(payload, "action") || Map.has_key?(payload, :action) do
      {:error, :missing_action}
    else
      action = Map.get(payload, "action") || Map.get(payload, :action)
      Logger.info("System2: Coordination with action=#{action}")

      # Process based on action type
      case action do
        "coordinate" -> coordinate_systems(fan_out_targets(payload), payload, meta)
        _ -> :ok
      end

      :ok
    end
  end

  defp handle_coordinate(payload, meta, opts \\ []) do
    Logger.info("System2: Coordinating systems - #{inspect(payload)}")

    # Process coordination and forward intelligence to S4
    coordination_result = coordinate_operation(payload, meta, opts)

    # Create intelligence signal for S4
    forward_to_intelligence(payload, meta, coordination_result)

    # Emit telemetry
    :telemetry.execute([:vsm, :s2, :coordination], %{count: 1}, payload)

    # Send coordination messages to the derived target systems, if
    # any. The list comes from the one shared derivation
    # (coordination_targets/1): the same target specification, under
    # every accepted spelling, that the lane allocation above
    # reserved slots for. No fallback here (Q-44, D3): an absent
    # target list fans out to nobody, identically for every spelling.
    coordinate_systems(fan_out_targets(payload), payload, meta)
    :ok
  end

  defp handle_sync(payload, meta) do
    Logger.debug("System2: Sync request - #{inspect(payload)}")

    # Broadcast sync to all systems
    Cybernetic.Transport.Behaviour.publish(
      "cyb.events",
      "s2.sync_response",
      %{"timestamp" => :os.system_time(:millisecond), "data" => payload},
      source: :system2,
      meta: meta
    )

    :ok
  end

  defp handle_status_request(_payload, meta) do
    Logger.debug("System2: Status request")

    # Collect status from all systems
    status = %{
      "system2" => "active",
      "coordination_active" => true,
      "timestamp" => :os.system_time(:millisecond)
    }

    respond_with_status(status, meta)
    :ok
  end

  defp handle_priority_update(payload, _meta) do
    Logger.info("System2: Priority update - #{inspect(payload)}")
    :ok
  end

  defp handle_coordination_complete(payload, meta) do
    Logger.info("System2: Coordination complete - #{inspect(payload)}")

    # Return the completed coordination's slots to the Coordinator
    release_lanes(payload)

    # Create intelligence signal for S4 based on the coordination result
    intelligence_payload = %{
      "type" => "vsm.s4.intelligence",
      "source_system" => "s2",
      "coordination_id" => Map.get(payload, "coordination_id"),
      "original_operation" => Map.get(payload, "original_operation"),
      "resources_allocated" => Map.get(payload, "resources_allocated", []),
      "priority" => Map.get(payload, "priority", "normal"),
      "analysis_request" => "coordination_analysis",
      "timestamp" => DateTime.utc_now()
    }

    # Send intelligence to S4
    forward_to_intelligence(intelligence_payload, meta, payload)

    :ok
  end

  defp handle_default(payload, _meta) do
    Logger.debug("System2: Default handler - #{inspect(payload)}")
    :ok
  end

  # The S2 handler's only publisher of "*.coordination" routing
  # keys (Q-34, §5 of the design). Self-addressed targets — any
  # target whose first dot-segment is "s2", the segment the
  # transports route by — are outside this function's codomain:
  # they are dropped and logged, for any input, on any payload,
  # from any caller, so no execution of this handler can enqueue
  # the follow-up message a self-republication loop would need.
  defp coordinate_systems(systems, payload, meta) do
    _action = Map.get(payload, "action", "coordinate")

    Enum.each(systems, fn system ->
      if self_addressed?(system) do
        Logger.warning(
          "System2: dropping self-addressed coordination target #{inspect(system)} (s2 cannot coordinate with itself)"
        )
      else
        Cybernetic.Transport.Behaviour.publish(
          "cyb.commands",
          "#{system}.coordination",
          Map.put(payload, "coordinator", "system2"),
          source: :system2,
          meta: meta
        )
      end
    end)
  end

  defp self_addressed?(system) do
    system
    |> to_string()
    |> String.split(".")
    |> hd() == "s2"
  end

  defp respond_with_status(status, meta) do
    case Map.get(meta, :source_node) do
      nil ->
        Logger.debug("System2: No source node for status response")

      _source_node ->
        Cybernetic.Transport.Behaviour.publish(
          "cyb.events",
          "s2.status_response",
          status,
          source: :system2,
          meta: meta
        )
    end
  end

  defp coordinate_operation(payload, _meta, opts \\ []) do
    # Real coordination: reserve an actual processing slot per target
    # lane from the System2 Coordinator (which owns slot accounting,
    # priorities and aging). The result is derived from the payload
    # and the Coordinator's live allocation state - a lane that is at
    # capacity comes back denied instead of a fabricated allocation.
    coordination_id =
      Map.get(payload, "coordination_id") || Map.get(payload, :coordination_id) ||
        generate_coordination_id()

    lanes = coordination_lanes(payload)

    {allocated, denied, coordinator_available?} =
      case Keyword.fetch(opts, :allocations) do
        {:ok, allocations} -> consume_allocations(lanes, allocations)
        :error -> allocate_lanes(lanes)
      end

    status =
      cond do
        not coordinator_available? -> "coordinator_unavailable"
        denied == [] -> "coordinated"
        allocated == [] -> "backpressure"
        true -> "partially_coordinated"
      end

    result = %{
      "coordination_id" => coordination_id,
      "status" => status,
      "resources_allocated" => allocated,
      "resources_denied" => denied,
      "priority" => Map.get(payload, "priority") || Map.get(payload, :priority) || "normal",
      "timestamp" => DateTime.utc_now()
    }

    Logger.debug("System2: Coordination complete - #{coordination_id} (#{status})")
    result
  end

  @doc """
  The lanes a coordination request applies to: its target systems,
  or a single lane named by topic/source when none are specified.

  Public (Q-34) because the Coordinator's transport cast calls this
  same derivation on the same payload to precompute allocations —
  there is one derivation, shared by both sides, so the two cannot
  drift. The list preserves duplicates and order: `["s1", "s1"]`
  is two allocation events. Q-44 extended the principle to the
  fan-out sites: the target specification itself comes from
  coordination_targets/1, the one derivation all three readers
  (lanes and both fan-outs) consume.
  """
  @spec coordination_lanes(map()) :: [String.t()]
  def coordination_lanes(payload) do
    systems = coordination_targets(payload)

    case systems do
      list when is_list(list) and list != [] ->
        Enum.map(list, &to_string/1)

      single when is_binary(single) ->
        [single]

      _ ->
        [
          Map.get(payload, "topic") || Map.get(payload, :topic) ||
            Map.get(payload, "source_system") || Map.get(payload, :source_system) ||
            "default"
        ]
    end
  end

  # The one derivation of a coordination request's target
  # specification (Q-44): the four accepted spellings, in
  # precedence order - "target_systems" (the canonical contract),
  # :target_systems, "systems", :systems - returning the raw value
  # found, or nil when no spelling is present. Lane allocation
  # (coordination_lanes/1) and both fan-out sites all read the
  # target through this one chain, so the readers cannot drift
  # apart by key shape again: a spelling that allocates a slot is
  # a spelling that delivers. Each reader keeps its own handling
  # of the value's shape, exactly as before - lanes stringify a
  # list and fall back when the value names no lane; the fan-out
  # wraps a single value - because the Q-34 rollback bar pins
  # those shape behaviours on either side of the grant. What is
  # shared is which keys are read, which is where the three
  # readers disagreed.
  defp coordination_targets(payload) do
    Map.get(payload, "target_systems") || Map.get(payload, :target_systems) ||
      Map.get(payload, "systems") || Map.get(payload, :systems)
  end

  # The fan-out's view of the shared target specification: an
  # absent target list fans out to nobody (Q-44, D3 - no
  # topic/source fallback at the fan-out sites); a list is
  # delivered as listed; any other single value is wrapped,
  # preserving the fan-out's wrap-any-single behaviour.
  defp fan_out_targets(payload) do
    case coordination_targets(payload) do
      nil -> []
      list when is_list(list) -> list
      single -> [single]
    end
  end

  # Consume precomputed allocation outcomes in order (Q-34
  # injected path). One outcome is popped from the head per lane
  # derived above. This path never calls Coordinator.reserve_slot/1:
  # a lane beyond the list's end, or a head entry naming a
  # different lane, is a logged :backpressure denial.
  defp consume_allocations(lanes, allocations) do
    {allocated, denied, _remaining} =
      Enum.reduce(lanes, {[], [], allocations}, fn lane, {acc_allocated, acc_denied, remaining} ->
        case remaining do
          [{^lane, :ok} | rest] ->
            {[lane | acc_allocated], acc_denied, rest}

          [{^lane, :backpressure} | rest] ->
            {acc_allocated, [lane | acc_denied], rest}

          [{other_lane, _outcome} | _rest] ->
            Logger.error(
              "System2: precomputed allocation lane mismatch: expected #{inspect(lane)}, head is #{inspect(other_lane)}; denying"
            )

            {acc_allocated, [lane | acc_denied], remaining}

          [] ->
            Logger.error(
              "System2: precomputed allocations exhausted at lane #{inspect(lane)}; denying"
            )

            {acc_allocated, [lane | acc_denied], []}
        end
      end)

    {Enum.reverse(allocated), Enum.reverse(denied), true}
  end

  defp allocate_lanes(lanes) do
    if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
      {allocated, denied} =
        Enum.split_with(lanes, fn lane ->
          Cybernetic.VSM.System2.Coordinator.reserve_slot(lane) == :ok
        end)

      {allocated, denied, true}
    else
      {[], lanes, false}
    end
  end

  # Release the slots a completed coordination was holding, so the
  # allocate -> complete cycle does not leak Coordinator capacity.
  defp release_lanes(payload) do
    if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
      allocated =
        Map.get(payload, "resources_allocated") ||
          Map.get(payload, :resources_allocated) || []

      Enum.each(allocated, fn lane ->
        Cybernetic.VSM.System2.Coordinator.release_slot(to_string(lane))
      end)
    end

    :ok
  end

  defp forward_to_intelligence(payload, meta, coordination_result) do
    # Extract coordination_id from the payload first, then from coordination_result
    coordination_id =
      Map.get(payload, "coordination_id") ||
        Map.get(payload, :coordination_id) ||
        Map.get(coordination_result, "coordination_id")

    # Create intelligence message for S4
    intelligence_msg = %{
      "type" => "vsm.s4.intelligence",
      "source_system" => "s2",
      "coordination_id" => coordination_id,
      "operation" => "intelligence",
      "coordination_data" => coordination_result,
      "analysis_request" => "pattern_detection",
      "timestamp" => DateTime.utc_now()
    }

    # Send via AMQP to S4
    case Cybernetic.Transport.Behaviour.publish(
           "cyb.commands",
           "s4.intelligence",
           intelligence_msg,
           source: :system2,
           meta: meta
         ) do
      :ok ->
        Logger.debug("System2: Forwarded intelligence to S4")
        :ok

      error ->
        Logger.warning("System2: Failed to forward to S4: #{inspect(error)}")
        error
    end
  end

  defp generate_coordination_id do
    "coord_#{:os.system_time(:millisecond)}_#{:rand.uniform(1000)}"
  end

  # D2 (telemetry contract): thread a caller-supplied trace id from
  # the message meta into the span's start metadata, so the collector
  # can correlate spans across the S1 -> S2 transport hop. Only a
  # non-empty binary under :trace_id / "trace_id" is threaded.
  defp trace_meta(meta) when is_map(meta) do
    case Map.get(meta, :trace_id) || Map.get(meta, "trace_id") do
      trace_id when is_binary(trace_id) and trace_id != "" -> %{trace_id: trace_id}
      _ -> %{}
    end
  end

  defp trace_meta(_meta), do: %{}
end
