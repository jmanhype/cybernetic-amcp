defmodule Cybernetic.Trust.PromotionGateStandingTest do
  @moduledoc """
  B4 wiring leg (2026-12-28): the standing hold. While
  the node's demotion machine holds it `:quarantined`,
  an otherwise auto-promotable decision is held to the
  human path with its receipt retained; every other
  outcome, and every config without a `:standing` key,
  decides exactly as before the wiring. Envelope
  fixture mirrors `promotion_gate_test.exs` (fixture
  key only, no real key material).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{EnvelopeVerify, PromotionGate}

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  defp envelope do
    env = %{
      "repos" => [
        %{
          "path_glob" => "cybernetic-amcp/**",
          "actions" => ["read_only", "branch", "commit_local"]
        },
        %{"path_glob" => "vaos-fleet-jay-test/**", "actions" => ["read_only"]}
      ],
      "spend" => %{"currency" => "USD", "total_cap" => 0, "per_item_cap" => 0},
      "external" => %{"domains" => [], "enabled" => false},
      "denied_actions" => ["push", "merge", "external", "spend"],
      "expiry_review_date" => "2027-01-25",
      "signature_alg" => "hmac-sha256",
      "key_id" => "anchor-2026-12",
      "signer" => "Jay Guthrie",
      "signed_at" => "2026-12-16T04:07:06Z"
    }

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp promotion(repo, standing) do
    %{envelope: envelope(), keys: @keys, repo: repo, now: @now, standing: standing}
  end

  test "quarantined standing holds an approved decision to the human path, receipt kept" do
    result = PromotionGate.decide(:verified, promotion("cybernetic-amcp/fleet", :quarantined))

    assert result.status == :human_promotion
    assert result.held_by == :standing_quarantine
    assert result.receipt["verdict"] == "approved"
    assert result.receipt["action"] == "commit_local"
  end

  test "graduated standing auto-promotes exactly as before, no hold marker" do
    result = PromotionGate.decide(:verified, promotion("cybernetic-amcp/fleet", :graduated))

    assert result.status == :auto_promotable
    refute Map.has_key?(result, :held_by)
  end

  test "quarantined standing does not soften a refusal" do
    result = PromotionGate.decide(:verified, promotion("vaos-fleet-jay-test/fleet", :quarantined))

    assert result.status == :promotion_blocked
    assert result.receipt["verdict"] == "refused"
    refute Map.has_key?(result, :held_by)
  end

  test "quarantined standing never launders a human_required flag" do
    assert %{status: :human_required, receipt: nil} =
             PromotionGate.decide(:human_required, promotion("cybernetic-amcp", :quarantined))
  end

  test "quarantined standing with no envelope configured keeps the legacy human path" do
    assert result = PromotionGate.decide(:verified, %{standing: :quarantined})
    assert result == %{status: :human_promotion, receipt: nil}
  end

  test "quarantined standing leaves rejected and incomplete untouched" do
    for status <- [:rejected, :incomplete] do
      assert %{status: :not_promotable} =
               PromotionGate.decide(status, promotion("cybernetic-amcp", :quarantined))
    end
  end
end
