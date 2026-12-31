defmodule Cybernetic.Goldrush.ScoringReadback do
  @moduledoc """
  Independent read-back for GoldRush scoring (B3
  UNI-x49v, Leg BO 2026-12-21): reconstructs a batch's
  ranking from the audit chain ALONE — decoded
  `:goldrush_scoring_decision` entries, never engine
  memory — and proves the reconstruction is the ranking
  the origination walk acted on.

  ## What "independent" means here

  The reader shares no state with the scorer. It takes
  the decoded chain entries (the string-keyed maps
  `Cybernetic.Audit.Log.entries_between/0` returns) and
  re-derives everything: each scored record's final
  score is recomputed as the maximum intensity over its
  recorded rule contributions, the ranking is re-sorted
  by the recorded discipline (final score descending,
  signal id ascending, signal version ascending — the
  one total order scorer, walk, and read-back share
  since Leg BR), and the recorded rank on every
  record must equal the re-derived rank. The hash chain
  itself is verified separately by the log's own
  checkpoint machinery; this module verifies the
  SEMANTICS the chain carries.

  ## Gap and tamper detection

  A scoring record that never landed — or was dropped
  from the read — is detected, not silently skipped:

  - every record in a batch carries the batch's
    `candidate_count` and `ranked_count`; a read holding
    fewer records than `candidate_count` is
    `{:error, {:incomplete_batch, ...}}`;
  - the scored records' ranks must be exactly
    `1..ranked_count`, each once; a missing rank is
    `{:error, {:rank_gap, ...}}`;
  - a recorded final score that does not recompute from
    its recorded contributions is
    `{:error, {:score_mismatch, ...}}`, and a recorded
    rank that does not match the re-derived order is
    `{:error, {:rank_mismatch, ...}}` — a tampered or
    misrecorded field surfaces by signal id.

  `verify_against_decisions/3` then cross-checks the
  reconstruction against the origination walk THAT
  CONSUMED THE BATCH: the walk's decoded
  `:goldrush_origination_decision` payloads, scoped to
  the ones carrying this batch's id (Origination
  records the batch id from its context when the walk
  is fed a scored batch). The check is an EQUALITY,
  in both directions, keyed on identity+version:
  every ranked signal must appear in the walk with
  the same rank, the same score, and the same cost
  (Leg BR: cost is recorded on the scoring record and
  cross-checked here, because it drives the walk's
  ceiling decisions), AND every
  batch-scoped decision must belong to a ranked
  signal — a walk that also acted on a signal with
  no scoring record fails with
  `{:unscored_decision, ...}`, it does not pass
  because the scored subset matched. Decisions with
  no batch id belong to unlinked walks and are out of
  scope for this check. That equality is the proof
  that the ranking reconstructed from the scoring
  records is exactly the ranking the origination walk
  acted on — nothing more, nothing less.

  Cost note: batches scored before Leg BR carry no
  `cost` on their scoring records (the field reads
  back nil) while their walk decisions do carry one,
  so the cost check fails such a batch as a
  `:decision_mismatch` on `:cost`. That is the honest
  answer for a pre-cost batch — its provenance is
  incomplete by the current standard — and the
  standing invariant (Leg BR's ScoringFeed) only ever
  certifies batches it scored itself, under the
  current standard.
  """


  @type ranking_entry :: %{
          signal_id: binary(),
          signal_version: binary() | nil,
          final_score: float(),
          cost: pos_integer() | nil,
          rank: pos_integer()
        }

  @doc """
  Reconstruct batch `batch_id`'s ranking from decoded
  audit `entries`. Returns `{:ok, ranking}` with one
  entry per scored signal in rank order, or
  `{:error, reason}` where reason is `:batch_not_found`,
  `{:inconsistent_batch, field}`, `{:incomplete_batch,
  detail}`, `{:rank_gap, detail}`, `{:score_mismatch,
  detail}`, `{:rank_mismatch, detail}`, or
  `{:malformed_record, detail}`.
  """
  @spec reconstruct([map()], binary()) ::
          {:ok, [ranking_entry()]} | {:error, term()}
  def reconstruct(entries, batch_id) when is_list(entries) and is_binary(batch_id) do
    records =
      entries
      |> Enum.filter(fn entry ->
        entry["type"] == "goldrush_scoring_decision" and
          is_map(entry["payload"]) and entry["payload"]["batch_id"] == batch_id
      end)
      |> Enum.map(& &1["payload"])

    with :ok <- require_found(records),
         {:ok, candidate_count, ranked_count} <- batch_counts(records),
         :ok <- require_complete(records, candidate_count),
         {:ok, scored} <- scored_records(records, ranked_count),
         :ok <- require_ranks_exact(scored, ranked_count),
         {:ok, ranking} <- rederive(scored) do
      {:ok, ranking}
    end
  end

  @doc """
  Cross-check a reconstructed `ranking` against the
  decoded `:goldrush_origination_decision` payloads of
  the walk that consumed batch `batch_id` (payloads
  carrying that batch id). An exact bidirectional
  match, keyed on identity+version: every ranked
  signal appears in the walk with the same rank, the
  same score, and the same cost (the decision the walk took on it —
  originate, dedupe-skip, or defer — is origination's
  own record and is not re-judged here), and every
  batch-scoped decision belongs to a ranked signal.
  Returns `:ok`, `{:error, {:missing_decision,
  signal_id}}`, `{:error, {:unscored_decision,
  signal_id}}`, or `{:error, {:decision_mismatch,
  detail}}`.
  """
  @spec verify_against_decisions([ranking_entry()], [map()], binary()) ::
          :ok | {:error, term()}
  def verify_against_decisions(ranking, decision_payloads, batch_id)
      when is_list(ranking) and is_list(decision_payloads) and is_binary(batch_id) do
    scoped =
      Enum.filter(decision_payloads, fn payload -> payload["batch_id"] == batch_id end)

    by_key =
      Map.new(scoped, fn payload ->
        {{payload["signal_id"], payload["signal_version"]}, payload}
      end)

    with :ok <- require_only_signal_decisions(scoped),
         :ok <- require_no_duplicate_decisions(scoped, by_key),
         :ok <- check_ranked_have_decisions(ranking, by_key),
         :ok <- check_decisions_are_ranked(ranking, scoped) do
      :ok
    end
  end

  # A batch-scoped record without a signal id is a
  # run-level record (e.g. the walk's kill record), not
  # a per-signal decision: name it as such rather than
  # as an unscored decision on a nil signal.
  defp require_only_signal_decisions(scoped) do
    case Enum.find(scoped, fn payload -> not is_binary(payload["signal_id"]) end) do
      nil -> :ok
      payload -> {:error, {:unexpected_batch_record, payload["outcome"]}}
    end
  end

  defp require_no_duplicate_decisions(scoped, by_key) do
    if map_size(by_key) == length(scoped) do
      :ok
    else
      {:error, {:duplicate_decision, length(scoped) - map_size(by_key)}}
    end
  end

  defp check_ranked_have_decisions(ranking, by_key) do
    Enum.reduce_while(ranking, :ok, fn entry, :ok ->
      case Map.fetch(by_key, {entry.signal_id, entry.signal_version}) do
        :error ->
          {:halt, {:error, {:missing_decision, entry.signal_id}}}

        {:ok, payload} ->
          cond do
            payload["rank"] != entry.rank ->
              {:halt,
               {:error,
                {:decision_mismatch,
                 %{
                   signal_id: entry.signal_id,
                   field: :rank,
                   scoring: entry.rank,
                   decision: payload["rank"]
                 }}}}

            not score_equal?(payload["score"], entry.final_score) ->
              {:halt,
               {:error,
                {:decision_mismatch,
                 %{
                   signal_id: entry.signal_id,
                   field: :score,
                   scoring: entry.final_score,
                   decision: payload["score"]
                 }}}}

            payload["cost"] != entry.cost ->
              {:halt,
               {:error,
                {:decision_mismatch,
                 %{
                   signal_id: entry.signal_id,
                   field: :cost,
                   scoring: entry.cost,
                   decision: payload["cost"]
                 }}}}

            true ->
              {:cont, :ok}
          end
      end
    end)
  end

  defp check_decisions_are_ranked(ranking, scoped) do
    ranked_keys = MapSet.new(ranking, fn entry -> {entry.signal_id, entry.signal_version} end)

    case Enum.find(scoped, fn payload ->
           not MapSet.member?(ranked_keys, {payload["signal_id"], payload["signal_version"]})
         end) do
      nil -> :ok
      payload -> {:error, {:unscored_decision, payload["signal_id"]}}
    end
  end

  # ----------------------------------------------------------------
  # Reconstruction steps
  # ----------------------------------------------------------------

  defp require_found([]), do: {:error, :batch_not_found}
  defp require_found(_records), do: :ok

  # All records in the batch must agree on the batch's
  # shape; disagreement means the read mixed batches or
  # a record's bookkeeping was altered.
  defp batch_counts(records) do
    candidate_counts = records |> Enum.map(& &1["candidate_count"]) |> Enum.uniq()
    ranked_counts = records |> Enum.map(& &1["ranked_count"]) |> Enum.uniq()

    cond do
      candidate_counts == [nil] or ranked_counts == [nil] ->
        {:error, {:malformed_record, :missing_batch_counts}}

      length(candidate_counts) != 1 ->
        {:error, {:inconsistent_batch, :candidate_count}}

      length(ranked_counts) != 1 ->
        {:error, {:inconsistent_batch, :ranked_count}}

      not (is_integer(hd(candidate_counts)) and hd(candidate_counts) >= 0 and
             is_integer(hd(ranked_counts)) and hd(ranked_counts) >= 0) ->
        {:error, {:malformed_record, :counts_not_integers}}

      true ->
        {:ok, hd(candidate_counts), hd(ranked_counts)}
    end
  end

  defp require_complete(records, candidate_count) do
    if length(records) == candidate_count do
      :ok
    else
      {:error,
       {:incomplete_batch, %{records: length(records), expected: candidate_count}}}
    end
  end

  # Scored records carry a rank and a recomputable final
  # score; refused records must carry neither (they were
  # excluded from the ranking by the scorer, and a rank
  # on one is a malformed record).
  defp scored_records(records, ranked_count) do
    {scored, refused} =
      Enum.split_with(records, fn record -> record["outcome"] == "scored" end)

    cond do
      length(scored) != ranked_count ->
        {:error,
         {:incomplete_batch,
          %{scored_records: length(scored), expected_ranked: ranked_count}}}

      Enum.any?(refused, fn record ->
        record["outcome"] != "refused" or record["rank"] != nil or
          record["final_score"] != nil
      end) ->
        {:error, {:malformed_record, :refused_record_carries_rank_or_score}}

      length(Enum.uniq_by(scored, fn record -> {record["signal_id"], record["signal_version"]} end)) !=
          length(scored) ->
        {:error, {:malformed_record, :duplicate_scored_identity}}

      true ->
        {:ok, scored}
    end
  end

  defp require_ranks_exact(scored, ranked_count) do
    ranks = scored |> Enum.map(& &1["rank"]) |> Enum.sort()
    expected = if ranked_count > 0, do: Enum.to_list(1..ranked_count), else: []

    if ranks == expected do
      :ok
    else
      missing = expected -- ranks
      duplicated = ranks -- Enum.uniq(ranks)

      {:error, {:rank_gap, %{missing: missing, duplicated: duplicated}}}
    end
  end

  # Recompute every final score from its recorded
  # contributions, re-sort by the recorded discipline,
  # and require the recorded ranks to match the
  # re-derived ones exactly.
  defp rederive(scored) do
    recomputed =
      Enum.map(scored, fn record ->
        case recompute_final(record) do
          {:ok, final} ->
            if score_equal?(final, record["final_score"]) do
              {:ok,
               %{
                 signal_id: record["signal_id"],
                 signal_version: record["signal_version"],
                 # The ranking is re-derived from the
                 # RECOMPUTED scores, and carries them:
                 # the recorded score is evidence to be
                 # checked (exactly, below), never the
                 # ordering input.
                 final_score: final,
                 cost: record["cost"],
                 recorded_rank: record["rank"]
               }}
            else
              {:error,
               {:score_mismatch,
                %{
                  signal_id: record["signal_id"],
                  recorded: record["final_score"],
                  recomputed: final
                }}}
            end

          {:error, detail} ->
            {:error, {:malformed_record, detail}}
        end
      end)

    case Enum.find(recomputed, &match?({:error, _}, &1)) do
      {:error, reason} ->
        {:error, reason}

      nil ->
        derived =
          recomputed
          |> Enum.map(fn {:ok, entry} -> entry end)
          |> Enum.sort_by(fn entry ->
            {-entry.final_score, entry.signal_id, entry.signal_version || ""}
          end)
          |> Enum.with_index(1)

        case Enum.find(derived, fn {entry, rank} -> entry.recorded_rank != rank end) do
          {entry, rank} ->
            {:error,
             {:rank_mismatch,
              %{signal_id: entry.signal_id, recorded: entry.recorded_rank, derived: rank}}}

          nil ->
            {:ok,
             Enum.map(derived, fn {entry, rank} ->
               %{
                 signal_id: entry.signal_id,
                 signal_version: entry.signal_version,
                 final_score: entry.final_score,
                 cost: entry.cost,
                 rank: rank
               }
             end)}
        end
    end
  end

  defp recompute_final(record) do
    contribs = record["contributions"]

    cond do
      not is_list(contribs) ->
        {:error, {:signal_id, record["signal_id"], :contributions_not_a_list}}

      Enum.any?(contribs, fn contrib ->
        not is_map(contrib) or not is_number(contrib["intensity"])
      end) ->
        {:error, {:signal_id, record["signal_id"], :contribution_missing_intensity}}

      contribs == [] ->
        {:ok, 0.0}

      true ->
        {:ok, contribs |> Enum.map(& &1["intensity"]) |> Enum.max() |> Kernel.*(1.0)}
    end
  end

  # Exact equality, deliberately: the scorer records
  # the exact maximum of the same intensities it
  # records, and the chain's encoding round-trips those
  # floats unchanged — there is no legitimate drift to
  # tolerate, and any tolerance is an ordering channel
  # (a sub-tolerance misrecording could flip a tie
  # against the id tie-break and still certify).
  defp score_equal?(a, b) when is_number(a) and is_number(b), do: a == b

  defp score_equal?(_a, _b), do: false
end
