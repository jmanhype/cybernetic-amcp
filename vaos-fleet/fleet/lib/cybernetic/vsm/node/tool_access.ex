defmodule Cybernetic.VSM.Node.ToolAccess do
  @moduledoc """
  The governance gate for a node's use of Magg-mediated
  tools (Track B: the Magg factory hookup).

  Magg (`Cybernetic.MCP.MAGGAdapter`) registers everything
  it aggregates in the Hermes registry under `magg_`
  names, unfiltered — dynamic server management is Magg's
  point. Registration is discovery, not permission. This
  gate is where a *node's* invocations are decided,
  against the node's live ChildS5 envelope:

  - **Backend tools** (registry `magg_<server>_<tool>`,
    remote name carries the backend's own prefix) are the
    default ceiling: any node may invoke the tools of
    servers already aggregated. Using what the environment
    already offers widens nothing.
  - **Management tools** (remote name carries Magg's own
    `magg_` self-prefix: `magg_magg_add_server`,
    `magg_magg_status`, …) are capability surface, not
    work surface. Adding or enabling an MCP server is a
    node acquiring new capability — self-widening by
    another name — so every management invocation requires
    the node's grant to carry the tool-acquisition
    allowance (`tool_acquisition` in the envelope, founded
    by the grant and widen-able only through the amendment
    path, exactly like the worker-kind allowance).
  - **Cohesion ceiling.** The Pedram-route Step 1 frame
    integrates at the amendment seam, not here: the
    ceiling's vocabulary — the numeric bounds and the
    cohesion kinds — budgets no tool dimension, so a
    child's own ChildS5 can never widen itself onto this
    allowance (`self_scale_child/2` refuses the flip
    `:exceeds_cohesion_ceiling` in ChildS5's cohesion
    check). The allowance reaches a node only from the
    level above — the founding grant or the amendment
    path — which is the same authority that sets the
    ceiling. The gate therefore follows the envelope,
    and every acquisition record carries the effective
    cohesion ceiling the node stood in, so the trail
    shows the frame alongside the grant.

  Every decision lands in the audit record:
  `:tool_invocation` for an invocation that ran (with its
  outcome), `:tool_invocation_refused` for a refusal
  (the tool is never invoked), and `:tool_acquisition`
  for a successful acquisition (server added/enabled, a
  kit loaded, a reconfiguration) carrying the authorizing
  grant, so the record of *who let the node grow, and by
  what grant* survives independently of Magg's own config.

  Non-Magg registry tools are outside this gate's
  jurisdiction: they carry their own governance (the EOS
  board tool's provider auth, the code-analysis tool's
  mandate seam) and pass here untouched.
  """

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor

  @typedoc "How a registry tool name stands to Magg's aggregation."
  @type class :: :management | :backend | :other

  @typedoc "A gate refusal: the tool was not invoked."
  @type denial :: {:tool_access_denied, atom()} | :envelope_unavailable

  # Magg 1.3.0's self tools whose successful invocation
  # leaves the node with capability it did not have:
  # a server added or enabled, a kit loaded, or the
  # aggregator reconfigured (reload / smart configure can
  # both land servers the node never named). Removal and
  # disabling narrow the surface and are not acquisitions;
  # the read-only self tools are neither.
  @acquisition_remote_tools [
    "magg_add_server",
    "magg_enable_server",
    "magg_load_kit",
    "magg_reload_config",
    "magg_smart_configure"
  ]

  @doc """
  Classify a registry tool name. Magg registrations are
  `magg_<remote>`; a remote name carrying Magg's own
  `magg_` self-prefix is one of Magg's management tools,
  any other remote name is an aggregated backend's tool.
  A name with no `magg_` bridge prefix at all is not
  Magg-mediated.
  """
  @spec classify(String.t()) :: class()
  def classify("magg_" <> remote) do
    if String.starts_with?(remote, "magg_"), do: :management, else: :backend
  end

  def classify(_other), do: :other

  @doc """
  Whether invoking this tool, successfully, is an
  acquisition: the node ends the call with capability it
  did not have when the call began.
  """
  @spec acquisition?(String.t()) :: boolean()
  def acquisition?("magg_" <> remote), do: remote in @acquisition_remote_tools
  def acquisition?(_other), do: false

  @doc """
  Decide whether the node whose envelope this is may
  invoke `tool_name`. Pure: the envelope is the whole
  input, so the policy is testable without a live child.
  """
  @spec authorize(map(), String.t()) :: :ok | {:error, denial()}
  def authorize(envelope, tool_name) when is_map(envelope) do
    case classify(tool_name) do
      :management -> authorize_management(envelope)
      _other -> :ok
    end
  end

  defp authorize_management(envelope) do
    if Map.get(envelope, :tool_acquisition) == true do
      :ok
    else
      {:error, {:tool_access_denied, :tool_acquisition_not_granted}}
    end
  end

  @doc """
  Invoke a registry tool on behalf of a node, through the
  gate. The node's envelope is read live from its ChildS5
  (so an amendment is in force the moment it is adopted);
  `opts[:envelope]` overrides the read (the test seam),
  `opts[:cohesion_ceiling]` overrides the ceiling carried
  into an acquisition record (likewise), and
  `opts[:invoker]` overrides the registry call (likewise).
  A node whose envelope cannot be read fails closed:
  `{:error, :envelope_unavailable}`, recorded as a
  refusal.

  Returns the registry's own result: `{:ok, result}` or
  `{:error, reason}`.
  """
  @spec invoke(String.t(), String.t(), map(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def invoke(node_id, tool_name, params \\ %{}, opts \\ []) do
    case resolve_context(node_id, opts) do
      {:ok, envelope, ceiling} ->
        case authorize(envelope, tool_name) do
          :ok ->
            run_invocation(node_id, tool_name, params, envelope, ceiling, opts)

          {:error, denial} ->
            refuse(node_id, tool_name, denial, Coordinates.tool_grants(envelope))
        end

      :error ->
        refuse(node_id, tool_name, :envelope_unavailable, Coordinates.unknown_tool_grants())
    end
  end

  defp resolve_context(node_id, opts) do
    case Keyword.get(opts, :envelope) do
      nil -> live_context(node_id)
      envelope when is_map(envelope) -> {:ok, envelope, Keyword.get(opts, :cohesion_ceiling)}
    end
  end

  # The context is ChildS5's state, read through its
  # metrics — the same inspection read the workload's
  # settlement path uses; the envelope and the effective
  # cohesion ceiling ride the same reply. Any failure (no
  # such node, no live S5, the registry itself down) is
  # an unavailable envelope, never a crash and never an
  # allow.
  defp live_context(node_id) do
    case RecursiveSupervisor.whereis(node_id, :s5) do
      nil ->
        :error

      s5 ->
        try do
          metrics = ChildS5.metrics(s5)
          {:ok, metrics.envelope, Map.get(metrics, :cohesion_ceiling)}
        catch
          :exit, _ -> :error
        end
    end
  rescue
    ArgumentError -> :error
  end

  # `tool` is the observed call; `tool_grants` is the
  # envelope's authorized ceiling (Audit.Coordinates).
  # Neither is derived from the other.
  defp refuse(node_id, tool_name, denial, grants) do
    Log.record(:tool_invocation_refused, %{
      node_id: node_id,
      tool: tool_name,
      class: classify(tool_name),
      reason: json_safe(denial),
      tool_grants: grants
    })

    {:error, denial}
  end

  defp run_invocation(node_id, tool_name, params, envelope, ceiling, opts) do
    invoker = Keyword.get(opts, :invoker, &Registry.invoke_tool/3)
    class = classify(tool_name)

    result = invoker.(tool_name, params, %{node_id: node_id})

    Log.record(:tool_invocation, %{
      node_id: node_id,
      tool: tool_name,
      class: class,
      outcome: outcome_of(result),
      tool_grants: Coordinates.tool_grants(envelope)
    })

    if acquisition?(tool_name) and match?({:ok, _}, result) do
      Log.record(:tool_acquisition, %{
        node_id: node_id,
        tool: tool_name,
        server: server_name(params),
        grant: %{tool_acquisition: true, cohesion_ceiling: ceiling},
        tool_grants: Coordinates.tool_grants(envelope)
      })
    end

    result
  end

  defp outcome_of({:ok, _result}), do: :ok
  defp outcome_of({:error, _reason}), do: :error
  defp outcome_of(_other), do: :ok

  # The acquired server's name, when the call names one:
  # add_server / enable_server / load_kit all carry it as
  # the call's `name`. Anything else records as unknown —
  # the acquisition record stands on the tool and grant.
  defp server_name(params) when is_map(params) do
    case Map.get(params, "name") || Map.get(params, :name) do
      name when is_binary(name) -> name
      _other -> nil
    end
  end

  defp server_name(_params), do: nil

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); anything that is not already a JSON scalar is
  # recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
