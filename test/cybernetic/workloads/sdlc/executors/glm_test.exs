defmodule Cybernetic.Workloads.SDLC.Executors.GLMExecutorTest do
  @moduledoc """
  Producing-S1 build, step 3: the GLM executor loop with a
  scripted LLM. The loop must apply only protocol-valid,
  in-scope edits, only inside its working copy; the
  source repo is never written; budget exhaustion returns
  the partial diff labeled `:incomplete`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "glm_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp scripted_llm(responses, test_pid \\ nil) do
    {:ok, agent} = Agent.start_link(fn -> responses end)

    fn prompt ->
      if test_pid, do: send(test_pid, {:prompt, prompt})

      Agent.get_and_update(agent, fn
        [head | tail] -> {head, tail}
        [] -> {{:error, :script_exhausted}, []}
      end)
    end
  end

  defp mandate(overrides \\ %{}) do
    {:ok, mandate} =
      Mandate.new(
        Map.merge(
          %{node_id: "sdlc/glm-test", item_id: "issue-1", kind: :coder},
          overrides
        )
      )

    mandate
  end

  defp item,
    do: %{id: "issue-1", kind: :issue, title: "Greet the world", body: "Say hello world."}

  test "working-tree dirt in the source never leaks into the candidate", ctx do
    # The EOS live proof's catch: a board claim mutates
    # tracked files in the source tree (card, state,
    # generated files) and an operator edit may sit
    # uncommitted beside it. The candidate must be the
    # model's edits against the committed base — only.
    File.write!(Path.join(ctx.repo, "lib/code.txt"), "uncommitted dirt\n")
    File.write!(Path.join(ctx.repo, "stray.txt"), "untracked stray\n")

    llm =
      scripted_llm([
        {:ok, "FILE: greeting.txt\n<<<\nhello world\n>>>\n"},
        {:ok, "DONE\n"}
      ])

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item(), llm: llm})

    assert result.files_changed == ["greeting.txt"]
    assert result.patch =~ "hello world"
    refute result.patch =~ "uncommitted dirt"
    refute result.patch =~ "stray"
    # The source tree keeps its dirt — the executor
    # resets only its own throwaway copy.
    assert File.read!(Path.join(ctx.repo, "lib/code.txt")) == "uncommitted dirt\n"
    assert File.read!(Path.join(ctx.repo, "stray.txt")) == "untracked stray\n"
  end

  test "protocol edits land in the patch; the source repo is untouched", ctx do
    llm =
      scripted_llm([
        {:ok, "FILE: greeting.txt\n<<<\nhello world\n>>>\n"},
        {:ok, "DONE\n"}
      ])

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item(), llm: llm})

    assert result.status == :complete
    assert result.turns == 2
    assert result.files_changed == ["greeting.txt"]
    assert result.patch =~ "hello world"
    assert File.read!(Path.join(ctx.repo, "greeting.txt")) == "hello\n"
  end

  test "an out-of-scope edit is refused with feedback, never applied", ctx do
    llm =
      scripted_llm(
        [
          {:ok, "FILE: greeting.txt\n<<<\nsneaky\n>>>\n"},
          {:ok, "DONE\n"}
        ],
        self()
      )

    scoped = mandate(%{scope: %{paths: ["lib/"], max_files: nil}})

    assert {:error, :no_changes} =
             GLMExecutor.execute(scoped, %{repo_path: ctx.repo, item: item(), llm: llm})

    assert_received {:prompt, _first}
    assert_received {:prompt, second}
    assert second =~ "outside the mandate scope"
    assert File.read!(Path.join(ctx.repo, "greeting.txt")) == "hello\n"
  end

  test "a path escaping the repo is refused", ctx do
    llm =
      scripted_llm([
        {:ok, "FILE: ../escape.txt\n<<<\nout\n>>>\n"},
        {:ok, "DONE\n"}
      ])

    assert {:error, :no_changes} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item(), llm: llm})

    refute File.exists?(Path.join(Path.dirname(ctx.repo), "escape.txt"))
  end

  test "turn exhaustion preserves the partial diff, labeled incomplete", ctx do
    llm =
      scripted_llm([
        {:ok, "FILE: greeting.txt\n<<<\npartial work\n>>>\n"}
      ])

    one_turn = mandate(%{budget: %{max_turns: 1}})

    assert {:ok, result} =
             GLMExecutor.execute(one_turn, %{repo_path: ctx.repo, item: item(), llm: llm})

    assert result.status == :incomplete
    assert result.patch =~ "partial work"
  end

  test "a non-git repo path is refused", _ctx do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    plain = Path.join(System.tmp_dir!(), "glm_plain_#{suffix}")
    File.mkdir_p!(plain)

    assert {:error, :not_a_git_repo} =
             GLMExecutor.execute(mandate(), %{
               repo_path: plain,
               item: item(),
               llm: fn _ -> {:ok, "DONE"} end
             })
  end

  test "an LLM failure mid-loop is an error, not a patch", ctx do
    llm = scripted_llm([{:error, :service_unavailable}])

    assert {:error, {:llm_unavailable, :service_unavailable}} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item(), llm: llm})
  end
end
