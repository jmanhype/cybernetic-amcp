defmodule Cybernetic.Workloads.SDLC.Workers.TesterDbChecksTest do
  @moduledoc """
  Track F, part 1: a mandate whose acceptance names
  `db_checks` tables gets those tables' live state —
  exact row count and size, read through the database
  tool — recorded with its `:s1_test_run`, so the
  record states the database state the acceptance
  verdict was reached against. A database that cannot
  be read degrades the record (`:unavailable`), never
  the run: the test command executes and its verdict
  stands exactly as before this seam existed.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Tester

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "tester_db_checks_test_#{suffix}")
    repo = Path.join(root, "repo")
    File.mkdir_p!(repo)
    File.write!(Path.join(repo, "code.txt"), "original")

    log_dir = Path.join(root, "audit")
    File.mkdir_p!(log_dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: log_dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!({BeliefSet, [name: :tester_db_checks_beliefs, node_id: "tester-db-test"]})

    config = %Config{
      node_id: "sdlc/tester-db-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:tester-db-test",
      target: %{repo: "test/sandbox"}
    }

    %{config: config, repo: repo, belief_opts: [server: :tester_db_checks_beliefs]}
  end

  defp mandate(acceptance) do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "sdlc/tester-db-test",
        item_id: "issue-3",
        kind: :tester,
        acceptance: acceptance
      })

    mandate
  end

  defp test_runs do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "s1_test_run"))
  end

  test "db check results ride the test-run record", ctx do
    lookup = fn ["episodes"], _config ->
      {:ok, [%{table: "episodes", row_count: 7, size_bytes: 8192}]}
    end

    mandate = mandate(%{tests: ["true"], commands: [], db_checks: ["episodes"]})

    assert {:ok, artifact} =
             Tester.run(mandate, %{
               config: ctx.config,
               repo_path: ctx.repo,
               belief_opts: ctx.belief_opts,
               runner: &Cybernetic.TestSupport.HostShellRunner.run/2,
               db_lookup: lookup
             })

    assert artifact.verdict == :pass
    assert artifact.db_checks.status == :ok
    assert [%{table: "episodes", row_count: 7, size_bytes: 8192}] = artifact.db_checks.tables

    assert [entry] = test_runs()
    assert entry["payload"]["db_checks"]["status"] == "ok"

    assert [%{"table" => "episodes", "row_count" => 7, "size_bytes" => 8192}] =
             entry["payload"]["db_checks"]["tables"]
  end

  test "an unreadable database degrades the record, never the run", ctx do
    lookup = fn _tables, _config -> {:error, :database_down} end
    mandate = mandate(%{tests: ["true"], commands: [], db_checks: ["episodes"]})

    assert {:ok, artifact} =
             Tester.run(mandate, %{
               config: ctx.config,
               repo_path: ctx.repo,
               belief_opts: ctx.belief_opts,
               runner: &Cybernetic.TestSupport.HostShellRunner.run/2,
               db_lookup: lookup
             })

    assert artifact.verdict == :pass
    assert artifact.exit_code == 0
    assert artifact.db_checks.status == :unavailable

    assert [entry] = test_runs()
    assert entry["payload"]["verdict"] == "pass"
    assert entry["payload"]["db_checks"]["status"] == "unavailable"
  end

  test "a mandate without db_checks records none — behavior unchanged", ctx do
    mandate = mandate(%{tests: ["true"], commands: []})

    assert {:ok, artifact} =
             Tester.run(mandate, %{
               config: ctx.config,
               repo_path: ctx.repo,
               belief_opts: ctx.belief_opts,
               runner: &Cybernetic.TestSupport.HostShellRunner.run/2
             })

    assert artifact.verdict == :pass
    assert artifact.db_checks == nil

    assert [entry] = test_runs()
    assert entry["payload"]["db_checks"] == nil
  end
end
