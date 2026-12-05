defmodule Cybernetic.Workloads.SDLC.Executors.GLMExecutorDefaultTest do
  @moduledoc """
  Producing-S1 build, step 4.5: the GLM executor's
  SHIPPED DEFAULT llm path — no `job.llm` injected.
  Step 4's preflight proved the old default could never
  produce a patch: it matched `%{content: _}` on an
  `analyze_episode` result that carries `:text` (never
  `:content`), and the analysis payload's forced JSON
  leaves no FILE blocks to parse. The default is now
  generate-backed; this suite proves it against a
  provider double shaped exactly like the real OpenAI
  provider's `generate/2` result.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.GenerateProviderDouble
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.DefaultLLM
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "glm_default_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    Application.put_env(:cybernetic, DefaultLLM, provider: GenerateProviderDouble)

    on_exit(fn ->
      Application.delete_env(:cybernetic, DefaultLLM)
      Application.delete_env(:cybernetic, GenerateProviderDouble)
    end)

    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp mandate do
    {:ok, mandate} =
      Mandate.new(%{node_id: "sdlc/glm-default-test", item_id: "issue-1", kind: :coder})

    mandate
  end

  defp item,
    do: %{id: "issue-1", kind: :issue, title: "Greet the world", body: "Say hello world."}

  test "the default path parses FILE blocks out of real-shaped provider results", ctx do
    {:ok, _} =
      GenerateProviderDouble.script([
        GenerateProviderDouble.ok_result("FILE: greeting.txt\n<<<\nhello world\n>>>\n"),
        GenerateProviderDouble.ok_result("DONE\n")
      ])

    # No :llm in the job — this is the shipped default wiring.
    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item()})

    assert result.status == :complete
    assert result.turns == 2
    assert result.files_changed == ["greeting.txt"]
    assert result.patch =~ "hello world"
    assert File.read!(Path.join(ctx.repo, "greeting.txt")) == "hello\n"
    assert length(GenerateProviderDouble.prompts()) == 2
  end

  test "the default path surfaces a provider failure as an error, not a patch", ctx do
    {:ok, _} = GenerateProviderDouble.script([{:error, :service_unavailable}])

    assert {:error, {:llm_unavailable, :service_unavailable}} =
             GLMExecutor.execute(mandate(), %{repo_path: ctx.repo, item: item()})
  end
end
