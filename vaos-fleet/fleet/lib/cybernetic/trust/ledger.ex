defmodule Cybernetic.Trust.Ledger do
  @moduledoc """
  The fleet's contract with vaos-ledger, as a behaviour.

  The ledger is an Elixir library, not a service (its host
  contract says so): one GenServer, host-supplied callbacks,
  no HTTP surface. So the real adapter
  (`Cybernetic.Trust.Ledger.Library`) calls it in-process
  when the host bundles it, and this behaviour is what keeps
  the fleet compiling and testing without that dependency.

  The gate is the ledger's own item-31 consistency pass,
  carried in its own shapes: `:ok`, or `{:blocked, reasons}`
  where a reason is `:unresolved_contradiction`,
  `:grounded_out`, `:confidence_out_of_bounds`, or
  `{:open_attack, id}`. The fleet does not soften, re-rank,
  or override it — a contested claim blocks action, full
  stop, and surfaces in the digest's `needs_you`.
  """

  alias Cybernetic.Trust.{Attack, Claim, Digest, Evidence}

  @type client :: term()

  @type claim_attrs :: %{
          required(:title) => String.t(),
          required(:statement) => String.t(),
          optional(:novelty) => float(),
          optional(:falsifiability) => float(),
          optional(:tags) => [String.t()],
          optional(:metadata) => map()
        }

  @doc "Register one operative belief as a claim."
  @callback register_claim(client(), claim_attrs()) :: {:ok, Claim.t()} | {:error, term()}

  @doc "Attach one evidence item to a claim."
  @callback register_evidence(client(), String.t(), Evidence.t()) ::
              {:ok, Evidence.t()} | {:error, term()}

  @doc "Register one attack against a claim. An open attack blocks the gate."
  @callback register_attack(client(), String.t(), Attack.t()) ::
              {:ok, Attack.t()} | {:error, term()}

  @doc """
  The ledger's consistency pass for one claim: `:ok` only
  when no contradiction stands, no attack is open, the
  grounded view does not label the claim out, and confidence
  is in bounds.
  """
  @callback consistency_gate(client(), String.t()) ::
              :ok | {:blocked, [Digest.block_reason()]} | {:error, term()}

  @doc """
  The digest projection over the ledger's claims, with the
  caller's performed action records folded into `did`.
  """
  @callback digest(client(), [map()], DateTime.t()) :: {:ok, Digest.t()} | {:error, term()}
end
