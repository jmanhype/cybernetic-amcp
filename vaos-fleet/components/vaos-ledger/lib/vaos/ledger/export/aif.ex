defmodule Vaos.Ledger.Export.Aif do
  @moduledoc """
  AIF (Argument Interchange Format) export of the ledger's claim /
  evidence / attack graph (Proper & Whole item 33).

  The export is a pure function of the given ledger state: nothing is
  read from or written to the running ledger, and the result is a plain
  string-keyed map that `Jason.encode!/1` accepts directly, shaped after
  the AIFdb JSON format — a `"nodes"` list, an `"edges"` list, and
  (empty) `"locutions"` / `"participants"` lists.

  ## Mapping

  Following the AIF core ontology, propositions are **I-nodes**
  (information nodes) and every relation between them is mediated by an
  **S-node** (scheme node); there are no direct I-node -> I-node edges.

  | Ledger entity | AIF nodes | Scheme |
  |---|---|---|
  | Claim | I-node (the statement) | — |
  | Evidence, direction `:support` | I-node (the summary) + RA-node | `Default Inference` |
  | Evidence, direction `:contradict` | I-node + CA-node | `Default Conflict` |
  | Evidence, direction `:inconclusive` | I-node only | — |
  | Assumption | I-node (the text) + PA-node | `Default Preference` |
  | Attack (open only) | I-node (the description) + CA-node | refined by `attack_kind` |

  Edges run premise -> S-node -> conclusion/conflicted node:

  * support: evidence I-node -> RA-node -> claim I-node;
  * contradiction: evidence I-node -> CA-node -> claim I-node;
  * assumption: assumption I-node -> PA-node -> claim I-node;
  * attack: attack I-node -> CA-node -> conflicted node (below).

  Attack scheme typing comes from item 35's ASPIC+ `attack_kind`: the
  CA-node's scheme is `Undermine`, `Rebut`, or `Undercut` according to
  the kind (a missing or unknown kind defaults to `Rebut`, mirroring
  `Vaos.Ledger.Epistemic.Models.Attack`). The conflicted node is
  resolved as follows:

  * if `target_id` names an exported I-node (a claim, an evidence item,
    or an assumption), that node — this covers the canonical cases:
    rebut -> the target claim, undermine -> the target evidence
    premise, undercut -> the target assumption;
  * otherwise, an `:undercut` attack targets the inference itself, so
    its CA-node points at each RA-node mediating support for the
    attacked claim (one CA-node per RA-node);
  * otherwise, the claim I-node the attack is anchored on
    (`Attack.claim_id`).

  Node ids are deterministic functions of the source entity ids: an
  entity's I-node keeps the entity's own id, and scheme nodes suffix it
  (`"<evidence id>:ra"`, `"<evidence id>:ca"`, `"<assumption id>:pa"`,
  `"<attack id>:ca"`; a fanned-out undercut CA-node appends the target
  RA-node's id as a further suffix). Edge ids are assigned sequentially
  (`"e1"`, `"e2"`, ...) over a deterministic construction order, so the
  same state always exports byte-identically.

  Inputs may be `Vaos.Ledger.Epistemic.Models` structs, plain maps with
  atom keys, or plain maps with string keys (the persisted shape), as
  id-keyed maps (ledger state) or as lists.

  ## Documented simplifications

  * **Only open attacks are exported.** A resolved attack is history,
    not a live conflict; this mirrors
    `Vaos.Ledger.Epistemic.GroundedSemantics`, which likewise counts
    only open attacks. An attack that resolves to no conflicted node in
    the input is skipped entirely.
  * **Assumptions as PA-nodes.** The ledger records no pairwise
    preference data; an assumption is a premise its claim presupposes.
    The PA-node therefore records the assumption in the preferred
    position — the claim stands as stated while the assumption is
    accepted — rather than a preference between two arguments.
  * **Contradicting evidence** carries no finer conflict typing in the
    ledger, so its CA-node uses the generic `Default Conflict` scheme;
    only attacks get ASPIC+-refined schemes.
  * **Attack authorship is not represented.** The conflicting element
    of a CA relation is the attack's own description I-node, even when
    the attack is anchored on one claim and targets another; AIF
    conflict applications connect content nodes, and the ledger does
    not model the attacking claim as separate propositional content.
  * **No `schemeID`, locutions, or participants.** `schemeID` values
    are AIFdb-registry specific and are omitted (the scheme *name* is
    carried in both `"text"` and `"scheme"`); the ledger has no
    dialogue data, so `"locutions"` and `"participants"` are empty
    (per-entity `actor_id`s are not exported).
  * **Dangling references never produce edges.** Evidence or an
    assumption pointing at a claim absent from the input is exported as
    a bare I-node with no scheme node.
  """

  alias Vaos.Ledger.Epistemic.Models

  @support_scheme "Default Inference"
  @conflict_scheme "Default Conflict"
  @preference_scheme "Default Preference"

  @attack_schemes %{
    undermine: "Undermine",
    rebut: "Rebut",
    undercut: "Undercut"
  }

  @doc """
  Export a ledger-state-shaped map — `:claims`, `:evidence`,
  `:attacks`, and `:assumptions` (atom or string keys), each an
  id-keyed map or a list — as an AIF graph map.
  """
  @spec export(map()) :: map()
  def export(state) when is_map(state) do
    export(
      collection(state, :claims),
      collection(state, :evidence),
      collection(state, :attacks),
      collection(state, :assumptions)
    )
  end

  @doc """
  Export the given claims, evidence, attacks, and assumptions (lists,
  or id-keyed maps) as an AIF graph map.
  """
  @spec export(map() | list(), map() | list(), map() | list(), map() | list()) :: map()
  def export(claims, evidence, attacks, assumptions) do
    claims = entities(claims)
    evidence = entities(evidence)
    attacks = entities(attacks)
    assumptions = entities(assumptions)

    claim_ids = MapSet.new(claims, &field(&1, :id))

    {evidence_nodes, evidence_edges, support_ras} =
      build_evidence(evidence, claim_ids)

    {assumption_nodes, assumption_edges} =
      build_assumptions(assumptions, claims, claim_ids)

    i_ids =
      MapSet.new(
        Enum.map(claims ++ evidence ++ assumptions, &field(&1, :id)),
        & &1
      )

    {attack_nodes, attack_edges} =
      build_attacks(attacks, claim_ids, i_ids, support_ras)

    claim_nodes =
      Enum.map(claims, fn c ->
        i_node(field(c, :id), text_for(c, [:statement, :title]))
      end)

    nodes =
      (claim_nodes ++ evidence_nodes ++ assumption_nodes ++ attack_nodes)
      |> Enum.uniq_by(& &1["nodeID"])
      |> Enum.sort_by(& &1["nodeID"])

    edges =
      (evidence_edges ++ assumption_edges ++ attack_edges)
      |> Enum.uniq()
      |> Enum.with_index(1)
      |> Enum.map(fn {{from, to}, n} ->
        %{"edgeID" => "e#{n}", "fromID" => from, "toID" => to}
      end)

    %{
      "nodes" => nodes,
      "edges" => edges,
      "locutions" => [],
      "participants" => []
    }
  end

  # -- evidence -------------------------------------------------------------

  # Returns {nodes, edges, %{claim_id => [ra_node_id]}}; the RA index is
  # what untargeted undercut attacks point at.
  defp build_evidence(evidence, claim_ids) do
    {nodes, edges, ras} =
      evidence
      |> Enum.sort_by(&field(&1, :id))
      |> Enum.reduce({[], [], %{}}, fn e, {nodes, edges, ras} ->
        id = field(e, :id)
        node = i_node(id, text_for(e, [:summary, :source_ref]))
        claim_id = field(e, :claim_id)

        if MapSet.member?(claim_ids, claim_id) do
          case direction(e) do
            :support ->
              ra = "#{id}:ra"

              {[s_node(ra, "RA", @support_scheme), node | nodes],
               [{ra, claim_id}, {id, ra} | edges], Map.update(ras, claim_id, [ra], &[ra | &1])}

            :contradict ->
              ca = "#{id}:ca"

              {[s_node(ca, "CA", @conflict_scheme), node | nodes],
               [{ca, claim_id}, {id, ca} | edges], ras}

            :inconclusive ->
              {[node | nodes], edges, ras}
          end
        else
          {[node | nodes], edges, ras}
        end
      end)

    {Enum.reverse(nodes), Enum.reverse(edges),
     Map.new(ras, fn {k, v} -> {k, Enum.reverse(v)} end)}
  end

  # -- assumptions ------------------------------------------------------------

  defp build_assumptions(assumptions, claims, claim_ids) do
    # Fallback link: a claim's assumption_ids, for assumptions whose own
    # claim_id is absent. The assumption's own claim_id wins.
    reverse =
      for c <- claims,
          aid <- field(c, :assumption_ids) || [],
          into: %{},
          do: {aid, field(c, :id)}

    {nodes, edges} =
      assumptions
      |> Enum.sort_by(&field(&1, :id))
      |> Enum.reduce({[], []}, fn a, {nodes, edges} ->
        id = field(a, :id)
        node = i_node(id, text_for(a, [:text, :rationale]))
        claim_id = field(a, :claim_id) || Map.get(reverse, id)

        if MapSet.member?(claim_ids, claim_id) do
          pa = "#{id}:pa"

          {[s_node(pa, "PA", @preference_scheme), node | nodes],
           [{pa, claim_id}, {id, pa} | edges]}
        else
          {[node | nodes], edges}
        end
      end)

    {Enum.reverse(nodes), Enum.reverse(edges)}
  end

  # -- attacks ----------------------------------------------------------------

  defp build_attacks(attacks, claim_ids, i_ids, support_ras) do
    {nodes, edges} =
      attacks
      |> Enum.filter(&open?/1)
      |> Enum.sort_by(&field(&1, :id))
      |> Enum.reduce({[], []}, fn atk, {nodes, edges} ->
        case conflicted_nodes(atk, claim_ids, i_ids, support_ras) do
          [] ->
            {nodes, edges}

          targets ->
            id = field(atk, :id)
            node = i_node(id, text_for(atk, [:description]))
            scheme = @attack_schemes[attack_kind(atk)]

            {cas, ca_edges} =
              Enum.reduce(targets, {[], []}, fn target, {cas, es} ->
                ca =
                  if length(targets) == 1,
                    do: "#{id}:ca",
                    else: "#{id}:ca:#{target}"

                {[s_node(ca, "CA", scheme) | cas], [{ca, target}, {id, ca} | es]}
              end)

            {cas ++ [node | nodes], ca_edges ++ edges}
        end
      end)

    {Enum.reverse(nodes), Enum.reverse(edges)}
  end

  # The node(s) an attack conflicts with; [] when nothing in the input
  # can be conflicted (the attack is then skipped).
  defp conflicted_nodes(atk, claim_ids, i_ids, support_ras) do
    target_id = field(atk, :target_id)
    claim_id = field(atk, :claim_id)

    cond do
      is_binary(target_id) and MapSet.member?(i_ids, target_id) ->
        [target_id]

      attack_kind(atk) == :undercut and Map.has_key?(support_ras, claim_id) ->
        Map.fetch!(support_ras, claim_id)

      MapSet.member?(claim_ids, claim_id) ->
        [claim_id]

      true ->
        []
    end
  end

  # -- node constructors --------------------------------------------------------

  defp i_node(id, text), do: %{"nodeID" => id, "text" => text || id, "type" => "I"}

  defp s_node(id, type, scheme),
    do: %{"nodeID" => id, "text" => scheme, "type" => type, "scheme" => scheme}

  # -- normalization ------------------------------------------------------------

  # The ledger's canonical atoms are :support / :contradict /
  # :inconclusive; the plural spellings are accepted too.
  defp direction(e) do
    case field(e, :direction) do
      d when d in [:support, "support", :supports, "supports"] -> :support
      d when d in [:contradict, "contradict", :contradicts, "contradicts"] -> :contradict
      _ -> :inconclusive
    end
  end

  defp attack_kind(atk) do
    case field(atk, :attack_kind) do
      k when k in [:undermine, "undermine"] -> :undermine
      k when k in [:undercut, "undercut"] -> :undercut
      _ -> :rebut
    end
  end

  defp open?(attack) do
    case field(attack, :status) do
      nil -> true
      :open -> true
      "open" -> true
      _ -> false
    end
  end

  defp text_for(entity, keys) do
    Enum.find_value(keys, fn k ->
      case field(entity, k) do
        v when is_binary(v) and v != "" -> v
        _ -> nil
      end
    end)
  end

  defp collection(state, key) do
    case field(state, key) do
      nil -> []
      %{} = map -> map
      list when is_list(list) -> list
    end
  end

  defp entities(nil), do: []
  defp entities(%{} = map), do: Map.values(map)
  defp entities(list) when is_list(list), do: list

  # -- field access over structs / atom-keyed / string-keyed maps ---------------

  defp field(%Models.Attack{} = attack, key), do: Map.get(attack, key)
  defp field(%{__struct__: _} = struct, key), do: Map.get(struct, key)

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  defp field(_, _), do: nil
end
