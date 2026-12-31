defmodule Vaos.Ledger.Epistemic.RevisionGraph do
  @moduledoc """
  EpiCompass-style revision graph and consistency views over a ledger
  (Proper & Whole item 30; the consistency pass is item 31's gate).

  Three computed views, all pure functions of a ledger state map (the
  shape returned by `Vaos.Ledger.Epistemic.Ledger.state/1`: a map with
  `:claims`, `:evidence` and `:attacks` collections keyed by id).
  Nothing is persisted and nothing is patched incrementally: every view
  is recomputed from the full entity set on each call — the label
  matrix is *refreshed by full replay*, never maintained as mutable
  state that could drift from the entities it describes.

  ## Label matrix

  `label_matrix/1` is the dense claim×evidence matrix: every claim row
  labels *every* evidence item in the ledger. An evidence item labels
  its own claim by its admitted `direction` (`:support` → `:supports`,
  `:contradict` → `:contradicts`, `:inconclusive` → `:inconclusive`)
  and every other claim `:unrelated`.

  ## Revision edges

  `revision_edges/1` replays each claim's history: its evidence and
  attacks, ordered by `created_at` (ties broken by id), are applied
  one at a time to an empty baseline, and the claim's derived status
  and *issue set* are recomputed after each step. Whenever either
  changes, an edge is emitted recording the trigger, the status
  transition, and — the EpiCompass point — what the revision **fixed**
  (issues present before, absent after) and what it **broke** (issues
  absent before, present after). The issue set is entity-grained:

  * `:no_evidence` — no evidence applied yet;
  * `{:contradicted_by, evidence_id}` — a live contradicting item;
  * `{:open_attack, attack_id}` — an open attack (attacks already
    resolved/dismissed in the current state never enter the set:
    replay is over the current entity set, so a closed attack's
    historical break is not reconstructible and is not invented).

  Replay weights are the admitted `strength * confidence` products
  with **no temporal decay**: replay is the logical history of the
  evidence set, not a re-enactment of what the metrics were on the
  day. Status derivation mirrors `Ledger`'s `derive_status/2`
  thresholds exactly, over these replay weights.

  ## Open directions

  `open_directions/1` is the computed register of unresolved
  directions, exposed for consumers such as
  `Vaos.Ledger.Epistemic.Policy` (which consumes it under its
  `open_directions: true` option). Kinds, per claim:

  * `:no_evidence` — no evidence at all;
  * `:open_attack` — open attacks stand (detail carries their ids);
  * `:high_disagreement` — support and contradiction are both live
    and disagreement (support/contra balance, as in `Ledger`
    metrics) is at least 0.5;
  * `:unresolved_contradiction` — contradiction is live alongside
    support but disagreement is below 0.5;
  * `:missing_counterevidence` — support exists but no contradicting
    or inconclusive item has ever challenged it.

  A claim whose evidence is purely contradicting (falsified-leaning)
  has no open direction: its direction is settled, downward.

  ## Consistency pass (item 31)

  `consistency_pass/2` is the full-ledger check the settle gate uses:
  the claim's label-matrix row must contain no `:contradicts` cell, no
  open attack may stand against it, the Dung grounded view
  (`Vaos.Ledger.Epistemic.GroundedSemantics`) must not label it
  `:out`, and its stored confidence must be in [0, 1] (the AGM
  consistency invariant of item 36). Any failure is reported as a
  list of reasons, never raised.
  """

  alias Vaos.Ledger.Epistemic.GroundedSemantics

  @type label :: :supports | :contradicts | :inconclusive | :unrelated

  @type issue :: :no_evidence | {:contradicted_by, binary()} | {:open_attack, binary()}

  @type revision_edge :: %{
          claim_id: binary(),
          seq: pos_integer(),
          trigger: {:evidence, binary()} | {:attack, binary()},
          from_status: atom(),
          to_status: atom(),
          fixed: [issue()],
          broke: [issue()]
        }

  @type direction :: %{claim_id: binary(), kind: atom(), detail: map()}

  @type block_reason ::
          :unresolved_contradiction
          | :grounded_out
          | :confidence_out_of_bounds
          | {:open_attack, binary()}

  @high_disagreement_threshold 0.5

  @doc """
  The dense claim×evidence label matrix for the ledger in `state`:
  `%{claim_id => %{evidence_id => label}}`. See the moduledoc for the
  label semantics. Recomputed from the full entity set on every call.
  """
  @spec label_matrix(map()) :: %{optional(binary()) => %{optional(binary()) => label()}}
  def label_matrix(state) do
    evidence = state |> collection(:evidence) |> Map.values()

    Map.new(collection(state, :claims), fn {claim_id, _claim} ->
      row =
        Map.new(evidence, fn ev ->
          label =
            if field(ev, :claim_id) == claim_id do
              direction_label(field(ev, :direction))
            else
              :unrelated
            end

          {field(ev, :id), label}
        end)

      {claim_id, row}
    end)
  end

  @doc """
  All revision edges for the ledger in `state`, computed by replaying
  each claim's evidence/attack history in ingestion order. Sorted by
  claim id, then by per-claim sequence number. See the moduledoc for
  the edge and issue semantics.
  """
  @spec revision_edges(map()) :: [revision_edge()]
  def revision_edges(state) do
    state
    |> collection(:claims)
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&claim_edges(state, &1))
  end

  @doc """
  The computed open-directions register for the ledger in `state`:
  a list of `%{claim_id:, kind:, detail:}` entries sorted by claim id
  then kind. See the moduledoc for the kinds.
  """
  @spec open_directions(map()) :: [direction()]
  def open_directions(state) do
    state
    |> collection(:claims)
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&claim_directions(state, &1))
    |> Enum.sort_by(&{&1.claim_id, &1.kind})
  end

  @doc """
  The item 31 consistency pass for one claim: `:ok` when the claim
  may settle, `{:blocked, [reason]}` when a full-ledger consistency
  check fails, and `{:error, :not_found}` for an unknown claim.
  """
  @spec consistency_pass(map(), binary()) ::
          :ok | {:blocked, [block_reason()]} | {:error, :not_found}
  def consistency_pass(state, claim_id) do
    case Map.get(collection(state, :claims), claim_id) do
      nil ->
        {:error, :not_found}

      claim ->
        reasons =
          []
          |> add_contradiction_reason(state, claim_id)
          |> add_open_attack_reasons(state, claim_id)
          |> add_grounded_reason(state, claim_id)
          |> add_confidence_reason(claim)

        if reasons == [], do: :ok, else: {:blocked, Enum.reverse(reasons)}
    end
  end

  # -- consistency pass pieces ------------------------------------------------

  defp add_contradiction_reason(reasons, state, claim_id) do
    row = state |> label_matrix() |> Map.get(claim_id, %{})

    if Enum.any?(row, fn {_ev_id, label} -> label == :contradicts end) do
      [:unresolved_contradiction | reasons]
    else
      reasons
    end
  end

  defp add_open_attack_reasons(reasons, state, claim_id) do
    state
    |> open_attacks_for(claim_id)
    |> Enum.reduce(reasons, fn attack, acc -> [{:open_attack, field(attack, :id)} | acc] end)
  end

  defp add_grounded_reason(reasons, state, claim_id) do
    labels =
      GroundedSemantics.label(
        state |> collection(:claims) |> Map.values(),
        state |> collection(:attacks) |> Map.values()
      )

    if Map.get(labels, claim_id) == :out, do: [:grounded_out | reasons], else: reasons
  end

  defp add_confidence_reason(reasons, claim) do
    confidence = field(claim, :confidence)

    if is_number(confidence) and confidence >= 0.0 and confidence <= 1.0 do
      reasons
    else
      [:confidence_out_of_bounds | reasons]
    end
  end

  # -- revision replay --------------------------------------------------------

  defp claim_edges(state, claim_id) do
    events =
      Enum.concat(
        Enum.map(evidence_for(state, claim_id), &{:evidence, &1}),
        Enum.map(attacks_for(state, claim_id), &{:attack, &1})
      )
      |> Enum.sort_by(fn {_kind, entity} -> {field(entity, :created_at), field(entity, :id)} end)

    baseline = %{
      status: :proposed,
      issues: MapSet.new([:no_evidence]),
      evidence: [],
      attacks: []
    }

    {_final, edges} =
      Enum.reduce(events, {baseline, []}, fn {kind, entity}, {prev, edges} ->
        evidence = if kind == :evidence, do: prev.evidence ++ [entity], else: prev.evidence
        attacks = if kind == :attack, do: prev.attacks ++ [entity], else: prev.attacks

        current = %{
          status: replay_status(evidence, attacks),
          issues: issue_set(evidence, attacks),
          evidence: evidence,
          attacks: attacks
        }

        if current.status == prev.status and MapSet.equal?(current.issues, prev.issues) do
          {current, edges}
        else
          edge = %{
            claim_id: claim_id,
            seq: length(edges) + 1,
            trigger: {kind, field(entity, :id)},
            from_status: prev.status,
            to_status: current.status,
            fixed: prev.issues |> MapSet.difference(current.issues) |> Enum.sort(),
            broke: current.issues |> MapSet.difference(prev.issues) |> Enum.sort()
          }

          {current, edges ++ [edge]}
        end
      end)

    edges
  end

  defp issue_set(evidence, attacks) do
    issues = MapSet.new()

    issues =
      if evidence == [], do: MapSet.put(issues, :no_evidence), else: issues

    issues =
      Enum.reduce(evidence, issues, fn ev, acc ->
        if field(ev, :direction) == :contradict do
          MapSet.put(acc, {:contradicted_by, field(ev, :id)})
        else
          acc
        end
      end)

    Enum.reduce(attacks, issues, fn attack, acc ->
      if field(attack, :status) == :open do
        MapSet.put(acc, {:open_attack, field(attack, :id)})
      else
        acc
      end
    end)
  end

  defp replay_status(evidence, attacks) do
    {support, contradict} =
      Enum.reduce(evidence, {0.0, 0.0}, fn ev, {sup, con} ->
        weight = weight(ev)

        case field(ev, :direction) do
          :support -> {sup + weight, con}
          :contradict -> {sup, con + weight}
          _ -> {sup, con}
        end
      end)

    open_attacks = Enum.filter(attacks, &(field(&1, :status) == :open))
    open_attack_load = Enum.sum(Enum.map(open_attacks, &(field(&1, :severity) || 0.0))) / 2.0

    cond do
      contradict >= max(0.7, support * 1.25) ->
        :falsified

      support >= max(0.7, contradict * 1.5) and open_attack_load < 0.25 ->
        :supported

      evidence != [] or open_attacks != [] ->
        if contradict > 0 or open_attacks != [], do: :contested, else: :active

      true ->
        :proposed
    end
  end

  # -- open directions --------------------------------------------------------

  defp claim_directions(state, claim_id) do
    evidence = evidence_for(state, claim_id)
    open_attacks = open_attacks_for(state, claim_id)

    {support, contradict, inconclusive} =
      Enum.reduce(evidence, {0.0, 0.0, 0.0}, fn ev, {sup, con, inc} ->
        weight = weight(ev)

        case field(ev, :direction) do
          :support -> {sup + weight, con, inc}
          :contradict -> {sup, con + weight, inc}
          _ -> {sup, con, inc + weight}
        end
      end)

    total = support + contradict + inconclusive

    disagreement =
      if total == 0.0, do: 0.0, else: 1.0 - abs(support - contradict) / total

    directions = []

    directions =
      if evidence == [] do
        [%{claim_id: claim_id, kind: :no_evidence, detail: %{}} | directions]
      else
        directions
      end

    directions =
      if open_attacks != [] do
        [
          %{
            claim_id: claim_id,
            kind: :open_attack,
            detail: %{attack_ids: open_attacks |> Enum.map(&field(&1, :id)) |> Enum.sort()}
          }
          | directions
        ]
      else
        directions
      end

    directions =
      cond do
        support > 0 and contradict > 0 and disagreement >= @high_disagreement_threshold ->
          [
            %{
              claim_id: claim_id,
              kind: :high_disagreement,
              detail: %{support_score: support, contradict_score: contradict}
            }
            | directions
          ]

        support > 0 and contradict > 0 ->
          [
            %{
              claim_id: claim_id,
              kind: :unresolved_contradiction,
              detail: %{support_score: support, contradict_score: contradict}
            }
            | directions
          ]

        support > 0 and contradict == 0 and inconclusive == 0 ->
          [
            %{claim_id: claim_id, kind: :missing_counterevidence, detail: %{}}
            | directions
          ]

        true ->
          directions
      end

    directions
  end

  # -- entity access ------------------------------------------------------------

  defp collection(state, key), do: Map.get(state, key, %{})

  defp evidence_for(state, claim_id) do
    state
    |> collection(:evidence)
    |> Map.values()
    |> Enum.filter(&(field(&1, :claim_id) == claim_id))
  end

  defp attacks_for(state, claim_id) do
    state
    |> collection(:attacks)
    |> Map.values()
    |> Enum.filter(&(field(&1, :claim_id) == claim_id))
  end

  defp open_attacks_for(state, claim_id) do
    state
    |> attacks_for(claim_id)
    |> Enum.filter(&(field(&1, :status) == :open))
  end

  defp weight(evidence) do
    (field(evidence, :strength) || 0.5) * (field(evidence, :confidence) || 0.5)
  end

  defp direction_label(:support), do: :supports
  defp direction_label("support"), do: :supports
  defp direction_label(:contradict), do: :contradicts
  defp direction_label("contradict"), do: :contradicts
  defp direction_label(_other), do: :inconclusive

  # Entities may be structs or plain maps (atom- or string-keyed).
  defp field(entity, key) do
    cond do
      is_map(entity) and Map.has_key?(entity, key) -> Map.get(entity, key)
      is_map(entity) -> Map.get(entity, Atom.to_string(key))
      true -> nil
    end
  end
end
