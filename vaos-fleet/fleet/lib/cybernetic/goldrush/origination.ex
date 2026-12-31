defmodule Cybernetic.Goldrush.Origination do
  @moduledoc """
  GoldRush origination in SHADOW mode (B3 UNI-g647, Leg BJ
  2026-12-20): ranked signals in, audited origination
  decisions out — what the live path WOULD originate under
  the budget ceiling, with dedupe against the fleet's
  SeenSet and the independent GoldRush kill fence honored
  before any origination.

  ## Shadow discipline

  This module has no route to work creation by
  construction: it calls no intake, no admission, no seam,
  and creates nothing. Its only write is the audit record.
  An originated signal here is a `:goldrush_origination_decision`
  record with `decision: :would_originate` — evidence for
  the closure seats and for FP/FN scoring, never an admitted
  item. The live (non-shadow) flip is a separate, later,
  owner-gated step; nothing in this module performs it or
  prepares a back door to it (there is no mode flag: the
  module is shadow-only, and a live path would be a new
  module through the existing admission stack).

  ## The decision walk

  `originate/2` takes a batch of ranked signals and a
  context — the origination budget `ceiling` (in signal
  cost units, the same integer discipline as the node
  accounting ceilings), the `spent` already committed
  against it, and the fleet `seen` set
  (`Cybernetic.Workloads.SDLC.SeenSet`) — and decides each
  signal in rank order (score descending, signal id
  ascending, then signal version ascending as the
  final deterministic tie-break — the one total order
  scorer, walk, and read-back share since Leg BR):

  1. **Kill fence, before anything.** If the GoldRush kill
     fence stands (`Cybernetic.Goldrush.Widening.fenced?/1`
     for this module's own scope — a `kill(:all)` fences
     it, as does this scope's own kill), no signal is
     originated. One run-level record
     (`decision: :killed`) carries the suppressed count,
     and the call returns `{:error, :goldrush_killed}`.
     The fence is read directly from the ETS table the
     widening ledger maintains, never through a worker
     call, so a slow or dead ledger cannot unblock it;
     the widening fence's own fail-closed posture (a
     recreated table whose durable kill state has not
     been re-asserted, while the widening worker lives)
     applies here unchanged.
  2. **Shape.** A signal that is not a map with a binary
     `:id`, a numeric `:score`, and a positive-integer
     `:cost` is refused per-signal
     (`decision: :refused`, `reason: :invalid_signal`) and
     consumes no budget. Sender-shaped fields beyond the
     identity are never recorded (see Audit, below).
  3. **Dedupe.** A signal whose current version the
     SeenSet already suppresses (`SeenSet.offer?/2` false —
     terminal or dead-lettered), or whose identity+version
     was already originated earlier in THIS batch, is
     skipped (`decision: :dedupe_skip`). A new version of
     a seen item is new work, exactly as the SeenSet's own
     redrive rule states.
  4. **Ceiling.** Decisions accumulate against the
     ceiling: `spent` plus the cost of every signal
     originated so far in the batch. A signal that would
     carry the total past the ceiling is deferred
     (`decision: :over_ceiling_defer`) and the walk
     continues — a cheaper signal ranked below it may
     still fit, which is what ranked-work-in-budget means.
     Deferral is not refusal: no SeenSet or terminal state
     is recorded against the signal (the deferral decision
     itself is audited, like every decision), and a later
     batch under a raised or reset ceiling may originate
     it.
  5. **Originate (shadow).** Otherwise the signal is
     originated in shadow (`decision: :would_originate`):
     the record stands as the would-be work item's
     origination receipt, and its cost is committed
     against the batch total.

  ## Audit

  Every decision — origination, dedupe skip, deferral,
  per-signal refusal, and the run-level kill refusal — is
  appended to the fleet audit chain through
  `Cybernetic.Audit.Log.record_sync/3` (type
  `:goldrush_origination_decision`) BEFORE the walk
  continues, so a decision the caller sees is a durable,
  hash-chained record, not a returned data structure
  (the UNI-c52l lesson, Leg BE). The payload is bounded
  by construction: the signal's identity key and version
  (the SeenSet's own derivations — a feed id, an
  `updated_at`, or a content hash), its score and cost,
  the decision, the reason, the ceiling, and the
  committed total before the decision. No title, body, or
  other sender content is recorded.

  If a record cannot be made durable, the walk stops and
  the call returns `{:error, :audit_unavailable}`: a
  decision that did not land is never claimed, and no
  later decision is taken over an unaudited earlier one.
  (Records already landed stand in the chain; the error
  return names the failure, it does not rewrite them.)

  When the context carries a `:batch_id` — the scoring
  batch (UNI-x49v) this walk was fed from — every
  decision record, and the run-level kill record,
  carries it, so the scoring read-back can scope its
  cross-check to exactly this walk. The key is absent
  (not nil) on records from unlinked walks.

  ## What this is not

  - Not the live flip: no real work items, no intake, no
    admission. UNI-g647's exit also names "live
    (non-shadow) mode"; whether closure requires the flip
    or the shadow path plus its evidence suffices is the
    closure seats' question, surfaced in Leg BJ's receipt.
  - Not the kill switch itself: UNI-j0h2 owns the
    GoldRush-specific kill + spend reconciliation. This
    path HONORS the existing independent kill (the
    widening ledger's persisted fence); it adds no new
    kill surface.
  - Not scoring: UNI-x49v owns audited signal scoring.
    Signals arrive here already ranked; the score is
    recorded with the decision, not computed here.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Workloads.SDLC.SeenSet

  # This module's scope in the widening kill fence: a
  # kill(:all) fences origination, and an operator may
  # kill this scope alone through Widening.kill/1 without
  # touching widening for any child.
  @scope "goldrush:origination"

  @type signal :: %{
          required(:id) => binary(),
          required(:score) => number(),
          required(:cost) => pos_integer(),
          optional(atom()) => term()
        }

  @type context :: %{
          required(:ceiling) => non_neg_integer(),
          required(:spent) => non_neg_integer(),
          required(:seen) => SeenSet.t(),
          optional(atom()) => term()
        }

  @type decision :: %{
          signal_id: binary() | nil,
          signal_version: binary() | nil,
          rank: pos_integer(),
          score: number() | nil,
          cost: pos_integer() | nil,
          decision: :would_originate | :dedupe_skip | :over_ceiling_defer | :refused,
          reason: atom() | nil,
          committed_before: non_neg_integer()
        }

  @type summary :: %{
          mode: :shadow,
          ceiling: non_neg_integer(),
          spent_before: non_neg_integer(),
          committed: non_neg_integer(),
          decisions: [decision()]
        }

  @doc "This module's scope id in the GoldRush kill fence."
  @spec scope() :: String.t()
  def scope, do: @scope

  @doc """
  Decide a batch of ranked signals in shadow mode (see
  the moduledoc for the walk). Returns `{:ok, summary}`
  with one decision per signal, in rank order;
  `{:error, :goldrush_killed}` when the kill fence stands
  (one run-level record is written, no per-signal
  decisions); `{:error, :audit_unavailable}` when a
  decision record could not be made durable (the walk
  stops at that decision); or `{:error, :invalid_context}`
  when the context is not a ceiling/spent/seen triple of
  the right shapes (nothing is recorded — there is no
  ceiling to judge against).
  """
  @spec originate([signal()], context()) ::
          {:ok, summary()}
          | {:error, :goldrush_killed | :audit_unavailable | :invalid_context}
  def originate(signals, context) when is_list(signals) do
    with {:ok, ceiling, spent, seen, batch_id} <- validate_context(context) do
      if Widening.fenced?(@scope) do
        killed(signals, ceiling, spent, batch_id)
      else
        walk(signals, ceiling, spent, seen, batch_id)
      end
    else
      :error -> {:error, :invalid_context}
    end
  end

  def originate(_signals, _context), do: {:error, :invalid_context}

  # ----------------------------------------------------------------
  # The walk
  # ----------------------------------------------------------------

  defp killed(signals, ceiling, spent, batch_id) do
    record =
      %{
        mode: :shadow,
        scope: @scope,
        decision: :killed,
        reason: :goldrush_killed,
        signals_suppressed: length(signals),
        ceiling: ceiling,
        committed_before: spent
      }
      |> put_batch_id(batch_id)

    case safe_record_sync(record) do
      {:ok, _seq} -> {:error, :goldrush_killed}
      {:error, _reason} -> {:error, :audit_unavailable}
    end
  end

  defp walk(signals, ceiling, spent, seen, batch_id) do
    ranked =
      signals
      |> Enum.with_index(1)
      |> Enum.sort_by(fn {signal, _index} -> rank_key(signal) end)
      |> Enum.with_index(1)
      |> Enum.map(fn {{signal, _input_index}, rank} -> {signal, rank} end)

    initial = %{committed: spent, originated: MapSet.new(), decisions: []}

    result =
      Enum.reduce_while(ranked, initial, fn {signal, rank}, acc ->
        decision = decide(signal, rank, ceiling, acc, seen)

        case safe_record_sync(audit_payload(decision, ceiling, batch_id)) do
          {:ok, _seq} ->
            acc = %{
              acc
              | decisions: [decision | acc.decisions],
                committed:
                  if(decision.decision == :would_originate,
                    do: acc.committed + decision.cost,
                    else: acc.committed
                  ),
                originated:
                  if(decision.decision == :would_originate,
                    do:
                      MapSet.put(
                        acc.originated,
                        {decision.signal_id, decision.signal_version}
                      ),
                    else: acc.originated
                  )
            }

            {:cont, acc}

          {:error, _reason} ->
            {:halt, :audit_unavailable}
        end
      end)

    case result do
      :audit_unavailable ->
        {:error, :audit_unavailable}

      acc ->
        {:ok,
         %{
           mode: :shadow,
           ceiling: ceiling,
           spent_before: spent,
           committed: acc.committed,
           decisions: Enum.reverse(acc.decisions)
         }}
    end
  end

  # Rank: score descending; ties break by signal id
  # ascending, then by signal version ascending (Leg
  # BR: scorer, walk, and read-back share this one
  # total order, so same-id / different-version ties
  # are fully ordered rather than sort-stable), then
  # by input position (the sort is stable) — total and
  # deterministic, so the same batch always walks the
  # same way, and never by sender content beyond the
  # id and its version derivation. Invalid signals,
  # which carry no usable score, id, or version, key
  # on 0 / "" / "".
  defp rank_key(signal) do
    score =
      case signal do
        %{score: score} when is_number(score) -> -score
        _other -> 0
      end

    {score, rank_id(signal), rank_version(signal)}
  end

  defp rank_id(signal) do
    case signal do
      %{id: id} when is_binary(id) -> id
      _other -> ""
    end
  end

  # The version component of the rank key: the SeenSet
  # derivation for a well-formed signal, "" for anything
  # else. A signal whose shape makes the derivation
  # raise (e.g. a struct) keys as "" rather than
  # crashing the walk — it is refused as invalid at
  # decision time regardless.
  defp rank_version(signal) do
    if valid_signal?(signal), do: SeenSet.version(signal), else: ""
  rescue
    _error -> ""
  end

  defp decide(signal, rank, ceiling, acc, seen) do
    base = %{
      signal_id: nil,
      signal_version: nil,
      rank: rank,
      score: nil,
      cost: nil,
      decision: :refused,
      reason: :invalid_signal,
      committed_before: acc.committed
    }

    if valid_signal?(signal) do
      id = SeenSet.key(signal)
      version = SeenSet.version(signal)

      base = %{base | signal_id: id, signal_version: version, score: signal.score, cost: signal.cost}

      cond do
        not SeenSet.offer?(seen, signal) ->
          %{base | decision: :dedupe_skip, reason: :already_seen}

        MapSet.member?(acc.originated, {id, version}) ->
          %{base | decision: :dedupe_skip, reason: :originated_this_batch}

        acc.committed + signal.cost > ceiling ->
          %{base | decision: :over_ceiling_defer, reason: :exceeds_budget_ceiling}

        true ->
          %{base | decision: :would_originate, reason: nil}
      end
    else
      base
    end
  end

  defp valid_signal?(signal) when is_map(signal) do
    is_binary(Map.get(signal, :id)) and Map.get(signal, :id) != "" and
      is_number(Map.get(signal, :score)) and
      is_integer(Map.get(signal, :cost)) and Map.get(signal, :cost) > 0
  end

  defp valid_signal?(_other), do: false

  defp validate_context(%{ceiling: ceiling, spent: spent, seen: seen} = context)
       when is_integer(ceiling) and ceiling >= 0 and is_integer(spent) and spent >= 0 and
              is_map(seen) do
    # Optional scoring-batch linkage (UNI-x49v): when the
    # walk is fed a scored batch, the caller names it and
    # every decision record carries the batch id, so the
    # scoring read-back can scope its cross-check to THIS
    # walk. Absent is the pre-x49v behaviour; present but
    # malformed is an invalid context.
    case Map.get(context, :batch_id) do
      nil -> {:ok, ceiling, spent, seen, nil}
      batch_id when is_binary(batch_id) and batch_id != "" and byte_size(batch_id) <= 128 -> {:ok, ceiling, spent, seen, batch_id}
      _other -> :error
    end
  end

  defp validate_context(_other), do: :error

  # ----------------------------------------------------------------
  # Audit
  # ----------------------------------------------------------------

  defp audit_payload(decision, ceiling, batch_id) do
    %{
      mode: :shadow,
      scope: @scope,
      signal_id: decision.signal_id,
      signal_version: decision.signal_version,
      rank: decision.rank,
      score: decision.score,
      cost: decision.cost,
      decision: decision.decision,
      reason: decision.reason,
      ceiling: ceiling,
      committed_before: decision.committed_before
    }
    |> put_batch_id(batch_id)
  end

  defp put_batch_id(payload, nil), do: payload
  defp put_batch_id(payload, batch_id), do: Map.put(payload, :batch_id, batch_id)

  # An audit-process crash mid-call must not kill the
  # caller; it is an unavailable audit, reported as such —
  # the decision is not claimed (the ShadowWidening /
  # EventGate posture). `record_sync/3` itself already
  # turns a queue timeout into
  # `{:error, :timeout_may_have_landed}`; that too is
  # unavailable-for-claiming here: the walk stops rather
  # than decide onward over a record whose landing is
  # unknown.
  defp safe_record_sync(payload) do
    Log.record_sync(:goldrush_origination_decision, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end
end
