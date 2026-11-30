defmodule Cybernetic.Core.Resilience.CircuitBreakerAlertsTest do
  @moduledoc """
  Characterization tests for `Cybernetic.Core.Resilience.CircuitBreakerAlerts`
  (backlog branch 3, Q-17/T7b). These tests pin the alerter's CURRENT
  behaviour so the alert-sink branch (branch 4) lands against a suite
  that can catch regressions.

  What characterization found (executed, not just read — see the
  branch report): provider-state tracking, handler registration, and
  both telemetry consumption paths all work. **Dispatch does not.**
  `send_alert_if_needed/3` compares `System.monotonic_time(:millisecond)`
  against a `last_sent` default of `0`; Erlang monotonic time is a
  large negative number on any realistically-uptimed machine, so
  `now - 0 > 300_000` is never true, the cooldown branch is always
  taken, and no alert — not even via the default handler — is ever
  dispatched. The dispatch tests below are therefore DEFECT PINS:
  they assert the current no-dispatch behaviour, and branch 4 (whose
  sink bars require a delivered alert) must fix the sentinel and flip
  these pins into positive dispatch tests, including the severity-band
  and cooldown assertions that are unobservable until dispatch lives.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.CircuitBreakerAlerts

  @moduletag capture_log: true

  setup do
    # Minimal test mode does not boot the alerter; start one per test
    # so provider state never leaks between tests.
    if Process.whereis(CircuitBreakerAlerts) == nil do
      start_supervised!(CircuitBreakerAlerts)
    end

    :ok
  end

  test "boots with only the default handler and empty state" do
    status = CircuitBreakerAlerts.get_alert_status()

    assert status.registered_handlers == 1
    assert status.active_alerts == 0
    assert status.provider_states == %{}
  end

  test "register_alert_handler/1 returns :ok and adds a handler" do
    assert :ok = CircuitBreakerAlerts.register_alert_handler(fn _key, _data -> :ok end)
    assert CircuitBreakerAlerts.get_alert_status().registered_handlers == 2
  end

  test "an opened event records provider state (event, health score, breaker state)" do
    breaker_event(:payments_api, :opened, %{health_score: 0.1, state: :open})
    status = sync()

    assert status.provider_states[:payments_api].event == :opened
    assert status.provider_states[:payments_api].health_score == 0.1
    assert status.provider_states[:payments_api].state == :open
    assert is_integer(status.provider_states[:payments_api].timestamp)
  end

  test "repeated opened events keep the latest provider state" do
    breaker_event(:flapping_api, :opened, %{health_score: 0.1, state: :open})
    breaker_event(:flapping_api, :opened, %{health_score: 0.9, state: :open})
    status = sync()

    assert status.provider_states[:flapping_api].health_score == 0.9
  end

  test "non-opened events also record provider state" do
    breaker_event(:quiet_provider, :closed, %{health_score: 1.0, state: :closed})
    status = sync()

    assert status.provider_states[:quiet_provider].event == :closed
    assert status.provider_states[:quiet_provider].health_score == 1.0
  end

  test "breaker :opened telemetry is consumed and records provider state" do
    :telemetry.execute(
      [:cyb, :circuit_breaker, :opened],
      %{failure_count: 5},
      %{circuit_breaker: :llm_gateway, health_score: 0.05, state: :open}
    )

    status = sync()

    assert status.provider_states[:llm_gateway].event == :opened
    assert status.provider_states[:llm_gateway].health_score == 0.05
  end

  # DEFECT PIN — current behaviour, expected to change in branch 4.
  #
  # Every alert condition in the module funnels into
  # send_alert_if_needed/3, whose cooldown check compares a negative
  # monotonic timestamp against a 0 "never sent" sentinel, so the
  # dispatch branch is unreachable: registered handlers are never
  # invoked, the default handler never logs or re-emits, and
  # active_alerts stays 0 no matter what arrives. Branch 4's sink
  # bars cannot pass until this is fixed; when it is, this pin must
  # be replaced by positive dispatch tests (severity bands, payload
  # shapes, per-key cooldown).
  test "PIN (current behaviour): no alert condition ever dispatches to a registered handler" do
    register_capture_handler()

    # Single-breaker conditions across all three severity bands.
    breaker_event(:crit_provider, :opened, %{health_score: 0.1, state: :open})
    breaker_event(:warn_provider, :opened, %{health_score: 0.3, state: :open})
    breaker_event(:info_provider, :opened, %{health_score: 0.9, state: :open})

    # Multi-provider conditions: critical mass and full recovery.
    health_update(
      %{critical_count: 3, degraded_count: 0, total_count: 3},
      %{overall_status: :critical, individual_status: %{}}
    )

    health_update(
      %{critical_count: 0, degraded_count: 0, total_count: 3},
      %{overall_status: :healthy, individual_status: %{}}
    )

    status = sync()

    refute_received {:alert_dispatched, _, _}, 50
    assert status.active_alerts == 0
    # The events were processed — only the dispatch is dead.
    assert Map.has_key?(status.provider_states, :crit_provider)
    assert Process.alive?(Process.whereis(CircuitBreakerAlerts))
  end

  # DEFECT PIN — the default handler's telemetry re-emission
  # ([:cybernetic, :alerts, :circuit_breaker]) is behind the same
  # unreachable dispatch, so it never fires either.
  test "PIN (current behaviour): the default handler never re-emits alert telemetry" do
    capture_telemetry([:cybernetic, :alerts, :circuit_breaker])

    breaker_event(:default_provider, :opened, %{health_score: 0.1, state: :open})
    sync()

    refute_received {:telemetry_event, [:cybernetic, :alerts, :circuit_breaker], _, _}, 50
  end

  test "health updates on the [:cybernetic, :health, :circuit_breakers] telemetry event are consumed" do
    # Nothing in the tree emits this event yet (branch 4's B9 adds the
    # producer in Health.Monitor); this pins that the consumer side —
    # the module's telemetry handler and health-update processing —
    # accepts it without error and the alerter stays alive.
    :telemetry.execute(
      [:cybernetic, :health, :circuit_breakers],
      %{critical_count: 3, degraded_count: 0, total_count: 3},
      %{overall_status: :critical, individual_status: %{}}
    )

    status = sync()
    assert status.active_alerts == 0
    assert Process.alive?(Process.whereis(CircuitBreakerAlerts))
  end

  # Helpers

  defp register_capture_handler do
    test_pid = self()

    :ok =
      CircuitBreakerAlerts.register_alert_handler(fn key, data ->
        send(test_pid, {:alert_dispatched, key, data})
      end)
  end

  # Inject a single-breaker event in the exact shape the module's own
  # telemetry handler builds from [:cyb, :circuit_breaker, :opened].
  defp breaker_event(provider, event_type, metadata) do
    send(
      CircuitBreakerAlerts,
      {:circuit_breaker_event, provider, event_type, %{measurements: %{}, metadata: metadata}}
    )
  end

  # Inject a health update in the exact shape the module's telemetry
  # handler builds from [:cybernetic, :health, :circuit_breakers].
  defp health_update(measurements, metadata) do
    send(
      CircuitBreakerAlerts,
      {:health_update, %{measurements: measurements, metadata: metadata}}
    )
  end

  # A get_alert_status call is processed after every info message
  # already in the alerter's mailbox, so it flushes event processing
  # before assertions inspect the mailbox.
  defp sync, do: CircuitBreakerAlerts.get_alert_status()

  defp capture_telemetry(event) do
    test_pid = self()
    handler_id = {__MODULE__, System.unique_integer([:positive])}

    :telemetry.attach(
      handler_id,
      event,
      fn e, measurements, metadata, _config ->
        send(test_pid, {:telemetry_event, e, measurements, metadata})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end
end
