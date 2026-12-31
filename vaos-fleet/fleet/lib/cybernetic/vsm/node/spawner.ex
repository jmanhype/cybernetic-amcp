defmodule Cybernetic.VSM.Node.Spawner do
  @moduledoc """
  The child-side spawn seam of Pedram-route step 2 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §5): the only path by which a
  node creates a sub-node, and the seam through which it
  retires one.

  ## Placement (§5.4)

  Spawning is an act of the unit as a whole. ChildS4 has no
  spawning role — its forecast informs, nothing more. The
  parent's ChildS5 decides (policy: whether this unit
  reproduces, and under what derived grant); the parent's
  ChildS3 subdivision state constrains (the resource act,
  enforced inside `Cybernetic.VSM.Recursive.Lifecycle`'s
  serialized admission — see
  `Cybernetic.VSM.Recursive.Supervisor.spawn_child_under/3`);
  and the workload orchestrates the call, the same
  caller-orchestrates pattern the amendment protocol uses.
  This module is the act, not the decider: it assembles the
  derived grant from the sub-config the parent's S5 wrote
  and the parent's current operative state, and the
  sub-node's own ChildS5 validates that grant at start on
  the identical bar as any child. There is no parent
  settlement — the level above learns of a spawn through
  the audit record, not through a request.

  ## Identity and depth

  A sub-node's id is path-shaped: `"<parent_id>/<segment>"`,
  extending the precedent already in the tree (the retired
  settlement layer's sibling ids were `"<node_id>/sibling"`). Depth is
  counted through `parent_id`, not parsed out of the id —
  depth-1 ids already contain slashes (`"sdlc/<repo>"`).
  A node parented to `"root"` is depth 1; its sub-nodes
  are depth 2; a depth-2 node's spawner calls answer
  `:max_depth_reached`. Hosting stays flat: sub-nodes live
  under the same `Recursive.DynamicSup` and Lifecycle
  directory as their parent.

  ## Records

  Every outcome is audit-recorded: `:subnode_spawned`
  (carrying the derived purpose beside the parent's, per
  §5.4 — the pairing is auditable by record and review),
  `:subnode_spawn_refused` with the refusal, and
  `:subnode_retired`. The cascade that retires orphans of
  a dead parent is Lifecycle's, recorded there
  (`:subnode_cascade`).
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor
  alias Cybernetic.Workloads.SDLC.Intake

  @doc """
  Spawn a sub-node of `parent` from the derived `sub`
  config the parent's own S5 wrote.

  `sub.parent_id` must equal `parent.node_id`
  (`:not_parent` otherwise) and `sub.node_id` must be the
  path-shaped `"<parent_id>/<segment>"`. The derived grant
  passes the identical `ChildS5.validate_grant/1` bar, and
  admission enforces the §5.3 limits inside Lifecycle:
  the per-parent (4), per-subtree (16) and global (40)
  population counts, and budget subdivision — the parent's
  own measured usage reserved first, then its live
  sub-nodes' bounds, then the candidate, all inside the
  parent's operative envelope. No level mints budget.

  Returns `{:ok, pid, sub_node_id}`, or:

  - `{:error, {:invalid_config, reason}}` — either config
    fails the foundation validation (the `spawn_node/1`
    surface, carried here unchanged)
  - `{:error, :grant_refused, reason}` — the derived grant
    fails validation, the parent's operative state cannot
    be read, or the sub-node id is not path-shaped
  - `{:error, :not_parent}` — the sub is addressed to a
    different parent
  - `{:error, :max_depth_reached}` — the parent is itself
    a sub-node (depth 2)
  - `{:error, :max_subnodes_reached}` — the parent already
    has its four sub-nodes
  - `{:error, :population_ceiling}` — the subtree or
    global population count is full
  - `{:error, {:subdivision_exceeded, dimension}}` — the
    candidate does not fit what the parent has left
  - `{:error, :already_exists}` — the sub-node id is live
  """
  @spec spawn_subnode(Config.t(), Config.t()) ::
          {:ok, pid(), String.t()}
          | {:error, {:invalid_config, atom()}}
          | {:error, :grant_refused, term()}
          | {:error, :not_parent}
          | {:error, :max_depth_reached}
          | {:error, :max_subnodes_reached}
          | {:error, :population_ceiling}
          | {:error, {:subdivision_exceeded, atom()}}
          | {:error, :already_exists}
          | {:error, :global_stop}
  def spawn_subnode(%Config{} = parent, %Config{} = sub) do
    case attempt_spawn(parent, sub) do
      {:ok, pid, sub_id} ->
        {:ok, pid, sub_id}

      {:error, _reason} = error ->
        record_spawn_refusal(parent, sub, error)

      {:error, _reason, _detail} = error ->
        record_spawn_refusal(parent, sub, error)
    end
  end

  defp record_spawn_refusal(parent, sub, error) do
    Log.record(:subnode_spawn_refused, %{
      parent_id: parent.node_id,
      child_id: sub.node_id,
      reason: refusal_reason(error)
    })

    error
  end

  defp attempt_spawn(parent, sub) do
    with {:ok, _parent} <- Config.validate(parent),
         {:ok, _sub} <- Config.validate(sub),
         :ok <- check_parentage(parent, sub),
         :ok <- check_path_shape(parent, sub),
         :ok <- check_parent_live(parent),
         :ok <- check_depth(parent) do
      start_subnode(parent, sub)
    end
  end

  defp start_subnode(parent, sub) do
    spec = Config.to_spec(sub)

    # Same spawn gate + standing-stop refusal as
    # spawn_node/1 (UNI-67ry): a sub-node must not be
    # born under a global stop or cross the halt
    # enumeration either.
    spawn_result =
      NodeSupervisor.with_spawn_gate(:subnode_spawn, fn ->
        if Intake.stopped?() do
          {:error, :global_stop}
        else
          RecursiveSupervisor.spawn_child_under(spec, sub.s3_budgets, parent.node_id)
        end
      end)

    case spawn_result do
      {:ok, pid, sub_id} ->
        Log.record(:subnode_spawned, %{
          parent_id: parent.node_id,
          child_id: sub_id,
          purpose: sub.purpose,
          parent_purpose: parent_purpose(parent),
          envelope: sub_envelope(sub_id)
        })

        {:ok, pid, sub_id}

      {:error, _reason} = error ->
        error

      {:error, _reason, _detail} = error ->
        error
    end
  end

  @doc """
  Retire a sub-node of `parent` (the deliberate path).

  Parentage is proven from the directory's retained config
  before anything is terminated: an unknown sub-node
  answers `{:error, :not_found}`, and one that is not
  `parent`'s answers `{:error, :not_parent}` (a legacy
  child, which carries no config, is no node's sub-node).
  The retirement itself is the existing drain-guarded
  `kill_child/2`: it refuses with
  `{:error, {:workers_in_flight, count}}` while the
  sub-node's ChildS3 has active workers, and with
  `{:error, {:subnodes_live, ids}}` if the sub-node somehow
  has live sub-nodes of its own — leaves retire before
  roots, on every path. `{:error, :termination_conflict}`
  passes through when a termination for the sub-node
  already won (the `kill_child/2` surface, named here
  because this seam's callers must handle it).
  """
  @spec retire_subnode(Config.t(), String.t()) ::
          :ok
          | {:error, {:invalid_config, atom()}}
          | {:error, :not_found | :not_parent}
          | {:error, {:workers_in_flight, non_neg_integer()}}
          | {:error, {:subnodes_live, [String.t()]}}
          | {:error, :termination_conflict}
  def retire_subnode(%Config{} = parent, sub_node_id) when is_binary(sub_node_id) do
    with {:ok, _parent} <- Config.validate(parent),
         :ok <- check_subnode_parentage(parent, sub_node_id) do
      case RecursiveSupervisor.kill_child(sub_node_id) do
        :ok ->
          Log.record(:subnode_retired, %{
            parent_id: parent.node_id,
            child_id: sub_node_id
          })

          :ok

        {:error, _reason} = error ->
          error
      end
    end
  end

  # The sub must be addressed to this parent. Checked
  # before any liveness or depth question: a misaddressed
  # sub is not this unit's act at all.
  defp check_parentage(parent, sub) do
    if sub.parent_id == parent.node_id, do: :ok, else: {:error, :not_parent}
  end

  # Identity is path-shaped (§5.2): the sub-node's id is
  # the parent's id extended by exactly one segment.
  defp check_path_shape(parent, sub) do
    prefix = parent.node_id <> "/"

    if String.starts_with?(sub.node_id, prefix) do
      segment = String.replace_prefix(sub.node_id, prefix, "")

      if segment != "" and not String.contains?(segment, "/") do
        :ok
      else
        {:error, :grant_refused, :subnode_id_not_path_shaped}
      end
    else
      {:error, :grant_refused, :subnode_id_not_path_shaped}
    end
  end

  # The derived grant is assembled from the parent's
  # CURRENT operative state; a parent that is not live has
  # none to assemble from.
  defp check_parent_live(parent) do
    case Lifecycle.child_state(parent.node_id) do
      :live -> :ok
      _other -> {:error, :grant_refused, :parent_not_live}
    end
  end

  # Depth through parentage, not id shape: a node parented
  # to "root" is depth 1 and may spawn; any other live
  # node's parent is a node, making it depth 2 — its own
  # spawner calls are past the cap.
  defp check_depth(parent) do
    if parent.parent_id == "root" do
      :ok
    else
      {:error, :max_depth_reached}
    end
  end

  defp check_subnode_parentage(parent, sub_node_id) do
    case NodeSupervisor.node_config(sub_node_id) do
      {:ok, %Config{parent_id: parent_id}} ->
        if parent_id == parent.node_id, do: :ok, else: {:error, :not_parent}

      {:error, :not_found} ->
        {:error, :not_found}

      {:error, :no_config} ->
        {:error, :not_parent}
    end
  end

  # The parent's purpose as its own S5 states it (the
  # operative truth for the spawn record's pairing), with
  # the caller's config as the fallback when the organ
  # cannot be read.
  defp parent_purpose(parent) do
    case RecursiveSupervisor.whereis(parent.node_id, :s5) do
      nil ->
        parent.purpose

      s5 ->
        try do
          ChildS5.metrics(s5).purpose
        catch
          :exit, _ -> parent.purpose
        end
    end
  end

  defp sub_envelope(sub_id) do
    case RecursiveSupervisor.whereis(sub_id, :s5) do
      nil ->
        nil

      s5 ->
        try do
          ChildS5.metrics(s5).envelope
        catch
          :exit, _ -> nil
        end
    end
  end

  # The refusal as it lands in the record: the bare reason
  # for the named refusals, the inspected tuple where the
  # reason carries data.
  defp refusal_reason({:error, :grant_refused, reason}), do: "grant_refused:#{inspect(reason)}"
  defp refusal_reason({:error, {:subdivision_exceeded, key}}), do: "subdivision_exceeded:#{key}"
  defp refusal_reason({:error, {:invalid_config, reason}}), do: "invalid_config:#{reason}"
  defp refusal_reason({:error, reason}), do: "#{reason}"
end
