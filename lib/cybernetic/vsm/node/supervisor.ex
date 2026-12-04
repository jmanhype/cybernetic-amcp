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
  with `role` one of the fixed atoms `:root | :s5 | :s3 | :s4 | :workload`.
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
  unknown node, or `{:error, :termination_conflict}` when a
  termination for this node already won.
  """
  @spec retire_node(String.t()) ::
          :ok | {:error, :not_found} | {:error, :termination_conflict}
  def retire_node(node_id), do: Supervisor.kill_child(node_id)

  @doc "List all live nodes with purpose, envelope, and metrics."
  @spec list_nodes() :: [map()]
  def list_nodes, do: Supervisor.list_children()

  @doc "A node's real metrics, read from its own processes (nil fields when gone)."
  @spec node_metrics(String.t()) :: map()
  def node_metrics(node_id), do: Supervisor.get_child_metrics(node_id)
end
