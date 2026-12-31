defmodule Vaos.Ledger.Epistemic.RevisionGraphTest do
  @moduledoc """
  Item 30 (P2): revision edges recording fixes *and* breaks, the dense
  claim×evidence label matrix refreshed by full replay, and the
  computed open-directions register — all as pure functions over a
  ledger state map (see `Vaos.Ledger.Epistemic.RevisionGraph`).
  Item 31's consistency pass is exercised here at the pure level too.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Models
  alias Vaos.Ledger.Epistemic.RevisionGraph

  defp claim(id) do
    Models.Claim.new(id: id, title: "Claim #{id}", statement: "statement #{id}")
  end

  defp evidence(id, claim_id, direction, opts \\ []) do
    Models.Evidence.new(
      id: id,
      claim_id: claim_id,
      summary: "evidence #{id}",
      direction: direction,
      strength: Keyword.get(opts, :strength, 1.0),
      confidence: Keyword.get(opts, :confidence, 1.0),
      created_at: Keyword.get(opts, :created_at, "2026-01-01T00:00:00Z")
    )
  end

  defp attack(id, claim_id, opts \\ []) do
    Models.Attack.new(
      id: id,
      claim_id: claim_id,
      description: "attack #{id}",
      severity: Keyword.get(opts, :severity, 0.6),
      status: Keyword.get(opts, :status, :open),
      created_at: Keyword.get(opts, :created_at, "2026-01-01T00:00:00Z")
    )
  end

  defp state(claims, evidence, attacks \\ []) do
    %{
      claims: Map.new(claims, &{&1.id, &1}),
      evidence: Map.new(evidence, &{&1.id, &1}),
      attacks: Map.new(attacks, &{&1.id, &1})
    }
  end

  describe "label_matrix/1" do
    test "is dense: every claim row labels every evidence item in the ledger" do
      a = claim("claim_a")
      b = claim("claim_b")

      ev_a1 = evidence("ev_a1", "claim_a", :support)
      ev_a2 = evidence("ev_a2", "claim_a", :contradict)
      ev_b1 = evidence("ev_b1", "claim_b", :inconclusive)

      matrix = RevisionGraph.label_matrix(state([a, b], [ev_a1, ev_a2, ev_b1]))

      assert Map.keys(matrix) |> Enum.sort() == ["claim_a", "claim_b"]

      assert matrix["claim_a"] == %{
               "ev_a1" => :supports,
               "ev_a2" => :contradicts,
               "ev_b1" => :unrelated
             }

      assert matrix["claim_b"] == %{
               "ev_a1" => :unrelated,
               "ev_a2" => :unrelated,
               "ev_b1" => :inconclusive
             }
    end

    test "is a pure recompute: it reflects exactly the entities given (full replay, no residue)" do
      a = claim("claim_a")
      ev1 = evidence("ev_1", "claim_a", :support)

      assert RevisionGraph.label_matrix(state([a], [ev1])) == %{
               "claim_a" => %{"ev_1" => :supports}
             }

      # A second, smaller state yields a smaller matrix: nothing is
      # carried over incrementally from any previous computation.
      assert RevisionGraph.label_matrix(state([a], [])) == %{"claim_a" => %{}}
    end
  end

  describe "revision_edges/1" do
    test "an ingested support fixes :no_evidence and settles the claim" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support, created_at: "2026-01-01T00:00:00Z")

      assert [edge] = RevisionGraph.revision_edges(state([a], [ev]))
      assert edge.claim_id == "claim_a"
      assert edge.trigger == {:evidence, "ev_1"}
      assert edge.from_status == :proposed
      assert edge.to_status == :supported
      assert edge.fixed == [:no_evidence]
      assert edge.broke == []
    end

    test "a later contradiction records what it broke" do
      a = claim("claim_a")
      ev_sup = evidence("ev_1", "claim_a", :support, created_at: "2026-01-01T00:00:00Z")
      ev_con = evidence("ev_2", "claim_a", :contradict, created_at: "2026-01-02T00:00:00Z")

      assert [_first, second] = RevisionGraph.revision_edges(state([a], [ev_sup, ev_con]))
      assert second.trigger == {:evidence, "ev_2"}
      assert second.from_status == :supported
      assert second.to_status == :contested
      assert second.fixed == []
      assert second.broke == [{:contradicted_by, "ev_2"}]
    end

    test "an open attack breaks a settled claim; a resolved attack breaks nothing" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support, created_at: "2026-01-01T00:00:00Z")
      atk = attack("atk_1", "claim_a", created_at: "2026-01-02T00:00:00Z")

      assert [_first, second] = RevisionGraph.revision_edges(state([a], [ev], [atk]))
      assert second.trigger == {:attack, "atk_1"}
      assert second.from_status == :supported
      assert second.to_status == :contested
      assert second.broke == [{:open_attack, "atk_1"}]

      resolved = attack("atk_1", "claim_a", status: :resolved, created_at: "2026-01-02T00:00:00Z")
      assert [_only] = RevisionGraph.revision_edges(state([a], [ev], [resolved]))
    end

    test "edges are ordered by claim and by ingestion order within a claim" do
      a = claim("claim_a")
      b = claim("claim_b")
      ev_b = evidence("ev_b", "claim_b", :support, created_at: "2026-01-03T00:00:00Z")
      ev_a = evidence("ev_a", "claim_a", :support, created_at: "2026-01-01T00:00:00Z")

      edges = RevisionGraph.revision_edges(state([a, b], [ev_b, ev_a]))
      assert Enum.map(edges, & &1.claim_id) == ["claim_a", "claim_b"]
      assert Enum.map(edges, & &1.seq) == [1, 1]
    end
  end

  describe "open_directions/1" do
    test "a claim with no evidence has a :no_evidence direction" do
      a = claim("claim_a")

      assert [%{claim_id: "claim_a", kind: :no_evidence}] =
               RevisionGraph.open_directions(state([a], []))
    end

    test "one-sided support has a :missing_counterevidence direction" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support)

      assert [%{claim_id: "claim_a", kind: :missing_counterevidence}] =
               RevisionGraph.open_directions(state([a], [ev]))
    end

    test "balanced support and contradiction is :high_disagreement" do
      a = claim("claim_a")
      ev_sup = evidence("ev_1", "claim_a", :support)
      ev_con = evidence("ev_2", "claim_a", :contradict)

      kinds =
        state([a], [ev_sup, ev_con])
        |> RevisionGraph.open_directions()
        |> Enum.map(& &1.kind)

      assert kinds == [:high_disagreement]
    end

    test "lopsided contradiction is :unresolved_contradiction, not :high_disagreement" do
      a = claim("claim_a")
      ev_sup = evidence("ev_1", "claim_a", :support, strength: 1.0)
      ev_con = evidence("ev_2", "claim_a", :contradict, strength: 0.2)

      kinds =
        state([a], [ev_sup, ev_con])
        |> RevisionGraph.open_directions()
        |> Enum.map(& &1.kind)

      assert kinds == [:unresolved_contradiction]
    end

    test "open attacks are registered with their ids" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support)
      atk = attack("atk_1", "claim_a")

      directions = RevisionGraph.open_directions(state([a], [ev], [atk]))

      assert %{claim_id: "claim_a", kind: :open_attack, detail: %{attack_ids: ["atk_1"]}} in directions
    end

    test "a falsified claim (contradiction only) has no open directions" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :contradict)
      assert RevisionGraph.open_directions(state([a], [ev])) == []
    end
  end

  describe "consistency_pass/2 (item 31, pure level)" do
    test ":ok for a cleanly supported claim" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support)
      assert RevisionGraph.consistency_pass(state([a], [ev]), "claim_a") == :ok
    end

    test "blocks when a contradicting evidence item is live in the claim's matrix row" do
      a = claim("claim_a")
      ev_sup = evidence("ev_1", "claim_a", :support)
      ev_con = evidence("ev_2", "claim_a", :contradict, strength: 0.2)

      assert {:blocked, reasons} =
               RevisionGraph.consistency_pass(state([a], [ev_sup, ev_con]), "claim_a")

      assert :unresolved_contradiction in reasons
    end

    test "blocks when an open attack stands against the claim" do
      a = claim("claim_a")
      ev = evidence("ev_1", "claim_a", :support)
      atk = attack("atk_1", "claim_a")

      assert {:blocked, reasons} =
               RevisionGraph.consistency_pass(state([a], [ev], [atk]), "claim_a")

      assert {:open_attack, "atk_1"} in reasons
    end

    test "unknown claim is an error, not a pass" do
      assert RevisionGraph.consistency_pass(state([], []), "nope") == {:error, :not_found}
    end
  end
end
