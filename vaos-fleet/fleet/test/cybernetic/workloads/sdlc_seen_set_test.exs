defmodule Cybernetic.Workloads.SDLC.SeenSetTest do
  @moduledoc """
  The seen/attempted set's pure rules (fleet-governance
  build, 2026-12-07): identity and version, the offer
  filter, the per-item attempt cap with dead-lettering,
  the gate-outcome fold, and the restore discipline —
  exact shape or refused whole. The workload-level
  behavior (persistence across a kill/restore, the
  refusal at admission) is proven in
  `sdlc_attempts_test.exs`; the ladder's accounting over
  the same records is in the intervention suite.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.SeenSet

  defp item(attrs \\ []) do
    Map.merge(
      %{id: "issue-7", kind: :issue, title: "Fix it", body: "broken", labels: ["bug"]},
      Map.new(attrs)
    )
  end

  describe "identity and version" do
    test "the key is the feed id as a string" do
      assert SeenSet.key(item()) == "issue-7"
      assert SeenSet.key(%{id: 42}) == "42"
    end

    test "a feed-carried version wins" do
      assert SeenSet.version(item(version: "2026-12-07T04:00:00Z")) == "2026-12-07T04:00:00Z"
    end

    test "without a carried version, the version is a stable content hash" do
      assert SeenSet.version(item()) == SeenSet.version(item())
      assert SeenSet.version(item()) != SeenSet.version(item(body: "edited"))
      assert SeenSet.version(item()) != SeenSet.version(item(title: "Retitled"))
    end
  end

  describe "offer rules" do
    test "an unseen item is offered" do
      assert SeenSet.offer?(SeenSet.new(), item())
    end

    test "an attempted but unconcluded version is still offered" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(), :coder)
      assert SeenSet.offer?(seen, item())
    end

    test "a terminal version is suppressed" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(), :coder)

      gated = %{
        "type" => "s1_patch_gated",
        "payload" => %{
          "node_id" => "sdlc/x",
          "item_id" => "issue-7",
          "item_version" => SeenSet.version(item()),
          "status" => "rejected"
        }
      }

      seen = SeenSet.fold_gate_outcomes(seen, [gated], "sdlc/x")
      refute SeenSet.offer?(seen, item())
    end

    test "attempted_other_version? flags an edit during an unconcluded coder run" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(version: "v1"), :coder)
      assert SeenSet.attempted_other_version?(seen, item(version: "v2"))
      refute SeenSet.attempted_other_version?(seen, item(version: "v1"))
      refute SeenSet.attempted_other_version?(SeenSet.new(), item(version: "v2"))

      {seen2, 0} = SeenSet.record_acceptance(SeenSet.new(), item(version: "v1"), :triage)
      refute SeenSet.attempted_other_version?(seen2, item(version: "v2"))
    end

    test "a changed version is offered again — the redrive" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(version: "v1"), :coder)
      seen = SeenSet.record_dead_letter(seen, item(version: "v1"))

      refute SeenSet.offer?(seen, item(version: "v1"))
      assert SeenSet.offer?(seen, item(version: "v2"))
    end
  end

  describe "the attempt cap and dead-lettering" do
    test "attempts count coder acceptances only, per version" do
      {seen, 0} = SeenSet.record_acceptance(SeenSet.new(), item(), :triage)
      {seen, 1} = SeenSet.record_acceptance(seen, item(), :coder)
      {seen, 2} = SeenSet.record_acceptance(seen, item(), :coder)
      refute SeenSet.at_cap?(seen, item())

      {seen, 3} = SeenSet.record_acceptance(seen, item(), :coder)
      assert SeenSet.at_cap?(seen, item())
    end

    test "a new version restarts the count" do
      {seen, _} = SeenSet.record_acceptance(SeenSet.new(), item(version: "v1"), :coder)
      {seen, _} = SeenSet.record_acceptance(seen, item(version: "v1"), :coder)
      {seen, _} = SeenSet.record_acceptance(seen, item(version: "v1"), :coder)
      assert SeenSet.at_cap?(seen, item(version: "v1"))

      {seen, 1} = SeenSet.record_acceptance(seen, item(version: "v2"), :coder)
      refute SeenSet.at_cap?(seen, item(version: "v2"))
    end

    test "dead-lettering marks, lists, and suppresses — and a new version redrives" do
      {seen, _} = SeenSet.record_acceptance(SeenSet.new(), item(), :coder)
      seen = SeenSet.record_dead_letter(seen, item())

      assert [{"issue-7", %{dead_lettered: true, version: version}}] =
               SeenSet.dead_lettered(seen)

      assert version == SeenSet.version(item())
      refute SeenSet.offer?(seen, item())
      assert SeenSet.offer?(seen, item(body: "changed upstream"))
    end
  end

  describe "the gate-outcome fold" do
    defp gated(item_id, version, status, node_id \\ "sdlc/x") do
      %{
        "type" => "s1_patch_gated",
        "payload" => %{
          "node_id" => node_id,
          "item_id" => item_id,
          "item_version" => version,
          "status" => status
        }
      }
    end

    test "an incomplete gate stays retryable; every judged status is terminal" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(), :coder)
      version = SeenSet.version(item())

      seen = SeenSet.fold_gate_outcomes(seen, [gated("issue-7", version, "incomplete")], "sdlc/x")
      assert SeenSet.offer?(seen, item())

      for status <- ["verified", "rejected", "human_required"] do
        seen =
          SeenSet.fold_gate_outcomes(seen, [gated("issue-7", version, status)], "sdlc/x")

        refute SeenSet.offer?(seen, item()), "expected #{status} to be terminal"
      end
    end

    test "another node's gate records do not fold" do
      version = SeenSet.version(item())

      seen =
        SeenSet.fold_gate_outcomes(
          SeenSet.new(),
          [gated("issue-7", version, "verified", "sdlc/other")],
          "sdlc/x"
        )

      assert SeenSet.offer?(seen, item())
    end

    test "an untracked gated item gains a terminal entry from the log" do
      version = SeenSet.version(item())

      seen =
        SeenSet.fold_gate_outcomes(
          SeenSet.new(),
          [gated("issue-7", version, "verified")],
          "sdlc/x"
        )

      refute SeenSet.offer?(seen, item())
    end

    test "a superseded version's gate record does not clobber the live entry" do
      {seen, 1} = SeenSet.record_acceptance(SeenSet.new(), item(version: "v2"), :coder)
      seen = SeenSet.fold_gate_outcomes(seen, [gated("issue-7", "v1", "verified")], "sdlc/x")

      # The v2 entry stands: still offered, its attempt counted.
      assert SeenSet.offer?(seen, item(version: "v2"))
      {_seen, 2} = SeenSet.record_acceptance(seen, item(version: "v2"), :coder)
    end
  end

  describe "the restore discipline" do
    test "an exact-shape value validates" do
      seen = %{
        "issue-7" => %{
          version: "v1",
          coder_attempts: 2,
          terminal: false,
          dead_lettered: false
        }
      }

      assert {:ok, ^seen} = SeenSet.validate(seen)
      assert {:ok, %{}} = SeenSet.validate(%{})
    end

    test "anything off-shape is refused whole" do
      assert :error = SeenSet.validate(nil)
      assert :error = SeenSet.validate("issue-7")
      assert :error = SeenSet.validate(%{"issue-7" => %{version: "v1"}})

      assert :error =
               SeenSet.validate(%{
                 "issue-7" => %{
                   version: "v1",
                   coder_attempts: -1,
                   terminal: false,
                   dead_lettered: false
                 }
               })

      assert :error =
               SeenSet.validate(%{
                 "issue-7" => %{
                   version: "v1",
                   coder_attempts: 1,
                   terminal: false,
                   dead_lettered: false,
                   extra: true
                 }
               })
    end
  end
end
