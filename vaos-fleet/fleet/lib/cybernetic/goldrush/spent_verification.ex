defmodule Cybernetic.Goldrush.SpentVerification do
  @moduledoc """
  The standing spent verification (UNI-asy3 cutover
  term T2, wiring leg 2026-12-24): before standing
  creation is (re)enabled — and after any later
  restart of the live path — the creation account is
  re-derived from the audit chain and checked, and a
  disagreement HALTS, never waves through.

  ## What is checked

  `verify/0` runs three checks over the one chain:

  1. **The reconciled cross-check.**
     `Cybernetic.Goldrush.SpendReconciled.cross_check/0`
     re-derives the GoldRush reconciliation report over
     the latest `:goldrush_spend_reconciled` record's
     own checked range, on a checkpoint-verified chain,
     and diffs it against the record's claims. A chain
     that does not verify, a missing reconciled record,
     or any divergence fails the verification: the
     creation fold below is only as trustworthy as the
     chain it folds, and this is the chain's standing
     out-of-band proof that its account reproduces.
  2. **The creation fold, era-split (Decision 21).**
     The fold is `Cybernetic.Goldrush.EraBoundary`'s:
     `spent` is the LIVE-ERA sum — items at or after
     the enablement boundary the boundary module
     derives from the standing caller's first
     creating cycle — with the exercise-era and
     chain-wide figures reported beside it
     (`exercise_spent`, `total_spent`), so both eras
     reconcile against the raw chain sum. When the
     boundary is absent (the pre-enablement shape)
     the fold falls back to the chain-wide figure,
     labelled as such in the report's `era_boundary`;
     when an anchor cycle exists but its walk does
     not reconstruct, the boundary is AMBIGUOUS and
     the verification fails with
     `{:era_boundary_ambiguous, detail}` — a standing
     caller must not create on a boundary it cannot
     prove. The fold is the same one `WorkCreation`
     derives its budget from, recomputed here as the
     check's own account (an item record with a
     malformed cost fails the check rather than being
     silently skipped the way a defensive fold might
     skip it: a verification that skips what it
     cannot read is not a verification).
  3. **Decision↔item linkage (term T9's detector).**
     Every `:goldrush_work_item` must name, by
     `decision_seq`, a `:goldrush_work_creation`
     record whose decision is `create_decided` and
     whose signal id, signal version, and cost equal
     the item's. An item with no such decision — a
     creation the sink produced without its audited
     decision, or whose decision record says something
     else — is exactly the divergence the sink
     discipline exists to catch, and it fails here
     before any new creation can add to it.

  ## Where it stands

  The check is wired into the standing caller's
  enablement path (`Cybernetic.Goldrush.CreationCaller`
  runs it before the first creation attempt of every
  enable-period and on the first cycle after any
  restart of the caller process), and it is runnable
  standalone — the wiring leg ran it once against the
  live chain as its proof. It writes nothing to the
  chain: a verification that recorded its own pass
  would be one more claim to verify. The caller records
  the outcome of its cycles; this module only answers.

  ## The boundary witness (observe mode, 2026-12-25)

  Every run of `verify/0` also invokes
  `Cybernetic.Goldrush.BoundaryWitness.observe_current/0`
  — FIRST, before the checks above, so a derivation
  flip that itself fails this verification (an
  established boundary going ambiguous) is still
  observed and recorded on that run. The witness
  keeps its own local observation file (never a chain
  record) under Jay's observe-mode authorization: it
  records the derived boundary each run and reports a
  change as an alarm-grade event. Its outcome rides
  this report's `boundary_witness` field and NEVER
  changes the verification's own verdict — a witness
  error is visible in the report of an
  otherwise-passing verification, not swallowed and
  not gating.

  ## The T3 tripwire (observe mode, 2026-12-25)

  Every run of `verify/0` also invokes
  `Cybernetic.Goldrush.Tripwire.observe_current/0`,
  after the witness: the one-shot watch for the
  first ORGANIC `:goldrush_batch_certified` record
  (the UNI-asy3 closure record's T3 statement —
  live mode runs on exercise-proven certification
  only until that batch lands). The tripwire keeps
  its own local state file (never a chain record);
  when the first organic batch is consumed it fires
  exactly once — chain-alone readback, latency
  measured from chain timestamps, report staged —
  and stands down. Its outcome rides this report's
  `tripwire` field under exactly the witness's
  terms: never gating, an error visible in the
  report rather than swallowed.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.BoundaryWitness
  alias Cybernetic.Goldrush.EraBoundary
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Goldrush.Tripwire

  @max_problems 10

  @type era_boundary_report ::
          %{
            status: :established,
            anchor_cycle_seq: pos_integer(),
            boundary_decision_seq: pos_integer(),
            boundary_item_seq: pos_integer(),
            batch_id: binary()
          }
          | %{status: :fallback_chain_wide}

  @type report :: %{
          spent: non_neg_integer(),
          exercise_spent: non_neg_integer(),
          total_spent: non_neg_integer(),
          items: non_neg_integer(),
          live_items: non_neg_integer(),
          exercise_items: non_neg_integer(),
          era_boundary: era_boundary_report(),
          reconciled_record_seq: pos_integer(),
          checked_through_seq: non_neg_integer(),
          registry: :same | :changed,
          head_seq: non_neg_integer(),
          boundary_witness: BoundaryWitness.report(),
          tripwire: Tripwire.report()
        }

  @doc """
  Verify the creation account against the chain.
  Returns `{:ok, report}` only when every check
  passes; any disagreement is an `{:error, _}` —
  `:audit_unavailable`, `:no_reconciled_record`,
  `{:chain_invalid, detail}`, `{:diverged, info}`,
  `{:malformed_item, detail}`,
  `{:era_boundary_ambiguous, detail}`, or
  `{:linkage, problems}` (at most #{@max_problems}
  problems, each naming the item's seq, its claimed
  decision seq, and what did not match). The
  report's `spent` is the live-era figure (the
  chain-wide total under the labelled fallback);
  `total_spent` is always the raw chain sum, so the
  two eras reconcile against it. The report's
  `boundary_witness` field carries the boundary
  witness's outcome for this run (see the moduledoc);
  it is present on success only because a failed
  verification returns its error — the witness has
  still observed and recorded on that run. The
  report's `tripwire` field carries the T3
  tripwire's outcome on the same terms.
  """
  @spec verify() :: {:ok, report()} | {:error, term()}
  def verify do
    # The boundary witness observes FIRST, before the
    # checks: a derivation flip that fails this very
    # verification (established -> ambiguous) must
    # still be recorded on this run. Its outcome never
    # enters the `with` — observe mode records and
    # reports, it does not gate.
    witness = witness_report()

    # The T3 tripwire observes on the same terms,
    # after the witness: its outcome rides the
    # report and never enters the `with`.
    tripwire = tripwire_report()

    with {:ok, cross} <- cross_check(),
         {:ok, entries} <- read_entries(),
         {:ok, split} <- fold_items(entries),
         :ok <- check_linkage(entries) do
      {:ok,
       %{
         spent: split.live_spent,
         exercise_spent: split.exercise_spent,
         total_spent: split.total_spent,
         items: split.total_items,
         live_items: split.live_items,
         exercise_items: split.exercise_items,
         era_boundary: era_boundary_report(split.era),
         reconciled_record_seq: cross.record_seq,
         checked_through_seq: cross.checked_through_seq,
         registry: cross.registry,
         head_seq: head_seq(entries),
         boundary_witness: witness,
         tripwire: tripwire
       }}
    end
  end

  # The witness outcome in the report's shape. Every
  # witness outcome — baseline, no change, a recorded
  # change event, or a witness error — is carried
  # verbatim; nothing is dropped and nothing here can
  # fail the verification.
  defp witness_report do
    case BoundaryWitness.observe_current() do
      {:ok, %{outcome: :changed} = result} ->
        %{
          outcome: :changed,
          observation: result.observation,
          previous: result.previous,
          event: result.event
        }

      {:ok, %{outcome: outcome, observation: observation}} ->
        %{outcome: outcome, observation: observation}

      {:error, reason} ->
        %{outcome: :error, error: reason}
    end
  end

  # The tripwire outcome in the report's shape: the
  # summary fields only — the full fire record lives
  # in the tripwire's own state file and staged
  # reports. Every outcome is carried; nothing here
  # can fail the verification.
  defp tripwire_report do
    case Tripwire.observe_current() do
      {:ok, %{outcome: :fired, fire: fire, event: event}} ->
        %{
          outcome: :fired,
          batch_id: fire["batch_id"],
          cert_seq: fire["cert_seq"],
          event_to_dispatch_ms: fire["latency_ms"]["event_to_dispatch"],
          report_path: event["report"]
        }

      {:ok, %{outcome: :pending} = result} ->
        %{outcome: :pending, batch_id: result.batch_id, cert_seq: result.cert_seq}

      {:ok, %{outcome: :already_fired} = result} ->
        %{outcome: :already_fired, batch_id: result.batch_id, cert_seq: result.cert_seq}

      {:ok, %{outcome: :era_unestablished} = result} ->
        %{outcome: :era_unestablished, era: result.era}

      {:ok, %{outcome: outcome} = result} when outcome in [:baseline, :no_change] ->
        %{outcome: outcome, seen: result.seen, organic_seen: result.organic_seen}

      {:error, reason} ->
        %{outcome: :error, error: reason}
    end
  end

  defp era_boundary_report({:established, boundary}) do
    %{
      status: :established,
      anchor_cycle_seq: boundary.anchor_cycle_seq,
      boundary_decision_seq: boundary.boundary_decision_seq,
      boundary_item_seq: boundary.boundary_item_seq,
      batch_id: boundary.batch_id
    }
  end

  defp era_boundary_report(:fallback_chain_wide), do: %{status: :fallback_chain_wide}

  # The reconciled cross-check, with its outcomes
  # renamed into this check's vocabulary: a missing
  # record is a failed verification (there is nothing
  # to check the chain against), never a pass.
  defp cross_check do
    case SpendReconciled.cross_check() do
      {:ok, info} -> {:ok, info}
      {:diverged, info} -> {:error, {:diverged, info}}
      {:error, :no_record} -> {:error, :no_reconciled_record}
      {:error, :audit_unavailable} -> {:error, :audit_unavailable}
      {:error, {:chain_invalid, detail}} -> {:error, {:chain_invalid, detail}}
    end
  end

  defp read_entries do
    if Process.whereis(Log) == nil do
      {:error, :audit_unavailable}
    else
      {:ok, Log.entries_between()}
    end
  catch
    :exit, _reason -> {:error, :audit_unavailable}
  end

  # The creation fold: every work item's cost counts,
  # and a cost that is not a non-negative integer is
  # a malformed item — reported, not skipped. The
  # era split itself is EraBoundary's; an ambiguous
  # boundary is a failed verification (see the
  # moduledoc), never a fallback figure waved through
  # as verified.
  defp fold_items(entries) do
    items = Enum.filter(entries, &(&1["type"] == "goldrush_work_item"))

    malformed =
      Enum.find(items, fn entry ->
        cost = entry["payload"]["cost"]
        not (is_integer(cost) and cost >= 0)
      end)

    case malformed do
      nil ->
        split = EraBoundary.split(entries)

        case split.era do
          {:ambiguous, detail} -> {:error, {:era_boundary_ambiguous, detail}}
          _established_or_fallback -> {:ok, split}
        end

      entry ->
        {:error, {:malformed_item, %{seq: entry["seq"], cost: entry["payload"]["cost"]}}}
    end
  end

  # Decision↔item linkage: the item record's
  # decision_seq must name a create_decided creation
  # record for the same signal, version, and cost.
  defp check_linkage(entries) do
    decisions =
      Map.new(
        Enum.filter(entries, &(&1["type"] == "goldrush_work_creation")),
        fn entry -> {entry["seq"], entry["payload"]} end
      )

    problems =
      entries
      |> Enum.filter(&(&1["type"] == "goldrush_work_item"))
      |> Enum.reduce([], fn entry, acc ->
        case linkage_problem(entry, decisions) do
          nil -> acc
          problem -> [problem | acc]
        end
      end)
      |> Enum.reverse()
      |> Enum.take(@max_problems)

    if problems == [], do: :ok, else: {:error, {:linkage, problems}}
  end

  defp linkage_problem(entry, decisions) do
    payload = entry["payload"]
    decision_seq = payload["decision_seq"]
    base = %{item_seq: entry["seq"], decision_seq: decision_seq}

    cond do
      is_nil(decision_seq) ->
        Map.put(base, :problem, :decision_seq_missing)

      not is_integer(decision_seq) ->
        Map.put(base, :problem, :decision_seq_invalid)

      not Map.has_key?(decisions, decision_seq) ->
        Map.put(base, :problem, :decision_record_missing)

      true ->
        decision = decisions[decision_seq]

        cond do
          decision["decision"] != "create_decided" ->
            Map.put(base, :problem, :decision_not_create_decided)

          decision["signal_id"] != payload["signal_id"] ->
            Map.put(base, :problem, :signal_id_mismatch)

          decision["signal_version"] != payload["signal_version"] ->
            Map.put(base, :problem, :signal_version_mismatch)

          decision["cost"] != payload["cost"] ->
            Map.put(base, :problem, :cost_mismatch)

          true ->
            nil
        end
    end
  end

  defp head_seq([]), do: 0
  defp head_seq(entries), do: entries |> List.last() |> Map.get("seq", 0)
end
