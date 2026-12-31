defmodule Vaos.Ledger.Epistemic.WsFSelfVerificationGateTest do
  @moduledoc """
  Items 30/31 (P2) at the Ledger/Policy level:

  * the label matrix, revision edges and open-directions register are
    exposed through the Ledger API (item 30);
  * Policy can consume the open-directions register via the
    `open_directions: true` option (item 30 wire-in);
  * the self-verification gate (item 31): a claim cannot settle to
    `:supported` without a full-ledger consistency pass — including a
    case where the gate BLOCKS a settle the raw metrics would allow.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger
  alias Vaos.Ledger.Epistemic.Policy

  @server :ws_f_gate_ledger

  setup do
    path = Path.join(System.tmp_dir!(), "ws_f_gate_#{:rand.uniform(999_999_999)}.json")

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      File.rm(path)
    end)

    {:ok, _} = Ledger.start_link(path: path, name: @server)
    %{path: path}
  end

  defp add_claim(title \\ "Gated claim") do
    Ledger.add_claim([title: title, statement: "statement"], @server)
  end

  defp support(claim_id, strength) do
    Ledger.add_evidence(
      [claim_id: claim_id, summary: "support", direction: :support, strength: strength],
      @server
    )
  end

  test "item 31: gate BLOCKS a settle the raw metrics would otherwise allow (live contradiction)" do
    claim = add_claim()
    support(claim.id, 1.0)

    Ledger.add_evidence(
      [claim_id: claim.id, summary: "counter", direction: :contradict, strength: 0.6],
      @server
    )

    # The raw derive_status rule would settle this claim: admitted
    # weights are strength * 0.8 (manual ceiling), so support = 0.8,
    # contradict = 0.48, and 0.8 >= max(0.7, 0.48 * 1.5) with no attacks.
    metrics = Ledger.claim_metrics(claim.id, @server)
    assert metrics["support_score"] >= max(0.7, metrics["contradict_score"] * 1.5)
    assert metrics["open_attack_load"] < 0.25

    # The gate refuses: a live contradiction stands in the matrix row.
    assert {:blocked, reasons} = Ledger.consistency_pass(claim.id, @server)
    assert :unresolved_contradiction in reasons

    assert {:ok, settled} = Ledger.get_claim(claim.id, @server)
    assert settled.status == :contested
  end

  test "item 31: gate BLOCKS a settle when a low-severity open attack stands" do
    claim = add_claim()
    support(claim.id, 1.0)

    Ledger.add_attack(
      [claim_id: claim.id, description: "minor doubt", severity: 0.1],
      @server
    )

    # Raw rule tolerates this: open_attack_load = 0.1 / 2 = 0.05 < 0.25.
    metrics = Ledger.claim_metrics(claim.id, @server)
    assert metrics["open_attack_load"] < 0.25
    assert metrics["support_score"] >= 0.7

    assert {:ok, settled} = Ledger.get_claim(claim.id, @server)
    assert settled.status == :contested
  end

  test "item 31: gate passes a cleanly supported claim, which settles" do
    claim = add_claim()
    support(claim.id, 1.0)

    assert Ledger.consistency_pass(claim.id, @server) == :ok
    assert {:ok, settled} = Ledger.get_claim(claim.id, @server)
    assert settled.status == :supported
  end

  test "item 31: a resolved attack does not block the settle" do
    claim = add_claim()
    support(claim.id, 1.0)

    Ledger.add_attack(
      [claim_id: claim.id, description: "answered", severity: 0.9, status: :resolved],
      @server
    )

    assert {:ok, settled} = Ledger.get_claim(claim.id, @server)
    assert settled.status == :supported
  end

  test "item 30: Ledger API exposes matrix, revision edges and open directions" do
    claim = add_claim()
    ev = support(claim.id, 1.0)

    assert Ledger.label_matrix(@server) == %{claim.id => %{ev.id => :supports}}

    assert [edge] = Ledger.revision_edges(@server)
    assert edge.claim_id == claim.id
    assert edge.fixed == [:no_evidence]
    assert edge.broke == []
    assert edge.to_status == :supported

    assert [%{claim_id: cid, kind: :missing_counterevidence}] = Ledger.open_directions(@server)
    assert cid == claim.id
  end

  test "item 30: Policy consumes the register only when opted in" do
    claim = add_claim()

    plain = Policy.rank_actions(@server)
    boosted = Policy.rank_actions(@server, open_directions: true)

    plain_exp = Enum.find(plain, &(&1.claim_id == claim.id and &1.action_type == :run_experiment))

    boosted_exp =
      Enum.find(boosted, &(&1.claim_id == claim.id and &1.action_type == :run_experiment))

    assert plain_exp != nil and boosted_exp != nil
    assert boosted_exp.expected_information_gain > plain_exp.expected_information_gain
    assert boosted_exp.reason =~ "Open directions"
    refute plain_exp.reason =~ "Open directions"
  end
end
