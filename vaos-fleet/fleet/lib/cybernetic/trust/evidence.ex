defmodule Cybernetic.Trust.Evidence do
  @moduledoc """
  One evidence item for a claim, in vaos-ledger's terms:
  a direction (`:support`, `:contradict`, `:inconclusive`),
  a strength, and where it came from. Confidence is the
  ledger's to compute — it caps caller confidence at a
  per-source ceiling so an agent cannot grade its own
  homework — so the fleet supplies none by default.
  """

  @enforce_keys [:summary, :direction]
  defstruct [
    :id,
    :claim_id,
    :summary,
    :direction,
    strength: 0.5,
    source_type: "manual",
    source_ref: "",
    metadata: %{}
  ]

  @type direction :: :support | :contradict | :inconclusive

  @type t :: %__MODULE__{
          id: String.t() | nil,
          claim_id: String.t() | nil,
          summary: String.t(),
          direction: direction(),
          strength: float(),
          source_type: String.t(),
          source_ref: String.t(),
          metadata: map()
        }

  @doc "Map a ledger evidence item (struct or plain map) into the fleet's shape."
  @spec from_ledger(map()) :: t()
  def from_ledger(evidence) when is_map(evidence) do
    %__MODULE__{
      id: field(evidence, :id),
      claim_id: field(evidence, :claim_id),
      summary: field(evidence, :summary),
      direction: field(evidence, :direction) || :inconclusive,
      strength: field(evidence, :strength) || 0.5,
      source_type: field(evidence, :source_type) || "manual",
      source_ref: field(evidence, :source_ref) || "",
      metadata: field(evidence, :metadata) || %{}
    }
  end

  defp field(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
