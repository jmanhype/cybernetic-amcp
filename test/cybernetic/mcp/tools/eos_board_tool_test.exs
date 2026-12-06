defmodule Cybernetic.MCP.Tools.EOSBoardToolTest do
  @moduledoc """
  The Anubis EOS board tool (post-build directive 2):
  the MCP surface over a target repo's EOS board. The
  board CLI is scripted through the EOS client's
  app-env runner seam — no live EOS in CI.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.MCP.Tools.EOSBoardTool
  alias Cybernetic.Workloads.SDLC.EOS

  @test_context %{actor: "test_user"}

  setup do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    runner = fn _executable, argv, _cd ->
      Agent.update(calls, &(&1 ++ [argv]))

      cond do
        "ready" in argv ->
          {Jason.encode!(%{
             "cards" => [
               %{
                 "id" => "S1-01",
                 "title" => "Fix clamp [issue-4]",
                 "lane" => nil,
                 "stream" => nil,
                 "priority" => 1
               }
             ]
           }), 0}

        "stale" in argv ->
          {Jason.encode!(%{"count" => 0, "items" => []}), 0}

        "board" in argv ->
          {"S1-02\n", 0}

        true ->
          {"ok", 0}
      end
    end

    previous = Application.get_env(:cybernetic, EOS, [])
    Application.put_env(:cybernetic, EOS, runner: runner)

    on_exit(fn ->
      if previous == [],
        do: Application.delete_env(:cybernetic, EOS),
        else: Application.put_env(:cybernetic, EOS, previous)
    end)

    repo =
      Path.join(
        System.tmp_dir!(),
        "eos_tool_test_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(Path.join(repo, "eos"))
    File.write!(Path.join([repo, "eos", "epic.py"]), "# stub\n")

    {:ok, repo: repo, calls: calls}
  end

  describe "tool info" do
    test "returns correct tool information" do
      info = EOSBoardTool.info()
      assert info.name == "eos_board"
      assert info.version == "1.0.0"

      for capability <- ["ready", "stale", "inbox", "claim", "release", "reserve"] do
        assert capability in info.capabilities
      end
    end
  end

  describe "parameter validation" do
    test "each operation names its required parameters" do
      assert :ok =
               EOSBoardTool.validate_params("ready", %{"repo_path" => "/r", "epic" => "specs/E"})

      assert {:error, msg} = EOSBoardTool.validate_params("ready", %{"repo_path" => "/r"})
      assert msg =~ "epic"

      assert :ok = EOSBoardTool.validate_params("stale", %{"repo_path" => "/r"})
      assert {:error, _} = EOSBoardTool.validate_params("stale", %{})

      assert :ok =
               EOSBoardTool.validate_params("claim", %{
                 "repo_path" => "/r",
                 "epic" => "specs/E",
                 "card_id" => "S1-01",
                 "agent" => "a"
               })

      assert {:error, _} =
               EOSBoardTool.validate_params("release", %{
                 "repo_path" => "/r",
                 "epic" => "specs/E",
                 "card_id" => "S1-01",
                 "agent" => "a"
               })

      assert {:error, "Unknown operation: " <> _} = EOSBoardTool.validate_params("explode", %{})
    end
  end

  describe "execute" do
    test "ready returns the board's cards", ctx do
      assert {:ok, %{result: %{cards: [%{id: "S1-01"}]}, metadata: %{tool: "eos_board"}}} =
               EOSBoardTool.execute(
                 "ready",
                 %{"repo_path" => ctx.repo, "epic" => "specs/EPIC_001_SDL"},
                 @test_context
               )
    end

    test "stale returns the scan", ctx do
      assert {:ok, %{result: %{count: 0, items: []}}} =
               EOSBoardTool.execute("stale", %{"repo_path" => ctx.repo}, @test_context)
    end

    test "inbox reads the file directly (present: false on a board without one)", ctx do
      assert {:ok, %{result: %{present: false, pending: 0}}} =
               EOSBoardTool.execute(
                 "inbox",
                 %{"repo_path" => ctx.repo, "epic" => "specs/EPIC_001_SDL"},
                 @test_context
               )
    end

    test "claim and release drive the lifecycle argv", ctx do
      assert {:ok, %{result: %{claimed: "S1-01"}}} =
               EOSBoardTool.execute(
                 "claim",
                 %{
                   "repo_path" => ctx.repo,
                   "epic" => "specs/EPIC_001_SDL",
                   "card_id" => "S1-01",
                   "agent" => "amcp-node",
                   "owns_paths" => ["lib/"]
                 },
                 @test_context
               )

      assert {:ok, %{result: %{released: "S1-01", status: "done"}}} =
               EOSBoardTool.execute(
                 "release",
                 %{
                   "repo_path" => ctx.repo,
                   "epic" => "specs/EPIC_001_SDL",
                   "card_id" => "S1-01",
                   "agent" => "amcp-node",
                   "status" => "done",
                   "note" => "gated verified"
                 },
                 @test_context
               )

      verbs = Agent.get(ctx.calls, & &1) |> Enum.map(fn argv -> Enum.at(argv, 1) end)
      assert verbs == ["claim", "render", "release", "render"]
    end

    test "reserve returns the minted card id", ctx do
      assert {:ok, %{result: %{reserved: "S1-02"}}} =
               EOSBoardTool.execute(
                 "reserve",
                 %{
                   "repo_path" => ctx.repo,
                   "epic" => "specs/EPIC_001_SDL",
                   "stage" => "S1",
                   "agent" => "amcp-node"
                 },
                 @test_context
               )
    end

    test "a validation failure is an error, not a wrapped success", ctx do
      assert {:error, _} =
               EOSBoardTool.execute("ready", %{"repo_path" => ctx.repo}, @test_context)
    end
  end
end
