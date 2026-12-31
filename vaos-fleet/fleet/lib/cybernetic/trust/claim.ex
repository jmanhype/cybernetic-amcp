defmodule Cybernetic.Trust.Claim do
  @moduledoc """
  The fleet's view of one vaos-ledger claim: the fields the
  trust loop and the digest act on, mapped at the adapter
  boundary so no ledger struct leaks into fleet code (the
  ledger is a host-supplied library, not a fleet dependency).

  `status` and `confidence` are the ledger's derived values,
  carried verbatim — the fleet never re-derives belief.
  """

  @enforce_keys [:id, :title, :statement]
  defstruct [:id, :title, :statement, status: :proposed, confidence: 0.5, tags: [], metadata: %{}]

  @type t :: %__MODULE__{
          id: String.t(),
          title: String.t(),
          statement: String.t(),
          status: atom(),
          confidence: float(),
          tags: [String.t()],
          metadata: map()
        }

  @doc "Map a ledger claim (struct or plain map) into the fleet's shape."
  @spec from_ledger(map()) :: t()
  def from_ledger(claim) when is_map(claim) do
    %__MODULE__{
      id: field(claim, :id),
      title: field(claim, :title),
      statement: field(claim, :statement),
      status: field(claim, :status) || :proposed,
      confidence: field(claim, :confidence) || 0.5,
      tags: field(claim, :tags) || [],
      metadata: field(claim, :metadata) || %{}
    }
  end

  defp field(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
