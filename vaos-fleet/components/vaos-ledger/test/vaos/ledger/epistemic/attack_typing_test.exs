defmodule Vaos.Ledger.Epistemic.AttackTypingTest do
  @moduledoc """
  Item 35 (P3): ASPIC+ attack typing.

  `Attack.attack_kind` is a typed enum — :undermine / :rebut / :undercut —
  while the pre-existing free-form `target_kind` (the *kind of entity*
  `target_id` points at: "claim", "evidence", "assumption", ...) is kept
  untouched so existing callers and persisted files do not break.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Models

  describe "attack_kind enum" do
    test "defaults to :rebut (an attack on a claim attacks its conclusion)" do
      atk = Models.Attack.new(claim_id: "c", description: "d")
      assert atk.attack_kind == :rebut
    end

    test "accepts each ASPIC+ kind as an atom" do
      for kind <- [:undermine, :rebut, :undercut] do
        atk = Models.Attack.new(claim_id: "c", description: "d", attack_kind: kind)
        assert atk.attack_kind == kind
      end
    end

    test "accepts each ASPIC+ kind as a string (persisted/JSON form)" do
      for {str, atom} <- [{"undermine", :undermine}, {"rebut", :rebut}, {"undercut", :undercut}] do
        atk = Models.Attack.new(claim_id: "c", description: "d", attack_kind: str)
        assert atk.attack_kind == atom
      end
    end

    test "invalid attack_kind raises ArgumentError at construction" do
      assert_raise ArgumentError, fn ->
        Models.Attack.new(claim_id: "c", description: "d", attack_kind: :sideways)
      end

      assert_raise ArgumentError, fn ->
        Models.Attack.new(claim_id: "c", description: "d", attack_kind: "claim")
      end

      assert_raise ArgumentError, fn ->
        Models.Attack.new(claim_id: "c", description: "d", attack_kind: 42)
      end
    end

    test "the enum is exposed for callers/serializers" do
      assert Models.Attack.attack_kinds() == [:undermine, :rebut, :undercut]
    end
  end

  describe "backwards compatibility" do
    test "legacy construction with only target_kind still works and is preserved" do
      atk =
        Models.Attack.new(
          claim_id: "c",
          description: "d",
          target_kind: "claim",
          target_id: "c"
        )

      assert atk.target_kind == "claim"
      assert atk.target_id == "c"
      assert atk.attack_kind == :rebut
    end

    test "severity clamping (item 3) still applies alongside attack_kind" do
      atk =
        Models.Attack.new(claim_id: "c", description: "d", severity: 7.0, attack_kind: :undercut)

      assert atk.severity == 1.0
      assert atk.attack_kind == :undercut
    end
  end
end
