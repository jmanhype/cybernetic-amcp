defmodule Cybernetic.Trust.Kernel.HTTP do
  @moduledoc """
  `Cybernetic.Trust.Kernel` over vaos-kernel's real HTTP
  surface, as implemented at kernel commit `b55995ba`
  (branch `product/http-verify-registration`,
  `cmd/kernel/legacy_http.go`):

  * `POST /api/agents` — strict-Bearer, idempotent legacy
    agent registration. 201 when created, 200 when the same
    agent and attributes already stand, 409
    `agent_conflict` when the id stands with different
    attributes. The kernel registry `main` uses is
    in-memory, so registration does not survive a kernel
    restart.
  * `POST /api/token` — `{agent_id, intent_hash, action_type}`
    in, the 60-second credential plus the issuance audit
    reference (`audit_id`, `audit_attestation`,
    `audit_signature`) out.
  * `POST /api/token/verify` — `{agent_id, token, intent_hash}`
    in, the kernel verifier's own verdict out (HS256
    signature, exact 60-second lifetime, registry state,
    fingerprint bindings), with the `token_verified` audit
    reference. The token is never echoed by the kernel and
    never placed in a record, log, or error here.
  * `POST /api/audit` — the ALCOA+ confirmation, returning
    `{confirmed, audit_id, signature, attestation}`.

  All sit behind `Authorization: Bearer <VAOS_API_SECRET>`.
  The new kernel routes refuse an unset secret with 503
  `api_secret_not_configured` (no dev mode); pre-existing
  routes still tolerate an unset secret kernel-side, which
  this client does not — `new/1` refuses a client without
  one. Errors carry the kernel's stable `code`, mapped
  through a closed table to typed refusals; an unknown code
  or a malformed success fails closed and is never treated
  as a verdict. The two pre-existing routes' plain-text 401
  maps to the same `:unauthorized` refusal.

  Recorded kernel limit, preserved not papered over: a
  successful verify marks the token used, but the existing
  verifier does not refuse a second verification inside
  the 60 seconds. Single-use enforcement is an owner
  ruling and a named kernel change, not a client claim.

  ## Registration call site (not wired into boot)

  `register_agent/2` is for the explicitly enabled trust
  path's host: when an owner enables the trust loop for a
  deployment, the host registers the fleet agent
  idempotently at that startup (200 or 201 both good; 409
  is a real configuration conflict — stop), because the
  kernel registry is in-memory. Nothing here registers on
  application boot, and the trust loop stays default-off
  with no admission wiring.

  Live status: shapes are tested hermetically against a
  `Req.Test` stub speaking the implemented contract, and
  the client was proven locally against the real kernel
  binary on loopback (registration, issuance, verify,
  refusals, expiry, and an explicitly enabled loop run) —
  see the live-blockers integration report. No deployed
  kernel has been called.
  """

  @behaviour Cybernetic.Trust.Kernel

  alias Cybernetic.Trust.{AuditRef, Credential, Intent, Kernel}

  @derive {Inspect, except: [:api_secret]}
  @enforce_keys [:base_url, :api_secret]
  defstruct [:base_url, :api_secret, req_options: [], receive_timeout: 5_000]

  @type t :: %__MODULE__{
          base_url: String.t(),
          api_secret: String.t(),
          req_options: keyword(),
          receive_timeout: pos_integer()
        }

  @type agent_attrs :: %{
          required(:agent_id) => String.t(),
          required(:name) => String.t(),
          optional(:persona) => String.t(),
          optional(:roles) => [map()],
          optional(:capabilities) => [map()],
          optional(:metadata) => %{optional(String.t()) => String.t()}
        }

  @type registration :: %{
          registered: true,
          created: boolean(),
          agent_id: String.t(),
          agent: map(),
          audit_ref: AuditRef.t() | nil
        }

  # The kernel's stable wire codes, closed: a code outside
  # this table is an unknown refusal, never a new atom and
  # never a success.
  @known_codes %{
    "unauthorized" => :unauthorized,
    "api_secret_not_configured" => :api_secret_not_configured,
    "method_not_allowed" => :method_not_allowed,
    "invalid_json" => :invalid_json,
    "invalid_request" => :invalid_request,
    "agent_not_found" => :agent_not_found,
    "token_expired" => :token_expired,
    "token_not_yet_valid" => :token_not_yet_valid,
    "invalid_signature" => :invalid_signature,
    "invalid_ttl" => :invalid_ttl,
    "token_revoked" => :token_revoked,
    "invalid_token" => :invalid_token,
    "fingerprint_mismatch" => :fingerprint_mismatch,
    "agent_mismatch" => :agent_mismatch,
    "audit_record_failed" => :audit_record_failed,
    "agent_conflict" => :agent_conflict,
    "registration_failed" => :registration_failed,
    "token_issue_failed" => :token_issue_failed
  }

  @agent_fields [:agent_id, :name, :persona, :roles, :capabilities, :metadata]

  @doc """
  Build a client. `base_url` and a non-empty `api_secret` are
  required — the secret is supplied by the host's runtime
  configuration, never read from the environment here, never
  logged, and excluded from `Inspect`. `req_options` is the
  test seam (`plug: {Req.Test, name}`) and the host's place
  for TLS options.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, {:invalid_kernel_client, atom()}}
  def new(attrs) do
    client = struct(__MODULE__, Map.new(attrs))

    cond do
      not non_empty?(client.base_url) ->
        {:error, {:invalid_kernel_client, :base_url_required}}

      not non_empty?(client.api_secret) ->
        {:error, {:invalid_kernel_client, :api_secret_required}}

      true ->
        {:ok, %{client | base_url: String.trim_trailing(client.base_url, "/")}}
    end
  end

  @doc """
  Register the fleet agent idempotently (`POST /api/agents`).

  201 created (with the `agent_registered` audit reference)
  and 200 already-standing are both success; 409
  `agent_conflict` is a typed refusal and the standing
  identity is untouched kernel-side. Only the kernel's
  registrable fields are accepted here — `state`,
  `reputation_score`, and `last_active` are the kernel's to
  assign, and an unknown field is refused rather than
  silently dropped. See the moduledoc for the call site:
  explicitly enabled trust startup, never application boot.
  """
  @spec register_agent(t(), agent_attrs()) :: {:ok, registration()} | {:error, term()}
  def register_agent(%__MODULE__{} = client, attrs) when is_map(attrs) do
    with :ok <- require_agent_attrs(attrs),
         {:ok, status, response} <- post(client, "/api/agents", attrs, [200, 201]) do
      registration_from_response(status, response, attrs.agent_id)
    end
  end

  @impl Kernel
  @spec declare_intent(t(), Intent.t()) :: {:ok, Kernel.declaration()} | {:error, term()}
  def declare_intent(%__MODULE__{}, %Intent{} = intent), do: Kernel.declare(intent)

  @impl Kernel
  @spec obtain_credential(t(), Kernel.declaration()) :: {:ok, Credential.t()} | {:error, term()}
  def obtain_credential(%__MODULE__{} = client, %{intent: intent, fingerprint: fingerprint}) do
    body = %{
      agent_id: intent.agent_id,
      intent_hash: fingerprint,
      action_type: intent.action
    }

    with {:ok, 200, response} <- post(client, "/api/token", body) do
      credential_from_response(response, intent, fingerprint)
    end
  end

  @impl Kernel
  @spec verify_credential(t(), Credential.t(), String.t(), DateTime.t()) ::
          {:ok, AuditRef.t()} | {:error, term()}
  def verify_credential(
        %__MODULE__{} = client,
        %Credential{} = credential,
        fingerprint,
        %DateTime{} = now
      ) do
    # Local claims first, so an expired or mis-bound credential
    # is refused for its own reason without a round trip; a
    # claims-clean credential still needs the kernel's own
    # verdict on signature and registry state, and only an
    # audited 200 naming this agent, token id, fingerprint,
    # and lifetime is that verdict. The validated
    # verification audit reference is returned, so the loop
    # can carry it in the action record's audit chain.
    body = %{
      agent_id: credential.agent_id,
      token: credential.token,
      intent_hash: fingerprint
    }

    with :ok <- Credential.check_claims(credential, fingerprint, now),
         {:ok, 200, response} <- post(client, "/api/token/verify", body) do
      require_verified(response, credential, fingerprint)
    end
  end

  @impl Kernel
  @spec record_audit(t(), Credential.t(), Kernel.audit_attrs()) ::
          {:ok, AuditRef.t()} | {:error, term()}
  def record_audit(%__MODULE__{} = client, %Credential{} = credential, attrs) do
    body = %{
      agent_id: credential.agent_id,
      action_id: Map.fetch!(attrs, :action_id),
      intent_hash: credential.fingerprint,
      method: Map.get(attrs, :method, "vaos-fleet trust loop"),
      performed_by: Map.get(attrs, :performed_by, credential.agent_id),
      attributable: true,
      legible: true,
      contemporaneous: true,
      original: true,
      accurate: true,
      context: Map.merge(%{"token_id" => credential.token_id}, Map.get(attrs, :context, %{}))
    }

    case post(client, "/api/audit", body) do
      {:ok, 200,
       %{"confirmed" => true, "audit_id" => audit_id, "attestation" => attestation} = response} ->
        {:ok,
         %AuditRef{audit_id: audit_id, attestation: attestation, signature: response["signature"]}}

      {:ok, 200, _other} ->
        {:error, :malformed_kernel_audit_response}

      {:error, _reason} = error ->
        error
    end
  end

  defp require_agent_attrs(attrs) do
    cond do
      Map.keys(attrs) -- @agent_fields != [] ->
        {:error, {:invalid_agent_registration, :unknown_fields}}

      not non_empty?(attrs[:agent_id]) ->
        {:error, {:invalid_agent_registration, :agent_id_required}}

      not non_empty?(attrs[:name]) ->
        {:error, {:invalid_agent_registration, :name_required}}

      true ->
        :ok
    end
  end

  # 201 must say created and carry the audit reference; 200
  # must say not created. A status/body disagreement is a
  # malformed response, not a registration.
  defp registration_from_response(status, response, agent_id) do
    created = status == 201

    with %{
           "registered" => true,
           "created" => ^created,
           "agent_id" => ^agent_id,
           "agent" => %{} = agent
         } <-
           response,
         {:ok, audit_ref} <- registration_audit_ref(created, response) do
      {:ok,
       %{
         registered: true,
         created: created,
         agent_id: agent_id,
         agent: agent,
         audit_ref: audit_ref
       }}
    else
      _other -> {:error, :malformed_kernel_registration_response}
    end
  end

  defp registration_audit_ref(true, response), do: audit_ref(response)
  defp registration_audit_ref(false, _response), do: {:ok, nil}

  defp require_verified(response, credential, fingerprint) do
    cond do
      response["verified"] != true ->
        {:error, :malformed_kernel_verify_response}

      response["agent_id"] != credential.agent_id ->
        {:error, :credential_agent_mismatch}

      response["token_id"] != credential.token_id ->
        {:error, :credential_id_mismatch}

      response["intent_hash"] != fingerprint ->
        {:error, :fingerprint_mismatch}

      response["ttl_seconds"] != Credential.ttl_seconds() ->
        {:error, :invalid_ttl}

      not lifetime_matches?(response, credential) ->
        {:error, :malformed_kernel_verify_response}

      true ->
        verification_audit_ref(response)
    end
  end

  defp lifetime_matches?(response, credential) do
    same_time?(response["issued_at"], credential.issued_at) and
      same_time?(response["expires_at"], credential.expires_at)
  end

  # An unaudited "verified" is not a verdict; an audited one
  # hands its reference back for the audit chain.
  defp verification_audit_ref(response) do
    case audit_ref(response) do
      {:ok, _ref} = ok -> ok
      :error -> {:error, :malformed_kernel_verify_response}
    end
  end

  defp same_time?(value, %DateTime{} = expected) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, parsed, _offset} -> DateTime.compare(parsed, expected) == :eq
      {:error, _reason} -> false
    end
  end

  defp same_time?(_value, _expected), do: false

  # The audit reference the new routes return beside every
  # audited success. All three fields, or it is not one.
  defp audit_ref(%{
         "audit_id" => audit_id,
         "audit_attestation" => attestation,
         "audit_signature" => signature
       })
       when is_binary(audit_id) and audit_id != "" and is_binary(attestation) and
              attestation != "" and is_binary(signature) and signature != "" do
    {:ok, %AuditRef{audit_id: audit_id, attestation: attestation, signature: signature}}
  end

  defp audit_ref(_response), do: :error

  # The token response is not trusted at face value: the JWT's
  # own claims must name the declared agent and fingerprint,
  # carry the returned token id, span exactly 60 seconds, and
  # arrive with the issuance audit reference. That is
  # consistency, not signature verification — the kernel
  # verify route is where the signature is vouched for.
  defp credential_from_response(
         %{"token" => token, "token_id" => token_id, "ttl_seconds" => ttl} = response,
         intent,
         fingerprint
       )
       when is_binary(token) and is_binary(token_id) do
    with :ok <- require_ttl(ttl),
         {:ok, claims} <- decode_claims(token),
         :ok <- require_claims(claims, intent, fingerprint, token_id),
         {:ok, audit_ref} <- issuance_audit_ref(response) do
      {:ok,
       %Credential{
         token: token,
         token_id: token_id,
         agent_id: intent.agent_id,
         fingerprint: fingerprint,
         issued_at: DateTime.from_unix!(claims["iat"]),
         expires_at: DateTime.from_unix!(claims["exp"]),
         audit_ref: audit_ref
       }}
    end
  end

  defp credential_from_response(_response, _intent, _fingerprint) do
    {:error, :malformed_kernel_token_response}
  end

  defp issuance_audit_ref(response) do
    case audit_ref(response) do
      {:ok, _ref} = ok -> ok
      :error -> {:error, :malformed_kernel_token_response}
    end
  end

  defp require_ttl(ttl) do
    if ttl == Credential.ttl_seconds(), do: :ok, else: {:error, {:invalid_ttl, ttl}}
  end

  defp require_claims(claims, intent, fingerprint, token_id) do
    cond do
      claims["agent_id"] != intent.agent_id ->
        {:error, :credential_agent_mismatch}

      claims["intent_fingerprint"] != fingerprint ->
        {:error, :fingerprint_mismatch}

      claims["jti"] != token_id ->
        {:error, :credential_id_mismatch}

      not (is_integer(claims["iat"]) and is_integer(claims["exp"])) ->
        {:error, :malformed_credential_claims}

      claims["exp"] - claims["iat"] != Credential.ttl_seconds() ->
        {:error, :invalid_ttl}

      true ->
        :ok
    end
  end

  defp decode_claims(token) do
    with [_header, payload, _signature] <- String.split(token, "."),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{} = claims} <- Jason.decode(json) do
      {:ok, claims}
    else
      _other -> {:error, :malformed_credential}
    end
  end

  defp post(client, path, body, accepted \\ [200]) do
    options =
      Keyword.merge(client.req_options,
        json: body,
        headers: [{"authorization", "Bearer " <> client.api_secret}],
        receive_timeout: client.receive_timeout,
        retry: false
      )

    case Req.post(client.base_url <> path, options) do
      {:ok, %Req.Response{status: status, body: %{} = response}} ->
        if status in accepted do
          {:ok, status, response}
        else
          {:error, kernel_error(status, response)}
        end

      {:ok, %Req.Response{status: status, body: body}} ->
        if status in accepted do
          {:error, {:malformed_kernel_response, status}}
        else
          {:error, kernel_error(status, body)}
        end

      {:error, exception} ->
        {:error, {:kernel_unreachable, Exception.message(exception)}}
    end
  end

  # Typed refusals from the kernel's stable code, fail closed
  # on anything unknown. No response body is carried into an
  # error beyond the pre-existing codeless routes' message,
  # so a token can never ride one out.
  defp kernel_error(status, %{"code" => code}) when is_binary(code) do
    case @known_codes do
      %{^code => typed} -> {:kernel_refusal, typed, status}
      _unknown -> {:kernel_unknown_refusal, status}
    end
  end

  # The pre-existing routes' 401 is plain text, not the
  # {"error", "code"} shape.
  defp kernel_error(401, body) when is_binary(body), do: {:kernel_refusal, :unauthorized, 401}

  defp kernel_error(status, %{"error" => message}) when is_binary(message) do
    {:kernel_http, status, message}
  end

  defp kernel_error(status, _body), do: {:kernel_unknown_refusal, status}

  defp non_empty?(value), do: is_binary(value) and value != ""
end
