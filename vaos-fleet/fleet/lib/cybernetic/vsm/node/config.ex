defmodule Cybernetic.VSM.Node.Config do
  @moduledoc """
  The parameterized supervision unit for a spawned node.

  A node is any viable unit the DynamicSupervisor hosts: today
  an SDLC node (one per sandbox repo); tomorrow any workload
  class. Nothing in this struct names a workload — `workload`
  is a module implementing `Cybernetic.VSM.Node.Workload`, so
  the tree is meta-recursion-ready: a node whose parent is
  another node is expressed by `parent_id` alone.

  Filed as part of the node foundation sketch
  (`docs/VSM-NODE-FOUNDATION-SKETCH.md`, the owner's ruling
  2026-12-04). The grant a node runs under is a translation of
  this struct, not a new authority: `purpose` and `policies`
  pass to the grant unchanged, and `s3_budgets` merges over
  the spawner's default quotas in
  `Cybernetic.VSM.Recursive.Supervisor.spawn_child/2`.

  Credentials are references, never values: `target` carries a
  `credential_ref` naming where the secret lives (vault /
  connector); the workload resolves it at use time. A secret
  value never enters this struct, a grant, or the audit log.

  `worker_kinds` (producing-S1 build, step 1) is grant-side:
  the set of `Cybernetic.VSM.Node.Worker` kinds this node
  may run. `nil` (the default) leaves the child
  unrestricted — the pre-seam behavior. A list makes
  ChildS5 authorize every admission's kind against the
  allowance carried in its envelope; widening the allowance
  afterwards flows through the amendment path
  (`scale_child/2`), never an edit to a live config.

  `cohesion_ceiling` and `cohesion_kinds` (Pedram-route
  redesign, step 1) are grant-side too: the frame inside
  which the node's own ChildS5 may widen its envelope on
  its own authority (`self_scale_child/2`). Both are set
  here, by the level above, at founding — only the level
  above can change them. `nil` (the default) means zero
  self-widening room: the founding envelope IS the ceiling,
  the exact legacy behavior. The ceiling's shape is
  validated by ChildS5 at grant time
  (`:invalid_cohesion_ceiling`); `cohesion_kinds` is
  shape-checked here and superset-checked against
  `worker_kinds` by ChildS5.

  `tool_acquisition` (Track B, the Magg factory hookup) is
  the same shape of grant-side allowance for a different
  surface: whether the node may invoke Magg's management
  tools — adding or enabling an MCP server is the node
  acquiring new capability, so it is granted, never
  assumed. `false` (the default) leaves the node at the
  default ceiling (read-only use of the backend tools
  Magg already aggregates); `true` founds the allowance
  in ChildS5's envelope, and widening a live node onto it
  flows through the amendment path. The gate itself is
  `Cybernetic.VSM.Node.ToolAccess`. The cohesion frame
  budgets no tool dimension, so the allowance can never
  be self-granted through `self_scale_child/2` — a
  self-amendment asking for it is refused
  `:exceeds_cohesion_ceiling`; only the level above can
  grant it, at founding or by amendment.
  """

  alias Cybernetic.VSM.Node.Worker

  @enforce_keys [:node_id, :parent_id, :workload, :purpose]
  defstruct [
    :node_id,
    :parent_id,
    :workload,
    :purpose,
    policies: [],
    amqp_prefix: nil,
    belief_namespace: nil,
    s3_budgets: %{},
    worker_kinds: nil,
    cohesion_ceiling: nil,
    cohesion_kinds: nil,
    tool_acquisition: false,
    target: %{},
    governor_check_interval_ms: 5_000
  ]

  @type t :: %__MODULE__{
          node_id: String.t(),
          parent_id: String.t(),
          workload: module(),
          purpose: String.t(),
          policies: [String.t()],
          amqp_prefix: String.t() | nil,
          belief_namespace: String.t() | nil,
          s3_budgets: %{
            optional(:workers) => pos_integer(),
            optional(:rate_limit) => pos_integer(),
            optional(:memory_mb) => pos_integer()
          },
          worker_kinds: [atom()] | nil,
          cohesion_ceiling:
            %{
              optional(:workers) => pos_integer(),
              optional(:rate_limit) => pos_integer(),
              optional(:memory_mb) => pos_integer()
            }
            | nil,
          cohesion_kinds: [atom()] | nil,
          tool_acquisition: boolean(),
          target: map(),
          governor_check_interval_ms: pos_integer()
        }

  @doc """
  Validate a config before it reaches the spawner.

  Checks the fields the foundation itself depends on: a
  non-empty string `node_id` (it becomes the registry key and
  the child id — identity is caller-supplied and stable on the
  node path), a non-empty `parent_id` (`"root"` for
  parent-level nodes), a `workload` module atom, and a
  non-empty `purpose` (a grant with no purpose binding is
  refused downstream by ChildS5; failing here gives the caller
  the clearer error).
  """
  @spec validate(t()) :: {:ok, t()} | {:error, {:invalid_config, atom()}}
  def validate(%__MODULE__{} = config) do
    cond do
      not non_empty_string?(config.node_id) ->
        {:error, {:invalid_config, :node_id_required}}

      not non_empty_string?(config.parent_id) ->
        {:error, {:invalid_config, :parent_id_required}}

      not is_atom(config.workload) or is_nil(config.workload) ->
        {:error, {:invalid_config, :workload_required}}

      not non_empty_string?(config.purpose) ->
        {:error, {:invalid_config, :purpose_required}}

      not valid_worker_kinds?(config.worker_kinds) ->
        {:error, {:invalid_config, :invalid_worker_kinds}}

      true ->
        validate_allowances(config)
    end
  end

  # The grant-side allowances (the cohesion kinds and the
  # tool-acquisition flag) validate after the identity
  # fields, each with its own refusal reason.
  defp validate_allowances(config) do
    cond do
      not valid_worker_kinds?(config.cohesion_kinds) ->
        {:error, {:invalid_config, :invalid_cohesion_kinds}}

      not is_boolean(config.tool_acquisition) ->
        {:error, {:invalid_config, :invalid_tool_acquisition}}

      true ->
        {:ok, config}
    end
  end

  defp valid_worker_kinds?(nil), do: true

  defp valid_worker_kinds?(kinds) when is_list(kinds) do
    kinds != [] and Enum.all?(kinds, &(&1 in Worker.kinds()))
  end

  defp valid_worker_kinds?(_other), do: false

  @doc """
  Translate a config into the spawn spec the existing spawner
  consumes. The node's identity rides as `spec.id` (honored by
  `Cybernetic.VSM.Recursive.Supervisor.spawn_child/2` since the
  node foundation), and the whole config rides as `spec.config`
  so the child's processes can read their target, namespaces,
  and routing prefix from it.
  """
  @spec to_spec(t()) :: map()
  def to_spec(%__MODULE__{} = config) do
    %{
      id: config.node_id,
      purpose: config.purpose,
      policies: config.policies,
      worker_kinds: config.worker_kinds,
      cohesion_ceiling: config.cohesion_ceiling,
      cohesion_kinds: config.cohesion_kinds,
      tool_acquisition: config.tool_acquisition,
      governor_check_interval_ms: config.governor_check_interval_ms,
      config: config
    }
  end

  defp non_empty_string?(value), do: is_binary(value) and value != ""
end
