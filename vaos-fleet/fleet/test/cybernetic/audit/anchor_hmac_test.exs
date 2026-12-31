defmodule Cybernetic.Audit.AnchorHmacTest do
  @moduledoc """
  UNI-wgkq prep: HMAC anchor authenticity + key lifecycle.
  Fixture keys only — never real credentials.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Audit.AnchorHmac

  @anchor "vaos-fleet-audit-anchor:v1:4581:" <>
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  @now 1_800_000_000
  @key_a String.duplicate("a", 32)
  @key_b String.duplicate("b", 32)

  defp ring(status \\ :active),
    do: [%{key_id: "fixture-a", key: @key_a, status: status}]

  test "sign then verify round-trips" do
    {:ok, proof} = AnchorHmac.sign(ring(), @anchor, @now)
    assert proof.key_id == "fixture-a"
    assert proof.alg == "hmac-sha256"
    assert :ok = AnchorHmac.verify(ring(), @anchor, proof, @now)
  end

  test "tampered anchor or mac fails closed" do
    {:ok, proof} = AnchorHmac.sign(ring(), @anchor, @now)
    other = String.replace(@anchor, ":4581:", ":4582:")
    assert {:error, :mac_mismatch} = AnchorHmac.verify(ring(), other, proof, @now)
    bad = %{proof | mac: String.duplicate("0", 64)}
    assert {:error, :mac_mismatch} = AnchorHmac.verify(ring(), @anchor, bad, @now)
  end

  test "malformed anchor cannot be signed or verified" do
    assert {:error, :malformed_anchor} = AnchorHmac.sign(ring(), "hello", @now)

    assert {:error, :malformed_anchor} =
             AnchorHmac.verify(
               ring(),
               "hello",
               %{key_id: "fixture-a", mac: "x", alg: "hmac-sha256"},
               @now
             )
  end

  test "retired key verifies but cannot sign; revoked verifies nothing" do
    {:ok, proof} = AnchorHmac.sign(ring(), @anchor, @now)
    assert :ok = AnchorHmac.verify(ring(:retired), @anchor, proof, @now)
    assert {:error, :no_active_key} = AnchorHmac.sign(ring(:retired), @anchor, @now)
    assert {:error, :key_revoked} = AnchorHmac.verify(ring(:revoked), @anchor, proof, @now)
  end

  test "rotation retires old key, old proofs still verify, new signs use new key" do
    {:ok, old_proof} = AnchorHmac.sign(ring(), @anchor, @now)

    {:ok, rotated} =
      AnchorHmac.rotate(ring(), %{key_id: "fixture-b", key: @key_b, status: :active})

    assert :ok = AnchorHmac.verify(rotated, @anchor, old_proof, @now)
    {:ok, new_proof} = AnchorHmac.sign(rotated, @anchor, @now)
    assert new_proof.key_id == "fixture-b"
    assert :ok = AnchorHmac.verify(rotated, @anchor, new_proof, @now)
  end

  test "rotation refuses reused key id; revoke is terminal and id-checked" do
    assert {:error, :duplicate_key_id} =
             AnchorHmac.rotate(ring(), %{key_id: "fixture-a", key: @key_b, status: :active})

    {:ok, proof} = AnchorHmac.sign(ring(), @anchor, @now)
    {:ok, revoked} = AnchorHmac.revoke(ring(), "fixture-a")
    assert {:error, :key_revoked} = AnchorHmac.verify(revoked, @anchor, proof, @now)
    assert {:error, :unknown_key_id} = AnchorHmac.revoke(ring(), "nope")
  end

  test "key windows fail closed on both sides" do
    future = [%{key_id: "fixture-a", key: @key_a, status: :active, not_before: @now + 10}]
    past = [%{key_id: "fixture-a", key: @key_a, status: :active, not_after: @now - 10}]
    assert {:error, :key_not_yet_valid} = AnchorHmac.sign(future, @anchor, @now)
    assert {:error, :key_expired} = AnchorHmac.sign(past, @anchor, @now)
  end

  test "keyring validation: short key, duplicate ids, two active" do
    assert {:error, :key_too_short} =
             AnchorHmac.validate_keyring([%{key_id: "x", key: "short", status: :active}])

    dup = ring() ++ ring()
    assert {:error, :duplicate_key_id} = AnchorHmac.validate_keyring(dup)

    two = ring() ++ [%{key_id: "fixture-b", key: @key_b, status: :active}]
    assert {:error, :multiple_active_keys} = AnchorHmac.validate_keyring(two)
  end

  test "unknown key id and malformed proof fail closed" do
    {:ok, proof} = AnchorHmac.sign(ring(), @anchor, @now)

    assert {:error, :unknown_key_id} =
             AnchorHmac.verify(ring(), @anchor, %{proof | key_id: "ghost"}, @now)

    assert {:error, :malformed_proof} = AnchorHmac.verify(ring(), @anchor, %{}, @now)

    assert {:error, :malformed_proof} =
             AnchorHmac.verify(ring(), @anchor, %{proof | alg: "none"}, @now)
  end
end
