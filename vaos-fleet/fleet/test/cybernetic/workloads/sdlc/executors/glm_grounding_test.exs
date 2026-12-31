defmodule Cybernetic.Workloads.SDLC.Executors.GLMGroundingTest do
  @moduledoc """
  Executor fix (2026-12-06): the GLM executor's prompt
  is GROUNDED — it carries the current contents of the
  in-scope files, not just their paths, and the file
  list is scoped to the mandate's scope paths. The
  fleet failure this answers: on a real repo the model
  was asked to rewrite whole files it could not see and
  spent its entire completion budget reasoning about
  them, emitting nothing. These tests pin the prompt
  shape with a scripted LLM that captures every prompt:
  in-scope contents present, out-of-scope contents and
  paths absent, files the item names grounded first,
  budget truncation marked in the prompt, binary files
  never shown.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "glm_grounding_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "greeting.txt"), "OUT-OF-SCOPE-SENTINEL\n")
    File.write!(Path.join(repo, "lib/code.txt"), "IN-SCOPE-SENTINEL\n")

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp add_file!(repo, path, content) do
    full = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "add #{path}"])
    :ok
  end

  defp capturing_llm(test_pid) do
    fn prompt ->
      send(test_pid, {:prompt, prompt})
      {:ok, "DONE\n"}
    end
  end

  defp mandate(overrides \\ %{}) do
    {:ok, mandate} =
      Mandate.new(
        Map.merge(
          %{node_id: "sdlc/glm-grounding", item_id: "issue-1", kind: :coder},
          overrides
        )
      )

    mandate
  end

  defp item(body \\ "Fix the thing."),
    do: %{id: "issue-1", kind: :issue, title: "Fix it", body: body}

  test "the prompt grounds in-scope contents and scopes the file list", ctx do
    scoped = mandate(%{scope: %{paths: ["lib/"], max_files: nil}})

    assert {:error, :no_changes} =
             GLMExecutor.execute(scoped, %{
               repo_path: ctx.repo,
               item: item(),
               llm: capturing_llm(self())
             })

    assert_received {:prompt, prompt}
    # The in-scope file's CONTENT is in the prompt...
    assert prompt =~ "IN-SCOPE-SENTINEL"
    assert prompt =~ "--- lib/code.txt (18 bytes) ---"
    # ...the out-of-scope file's content is not...
    refute prompt =~ "OUT-OF-SCOPE-SENTINEL"
    # ...and the file list is scoped too: the
    # out-of-scope path appears nowhere in the prompt.
    refute prompt =~ "greeting.txt"
  end

  test "an empty scope grounds the whole repo", ctx do
    assert {:error, :no_changes} =
             GLMExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: item(),
               llm: capturing_llm(self())
             })

    assert_received {:prompt, prompt}
    assert prompt =~ "IN-SCOPE-SENTINEL"
    assert prompt =~ "OUT-OF-SCOPE-SENTINEL"
    assert prompt =~ "greeting.txt"
  end

  test "files the item names ground first; budget truncation is marked", ctx do
    target = String.duplicate("t", 19_900) <> "TARGET-END-SENTINEL\n"
    add_file!(ctx.repo, "lib/z_target.txt", target)
    add_file!(ctx.repo, "lib/a_big.txt", String.duplicate("B", 40_000))

    scoped = mandate(%{scope: %{paths: ["lib/"], max_files: nil}})
    body = "The failing file is lib/z_target.txt; fix it."

    assert {:error, :no_changes} =
             GLMExecutor.execute(scoped, %{
               repo_path: ctx.repo,
               item: item(body),
               llm: capturing_llm(self())
             })

    assert_received {:prompt, prompt}
    # The named file grounds FIRST, so it is shown whole
    # — its end sentinel survives — even though the
    # alphabetically-earlier big file would otherwise
    # have eaten the budget.
    assert prompt =~ "TARGET-END-SENTINEL"
    # The big file is shown from its start and the
    # truncation is marked, not silent.
    assert prompt =~ "lib/a_big.txt"
    assert prompt =~ "TRUNCATED"
    # And the closing note owns what was left out.
    assert prompt =~ "in-scope files under a"
    assert prompt =~ "grounding budget"
  end

  test "binary files are never shown in the grounding", ctx do
    add_file!(ctx.repo, "lib/blob.bin", "BEFORE-NUL" <> <<0>> <> "AFTER-NUL-SENTINEL")

    scoped = mandate(%{scope: %{paths: ["lib/"], max_files: nil}})

    assert {:error, :no_changes} =
             GLMExecutor.execute(scoped, %{
               repo_path: ctx.repo,
               item: item(),
               llm: capturing_llm(self())
             })

    assert_received {:prompt, prompt}
    assert prompt =~ "IN-SCOPE-SENTINEL"
    refute prompt =~ "AFTER-NUL-SENTINEL"
  end
end
