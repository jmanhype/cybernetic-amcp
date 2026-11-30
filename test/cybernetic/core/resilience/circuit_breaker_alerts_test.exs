defmodule Cybernetic.Core.Resilience.CircuitBreakerAlertsTest do
  @moduledoc """
  Characterization tests for `Cybernetic.Core.Resilience.CircuitBreakerAlerts`
  (backlog branch 3, Q-17/T7b). These tests pin the alerter's CURRENT
  behaviour so the alert-sink branch (branch 4) lands against a suite
  that can catch regressions.

  What characterization found (executed, not just read — see the
  branch report): provider-state tracking, handler registration, and
  both telemetry consumption paths all work. Dispatch originally did
  not: `send_alert_if_needed/3` compared
  `System.monotonic_time(:millisecond)` against a `last_sent` default
  of `0`, and since Erlang monotonic time is a large negative number
  on any realistically-uptimed machine, the cooldown branch was
  always taken and no alert — not even via the default handler — was
  ever dispatched. The dispatch tests below began as DEFECT PINS of
  that no-dispatch behaviour; branch 4 (Q-16, merge `cec4d2a`) fixed
  the sentinel — a missing history entry now always sends — and on
  2026-11-30 the pins were rewritten as the positive dispatch tests
  they are today (severity bands, payload shapes, per-key cooldown).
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

  # Was a DEFECT PIN for Q-16 ("no alert condition ever dispatches
  # to a registered handler"): every alert condition funnels into
  # send_alert_if_needed/3, whose cooldown check compared a negative
  # monotonic timestamp against a 0 "never sent" sentinel, so the
  # dispatch branch was unreachable. Merge `cec4d2a` (branch 4) fixed
  # the sentinel — a missing history entry now always sends — which
  # flipped the pin; rewritten 2026-11-30 as this positive test.
  test "alert conditions dispatch to registered handlers across all severity bands" do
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

    assert_received {:alert_dispatched, {:critical_circuit_breaker, :crit_provider}, crit}
    assert crit.severity == :critical
    assert crit.provider == :crit_provider
    assert crit.health_score == 0.1

    assert_received {:alert_dispatched, {:warning_circuit_breaker, :warn_provider}, warn}
    assert warn.severity == :warning
    assert warn.provider == :warn_provider

    assert_received {:alert_dispatched, {:info_circuit_breaker, :info_provider}, info}
    assert info.severity == :info
    assert info.provider == :info_provider

    assert_received {:alert_dispatched, :multiple_critical_providers, multi}
    assert multi.severity == :critical
    assert multi.critical_count == 3
    assert multi.total_count == 3

    assert_received {:alert_dispatched, :providers_recovered, recovered}
    assert recovered.severity == :info

    # Every dispatched key is now an active alert.
    assert status.active_alerts == 5
    assert Map.has_key?(status.provider_states, :crit_provider)
    assert Process.alive?(Process.whereis(CircuitBreakerAlerts))

    # Per-key cooldown: the same condition inside the cooldown window
    # does not dispatch a second time.
    breaker_event(:crit_provider, :opened, %{health_score: 0.1, state: :open})
    sync()
    refute_received {:alert_dispatched, {:critical_circuit_breaker, :crit_provider}, _}, 50
    assert sync().active_alerts == 5
  end

  # Was a DEFECT PIN for Q-16 ("the default handler never re-emits
  # alert telemetry"): the default handler's telemetry re-emission
  # ([:cybernetic, :alerts, :circuit_breaker]) sits behind the same
  # dispatch the dead cooldown sentinel made unreachable. Merge
  # `cec4d2a` (branch 4) flipped the pin; rewritten 2026-11-30 as
  # this positive test.
  test "the default handler re-emits dispatched alerts on [:cybernetic, :alerts, :circuit_breaker]" do
    capture_telemetry([:cybernetic, :alerts, :circuit_breaker])

    breaker_event(:default_provider, :opened, %{health_score: 0.1, state: :open})
    sync()

    assert_received {:telemetry_event, [:cybernetic, :alerts, :circuit_breaker], measurements,
                     metadata}

    assert measurements.severity_numeric == 3
    assert metadata.alert_key == {:critical_circuit_breaker, :default_provider}
    assert metadata.severity == :critical
    assert metadata.provider == :default_provider
  end

  test "health updates on the [:cybernetic, :health, :circuit_breakers] telemetry event are consumed and register an alert" do
    # The event's producer is Health.Monitor (branch 4's B9); this
    # pins the consumer side — the module's telemetry handler and
    # health-update processing — registering the alert the update
    # raises. The original version asserted active_alerts == 0,
    # which only held while dispatch was dead (Q-16 defect pin);
    # merge `cec4d2a` flipped it and the assertion was rewritten
    # positive on 2026-11-30.
    :telemetry.execute(
      [:cybernetic, :health, :circuit_breakers],
      %{critical_count: 3, degraded_count: 0, total_count: 3},
      %{overall_status: :critical, individual_status: %{}}
    )

    status = sync()
    assert status.active_alerts == 1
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
