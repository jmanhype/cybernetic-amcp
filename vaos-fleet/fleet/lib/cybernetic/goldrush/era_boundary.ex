defmodule Cybernetic.Goldrush.EraBoundary do
  @moduledoc """
  The GoldRush ceiling era boundary (UNI-asy3,
  Decision 21, Jay's ruling 2026-12-24): the live
  ceiling of 50 cost units binds LIVE-ERA spend only,
  counted from the asy3 enablement forward; the
  Decision 17 exercise-era spend stays on the chain
  as labelled proof history and does not count
  against it. This module derives the boundary from
  chain evidence and folds work-item spend by era.
  It writes nothing.

  ## Where the boundary comes from

  Enablement itself is an env change and wrote no
  chain record (the enablement boot's continuity was
  exact, zero records). The chain evidence of the
  enablement is the standing caller's own account of
  its first creation walk: `CreationCaller` is the
  ONLY writer of `:goldrush_caller_cycle` records —
  the exercise era was hand-run through
  `WorkCreation` and wrote none — and a cycle record
  that closes a creating walk carries the walk's
  `spent_before` and `committed`. The boundary is
  derived from the EARLIEST such record (the anchor
  cycle), never from a configured or hardcoded seq:

  1. The anchor's walk is reconstructed: the batch's
     `create_decided` records before the anchor, in
     seq order, must form an unbroken
     `committed_before` chain starting exactly at
     the anchor's `spent_before` and ending exactly
     at its `committed`, with no further decision
     for the batch continuing the chain; every walk
     decision must have exactly one work item naming
     it by `decision_seq`, at equal cost.
  2. The anchor's claim about the pre-era world is
     cross-checked: the sum of every work item's
     cost before the walk's first item must equal
     the anchor's `spent_before` — the anchor really
     was folded over the whole chain that preceded
     it, so the items before its walk are exactly
     the exercise era it measured.
  3. No earlier caller activity may stand before
     the walk. A caller walk can create items and
     yet leave no field-carrying cycle record — a
     crash between the item record and the cycle
     record, or a walk that halts on an audit error
     after creating (its cycle record carries the
     error outcome and no spent fields). Its items
     would otherwise sit before a later batch's
     anchor and fold as exercise. So: any caller
     cycle record before the walk whose batch holds
     items from before the walk, or any
     `create_decided` before the walk whose batch
     ANY caller cycle record names, makes the
     boundary ambiguous. (Within the caller's own
     discipline the orphaned batch is always
     re-walked before any later batch — oldest
     pending first — and when that re-walk creates
     nothing, its cycle record is exactly the
     evidence this guard reads. When the re-walk
     itself creates, step 1 catches the case first:
     the orphan's decision is based below the
     re-walk's `spent_before`, so the walk cannot
     reconstruct and the result is ambiguous before
     this guard is reached.)
  4. The boundary is the walk's first item seq (and
     its decision seq). An item is live-era iff its
     own seq is at or after the boundary item seq.

  ## Fail-closed

  - **No anchor** (no cycle record closes a creating
    walk — the pre-enablement chain shape):
    `:absent`. The fold falls back to the chain-wide
    figure, labelled `:fallback_chain_wide`; nothing
    is silently zeroed.
  - **An anchor whose walk does not reconstruct**
    (broken arithmetic, a missing or mismatched
    item, a `spent_before` the pre-era fold does not
    reproduce): `{:ambiguous, detail}`. Consumers
    that fold for enforcement fall back to the
    chain-wide figure (never an undercount); the
    standing verification reports it as an error, so
    the caller halts rather than create on a
    boundary it cannot prove.

  ## The split

  `split/1` folds every `:goldrush_work_item` record
  into live-era, exercise-era, and total figures.
  Items with a malformed cost (not a non-negative
  integer) are named in `malformed_items` and
  counted in NO era — each consumer keeps its own
  posture toward them (the verification fails on
  them; the creation fold skips them, as it always
  has) — but their seqs are reported, never dropped
  silently.
  """

  @cycle_type "goldrush_caller_cycle"
  @creation_type "goldrush_work_creation"
  @item_type "goldrush_work_item"

  @type boundary :: %{
          anchor_cycle_seq: pos_integer(),
          batch_id: binary(),
          boundary_decision_seq: pos_integer(),
          boundary_item_seq: pos_integer()
        }

  @type split :: %{
          live_spent: non_neg_integer(),
          exercise_spent: non_neg_integer(),
          total_spent: non_neg_integer(),
          live_items: non_neg_integer(),
          exercise_items: non_neg_integer(),
          total_items: non_neg_integer(),
          malformed_items: [pos_integer()],
          era:
            {:established, boundary()}
            | :fallback_chain_wide
            | {:ambiguous, term()}
        }

  @doc """
  Derive the era boundary from decoded audit
  `entries` (the string-keyed maps
  `Cybernetic.Audit.Log.entries_between/0` returns).
  Returns `{:ok, boundary}`, `:absent` when no
  caller cycle closes a creating walk, or
  `{:ambiguous, detail}` when the earliest such
  cycle's walk does not reconstruct (see the
  moduledoc). Pure.
  """
  @spec derive([map()]) :: {:ok, boundary()} | :absent | {:ambiguous, map()}
  def derive(entries) when is_list(entries) do
    entries = Enum.sort_by(entries, & &1["seq"])

    case anchor_cycle(entries) do
      nil -> :absent
      anchor -> reconstruct(entries, anchor)
    end
  end

  @doc """
  Fold work-item spend by era over decoded
  `entries`. Under an established boundary,
  `live_spent` counts only items at or after the
  boundary and `exercise_spent` the rest; under
  `:absent` or `{:ambiguous, _}` the figures fall
  back to the chain-wide count (`live_spent` is the
  total, `exercise_spent` is 0) with the era field
  saying why — the fallback is the stricter count,
  never a zeroed exercise era masquerading as one.
  Pure.
  """
  @spec split([map()]) :: split()
  def split(entries) when is_list(entries) do
    entries = Enum.sort_by(entries, & &1["seq"])
    items = Enum.filter(entries, &(&1["type"] == @item_type))

    era =
      case derive(entries) do
        {:ok, boundary} -> {:established, boundary}
        :absent -> :fallback_chain_wide
        {:ambiguous, detail} -> {:ambiguous, detail}
      end

    base = %{
      live_spent: 0,
      exercise_spent: 0,
      total_spent: 0,
      live_items: 0,
      exercise_items: 0,
      total_items: 0,
      malformed_items: [],
      era: era
    }

    Enum.reduce(items, base, fn entry, acc ->
      payload = entry["payload"] || %{}

      case payload["cost"] do
        cost when is_integer(cost) and cost >= 0 ->
          live? =
            case era do
              {:established, boundary} -> entry["seq"] >= boundary.boundary_item_seq
              _fallback -> true
            end

          acc = %{
            acc
            | total_spent: acc.total_spent + cost,
              total_items: acc.total_items + 1
          }

          if live? do
            %{acc | live_spent: acc.live_spent + cost, live_items: acc.live_items + 1}
          else
            %{
              acc
              | exercise_spent: acc.exercise_spent + cost,
                exercise_items: acc.exercise_items + 1
            }
          end

        _malformed ->
          %{acc | malformed_items: acc.malformed_items ++ [entry["seq"]]}
      end
    end)
  end

  # ----------------------------------------------------------------
  # The anchor and its walk
  # ----------------------------------------------------------------

  # A cycle record is a candidate anchor only when it
  # closes a walk that created something: the caller
  # writes spent_before/committed only on the
  # walk_completed branch, and a walk that created
  # nothing has committed == spent_before. Error
  # outcomes carry neither field.
  defp anchor_cycle(entries) do
    Enum.find(entries, fn entry ->
      payload = entry["payload"] || %{}

      entry["type"] == @cycle_type and is_binary(payload["batch_id"]) and
        is_integer(payload["spent_before"]) and is_integer(payload["committed"]) and
        payload["committed"] > payload["spent_before"]
    end)
  end

  defp reconstruct(entries, anchor) do
    payload = anchor["payload"]
    batch_id = payload["batch_id"]
    spent_before = payload["spent_before"]
    committed = payload["committed"]
    anchor_seq = anchor["seq"]

    decisions =
      Enum.filter(entries, fn entry ->
        p = entry["payload"] || %{}

        entry["type"] == @creation_type and entry["seq"] < anchor_seq and
          p["batch_id"] == batch_id and p["decision"] == "create_decided"
      end)

    with {:ok, walk} <- walk_chain(decisions, spent_before, committed),
         {:ok, walk} <- attach_walk_items(entries, walk, anchor_seq),
         :ok <- check_no_prior_caller_activity(entries, batch_id, walk),
         :ok <- check_pre_era_fold(entries, walk, spent_before) do
      first = hd(walk)

      {:ok,
       %{
         anchor_cycle_seq: anchor_seq,
         batch_id: batch_id,
         boundary_decision_seq: first.decision_seq,
         boundary_item_seq: first.item_seq
       }}
    end
  end

  # Walk the batch's create_decided records in seq
  # order along the committed_before chain from
  # spent_before: the walk is the maximal prefix that
  # continues the chain, it must end exactly at
  # committed, and no other decision for the batch
  # may continue the chain at the anchor's committed
  # (a second walk re-based at the same committed
  # would make the anchor's walk non-unique).
  defp walk_chain(decisions, spent_before, committed) do
    {walk, running, rest} =
      Enum.reduce_while(decisions, {[], spent_before, []}, fn entry, {walk, running, _rest} ->
        p = entry["payload"] || %{}

        if p["committed_before"] == running and is_integer(p["cost"]) and p["cost"] >= 0 do
          {:cont, {walk ++ [%{decision_seq: entry["seq"], cost: p["cost"]}], running + p["cost"], []}}
        else
          # The first decision that does not continue
          # the chain ends the walk. The walk is a
          # strict prefix of the batch's decisions, so
          # the rest — scanned whole by the uniqueness
          # check — is whatever follows the prefix
          # (normalize_walk_rest/2 computes it).
          {:halt, {walk, running, []}}
        end
      end)
      |> normalize_walk_rest(decisions)

    cond do
      walk == [] ->
        {:ambiguous, %{reason: :anchor_walk_empty}}

      running != committed ->
        {:ambiguous,
         %{
           reason: :anchor_walk_does_not_reach_committed,
           walked_to: running,
           anchor_committed: committed
         }}

      Enum.any?(rest, fn entry -> (entry["payload"] || %{})["committed_before"] == committed end) ->
        {:ambiguous, %{reason: :anchor_walk_not_unique}}

      true ->
        {:ok, walk}
    end
  rescue
    _error -> {:ambiguous, %{reason: :anchor_walk_malformed}}
  end

  # The rest of the batch's decisions once the chain
  # stops continuing: everything from the first
  # non-continuing decision onward. (When the walk
  # consumed every decision, the rest is empty.)
  defp normalize_walk_rest({walk, running, _rest}, decisions) do
    consumed = length(walk)
    {walk, running, Enum.drop(decisions, consumed)}
  end

  # Every walk decision must have exactly one work
  # item naming it, at equal cost — the item is the
  # creation's durable half, and the boundary is an
  # item seq, so a walk decision without its item
  # (or with two) leaves the boundary unprovable.
  # Item seqs must also ascend with their decisions:
  # the boundary is the walk's FIRST item, and a walk
  # whose items landed out of order has no single
  # first item to name.
  defp attach_walk_items(entries, walk, anchor_seq) do
    items_by_decision =
      entries
      |> Enum.filter(&(&1["type"] == @item_type))
      |> Enum.group_by(fn entry -> (entry["payload"] || %{})["decision_seq"] end)

    result =
      Enum.reduce_while(walk, {:ok, []}, fn step, {:ok, acc} ->
        case Map.get(items_by_decision, step.decision_seq, []) do
          [item] ->
            cond do
              (item["payload"] || %{})["cost"] != step.cost ->
                {:halt,
                 {:ambiguous, %{reason: :anchor_walk_item_mismatch, decision_seq: step.decision_seq}}}

              # The item is the walk's durable half and
              # lands before the cycle record that
              # closes the walk; an item at or after
              # the anchor did not exist when the
              # anchor measured the world.
              item["seq"] >= anchor_seq ->
                {:halt,
                 {:ambiguous, %{reason: :anchor_walk_item_after_anchor, decision_seq: step.decision_seq}}}

              true ->
                {:cont, {:ok, acc ++ [Map.put(step, :item_seq, item["seq"])]}}
            end

          _other ->
            {:halt, {:ambiguous, %{reason: :anchor_walk_item_mismatch, decision_seq: step.decision_seq}}}
        end
      end)

    case result do
      {:ok, walk} ->
        seqs = Enum.map(walk, & &1.item_seq)

        if seqs == Enum.sort(seqs) do
          {:ok, walk}
        else
          {:ambiguous, %{reason: :anchor_walk_items_out_of_order}}
        end

      {:ambiguous, _detail} = ambiguous ->
        ambiguous
    end
  end

  # No earlier caller activity (moduledoc step 3):
  # the anchor walk must be the standing caller's
  # FIRST creating activity on the chain. Two shapes
  # of earlier activity make the boundary unprovable:
  #
  # - a caller cycle record before the walk whose
  #   batch holds work items from before the walk —
  #   that batch was caller-walked earlier (a partway
  #   or errored walk, or a clean re-walk of an
  #   orphaned batch), and its items are live-era
  #   work the anchor does not cover;
  # - a create_decided before the walk whose batch
  #   ANY caller cycle record names — the batch was
  #   the caller's at some point, so its pre-walk
  #   decisions cannot be presumed exercise.
  #
  # The anchor's own batch is exempt from the second
  # shape (its pre-walk decisions ARE the walk), and
  # a cycle record whose batch holds no pre-walk
  # items (a refused or empty cycle) is harmless.
  defp check_no_prior_caller_activity(entries, batch_id, walk) do
    first_decision_seq = hd(walk).decision_seq

    cycle_batches =
      MapSet.new(
        entries
        |> Enum.filter(&(&1["type"] == @cycle_type))
        |> Enum.map(fn entry -> (entry["payload"] || %{})["batch_id"] end)
        |> Enum.filter(&is_binary/1)
      )

    item_batches_before =
      MapSet.new(
        entries
        |> Enum.filter(&(&1["type"] == @item_type and &1["seq"] < first_decision_seq))
        |> Enum.map(fn entry -> (entry["payload"] || %{})["batch_id"] end)
        |> Enum.filter(&is_binary/1)
      )

    prior_cycle_with_items =
      Enum.any?(entries, fn entry ->
        p = entry["payload"] || %{}

        entry["type"] == @cycle_type and entry["seq"] < first_decision_seq and
          is_binary(p["batch_id"]) and MapSet.member?(item_batches_before, p["batch_id"])
      end)

    foreign_caller_decision =
      Enum.any?(entries, fn entry ->
        p = entry["payload"] || %{}

        entry["type"] == @creation_type and entry["seq"] < first_decision_seq and
          p["decision"] == "create_decided" and p["batch_id"] != batch_id and
          MapSet.member?(cycle_batches, p["batch_id"])
      end)

    if prior_cycle_with_items or foreign_caller_decision do
      {:ambiguous, %{reason: :caller_activity_before_anchor_walk}}
    else
      :ok
    end
  end

  # The anchor's spent_before is its claim about the
  # whole chain before its walk: the sum of every
  # work item before the walk's first item must
  # reproduce it exactly. (Malformed costs count as
  # unprovable here — a pre-era item the fold cannot
  # read means the anchor's figure cannot be
  # reproduced, which is ambiguity, not a pass.)
  defp check_pre_era_fold(entries, walk, spent_before) do
    first_item_seq = hd(walk).item_seq

    sum =
      entries
      |> Enum.filter(&(&1["type"] == @item_type and &1["seq"] < first_item_seq))
      |> Enum.reduce_while(0, fn entry, acc ->
        case (entry["payload"] || %{})["cost"] do
          cost when is_integer(cost) and cost >= 0 -> {:cont, acc + cost}
          _malformed -> {:halt, :malformed}
        end
      end)

    cond do
      sum == :malformed ->
        {:ambiguous, %{reason: :pre_era_item_malformed}}

      sum != spent_before ->
        {:ambiguous,
         %{reason: :pre_era_fold_mismatch, folded: sum, anchor_spent_before: spent_before}}

      true ->
        :ok
    end
  end
end
