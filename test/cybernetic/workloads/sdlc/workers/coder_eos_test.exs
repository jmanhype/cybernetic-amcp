defmodule Cybernetic.Workloads.SDLC.Workers.CoderEOSTest do
  @moduledoc """
  EOS claim-before-edit (post-build directive 2): a
  board-linked item is claimed under the mandate's
  scope paths BEFORE the executor runs; a refused
  claim aborts the work without spending an executor
  call; an executor failure releases the card back to
  todo. The board is scripted (runner seam) — no live
  EOS in CI.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Workers.Coder

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "coder_eos_test_#{suffix}")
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

    # A repo directory that carries a board (availability
    # is the stub eos/epic.py file, per the client).
    repo = Path.join(dir, "repo")
    File.mkdir_p!(Path.join(repo, "eos"))
    File.write!(Path.join([repo, "eos", "epic.py"]), "# stub\n")

    config = %Config{
      node_id: "sdlc/coder-eos-test",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:coder-eos-test",
      target: %{repo: "test/sandbox"}
    }

    {:ok, mandate} =
      Mandate.new(%{
        node_id: config.node_id,
        item_id: "issue-4",
        kind: :coder,
        scope: %{paths: ["lib/"], max_files: 2}
      })

    %{config: config, mandate: mandate, repo: repo}
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp board_runner(script) do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    runner = fn _executable, argv, _cd ->
      Agent.update(calls, &(&1 ++ [argv]))
      script.(argv)
    end

    {runner, calls}
  end

  defp linked_ctx(ctx, runner, executor) do
    %{
      config: ctx.config,
      item: %{id: "issue-4", eos_card: "S1-01", eos_epic: "specs/EPIC_001_SDL"},
      repo_path: ctx.repo,
      executor: executor,
      eos: %{epic: "specs/EPIC_001_SDL"},
      eos_runner: runner
    }
  end

  test "the card is claimed before the executor runs, and the artifact carries the claim", ctx do
    {runner, calls} = board_runner(fn _argv -> {"ok", 0} end)
    {:ok, order} = Agent.start_link(fn -> [] end)

    executor = fn _mandate, _job ->
      Agent.update(order, &(&1 ++ [:executor]))
      {:ok, %{patch: "diff", files_changed: ["lib/a.ex"], turns: 1, status: :complete}}
    end

    tracking_runner = fn executable, argv, cd ->
      Agent.update(order, &(&1 ++ [{:epic, hd(tl(argv))}]))
      runner.(executable, argv, cd)
    end

    assert {:ok, artifact} =
             Coder.run(ctx.mandate, linked_ctx(ctx, tracking_runner, executor))

    assert artifact.eos_claim == %{
             card_id: "S1-01",
             epic: "specs/EPIC_001_SDL",
             agent: "amcp-sdlc-coder-eos-test"
           }

    # claim first (its render follows), executor after —
    # the reservation precedes any editing.
    assert Agent.get(order, & &1) == [{:epic, "claim"}, {:epic, "render"}, :executor]

    claim_argv = hd(Agent.get(calls, & &1))
    assert "claim" in claim_argv
    # the mandate's scope paths ride as the reservation
    assert List.last(claim_argv) == "lib/"

    assert [entry] = entries("s1_eos_claim")
    assert entry["payload"]["outcome"] == "claimed"
  end

  test "a refused claim aborts the work — the executor never runs", ctx do
    {runner, _calls} =
      board_runner(fn _argv ->
        {"ERROR: unacked Owner Inbox directive OI-1 awaits acknowledgment", 1}
      end)

    executor = fn _mandate, _job -> raise "executor must not run without a claim" end

    assert {:error, {:eos_claim_refused, output}} =
             Coder.run(ctx.mandate, linked_ctx(ctx, runner, executor))

    assert output =~ "Owner Inbox"

    assert [entry] = entries("s1_eos_claim")
    assert entry["payload"]["outcome"] == "refused"
    assert entries("s1_patch_proposed") == []
    assert [failed] = entries("s1_patch_failed")
    assert failed["payload"]["reason"] =~ "eos_claim_refused"
  end

  test "an executor failure after a claim releases the card back to todo", ctx do
    {runner, calls} = board_runner(fn _argv -> {"ok", 0} end)
    executor = fn _mandate, _job -> {:error, :llm_unavailable} end

    assert {:error, :llm_unavailable} = Coder.run(ctx.mandate, linked_ctx(ctx, runner, executor))

    argvs = Agent.get(calls, & &1)
    release = Enum.find(argvs, &("release" in &1))
    assert release
    assert "todo" in release

    assert [entry] = entries("s1_eos_release")
    assert entry["payload"]["outcome"] == "released"
  end

  test "an unlinked item never touches the board", ctx do
    {runner, calls} = board_runner(fn _argv -> {"ok", 0} end)

    executor = fn _mandate, _job ->
      {:ok, %{patch: "diff", files_changed: [], turns: 1, status: :complete}}
    end

    plain_ctx = %{
      config: ctx.config,
      item: %{id: "issue-4"},
      repo_path: ctx.repo,
      executor: executor,
      eos: %{epic: "specs/EPIC_001_SDL"},
      eos_runner: runner
    }

    assert {:ok, artifact} = Coder.run(ctx.mandate, plain_ctx)
    refute Map.has_key?(artifact, :eos_claim)
    assert Agent.get(calls, & &1) == []
  end

  test "a linked item on a boardless repo proceeds without a claim", ctx do
    boardless = Path.join(System.tmp_dir!(), "boardless_#{System.unique_integer([:positive])}")
    File.mkdir_p!(boardless)

    {runner, calls} = board_runner(fn _argv -> {"ok", 0} end)

    executor = fn _mandate, _job ->
      {:ok, %{patch: "diff", files_changed: [], turns: 1, status: :complete}}
    end

    ctx2 = %{linked_ctx(ctx, runner, executor) | repo_path: boardless}

    assert {:ok, artifact} = Coder.run(ctx.mandate, ctx2)
    refute Map.has_key?(artifact, :eos_claim)
    assert Agent.get(calls, & &1) == []
  end
end
