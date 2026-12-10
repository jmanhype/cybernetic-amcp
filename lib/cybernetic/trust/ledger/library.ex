defmodule Cybernetic.Trust.Ledger.Library do
  @moduledoc """
  `Cybernetic.Trust.Ledger` over the vaos-ledger library,
  called in-process exactly as its host contract intends:
  the host bundles `vaos_ledger`, starts
  `Vaos.Ledger.Epistemic.Ledger` under its own supervision
  with its own store path, and hands this adapter the server.

  Shapes as plain-read from the "proper and whole" branch
  (`592ab45`, merged to master as `d49adf2c`; the merged
  tree itself was neither checked out nor run in this
  build): keyword attributes in, the
  created struct out (`{:error, :not_found}` for evidence or
  attacks on an unknown claim), and
  `consistency_pass/2` returning `:ok`,
  `{:blocked, reasons}`, or `{:error, :not_found}`. The
  digest folds in the Controller's EIG-ranked primary and
  backlog moves when the controller is present; a digest
  never fails because a next move could not be ranked.

  The ledger is deliberately not a fleet dependency in this
  build: `new/1` refuses with `:vaos_ledger_not_bundled`
  when the library is absent, and the module seam
  (`ledger_module:` / `controller_module:`) is what the
  hermetic tests drive with a stub speaking the ledger's
  shapes. Bundling it — dependency, supervision, store
  path — is the named integration step, not a hidden one.
  Live status: untested against a running ledger in this
  build; shape-tested only.
  """

  @behaviour Cybernetic.Trust.Ledger

  alias Cybernetic.Trust.{Attack, Claim, Digest, Evidence, Ledger}

  defstruct server: nil,
            ledger_module: Vaos.Ledger.Epistemic.Ledger,
            controller_module: Vaos.Ledger.Epistemic.Controller

  @type t :: %__MODULE__{
          server: GenServer.server(),
          ledger_module: module(),
          controller_module: module()
        }

  @doc """
  Build an adapter over a running ledger server (default:
  the ledger module's own registered name). Refuses when the
  ledger library is not bundled in the host.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, :vaos_ledger_not_bundled}
  def new(attrs \\ []) do
    client = struct(__MODULE__, Map.new(attrs))
    client = %{client | server: client.server || client.ledger_module}

    if Code.ensure_loaded?(client.ledger_module) do
      {:ok, client}
    else
      {:error, :vaos_ledger_not_bundled}
    end
  end

  @impl Ledger
  @spec register_claim(t(), Ledger.claim_attrs()) :: {:ok, Claim.t()} | {:error, term()}
  def register_claim(%__MODULE__{} = client, attrs) do
    keyword =
      [
        title: Map.fetch!(attrs, :title),
        statement: Map.fetch!(attrs, :statement),
        novelty: Map.get(attrs, :novelty, 0.5),
        falsifiability: Map.get(attrs, :falsifiability, 0.5),
        tags: Map.get(attrs, :tags, []),
        metadata: Map.get(attrs, :metadata, %{})
      ]

    case client.ledger_module.add_claim(keyword, client.server) do
      {:error, _reason} = error -> error
      claim -> {:ok, Claim.from_ledger(claim)}
    end
  end

  @impl Ledger
  @spec register_evidence(t(), String.t(), Evidence.t()) :: {:ok, Evidence.t()} | {:error, term()}
  def register_evidence(%__MODULE__{} = client, claim_id, %Evidence{} = evidence) do
    keyword =
      [
        claim_id: claim_id,
        summary: evidence.summary,
        direction: evidence.direction,
        strength: evidence.strength,
        source_type: evidence.source_type,
        source_ref: evidence.source_ref,
        metadata: evidence.metadata
      ]

    case client.ledger_module.add_evidence(keyword, client.server) do
      {:error, _reason} = error -> error
      created -> {:ok, Evidence.from_ledger(created)}
    end
  end

  @impl Ledger
  @spec register_attack(t(), String.t(), Attack.t()) :: {:ok, Attack.t()} | {:error, term()}
  def register_attack(%__MODULE__{} = client, claim_id, %Attack{} = attack) do
    keyword =
      [
        claim_id: claim_id,
        description: attack.description,
        attack_kind: attack.attack_kind,
        target_kind: attack.target_kind,
        target_id: attack.target_id,
        severity: attack.severity,
        status: attack.status,
        metadata: attack.metadata
      ]

    case client.ledger_module.add_attack(keyword, client.server) do
      {:error, _reason} = error -> error
      created -> {:ok, Attack.from_ledger(created)}
    end
  end

  @impl Ledger
  @spec consistency_gate(t(), String.t()) ::
          :ok | {:blocked, [Digest.block_reason()]} | {:error, term()}
  def consistency_gate(%__MODULE__{} = client, claim_id) do
    client.ledger_module.consistency_pass(claim_id, client.server)
  end

  @impl Ledger
  @spec digest(t(), [map()], DateTime.t()) :: {:ok, Digest.t()} | {:error, term()}
  def digest(%__MODULE__{} = client, action_records, %DateTime{} = now) do
    claims = Enum.map(client.ledger_module.list_claims(client.server), &Claim.from_ledger/1)
    moves = next_moves(client, claims)

    rows =
      Enum.map(claims, fn claim ->
        %{
          claim: claim,
          gate: gate_or_blocked(client, claim.id),
          next_move: Map.get(moves, claim.id)
        }
      end)

    {:ok, Digest.project(rows, action_records, now)}
  end

  # A claim whose gate cannot be read is needs-you, never
  # silently passed: an unreadable gate blocks.
  defp gate_or_blocked(client, claim_id) do
    case consistency_gate(client, claim_id) do
      :ok -> :ok
      {:blocked, reasons} -> {:blocked, reasons}
      {:error, _reason} -> {:blocked, [:gate_unreadable]}
    end
  end

  # EIG-ranked moves, first (highest) per claim. Best-effort
  # by design: ranking is advice, the gate is authority.
  defp next_moves(_client, []), do: %{}

  defp next_moves(client, _claims) do
    if Code.ensure_loaded?(client.controller_module) do
      decision = client.controller_module.decide(client.server)
      proposals = [decision.primary_action | decision.backlog || []]

      proposals
      |> Enum.reject(&is_nil/1)
      |> Enum.reduce(%{}, fn proposal, moves ->
        Map.put_new(moves, proposal.claim_id, %{
          action_type: proposal.action_type,
          expected_information_gain: proposal.expected_information_gain,
          priority: proposal.priority,
          reason: proposal.reason
        })
      end)
    else
      %{}
    end
  rescue
    _error -> %{}
  end
end
