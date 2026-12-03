defmodule WCQ27.Probe5ThresholdThrowTest do
  @moduledoc """
  WC Q-27 probe 5 (run under the Option B simulation): three thrown
  {:error, _} failures at threshold 3 must open the breaker; a fourth
  call must be rejected with {:error, :circuit_breaker_open} WITHOUT
  executing the fun. Also: a stray unknown message to the breaker.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  @moduletag capture_log: true

  test "threshold opens on thrown failures; stray message fate" do
    Process.flag(:trap_exit, true)

    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!({Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry})
    end

    name = :"wc_probe_thr_#{System.unique_integer([:positive])}"

    {:ok, pid} =
      AdaptiveCircuitBreaker.start_link(name: name, failure_threshold: 3, timeout_ms: 60_000)

    results =
      for _ <- 1..3 do
        AdaptiveCircuitBreaker.call(name, fn -> throw({:error, {:network_error, :stubbed}}) end)
      end

    state_after_3 = AdaptiveCircuitBreaker.get_state(name)

    test_pid = self()

    fourth =
      AdaptiveCircuitBreaker.call(name, fn ->
        send(test_pid, :probe_executed)
        :ok
      end)

    executed = receive do :probe_executed -> true after 100 -> false end

    IO.inspect(
      %{
        results: results,
        state_after_3: state_after_3.state,
        failure_count: state_after_3.failure_count,
        fourth: fourth,
        fourth_executed_fun: executed
      },
      label: "PROBE5-THRESHOLD"
    )

    # stray message fate (fresh breaker so the open one above is untouched)
    name2 = :"wc_probe_stray_#{System.unique_integer([:positive])}"
    {:ok, pid2} = AdaptiveCircuitBreaker.start_link(name: name2, failure_threshold: 3)
    send(pid2, {:telemetry_event, [:cybernetic, :s4, :anthropic, :request], %{}, %{}})
    Process.sleep(200)
    IO.inspect(%{stray_message_breaker_alive: Process.alive?(pid2)}, label: "PROBE5-STRAY")

    if Process.alive?(pid), do: GenServer.stop(pid, :normal)
    if Process.alive?(pid2), do: GenServer.stop(pid2, :normal)
  end
end
