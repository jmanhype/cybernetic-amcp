defmodule Cybernetic.Health.Monitor do
  @moduledoc """
  Health monitoring service for the entire VSM system.
  Tracks the health of all components and provides a unified health status.
  """
  use GenServer
  require Logger

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  # 5 seconds
  @check_interval 5_000
  # Number of failed checks before marking unhealthy
  @unhealthy_threshold 3
  # Breaker health-score bands, matching the alert thresholds in
  # Cybernetic.Core.Resilience.CircuitBreakerAlerts
  @breaker_critical_health 0.2
  @breaker_warning_health 0.5

  defstruct [
    :checks,
    :status,
    :last_check,
    :failures
  ]

  # Public API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def status do
    GenServer.call(__MODULE__, :status)
  catch
    :exit, _ -> %{status: :unknown, error: "Health monitor not running"}
  end

  def detailed_status do
    GenServer.call(__MODULE__, :detailed_status)
  catch
    :exit, _ -> %{status: :unknown, error: "Health monitor not running"}
  end

  def check_component(component) do
    GenServer.call(__MODULE__, {:check_component, component})
  catch
    :exit, _ -> {:error, "Health monitor not running"}
  end

  # Server Callbacks

  @impl true
  def init(_opts) do
    state = %__MODULE__{
      checks: %{},
      status: :initializing,
      last_check: nil,
      failures: %{}
    }

    # Schedule first health check
    Process.send_after(self(), :perform_checks, 1000)

    Logger.info("Health Monitor initialized")
    {:ok, state}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply, %{status: state.status, last_check: state.last_check}, state}
  end

  @impl true
  def handle_call(:detailed_status, _from, state) do
    detailed = %{
      overall_status: state.status,
      last_check: state.last_check,
      components: state.checks,
      failures: state.failures
    }

    {:reply, detailed, state}
  end

  @impl true
  def handle_call({:check_component, component}, _from, state) do
    result = perform_component_check(component)
    {:reply, result, state}
  end

  @impl true
  def handle_info({:telemetry_event, _metadata, _measurements}, state) do
    # Ignore telemetry events - they're handled elsewhere
    {:noreply, state}
  end

  @impl true
  def handle_info(:perform_checks, state) do
    # Emit the circuit breaker health event (Q-16 / design B9) first:
    # the producer the alert correlation logic and the Prometheus
    # series were written against, supplied on this existing check
    # cycle. It is independent of the component checks below.
    emit_circuit_breaker_health()

    # Perform all health checks
    new_checks = %{
      rabbitmq: check_rabbitmq(),
      redis: check_redis(),
      prometheus: check_prometheus(),
      vsm_layers: check_vsm_layers(),
      s4_service: check_s4_service(),
      memory_system: check_memory_system(),
      disk_space: check_disk_space(),
      memory_usage: check_memory_usage()
    }

    # Update failure counts
    new_failures = update_failures(state.failures, new_checks)

    # Determine overall status
    overall_status = determine_overall_status(new_checks, new_failures)

    # Broadcast status change if needed
    if overall_status != state.status do
      broadcast_status_change(overall_status, new_checks)
    end

    new_state = %{
      state
      | checks: new_checks,
        status: overall_status,
        last_check: DateTime.utc_now(),
        failures: new_failures
    }

    # Schedule next check
    Process.send_after(self(), :perform_checks, @check_interval)

    {:noreply, new_state}
  end

  # Private Functions

  # Emits [:cybernetic, :health, :circuit_breakers] with the union key
  # set both consumers were written against (design G8): the five
  # count measurements the Prometheus definitions at
  # telemetry/prometheus.ex expect, plus overall and per-breaker
  # status metadata for CircuitBreakerAlerts.process_health_update/1.
  # Counts are computed from the breakers' own status surface
  # (AdaptiveCircuitBreaker.get_state/1) over every breaker in the
  # breaker Registry.
  defp emit_circuit_breaker_health do
    individual_status =
      breaker_names()
      |> Enum.map(fn name -> {name, classify_breaker(breaker_stats(name))} end)
      |> Enum.reject(fn {_name, status} -> status == :unknown end)
      |> Map.new()

    counts =
      Enum.reduce(
        individual_status,
        %{healthy: 0, warning: 0, degraded: 0, critical: 0},
        fn {_name, status}, acc -> Map.update!(acc, status, &(&1 + 1)) end
      )

    measurements = %{
      healthy_count: counts.healthy,
      warning_count: counts.warning,
      degraded_count: counts.degraded,
      critical_count: counts.critical,
      total_count: map_size(individual_status)
    }

    :telemetry.execute(
      [:cybernetic, :health, :circuit_breakers],
      measurements,
      %{
        overall_status: breaker_overall_status(counts),
        individual_status: individual_status
      }
    )
  end

  defp breaker_names do
    registry = AdaptiveCircuitBreaker.Registry

    if Process.whereis(registry) do
      Registry.select(registry, [{{:"$1", :_, :_}, [], [:"$1"]}])
    else
      []
    end
  catch
    # Q-26 §3.4: the Registry died between the whereis and the select.
    # The name list is best-effort per cycle — an empty list on
    # registry death is honest; a dead Monitor is not.
    :exit, _ -> []
  end

  defp breaker_stats(name) do
    AdaptiveCircuitBreaker.get_state(name)
  catch
    # The breaker died between listing and lookup; it is simply not
    # counted this cycle.
    :exit, _ -> nil
  end

  # A breaker's status, state first: open is critical, half-open is
  # the degraded/recovering state; a closed breaker is classified by
  # its health score against the alert thresholds.
  defp classify_breaker(nil), do: :unknown
  defp classify_breaker(%{state: :open}), do: :critical
  defp classify_breaker(%{state: :half_open}), do: :degraded

  defp classify_breaker(%{health_score: score}) when score < @breaker_critical_health,
    do: :critical

  defp classify_breaker(%{health_score: score}) when score < @breaker_warning_health, do: :warning

  # A closed breaker at or above the warning band is the classifiable
  # healthy case (previously reached through the catch-all below).
  defp classify_breaker(%{state: :closed}), do: :healthy

  # Q-26 §3.4: anything else is a state that cannot be classified —
  # :unknown, never healthy-by-default.
  defp classify_breaker(_stats), do: :unknown

  defp breaker_overall_status(counts) do
    cond do
      counts.critical > 0 -> :critical
      counts.degraded > 0 -> :degraded
      counts.warning > 0 -> :warning
      true -> :healthy
    end
  end

  # Q-38: the RabbitMQ connection attempt runs in a spawned,
  # monitored (never linked) process under a bounded wait.
  # AMQP.Connection.open/1 returns promptly for an absent broker
  # ({:error, :econnrefused}), but a broker that accepts TCP and
  # never speaks AMQP blocks the handshake with no bound the caller
  # can see — in the Monitor that wedged the whole check cycle
  # inside handle_info: no cycle ever completed, last_check never
  # advanced, and detailed_status went unanswered (SLATE-L78-PROBE
  # in-situ stall). The Q-26 pattern is mechanism-matched per check:
  # this failure is a BLOCK, not an exit, so the fix is a bounded
  # wait, not a catch.
  @rabbitmq_open_timeout 5_000

  defp check_rabbitmq do
    try do
      config = Application.get_env(:cybernetic, :amqp, [])

      # No fallback URL: without a configured AMQP URL there is no
      # broker to check. Never connect with embedded credentials.
      case config[:url] do
        url when is_binary(url) and url != "" ->
          rabbitmq_open(url)

        _ ->
          :unhealthy
      end
    rescue
      _ -> :unhealthy
    end
  end

  defp rabbitmq_open(url) do
    parent = self()
    ref = make_ref()

    {pid, monitor_ref} =
      spawn_monitor(fn ->
        send(parent, {ref, rabbitmq_connect(url)})
      end)

    receive do
      {^ref, status} ->
        Process.demonitor(monitor_ref, [:flush])
        status

      {:DOWN, ^monitor_ref, :process, ^pid, _reason} ->
        # The opener died before reporting (e.g. the AMQP client
        # raised out of open/1): the broker did not answer.
        :unhealthy
    after
      @rabbitmq_open_timeout ->
        # Silent broker: the handshake never completes. Kill the
        # opener and report the broker unhealthy — the Monitor's
        # cycle completes and reschedules instead of wedging.
        Process.exit(pid, :kill)
        Process.demonitor(monitor_ref, [:flush])
        :unhealthy
    end
  end

  defp rabbitmq_connect(url) do
    case AMQP.Connection.open(url) do
      {:ok, conn} ->
        AMQP.Connection.close(conn)
        :healthy

      _ ->
        :unhealthy
    end
  end

  # Q-26 §3.3: rewritten in place. The connection is de-linked
  # immediately after start (an abnormal Redix exit must never kill
  # the non-trapping Monitor through the link), BOTH branches issue
  # the PING — :healthy is returned only on {:ok, "PONG"} — the stop
  # is bounded and exit-tolerant, and the command timeout exit is
  # caught. The password branch is tried whenever the no-password
  # attempt does not produce a PONG (against a requirepass server the
  # no-password PING is answered NOAUTH, which is exactly when the
  # password attempt is the honest next step). Q-40: the password
  # branch uses only the configured Redis credential - parsed from
  # REDIS_URL when set, else the REDIS_PASSWORD env var - and is
  # skipped entirely when neither is configured (no-password attempt
  # only). No credential literal is shipped in this module.
  defp check_redis do
    if redis_ping([]) or redis_ping_with_configured_password() do
      :healthy
    else
      :unhealthy
    end
  end

  defp redis_ping_with_configured_password do
    case configured_redis_password() do
      nil -> false
      password -> redis_ping(password: password)
    end
  end

  defp configured_redis_password do
    case System.get_env("REDIS_URL") do
      url when is_binary(url) and url != "" ->
        case URI.parse(url) do
          %URI{userinfo: userinfo} when is_binary(userinfo) ->
            userinfo
            |> String.split(":")
            |> List.last()
            |> URI.decode()
            |> nonempty_or_nil()

          _ ->
            redis_password_env()
        end

      _ ->
        redis_password_env()
    end
  end

  defp redis_password_env do
    System.get_env("REDIS_PASSWORD") |> nonempty_or_nil()
  end

  defp nonempty_or_nil(""), do: nil
  defp nonempty_or_nil(value), do: value

  defp redis_ping(opts) do
    case Redix.start_link(Keyword.merge([host: "localhost", port: 6379], opts)) do
      {:ok, conn} ->
        # De-link immediately: this connection's death is never the
        # Monitor's death.
        Process.unlink(conn)

        pong? =
          try do
            Redix.command(conn, ["PING"]) == {:ok, "PONG"}
          catch
            # Redix.command/2's timeout exit: no PONG arrived in time.
            :exit, _ -> false
          end

        stop_redis(conn)
        pong?

      _ ->
        false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  defp stop_redis(conn) do
    GenServer.stop(conn, :normal, 1_000)
  catch
    # The connection already died mid-check; that is the answer the
    # check recorded, not a new failure.
    :exit, _ -> :ok
  end

  defp check_prometheus do
    try do
      case HTTPoison.get("http://localhost:9090/-/healthy") do
        {:ok, %{status_code: 200}} -> :healthy
        _ -> :unhealthy
      end
    rescue
      _ -> :unhealthy
    end
  end

  defp check_vsm_layers do
    layers = [:system1, :system2, :system3, :system4, :system5]

    results =
      Enum.map(layers, fn layer ->
        process_name =
          case layer do
            :system1 -> Cybernetic.VSM.System1.Operational
            :system2 -> Cybernetic.VSM.System2.Coordinator
            :system3 -> Cybernetic.VSM.System3.Control
            :system4 -> Cybernetic.VSM.System4.Service
            :system5 -> Cybernetic.VSM.System5.Policy
          end

        case Process.whereis(process_name) do
          nil ->
            {layer, :down}

          pid when is_pid(pid) ->
            if Process.alive?(pid) do
              {layer, :healthy}
            else
              {layer, :unhealthy}
            end
        end
      end)

    Map.new(results)
  end

  # Q-26 §3.2: the S4 predicate. Service.stats/0 swallows the noproc
  # exit internally and returns %{error: "Service not running"}, so
  # absence is classified by the RETURN SHAPE, not by any wrapper:
  # live iff the map has no :error key and carries the :total_requests
  # key of the live stats shape (service.ex handle_call(:stats)). A
  # map with an :error key is the absent value (§4); any other shape
  # is :unhealthy — an unreadable reply is a failure, not a pass.
  # Non-noproc exits (a hung or mid-call-dead Service) are caught
  # here and also read :unhealthy.
  defp check_s4_service do
    case Cybernetic.VSM.System4.Service.stats() do
      %{error: _} ->
        :down

      stats when is_map(stats) ->
        if Map.has_key?(stats, :total_requests), do: :healthy, else: :unhealthy

      _ ->
        :unhealthy
    end
  rescue
    _ -> :unhealthy
  catch
    # {:noproc, _} cannot occur today (the callee swallows it) but is
    # mapped to the absent value defensively if the callee changes.
    :exit, {:noproc, _} -> :down
    :exit, _ -> :unhealthy
  end

  # Q-26 §3.1: Memory.stats/0 is a bare GenServer.call — when Memory
  # is absent the call EXITS with {:noproc, _}, which rescue cannot
  # catch (bar B1 reproduces the Monitor's death with exactly that
  # reason on the pristine tree). The exit reason decides the value:
  # noproc is absence (:down, §4); a timeout means the process exists
  # and is not answering (:unhealthy).
  defp check_memory_system do
    stats = Cybernetic.VSM.System4.Memory.stats()

    if is_map(stats) && Map.has_key?(stats, :total_entries) do
      :healthy
    else
      :unhealthy
    end
  rescue
    _ -> :unhealthy
  catch
    :exit, {:noproc, _} -> :down
    :exit, {:timeout, _} -> :unhealthy
    :exit, _ -> :unhealthy
  end

  # Q-26 §3.5: the pre-fix probe (bar B8, build evidence) found
  # :os_mon STARTED in this environment — rabbit_common, in the dep
  # tree, lists it in its applications — and both sampler calls
  # returning normally. No exit wrap was earned by the probe, so none
  # is added here.
  defp check_disk_space do
    case :disksup.get_disk_data() do
      [_ | _] = disks ->
        # Check if any disk is above 90% usage
        critical =
          Enum.any?(disks, fn {_mount, _size, usage} ->
            usage > 90
          end)

        if critical, do: :critical, else: :healthy

      _ ->
        :unknown
    end
  end

  defp check_memory_usage do
    case :memsup.get_memory_data() do
      # Q-26 §3.5 (G9): a sample with total <= 0 is no usable sample —
      # :unknown before any arithmetic (the unguarded division raised
      # ArithmeticError on a zero total).
      {total, _allocated, _worst} when is_integer(total) and total > 0 ->
        usage_percent = :erlang.memory(:total) / total * 100

        cond do
          usage_percent > 90 -> :critical
          usage_percent > 75 -> :warning
          true -> :healthy
        end

      _ ->
        :unknown
    end
  end

  defp perform_component_check(component) do
    case component do
      :rabbitmq -> check_rabbitmq()
      :redis -> check_redis()
      :prometheus -> check_prometheus()
      :vsm_layers -> check_vsm_layers()
      :s4_service -> check_s4_service()
      :memory_system -> check_memory_system()
      :disk_space -> check_disk_space()
      :memory_usage -> check_memory_usage()
      _ -> {:error, "Unknown component"}
    end
  end

  defp update_failures(failures, checks) do
    Enum.reduce(checks, failures, fn {component, status}, acc ->
      case status do
        :healthy ->
          Map.delete(acc, component)

        # Q-26 §4: absence counts exactly like failure — it
        # increments here and clears on :healthy above, instead of
        # freezing a stale count in place.
        status when status in [:unhealthy, :down] ->
          Map.update(acc, component, 1, &(&1 + 1))

        _ ->
          acc
      end
    end)
  end

  defp determine_overall_status(checks, failures) do
    unhealthy_count = Enum.count(failures, fn {_k, v} -> v >= @unhealthy_threshold end)
    critical_components = [:rabbitmq, :vsm_layers]

    critical_unhealthy =
      Enum.any?(critical_components, fn comp ->
        case checks[comp] do
          :unhealthy ->
            Map.get(failures, comp, 0) >= @unhealthy_threshold

          %{} = layer_checks when comp == :vsm_layers ->
            Enum.any?(layer_checks, fn {_layer, status} -> status != :healthy end)

          _ ->
            false
        end
      end)

    cond do
      critical_unhealthy -> :critical
      unhealthy_count > 2 -> :degraded
      unhealthy_count > 0 -> :warning
      true -> :healthy
    end
  end

  defp broadcast_status_change(new_status, checks) do
    :telemetry.execute(
      [:cybernetic, :health, :status_change],
      %{status: new_status},
      %{checks: checks}
    )

    Logger.info("Health status changed to: #{new_status}")
  end
end
