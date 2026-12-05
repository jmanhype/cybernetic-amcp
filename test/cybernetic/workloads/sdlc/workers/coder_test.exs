defmodule Cybernetic.Workloads.SDLC.Workers.CoderTest do
  @moduledoc """
  Producing-S1 build, step 3: the `:coder` worker kind.
  The executor is scripted; the worker's contract is to
  dispatch under the mandate and record the candidate —
  proposed or failed — never to judge it.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Coder

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "coder_test_#{suffix}")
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

    config = %Config{
      node_id: "sdlc/coder-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:coder-test",
      target: %{repo: "test/sandbox"}
    }

    {:ok, mandate} =
      Mandate.new(%{node_id: config.node_id, item_id: "issue-5", kind: :coder})

    %{config: config, mandate: mandate}
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  test "a scripted executor's patch is proposed and recorded", ctx do
    executor = fn _mandate, _job ->
      {:ok,
       %{
         patch: "diff --git a/x b/x\n+change",
         files_changed: ["x"],
         turns: 2,
         status: :complete
       }}
    end

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-5"},
               repo_path: "/anywhere",
               executor: executor
             })

    assert artifact.kind == :patch
    assert artifact.executor_status == :complete
    assert artifact.files_changed == ["x"]

    assert [entry] = entries("s1_patch_proposed")
    assert entry["payload"]["executor_status"] == "complete"
    assert entry["payload"]["turns"] == 2
  end

  test "an executor failure is recorded as a failed proposal, not hidden", ctx do
    executor = fn _mandate, _job -> {:error, :llm_unavailable} end

    assert {:error, :llm_unavailable} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-5"},
               repo_path: "/anywhere",
               executor: executor
             })

    assert [entry] = entries("s1_patch_failed")
    assert entry["payload"]["reason"] =~ "llm_unavailable"
  end

  test "no repo path is an honest error before any dispatch", ctx do
    assert {:error, :no_repo_path} =
             Coder.run(ctx.mandate, %{config: ctx.config, item: %{id: "issue-5"}})

    assert [_] = entries("s1_patch_failed")
  end
end
