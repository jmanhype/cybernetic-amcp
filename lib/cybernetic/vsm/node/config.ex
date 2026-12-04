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
  (`docs/VSM-NODE-FOUNDATION-SKETCH.md`, Jay's ruling
  2026-12-04). The grant a node runs under is a translation of
  this struct, not a new authority: `purpose` and `policies`
  pass to the grant unchanged, and `s3_budgets` merges over
  the spawner's default quotas in
  `Cybernetic.VSM.Recursive.Supervisor.spawn_child/2`.

  Credentials are references, never values: `target` carries a
  `credential_ref` naming where the secret lives (vault /
  connector); the workload resolves it at use time. A secret
  value never enters this struct, a grant, or the audit log.
  """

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

      true ->
        {:ok, config}
    end
  end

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
      governor_check_interval_ms: config.governor_check_interval_ms,
      config: config
    }
  end

  defp non_empty_string?(value), do: is_binary(value) and value != ""
end
