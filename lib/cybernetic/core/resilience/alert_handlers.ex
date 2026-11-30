defmodule Cybernetic.Core.Resilience.AlertHandlers do
  @moduledoc """
  Built-in alert handlers for `Cybernetic.Core.Resilience.CircuitBreakerAlerts`
  (backlog phase branch 4, Q-16 / design B8).

  Two handlers, both plain `handler.(alert_key, alert_data)` functions
  matching the `register_alert_handler/1` contract:

  - `audit_handler/2` — records every alert into the Phase 1 audit log
    (`Cybernetic.Audit.Log`), the system's durable, hash-chained memory.
    Delivery is synchronous: the record is a local cast, no network, so
    it cannot stall the alerts process.
  - `webhook_handler/2` — POSTs the alert as JSON to the configured
    webhook URL. Delivery is **asynchronous** (design gate G7): the
    handler hands the POST to a supervised task under
    `Cybernetic.Core.Resilience.AlertDeliverySupervisor` and returns
    immediately, so a slow or hanging endpoint can never stall the
    alerts process. The task performs the POST under an explicit 2 s
    connect/receive timeout and logs-and-drops on failure.

  Configuration (`config :cybernetic, :circuit_breaker_alerts`):

  - `:audit_handler` — register the audit handler (default `true`;
    disabled in the test environment's config).
  - `:webhook_url` — the webhook handler is registered only when this
    is set. Set at runtime from the `ALERT_WEBHOOK_URL` environment
    variable (see `config/runtime.exs`).
  - `:webhook_min_severity` — minimum severity the webhook forwards
    (default `:warning`); from `ALERT_WEBHOOK_MIN_SEVERITY`.

  With neither handler configured, only the alerts module's built-in
  default handler (a log line plus a telemetry re-emit) runs — exactly
  the behaviour the system had before this branch.
  """
  require Logger

  alias Cybernetic.Audit.Log

  @delivery_supervisor Cybernetic.Core.Resilience.AlertDeliverySupervisor
  @webhook_timeout_ms 2_000

  @doc """
  Audit-log alert handler: records the alert as a
  `:circuit_breaker_alert` entry in `Cybernetic.Audit.Log`.
  Fire-and-forget — `Log.record/2` is a cast and a no-op when the log
  is not running, so an audit outage never blocks alerting.
  """
  @spec audit_handler(term(), map()) :: :ok
  def audit_handler(alert_key, alert_data) do
    Log.record(:circuit_breaker_alert, Map.put(alert_data, :alert_key, alert_key))
  end

  @doc """
  Webhook alert handler: hands the alert payload to a supervised task
  that POSTs it as JSON to the configured webhook URL, and returns
  immediately. Alerts below the configured minimum severity are not
  forwarded. Delivery failure is logged and dropped by the task.
  """
  @spec webhook_handler(term(), map()) :: :ok
  def webhook_handler(alert_key, alert_data) do
    config = Application.get_env(:cybernetic, :circuit_breaker_alerts, [])
    url = Keyword.get(config, :webhook_url)
    min_severity = Keyword.get(config, :webhook_min_severity, :warning)
    severity = Map.get(alert_data, :severity, :info)

    if is_binary(url) and severity_rank(severity) >= severity_rank(min_severity) do
      dispatch_async(url, alert_key, alert_data)
    end

    :ok
  end

  # Hands the POST to the delivery supervisor and returns. If the
  # supervisor is not running (e.g. health monitoring disabled), the
  # alert is dropped with a warning — alerting must never crash or
  # stall the alerter.
  defp dispatch_async(url, alert_key, alert_data) do
    payload = Map.put(alert_data, :alert_key, format_alert_key(alert_key))

    case Process.whereis(@delivery_supervisor) do
      nil ->
        Logger.warning(
          "Alert webhook delivery supervisor not running; dropping alert #{inspect(alert_key)}"
        )

      _pid ->
        case Task.Supervisor.start_child(@delivery_supervisor, fn ->
               deliver(url, payload)
             end) do
          {:ok, _task} ->
            :ok

          {:error, reason} ->
            Logger.warning(
              "Alert webhook dispatch failed for #{inspect(alert_key)}: #{inspect(reason)}"
            )
        end
    end

    :ok
  end

  # Runs inside the supervised delivery task. Any failure — timeout,
  # connection error, non-2xx status — is logged and dropped; an
  # alerting path must never take anything down with it.
  #
  # The POST goes through Req (the stack's other HTTP client), not
  # HTTPoison: hackney silently routes even loopback traffic through
  # the http_proxy environment variable and hangs against local
  # endpoints (executed on this VM — an HTTPoison POST to a listening
  # 127.0.0.1 capture server times out and nothing arrives, with or
  # without `proxy: nil`; the same POST via Req is delivered).
  defp deliver(url, payload) do
    case Req.post(url,
           json: payload,
           connect_options: [timeout: @webhook_timeout_ms],
           receive_timeout: @webhook_timeout_ms,
           retry: false
         ) do
      {:ok, %Req.Response{status: status}} when status in 200..299 ->
        :ok

      {:ok, %Req.Response{status: status}} ->
        Logger.warning("Alert webhook POST to #{url} returned status #{status}; alert dropped")

      {:error, exception} ->
        Logger.warning(
          "Alert webhook POST to #{url} failed: #{inspect(exception)}; alert dropped"
        )
    end

    :ok
  end

  # Alert keys are atoms (`:multiple_critical_providers`) or tuples
  # (`{:critical_circuit_breaker, provider}`); JSON needs a string.
  defp format_alert_key({type, provider}), do: "#{type}:#{provider}"
  defp format_alert_key(key) when is_atom(key), do: Atom.to_string(key)
  defp format_alert_key(key), do: inspect(key)

  defp severity_rank(:info), do: 1
  defp severity_rank(:warning), do: 2
  defp severity_rank(:critical), do: 3
  defp severity_rank(_other), do: 1
end
