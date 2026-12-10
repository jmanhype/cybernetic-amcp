defmodule Cybernetic.Trust.Attack do
  @moduledoc """
  One attack on a claim, typed as vaos-ledger types it
  (ASPIC+): `:undermine` a premise, `:rebut` the conclusion,
  `:undercut` the inference. An open attack is a live
  falsifier — the consistency gate blocks action while one
  stands, which is the entire point of registering it.
  """

  @enforce_keys [:description]
  defstruct [
    :id,
    :claim_id,
    :description,
    attack_kind: :rebut,
    target_kind: "claim",
    target_id: "",
    severity: 0.5,
    status: :open,
    metadata: %{}
  ]

  @type kind :: :undermine | :rebut | :undercut

  @type t :: %__MODULE__{
          id: String.t() | nil,
          claim_id: String.t() | nil,
          description: String.t(),
          attack_kind: kind(),
          target_kind: String.t(),
          target_id: String.t(),
          severity: float(),
          status: atom(),
          metadata: map()
        }

  @doc "Map a ledger attack (struct or plain map) into the fleet's shape."
  @spec from_ledger(map()) :: t()
  def from_ledger(attack) when is_map(attack) do
    %__MODULE__{
      id: field(attack, :id),
      claim_id: field(attack, :claim_id),
      description: field(attack, :description),
      attack_kind: field(attack, :attack_kind) || :rebut,
      target_kind: field(attack, :target_kind) || "claim",
      target_id: field(attack, :target_id) || "",
      severity: field(attack, :severity) || 0.5,
      status: field(attack, :status) || :open,
      metadata: field(attack, :metadata) || %{}
    }
  end

  defp field(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
