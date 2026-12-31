defmodule Vaos.Ledger.Export.Dot do
  @moduledoc """
  Claim-graph export as Graphviz DOT (Proper & Whole item 37).

  The export is a pure function of the given ledger state and returns
  a DOT source string: render it with any Graphviz tool, e.g.
  `dot -Tsvg`. Nodes are claims (boxes), evidence (ellipses),
  assumptions (notes), and attacks (diamonds). Edges:

  * evidence -> claim: `supports` (green), `contradicts` (red), or
    `inconclusive` (grey, dashed), by the evidence's direction;
  * assumption -> claim: dotted `assumed by` edge;
  * attack -> target: red edge labelled with the ASPIC+ attack kind
    (item 35). The target is the attack's `target_id` when it names an
    exported node, otherwise the claim the attack is anchored on.
    Resolved attacks are drawn grey — unlike the AIF export, a
    visualization should show the whole graph, history included.

  Node labels are the entity's statement/summary/text/description,
  truncated to 72 characters, with DOT-special characters escaped.
  Construction order is sorted by entity id, so the same state always
  exports byte-identically. Inputs may be
  `Vaos.Ledger.Epistemic.Models` structs, plain maps with atom keys,
  or plain maps with string keys (the persisted shape), as id-keyed
  maps (ledger state) or as lists — the same tolerance pattern as
  `Vaos.Ledger.Export.Aif`.
  """

  @max_label 72

  @doc """
  Export a ledger-state-shaped map — `:claims`, `:evidence`,
  `:attacks`, and `:assumptions` (atom or string keys), each an
  id-keyed map or a list — as a DOT digraph string.
  """
  @spec export(map()) :: String.t()
  def export(state) when is_map(state) do
    export(
      collection(state, :claims),
      collection(state, :evidence),
      collection(state, :attacks),
      collection(state, :assumptions)
    )
  end

  @doc """
  Export the given claims, evidence, attacks, and assumptions (lists
  or id-keyed maps) as a DOT digraph string.
  """
  @spec export(map() | list(), map() | list(), map() | list(), map() | list()) ::
          String.t()
  def export(claims, evidence, attacks, assumptions) do
    claims = entities(claims) |> Enum.sort_by(&field(&1, :id))
    evidence = entities(evidence) |> Enum.sort_by(&field(&1, :id))
    attacks = entities(attacks) |> Enum.sort_by(&field(&1, :id))
    assumptions = entities(assumptions) |> Enum.sort_by(&field(&1, :id))

    node_ids =
      MapSet.new(Enum.map(claims ++ evidence ++ attacks ++ assumptions, &field(&1, :id)))

    nodes =
      Enum.map(claims, &claim_node/1) ++
        Enum.map(evidence, &evidence_node/1) ++
        Enum.map(assumptions, &assumption_node/1) ++
        Enum.map(attacks, &attack_node/1)

    edges =
      evidence_edges(evidence, node_ids) ++
        assumption_edges(assumptions, node_ids) ++
        attack_edges(attacks, node_ids)

    body =
      (["rankdir=\"LR\";", "node [fontname=\"Helvetica\"];"] ++ nodes ++ edges)
      |> Enum.map_join("\n", &("  " <> &1))

    "digraph vaos_claim_graph {\n#{body}\n}\n"
  end

  # -- nodes --------------------------------------------------------------------

  defp claim_node(c) do
    label = text_for(c, [:statement, :title]) || field(c, :id)
    status = c |> field(:status) |> to_string()

    ~s|"#{field(c, :id)}" [label="#{escape(label)} (#{escape(status)})", shape=box, style=filled, fillcolor="#dbeafe"];|
  end

  defp evidence_node(e) do
    label = text_for(e, [:summary, :source_ref]) || field(e, :id)

    ~s("#{field(e, :id)}" [label="#{escape(label)}", shape=ellipse, style=filled, fillcolor="#dcfce7"];)
  end

  defp assumption_node(a) do
    label = text_for(a, [:text, :rationale]) || field(a, :id)

    ~s("#{field(a, :id)}" [label="#{escape(label)}", shape=note, style=filled, fillcolor="#fef9c3"];)
  end

  defp attack_node(atk) do
    label = text_for(atk, [:description]) || field(atk, :id)
    kind = atk |> field(:attack_kind) |> to_string()
    resolved = field(atk, :status) not in [:open, "open", nil]
    color = if resolved, do: "#e5e7eb", else: "#fecaca"

    ~s|"#{field(atk, :id)}" [label="#{escape(label)} (#{escape(kind)})", shape=diamond, style=filled, fillcolor="#{color}"];|
  end

  # -- edges ----------------------------------------------------------------------

  defp evidence_edges(evidence, node_ids) do
    Enum.flat_map(evidence, fn e ->
      claim_id = field(e, :claim_id)

      if MapSet.member?(node_ids, claim_id) do
        {label, attrs} =
          case direction(e) do
            :support -> {"supports", ~s(color="#16a34a")}
            :contradict -> {"contradicts", ~s(color="#dc2626")}
            :inconclusive -> {"inconclusive", ~s(color="#9ca3af", style=dashed)}
          end

        [~s("#{field(e, :id)}" -> "#{claim_id}" [label="#{label}", #{attrs}];)]
      else
        []
      end
    end)
  end

  defp assumption_edges(assumptions, node_ids) do
    Enum.flat_map(assumptions, fn a ->
      claim_id = field(a, :claim_id)

      if MapSet.member?(node_ids, claim_id) do
        [~s("#{field(a, :id)}" -> "#{claim_id}" [label="assumed by", style=dotted];)]
      else
        []
      end
    end)
  end

  defp attack_edges(attacks, node_ids) do
    Enum.flat_map(attacks, fn atk ->
      target = field(atk, :target_id)
      target = if MapSet.member?(node_ids, target), do: target, else: field(atk, :claim_id)
      kind = atk |> field(:attack_kind) |> to_string()
      resolved = field(atk, :status) not in [:open, "open", nil]
      color = if resolved, do: "#9ca3af", else: "#dc2626"

      if MapSet.member?(node_ids, target) do
        [~s("#{field(atk, :id)}" -> "#{target}" [label="#{escape(kind)}", color="#{color}"];)]
      else
        []
      end
    end)
  end

  # -- helpers ----------------------------------------------------------------------

  defp direction(e) do
    case field(e, :direction) do
      d when d in [:support, "support", :supports, "supports"] -> :support
      d when d in [:contradict, "contradict", :contradicts, "contradicts"] -> :contradict
      _ -> :inconclusive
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

  defp escape(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("\n", "\\n")
    |> truncate()
  end

  defp truncate(text) when byte_size(text) <= @max_label, do: text
  defp truncate(text), do: String.slice(text, 0, @max_label - 1) <> "…"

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

  defp field(%{__struct__: _} = struct, key), do: Map.get(struct, key)

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  defp field(_, _), do: nil
end
