defmodule Vaos.Ledger.Epistemic.GroundedSemanticsTest do
  @moduledoc """
  Item 34 (P3): Dung grounded semantics as a derived view.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{GroundedSemantics, Models}

  defp claim(id), do: Models.Claim.new(id: id, title: id, statement: id)

  defp attack(claim_id, target_id, opts \\ []) do
    Models.Attack.new(
      claim_id: claim_id,
      description: "attack",
      target_kind: Keyword.get(opts, :target_kind, "claim"),
      target_id: target_id,
      status: Keyword.get(opts, :status, :open),
      attack_kind: Keyword.get(opts, :attack_kind, :rebut)
    )
  end

  describe "label/2" do
    test "an unattacked claim is :in" do
      labels = GroundedSemantics.label([claim("a")], [])
      assert labels == %{"a" => :in}
    end

    test "a claim with an open unattributed attack is :out" do
      labels = GroundedSemantics.label([claim("a")], [attack("a", "")])
      assert labels == %{"a" => :out}
    end

    test "mutual-attack cycle leaves both claims :undecided" do
      attacks = [attack("a", "b"), attack("b", "a")]
      labels = GroundedSemantics.label([claim("a"), claim("b")], attacks)
      assert labels == %{"a" => :undecided, "b" => :undecided}
    end

    test "a three-cycle is :undecided, but an outside attacker breaks it" do
      claims = [claim("a"), claim("b"), claim("c")]
      cycle = [attack("a", "b"), attack("b", "c"), attack("c", "a")]
      labels = GroundedSemantics.label(claims, cycle)
      assert labels == %{"a" => :undecided, "b" => :undecided, "c" => :undecided}

      labels = GroundedSemantics.label(claims, [attack("a", "") | cycle])
      # "a" is defeated by the unattacked external attack; "b" is attacked
      # only by "a" (:out), so "b" is :in; "c" is attacked by "b" (:in).
      assert labels == %{"a" => :out, "b" => :in, "c" => :out}
    end

    test "chain: a attacks b, b attacks c — a and c are :in, b is :out" do
      claims = [claim("a"), claim("b"), claim("c")]
      labels = GroundedSemantics.label(claims, [attack("a", "b"), attack("b", "c")])
      assert labels == %{"a" => :in, "b" => :out, "c" => :in}
    end

    test "resolved attacks do not count" do
      labels = GroundedSemantics.label([claim("a")], [attack("a", "", status: :resolved)])
      assert labels == %{"a" => :in}
    end

    test "attacks on evidence/assumptions of a claim still attack the claim" do
      attacks = [attack("a", "evid_1", target_kind: "evidence", attack_kind: :undermine)]
      labels = GroundedSemantics.label([claim("a")], attacks)
      assert labels == %{"a" => :out}
    end

    test "grounded_extension/2 returns exactly the :in claim ids" do
      claims = [claim("a"), claim("b"), claim("c")]
      ext = GroundedSemantics.grounded_extension(claims, [attack("a", "b"), attack("b", "c")])
      assert MapSet.equal?(ext, MapSet.new(["a", "c"]))
    end

    test "settled?/2 is true only when every claim is decided and :in claims are unattacked-in" do
      assert GroundedSemantics.settled?([claim("a")], [])

      refute GroundedSemantics.settled?([claim("a"), claim("b")], [
               attack("a", "b"),
               attack("b", "a")
             ])
    end
  end

  describe "plain-map (snapshot-shaped) input" do
    test "accepts string-keyed maps for claims and attacks" do
      claims = [%{"id" => "a"}, %{"id" => "b"}]

      attacks = [
        %{"claim_id" => "a", "target_id" => "b", "target_kind" => "claim", "status" => "open"}
      ]

      assert GroundedSemantics.label(claims, attacks) == %{"a" => :in, "b" => :out}
    end

    test "label_snapshot/1 accepts a claims/attacks map" do
      snapshot = %{
        claims: [claim("a"), claim("b")],
        attacks: [attack("a", "b"), attack("b", "a")]
      }

      assert GroundedSemantics.label_snapshot(snapshot) == %{
               "a" => :undecided,
               "b" => :undecided
             }
    end
  end
end
