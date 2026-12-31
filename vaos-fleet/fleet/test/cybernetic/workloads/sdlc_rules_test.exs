defmodule Cybernetic.Workloads.SDLC.RulesTest do
  @moduledoc """
  Fleet proactivity (Phase 1, spec §6): the standing
  rules engine — the file format, versioning fields, and
  the matching semantics (a Rule can narrow the envelope,
  never widen it; a Rule outside the envelope is inert).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Rules

  defp doc do
    {:ok, doc} = Rules.load()
    doc
  end

  defp rule(doc, id), do: Enum.find(doc.rules, &(&1.id == id))

  test "the shipped rules file carries the two ratified rules, versioned" do
    doc = doc()
    assert doc.rules_version == 1
    assert rule(doc, "hinted-issue-intake").version == 1
    assert rule(doc, "pr-review-request").version == 1
    assert Enum.all?(doc.rules, &(&1.sender == "owner"))
  end

  test "hinted-issue-intake matches a hinted issue trigger with the hinted kind" do
    doc = doc()
    rule = rule(doc, "hinted-issue-intake")

    assert {:match, :coder} =
             Rules.match(rule, %{
               event_type: "issues",
               repo: "example-owner/example-repo",
               candidate_kind: :coder,
               hint_complete?: true,
               producing?: true
             })
  end

  test "hinted-issue-intake does not match without a complete hint block" do
    doc = doc()
    rule = rule(doc, "hinted-issue-intake")

    assert :no_match =
             Rules.match(rule, %{
               event_type: "issues",
               repo: "example-owner/example-repo",
               candidate_kind: :triage,
               hint_complete?: false,
               producing?: true
             })
  end

  test "pr-review-request matches a PR on a producing repo, reviewer only" do
    doc = doc()
    rule = rule(doc, "pr-review-request")

    assert {:match, :reviewer} =
             Rules.match(rule, %{
               event_type: "pull_request",
               repo: "example-owner/example-repo",
               candidate_kind: :reviewer,
               hint_complete?: false,
               producing?: true
             })

    assert :no_match =
             Rules.match(rule, %{
               event_type: "pull_request",
               repo: "example-owner/example-repo",
               candidate_kind: :reviewer,
               hint_complete?: false,
               producing?: false
             })
  end

  test "a rule whose kind the envelope does not allow is inert, not an error" do
    doc = doc()
    rule = rule(doc, "pr-review-request")

    assert {:inert, :rule_outside_envelope} =
             Rules.match(
               rule,
               %{
                 event_type: "pull_request",
                 repo: "example-owner/example-repo",
                 candidate_kind: :reviewer,
                 hint_complete?: false,
                 producing?: true
               },
               [:triage]
             )
  end

  test "a malformed rules file is refused, never partially loaded" do
    path =
      Path.join(System.tmp_dir!(), "bad_rules_#{System.unique_integer([:positive])}.json")

    File.write!(path, ~s({"rules_version": 1, "rules": [{"id": "x"}]}))
    assert {:error, _reason} = Rules.load(path)
    File.rm!(path)
  end
end
