defmodule Vaos.Ledger.Export.Prov do
  @moduledoc """
  W3C PROV-JSON export of the ledger's claims, evidence, revisions,
  and actors (Proper & Whole item 32).

  The export is a pure function of the given ledger state: nothing is
  read from or written to the running ledger, and the result is a plain
  string-keyed map that `Jason.encode!/1` accepts directly and that
  conforms to the PROV-JSON serialization of the PROV data model
  (https://www.w3.org/TR/prov-json/): a `"prefix"` map plus `"entity"`,
  `"activity"`, and `"agent"` maps and the relation maps
  `"wasDerivedFrom"`, `"wasGeneratedBy"`, `"wasAttributedTo"`,
  `"used"`, `"wasAssociatedWith"`, and `"wasInfluencedBy"`. Attribute
  values use the PROV-JSON `{"$", "type"}` encoding.

  ## Mapping

  | Ledger entity | PROV element |
  |---|---|
  | Claim | entity, type `vaos:Claim` |
  | Evidence | entity, type `vaos:Evidence` |
  | Assumption | entity, type `vaos:Assumption` |
  | Attack | entity, type `vaos:Attack` (all attacks, open and resolved — provenance is history) |
  | Evidence recording | activity `vaos:record-<evidence id>`, type `vaos:EvidenceRecording` |
  | DecisionRecord | activity, type `vaos:Decision` |
  | ExecutionRecord | activity, type `vaos:Execution` |
  | `actor_id` / decision `executor` | agent, type `prov:Agent` |

  Relations:

  * a claim `wasDerivedFrom` each of its evidence items and
    assumptions (the claim's standing derives from both);
  * an evidence entity `wasGeneratedBy` its recording activity, which
    `used` the claim it bears on and (when an `actor_id` is recorded)
    `wasAssociatedWith` that actor's agent;
  * evidence and attacks are `wasAttributedTo` their actor's agent;
  * a claim `wasInfluencedBy` each attack anchored on it;
  * decision and execution activities `used` their claim and
    `wasAssociatedWith` their executor's agent.

  Qualified names are the entity ids under the `vaos:` prefix.
  Relation ids are deterministic (`_:wdf1`, `_:wat1`, ... over a
  sorted construction order), so the same state exports
  byte-identically. Inputs may be `Vaos.Ledger.Epistemic.Models`
  structs, plain maps with atom keys, or plain maps with string keys
  (the persisted shape), as id-keyed maps (ledger state) or as lists —
  the same tolerance pattern as `Vaos.Ledger.Export.Aif`.

  ## Documented scoping

  * **PROV-JSON only.** PROV-O (RDF/Turtle) is not emitted: the
    PROV-JSON document is a lossless serialization of the same PROV
    data-model instance, and standard PROV tooling converts between
    the two; a second, hand-rolled RDF emitter would be a second
    source of truth for the same graph.
  * **Revisions.** The ledger has no first-class revision entities in
    this tree (item 30's revision edges are not implemented here), so
    revision history is represented by the recorded decision and
    execution activities that acted on each claim, plus each claim
    entity's `prov:generatedAtTime` (`created_at`) and
    `vaos:updatedAt` attributes. The SQLite store's append-only
    `belief_events` log is a store-level artifact and is not part of
    ledger state, so it is not exported.
  * **Dangling references never produce relations.** Evidence,
    assumptions, attacks, decisions, or executions pointing at a
    claim absent from the input are still exported as entities /
    activities, but with no relations to the missing claim.
  """

  @prefix %{
    "prov" => "http://www.w3.org/ns/prov#",
    "vaos" => "https://vaos.dev/ledger#",
    "xsd" => "http://www.w3.org/2001/XMLSchema#"
  }

  @doc """
  Export a ledger-state-shaped map — `:claims`, `:evidence`,
  `:attacks`, `:assumptions`, `:decisions`, and `:executions` (atom or
  string keys), each an id-keyed map or a list — as a PROV-JSON map.
  """
  @spec export(map()) :: map()
  def export(state) when is_map(state) do
    export(
      collection(state, :claims),
      collection(state, :evidence),
      collection(state, :attacks),
      collection(state, :assumptions),
      collection(state, :decisions),
      collection(state, :executions)
    )
  end

  @doc """
  Export the given claims, evidence, attacks, and assumptions (lists
  or id-keyed maps) as a PROV-JSON map, without decision/execution
  activities.
  """
  @spec export(map() | list(), map() | list(), map() | list(), map() | list()) :: map()
  def export(claims, evidence, attacks, assumptions) do
    export(claims, evidence, attacks, assumptions, [], [])
  end

  @spec export(
          map() | list(),
          map() | list(),
          map() | list(),
          map() | list(),
          map() | list(),
          map() | list()
        ) :: map()
  def export(claims, evidence, attacks, assumptions, decisions, executions) do
    claims = entities(claims)
    evidence = entities(evidence)
    attacks = entities(attacks)
    assumptions = entities(assumptions)
    decisions = entities(decisions)
    executions = entities(executions)

    claim_ids = MapSet.new(claims, &field(&1, :id))

    agents =
      (Enum.map(evidence, &field(&1, :actor_id)) ++
         Enum.map(attacks, &field(&1, :actor_id)) ++
         Enum.map(decisions, &field(&1, :executor)) ++
         Enum.map(executions, &field(&1, :executor)))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    entities_map =
      Map.merge(
        Map.new(claims, &{qname(&1), claim_entity(&1)}),
        Map.new(evidence, &{qname(&1), evidence_entity(&1)})
        |> Map.merge(Map.new(assumptions, &{qname(&1), assumption_entity(&1)}))
        |> Map.merge(Map.new(attacks, &{qname(&1), attack_entity(&1)}))
      )

    activities =
      Map.merge(
        Map.new(evidence, fn e ->
          {record_activity_id(e), activity("vaos:EvidenceRecording", field(e, :created_at))}
        end),
        Map.merge(
          Map.new(decisions, fn d ->
            {qname(d), activity("vaos:Decision", field(d, :created_at))}
          end),
          Map.new(executions, fn x ->
            {qname(x), activity("vaos:Execution", field(x, :created_at))}
          end)
        )
      )

    %{
      "prefix" => @prefix,
      "entity" => entities_map,
      "activity" => activities,
      "agent" => Map.new(agents, &{qname_id(&1), agent()}),
      "wasDerivedFrom" =>
        relation_map(
          "wdf",
          derivations(evidence, claim_ids) ++ derivations(assumptions, claim_ids),
          fn {generated, used} ->
            %{"prov:generatedEntity" => generated, "prov:usedEntity" => used}
          end
        ),
      "wasGeneratedBy" =>
        relation_map("wgb", evidence_generations(evidence), fn {entity, activity} ->
          %{"prov:entity" => entity, "prov:activity" => activity}
        end),
      "wasAttributedTo" =>
        relation_map(
          "wat",
          attributions(evidence) ++ attributions(attacks),
          fn {entity, agent} -> %{"prov:entity" => entity, "prov:agent" => agent} end
        ),
      "used" =>
        relation_map(
          "u",
          evidence_uses(evidence, claim_ids) ++
            action_uses(decisions, claim_ids) ++ action_uses(executions, claim_ids),
          fn {activity, entity} ->
            %{"prov:activity" => activity, "prov:entity" => entity}
          end
        ),
      "wasAssociatedWith" =>
        relation_map(
          "waw",
          evidence_associations(evidence) ++
            action_associations(decisions) ++ action_associations(executions),
          fn {activity, agent} ->
            %{"prov:activity" => activity, "prov:agent" => agent}
          end
        ),
      "wasInfluencedBy" =>
        relation_map("wib", attack_influences(attacks, claim_ids), fn {claim, attack} ->
          %{"prov:influencee" => claim, "prov:influencer" => attack}
        end)
    }
  end

  # -- entities ---------------------------------------------------------------

  defp claim_entity(claim) do
    %{"prov:type" => [qname_val("vaos:Claim")]}
    |> put_attr("vaos:statement", field(claim, :statement))
    |> put_attr("vaos:title", field(claim, :title))
    |> put_attr("vaos:status", atom_or_string(field(claim, :status)))
    |> put_attr("vaos:confidence", field(claim, :confidence), "xsd:float")
    |> put_attr("prov:generatedAtTime", field(claim, :created_at), "xsd:dateTime")
    |> put_attr("vaos:updatedAt", field(claim, :updated_at), "xsd:dateTime")
  end

  # All entity builders read through field/2, so structs, atom-keyed
  # maps, and persisted string-keyed maps all export identically.

  defp evidence_entity(e) do
    %{"prov:type" => [qname_val("vaos:Evidence")]}
    |> put_attr("vaos:summary", field(e, :summary))
    |> put_attr("vaos:direction", atom_or_string(field(e, :direction)))
    |> put_attr("vaos:strength", field(e, :strength), "xsd:float")
    |> put_attr("vaos:confidence", field(e, :confidence), "xsd:float")
    |> put_attr("vaos:sourceType", atom_or_string(field(e, :source_type)))
    |> put_attr("vaos:sourceRef", field(e, :source_ref))
    |> put_attr("prov:generatedAtTime", field(e, :created_at), "xsd:dateTime")
  end

  defp attack_entity(atk) do
    %{"prov:type" => [qname_val("vaos:Attack")]}
    |> put_attr("vaos:description", field(atk, :description))
    |> put_attr("vaos:attackKind", atom_or_string(field(atk, :attack_kind)))
    |> put_attr("vaos:severity", field(atk, :severity), "xsd:float")
    |> put_attr("vaos:status", atom_or_string(field(atk, :status)))
    |> put_attr("prov:generatedAtTime", field(atk, :created_at), "xsd:dateTime")
  end

  defp assumption_entity(a) do
    %{"prov:type" => [qname_val("vaos:Assumption")]}
    |> put_attr("vaos:text", field(a, :text))
    |> put_attr("vaos:risk", field(a, :risk), "xsd:float")
    |> put_attr("prov:generatedAtTime", field(a, :created_at), "xsd:dateTime")
  end

  defp activity(type, started_at) do
    %{"prov:type" => [qname_val(type)]}
    |> put_attr("prov:startAtTime", started_at, "xsd:dateTime")
  end

  defp agent, do: %{"prov:type" => [qname_val("prov:Agent")]}

  # -- relations ----------------------------------------------------------------

  defp derivations(items, claim_ids) do
    items
    |> Enum.filter(&MapSet.member?(claim_ids, field(&1, :claim_id)))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname_id(field(&1, :claim_id)), qname(&1)})
    |> Enum.sort()
  end

  defp evidence_generations(evidence) do
    evidence
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname(&1), record_activity_id(&1)})
  end

  defp attributions(items) do
    items
    |> Enum.filter(&field(&1, :actor_id))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname(&1), qname_id(field(&1, :actor_id))})
  end

  defp evidence_uses(evidence, claim_ids) do
    evidence
    |> Enum.filter(&MapSet.member?(claim_ids, field(&1, :claim_id)))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{record_activity_id(&1), qname_id(field(&1, :claim_id))})
  end

  defp action_uses(actions, claim_ids) do
    actions
    |> Enum.filter(&MapSet.member?(claim_ids, field(&1, :claim_id)))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname(&1), qname_id(field(&1, :claim_id))})
  end

  defp evidence_associations(evidence) do
    evidence
    |> Enum.filter(&field(&1, :actor_id))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{record_activity_id(&1), qname_id(field(&1, :actor_id))})
  end

  defp action_associations(actions) do
    actions
    |> Enum.filter(&field(&1, :executor))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname(&1), qname_id(field(&1, :executor))})
  end

  defp attack_influences(attacks, claim_ids) do
    attacks
    |> Enum.filter(&MapSet.member?(claim_ids, field(&1, :claim_id)))
    |> Enum.sort_by(&field(&1, :id))
    |> Enum.map(&{qname_id(field(&1, :claim_id)), qname(&1)})
    |> Enum.sort()
  end

  defp relation_map(_tag, [], _build), do: %{}

  defp relation_map(tag, pairs, build) do
    pairs
    |> Enum.with_index(1)
    |> Map.new(fn {pair, n} -> {"_:#{tag}#{n}", build.(pair)} end)
  end

  # -- value encoding -------------------------------------------------------------

  defp put_attr(map, _key, nil), do: map

  defp put_attr(map, key, value), do: put_attr(map, key, value, "xsd:string")

  defp put_attr(map, _key, nil, _type), do: map

  defp put_attr(map, key, value, type) do
    encoded =
      case type do
        "xsd:float" -> %{"$" => value / 1, "type" => type}
        _ -> %{"$" => to_string(value), "type" => type}
      end

    Map.put(map, key, [encoded])
  end

  defp qname_val(qname), do: %{"$" => qname, "type" => "xsd:QName"}

  defp atom_or_string(nil), do: nil
  defp atom_or_string(value) when is_atom(value), do: Atom.to_string(value)
  defp atom_or_string(value), do: value

  # -- ids / normalization ----------------------------------------------------------

  defp qname(entity), do: qname_id(field(entity, :id))
  defp qname_id(id), do: "vaos:#{id}"

  defp record_activity_id(evidence), do: "vaos:record-#{field(evidence, :id)}"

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

  # -- field access over structs / atom-keyed / string-keyed maps -------------------

  defp field(%{__struct__: _} = struct, key), do: Map.get(struct, key)

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  defp field(_, _), do: nil
end
