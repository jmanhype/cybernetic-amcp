defmodule Cybernetic.Trust.EnvelopePolicyTest do
  @moduledoc """
  B1 slice 2 (UNI-073v + UNI-9vdp): envelope policy gate +
  decision receipts. Fixture-signed envelope shaped like
  Jay's Decision 13 autonomy-enable envelope; fixture key
  only, no real key material.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify}

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{
    hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]
  }

  defp envelope(overrides \\ %{}) do
    env =
      Map.merge(
        %{
          "repos" => [
            %{
              "path_glob" => "cybernetic-amcp/**",
              "actions" => ["read_only", "branch", "commit_local"]
            },
            %{"path_glob" => "vaos-fleet-jay-test/**", "actions" => ["read_only"]},
            %{
              "path_glob" => "recastroom-studio/**",
              "actions" => ["read_only", "branch", "commit_local"]
            }
          ],
          "spend" => %{"currency" => "USD", "total_cap" => 0, "per_item_cap" => 0},
          "external" => %{"domains" => [], "enabled" => false},
          "denied_actions" => ["push", "merge", "external", "spend"],
          "expiry_review_date" => "2027-01-25",
          "signature_alg" => "hmac-sha256",
          "key_id" => "anchor-2026-12",
          "signer" => "Jay Guthrie",
          "signed_at" => "2026-12-16T04:07:06Z"
        },
        overrides
      )

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)

    signature =
      :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)

    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp decide(request, env \\ envelope()) do
    EnvelopePolicy.decide(env, request, @keys, @now)
  end

  test "in-envelope commit_local auto-approves with a valid receipt" do
    assert {:approved, receipt} =
             decide(%{"action" => "commit_local", "repo" => "cybernetic-amcp/fleet"})

    assert receipt["verdict"] == "approved"
    assert receipt["reasons"] == []
    assert receipt["envelope_hash"] == envelope()["full_coverage_hash"]
    assert :ok = EnvelopePolicy.validate_receipt(receipt)
  end

  test "denied actions refuse: push, merge, external, spend" do
    for action <- ~w(push merge external spend) do
      assert {:refused, receipt} = decide(%{"action" => action, "repo" => "cybernetic-amcp"})
      assert receipt["reasons"] == ["denied_action:#{action}"]
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end
  end

  test "agents cannot modify the envelope" do
    for action <- ~w(modify_envelope amend_envelope sign_envelope widen_envelope) do
      assert {:refused, receipt} = decide(%{"action" => action})
      assert receipt["reasons"] == ["envelope_immutable_to_agents"]
    end
  end

  test "read_only repo refuses commit_local; unknown repo refuses" do
    assert {:refused, r1} =
             decide(%{"action" => "commit_local", "repo" => "vaos-fleet-jay-test/fleet"})

    assert r1["reasons"] == ["repo_action_not_granted:commit_local"]

    assert {:refused, r2} = decide(%{"action" => "read_only", "repo" => "other-repo/x"})
    assert r2["reasons"] == ["repo_action_not_granted:read_only"]

    assert {:approved, _} =
             decide(%{"action" => "read_only", "repo" => "vaos-fleet-jay-test"})
  end

  test "any spend above the signed 0 cap refuses; external refuses disabled" do
    assert {:refused, r1} =
             decide(%{
               "action" => "commit_local",
               "repo" => "cybernetic-amcp",
               "spend_usd" => 1
             })

    assert r1["reasons"] == ["spend_above_cap"]

    assert {:refused, r2} =
             decide(%{
               "action" => "commit_local",
               "repo" => "cybernetic-amcp",
               "external_domain" => "example.com"
             })

    assert r2["reasons"] == ["external_disabled"]
  end

  test "tampered or expired envelope refuses everything" do
    tampered = Map.put(envelope(), "denied_actions", ["push"])

    assert {:refused, receipt} =
             decide(%{"action" => "commit_local", "repo" => "cybernetic-amcp"}, tampered)

    assert Enum.any?(receipt["reasons"], &String.starts_with?(&1, "envelope_unverified:"))

    expired = envelope(%{"expiry_review_date" => "2026-12-01"})

    assert {:refused, r2} =
             decide(%{"action" => "commit_local", "repo" => "cybernetic-amcp"}, expired)

    assert r2["reasons"] == ["envelope_unverified:envelope_expired"]
  end

  test "malformed requests refuse, never approve" do
    assert {:refused, _} = decide(%{})
    assert {:refused, _} = decide(%{"action" => "commit_local"})
    assert {:refused, _} = EnvelopePolicy.decide(envelope(), "push", @keys, @now)
  end

  test "receipt validation catches tampering" do
    {:approved, receipt} =
      decide(%{"action" => "branch", "repo" => "recastroom-studio"})

    assert :ok = EnvelopePolicy.validate_receipt(receipt)

    forged = Map.put(receipt, "action", "push")
    assert {:error, :receipt_hash_mismatch} = EnvelopePolicy.validate_receipt(forged)

    extra = Map.put(receipt, "signature", "deadbeef")
    assert {:error, :receipt_fields} = EnvelopePolicy.validate_receipt(extra)
  end

test "default-deny: unknown and autonomy_enable actions refuse (B1 gap fix)" do
    for action <- ["autonomy_enable", "deploy", "read", "commit", "Push", "push ", " commit_local"] do
      assert {:refused, receipt} = decide(%{"action" => action, "repo" => "recastroom-studio"})
      assert receipt["reasons"] == ["unknown_action"], action
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end
  end

  test "default-deny: malformed action values refuse" do
    for request <- [
          %{"action" => ""},
          %{"action" => nil},
          %{"action" => 42},
          %{"action" => ["commit_local"]},
          %{"action" => String.duplicate("x", 300)}
        ] do
      assert {:refused, receipt} = decide(request)
      assert receipt["verdict"] == "refused"
      assert "malformed_request" in receipt["reasons"]
    end
  end

  test "granted commit_local in recastroom-studio still approves" do
    assert {:approved, receipt} =
             decide(%{"action" => "commit_local", "repo" => "recastroom-studio"})

    assert receipt["reasons"] == []
    assert :ok = EnvelopePolicy.validate_receipt(receipt)
  end

test "refused receipts always validate so refusals can be audited" do
    assert {:refused, r1} =
             decide(%{"action" => "commit_local", "repo" => "recastroom-studio", "spend_usd" => -5})

    assert "malformed_spend" in r1["reasons"]
    assert r1["spend_usd"] == 0
    assert :ok = EnvelopePolicy.validate_receipt(r1)

    tampered = Map.delete(envelope(), "full_coverage_hash")

    assert {:refused, r2} =
             decide(%{"action" => "commit_local", "repo" => "recastroom-studio"}, tampered)

    assert :ok = EnvelopePolicy.validate_receipt(r2)
    assert {:refused, r3} = EnvelopePolicy.decide("not-a-map", %{"action" => "push"}, @keys, @now)
    assert :ok = EnvelopePolicy.validate_receipt(r3)
  end

  test "decision_id is deterministic for identical decisions" do
    request = %{"action" => "push", "repo" => "cybernetic-amcp"}
    {:refused, a} = decide(request)
    {:refused, b} = decide(request)
    assert a["decision_id"] == b["decision_id"]
    assert a["receipt_hash"] == b["receipt_hash"]
  end
end
