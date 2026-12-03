# EXECUTION CONSTRAINT — READ FIRST

Everything you need is in this prompt. Do NOT use tools, do NOT read files, do NOT explore the repository — the full code under review is quoted below. Answer in ONE response with the complete verdict list, GATES, and MISSED sections in the required format. Tool use will exhaust your turns and fail the review.

# REFUTATION BRIEF — WC (weaponized curiosity) review of a design document

You are an adversarial reviewer from a different model family than the design's author. Your mandate is to REFUTE the design below — not to praise it, not to summarize it neutrally. Attack it. Where a claim cannot be refuted, say so plainly; where it can, show the counterexample or the missing case. Output a per-claim verdict list and a gates list, in the format at the end.

The subject: an Elixir/OTP codebase (cybernetic-amcp) at commit 2a5e070. The design concerns `Cybernetic.Health.Monitor`, a GenServer that runs a health-check cycle every 5 seconds.

## The four attack surfaces (address all four)

1. **The mechanism claim.** The design claims `check_memory_system/0` wraps `Memory.stats/0` in `try/rescue`, that `rescue` does not catch exits, and that a `GenServer.call` to an unregistered name exits with a noproc tuple, killing the Monitor mid-cycle (discarding the whole checks map and preventing rescheduling). Attack the mechanism: is the exit shape right? Is the propagation right? Does anything else in the call path (the Monitor's own supervision, try/catch semantics in Elixir, the shape of `GenServer.call/2` with no timeout) break or soften the claimed chain? Does the "hung target" variant (5 s default call timeout exit) actually behave as claimed?

2. **The sibling sweep's completeness.** The design tabulates every check in the cycle and classifies absent-target behaviour, claiming: 1 confirmed crash (the defect), 1 masked-absence sibling (`check_s4_service` reports `:healthy` for an absent Service), 2 unverified same-shape calls (disksup/memsup via os_mon), everything else safe. Attack the sweep: are there checks or call paths in monitor.ex it misclassified or missed? What about the wider Health tree (Collector, WebSocket, Supervisor — excerpts below)? What about indirect calls (functions the checks call that themselves call named processes)? Is the "safe" verdict for the RabbitMQ/Redis/Prometheus checks actually earned?

3. **The false-:healthy finding.** The design claims `check_s4_service` returns `:healthy` when the S4 Service is absent, because `Service.stats/0` catches noproc itself and returns a map with an error key, and the check tests `is_map(stats)`. Verify or refute against the code excerpts. If true, is `:healthy` really the outcome — trace the exact expression.

4. **Option C vs Option A.** The design recommends Option C (a shared safe-call helper in monitor.ex applied to the memory check, the s4 check, and the disksup/memsup pair, absent reported as `:down`; ~20 lines, one file) over Option A (catch the exit at the memory call site only; ~3 lines). Attack the recommendation: does the helper actually fix the s4 false-healthy, or does it just move the problem? Is `:down` the right absent value, or does it corrupt the overall-status accounting elsewhere (read how overall status and failures are computed in monitor.ex)? Does wrapping disksup/memsup "cover by construction" a pair the design admits is UNVERIFIED — is that sound engineering or speculation baked into a fix? Is there a cheaper or more correct option the design didn't price?

## Supporting code (all at commit 2a5e070)

### lib/cybernetic/health/monitor.ex (FULL FILE)
```elixir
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
  defp classify_breaker(_stats), do: :healthy

  defp breaker_overall_status(counts) do
    cond do
      counts.critical > 0 -> :critical
      counts.degraded > 0 -> :degraded
      counts.warning > 0 -> :warning
      true -> :healthy
    end
  end

  defp check_rabbitmq do
    try do
      config = Application.get_env(:cybernetic, :amqp, [])

      # No fallback URL: without a configured AMQP URL there is no
      # broker to check. Never connect with embedded credentials.
      case config[:url] do
        url when is_binary(url) and url != "" ->
          case AMQP.Connection.open(url) do
            {:ok, conn} ->
              AMQP.Connection.close(conn)
              :healthy

            _ ->
              :unhealthy
          end

        _ ->
          :unhealthy
      end
    rescue
      _ -> :unhealthy
    end
  end

  defp check_redis do
    try do
      # Try without password first (local dev)
      case Redix.start_link(host: "localhost", port: 6379) do
        {:ok, conn} ->
          case Redix.command(conn, ["PING"]) do
            {:ok, "PONG"} ->
              GenServer.stop(conn)
              :healthy

            _ ->
              GenServer.stop(conn)
              :unhealthy
          end

        _ ->
          # Try with password (production)
          case Redix.start_link(host: "localhost", port: 6379, password: "[REDACTED — Q-40 scrubbed default]") do
            {:ok, conn} ->
              GenServer.stop(conn)
              :healthy

            _ ->
              :unhealthy
          end
      end
    rescue
      _ -> :unhealthy
    end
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

  defp check_s4_service do
    try do
      stats = Cybernetic.VSM.System4.Service.stats()

      if is_map(stats) do
        :healthy
      else
        :unhealthy
      end
    rescue
      _ -> :unhealthy
    end
  end

  defp check_memory_system do
    try do
      stats = Cybernetic.VSM.System4.Memory.stats()

      if is_map(stats) && Map.has_key?(stats, :total_entries) do
        :healthy
      else
        :unhealthy
      end
    rescue
      _ -> :unhealthy
    end
  end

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
      {total, _allocated, _worst} ->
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

        :unhealthy ->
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

```

### lib/cybernetic/vsm/system4/memory.ex — stats/0 (around lines 88-94)
```elixir
  end

  @doc """
  Get memory statistics.
  """
  def stats do
    GenServer.call(__MODULE__, :stats)
  end

  # GenServer callbacks

```

### lib/cybernetic/vsm/system4/service.ex — stats/0 and neighbours (lines 60-100)
```elixir
      {:error, :service_unavailable}
  end

  @doc """
  Analyze an episode using intelligent routing.
  """
  def analyze_episode(%Episode{} = episode, opts \\ []) do
    GenServer.call(__MODULE__, {:analyze, episode, opts}, @default_timeout)
  catch
    :exit, {:noproc, _} ->
      # Service not running: report the outage honestly (mop-up M3). The
      # catch is deliberately NOT widened — timeouts and other exits keep
      # propagating, exactly as before.
      Logger.warning("S4 Service not running: analyze_episode/1 returning :service_unavailable")
      {:error, :service_unavailable}
  end

  @doc """
  Get service statistics.
  """
  def stats do
    GenServer.call(__MODULE__, :stats)
  catch
    :exit, {:noproc, _} ->
      %{error: "Service not running"}
  end

  @doc """
  Health check for all providers.
  """
  def health_check do
    GenServer.call(__MODULE__, :health_check, 10_000)
  catch
    :exit, {:noproc, _} ->
      %{status: :down, providers: %{}}
  end

  # Server Callbacks

  @impl true
  def handle_call({:route_episode, episode_map}, _from, state) do
```

### lib/cybernetic/health/supervisor.ex (FULL FILE)
```elixir
defmodule Cybernetic.Health.Supervisor do
  @moduledoc """
  Supervisor for health monitoring and system status tracking.
  """
  use Supervisor

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    children = [
      {Cybernetic.Health.Monitor, []},
      {Cybernetic.Health.Collector, []},
      {Cybernetic.Health.WebSocket, []}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end

```

### Health tree — other call sites (grep extract)
- collector.ex: public API functions at lines 26, 32, 38 each do a GenServer.call to itself followed by a catch clause on the next line; internal rescues at 216-243.
- websocket.ex: lines 24, 28, 32 use GenServer.cast only (no calls).

### mix.exs — application/0
```elixir

  def application do
    [
      extra_applications: [:logger, :runtime_tools],
      mod: {Cybernetic.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
```
(extra_applications is [:logger, :runtime_tools] — os_mon is NOT listed.)

### lib/cybernetic/application.ex — boot contexts (extracts)
- Full tree includes the S4 Memory child (line ~240, shown below) among the main children; health children are appended after the main list.
```elixir
               # VSM AMQP Consumers for the s1/s2/s3/s5 canonical
               # queues (spliced only when AMQP is enabled - see above)
               vsm_amqp_consumer_children,
               # S4 Memory for conversation context
               {Cybernetic.VSM.System4.Memory, []},
               # S3 Rate Limiter for budget management
               {Cybernetic.VSM.System3.RateLimiter, []},
               # JWKS Cache for JWT/OIDC verification (must start before AuthManager)
               {Cybernetic.Security.JWKSCache, []},
```
- health_children() returns the Health.Supervisor plus alert-delivery children when :enable_health_monitoring is true (default true).
- minimal_test_children() boots only: PubSub, NonceBloom, JWKSCache, LockoutStore, AuthManager, MCP Hermes Registry, Integrations Registry, RateLimiter — neither Memory nor the Monitor.

## THE DESIGN UNDER REVIEW (full text)

# Q-26 Design — Health.Monitor dies when a checked subsystem is absent

Census + design at main `2a5e070` (2026-12-01). Queue item Q-26 (`amcp-16of`), observed by backlog branch 4 and deliberately not fixed there. Small item; this design is proportionate. All citations are file:line at `2a5e070`.

## 0. Design principle

**A health monitor's one job is to report the state of things that may be down, absent, or hung. Absence is data, not an exception.** Every subsystem check must return a status value for every reachable state of its target — running, stopped, never started, or not answering — and the cycle must complete and reschedule no matter what any single check finds. A check that can kill the cycle has inverted the dependency: the system loses its health signal at exactly the moment a subsystem is missing. This file already knows the principle — `check_vsm_layers/0` reports absent layers as `:down` (monitor.ex:306-308), `breaker_stats/1` catches `:exit` (monitor.ex:195-201), and the Monitor's own public API catches `:exit` on every call (monitor.ex:33-49). The fix extends the file's own established pattern to the one check that missed it; it invents nothing.

## 1. Census — the defect

**Call site.** `Cybernetic.Health.Monitor.check_memory_system/0` (monitor.ex:336-348) calls `Cybernetic.VSM.System4.Memory.stats/0`, which is a bare `GenServer.call(__MODULE__, :stats)` with no timeout argument and no exit handling (lib/cybernetic/vsm/system4/memory.ex:91-93). The check asks Memory for its stats map and reports `:healthy` iff the map has `:total_entries` (monitor.ex:340).

**Mechanism.** The check wraps the call in `try/rescue` (monitor.ex:337, 345-347). `rescue` catches raised errors only; a `GenServer.call` to an unregistered name **exits** with `{:noproc, …}`, which passes straight through. The exit propagates out of `handle_info(:perform_checks, …)` and terminates the Monitor. Three consequences, all worse than the crash itself:

1. The whole cycle's results are discarded — the checks map (monitor.ex:107-116) is built in one expression, so the five checks evaluated before `memory_system` are lost with it; `state.checks` and `last_check` never update and overall status stays `:initializing`.
2. The reschedule (`Process.send_after(self(), :perform_checks, @check_interval)`, monitor.ex:138) never runs — the Monitor cycles again only if a supervisor restarts it (under `Cybernetic.Health.Supervisor`, one_for_one, health/supervisor.ex:12-20, that means a ~1 s crash loop: first check fires 1 s after init, monitor.ex:63).
3. The same uncaught exit fires for a **hung** Memory, not just an absent one: the default 5 s call timeout exits `{:timeout, …}` through the same hole.

**Boot contexts.** Memory is a full-tree child (application.ex:240) and the Monitor boots after it via `health_children()` (application.ex:282, 388-401) — the full tree is unaffected, as charged. The minimal application tree (`minimal_test_children()`, application.ex:444-465) boots **neither** Memory **nor** the Monitor; the exposure is any context that starts the Monitor without the full tree — branch 4's emitter tests do exactly this (test/cybernetic/health/monitor_circuit_breaker_emitter_test.exs starts the Monitor in the minimal test environment), which is why branch 4 placed `emit_circuit_breaker_health()` first in the cycle (monitor.ex:99-104): the emission lands, then the cycle dies at the memory check.

## 2. Census — sibling sweep

Every check in the cycle (monitor.ex:107-116) plus the emitter path, classified by what happens when its target is absent:

| Check | Target call | Absent-target behaviour | Verdict |
|---|---|---|---|
| `check_memory_system` (:336) | `Memory.stats/0` — bare `GenServer.call` (memory.ex:92) | `:noproc` exit escapes `rescue`, Monitor dies | **THE DEFECT** |
| `check_s4_service` (:322) | `Service.stats/0` — catches `{:noproc, _}` itself (service.ex:82-85) and returns `%{error: "Service not running"}` | No crash — but the check tests `is_map(stats)` (:326), so an **absent S4 Service reports `:healthy`** | **Sibling, opposite symptom: masked absence** |
| `check_vsm_layers` (:292) | `Process.whereis/1` per layer | Absent → `:down` in the report | Safe — the in-file model |
| `emit_circuit_breaker_health` → `breaker_stats` (:195) | `AdaptiveCircuitBreaker.get_state/1` | `catch :exit` → excluded from counts | Safe — the in-file precedent |
| `check_rabbitmq` (:225), `check_redis` (:250), `check_prometheus` (:281) | External systems; failures return error tuples, raises rescued | `:unhealthy` | Safe — no in-tree named-process call, absence cannot exit |
| `check_disk_space` (:350), `check_memory_usage` (:366) | `:disksup.get_disk_data/0`, `:memsup.get_memory_data/0` — calls to `:os_mon` servers; `:os_mon` is **not** in `extra_applications` (mix.exs:28) and nothing in lib/ starts it | **Unverified** — same uncaught-call shape against servers whose presence the app does not guarantee. Never reached in the minimal tree (memory check dies first); not observed to fail in the full tree | **Unverified same-shape pair — the build must probe them (§5, bar B5)** |

**Sibling count: 1 confirmed crash (the defect itself), 1 masked-absence sibling (`check_s4_service`), 2 unverified same-shape calls (disk/memory-usage) that sit behind the defect in evaluation order.** Everything else in the cycle is safe, three of them by patterns this fix should reuse.

## 3. Options

**Option A — catch the exit at the call site.** Add `catch :exit, _ -> <absent status>` to `check_memory_system/0` only, mirroring `breaker_stats/1` in the same file. ~3 lines, 1 file. Fixes the charged defect and the hung-Memory timeout variant. Leaves the s4 masked absence and the unverified pair untouched.

**Option B — whereis-guard before calling.** `Process.whereis(Cybernetic.VSM.System4.Memory)` first, mirroring `check_vsm_layers/0`; call only when present. ~5 lines, 1 file. Clean for absence, but the guard-then-call race remains (Memory can die between the two) and a **hung** Memory still exits through the hole — strictly weaker than A on the timeout variant.

**Option C — a shared safe-call helper for all subsystem checks (RECOMMENDED).** One private helper in monitor.ex (e.g. `safe_stats(module_fun)`) that calls and catches `:exit`, returning a distinguished `:absent` result; applied to `check_memory_system` **and** `check_s4_service` (whose absent case is currently masked as `:healthy` — the helper makes Service's own `%{error: …}` return read as absent, not healthy) **and** wrapped around the disksup/memsup calls so the unverified pair is covered whether or not it is live. ~20 lines, 1 file (monitor.ex only; Memory and Service modules untouched). Every in-tree check then embodies §0's principle through one mechanism, and the next check added to the cycle inherits it.

**Status value for absent (part of all options, decided at D2):** report `:down` — the value `check_vsm_layers` already uses for absent layers. Note the accounting consequence, which is a feature: `update_failures/2` only counts `:unhealthy` (monitor.ex:402-407), so an absent subsystem is *visible in every report* without driving the overall status toward `:critical`/`:degraded` the way a permanently-unhealthy minimal-tree Memory would. Absent ≠ failing; the report says which.

## 4. Recommendation

**Option C, absent reported as `:down`.** A is the honest minimum and is priced as the fallback if Jay wants the narrowest possible diff; C costs ~17 extra lines in one file and closes the whole defect *class* — including the s4 false-healthy, which is arguably the worse symptom (a health report that says healthy for a missing subsystem is the masked-success pattern this project has killed everywhere else). B is not recommended: it misses the hung-target case entirely.

## 5. Build bars (for the future build)

- **B1 — reproduction first:** on pristine `2a5e070`, a test that starts the Monitor with Memory absent reproduces the death (Monitor not alive / cycle never completes) before any fix.
- **B2 — survival + honest report:** with the fix, in the minimal environment (Memory and S4 Service absent), the Monitor survives **two full cycles**, stays alive, `last_check` advances, and `detailed_status` shows `memory_system: :down` and `s4_service: :down` (not `:healthy`, not missing). The existing emitter test file stays green.
- **B3 — no masking anywhere:** grep + test assert no check returns `:healthy` for an absent in-tree target; the chain of status values is exactly what the code returns — no fabricated maps.
- **B4 — full-tree regression:** with Memory booted, `check_memory_system` still reports `:healthy` against a real stats map; full suite vs the 23-name baseline accounting, flake-control protocol for extras; BOOT_OK soak.
- **B5 — the unverified pair is probed, not assumed:** the build's minimal-environment test exercises a full cycle end-to-end, which reaches `check_disk_space`/`check_memory_usage` for the first time with the memory check fixed; if either exits on `:os_mon` absence, it is already covered by the Option C helper (or, under Option A, it is filed as a new queue item with the executed evidence before merge — not silently absorbed).
- **B6 — scope fence:** monitor.ex only (plus tests). No change to `Memory.stats/0`, `Service.stats/0`, either supervisor, or the application tree.

## 6. Test plan

One new test file (test/cybernetic/health/monitor_absent_subsystems_test.exs), async: false, starting the Monitor standalone as the emitter test does:
1. **Absent Memory:** Monitor survives two `:perform_checks` cycles, alive throughout; `detailed_status().components.memory_system == :down`.
2. **Absent S4 Service:** `components.s4_service == :down` (fails on pristine as `:healthy` — the masked-absence proof).
3. **Present Memory:** start `Cybernetic.VSM.System4.Memory` first; `memory_system == :healthy` (guards against a fix that reports everything down).
4. Full-cycle completion in the minimal environment (covers B5's probe of the disk/memsup pair).

## 7. Decisions for Jay

- **D1 — Scope: Option C (helper, all in-tree checks) or Option A (memory call site only)?** Recommended: **C** — one file either way; C closes the class and the s4 false-healthy.
- **D2 — Absent status value: `:down`?** Recommended: **yes** — matches `check_vsm_layers`' existing `:down`, and keeps absence visible without inflating failure counts toward a false `:critical`.
- **D3 — Hung-target coverage: in scope?** The `:exit` catch covers the 5 s timeout exit as well as `:noproc` for free. Recommended: **in** — no extra mechanism, and the test plan's survival bar implicitly covers it.
- **D4 — The unverified disksup/memsup pair: cover by construction (C) or probe-and-queue (A)?** Recommended: **cover by construction under C**; under A, the B5 probe result decides and any live failure is queued with evidence before merge.
- **D5 — WC pass on this design?** Recommended: **skip** — one-file fix, in-file precedents for every mechanism, reproduction bar B1 carries the proof burden. (Jay's call, as always.)

*No code changed by this design. Q-26 stays OPEN until Jay rules.*


## Required output format

For EACH major claim in the design (number them C1, C2, ... as you identify them — cover at minimum: the mechanism claim, each sibling-sweep row's verdict, the false-:healthy finding, the crash-loop consequence claim, the boot-context claim, the Option C recommendation, the :down status-value claim, and each build bar B1-B6 you find attackable):

C-number — claim in one line — VERDICT: SURVIVES | WEAKENED | REFUTED — reason, citing the code above.

Then a section headed GATES listing concrete gates a v2 of this design must carry (things the build must prove or the design must change), each one line, numbered G1, G2, ...

Then a section headed MISSED listing anything the design should have covered and didn't (new siblings, unexamined call paths, wrong line citations you spotted), or "none" if genuinely none.

Be specific and cite file/line from the code provided. Do not invent code you were not shown; where the provided code is insufficient to decide a claim, mark it WEAKENED and name the missing evidence.
