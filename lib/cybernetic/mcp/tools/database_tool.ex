defmodule Cybernetic.MCP.Tools.DatabaseTool do
  @moduledoc """
  MCP Database Tool - Provides database query and management capabilities.

  Allows the VSM systems to:
  - Execute SQL queries
  - Manage database schemas
  - Perform data analysis
  - Handle transactions
  """

  @behaviour Cybernetic.MCP.Tool

  alias Cybernetic.Repo
  alias Cybernetic.Security.AuthManager
  require Logger

  # Configuration comes from config/runtime.exs (environment-driven), so
  # it must be read at runtime: Application.compile_env here made every
  # release boot abort, because the runtime value can never match the
  # (unset) compile-time value under compile-env validation.
  defp query_timeout,
    do: Application.get_env(:cybernetic, :database_tool, [])[:query_timeout_ms] || 15_000

  defp max_result_rows,
    do: Application.get_env(:cybernetic, :database_tool, [])[:max_result_rows] || 1000

  @tool_info %{
    name: "database",
    version: "1.0.0",
    description: "Database query and management tool",
    capabilities: ["query", "schema", "transaction", "analyze"],
    requires_auth: true
  }

  @impl true
  def info, do: @tool_info

  @impl true
  def execute(operation, params, context) do
    # Verify authorization
    with :ok <- authorize_operation(operation, context),
         :ok <- validate_params(operation, params) do
      # Log the operation (AuditLogger disabled for now)
      Logger.info("Database tool: #{operation} by #{context[:actor]}")

      # Execute the operation. An {:error, ...} from perform_operation
      # propagates as the tool's error — it is never wrapped inside a
      # successful result (mop-up M1/G2).
      case perform_operation(operation, params, context) do
        {:error, reason} ->
          {:error, reason}

        result ->
          # Return result with metadata
          {:ok,
           %{
             result: result,
             metadata: %{
               tool: "database",
               operation: operation,
               timestamp: DateTime.utc_now()
             }
           }}
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Registry invocation entry point. The Hermes MCP
  registry (`Cybernetic.Core.MCP.Hermes.Registry`) —
  the codebase's single source of truth for tool
  invocation — dispatches `{module, function}` handlers
  with `[params, context]`, so this adapts that shape
  to `execute/3`: the operation rides in the params
  under `"operation"` and the remaining params are the
  tool's own. Authorization and read-only enforcement
  are `execute/3`'s, unchanged; this function adds no
  capability the protocol surface does not already
  expose.
  """
  @spec invoke(map(), map()) :: {:ok, map()} | {:error, term()}
  def invoke(params, context) when is_map(params) and is_map(context) do
    params = Map.new(params, fn {key, value} -> {to_string(key), value} end)

    case Map.pop(params, "operation") do
      {operation, tool_params} when is_binary(operation) ->
        execute(operation, tool_params, context)

      _other ->
        {:error, :missing_operation}
    end
  end

  @impl true
  def validate_params(operation, params) do
    case operation do
      "query" ->
        if params["sql"] && is_binary(params["sql"]) do
          :ok
        else
          {:error, "Missing or invalid 'sql' parameter"}
        end

      "schema" ->
        if params["action"] in ["list", "describe", "create", "drop"] do
          :ok
        else
          {:error, "Invalid schema action"}
        end

      "transaction" ->
        if params["operations"] && is_list(params["operations"]) do
          :ok
        else
          {:error, "Missing or invalid 'operations' parameter"}
        end

      "analyze" ->
        if params["table"] && params["metrics"] do
          :ok
        else
          {:error, "Missing table or metrics parameters"}
        end

      _ ->
        {:error, "Unknown operation: #{operation}"}
    end
  end

  # ========== PRIVATE FUNCTIONS ==========

  defp authorize_operation(operation, context) do
    # Check if user has permission for this operation
    case operation do
      "query" ->
        # Allow both specific database_read permission and general read permission
        auth_context = context[:auth_context]

        case AuthManager.authorize(auth_context, :database, :database_read) do
          :ok ->
            :ok

          {:error, :unauthorized} ->
            # Fallback to general read permission for backward compatibility
            AuthManager.authorize(auth_context, :database, :read)
        end

      "analyze" ->
        # Same logic for analyze operations
        auth_context = context[:auth_context]

        case AuthManager.authorize(auth_context, :database, :database_read) do
          :ok ->
            :ok

          {:error, :unauthorized} ->
            AuthManager.authorize(auth_context, :database, :read)
        end

      "schema" ->
        AuthManager.authorize(context[:auth_context], :database, :database_admin)

      "transaction" ->
        AuthManager.authorize(context[:auth_context], :database, :database_write)

      _ ->
        AuthManager.authorize(context[:auth_context], :database, :database_admin)
    end
  end

  defp perform_operation("query", params, context) do
    sql = params["sql"]
    database = params["database"] || "default"

    start_time = System.monotonic_time(:millisecond)

    case execute_query(sql, database, context) do
      {:ok, results} ->
        execution_time = System.monotonic_time(:millisecond) - start_time

        %{
          rows: results,
          row_count: length(results),
          execution_time: execution_time,
          database: database
        }

      {:error, :read_only_violation} ->
        %{error: "Write operations are not allowed"}

      {:error, :invalid_query_type} ->
        %{error: "Only SELECT queries are allowed"}

      {:error, reason} when is_binary(reason) ->
        %{error: reason}

      {:error, _reason} ->
        %{error: "Query execution failed"}
    end
  end

  defp perform_operation("schema", params, _context) do
    case params["action"] do
      "list" ->
        list_schemas_and_tables()

      "describe" ->
        describe_table(params["table"])

      # Withdrawn as claims (mop-up M2/G1): this tool performs no DDL.
      # Create/drop return an honest error and change nothing, rather than
      # echoing the request and claiming the deed.
      "create" ->
        {:error, :not_implemented}

      "drop" ->
        {:error, :not_implemented}
    end
  end

  defp perform_operation("transaction", params, context) do
    operations = params["operations"]

    # Re-claimed (mop-up M2/G1): this is sequential execution, NOT an atomic
    # transaction. Each sub-operation runs (and, where applicable, commits)
    # independently. The result carries per-operation outcomes and an overall
    # completed/partial status — no "committed" claim, no minted transaction
    # id.
    results =
      Enum.map(operations, fn op ->
        perform_operation(op["type"], op["params"], context)
      end)

    status =
      if Enum.all?(results, &operation_succeeded?/1) do
        "completed"
      else
        "partial"
      end

    %{
      operations_count: length(operations),
      results: results,
      status: status
    }
  end

  defp operation_succeeded?({:error, _}), do: false
  defp operation_succeeded?(%{error: _}), do: false
  defp operation_succeeded?(_), do: true

  # Closed metric vocabulary for analyze (mop-up M1/G3). "estimated_rows",
  # "seq_scans" and "index_scans" are collector-lagged pg_stat snapshots
  # (labelled as such on the served surface); every other entry is computed
  # exactly from the catalogs at call time.
  @analyze_metrics [
    "row_count",
    "size_bytes",
    "table_size",
    "indexes_size",
    "indexes",
    "estimated_rows",
    "seq_scans",
    "index_scans"
  ]

  defp perform_operation("analyze", params, _context) do
    table = params["table"]
    metrics = params["metrics"] || []

    with :ok <- validate_metric_vocabulary(metrics),
         {:ok, rel} <- resolve_table(table),
         {:ok, row_count} <- relation_row_count(rel),
         {:ok, sizes} <- relation_sizes(table),
         {:ok, metric_values} <- compute_metrics(rel, metrics, row_count, sizes) do
      %{
        table: table,
        row_count: row_count,
        size_bytes: sizes.total,
        metrics: metric_values
      }
    end
  end

  defp validate_metric_vocabulary(metrics) do
    case Enum.find(metrics, &(&1 not in @analyze_metrics)) do
      nil -> :ok
      unknown -> {:error, {:unknown_metric, unknown}}
    end
  end

  # ========== CATALOG (schema / analyze) ==========

  # Resolve a client-supplied table name to {schema, relation} via the
  # server. The client string is only ever bound as a parameter into
  # to_regclass/1 (mop-up M1/G2); it is never interpolated into SQL. A nil
  # regclass means the table does not exist (or is not visible).
  defp resolve_table(table) when is_binary(table) do
    case Repo.query(
           """
           SELECT n.nspname, c.relname
           FROM pg_class c
           JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE c.oid = to_regclass($1)
           """,
           [table],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: [[schema, name]]}} -> {:ok, {schema, name}}
      {:ok, _} -> {:error, :table_not_found}
      {:error, _} -> {:error, :table_not_found}
    end
  end

  defp resolve_table(_), do: {:error, :table_not_found}

  defp quote_ident(name), do: "\"" <> String.replace(name, "\"", "\"\"") <> "\""

  # The only interpolation into SQL in the catalog path: the server's own
  # canonical schema/relation names, identifier-quoted (mop-up M1/G2).
  defp relation_row_count({schema, name}) do
    sql = "SELECT count(*) FROM #{quote_ident(schema)}.#{quote_ident(name)}"

    case Repo.query(sql, [], timeout: query_timeout()) do
      {:ok, %{rows: [[count]]}} -> {:ok, count}
      {:error, _} -> {:error, :query_failed}
    end
  end

  defp relation_sizes(table) do
    case Repo.query(
           """
           SELECT pg_total_relation_size(to_regclass($1)),
                  pg_relation_size(to_regclass($1)),
                  pg_indexes_size(to_regclass($1))
           """,
           [table],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: [[total, table_size, indexes_size]]}} ->
        {:ok, %{total: total, table: table_size, indexes: indexes_size}}

      {:error, _} ->
        {:error, :query_failed}
    end
  end

  defp compute_metrics({schema, name}, metrics, row_count, sizes) do
    Enum.reduce_while(metrics, {:ok, %{}}, fn metric, {:ok, acc} ->
      case metric_value(metric, schema, name, row_count, sizes) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, metric, value)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp metric_value("row_count", _schema, _name, row_count, _sizes), do: {:ok, row_count}
  defp metric_value("size_bytes", _schema, _name, _rc, sizes), do: {:ok, sizes.total}
  defp metric_value("table_size", _schema, _name, _rc, sizes), do: {:ok, sizes.table}
  defp metric_value("indexes_size", _schema, _name, _rc, sizes), do: {:ok, sizes.indexes}

  defp metric_value("indexes", schema, name, _rc, _sizes) do
    case catalog_indexes(schema, name) do
      {:ok, names} -> {:ok, %{count: length(names), names: names}}
      {:error, _} = error -> error
    end
  end

  defp metric_value(metric, schema, name, _rc, _sizes)
       when metric in ["estimated_rows", "seq_scans", "index_scans"] do
    # Collector-lagged pg_stat counters: updated asynchronously by the stats
    # collector and may read 0 for a live table (mop-up M1/G3). Column names
    # come from this fixed internal map, never from client input.
    column =
      %{
        "estimated_rows" => "n_live_tup",
        "seq_scans" => "seq_scan",
        "index_scans" => "idx_scan"
      }[metric]

    case Repo.query(
           "SELECT #{column} FROM pg_stat_user_tables WHERE schemaname = $1 AND relname = $2",
           [schema, name],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: [[value]]}} -> {:ok, value || 0}
      {:ok, _} -> {:ok, 0}
      {:error, _} -> {:error, :query_failed}
    end
  end

  defp list_schemas_and_tables do
    with {:ok, schemas} <-
           catalog_column(
             "SELECT schema_name FROM information_schema.schemata ORDER BY schema_name"
           ),
         {:ok, tables} <-
           catalog_column("""
           SELECT table_name FROM information_schema.tables
           WHERE table_type = 'BASE TABLE'
             AND table_schema NOT IN ('pg_catalog', 'information_schema')
           ORDER BY table_schema, table_name
           """) do
      %{schemas: schemas, tables: tables}
    end
  end

  defp describe_table(table) do
    with {:ok, {schema, name}} <- resolve_table(table),
         {:ok, columns} <- catalog_columns(schema, name),
         {:ok, indexes} <- catalog_indexes(schema, name),
         {:ok, constraints} <- catalog_constraints(schema, name) do
      %{
        table: table,
        columns: columns,
        indexes: indexes,
        constraints: constraints
      }
    end
  end

  defp catalog_columns(schema, name) do
    case Repo.query(
           """
           SELECT column_name, data_type, is_nullable
           FROM information_schema.columns
           WHERE table_schema = $1 AND table_name = $2
           ORDER BY ordinal_position
           """,
           [schema, name],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: rows}} ->
        {:ok,
         Enum.map(rows, fn [column, type, nullable] ->
           %{name: column, type: type, nullable: nullable == "YES"}
         end)}

      {:error, _} ->
        {:error, :query_failed}
    end
  end

  defp catalog_indexes(schema, name) do
    case Repo.query(
           "SELECT indexname FROM pg_indexes WHERE schemaname = $1 AND tablename = $2 ORDER BY indexname",
           [schema, name],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [index] -> index end)}
      {:error, _} -> {:error, :query_failed}
    end
  end

  defp catalog_constraints(schema, name) do
    case Repo.query(
           """
           SELECT constraint_name FROM information_schema.table_constraints
           WHERE table_schema = $1 AND table_name = $2
           ORDER BY constraint_name
           """,
           [schema, name],
           timeout: query_timeout()
         ) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [constraint] -> constraint end)}
      {:error, _} -> {:error, :query_failed}
    end
  end

  defp catalog_column(sql) do
    case Repo.query(sql, [], timeout: query_timeout()) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [value] -> value end)}
      {:error, _} -> {:error, :query_failed}
    end
  end

  defp execute_query(sql, _database, context) do
    with :ok <- validate_sql_read_only(sql),
         {:ok, limited_sql} <- enforce_result_limit(sql),
         {:ok, result} <- query_with_tenant(limited_sql, context) do
      formatted_rows = format_rows(result.columns, result.rows)
      {:ok, formatted_rows}
    else
      {:error, reason} = error ->
        Logger.error("Database query failed: #{inspect(reason)}")
        error
    end
  end

  defp validate_sql_read_only(sql) do
    normalized = String.upcase(String.trim(sql))

    cond do
      # Allow SELECT queries
      String.starts_with?(normalized, "SELECT") ->
        :ok

      # Allow WITH (Common Table Expressions)
      String.starts_with?(normalized, "WITH") ->
        :ok

      # Explicitly check for dangerous keywords
      contains_dangerous_keyword?(normalized) ->
        {:error, :read_only_violation}

      # Reject anything else
      true ->
        {:error, :invalid_query_type}
    end
  end

  defp contains_dangerous_keyword?(sql) do
    dangerous_keywords = [
      "INSERT",
      "UPDATE",
      "DELETE",
      "DROP",
      "TRUNCATE",
      "ALTER",
      "CREATE",
      "GRANT",
      "REVOKE",
      "COMMENT",
      "COPY",
      "LOCK",
      "REFRESH MATERIALIZED VIEW"
    ]

    # Use word boundary matching to avoid false positives
    # e.g., "SELECT" should not match "SELECTION"
    Enum.any?(dangerous_keywords, fn keyword ->
      Regex.compile!("\\b#{keyword}\\b") |> Regex.match?(sql)
    end)
  end

  defp enforce_result_limit(sql) do
    normalized = String.upcase(sql)
    max_rows = max_result_rows()

    # Check if LIMIT clause already exists
    case extract_existing_limit(normalized) do
      {:ok, existing_limit} when existing_limit > max_rows ->
        # LIMIT exceeds maximum, replace it
        {:ok, replace_limit(sql, max_rows)}

      {:ok, _existing_limit} ->
        # LIMIT is within bounds, use original SQL
        {:ok, sql}

      :not_found ->
        # No LIMIT clause, append one
        {:ok, append_limit(sql, max_rows)}
    end
  end

  defp extract_existing_limit(sql) do
    # Use regex to find LIMIT clause
    # Pattern: LIMIT <number> or FETCH FIRST <number> ROWS ONLY
    case Regex.run(~r/\bLIMIT\s+(\d+)/i, sql) do
      [_, limit_str] -> {:ok, String.to_integer(limit_str)}
      nil -> :not_found
    end
  end

  defp replace_limit(sql, new_limit) do
    # Replace existing LIMIT with new value
    Regex.replace(~r/\bLIMIT\s+\d+/i, sql, "LIMIT #{new_limit}")
  end

  defp append_limit(sql, limit) do
    # Append LIMIT clause to end of query
    # Handle queries that end with semicolon
    clean_sql = String.trim_trailing(sql, ";")
    "#{clean_sql} LIMIT #{limit};"
  end

  defp query_with_tenant(sql, context) do
    tenant_id = extract_tenant_id(context)

    if tenant_id do
      Logger.debug("Executing query within tenant context: #{tenant_id}")

      Repo.with_tenant(tenant_id, fn ->
        Repo.query(sql, [], timeout: query_timeout())
      end)
    else
      Logger.debug("Executing query without tenant context")
      Repo.query(sql, [], timeout: query_timeout())
    end
  end

  defp extract_tenant_id(context) do
    case context[:auth_context][:metadata][:tenant_id] do
      tenant_id when is_binary(tenant_id) -> tenant_id
      _ -> nil
    end
  end

  defp format_rows(columns, rows) do
    # columns: list of column names (strings)
    # rows: list of rows, each row is a list of values
    Enum.map(rows, fn row ->
      columns
      |> Enum.zip(row)
      |> Map.new()
    end)
  end

  defp format_query_error(%Postgrex.Error{postgres: %{code: _code, message: _msg}}) do
    # Return generic error message to avoid leaking database structure
    "Query execution failed"
  end

  defp format_query_error(%Postgrex.Error{}) do
    "Query execution failed"
  end
end
