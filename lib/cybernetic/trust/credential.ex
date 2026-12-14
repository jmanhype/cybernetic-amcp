defmodule Cybernetic.Trust.Credential do
  @moduledoc """
  A 60-second, intent-bound vaos-kernel credential, held
  only in memory and only for the length of one bounded
  action.

  The token is excluded from `Inspect` and from every map
  this module produces: `public_record/1` is the only
  sanctioned serialization, and it carries the token id,
  fingerprint, and lifetime — never the token. There is no
  persistence path for a credential anywhere in the trust
  layer; a credential that outlives its loop iteration has
  already expired by construction.

  `audit_ref` is the *issuance* audit entry and only that,
  for the credential's whole life: verification and
  confirmation references live beside it in the action
  record's `audit_chain` (see `Cybernetic.Trust.Loop`),
  never in its place. It is `nil` only when a transport
  provided none — the HTTP transport refuses an unaudited
  issuance, so there it is always present.
  """

  alias Cybernetic.Trust.AuditRef

  @derive {Inspect, except: [:token]}
  @enforce_keys [:token, :token_id, :agent_id, :fingerprint, :issued_at, :expires_at]
  defstruct [:token, :token_id, :agent_id, :fingerprint, :issued_at, :expires_at, :audit_ref]

  @type t :: %__MODULE__{
          token: String.t(),
          token_id: String.t(),
          agent_id: String.t(),
          fingerprint: String.t(),
          issued_at: DateTime.t(),
          expires_at: DateTime.t(),
          audit_ref: AuditRef.t() | nil
        }

  @ttl_seconds 60

  @doc "The kernel's fixed credential lifetime, in seconds. Not configurable, here or there."
  @spec ttl_seconds() :: 60
  def ttl_seconds, do: @ttl_seconds

  @doc """
  The token-free record of a credential: safe for action
  records, digests, logs, and ledger artifacts.
  """
  @spec public_record(t()) :: map()
  def public_record(%__MODULE__{} = credential) do
    %{
      token_id: credential.token_id,
      agent_id: credential.agent_id,
      intent_fingerprint: credential.fingerprint,
      issued_at: DateTime.to_iso8601(credential.issued_at),
      expires_at: DateTime.to_iso8601(credential.expires_at),
      ttl_seconds: @ttl_seconds,
      audit_ref: credential.audit_ref && AuditRef.to_map(credential.audit_ref)
    }
  end

  @doc """
  Local lifetime and binding checks, shared by transports:
  the fingerprint must be the declared one, the lifetime
  must be exactly 60 seconds (the kernel verifier rejects
  both shorter and longer), and `now` must stand inside it.

  This checks *claims*, not a signature. A transport whose
  surface cannot verify the kernel's signature must not
  present this as verification — see
  `Cybernetic.Trust.Kernel.HTTP`.
  """
  @spec check_claims(t(), String.t(), DateTime.t()) ::
          :ok
          | {:error,
             :fingerprint_mismatch
             | :invalid_ttl
             | :credential_expired
             | :credential_not_yet_valid}
  def check_claims(%__MODULE__{} = credential, fingerprint, %DateTime{} = now) do
    cond do
      credential.fingerprint != fingerprint ->
        {:error, :fingerprint_mismatch}

      DateTime.diff(credential.expires_at, credential.issued_at, :second) != @ttl_seconds ->
        {:error, :invalid_ttl}

      DateTime.compare(now, credential.issued_at) == :lt ->
        {:error, :credential_not_yet_valid}

      DateTime.compare(now, credential.expires_at) != :lt ->
        {:error, :credential_expired}

      true ->
        :ok
    end
  end
end
