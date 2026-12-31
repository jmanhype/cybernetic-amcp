defmodule Cybernetic.Workloads.SDLC.PostMergeWatchTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.PostMergeWatch

  @moduletag :post_merge_watch

  defp merge(overrides \\ []) do
    Map.merge(
      %{
        merge_ref: "merge-1",
        branch: "vaos/b4-demo",
        merged_seq: 100,
        result_commit: "commit-a"
      },
      Map.new(overrides)
    )
  end

  defp obs(seq, status, check \\ "suite", subject \\ "commit-a") do
    %{seq: seq, status: status, check: check, subject: subject}
  end

  describe "the verdict walk" do
    test "no post-merge observation is :pending, never a default green" do
      verdict = PostMergeWatch.evaluate(merge(), [], ["suite", "lint"])

      assert verdict.verdict == :pending
      assert verdict.deciding_observation == nil
      assert verdict.observations == []
      assert verdict.surfaced_reds == []
      assert verdict.awaiting == ["suite", "lint"]
      assert verdict.merge_ref == "merge-1"
      assert verdict.branch == "vaos/b4-demo"
      assert verdict.merged_seq == 100
      assert verdict.result_commit == "commit-a"
      assert verdict.other_subject_observations == []
      assert verdict.required_checks == ["suite", "lint"]
    end

    test "observations at or before the merge are pre-merge evidence" do
      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(99, :red), obs(100, :red), obs(100, :green)],
          ["suite"]
        )

      assert verdict.verdict == :pending
      assert verdict.observations == []
      assert verdict.surfaced_reds == []
    end

    test "a merge clears only when every required check has gone green" do
      completing = obs(103, :green, "lint")

      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(101, :green, "suite"), completing],
          ["suite", "lint"]
        )

      assert verdict.verdict == :green
      assert verdict.deciding_observation == completing
      assert verdict.awaiting == []
      assert verdict.surfaced_reds == []
    end

    test "a quick green from one check does not clear a merge a slower check marks red" do
      # The review's case (Leg TH delta round): lint reports
      # green at 101, the suite reports red at 102. The
      # verdict is the red — the fast check never cleared
      # anything.
      indicting = obs(102, :red, "suite")

      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(101, :green, "lint"), indicting],
          ["suite", "lint"]
        )

      assert verdict.verdict == :red
      assert verdict.deciding_observation == indicting
      assert verdict.surfaced_reds == []
      assert length(verdict.observations) == 2
    end

    test "a required check's red before completion indicts even after its own green" do
      indicting = obs(102, :red, "lint")

      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(101, :green, "lint"), indicting, obs(103, :green, "suite")],
          ["suite", "lint"]
        )

      assert verdict.verdict == :red
      assert verdict.deciding_observation == indicting
    end

    test "a red after completion is surfaced and does not change the green" do
      late_red = obs(105, :red, "lint")

      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(101, :green, "suite"), obs(102, :green, "lint"), late_red],
          ["suite", "lint"]
        )

      assert verdict.verdict == :green
      assert verdict.surfaced_reds == [late_red]
      assert verdict.observations |> List.last() == late_red
    end

    test "a later green does not un-red an indictment" do
      indicting = obs(101, :red)

      verdict =
        PostMergeWatch.evaluate(merge(), [indicting, obs(105, :green)], ["suite"])

      assert verdict.verdict == :red
      assert verdict.deciding_observation == indicting
      assert verdict.surfaced_reds == []
      assert length(verdict.observations) == 2
    end

    test "a silent required check leaves the merge :pending and is named as awaited" do
      verdict =
        PostMergeWatch.evaluate(merge(), [obs(101, :green, "lint")], ["suite", "lint"])

      assert verdict.verdict == :pending
      assert verdict.awaiting == ["suite"]
      assert verdict.deciding_observation == nil
    end

    test "a red from a check outside the required set is surfaced, never deciding" do
      outside_red = obs(101, :red, "docs")

      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [outside_red, obs(102, :green, "suite")],
          ["suite"]
        )

      assert verdict.verdict == :green
      assert verdict.surfaced_reds == [outside_red]
    end

    test "observations sharing a sequence keep input order, and the first met decides" do
      green_first =
        PostMergeWatch.evaluate(merge(), [obs(101, :green), obs(101, :red)], ["suite"])

      assert green_first.verdict == :green
      assert green_first.surfaced_reds == [obs(101, :red)]

      red_first =
        PostMergeWatch.evaluate(merge(), [obs(101, :red), obs(101, :green)], ["suite"])

      assert red_first.verdict == :red
      assert red_first.surfaced_reds == []
    end

    test "a redelivered deciding red is surfaced as its own observation" do
      red = obs(101, :red)

      verdict = PostMergeWatch.evaluate(merge(), [red, red], ["suite"])

      assert verdict.verdict == :red
      assert verdict.deciding_observation == red
      assert verdict.surfaced_reds == [red]
    end
  end

  describe "attribution" do
    test "a later merge's red does not indict this merge, and is recorded as other-subject" do
      # Merge B landed at 105 (resulting commit-b); its
      # suite red at 110 falls inside merge A's sequence
      # window but judged commit-b. Timing alone must not
      # pin it on A (Leg TH delta round 2).
      other_red = obs(110, :red, "suite", "commit-b")

      verdict = PostMergeWatch.evaluate(merge(), [other_red], ["suite"])

      assert verdict.verdict == :pending
      assert verdict.deciding_observation == nil
      assert verdict.observations == []
      assert verdict.other_subject_observations == [other_red]
      assert verdict.surfaced_reds == []
    end

    test "a late run on the parent commit does not indict the merge" do
      parent_red = obs(110, :red, "suite", "commit-parent")

      verdict = PostMergeWatch.evaluate(merge(), [parent_red], ["suite"])

      assert verdict.verdict == :pending
      assert verdict.other_subject_observations == [parent_red]
    end

    test "the merge's own red indicts among other-subject noise" do
      own_red = obs(110, :red, "suite", "commit-a")
      other_red = obs(105, :red, "suite", "commit-b")

      verdict = PostMergeWatch.evaluate(merge(), [other_red, own_red], ["suite"])

      assert verdict.verdict == :red
      assert verdict.deciding_observation == own_red
      assert verdict.other_subject_observations == [other_red]
      assert verdict.surfaced_reds == []
    end
  end

  describe "validation" do
    test "an empty required set raises — it would clear every merge vacuously" do
      assert_raise ArgumentError, fn ->
        PostMergeWatch.evaluate(merge(), [obs(101, :green)], [])
      end
    end

    test "duplicate required checks are deduped, non-binaries raise" do
      verdict =
        PostMergeWatch.evaluate(merge(), [obs(101, :green)], ["suite", "suite"])

      assert verdict.required_checks == ["suite"]
      assert verdict.verdict == :green

      assert_raise ArgumentError, fn ->
        PostMergeWatch.evaluate(merge(), [], ["suite", :lint])
      end
    end

    test "malformed records raise before any field is read" do
      assert_raise ArgumentError, fn ->
        PostMergeWatch.evaluate(merge(merged_seq: 100.5), [], ["suite"])
      end

      assert_raise ArgumentError, fn ->
        PostMergeWatch.evaluate(merge(), [obs(101, :yellow)], ["suite"])
      end

      assert_raise MatchError, fn ->
        PostMergeWatch.evaluate(%{merge_ref: "m"}, [], ["suite"])
      end

      assert_raise MatchError, fn ->
        PostMergeWatch.evaluate(
          merge(),
          [%{seq: 101, status: :green, check: "suite"}],
          ["suite"]
        )
      end

      assert_raise ArgumentError, fn ->
        PostMergeWatch.evaluate(merge(), :not_a_list, ["suite"])
      end
    end

    test "the validators return valid records unchanged" do
      assert PostMergeWatch.validate_merge!(merge()) == merge()
      assert PostMergeWatch.validate_observation!(obs(1, :green)) == obs(1, :green)
    end
  end

  describe "the verdict record" do
    @tag tmp_dir: "pmw"
    test "write_record writes a readable verdict record beside the directory", %{
      tmp_dir: tmp_dir
    } do
      verdict =
        PostMergeWatch.evaluate(
          merge(),
          [obs(101, :green, "lint"), obs(102, :red, "suite")],
          ["suite", "lint"]
        )

      audit_dir = Path.join(tmp_dir, "audit")
      File.mkdir_p!(audit_dir)

      path = PostMergeWatch.write_record(audit_dir, verdict)

      assert is_binary(path)
      assert Path.dirname(path) == tmp_dir
      assert Path.basename(path) =~ ~r/^post-merge-watch-\d+-[0-9a-f]{8}\.json$/

      decoded = path |> File.read!() |> Jason.decode!()
      assert decoded["type"] == "post_merge_watch_verdict"
      assert decoded["verdict"] == "red"
      assert decoded["merge_ref"] == "merge-1"
      assert decoded["required_checks"] == ["suite", "lint"]

      assert decoded["deciding_observation"] ==
               %{"seq" => 102, "status" => "red", "check" => "suite", "subject" => "commit-a"}

      assert decoded["result_commit"] == "commit-a"
      assert length(decoded["observations"]) == 2
      assert decoded["other_subject_observations"] == []
    end

    test "write_record returns nil on an unwritable destination and never raises" do
      verdict = PostMergeWatch.evaluate(merge(), [obs(101, :red)], ["suite"])

      assert PostMergeWatch.write_record("/nonexistent-dir-xyz/audit", verdict) == nil
    end
  end
end
