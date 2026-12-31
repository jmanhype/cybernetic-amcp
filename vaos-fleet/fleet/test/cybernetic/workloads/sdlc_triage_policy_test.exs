defmodule Cybernetic.Workloads.SDLC.TriagePolicyTest do
  @moduledoc """
  B3 UNI-hlok: the hintless-event triage policy as a pure
  function. The proving bar, mapped:

  - **named class decides** — a class matching on every
    stated dimension returns its decision; first match in
    file order wins;
  - **unnamed defaults safe** — no match (or an empty
    class list) is `hint_gated`, never `auto_admit`;
  - **actor classes are derived** — owner from the
    configured login, bot from the sender type, never
    from a claim the event makes;
  - **versioned + hashed** — every classification
    carries the policy version and the content hash of
    the material exactly as presented;
  - **malformed refuses everything** — validation is
    total: one bad class, a bad decision word, a
    duplicate name, an out-of-vocabulary actor class —
    the whole policy is malformed, with no partial read.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.TriagePolicy

  @owner "example-owner"

  defp raw(classes, version \\ 7) do
    %{"policy" => "hlok_triage_policy", "version" => version, "classes" => classes}
  end

  defp policy!(classes, version \\ 7) do
    {:ok, policy} = TriagePolicy.new(raw(classes, version))
    policy
  end

  defp descriptor(overrides \\ %{}) do
    Map.merge(
      %{
        source: "github_app_webhook",
        event_type: "issues",
        action: "opened",
        repo: "example-owner/example-repo",
        sender: @owner,
        sender_type: "User",
        owner: @owner
      },
      overrides
    )
  end

  # ----------------------------------------------------------------
  # Construction: version + hash
  # ----------------------------------------------------------------

  test "a valid policy carries its version and a stable content hash" do
    material = raw([%{"name" => "a", "decision" => "auto_admit"}])
    assert {:ok, policy} = TriagePolicy.new(material)
    assert policy.version == 7
    assert policy.hash =~ ~r/\Asha256:[0-9a-f]{64}\z/
    assert policy.hash == TriagePolicy.policy_hash(material)

    assert {:ok, again} = TriagePolicy.new(material)
    assert again.hash == policy.hash
  end

  test "material differing anywhere hashes differently, unknown fields included" do
    base = raw([%{"name" => "a", "decision" => "auto_admit"}])
    renamed = raw([%{"name" => "b", "decision" => "auto_admit"}])
    extra = Map.put(base, "comment", "operator note")

    assert {:ok, p1} = TriagePolicy.new(base)
    assert {:ok, p2} = TriagePolicy.new(renamed)
    assert {:ok, p3} = TriagePolicy.new(extra)
    assert p1.hash != p2.hash
    assert p1.hash != p3.hash
  end

  test "unhashable material hashes to the zero hash" do
    assert TriagePolicy.policy_hash({:not, :json}) ==
             "sha256:" <> String.duplicate("0", 64)
  end

  test "material canonical JSON cannot encode is malformed, never a zero-hash policy" do
    # An unencodable value in an unknown field validation
    # ignores — top level, and inside a class. Shape-valid
    # in every other respect; the hash is what refuses it.
    top_level = Map.put(raw([%{"name" => "a", "decision" => "auto_admit"}]), "comment", {:a, :tuple})

    in_class =
      raw([%{"name" => "a", "decision" => "auto_admit", "note" => {:a, :tuple}}])

    bad_utf8 = Map.put(raw([]), "comment", <<255, 255>>)

    for material <- [top_level, in_class, bad_utf8] do
      assert TriagePolicy.new(material) == {:error, :malformed_policy},
             "expected malformed: #{inspect(material)}"
    end
  end

  test "an empty class list is a valid policy that auto-admits nothing" do
    policy = policy!([])
    classification = TriagePolicy.classify(policy, descriptor())
    assert classification.decision == :hint_gated
    assert classification.class == nil
    assert classification.policy_version == 7
    assert classification.policy_hash == policy.hash
  end

  # ----------------------------------------------------------------
  # Classification
  # ----------------------------------------------------------------

  test "a class matching on every stated dimension decides" do
    policy =
      policy!([
        %{
          "name" => "owner-issues",
          "decision" => "auto_admit",
          "sources" => ["github_app_webhook"],
          "event_types" => ["issues"],
          "actions" => ["opened", "reopened"],
          "repos" => ["example-owner/example-repo"],
          "actor_classes" => ["owner"]
        }
      ])

    classification = TriagePolicy.classify(policy, descriptor())
    assert classification.decision == :auto_admit
    assert classification.class == "owner-issues"
    assert classification.actor_class == "owner"
  end

  test "first match in file order wins — a broad class shadows a narrow one" do
    policy =
      policy!([
        %{"name" => "broad", "decision" => "hint_gated", "event_types" => ["issues"]},
        %{"name" => "narrow", "decision" => "auto_admit", "repos" => ["example-owner/example-repo"]}
      ])

    classification = TriagePolicy.classify(policy, descriptor())
    assert classification.decision == :hint_gated
    assert classification.class == "broad"
  end

  test "an event no class matches defaults to hint_gated with no class named" do
    policy =
      policy!([%{"name" => "prs", "decision" => "auto_admit", "event_types" => ["pull_request"]}])

    classification = TriagePolicy.classify(policy, descriptor())
    assert classification.decision == :hint_gated
    assert classification.class == nil
  end

  test "a dimension the event carries no value for does not match" do
    policy =
      policy!([%{"name" => "opens", "decision" => "auto_admit", "actions" => ["opened"]}])

    classification = TriagePolicy.classify(policy, descriptor(%{action: nil}))
    assert classification.decision == :hint_gated
    assert classification.class == nil
  end

  test "wildcards match on their dimension, and repos honor the prefix glob" do
    policy =
      policy!([
        %{
          "name" => "org-issues",
          "decision" => "refuse",
          "event_types" => ["*"],
          "repos" => ["example-owner/**"]
        }
      ])

    assert TriagePolicy.classify(policy, descriptor()).decision == :refuse

    assert TriagePolicy.classify(policy, descriptor(%{repo: "other-org/repo"})).decision ==
             :hint_gated

    assert TriagePolicy.classify(policy, descriptor(%{repo: "example-owner"})).class == "org-issues"
  end

  # ----------------------------------------------------------------
  # Actor classes
  # ----------------------------------------------------------------

  test "actor class is derived: owner by login, bot by type, user otherwise" do
    assert TriagePolicy.actor_class(descriptor()) == "owner"
    assert TriagePolicy.actor_class(descriptor(%{sender: "teammate"})) == "user"

    assert TriagePolicy.actor_class(descriptor(%{sender: "ci[bot]", sender_type: "Bot"})) ==
             "bot"

    # An unconfigured owner makes nobody the owner.
    assert TriagePolicy.actor_class(descriptor(%{owner: nil})) == "user"
    assert TriagePolicy.actor_class(descriptor(%{owner: ""})) == "user"
  end

  test "an owner-only class does not match a non-owner, and any matches all" do
    policy =
      policy!([
        %{"name" => "owners", "decision" => "auto_admit", "actor_classes" => ["owner"]},
        %{"name" => "everyone", "decision" => "refuse", "actor_classes" => ["any"]}
      ])

    assert TriagePolicy.classify(policy, descriptor()).class == "owners"

    classification = TriagePolicy.classify(policy, descriptor(%{sender: "teammate"}))
    assert classification.class == "everyone"
    assert classification.decision == :refuse
    assert classification.actor_class == "user"
  end

  # ----------------------------------------------------------------
  # Malformed: total validation, no partial read
  # ----------------------------------------------------------------

  test "malformed material is refused whole" do
    malformed = [
      # not a map at all
      "garbage",
      nil,
      # wrong name pin
      %{"policy" => "something_else", "version" => 1, "classes" => []},
      # version problems
      %{"policy" => "hlok_triage_policy", "classes" => []},
      %{"policy" => "hlok_triage_policy", "version" => 0, "classes" => []},
      %{"policy" => "hlok_triage_policy", "version" => "1", "classes" => []},
      # classes not a list
      %{"policy" => "hlok_triage_policy", "version" => 1, "classes" => %{}},
      # class not a map
      raw(["nope"]),
      # missing name / decision
      raw([%{"decision" => "auto_admit"}]),
      raw([%{"name" => "a"}]),
      # decision outside the closed vocabulary
      raw([%{"name" => "a", "decision" => "admit"}]),
      # duplicate class names
      raw([
        %{"name" => "a", "decision" => "auto_admit"},
        %{"name" => "a", "decision" => "refuse"}
      ]),
      # actor class outside the closed vocabulary
      raw([%{"name" => "a", "decision" => "auto_admit", "actor_classes" => ["admin"]}]),
      # an empty dimension list is neither match-any nor match-none — malformed
      raw([%{"name" => "a", "decision" => "auto_admit", "repos" => []}]),
      # non-string dimension entries
      raw([%{"name" => "a", "decision" => "auto_admit", "repos" => [42]}]),
      # one bad class poisons the whole policy, however good the rest is
      raw([
        %{"name" => "good", "decision" => "auto_admit"},
        %{"name" => "bad", "decision" => "sometimes"}
      ])
    ]

    for material <- malformed do
      assert TriagePolicy.new(material) == {:error, :malformed_policy},
             "expected malformed: #{inspect(material)}"
    end
  end
end
