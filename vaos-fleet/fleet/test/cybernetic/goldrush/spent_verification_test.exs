defmodule Cybernetic.Goldrush.SpentVerificationTest do
  @moduledoc """
  The standing spent verification (UNI-asy3 term T2,
  wiring leg 2026-12-24): the creation account
  re-derived from the chain and checked against the
  `:goldrush_spend_reconciled` cross-check, with
  decision↔item linkage — a disagreement halts,
  never waves through.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Goldrush.SpentVerification

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "asy3-spent-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    {:ok, dir: dir}
  end

  # One audited creation, written directly: the
  # decision record, then the item record naming it.
  defp create_item!(signal_id, cost) do
    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        signal_id: signal_id,
        signal_version: "v1",
        decision: :create_decided,
        cost: cost,
        repo: "example-repo"
      })

    {:ok, item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        item_id: "goldrush-work:#{signal_id}@v1",
        signal_id: signal_id,
        signal_version: "v1",
        cost: cost,
        decision_seq: decision_seq
      })

    {decision_seq, item_seq}
  end

  defp record_reconciled! do
    # The writer is write-on-change over the walked
    # types' watermark: a chain with no walked entry
    # has nothing new to record. One origination
    # decision advances the watermark so the record
    # lands.
    {:ok, _seq} =
      Log.record_sync(:goldrush_origination_decision, %{
        signal_id: "watermark",
        decision: :would_originate
      })

    assert {:ok, :recorded, %{record: record}} = SpendReconciled.record_current()
    record
  end

  test "no reconciled record on the chain is a failed verification, not a pass" do
    create_item!("issue-1", 3)
    assert {:error, :no_reconciled_record} = SpentVerification.verify()
  end

  test "a clean account verifies: spent folded, items counted, cross-check reproduced" do
    create_item!("issue-1", 3)
    create_item!("issue-2", 4)
    record = record_reconciled!()

    assert {:ok, report} = SpentVerification.verify()
    assert report.spent == 7
    assert report.items == 2
    assert report.registry == :same
    assert report.reconciled_record_seq > 0
    assert report.checked_through_seq == record.checked_through_seq
  end

  test "an item whose decision record is not a create_decided fails linkage" do
    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        signal_id: "issue-1",
        signal_version: "v1",
        decision: :dedupe_skip,
        cost: 3,
        repo: "example-repo"
      })

    {:ok, _item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        item_id: "goldrush-work:issue-1@v1",
        signal_id: "issue-1",
        signal_version: "v1",
        cost: 3,
        decision_seq: decision_seq
      })

    record_reconciled!()

    assert {:error, {:linkage, [problem]}} = SpentVerification.verify()
    assert problem.problem == :decision_not_create_decided
    assert problem.decision_seq == decision_seq
  end

  test "an item naming a decision seq that does not exist fails linkage" do
    {:ok, _item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        item_id: "goldrush-work:issue-ghost@v1",
        signal_id: "issue-ghost",
        signal_version: "v1",
        cost: 3,
        decision_seq: 999_999
      })

    record_reconciled!()

    assert {:error, {:linkage, [problem]}} = SpentVerification.verify()
    assert problem.problem == :decision_record_missing
  end

  test "an item with a malformed cost fails the fold rather than being skipped" do
    create_item!("issue-1", 3)

    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        signal_id: "issue-2",
        signal_version: "v1",
        decision: :create_decided,
        cost: 4,
        repo: "example-repo"
      })

    {:ok, _item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        item_id: "goldrush-work:issue-2@v1",
        signal_id: "issue-2",
        signal_version: "v1",
        cost: "four",
        decision_seq: decision_seq
      })

    record_reconciled!()

    assert {:error, {:malformed_item, %{cost: "four"}}} = SpentVerification.verify()
  end

  test "a reconciled record whose claims do not reproduce fails as diverged" do
    create_item!("issue-1", 3)
    record = record_reconciled!()

    tampered = Map.put(record, :entry_count, record.entry_count + 99)
    {:ok, _seq} = Log.record_sync(:goldrush_spend_reconciled, tampered)

    assert {:error, {:diverged, %{diffs: diffs}}} = SpentVerification.verify()
    assert Enum.any?(diffs, &(&1.field == :entry_count))
  end

  # ---------------------------------------------------------------
  # Decision 21: the era split
  # ---------------------------------------------------------------

  # One audited creation in the caller's recorded
  # shape: batch id and committed_before carried, as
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

    {:ok, item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        batch_id: batch_id,
        item_id: "goldrush-work:#{signal_id}@v1",
        signal_id: signal_id,
        signal_version: "v1",
        cost: cost,
        decision_seq: decision_seq
      })

    {decision_seq, item_seq}
  end

  # The live chain's era shape: five exercise items
  # (45), the first live walk (4) under a certified
  # batch, and the caller cycle record closing it.
  # Returns the anchor cycle's seq.
  defp seed_eras!(cycle_overrides \\ %{}) do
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

    cycle =
      Map.merge(
        %{
          outbox_id: "goldrush-outbox-test",
          batch_id: "feed-test-1",
          outcome: "walk_completed",
          created: 3,
          failures: 0,
          spent_before: 45,
          committed: 49
        },
        cycle_overrides
      )

    {:ok, anchor_seq} = Log.record_sync(:goldrush_caller_cycle, cycle)
    anchor_seq
  end

  test "era split: the report carries live, exercise, and total figures" do
    anchor_seq = seed_eras!()
    record_reconciled!()

    assert {:ok, report} = SpentVerification.verify()
    assert report.spent == 4
    assert report.exercise_spent == 45
    assert report.total_spent == 49
    assert report.items == 8
    assert report.live_items == 3
    assert report.exercise_items == 5
    assert report.era_boundary.status == :established
    assert report.era_boundary.anchor_cycle_seq == anchor_seq
    assert report.era_boundary.batch_id == "feed-test-1"
    assert report.era_boundary.boundary_item_seq > 0
  end

  test "era split: no anchor falls back to the chain-wide figure, labelled" do
    create_item!("issue-1", 3)
    create_item!("issue-2", 4)
    record_reconciled!()

    assert {:ok, report} = SpentVerification.verify()
    assert report.spent == 7
    assert report.total_spent == 7
    assert report.exercise_spent == 0
    assert report.era_boundary == %{status: :fallback_chain_wide}
  end

  test "era split: an anchor whose walk does not reconstruct fails the verification" do
    seed_eras!(%{committed: 50})
    record_reconciled!()

    assert {:error, {:era_boundary_ambiguous, %{reason: reason}}} =
             SpentVerification.verify()

    assert reason == :anchor_walk_does_not_reach_committed
  end
end
