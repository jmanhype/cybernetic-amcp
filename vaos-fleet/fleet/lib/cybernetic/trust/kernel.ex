defmodule Cybernetic.Trust.Kernel do
  @moduledoc """
  The fleet's contract with vaos-kernel, as a behaviour so
  the trust loop can be proven hermetically and the transport
  can change without the loop changing.

  Four moves, in loop order:

  1. `declare_intent/2` — bind an intent to its kernel
     fingerprint (`Cybernetic.Trust.Intent`). On the kernel's
     HTTP surface declaration is client-side by design: the
     token endpoint accepts an `intent_hash`, and the fleet
     computes the kernel's exact hash.
  2. `obtain_credential/2` — one 60-second credential for
     that declaration, no standing privilege.
  3. `verify_credential/4` — the kernel's own verdict on
     signature, lifetime, registry state, and fingerprint,
     before anything is performed, returned as the
     verification `Cybernetic.Trust.AuditRef`. A transport
     that cannot obtain that verdict fails closed; it never
     substitutes a local claims check and calls it
     verification, and an unaudited verdict is not a verdict.
  4. `record_audit/3` — the hash-chained audit entry for
     what was done, returned as a `Cybernetic.Trust.AuditRef`
     the action record and digest carry.

  The three references — issuance (on the credential),
  verification, confirmation — are distinct entries and the
  loop carries all of them in one `audit_chain`; none ever
  overwrites another. Error reasons from every callback are
  token-free: no token or secret may ride one out.

  Implementations: `Cybernetic.Trust.Kernel.HTTP` (the real
  kernel HTTP surface) and the test fake. The client term is
  the implementation's own — a struct, a pid, whatever it
  needs; the loop only threads it through.
  """

  alias Cybernetic.Trust.{AuditRef, Credential, Intent}

  @type client :: term()

  @type declaration :: %{intent: Intent.t(), fingerprint: String.t()}

  @type audit_attrs :: %{
          required(:action_id) => String.t(),
          optional(:method) => String.t(),
          optional(:performed_by) => String.t(),
          optional(:context) => %{optional(String.t()) => String.t()}
        }

  @doc "Bind an intent to its kernel fingerprint."
  @callback declare_intent(client(), Intent.t()) :: {:ok, declaration()} | {:error, term()}

  @doc "Obtain the one 60-second credential for a declaration."
  @callback obtain_credential(client(), declaration()) :: {:ok, Credential.t()} | {:error, term()}

  @doc """
  Verify a credential against the declared fingerprint at
  `now`. `{:ok, audit_ref}` means the kernel itself vouches
  for signature, lifetime, registry state, and binding —
  nothing weaker — and `audit_ref` is the validated
  verification audit entry, carried into the action
  record's `audit_chain`, never discarded.
  """
  @callback verify_credential(client(), Credential.t(), String.t(), DateTime.t()) ::
              {:ok, AuditRef.t()} | {:error, term()}

  @doc "Append the hash-chained audit entry for a performed action."
  @callback record_audit(client(), Credential.t(), audit_attrs()) ::
              {:ok, AuditRef.t()} | {:error, term()}

  @doc """
  The declaration every transport shares: validate the
  intent, then fingerprint it exactly as the kernel does.
  """
  @spec declare(Intent.t()) :: {:ok, declaration()} | {:error, term()}
  def declare(%Intent{} = intent) do
    case Intent.validate(intent) do
      {:ok, intent} -> {:ok, %{intent: intent, fingerprint: Intent.fingerprint(intent)}}
      {:error, _reason} = error -> error
    end
  end
end
