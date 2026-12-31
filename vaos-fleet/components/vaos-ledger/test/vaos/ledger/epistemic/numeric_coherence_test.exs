defmodule Vaos.Ledger.Epistemic.NumericCoherenceTest do
  @moduledoc "Item 24: numeric coherence of belief / ignorance / disagreement relationships."
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    path = Path.join(System.tmp_dir!(), "coherence_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      File.rm(path)
    end)

    :ok
  end

  defp evidence(claim, direction, strength) do
    Ledger.add_evidence(
      claim_id: claim.id,
      summary: "E",
      direction: direction,
      strength: strength,
      confidence: 0.9
    )
  end

  test "no evidence: belief is the neutral prior, ignorance maximal, disagreement zero" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    m = Ledger.claim_metrics(claim.id)
    assert m["belief"] == 0.5
    assert m["ignorance"] == 1.0
    assert m["disagreement"] == 0.0
  end

  test "ignorance strictly decreases as evidence weight grows" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    i0 = Ledger.claim_metrics(claim.id)["ignorance"]
    evidence(claim, :support, 0.5)
    i1 = Ledger.claim_metrics(claim.id)["ignorance"]
    evidence(claim, :support, 0.9)
    i2 = Ledger.claim_metrics(claim.id)["ignorance"]
    assert i0 > i1 and i1 > i2
    assert i2 > 0.0
  end

  test "pure support: belief above prior and disagreement near zero" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    evidence(claim, :support, 0.9)
    m = Ledger.claim_metrics(claim.id)
    assert m["belief"] > 0.5
    assert m["disagreement"] < 0.01
  end

  test "balanced support and contradiction: belief at prior, disagreement maximal" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    evidence(claim, :support, 0.8)
    evidence(claim, :contradict, 0.8)
    m = Ledger.claim_metrics(claim.id)
    assert_in_delta m["belief"], 0.5, 1.0e-6
    assert m["disagreement"] > 0.99
  end

  test "belief is monotone in support weight against fixed contradiction" do
    # With a fixed contradict mass, belief (the support share of total
    # weight) strictly increases as support weight grows. (For a pure
    # support set belief is identically 1.0 — it is a proportion, not
    # a magnitude; magnitude lives in ignorance/evidence_weight.)
    claim = Ledger.add_claim(title: "T", statement: "S")
    evidence(claim, :contradict, 0.5)
    evidence(claim, :support, 0.3)
    b1 = Ledger.claim_metrics(claim.id)["belief"]
    evidence(claim, :support, 0.9)
    b2 = Ledger.claim_metrics(claim.id)["belief"]
    assert b2 > b1
  end

  test "pure support saturates belief at 1.0 while ignorance still falls" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    evidence(claim, :support, 0.3)
    m1 = Ledger.claim_metrics(claim.id)
    evidence(claim, :support, 0.9)
    m2 = Ledger.claim_metrics(claim.id)
    assert m1["belief"] == 1.0 and m2["belief"] == 1.0
    assert m2["ignorance"] < m1["ignorance"]
  end

  test "uncertainty is the max of ignorance and disagreement" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    evidence(claim, :support, 0.8)
    evidence(claim, :contradict, 0.8)
    m = Ledger.claim_metrics(claim.id)
    assert_in_delta m["uncertainty"], max(m["ignorance"], m["disagreement"]), 1.0e-9
  end

  test "claim confidence moves from the neutral prior toward belief as evidence lands" do
    claim = Ledger.add_claim(title: "T", statement: "S")
    assert Ledger.get_claim(claim.id) |> elem(1) |> Map.get(:confidence) == 0.5
    evidence(claim, :support, 0.95)
    {:ok, updated} = Ledger.get_claim(claim.id)
    assert updated.confidence > 0.5
  end
end
