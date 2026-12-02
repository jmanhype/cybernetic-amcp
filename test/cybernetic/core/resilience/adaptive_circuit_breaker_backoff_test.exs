defmodule Cybernetic.Core.Resilience.AdaptiveCircuitBreakerBackoffTest do
  @moduledoc """
  Branch-4 bar (d) (Q-16 / design B10): one backoff deadline governs
  breaker recovery. With the backoff scheduled beyond `timeout_ms`,
  the call path must NOT probe before the deadline — the pre-fix code
  half-opened as soon as `timeout_ms` elapsed, making the exponential
  backoff decorative under traffic.

  Branch 3's pin of the old behaviour lives on that branch, not in
  this tree; this test pins the corrected behaviour here.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  @registry Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry

  test "bar (d): calls are rejected until the backoff deadline, then recovery proceeds" do
    start_supervised!(
      Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
    )

    # Q-29: attempts run as tasks under the BreakerTaskSupervisor,
    # which the full tree provides and minimal test mode does not.
    if Process.whereis(Cybernetic.Core.Resilience.BreakerTaskSupervisor) == nil do
      start_supervised!({Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor})
    end

    name = :"backoff_breaker_#{System.unique_integer([:positive])}"

    start_supervised!(
      Supervisor.child_spec(
        {AdaptiveCircuitBreaker, name: name, timeout_ms: 200, failure_threshold: 3},
        id: name,
        restart: :temporary
      )
    )

    # Three failures open the breaker. Backoff = 200 ms * 2^(3-1) =
    # 800 ms, ±10% jitter computed once at scheduling: the deadline
    # lands 720–880 ms after the last failure.
    for _ <- 1..3, do: AdaptiveCircuitBreaker.record_failure(name, :boom)
    stats = AdaptiveCircuitBreaker.get_state(name)
    assert stats.state == :open

    # The breaker's own state carries the deadline, far beyond the
    # bare 200 ms base timeout. Measured against the last failure
    # (not wall-clock now) so VM load cannot eat the margin.
    assert is_integer(stats.recovery_deadline)
    assert stats.recovery_deadline - stats.last_failure_time > 600

    # The probe function executes inside the breaker process, so it
    # must capture the test pid explicitly.
    test_pid = self()

    probe = fn ->
      send(test_pid, :probed)
      :ok
    end

    # Immediately after opening: rejected, and the probe never runs.
    assert {:error, :circuit_breaker_open} = AdaptiveCircuitBreaker.call(name, probe, 5_000)
    refute_received :probed
    assert AdaptiveCircuitBreaker.get_state(name).state == :open

    # Past the bare timeout (200 ms after the last failure) but well
    # before the earliest possible deadline (720 ms): the pre-B10
    # call path probed here. The deadline must still reject. The
    # wait is computed from the breaker's own timestamps, targeting
    # ~400 ms after the last failure — a coarse bounded wait with
    # wide margins on both sides.
    sleep_ms =
      max(0, stats.last_failure_time + 400 - System.monotonic_time(:millisecond))

    Process.sleep(sleep_ms)
    assert {:error, :circuit_breaker_open} = AdaptiveCircuitBreaker.call(name, probe, 5_000)
    refute_received :probed
    assert AdaptiveCircuitBreaker.get_state(name).state == :open

    # Once the deadline passes, the scheduled timer half-opens the
    # breaker and calls go through again.
    assert eventually_half_open(name, 2_000)
    assert {:ok, :ok} = AdaptiveCircuitBreaker.call(name, probe, 5_000)
    assert_received :probed
  end

  defp eventually_half_open(name, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_half_open(name, deadline)
  end

  defp poll_half_open(name, deadline) do
    cond do
      AdaptiveCircuitBreaker.get_state(name).state == :half_open ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(50)
        poll_half_open(name, deadline)
    end
  end
end
