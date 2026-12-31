defmodule Cybernetic.Goldrush.EraBoundaryTest do
  @moduledoc """
  The GoldRush ceiling era boundary (UNI-asy3,
  Decision 21, leg 2026-12-24): the boundary is
  derived from the standing caller's first creating
  cycle record and its reconstructed walk — never a
  hardcoded seq — and the fold falls back to the
  chain-wide figure, labelled, whenever the boundary
  is absent or ambiguous. Pure tests over synthetic
  decoded entries in the live chain's shape.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Goldrush.EraBoundary

  # ---------------------------------------------------------------
  # Synthetic chain builders (decoded-entry shape)
  # ---------------------------------------------------------------

  defp entry(seq, type, payload), do: %{"seq" => seq, "type" => type, "payload" => payload}

  # One audited creation: the decision record, then
  # the item record naming it.
  defp creation(decision_seq, batch_id, signal_id, cost, committed_before) do
    [
      entry(decision_seq, "goldrush_work_creation", %{
        "batch_id" => batch_id,
        "signal_id" => signal_id,
        "signal_version" => "v1",
        "decision" => "create_decided",
        "cost" => cost,
        "committed_before" => committed_before
      }),
      entry(decision_seq + 1, "goldrush_work_item", %{
        "batch_id" => batch_id,
        "item_id" => "goldrush-work:#{signal_id}@v1",
        "signal_id" => signal_id,
        "signal_version" => "v1",
        "cost" => cost,
        "decision_seq" => decision_seq
      })
    ]
  end

  # The exercise era, in the live chain's shape: five
  # hand-run items, costs 10+7+3+5+20 = 45, under
  # ca-exercise batch ids, no caller cycle anywhere.
  defp exercise_entries do
    [
      {101, "ca-exercise-a", "ex-1", 10, 0},
      {103, "ca-exercise-a", "ex-2", 7, 10},
      {105, "ca-exercise-a", "ex-3", 3, 17},
      {107, "ca-exercise-k2", "ex-4", 5, 20},
      {109, "ca-exercise-b", "ex-5", 20, 25}
    ]
    |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
      creation(seq, batch, id, cost, before)
    end)
  end

  # The first live walk, in the live chain's shape:
  # three items (2+1+1 = 4) under a certified batch,
  # committed_before chaining 45 → 49, closed by the
  # standing caller's cycle record.
  defp live_entries(cycle_overrides \\ %{}) do
    creations =
      [
        {201, "feed-x", "live-1", 2, 45},
        {203, "feed-x", "live-2", 1, 47},
        {205, "feed-x", "live-3", 1, 48}
      ]
      |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
        creation(seq, batch, id, cost, before)
      end)

    cycle_payload =
      Map.merge(
        %{
          "batch_id" => "feed-x",
          "outcome" => "walk_completed",
          "created" => 3,
          "failures" => 0,
          "spent_before" => 45,
          "committed" => 49
        },
        cycle_overrides
      )

    creations ++ [entry(207, "goldrush_caller_cycle", cycle_payload)]
  end

  defp full_chain(cycle_overrides \\ %{}),
    do: exercise_entries() ++ live_entries(cycle_overrides)

  # ---------------------------------------------------------------
  # Derivation
  # ---------------------------------------------------------------

  test "no caller cycle anywhere: the boundary is absent" do
    assert EraBoundary.derive([]) == :absent
    assert EraBoundary.derive(exercise_entries()) == :absent
  end

  test "a cycle record that created nothing is not an anchor" do
    entries =
      exercise_entries() ++
        [
          entry(201, "goldrush_caller_cycle", %{
            "batch_id" => "feed-x",
            "outcome" => "walk_completed",
            "created" => 0,
            "failures" => 0,
            "spent_before" => 45,
            "committed" => 45
          })
        ]

    assert EraBoundary.derive(entries) == :absent
  end

  test "the boundary derives from the anchor cycle's reconstructed walk" do
    assert {:ok, boundary} = EraBoundary.derive(full_chain())
    assert boundary.anchor_cycle_seq == 207
    assert boundary.batch_id == "feed-x"
    assert boundary.boundary_decision_seq == 201
    assert boundary.boundary_item_seq == 202
  end

  test "an anchor whose committed the walk does not reach is ambiguous" do
    assert {:ambiguous, %{reason: :anchor_walk_does_not_reach_committed}} =
             EraBoundary.derive(full_chain(%{"committed" => 50}))
  end

  test "a further decision continuing at the anchor's committed makes the walk non-unique" do
    # The walk reaches 48 after two decisions; the
    # chain then breaks (a decision based elsewhere),
    # and a later decision for the batch is based at
    # committed_before 48 — a second walk re-based at
    # the anchor's committed. Which decisions the
    # anchor's walk covers is not decidable.
    entries =
      exercise_entries() ++
        creation(201, "feed-x", "live-1", 2, 45) ++
        creation(203, "feed-x", "live-2", 1, 47) ++
        [
          entry(205, "goldrush_work_creation", %{
            "batch_id" => "feed-x",
            "signal_id" => "stray",
            "signal_version" => "v1",
            "decision" => "create_decided",
            "cost" => 1,
            "committed_before" => 999
          }),
          entry(207, "goldrush_work_creation", %{
            "batch_id" => "feed-x",
            "signal_id" => "live-3",
            "signal_version" => "v1",
            "decision" => "create_decided",
            "cost" => 1,
            "committed_before" => 48
          }),
          entry(209, "goldrush_caller_cycle", %{
            "batch_id" => "feed-x",
            "outcome" => "walk_completed",
            "created" => 2,
            "failures" => 0,
            "spent_before" => 45,
            "committed" => 48
          })
        ]

    assert {:ambiguous, %{reason: :anchor_walk_not_unique}} = EraBoundary.derive(entries)
  end

  test "an anchor whose spent_before the pre-era fold does not reproduce is ambiguous" do
    # The walk chains consistently from 44 — but the
    # items actually on the chain before the walk sum
    # to 45, so the anchor's claim about the pre-era
    # world is false and the boundary is unprovable.
    walk =
      [
        {201, "feed-x", "live-1", 2, 44},
        {203, "feed-x", "live-2", 1, 46},
        {205, "feed-x", "live-3", 1, 47}
      ]
      |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
        creation(seq, batch, id, cost, before)
      end)

    cycle =
      entry(207, "goldrush_caller_cycle", %{
        "batch_id" => "feed-x",
        "outcome" => "walk_completed",
        "created" => 3,
        "failures" => 0,
        "spent_before" => 44,
        "committed" => 48
      })

    assert {:ambiguous, %{reason: :pre_era_fold_mismatch, folded: 45, anchor_spent_before: 44}} =
             EraBoundary.derive(exercise_entries() ++ walk ++ [cycle])
  end

  test "an anchor whose walk decision has no item is ambiguous" do
    entries =
      exercise_entries() ++
        (live_entries()
         |> Enum.reject(&(&1["seq"] == 204)))

    assert {:ambiguous, %{reason: :anchor_walk_item_mismatch, decision_seq: 203}} =
             EraBoundary.derive(entries)
  end

  test "an anchor with no decisions for its batch is ambiguous" do
    entries =
      exercise_entries() ++
        [
          entry(207, "goldrush_caller_cycle", %{
            "batch_id" => "feed-x",
            "outcome" => "walk_completed",
            "created" => 3,
            "failures" => 0,
            "spent_before" => 45,
            "committed" => 49
          })
        ]

    assert {:ambiguous, %{reason: :anchor_walk_empty}} = EraBoundary.derive(entries)
  end

  test "a walk item whose cost differs from its decision is ambiguous" do
    entries =
      Enum.map(full_chain(), fn e ->
        if e["seq"] == 204, do: put_in(e, ["payload", "cost"], 5), else: e
      end)

    assert {:ambiguous, %{reason: :anchor_walk_item_mismatch, decision_seq: 203}} =
             EraBoundary.derive(entries)
  end

  test "walk items landing out of order are ambiguous" do
    walk =
      [
        entry(201, "goldrush_work_creation", %{
          "batch_id" => "feed-x",
          "signal_id" => "live-1",
          "signal_version" => "v1",
          "decision" => "create_decided",
          "cost" => 2,
          "committed_before" => 45
        }),
        entry(203, "goldrush_work_creation", %{
          "batch_id" => "feed-x",
          "signal_id" => "live-2",
          "signal_version" => "v1",
          "decision" => "create_decided",
          "cost" => 1,
          "committed_before" => 47
        }),
        entry(205, "goldrush_work_creation", %{
          "batch_id" => "feed-x",
          "signal_id" => "live-3",
          "signal_version" => "v1",
          "decision" => "create_decided",
          "cost" => 1,
          "committed_before" => 48
        }),
        # Items landed in reverse order: live-3's item
        # first, live-1's last.
        entry(202, "goldrush_work_item", %{
          "batch_id" => "feed-x",
          "item_id" => "goldrush-work:live-3@v1",
          "signal_id" => "live-3",
          "signal_version" => "v1",
          "cost" => 1,
          "decision_seq" => 205
        }),
        entry(204, "goldrush_work_item", %{
          "batch_id" => "feed-x",
          "item_id" => "goldrush-work:live-2@v1",
          "signal_id" => "live-2",
          "signal_version" => "v1",
          "cost" => 1,
          "decision_seq" => 203
        }),
        entry(206, "goldrush_work_item", %{
          "batch_id" => "feed-x",
          "item_id" => "goldrush-work:live-1@v1",
          "signal_id" => "live-1",
          "signal_version" => "v1",
          "cost" => 2,
          "decision_seq" => 201
        }),
        entry(207, "goldrush_caller_cycle", %{
          "batch_id" => "feed-x",
          "outcome" => "walk_completed",
          "created" => 3,
          "failures" => 0,
          "spent_before" => 45,
          "committed" => 49
        })
      ]

    assert {:ambiguous, %{reason: :anchor_walk_items_out_of_order}} =
             EraBoundary.derive(exercise_entries() ++ walk)
  end

  test "a malformed pre-era item makes the boundary ambiguous, not passable" do
    entries =
      Enum.map(full_chain(), fn e ->
        if e["seq"] == 102, do: put_in(e, ["payload", "cost"], "heavy"), else: e
      end)

    assert {:ambiguous, %{reason: :pre_era_item_malformed}} = EraBoundary.derive(entries)
  end

  test "caller activity before the anchor walk makes the boundary ambiguous" do
    # The cross-batch orphan (Opus HOLD basis 1): the
    # caller created an item in batch feed-b1, its
    # walk halted on an audit error (the cycle record
    # carries the error outcome and NO spent fields),
    # the orphaned batch was later re-walked (a clean
    # cycle record naming it), and only then did a
    # different batch's walk close with spent fields.
    # Anchoring on that later walk would count the
    # live feed-b1 item as exercise.
    orphan = creation(201, "feed-b1", "orphan-1", 2, 45)

    errored_cycle =
      entry(210, "goldrush_caller_cycle", %{
        "batch_id" => "feed-b1",
        "outcome" => "audit_unavailable"
      })

    rewalk_cycle =
      entry(212, "goldrush_caller_cycle", %{
        "batch_id" => "feed-b1",
        "outcome" => "walk_completed",
        "created" => 0,
        "failures" => 0,
        "spent_before" => 47,
        "committed" => 47
      })

    later_walk =
      creation(221, "feed-b2", "live-b2", 3, 47) ++
        [
          entry(223, "goldrush_caller_cycle", %{
            "batch_id" => "feed-b2",
            "outcome" => "walk_completed",
            "created" => 1,
            "failures" => 0,
            "spent_before" => 47,
            "committed" => 50
          })
        ]

    entries = exercise_entries() ++ orphan ++ [errored_cycle, rewalk_cycle] ++ later_walk

    assert {:ambiguous, %{reason: :caller_activity_before_anchor_walk}} =
             EraBoundary.derive(entries)

    split = EraBoundary.split(entries)
    assert {:ambiguous, _} = split.era
    assert split.live_spent == split.total_spent
  end

  test "shape (ii) alone: a pre-walk decision whose batch a later cycle record names is ambiguous" do
    # No cycle record stands before the anchor walk
    # for the orphan's batch; the ONLY evidence is a
    # cycle record for that batch landing after the
    # anchor. Shape (i) cannot fire (no pre-walk cycle
    # record with items); shape (ii) must.
    orphan = creation(201, "feed-b1", "orphan-1", 2, 45)

    walk =
      creation(211, "feed-b2", "live-b2", 3, 47) ++
        [
          entry(213, "goldrush_caller_cycle", %{
            "batch_id" => "feed-b2",
            "outcome" => "walk_completed",
            "created" => 1,
            "failures" => 0,
            "spent_before" => 47,
            "committed" => 50
          }),
          # The orphan batch's re-walk record lands
          # only now, after the anchor.
          entry(220, "goldrush_caller_cycle", %{
            "batch_id" => "feed-b1",
            "outcome" => "walk_completed",
            "created" => 0,
            "failures" => 0,
            "spent_before" => 50,
            "committed" => 50
          })
        ]

    assert {:ambiguous, %{reason: :caller_activity_before_anchor_walk}} =
             EraBoundary.derive(exercise_entries() ++ orphan ++ walk)
  end

  test "an orphan whose own re-walk creates cannot anchor: the walk cannot reconstruct" do
    # The orphan's decision is based at 45; the
    # re-walk's spent_before is 47 (the fold counted
    # the orphan), so no decision continues the chain
    # from 47 and the walk is empty — ambiguous via
    # step 1, before the step-3 guard is reached.
    orphan = creation(201, "feed-b1", "orphan-1", 2, 45)

    rewalk =
      creation(211, "feed-b1", "live-b1", 3, 47) ++
        [
          entry(213, "goldrush_caller_cycle", %{
            "batch_id" => "feed-b1",
            "outcome" => "walk_completed",
            "created" => 1,
            "failures" => 0,
            "spent_before" => 47,
            "committed" => 50
          })
        ]

    assert {:ambiguous, %{reason: :anchor_walk_empty}} =
             EraBoundary.derive(exercise_entries() ++ orphan ++ rewalk)
  end

  # ---------------------------------------------------------------
  # The split
  # ---------------------------------------------------------------

  test "split folds live, exercise, and total separately under an established boundary" do
    split = EraBoundary.split(full_chain())

    assert {:established, boundary} = split.era
    assert boundary.boundary_item_seq == 202
    assert split.live_spent == 4
    assert split.live_items == 3
    assert split.exercise_spent == 45
    assert split.exercise_items == 5
    assert split.total_spent == 49
    assert split.total_items == 8
    assert split.live_spent + split.exercise_spent == split.total_spent
    assert split.malformed_items == []
  end

  test "split falls back to the chain-wide figure, labelled, when the boundary is absent" do
    split = EraBoundary.split(exercise_entries())

    assert split.era == :fallback_chain_wide
    assert split.live_spent == 45
    assert split.exercise_spent == 0
    assert split.total_spent == 45
    assert split.live_items == 5
    assert split.exercise_items == 0
  end

  test "split falls back to the chain-wide figure, labelled, when the boundary is ambiguous" do
    split = EraBoundary.split(full_chain(%{"committed" => 48}))

    assert {:ambiguous, _detail} = split.era
    assert split.live_spent == 49
    assert split.exercise_spent == 0
    assert split.total_spent == 49
  end

  test "a malformed item is named and counted in no era" do
    entries =
      full_chain() ++
        [
          entry(301, "goldrush_work_item", %{
            "item_id" => "goldrush-work:bad@v1",
            "signal_id" => "bad",
            "signal_version" => "v1",
            "cost" => "four",
            "decision_seq" => 999
          })
        ]

    split = EraBoundary.split(entries)
    assert split.malformed_items == [301]
    assert split.total_spent == 49
    assert split.total_items == 8
  end

  test "items created after the anchor walk are live-era" do
    entries =
      full_chain() ++
        creation(401, "feed-y", "live-4", 6, 49) ++
        [
          entry(403, "goldrush_caller_cycle", %{
            "batch_id" => "feed-y",
            "outcome" => "walk_completed",
            "created" => 1,
            "failures" => 0,
            "spent_before" => 49,
            "committed" => 55
          })
        ]

    split = EraBoundary.split(entries)
    assert split.live_spent == 10
    assert split.exercise_spent == 45
    assert split.total_spent == 55
  end
end
