defmodule Cybernetic.Goldrush.Engine do
  @moduledoc """
  The Goldrush rule engine (Phase 2, IP-01): the MATCH layer of
  the reflex arc. Owns the rule registry - rules as data -
  evaluation, per-rule shadow/active modes, verdict recording,
  the Pipeline funnel, and match emission. It does not own the
  TelemetryAlgedonic window (a sibling evaluator with its own
  input contract), the signal entry point (S3's
  `report_algedonic`), or workflow actions (IP-10, Phase 3).

  ## Rules

  Five rules ship in the registry, all born `:shadow`:

  - `burst_traffic` (window) - completions (`[:cybernetic,
    :work, :finished]` + `[:cybernetic, :work, :failed]` from the
    consumer seams) in the window reach
    `max(min_count, multiplier x trailing median)`, the median
    taken over sixty window-sized buckets. Pain scaled
    0.5-0.85 by the ratio to threshold.
  - `denial_spike` (window) - `:budget_denial` audit entries
    (the RateLimiter seam) reach `min_denials` in the window
    AND denials are at least `min_share` of S4 requests
    (denials + completed Router calls, counted from the usage
    events; error-path usage events are not completions). It
    measures budget denials. It was designed as
    `refusal_spike`, but LLM content refusals were metered
    nowhere - and the provider layer actively erased them
    (`map_finish_reason`/`map_stop_reason` fell through to
    `:stop`) - so the rule is named for what it measures
    (WC G3, ruled 2026-11-28). The provider fix and the
    Router's finish-reason telemetry now make refusals
    observable at the Router seam; a future rule may split
    them back out under the old name. Pain 0.75.
  - `cost_anomaly` (window) - the trailing hour's token rate
    (`[:cybernetic, :s4, :usage]`) reaches
    `max(floor_tokens, multiplier x trailing-24h median hourly
    rate)`. **It measures tokens, not dollars** - the only
    prices in this repo are stale hard-coded 2024 per-provider
    constants behind the providers' `cost_usd` field, and the
    rule does not use them (WC H5/A3); it is a spend-rate
    anomaly detector wearing the roadmap's name. Pain scaled
    0.5-0.85 by ratio.
  - `high_latency` (instant) - the Bridge pattern, migrated as
    data: an MCP invocation or a finished work event with
    `duration` over the threshold. Intensity keeps the Bridge's
    scale (>5000 ms: 0.9, >2000 ms: 0.6, else 0.3).
  - `tool_failure_burst` (window) - the honest replacement for
    the Bridge's `security_anomaly`, whose input
    (`[:cybernetic, :agent, :event]` failure counts) never
    existed: failed MCP invocations (`success: false`) reach
    `min_failures` in the window.

  The Bridge's third pattern, `success_flow`, is retired with
  no descendant - success-rate pleasure is the
  TelemetryAlgedonic window's job; a second evaluator would
  double-count pleasure at the source.

  ## Shadow discipline (IP-03)

  Evaluation is identical in both modes. The fork is at
  emission: a `:shadow` match writes a `:rule_match` audit
  record and emits `[:cybernetic, :goldrush, :match]` - and
  nothing else; the shadow path has no code route to
  `report_algedonic`. An `:active` match additionally emits
  through `report_algedonic/4` with a minted `signal_id`,
  subject to per-rule transition gating (emit on entering the
  match state, not while sitting in it) and the
  `signal_cooldown_ms` cooldown.

  Promotion is `set_mode/2` to `:active`: it recomputes the
  rule's statistics from the audit log
  (`Cybernetic.Goldrush.ShadowReport`) and refuses, with named
  reasons, unless the promotion bar is met. The bar is the
  WC-recalibrated one (ruled 2026-11-28, replacing design
  §2.4's AND-gate, whose arithmetic could not certify what it
  claimed): fixtures primary for both error types (>= 100
  evaluated windows, >= 30 true positives, >= 30 near-miss
  negatives, FP share <= 5%, fixture FN = 0); online shadow as
  ecological validation (>= 14 days, >= 200 traffic-bearing
  windows, >= 10 matches with declared drills counting, 100%
  of the deterministically sampled matches labeled, FP share
  <= 10%, zero confirmed FNs with the incident denominator
  printed in the snapshot). The bar's numbers are
  configuration (`:goldrush_promotion`) with the ruled values
  as defaults, so the gate is exercisable in tests at a
  reduced scale. A successful promotion records
  `:rule_mode_changed` with the stats snapshot it was based
  on. Rollback to `:shadow` is the same call, always allowed,
  recorded the same way. No code path promotes a rule
  automatically. A rule stuck in shadow past the anti-limbo
  sunset (60 days / 1,000 traffic-bearing windows) is surfaced
  by the report for a retune / drill / kill ruling.

  While any rule is `:shadow`, the Engine also runs the
  **raw-input tap** (WC G5): every input event it consumes is
  recorded to the audit log as a `:raw_input` entry, so the
  first shadow period's real traffic can be replayed as
  fixtures (`Cybernetic.Goldrush.FixtureReplay`) instead of
  fixtures being authored against the thresholds. The tap is
  the reason this branch had to land with the shadow clock's
  start, not after it.

  ## Design inputs (D7 reading, 2026-11-28)

  Per Jay's ruling, the DeadZen author's 2025 branch artifacts
  were read as design input before this Engine was finalized:
  `lib/iot_processor.ex`, the `goldrush_ex` facade, its plugin
  registry, and its telemetry module on `develop-telemetry`.
  Borrowed at the pattern level (convergent with this design):
  per-handler input/output counters as the statistics surface
  (here: per-rule evaluated/matched/window counters, exposed
  via `get_rules/0` and the audit summaries), and rules loaded
  from application config at start (their plugin loader does
  the same). Consciously not borrowed: `:glc` compiled-query
  dispatch (the artifacts confirm the category finding - even
  the author's own IoT "anomaly detection" is a single-event
  `gt(:temperature, 100)`; no branch of that repo does windows
  or aggregates, which is the expressiveness ground D7 stands
  on, not dormancy); recompile-on-config-update (superseded by
  runtime `set_mode/2` with an audit record); the plugin
  pre-filter chain (this repo's Pipeline already has one); and
  the single-event predicate algebra as a rule language. The
  2025 artifacts are illustrative demos - the facade's
  processed/filtered telemetry branch is dead code (an
  always-true comparison) - so patterns were taken at the idea
  level only, and no dependency was added.

  ## The Pipeline funnel

  The Pipeline's `[:cybernetic, :algedonic]` verdicts are
  consumed here as candidate signals: per-severity-class
  transition gating plus the shared cooldown, then
  `report_algedonic/4` with origin `:goldrush_pipeline`
  (pain 0.75, pleasure 0.5 - the funnel's fixed scale; the
  Pipeline's plugin verdict is binary and carries no
  intensity).
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.ShadowReport
  alias Cybernetic.VSM.System3.ControlSupervisor

  @handler_id "goldrush-engine"

  @input_events [
    [:cybernetic, :work, :finished],
    [:cybernetic, :work, :failed],
    [:cybernetic, :mcp, :tool, :invocation],
    [:cybernetic, :s4, :usage],
    [:cybernetic, :algedonic]
  ]

  @evaluators [:burst_traffic, :denial_spike, :cost_anomaly, :high_latency, :tool_failure_burst]

  defmodule Rule do
    @moduledoc "One registry entry: a rule as data plus its runtime evaluation state."
    defstruct [
      :name,
      :evaluator,
      mode: :shadow,
      params: %{},
      in_match: false,
      last_signal_ms: nil,
      evaluated: 0,
      matched: 0,
      windows: 0,
      traffic_windows: 0,
      window_start_ms: nil,
      window_inputs: 0
    ]

    @type t :: %__MODULE__{
            name: String.t(),
            evaluator: atom(),
            mode: :shadow | :active,
            params: map(),
            in_match: boolean(),
            last_signal_ms: non_neg_integer() | nil,
            evaluated: non_neg_integer(),
            matched: non_neg_integer(),
            windows: non_neg_integer(),
            traffic_windows: non_neg_integer(),
            window_start_ms: non_neg_integer() | nil,
            window_inputs: non_neg_integer()
          }
  end

  # ----------------------------------------------------------------
  # Public API
  # ----------------------------------------------------------------

  @doc "Starts the Engine. Options override the `:goldrush` application config: `:rules`, `:signal_cooldown_ms`, `:summary_flush_ms`, `:tick_ms`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Changes a rule's mode. Promotion to `:active` runs the
  promotion gate (see the moduledoc) and returns
  `{:error, [reason]}` - failing closed - when the bar is not
  met. Rollback to `:shadow` always succeeds. Options:
  `:actor`, `:reason` (both recorded in the audit entry).
  """
  @spec set_mode(String.t(), :shadow | :active, keyword()) ::
          :ok | {:error, [atom()] | :unknown_rule}
  def set_mode(name, mode, opts \\ [])
      when is_binary(name) and mode in [:shadow, :active] do
    GenServer.call(__MODULE__, {:set_mode, name, mode, opts})
  end

  @doc "Registers (or replaces) a rule at runtime. The rule map needs `:name` and `:evaluator`; `:mode` defaults to `:shadow`, `:params` merge over the evaluator's defaults."
  @spec register_rule(map()) :: :ok | {:error, term()}
  def register_rule(rule) when is_map(rule) do
    GenServer.call(__MODULE__, {:register_rule, rule})
  end

  @doc "Returns a per-rule summary: mode, counters, match state."
  @spec get_rules() :: %{String.t() => map()}
  def get_rules do
    GenServer.call(__MODULE__, :get_rules)
  end

  @doc "Runs the periodic evaluations (refusal windows, buffer pruning) immediately."
  @spec evaluate_now() :: :ok
  def evaluate_now do
    GenServer.call(__MODULE__, :evaluate_now)
  end

  @doc "Flushes `:rule_evaluation_summary` audit entries for every rule now and resets the counters."
  @spec flush_summaries() :: :ok
  def flush_summaries do
    GenServer.call(__MODULE__, :flush_summaries)
  end

  @doc """
  Declares a synthetic drill for a rule over the next
  `duration_ms`: records a `:drill_declared` audit entry, and
  matches the rule makes inside the window count as drill
  matches in the shadow report (declared drills count toward
  the online match floor, WC G4 - they are how a quiet system
  generates labeled evidence on purpose).
  """
  @spec declare_drill(String.t(), non_neg_integer()) :: :ok | {:error, :unknown_rule}
  def declare_drill(name, duration_ms \\ 60_000)
      when is_binary(name) and is_integer(duration_ms) and duration_ms > 0 do
    GenServer.call(__MODULE__, {:declare_drill, name, duration_ms})
  end

  @doc false
  @spec handle_telemetry(list(), map(), map(), term()) :: :ok
  def handle_telemetry(event, measurements, metadata, _config) do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      pid -> GenServer.cast(pid, {:telemetry_event, event, measurements, metadata})
    end
  end

  # ----------------------------------------------------------------
  # GenServer
  # ----------------------------------------------------------------

  @impl true
  def init(opts) do
    config = Application.get_env(:cybernetic, :goldrush, [])

    rules =
      (Keyword.get(opts, :rules) || Keyword.get(config, :rules) || default_rules())
      |> Enum.map(&build_rule/1)
      |> Map.new(fn rule -> {rule.name, rule} end)

    case :telemetry.attach_many(@handler_id, @input_events, &__MODULE__.handle_telemetry/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end

    flush_ms =
      Keyword.get(opts, :summary_flush_ms) || Keyword.get(config, :summary_flush_ms) ||
        3_600_000

    tick_ms = Keyword.get(opts, :tick_ms) || Keyword.get(config, :tick_ms) || 5_000

    Process.send_after(self(), :flush_summaries, flush_ms)
    Process.send_after(self(), :tick, tick_ms)

    started = now_ms()

    rules =
      Map.new(rules, fn {name, rule} -> {name, %{rule | window_start_ms: started}} end)

    {:ok,
     %{
       rules: rules,
       work_ts: [],
       mcp_fail_ts: [],
       usage: [],
       completions: [],
       funnel: %{class: nil, at_ms: nil},
       cooldown_ms:
         Keyword.get(opts, :signal_cooldown_ms) ||
           Keyword.get(config, :signal_cooldown_ms) || 300_000,
       flush_ms: flush_ms,
       tick_ms: tick_ms,
       tap_inputs:
         case Keyword.fetch(opts, :tap_inputs) do
           {:ok, value} -> value
           :error -> Keyword.get(config, :tap_inputs, true)
         end,
       period_start_ms: started
     }}
  end

  @impl true
  def terminate(_reason, _state) do
    :telemetry.detach(@handler_id)
    :ok
  end

  @impl true
  def handle_cast({:telemetry_event, [:cybernetic, :work, kind], measurements, meta}, state)
      when kind in [:finished, :failed] do
    tap(state, [:cybernetic, :work, kind], measurements, meta)
    now = now_ms()

    state =
      state
      |> note_input(:burst_traffic)
      |> note_input(:high_latency)

    state = %{state | work_ts: prune([now | state.work_ts], now - 61 * 60_000)}

    state = evaluate_rules(state, :burst_traffic)

    state =
      if kind == :finished and is_number(measurements[:duration]) do
        evaluate_instant(state, :high_latency, measurements[:duration])
      else
        state
      end

    {:noreply, state}
  end

  def handle_cast({:telemetry_event, [:cybernetic, :mcp, :tool, :invocation], meas, meta}, state) do
    tap(state, [:cybernetic, :mcp, :tool, :invocation], meas, meta)

    state =
      state
      |> note_input(:tool_failure_burst)
      |> note_input(:high_latency)

    state =
      if is_number(meas[:duration]) do
        evaluate_instant(state, :high_latency, meas[:duration])
      else
        state
      end

    state =
      if meta[:success] == false do
        now = now_ms()
        state = %{state | mcp_fail_ts: prune([now | state.mcp_fail_ts], now - 301_000)}
        evaluate_rules(state, :tool_failure_burst)
      else
        state
      end

    {:noreply, state}
  end

  def handle_cast({:telemetry_event, [:cybernetic, :s4, :usage], measurements, meta}, state) do
    tap(state, [:cybernetic, :s4, :usage], measurements, meta)
    tokens = (measurements[:tokens_in] || 0) + (measurements[:tokens_out] || 0)
    now = now_ms()
    usage = prune_pairs([{now, tokens} | state.usage], now - 25 * 3_600_000)

    state =
      state
      |> note_input(:cost_anomaly)
      |> note_input(:denial_spike)

    # Completions for denial_spike's share denominator: a usage
    # event the Router marked as an error outcome (branch 2's
    # error-path emission, WC G3) is not a completed request.
    # Events without a status (pre-amendment producers) count
    # as completions.
    state =
      if meta[:status] == :error do
        state
      else
        %{state | completions: prune([now | state.completions], now - 601_000)}
      end

    {:noreply, evaluate_rules(%{state | usage: usage}, :cost_anomaly)}
  end

  def handle_cast({:telemetry_event, [:cybernetic, :algedonic], measurements, meta}, state) do
    tap(state, [:cybernetic, :algedonic], measurements, meta)
    {:noreply, funnel(state, measurements[:severity])}
  end

  def handle_cast(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:get_rules, _from, state) do
    summary =
      Map.new(state.rules, fn {name, rule} ->
        {name,
         %{
           mode: rule.mode,
           evaluator: rule.evaluator,
           evaluated: rule.evaluated,
           matched: rule.matched,
           windows: rule.windows,
           traffic_windows: rule.traffic_windows,
           in_match: rule.in_match
         }}
      end)

    {:reply, summary, state}
  end

  def handle_call({:declare_drill, name, duration_ms}, _from, state) do
    case Map.fetch(state.rules, name) do
      :error ->
        {:reply, {:error, :unknown_rule}, state}

      {:ok, _rule} ->
        now = now_ms()

        Log.record(:drill_declared, %{
          rule: name,
          from: iso8601(now),
          to: iso8601(now + duration_ms)
        })

        {:reply, :ok, state}
    end
  end

  def handle_call(:evaluate_now, _from, state) do
    {:reply, :ok, tick_evaluations(state)}
  end

  def handle_call(:flush_summaries, _from, state) do
    {:reply, :ok, do_flush_summaries(state)}
  end

  def handle_call({:register_rule, rule_map}, _from, state) do
    case build_rule_checked(rule_map) do
      {:ok, rule} -> {:reply, :ok, put_in(state.rules[rule.name], rule)}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:set_mode, name, mode, opts}, _from, state) do
    case Map.fetch(state.rules, name) do
      :error ->
        {:reply, {:error, :unknown_rule}, state}

      {:ok, %{mode: ^mode}} ->
        {:reply, :ok, state}

      {:ok, rule} when mode == :shadow ->
        Log.record(:rule_mode_changed, %{
          rule: name,
          from: rule.mode,
          to: :shadow,
          actor: Keyword.get(opts, :actor, "operator"),
          reason: Keyword.get(opts, :reason, "")
        })

        {:reply, :ok, put_in(state.rules[name], %{rule | mode: :shadow, in_match: false})}

      {:ok, rule} when mode == :active ->
        stats =
          Log.entries_between()
          |> ShadowReport.compute()
          |> Map.get(name, ShadowReport.empty_stats())

        case ShadowReport.promotion_check(stats, ShadowReport.bar(), now_ms()) do
          :ok ->
            Log.record(:rule_mode_changed, %{
              rule: name,
              from: rule.mode,
              to: :active,
              actor: Keyword.get(opts, :actor, "operator"),
              reason: Keyword.get(opts, :reason, ""),
              stats: ShadowReport.snapshot(stats, now_ms())
            })

            {:reply, :ok, put_in(state.rules[name], %{rule | mode: :active})}

          {:error, reasons} ->
            {:reply, {:error, reasons}, state}
        end
    end
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, state.tick_ms)
    {:noreply, tick_evaluations(state)}
  end

  def handle_info(:flush_summaries, state) do
    Process.send_after(self(), :flush_summaries, state.flush_ms)
    {:noreply, do_flush_summaries(state)}
  end

  # ----------------------------------------------------------------
  # Rule construction
  # ----------------------------------------------------------------

  defp default_rules do
    [
      %{name: "burst_traffic", evaluator: :burst_traffic, mode: :shadow},
      %{name: "denial_spike", evaluator: :denial_spike, mode: :shadow},
      %{name: "cost_anomaly", evaluator: :cost_anomaly, mode: :shadow},
      %{name: "high_latency", evaluator: :high_latency, mode: :shadow},
      %{name: "tool_failure_burst", evaluator: :tool_failure_burst, mode: :shadow}
    ]
  end

  defp default_params(:burst_traffic), do: %{window_s: 60, min_count: 50, multiplier: 3}
  defp default_params(:denial_spike), do: %{window_s: 600, min_denials: 10, min_share: 0.2}
  defp default_params(:cost_anomaly), do: %{floor_tokens: 10_000, multiplier: 2}
  defp default_params(:high_latency), do: %{threshold_ms: 1000}
  defp default_params(:tool_failure_burst), do: %{window_s: 300, min_failures: 4}

  defp build_rule(map) do
    case build_rule_checked(map) do
      {:ok, rule} ->
        rule

      {:error, reason} ->
        raise ArgumentError, "invalid Goldrush rule #{inspect(map)}: #{inspect(reason)}"
    end
  end

  defp build_rule_checked(%{name: name, evaluator: evaluator} = map)
       when is_binary(name) and evaluator in @evaluators do
    {:ok,
     %Rule{
       name: name,
       evaluator: evaluator,
       mode: Map.get(map, :mode, :shadow),
       params: Map.merge(default_params(evaluator), Map.get(map, :params, %{}))
     }}
  end

  defp build_rule_checked(_other), do: {:error, :invalid_rule}

  # ----------------------------------------------------------------
  # Evaluation
  # ----------------------------------------------------------------

  defp tick_evaluations(state) do
    now = now_ms()

    state = %{
      state
      | work_ts: prune(state.work_ts, now - 61 * 60_000),
        mcp_fail_ts: prune(state.mcp_fail_ts, now - 301_000),
        usage: prune_pairs(state.usage, now - 25 * 3_600_000),
        completions: prune(state.completions, now - 601_000)
    }

    state = close_windows(state, now)

    # denial_spike's second input stream is the audit log
    # itself: a window holding fresh denials is traffic-bearing
    # for the rule even when no Router call completed in it.
    state =
      if Enum.any?(state.rules, fn {_name, rule} -> rule.evaluator == :denial_spike end) and
           recent_denials?(now) do
        note_input(state, :denial_spike)
      else
        state
      end

    state
    |> evaluate_rules(:denial_spike)
    |> evaluate_rules(:burst_traffic)
    |> evaluate_rules(:cost_anomaly)
    |> evaluate_rules(:tool_failure_burst)
  end

  defp recent_denials?(now) do
    from = DateTime.from_unix!(div(now - 600_000, 1000))
    to = DateTime.from_unix!(div(now, 1000) + 1)

    Log.entries_between(from, to)
    |> Enum.any?(&(&1["type"] == "budget_denial"))
  end

  # Evaluates every rule using the given evaluator against the
  # current buffers, applying transition gating per rule.
  defp evaluate_rules(state, evaluator) do
    Enum.reduce(state.rules, state, fn
      {name, %Rule{evaluator: ^evaluator} = rule}, acc ->
        verdict = verdict_for(rule, acc)
        rule = %{rule | evaluated: rule.evaluated + 1}
        acc = put_in(acc.rules[name], rule)
        apply_verdict(acc, name, verdict)

      {_name, _rule}, acc ->
        acc
    end)
  end

  defp evaluate_instant(state, evaluator, duration) do
    Enum.reduce(state.rules, state, fn
      {name, %Rule{evaluator: ^evaluator} = rule}, acc ->
        rule = %{rule | evaluated: rule.evaluated + 1}
        acc = put_in(acc.rules[name], rule)

        if duration > rule.params.threshold_ms do
          stats = %{duration_ms: duration, threshold_ms: rule.params.threshold_ms}
          signal = %{type: :pain, intensity: latency_intensity(duration)}
          fire(acc, name, stats, signal)
        else
          acc
        end

      {_name, _rule}, acc ->
        acc
    end)
  end

  # Window verdicts: {:match, window_stats, signal} or :no_match.
  defp verdict_for(%Rule{evaluator: :burst_traffic} = rule, state) do
    now = now_ms()
    window_ms = rule.params.window_s * 1000
    count = Enum.count(state.work_ts, &(&1 > now - window_ms))
    median = bucket_median(state.work_ts, now, window_ms, 60)
    threshold = max(rule.params.min_count, rule.params.multiplier * median)

    if count >= threshold do
      ratio = count / threshold

      stats = %{
        count: count,
        threshold: threshold,
        median: median,
        window_s: rule.params.window_s
      }

      {:match, stats, %{type: :pain, intensity: scaled_intensity(ratio)}}
    else
      :no_match
    end
  end

  defp verdict_for(%Rule{evaluator: :tool_failure_burst} = rule, state) do
    now = now_ms()
    window_ms = rule.params.window_s * 1000
    count = Enum.count(state.mcp_fail_ts, &(&1 > now - window_ms))

    if count >= rule.params.min_failures do
      stats = %{
        failures: count,
        min_failures: rule.params.min_failures,
        window_s: rule.params.window_s
      }

      {:match, stats, %{type: :pain, intensity: burst_intensity(count)}}
    else
      :no_match
    end
  end

  defp verdict_for(%Rule{evaluator: :cost_anomaly} = rule, state) do
    now = now_ms()
    current = state.usage |> Enum.filter(fn {ts, _} -> ts > now - 3_600_000 end) |> token_sum()
    median = hourly_median(state.usage, now)
    threshold = max(rule.params.floor_tokens, rule.params.multiplier * median)

    if current >= threshold and current > 0 do
      ratio = current / threshold

      stats = %{
        tokens_last_hour: current,
        threshold: threshold,
        median_hourly_tokens: median
      }

      {:match, stats, %{type: :pain, intensity: scaled_intensity(ratio)}}
    else
      :no_match
    end
  end

  defp verdict_for(%Rule{evaluator: :denial_spike} = rule, state) do
    now = now_ms()
    window_ms = rule.params.window_s * 1000
    from = DateTime.from_unix!(div(now - window_ms, 1000))
    to = DateTime.from_unix!(div(now, 1000) + 1)

    denials =
      Log.entries_between(from, to)
      |> Enum.count(&(&1["type"] == "budget_denial"))

    completions = Enum.count(state.completions, fn ts -> ts > now - window_ms end)
    requests = denials + completions
    share = if requests > 0, do: denials / requests, else: 0.0

    if denials >= rule.params.min_denials and share >= rule.params.min_share do
      stats = %{
        denials: denials,
        requests: requests,
        share: share,
        window_s: rule.params.window_s
      }

      {:match, stats, %{type: :pain, intensity: 0.75}}
    else
      :no_match
    end
  end

  # ----------------------------------------------------------------
  # Verdict application: the shadow/active fork
  # ----------------------------------------------------------------

  defp apply_verdict(state, name, :no_match) do
    rule = state.rules[name]
    put_in(state.rules[name], %{rule | in_match: false})
  end

  defp apply_verdict(state, name, {:match, stats, signal}) do
    rule = state.rules[name]

    if rule.in_match do
      # Transition gating: sitting in the match state is not a
      # new verdict.
      state
    else
      fire(state, name, stats, signal)
    end
  end

  # Records the verdict and - for active rules past cooldown -
  # emits the signal. The shadow path ends at the audit record
  # and the match telemetry: it has no route to report_algedonic.
  defp fire(state, name, stats, signal) do
    rule = state.rules[name]
    now = now_ms()

    {would_be, rule} =
      if rule.mode == :active and cooldown_elapsed?(rule, now, state.cooldown_ms) do
        case emit_signal(signal.type, signal.intensity, :goldrush_engine) do
          nil ->
            {signal, rule}

          signal_id ->
            {Map.put(signal, :signal_id, signal_id), %{rule | last_signal_ms: now}}
        end
      else
        {signal, rule}
      end

    Log.record(:rule_match, %{
      rule: name,
      mode: rule.mode,
      window: stats,
      would_be_signal: would_be
    })

    :telemetry.execute(
      [:cybernetic, :goldrush, :match],
      %{count: 1},
      %{rule: name, mode: rule.mode, severity: "info", labels: %{rule: name}}
    )

    rule = %{rule | in_match: true, matched: rule.matched + 1}
    put_in(state.rules[name], rule)
  end

  defp cooldown_elapsed?(%Rule{last_signal_ms: nil}, _now, _cooldown), do: true

  defp cooldown_elapsed?(%Rule{last_signal_ms: last}, now, cooldown),
    do: now - last >= cooldown

  defp emit_signal(type, intensity, origin) do
    if Process.whereis(ControlSupervisor) do
      signal_id = ControlSupervisor.mint_signal_id()
      ControlSupervisor.report_algedonic(type, intensity, origin, signal_id)
      signal_id
    end
  end

  # ----------------------------------------------------------------
  # Pipeline funnel (§6.3)
  # ----------------------------------------------------------------

  defp funnel(state, severity) when severity in [:pain, :pleasure] do
    now = now_ms()
    funnel = state.funnel

    if funnel.class != severity or
         (funnel.at_ms != nil and now - funnel.at_ms >= state.cooldown_ms) do
      intensity = if severity == :pain, do: 0.75, else: 0.5
      emit_signal(severity, intensity, :goldrush_pipeline)
      %{state | funnel: %{class: severity, at_ms: now}}
    else
      state
    end
  end

  defp funnel(state, _other), do: state

  # ----------------------------------------------------------------
  # Summaries
  # ----------------------------------------------------------------

  defp do_flush_summaries(state) do
    now = now_ms()
    state = close_windows(state, now)

    rules =
      Map.new(state.rules, fn {name, rule} ->
        Log.record(:rule_evaluation_summary, %{
          rule: name,
          evaluated: rule.evaluated,
          matched: rule.matched,
          windows: rule.windows,
          traffic_bearing_windows: rule.traffic_windows,
          period_start: iso8601(state.period_start_ms),
          period_end: iso8601(now)
        })

        {name, %{rule | evaluated: 0, matched: 0, windows: 0, traffic_windows: 0}}
      end)

    %{state | rules: rules, period_start_ms: now}
  end

  # ----------------------------------------------------------------
  # Window accounting + the raw-input tap (WC G4/G5)
  # ----------------------------------------------------------------

  # A rule's accounting window: its evaluation window, in ms.
  # high_latency is an instant rule; its accounting period is
  # 300 s (see ShadowReport's window definitions).
  defp window_ms_for(%Rule{evaluator: :cost_anomaly}), do: 3_600_000
  defp window_ms_for(%Rule{evaluator: :high_latency}), do: 300_000

  defp window_ms_for(%Rule{params: params}),
    do: (params[:window_s] || 600) * 1000

  # Marks the current window of every rule with this evaluator
  # as traffic-bearing (an input event arrived in it).
  defp note_input(state, evaluator) do
    rules =
      Map.new(state.rules, fn
        {name, %Rule{evaluator: ^evaluator} = rule} ->
          {name, %{rule | window_inputs: rule.window_inputs + 1}}

        {name, rule} ->
          {name, rule}
      end)

    %{state | rules: rules}
  end

  # Closes every fully elapsed accounting window per rule:
  # counts the window, counts it again as traffic-bearing when
  # it held inputs, and starts the next one.
  defp close_windows(state, now) do
    rules =
      Map.new(state.rules, fn {name, rule} ->
        {name, close_rule_windows(rule, window_ms_for(rule), now)}
      end)

    %{state | rules: rules}
  end

  defp close_rule_windows(%Rule{window_start_ms: nil} = rule, _window_ms, now) do
    %{rule | window_start_ms: now}
  end

  defp close_rule_windows(rule, window_ms, now) do
    if rule.window_start_ms + window_ms <= now do
      rule = %{
        rule
        | windows: rule.windows + 1,
          traffic_windows: rule.traffic_windows + if(rule.window_inputs > 0, do: 1, else: 0),
          window_inputs: 0,
          window_start_ms: rule.window_start_ms + window_ms
      }

      close_rule_windows(rule, window_ms, now)
    else
      rule
    end
  end

  # The raw-input tap (WC G5): while any rule is in shadow, the
  # Engine records the input events it consumes as :raw_input
  # audit entries - event name, measurements, metadata - so
  # the shadow period's real traffic can be replayed as
  # fixtures. The tap writes to the audit log only; it emits
  # nothing, so it cannot feed back into evaluation.
  defp tap(state, event, measurements, metadata) do
    if state.tap_inputs and Enum.any?(state.rules, fn {_name, rule} -> rule.mode == :shadow end) do
      Log.record(:raw_input, %{
        event: Enum.map_join(event, ".", &Atom.to_string/1),
        measurements: measurements,
        metadata: metadata
      })
    end

    :ok
  end

  # ----------------------------------------------------------------
  # Window math helpers
  # ----------------------------------------------------------------

  # Median of per-bucket event counts over `buckets` consecutive
  # buckets of `bucket_ms` ending now.
  defp bucket_median(timestamps, now, bucket_ms, buckets) do
    counts =
      for i <- 0..(buckets - 1) do
        upper = now - i * bucket_ms
        lower = upper - bucket_ms
        Enum.count(timestamps, &(&1 > lower and &1 <= upper))
      end

    median(counts)
  end

  # Median hourly token rate over the 24 completed hours before
  # the current trailing hour.
  defp hourly_median(usage, now) do
    counts =
      for i <- 1..24 do
        upper = now - i * 3_600_000
        lower = upper - 3_600_000
        usage |> Enum.filter(fn {ts, _} -> ts > lower and ts <= upper end) |> token_sum()
      end

    median(counts)
  end

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1 do
      Enum.at(sorted, mid) * 1.0
    else
      (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
    end
  end

  defp token_sum(pairs), do: Enum.reduce(pairs, 0, fn {_ts, tokens}, acc -> acc + tokens end)

  defp prune(timestamps, cutoff), do: Enum.filter(timestamps, &(&1 > cutoff))

  defp prune_pairs(pairs, cutoff), do: Enum.filter(pairs, fn {ts, _} -> ts > cutoff end)

  # Intensity scales. Window rules scale 0.5 at threshold to
  # 0.85 at 3x threshold (the design's burst/cost scale).
  defp scaled_intensity(ratio) do
    0.5 + 0.35 * min(1.0, max(0.0, (ratio - 1) / 2))
  end

  # The Bridge's failure scale, kept for its descendant rule.
  defp burst_intensity(count) when count > 10, do: 1.0
  defp burst_intensity(count) when count > 5, do: 0.7
  defp burst_intensity(_count), do: 0.5

  # The Bridge's latency scale, migrated with high_latency.
  defp latency_intensity(duration) when duration > 5000, do: 0.9
  defp latency_intensity(duration) when duration > 2000, do: 0.6
  defp latency_intensity(_duration), do: 0.3

  defp now_ms, do: System.system_time(:millisecond)

  defp iso8601(ms) do
    ms
    |> DateTime.from_unix!(:millisecond)
    |> DateTime.to_iso8601()
  end
end
