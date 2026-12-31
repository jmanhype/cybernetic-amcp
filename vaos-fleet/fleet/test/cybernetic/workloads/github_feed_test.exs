defmodule Cybernetic.Workloads.SDLC.GitHubFeedTest do
  @moduledoc """
  The GitHub feed's pure payload mapping, verified against
  fixtures (the HTTP leg is a thin Cybernetic.HTTP wrapper whose
  failures are honest `{:error, _}` values).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.GitHubFeed

  @rate %{"resources" => %{"core" => %{"remaining" => 2_500, "limit" => 5_000}}}

  test "snapshot maps issues and PRs to work items and reads headroom" do
    old = DateTime.utc_now() |> DateTime.add(-40, :day) |> DateTime.to_iso8601()

    issues = [
      %{
        "number" => 7,
        "created_at" => old,
        "labels" => [%{"name" => "bug"}]
      },
      %{
        "number" => 9,
        "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "labels" => [],
        "pull_request" => %{"url" => "https://api.github.com/x"}
      }
    ]

    assert {:ok, snapshot} = GitHubFeed.snapshot(issues, @rate)
    assert snapshot.demand == 2
    assert snapshot.quota_headroom == 0.5

    assert [issue, pr] = snapshot.items
    assert issue.id == "issue-7"
    assert issue.kind == :issue
    assert issue.labels == ["bug"]
    assert issue.age_days >= 39
    assert pr.id == "pr-9"
    assert pr.kind == :pr
  end

  test "snapshot carries the issue's updated_at as the item version" do
    edited = DateTime.utc_now() |> DateTime.to_iso8601()
    issue = Map.put(issue(11, "Body."), "updated_at", edited)

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue], @rate)
    assert item.version == edited
  end

  test "snapshot refuses malformed payloads instead of fabricating demand" do
    assert {:error, :malformed_payload} = GitHubFeed.snapshot([], %{"resources" => %{}})
    assert {:error, :malformed_payload} = GitHubFeed.snapshot("nope", @rate)
    assert {:error, :malformed_payload} = GitHubFeed.snapshot(["not-a-map"], @rate)
  end

  test "for_repo returns a feed fun" do
    assert is_function(GitHubFeed.for_repo("example-owner/example-repo"), 0)
  end

  test "snapshot carries title and body on every item" do
    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(3, "Body of issue 3.")], @rate)
    assert item.title == "Issue 3"
    assert item.body == "Body of issue 3."
    # An unhinted item stays a plain feed item: no dispatch
    # fields are invented for it.
    refute Map.has_key?(item, :work)
    refute Map.has_key?(item, :strength)
    refute Map.has_key?(item, :diff)
    refute Map.has_key?(item, :scope)
    refute Map.has_key?(item, :acceptance)
  end

  test "snapshot extracts a fenced diff block" do
    body = "Proposal:\n\n```diff\n-old\n+new\n```\n"
    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(4, body)], @rate)
    assert item.diff == "-old\n+new\n"
  end

  test "snapshot parses the s1-proof hint block into dispatch fields" do
    body = """
    Fix the clamp.

    <!-- s1-proof
    work: coder
    scope_paths: lib/
    max_files: 2
    acceptance_tests: mix test
    reproduction: mix test
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(5, body)], @rate)
    assert item.work == :coder
    assert item.strength == :explicit
    assert item.scope == %{paths: ["lib/"], max_files: 2}
    assert item.acceptance == %{tests: ["mix test"], commands: []}
    assert item.reproduction == "mix test"
  end

  test "snapshot parses a tester hint and acceptance commands" do
    body = """
    Run the suite.

    <!-- s1-proof
    work: tester
    acceptance_commands: mix test test/sandbox_calc_test.exs
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(6, body)], @rate)
    assert item.work == :tester
    assert item.acceptance == %{tests: [], commands: ["mix test test/sandbox_calc_test.exs"]}
    refute Map.has_key?(item, :scope)
  end

  test "snapshot parses a study hint with and without a target" do
    body = """
    Rebuild the widget.

    <!-- s1-proof
    work: coder
    study: /targets/widget
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(8, body)], @rate)
    assert item.study == %{target: "/targets/widget"}

    bare = """
    Fix it.

    <!-- s1-proof
    work: coder
    study:
    -->
    """

    assert {:ok, %{items: [bare_item]}} = GitHubFeed.snapshot([issue(9, bare)], @rate)
    assert bare_item.study == %{}
  end

  test "snapshot ignores an unknown work value — queue text never mints kinds" do
    body = "Hi.\n\n<!-- s1-proof\nwork: destroyer\n-->\n"

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(7, body)], @rate)
    refute Map.has_key?(item, :work)
    # The block still marks the item operator-authored.
    assert item.strength == :explicit
  end

  test "snapshot parses an executor hint — the task names its hands (track C)" do
    body = """
    Fix it with the other harness.

    <!-- s1-proof
    work: coder
    executor: opencode
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(8, body)], @rate)
    assert item.work == :coder
    assert item.executor == :opencode
  end

  test "snapshot parses a tool hint into the dispatch map (dogfood gap G1)" do
    body = """
    Invoke the echo backend through the gate.

    <!-- s1-proof
    work: tool
    tool: magg_echo_echo
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(10, body)], @rate)
    assert item.work == :tool
    assert item.strength == :explicit
    assert item.tool == %{name: "magg_echo_echo", params: %{}}
  end

  test "snapshot parses tool params from a single-line JSON object" do
    body = """
    List what the aggregator mounts.

    <!-- s1-proof
    work: tool
    tool: magg_proxy
    tool_params: {"action": "list", "type": "tool"}
    -->
    """

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(11, body)], @rate)
    assert item.tool == %{name: "magg_proxy", params: %{"action" => "list", "type" => "tool"}}
  end

  test "snapshot carries a tool hint without a work line — the hint itself dispatches" do
    body = "Hi.\n\n<!-- s1-proof\ntool: magg_proxy\n-->\n"

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(12, body)], @rate)
    assert item.tool == %{name: "magg_proxy", params: %{}}
    refute Map.has_key?(item, :work)
  end

  test "snapshot ignores malformed tool params JSON — the tool still rides, unparameterized" do
    body = "Hi.\n\n<!-- s1-proof\nwork: tool\ntool: magg_proxy\ntool_params: {not json\n-->\n"

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(13, body)], @rate)
    assert item.tool == %{name: "magg_proxy", params: %{}}
  end

  test "snapshot ignores an empty tool value — no tool map is invented" do
    body = "Hi.\n\n<!-- s1-proof\nwork: tool\ntool:\n-->\n"

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(14, body)], @rate)
    assert item.work == :tool
    refute Map.has_key?(item, :tool)
  end

  test "snapshot ignores an unknown executor value — queue text never mints executors" do
    body = "Hi.\n\n<!-- s1-proof\nwork: coder\nexecutor: destroyer\n-->\n"

    assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(9, body)], @rate)
    assert item.work == :coder
    refute Map.has_key?(item, :executor)
  end

  defp issue(number, body) do
    %{
      "number" => number,
      "title" => "Issue #{number}",
      "body" => body,
      "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "labels" => []
    }
  end
end
