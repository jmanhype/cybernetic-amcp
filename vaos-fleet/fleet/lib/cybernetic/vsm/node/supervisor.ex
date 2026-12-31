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
  alias Cybernetic.Workloads.SDLC.Intake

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
          | {:error, :global_stop}
  def spawn_node(%Config{} = config) do
    # No resurrection under a standing global stop
    # (UNI-67ry): the stop check and the spawn are one
    # serialized unit under the spawn gate, and the halt
    # enumeration takes the same gate. A spawn that began
    # before the stop record landed therefore either
    # completes before the halt enumerates (and is halted
    # by it) or waits behind the halt and then re-reads
    # the standing stop and refuses. There is no window
    # in which a child can cross the enumeration.
    with_spawn_gate(:spawn, fn ->
      if Intake.stopped?() do
        {:error, :global_stop}
      else
        with {:ok, config} <- Config.validate(config) do
          Supervisor.spawn_child(Config.to_spec(config), config.s3_budgets)
        end
      end
    end)
  end

  @doc """
  Serialize a spawn or halt-enumeration against every
  other spawn/halt (UNI-67ry spawn-vs-stop race): the
  check-to-spawn sequence and the halt enumeration can
  never interleave. `:global.trans/2` is the lock — no
  extra supervised process, released if the holder dies,
  and the fleet is single-node (`RELEASE_DISTRIBUTION=none`)
  so the global lock is a local mutex in practice.
  Callers must not nest it: spawn paths and
  `Fleet.halt_children/0` each take it exactly once.
  """
  @spec with_spawn_gate(atom(), (-> result)) :: result when result: term()
  def with_spawn_gate(label \\ :unlabeled, fun) when is_atom(label) and is_function(fun, 0) do
    # Instrumentation (UNI-67ry gate-order proof): when an
    # observer pid is configured, each attempt/acquisition/
    # release is traced with its label. Acquired/released
    # are sent while holding the gate, so observer receipt
    # order is acquisition order. No observer (production
    # default) = no sends, no behavior change.
    gate_trace(label, :attempt)

    :global.trans({{:vaos_spawn_gate, __MODULE__}, self()}, fn ->
      gate_trace(label, :acquired)

      try do
        fun.()
      after
        gate_trace(label, :released)
      end
    end)
  end

  defp gate_trace(label, event) do
    case Application.get_env(:cybernetic, :spawn_gate_observer) do
      pid when is_pid(pid) ->
        send(
          pid,
          {:spawn_gate, event, label, self(), System.monotonic_time(:millisecond)}
        )

      _other ->
        :ok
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
  @doc """
  Halt a node for the fleet global stop (UNI-67ry): forced
  termination, sub-nodes first, workers in flight do not
  block it — the kill switch must land on every child
  inside its bound. Unlike `retire_node/1` this is not a
  deliberate retirement; the fleet respawns the node from
  its configured entry when the stop lifts. Returns `:ok`
  or `{:error, :not_found}` for a node that is not live.
  """
  @spec halt_node(String.t()) :: :ok | {:error, term()}
  def halt_node(node_id), do: Supervisor.kill_child(node_id, :global_stop)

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
