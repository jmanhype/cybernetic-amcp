defmodule Vaos.Ledger.Export.ProvTest do
  @moduledoc """
  Item 32 (P3): W3C PROV-JSON export of claims, evidence, revisions
  (decision/execution activities), and actors.
  """
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Epistemic.Models
  alias Vaos.Ledger.Export.Prov

  defp graph do
    %{
      claims: %{
        "claim_a" =>
          Models.Claim.new(
            id: "claim_a",
            title: "Widget passes",
            statement: "The widget passes inspection",
            status: :supported,
            confidence: 0.8
          )
      },
      evidence: %{
        "ev_sup" =>
          Models.Evidence.new(
            id: "ev_sup",
            claim_id: "claim_a",
            summary: "Gauge reading nominal",
            direction: :support,
            strength: 0.9,
            confidence: 0.85,
            source_type: :code_execution,
            actor_id: "agent_1"
          )
      },
      attacks: %{
        "atk_1" =>
          Models.Attack.new(
            id: "atk_1",
            claim_id: "claim_a",
            description: "Gauge was uncalibrated",
            attack_kind: :undermine,
            target_kind: "evidence",
            target_id: "ev_sup",
            severity: 0.6,
            actor_id: "agent_2"
          )
      },
      assumptions: %{
        "assum_1" =>
          Models.Assumption.new(
            id: "assum_1",
            claim_id: "claim_a",
            text: "The gauge is calibrated",
            risk: 0.2
          )
      },
      decisions: %{
        "dec_1" =>
          Models.DecisionRecord.new(
            id: "dec_1",
            claim_id: "claim_a",
            action_type: :run_experiment,
            executor: "agent_1",
            reason: "needs grounding"
          )
      },
      executions: %{}
    }
  end

  test "export/1 produces a PROV-JSON document with the standard sections" do
    doc = Prov.export(graph())

    assert doc["prefix"]["prov"] == "http://www.w3.org/ns/prov#"
    assert is_map(doc["entity"])
    assert is_map(doc["activity"])
    assert is_map(doc["agent"])
    # The whole document must be JSON-encodable (it is PROV-JSON).
    assert Jason.decode!(Jason.encode!(doc)) == doc
  end

  test "claims, evidence, assumptions and attacks are entities with vaos types" do
    doc = Prov.export(graph())
    entities = doc["entity"]

    assert entities["vaos:claim_a"]["prov:type"] == [
             %{"$" => "vaos:Claim", "type" => "xsd:QName"}
           ]

    assert entities["vaos:claim_a"]["vaos:statement"] == [
             %{"$" => "The widget passes inspection", "type" => "xsd:string"}
           ]

    assert %{"$" => "vaos:Evidence", "type" => "xsd:QName"} in entities["vaos:ev_sup"][
             "prov:type"
           ]

    assert %{"$" => "vaos:Assumption", "type" => "xsd:QName"} in entities["vaos:assum_1"][
             "prov:type"
           ]

    assert %{"$" => "vaos:Attack", "type" => "xsd:QName"} in entities["vaos:atk_1"]["prov:type"]

    assert entities["vaos:atk_1"]["vaos:attackKind"] == [
             %{"$" => "undermine", "type" => "xsd:string"}
           ]
  end

  test "claim is derived from its evidence and its assumptions" do
    doc = Prov.export(graph())
    derivations = Map.values(doc["wasDerivedFrom"])

    assert %{"prov:generatedEntity" => "vaos:claim_a", "prov:usedEntity" => "vaos:ev_sup"} in derivations

    assert %{"prov:generatedEntity" => "vaos:claim_a", "prov:usedEntity" => "vaos:assum_1"} in derivations
  end

  test "actors become agents; evidence and attacks are attributed to them" do
    doc = Prov.export(graph())

    assert doc["agent"]["vaos:agent_1"]["prov:type"] == [
             %{"$" => "prov:Agent", "type" => "xsd:QName"}
           ]

    assert doc["agent"]["vaos:agent_2"]

    attributions = Map.values(doc["wasAttributedTo"])
    assert %{"prov:entity" => "vaos:ev_sup", "prov:agent" => "vaos:agent_1"} in attributions
    assert %{"prov:entity" => "vaos:atk_1", "prov:agent" => "vaos:agent_2"} in attributions
  end

  test "evidence recording is an activity that used the claim and generated the evidence" do
    doc = Prov.export(graph())
    activity_id = "vaos:record-ev_sup"
    assert doc["activity"][activity_id]

    assert %{"prov:entity" => "vaos:ev_sup", "prov:activity" => activity_id} in Map.values(
             doc["wasGeneratedBy"]
           )

    assert %{"prov:activity" => activity_id, "prov:entity" => "vaos:claim_a"} in Map.values(
             doc["used"]
           )

    assert %{"prov:activity" => activity_id, "prov:agent" => "vaos:agent_1"} in Map.values(
             doc["wasAssociatedWith"]
           )
  end

  test "decisions export as revision activities that used their claim" do
    doc = Prov.export(graph())

    assert doc["activity"]["vaos:dec_1"]["prov:type"] == [
             %{"$" => "vaos:Decision", "type" => "xsd:QName"}
           ]

    assert %{"prov:activity" => "vaos:dec_1", "prov:entity" => "vaos:claim_a"} in Map.values(
             doc["used"]
           )

    assert %{"prov:activity" => "vaos:dec_1", "prov:agent" => "vaos:agent_1"} in Map.values(
             doc["wasAssociatedWith"]
           )
  end

  test "attacks influence their claim" do
    doc = Prov.export(graph())

    assert %{"prov:influencee" => "vaos:claim_a", "prov:influencer" => "vaos:atk_1"} in Map.values(
             doc["wasInfluencedBy"]
           )
  end

  test "export is deterministic and tolerates the persisted string-keyed shape" do
    state = graph()
    doc = Prov.export(state)
    assert Prov.export(state) == doc

    persisted =
      state
      |> Map.new(fn {kind, entities} ->
        {kind, Map.new(entities, fn {id, e} -> {id, Models.serialize_struct(e)} end)}
      end)
      |> Jason.encode!()
      |> Jason.decode!()

    assert Prov.export(persisted) == doc
  end

  test "empty state exports an empty but well-formed document" do
    doc = Prov.export(%{})
    assert doc["entity"] == %{}
    assert doc["activity"] == %{}
    assert doc["agent"] == %{}
    assert Jason.encode!(doc)
  end
end
