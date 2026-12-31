defmodule Cybernetic.Trust.PromotionGateTest do
  @moduledoc """
  B1 slice 3: envelope policy gate wired into the SDLC
  promotion path. Fixture-signed envelope shaped like
  Jay's Decision 13 autonomy-enable envelope; fixture
  key only, no real key material.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify, PromotionGate}

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  defp envelope(overrides \\ %{}) do
    env =
      Map.merge(
        %{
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
        },
        overrides
      )

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp promotion(repo, env \\ envelope()) do
    %{envelope: env, keys: @keys, repo: repo, now: @now}
  end

  test "verified + in-envelope commit_local auto-promotes with auditable receipt" do
    assert %{status: :auto_promotable, receipt: receipt} =
             PromotionGate.decide(:verified, promotion("cybernetic-amcp/fleet"))

    assert receipt["verdict"] == "approved"
    assert receipt["action"] == "commit_local"
    assert :ok = EnvelopePolicy.validate_receipt(receipt)
  end

  test "verified + read-only repo blocks promotion, refusal receipt kept" do
    assert %{status: :promotion_blocked, receipt: receipt} =
             PromotionGate.decide(:verified, promotion("vaos-fleet-jay-test/fleet"))

    assert receipt["verdict"] == "refused"
    assert receipt["reasons"] == ["repo_action_not_granted:commit_local"]
  end

  test "verified + tampered envelope blocks promotion" do
    tampered = Map.put(envelope(), "expiry_review_date", "2028-01-25")

    assert %{status: :promotion_blocked, receipt: receipt} =
             PromotionGate.decide(:verified, promotion("cybernetic-amcp", tampered))

    assert receipt["verdict"] == "refused"
  end

  test "human_required hygiene flag is never laundered by the envelope" do
    assert %{status: :human_required, receipt: nil} =
             PromotionGate.decide(:human_required, promotion("cybernetic-amcp"))
  end

  test "rejected and incomplete never promote" do
    for status <- [:rejected, :incomplete] do
      assert %{status: :not_promotable} =
               PromotionGate.decide(status, promotion("cybernetic-amcp"))
    end
  end

  test "unconfigured promotion keeps the legacy human path" do
    assert %{status: :human_promotion, receipt: nil} = PromotionGate.decide(:verified, nil)
    assert %{status: :human_promotion, receipt: nil} = PromotionGate.decide(:verified, %{})
  end

  test "pre-decided approved receipt promotes; forged or wrong-action receipt blocks" do
    {:approved, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "cybernetic-amcp"},
        @keys,
        @now
      )

    assert %{status: :auto_promotable} = PromotionGate.decide(:verified, %{receipt: receipt})

    forged = Map.put(receipt, "verdict", "approved") |> Map.put("repo", "vaos-fleet-jay-test")
    assert %{status: :promotion_blocked, receipt: nil} =
             PromotionGate.decide(:verified, %{receipt: forged})

    {:approved, read_receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "read_only", "repo" => "cybernetic-amcp"},
        @keys,
        @now
      )

    assert %{status: :promotion_blocked} =
             PromotionGate.decide(:verified, %{receipt: read_receipt})
  end

  # B1 slice 4 receipt-feed seam
  defp feed(receipt, overrides \\ %{}) do
    path =
      Path.join(
        System.tmp_dir!(),
        "promotion-feed-#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, Jason.encode!(Map.merge(receipt, %{"audit_seq" => 1, "ok" => true})))

    Map.merge(
      %{
        receipt_path: path,
        repo: "cybernetic-amcp",
        envelope_hash: receipt["envelope_hash"],
        max_age_seconds: 3600,
        now: @now
      },
      overrides
    )
  end

  defp approved_receipt(now \\ @now) do
    {:approved, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "cybernetic-amcp"},
        @keys,
        now
      )

    receipt
  end

  test "fresh receipt feed auto-promotes; stale/missing/mismatched feed fails closed to human" do
    receipt = approved_receipt()
    assert %{status: :auto_promotable} = PromotionGate.decide(:verified, feed(receipt))

    stale = approved_receipt(@now - 7200)
    assert %{status: :human_promotion, receipt: nil} =
             PromotionGate.decide(:verified, feed(stale))

    assert %{status: :human_promotion, receipt: nil} =
             PromotionGate.decide(:verified, feed(receipt, %{repo: "other-repo"}))

    assert %{status: :human_promotion, receipt: nil} =
             PromotionGate.decide(
               :verified,
               feed(receipt, %{envelope_hash: "sha256:" <> String.duplicate("0", 64)})
             )

    assert %{status: :human_promotion, receipt: nil} =
             PromotionGate.decide(
               :verified,
               feed(receipt, %{receipt_path: "/nonexistent/promotion-feed.json"})
             )
  end

  test "fresh refused receipt feed blocks promotion" do
    {:refused, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "vaos-fleet-jay-test"},
        @keys,
        @now
      )

    config = feed(receipt, %{repo: "vaos-fleet-jay-test"})
    assert %{status: :promotion_blocked} = PromotionGate.decide(:verified, config)
  end
end
