defmodule Cybernetic.Workloads.SDLC.DatabaseStateTest do
  @moduledoc """
  Track F, part 1: the database tool is invocable
  through the Hermes MCP registry — the registry is the
  codebase's single source of truth for tool invocation,
  and the database tool was previously reachable only
  over the external MCP protocol surface. The SDLC
  node's read of run-database state goes through the
  registry under the node's service identity, using the
  tool's read-only `analyze` operation: the table name
  travels as the tool's parameter and is bound
  server-side; the caller builds no SQL.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.MCP.Tools.DatabaseTool
  alias Cybernetic.Repo
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.Workloads.SDLC.DatabaseState

  setup do
    # The Hermes registry boots with the application
    # (minimal test tree included); its builtins land
    # just after init.
    assert :ok = Registry.await_ready()

    # Shared sandbox mode: the registry invokes the tool
    # handler in its own task, which must share this
    # test's connection (the DatabaseToolTest pattern).
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    {:ok, _} =
      Repo.query("""
      CREATE TABLE IF NOT EXISTS trackf_widgets (
        id serial PRIMARY KEY,
        name text NOT NULL
      )
      """)

    {:ok, _} = Repo.query("TRUNCATE trackf_widgets")

    {:ok, _} = Repo.query("INSERT INTO trackf_widgets (name) VALUES ('a'), ('b'), ('c')")

    config = %Config{
      node_id: "sdlc/db-state-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:db-state-test",
      target: %{repo: "test/sandbox"}
    }

    %{config: config}
  end

  test "the database tool is registered in the Hermes registry" do
    assert {:ok, tool} = Registry.get_tool("database")
    assert tool.handler == {DatabaseTool, :invoke}
    assert "database" in tool.capabilities
  end

  test "the service identity is read-only and node-scoped", ctx do
    context = DatabaseState.tool_context(ctx.config)
    assert context.actor == "sdlc-worker"
    assert context.auth_context.user_id == "sdlc-node:sdlc/db-state-test"
    assert context.auth_context.permissions == [:database_read]
  end

  test "analyze_tables returns exact row counts through the registry", ctx do
    assert {:ok, [check]} = DatabaseState.analyze_tables(["trackf_widgets"], ctx.config)
    assert check.table == "trackf_widgets"
    assert check.row_count == 3
    assert is_integer(check.size_bytes) and check.size_bytes > 0
  end

  test "an unknown table is an honest error, not a fabricated zero", ctx do
    assert {:error, :table_not_found} =
             DatabaseState.analyze_tables(["trackf_no_such_table"], ctx.config)
  end
end
