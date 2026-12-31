defmodule Cybernetic.Trust.EnvelopeMergeExceptionTest do
  @moduledoc """
  Union-test merge-exception amendment (Jay-signed
  2026-12-18, envelope hash df8d24ae…): verifier shape
  validation, the EnvelopePolicy claim-state branch,
  and the MergeException executor core. Fixture key
  only; the exception's scalar pins are the real
  signed values.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify, MergeException}

  @now DateTime.to_unix(~U[2026-12-18 20:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}
  @content_hash "sha256:70b9f1c7a156eb35587a97b3f279796c56d621a586adae737b20eb7f8d35ec5a"
  @parent String.duplicate("a", 40)
  @candidate String.duplicate("b", 40)

  defp exception(overrides \\ %{}) do
    Map.merge(
      %{
        "operation" => "merge",
        "max_merges" => 1,
        "single_use" => true,
        "repo" => "jmanhype/recastroom-studio",
        "repo_path_glob" => "recastroom-studio/**",
        "target_branch" => "main",
        "paths_exactly" => ["tests/test_guard_convergence.py"],
        "file_content_sha256" => @content_hash,
        "file_bytes" => 3961,
        "file_lines" => 119,
        "conditions" => ["exactly one added file", "bytes hash to the pin"],
        "purpose" => "land the convergence test (jhbb proof)",
        "authorization_source" => "Jay tap 2026-12-18",
        "covered_operations" => [
          "create_tree: candidate tree = parent tree plus the one added file",
          "create_commit: exactly one candidate commit, sole parent pinned",
          "update_ref: one git push --force-with-lease=refs/heads/main:<pinned parent>",
          "read-back: fetch main and verify before consumed is finalized"
        ],
        "claim_protocol" => "atomic claimed record in the audit chain first",
        "parent_binding" => "parent pinned at claim time; stale refuses",
        "execution_boundary_checks" => ["actual tree diff", "file bytes hash"]
      },
      overrides
    )
  end

  defp envelope(overrides \\ %{}, exception_overrides \\ nil) do
    env =
      Map.merge(
        %{
          "repos" => [
            %{
              "path_glob" => "recastroom-studio/**",
              "actions" => ["read_only", "branch", "commit_local"]
            }
          ],
          "spend" => %{"currency" => "USD", "total_cap" => 0, "per_item_cap" => 0},
          "external" => %{"domains" => [], "enabled" => false},
          "denied_actions" => ["push", "merge", "external", "spend"],
          "expiry_review_date" => "2027-01-25",
          "signature_alg" => "hmac-sha256",
          "key_id" => "anchor-2026-12",
          "signer" => "Jay Guthrie",
          "signed_at" => "2026-12-18T19:28:05Z"
        },
        overrides
      )

    env =
      if exception_overrides == :absent,
        do: env,
        else: Map.put(env, "merge_exception", exception(exception_overrides || %{}))

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  # Recompute the coverage hash and fixture signature
  # after a post-hoc field change, so the envelope
  # reaches the check under test instead of failing
  # the hash check first.
  defp resign(env) do
    env = Map.drop(env, ["signature", "full_coverage_hash"])
    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp merge_request(overrides \\ %{}) do
    Map.merge(
      %{
        "action" => "merge",
        "repo" => "recastroom-studio",
        "target_branch" => "main",
        "path" => "tests/test_guard_convergence.py",
        "file_content_sha256" => @content_hash
      },
      overrides
    )
  end

  defp claim_entry(type, hash) do
    %{"type" => type, "payload" => %{"envelope_hash" => hash}}
  end

  describe "EnvelopeVerify merge_exception validation" do
    test "envelope without the exception verifies as before (485ec425 behavior)" do
      assert :ok = EnvelopeVerify.verify(envelope(%{}, :absent), @keys, @now)
    end

    test "envelope with the exact exception verifies" do
      assert :ok = EnvelopeVerify.verify(envelope(), @keys, @now)
    end

    test "deviations refuse as merge_exception_malformed" do
      for overrides <- [
            %{"max_merges" => 2},
            %{"single_use" => false},
            %{"operation" => "push"},
            %{"repo" => "jmanhype/other"},
            %{"target_branch" => "dev"},
            %{"paths_exactly" => ["tests/other.py"]},
            %{"paths_exactly" => ["tests/test_guard_convergence.py", "src/x.py"]},
            %{"file_content_sha256" => "sha256:" <> String.duplicate("0", 64)},
            %{"file_bytes" => 3962},
            %{"file_lines" => 118},
            %{"repo_path_glob" => "not-granted/**"},
            %{"covered_operations" => ["create_tree", "create_commit", "read-back"]},
            %{
              "covered_operations" => [
                "create_tree x",
                "create_commit x",
                "update_ref via REST",
                "read-back x"
              ]
            },
            %{"conditions" => []},
            %{"claim_protocol" => ""},
            %{"unknown_key" => "surprise"}
          ] do
        assert {:error, :merge_exception_malformed} =
                 EnvelopeVerify.verify(envelope(%{}, overrides), @keys, @now),
               "expected refusal for #{inspect(overrides)}"
      end
    end

    test "glob pinned in code: another granted glob still refuses (Codex round-1 fix)" do
      env =
        envelope(
          %{
            "repos" => [
              %{
                "path_glob" => "recastroom-studio/**",
                "actions" => ["read_only", "branch", "commit_local"]
              },
              %{"path_glob" => "cybernetic-amcp/**", "actions" => ["read_only"]}
            ]
          },
          %{"repo_path_glob" => "cybernetic-amcp/**"}
        )

      assert {:error, :merge_exception_malformed} = EnvelopeVerify.verify(env, @keys, @now)
    end

    test "covered operations: one stuffed string cannot carry two operations" do
      stuffed = %{
        "covered_operations" => [
          "create_tree create_commit update_ref read-back --force-with-lease=refs/heads/main:",
          "create_commit again",
          "update_ref again",
          "read-back again"
        ]
      }

      assert {:error, :merge_exception_malformed} =
               EnvelopeVerify.verify(envelope(%{}, stuffed), @keys, @now)
    end

    test "non-map exception refuses" do
      env =
        envelope()
        |> Map.put("merge_exception", "merge please")
        |> resign()

      assert {:error, :merge_exception_malformed} = EnvelopeVerify.verify(env, @keys, @now)
    end
  end

  describe "EnvelopePolicy merge-exception branch" do
    test "exact match with clean audit state approves; receipt validates" do
      env = envelope()

      assert {:approved, receipt} =
               EnvelopePolicy.decide(env, merge_request(), @keys, @now, audit_state: {:ok, []})

      assert receipt["reasons"] == []
      assert receipt["action"] == "merge"
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end

    test "decide/4 (no audit state) refuses the merge" do
      assert {:refused, receipt} = EnvelopePolicy.decide(envelope(), merge_request(), @keys, @now)
      assert receipt["reasons"] == ["merge_exception_audit_state_missing"]
    end

    test "non-keyword opts refuses the merge instead of raising (Codex round-1 fix)" do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(envelope(), merge_request(), @keys, @now, [:bogus])

      assert receipt["reasons"] == ["merge_exception_audit_uncertain"]
    end

    test "uncertain audit state refuses" do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(envelope(), merge_request(), @keys, @now,
                 audit_state: :uncertain
               )

      assert receipt["reasons"] == ["merge_exception_audit_uncertain"]
    end

    test "any claim record for this envelope hash refuses" do
      env = envelope()
      hash = env["full_coverage_hash"]

      for {type, reason} <- [
            {"merge_exception_claimed", "merge_exception_already_claimed"},
            {"merge_exception_consumed", "merge_exception_consumed"},
            {"merge_exception_claim_orphaned", "merge_exception_claim_orphaned"}
          ] do
        assert {:refused, receipt} =
                 EnvelopePolicy.decide(env, merge_request(), @keys, @now,
                   audit_state: {:ok, [claim_entry(type, hash)]}
                 ),
               "expected #{reason}"

        assert receipt["reasons"] == [reason]
      end
    end

    test "claim records for a different envelope hash do not block" do
      env = envelope()
      other = "sha256:" <> String.duplicate("0", 64)

      entries = [
        claim_entry("merge_exception_claimed", other),
        claim_entry("merge_exception_consumed", other)
      ]

      assert {:approved, _receipt} =
               EnvelopePolicy.decide(env, merge_request(), @keys, @now,
                 audit_state: {:ok, entries}
               )
    end

    test "field mismatches refuse with their own reasons" do
      env = envelope()

      for {overrides, reason} <- [
            {%{"repo" => "cybernetic-amcp"}, "merge_exception_repo_mismatch"},
            {%{"target_branch" => "dev"}, "merge_exception_branch_mismatch"},
            {%{"path" => "tests/other.py"}, "merge_exception_path_mismatch"},
            {%{"file_content_sha256" => "sha256:" <> String.duplicate("1", 64)},
             "merge_exception_content_hash_mismatch"}
          ] do
        assert {:refused, receipt} =
                 EnvelopePolicy.decide(env, merge_request(overrides), @keys, @now,
                   audit_state: {:ok, []}
                 ),
               "expected #{reason} for #{inspect(overrides)}"

        assert reason in receipt["reasons"]
      end
    end

    test "envelope without the exception still denies merge outright" do
      env = envelope(%{}, :absent)

      assert {:refused, receipt} =
               EnvelopePolicy.decide(env, merge_request(), @keys, @now, audit_state: {:ok, []})

      assert receipt["reasons"] == ["denied_action:merge"]
    end

    test "other denied actions still refuse under an exception envelope" do
      env = envelope()

      for action <- ~w(push external spend) do
        assert {:refused, receipt} =
                 EnvelopePolicy.decide(env, %{"action" => action}, @keys, @now,
                   audit_state: {:ok, []}
                 )

        assert receipt["reasons"] == ["denied_action:#{action}"]
      end
    end

    test "malformed exception envelope refuses without crashing" do
      env = envelope(%{}, %{"paths_exactly" => "not-a-list", "repo_path_glob" => 42})

      assert {:refused, receipt} =
               EnvelopePolicy.decide(env, merge_request(), @keys, @now, audit_state: {:ok, []})

      assert "merge_exception_repo_mismatch" in receipt["reasons"]
      assert Enum.any?(receipt["reasons"], &String.starts_with?(&1, "envelope_unverified:"))
    end
  end

  describe "MergeException executor core" do
    test "claim payload pins parent and content hash" do
      hash = "sha256:" <> String.duplicate("c", 64)

      assert {:ok, payload} = MergeException.claim_payload(hash, @parent, @now)
      assert payload["parent_sha"] == @parent
      assert payload["file_content_sha256"] == @content_hash
      assert payload["path"] == "tests/test_guard_convergence.py"

      assert {:error, :malformed_parent_sha} =
               MergeException.claim_payload(hash, "not-a-sha", @now)

      assert {:error, :malformed_envelope_hash} =
               MergeException.claim_payload("nope", @parent, @now)

      assert {:error, :malformed_claimed_at} =
               MergeException.claim_payload(hash, @parent, 99_999_999_999_999)
    end

    test "push command is exactly the lease-bound form" do
      assert {:ok, argv} = MergeException.push_command(@candidate, @parent)

      assert argv == [
               "push",
               "origin",
               "#{@candidate}:refs/heads/main",
               "--force-with-lease=refs/heads/main:#{@parent}"
             ]

      assert {:error, :candidate_is_parent} = MergeException.push_command(@parent, @parent)
      assert {:error, :malformed_candidate_sha} = MergeException.push_command("x", @parent)
    end

    test "candidate diff validation refuses everything but the one addition" do
      good = %{"path" => MergeException.path(), "mode" => "100644", "type" => "blob"}

      assert {:error, :candidate_content_hash} =
               MergeException.validate_candidate_diff(
                 [Map.put(good, "bytes", String.duplicate("x", 3961))],
                 [],
                 []
               )

      assert {:error, :candidate_size} =
               MergeException.validate_candidate_diff(
                 [Map.put(good, "bytes", "short")],
                 [],
                 []
               )

      assert {:error, :candidate_path} =
               MergeException.validate_candidate_diff(
                 [Map.merge(good, %{"path" => "src/x.py", "bytes" => String.duplicate("x", 3961)})],
                 [],
                 []
               )

      assert {:error, :candidate_mode} =
               MergeException.validate_candidate_diff(
                 [Map.merge(good, %{"mode" => "100755", "bytes" => String.duplicate("x", 3961)})],
                 [],
                 []
               )

      assert {:error, :candidate_extra_changes} =
               MergeException.validate_candidate_diff(
                 [Map.put(good, "bytes", String.duplicate("x", 3961))],
                 ["src/y.py"],
                 []
               )

      assert {:error, :candidate_not_single_addition} =
               MergeException.validate_candidate_diff([], [], [])
    end

    test "audit_binding: a lossy middle read refuses (Codex round-2 fix)" do
      info = %{entries: 5, head_seq: 5, head_hash: "h5"}
      full = for seq <- 1..5, do: %{"seq" => seq}

      assert MergeException.audit_binding(full, info, info) == :ok

      # The Codex scenario: the claim-bearing middle
      # file read as empty — max seq still 5, both
      # verifications pass, but the read is not the
      # verified chain (count + contiguity break).
      gapped = [%{"seq" => 1}, %{"seq" => 2}, %{"seq" => 5}]
      assert MergeException.audit_binding(gapped, info, info) == :uncertain

      # Count disagreement between the two verifies.
      assert MergeException.audit_binding(full, info, %{info | entries: 6, head_seq: 6}) ==
               :uncertain

      # Head moved between verifies.
      assert MergeException.audit_binding(full, info, %{info | head_hash: "h6"}) == :uncertain

      # Read longer than the verified chain (a claim
      # landing mid-read is not silently included).
      longer = full ++ [%{"seq" => 6}]
      assert MergeException.audit_binding(longer, info, info) == :uncertain

      # Empty chain binds only to an empty read.
      empty = %{entries: 0, head_seq: 0, head_hash: nil}
      assert MergeException.audit_binding([], empty, empty) == :ok
      assert MergeException.audit_binding(full, empty, empty) == :uncertain
    end

    test "reconcile: claim states resolve and never re-arm" do
      hash = "sha256:" <> String.duplicate("c", 64)
      claimed = [claim_entry("merge_exception_claimed", hash)]
      consumed = [claim_entry("merge_exception_consumed", hash)]
      orphaned = [claim_entry("merge_exception_claim_orphaned", hash)]
      on_main = {:ok, %{"head_sha" => @candidate, "file_content_sha256" => @content_hash}}
      not_on_main = {:ok, %{"head_sha" => @parent, "file_content_sha256" => nil}}

      assert MergeException.reconcile([], hash, on_main) == :no_claim
      assert MergeException.reconcile(claimed, hash, :unreachable) == :uncertain
      assert MergeException.reconcile(claimed, hash, on_main) == :consumed
      assert MergeException.reconcile(claimed, hash, not_on_main) == :orphaned
      assert MergeException.reconcile(consumed, hash, :unreachable) == :consumed
      assert MergeException.reconcile(orphaned, hash, on_main) == :already_orphaned
      assert MergeException.reconcile(claimed, "sha256:" <> String.duplicate("0", 64), on_main) ==
               :no_claim
    end

    test "scan: claim-state classification over verified entries" do
      hash = MergeException.signed_envelope_hash()
      claimed = [claim_entry("merge_exception_claimed", hash)]
      consumed = [claim_entry("merge_exception_consumed", hash)]
      orphaned = [claim_entry("merge_exception_claim_orphaned", hash)]

      assert MergeException.scan([], hash) == :unclaimed
      assert MergeException.scan(claimed, hash) == :claimed
      assert MergeException.scan(claimed ++ consumed, hash) == :consumed
      assert MergeException.scan(orphaned, hash) == :orphaned
      assert MergeException.scan(claimed, "sha256:" <> String.duplicate("0", 64)) == :unclaimed
      assert MergeException.scan("junk", hash) == :uncertain
      assert MergeException.claim_record(claimed, hash)["type"] == "merge_exception_claimed"
      assert MergeException.claim_record([], hash) == nil
    end

    test "verified_binding: verification-produced entries bind or refuse" do
      entries = for seq <- 1..3, do: %{"seq" => seq, "hash" => "h#{seq}"}
      info = %{entries: 3, head_seq: 3, head_hash: "h3"}

      assert MergeException.verified_binding(entries, info, info) == :ok
      # Last entry's hash is not the verified head hash.
      forged = List.replace_at(entries, 2, %{"seq" => 3, "hash" => "zz"})
      assert MergeException.verified_binding(forged, info, info) == :uncertain
      # A substituted middle entry breaks contiguity of hashes via head check.
      assert MergeException.verified_binding(Enum.take(entries, 2), info, info) == :uncertain
      assert MergeException.verified_binding(entries, info, %{info | head_hash: "h4"}) == :uncertain
      assert MergeException.verified_binding(entries, info, %{info | entries: 4, head_seq: 4}) == :uncertain
      empty = %{entries: 0, head_seq: 0, head_hash: nil}
      assert MergeException.verified_binding([], empty, empty) == :ok
    end

    test "validate_record: the daemon wire shape is exactly the pinned set" do
      base = %{
        "kind" => "claimed",
        "envelope_hash" => MergeException.signed_envelope_hash(),
        "parent_sha" => @parent,
        "file_content_sha256" => @content_hash,
        "path" => MergeException.path()
      }

      assert MergeException.validate_record(base) == :ok
      assert MergeException.validate_record(%{base | "kind" => "claim_orphaned"}) == :ok

      consumed =
        Map.merge(base, %{
          "kind" => "consumed",
          "candidate_sha" => @candidate,
          "merge_commit_sha" => @candidate
        })

      assert MergeException.validate_record(consumed) == :ok

      assert {:error, :merge_exception_record_shape} =
               MergeException.validate_record(Map.put(base, "extra", "x"))

      assert {:error, :merge_exception_record_shape} =
               MergeException.validate_record(Map.delete(base, "path"))

      assert {:error, :merge_exception_record_shape} =
               MergeException.validate_record(%{base | "kind" => "consumed"})

      assert {:error, :merge_exception_record_envelope} =
               MergeException.validate_record(%{
                 base
                 | "envelope_hash" => "sha256:" <> String.duplicate("0", 64)
               })

      assert {:error, :merge_exception_record_parent} =
               MergeException.validate_record(%{base | "parent_sha" => "nope"})

      assert {:error, :merge_exception_record_content_hash} =
               MergeException.validate_record(%{
                 base
                 | "file_content_sha256" => "sha256:" <> String.duplicate("0", 64)
               })

      assert {:error, :merge_exception_record_commit} =
               MergeException.validate_record(%{consumed | "merge_commit_sha" => @parent})

      assert {:error, :merge_exception_record_commit} =
               MergeException.validate_record(%{consumed | "candidate_sha" => @parent})
    end

    test "file bytes extraction from the real convergence draft matches the pin" do
      draft =
        File.read!(
          Path.expand(
            "~/workspace/vaos-b2-convergence-prep-2026-12-16/ISSUE-DRAFT.md"
          )
        )

      assert {:ok, bytes} = MergeException.file_bytes_from_issue_draft(draft)
      assert byte_size(bytes) == 3961
      assert MergeException.validate_file_bytes(bytes) == :ok
      assert {:error, :draft_block_missing} = MergeException.file_bytes_from_issue_draft("no fence")
      assert {:error, :candidate_size} = MergeException.validate_file_bytes("short")
    end

    test "merge_proven?: ancestry is the claim's pinned parent" do
      assert MergeException.merge_proven?(@candidate, @parent, @parent)
      refute MergeException.merge_proven?(@candidate, @candidate, @parent)
      refute MergeException.merge_proven?(@parent, @parent, @parent)
      refute MergeException.merge_proven?(nil, @parent, @parent)
    end

    test "validate_work_repo_surfaces: any substitution surface refuses (Leg AO)" do
      clean = %{replace_refs: [], grafts: false, shallow: false, alternates: false}
      assert MergeException.validate_work_repo_surfaces(clean) == :ok

      assert {:error, :executor_replace_refs_present} =
               MergeException.validate_work_repo_surfaces(%{
                 clean
                 | replace_refs: ["replace/" <> @parent]
               })

      assert {:error, :executor_grafts_present} =
               MergeException.validate_work_repo_surfaces(%{clean | grafts: true})

      assert {:error, :executor_shallow_present} =
               MergeException.validate_work_repo_surfaces(%{clean | shallow: true})

      assert {:error, :executor_alternates_present} =
               MergeException.validate_work_repo_surfaces(%{clean | alternates: true})

      assert {:error, :executor_repo_fence_malformed} =
               MergeException.validate_work_repo_surfaces(%{replace_refs: []})

      assert {:error, :executor_repo_fence_malformed} =
               MergeException.validate_work_repo_surfaces("junk")
    end

    test "validate_push_url_output: exactly one line, the pinned URL (Leg AO)" do
      url = MergeException.repo_url()
      assert MergeException.validate_push_url_output(url <> "\n") == :ok
      assert MergeException.validate_push_url_output(url) == :ok

      # A second pushurl line (global-config pair) is
      # refused even when the first line is the pin.
      assert {:error, :executor_push_url_mismatch} =
               MergeException.validate_push_url_output(
                 url <> "\nhttps://example.invalid/other.git\n"
               )

      assert {:error, :executor_push_url_mismatch} =
               MergeException.validate_push_url_output("https://example.invalid/other.git\n")

      assert {:error, :executor_push_url_mismatch} =
               MergeException.validate_push_url_output("")

      assert {:error, :executor_push_url_mismatch} =
               MergeException.validate_push_url_output(nil)
    end
  end
end
