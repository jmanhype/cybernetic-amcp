defmodule Cybernetic.Goldrush.ScoringAudit do
  @moduledoc """
  GoldRush signal scoring, audited (B3 UNI-x49v, Leg BO
  2026-12-21): the scoring layer the origination path's
  ranked signals rest on. Candidates arrive carrying
  per-rule scoring contributions — the GoldRush Engine's
  verdict shape (rule id, pain intensity, and the window
  statistics the intensity was scaled from) — and leave
  as ranked, origination-shaped signals, but only after
  every scoring decision is durably appended to the
  fleet audit chain.

  ## Why this exists

  UNI-g647's origination path (Leg BJ) records each
  origination decision, and the score arrives inside that
  record — but the score itself was computed elsewhere
  and its provenance was not audited: nothing in the
  chain showed WHICH rules scored a signal, from WHAT
  inputs, or how the ranking followed. UNI-x49v's exit
  is "Ranked work, audited"; its named gap is exactly
  this: audit-log records for scores/ranking decisions
  on the origination path, plus independent read-back
  (`Cybernetic.Goldrush.ScoringReadback`).

  ## Scoring rule

  A candidate's final score is the MAXIMUM intensity
  across its rule contributions (0.0 when no rule scored
  it). This is the fleet's algedonic posture, not an
  average: intensities are already on the Engine's
  0..1 pain scale, transition gating emits on the rule
  that fires, and the Pipeline funnel caps rather than
  sums — averaging would let many weak rules out-shout
  one strong one and would double-count correlated
  windows. Ranking follows the origination walk's own
  discipline exactly: final score descending, signal id
  ascending, then signal version ascending as the final
  tie-break (Leg BR: scorer, walk, and read-back share
  this one total order, so same-id / different-version
  ties are fully ordered rather than sort-stable), so
  the ranking this module certifies is the ranking
  `Cybernetic.Goldrush.Origination` will walk. (The
  tie-break keys agree because candidates require
  binary ids, for which the SeenSet key IS the id —
  the same value Origination's rank key reads. The
  ranked output also carries the scored version
  explicitly, so the walk's identity derivations
  reproduce the scored identity+version exactly.)

  ## Audit

  One `:goldrush_scoring_decision` record per candidate
  is appended through `Cybernetic.Audit.Log.record_sync/3`
  BEFORE any ranked output returns. Batch ids are
  SINGLE-USE — retrying a failed batch takes a fresh
  id, because the read-back treats a batch's records as
  one complete account. Each record carries: rule id, signal
  identity (the SeenSet's own key/version derivations),
  the score components (each rule's intensity and its
  bounded numeric window inputs), the final score, the
  rank outcome, and the candidate's cost (Leg BR: cost
  drives the walk's ceiling decisions downstream, so
  it is recorded here and cross-checked by the
  read-back against the walk's decision records; a
  refused candidate records its cost only when the
  cost itself was a well-formed positive integer).
  Every record carries the batch id,
  the batch's candidate count, and its ranked count, so
  a read-back over the chain alone can prove the batch
  complete — a missing record is a detectable gap, not
  a silent skip (see ScoringReadback).

  Payloads are bounded by construction: at most
  #{16} contributions per candidate, at most #{16}
  component fields per contribution, numeric component
  values only — integers capped at 2^53, the largest
  integer JSON holds exactly, since an unbounded Elixir
  integer could encode arbitrary bytes — component keys
  and rule ids restricted to short `[a-z0-9_]` patterns
  (a key is a statistic's name, never a text channel),
  signal ids, signal versions, and batch ids all
  length-capped. A refused
  candidate whose id or version exceeds its cap is
  recorded by SHA-256 hash, never by the raw value —
  unvalidated content is never recorded at any size.
  No title, body, or other sender content is recorded —
  components are the rules' numeric window statistics,
  never event content.

  ## Fail-closed

  Scoring that cannot record does not proceed: if any
  record cannot be made durable, the call returns
  `{:error, :audit_unavailable}` and NO ranked signals
  are returned, so the origination path has nothing
  unaudited to act on (the Origination module's own
  discipline, mirrored). Records already landed stand
  in the chain; the error names the failure, it does
  not rewrite them. A candidate whose contributions
  are malformed is refused per-candidate
  (`outcome: :refused`, `reason: :invalid_scoring_input`,
  no rank, no final score) and excluded from the ranked
  output — its refusal is audited like every decision,
  and the batch's remaining candidates still rank. A
  candidate whose identity+version already appeared in
  the same batch is likewise refused
  (`reason: :duplicate_signal`): one batch scores one
  signal once, so the chain's per-batch records key
  unambiguously on identity+version.

  ## What this is not

  - Not the Engine: this module does not evaluate rules
    or consume telemetry. Feeding live Engine verdicts
    in as contributions is the deploy/exercise leg's
    wiring, as with g647's build-then-deploy sequence.
  - Not origination: it creates no work and admits
    nothing; it produces ranked signals and audit
    records, and `Origination.originate/2` remains the
    only decision walk that consumes them.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Workloads.SDLC.SeenSet

  @max_contributions 16
  @max_components 16
  @max_id_bytes 256
  @max_version_bytes 256
  @max_batch_id_bytes 128
  @component_key_pattern ~r/^[a-z0-9_]{1,32}$/
  @rule_pattern ~r/^[a-z0-9_]{1,64}$/

  # Component values: floats are bounded by their
  # representation; integers are capped at 2^53, the
  # largest integer JSON holds exactly. An unbounded
  # Elixir integer could encode arbitrary bytes — a
  # value is a statistic, not a channel.
  @max_component_integer 9_007_199_254_740_992

  @type contribution :: %{
          required(:rule) => binary(),
          required(:intensity) => number(),
          required(:components) => %{optional(atom() | binary()) => number()}
        }

  @type candidate :: %{
          required(:id) => binary(),
          required(:cost) => pos_integer(),
          required(:contributions) => [contribution()],
          optional(atom()) => term()
        }

  @type scored :: %{
          signal_id: binary(),
          signal_version: binary(),
          rank: pos_integer(),
          final_score: float(),
          cost: pos_integer(),
          contributions: [map()]
        }

  @type refused :: %{
          signal_id: binary() | nil,
          signal_version: binary() | nil,
          signal_id_sha256: binary() | nil,
          signal_version_sha256: binary() | nil,
          cost: pos_integer() | nil,
          reason: :invalid_scoring_input | :duplicate_signal
        }

  @type result :: %{
          batch_id: binary(),
          ranked: [map()],
          scores: [scored()],
          refused: [refused()]
        }

  @doc """
  Score and rank a batch of candidates, auditing every
  scoring decision before returning. Returns
  `{:ok, result}` where `result.ranked` is the
  origination-shaped signal list (`%{id, score, cost}`,
  plus `:version` when the candidate carried one) in
  rank order and `result.scores` carries the full scored
  detail per ranked candidate; `{:error,
  :audit_unavailable}` when a scoring record could not
  be made durable (no ranked output is returned); or
  `{:error, :invalid_context}` when the batch id is not
  a non-empty binary or the candidates are not a list
  (nothing is recorded — there is no batch to audit
  against).
  """
  @spec score_and_rank([candidate()], %{required(:batch_id) => binary()}) ::
          {:ok, result()} | {:error, :audit_unavailable | :invalid_context}
  def score_and_rank(candidates, %{batch_id: batch_id})
      when is_list(candidates) and is_binary(batch_id) and batch_id != "" and
             byte_size(batch_id) <= @max_batch_id_bytes do
    evaluated = evaluate_batch(candidates)

    # Rank discipline, identical to the origination
    # walk's: final score descending, signal id
    # ascending, then signal version ascending as the
    # final tie-break (Leg BR: the total order is shared
    # by scorer, walk, and read-back, so same-id /
    # different-version ties are fully ordered rather
    # than sort-stable).
    ranked =
      evaluated
      |> Enum.filter(fn
        {:scored, _candidate, _final, _contribs} -> true
        _other -> false
      end)
      |> Enum.sort_by(fn {:scored, candidate, final, _contribs} ->
        {-final, SeenSet.key(candidate), SeenSet.version(candidate)}
      end)
      |> Enum.with_index(1)

    ranked_count = length(ranked)

    scores =
      Enum.map(ranked, fn {{:scored, candidate, final, contribs}, rank} ->
        %{
          signal_id: SeenSet.key(candidate),
          signal_version: SeenSet.version(candidate),
          rank: rank,
          final_score: final,
          cost: candidate.cost,
          contributions: contribs
        }
      end)

    refused =
      evaluated
      |> Enum.filter(fn
        {:refused, _candidate, _reason} -> true
        _other -> false
      end)
      |> Enum.map(fn {:refused, candidate, reason} ->
        {id, id_sha} = if is_map(candidate), do: recorded_id(candidate), else: {nil, nil}
        {version, version_sha} = if is_map(candidate), do: recorded_version(candidate), else: {nil, nil}

        %{
          signal_id: id,
          signal_version: version,
          signal_id_sha256: id_sha,
          signal_version_sha256: version_sha,
          cost: recorded_cost(candidate),
          reason: reason
        }
      end)

    records =
      Enum.map(scores, fn score ->
        %{
          batch_id: batch_id,
          signal_id: score.signal_id,
          signal_version: score.signal_version,
          outcome: :scored,
          reason: nil,
          rank: score.rank,
          final_score: score.final_score,
          cost: score.cost,
          contributions: score.contributions,
          candidate_count: length(candidates),
          ranked_count: ranked_count
        }
      end) ++
        Enum.map(refused, fn refusal ->
          %{
            batch_id: batch_id,
            signal_id: refusal.signal_id,
            signal_version: refusal.signal_version,
            signal_id_sha256: refusal.signal_id_sha256,
            signal_version_sha256: refusal.signal_version_sha256,
            outcome: :refused,
            reason: refusal.reason,
            rank: nil,
            final_score: nil,
            cost: refusal.cost,
            contributions: [],
            candidate_count: length(candidates),
            ranked_count: ranked_count
          }
        end)

    case record_all(records) do
      :ok ->
        {:ok,
         %{
           batch_id: batch_id,
           ranked:
             Enum.map(ranked, fn {{:scored, candidate, final, _contribs}, _rank} ->
               # The ranked signal carries the SCORED
               # version explicitly, always: the walk's
               # SeenSet derivations then reproduce the
               # scored identity exactly, even when the
               # version was computed from candidate
               # fields the ranked output does not carry.
               %{
                 id: candidate.id,
                 score: final,
                 cost: candidate.cost,
                 version: SeenSet.version(candidate)
               }
             end),
           scores: scores,
           refused: refused
         }}

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  def score_and_rank(_candidates, _context), do: {:error, :invalid_context}

  # ----------------------------------------------------------------
  # Evaluation
  # ----------------------------------------------------------------

  # A candidate evaluates to {:scored, candidate, final,
  # normalized_contributions} or {:refused, candidate,
  # reason}. Normalization converts component keys to
  # strings and keeps only validated numeric values, so
  # what is recorded is exactly what was scored.
  #
  # Batch evaluation also enforces one scoring per
  # identity+version: a later candidate whose SeenSet
  # key+version an earlier SCORED candidate already
  # claimed is refused as a duplicate (an earlier
  # REFUSED candidate claims nothing — its would-be
  # identity was never scored).
  defp evaluate_batch(candidates) do
    {evaluated, _claimed} =
      Enum.map_reduce(candidates, MapSet.new(), fn candidate, claimed ->
        case evaluate(candidate) do
          {:scored, candidate, _final, _contribs} = entry ->
            identity = {SeenSet.key(candidate), SeenSet.version(candidate)}

            if MapSet.member?(claimed, identity) do
              {{:refused, candidate, :duplicate_signal}, claimed}
            else
              {entry, MapSet.put(claimed, identity)}
            end

          {:refused, _candidate, _reason} = entry ->
            {entry, claimed}
        end
      end)

    evaluated
  end

  defp evaluate(candidate) when is_map(candidate) do
    with {:ok, contribs} <- validate_contributions(Map.get(candidate, :contributions)),
         :ok <- validate_candidate(candidate) do
      final =
        case contribs do
          [] -> 0.0
          _ -> contribs |> Enum.map(& &1.intensity) |> Enum.max() |> to_float()
        end

      {:scored, candidate, final, Enum.map(contribs, &normalize/1)}
    else
      :error -> {:refused, candidate, :invalid_scoring_input}
    end
  end

  defp evaluate(other), do: {:refused, other, :invalid_scoring_input}

  defp validate_candidate(%{} = candidate) do
    id = Map.get(candidate, :id)
    cost = Map.get(candidate, :cost)
    version = Map.get(candidate, :version)

    # The value actually recorded is the DERIVED version
    # (`SeenSet.version/1` — an explicit version or a
    # hash over the candidate's salient fields), so the
    # derived value is validated too, not only the
    # literal key.
    if is_binary(id) and id != "" and byte_size(id) <= @max_id_bytes and
         is_integer(cost) and cost > 0 and
         (version == nil or (is_binary(version) and byte_size(version) <= @max_version_bytes)) and
         bounded_version?(derived_version(candidate)) do
      :ok
    else
      :error
    end
  end

  defp validate_candidate(_other), do: :error

  defp bounded_version?(nil), do: true
  defp bounded_version?(v) when is_binary(v), do: byte_size(v) <= @max_version_bytes
  defp bounded_version?(_other), do: false

  # `SeenSet.version/1` reads the candidate through
  # Access, which structs do not support: a candidate
  # whose shape makes the derivation raise is refused
  # per candidate, never a crash of the batch.
  defp derived_version(candidate) do
    SeenSet.version(candidate)
  rescue
    _error -> :unavailable
  end

  defp validate_contributions(contribs) when is_list(contribs) do
    if length(contribs) <= @max_contributions and
         Enum.all?(contribs, &valid_contribution?/1) do
      {:ok, contribs}
    else
      :error
    end
  end

  defp validate_contributions(_other), do: :error

  defp valid_contribution?(%{} = contrib) do
    rule = Map.get(contrib, :rule)
    intensity = Map.get(contrib, :intensity)
    components = Map.get(contrib, :components)

    is_binary(rule) and Regex.match?(@rule_pattern, rule) and
      is_number(intensity) and intensity >= 0 and intensity <= 1 and
      is_map(components) and map_size(components) <= @max_components and
      Enum.all?(components, fn {key, value} ->
        bounded_number?(value) and
          ((is_atom(key) or is_binary(key)) and
             Regex.match?(@component_key_pattern, to_string(key)))
      end)
  end

  defp valid_contribution?(_other), do: false

  defp bounded_number?(value) when is_float(value), do: true
  defp bounded_number?(value) when is_integer(value), do: abs(value) <= @max_component_integer
  defp bounded_number?(_other), do: false

  defp normalize(contrib) do
    %{
      rule: contrib.rule,
      intensity: contrib.intensity * 1.0,
      components:
        Map.new(contrib.components, fn {key, value} -> {to_string(key), value} end)
    }
  end

  defp to_float(value) when is_integer(value), do: value * 1.0
  defp to_float(value) when is_float(value), do: value

  # The identity recorded on a REFUSED candidate's
  # record: the raw value only when it fits its cap —
  # an over-cap value is recorded by SHA-256 hash
  # instead, so unvalidated content never reaches the
  # chain at any size. Returns {value | nil, sha | nil}.
  defp recorded_id(candidate) do
    case Map.get(candidate, :id) do
      id when is_binary(id) and byte_size(id) <= @max_id_bytes -> {id, nil}
      id when is_binary(id) -> {nil, sha256_hex(id)}
      _other -> {nil, nil}
    end
  end

  # The version handled here is the DERIVED one
  # (`SeenSet.version/1`) — the same value a scored
  # record would carry — so the refused path applies
  # the cap to what would actually be recorded.
  defp recorded_version(candidate) do
    case derived_version(candidate) do
      version when is_binary(version) and byte_size(version) <= @max_version_bytes ->
        {version, nil}

      version when is_binary(version) ->
        {nil, sha256_hex(version)}

      _other ->
        {nil, nil}
    end
  end

  defp sha256_hex(value) do
    :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
  end

  # The cost recorded on a REFUSED candidate's record:
  # the candidate's own cost when it is a well-formed
  # positive integer, else nil — cost drives the walk's
  # ceiling decisions downstream, so the read-back
  # cross-checks it (Leg BR), and a malformed cost is
  # recorded as absent, never as a usable number.
  defp recorded_cost(candidate) when is_map(candidate) do
    case Map.get(candidate, :cost) do
      cost when is_integer(cost) and cost > 0 -> cost
      _other -> nil
    end
  end

  defp recorded_cost(_other), do: nil

  # ----------------------------------------------------------------
  # Audit
  # ----------------------------------------------------------------

  defp record_all(records) do
    Enum.reduce_while(records, :ok, fn record, :ok ->
      case safe_record_sync(record) do
        {:ok, _seq} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # Same posture as Origination's: an audit-process exit
  # mid-call is an unavailable audit, reported as such —
  # the scoring is not claimed. `record_sync/3`'s own
  # `:timeout_may_have_landed` is likewise
  # unavailable-for-claiming: no ranked output is built
  # over a record whose landing is unknown.
  defp safe_record_sync(payload) do
    Log.record_sync(:goldrush_scoring_decision, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end
end
