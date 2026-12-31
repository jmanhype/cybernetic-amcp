defmodule Vaos.Ledger.Export.AifTest do
  @moduledoc """
  Item 33 (P3): AIF (Argument Interchange Format) export with
  scheme-typed support / attack / preference nodes. Attack scheme
  typing comes from item 35's ASPIC+ `attack_kind`.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Models
  alias Vaos.Ledger.Export.Aif

  # -- hand-built graph -----------------------------------------------------
  #
  # claim_a is supported by ev_sup, contradicted by ev_con, and rests on
  # assumption assum_1. claim_b is supported by ev_b; ev_inc is
  # inconclusive about claim_b.
  #
  # atk_undermine attacks ev_sup (a premise of claim_a), atk_rebut
  # attacks claim_b's conclusion from claim_a, and atk_undercut attacks
  # the inference link of claim_b (no specific target, so it lands on
  # claim_b's support RA-node).

  defp claim(id, statement) do
    Models.Claim.new(id: id, title: statement, statement: statement)
  end

  defp evidence(id, claim_id, direction) do
    Models.Evidence.new(
      id: id,
      claim_id: claim_id,
      summary: "evidence #{id}",
      direction: direction,
      strength: 0.8,
      confidence: 0.7,
      source_type: :manual
    )
  end

  defp attack(id, claim_id, kind, target_kind, target_id) do
    Models.Attack.new(
      id: id,
      claim_id: claim_id,
      description: "attack #{id}",
      attack_kind: kind,
      target_kind: target_kind,
      target_id: target_id,
      severity: 0.6,
      status: :open
    )
  end

  defp graph do
    %{
      claims: %{
        "claim_a" => claim("claim_a", "The widget passes inspection"),
        "claim_b" => claim("claim_b", "The widget ships on Friday")
      },
      evidence: %{
        "ev_sup" => evidence("ev_sup", "claim_a", :support),
        "ev_con" => evidence("ev_con", "claim_a", :contradict),
        "ev_b" => evidence("ev_b", "claim_b", :support),
        "ev_inc" => evidence("ev_inc", "claim_b", :inconclusive)
      },
      attacks: %{
        "atk_undermine" => attack("atk_undermine", "claim_a", :undermine, "evidence", "ev_sup"),
        "atk_rebut" => attack("atk_rebut", "claim_a", :rebut, "claim", "claim_b"),
        "atk_undercut" => attack("atk_undercut", "claim_b", :undercut, nil, nil)
      },
      assumptions: %{
        "assum_1" =>
          Models.Assumption.new(
            id: "assum_1",
            claim_id: "claim_a",
            text: "The gauge is calibrated",
            risk: 0.2
          )
      }
    }
  end

  defp nodes_by_id(aif), do: Map.new(aif["nodes"], &{&1["nodeID"], &1})

  defp edge_pairs(aif), do: MapSet.new(aif["edges"], &{&1["fromID"], &1["toID"]})

  describe "export/1 node sets" do
    test "I-nodes for claims, evidence, assumptions, and attack content" do
      aif = Aif.export(graph())
      nodes = nodes_by_id(aif)

      i_ids =
        aif["nodes"]
        |> Enum.filter(&(&1["type"] == "I"))
        |> MapSet.new(& &1["nodeID"])

      assert i_ids ==
               MapSet.new(~w(claim_a claim_b ev_sup ev_con ev_b ev_inc
                             assum_1 atk_undermine atk_rebut atk_undercut))

      assert nodes["claim_a"]["text"] == "The widget passes inspection"
      assert nodes["ev_sup"]["text"] == "evidence ev_sup"
      assert nodes["assum_1"]["text"] == "The gauge is calibrated"
      assert nodes["atk_rebut"]["text"] == "attack atk_rebut"
    end

    test "S-nodes: RA for support, CA for conflict, PA for assumptions" do
      aif = Aif.export(graph())

      s_nodes =
        aif["nodes"]
        |> Enum.reject(&(&1["type"] == "I"))
        |> Map.new(&{&1["nodeID"], &1})

      assert MapSet.new(Map.keys(s_nodes)) ==
               MapSet.new(~w(ev_sup:ra ev_b:ra ev_con:ca assum_1:pa
                             atk_undermine:ca atk_rebut:ca atk_undercut:ca))

      assert s_nodes["ev_sup:ra"]["type"] == "RA"
      assert s_nodes["ev_sup:ra"]["scheme"] == "Default Inference"
      assert s_nodes["ev_b:ra"]["type"] == "RA"

      assert s_nodes["ev_con:ca"]["type"] == "CA"
      assert s_nodes["ev_con:ca"]["scheme"] == "Default Conflict"

      assert s_nodes["assum_1:pa"]["type"] == "PA"
      assert s_nodes["assum_1:pa"]["scheme"] == "Default Preference"
    end

    test "attack CA-nodes are scheme-typed by ASPIC+ attack_kind" do
      nodes = graph() |> Aif.export() |> nodes_by_id()

      assert nodes["atk_undermine:ca"]["type"] == "CA"
      assert nodes["atk_undermine:ca"]["scheme"] == "Undermine"
      assert nodes["atk_rebut:ca"]["type"] == "CA"
      assert nodes["atk_rebut:ca"]["scheme"] == "Rebut"
      assert nodes["atk_undercut:ca"]["type"] == "CA"
      assert nodes["atk_undercut:ca"]["scheme"] == "Undercut"
    end

    test "inconclusive evidence is a bare I-node with no scheme node" do
      aif = Aif.export(graph())

      refute Enum.any?(aif["nodes"], &(&1["nodeID"] == "ev_inc:ra"))
      refute Enum.any?(aif["nodes"], &(&1["nodeID"] == "ev_inc:ca"))

      refute Enum.any?(aif["edges"], fn e ->
               e["fromID"] == "ev_inc" or e["toID"] == "ev_inc"
             end)
    end
  end

  describe "export/1 edge structure" do
    test "every relation is mediated by an S-node (no direct I->I edges)" do
      aif = Aif.export(graph())
      types = Map.new(aif["nodes"], &{&1["nodeID"], &1["type"]})

      assert aif["edges"] != []

      # No edge may connect two I-nodes directly. (An undercut edge
      # CA -> RA legitimately joins two S-nodes: the conflict targets
      # the inference application itself.)
      for e <- aif["edges"] do
        refute types[e["fromID"]] == "I" and types[e["toID"]] == "I",
               "edge #{inspect(e)} directly connects two I-nodes"
      end
    end

    test "exact edge set for the hand-built graph" do
      aif = Aif.export(graph())

      assert edge_pairs(aif) ==
               MapSet.new([
                 # support: evidence -> RA -> claim
                 {"ev_sup", "ev_sup:ra"},
                 {"ev_sup:ra", "claim_a"},
                 {"ev_b", "ev_b:ra"},
                 {"ev_b:ra", "claim_b"},
                 # contradicting evidence: evidence -> CA -> claim
                 {"ev_con", "ev_con:ca"},
                 {"ev_con:ca", "claim_a"},
                 # assumption: assumption -> PA -> claim
                 {"assum_1", "assum_1:pa"},
                 {"assum_1:pa", "claim_a"},
                 # undermine: attack -> CA -> the evidence premise
                 {"atk_undermine", "atk_undermine:ca"},
                 {"atk_undermine:ca", "ev_sup"},
                 # rebut: attack -> CA -> the target claim's conclusion
                 {"atk_rebut", "atk_rebut:ca"},
                 {"atk_rebut:ca", "claim_b"},
                 # undercut: attack -> CA -> the claim's support RA-node
                 {"atk_undercut", "atk_undercut:ca"},
                 {"atk_undercut:ca", "ev_b:ra"}
               ])

      assert length(aif["edges"]) == 14
      assert Enum.all?(aif["edges"], &(&1["edgeID"] not in [nil, ""]))
      assert aif["edges"] |> Enum.map(& &1["edgeID"]) |> Enum.uniq() |> length() == 14
    end
  end

  describe "export/1 robustness" do
    test "output Jason-encodes and round-trips" do
      aif = Aif.export(graph())
      encoded = Jason.encode!(aif)
      decoded = Jason.decode!(encoded)

      assert length(decoded["nodes"]) == length(aif["nodes"])
      assert length(decoded["edges"]) == length(aif["edges"])
      assert decoded["locutions"] == []
      assert decoded["participants"] == []
    end

    test "deterministic, and identical for the persisted string-keyed shape" do
      state = graph()
      assert Aif.export(state) == Aif.export(state)

      persisted =
        state
        |> Map.new(fn {kind, entities} ->
          {kind, Map.new(entities, fn {id, e} -> {id, Models.serialize_struct(e)} end)}
        end)
        |> Jason.encode!()
        |> Jason.decode!()

      assert Aif.export(persisted) == Aif.export(state)
    end

    test "resolved attacks are not exported as live conflicts" do
      state = graph()

      resolved =
        Models.Attack.new(
          id: "atk_done",
          claim_id: "claim_a",
          description: "settled attack",
          attack_kind: :rebut,
          target_kind: "claim",
          target_id: "claim_b",
          status: :resolved
        )

      state = put_in(state, [:attacks, "atk_done"], resolved)
      aif = Aif.export(state)
      ids = MapSet.new(aif["nodes"], & &1["nodeID"])

      refute MapSet.member?(ids, "atk_done")
      refute MapSet.member?(ids, "atk_done:ca")
    end

    test "export/4 accepts plain lists and matches export/1" do
      state = graph()

      from_lists =
        Aif.export(
          Map.values(state.claims),
          Map.values(state.evidence),
          Map.values(state.attacks),
          Map.values(state.assumptions)
        )

      assert from_lists == Aif.export(state)
    end

    test "empty state exports an empty graph" do
      assert Aif.export(%{}) ==
               %{"nodes" => [], "edges" => [], "locutions" => [], "participants" => []}
    end
  end
end
