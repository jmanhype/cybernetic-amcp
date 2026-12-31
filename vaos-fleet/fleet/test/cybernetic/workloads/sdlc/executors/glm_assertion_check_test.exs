defmodule Cybernetic.Workloads.SDLC.Executors.GLMAssertionCheckTest do
  @moduledoc """
  A1 wiring (2026-12-14, Jay tap): the GLM coder loop
  runs a diff-derived assertion-removal check after
  every applied edit. A patch removing assertion lines
  is fed back for repair instead of finishing, so the
  ratchet's assertion_rewrite shape is caught inside
  the loop. The prompt also carries the hard rule.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "glm_assertion_#{suffix}")
    File.mkdir_p!(Path.join(repo, "tests"))

    File.write!(
      Path.join(repo, "tests/test_thing.py"),
      "def test_thing():\n    assert state == 'succeeded'\n"
    )

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp mandate do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "sdlc/glm-assertion",
        item_id: "issue-10",
        kind: :coder,
        scope: %{paths: ["tests/"], max_files: 4}
      })

    mandate
  end

  test "assertion removal is fed back; restored patch finishes", ctx do
    test_pid = self()
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    llm = fn prompt ->
      send(test_pid, {:prompt, prompt})
      turn = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)

      case turn do
        1 ->
          {:ok,
           """
           FILE: tests/test_thing.py
           <<<
           def test_thing():
               pass
           >>>
           DONE
           """}

        _ ->
          {:ok,
           """
           FILE: tests/test_thing.py
           <<<
           def test_thing():
               wait_for_terminal_state()
               assert state == 'succeeded'
           >>>
           DONE
           """}
      end
    end

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: %{id: "issue-10", kind: :issue, title: "Harden", body: "tests/test_thing.py"},
               llm: llm
             })

    assert result.status == :complete
    assert result.turns == 2
    # Final patch removes no assertion line.
    refute result.patch =~ "-    assert"
    assert result.patch =~ "wait_for_terminal_state"

    assert_received {:prompt, first}
    assert first =~ "HARD RULE"
    assert_received {:prompt, second}
    assert second =~ "Refused completion"
    assert second =~ "removes 1 assertion"
  end

  test "clean patch with assertions intact finishes first turn", ctx do
    llm = fn _prompt ->
      {:ok,
       """
       FILE: tests/test_thing.py
       <<<
       def test_thing():
           wait_for_terminal_state()
           assert state == 'succeeded'
       >>>
       DONE
       """}
    end

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{
               repo_path: ctx.repo,
               item: %{id: "issue-10", kind: :issue, title: "Harden", body: "x"},
               llm: llm
             })

    assert result.status == :complete
    assert result.turns == 1
  end
end
