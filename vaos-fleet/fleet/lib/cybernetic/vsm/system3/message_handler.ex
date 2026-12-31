defmodule Cybernetic.VSM.System3.MessageHandler do
  @moduledoc """
  Message handler for VSM System 3 (Control).
  Handles control and monitoring messages.
  """
  require Logger

  def handle_message(operation, payload, meta) do
    # Wrap in telemetry span for dynamic tracing
    :telemetry.span(
      [:cybernetic, :archeology, :span],
      %{
        system: :s3,
        operation: operation,
        caller_info:
          {Atom.to_string(__MODULE__), Atom.to_string(:handle_message), 3, __ENV__.file,
           __ENV__.line}
      }
      |> Map.merge(trace_meta(meta)),
      fn ->
        Logger.debug("System3 received #{operation}: #{inspect(payload)}")

        result = do_handle_message(operation, payload, meta)

        {result, %{payload_size: byte_size(inspect(payload))}}
      end
    )
  end

  defp do_handle_message(operation, payload, meta) do
    case operation do
      "control" ->
        handle_control(payload, meta)

      "monitor" ->
        handle_monitor(payload, meta)

      "alert" ->
        handle_alert(payload, meta)

      "default" ->
        handle_default(payload, meta)

      _ ->
        Logger.warning("Unknown operation for System3: #{operation}")
        {:error, :unknown_operation}
    end
  rescue
    error ->
      Logger.error("Error in System3 message handler: #{inspect(error)}")
      {:error, error}
  end

  defp handle_control(payload, _meta) do
    Logger.info("System3: Control action - #{inspect(payload)}")
    :ok
  end

  defp handle_monitor(payload, _meta) do
    Logger.debug("System3: Monitor update - #{inspect(payload)}")
    :ok
  end

  defp handle_alert(payload, _meta) do
    Logger.warning("System3: Alert received - #{inspect(payload)}")
    :ok
  end

  defp handle_default(payload, _meta) do
    Logger.debug("System3: Default handler - #{inspect(payload)}")
    :ok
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
