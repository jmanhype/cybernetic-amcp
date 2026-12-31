defmodule Cybernetic.Trust.Kernel.HTTPTest do
  @moduledoc """
  The kernel HTTP transport against a stub speaking the
  implemented kernel contract at b55995ba exactly: statuses,
  the {"error", "code"} refusal shape, audit references.
  The real-binary loopback proof is recorded in the
  live-blockers integration report. Every token and secret
  here is an obvious fake.
  """

  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{AuditRef, Credential, Intent}
  alias Cybernetic.Trust.Kernel.HTTP

  @now ~U[2026-12-09 21:30:00Z]

  setup do
    stub = :"trust_kernel_#{System.unique_integer([:positive])}"

    {:ok, client} =
      HTTP.new(%{
        base_url: "http://kernel.invalid",
        api_secret: "fake-test-secret",
        req_options: [plug: {Req.Test, stub}]
      })

    {:ok, intent} =
      Intent.new(%{
        agent_id: "vaos-fleet",
        action: "github.issue.comment",
        resource: "owner/repo",
        parameters: %{"trigger_identity" => "fleet:v1:owner/repo:issues:7:v1"}
      })

    %{stub: stub, client: client, intent: intent}
  end

  defp fake_jwt(claims) do
    encode = fn map -> map |> Jason.encode!() |> Base.url_encode64(padding: false) end
    encode.(%{"alg" => "HS256", "typ" => "JWT"}) <> "." <> encode.(claims) <> ".fake-signature"
  end

  defp claims(intent, fingerprint, overrides \\ %{}) do
    iat = DateTime.to_unix(@now)

    Map.merge(
      %{
        "agent_id" => intent.agent_id,
        "intent_fingerprint" => fingerprint,
        "jti" => "fake-token-1",
        "sub" => intent.agent_id,
        "iat" => iat,
        "nbf" => iat,
        "exp" => iat + 60
      },
      overrides
    )
  end

  defp stub_token(stub, test_pid, body) do
    Req.Test.stub(stub, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      auth = Plug.Conn.get_req_header(conn, "authorization")
      send(test_pid, {:kernel_request, conn.request_path, Jason.decode!(raw), auth})
      Req.Test.json(conn, body)
    end)
  end

  defp stub_reply(stub, test_pid, status, body) do
    Req.Test.stub(stub, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      auth = Plug.Conn.get_req_header(conn, "authorization")
      send(test_pid, {:kernel_request, conn.request_path, Jason.decode!(raw), auth})
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
    end)
  end

  defp credential(intent, fingerprint) do
    %Credential{
      token: "fake-ephemeral-test-token",
      token_id: "fake-token-1",
      agent_id: intent.agent_id,
      fingerprint: fingerprint,
      issued_at: @now,
      expires_at: DateTime.add(@now, 60, :second)
    }
  end

  defp audit_fields(id) do
    %{
      "audit_id" => id,
      "audit_attestation" => String.duplicate("a", 64),
      "audit_signature" => "fake-audit-signature"
    }
  end

  defp verified_body(fingerprint, overrides \\ %{}) do
    Map.merge(
      Map.merge(
        %{
          "verified" => true,
          "agent_id" => "vaos-fleet",
          "token_id" => "fake-token-1",
          "intent_hash" => fingerprint,
          "issued_at" => "2026-12-09T21:30:00Z",
          "expires_at" => "2026-12-09T21:31:00Z",
          "ttl_seconds" => 60
        },
        audit_fields("verify-audit-1")
      ),
      overrides
    )
  end

  test "a client without a secret is refused: no unauthenticated dev mode" do
    assert {:error, {:invalid_kernel_client, :api_secret_required}} =
             HTTP.new(%{base_url: "http://kernel.invalid", api_secret: ""})
  end

  test "obtain posts the kernel's shape and binds the returned claims", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    {:ok, declaration} = HTTP.declare_intent(client, intent)

    stub_token(stub, self(), %{
      "token" => fake_jwt(claims(intent, declaration.fingerprint)),
      "token_id" => "fake-token-1",
      "agent_id" => "vaos-fleet",
      "expires_at" => "2026-12-09T21:31:00Z",
      "ttl_seconds" => 60,
      "audit_id" => "issue-audit-1",
      "audit_attestation" => String.duplicate("a", 64),
      "audit_signature" => "fake-audit-signature"
    })

    assert {:ok, %Credential{} = credential} = HTTP.obtain_credential(client, declaration)
    assert credential.fingerprint == declaration.fingerprint
    assert DateTime.diff(credential.expires_at, credential.issued_at) == 60
    refute inspect(credential) =~ credential.token
    refute Map.has_key?(Credential.public_record(credential), :token)
    assert credential.audit_ref.audit_id == "issue-audit-1"
    assert credential.audit_ref.signature == "fake-audit-signature"
    assert Credential.public_record(credential).audit_ref.audit_id == "issue-audit-1"

    assert_received {:kernel_request, "/api/token", body, ["Bearer " <> _secret]}
    assert body["agent_id"] == "vaos-fleet"
    assert body["intent_hash"] == declaration.fingerprint
    assert body["action_type"] == "github.issue.comment"
  end

  test "a credential for another fingerprint, or with another lifetime, is refused", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    {:ok, declaration} = HTTP.declare_intent(client, intent)

    stub_token(stub, self(), %{
      "token" => fake_jwt(claims(intent, String.duplicate("0", 64))),
      "token_id" => "fake-token-1",
      "ttl_seconds" => 60
    })

    assert {:error, :fingerprint_mismatch} = HTTP.obtain_credential(client, declaration)

    stub_token(stub, self(), %{
      "token" => fake_jwt(claims(intent, declaration.fingerprint)),
      "token_id" => "fake-token-1",
      "ttl_seconds" => 300
    })

    assert {:error, {:invalid_ttl, 300}} = HTTP.obtain_credential(client, declaration)

    # An issuance without its audit reference is not accepted.
    stub_token(stub, self(), %{
      "token" => fake_jwt(claims(intent, declaration.fingerprint)),
      "token_id" => "fake-token-1",
      "ttl_seconds" => 60
    })

    assert {:error, :malformed_kernel_token_response} =
             HTTP.obtain_credential(client, declaration)
  end

  test "local claims refuse expired and mis-bound credentials before any round trip", %{
    client: client,
    intent: intent
  } do
    # No stub is registered: a round trip would raise, so these
    # refusals are provably local.
    fingerprint = Intent.fingerprint(intent)
    credential = credential(intent, fingerprint)

    assert {:error, :credential_expired} =
             HTTP.verify_credential(
               client,
               credential,
               fingerprint,
               DateTime.add(@now, 61, :second)
             )

    assert {:error, :fingerprint_mismatch} =
             HTTP.verify_credential(client, credential, String.duplicate("0", 64), @now)
  end

  test "verify posts the implemented shape and accepts only the audited matching verdict", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    fingerprint = Intent.fingerprint(intent)
    credential = credential(intent, fingerprint)
    stub_reply(stub, self(), 200, verified_body(fingerprint))

    # The validated verification audit reference comes back
    # for the loop's audit chain — not validated and dropped.
    assert {:ok, %AuditRef{} = verification} =
             HTTP.verify_credential(client, credential, fingerprint, @now)

    assert verification.audit_id == "verify-audit-1"
    assert verification.attestation == String.duplicate("a", 64)
    assert verification.signature == "fake-audit-signature"
    refute inspect(verification) =~ "fake-ephemeral-test-token"
    assert_received {:kernel_request, "/api/token/verify", body, ["Bearer " <> _secret]}
    assert body["agent_id"] == "vaos-fleet"
    assert body["intent_hash"] == fingerprint
    assert body["token"] == "fake-ephemeral-test-token"
    assert map_size(body) == 3
  end

  test "every implemented verify refusal is typed from its code, token-free", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    fingerprint = Intent.fingerprint(intent)
    credential = credential(intent, fingerprint)

    refusals = [
      {401, "unauthorized", :unauthorized},
      {503, "api_secret_not_configured", :api_secret_not_configured},
      {405, "method_not_allowed", :method_not_allowed},
      {400, "invalid_json", :invalid_json},
      {400, "invalid_request", :invalid_request},
      {404, "agent_not_found", :agent_not_found},
      {401, "token_expired", :token_expired},
      {401, "token_not_yet_valid", :token_not_yet_valid},
      {401, "invalid_signature", :invalid_signature},
      {401, "invalid_ttl", :invalid_ttl},
      {401, "token_revoked", :token_revoked},
      {401, "invalid_token", :invalid_token},
      {403, "fingerprint_mismatch", :fingerprint_mismatch},
      {403, "agent_mismatch", :agent_mismatch},
      {500, "audit_record_failed", :audit_record_failed}
    ]

    for {status, code, typed} <- refusals do
      stub_reply(stub, self(), status, %{"error" => "refused", "code" => code})

      assert {:error, {:kernel_refusal, ^typed, ^status}} =
               error =
               HTTP.verify_credential(client, credential, fingerprint, @now)

      refute inspect(error) =~ "fake-ephemeral-test-token"
      assert_received {:kernel_request, "/api/token/verify", _body, _auth}
    end
  end

  test "unknown codes and malformed verify successes fail closed", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    fingerprint = Intent.fingerprint(intent)
    credential = credential(intent, fingerprint)

    stub_reply(stub, self(), 401, %{"error" => "?", "code" => "some_future_code"})

    assert {:error, {:kernel_unknown_refusal, 401}} =
             HTTP.verify_credential(client, credential, fingerprint, @now)

    for {overrides, expected} <- [
          {%{"token_id" => "another-token"}, :credential_id_mismatch},
          {%{"agent_id" => "another-agent"}, :credential_agent_mismatch},
          {%{"intent_hash" => String.duplicate("0", 64)}, :fingerprint_mismatch},
          {%{"ttl_seconds" => 300}, :invalid_ttl},
          {%{"verified" => false}, :malformed_kernel_verify_response},
          {%{"expires_at" => "2026-12-09T21:35:00Z"}, :malformed_kernel_verify_response}
        ] do
      stub_reply(stub, self(), 200, verified_body(fingerprint, overrides))
      assert {:error, ^expected} = HTTP.verify_credential(client, credential, fingerprint, @now)
    end

    # An unaudited "verified" is not a verdict.
    stub_reply(stub, self(), 200, Map.drop(verified_body(fingerprint), ["audit_id"]))

    assert {:error, :malformed_kernel_verify_response} =
             HTTP.verify_credential(client, credential, fingerprint, @now)
  end

  test "registration: 201 created with audit ref, 200 idempotent, 409 conflict", %{
    stub: stub,
    client: client
  } do
    agent = %{
      "agent_id" => "vaos-fleet",
      "name" => "VAOS Fleet",
      "persona" => "",
      "state" => "IDLE",
      "roles" => [],
      "capabilities" => [],
      "reputation_score" => 0,
      "metadata" => %{}
    }

    attrs = %{agent_id: "vaos-fleet", name: "VAOS Fleet"}

    stub_reply(
      stub,
      self(),
      201,
      Map.merge(
        %{"registered" => true, "created" => true, "agent_id" => "vaos-fleet", "agent" => agent},
        audit_fields("register-audit-1")
      )
    )

    assert {:ok, created} = HTTP.register_agent(client, attrs)
    assert created.created
    assert created.agent == agent
    assert created.audit_ref.audit_id == "register-audit-1"
    assert_received {:kernel_request, "/api/agents", body, ["Bearer " <> _secret]}
    assert body == %{"agent_id" => "vaos-fleet", "name" => "VAOS Fleet"}

    stub_reply(stub, self(), 200, %{
      "registered" => true,
      "created" => false,
      "agent_id" => "vaos-fleet",
      "agent" => agent
    })

    assert {:ok, standing} = HTTP.register_agent(client, attrs)
    refute standing.created
    assert standing.audit_ref == nil

    stub_reply(stub, self(), 409, %{"error" => "agent exists", "code" => "agent_conflict"})
    assert {:error, {:kernel_refusal, :agent_conflict, 409}} = HTTP.register_agent(client, attrs)

    stub_reply(stub, self(), 503, %{
      "error" => "api secret not configured",
      "code" => "api_secret_not_configured"
    })

    assert {:error, {:kernel_refusal, :api_secret_not_configured, 503}} =
             HTTP.register_agent(client, attrs)

    # Kernel-assigned fields are refused locally, never dropped.
    assert {:error, {:invalid_agent_registration, :unknown_fields}} =
             HTTP.register_agent(client, Map.put(attrs, :reputation_score, 99))

    assert {:error, {:invalid_agent_registration, :name_required}} =
             HTTP.register_agent(client, %{agent_id: "vaos-fleet"})

    # Status/body disagreement is malformed, not a registration.
    stub_reply(stub, self(), 200, %{
      "registered" => true,
      "created" => true,
      "agent_id" => "vaos-fleet",
      "agent" => agent
    })

    assert {:error, :malformed_kernel_registration_response} = HTTP.register_agent(client, attrs)
  end

  test "audit confirmation carries the hash-chained reference back", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    fingerprint = Intent.fingerprint(intent)

    credential = %Credential{
      token: "fake-ephemeral-test-token",
      token_id: "fake-token-1",
      agent_id: intent.agent_id,
      fingerprint: fingerprint,
      issued_at: @now,
      expires_at: DateTime.add(@now, 60, :second)
    }

    stub_token(stub, self(), %{
      "confirmed" => true,
      "audit_id" => "http-audit-1",
      "signature" => "fake-signature",
      "attestation" => String.duplicate("a", 64)
    })

    assert {:ok, ref} =
             HTTP.record_audit(client, credential, %{
               action_id: "fleet:v1:owner/repo:issues:7:v1",
               context: %{"claim_id" => "claim_1"}
             })

    assert ref.audit_id == "http-audit-1"
    assert_received {:kernel_request, "/api/audit", body, _auth}
    assert body["intent_hash"] == fingerprint
    assert body["context"]["token_id"] == "fake-token-1"
    refute inspect(body) =~ "fake-ephemeral-test-token"
  end

  test "token refusals are typed from code; the pre-existing plain 401 maps too", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    {:ok, declaration} = HTTP.declare_intent(client, intent)

    stub_reply(stub, self(), 404, %{"error" => "agent not found", "code" => "agent_not_found"})

    assert {:error, {:kernel_refusal, :agent_not_found, 404}} =
             HTTP.obtain_credential(client, declaration)

    Req.Test.stub(stub, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/plain")
      |> Plug.Conn.send_resp(401, "unauthorized\n")
    end)

    assert {:error, {:kernel_refusal, :unauthorized, 401}} =
             HTTP.obtain_credential(client, declaration)
  end
end
