defmodule Cybernetic.Trust.Kernel.HTTP do
  @moduledoc """
  `Cybernetic.Trust.Kernel` over vaos-kernel's real HTTP
  surface, as read at kernel master `b97db595`
  (`cmd/kernel/main.go`):

  * `POST /api/token` — `{agent_id, intent_hash, action_type}`
    in, `{token, token_id, agent_id, expires_at, ttl_seconds}`
    out. The kernel records the issuance in its hash-chained
    audit before replying, but does not return that entry's
    id; the audit reference the fleet carries comes from the
    confirmation below.
  * `POST /api/audit` — the ALCOA+ confirmation, returning
    `{confirmed, audit_id, signature, attestation}`.

  Both sit behind `Authorization: Bearer <VAOS_API_SECRET>`.
  The kernel tolerates an unset secret as an unauthenticated
  dev mode; this client does not — `new/1` refuses a client
  without one.

  ## What this transport cannot do, plainly

  The kernel's verifier (`internal/jwt.Issuer.Verify/2`:
  HS256 signature, exact 60-second lifetime, registry state,
  fingerprint) is **not exposed over HTTP** at `b97db595`.
  It is reachable in-process, over gRPC execution methods,
  and in the separate stdio MCP server (its own in-memory
  registry, and its `request_credential` drops intent
  parameters). The fleet holds no signing key and must never
  hold one, so `verify_credential/4` here fails closed with
  `:kernel_verify_not_exposed_over_http` after the local
  claims checks — a loop on this transport records and
  refuses, it never performs on an unverified credential.
  Closing the seam is one kernel endpoint (a verify route
  over the existing `Issuer.Verify/2`) or a gRPC transport;
  neither is invented here.

  Two further kernel-side seams, verified in source: the
  agent must already stand in the kernel registry, and the
  legacy HTTP surface has no registration route (the binary
  bootstraps its own agents); and issuance returns no audit
  id, as above.

  Live status: request/response shapes are tested
  hermetically against a `Req.Test` stub speaking the
  kernel's documented shapes. No live kernel was booted for
  this build — that proof is still owed, and this moduledoc
  is where the debt is recorded.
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
      not non_empty?(client.base_url) -> {:error, {:invalid_kernel_client, :base_url_required}}
      not non_empty?(client.api_secret) -> {:error, {:invalid_kernel_client, :api_secret_required}}
      true -> {:ok, %{client | base_url: String.trim_trailing(client.base_url, "/")}}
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

    with {:ok, response} <- post(client, "/api/token", body) do
      credential_from_response(response, intent, fingerprint)
    end
  end

  @impl Kernel
  @spec verify_credential(t(), Credential.t(), String.t(), DateTime.t()) :: :ok | {:error, term()}
  def verify_credential(%__MODULE__{}, %Credential{} = credential, fingerprint, %DateTime{} = now) do
    # Local claims first, so an expired or mis-bound credential
    # is refused for its own reason; a claims-clean credential
    # still stops here, because only the kernel can vouch for
    # its signature and this surface does not ask it. See the
    # moduledoc — fail closed, never a weaker "verification".
    case Credential.check_claims(credential, fingerprint, now) do
      :ok -> {:error, :kernel_verify_not_exposed_over_http}
      {:error, _reason} = error -> error
    end
  end

  @impl Kernel
  @spec record_audit(t(), Credential.t(), Kernel.audit_attrs()) :: {:ok, AuditRef.t()} | {:error, term()}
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
      {:ok, %{"confirmed" => true, "audit_id" => audit_id, "attestation" => attestation} = response} ->
        {:ok, %AuditRef{audit_id: audit_id, attestation: attestation, signature: response["signature"]}}

      {:ok, _other} ->
        {:error, :malformed_kernel_audit_response}

      {:error, _reason} = error ->
        error
    end
  end

  # The token response is not trusted at face value: the JWT's
  # own claims must name the declared agent and fingerprint,
  # carry the returned token id, and span exactly 60 seconds.
  # That is consistency, not signature verification — the
  # distinction the moduledoc refuses to blur.
  defp credential_from_response(
         %{"token" => token, "token_id" => token_id, "ttl_seconds" => ttl},
         intent,
         fingerprint
       )
       when is_binary(token) and is_binary(token_id) do
    with :ok <- require_ttl(ttl),
         {:ok, claims} <- decode_claims(token),
         :ok <- require_claims(claims, intent, fingerprint, token_id) do
      {:ok,
       %Credential{
         token: token,
         token_id: token_id,
         agent_id: intent.agent_id,
         fingerprint: fingerprint,
         issued_at: DateTime.from_unix!(claims["iat"]),
         expires_at: DateTime.from_unix!(claims["exp"])
       }}
    end
  end

  defp credential_from_response(_response, _intent, _fingerprint) do
    {:error, :malformed_kernel_token_response}
  end

  defp require_ttl(ttl) do
    if ttl == Credential.ttl_seconds(), do: :ok, else: {:error, {:invalid_ttl, ttl}}
  end

  defp require_claims(claims, intent, fingerprint, token_id) do
    cond do
      claims["agent_id"] != intent.agent_id -> {:error, :credential_agent_mismatch}
      claims["intent_fingerprint"] != fingerprint -> {:error, :fingerprint_mismatch}
      claims["jti"] != token_id -> {:error, :credential_id_mismatch}
      not (is_integer(claims["iat"]) and is_integer(claims["exp"])) -> {:error, :malformed_credential_claims}
      claims["exp"] - claims["iat"] != Credential.ttl_seconds() -> {:error, :invalid_ttl}
      true -> :ok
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

  defp post(client, path, body) do
    options =
      Keyword.merge(client.req_options,
        json: body,
        headers: [{"authorization", "Bearer " <> client.api_secret}],
        receive_timeout: client.receive_timeout,
        retry: false
      )

    case Req.post(client.base_url <> path, options) do
      {:ok, %Req.Response{status: 200, body: %{} = response}} ->
        {:ok, response}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:kernel_http, status, error_message(body)}}

      {:error, exception} ->
        {:error, {:kernel_unreachable, Exception.message(exception)}}
    end
  end

  defp error_message(%{"error" => message}) when is_binary(message), do: message
  defp error_message(_body), do: nil

  defp non_empty?(value), do: is_binary(value) and value != ""
end
