defmodule Cybernetic.Workloads.SDLC.Workers.TesterTest do
  @moduledoc """
  Producing-S1 build, step 2: the `:tester` worker kind.
  The command runs in an isolated copy of the repo — a
  command that writes proves it wrote into the copy, never
  the source — and the verdict is the exit code's honest
  reading.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Tester

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "tester_test_#{suffix}")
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

    start_supervised!({BeliefSet, [name: :tester_beliefs, node_id: "tester-test"]})

    config = %Config{
      node_id: "sdlc/tester-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:tester-test",
      target: %{repo: "test/sandbox"}
    }

    %{config: config, repo: repo, root: root, belief_opts: [server: :tester_beliefs]}
  end

  defp mandate(command) do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "sdlc/tester-test",
        item_id: "issue-3",
        kind: :tester,
        acceptance: %{tests: List.wrap(command), commands: []}
      })

    mandate
  end

  # The fixture commands are this test's own, so they run
  # through an explicitly injected runner: the default
  # runner is the sandbox bridge (Slice 9) and refuses
  # anything that is not an allowlisted sandbox check.
  defp runner, do: &Cybernetic.TestSupport.HostShellRunner.run/2

  defp test_runs do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "s1_test_run"))
  end

  test "exit 0 is a pass, recorded with the command", ctx do
    run_ctx = %{
      config: ctx.config,
      repo_path: ctx.repo,
      belief_opts: ctx.belief_opts,
      runner: runner()
    }

    assert {:ok, artifact} = Tester.run(mandate("true"), run_ctx)

    assert artifact.verdict == :pass
    assert artifact.exit_code == 0

    assert [entry] = test_runs()
    assert entry["payload"]["verdict"] == "pass"
    assert entry["payload"]["command"] == "true"

    # Step 2.5: the run outcome is also a belief under
    # the node's namespace, keyed per item.
    assert {:ok, belief} = Beliefs.read(ctx.config, "test:issue-3", ctx.belief_opts)
    assert belief.verdict == :pass
    assert belief.exit_code == 0
    assert belief.command == "true"
    assert is_integer(belief.duration_ms)
  end

  test "a non-zero exit is a fail — a completed run, not a worker error", ctx do
    assert {:ok, artifact} =
             Tester.run(mandate("echo boom && exit 3"), %{
               config: ctx.config,
               repo_path: ctx.repo,
               runner: runner()
             })

    assert artifact.verdict == :fail
    assert artifact.exit_code == 3
    assert artifact.output_tail =~ "boom"
  end

  test "the command runs in an isolated copy: writes never reach the source", ctx do
    copies = fn ->
      System.tmp_dir!()
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "s1_tester_"))
    end

    before = copies.()

    assert {:ok, artifact} =
             Tester.run(mandate("echo changed > code.txt && echo marker > new.txt"), %{
               config: ctx.config,
               repo_path: ctx.repo,
               runner: runner()
             })

    assert artifact.verdict == :pass
    assert File.read!(Path.join(ctx.repo, "code.txt")) == "original"
    refute File.exists?(Path.join(ctx.repo, "new.txt"))

    # The copy is gone afterwards.
    assert copies.() == before
  end

  test "not_executed and infra_error are fails, never passes", ctx do
    for outcome <- [:not_executed, :infra_error] do
      runner = fn _command, _cwd -> {"refused", 0, outcome} end

      assert {:ok, artifact} =
               Tester.run(mandate("mix test"), %{
                 config: ctx.config,
                 repo_path: ctx.repo,
                 belief_opts: ctx.belief_opts,
                 runner: runner
               })

      assert artifact.verdict == :fail
      assert artifact.outcome == outcome
      # The contradictory exit 0 is corrected: the record
      # never reads as a pass the outcome denies.
      assert artifact.exit_code == 1
    end

    assert [
             %{"payload" => %{"outcome" => "not_executed"}},
             %{"payload" => %{"outcome" => "infra_error"}}
           ] = test_runs()
  end

  test "no command in the mandate is an honest error", ctx do
    {:ok, bare} =
      Mandate.new(%{node_id: "sdlc/tester-test", item_id: "issue-3", kind: :tester})

    assert {:error, :no_test_command} =
             Tester.run(bare, %{config: ctx.config, repo_path: ctx.repo})

    assert [entry] = test_runs()
    assert entry["payload"]["verdict"] == "error"
  end

  test "no repo path is an honest error", ctx do
    assert {:error, :no_repo_path} = Tester.run(mandate("true"), %{config: ctx.config})
  end
end
