defmodule Cybernetic.VSM.Node.Supervisor do
  @moduledoc """
  The node-facing spawner: step 1 of the node foundation
  (sketch: `docs/VSM-NODE-FOUNDATION-SKETCH.md`).

  This module is a facade over the machinery Q-46 built in
  `Cybernetic.VSM.Recursive.Supervisor` — the Registry
  (`Cybernetic.VSM.Registry`), the DynamicSupervisor, and
  `Cybernetic.VSM.Recursive.Lifecycle` — with the unit of
  spawning generalized from an ad-hoc spec map to a
  `%Cybernetic.VSM.Node.Config{}`. It adds no new authority:
  every spawn passes the same ChildS5 grant validation and
  Lifecycle ceiling as `spawn_child/2`, and every retirement
  goes through the same Lifecycle termination protocol.

  Addressing follows the standing rule: every dynamic process
  in a node is named
  `{:via, Registry, {Cybernetic.VSM.Registry, {node_id, role}}}`
  with `role` one of the fixed atoms
  `:root | :s5 | :s3 | :s4 | :workload | :bus | :improvement`
  (`:bus` is the node's AMQP bus consumer, Track E — present
  only on bus-enabled nodes; `:improvement` is the node's
  improvement organ, Pedram-route step 3 — present on every
  node child).
  No process name is ever a generated atom.
  """

  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Recursive.Supervisor

  @doc """
  The via tuple naming a process of a node:
  `{:via, Registry, {Cybernetic.VSM.Registry, {node_id, role}}}`.
  Delegates to the recursive spawner's `via/2`, which names
  the same registry since the foundation rename.
  """
  @spec via(String.t(), atom()) ::
          {:via, Registry, {Cybernetic.VSM.Registry, {String.t(), atom()}}}
  def via(node_id, role), do: Supervisor.via(node_id, role)

  @doc "The pid registered for a node's role, or nil."
  @spec whereis(String.t(), atom()) :: pid() | nil
  def whereis(node_id, role), do: Supervisor.whereis(node_id, role)

  @doc """
  Spawn a node from its config.

  The config is validated, translated to the spawner's spec
  (`Config.to_spec/1`, with `s3_budgets` as the limits), and
  spawned under the node's own caller-supplied `node_id` —
  identity on the node path is stable, and a second spawn of a
  live `node_id` is refused.

  Returns `{:ok, pid, node_id}`,
  `{:error, {:invalid_config, reason}}` when the config fails
  validation, `{:error, :grant_refused, reason}` when the
  grant fails ChildS5 validation, `{:error, :already_exists}`
  when the id is already live, or
  `{:error, :max_children_reached}` at the live-node ceiling.
  """
  @spec spawn_node(Config.t()) ::
          {:ok, pid(), String.t()}
          | {:error, {:invalid_config, atom()}}
          | {:error, :grant_refused, term()}
          | {:error, :already_exists}
          | {:error, :max_children_reached}
  def spawn_node(%Config{} = config) do
    with {:ok, config} <- Config.validate(config) do
      Supervisor.spawn_child(Config.to_spec(config), config.s3_budgets)
    end
  end

  @doc """
  Retire a node (termination for cause `:operator_kill`, the
  operator path). Returns `:ok`, `{:error, :not_found}` for an
  unknown node, `{:error, {:workers_in_flight, count}}` when
  the node's ChildS3 still has active workers (a deliberate
  retirement never lands on in-flight work; the refusal is
  audit-recorded), `{:error, {:subnodes_live, ids}}` when the
  node still has live sub-nodes (Pedram-route step 2: leaves
  retire before roots; the refusal is audit-recorded), or
  `{:error, :termination_conflict}` when a termination for
  this node already won.
  """
  @spec retire_node(String.t()) ::
          :ok
          | {:error, :not_found}
          | {:error, {:workers_in_flight, non_neg_integer()}}
          | {:error, {:subnodes_live, [String.t()]}}
          | {:error, :termination_conflict}
  def retire_node(node_id), do: Supervisor.kill_child(node_id)

  @doc "List all live nodes with purpose, envelope, and metrics."
  @spec list_nodes() :: [map()]
  def list_nodes, do: Supervisor.list_children()

  @doc "A node's real metrics, read from its own processes (nil fields when gone)."
  @spec node_metrics(String.t()) :: map()
  def node_metrics(node_id), do: Supervisor.get_child_metrics(node_id)

  @doc """
  The config a live node was spawned from, retained in the
  fleet directory at spawn. This is descriptive only — the
  retained copy grants no authority and executes nothing;
  Parent S4's proposal actor reads it to describe siblings.
  Returns `{:error, :not_found}` for an unknown node and
  `{:error, :no_config}` for a legacy child spawned without
  one.
  """
  @spec node_config(String.t()) ::
          {:ok, Config.t()} | {:error, :not_found | :no_config}
  def node_config(node_id) do
    case Supervisor.retained_spec(node_id) do
      {:ok, spec} when is_map(spec) ->
        case Map.get(spec, :config) do
          %Config{} = config -> {:ok, config}
          _other -> {:error, :no_config}
        end

      {:ok, _other} ->
        {:error, :no_config}

      :error ->
        {:error, :not_found}
    end
  end
end
