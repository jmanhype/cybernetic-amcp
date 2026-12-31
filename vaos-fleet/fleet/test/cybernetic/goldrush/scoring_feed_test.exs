defmodule Cybernetic.Goldrush.ScoringFeedTest do
  @moduledoc """
  UNI-x49v deploy leg (Leg BR, 2026-12-21): the
  scoring caller + standing shadow invariant.
  Engine-shaped `:rule_match` verdicts in the chain
  are drained by the feed into audited scoring
  batches, walked through shadow origination, and
  certified by read-back from the chain alone — a
  forced mismatch raises the algedonic signal record,
  and a killed walk certifies against its run-level
  record. Every claim is asserted IN the audit chain.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.ScoringFeed
  alias Cybernetic.Goldrush.ScoringReadback

  @fence_table :goldrush_widening_kill

  # ---------------------------------------------------------------
  # Helpers (the ScoringAudit test pattern, Leg BO)
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "br-kit-audit-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid) do
        try do
          GenServer.stop(log_pid)
        catch
          :exit, _ -> :ok
        end
      end

      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  # An Engine verdict, in the exact record shape
  # `Cybernetic.Goldrush.Engine.fire/4` writes.
  defp rule_match!(rule, intensity, window) do
    {:ok, _seq} =
      Log.record_sync(:rule_match, %{
        rule: rule,
        mode: :shadow,
        window: window,
        would_be_signal: %{type: :pain, intensity: intensity}
      })

    :ok
  end

  defp payloads(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["payload"])
  end

  defp establish(state) do
    {report, state} = ScoringFeed.run_cycle(state)
    assert report.status == :cursor_established
    state
  end

  # ---------------------------------------------------------------
  # The full cycle: drain -> score -> walk -> certify
  # ---------------------------------------------------------------

  test "a cycle drains verdicts into a scored, walked, certified batch" do
    dir = start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    # Two burst verdicts (the later one louder) and one
    # denial verdict, in the Engine's record shape.
    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("burst_traffic", 0.85, %{count: 140, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})

    {report, state} = ScoringFeed.run_cycle(state)

    assert report.status == :batch_certified
    assert report.matches == 3
    assert report.skipped_matches == 0
    assert report.candidates == 2
    assert report.ranked == 2
    assert report.walk == :originated
    assert report.verify == :ok
    assert report.certified_record == :recorded
    # Costs: burst chunk carries 2 verdicts, denial 1;
    # both originated under the default ceiling.
    assert report.spent == 3
    assert state.spent == 3
    assert state.certified == 1

    batch_id = report.batch_id

    # Scoring records: one per candidate; the burst
    # candidate rests on both verdicts and scores the
    # maximum intensity.
    scoring = Enum.filter(payloads("goldrush_scoring_decision"), &(&1["batch_id"] == batch_id))
    assert length(scoring) == 2

    burst = Enum.find(scoring, &(&1["signal_id"] == "goldrush:burst_traffic"))
    assert burst["rank"] == 1
    assert burst["final_score"] == 0.85
    assert burst["cost"] == 2
    assert length(burst["contributions"]) == 2

    denial = Enum.find(scoring, &(&1["signal_id"] == "goldrush:denial_spike"))
    assert denial["rank"] == 2
    assert denial["final_score"] == 0.75
    assert denial["cost"] == 1

    # Origination decisions, batch-scoped, same order.
    decisions =
      Enum.filter(payloads("goldrush_origination_decision"), &(&1["batch_id"] == batch_id))

    assert [
             %{"signal_id" => "goldrush:burst_traffic", "decision" => "would_originate"},
             %{"signal_id" => "goldrush:denial_spike", "decision" => "would_originate"}
           ] = decisions

    # The certification record stands in the chain, and
    # NO mismatch signal was raised.
    assert [%{"batch_id" => ^batch_id, "verified" => true, "walk" => "originated"}] =
             payloads("goldrush_batch_certified")

    assert [] ==
             Enum.filter(
               payloads("algedonic_signal"),
               &(&1["source"] == "goldrush_scoring_readback")
             )

    # Independent read-back agrees (not the feed's own
    # say-so): reconstruction == decisions.
    entries = Log.entries_between()
    assert {:ok, ranking} = ScoringReadback.reconstruct(entries, batch_id)

    assert :ok =
             ScoringReadback.verify_against_decisions(
               ranking,
               payloads("goldrush_origination_decision"),
               batch_id
             )

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.checkpoint_state == :current

    # A second cycle with no new verdicts writes no
    # batch records at all.
    before = length(Log.entries_between())
    {report2, _state} = ScoringFeed.run_cycle(state)
    assert report2.status == :no_matches
    assert length(Log.entries_between()) == before
  end

  test "verdicts that cannot form contributions are skipped and counted, never scored" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    # Intensity off the Engine's scale: no contribution
    # can be formed.
    rule_match!("burst_traffic", 1.7, %{count: 10})
    rule_match!("cost_anomaly", 0.5, %{tokens_last_hour: 12_000, threshold: 10_000.0})

    {report, _state} = ScoringFeed.run_cycle(state)

    assert report.status == :batch_certified
    assert report.matches == 2
    assert report.skipped_matches == 1
    assert report.candidates == 1

    assert [%{"signal_id" => "goldrush:cost_anomaly"}] =
             Enum.filter(
               payloads("goldrush_scoring_decision"),
               &(&1["batch_id"] == report.batch_id)
             )
  end

  # ---------------------------------------------------------------
  # The invariant fires: forced mismatch
  # ---------------------------------------------------------------

  test "a batch that does not read back raises the algedonic signal record" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.8, %{count: 90, threshold: 50.0, median: 10.0, window_s: 60})
    rule_match!("denial_spike", 0.75, %{denials: 12, requests: 30, share: 0.4, window_s: 600})

    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    batch_id = report.batch_id

    # Doctor the read: drop the rank-1 decision entry.
    # The reconstruction now has a ranked signal with
    # no decision — the certification must fail AND
    # the failure must land on the chain as an
    # algedonic signal record.
    doctored =
      Enum.reject(Log.entries_between(), fn entry ->
        entry["type"] == "goldrush_origination_decision" and
          entry["payload"]["batch_id"] == batch_id and
          entry["payload"]["rank"] == 1
      end)

    assert {:error, {:missing_decision, "goldrush:burst_traffic"}} =
             ScoringFeed.verify_batch(batch_id, doctored)

    signals =
      Enum.filter(
        payloads("algedonic_signal"),
        &(&1["source"] == "goldrush_scoring_readback")
      )

    assert [signal] = signals
    assert signal["signal_type"] == "pain"
    assert signal["signal_id"] == "scoring-mismatch-" <> batch_id
    assert signal["batch_id"] == batch_id
    assert signal["reason"] =~ "missing_decision"

    # The undoctored read still certifies cleanly.
    assert :ok = ScoringFeed.verify_batch(batch_id, Log.entries_between())
  end

  test "a tampered scoring record is caught by the invariant, not certified" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.8, %{count: 90, threshold: 50.0, median: 10.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(state)
    batch_id = report.batch_id

    # Rewrite the recorded final score in the read:
    # recomputation from the recorded contributions
    # exposes it.
    doctored =
      Enum.map(Log.entries_between(), fn entry ->
        if entry["type"] == "goldrush_scoring_decision" and
             entry["payload"]["batch_id"] == batch_id do
          put_in(entry, ["payload", "final_score"], 0.99)
        else
          entry
        end
      end)

    assert {:error, {:score_mismatch, %{signal_id: "goldrush:burst_traffic"}}} =
             ScoringFeed.verify_batch(batch_id, doctored)

    assert [%{"batch_id" => ^batch_id}] =
             Enum.filter(
               payloads("algedonic_signal"),
               &(&1["source"] == "goldrush_scoring_readback")
             )
  end

  # ---------------------------------------------------------------
  # Killed walk: certified against the run-level record
  # ---------------------------------------------------------------

  test "a killed walk certifies against its run-level record, with no mismatch signal" do
    start_audit_log!()

    # The fence in its killed state (the Origination
    # test pattern: the test owns the table; the code
    # under test reads it directly).
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    :ets.insert(@fence_table, {:kill_all, true})
    :ets.insert(@fence_table, {:loaded, true})

    on_exit(fn ->
      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, :kill_all)
        :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    state = establish(ScoringFeed.new_state(tick_ms: nil))
    rule_match!("burst_traffic", 0.8, %{count: 90, threshold: 50.0, median: 10.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(state)

    assert report.status == :batch_certified
    assert report.walk == :killed
    assert report.verify == :ok
    # Nothing originated, so nothing was spent.
    assert report.spent == 0

    # The batch's only origination record is the
    # run-level kill record, carrying the batch id.
    assert [kill] =
             Enum.filter(
               payloads("goldrush_origination_decision"),
               &(&1["batch_id"] == report.batch_id)
             )

    assert kill["decision"] == "killed"
    assert kill["signals_suppressed"] == 1

    assert [%{"walk" => "killed"}] = payloads("goldrush_batch_certified")

    assert [] ==
             Enum.filter(
               payloads("algedonic_signal"),
               &(&1["source"] == "goldrush_scoring_readback")
             )
  end

  # ---------------------------------------------------------------
  # GenServer wrapper
  # ---------------------------------------------------------------

  test "the GenServer wrapper drives cycles on demand" do
    start_audit_log!()

    {:ok, pid} = ScoringFeed.start_link(tick_ms: nil)

    on_exit(fn ->
      if Process.alive?(pid) do
        try do
          GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end
      end
    end)

    assert ScoringFeed.cycle_now().status == :cursor_established

    rule_match!("tool_failure_burst", 0.5, %{failures: 6, min_failures: 4, window_s: 300})

    report = ScoringFeed.cycle_now()
    assert report.status == :batch_certified
    assert ScoringFeed.last_report().batch_id == report.batch_id

    status = ScoringFeed.status()
    assert status.batches == 1
    assert status.certified == 1
    assert status.mismatches == 0
    assert status.cursor_established == true

    GenServer.stop(pid)
  end

  # ---------------------------------------------------------------
  # The cursor rebuild (UNI-asy3 term T1, wiring leg
  # 2026-12-24): a fresh incarnation derives its
  # resume point from the chain's completed batches
  # and scores the verdicts no completed batch
  # covers — the ones written while the daemon was
  # down, and the ones an interrupted batch left
  # behind.
  # ---------------------------------------------------------------

  defp rule_match_seqs do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "rule_match"))
    |> Enum.map(& &1["seq"])
  end

  test "rebuild: verdicts written while the feed was down are scored by the next incarnation" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("burst_traffic", 0.85, %{count: 140, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    covered_through = rule_match_seqs() |> Enum.max()

    # The daemon goes down; the Engine keeps writing.
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    rule_match!("burst_traffic", 0.6, %{count: 60, threshold: 50.0, median: 12.0, window_s: 60})

    # A fresh incarnation: its first cycle rebuilds.
    {report, state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))

    assert report.cursor_rebuilt == true
    assert report.covered_through_seq == covered_through
    assert report.rebuilt_matches == 2
    assert report.matches == 2
    assert report.status == :batch_certified
    assert state.certified == 1

    # Exactly two batches were ever scored: the
    # covered verdicts were NOT re-scored (batch 1
    # made 1 candidate; the rebuild's batch made 2).
    assert length(payloads("goldrush_scoring_decision")) == 3
    assert length(payloads("goldrush_batch_certified")) == 2
  end

  test "rebuild: an interrupted batch's verdicts are re-scored under a fresh batch id" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified

    # A verdict arrives, and a batch starts over it
    # but dies mid-cycle: a scoring record stands
    # under its batch id, with no certification and
    # no mismatch signal — an incomplete batch.
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    [interrupted_seq] = rule_match_seqs() |> Enum.take(-1)

    {:ok, _seq} =
      Log.record_sync(:goldrush_scoring_decision, %{
        batch_id: "feed-#{interrupted_seq}-#{interrupted_seq}-424242",
        signal_id: "goldrush:denial_spike",
        signal_version: "m-interrupted",
        rank: 1
      })

    rule_match!("burst_traffic", 0.6, %{count: 60, threshold: 50.0, median: 12.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))

    assert report.cursor_rebuilt == true
    # Both the interrupted batch's verdict and the
    # later one are above the covered-through seq.
    assert report.matches == 2
    assert report.status == :batch_certified
    assert report.batch_id != "feed-#{interrupted_seq}-#{interrupted_seq}-424242"
  end

  test "rebuild: a mismatch-signalled batch counts as completed and is not re-scored" do
    start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified

    # A verdict the read-back refused: its batch's
    # outcome on the chain is the mismatch signal.
    # (Written directly here to pin the derivation
    # rule: the signal naming a batch completes it.)
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    [refused_seq] = rule_match_seqs() |> Enum.take(-1)

    {:ok, _seq} =
      Log.record_sync(:algedonic_signal, %{
        signal_type: :pain,
        intensity: 0.9,
        source: :goldrush_scoring_readback,
        signal_id: "scoring-mismatch-feed-#{refused_seq}-#{refused_seq}-777",
        batch_id: "feed-#{refused_seq}-#{refused_seq}-777",
        check: "goldrush_scoring_readback",
        reason: "forced for the derivation test"
      })

    rule_match!("burst_traffic", 0.6, %{count: 60, threshold: 50.0, median: 12.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))

    assert report.cursor_rebuilt == true
    assert report.covered_through_seq == refused_seq
    assert report.matches == 1
    assert report.status == :batch_certified
  end

  test "no completed batches: the first cycle establishes at the head and scores nothing" do
    start_audit_log!()

    # Verdicts from before the feed ever ran are the
    # historical record's, not the invariant's.
    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))

    assert report.status == :cursor_established
    assert payloads("goldrush_scoring_decision") == []
    assert payloads("goldrush_batch_certified") == []
  end

  # The rebuild's failure discipline (both review
  # seats held the first draft on this): a failed
  # first attempt must leave the incarnation
  # uninitialized, so the next cycle runs the rebuild
  # again — never advanced past the verdicts it
  # exists to rescue. The rig's reachable failure is
  # the audit log itself going away between
  # incarnations (score_and_rank's only failure is an
  # unavailable audit, which the read already gates);
  # the state discipline it pins is the same one the
  # scoring-failure branch relies on, since the state
  # now enters run_batch unmodified.
  test "rebuild: a failed first attempt leaves the incarnation uninitialized and the next cycle rebuilds" do
    dir = start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified

    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    rule_match!("burst_traffic", 0.6, %{count: 60, threshold: 50.0, median: 12.0, window_s: 60})

    GenServer.stop(Process.whereis(Log))

    {report, state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))
    assert report.status == :log_not_running
    assert state.cursor == :uninitialized

    {:ok, _pid} = Log.start_link(dir: dir)

    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.cursor_rebuilt == true
    assert report.status == :batch_certified
    assert report.matches == 2

    GenServer.stop(Process.whereis(Log))
  end

  # Posture (c), pinned: a chain that does not prove
  # itself earns no cursor, the incarnation stays
  # uninitialized (a stored nil would hand the
  # steady-state clause a full read to misread as
  # all-new verdicts), nothing is scored — and once
  # the chain proves itself again, the rebuild scores
  # exactly the uncovered verdicts.
  test "rebuild: an unproven chain earns no cursor and scores nothing until it proves itself" do
    dir = start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    assert length(payloads("goldrush_scoring_decision")) == 1

    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})

    original = tamper_chain!(dir)

    {report, state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))
    assert report.status == :chain_unproven
    assert state.cursor == :uninitialized
    assert length(payloads("goldrush_scoring_decision")) == 1

    {report, state} = ScoringFeed.run_cycle(state)
    assert report.status == :chain_unproven
    assert state.cursor == :uninitialized
    assert length(payloads("goldrush_scoring_decision")) == 1

    restore_chain!(dir, original)

    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.cursor_rebuilt == true
    assert report.matches == 1
    assert length(payloads("goldrush_scoring_decision")) == 2
  end

  # The same proof failure under a RUNNING
  # incarnation: the steady-state clause must not
  # store the nil cursor or score the full read.
  # It resets to :uninitialized, and the rebuild —
  # not the tail path — owns the recovery.
  test "rebuild: a chain that stops proving itself mid-incarnation resets and rebuilds on recovery" do
    dir = start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    assert length(payloads("goldrush_scoring_decision")) == 1

    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})

    original = tamper_chain!(dir)

    {report, state} = ScoringFeed.run_cycle(state)
    assert report.status == :chain_unproven
    assert state.cursor == :uninitialized
    assert length(payloads("goldrush_scoring_decision")) == 1

    restore_chain!(dir, original)

    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.cursor_rebuilt == true
    assert report.matches == 1
    assert report.status == :batch_certified
    # Nothing covered was scored twice.
    assert length(payloads("goldrush_scoring_decision")) == 2
  end

  # The absorbed case, pinned to the moduledoc's
  # exact claim: a batch whose outcome record never
  # landed, with a LATER batch completed over it, is
  # covered by the prefix property — its verdicts
  # were scored and are not re-scored; only the
  # missing certification is outstanding, and that
  # is the gap report's surface, not the rebuild's.
  test "rebuild: an outcome-less batch absorbed by a later completed batch is not re-scored" do
    start_audit_log!()

    # Batch A: a verdict, and its scoring record —
    # but no outcome record (the certification write
    # is the one that failed, in the world this pins).
    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    [seq_a] = rule_match_seqs()

    {:ok, _seq} =
      Log.record_sync(:goldrush_scoring_decision, %{
        batch_id: "feed-#{seq_a}-#{seq_a}-313131",
        signal_id: "goldrush:burst_traffic",
        signal_version: "m-a",
        rank: 1
      })

    # The feed incarnation starts AFTER A: its
    # establishment is at the head, past A's verdict,
    # exactly as the incarnation whose certification
    # write failed had already advanced. (A round-3
    # review note caught the first draft of this test
    # establishing before A, which let B's own range
    # cover A and proved nothing about the prefix.)
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    # Batch B runs through the feed; its tail holds
    # only its own verdict, so its range starts at
    # seq_b — A's verdict is covered only by the
    # prefix property, not by B's range.
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    [_seq_a2, seq_b] = rule_match_seqs()
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    assert String.starts_with?(report.batch_id, "feed-#{seq_b}-#{seq_b}-")

    decisions_before = length(payloads("goldrush_scoring_decision"))

    # A fresh incarnation, with one more verdict
    # written: the rebuild's boundary is exactly
    # seq_b, only the new verdict is above it, and
    # A's verdict is not re-scored.
    rule_match!("burst_traffic", 0.6, %{count: 60, threshold: 50.0, median: 12.0, window_s: 60})

    {report, _state} = ScoringFeed.run_cycle(ScoringFeed.new_state(tick_ms: nil))
    assert report.cursor_rebuilt == true
    assert report.covered_through_seq == seq_b
    assert report.matches == 1
    assert length(payloads("goldrush_scoring_decision")) == decisions_before + 1
    assert length(payloads("goldrush_batch_certified")) == 2
  end

  # The :reestablished_unscored relabel (GLM bundle-2
  # re-vote): it fires ONLY when a full read under a
  # live cursor derives NO completed batch. A stale
  # cursor (right dir, wrong hash) fails the tail
  # proof and forces the full read.
  defp stale_cursor(dir),
    do: %{dir: dir, seq: 0, hash: String.duplicate("f", 64), files: []}

  test "full read under a live cursor with no completed batch names the unscored window" do
    dir = start_audit_log!()

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("burst_traffic", 0.85, %{count: 140, threshold: 50.0, median: 12.0, window_s: 60})

    state = ScoringFeed.new_state(tick_ms: nil, cursor: stale_cursor(dir))
    {report, state} = ScoringFeed.run_cycle(state)

    assert report.status == :reestablished_unscored
    assert report.verdicts_in_read == 2
    assert state.cursor != :uninitialized
    assert payloads("goldrush_scoring_decision") == []
  end

  test "full read under a live cursor with every verdict covered is NOT relabeled" do
    dir = start_audit_log!()
    state = establish(ScoringFeed.new_state(tick_ms: nil))

    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    covered = rule_match_seqs() |> Enum.max()
    decisions_before = length(payloads("goldrush_scoring_decision"))

    state = ScoringFeed.new_state(tick_ms: nil, cursor: stale_cursor(dir))
    {report, _state} = ScoringFeed.run_cycle(state)

    # The derivation found the completed batch
    # covering the only verdict: an exact boundary,
    # reported plainly — no unscored window claimed.
    assert report.status == :cursor_established
    assert report.cursor_rebuilt == true
    assert report.covered_through_seq == covered
    assert length(payloads("goldrush_scoring_decision")) == decisions_before
  end

  # Flip one hex character in the second entry's
  # hash (same byte size, still valid JSON): the
  # chain's linkage no longer proves itself. Returns
  # the original character for restoration.
  defp tamper_chain!(dir) do
    [file | _] = dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".jsonl")) |> Enum.sort()
    path = Path.join(dir, file)
    content = File.read!(path)
    [first, second | rest] = String.split(content, "\n")
    <<"{\"hash\":\"", char::utf8, tail::binary>> = second
    flipped = if char == ?a, do: "b", else: "a"
    tampered = "{\"hash\":\"" <> flipped <> tail
    File.write!(path, Enum.join([first, tampered | rest], "\n"))
    <<char>>
  end

  defp restore_chain!(dir, original) do
    [file | _] = dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".jsonl")) |> Enum.sort()
    path = Path.join(dir, file)
    content = File.read!(path)
    [first, second | rest] = String.split(content, "\n")
    <<"{\"hash\":\"", _flipped::utf8, tail::binary>> = second
    File.write!(path, Enum.join([first, "{\"hash\":\"" <> original <> tail | rest], "\n"))
    :ok
  end
end
