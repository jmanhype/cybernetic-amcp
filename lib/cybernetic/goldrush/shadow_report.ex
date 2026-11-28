defmodule Cybernetic.Goldrush.ShadowReport do
  @moduledoc """
  FP/FN statistics and the shadow promotion gate, computed from
  the Phase 1 audit log alone (Phase 2, §2.2-§2.4 as
  recalibrated by the WC review, ruled 2026-11-28). No separate
  stats store exists to trust: verdicts (`:rule_match`), labels
  (`:rule_label`, `:incident_label`), exposure
  (`:rule_evaluation_summary`), drills (`:drill_declared`), and
  fixture evidence (`:fixture_run`) are audit entries, and this
  module recomputes the numbers from them.
  `mix cyb.shadow_report` prints what it computes;
  `Cybernetic.Goldrush.Engine.set_mode/2` gates promotion on
  it.

  ## Terminology

  What this gate calls the FP share is **1 - precision**: false
  positives over labeled matches (fixture FP share is over
  evaluated fixture windows - the denominator is always
  printed, never implied). It is not the classical false
  positive rate; the denominators differ and the report names
  which one it is using (WC A4).

  ## Evidence model (WC G4/G5)

  Two evidence families, because they prove different things:

  - **Fixtures are primary for both error types.** A
    `:fixture_run` entry (written by
    `Cybernetic.Goldrush.FixtureReplay`, replaying the raw-input
    tap's recorded traffic) carries per-rule window counts:
    evaluated windows, true-positive windows, false-positive
    windows, false negatives, near-miss negatives. The fixture
    bar: >= 100 evaluated windows including >= 30 true
    positives and >= 30 near-miss negatives, FP share <= 5%,
    and fixture FN = 0.
  - **Online shadow is ecological validation.** >= 14 days and
    >= 200 *traffic-bearing* windows (defined per rule below),
    >= 10 online matches (declared drills count), 100% of the
    deterministically sampled matches labeled, observed FP
    share <= 10%, zero confirmed FNs - with the incident
    denominator printed in every snapshot, so a zero-incident
    shadow period says plainly that recall rests on fixtures.

  Labeling is a deterministic sample, not an operator's pick:
  every Nth match by sequence (N = `:label_sample_every`) is in
  the sample; the FP denominator is the labeled sample with
  `:uncertain` labels excluded from numerator and denominator
  alike.

  False negatives have a mechanical join: an incident (an
  `:intervention`, a `:dead_letter`, or a cluster of >= 3
  `:budget_denial` entries within 60 s) with no `:rule_match`
  from the rule in the **two rule-windows** before it is a
  candidate FN. `:dead_letter` entries are the independent
  incident source - the transport layer records them on a path
  no rule consumes, so sensor blindness is visible to the join.
  A candidate is confirmed by a `:rule_label`
  (`label: :confirmed_fn` on the incident's seq) or an
  `:incident_label` whose window covers it; an
  `:incident_label` naming a miss no system incident recorded
  is itself one confirmed FN (operator-witnessed). An
  `:incident_label` with `label: :false_alarm` suppresses the
  incidents its window covers.

  ## Windows, defined per rule

  A rule's window is its evaluation window: `burst_traffic`
  60 s, `denial_spike` 600 s, `cost_anomaly` one hour,
  `high_latency` 300 s (an accounting period for an instant
  rule), `tool_failure_burst` 300 s. A window is
  *traffic-bearing* when the rule's input stream had at least
  one event in it; the Engine counts both in its summaries.

  ## Anti-limbo sunset

  A rule that reaches 60 days in shadow or 1,000
  traffic-bearing windows without meeting the bar is surfaced
  by `mix cyb.shadow_report` for an explicit retune / drill /
  kill ruling (`sunset?/3`) - permanent silent shadow is the
  failure mode the recalibration exists to prevent.

  `bar/0` returns the recalibrated numbers merged with any
  `:goldrush_promotion` application config - the override
  exists so the gate is exercisable in tests at a reduced
  scale; production runs the ruled numbers.
  """

  @default_bar %{
    fixture_min_windows: 100,
    fixture_min_true_positives: 30,
    fixture_min_near_miss: 30,
    fixture_max_fp_share: 0.05,
    online_min_days: 14,
    online_min_traffic_windows: 200,
    online_min_matches: 10,
    online_max_fp_share: 0.10,
    label_sample_every: 5,
    sunset_days: 60,
    sunset_traffic_windows: 1_000
  }

  # Per-rule windows (see the moduledoc). "refusal_spike" is the
  # pre-rename name (WC G3 renamed the rule denial_spike); it
  # stays mapped so entries recorded before the rename still
  # join correctly.
  @rule_windows_ms %{
    "burst_traffic" => 60_000,
    "denial_spike" => 600_000,
    "refusal_spike" => 600_000,
    "cost_anomaly" => 3_600_000,
    "high_latency" => 300_000,
    "tool_failure_burst" => 300_000
  }

  @default_window_ms 600_000
  @denial_cluster_gap_ms 60_000
  @denial_cluster_min 3

  @type stats :: %{
          rule: String.t(),
          matches: non_neg_integer(),
          drill_matches: non_neg_integer(),
          sampled: non_neg_integer(),
          sampled_labeled: non_neg_integer(),
          sampled_unlabeled: non_neg_integer(),
          sampled_unlabeled_seqs: [non_neg_integer()],
          confirmed: non_neg_integer(),
          false_positives: non_neg_integer(),
          uncertain: non_neg_integer(),
          fp_share: float() | nil,
          evaluated_windows: non_neg_integer(),
          traffic_bearing_windows: non_neg_integer(),
          first_seen_ms: non_neg_integer() | nil,
          incidents: non_neg_integer(),
          candidate_fns: [non_neg_integer()],
          confirmed_fns: non_neg_integer(),
          fixtures: map() | nil
        }

  @doc "The promotion bar: the recalibrated numbers (WC G4), merged with any `:goldrush_promotion` config."
  @spec bar() :: map()
  def bar do
    Map.merge(@default_bar, Application.get_env(:cybernetic, :goldrush_promotion, %{}))
  end

  @doc "A rule's window in milliseconds (the FN-join lookback is two of these)."
  @spec window_ms(String.t()) :: non_neg_integer()
  def window_ms(rule), do: Map.get(@rule_windows_ms, rule, @default_window_ms)

  @doc "Empty statistics for a rule with no audit presence."
  @spec empty_stats() :: stats()
  def empty_stats do
    %{
      rule: nil,
      matches: 0,
      drill_matches: 0,
      sampled: 0,
      sampled_labeled: 0,
      sampled_unlabeled: 0,
      sampled_unlabeled_seqs: [],
      confirmed: 0,
      false_positives: 0,
      uncertain: 0,
      fp_share: nil,
      evaluated_windows: 0,
      traffic_bearing_windows: 0,
      first_seen_ms: nil,
      incidents: 0,
      candidate_fns: [],
      confirmed_fns: 0,
      fixtures: nil
    }
  end

  @doc """
  Computes per-rule statistics from decoded audit entries
  (the string-keyed maps `Cybernetic.Audit.Log.entries_between/2`
  returns). Returns `%{rule_name => stats}` for every rule that
  appears in a match, summary, label, drill, or fixture entry.
  """
  @spec compute([map()]) :: %{String.t() => stats()}
  def compute(entries) do
    bar = bar()
    by_rule = fn type -> entries |> Enum.filter(&(&1["type"] == type)) |> group_by_rule() end

    matches = by_rule.("rule_match")
    summaries = by_rule.("rule_evaluation_summary")
    labels = by_rule.("rule_label")
    drills = by_rule.("drill_declared")
    fixture_runs = by_rule.("fixture_run")
    incident_labels = by_rule.("incident_label")

    label_by_target =
      Map.new(entries |> Enum.filter(&(&1["type"] == "rule_label")), fn entry ->
        {entry["payload"]["target_seq"], entry["payload"]["label"]}
      end)

    incidents = incidents(entries)

    rule_names =
      [matches, summaries, labels, drills, fixture_runs, incident_labels]
      |> Enum.flat_map(&Map.keys/1)
      |> Enum.uniq()
      |> Enum.reject(&is_nil/1)

    Map.new(rule_names, fn rule ->
      {rule,
       rule_stats(
         rule,
         %{
           matches: Map.get(matches, rule, []),
           summaries: Map.get(summaries, rule, []),
           drills: Map.get(drills, rule, []),
           fixture_runs: Map.get(fixture_runs, rule, []),
           incident_labels: Map.get(incident_labels, rule, [])
         },
         label_by_target,
         incidents,
         bar
       )}
    end)
  end

  @doc """
  Checks one rule's statistics against the recalibrated
  promotion bar. Returns `:ok` or `{:error, [reason]}` with
  every failed condition named - the gate fails closed on each.
  """
  @spec promotion_check(stats(), map(), non_neg_integer()) :: :ok | {:error, [atom()]}
  def promotion_check(stats, bar, now_ms) do
    reasons = []
    reasons = fixture_reasons(stats.fixtures, bar) ++ reasons
    reasons = online_reasons(stats, bar, now_ms) ++ reasons
    reasons = if stats.confirmed_fns > 0, do: [:confirmed_fn_present | reasons], else: reasons

    case reasons do
      [] -> :ok
      _ -> {:error, Enum.reverse(reasons)}
    end
  end

  @doc """
  True when a rule has sat in shadow past the anti-limbo
  sunset (60 days or 1,000 traffic-bearing windows) without
  meeting the promotion bar - the report surfaces it for a
  retune / drill / kill ruling.
  """
  @spec sunset?(stats(), map(), non_neg_integer()) :: boolean()
  def sunset?(stats, bar, now_ms) do
    days = days_in_shadow(stats, now_ms)

    (days >= bar.sunset_days or stats.traffic_bearing_windows >= bar.sunset_traffic_windows) and
      promotion_check(stats, bar, now_ms) != :ok
  end

  @doc "The JSON-safe stats snapshot a promotion records in its `:rule_mode_changed` entry - denominators included."
  @spec snapshot(stats(), non_neg_integer()) :: map()
  def snapshot(stats, now_ms) do
    %{
      matches: stats.matches,
      drill_matches: stats.drill_matches,
      organic_matches: stats.matches - stats.drill_matches,
      sampled: stats.sampled,
      sampled_labeled: stats.sampled_labeled,
      uncertain: stats.uncertain,
      false_positives: stats.false_positives,
      fp_share: stats.fp_share,
      fp_denominator: stats.confirmed + stats.false_positives,
      evaluated_windows: stats.evaluated_windows,
      traffic_bearing_windows: stats.traffic_bearing_windows,
      days_in_shadow: days_in_shadow(stats, now_ms) |> Float.round(3),
      incidents: stats.incidents,
      candidate_fns: length(stats.candidate_fns),
      confirmed_fns: stats.confirmed_fns,
      recall_basis: if(stats.incidents == 0, do: "fixtures_only", else: "online_and_fixtures"),
      fixtures: stats.fixtures
    }
  end

  # ----------------------------------------------------------------
  # Bar sections
  # ----------------------------------------------------------------

  defp fixture_reasons(nil, _bar), do: [:fixture_evidence_missing]

  defp fixture_reasons(fx, bar) do
    reasons = []

    reasons =
      if fx.evaluated_windows < bar.fixture_min_windows,
        do: [:fixture_windows_insufficient | reasons],
        else: reasons

    reasons =
      if fx.true_positives < bar.fixture_min_true_positives,
        do: [:fixture_true_positives_insufficient | reasons],
        else: reasons

    reasons =
      if fx.near_miss_negatives < bar.fixture_min_near_miss,
        do: [:fixture_near_miss_insufficient | reasons],
        else: reasons

    reasons =
      if fx.false_negatives > 0, do: [:fixture_fn_present | reasons], else: reasons

    reasons =
      if fx.evaluated_windows > 0 and
           fx.false_positives / fx.evaluated_windows > bar.fixture_max_fp_share,
         do: [:fixture_fp_share_exceeded | reasons],
         else: reasons

    reasons
  end

  defp online_reasons(stats, bar, now_ms) do
    reasons = []

    reasons =
      if days_in_shadow(stats, now_ms) < bar.online_min_days,
        do: [:insufficient_shadow_days | reasons],
        else: reasons

    reasons =
      if stats.traffic_bearing_windows < bar.online_min_traffic_windows,
        do: [:insufficient_traffic_windows | reasons],
        else: reasons

    reasons =
      if stats.matches < bar.online_min_matches,
        do: [:insufficient_matches | reasons],
        else: reasons

    reasons =
      if stats.sampled_unlabeled > 0, do: [:unlabeled_sample | reasons], else: reasons

    reasons =
      cond do
        stats.sampled == 0 ->
          [:insufficient_labels | reasons]

        stats.confirmed + stats.false_positives == 0 and stats.sampled_labeled > 0 ->
          # Every sampled label is :uncertain - the FP
          # denominator is empty and no share can be certified.
          [:insufficient_labels | reasons]

        stats.fp_share != nil and stats.fp_share > bar.online_max_fp_share ->
          [:online_fp_share_exceeded | reasons]

        true ->
          reasons
      end

    reasons
  end

  defp days_in_shadow(stats, now_ms) do
    case stats.first_seen_ms do
      nil -> 0.0
      first -> (now_ms - first) / 86_400_000
    end
  end

  # ----------------------------------------------------------------
  # Per-rule statistics
  # ----------------------------------------------------------------

  defp group_by_rule(entries) do
    Enum.group_by(entries, & &1["payload"]["rule"])
  end

  defp rule_stats(rule, parts, label_by_target, incidents, bar) do
    rule_matches = Enum.sort_by(parts.matches, & &1["seq"])
    match_times = Enum.map(rule_matches, &ts_ms/1)

    # Deterministic label sample: every Nth match by sequence.
    sampled_entries =
      rule_matches
      |> Enum.with_index(1)
      |> Enum.filter(fn {_entry, idx} -> rem(idx, bar.label_sample_every) == 0 end)
      |> Enum.map(&elem(&1, 0))

    labels_of = fn entry -> label_by_target[entry["seq"]] end
    sampled_labeled = Enum.filter(sampled_entries, &labels_of.(&1))
    uncertain = Enum.count(sampled_labeled, &(labels_of.(&1) == "uncertain"))
    false_positives = Enum.count(sampled_labeled, &(labels_of.(&1) == "false_positive"))
    confirmed = Enum.count(sampled_labeled, &(labels_of.(&1) == "confirmed"))
    fp_denom = confirmed + false_positives

    drill_windows =
      Enum.map(parts.drills, fn entry ->
        {iso_ms(entry["payload"]["from"]), iso_ms(entry["payload"]["to"])}
      end)

    drill_matches =
      Enum.count(match_times, fn ts ->
        Enum.any?(drill_windows, fn {from, to} -> ts >= from and ts <= to end)
      end)

    # Summaries recorded before the recalibration carried an
    # evaluation count, not a window count; they contribute 0
    # here rather than letting evaluations masquerade as
    # windows.
    evaluated_windows =
      Enum.reduce(parts.summaries, 0, fn entry, acc ->
        acc + (entry["payload"]["windows"] || 0)
      end)

    traffic_bearing_windows =
      Enum.reduce(parts.summaries, 0, fn entry, acc ->
        acc + (entry["payload"]["traffic_bearing_windows"] || 0)
      end)

    first_seen_ms =
      (rule_matches ++ parts.summaries)
      |> Enum.map(&ts_ms/1)
      |> Enum.min(fn -> nil end)

    fixtures =
      case Enum.max_by(parts.fixture_runs, & &1["seq"], fn -> nil end) do
        nil ->
          nil

        entry ->
          p = entry["payload"]

          %{
            evaluated_windows: p["evaluated_windows"] || 0,
            true_positives: p["true_positives"] || 0,
            false_positives: p["false_positives"] || 0,
            false_negatives: p["false_negatives"] || 0,
            near_miss_negatives: p["near_miss_negatives"] || 0
          }
      end

    {candidate_fns, confirmed_fns, incident_count} =
      fn_join(rule, incidents, parts.incident_labels, match_times, label_by_target)

    %{
      rule: rule,
      matches: length(rule_matches),
      drill_matches: drill_matches,
      sampled: length(sampled_entries),
      sampled_labeled: length(sampled_labeled),
      sampled_unlabeled: length(sampled_entries) - length(sampled_labeled),
      sampled_unlabeled_seqs:
        sampled_entries
        |> Enum.reject(&labels_of.(&1))
        |> Enum.map(& &1["seq"]),
      confirmed: confirmed,
      false_positives: false_positives,
      uncertain: uncertain,
      fp_share: if(fp_denom > 0, do: false_positives / fp_denom, else: nil),
      evaluated_windows: evaluated_windows,
      traffic_bearing_windows: traffic_bearing_windows,
      first_seen_ms: first_seen_ms,
      incidents: incident_count,
      candidate_fns: candidate_fns,
      confirmed_fns: confirmed_fns,
      fixtures: fixtures
    }
  end

  # The mechanical FN join (WC G5): lookback is two rule
  # windows ending at the incident. Incident labels adjudicate:
  # false_alarm windows suppress; confirmed_fn labels confirm;
  # a confirmed_fn incident label covering no system incident
  # is an operator-witnessed miss and counts on its own.
  defp fn_join(rule, incidents, incident_labels, match_times, label_by_target) do
    window_ms = window_ms(rule)
    lookback = 2 * window_ms

    label_windows =
      Enum.map(incident_labels, fn entry ->
        p = entry["payload"]

        %{
          label: p["label"],
          from: iso_ms(p["incident_start"]),
          to: iso_ms(p["incident_end"])
        }
      end)

    suppressed? = fn ts ->
      Enum.any?(label_windows, &(&1.label == "false_alarm" and ts >= &1.from and ts <= &1.to))
    end

    live_incidents = Enum.reject(incidents, &suppressed?.(&1.ts))

    candidates =
      Enum.filter(live_incidents, fn incident ->
        not Enum.any?(match_times, fn ts ->
          ts >= incident.ts - lookback and ts <= incident.ts
        end)
      end)

    confirmed_by_label =
      Enum.count(candidates, fn incident ->
        label_by_target[incident.seq] == "confirmed_fn" or
          Enum.any?(
            label_windows,
            &(&1.label == "confirmed_fn" and incident.ts >= &1.from and incident.ts <= &1.to)
          )
      end)

    operator_witnessed =
      label_windows
      |> Enum.filter(&(&1.label == "confirmed_fn"))
      |> Enum.count(fn window ->
        not Enum.any?(live_incidents, &(&1.ts >= window.from and &1.ts <= window.to))
      end)

    candidate_seqs = Enum.map(candidates, & &1.seq)

    {candidate_seqs, confirmed_by_label + operator_witnessed,
     length(live_incidents) + operator_witnessed}
  end

  # Incidents: every :intervention entry, every :dead_letter
  # entry (the independent source - WC G5), plus clusters of
  # >= @denial_cluster_min :budget_denial entries whose
  # consecutive gaps stay within @denial_cluster_gap_ms. An
  # incident is identified by its first entry's seq.
  defp incidents(entries) do
    point_incidents =
      entries
      |> Enum.filter(&(&1["type"] in ["intervention", "dead_letter"]))
      |> Enum.map(fn entry -> %{seq: entry["seq"], ts: ts_ms(entry)} end)

    denial_clusters =
      entries
      |> Enum.filter(&(&1["type"] == "budget_denial"))
      |> Enum.sort_by(&ts_ms/1)
      |> Enum.chunk_while(
        [],
        fn entry, cluster ->
          ts = ts_ms(entry)

          case cluster do
            [] ->
              {:cont, [%{seq: entry["seq"], ts: ts, last_ts: ts, count: 1}]}

            [%{last_ts: last} | _] when ts - last <= @denial_cluster_gap_ms ->
              [head | rest] = cluster
              {:cont, [%{head | last_ts: ts, count: head.count + 1} | rest]}

            _ ->
              {:cont, cluster, [%{seq: entry["seq"], ts: ts, last_ts: ts, count: 1}]}
          end
        end,
        fn cluster -> {:cont, cluster, []} end
      )
      |> Enum.filter(&(length(&1) == 1 and hd(&1).count >= @denial_cluster_min))
      |> Enum.map(fn [head] -> %{seq: head.seq, ts: head.ts} end)

    Enum.sort_by(point_incidents ++ denial_clusters, & &1.ts)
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
end
