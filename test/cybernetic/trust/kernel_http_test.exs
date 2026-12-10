defmodule Cybernetic.Trust.Kernel.HTTPTest do
  @moduledoc """
  The kernel HTTP transport against a stub speaking the
  kernel's shapes at master b97db595. No live kernel: that
  proof is owed, and the transport's moduledoc says so.
  Every token and secret here is an obvious fake.
  """

  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{Credential, Intent}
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
      "ttl_seconds" => 60
    })

    assert {:ok, %Credential{} = credential} = HTTP.obtain_credential(client, declaration)
    assert credential.fingerprint == declaration.fingerprint
    assert DateTime.diff(credential.expires_at, credential.issued_at) == 60
    refute inspect(credential) =~ credential.token
    refute Map.has_key?(Credential.public_record(credential), :token)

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
  end

  test "verify fails closed over HTTP, and refuses expired claims for their own reason", %{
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

    assert {:error, :kernel_verify_not_exposed_over_http} =
             HTTP.verify_credential(client, credential, fingerprint, @now)

    assert {:error, :credential_expired} =
             HTTP.verify_credential(client, credential, fingerprint, DateTime.add(@now, 61, :second))

    assert {:error, :fingerprint_mismatch} =
             HTTP.verify_credential(client, credential, String.duplicate("0", 64), @now)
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

  test "a kernel refusal is carried as status and message, never a body dump", %{
    stub: stub,
    client: client,
    intent: intent
  } do
    {:ok, declaration} = HTTP.declare_intent(client, intent)

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "agent not found"})
    end)

    assert {:error, {:kernel_http, 404, "agent not found"}} =
             HTTP.obtain_credential(client, declaration)
  end
end
