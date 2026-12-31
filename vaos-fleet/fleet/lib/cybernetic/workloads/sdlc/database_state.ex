defmodule Cybernetic.Workloads.SDLC.DatabaseState do
  @moduledoc """
  The SDLC node's read of the run database's state,
  through the MCP tool registry (Track F, part 1).

  Workers sometimes need a fact about the database
  their work runs against — today, exactly one: the
  `:tester` worker's `db_checks`, the live state of
  the tables a mandate's acceptance names. The read
  goes through the Hermes registry
  (`Cybernetic.Core.MCP.Hermes.Registry`, the
  codebase's single source of truth for tool
  invocation) to the database tool's `analyze`
  operation — read-only, with a closed metric
  vocabulary (`row_count`, `size_bytes`). The table
  name travels as the tool's parameter and is bound
  server-side (`to_regclass($1)` in the tool); this
  module builds no SQL at all.

  The node acts under a service identity scoped to
  the one permission the read needs
  (`:database_read` on `:database`) — see
  `tool_context/1`. An unavailable registry, a refused
  authorization, or a database that cannot answer all
  surface as `{:error, reason}`: callers record the
  degradation and proceed. Nothing here fabricates a
  zero for a table it could not read.
  """

  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.VSM.Node.Config

  @metrics ["row_count", "size_bytes"]

  @type table_check :: %{
          table: String.t(),
          row_count: non_neg_integer() | nil,
          size_bytes: non_neg_integer() | nil
        }

  @doc """
  The tool-invocation context for an SDLC node's
  database reads: a node-scoped service identity
  carrying exactly `:database_read`. The database
  tool authorizes `analyze` (and `query`) against
  this context; no write permission is requested or
  held.
  """
  @spec tool_context(Config.t()) :: map()
  def tool_context(%Config{} = config) do
    %{
      actor: "sdlc-worker",
      auth_context: %{
        user_id: "sdlc-node:#{config.node_id}",
        roles: [:service],
        permissions: [:database_read],
        metadata: %{}
      }
    }
  end

  @doc """
  Analyze each named table through the registry and
  return one check per table, in order. The first
  failure ends the read with that error — a partial
  list would read as complete, so none is returned.
  """
  @spec analyze_tables([String.t()], Config.t()) ::
          {:ok, [table_check()]} | {:error, term()}
  def analyze_tables(tables, %Config{} = config) when is_list(tables) do
    context = tool_context(config)

    tables
    |> Enum.reduce_while({:ok, []}, fn table, {:ok, checks} ->
      case analyze_table(table, context) do
        {:ok, check} -> {:cont, {:ok, checks ++ [check]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp analyze_table(table, context) do
    params = %{"operation" => "analyze", "table" => table, "metrics" => @metrics}

    case invoke(params, context) do
      {:ok, %{result: %{row_count: row_count} = result}} ->
        {:ok,
         %{
           table: table,
           row_count: row_count,
           size_bytes: Map.get(result, :size_bytes)
         }}

      {:ok, _unexpected} ->
        {:error, :unexpected_tool_result}

      {:error, _reason} = error ->
        error
    end
  end

  # Registry.invoke_tool/3 is a GenServer.call: with
  # no registry running it exits in the caller. The
  # read's contract is an error tuple, so the exit is
  # caught and named — the same defensive shape the
  # workload uses around ChildS4 metrics.
  defp invoke(params, context) do
    Registry.invoke_tool("database", params, context)
  catch
    :exit, reason -> {:error, {:tool_unavailable, exit_detail(reason)}}
  end

  defp exit_detail({reason, _call}), do: reason
  defp exit_detail(reason), do: reason
end
