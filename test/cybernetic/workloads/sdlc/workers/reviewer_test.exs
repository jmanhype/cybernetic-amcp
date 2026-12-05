defmodule Cybernetic.Workloads.SDLC.Workers.ReviewerTest do
  @moduledoc """
  Producing-S1 build, step 2: the `:reviewer` worker kind.
  The LLM seam is injected with scripted answers; the
  verdict recorded must be the verdict the answer carries
  — an unparseable answer is recorded `:unparseable`,
  never laundered into an approval, and an LLM failure is
  an honest error.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Reviewer

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "reviewer_test_#{suffix}")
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

    start_supervised!({BeliefSet, [name: :reviewer_beliefs, node_id: "reviewer-test"]})

    config = %Config{
      node_id: "sdlc/reviewer-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:reviewer-test",
      target: %{repo: "test/sandbox"}
    }

    {:ok, mandate} =
      Mandate.new(%{node_id: config.node_id, item_id: "pr-7", kind: :reviewer})

    item = %{
      id: "pr-7",
      kind: :pr,
      title: "Add the thing",
      body: "Does the thing.",
      diff: "+thing"
    }

    %{config: config, mandate: mandate, item: item, belief_opts: [server: :reviewer_beliefs]}
  end

  defp reviews do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "s1_review"))
  end

  test "a scripted approval is recorded as an approve verdict", ctx do
    llm = fn _prompt -> {:ok, "VERDICT: approve\nLooks right."} end

    run_ctx = %{config: ctx.config, item: ctx.item, llm: llm, belief_opts: ctx.belief_opts}
    assert {:ok, artifact} = Reviewer.run(ctx.mandate, run_ctx)

    assert artifact.verdict == :approve
    assert [entry] = reviews()
    assert entry["payload"]["verdict"] == "approve"
    assert entry["payload"]["item_id"] == "pr-7"
    assert entry["payload"]["summary"] =~ "Looks right."

    # Step 2.5: the verdict is also a belief under the
    # node's namespace, keyed per item.
    assert {:ok, belief} = Beliefs.read(ctx.config, "review:pr-7", ctx.belief_opts)
    assert belief.verdict == :approve
    assert belief.summary =~ "Looks right."
  end

  test "request_changes parses case-insensitively and keeps the rationale", ctx do
    llm = fn _prompt -> {:ok, "verdict: request_changes\nThe diff drops the guard."} end

    assert {:ok, artifact} =
             Reviewer.run(ctx.mandate, %{config: ctx.config, item: ctx.item, llm: llm})

    assert artifact.verdict == :request_changes
    assert [entry] = reviews()
    assert entry["payload"]["summary"] =~ "drops the guard"
  end

  test "an answer with no verdict line is recorded unparseable, not approved", ctx do
    llm = fn _prompt -> {:ok, "I have thoughts about this change."} end

    assert {:ok, artifact} =
             Reviewer.run(ctx.mandate, %{config: ctx.config, item: ctx.item, llm: llm})

    assert artifact.verdict == :unparseable
    assert [entry] = reviews()
    assert entry["payload"]["verdict"] == "unparseable"
  end

  test "an LLM failure is an error and is recorded unavailable", ctx do
    llm = fn _prompt -> {:error, :service_unavailable} end

    assert {:error, {:llm_unavailable, :service_unavailable}} =
             Reviewer.run(ctx.mandate, %{config: ctx.config, item: ctx.item, llm: llm})

    assert [entry] = reviews()
    assert entry["payload"]["verdict"] == "unavailable"
  end

  test "the prompt carries the item's title, body, and diff", ctx do
    test_pid = self()

    llm = fn prompt ->
      send(test_pid, {:prompt, prompt})
      {:ok, "VERDICT: comment\nNoted."}
    end

    assert {:ok, _} =
             Reviewer.run(ctx.mandate, %{config: ctx.config, item: ctx.item, llm: llm})

    assert_received {:prompt, prompt}
    assert prompt =~ "Add the thing"
    assert prompt =~ "Does the thing."
    assert prompt =~ "+thing"
  end
end
