defmodule Cybernetic.Goldrush.ShadowReportTest do
  @moduledoc """
  Phase 2 FP/FN bars for ShadowReport, as recalibrated by the
  WC review (ruled 2026-11-28):

  - Sampling is deterministic (every Nth match), `:uncertain`
    labels leave the FP numerator and denominator alike,
    drills count as drill matches, the latest `:fixture_run`
    is the fixture evidence, and window exposure comes from
    the summaries' traffic-bearing counts.
  - The FN join is mechanical: two rule-windows of lookback,
    `:dead_letter` incidents included (the independent
    source), `:incident_label` entries confirming, witnessing,
    and suppressing.
  - The recalibrated gate passes a qualifying rule and fails
    closed on each named condition, fixture-side and
    online-side.
  - The anti-limbo sunset fires on an old, unpromotable rule
    and only then.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.ShadowReport

  defp record(type, payload) do
    Log.record(type, payload)
    # Flush the cast so sequence order is deterministic.
    _ = Log.head()
    :ok
  end

  defp entries_of(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp entry(seq, type, dt, payload) do
    %{
      "seq" => seq,
      "ts" => DateTime.to_iso8601(dt),
      "type" => type,
      "payload" => payload
    }
  end

  # Fixed base time for the literal-entry join tests.
  defp at(seconds), do: DateTime.add(~U[2026-11-28 12:00:00Z], seconds, :second)

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "shadow-report-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      Application.delete_env(:cybernetic, :goldrush_promotion)
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  test "compute: deterministic sampling, uncertain labels, drills, fixtures, traffic windows" do
    # Sample every 2nd match for this test.
    Application.put_env(:cybernetic, :goldrush_promotion, %{label_sample_every: 2})

    now = DateTime.utc_now()
    drill_from = DateTime.add(now, -60, :second)
    drill_to = DateTime.add(now, 600, :second)

    record(:drill_declared, %{
      rule: "burst_traffic",
      from: DateTime.to_iso8601(drill_from),
      to: DateTime.to_iso8601(drill_to)
    })

    for _ <- 1..10 do
      record(:rule_match, %{
        rule: "burst_traffic",
        mode: :shadow,
        window: %{count: 60},
        would_be_signal: %{type: :pain, intensity: 0.5}
      })
    end

    record(:rule_evaluation_summary, %{
      rule: "burst_traffic",
      evaluated: 900,
      matched: 10,
      windows: 120,
      traffic_bearing_windows: 100,
      period_start: "2026-11-01T00:00:00Z",
      period_end: "2026-11-01T01:00:00Z"
    })

    record(:rule_evaluation_summary, %{
      rule: "burst_traffic",
      evaluated: 900,
      matched: 0,
      windows: 130,
      traffic_bearing_windows: 150,
      period_start: "2026-11-01T01:00:00Z",
      period_end: "2026-11-01T02:00:00Z"
    })

    # Two fixture runs; the LATEST is the evidence.
    record(:fixture_run, %{
      rule: "burst_traffic",
      evaluated_windows: 50,
      true_positives: 10,
      false_positives: 9,
      false_negatives: 2,
      near_miss_negatives: 5
    })

    record(:fixture_run, %{
      rule: "burst_traffic",
      evaluated_windows: 150,
      true_positives: 40,
      false_positives: 3,
      false_negatives: 0,
      near_miss_negatives: 35
    })

    matches = entries_of("rule_match")

    sampled =
      matches
      |> Enum.with_index(1)
      |> Enum.filter(fn {_e, i} -> rem(i, 2) == 0 end)
      |> Enum.map(&elem(&1, 0))

    [s1, s2, s3, s4, s5] = sampled

    record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: s1["seq"],
      label: :confirmed,
      actor: "test"
    })

    record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: s2["seq"],
      label: :uncertain,
      actor: "test"
    })

    record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: s3["seq"],
      label: :false_positive,
      actor: "test"
    })

    record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: s4["seq"],
      label: :confirmed,
      actor: "test"
    })

    # s5 deliberately unlabeled.

    burst = ShadowReport.compute(Log.entries_between())["burst_traffic"]

    assert burst.matches == 10
    # All ten matches landed inside the declared drill window.
    assert burst.drill_matches == 10
    assert burst.sampled == 5
    assert burst.sampled_labeled == 4
    assert burst.sampled_unlabeled == 1
    assert burst.sampled_unlabeled_seqs == [s5["seq"]]
    assert burst.uncertain == 1
    assert burst.false_positives == 1
    assert burst.confirmed == 2
    # FP share = 1 - precision over the labeled sample with
    # :uncertain excluded from both sides: 1 / (2 + 1).
    assert burst.fp_share == 1 / 3
    assert burst.evaluated_windows == 250
    assert burst.traffic_bearing_windows == 250

    assert burst.fixtures == %{
             evaluated_windows: 150,
             true_positives: 40,
             false_positives: 3,
             false_negatives: 0,
             near_miss_negatives: 35
           }
  end

  test "FN join: two-window lookback, dead_letter incidents, incident labels confirm/witness/suppress" do
    match = %{
      "rule" => "burst_traffic",
      "mode" => "shadow",
      "window" => %{},
      "would_be_signal" => %{}
    }

    entries = [
      # A match 90 s before incident A: inside the two-window
      # lookback (120 s), outside the old one-window join.
      entry(1, "rule_match", at(510), match),
      # Incident A (intervention) at +600.
      entry(2, "intervention", at(600), %{}),
      # A match 150 s before incident B: outside the lookback.
      entry(3, "rule_match", at(1050), match),
      # Incident B (dead_letter - the independent source) at +1200.
      entry(4, "dead_letter", at(1200), %{"seam" => "vsm_consumer", "reason" => "poison"}),
      # Incident D (intervention) at +1800, suppressed by a
      # false_alarm incident label covering it.
      entry(5, "intervention", at(1800), %{}),
      entry(6, "incident_label", at(1860), %{
        "rule" => "burst_traffic",
        "label" => "false_alarm",
        "incident_start" => DateTime.to_iso8601(at(1740)),
        "incident_end" => DateTime.to_iso8601(at(1860))
      }),
      # B confirmed by a confirmed_fn rule_label on its seq.
      entry(7, "rule_label", at(1900), %{
        "rule" => "burst_traffic",
        "target_seq" => 4,
        "label" => "confirmed_fn"
      }),
      # An operator-witnessed miss no system incident recorded.
      entry(8, "incident_label", at(2000), %{
        "rule" => "burst_traffic",
        "label" => "confirmed_fn",
        "incident_start" => DateTime.to_iso8601(at(2400)),
        "incident_end" => DateTime.to_iso8601(at(2460))
      }),
      entry(9, "rule_evaluation_summary", at(2100), %{
        "rule" => "burst_traffic",
        "windows" => 10,
        "traffic_bearing_windows" => 10
      })
    ]

    burst = ShadowReport.compute(entries)["burst_traffic"]

    # Incidents: A, B, and the operator-witnessed one. D is
    # suppressed. A is covered by the two-window join (not a
    # candidate); B is the only candidate, and it is confirmed;
    # the witnessed miss confirms itself.
    assert burst.incidents == 3
    assert burst.candidate_fns == [4]
    assert burst.confirmed_fns == 2
  end

  test "denial clusters are incidents; two denials are not" do
    now = ~U[2026-11-28 12:00:00Z]
    summary = %{"rule" => "denial_spike", "windows" => 10, "traffic_bearing_windows" => 10}

    cluster_entries = [
      entry(1, "budget_denial", now, %{}),
      entry(2, "budget_denial", DateTime.add(now, 10, :second), %{}),
      entry(3, "budget_denial", DateTime.add(now, 20, :second), %{}),
      entry(4, "rule_evaluation_summary", DateTime.add(now, 30, :second), summary)
    ]

    stats = ShadowReport.compute(cluster_entries)
    assert stats["denial_spike"].incidents == 1
    assert stats["denial_spike"].candidate_fns == [1]

    pair_entries = [
      entry(1, "budget_denial", now, %{}),
      entry(2, "budget_denial", DateTime.add(now, 10, :second), %{}),
      entry(3, "rule_evaluation_summary", DateTime.add(now, 30, :second), summary)
    ]

    stats = ShadowReport.compute(pair_entries)
    assert stats["denial_spike"].incidents == 0
    assert stats["denial_spike"].candidate_fns == []
  end

  test "recalibrated gate: passes a qualifying rule, fails closed per condition" do
    now = System.system_time(:millisecond)
    twenty_days_ago = now - 20 * 86_400_000

    qualifying = %{
      rule: "burst_traffic",
      matches: 12,
      drill_matches: 3,
      sampled: 20,
      sampled_labeled: 20,
      sampled_unlabeled: 0,
      sampled_unlabeled_seqs: [],
      confirmed: 19,
      false_positives: 1,
      uncertain: 0,
      fp_share: 0.05,
      evaluated_windows: 400,
      traffic_bearing_windows: 250,
      first_seen_ms: twenty_days_ago,
      incidents: 2,
      candidate_fns: [123],
      confirmed_fns: 0,
      fixtures: %{
        evaluated_windows: 150,
        true_positives: 40,
        false_positives: 3,
        false_negatives: 0,
        near_miss_negatives: 35
      }
    }

    bar = ShadowReport.bar()
    assert :ok = ShadowReport.promotion_check(qualifying, bar, now)

    # Fixture-side failures close the gate, each named.
    no_fixtures = %{qualifying | fixtures: nil}
    assert {:error, reasons} = ShadowReport.promotion_check(no_fixtures, bar, now)
    assert :fixture_evidence_missing in reasons

    fixture_fn = put_in(qualifying.fixtures.false_negatives, 1)
    assert {:error, reasons} = ShadowReport.promotion_check(fixture_fn, bar, now)
    assert reasons == [:fixture_fn_present]

    fixture_fp = put_in(qualifying.fixtures.false_positives, 30)
    assert {:error, reasons} = ShadowReport.promotion_check(fixture_fp, bar, now)
    assert reasons == [:fixture_fp_share_exceeded]

    # Online-side failures close the gate, each named.
    unlabeled = %{qualifying | sampled_unlabeled: 1}
    assert {:error, reasons} = ShadowReport.promotion_check(unlabeled, bar, now)
    assert reasons == [:unlabeled_sample]

    online_fp = %{qualifying | fp_share: 0.2}
    assert {:error, reasons} = ShadowReport.promotion_check(online_fp, bar, now)
    assert reasons == [:online_fp_share_exceeded]

    quiet = %{qualifying | traffic_bearing_windows: 100}
    assert {:error, reasons} = ShadowReport.promotion_check(quiet, bar, now)
    assert reasons == [:insufficient_traffic_windows]

    fn_bad = %{qualifying | confirmed_fns: 1}
    assert {:error, reasons} = ShadowReport.promotion_check(fn_bad, bar, now)
    assert reasons == [:confirmed_fn_present]

    # The snapshot prints its denominators; with zero incidents
    # it states that recall rests on fixtures.
    snap = ShadowReport.snapshot(%{qualifying | incidents: 0}, now)
    assert snap.incidents == 0
    assert snap.recall_basis == "fixtures_only"
    assert snap.fp_denominator == 20
    assert snap.organic_matches == 9
  end

  test "sunset: an old unpromotable rule is due a ruling; a qualifying or young one is not" do
    now = System.system_time(:millisecond)
    bar = ShadowReport.bar()

    old_stuck = %{
      ShadowReport.empty_stats()
      | rule: "burst_traffic",
        first_seen_ms: now - 70 * 86_400_000,
        traffic_bearing_windows: 300
    }

    assert ShadowReport.sunset?(old_stuck, bar, now)

    young = %{old_stuck | first_seen_ms: now - 10 * 86_400_000, traffic_bearing_windows: 10}
    refute ShadowReport.sunset?(young, bar, now)
  end
end
