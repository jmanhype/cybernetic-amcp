defmodule Cybernetic.Trust.Event do
  @moduledoc """
  One unit of contemplated fleet work, as the trust loop
  receives it: the trigger identity intake already assigned
  (`fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}` —
  the loop mints no second identity), who originated it, the belief
  it rests on with its evidence and known attacks, the exact
  intent, and the per-task mandate it would run under.

  Attacks ride along deliberately: a caller that knows a
  falsifier and withholds it from the ledger has defeated
  the gate before the gate ran. The loop registers
  everything it is given, then asks.
  """

  alias Cybernetic.Trust.{Attack, Evidence, Intent}
  alias Cybernetic.VSM.Node.Mandate

  @enforce_keys [:identity, :repo, :sender, :title, :statement, :intent, :mandate]
  defstruct [
    :identity,
    :repo,
    :sender,
    :title,
    :statement,
    :intent,
    :mandate,
    evidence: [],
    attacks: [],
    tags: []
  ]

  @type t :: %__MODULE__{
          identity: String.t(),
          repo: String.t(),
          sender: String.t(),
          title: String.t(),
          statement: String.t(),
          intent: Intent.t(),
          mandate: Mandate.t(),
          evidence: [Evidence.t()],
          attacks: [Attack.t()],
          tags: [String.t()]
        }
end
