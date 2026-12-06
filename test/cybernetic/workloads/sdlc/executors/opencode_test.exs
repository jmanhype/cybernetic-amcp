defmodule Cybernetic.Workloads.SDLC.Executors.OpencodeExecutorTest do
  @moduledoc """
  Track C: the oh-my-opencode executor. The external
  `opencode` process is doubled through the
  `job.opencode_runner` seam (the same injection shape as
  the tester kind's `ctx.runner` and the EOS adapter's
  `eos_runner`); the default runner is exercised only for
  the missing-binary case, which is the live behavior on
  any host without opencode installed — an honest
  `:opencode_unavailable` failure, never a silent fallback
  to the GLM executor.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "opencode_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    on_exit(fn ->
      Application.delete_env(:cybernetic, :opencode)
      File.rm_rf(repo)
    end)

    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp mandate(overrides \\ %{}) do
    {:ok, mandate} =
      Mandate.new(
        Map.merge(
          %{
            node_id: "sdlc/opencode-test",
            item_id: "issue-1",
            kind: :coder,
            executor: :opencode
          },
          overrides
        )
      )

    mandate
  end

  defp item,
    do: %{id: "issue-1", kind: :issue, title: "Greet the world", body: "Say hello world."}

  # A runner double that plays opencode: it receives the
  # run spec, applies `edit` inside the working copy, and
  # reports the exit the script calls for.
  defp scripted_runner(edit, exit_status \\ 0) do
    fn spec ->
      if edit, do: edit.(spec.cd)
      {:ok, %{exit_status: exit_status, output: "opencode double"}}
    end
  end

  test "runner edits land in the patch; the source repo is untouched", ctx do
    runner =
      scripted_runner(fn workdir ->
        File.write!(Path.join(workdir, "greeting.txt"), "hello world\n")
      end)

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert result.status == :complete
    assert result.turns == 1
    assert result.files_changed == ["greeting.txt"]
    assert result.patch =~ "hello world"
    assert File.read!(Path.join(ctx.repo, "greeting.txt")) == "hello\n"
  end

  test "the run spec carries the task, the mandate scope, and the wall budget", ctx do
    test_pid = self()

    runner = fn spec ->
      send(test_pid, {:spec, spec})
      {:ok, %{exit_status: 0, output: ""}}
    end

    mandate =
      mandate(%{
        scope: %{paths: ["lib/"], max_files: 2},
        acceptance: %{tests: ["mix test"], commands: []},
        budget: %{max_wall_ms: 42_000}
      })

    assert {:error, :no_changes} =
             OpencodeExecutor.execute(mandate, %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert_received {:spec, spec}
    assert spec.command == "opencode"
    assert hd(spec.args) == "run"
    prompt = List.last(spec.args)
    assert prompt =~ "Greet the world"
    assert prompt =~ "lib/"
    assert prompt =~ "mix test"
    assert spec.cd != ctx.repo
    assert spec.timeout_ms == 42_000
    assert is_list(spec.env)
  end

  test "a non-zero exit is an honest executor failure with the output tail", ctx do
    runner = fn _spec -> {:ok, %{exit_status: 3, output: "boom: model refused"}} end

    assert {:error, {:opencode_failed, 3, output}} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert output =~ "boom"
  end

  test "a clean exit with no edits is :no_changes, not a fabricated patch", ctx do
    runner = scripted_runner(nil)

    assert {:error, :no_changes} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })
  end

  test "a timeout preserves the partial diff labeled :incomplete", ctx do
    runner = fn spec ->
      File.write!(Path.join(spec.cd, "greeting.txt"), "half done\n")
      {:error, :timeout}
    end

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert result.status == :incomplete
    assert result.patch =~ "half done"
  end

  test "a timeout with no work done is an error, not an empty success", ctx do
    runner = fn _spec -> {:error, :timeout} end

    assert {:error, {:opencode_timeout, _ms}} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })
  end

  test "working-tree dirt in the source never leaks into the candidate", ctx do
    File.write!(Path.join(ctx.repo, "lib/code.txt"), "uncommitted dirt\n")
    File.write!(Path.join(ctx.repo, "stray.txt"), "untracked stray\n")

    runner =
      scripted_runner(fn workdir ->
        File.write!(Path.join(workdir, "greeting.txt"), "hello world\n")
      end)

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert result.files_changed == ["greeting.txt"]
    refute result.patch =~ "uncommitted dirt"
    refute result.patch =~ "stray"
    assert File.read!(Path.join(ctx.repo, "lib/code.txt")) == "uncommitted dirt\n"
  end

  test "the Cybernetic MCP config is written for the run and never enters the patch", ctx do
    Application.put_env(:cybernetic, :opencode, mcp_url: "http://localhost:4000/mcp")
    test_pid = self()

    runner = fn spec ->
      config_path = Path.join(spec.cd, "opencode.json")
      send(test_pid, {:config_present, File.exists?(config_path)})
      send(test_pid, {:config_body, File.read(config_path)})
      File.write!(Path.join(spec.cd, "greeting.txt"), "hello world\n")
      {:ok, %{exit_status: 0, output: ""}}
    end

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               opencode_runner: runner
             })

    assert_received {:config_present, true}
    assert_received {:config_body, {:ok, body}}
    assert body =~ "http://localhost:4000/mcp"
    assert body =~ "cybernetic"
    # The injected config is the executor's own setup, not
    # the agent's work: it is restored before the diff is
    # captured.
    assert result.files_changed == ["greeting.txt"]
    refute result.patch =~ "opencode.json"
    refute File.exists?(Path.join(ctx.repo, "opencode.json"))
  end

  test "a missing opencode binary is :opencode_unavailable — no fallback, no patch", ctx do
    Application.put_env(:cybernetic, :opencode, command: "/nonexistent/opencode-track-c")

    assert {:error, {:opencode_unavailable, _reason}} =
             OpencodeExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item()})
  end

  test "a non-git repo path is refused", _ctx do
    assert {:error, :not_a_git_repo} =
             OpencodeExecutor.execute(mandate(), %{
               repo_path: System.tmp_dir!(),
               item: item(),
               opencode_runner: scripted_runner(nil)
             })
  end
end
