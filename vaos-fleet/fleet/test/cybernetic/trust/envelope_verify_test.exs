defmodule Cybernetic.Trust.EnvelopeVerifyTest do
  @moduledoc """
  UNI-f2i3 prep: envelope full-coverage hash + signature
  verification wiring. Fixture keys only; the embedded draft is
  the unsigned UNI-yrzo ENVELOPE-DRAFT (2026-12-14) and must
  reproduce its recorded full_coverage_hash exactly, then fail
  verification as unsigned — never pass.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.EnvelopeVerify

  @now DateTime.to_unix(~U[2026-12-14 12:00:00Z])
  @hmac_key String.duplicate("k", 32)

  @draft %{
    "status" => "DRAFT-UNSIGNED — NOT a Jay ruling, NOT signed, NOT active",
    "item_id" => "UNI-yrzo",
    "state" => "DRAFT",
    "content_hash" => "sha256:aa25156ce33e679a824505e931fdbea1ddf3656cd8b4d5d04844f211c69f4818",
    "repos" => [
      %{
        "path_glob" => "cybernetic-amcp/**",
        "actions" => ["read_only", "branch", "commit_local"]
      },
      %{"path_glob" => "vaos-fleet-jay-test/**", "actions" => ["read_only"]}
    ],
    "spend" => %{
      "currency" => "USD",
      "total_cap" => 0,
      "per_item_cap" => 0,
      "note" =>
        "Zero until Jay sets caps in ruling; non-zero spend is rejected by validator pre-signature. Token budget remains audited in-chain ceiling only (Dec14: 16M/16M settled, reservation basis)."
    },
    "external" => %{
      "domains" => [],
      "enabled" => false,
      "note" => "Default-deny; Jay must name domains/actions to enable."
    },
    "constitution_clauses" => [
      "kill",
      "audited_budget",
      "audit_evidence",
      "sandbox_isolation",
      "secret_hygiene",
      "fail_closed",
      "rollback"
    ],
    "jay_decisions_required" => [
      "repo/path list correct?",
      "any spend cap >0? (amounts)",
      "any external domain/action?",
      "signature scheme: ed25519 or hmac-sha256 (A2 anchor)",
      "expiry/review date"
    ],
    "signature" => nil,
    "signer" => nil,
    "signed_at" => nil,
    "expiry_review_date" =>
      "JAY_FILL: ISO date; NOTE impl content_hash binds repos/spend/external only — host must extend hash to expiry+constitution before signing, or Jay signs amended hash",
    "repo_note" => "Path globs are repo-relative; Jay confirms exact repo roots at signing.",
    "denied_actions" => ["push", "merge", "external", "spend", "autonomy_enable"],
    "denied_note" =>
      "Denied by this envelope even after signing; enabling any requires a new amended envelope + new hash + new signature. pr_draft dropped (needs push+external).",
    "signature_alg" => "JAY_FILL: ed25519 | hmac-sha256",
    "key_id" => "JAY_FILL: verification key / A2 anchor id",
    "signed_payload_spec" =>
      "UTF-8 bytes of full_coverage_hash string 'sha256:<64hex>'; host verify command recorded in ruling record at signing",
    "full_coverage_hash" =>
      "sha256:3177f0f3c49cb5fe6f42c6d012adbfe74eec95556d01fc7a1f1cd051e7ea62f1"
  }

  # A filled-in envelope as Jay's session would produce it, signed
  # with a fixture key in-test. Filling alg/key/expiry changes the
  # bound hash; the helper recomputes it before signing.
  defp filled(overrides) do
    env =
      Map.merge(
        @draft,
        Map.merge(
          %{
            "status" => "SIGNED",
            "state" => "SIGNED",
            "signer" => "fixture-signer",
            "signed_at" => "2026-12-14T12:00:00Z",
            "expiry_review_date" => "2027-01-14",
            "signature_alg" => "hmac-sha256",
            "key_id" => "fixture-hmac"
          },
          overrides
        )
      )

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    Map.put(env, "full_coverage_hash", hash)
  end

  defp hmac_sign(env) do
    mac =
      :crypto.mac(:hmac, :sha256, @hmac_key, env["full_coverage_hash"])
      |> Base.encode16(case: :lower)

    Map.put(env, "signature", mac)
  end

  defp hmac_keys(status \\ :active),
    do: %{hmac_keyring: [%{key_id: "fixture-hmac", key: @hmac_key, status: status}]}

  test "canonical JSON matches Python ensure_ascii vectors" do
    assert {:ok, ~S|{"a":"\u2014","b":[1,true,null]}|} =
             EnvelopeVerify.canonical_json(%{"b" => [1, true, nil], "a" => "—"})

    assert {:error, :unsupported_term} = EnvelopeVerify.canonical_json(%{"x" => 1.5})
  end

  test "unsigned draft reproduces its recorded full_coverage_hash" do
    assert {:ok, "sha256:3177f0f3c49cb5fe6f42c6d012adbfe74eec95556d01fc7a1f1cd051e7ea62f1"} =
             EnvelopeVerify.full_coverage_hash(@draft)
  end

  test "unsigned draft fails verification, never passes" do
    assert {:error, :unsigned_or_placeholder} =
             EnvelopeVerify.verify(@draft, hmac_keys(), @now)
  end

  test "hmac-signed filled envelope verifies; tampering fails" do
    env = filled(%{}) |> hmac_sign()
    assert :ok = EnvelopeVerify.verify(env, hmac_keys(), @now)

    tampered = put_in(env, ["spend", "total_cap"], 100)

    assert {:error, :full_coverage_hash_mismatch} =
             EnvelopeVerify.verify(tampered, hmac_keys(), @now)

    bad_sig = Map.put(env, "signature", String.duplicate("0", 64))
    assert {:error, :signature_mismatch} = EnvelopeVerify.verify(bad_sig, hmac_keys(), @now)
  end

  test "revoked hmac key verifies nothing; retired still verifies" do
    env = filled(%{}) |> hmac_sign()
    assert {:error, :key_revoked} = EnvelopeVerify.verify(env, hmac_keys(:revoked), @now)
    assert :ok = EnvelopeVerify.verify(env, hmac_keys(:retired), @now)
  end

  test "ed25519-signed filled envelope verifies; wrong key fails" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    {other_pub, _} = :crypto.generate_key(:eddsa, :ed25519)

    env = filled(%{"signature_alg" => "ed25519", "key_id" => "fixture-ed"})
    sig = :crypto.sign(:eddsa, :none, env["full_coverage_hash"], [priv, :ed25519])
    env = Map.put(env, "signature", Base.encode64(sig))

    assert :ok =
             EnvelopeVerify.verify(env, %{ed25519_public_keys: %{"fixture-ed" => pub}}, @now)

    assert {:error, :signature_mismatch} =
             EnvelopeVerify.verify(
               env,
               %{ed25519_public_keys: %{"fixture-ed" => other_pub}},
               @now
             )
  end

  test "autonomy_enable no longer required denied (Decision 13), others still required" do
    env = filled(%{"denied_actions" => ["push", "merge", "external", "spend"]}) |> hmac_sign()
    assert :ok = EnvelopeVerify.verify(env, hmac_keys(), @now)
  end

  test "expired envelope, weakened denied list, unknown alg fail closed" do
    expired = filled(%{"expiry_review_date" => "2026-12-01"}) |> hmac_sign()
    assert {:error, :envelope_expired} = EnvelopeVerify.verify(expired, hmac_keys(), @now)

    weakened = filled(%{"denied_actions" => ["push"]}) |> hmac_sign()

    assert {:error, :denied_actions_weakened} =
             EnvelopeVerify.verify(weakened, hmac_keys(), @now)

    none_alg = filled(%{"signature_alg" => "none"}) |> hmac_sign()
    assert {:error, :unknown_signature_alg} = EnvelopeVerify.verify(none_alg, hmac_keys(), @now)
  end

  test "non-string signer/signed_at and invalid UTF-8 fail closed" do
    env = filled(%{}) |> hmac_sign() |> Map.put("signer", false) |> Map.put("signed_at", false)

    assert {:error, :unsigned_or_placeholder} =
             EnvelopeVerify.verify(env, hmac_keys(), @now)

    bad_time = filled(%{}) |> hmac_sign() |> Map.put("signed_at", "whenever")
    assert {:error, :invalid_signed_at} = EnvelopeVerify.verify(bad_time, hmac_keys(), @now)
    assert {:error, :unsupported_term} = EnvelopeVerify.canonical_json(%{"x" => <<0xFF>>})
  end

  test "T4 coder rule: legacy alone and bounded triple verify; dual/partial/over-max refuse" do
    legacy = %{"T4_coder_admissions_per_day_never_auto_widens" => 10}
    env = filled(%{"threshold_values" => legacy}) |> hmac_sign()
    assert :ok = EnvelopeVerify.verify(env, hmac_keys(), @now)

    triple = %{
      "T4_coder_admissions_per_day_start" => 10,
      "T4_coder_auto_raise_step" => 10,
      "T4_coder_admissions_per_day_hard_max" => 50
    }

    env = filled(%{"threshold_values" => triple}) |> hmac_sign()
    assert :ok = EnvelopeVerify.verify(env, hmac_keys(), @now)

    dual = filled(%{"threshold_values" => Map.merge(legacy, triple)}) |> hmac_sign()
    assert {:error, :t4_dual_rule} = EnvelopeVerify.verify(dual, hmac_keys(), @now)

    dual_null =
      filled(%{
        "threshold_values" =>
          Map.put(triple, "T4_coder_admissions_per_day_never_auto_widens", nil)
      })
      |> hmac_sign()

    assert {:error, :t4_dual_rule} = EnvelopeVerify.verify(dual_null, hmac_keys(), @now)

    partial =
      filled(%{"threshold_values" => %{"T4_coder_admissions_per_day_start" => 10}})
      |> hmac_sign()

    assert {:error, :t4_malformed} = EnvelopeVerify.verify(partial, hmac_keys(), @now)

    over =
      filled(%{
        "threshold_values" => %{triple | "T4_coder_admissions_per_day_hard_max" => 500}
      })
      |> hmac_sign()

    assert {:error, :t4_malformed} = EnvelopeVerify.verify(over, hmac_keys(), @now)

    none = filled(%{"threshold_values" => %{}}) |> hmac_sign()
    assert {:error, :t4_malformed} = EnvelopeVerify.verify(none, hmac_keys(), @now)
  end
end
