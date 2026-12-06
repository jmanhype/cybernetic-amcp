defmodule Cybernetic.Workloads.SDLC.Workers.CoderCraftStudyTest.FakeCraft do
  @moduledoc """
  A Craft Anything server double, registered in the
  Hermes registry exactly the way the real bridge
  registers the real server: `craft_`-prefixed names
  with `{:forward, module, remote_name}` handlers. Each
  forward records the call in the Recorder agent and
  answers with MCP-shaped content.
  """
  alias Cybernetic.Workloads.SDLC.Workers.CoderCraftStudyTest.Recorder

  def forward(remote_name, params, _context) do
    Recorder.record(remote_name, params)
    %{"content" => [%{"type" => "text", "text" => "engine study from #{remote_name}"}]}
  end
end

defmodule Cybernetic.Workloads.SDLC.Workers.CoderCraftStudyTest.RaisingCraft do
  @moduledoc false
  def forward(_remote_name, _params, _context), do: raise("craft server exploded")
end

defmodule Cybernetic.Workloads.SDLC.Workers.CoderCraftStudyTest.Recorder do
  @moduledoc false
  use Agent

  def start_link(_opts), do: Agent.start_link(fn -> [] end, name: __MODULE__)

  def record(remote_name, params) do
    Agent.update(__MODULE__, &[{remote_name, params} | &1])
  end

  def calls, do: Agent.get(__MODULE__, &Enum.reverse/1)
end

defmodule Cybernetic.Workloads.SDLC.Workers.CoderCraftStudyTest do
  @moduledoc """
  The coder's Craft study step through the real Hermes
  registry, with the Craft server doubled at the
  registry seam (the bridge's own registration shape).
  Covers: a study-hinted item is studied before the
  executor runs and the study rides the artifact; a
  failing Craft path records the study unavailable and
  the patch still lands; an unhinted item makes no
  registry traffic at all.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Coder
  alias __MODULE__.Recorder

  @craft_tools [
    {"craft_core_target_open", "core_target_open"},
    {"craft_core_target_triage", "core_target_triage"},
    {"craft_core_archive_show", "core_archive_show"}
  ]

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "coder_craft_test_#{suffix}")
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

    {pid, started_here?} =
      case Registry.start_link([]) do
        {:ok, pid} -> {pid, true}
        {:error, {:already_started, pid}} -> {pid, false}
      end

    :ok = Registry.await_ready(2_000)

    if started_here? do
      on_exit(fn ->
        if Process.alive?(pid), do: GenServer.stop(pid)
      end)
    end

    start_supervised!(Recorder)

    config = %Config{
      node_id: "sdlc/coder-craft-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:coder-craft-test",
      target: %{repo: "test/sandbox"}
    }

    {:ok, mandate} =
      Mandate.new(%{node_id: config.node_id, item_id: "issue-9", kind: :coder})

    %{config: config, mandate: mandate}
  end

  defp register_craft!(forwarder) do
    for {name, remote} <- @craft_tools do
      assert {:ok, _tool} =
               Registry.register_tool(
                 name,
                 "fake craft tool",
                 %{},
                 {:forward, forwarder, remote}
               )
    end
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp scripted_executor do
    fn _mandate, _job ->
      {:ok,
       %{
         patch: "diff --git a/x b/x\n+change",
         files_changed: ["x"],
         turns: 1,
         status: :complete
       }}
    end
  end

  test "a study-hinted item is studied through the registry before the patch", ctx do
    register_craft!(__MODULE__.FakeCraft)

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-9", study: %{target: "/targets/repo"}},
               repo_path: "/node/repo",
               executor: scripted_executor()
             })

    # The engine sequence ran, in order, against the
    # hinted target — through the registry, not a seam
    # around it.
    assert Recorder.calls() == [
             {"core_target_open", %{path: "/targets/repo"}},
             {"core_target_triage", %{path: "/targets/repo"}},
             {"core_archive_show", %{path: "/targets/repo"}}
           ]

    assert artifact.craft_study.status == :completed
    assert artifact.craft_study.target == "/targets/repo"
    assert artifact.craft_study.output =~ "engine study from core_archive_show"

    assert [entry] = entries("s1_craft_study")
    assert entry["payload"]["outcome"] == "completed"
    assert entry["payload"]["target"] == "/targets/repo"
    assert entry["payload"]["excerpt"] =~ "engine study from core_target_open"

    # The patch still landed, judged elsewhere as always.
    assert artifact.executor_status == :complete
    assert [_] = entries("s1_patch_proposed")
  end

  test "a bare study hint studies the node's repo path", ctx do
    register_craft!(__MODULE__.FakeCraft)

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-9", study: true},
               repo_path: "/node/repo",
               executor: scripted_executor()
             })

    assert artifact.craft_study.target == "/node/repo"
    assert Recorder.calls() != []
  end

  test "a failing Craft path records the study unavailable and the patch still lands", ctx do
    register_craft!(__MODULE__.RaisingCraft)

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-9", study: %{target: "/targets/repo"}},
               repo_path: "/node/repo",
               executor: scripted_executor()
             })

    assert artifact.craft_study.status == :unavailable
    assert artifact.craft_study.reason =~ "core_target_open"

    assert [entry] = entries("s1_craft_study")
    assert entry["payload"]["outcome"] == "unavailable"
    assert entry["payload"]["reason"] =~ "craft server exploded"

    assert artifact.executor_status == :complete
    assert [_] = entries("s1_patch_proposed")
  end

  test "an unhinted item makes no registry traffic and carries no study", ctx do
    register_craft!(__MODULE__.FakeCraft)

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, %{
               config: ctx.config,
               item: %{id: "issue-9"},
               repo_path: "/node/repo",
               executor: scripted_executor()
             })

    assert Recorder.calls() == []
    refute Map.has_key?(artifact, :craft_study)
    assert [] = entries("s1_craft_study")
    assert [_] = entries("s1_patch_proposed")
  end
end
