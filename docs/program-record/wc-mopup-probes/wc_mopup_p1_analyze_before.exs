# WC mop-up probe P1 — the fabricated analyze before-state, executed,
# plus P2's statistics-source readability through the app's own Repo.
# Run: MIX_ENV=test mix run --no-start <this file>  (in a built tree @07d0c17)
alias Cybernetic.Repo
alias Cybernetic.MCP.Tools.DatabaseTool

{:ok, _} = Application.ensure_all_started(:cybernetic)
# The suite's own pattern (test_helper.exs): minimal-mode app does not
# start the Repo; tests start it manually under the Sandbox.
{:ok, _} = Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

context = %{
  auth_context: %{user_id: "test_user", roles: [:admin], permissions: [:all]},
  actor: "test_user"
}

# Fixture with KNOWN truth: exactly 3 rows.
{:ok, _} = Repo.query("DROP TABLE IF EXISTS wc_mopup_fixture")
{:ok, _} = Repo.query("CREATE TABLE wc_mopup_fixture (id serial PRIMARY KEY, val text)")
{:ok, _} = Repo.query("INSERT INTO wc_mopup_fixture (val) VALUES ('a'), ('b'), ('c')")

IO.puts("== current_user via app Repo ==")
%{rows: rows} = Repo.query!("SELECT current_user, session_user")
IO.inspect(rows, label: "current/session user")

IO.puts("\n== BEFORE-STATE: analyze the 3-row fixture ==")
{:ok, res} =
  DatabaseTool.execute(
    "analyze",
    %{"table" => "wc_mopup_fixture", "metrics" => ["row_count", "size", "indexes", "replication_lag"]},
    context
  )

IO.inspect(res.result, label: "analyze(3-row fixture)")

IO.puts("\n== BEFORE-STATE: analyze a table that does not exist ==")
{:ok, res2} =
  DatabaseTool.execute(
    "analyze",
    %{"table" => "wc_mopup_no_such_table", "metrics" => ["row_count"]},
    context
  )

IO.inspect(res2.result, label: "analyze(nonexistent)")

IO.puts("\n== BEFORE-STATE: schema list/describe/create/drop ==")
{:ok, s1} = DatabaseTool.execute("schema", %{"action" => "list"}, context)
IO.inspect(s1.result, label: "schema list")
{:ok, s2} = DatabaseTool.execute("schema", %{"action" => "describe", "table" => "wc_mopup_fixture"}, context)
IO.inspect(s2.result, label: "schema describe(fixture: real cols are id int, val text)")
{:ok, s3} = DatabaseTool.execute("schema", %{"action" => "drop", "table" => "wc_mopup_fixture"}, context)
IO.inspect(s3.result, label: "schema drop(fixture)")
%{rows: still} = Repo.query!("SELECT count(*) FROM wc_mopup_fixture")
IO.inspect(still, label: "fixture row count AFTER the 'drop'")

IO.puts("\n== BEFORE-STATE: transaction 'commit' of two queries ==")
{:ok, t1} =
  DatabaseTool.execute(
    "transaction",
    %{"operations" => [%{"type" => "query", "params" => %{"sql" => "SELECT 1"}}]},
    context
  )

IO.inspect(t1.result, label: "transaction result")

IO.puts("\n== P2: honest sources through the app Repo role ==")
%{rows: r} = Repo.query!("SELECT pg_total_relation_size('wc_mopup_fixture'), pg_relation_size('wc_mopup_fixture'), pg_indexes_size('wc_mopup_fixture')")
IO.inspect(r, label: "relation sizes")
%{rows: r} = Repo.query!("SELECT count(*) FROM pg_indexes WHERE tablename = 'wc_mopup_fixture'")
IO.inspect(r, label: "pg_indexes count")
%{rows: r} = Repo.query!("SELECT n_live_tup, seq_scan, idx_scan FROM pg_stat_user_tables WHERE relname = 'wc_mopup_fixture'")
IO.inspect(r, label: "pg_stat_user_tables BEFORE analyze")
{:ok, _} = Repo.query("ANALYZE wc_mopup_fixture")
%{rows: r} = Repo.query!("SELECT n_live_tup, seq_scan, idx_scan FROM pg_stat_user_tables WHERE relname = 'wc_mopup_fixture'")
IO.inspect(r, label: "pg_stat_user_tables AFTER analyze")
%{rows: r} = Repo.query!("SELECT count(*) FROM wc_mopup_fixture")
IO.inspect(r, label: "exact count(*)")

IO.puts("\n== parameter binding for size functions ==")
case Repo.query("SELECT pg_total_relation_size($1)", ["wc_mopup_fixture"]) do
  {:ok, %{rows: r}} -> IO.inspect(r, label: "pg_total_relation_size($1) bound")
  {:error, e} -> IO.inspect(e, label: "bound size FAILED")
end

{:ok, _} = Repo.query("DROP TABLE wc_mopup_fixture")
IO.puts("\nDONE")
