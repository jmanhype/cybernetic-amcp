defmodule Cybernetic.Workloads.SDLC.Executors.GitHubMCP.RegistryTransport do
  @moduledoc """
  The production GitHub MCP transport: the existing MCP
  stack, reused rather than duplicated.

  A GitHub MCP server aggregated by Magg
  (`Cybernetic.MCP.MAGGAdapter`) has its tools registered
  in the Hermes registry under `magg_<backend>_<tool>` —
  for a backend named `github`, `magg_github_list_issues`.
  This transport maps the official server's own tool
  names onto that prefix and invokes **through
  `Cybernetic.VSM.Node.ToolAccess`**, the governance gate
  for a node's Magg-mediated tools — never the registry
  directly. Registration is discovery, not permission;
  the adapter's closed capability map decides which tools
  may be named, and ToolAccess still decides whether this
  node may invoke them, audit-recording the invocation
  exactly as it does for every other backend tool.

  That is why a `:node_id` option is required: without a
  node there is no envelope to decide against, so the
  transport reports itself unavailable
  (`{:error, :node_id_required}`) and the adapter falls
  back to the proven REST path. It never invents an
  identity to get past the gate.

  Options: `:node_id` (required to call), `:registry_prefix`
  (default `"magg_github_"` — a deployment whose Magg
  backend carries another name states it here),
  `:invoker` / `:lister` (test seams replacing
  `ToolAccess.invoke/4` / the registry read). Remaining
  options ride through to `ToolAccess.invoke/4`, whose
  own seams (`:envelope`, …) keep working.

  Untested live, disclosed: no GitHub MCP server is
  aggregated in the reference instance yet, so the prefix
  shape follows the Magg adapter's documented naming and
  the hermetic tests pin this module's side of the
  contract only.
  """

  @behaviour Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Transport

  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.VSM.Node.ToolAccess

  @default_prefix "magg_github_"

  @doc """
  The GitHub tools the registry currently holds, as the
  official server's own (unprefixed) names. A registry
  that is not running is an error, never an empty list
  dressed as a server with no tools.
  """
  @impl true
  @spec list_tools(keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def list_tools(opts) do
    prefix = prefix(opts)
    lister = Keyword.get(opts, :lister, &Registry.list_tools/0)

    case lister.() do
      {:ok, tools} when is_list(tools) ->
        names =
          for %{name: name} <- tools,
              is_binary(name),
              String.starts_with?(name, prefix) do
            String.replace_prefix(name, prefix, "")
          end

        {:ok, names}

      {:error, reason} ->
        {:error, reason}

      _other ->
        {:error, :unexpected_registry_response}
    end
  catch
    :exit, _ -> {:error, :registry_unavailable}
  end

  @doc """
  Invoke one GitHub tool through the node's ToolAccess
  gate. Refuses to run at all without a `:node_id`.
  """
  @impl true
  @spec call_tool(String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_tool(tool, arguments, opts) when is_binary(tool) and is_map(arguments) do
    case Keyword.get(opts, :node_id) do
      node_id when is_binary(node_id) and node_id != "" ->
        invoker = Keyword.get(opts, :invoker, &ToolAccess.invoke/4)

        case invoker.(node_id, prefix(opts) <> tool, arguments, opts) do
          {:ok, result} when is_map(result) -> {:ok, result}
          {:ok, _other} -> {:error, :unexpected_tool_result}
          {:error, reason} -> {:error, reason}
          _other -> {:error, :unexpected_tool_result}
        end

      _missing ->
        {:error, :node_id_required}
    end
  catch
    :exit, _ -> {:error, :registry_unavailable}
  end

  defp prefix(opts), do: Keyword.get(opts, :registry_prefix, @default_prefix)
end
