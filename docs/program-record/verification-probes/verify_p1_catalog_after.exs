# Verification probe P1 (after-state) — closing-audit charge 1, WIDENED
# per the mop-up WC pass: the whole served catalog (database.analyze,
# database.schema list/describe/create/drop, database.transaction,
# code_analysis.security_scan directory shape) re-scored against a
# known-truth fixture at final main 2c1610b.
# Before-state: ../wc-mopup-probes/wc_mopup_p1_analyze_before.exs (@07d0c17).
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @2c1610b)
alias Cybernetic.Repo
alias Cybernetic.MCP.Tools.DatabaseTool
alias Cybernetic.MCP.Tools.CodeAnalysisTool

{:ok, _} = Application.ensure_all_started(:cybernetic)
{:ok, _} = Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

context = %{
  auth_context: %{user_id: "test_user", roles: [:admin], permissions: [:all]},
  actor: "test_user"
}

checks = Agent.start_link(fn -> [] end) |> elem(1)

check = fn name, cond, detail ->
  Agent.update(checks, &[{name, cond, detail} | &1])
  IO.puts("CHECK #{name}: #{if cond, do: "PASS", else: "FAIL"} — #{detail}")
end

# Fixture with KNOWN truth: exactly 3 rows, cols id integer / val text,
# one index (the pkey).
{:ok, _} = Repo.query("DROP TABLE IF EXISTS verify_fixture")
{:ok, _} = Repo.query("CREATE TABLE verify_fixture (id serial PRIMARY KEY, val text)")
{:ok, _} = Repo.query("INSERT INTO verify_fixture (val) VALUES ('a'), ('b'), ('c')")

%{rows: [[truth_total]]} = Repo.query!("SELECT pg_total_relation_size('verify_fixture')")
%{rows: [[truth_heap]]} = Repo.query!("SELECT pg_relation_size('verify_fixture')")
%{rows: [[truth_idx]]} = Repo.query!("SELECT pg_indexes_size('verify_fixture')")

IO.puts("== analyze: full vocabulary against the 3-row fixture ==")

{:ok, res} =
  DatabaseTool.execute(
    "analyze",
    %{
      "table" => "verify_fixture",
      "metrics" => [
        "row_count",
        "size_bytes",
        "table_size",
        "indexes_size",
        "indexes",
        "estimated_rows",
        "seq_scans",
        "index_scans"
      ]
    },
    context
  )

r = res.result
IO.inspect(r, label: "analyze(3-row fixture)")
check.("analyze.row_count top-level == 3", r.row_count == 3, "got #{inspect(r.row_count)}")
check.("analyze.row_count metric == 3", r.metrics["row_count"] == 3, "got #{inspect(r.metrics["row_count"])}")
check.("analyze.size_bytes == pg_total_relation_size", r.size_bytes == truth_total, "#{r.size_bytes} vs #{truth_total}")
check.("analyze.size_bytes metric == truth", r.metrics["size_bytes"] == truth_total, "#{inspect(r.metrics["size_bytes"])}")
check.("analyze.table_size == pg_relation_size", r.metrics["table_size"] == truth_heap, "#{inspect(r.metrics["table_size"])} vs #{truth_heap}")
check.("analyze.indexes_size == pg_indexes_size", r.metrics["indexes_size"] == truth_idx, "#{inspect(r.metrics["indexes_size"])} vs #{truth_idx}")

check.(
  "analyze.indexes == fixture's real index",
  r.metrics["indexes"] == %{count: 1, names: ["verify_fixture_pkey"]},
  inspect(r.metrics["indexes"])
)

check.("analyze has NO statistics key", not Map.has_key?(r, :statistics) and not Map.has_key?(r, "statistics"), "keys: #{inspect(Map.keys(r))}")

for lagged <- ["estimated_rows", "seq_scans", "index_scans"] do
  IO.puts("INFO collector-lagged #{lagged} = #{inspect(r.metrics[lagged])} (recorded, never asserted — design G3)")
  check.("analyze.#{lagged} present and integer", is_integer(r.metrics[lagged]), inspect(r.metrics[lagged]))
end

IO.puts("\n== analyze: unknown metric and the retired \"size\" name error ==")

case DatabaseTool.execute("analyze", %{"table" => "verify_fixture", "metrics" => ["replication_lag"]}, context) do
  {:error, {:unknown_metric, "replication_lag"}} ->
    check.("unknown metric replication_lag -> {:error, {:unknown_metric, _}}", true, "error surfaced from execute/3")

  other ->
    check.("unknown metric replication_lag -> {:error, {:unknown_metric, _}}", false, inspect(other))
end

case DatabaseTool.execute("analyze", %{"table" => "verify_fixture", "metrics" => ["size"]}, context) do
  {:error, {:unknown_metric, "size"}} ->
    check.("retired name \"size\" -> unknown-metric error (deliberate break, G3)", true, "as designed")

  other ->
    check.("retired name \"size\" -> unknown-metric error (deliberate break, G3)", false, inspect(other))
