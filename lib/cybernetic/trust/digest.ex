defmodule Cybernetic.Trust.Digest do
  @moduledoc """
  The customer digest as the ledger's projection — the
  blueprint's claim, made literal: nothing in a digest is
  written for the digest. `did` is bounded action records,
  `proposes` is claims the consistency gate lets stand (with
  the ledger's EIG-ranked next move when it has one), and
  `needs_you` is every claim the gate blocks or the ledger
  holds contested, reasons attached.

  A blocked claim can therefore never be quietly dropped
  from the owner's view, and a performed action can never
  appear without the claim, credential record, and audit
  reference that authorized it. Tokens appear nowhere:
  action records are token-free by construction
  (`Cybernetic.Trust.Credential.public_record/1`).
  """

  alias Cybernetic.Trust.Claim

  defstruct did: [], proposes: [], needs_you: [], generated_at: nil

  # The ledger's own reasons, plus the adapter's one honest
  # addition: a gate that could not be read blocks as
  # :gate_unreadable, never disguised as a ledger verdict.
  @type block_reason ::
          :unresolved_contradiction
          | :grounded_out
          | :confidence_out_of_bounds
          | :gate_unreadable
          | {:open_attack, String.t()}

  @type gate :: :ok | {:blocked, [block_reason()]}

  @type row :: %{
          required(:claim) => Claim.t(),
          required(:gate) => gate(),
          optional(:next_move) => map() | nil
        }

  @type t :: %__MODULE__{
          did: [map()],
          proposes: [map()],
          needs_you: [map()],
          generated_at: DateTime.t() | nil
        }

  @doc """
  Project ledger rows and performed action records into a
  digest. `now` is injected so the projection is a pure
  function of its inputs.
  """
  @spec project([row()], [map()], DateTime.t()) :: t()
  def project(rows, action_records, %DateTime{} = now) do
    {needs_you, proposes} =
      rows
      |> Enum.map(&entry/1)
      |> Enum.split_with(& &1.needs_owner)

    %__MODULE__{
      did: action_records,
      proposes: Enum.map(proposes, &Map.delete(&1, :needs_owner)),
      needs_you: Enum.map(needs_you, &Map.delete(&1, :needs_owner)),
      generated_at: now
    }
  end

  @doc "Render one ledger block reason as a plain, serializable map."
  @spec reason_map(block_reason()) :: map()
  def reason_map({:open_attack, attack_id}), do: %{kind: :open_attack, attack_id: attack_id}
  def reason_map(reason) when is_atom(reason), do: %{kind: reason}

  defp entry(%{claim: claim, gate: gate} = row) do
    {gate_state, reasons} =
      case gate do
        :ok -> {:pass, []}
        {:blocked, reasons} -> {:blocked, Enum.map(reasons, &reason_map/1)}
      end

    %{
      claim_id: claim.id,
      title: claim.title,
      status: claim.status,
      confidence: claim.confidence,
      consistency_gate: gate_state,
      block_reasons: reasons,
      next_move: Map.get(row, :next_move),
      trigger_identity: claim.metadata["trigger_identity"],
      needs_owner: gate_state == :blocked or claim.status == :contested
    }
  end
end
