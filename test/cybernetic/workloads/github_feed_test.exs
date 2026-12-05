defmodule Cybernetic.Workloads.SDLC.GitHubFeedTest do
  @moduledoc """
  The GitHub feed's pure payload mapping, verified against
  fixtures (the HTTP leg is a thin HTTPoison wrapper whose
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

  test "snapshot refuses malformed payloads instead of fabricating demand" do
    assert {:error, :malformed_payload} = GitHubFeed.snapshot([], %{"resources" => %{}})
    assert {:error, :malformed_payload} = GitHubFeed.snapshot("nope", @rate)
    assert {:error, :malformed_payload} = GitHubFeed.snapshot(["not-a-map"], @rate)
  end

  test "for_repo returns a feed fun" do
    assert is_function(GitHubFeed.for_repo("jmanhype/cybernetic-amcp"), 0)
  end
end
