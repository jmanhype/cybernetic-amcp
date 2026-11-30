defmodule Cybernetic.Health.MonitorCircuitBreakerEmitterTest do
  @moduledoc """
  Branch-4 bar (c) (Q-16 / design B9, gate G8): a Monitor check cycle
  emits [:cybernetic, :health, :circuit_breakers] with the full union
  key set, and two critical breakers raise exactly one
  :multiple_critical_providers alert through the registered handlers.
  On the pre-branch tree this fails by construction: no emitter
  existed anywhere in lib/.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.{AdaptiveCircuitBreaker, CircuitBreakerAlerts}
  alias Cybernetic.Health.Monitor

  @registry Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry

  test "bar (c): Monitor cycle emits the union key set; two critical breakers alert exactly once" do
    test_pid = self()

    :telemetry.attach(
      :monitor_emitter_test,
      [:cybernetic, :health, :circuit_breakers],
      fn _event, measurements, metadata, _config ->
        send(test_pid, {:breaker_health, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(:monitor_emitter_test) end)

    start_supervised!(
      Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
    )

    on_exit(fn ->
      :telemetry.detach(:circuit_breaker_alerts)
      :telemetry.detach(:circuit_breaker_health_alerts)
    end)

    start_supervised!(Supervisor.child_spec({CircuitBreakerAlerts, []}, restart: :temporary))

    :ok =
      CircuitBreakerAlerts.register_alert_handler(fn key, data ->
        send(test_pid, {:alert, key, data})
      end)

    suffix = System.unique_integer([:positive])
    names = [:"emit_breaker_a_#{suffix}", :"emit_breaker_b_#{suffix}"]

    for name <- names do
      start_supervised!(
        Supervisor.child_spec({AdaptiveCircuitBreaker, name: name, failure_threshold: 1},
          id: name,
          restart: :temporary
        )
      )

      AdaptiveCircuitBreaker.record_failure(name, :boom)
      assert %{state: :open} = AdaptiveCircuitBreaker.get_state(name)
    end

    start_supervised!(Supervisor.child_spec({Monitor, []}, restart: :temporary))
    monitor = Process.whereis(Monitor)
    send(monitor, :perform_checks)

    assert_receive {:breaker_health, measurements, metadata}, 3_000

    for key <- [:healthy_count, :warning_count, :degraded_count, :critical_count, :total_count] do
      assert Map.has_key?(measurements, key), "missing measurement #{inspect(key)}"
    end

    assert measurements.critical_count == 2
    assert measurements.total_count == 2
    assert measurements.healthy_count == 0
    assert metadata.overall_status == :critical
    assert metadata.individual_status == Map.new(names, &{&1, :critical})

    assert_receive {:alert, :multiple_critical_providers, data}, 3_000
    assert data.severity == :critical
    assert data.critical_count == 2
    assert data.total_count == 2

    # A second cycle inside the alert cooldown emits the event again
    # but raises no second correlated alert.
    send(live_monitor!(), :perform_checks)
    assert_receive {:breaker_health, _measurements, _metadata}, 3_000
    refute_receive {:alert, :multiple_critical_providers, _data}, 400
  end

  # The Monitor's legacy component checks call S4 processes the
  # minimal test tree does not boot, and check_memory_system/0 does
  # not catch the resulting GenServer.call exit — so in this
  # environment the Monitor dies later in the same cycle, after the
  # breaker event (emitted first in the cycle) has gone out. That
  # crash is pre-existing behaviour this branch does not change; the
  # second cycle runs on a fresh instance.
  defp live_monitor!(attempts \\ 20) do
    case Process.whereis(Monitor) do
      nil ->
        start_supervised!(
          Supervisor.child_spec({Monitor, []}, id: :monitor_second_instance, restart: :temporary)
        )

      pid ->
        if attempts > 0 do
          Process.sleep(50)
          live_monitor!(attempts - 1)
        else
          pid
        end
    end
  end
end
