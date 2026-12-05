defmodule Cybernetic.Workloads.SDLC.Workers.ReviewerDefaultTest do
  @moduledoc """
  Producing-S1 build, step 4.5: the reviewer's SHIPPED
  DEFAULT llm path — no `ctx.llm` injected. Step 4's live
  probe showed the old default (an `analyze_episode`
  episode) recording `:unparseable` against the real
  provider, whose reply arrives under `:text` inside a
  JSON-forced analysis payload. The default is now
  generate-backed; this suite proves it against a
  provider double shaped exactly like the real OpenAI
  provider's `generate/2` result.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.GenerateProviderDouble
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.DefaultLLM
  alias Cybernetic.Workloads.SDLC.Workers.Reviewer

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "reviewer_default_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!({BeliefSet, [name: :reviewer_default_beliefs, node_id: "reviewer-default"]})

    Application.put_env(:cybernetic, DefaultLLM, provider: GenerateProviderDouble)

    on_exit(fn ->
      Application.delete_env(:cybernetic, DefaultLLM)
      Application.delete_env(:cybernetic, GenerateProviderDouble)
    end)

    config = %Config{
      node_id: "sdlc/reviewer-default-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:reviewer-default-test",
      target: %{repo: "test/sandbox"}
    }

    {:ok, mandate} =
      Mandate.new(%{node_id: config.node_id, item_id: "issue-2", kind: :reviewer})

    item = %{
      id: "issue-2",
      kind: :issue,
      title: "Remove the divide-by-zero guard",
      body: "Proposal: delete the guard for simplicity.",
      diff: "-  if denom == 0, do: {:error, :division_by_zero}"
    }

    %{
      config: config,
      mandate: mandate,
      item: item,
      belief_opts: [server: :reviewer_default_beliefs]
    }
  end

  defp reviews do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "s1_review"))
  end

  test "the default path parses the verdict out of a real-shaped provider result", ctx do
    {:ok, _} =
      GenerateProviderDouble.script([
        GenerateProviderDouble.ok_result(
          "VERDICT: request_changes\nRemoving the guard breaks the error contract."
        )
      ])

    # No :llm in ctx — this is the shipped default wiring.
    run_ctx = %{config: ctx.config, item: ctx.item, belief_opts: ctx.belief_opts}
    assert {:ok, artifact} = Reviewer.run(ctx.mandate, run_ctx)

    assert artifact.verdict == :request_changes
    assert [entry] = reviews()
    assert entry["payload"]["verdict"] == "request_changes"
    assert entry["payload"]["summary"] =~ "breaks the error contract"

    # The provider saw the review prompt, VERDICT demand included.
    assert [prompt] = GenerateProviderDouble.prompts()
    assert prompt =~ "VERDICT:"
    assert prompt =~ "Remove the divide-by-zero guard"
  end

  test "the default path records an honest error when the provider fails", ctx do
    {:ok, _} = GenerateProviderDouble.script([{:error, :service_unavailable}])

    run_ctx = %{config: ctx.config, item: ctx.item, belief_opts: ctx.belief_opts}

    assert {:error, {:llm_unavailable, :service_unavailable}} =
             Reviewer.run(ctx.mandate, run_ctx)

    assert [entry] = reviews()
    assert entry["payload"]["verdict"] == "unavailable"
  end
end
