defmodule Cybernetic.Goldrush.SpendReconciledTest do
  @moduledoc """
  UNI-j0h2 follow-on (Leg BX, 2026-12-21): the
  `:goldrush_spend_reconciled` on-chain record, built
  under the UNI-j0h2 closure seats' ADOPT-DESIGN
  conditions (Leg BW) — checkpoint-verified write
  condition (discrepant reports record too),
  write-on-change cadence with the unchanged-range
  guard, per-walk committed values plus the
  checked-range entry-hash digest, the
  registry-invariant / registry-sensitive partition
  with the registry fingerprint, the walked-type
  exclusion pin (a chain carrying the record yields
  an identical report), and the reader cross-check
  as the acceptance term (matching record passes;
  tampered or stale record flagged; an extended
  registry reads as :changed, never diverged).
  Round-2 additions (Opus HOLD bases B1/B2): the
  relevance watermark is a checked claim on both
  sides (reader diffs it; the writer refuses a
  stored watermark beyond the verified head), the
  last-record limit is proven on its target case
  (an uncertified unbatched walk, dropped and
  rewritten), and the discrepant record round-trips
  through the cross-check.
  Leg CB additions (GLM split-review HOLD bases
  G1/G2/G3): the reader is pinned in its deployed
  shape — the latest of several accumulated records
  is the one checked (and only it), the sensitive
  partition is compared under an equal registry,
  and the reader certifies a record the chain has
  grown past, over the record's own range.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.KillControl
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Reconciliation
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill
  @owner_token "test-owner-token-not-a-real-secret"

  # ---------------------------------------------------------------
  # Helpers (the Leg BU rig, mirrored)
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bx-reconciled-audit-#{System.unique_integer([:positive])}"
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

  defp safe_stop(nil), do: :ok

  defp safe_stop(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    :ok
  catch
    :exit, _ -> :ok
  end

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

  # Batch A (organic, scored-batch shape): ceiling 10.
  # a1 cost 4 originates (4), a2 cost 5 originates (9),
  # a3 cost 2 defers (9 + 2 > 10). Committed 9, with
  # its certification record in the feed's shape.
  defp seed_batch_a! do
    assert {:ok, summary} =
             Origination.originate(
               [signal("a1", 0.9, 4), signal("a2", 0.8, 5), signal("a3", 0.7, 2)],
               context(10, %{batch_id: "op-a"})
             )

    assert summary.committed == 9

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

    :ok
  end

  defp reconciled_records(entries \\ nil) do
    (entries || Log.entries_between())
    |> Enum.filter(&(&1["type"] == "goldrush_spend_reconciled"))
  end

  # ---------------------------------------------------------------
  # (a) The writer: a reconciled report records, in the
  # adopted shape
  # ---------------------------------------------------------------

  test "record_current appends the record, carrying the adopted shape" do
    start_audit_log!()
    seed_batch_a!()

    entries_before = Log.entries_between()
    head_before = entries_before |> Enum.map(& &1["seq"]) |> Enum.max()

    assert {:ok, :recorded, %{seq: record_seq, report: report}} =
             SpendReconciled.record_current()

    assert report.status == :reconciled
    assert record_seq == head_before + 1

    assert [record_entry] = reconciled_records()
    assert record_entry["seq"] == record_seq

    payload = record_entry["payload"]
    assert payload["scope"] == "goldrush:origination"
    assert payload["status"] == "reconciled"

    # The record carries the checkpoint seq it
    # verified against; on this quiet chain the
    # checkpoint is current at the pre-record head.
    assert payload["checkpoint_seq"] == head_before
    assert payload["checkpoint_state"] == "current"
    assert payload["checked_from_seq"] == 1
    assert payload["checked_through_seq"] == head_before
    assert payload["entry_count"] == length(entries_before)

    # The relevance watermark is the last walked
    # record (the batch certification).
    assert payload["relevant_through_seq"] == head_before

    # The digest pins exactly the pre-record prefix.
    assert payload["entry_hash_digest"] ==
             SpendReconciled.entry_hash_digest(entries_before)

    assert payload["registry_fingerprint"] == Reconciliation.registry_fingerprint()

    # Per-walk final committed values ride in the
    # invariant partition; batch A committed 9.
    assert [walk] = payload["invariant"]["walks"]
    assert walk["key"] == "batch:op-a"
    assert walk["committed"] == 9
    assert walk["originated"] == 2
    assert walk["deferred"] == 1
    assert payload["invariant"]["status"] == "reconciled"
    assert payload["invariant"]["discrepancies"] == []
    assert payload["invariant"]["decision_count"] == 3
    assert payload["invariant"]["batch_count"] == 1

    # The registry-sensitive partition: everything
    # organic here, nothing exercise.
    assert payload["sensitive"]["totals"]["organic"]["committed"] == 9
    assert payload["sensitive"]["totals"]["exercise"]["committed"] == 0
    assert payload["sensitive"]["mismatch_signals"] == %{"organic" => 0, "exercise" => 0}
  end

  # ---------------------------------------------------------------
  # (c) Cadence: write on change only
  # ---------------------------------------------------------------

  test "an unchanged relevance range appends nothing; new walked records record again" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    assert {:ok, :unchanged, %{last_record_seq: first_seq}} = SpendReconciled.record_current()
    assert length(reconciled_records()) == 1

    # A non-walked record landing does not advance
    # the watermark and does not trigger a write.
    assert {:ok, _} = Log.record_sync(:some_unrelated_type, %{note: "not walked"})
    assert {:ok, :unchanged, _} = SpendReconciled.record_current()
    assert length(reconciled_records()) == 1

    # A new walked batch lands: the next call records.
    assert {:ok, _} =
             Origination.originate(
               [signal("b1", 0.9, 1)],
               context(10, %{batch_id: "op-b"})
             )

    assert {:ok, :recorded, %{seq: second_seq}} = SpendReconciled.record_current()
    assert second_seq > first_seq
    assert length(reconciled_records()) == 2

    assert {:ok, :unchanged, _} = SpendReconciled.record_current()
    assert length(reconciled_records()) == 2
  end

  # ---------------------------------------------------------------
  # (a) The write condition is "checkpoint-verified",
  # never "clean status": a discrepant report records
  # ---------------------------------------------------------------

  test "a discrepant report records too, with its discrepancies named" do
    start_audit_log!()
    scope = Origination.scope()

    # Two hand-written decision records whose
    # committed chain does not continue (0 + 3 != 99):
    # the walk arithmetic must flag, not reconcile.
    assert {:ok, _} =
             Log.record_sync(:goldrush_origination_decision, %{
               mode: :shadow,
               scope: scope,
               signal_id: "x1",
               signal_version: "v1",
               rank: 1,
               score: 0.9,
               cost: 3,
               decision: :would_originate,
               reason: nil,
               ceiling: 10,
               committed_before: 0
             })

    assert {:ok, _} =
             Log.record_sync(:goldrush_origination_decision, %{
               mode: :shadow,
               scope: scope,
               signal_id: "x2",
               signal_version: "v1",
               rank: 2,
               score: 0.8,
               cost: 1,
               decision: :would_originate,
               reason: nil,
               ceiling: 10,
               committed_before: 99
             })

    assert {:ok, :recorded, %{report: report}} = SpendReconciled.record_current()
    assert report.status == :discrepancy

    assert [record_entry] = reconciled_records()
    payload = record_entry["payload"]
    assert payload["status"] == "discrepancy"
    assert payload["invariant"]["status"] == "discrepancy"
    assert payload["invariant"]["discrepancies"] != []

    # The two records form two runs (the second does
    # not continue the first's committed chain): the
    # first run reconciles and its committed 3 IS in
    # the totals; the discrepant second run's spend
    # is excluded — in the record as on the report.
    assert payload["sensitive"]["totals"]["organic"]["committed"] == 3
    assert payload["sensitive"]["totals"]["organic"]["decisions"] == 1

    # The discrepant record round-trips: the encoded
    # discrepancy terms read back and recompute to
    # the same encoding, so the reader certifies the
    # record instead of false-flagging it.
    assert {:ok, %{registry: :same}} = SpendReconciled.cross_check()
  end

  # ---------------------------------------------------------------
  # (b) Exclusion: the record type is invisible to the
  # report — identical report, anywhere on the chain
  # ---------------------------------------------------------------

  test "a chain carrying the record anywhere yields an identical report" do
    start_audit_log!()
    seed_batch_a!()

    entries = Log.entries_between()
    report = Reconciliation.report(entries)

    fake_record = %{
      "seq" => 10_000,
      "ts" => "2026-12-21T00:00:00Z",
      "type" => "goldrush_spend_reconciled",
      "payload" => %{"status" => "reconciled", "checked_through_seq" => 4},
      "hash" => "fakehash",
      "prev_hash" => "fakeprev"
    }

    assert Reconciliation.report(entries ++ [fake_record]) == report
    assert Reconciliation.report([fake_record] ++ entries) == report

    interleaved =
      entries
      |> Enum.take(2)
      |> Kernel.++([fake_record])
      |> Kernel.++(Enum.drop(entries, 2))

    assert Reconciliation.report(interleaved) == report

    # The allowlist itself: exactly the five walked
    # types, and the record type is not among them.
    assert Enum.sort(Reconciliation.walked_types()) ==
             Enum.sort([
               "goldrush_origination_decision",
               "goldrush_batch_certified",
               "widening_killed",
               "widening_resumed",
               "algedonic_signal"
             ])

    refute "goldrush_spend_reconciled" in Reconciliation.walked_types()
  end

  test "the report over the live chain is unchanged by the record landing on it" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, %{report: written_from}} = SpendReconciled.record_current()

    # The chain now carries the record; the report
    # recomputed over it is the report it was written
    # from, byte for byte.
    assert Reconciliation.report(Log.entries_between()) == written_from
  end

  # ---------------------------------------------------------------
  # The reader cross-check: the acceptance term
  # ---------------------------------------------------------------

  test "cross_check passes on the recorded chain, registry :same" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, %{seq: record_seq}} = SpendReconciled.record_current()

    assert {:ok, %{record_seq: ^record_seq, registry: :same}} =
             SpendReconciled.cross_check()

    assert {:ok, %{record_seq: ^record_seq, registry: :same}} =
             SpendReconciled.cross_check_entries(Log.entries_between())
  end

  test "cross_check flags a tampered record payload" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()

    # Rewrite the recorded walk's committed value in
    # the read: 9 -> 10. The recomputation over the
    # checked range still says 9.
    tampered =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" do
          update_in(entry, ["payload", "invariant", "walks"], fn walks ->
            Enum.map(walks, fn walk -> %{walk | "committed" => walk["committed"] + 1} end)
          end)
        else
          entry
        end
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(tampered)
    assert Enum.any?(diffs, fn diff -> diff.field == :walks end)
  end

  test "cross_check flags a record whose pinned digest no longer matches its range" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()

    tampered =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" do
          put_in(entry, ["payload", "entry_hash_digest"], String.duplicate("0", 64))
        else
          entry
        end
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(tampered)
    assert Enum.any?(diffs, fn diff -> diff.field == :entry_hash_digest end)
  end

  test "cross_check flags a stale record when its checked range no longer exists" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()
    [record_entry] = reconciled_records(entries)
    through = record_entry["payload"]["checked_through_seq"]

    # The record survives, but the chain it checked
    # is truncated below its range: the reader must
    # not certify a range it cannot recompute.
    truncated =
      Enum.filter(entries, fn entry ->
        entry["type"] == "goldrush_spend_reconciled" or entry["seq"] < through
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(truncated)

    assert Enum.any?(diffs, fn diff ->
             diff.field in [:checked_through_seq, :entry_count, :entry_hash_digest]
           end)
  end

  test "cross_check under an extended registry reads :changed, never diverged" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()

    # Reclassifying batch A as exercise moves the
    # registry-sensitive totals — legitimately. The
    # invariant claims still reproduce exactly.
    assert {:ok, %{registry: :changed}} =
             SpendReconciled.cross_check_entries(entries, exercise_batches: ["op-a"])

    # And under the writer's registry it is :same.
    assert {:ok, %{registry: :same}} = SpendReconciled.cross_check_entries(entries)
  end

  # ---------------------------------------------------------------
  # The last-record limit, on its target case (Opus
  # round-1 B2): an unbatched, uncertified walk
  # ---------------------------------------------------------------

  test "a dropped or rewritten last record of an uncertified walk diverges" do
    start_audit_log!()

    # Unbatched, uncertified: l1 cost 4, l2 cost 3,
    # ceiling 10, committed 7. The walk arithmetic
    # alone cannot see its last record tampered —
    # the record's digest + per-walk committed
    # values are the halves that can.
    assert {:ok, summary} =
             Origination.originate(
               [signal("l1", 0.9, 4), signal("l2", 0.8, 3)],
               context(10)
             )

    assert summary.committed == 7

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()
    assert {:ok, %{registry: :same}} = SpendReconciled.cross_check_entries(entries)

    # (1) Drop the walk's last decision record from
    # the read (the record itself stays): the
    # checked range no longer recomputes.
    dropped =
      Enum.reject(entries, fn entry ->
        entry["type"] == "goldrush_origination_decision" and
          entry["payload"]["signal_id"] == "l2"
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(dropped)

    assert Enum.any?(diffs, fn diff ->
             diff.field in [:entry_hash_digest, :entry_count, :walks]
           end)

    # (2) Rewrite the last record's cost within the
    # ceiling (3 -> 2) in the read: no discrepancy
    # arises in the re-walk, but the recorded
    # per-walk committed value (7) no longer matches
    # the recomputed one (6).
    rewritten =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_origination_decision" and
             entry["payload"]["signal_id"] == "l2" do
          put_in(entry, ["payload", "cost"], 2)
        else
          entry
        end
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(rewritten)
    assert Enum.any?(diffs, fn diff -> diff.field == :walks end)
  end

  # ---------------------------------------------------------------
  # The watermark is a checked claim (Opus round-1 B1)
  # ---------------------------------------------------------------

  test "a tampered relevance watermark is flagged by the reader" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()

    tampered =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" do
          put_in(entry, ["payload", "relevant_through_seq"], 999_999)
        else
          entry
        end
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(tampered)
    assert Enum.any?(diffs, fn diff -> diff.field == :relevant_through_seq end)
  end

  test "the writer refuses a stored watermark beyond the verified head" do
    start_audit_log!()
    seed_batch_a!()

    # A record some other (defective) writer left,
    # claiming walked records far beyond the head:
    # the cadence guard must not gate on it — an
    # error, never a silent :unchanged that would
    # end "write on change" without a sound.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_spend_reconciled, %{
               scope: "goldrush:origination",
               status: :reconciled,
               relevant_through_seq: 999_999
             })

    assert {:error, {:invalid_prior_record, detail}, _report} =
             SpendReconciled.record_current()

    assert detail.relevant_through_seq == 999_999
    assert detail.checked_through_seq < 999_999
  end

  test "cross_check with no record on the chain is :no_record" do
    start_audit_log!()
    seed_batch_a!()

    assert {:error, :no_record} = SpendReconciled.cross_check()
    assert {:error, :no_record} = SpendReconciled.cross_check_entries(Log.entries_between())
  end

  # ---------------------------------------------------------------
  # Killed periods ride in the invariant partition
  # ---------------------------------------------------------------

  test "a killed period is recorded in the invariant claims" do
    dir = start_audit_log!()
    start_widening_rig!(dir)

    assert {:ok, _} = KillControl.kill()

    assert {:error, :goldrush_killed} =
             Origination.originate(
               [signal("x1", 0.9, 1), signal("x2", 0.8, 1)],
               context(10)
             )

    assert {:ok, _} = KillControl.resume(@owner_token)

    assert {:ok, :recorded, _} = SpendReconciled.record_current()

    assert [record_entry] = reconciled_records()
    payload = record_entry["payload"]

    assert [period] = payload["invariant"]["killed_periods"]
    assert is_integer(period["kill_seq"])
    assert is_integer(period["resume_seq"])
    assert period["source"] == "scope"

    # The killed walk is an invariant walk too, with
    # its suppressed count; nothing originated.
    assert [walk] = payload["invariant"]["walks"]
    assert walk["kind"] == "killed"
    assert walk["signals_suppressed"] == 2
    assert walk["committed"] == 0

    assert {:ok, %{registry: :same}} = SpendReconciled.cross_check()
  end

  # ---------------------------------------------------------------
  # (a) Failure surfaces: record failure and unverified
  # chains record nothing
  # ---------------------------------------------------------------

  test "a record_sync failure returns the report without the record, never retried" do
    start_audit_log!()
    seed_batch_a!()

    # Latch the runtime-corruption state: appends are
    # refused ({:error, :audit_corrupt}) while the
    # chain on disk still verifies.
    assert {:ok, _incident} = Log.mark_corrupt(%{reason: :leg_bx_test})

    assert {:error, {:record_failed, :audit_corrupt}, report} =
             SpendReconciled.record_current()

    assert report.status == :reconciled
    assert reconciled_records() == []
  end

  test "an unverified chain records nothing" do
    dir = start_audit_log!()
    seed_batch_a!()

    # Corrupt the stored chain under the running log:
    # checkpoint verification must refuse, and the
    # writer must not record over it.
    [audit_file] = Path.wildcard(Path.join(dir, "audit-*.jsonl"))
    File.write!(audit_file, "this is not a chain line\n", [:append])

    assert {:error, {:chain_invalid, _detail}} = SpendReconciled.record_current()
    assert reconciled_records() == []
  end

  # ---------------------------------------------------------------
  # Registry fingerprint: deterministic, registry-bound
  # ---------------------------------------------------------------

  test "the registry fingerprint is deterministic and moves with the registry" do
    fingerprint = Reconciliation.registry_fingerprint()
    assert fingerprint == Reconciliation.registry_fingerprint()
    assert fingerprint == Reconciliation.registry_fingerprint([])
    assert fingerprint != Reconciliation.registry_fingerprint(exercise_batches: ["op-a"])
    assert fingerprint != Reconciliation.registry_fingerprint(exercise_seqs: [999_999])
    assert String.length(fingerprint) == 64
  end

  # ---------------------------------------------------------------
  # Audit unavailable
  # ---------------------------------------------------------------

  test "writer and reader refuse when no audit log is running" do
    assert Process.whereis(Log) == nil
    assert {:error, :audit_unavailable} = SpendReconciled.record_current()
    assert {:error, :audit_unavailable} = SpendReconciled.cross_check()
  end

  # ---------------------------------------------------------------
  # The reader in its deployed shape (GLM split-review
  # HOLD bases G1/G2/G3, Leg CB): accumulated records,
  # the sensitive partition compared, a chain that has
  # grown past the record
  # ---------------------------------------------------------------

  test "cross_check checks the latest of several records, and only it (G1)" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, %{seq: first_seq}} = SpendReconciled.record_current()

    # A second walked batch lands; the cadence flow
    # writes a second record. Records accumulate —
    # the digest reads the latest, never the first.
    assert {:ok, _} =
             Origination.originate(
               [signal("b1", 0.9, 1)],
               context(10, %{batch_id: "op-b"})
             )

    assert {:ok, :recorded, %{seq: second_seq}} = SpendReconciled.record_current()
    assert second_seq > first_seq
    assert length(reconciled_records()) == 2

    entries = Log.entries_between()

    assert {:ok, %{record_seq: ^second_seq, registry: :same}} =
             SpendReconciled.cross_check_entries(entries)

    # Tamper only the SECOND record's payload: the
    # reader flags it — it is the record being read.
    tampered_second =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" and entry["seq"] == second_seq do
          update_in(entry, ["payload", "invariant", "walks"], fn walks ->
            Enum.map(walks, fn walk -> %{walk | "committed" => walk["committed"] + 1} end)
          end)
        else
          entry
        end
      end)

    assert {:diverged, %{record_seq: ^second_seq}} =
             SpendReconciled.cross_check_entries(tampered_second)

    # Tamper only the FIRST record's payload: the
    # reader never selects it, so the latest still
    # certifies — an older record's claims are
    # pinned only indirectly (the moduledoc's
    # stated limit), not re-derived.
    tampered_first =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" and entry["seq"] == first_seq do
          put_in(entry, ["payload", "entry_hash_digest"], String.duplicate("0", 64))
        else
          entry
        end
      end)

    assert {:ok, %{record_seq: ^second_seq, registry: :same}} =
             SpendReconciled.cross_check_entries(tampered_first)
  end

  test "cross_check compares the sensitive partition under an equal registry (G2)" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    entries = Log.entries_between()

    # Rewrite a registry-sensitive claim in the
    # read — the organic committed total, 9 -> 10 —
    # under the writer's own (default) registry. The
    # fingerprint matches, so the sensitive claims
    # ARE compared, and the divergence is flagged:
    # the :changed skip under an extended registry
    # (pinned above) is not a never-compare.
    tampered =
      Enum.map(entries, fn entry ->
        if entry["type"] == "goldrush_spend_reconciled" do
          put_in(entry, ["payload", "sensitive", "totals", "organic", "committed"], 10)
        else
          entry
        end
      end)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check_entries(tampered)
    assert Enum.any?(diffs, fn diff -> diff.field == :totals end)
  end

  test "cross_check certifies a record the chain has grown past, over its own range (G3)" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, %{seq: record_seq}} = SpendReconciled.record_current()

    # The chain grows past the record: a new walked
    # batch lands AFTER the record was written, and
    # no new record is written. A reader recomputing
    # over the whole chain instead of the record's
    # self-scoped range would false-diverge here.
    assert {:ok, _} =
             Origination.originate(
               [signal("b1", 0.9, 1)],
               context(10, %{batch_id: "op-b"})
             )

    assert length(reconciled_records()) == 1

    assert {:ok, %{record_seq: ^record_seq, registry: :same}} =
             SpendReconciled.cross_check()

    assert {:ok, %{record_seq: ^record_seq, registry: :same}} =
             SpendReconciled.cross_check_entries(Log.entries_between())
  end

  # ---------------------------------------------------------------
  # Decision 21: the era section and its watermark
  # ---------------------------------------------------------------

  # One audited creation in the caller's recorded
  # shape (batch id + committed_before), as
  # WorkCreation writes them.
  defp create_walk_item!(batch_id, signal_id, cost, committed_before) do
    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        batch_id: batch_id,
        signal_id: signal_id,
        signal_version: "v1",
        decision: :create_decided,
        cost: cost,
        committed_before: committed_before,
        repo: "example-repo"
      })

    {:ok, _item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        batch_id: batch_id,
        item_id: "goldrush-work:#{signal_id}@v1",
        signal_id: signal_id,
        signal_version: "v1",
        cost: cost,
        decision_seq: decision_seq
      })

    :ok
  end

  # The live chain's era shape: five exercise items
  # (45), the first live walk (4), its closing cycle.
  defp seed_eras! do
    for {id, cost, before} <- [
          {"ex-1", 10, 0},
          {"ex-2", 7, 10},
          {"ex-3", 3, 17},
          {"ex-4", 5, 20},
          {"ex-5", 20, 25}
        ] do
      create_walk_item!("ca-exercise-test", id, cost, before)
    end

    for {id, cost, before} <- [{"live-1", 2, 45}, {"live-2", 1, 47}, {"live-3", 1, 48}] do
      create_walk_item!("feed-test-1", id, cost, before)
    end

    {:ok, _seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        outbox_id: "goldrush-outbox-test",
        batch_id: "feed-test-1",
        outcome: "walk_completed",
        created: 3,
        failures: 0,
        spent_before: 45,
        committed: 49
      })

    :ok
  end

  test "the record carries the era section, and the cross-check reproduces it" do
    start_audit_log!()
    seed_batch_a!()
    seed_eras!()

    assert {:ok, :recorded, %{seq: record_seq, record: record}} =
             SpendReconciled.record_current()

    section = record.creation_spend
    assert section["boundary_status"] == "established"
    assert section["live_spent"] == 4
    assert section["exercise_spent"] == 45
    assert section["total_spent"] == 49
    assert section["live_items"] == 3
    assert section["exercise_items"] == 5
    assert section["boundary_batch_id"] == "feed-test-1"
    assert record.creation_relevant_through_seq > 0

    assert {:ok, %{record_seq: ^record_seq, registry: :same}} =
             SpendReconciled.cross_check()
  end

  test "a creation landing alone advances the cadence: write-on-change covers the era inputs" do
    start_audit_log!()
    seed_batch_a!()

    assert {:ok, :recorded, %{seq: first_seq}} = SpendReconciled.record_current()
    assert {:ok, :unchanged, %{last_record_seq: ^first_seq}} = SpendReconciled.record_current()

    # No walked-type record lands — only a creation.
    # The walked watermark stands still, the creation
    # watermark advances, and the writer records.
    create_walk_item!("feed-test-9", "live-9", 2, 0)

    assert {:ok, :recorded, %{seq: second_seq}} = SpendReconciled.record_current()
    assert second_seq > first_seq
    assert {:ok, :unchanged, %{last_record_seq: ^second_seq}} = SpendReconciled.record_current()

    assert {:ok, %{record_seq: ^second_seq, registry: :same}} =
             SpendReconciled.cross_check()
  end

  test "a pre-era record (no era section) cross-checks without flagging the absent section" do
    start_audit_log!()
    seed_batch_a!()
    seed_eras!()

    assert {:ok, :recorded, %{record: record}} = SpendReconciled.record_current()

    pre_era =
      record
      |> Map.delete(:creation_spend)
      |> Map.delete(:creation_relevant_through_seq)

    {:ok, pre_era_seq} = Log.record_sync(:goldrush_spend_reconciled, pre_era)

    assert {:ok, %{record_seq: ^pre_era_seq, registry: :same}} =
             SpendReconciled.cross_check()
  end

  test "a tampered era section is flagged as divergence" do
    start_audit_log!()
    seed_batch_a!()
    seed_eras!()

    assert {:ok, :recorded, %{record: record}} = SpendReconciled.record_current()

    tampered =
      Map.update!(record, :creation_spend, fn section ->
        Map.put(section, "live_spent", 0)
      end)

    {:ok, _seq} = Log.record_sync(:goldrush_spend_reconciled, tampered)

    assert {:diverged, %{diffs: diffs}} = SpendReconciled.cross_check()
    assert Enum.any?(diffs, fn diff -> diff.field == :creation_spend end)
  end

  test "a lone creating caller cycle landing advances the cadence" do
    start_audit_log!()
    seed_batch_a!()

    # The first live walk's decisions and items land
    # WITHOUT the cycle record that closes the walk.
    for {id, cost, before} <- [{"live-1", 2, 0}, {"live-2", 1, 2}, {"live-3", 1, 3}] do
      create_walk_item!("feed-test-1", id, cost, before)
    end

    assert {:ok, :recorded, %{seq: first_seq, record: first}} =
             SpendReconciled.record_current()

    assert first.creation_spend["boundary_status"] == "fallback_chain_wide"
    assert {:ok, :unchanged, %{last_record_seq: ^first_seq}} = SpendReconciled.record_current()

    # Only the cycle record lands. The era section can
    # flip only because the anchor arrived, so the
    # cadence must move on the cycle type alone.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_caller_cycle, %{
               outbox_id: "goldrush-outbox-test",
               batch_id: "feed-test-1",
               outcome: "walk_completed",
               created: 3,
               failures: 0,
               spent_before: 0,
               committed: 4
             })

    assert {:ok, :recorded, %{seq: second_seq, record: second}} =
             SpendReconciled.record_current()

    assert second_seq > first_seq
    assert second.creation_spend["boundary_status"] == "established"
    assert second.creation_spend["live_spent"] == 4

    assert {:ok, %{record_seq: ^second_seq, registry: :same}} =
             SpendReconciled.cross_check()
  end

  test "the writer refuses a stored creation watermark beyond the verified head" do
    start_audit_log!()
    seed_batch_a!()

    # The creation-watermark half of the cadence
    # guard (the walked half is pinned above): a
    # stored record claiming creation inputs beyond
    # the head is an error, never a silent :unchanged.
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_spend_reconciled, %{
               scope: "goldrush:origination",
               status: :reconciled,
               relevant_through_seq: 0,
               creation_relevant_through_seq: 999_999
             })

    assert {:error, {:invalid_prior_record, detail}, _report} =
             SpendReconciled.record_current()

    assert detail.creation_relevant_through_seq == 999_999
    assert detail.checked_through_seq < 999_999
  end
end
