defmodule Cybernetic.Goldrush.FixtureReplay do
  @moduledoc """
  Replays the raw-input tap's recorded traffic through an
  isolated Engine and scores the replay against ground-truth
  incident windows, producing the `:fixture_run` evidence the
  recalibrated promotion bar treats as primary (WC G4/G5).

  The tap (the Engine's `:raw_input` audit entries) exists so
  fixtures are replayed from *real recorded traffic* instead
  of being authored against the thresholds they would then
  trivially satisfy. This module is the other half: it re-feeds
  the recorded input events, in order, to a fresh shadow
  Engine, collects the matches it makes, and joins them
  against the incident windows the source log knows:

  - `:incident_label` windows (operator ground truth, any
    label) - used exactly as declared;
  - point incidents - `:intervention` entries, `:dead_letter`
    entries, and `:budget_denial` clusters (>= 3 within 60 s) -
    widened to `[ts - 2 x rule window, ts]`, the same lookback
    the online FN join uses.

  Per rule it records a `:fixture_run` entry in the source
  log:

  - `evaluated_windows` - the replay span in rule windows;
  - `true_positives` - incident windows containing a replay
    match;
  - `false_negatives` - incident windows with no replay
    match;
  - `false_positives` - distinct rule windows containing a
    replay match but no incident;
  - `near_miss_negatives` - non-incident windows whose input
    peak reached >= 80% of the rule's firing threshold without
    firing (count rules: events per window vs `min_count` /
    `min_failures` / `min_denials`; `cost_anomaly`: tokens per
    hour vs `floor_tokens`; `high_latency`: max duration vs
    `threshold_ms`). Near-miss is computed from the recorded
    inputs directly, with the config thresholds - an
    approximation of the Engine's median-relative thresholds,
    stated here so the number is never over-read.

  Replay fidelity: audit payloads are JSON-shaped, so atom
  metadata the evaluators read (`success`, `status`,
  `finish_reason`, `severity`) is restored from its string
  form for the known input contracts; everything else passes
  through as recorded. One rule's input is not telemetry:
  `denial_spike` reads `:budget_denial` entries from the audit
  log, so the replay re-records the source log's denial
  entries into the throwaway log, interleaved in time order.
  Their replayed timestamps are the replay's own, so a denial
  history spread over days compresses into the replay's
  seconds - the denial verdicts in a fixture run measure the
  rule's logic against the recorded denial *pattern*, not its
  original wall-clock spread. Stated here so the fixture
  numbers for that rule are never over-read.

  The replay runs against a throwaway audit log in a temp
  directory - replay verdicts never touch the source log's
  evidence; only the `:fixture_run` summaries are written
  back. For that reason `run/2` requires that no
  `Cybernetic.Audit.Log` and no Engine is currently running
  (the mix task runs with the application stopped, per the
  one-writer rule).
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Goldrush.ShadowReport

  @doc """
  Replays the tap recorded in the audit log at `dir` and
  records one `:fixture_run` entry per rule into the same log.
  Returns `{:ok, %{rule => fixture_stats}}`.
  """
  @spec run(Path.t(), keyword()) :: {:ok, %{String.t() => map()}} | {:error, term()}
  def run(dir, opts \\ []) do
    cond do
      Process.whereis(Log) != nil -> {:error, :log_running}
      Process.whereis(Engine) != nil -> {:error, :engine_running}
      true -> do_run(dir, opts)
    end
  end

  defp do_run(dir, opts) do
    {:ok, source} = Log.start_link(dir: dir)
    entries = Log.entries_between()
    GenServer.stop(source)

    raw_inputs =
      entries
      |> Enum.filter(&(&1["type"] == "raw_input"))
      |> Enum.sort_by(& &1["seq"])

    rules = Keyword.get(opts, :rules) || configured_rules()
    stats = replay(entries, raw_inputs, rules)

    {:ok, source} = Log.start_link(dir: dir)

    Enum.each(stats, fn {rule, fx} ->
      Log.record(:fixture_run, Map.merge(%{rule: rule, recorded_by: "fixture_replay"}, fx))
    end)

    Log.head()
    GenServer.stop(source)

    {:ok, stats}
  end

  defp configured_rules do
    case Application.get_env(:cybernetic, :goldrush, [])[:rules] do
      nil ->
        [
          %{name: "burst_traffic", evaluator: :burst_traffic, mode: :shadow},
          %{name: "denial_spike", evaluator: :denial_spike, mode: :shadow},
          %{name: "cost_anomaly", evaluator: :cost_anomaly, mode: :shadow},
          %{name: "high_latency", evaluator: :high_latency, mode: :shadow},
          %{name: "tool_failure_burst", evaluator: :tool_failure_burst, mode: :shadow}
        ]

      rules ->
        rules
    end
  end

  defp replay(entries, raw_inputs, rules) do
    tmp =
      Path.join(
        System.tmp_dir!(),
        "fixture-replay-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp)
    {:ok, replay_log} = Log.start_link(dir: tmp)

    {:ok, engine} =
      Engine.start_link(
        rules: rules,
        tap_inputs: false,
        tick_ms: 50,
        summary_flush_ms: 3_600_000
      )

    # denial_spike's input stream is the audit log itself:
    # re-record the source's denial entries into the throwaway
    # log, interleaved with the tapped inputs in time order.
    denials = Enum.filter(entries, &(&1["type"] == "budget_denial"))
    stream = Enum.sort_by(raw_inputs ++ denials, & &1["seq"])

    # Replay matches are stamped with replay time; incident
    # windows live in source time. The join therefore
    # attributes every replay match to the SOURCE timestamp of
    # the input that triggered it: after each input, new
    # :rule_match entries in the throwaway log are credited to
    # that input's source ts.
    {match_source_times, seen} =
      Enum.reduce(stream, {%{}, %{}}, fn entry, {times, seen} ->
        case entry do
          %{"type" => "budget_denial"} -> Log.record(:budget_denial, entry["payload"])
          _other -> execute_recorded(entry)
        end

        :sys.get_state(Engine)
        counts = match_counts()
        {credit_new(times, seen, counts, ts_ms(entry)), counts}
      end)

    Engine.evaluate_now()
    :sys.get_state(Engine)

    match_source_times =
      case List.last(stream) do
        nil ->
          match_source_times

        last ->
          credit_new(match_source_times, seen, match_counts(), ts_ms(last))
      end

    GenServer.stop(engine)
    GenServer.stop(replay_log)
    File.rm_rf!(tmp)

    span =
      case raw_inputs do
        [] -> {0, 0}
        _ -> {ts_ms(hd(raw_inputs)), ts_ms(List.last(raw_inputs))}
      end

    Map.new(rules, fn rule_spec ->
      name = rule_spec.name

      stats =
        rule_fixture_stats(
          name,
          rule_spec,
          Map.get(match_source_times, name, []),
          entries,
          raw_inputs,
          span
        )

      {name, stats}
    end)
  end

  defp execute_recorded(entry) do
    payload = entry["payload"]

    event =
      payload["event"]
      |> String.split(".")
      |> Enum.map(&String.to_existing_atom/1)

    measurements =
      Map.new(payload["measurements"] || %{}, fn {k, v} ->
        {String.to_existing_atom(k), restore_value(k, v)}
      end)

    metadata =
      Map.new(payload["metadata"] || %{}, fn {k, v} ->
        {String.to_existing_atom(k), restore_value(k, v)}
      end)

    :telemetry.execute(event, measurements, metadata)
  rescue
    ArgumentError -> :ok
  end

  # JSON round-trip turned atoms and booleans into strings;
  # restore the ones the evaluators read.
  defp restore_value("success", "true"), do: true
  defp restore_value("success", "false"), do: false

  defp restore_value(key, value)
       when key in ["status", "severity", "finish_reason"] and is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> value
  end

  defp restore_value(_key, value), do: value

  # Per-rule :rule_match counts in the throwaway replay log.
  defp match_counts do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "rule_match"))
    |> Enum.frequencies_by(& &1["payload"]["rule"])
  end

  # Credits matches that appeared since `seen` to the source
  # timestamp of the input that triggered them.
  defp credit_new(times, seen, counts, source_ts) do
    Enum.reduce(counts, times, fn {rule, count}, acc ->
      fresh = count - Map.get(seen, rule, 0)

      if fresh > 0 do
        Map.update(acc, rule, List.duplicate(source_ts, fresh), fn existing ->
          existing ++ List.duplicate(source_ts, fresh)
        end)
      else
        acc
      end
    end)
  end

  defp rule_fixture_stats(
         name,
         rule_spec,
         match_times,
         entries,
         raw_inputs,
         {span_start, span_end}
       ) do
    params = rule_spec[:params] || %{}
    defaults = default_params(rule_spec.evaluator)
    params = Map.merge(defaults, params)
    # The G4 bar defines the evaluated window per rule: for the
    # windowed evaluators it is the rule's own window_s, not
    # the report's canonical default.
    window_ms = rule_window_ms(rule_spec.evaluator, params, name)

    evaluated_windows =
      if span_end > span_start and window_ms > 0 do
        div(span_end - span_start + window_ms - 1, window_ms)
      else
        0
      end

    windows = incident_windows(name, entries, window_ms)

    true_positives =
      Enum.count(windows, fn {from, to} ->
        Enum.any?(match_times, &(&1 >= from and &1 <= to))
      end)

    false_positive_windows =
      match_times
      |> Enum.reject(fn ts ->
        Enum.any?(windows, fn {from, to} -> ts >= from and ts <= to end)
      end)
      |> Enum.map(&div(&1, window_ms))
      |> Enum.uniq()
      |> length()

    %{
      evaluated_windows: evaluated_windows,
      true_positives: true_positives,
      false_positives: false_positive_windows,
      false_negatives: length(windows) - true_positives,
      near_miss_negatives:
        near_miss_negatives(rule_spec.evaluator, params, raw_inputs, entries, windows, window_ms),
      span_start: iso(span_start),
      span_end: iso(span_end)
    }
  end

  defp rule_window_ms(evaluator, params, name)
       when evaluator in [:burst_traffic, :denial_spike, :tool_failure_burst] do
    seconds = params[:window_s] || div(ShadowReport.window_ms(name), 1_000)
    seconds * 1_000
  end

  defp rule_window_ms(_evaluator, _params, name), do: ShadowReport.window_ms(name)

  defp default_params(:burst_traffic), do: %{window_s: 60, min_count: 50, multiplier: 3}
  defp default_params(:denial_spike), do: %{window_s: 600, min_denials: 10, min_share: 0.2}
  defp default_params(:cost_anomaly), do: %{floor_tokens: 10_000, multiplier: 2}
  defp default_params(:high_latency), do: %{threshold_ms: 1000}
  defp default_params(:tool_failure_burst), do: %{window_s: 300, min_failures: 4}
  defp default_params(_other), do: %{}

  # Ground-truth incident windows for one rule: declared
  # incident-label windows as-is, point incidents widened by
  # the two-window lookback.
  defp incident_windows(rule, entries, window_ms) do
    declared =
      entries
      |> Enum.filter(&(&1["type"] == "incident_label" and &1["payload"]["rule"] == rule))
      |> Enum.map(fn entry ->
        {iso_ms(entry["payload"]["incident_start"]), iso_ms(entry["payload"]["incident_end"])}
      end)

    points =
      entries
      |> Enum.filter(&(&1["type"] in ["intervention", "dead_letter"]))
      |> Enum.map(&ts_ms/1)

    cluster_points =
      entries
      |> Enum.filter(&(&1["type"] == "budget_denial"))
      |> Enum.sort_by(&ts_ms/1)
      |> Enum.chunk_while(
        [],
        fn entry, cluster ->
          ts = ts_ms(entry)

          case cluster do
            [] ->
              {:cont, [%{ts: ts, last_ts: ts, count: 1}]}

            [%{last_ts: last} | _] when ts - last <= 60_000 ->
              [head | rest] = cluster
              {:cont, [%{head | last_ts: ts, count: head.count + 1} | rest]}

            _ ->
              {:cont, cluster, [%{ts: ts, last_ts: ts, count: 1}]}
          end
        end,
        fn cluster -> {:cont, cluster, []} end
      )
      |> Enum.filter(&(length(&1) == 1 and hd(&1).count >= 3))
      |> Enum.map(fn [head] -> head.ts end)

    widened = Enum.map(points ++ cluster_points, fn ts -> {ts - 2 * window_ms, ts} end)

    declared ++ widened
  end

  # Per-bucket input peaks from the recorded inputs, compared
  # against 80% of the rule's firing threshold. Buckets holding
  # an incident or a replay match are not negatives at all -
  # the caller passes incident windows; matches are excluded
  # by the peak test itself (a fired bucket is at threshold).
  defp near_miss_negatives(evaluator, params, raw_inputs, entries, windows, window_ms) do
    peaks = input_peaks(evaluator, raw_inputs, entries, window_ms)
    threshold = near_miss_threshold(evaluator, params)

    if threshold == nil do
      0
    else
      peaks
      |> Enum.filter(fn {bucket, peak} ->
        peak >= 0.8 * threshold and peak < threshold and
          not incident_bucket?(bucket, windows, window_ms)
      end)
      |> length()
    end
  end

  defp incident_bucket?(bucket, windows, window_ms) do
    bucket_start = bucket * window_ms
    bucket_end = bucket_start + window_ms

    Enum.any?(windows, fn {from, to} -> from < bucket_end and to >= bucket_start end)
  end

  defp near_miss_threshold(:burst_traffic, params), do: params[:min_count]
  defp near_miss_threshold(:tool_failure_burst, params), do: params[:min_failures]
  defp near_miss_threshold(:denial_spike, params), do: params[:min_denials]
  defp near_miss_threshold(:cost_anomaly, params), do: params[:floor_tokens]
  defp near_miss_threshold(:high_latency, params), do: params[:threshold_ms]
  defp near_miss_threshold(_other, _params), do: nil

  defp input_peaks(:burst_traffic, raw_inputs, _entries, window_ms) do
    raw_inputs
    |> Enum.filter(
      &(&1["payload"]["event"] in ["cybernetic.work.finished", "cybernetic.work.failed"])
    )
    |> bucket_counts(window_ms)
  end

  defp input_peaks(:tool_failure_burst, raw_inputs, _entries, window_ms) do
    raw_inputs
    |> Enum.filter(fn entry ->
      entry["payload"]["event"] == "cybernetic.mcp.tool.invocation" and
        entry["payload"]["metadata"]["success"] in ["false", false]
    end)
    |> bucket_counts(window_ms)
  end

  defp input_peaks(:denial_spike, _raw_inputs, entries, window_ms) do
    entries
    |> Enum.filter(&(&1["type"] == "budget_denial"))
    |> bucket_counts(window_ms)
  end

  defp input_peaks(:cost_anomaly, raw_inputs, _entries, window_ms) do
    raw_inputs
    |> Enum.filter(&(&1["payload"]["event"] == "cybernetic.s4.usage"))
    |> Enum.group_by(&div(ts_ms(&1), window_ms))
    |> Map.new(fn {bucket, bucket_entries} ->
      total =
        Enum.reduce(bucket_entries, 0, fn entry, acc ->
          m = entry["payload"]["measurements"]
          acc + (m["tokens_in"] || 0) + (m["tokens_out"] || 0)
        end)

      {bucket, total}
    end)
  end

  defp input_peaks(:high_latency, raw_inputs, _entries, window_ms) do
    raw_inputs
    |> Enum.filter(fn entry ->
      entry["payload"]["event"] in ["cybernetic.mcp.tool.invocation", "cybernetic.work.finished"]
    end)
    |> Enum.group_by(&div(ts_ms(&1), window_ms))
    |> Map.new(fn {bucket, bucket_entries} ->
      peak =
        bucket_entries
        |> Enum.map(&(&1["payload"]["measurements"]["duration"] || 0))
        |> Enum.max(fn -> 0 end)

      {bucket, peak}
    end)
  end

  defp input_peaks(_other, _raw_inputs, _entries, _window_ms), do: %{}

  defp bucket_counts(entries, window_ms) do
    Enum.frequencies_by(entries, &div(ts_ms(&1), window_ms))
  end

  defp ts_ms(%{"ts" => ts}) when is_binary(ts), do: iso_ms(ts)
  defp ts_ms(_entry), do: 0

  defp iso_ms(ts) when is_binary(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _offset} -> DateTime.to_unix(dt, :millisecond)
      _ -> 0
    end
  end

  defp iso_ms(_other), do: 0

  defp iso(0), do: nil

  defp iso(ms) do
    ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()
  end
end
