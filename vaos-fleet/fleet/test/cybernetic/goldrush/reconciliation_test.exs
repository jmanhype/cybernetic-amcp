defmodule Cybernetic.Goldrush.ReconciliationTest do
  @moduledoc """
  UNI-j0h2 spend reconciliation (Leg BU, 2026-12-21):
  the report is derived from the audit chain alone and
  re-walks every batch's committed arithmetic —
  mixed organic + exercise chains reconcile to
  hand-computed totals, killed periods are accounted,
  exercise artifacts are labelled (BT carry-forward
  N3), and an omitted or tampered decision record is
  flagged as a discrepancy instead of being reconciled
  around.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.KillControl
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Reconciliation
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill
  @owner_token "test-owner-token-not-a-real-secret"

  # ---------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bu-recon-audit-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      safe_stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  # Processes started with start_link from the test
  # process may already be dead (link semantics) when
  # on_exit runs; a stop that races that death is not
  # a failure.
  defp safe_stop(nil), do: :ok

  defp safe_stop(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    :ok
  catch
    :exit, _ -> :ok
  end

  # The Leg BL rig (fence table + empty Registry + real
  # widening ledger), for tests that need real kill
  # records on the chain.
  defp start_widening_rig!(dir) do
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])

    {registry_pid, registry_started_here} =
      case Registry.start_link(keys: :unique, name: Cybernetic.VSM.Registry) do
        {:ok, pid} -> {pid, true}
        {:error, {:already_started, pid}} -> {pid, false}
      end

    state_path = Path.join(dir, "widening_state.json")
    {:ok, ledger_pid} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

    on_exit(fn ->
      safe_stop(ledger_pid)
      if registry_started_here, do: safe_stop(registry_pid)

      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, {:kill, Origination.scope()})
        :ets.delete(@fence_table, :kill_all)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    :ok
  end

  defp signal(id, score, cost), do: %{id: id, score: score, cost: cost}

  defp context(ceiling, extra \\ %{}) do
    Map.merge(%{ceiling: ceiling, spent: 0, seen: SeenSet.new()}, extra)
  end

  defp decisions do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_origination_decision"))
  end

  defp run_by_key(report, key) do
    Enum.find(report.batches, fn run -> run.key == key end)
  end

  # ---------------------------------------------------------------
  # The mixed chain: organic + exercise + a killed period
  # ---------------------------------------------------------------

  test "mixed organic + exercise chain reconciles to hand-computed totals" do
    dir = start_audit_log!()
    start_widening_rig!(dir)

    # Batch A (organic, scored-batch shape): ceiling 10.
    # a1 cost 4 originates (committed 4), a2 cost 5
    # originates (9), a3 cost 2 defers (9 + 2 > 10).
    assert {:ok, summary_a} =
             Origination.originate(
               [signal("a1", 0.9, 4), signal("a2", 0.8, 5), signal("a3", 0.7, 2)],
               context(10, %{batch_id: "op-a"})
             )

    assert summary_a.committed == 9

    # Its certification record, in the feed's shape.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_batch_certified, %{
               batch_id: "op-a",
               candidates: 3,
               ranked: 3,
               refused: 0,
               walk: "originated",
               committed: 9,
               verified: true
             })

    # Batch B (exercise, BK-era unbatched shape, bk-
    # signals): ceiling 5. bk-a cost 3 originates (3),
    # bk-b cost 3 defers (3 + 3 > 5). The defaults
    # carry no prefixes, so the caller labels its own
    # synthetic batch via opts at the report call
    # below (additions-only registry).
    assert {:ok, summary_b} =
             Origination.originate(
               [signal("bk-a", 0.9, 3), signal("bk-b", 0.8, 3)],
               context(5)
             )

    assert summary_b.committed == 3

    # A killed period through the standing control:
    # two signals suppressed, accounted in the period.
    assert {:ok, _} = KillControl.kill()

    assert {:error, :goldrush_killed} =
             Origination.originate(
               [signal("x1", 0.9, 1), signal("x2", 0.8, 1)],
               context(10)
             )

    assert {:ok, _} = KillControl.resume(@owner_token)

    # Batch C (organic, unbatched): c1 cost 2 originates.
    assert {:ok, summary_c} =
             Origination.originate([signal("c1", 0.9, 2)], context(10))

    assert summary_c.committed == 2

    # One algedonic artifact from the disclosed BR
    # exercise batch — labelled exercise, never organic.
    assert {:ok, _seq} =
             Log.record_sync(:algedonic_signal, %{
               source: :goldrush_scoring_readback,
               signal_id: "scoring-mismatch-feed-14901-14904-9794",
               batch_id: "feed-14901-14904-9794",
               reason: :missing_decision,
               intensity: 0.9
             })

    assert {:ok, report} =
             Reconciliation.report_from_chain(exercise_signal_prefixes: ["bk-"])

    assert report.status == :reconciled
    assert report.discrepancies == []

    # Hand-computed totals: organic 9 + 2 committed,
    # exercise 3; the killed run's 2 suppressed signals
    # are organic (a real operator kill in this test).
    assert report.totals.organic.committed == 11
    assert report.totals.organic.deferred == 1
    assert report.totals.organic.originated == 3
    assert report.totals.organic.signals_suppressed == 2
    assert report.totals.exercise.committed == 3
    assert report.totals.exercise.deferred == 1
    assert report.totals.exercise.originated == 1

    # The killed period is delimited by the ledger's
    # own records and carries the suppressed count.
    assert [period] = report.killed_periods
    assert is_integer(period.kill_seq)
    assert is_integer(period.resume_seq)

    killed_run = Enum.find(report.batches, fn run -> run.kind == :killed end)
    assert killed_run.signals_suppressed == 2
    assert killed_run.seq_first > period.kill_seq
    assert killed_run.seq_first < period.resume_seq

    # Batch A certified clean; batch B classified
    # exercise by the caller-passed signal prefix.
    run_a = run_by_key(report, {:batch, "op-a"})
    assert run_a.classification == :organic
    assert run_a.committed == 9
    assert run_a.notes == []

    run_b =
      Enum.find(report.batches, fn run ->
        run.classification == :exercise and run.kind == :decisions
      end)

    assert run_b.committed == 3

    # The algedonic artifact is exercise, not organic.
    assert report.mismatch_signals == %{total: 1, organic: 0, exercise: 1}
  end

  # ---------------------------------------------------------------
  # Exercise labelling: the disclosed defaults
  # ---------------------------------------------------------------

  test "the disclosed BR exercise batch is labelled exercise by default" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate(
               [signal("synthetic-seed", 0.85, 2)],
               context(50, %{batch_id: "feed-14901-14904-9794"})
             )

    assert {:ok, _} =
             Origination.originate(
               [signal("real-work", 0.9, 2)],
               context(50, %{batch_id: "op-real"})
             )

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :reconciled

    exercise_run = run_by_key(report, {:batch, "feed-14901-14904-9794"})
    assert exercise_run.classification == :exercise
    assert report.totals.exercise.committed == 2

    organic_run = run_by_key(report, {:batch, "op-real"})
    assert organic_run.classification == :organic
    assert report.totals.organic.committed == 2
  end

  # ---------------------------------------------------------------
  # Exercise labelling: the Leg CA range (Leg CD)
  # ---------------------------------------------------------------

  # The Leg CA Decision-17 exercise batches (live chain
  # seqs 15267–15304) are disclosed exercise artifacts:
  # labelled exercise by DEFAULT, so the five exercise
  # work creations can never be counted as organic
  # spend by a later reconciliation.
  test "the disclosed CA exercise batches are labelled exercise by default" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate(
               [signal("ca-alpha", 0.95, 10), signal("ca-bravo", 0.9, 7)],
               context(50, %{batch_id: "ca-exercise-20261221-a"})
             )

    assert {:ok, _} =
             Origination.originate(
               [signal("ca-foxtrot", 0.7, 20)],
               context(50, %{batch_id: "ca-exercise-20261221-b"})
             )

    assert {:ok, _} =
             Origination.originate(
               [signal("real-work", 0.9, 2)],
               context(50, %{batch_id: "op-real"})
             )

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :reconciled

    for batch <- ["ca-exercise-20261221-a", "ca-exercise-20261221-b"] do
      run = run_by_key(report, {:batch, batch})
      assert run.classification == :exercise
    end

    # Exercise totals carry exactly the CA batches'
    # spend (17 + 20); the organic run stands alone.
    assert report.totals.exercise.committed == 37
    assert report.totals.exercise.originated == 3

    organic_run = run_by_key(report, {:batch, "op-real"})
    assert organic_run.classification == :organic
    assert report.totals.organic.committed == 2
    assert report.totals.organic.originated == 1
  end

  # The registry entry is EXACT — batches and seqs
  # only, no prefixes, no bleed: every one of the five
  # CA batch ids labels a run exercise even at seqs far
  # outside the exercise range (the batch half), and an
  # unbatched run is exercise exactly when its records
  # sit inside seqs 15267–15304 (the seq half) — one
  # seq to either side stays organic.
  test "the CA registry entry is exact: all five batch ids, and the seq range with no bleed" do
    decision = fn seq, batch_id, signal_id ->
      payload =
        %{
          "signal_id" => signal_id,
          "signal_version" => "v1",
          "rank" => 1,
          "score" => 0.5,
          "cost" => 5,
          "decision" => "would_originate",
          "reason" => nil,
          "ceiling" => 50,
          "committed_before" => 0,
          "scope" => Origination.scope(),
          "mode" => "shadow"
        }
        |> then(fn p -> if batch_id, do: Map.put(p, "batch_id", batch_id), else: p end)

      %{"seq" => seq, "type" => "goldrush_origination_decision", "payload" => payload}
    end

    ca_batches = [
      "ca-exercise-20261221-a",
      "ca-exercise-20261221-k",
      "ca-exercise-20261221-k2",
      "ca-exercise-20261221-b",
      "ca-exercise-20261221-c"
    ]

    # Batch half: CA batch ids at foreign seqs.
    batch_entries =
      ca_batches
      |> Enum.with_index(1)
      |> Enum.map(fn {batch, i} -> decision.(900_000 + i, batch, "foreign-#{i}") end)

    # Seq half: unbatched runs at the range endpoints
    # and interior (exercise), and one seq to either
    # side of the range (organic).
    seq_entries =
      Enum.map([15_267, 15_285, 15_304], fn seq -> decision.(seq, nil, "in-#{seq}") end) ++
        Enum.map([15_266, 15_305], fn seq -> decision.(seq, nil, "out-#{seq}") end)

    report = Reconciliation.report(batch_entries ++ seq_entries)
    assert report.status == :reconciled

    for batch <- ca_batches do
      run = run_by_key(report, {:batch, batch})
      assert run.classification == :exercise
    end

    for seq <- [15_267, 15_285, 15_304] do
      run = run_by_key(report, {:run, seq})
      assert run.classification == :exercise
    end

    for seq <- [15_266, 15_305] do
      run = run_by_key(report, {:run, seq})
      assert run.classification == :organic
    end

    # Totals split exactly: 5 batch runs + 3 in-range
    # runs exercise (8 × 5), the 2 out-of-range runs
    # organic (2 × 5) — the entry moves nothing else.
    assert report.totals.exercise.committed == 40
    assert report.totals.exercise.batches == 8
    assert report.totals.organic.committed == 10
    assert report.totals.organic.batches == 2
  end

  # ---------------------------------------------------------------
  # Discrepancy detection: omission and tamper
  # ---------------------------------------------------------------

  test "an omitted decision record is flagged, and its batch is not reconciled" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate(
               [signal("d1", 0.9, 2), signal("d2", 0.8, 2), signal("d3", 0.7, 2)],
               context(10, %{batch_id: "op-omit"})
             )

    entries = Log.entries_between()
    [_first, _second, third] = decisions()

    # Drop the middle decision from the read.
    tampered_read =
      Enum.reject(entries, fn entry ->
        entry["type"] == "goldrush_origination_decision" and
          entry["payload"]["signal_id"] == "d2"
      end)

    assert length(tampered_read) == length(entries) - 1
    assert third["payload"]["signal_id"] == "d3"

    report = Reconciliation.report(tampered_read)
    assert report.status == :discrepancy

    run = run_by_key(report, {:batch, "op-omit"})
    assert run in report.unverified

    discrepancy_kinds = Enum.map(run.discrepancies, fn {kind, _detail} -> kind end)
    assert :committed_gap in discrepancy_kinds
    assert :rank_sequence in discrepancy_kinds

    # The batch's spend is NOT in the reconciled totals.
    assert report.totals.organic.committed == 0
  end

  test "a tampered decision record is flagged, never reconciled falsely" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate(
               [signal("t1", 0.9, 2), signal("t2", 0.8, 2), signal("t3", 0.7, 2)],
               context(10, %{batch_id: "op-tamper"})
             )

    entries = Log.entries_between()

    # Rewrite t2's cost in the read: 2 -> 5. The next
    # record's committed_before (4) no longer continues
    # the chain (2 + 5 = 7).
    tampered_read =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_origination_decision" and
             entry["payload"]["signal_id"] == "t2" do
          put_in(entry, ["payload", "cost"], 5)
        else
          entry
        end
      end)

    report = Reconciliation.report(tampered_read)
    assert report.status == :discrepancy

    run = run_by_key(report, {:batch, "op-tamper"})
    assert run in report.unverified
    assert Enum.any?(run.discrepancies, fn {kind, _} -> kind == :committed_gap end)
    assert report.totals.organic.committed == 0
  end

  test "a decision recorded while killed is a discrepancy" do
    dir = start_audit_log!()
    start_widening_rig!(dir)

    assert {:ok, _} = KillControl.kill()

    # A per-signal decision that could never have been
    # taken while fenced — written straight to the
    # chain, inside the killed period.
    assert {:ok, sneak_seq} =
             Log.record_sync(:goldrush_origination_decision, %{
               mode: :shadow,
               scope: Origination.scope(),
               signal_id: "sneak",
               signal_version: "v1",
               rank: 1,
               score: 0.5,
               cost: 1,
               decision: :would_originate,
               reason: nil,
               ceiling: 10,
               committed_before: 0
             })

    assert {:ok, _} = KillControl.resume(@owner_token)

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :discrepancy
    assert %{run: _key, discrepancy: {:decision_while_killed, ^sneak_seq}} =
             Enum.find(report.discrepancies, fn d ->
               match?({:decision_while_killed, _}, d.discrepancy)
             end)

    # And it is not counted as reconciled spend.
    assert report.totals.organic.committed == 0
  end

  test "a killed record with no standing kill is a discrepancy" do
    start_audit_log!()

    # A run-level killed record with no widening_killed
    # anywhere on the chain: a kill that never stood.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_origination_decision, %{
               mode: :shadow,
               scope: Origination.scope(),
               decision: :killed,
               reason: :goldrush_killed,
               signals_suppressed: 3,
               ceiling: 10,
               committed_before: 0
             })

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :discrepancy

    assert Enum.any?(report.discrepancies, fn d ->
             match?({:killed_without_kill_record, _}, d.discrepancy)
           end)

    assert report.totals.organic.signals_suppressed == 0
  end

  # ---------------------------------------------------------------
  # Duplicate certification: two records, one story or a flag
  # ---------------------------------------------------------------

  test "conflicting duplicate certifications are flagged, never silently merged" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate([signal("d1", 0.9, 4)], context(10, %{batch_id: "dup-batch"}))

    cert = %{
      batch_id: "dup-batch",
      candidates: 1,
      ranked: 1,
      refused: 0,
      walk: "originated",
      verified: true
    }

    assert {:ok, _} = Log.record_sync(:goldrush_batch_certified, Map.put(cert, :committed, 4))
    assert {:ok, _} = Log.record_sync(:goldrush_batch_certified, Map.put(cert, :committed, 7))

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :discrepancy

    assert Enum.any?(report.discrepancies, fn d ->
             d.discrepancy == {:duplicate_certification, "dup-batch"}
           end)

    assert report.totals.organic.committed == 0
  end

  # ---------------------------------------------------------------
  # Killed periods: a scope resume does not close a kill(:all)
  # ---------------------------------------------------------------

  test "a scope resume does not close a period opened by kill(:all)" do
    start_audit_log!()
    scope = Origination.scope()

    assert {:ok, kill_all_seq} =
             Log.record_sync(:widening_killed, %{scope: :all, ledger: :persisted})

    assert {:ok, _scope_resume_seq} =
             Log.record_sync(:widening_resumed, %{scope: scope, ledger: :persisted})

    # Origination is still fenced by the standing
    # kill-all, so this killed record sits INSIDE the
    # period — it must not read as a kill with no
    # standing kill record.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_origination_decision, %{
               mode: :shadow,
               scope: scope,
               decision: :killed,
               reason: :goldrush_killed,
               signals_suppressed: 1,
               ceiling: 10,
               committed_before: 0
             })

    assert {:ok, resume_all_seq} =
             Log.record_sync(:widening_resumed, %{scope: :all, ledger: :persisted})

    report = Reconciliation.report(Log.entries_between())
    assert report.status == :reconciled
    assert [period] = report.killed_periods
    assert period.kill_seq == kill_all_seq
    assert period.resume_seq == resume_all_seq
    assert report.totals.organic.signals_suppressed == 1
  end

  # ---------------------------------------------------------------
  # The documented limit: a walk's LAST record (Opus round-1
  # defect 2 — the limit is named in the moduledoc and
  # asserted here so it can never widen silently)
  # ---------------------------------------------------------------

  test "documented limit: dropping an unbatched walk's last record reconciles over what remains" do
    start_audit_log!()

    assert {:ok, _} =
             Origination.originate(
               [signal("l1", 0.9, 4), signal("l2", 0.8, 3)],
               context(10)
             )

    entries = Log.entries_between()
    assert length(Enum.filter(entries, &(&1["type"] == "goldrush_origination_decision"))) == 2

    # The last record has no successor and this batch
    # has no certification: the walk arithmetic cannot
    # see the drop. Last-record integrity rests on the
    # chain's hash/checkpoint verification (run by
    # report_from_chain/1) and on certification where
    # it exists — as the moduledoc states. This test
    # pins that boundary: if the arithmetic ever
    # claims more, this test must be revisited, not
    # quietly updated.
    trimmed = Enum.drop(entries, -1)
    report = Reconciliation.report(trimmed)
    assert report.status == :reconciled
    assert report.totals.organic.committed == 4
  end

  # ---------------------------------------------------------------
  # report_from_chain: the audit-unavailable halt
  # ---------------------------------------------------------------

  test "report_from_chain refuses when no audit log is running" do
    assert Process.whereis(Log) == nil
    assert {:error, :audit_unavailable} = Reconciliation.report_from_chain()
  end
end
