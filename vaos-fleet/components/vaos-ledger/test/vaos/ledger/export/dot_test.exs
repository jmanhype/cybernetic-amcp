defmodule Vaos.Ledger.Export.DotTest do
  @moduledoc """
  Item 37 (P3): claim-graph export as Graphviz DOT.
  """
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Epistemic.Models
  alias Vaos.Ledger.Export.Dot

  defp graph do
    %{
      claims: %{
        "claim_a" =>
          Models.Claim.new(
            id: "claim_a",
            title: "Widget passes",
            statement: "The widget \"passes\" inspection",
            status: :supported
          ),
        "claim_b" =>
          Models.Claim.new(id: "claim_b", title: "Ships", statement: "The widget ships")
      },
      evidence: %{
        "ev_sup" =>
          Models.Evidence.new(
            id: "ev_sup",
            claim_id: "claim_a",
            summary: "Gauge nominal",
            direction: :support
          ),
        "ev_con" =>
          Models.Evidence.new(
            id: "ev_con",
            claim_id: "claim_a",
            summary: "Gauge drift",
            direction: :contradict
          )
      },
      attacks: %{
        "atk_1" =>
          Models.Attack.new(
            id: "atk_1",
            claim_id: "claim_a",
            description: "Gauge uncalibrated",
            attack_kind: :rebut,
            target_kind: "claim",
            target_id: "claim_b"
          )
      },
      assumptions: %{
        "assum_1" =>
          Models.Assumption.new(id: "assum_1", claim_id: "claim_a", text: "Gauge calibrated")
      }
    }
  end

  test "export/1 returns a digraph naming every entity as a node" do
    dot = Dot.export(graph())
    assert dot =~ "digraph"

    for id <- ["claim_a", "claim_b", "ev_sup", "ev_con", "atk_1", "assum_1"] do
      assert dot =~ ~s("#{id}")
    end
  end

  test "support and contradict edges are labelled and directed at the claim" do
    dot = Dot.export(graph())
    assert dot =~ ~s("ev_sup" -> "claim_a")
    assert dot =~ "supports"
    assert dot =~ ~s("ev_con" -> "claim_a")
    assert dot =~ "contradicts"
  end

  test "attack edges point at the resolved target and name the attack kind" do
    dot = Dot.export(graph())
    assert dot =~ ~s("atk_1" -> "claim_b")
    assert dot =~ "rebut"
  end

  test "assumption edges are dotted links to their claim" do
    dot = Dot.export(graph())
    assert dot =~ ~s("assum_1" -> "claim_a")
    assert dot =~ "dotted"
  end

  test "labels escape quotes so the DOT stays parseable" do
    dot = Dot.export(graph())
    assert dot =~ ~s(\\"passes\\")
    refute dot =~ ~s("passes" inspection)
  end

  test "export is deterministic; empty state yields an empty digraph" do
    assert Dot.export(graph()) == Dot.export(graph())
    assert Dot.export(%{}) =~ "digraph"
  end
end
