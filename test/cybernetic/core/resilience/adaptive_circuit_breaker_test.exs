defmodule Cybernetic.Core.Resilience.AdaptiveCircuitBreakerTest do
  @moduledoc """
  Characterization tests for `Cybernetic.Core.Resilience.AdaptiveCircuitBreaker`
  (backlog branch 3, Q-17/T7b). These tests pin the breaker's CURRENT
  behaviour at the time they were written — state transitions, return
  values, health scoring, telemetry — so the alert-sink branch (branch 4)
  lands against a suite that can catch regressions.

  One test began as an explicit defect pin: the call path probed at
  `timeout_ms` regardless of the much longer scheduled recovery backoff
  (design B10). Branch 4 (Q-16, merge `cec4d2a`) fixed that behaviour
  by storing a `recovery_deadline` the call path gates on, and on
  2026-11-30 the pin was rewritten — not silently deleted — as the
  positive deadline test it is today.

  The Q-27 tests at the bottom pin the throw contract: the S4 Service
  signals provider failure by throwing an `{:error, _}` tuple out of
  the wrapped fun (service.ex), and before the Q-27 fix the breaker's
  execution path caught raises and exits but not throws — the throw
  escaped `handle_call`, OTP treated it as an illegal callback
  return, and the breaker (and, via the link, the Service) died with
  `bad_return_value`. A stray-message test pins the companion fix:
  `handle_info/2` gained a catch-all, because any unknown message
  used to assassinate the breaker with FunctionClauseError.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  @moduletag capture_log: true

  setup do
    # The full supervision tree provides the breakers' via Registry;
    # minimal test mode does not (same guard as the gateway plug test).
    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!({Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry})
    end

    # Q-29: attempts run as tasks under the BreakerTaskSupervisor,
    # which the full tree provides and minimal test mode does not.
    if Process.whereis(Cybernetic.Core.Resilience.BreakerTaskSupervisor) == nil do
      start_supervised!({Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor})
    end

    breaker = :"breaker_test_#{System.unique_integer([:positive])}"
    {:ok, breaker: breaker}
  end

  test "starts closed with zeroed counters, full health, and the configured timeout",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 3, timeout_ms: 1_234)

    stats = AdaptiveCircuitBreaker.get_state(breaker)

    assert stats.name == breaker
    assert stats.state == :closed
    assert stats.failure_count == 0
    assert stats.success_count == 0
    assert stats.health_score == 1.0
    assert stats.timeout_ms == 1_234
    assert stats.adaptive_threshold == 3
    assert stats.last_failure_time == nil
  end

  test "call/3 returns the function result and counts a success", %{breaker: breaker} do
    start_breaker!(breaker, [])

    assert {:ok, :done} = AdaptiveCircuitBreaker.call(breaker, fn -> :done end, 5_000)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.success_count == 1
    assert stats.failure_count == 0
    # Health is already at the 1.0 cap; a success cannot push it above.
    assert stats.health_score == 1.0
  end

  test "call/3 returns the raised error, counts a failure, and drops health by 0.2",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5)

    assert {:error, %RuntimeError{message: "boom"}} =
             AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 1
    assert stats.success_count == 0
    assert_in_delta stats.health_score, 0.8, 0.001
    assert is_integer(stats.last_failure_time)
  end

  test "record_failure/2 and record_success/1 casts update the counters",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5)

    AdaptiveCircuitBreaker.record_failure(breaker, :timeout)
    AdaptiveCircuitBreaker.record_success(breaker)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.failure_count == 1
    assert stats.success_count == 1
    assert_in_delta stats.health_score, 0.9, 0.001
  end

  test "opens after failure_threshold failures and emits the :opened telemetry event",
       %{breaker: breaker} do
    capture_telemetry([:cyb, :circuit_breaker, :opened])
    start_breaker!(breaker, failure_threshold: 2)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert AdaptiveCircuitBreaker.get_state(breaker).state == :closed

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :open
    assert stats.failure_count == 2
    assert stats.success_count == 0

    assert_received {:telemetry_event, [:cyb, :circuit_breaker, :opened], measurements, metadata}

    assert measurements.failure_count == 2
    assert metadata.circuit_breaker == breaker
    assert_in_delta metadata.health_score, 0.6, 0.001
  end

  test "while open, calls are rejected with :circuit_breaker_open and the function is not executed",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 1, timeout_ms: 60_000)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert AdaptiveCircuitBreaker.get_state(breaker).state == :open

    test_pid = self()

    assert {:error, :circuit_breaker_open} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn -> send(test_pid, :probe_executed) end,
               5_000
             )

    refute_received :probe_executed
  end

  test "the recovery timer half-opens the breaker, and successful probes close it",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 1, success_threshold: 2, timeout_ms: 100)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert AdaptiveCircuitBreaker.get_state(breaker).failure_count == 1

    # Backoff for one failure on a 100 ms base is ~100 ms; the breaker's
    # own :attempt_recovery timer moves it to half-open. (The :open
    # state itself is asserted in the threshold test above, where the
    # 60 s default timeout leaves no timer race.)
    assert_eventually(fn -> breaker_state(breaker) == :half_open end)

    # First successful probe: counted, but below the success threshold.
    assert {:ok, :probe} = AdaptiveCircuitBreaker.call(breaker, fn -> :probe end, 5_000)
    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :half_open
    assert stats.success_count == 1

    # Second successful probe reaches the threshold: breaker closes and
    # the failure count resets.
    assert {:ok, :probe} = AdaptiveCircuitBreaker.call(breaker, fn -> :probe end, 5_000)
    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 0
  end

  test "a failing probe in half-open re-opens the breaker", %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 1, success_threshold: 3, timeout_ms: 200)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert_eventually(fn -> breaker_state(breaker) == :half_open end)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "still down" end, 5_000)

    assert_eventually(fn -> breaker_state(breaker) == :open end)
    assert AdaptiveCircuitBreaker.get_state(breaker).failure_count == 2
  end

  # Was a DEFECT PIN for Q-16 (design B10): "call path probes at
  # timeout_ms, ignoring the scheduled backoff" —
  # should_attempt_recovery?/1 gated on the base timeout_ms alone, so
  # under traffic the breaker probed at timeout_ms no matter how far
  # the exponential backoff had pushed the scheduled recovery. Merge
  # `cec4d2a` (branch 4) stored a recovery_deadline at
  # transition_to_open/1 — the same instant the :attempt_recovery
  # timer fires — and made the call path gate on it, which flipped
  # the pin; rewritten 2026-11-30 as this positive test.
  test "call path respects the scheduled backoff deadline: rejected before it, allowed after it",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5, success_threshold: 1, timeout_ms: 100)

    for _ <- 1..5 do
      assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    end

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :open

    # Backoff for five failures on a 100 ms base is 100 ms * 2^4 =
    # 1600 ms, ±10% jitter computed once at scheduling, so the stored
    # deadline lands no earlier than ~1440 ms after the last failure —
    # far beyond the bare timeout_ms the call path used to gate on.
    # Measured against the breaker's own timestamps so VM load cannot
    # eat the margin.
    assert is_integer(stats.recovery_deadline)
    assert stats.recovery_deadline - stats.last_failure_time > 1_000

    # Well past timeout_ms (100 ms), far short of the deadline: the
    # recovery timer has not fired and the call path must NOT probe.
    Process.sleep(250)
    assert AdaptiveCircuitBreaker.get_state(breaker).state == :open

    test_pid = self()

    assert {:error, :circuit_breaker_open} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn -> send(test_pid, :probe_executed) end,
               5_000
             )

    refute_received :probe_executed

    # Once the deadline passes, the scheduled timer half-opens the
    # breaker and the call path probes again.
    assert_eventually(fn -> breaker_state(breaker) == :half_open end, 3_000)

    assert {:ok, :probed} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn ->
                 send(test_pid, :probe_executed)
                 :probed
               end,
               5_000
             )

    assert_received :probe_executed
  end

  test "reset restores the initial closed state", %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert AdaptiveCircuitBreaker.get_state(breaker).failure_count == 2

    AdaptiveCircuitBreaker.reset(breaker)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 0
    assert stats.success_count == 0
    assert stats.health_score == 1.0
    assert stats.last_failure_time == nil
  end

  test "force_state sets the state directly; a forced-open breaker with no recorded failure probes on the next call",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5, success_threshold: 3, timeout_ms: 60_000)

    AdaptiveCircuitBreaker.force_state(breaker, :open)
    assert AdaptiveCircuitBreaker.get_state(breaker).state == :open

    # Current behaviour, pinned as-is: force_state does not set
    # last_failure_time, and should_attempt_recovery?/1 treats a nil
    # last failure as immediately recovery-eligible — so the forced
    # open does not hold against traffic. The first call probes,
    # lands in half-open, and counts toward the success threshold.
    assert {:ok, :ran} = AdaptiveCircuitBreaker.call(breaker, fn -> :ran end, 5_000)
    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :half_open
    assert stats.success_count == 1

    AdaptiveCircuitBreaker.force_state(breaker, :closed)
    assert AdaptiveCircuitBreaker.get_state(breaker).state == :closed
    assert {:ok, :ran} = AdaptiveCircuitBreaker.call(breaker, fn -> :ran end, 5_000)
  end

  test "health updates adapt the failure threshold toward system health",
       %{breaker: breaker} do
    pid = start_breaker!(breaker, failure_threshold: 5)

    # Drives the handle_info({:health_update, _}) callback directly.
    # Healthy system, no errors: suggested threshold 5 * 1.2 * 1.0 = 6.0,
    # blended at the 0.1 adaptation rate: 5 * 0.9 + 6.0 * 0.1 = 5.1.
    send(pid, {:health_update, %{overall_health: 1.0, error_rate: 0.0}})
    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert_in_delta stats.adaptive_threshold, 5.1, 0.001

    # Degraded system: suggested 5 * 0.8 * 0.5 = 2.0,
    # blended: 5.1 * 0.9 + 2.0 * 0.1 = 4.79.
    send(pid, {:health_update, %{overall_health: 0.5, error_rate: 0.5}})
    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert_in_delta stats.adaptive_threshold, 4.79, 0.001
  end

  # Q-27: the throw contract. The S4 Service's wrapped fun throws the
  # provider's `{:error, _}` return to route it around the breaker's
  # success wrapper (service.ex:329); the breaker must catch the
  # throw, record a failure, and reply the error as a value.

  test "a thrown {:error, reason} is unwrapped verbatim, recorded as a failure, and the breaker lives",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5)

    assert {:error, {:network_error, :stubbed}} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn ->
                 throw({:error, {:network_error, :stubbed}})
               end,
               5_000
             )

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 1
    assert stats.success_count == 0
    assert_in_delta stats.health_score, 0.8, 0.001
  end

  test "a thrown non-error value is recorded as a failure and replied as {:error, {:throw, value}}",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 5)

    assert {:error, {:throw, :hello}} =
             AdaptiveCircuitBreaker.call(breaker, fn -> throw(:hello) end, 5_000)

    # An {:ok, _}-shaped throw is never mistaken for a success either.
    assert {:error, {:throw, {:ok, :impostor}}} =
             AdaptiveCircuitBreaker.call(breaker, fn -> throw({:ok, :impostor}) end, 5_000)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 2
    assert stats.success_count == 0
  end

  test "thrown failures accumulate to the threshold and open the breaker; the next call does not execute the fun",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 3, timeout_ms: 60_000)

    for _ <- 1..3 do
      assert {:error, {:network_error, :stubbed}} =
               AdaptiveCircuitBreaker.call(
                 breaker,
                 fn ->
                   throw({:error, {:network_error, :stubbed}})
                 end,
                 5_000
               )
    end

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :open
    assert stats.failure_count == 3

    test_pid = self()

    assert {:error, :circuit_breaker_open} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn -> send(test_pid, :probe_executed) end,
               5_000
             )

    refute_received :probe_executed
  end

  test "a throw from a half-open probe is recorded as a failure and the breaker lives",
       %{breaker: breaker} do
    start_breaker!(breaker, failure_threshold: 1, success_threshold: 3, timeout_ms: 100)

    assert {:error, _} = AdaptiveCircuitBreaker.call(breaker, fn -> raise "boom" end, 5_000)
    assert_eventually(fn -> breaker_state(breaker) == :half_open end)

    # The half-open path reaches execute_and_handle_result/2 through
    # the open-state claim wrapper, which rescues only raises — the
    # throw clause inside the executor is what covers this path.
    assert {:error, {:network_error, :stubbed}} =
             AdaptiveCircuitBreaker.call(
               breaker,
               fn ->
                 throw({:error, {:network_error, :stubbed}})
               end,
               5_000
             )

    # The failed probe re-opens the breaker (failure_count 2 >=
    # threshold 1) — and, the point of the test, the breaker is still
    # alive to report it.
    assert_eventually(fn -> breaker_state(breaker) == :open end)
    assert AdaptiveCircuitBreaker.get_state(breaker).failure_count == 2
  end

  test "an unknown message is logged and ignored, not a FunctionClauseError death",
       %{breaker: breaker} do
    pid = start_breaker!(breaker, failure_threshold: 5)

    # The exact stray shape that killed the breaker in the Q-27
    # telemetry acceptance test: a telemetry handler executing in the
    # breaker process sends to its own mailbox.
    send(pid, {:telemetry_event, [:cybernetic, :s4, :anthropic, :request], %{}, %{}})
    send(pid, :some_other_stray_message)

    # Give a (pre-fix) FunctionClauseError death time to happen, then
    # prove liveness by a state read, not just by the pid check.
    Process.sleep(50)
    assert Process.alive?(pid)

    stats = AdaptiveCircuitBreaker.get_state(breaker)
    assert stats.state == :closed
    assert stats.failure_count == 0
    assert stats.success_count == 0
  end

  # Helpers

  defp start_breaker!(breaker, opts) do
    start_supervised!({AdaptiveCircuitBreaker, [name: breaker] ++ opts})
  end

  defp breaker_state(breaker), do: AdaptiveCircuitBreaker.get_state(breaker).state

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

  # Cast/timer-driven transitions are asynchronous, so poll with a
  # deadline instead of sleeping fixed durations (the gateway plug
  # test's pattern).
  defp assert_eventually(fun, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_assert_eventually(fun, deadline)
  end

  defp do_assert_eventually(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("breaker condition not met within deadline")

      true ->
        Process.sleep(10)
        do_assert_eventually(fun, deadline)
    end
  end
end
