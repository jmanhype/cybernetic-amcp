defmodule Cybernetic.VSM.Node.Proposals do
  @moduledoc """
  Parent S4's lifecycle actor for the node fleet — step 4
  of the node foundation: meta-recursion, proposals only.

  Jay's order of operations, with the spec's §7
  reconciliation applied: Parent S4 **proposes**
  `spawn_child` / `retire_child` against the same
  DynamicSupervisor the fleet runs on. It never executes.
  A proposal is a recorded artifact — an audit entry plus a
  Plan Board plan — and it takes effect only when the
  parent path settles it:

  - settlement is restricted to `:parent_s3`, `:parent_s5`,
    or `:operator` — the proposer cannot settle its own
    proposals;
  - an approved spawn executes through
    `Cybernetic.VSM.Node.Supervisor.spawn_node/1` — the
    same ChildS5 grant validation and Lifecycle ceiling as
    any spawn;
  - an approved retirement executes through
    `Cybernetic.VSM.Recursive.Supervisor.kill_child/2` with
    cause `:policy_directive` — the same Lifecycle
    termination protocol as any retirement;
  - a proposal settles exactly once; a settlement the seam
    refuses (ceiling reached, id taken) is recorded as a
    failed settlement and the proposal stays open.

  ChildS4 has no part in any of this: no proposal channel,
  no S4-to-S4 contact (spec §7). The proposals here are the
  PARENT S4's, over the fleet, through the parent's seams.

  ## The evaluate policy

  `evaluate/0` is Parent S4's standing judgment over the
  fleet's recorded state — deterministic rules, stated here,
  over the audit record and the retained node configs:

  - **R1, scale-out:** a node with two or more recorded
    amendment proposals (`:s4_amendment_proposal`) gets a
    spawn proposal for a sibling — same workload, target,
    and purpose; `node_id` is `"<node_id>/sibling"`;
    budgets are the node's own merged with its latest
    amendment ask.
  - **R2, idle retirement:** a node whose last three
    settled forecasts all show demand 0 gets a retire
    proposal with reason `:idle`.

  Neither rule proposes against a live id or duplicates an
  open proposal, so `evaluate/0` is idempotent over an
  unchanged record.

  ## Deprecation (Pedram-route redesign, step 0)

  This module is **deprecated pending removal**. Jay's
  2026-12-05 ruling adopts the Pedram-route redesign
  (`docs/PEDRAM-ROUTE-SPEC.md`, ratified 2026-12-05):
  children hold real S5 authority inside a cohesion frame,
  and the parent's role narrows to cohesion and algedonic
  intervention — routine settlement of a child's internal
  affairs by the level above is the settlement model the
  redesign replaces. This module is the settlement layer's
  fleet-facing half and is removed at migration step 4,
  once the algedonic intervention ladder proves itself
  against a planted runaway. Until then it remains fully
  functional and behaviorally unchanged; build no new
  lifecycle authority on it.
  """

  use GenServer

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.Supervisor

  @settlers [:parent_s3, :parent_s5, :operator]
  @amendment_threshold 2
  @idle_forecasts 3

  # ------------------------------------------------------------------
  # Client API
  # ------------------------------------------------------------------

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}
  end

  @doc """
  Propose spawning a node from `config`. Records the
  proposal; spawns nothing. The config is validated now so
  a malformed proposal is refused at proposal time, not at
  settlement.
  """
  @spec propose_spawn(Config.t(), keyword()) ::
          {:ok, String.t()}
          | {:error, {:invalid_config, atom()} | :already_exists | :duplicate_proposal}
  def propose_spawn(%Config{} = config, opts \\ []) do
    GenServer.call(__MODULE__, {:propose_spawn, config, opts})
  end

  @doc """
  Propose retiring a live node for `reason`. Records the
  proposal; retires nothing.
  """
  @spec propose_retire(String.t(), atom(), keyword()) ::
          {:ok, String.t()} | {:error, :not_found | :duplicate_proposal}
  def propose_retire(node_id, reason, opts \\ []) when is_atom(reason) do
    GenServer.call(__MODULE__, {:propose_retire, node_id, reason, opts})
  end

  @doc """
  Settle a proposal: `decision` is `:approve` or `:refuse`;
  `settler` must be one of `:parent_s3 | :parent_s5 | :operator`.
  Approval executes through the existing parent seams (see
  the moduledoc); refusal just closes the proposal. A
  proposal settles exactly once.
  """
  @spec settle(String.t(), :approve | :refuse, atom()) ::
          {:ok, :approved | :refused}
          | {:error,
             :invalid_settler
             | :not_found
             | :already_settled
             | :invalid_decision
             | {:execution_failed, term()}}
  def settle(proposal_id, decision, settler) do
    GenServer.call(__MODULE__, {:settle, proposal_id, decision, settler}, 30_000)
  end

  @doc "All proposals, newest last: `%{id, kind, status, outcome, ...}`."
  @spec list_proposals() :: [map()]
  def list_proposals, do: GenServer.call(__MODULE__, :list_proposals)

  @doc """
  Run Parent S4's standing policy (R1/R2, see the moduledoc)
  over the fleet's recorded state. Returns the proposals
  created by this pass (possibly none).
  """
  @spec evaluate() :: {:ok, [map()]}
  def evaluate, do: GenServer.call(__MODULE__, :evaluate, 30_000)

  # ------------------------------------------------------------------
  # Server
  # ------------------------------------------------------------------

  @impl true
  def init(_opts), do: {:ok, %{proposals: %{}}}

  @impl true
  def handle_call({:propose_spawn, config, opts}, _from, state) do
    with {:ok, config} <- Config.validate(config),
         :ok <- ensure_not_live(config.node_id),
         :ok <- ensure_no_open_spawn(state, config.node_id) do
      proposal = new_proposal(:spawn, %{config: config}, opts)
      {:reply, {:ok, proposal.id}, store(state, proposal)}
    else
      {:error, {:invalid_config, _} = reason} -> {:reply, {:error, reason}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:propose_retire, node_id, reason, opts}, _from, state) do
    with :ok <- ensure_live(node_id),
         :ok <- ensure_no_open_retire(state, node_id) do
      proposal = new_proposal(:retire, %{node_id: node_id, reason: reason}, opts)
      {:reply, {:ok, proposal.id}, store(state, proposal)}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:settle, proposal_id, decision, settler}, _from, state) do
    with :ok <- ensure_settler(proposal_id, settler),
         {:ok, proposal} <- fetch_open(state, proposal_id),
         :ok <- ensure_decision(decision) do
      apply_settlement(proposal, decision, settler, state)
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:list_proposals, _from, state) do
    proposals = state.proposals |> Map.values() |> Enum.sort_by(& &1.seq)
    {:reply, proposals, state}
  end

  def handle_call(:evaluate, _from, state) do
    {created, state} =
      Enum.reduce(evaluate_candidates(state), {[], state}, fn candidate, {acc, st} ->
        proposal = new_proposal(candidate.kind, candidate.body, source: :parent_s4_policy)
        {[proposal | acc], store(st, proposal)}
      end)

    {:reply, {:ok, Enum.reverse(created)}, state}
  end

  # ------------------------------------------------------------------
  # Settlement execution — the parent path, existing seams only
  # ------------------------------------------------------------------

  defp apply_settlement(proposal, :refuse, settler, state) do
    settled = close(proposal, :refused)
    record_settlement(settled, settler)
    {:reply, {:ok, :refused}, put_in(state.proposals[proposal.id], settled)}
  end

  defp apply_settlement(%{kind: :spawn} = proposal, :approve, settler, state) do
    case NodeSupervisor.spawn_node(proposal.body.config) do
      {:ok, _pid, _node_id} ->
        settled = close(proposal, :approved)
        record_settlement(settled, settler)
        {:reply, {:ok, :approved}, put_in(state.proposals[proposal.id], settled)}

      {:error, reason} ->
        record_settlement_failure(proposal, settler, reason)
        {:reply, {:error, {:execution_failed, reason}}, state}
    end
  end

  defp apply_settlement(%{kind: :retire} = proposal, :approve, settler, state) do
    case Supervisor.kill_child(proposal.body.node_id, :policy_directive) do
      :ok ->
        settled = close(proposal, :approved)
        record_settlement(settled, settler)
        {:reply, {:ok, :approved}, put_in(state.proposals[proposal.id], settled)}

      {:error, reason} ->
        record_settlement_failure(proposal, settler, reason)
        {:reply, {:error, {:execution_failed, reason}}, state}
    end
  end

  defp close(proposal, outcome), do: %{proposal | status: :settled, outcome: outcome}

  # ------------------------------------------------------------------
  # Proposal construction and recording
  # ------------------------------------------------------------------

  defp new_proposal(kind, body, opts) do
    id = "proposal-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

    proposal = %{
      id: id,
      kind: kind,
      body: body,
      status: :proposed,
      outcome: nil,
      source: Keyword.get(opts, :source, :parent_s4),
      seq: System.unique_integer([:positive, :monotonic]),
      plan_id: nil
    }

    proposal = %{proposal | plan_id: board_plan(proposal)}
    record_proposal(proposal)
    proposal
  end

  defp store(state, proposal), do: put_in(state.proposals[proposal.id], proposal)

  defp record_proposal(%{kind: :spawn} = proposal) do
    config = proposal.body.config

    Log.record(:s4_spawn_proposal, %{
      proposal_id: proposal.id,
      node_id: config.node_id,
      parent_id: config.parent_id,
      workload: inspect(config.workload),
      purpose: config.purpose,
      s3_budgets: config.s3_budgets,
      source: proposal.source
    })
  end

  defp record_proposal(%{kind: :retire} = proposal) do
    Log.record(:s4_retire_proposal, %{
      proposal_id: proposal.id,
      node_id: proposal.body.node_id,
      reason: proposal.body.reason,
      source: proposal.source
    })
  end

  defp record_settlement(proposal, settler) do
    Log.record(:s4_proposal_settled, %{
      proposal_id: proposal.id,
      kind: proposal.kind,
      outcome: proposal.outcome,
      settler: settler
    })

    board_close(proposal)
  end

  defp record_settlement_failure(proposal, settler, reason) do
    Log.record(:s4_proposal_settlement_failed, %{
      proposal_id: proposal.id,
      kind: proposal.kind,
      settler: settler,
      reason: inspect(reason)
    })
  end

  # The Plan Board carries the proposal as a plan whose single
  # contribution describes the proposed action; settlement
  # finalizes (approved) or cancels (refused) it. The board is
  # an artifact surface only — it executes nothing.
  defp board_plan(proposal) do
    if Process.whereis(PlanBoard) do
      goal = board_goal(proposal)

      case PlanBoard.request_plan(goal, %{proposal_id: proposal.id, kind: proposal.kind}) do
        {:ok, plan_id} ->
          PlanBoard.submit_contribution(plan_id, %{
            system: :s4,
            steps: [
              %{
                id: proposal.id,
                action: goal,
                system: :s4,
                inputs: [],
                outputs: [],
                dependencies: []
              }
            ],
            resources: [],
            priority: 1
          })

          plan_id

        _other ->
          nil
      end
    end
  end

  defp board_goal(%{kind: :spawn, body: %{config: config}}),
    do: "spawn node #{config.node_id} (#{config.purpose})"

  defp board_goal(%{kind: :retire, body: %{node_id: node_id, reason: reason}}),
    do: "retire node #{node_id} (#{reason})"

  defp board_close(%{plan_id: nil}), do: :ok

  defp board_close(%{plan_id: plan_id, outcome: :approved}) do
    if Process.whereis(PlanBoard), do: PlanBoard.finalize_plan(plan_id)
    :ok
  end

  defp board_close(%{plan_id: plan_id, outcome: :refused}) do
    if Process.whereis(PlanBoard), do: PlanBoard.cancel_plan(plan_id, :proposal_refused)
    :ok
  end

  # ------------------------------------------------------------------
  # Guards
  # ------------------------------------------------------------------

  defp ensure_settler(proposal_id, settler) do
    if settler in @settlers do
      :ok
    else
      Log.record(:s4_proposal_settlement_rejected, %{
        proposal_id: proposal_id,
        settler: settler,
        reason: "invalid_settler"
      })

      {:error, :invalid_settler}
    end
  end

  defp fetch_open(state, proposal_id) do
    case Map.fetch(state.proposals, proposal_id) do
      {:ok, %{status: :proposed} = proposal} -> {:ok, proposal}
      {:ok, _settled} -> {:error, :already_settled}
      :error -> {:error, :not_found}
    end
  end

  defp ensure_decision(decision) when decision in [:approve, :refuse], do: :ok
  defp ensure_decision(_other), do: {:error, :invalid_decision}

  defp ensure_live(node_id) do
    if NodeSupervisor.whereis(node_id, :root), do: :ok, else: {:error, :not_found}
  end

  defp ensure_not_live(node_id) do
    if NodeSupervisor.whereis(node_id, :root), do: {:error, :already_exists}, else: :ok
  end

  defp ensure_no_open_spawn(state, node_id) do
    open? =
      Enum.any?(state.proposals, fn {_id, p} ->
        p.status == :proposed and p.kind == :spawn and p.body.config.node_id == node_id
      end)

    if open?, do: {:error, :duplicate_proposal}, else: :ok
  end

  defp ensure_no_open_retire(state, node_id) do
    open? =
      Enum.any?(state.proposals, fn {_id, p} ->
        p.status == :proposed and p.kind == :retire and p.body.node_id == node_id
      end)

    if open?, do: {:error, :duplicate_proposal}, else: :ok
  end

  # ------------------------------------------------------------------
  # The evaluate policy (R1/R2 over the recorded state)
  # ------------------------------------------------------------------

  defp evaluate_candidates(state) do
    entries = audit_entries()
    live = NodeSupervisor.list_nodes()

    r1_candidates(entries, live, state) ++ r2_candidates(entries, live, state)
  end

  defp r1_candidates(entries, live, state) do
    amendments =
      entries
      |> Enum.filter(&(&1["type"] == "s4_amendment_proposal"))
      |> Enum.group_by(& &1["payload"]["child_id"])

    Enum.flat_map(amendments, fn {node_id, node_amendments} ->
      with true <- length(node_amendments) >= @amendment_threshold,
           true <- Enum.any?(live, &(&1.id == node_id)),
           {:ok, config} <- NodeSupervisor.node_config(node_id),
           sibling_id = node_id <> "/sibling",
           true <- not Enum.any?(live, &(&1.id == sibling_id)),
           :ok <- ensure_no_open_spawn(state, sibling_id) do
        latest = node_amendments |> Enum.max_by(& &1["seq"]) |> Map.get("payload")
        ask = Map.get(latest, "amendment", %{})

        budgets =
          Map.merge(config.s3_budgets, Map.new(ask, fn {k, v} -> {String.to_atom(k), v} end))

        sibling = %Config{config | node_id: sibling_id, s3_budgets: budgets}
        [%{kind: :spawn, body: %{config: sibling}}]
      else
        _no_candidate -> []
      end
    end)
  end

  defp r2_candidates(entries, live, state) do
    forecasts =
      entries
      |> Enum.filter(&(&1["type"] == "s4_forecast"))
      |> Enum.group_by(& &1["payload"]["child_id"])

    Enum.flat_map(forecasts, fn {node_id, node_forecasts} ->
      recent = node_forecasts |> Enum.sort_by(& &1["seq"]) |> Enum.take(-@idle_forecasts)

      with true <- length(recent) == @idle_forecasts,
           true <- Enum.all?(recent, &(&1["payload"]["demand"] == 0)),
           true <- Enum.any?(live, &(&1.id == node_id)),
           :ok <- ensure_no_open_retire(state, node_id) do
        [%{kind: :retire, body: %{node_id: node_id, reason: :idle}}]
      else
        _no_candidate -> []
      end
    end)
  end

  defp audit_entries do
    if Process.whereis(Log), do: Log.entries_between(), else: []
  end
end
