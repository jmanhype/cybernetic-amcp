defmodule Cybernetic.Core.Resilience.AdaptiveCircuitBreaker do
  @moduledoc """
  Adaptive circuit breaker with machine learning-based threshold adjustment.

  Features:
  - Dynamic failure threshold based on historical patterns
  - Exponential backoff with jitter
  - Health scoring with decay
  - Integration with VSM S3 control system
  - Automatic recovery testing

  ## Attempt execution (Q-29)

  The breaker never executes the wrapped function itself. `call/3`
  starts the attempt as an `async_nolink` task under
  `Cybernetic.Core.Resilience.BreakerTaskSupervisor`; the task runs
  the function inside the same try/rescue/catch structure the
  synchronous executor used and reports a normalized outcome back.
  The breaker records the outcome through the exact record-and-reply
  table Q-27 established (thrown `{:error, reason}` unwraps verbatim,
  other throws reply `{:error, {:throw, value}}`, exits reply
  `{:error, {:exit, reason}}`) and replies asynchronously, so its
  mailbox — and `get_state/1` — stays live for the whole attempt.

  The caller passes an attempt deadline to `call/3` (there is no
  default; the old 5 s default was Q-29's defect). The breaker
  enforces the deadline from attempt start: an overrun terminates
  the task, records a failure under `:attempt_timeout`, and replies
  `{:error, :attempt_timeout}`. An attempt, once started, always
  completes and is recorded regardless of its caller; a success
  recorded while the circuit is `:open` moves counts and health but
  never closes the circuit (closing stays with the recovery/probe
  path).
  """
  use GenServer
  require Logger
  alias UUID

  alias Cybernetic.Core.Resilience.BreakerTaskSupervisor

  @default_failure_threshold 5
  @default_success_threshold 3
  @default_timeout_ms 60_000
  @default_health_decay 0.95
  @default_adaptation_rate 0.1

  # Scheduling slack between the breaker-enforced attempt deadline
  # and the client-side GenServer.call wait (Q-29 design §5, RP4).
  # In healthy operation the breaker replies in the same instant it
  # records the outcome, at or before the deadline; the margin's
  # expiry therefore means the breaker itself is wedged or dead.
  @reply_margin_ms 5_000

  defstruct [
    :name,
    # :closed, :open, :half_open
    :state,
    :failure_count,
    :success_count,
    :last_failure_time,
    :timeout_ms,
    :failure_threshold,
    :success_threshold,
    :health_score,
    :health_decay,
    :adaptation_rate,
    :failure_history,
    :success_history,
    :adaptive_threshold,
    :recovery_timer,
    # Monotonic-ms instant at which recovery may next be attempted.
    # Set once at transition_to_open/1 from the same backoff that
    # schedules the recovery timer, so the timer and the call path
    # share one deadline (Q-16 / design B10).
    :recovery_deadline,
    # UUID for atomic transition checking
    :transition_ref,
    # Q-29: attempts in flight, keyed by task ref. Each entry:
    # %{from, task_pid, started_mono, deadline_ms, deadline_timer,
    #   probe} where probe is the transition_ref this attempt claimed
    # as a half-open probe, or nil for a closed-state attempt.
    :in_flight
  ]

  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: via_name(name))
  end

  def init(opts) do
    name = Keyword.fetch!(opts, :name)

    state = %__MODULE__{
      name: name,
      state: :closed,
      failure_count: 0,
      success_count: 0,
      last_failure_time: nil,
      timeout_ms: Keyword.get(opts, :timeout_ms, @default_timeout_ms),
      failure_threshold: Keyword.get(opts, :failure_threshold, @default_failure_threshold),
      success_threshold: Keyword.get(opts, :success_threshold, @default_success_threshold),
      health_score: 1.0,
      health_decay: Keyword.get(opts, :health_decay, @default_health_decay),
      adaptation_rate: Keyword.get(opts, :adaptation_rate, @default_adaptation_rate),
      failure_history: :queue.new(),
      success_history: :queue.new(),
      adaptive_threshold: Keyword.get(opts, :failure_threshold, @default_failure_threshold),
      recovery_timer: nil,
      recovery_deadline: nil,
      transition_ref: nil,
      in_flight: %{}
    }

    # Attach to telemetry for system health monitoring
    attach_health_monitoring(name)

    Logger.info("Adaptive circuit breaker '#{name}' initialized")
    {:ok, state}
  end

  @doc """
  Execute a function with circuit breaker protection.

  `deadline_ms` is required (Q-29 design D4: the removed 5 s default
  was the defect's delivery mechanism). The breaker enforces the
  deadline from attempt start and replies by it; the client wait is
  the deadline plus a fixed reply margin, so a client-side timeout
  means the breaker itself is wedged or dead — never a slow attempt.
  """
  def call(name, fun, deadline_ms)
      when is_function(fun, 0) and is_integer(deadline_ms) and deadline_ms > 0 do
    GenServer.call(via_name(name), {:call, fun, deadline_ms}, deadline_ms + @reply_margin_ms)
  end

  @doc """
  Record a successful operation.
  """
  def record_success(name) do
    GenServer.cast(via_name(name), :record_success)
  end

  @doc """
  Record a failed operation.
  """
  def record_failure(name, error \\ nil) do
    GenServer.cast(via_name(name), {:record_failure, error})
  end

  @doc """
  Get current state and statistics.
  """
  def get_state(name) do
    GenServer.call(via_name(name), :get_state)
  end

  @doc """
  Force state transition (for testing/manual control).
  """
  def force_state(name, new_state) when new_state in [:closed, :open, :half_open] do
    GenServer.cast(via_name(name), {:force_state, new_state})
  end

  @doc """
  Reset circuit breaker to initial state.
  """
  def reset(name) do
    GenServer.cast(via_name(name), :reset)
  end

  # GenServer callbacks

  def handle_call({:call, fun, deadline_ms}, from, state) do
    case state.state do
      :closed ->
        start_attempt(fun, from, deadline_ms, state, nil)

      :open ->
        if should_attempt_recovery?(state) do
          case state.transition_ref do
            nil ->
              # Atomically claim the transition by setting the UUID
              # and transitioning; the attempt carries the claim as
              # its probe identity and completion applies the usual
              # clearing rules.
              transition_id = UUID.uuid4()
              new_state = %{state | transition_ref: transition_id}
              new_state = transition_to_half_open(new_state)
              start_attempt(fun, from, deadline_ms, new_state, transition_id)

            _existing_transition_id ->
              # A probe is already in flight (single-flight)
              emit_circuit_breaker_telemetry(state, :rejected)
              {:reply, {:error, :circuit_breaker_open}, state}
          end
        else
          emit_circuit_breaker_telemetry(state, :rejected)
          {:reply, {:error, :circuit_breaker_open}, state}
        end

      :half_open ->
        case state.transition_ref do
          nil ->
            # No probe in flight: this call becomes the probe and
            # claims the transition until its outcome is recorded.
            transition_id = UUID.uuid4()
            claimed_state = %{state | transition_ref: transition_id}
            start_attempt(fun, from, deadline_ms, claimed_state, transition_id)

          _existing_transition_id ->
            # Single-flight: a probe is already running
            emit_circuit_breaker_telemetry(state, :rejected)
            {:reply, {:error, :circuit_breaker_open}, state}
        end
    end
  end

  def handle_call(:get_state, _from, state) do
    stats = %{
      name: state.name,
      state: state.state,
      failure_count: state.failure_count,
      success_count: state.success_count,
      health_score: state.health_score,
      adaptive_threshold: state.adaptive_threshold,
      last_failure_time: state.last_failure_time,
      timeout_ms: state.timeout_ms,
      recovery_deadline: state.recovery_deadline
    }

    {:reply, stats, state}
  end

  def handle_cast(:record_success, state) do
    new_state = handle_success(state)
    {:noreply, new_state}
  end

  def handle_cast({:record_failure, error}, state) do
    new_state = handle_failure(state, error)
    {:noreply, new_state}
  end

  def handle_cast({:force_state, new_state_value}, state) do
    Logger.info("Circuit breaker '#{state.name}' forced to state: #{new_state_value}")

    new_state = %{
      state
      | state: new_state_value,
        # Clear transition ref when forcing state
        transition_ref: nil,
        # A forced state carries no scheduled backoff; a forced-open
        # breaker falls back to the base-timeout recovery check.
        recovery_deadline: nil
    }

    {:noreply, new_state}
  end

  def handle_cast(:reset, state) do
    Logger.info("Circuit breaker '#{state.name}' reset")

    new_state = %{
      state
      | state: :closed,
        failure_count: 0,
        success_count: 0,
        last_failure_time: nil,
        health_score: 1.0,
        failure_history: :queue.new(),
        success_history: :queue.new(),
        recovery_timer: cancel_recovery_timer(state.recovery_timer),
        recovery_deadline: nil,
        transition_ref: nil
    }

    {:noreply, new_state}
  end

  def handle_info(:attempt_recovery, state) do
    if state.state == :open do
      case state.transition_ref do
        nil ->
          # Safe to attempt automatic recovery
          transition_id = UUID.uuid4()
          new_state = %{state | transition_ref: transition_id}
          new_state = transition_to_half_open(new_state)
          # Clear transition_ref for automatic recovery (no user function to execute)
          new_state = %{new_state | transition_ref: nil}
          {:noreply, new_state}

        _existing_transition ->
          # Manual transition already in progress, skip automatic recovery
          {:noreply, state}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:health_update, health_metrics}, state) do
    new_state = update_adaptive_threshold(state, health_metrics)
    {:noreply, new_state}
  end

  # Q-29: an attempt task reported its normalized outcome. Record it
  # through the Q-27 table and reply to the waiting caller. The
  # outcome message precedes the task's :DOWN; demonitor+flush so
  # the :DOWN clause below does not see a completed attempt.
  def handle_info({task_ref, outcome}, state) when is_reference(task_ref) do
    case Map.pop(state.in_flight, task_ref) do
      {nil, _in_flight} ->
        Logger.warning(
          "Adaptive circuit breaker '#{state.name}' dropping outcome for unknown task ref: #{inspect(outcome)}"
        )

        {:noreply, state}

      {entry, in_flight} ->
        Process.demonitor(task_ref, [:flush])
        _ = cancel_deadline_timer(entry.deadline_timer)

        {reply, recorded_state} = record_outcome(%{state | in_flight: in_flight}, entry, outcome)
        GenServer.reply(entry.from, reply)
        {:noreply, recorded_state}
    end
  end

  # Q-29: the attempt deadline fired. If the attempt is still in
  # flight, terminate its task, record the deadline failure, and
  # reply the distinct deadline shape. If the outcome was already
  # processed, this is a no-op — the breaker serializes its mailbox,
  # so the race has exactly one winner.
  def handle_info({:attempt_deadline, task_ref}, state) do
    case Map.pop(state.in_flight, task_ref) do
      {nil, _in_flight} ->
        {:noreply, state}

      {entry, in_flight} ->
        Task.Supervisor.terminate_child(BreakerTaskSupervisor, entry.task_pid)

        duration_us = entry.deadline_ms * 1_000
        recorded = %{state | in_flight: in_flight}
        new_state = handle_failure(recorded, :attempt_timeout)

        # handle_failure/2 clears transition_ref unconditionally; a
        # deadline that kills a closed-state straggler must not steal
        # a different in-flight probe's claim.
        new_state = preserve_probe_claim(new_state, recorded, entry)

        emit_circuit_breaker_telemetry(new_state, :failure, %{
          duration_us: duration_us,
          error_type: :attempt_timeout
        })

        GenServer.reply(entry.from, {:error, :attempt_timeout})
        {:noreply, new_state}
    end
  end

  # Q-29: an attempt task died without reporting an outcome — the
  # wrapper catches raises, exits, and throws, so this is reachable
  # only via an external kill. Record the death as a failure with
  # the exit's reason. A :DOWN for an already-recorded attempt was
  # flushed in the outcome clause; one that still arrives finds no
  # entry and is ignored.
  def handle_info({:DOWN, task_ref, :process, _pid, reason}, state) do
    case Map.pop(state.in_flight, task_ref) do
      {nil, _in_flight} ->
        {:noreply, state}

      {entry, in_flight} ->
        _ = cancel_deadline_timer(entry.deadline_timer)

        recorded = %{state | in_flight: in_flight}
        new_state = handle_failure(recorded, reason)
        new_state = preserve_probe_claim(new_state, recorded, entry)

        emit_circuit_breaker_telemetry(new_state, :failure, %{exit_reason: reason})

        GenServer.reply(entry.from, {:error, {:exit, reason}})
        {:noreply, new_state}
    end
  end

  # Catch-all (Q-27 / design gate G1): an unknown message must never
  # be fatal to a resilience process. Before this clause existed, any
  # stray message — e.g. a telemetry handler executing in this
  # process and sending to its own mailbox — killed the breaker with
  # FunctionClauseError, and the Service linked to it died with it.
  # Unknown messages are logged and ignored; they are never treated
  # as health or recovery signals.
  def handle_info(message, state) do
    Logger.warning(
      "Adaptive circuit breaker '#{state.name}' ignoring unknown message: #{inspect(message)}"
    )

    {:noreply, state}
  end

  def terminate(_reason, state) do
    # Clean up resources on termination
    cancel_recovery_timer(state.recovery_timer)

    for {_ref, entry} <- state.in_flight do
      _ = cancel_deadline_timer(entry.deadline_timer)
    end

    # Detach telemetry handlers
    :telemetry.detach({:circuit_breaker_health, state.name})

    :ok
  end

  # Private helper functions

  defp via_name(name),
    do: {:via, Registry, {Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry, name}}

  # Q-29: start an attempt as an async_nolink task under the
  # BreakerTaskSupervisor and arm its deadline. The breaker returns
  # {:noreply, _}; the reply is sent when the outcome is recorded.
  # `probe` is the transition_ref this attempt claimed as a half-open
  # probe, or nil for a closed-state attempt.
  defp start_attempt(fun, from, deadline_ms, state, probe) do
    task = Task.Supervisor.async_nolink(BreakerTaskSupervisor, fn -> run_attempt(fun) end)

    entry = %{
      from: from,
      task_pid: task.pid,
      started_mono: System.monotonic_time(:millisecond),
      deadline_ms: deadline_ms,
      deadline_timer: Process.send_after(self(), {:attempt_deadline, task.ref}, deadline_ms),
      probe: probe
    }

    {:noreply, %{state | in_flight: Map.put(state.in_flight, task.ref, entry)}}
  end

  # The attempt wrapper: runs the wrapped fun inside the same
  # try/rescue/catch structure the synchronous executor used before
  # Q-29 and returns a normalized outcome term as the task result.
  defp run_attempt(fun) do
    start_time = System.monotonic_time(:microsecond)

    try do
      result = fun.()
      {:returned, result, System.monotonic_time(:microsecond) - start_time}
    rescue
      error ->
        {:raised, error, System.monotonic_time(:microsecond) - start_time}
    catch
      :exit, reason ->
        {:exit, reason, System.monotonic_time(:microsecond) - start_time}

      # Q-27: the wrapped fun may signal failure by throwing (the S4
      # Service throws the provider's `{:error, _}` return to route
      # it around the success wrapper). A thrown `{:error, reason}`
      # is the caller's error signal and is kept distinct from any
      # other thrown value so the recording table can unwrap it
      # verbatim.
      :throw, {:error, reason} ->
        {:thrown_error, reason, System.monotonic_time(:microsecond) - start_time}

      :throw, value ->
        {:thrown, value, System.monotonic_time(:microsecond) - start_time}
    end
  end

  # The record-and-reply table (Q-29 design §4): byte-identical in
  # behaviour to the synchronous executor it replaces — same success
  # and failure recording, same telemetry, same reply shapes,
  # including the Q-27 throw contract and the half-open partial
  # success transition_ref rule. Recording happens against the
  # breaker's CURRENT state, so an outcome that completes after the
  # circuit opened still records (D8); a late success moves counts
  # and health but the :open branch of handle_success/1 never closes
  # the circuit — closing stays with the recovery/probe path.
  defp record_outcome(state, entry, outcome) do
    case outcome do
      {:returned, result, duration} ->
        new_state = handle_success(state)

        # Clear transition_ref after a successful probe that leaves
        # the breaker half-open (partial success) — but only when
        # the completing attempt owns the claim; a closed-state
        # straggler must not steal an in-flight probe's claim.
        final_state =
          if state.state == :half_open and new_state.state == :half_open and
               entry.probe != nil and entry.probe == state.transition_ref do
            %{new_state | transition_ref: nil}
          else
            new_state
          end

        emit_circuit_breaker_telemetry(final_state, :success, %{duration_us: duration})

        {{:ok, result}, final_state}

      {:raised, error, duration} ->
        new_state = handle_failure(state, error)
        new_state = preserve_probe_claim(new_state, state, entry)

        emit_circuit_breaker_telemetry(new_state, :failure, %{
          duration_us: duration,
          error_type: safe_error_type(error)
        })

        {{:error, error}, new_state}

      {:exit, reason, _duration} ->
        new_state = handle_failure(state, reason)
        new_state = preserve_probe_claim(new_state, state, entry)
        emit_circuit_breaker_telemetry(new_state, :failure, %{exit_reason: reason})

        {{:error, {:exit, reason}}, new_state}

      {:thrown_error, reason, duration} ->
        new_state = handle_failure(state, {:error, reason})
        new_state = preserve_probe_claim(new_state, state, entry)

        emit_circuit_breaker_telemetry(new_state, :failure, %{
          duration_us: duration,
          error_type: safe_error_type(reason)
        })

        {{:error, reason}, new_state}

      {:thrown, value, duration} ->
        new_state = handle_failure(state, {:throw, value})
        new_state = preserve_probe_claim(new_state, state, entry)

        emit_circuit_breaker_telemetry(new_state, :failure, %{
          duration_us: duration,
          error_type: :throw
        })

        {{:error, {:throw, value}}, new_state}
    end
  end

  # handle_failure/2 clears transition_ref unconditionally — correct
  # when the completing attempt owns the claim (the synchronous
  # executor's world, where only one attempt could exist). With
  # concurrent closed-state attempts, a failure recorded by a
  # straggler must not clear a different in-flight probe's claim.
  defp preserve_probe_claim(new_state, pre_state, entry) do
    if pre_state.transition_ref != nil and entry.probe != pre_state.transition_ref do
      %{new_state | transition_ref: pre_state.transition_ref}
    else
      new_state
    end
  end

  defp cancel_deadline_timer(nil), do: nil

  defp cancel_deadline_timer(timer) do
    Process.cancel_timer(timer)
    nil
  end

  defp handle_success(state) do
    new_success_count = state.success_count + 1
    new_health_score = min(1.0, state.health_score + 0.1)

    # Add to success history (keep last 100)
    new_success_history =
      add_to_history(state.success_history, System.monotonic_time(:millisecond), 100)

    new_state = %{
      state
      | success_count: new_success_count,
        health_score: new_health_score,
        success_history: new_success_history
    }

    case state.state do
      :half_open ->
        if new_success_count >= state.success_threshold do
          transition_to_closed(new_state)
        else
          # Don't clear transition_ref here - let the original requester clear it
          new_state
        end

      _ ->
        new_state
    end
  end

  defp handle_failure(state, error) do
    now = System.monotonic_time(:millisecond)
    new_failure_count = state.failure_count + 1
    new_health_score = max(0.0, state.health_score - 0.2)

    # Add to failure history (keep last 100)
    new_failure_history = add_to_history(state.failure_history, now, 100)

    new_state = %{
      state
      | failure_count: new_failure_count,
        last_failure_time: now,
        health_score: new_health_score,
        failure_history: new_failure_history,
        # Clear transition ref on failure
        transition_ref: nil
    }

    Logger.warning("Circuit breaker '#{state.name}' recorded failure: #{inspect(error)}")

    if should_open_circuit?(new_state) do
      transition_to_open(new_state)
    else
      new_state
    end
  end

  defp should_open_circuit?(state) do
    state.failure_count >= state.adaptive_threshold
  end

  # One clock governs recovery (design B10): the backoff deadline
  # stored at transition_to_open/1. Before this fix the call path
  # compared elapsed time against the bare `timeout_ms`, so under
  # traffic the breaker probed at the base timeout no matter how far
  # the exponential backoff had pushed the scheduled recovery.
  defp should_attempt_recovery?(state) do
    case state.recovery_deadline do
      nil ->
        # No backoff was scheduled (e.g. the state was forced open):
        # fall back to the base-timeout check against the last failure.
        case state.last_failure_time do
          nil ->
            true

          last_failure ->
            elapsed = System.monotonic_time(:millisecond) - last_failure
            elapsed >= state.timeout_ms
        end

      deadline ->
        System.monotonic_time(:millisecond) >= deadline
    end
  end

  defp transition_to_open(state) do
    Logger.warning("Circuit breaker '#{state.name}' opening (failures: #{state.failure_count})")

    # Schedule recovery attempt with exponential backoff. The jitter
    # is computed once, here: the stored deadline and the timer are
    # the same instant, and the call path gates on the deadline.
    backoff_time = calculate_backoff(state.failure_count, state.timeout_ms)
    recovery_deadline = System.monotonic_time(:millisecond) + backoff_time
    _ = cancel_recovery_timer(state.recovery_timer)
    recovery_timer = Process.send_after(self(), :attempt_recovery, backoff_time)

    emit_circuit_breaker_telemetry(state, :opened)

    # Notify S3 control system
    notify_s3_control(state.name, :circuit_opened, %{
      failure_count: state.failure_count,
      health_score: state.health_score
    })

    %{
      state
      | state: :open,
        success_count: 0,
        recovery_timer: recovery_timer,
        recovery_deadline: recovery_deadline,
        # Clear transition ref when opening
        transition_ref: nil
    }
  end

  defp transition_to_half_open(state) do
    Logger.info("Circuit breaker '#{state.name}' transitioning to half-open")
    emit_circuit_breaker_telemetry(state, :half_opened)

    %{
      state
      | state: :half_open,
        success_count: 0,
        recovery_timer: cancel_recovery_timer(state.recovery_timer),
        # The deadline is consumed by the transition
        recovery_deadline: nil
        # Keep transition_ref until success/failure clears it
    }
  end

  defp transition_to_closed(state) do
    Logger.info("Circuit breaker '#{state.name}' closing (recovered)")
    emit_circuit_breaker_telemetry(state, :closed)

    # Notify S3 control system of recovery
    notify_s3_control(state.name, :circuit_recovered, %{
      success_count: state.success_count,
      health_score: state.health_score
    })

    %{
      state
      | state: :closed,
        failure_count: 0,
        success_count: 0,
        recovery_deadline: nil,
        # Clear transition ref when closing
        transition_ref: nil
    }
  end

  defp update_adaptive_threshold(state, health_metrics) do
    # Adapt threshold based on system health
    system_health = Map.get(health_metrics, :overall_health, 0.5)
    error_rate = Map.get(health_metrics, :error_rate, 0.1)

    # Calculate new threshold using exponential moving average
    base_threshold = state.failure_threshold
    health_factor = if system_health > 0.8, do: 1.2, else: 0.8
    error_factor = max(0.5, 1.0 - error_rate)

    suggested_threshold = base_threshold * health_factor * error_factor

    new_adaptive_threshold =
      state.adaptive_threshold * (1 - state.adaptation_rate) +
        suggested_threshold * state.adaptation_rate

    # Clamp to reasonable bounds
    clamped_threshold = max(2, min(20, new_adaptive_threshold))

    if abs(clamped_threshold - state.adaptive_threshold) > 1 do
      Logger.debug(
        "Circuit breaker '#{state.name}' adaptive threshold: #{state.adaptive_threshold} -> #{clamped_threshold}"
      )
    end

    %{state | adaptive_threshold: clamped_threshold}
  end

  defp calculate_backoff(failure_count, base_timeout) do
    # Exponential backoff with jitter - cap exponent to prevent overflow
    # Cap at 2^10 = 1024x multiplier
    safe_exponent = min(failure_count - 1, 10)
    # Max 5 minutes
    exponential = min(base_timeout * :math.pow(2, safe_exponent), 300_000)

    # True ±10% jitter
    jitter_percent = 0.1
    max_jitter = trunc(exponential * jitter_percent)

    # Generate jitter in range [-max_jitter, +max_jitter]
    if max_jitter > 0 do
      jitter = :rand.uniform(2 * max_jitter + 1) - max_jitter - 1
      # Ensure positive result
      max(1, trunc(exponential + jitter))
    else
      trunc(exponential)
    end
  end

  defp add_to_history(history, timestamp, max_size) do
    new_history = :queue.in(timestamp, history)

    if :queue.len(new_history) > max_size do
      {_, trimmed} = :queue.out(new_history)
      trimmed
    else
      new_history
    end
  end

  defp cancel_recovery_timer(nil), do: nil

  defp cancel_recovery_timer(timer) do
    Process.cancel_timer(timer)
    nil
  end

  defp emit_circuit_breaker_telemetry(state, event, metadata \\ %{}) do
    base_metadata = %{
      circuit_breaker: state.name,
      state: state.state,
      health_score: state.health_score,
      adaptive_threshold: state.adaptive_threshold
    }

    full_metadata = Map.merge(base_metadata, metadata)

    measurements = %{
      failure_count: state.failure_count,
      success_count: state.success_count,
      health_score: state.health_score,
      adaptive_threshold: state.adaptive_threshold,
      state_numeric: state_to_numeric(state.state)
    }

    # Emit the specific event
    :telemetry.execute([:cyb, :circuit_breaker, event], measurements, full_metadata)

    # Emit state gauge metric for Prometheus
    :telemetry.execute([:cyb, :circuit_breaker, :state], measurements, full_metadata)

    # Emit current counts as gauges for dashboards
    :telemetry.execute([:cyb, :circuit_breaker, :failure_count], measurements, full_metadata)
    :telemetry.execute([:cyb, :circuit_breaker, :success_count], measurements, full_metadata)
    :telemetry.execute([:cyb, :circuit_breaker, :health_score], measurements, full_metadata)
    :telemetry.execute([:cyb, :circuit_breaker, :adaptive_threshold], measurements, full_metadata)

    # Emit operation duration if available
    if Map.has_key?(metadata, :duration_us) do
      duration_measurements = %{duration: metadata.duration_us}

      :telemetry.execute(
        [:cyb, :circuit_breaker, :operation_duration],
        duration_measurements,
        full_metadata
      )
    end
  end

  # Convert circuit breaker state to numeric for Prometheus gauges
  defp state_to_numeric(:closed), do: 0
  defp state_to_numeric(:open), do: 1
  defp state_to_numeric(:half_open), do: 2

  defp attach_health_monitoring(name) do
    # Subscribe to system health updates
    :telemetry.attach(
      {:circuit_breaker_health, name},
      [:cybernetic, :system, :health],
      &__MODULE__.handle_health_monitoring/4,
      name
    )
  end

  @doc false
  def handle_health_monitoring(_event, measurements, _metadata, name) do
    GenServer.cast(via_name(name), {:health_update, measurements})
  end

  defp notify_s3_control(breaker_name, event, data) do
    case Process.whereis(Cybernetic.VSM.System3.ControlSupervisor) do
      nil ->
        Logger.debug("S3 ControlSupervisor not available for circuit breaker notification")

      pid ->
        GenServer.cast(pid, {:circuit_breaker_event, breaker_name, event, data})
    end
  end

  defp safe_error_type(error) when is_exception(error), do: error.__struct__
  defp safe_error_type(error) when is_atom(error), do: error
  defp safe_error_type(error) when is_tuple(error) and tuple_size(error) > 0, do: elem(error, 0)
  defp safe_error_type(error) when is_tuple(error), do: :empty_tuple
  defp safe_error_type(_error), do: :unknown
end
