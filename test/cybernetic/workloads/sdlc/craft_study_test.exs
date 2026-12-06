defmodule Cybernetic.Workloads.SDLC.CraftStudyTest do
  @moduledoc """
  The coder's Craft Anything study step: trigger,
  tool sequence, output shaping, and the degradation
  contract (any Craft failure is an unavailable study,
  never a crash, never fabricated output). The registry
  call is doubled through the `:invoker` seam here; the
  path through the real registry is covered by the
  coder integration test.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.CraftStudy

  # An invoker double: records every call to the test
  # pid and answers from a per-tool response map
  # (default: not found, the bridge-down answer).
  defp invoker(responses) do
    pid = self()

    fn tool, params ->
      send(pid, {:craft_call, tool, params})
      Map.get(responses, tool, {:error, :not_found})
    end
  end

  defp ok(text) do
    {:ok, %{"content" => [%{"type" => "text", "text" => text}]}}
  end

  defp all_ok do
    %{
      "craft_core_target_open" => ok("opened folder target"),
      "craft_core_target_triage" => ok("a plain Elixir project"),
      "craft_core_archive_show" => ok("lib/craft_study.ex  source  sha256:abc")
    }
  end

  test "an item without a study hint is not requested and makes no calls" do
    assert :not_requested = CraftStudy.run(%{id: "issue-1"}, invoker: invoker(all_ok()))
    refute_received {:craft_call, _, _}
  end

  test "a completed study runs open, triage, inventory in order and joins the output" do
    item = %{id: "issue-2", study: %{target: "/targets/repo"}}

    assert {:ok, study} = CraftStudy.run(item, invoker: invoker(all_ok()))
    assert study.status == :completed
    assert study.target == "/targets/repo"
    assert study.tools == ["core_target_open", "core_target_triage", "core_archive_show"]
    assert study.output =~ "== core_target_open ==\nopened folder target"
    assert study.output =~ "== core_target_triage ==\na plain Elixir project"
    assert study.output =~ "== core_archive_show ==\nlib/craft_study.ex"
    assert study.output_chars == String.length(study.output)
    assert study.truncated == false

    assert_received {:craft_call, "craft_core_target_open", %{path: "/targets/repo"}}
    assert_received {:craft_call, "craft_core_target_triage", %{path: "/targets/repo"}}
    assert_received {:craft_call, "craft_core_archive_show", %{path: "/targets/repo"}}
  end

  test "a bare study hint studies the default target" do
    item = %{id: "issue-3", study: true}

    assert {:ok, study} =
             CraftStudy.run(item, invoker: invoker(all_ok()), default_target: "/node/repo")

    assert study.target == "/node/repo"
    assert_received {:craft_call, "craft_core_target_open", %{path: "/node/repo"}}
  end

  test "no target anywhere is an unavailable study, not a call" do
    item = %{id: "issue-4", study: %{}}

    assert {:unavailable, study} = CraftStudy.run(item, invoker: invoker(all_ok()))
    assert study.status == :unavailable
    assert study.target == nil
    assert study.reason =~ "no study target"
    refute_received {:craft_call, _, _}
  end

  test "a failing tool stops the study and records the reason" do
    responses = %{"craft_core_target_open" => {:error, :not_found}}
    item = %{id: "issue-5", study: %{target: "/targets/repo"}}

    assert {:unavailable, study} = CraftStudy.run(item, invoker: invoker(responses))
    assert study.status == :unavailable
    assert study.reason =~ "core_target_open"
    assert study.reason =~ "not_found"
    refute Map.has_key?(study, :output)

    assert_received {:craft_call, "craft_core_target_open", _}
    refute_received {:craft_call, "craft_core_target_triage", _}
  end

  test "a raising invoker degrades to unavailable instead of crashing the caller" do
    raising = fn _tool, _params -> raise "registry exploded" end
    item = %{id: "issue-6", study: %{target: "/targets/repo"}}

    assert {:unavailable, study} = CraftStudy.run(item, invoker: raising)
    assert study.reason =~ "core_target_open"
  end

  test "an exiting invoker (registry not running) degrades to unavailable" do
    exiting = fn _tool, _params -> exit(:noproc) end
    item = %{id: "issue-7", study: %{target: "/targets/repo"}}

    assert {:unavailable, study} = CraftStudy.run(item, invoker: exiting)
    assert study.status == :unavailable
  end

  test "oversized output is bounded and marked truncated" do
    big = String.duplicate("x", 40_000)
    responses = Map.new(all_ok(), fn {tool, _} -> {tool, ok(big)} end)
    item = %{id: "issue-8", study: %{target: "/targets/repo"}}

    assert {:ok, study} = CraftStudy.run(item, invoker: invoker(responses))
    assert study.truncated == true
    assert String.length(study.output) == 16_384
    assert study.output_chars > 16_384
  end
end
