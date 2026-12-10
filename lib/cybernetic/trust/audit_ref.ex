defmodule Cybernetic.Trust.AuditRef do
  @moduledoc """
  A reference to one hash-chained vaos-kernel audit entry:
  the entry id the kernel returned, its ALCOA+ attestation
  hash, and the kernel's Ed25519 signature over that
  attestation when the surface provides one.

  This is what the fleet carries instead of a credential
  after the fact. A digest, an action record, and a ledger
  artifact can all hold an `AuditRef` forever; none of them
  may hold a token.
  """

  @enforce_keys [:audit_id, :attestation]
  defstruct [:audit_id, :attestation, :signature]

  @type t :: %__MODULE__{
          audit_id: String.t(),
          attestation: String.t(),
          signature: String.t() | nil
        }

  @type plain :: %{
          audit_id: String.t(),
          attestation: String.t(),
          signature: String.t() | nil
        }

  @doc "The plain-map form for digests and action records."
  @spec to_map(t()) :: plain()
  def to_map(%__MODULE__{} = ref) do
    %{audit_id: ref.audit_id, attestation: ref.attestation, signature: ref.signature}
  end
end