end

IO.puts("\n== analyze: nonexistent table errors (before-state: fabricated success) ==")

case DatabaseTool.execute("analyze", %{"table" => "verify_no_such_table", "metrics" => ["row_count"]}, context) do
  {:error, :table_not_found} -> check.("nonexistent table -> {:error, :table_not_found}", true, "honest error")
  other -> check.("nonexistent table -> {:error, :table_not_found}", false, inspect(other))
end

IO.puts("\n== schema list/describe: real catalog data ==")
{:ok, s1} = DatabaseTool.execute("schema", %{"action" => "list"}, context)
IO.inspect(s1.result, label: "schema list")
check.("schema list contains the fixture table", "verify_fixture" in s1.result.tables, "tables count #{length(s1.result.tables)}")

check.(
  "schema list is NOT the hard-coded fiction",
  s1.result.tables != ["vsm_events", "policies", "audit_log", "crdt_state"] and
    s1.result.schemas != ["public", "cybernetic", "audit"],
  "schemas: #{inspect(s1.result.schemas)}"
)

{:ok, s2} = DatabaseTool.execute("schema", %{"action" => "describe", "table" => "verify_fixture"}, context)
IO.inspect(s2.result, label: "schema describe(fixture)")
cols = Enum.map(s2.result.columns, &{&1.name, &1.type})
check.("describe returns the fixture's REAL columns", cols == [{"id", "integer"}, {"val", "text"}], inspect(cols))
check.("describe returns the real index", s2.result.indexes == ["verify_fixture_pkey"], inspect(s2.result.indexes))
check.("describe returns real constraints", Enum.any?(s2.result.constraints, &String.contains?(&1, "verify_fixture_pkey")), inspect(s2.result.constraints))

IO.puts("\n== schema create/drop: claims withdrawn, nothing changes ==")

case DatabaseTool.execute("schema", %{"action" => "create", "table" => "verify_new_table"}, context) do
  {:error, :not_implemented} -> check.("schema create -> {:error, :not_implemented}", true, "withdrawn as claim")
  other -> check.("schema create -> {:error, :not_implemented}", false, inspect(other))
end

case DatabaseTool.execute("schema", %{"action" => "drop", "table" => "verify_fixture"}, context) do
  {:error, :not_implemented} -> check.("schema drop -> {:error, :not_implemented}", true, "withdrawn as claim")
  other -> check.("schema drop -> {:error, :not_implemented}", false, inspect(other))
end

%{rows: still} = Repo.query!("SELECT count(*) FROM verify_fixture")
check.("fixture survives the 'drop' with its 3 rows", still == [[3]], inspect(still))

IO.puts("\n== transaction: no committed claim, no minted id ==")
{:ok, t1} =
  DatabaseTool.execute(
    "transaction",
    %{"operations" => [%{"type" => "query", "params" => %{"sql" => "SELECT 1"}}]},
    context
  )

IO.inspect(t1.result, label: "transaction result")
check.("transaction status is \"completed\", never \"committed\"", t1.result.status == "completed", inspect(t1.result.status))

check.(
  "transaction mints no transaction id",
  not Map.has_key?(t1.result, :transaction_id) and not Map.has_key?(t1.result, :txn_id) and
    not Map.has_key?(t1.result, "transaction_id"),
  "keys: #{inspect(Map.keys(t1.result))}"
)

check.("transaction returns per-operation results", is_list(t1.result.results) and length(t1.result.results) == 1, inspect(t1.result.operations_count))

IO.puts("\n== security_scan: directory shape errors honestly; single-file unchanged ==")

case CodeAnalysisTool.execute("security_scan", %{"directory" => "/tmp"}, context) do
  {:error, :not_implemented} -> check.("security_scan(directory) -> {:error, :not_implemented}", true, "no placeholder scan")
  other -> check.("security_scan(directory) -> {:error, :not_implemented}", false, inspect(other))
end

case CodeAnalysisTool.execute("security_scan", %{"code" => "defmodule X do\nend"}, context) do
  {:ok, %{result: %{vulnerabilities: v}}} when is_list(v) ->
    check.("security_scan(single file) still scans", true, "#{length(v)} vulnerabilities")

  other ->
    check.("security_scan(single file) still scans", false, inspect(other))
end

{:ok, _} = Repo.query("DROP TABLE verify_fixture")

results = Agent.get(checks, & &1) |> Enum.reverse()
failed = Enum.filter(results, fn {_, ok, _} -> not ok end)
IO.puts("\nPROBE_RESULT: #{length(results) - length(failed)}/#{length(results)} checks pass")
if failed != [], do: IO.puts("FAILURES: #{inspect(Enum.map(failed, &elem(&1, 0)))}")
IO.puts("DONE")
