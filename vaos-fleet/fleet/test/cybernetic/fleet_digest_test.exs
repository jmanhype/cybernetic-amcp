defmodule Cybernetic.FleetDigestTest do
  @moduledoc """
  Local digest delivery: deterministic, audit-only, manual.
  Fixtures are audit JSONL lines in the packaged shape (seq/ts/
  type/payload; hashes are dummies — the digest does not verify
  the chain and says so).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.FleetDigest

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "fleet_digest_#{suffix}")
    audit = Path.join(root, "audit")
    out = Path.join(root, "digest")
    File.mkdir_p!(audit)
    on_exit(fn -> File.rm_rf(root) end)
    {:ok, audit: audit, out: out, root: root}
  end

  defp write_audit(audit, entries, date \\ "2026-12-10") do
    lines =
      Enum.map(entries, fn
        raw when is_binary(raw) ->
          raw

        {seq, ts, type, payload} ->
          Jason.encode!(%{
            "seq" => seq,
            "ts" => ts,
            "type" => type,
            "payload" => payload,
            "prev_hash" => "x",
            "hash" => "y"
          })
      end)

    File.write!(Path.join(audit, "audit-#{date}.jsonl"), Enum.join(lines, "\n") <> "\n")
  end

  defp disposition(seq, id, kind, disposition, extra \\ %{}) do
    {seq, "2026-12-10T10:00:00Z", "fleet_trigger_disposition",
     Map.merge(
       %{
         "trigger_id" => id,
         "disposition" => disposition,
         "filter_reason" => nil,
         "matched_rule" => nil,
         "matched_rule_version" => nil,
         "rules_version" => 1,
         "category" => kind && ["example-owner/repo", kind],
         "accept_mode" => kind && "observe",
         "effective_mode" => kind && "observe",
         "strength" => nil,
         "seen_state" => nil
       },
       extra
     )}
  end

  defp received(seq, id) do
    {seq, "2026-12-10T10:00:00Z", "fleet_trigger_received",
     %{
       "trigger_id" => id,
       "event_type" => "issues",
       "action" => "discovered",
       "sender" => "example-owner",
       "repo" => "example-owner/repo",
       "item_id" => "issue-1",
       "transport" => "poll_discovery",
       "run_id" => nil
     }}
  end

  defp would(seq, id, kind \\ "coder") do
    disposition(seq, id, kind, "would_accept", %{
      "matched_rule" => "hinted-issue-intake",
      "matched_rule_version" => 1,
      "strength" => "explicit"
    })
  end

  test "empty audit: zeros, no invention, both files", %{audit: audit, out: out} do
    assert {:ok, %{digest: d, markdown: md, json: json}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: out)

    assert Path.basename(md) == "digest-all.md"
    assert File.exists?(json)
    assert d["records_in_window"] == 0
    assert d["corrupt_lines"]["count"] == 0
    assert d["needs_owner_now"]["global_stop"]["standing"] == false
    assert d["activity"]["dispositions"]["count"] == 0
    assert d["activity"]["would_acts"]["rows"] == []
    assert File.read!(md) =~ "## 1. Needs owner now"
    assert Jason.decode!(File.read!(json)) == d
  end

  test "observe would-acts and mixed dispositions reconcile counts to lists",
       %{audit: audit, out: out} do
    write_audit(audit, [
      received(1, "fleet:v1:r:issues:1:v1"),
      would(2, "fleet:v1:r:issues:1:v1"),
      received(3, "fleet:v1:r:issues:2:v1"),
      disposition(4, "fleet:v1:r:issues:2:v1", "triage", "deferred_to_backstop"),
      disposition(5, "fleet:v1:r:issues:3:v1", nil, "ignored_filtered", %{
        "filter_reason" => "sender_not_owner"
      }),
      disposition(6, "fleet:v1:r:issues:4:v1", nil, "duplicate", %{"seen_state" => "attempted"}),
      disposition(7, "fleet:v1:r:issues:5:v1", "reviewer", "ignored_filtered", %{
        "filter_reason" => "category_off",
        "accept_mode" => "off",
        "effective_mode" => nil
      }),
      {8, "2026-12-10T11:00:00Z", "sdlc_cycle",
       %{
         "node_id" => "n1",
         "cycle" => 1,
         "items_new" => 5,
         "eligible" => 0,
         "gated" => 5,
         "admitted" => 0,
         "denied" => 0,
         "dead_lettered" => 0,
         "settlement" => "no_eligible_admissions"
       }},
      {9, "2026-12-10T12:00:00Z", "sdlc_cycle",
       %{
         "node_id" => "n1",
         "cycle" => 2,
         "outcome" => "feed_unavailable",
         "reason" => ["http_status", 403]
       }}
    ])

    assert {:ok, %{digest: d, markdown: md}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: out)

    activity = d["activity"]
    assert activity["dispositions"]["count"] == 5
    assert length(activity["dispositions"]["rows"]) == 5

    assert activity["dispositions"]["by_disposition"]
           |> Enum.map(& &1["count"])
           |> Enum.sum() == 5

    assert activity["dispositions"]["by_category_and_mode"]
           |> Enum.map(& &1["count"])
           |> Enum.sum() == 5

    assert %{"key" => "ignored_filtered", "count" => 2} in activity["dispositions"][
             "by_disposition"
           ]

    assert [row] = activity["would_acts"]["rows"]
    assert row["trigger_id"] == "fleet:v1:r:issues:1:v1"
    assert row["category"] == %{"repo" => "example-owner/repo", "kind" => "coder"}
    assert row["reason"] == "matched rule hinted-issue-intake v1"
    assert activity["cycles"]["totals"]["gated"] == 5
    assert activity["admissions"]["count"] == 0
    assert d["health"]["feed_unavailable_cycles"] == 1
    # Denial/reason detail stays in the audit; only the class label rides.
    assert List.last(activity["cycles"]["rows"])["reason"] == "http_status"
    assert File.read!(md) =~ "example-owner/repo x coder"
    assert File.read!(md) =~ "exact-or-refused (50 per page, max 20 pages"
  end

  test "cycle gate_reasons ride the digest allowlisted; absent stays nil",
       %{audit: audit, out: out} do
    write_audit(audit, [
      {1, "2026-12-10T11:00:00Z", "sdlc_cycle",
       %{
         "node_id" => "n1",
         "cycle" => 1,
         "items_new" => 3,
         "eligible" => 0,
         "gated" => 3,
         "admitted" => 0,
         "denied" => 0,
         "gate_reasons" => [
           %{
             "item_id" => "issue-1",
             "item_version" => "v1",
             "number" => 1,
             "reason" => "disposition_not_positive",
             "disposition" => "ignored_filtered",
             "filter_reason" => "sender_not_owner",
             "seen_state" => nil,
             "category" => nil,
             "accept_mode" => nil,
             "trigger_id" => "fleet:v1:r:issues:1:v1"
           },
           %{
             "item_id" => "issue-2",
             "number" => 2,
             "reason" => "category_not_auto",
             "disposition" => "would_accept",
             "category" => %{"repo" => "example-owner/repo", "kind" => "coder"},
             "accept_mode" => "observe"
           },
           # Unknown reason vocabulary: dropped, not echoed.
           %{"item_id" => "issue-3", "reason" => "invented_reason"},
           # Unknown disposition/mode vocabulary: nilled.
           %{
             "item_id" => "issue-4",
             "reason" => "global_stop",
             "disposition" => "invented",
             "accept_mode" => "invented"
           }
         ]
       }},
      {2, "2026-12-10T12:00:00Z", "sdlc_cycle",
       %{"node_id" => "n1", "cycle" => 2, "items_new" => 0, "gated" => 0}},
      {3, "2026-12-10T13:00:00Z", "sdlc_cycle",
       %{
         "node_id" => "n1",
         "cycle" => 3,
         "items_new" => 60,
         "gated" => 60,
         "gate_reasons" =>
           Enum.map(1..60, fn n ->
             %{
               "item_id" => "issue-#{n}",
               "number" => n,
               "reason" => "prior_disposition_not_revived",
               "disposition" => "would_accept",
               "prior_disposition" => true
             }
           end)
       }}
    ])

    assert {:ok, %{digest: d}} = FleetDigest.generate(audit_dir: audit, digest_dir: out)
    assert [first, second, third] = d["activity"]["cycles"]["rows"]
    assert first["gate_reasons_truncated"] == 0
    assert length(third["gate_reasons"]) == 50
    assert third["gate_reasons_truncated"] == 10
    assert hd(third["gate_reasons"])["prior_disposition"] == true

    assert [
             %{
               "item_id" => "issue-1",
               "reason" => "disposition_not_positive",
               "disposition" => "ignored_filtered",
               "filter_reason" => "sender_not_owner",
               "trigger_id" => "fleet:v1:r:issues:1:v1"
             },
             %{
               "item_id" => "issue-2",
               "reason" => "category_not_auto",
               "category" => %{"repo" => "example-owner/repo", "kind" => "coder"},
               "accept_mode" => "observe"
             },
             %{"item_id" => "issue-4", "disposition" => nil, "accept_mode" => nil}
           ] = first["gate_reasons"]

    assert second["gate_reasons"] == nil
    assert second["gate_reasons_truncated"] == nil
  end

  test "window is UTC inclusive; rerun over same records is byte-identical",
       %{audit: audit, out: out} do
    write_audit(audit, [would(1, "t-in")])

    write_audit(
      audit,
      [
        {2, "2026-12-20T10:00:00Z", "fleet_trigger_disposition",
         %{"trigger_id" => "t-out", "disposition" => "would_accept", "rules_version" => 1}}
      ],
      "2026-12-20"
    )

    opts = [audit_dir: audit, digest_dir: out, from: ~D[2026-12-10], to: ~D[2026-12-10]]
    assert {:ok, first} = FleetDigest.generate(opts)
    assert Path.basename(first.markdown) == "digest-2026-12-10_2026-12-10.md"
    assert first.digest["activity"]["would_acts"]["count"] == 1
    md = File.read!(first.markdown)
    json = File.read!(first.json)
    refute md =~ "generated_at"

    assert {:ok, second} = FleetDigest.generate(opts)
    assert second.markdown == first.markdown
    assert File.read!(second.markdown) == md
    assert File.read!(second.json) == json
    # Atomic write leaves no tmp files behind.
    assert File.ls!(out) |> Enum.sort() ==
             ["digest-2026-12-10_2026-12-10.json", "digest-2026-12-10_2026-12-10.md"]
  end

  test "corrupt lines are quarantined with count and location, never echoed or dropped",
       %{audit: audit, out: out} do
    write_audit(audit, [
      would(1, "t1"),
      ~s({"seq": 2, "ts": "not-a-time", "type": "x", "payload": {}}),
      "this is not json ghp_0123456789abcdefghij0123456789",
      ~s({"seq": "three", "ts": "2026-12-10T10:00:00Z", "type": "x", "payload": {}}),
      ~s({"seq": 5, "ts": 12345, "type": "x", "payload": {}})
    ])

    assert {:ok, %{digest: d, markdown: md, json: json}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: out)

    assert d["corrupt_lines"]["count"] == 4
    assert Enum.map(d["corrupt_lines"]["locations"], & &1["line"]) == [2, 3, 4, 5]
    assert d["activity"]["would_acts"]["count"] == 1
    refute File.read!(md) =~ "ghp_"
    refute File.read!(json) =~ "not json"
    assert File.read!(md) =~ "Corrupt audit lines: 4"
  end

  test "global stop state is as of window end, including records before the window",
       %{audit: audit, out: out} do
    write_audit(
      audit,
      [
        {1, "2026-12-01T09:00:00Z", "fleet_global_stop",
         %{"instruction_ref" => "drill-1", "source" => "owner"}}
      ],
      "2026-12-01"
    )

    write_audit(audit, [
      disposition(2, "t1", nil, "ignored_filtered", %{"filter_reason" => "global_stop"})
    ])

    opts = [audit_dir: audit, digest_dir: out, from: ~D[2026-12-10], to: ~D[2026-12-10]]
    assert {:ok, %{digest: d, markdown: md}} = FleetDigest.generate(opts)
    assert d["needs_owner_now"]["global_stop"]["standing"] == true
    assert d["needs_owner_now"]["global_stop"]["latest_record"]["instruction_ref"] == "drill-1"
    assert File.read!(md) =~ "STANDING"

    write_audit(
      audit,
      [
        {3, "2026-12-11T09:00:00Z", "fleet_global_stop_lifted",
         %{"instruction_ref" => "drill-1", "scope" => "fleet", "source" => "owner"}}
      ],
      "2026-12-11"
    )

    # The lift is after the window: the window digest still stands stopped.
    assert {:ok, %{digest: d2}} = FleetDigest.generate(opts)
    assert d2["needs_owner_now"]["global_stop"]["standing"] == true
    assert {:ok, %{digest: d3}} = FleetDigest.generate(audit_dir: audit, digest_dir: out)
    assert d3["needs_owner_now"]["global_stop"]["standing"] == false
  end

  test "secret scrub: non-allowlisted fields never ride; secret-shaped allowlisted values redact",
       %{audit: audit, out: out} do
    secret = "ghp_0123456789abcdefghij0123456789"

    write_audit(audit, [
      disposition(1, "t1", "coder", "would_accept", %{
        "credential" => secret,
        "body" => "raw issue body #{secret}",
        "gate_state" => %{"known" => false, "detail" => secret},
        "matched_rule" => "hinted-issue-intake",
        "matched_rule_version" => 1
      }),
      disposition(2, "t2", "coder", "unavailable", %{"filter_reason" => "boom #{secret}"}),
      {3, "2026-12-10T11:00:00Z", "s1_task_accepted",
       %{
         "node_id" => "n1",
         "item_id" => "issue-1",
         "item_version" => "v1",
         "kind" => "coder",
         "mandate" => %{"scope" => secret},
         "reservation_id" => "r1",
         "gate_state" => %{
           "known" => true,
           "node_id" => "n1",
           "day" => "2026-12-10",
           "path" => "backstop",
           "coder_task_cap" => 10,
           "coder_tasks_spent" => 0,
           "coder_tasks_reserved" => 1,
           "coder_tasks_remaining" => 9,
           "token_ceiling" => 10_000_000,
           "tokens_spent" => 0,
           "tokens_reserved" => 2_000_000,
           "tokens_remaining" => 8_000_000,
           "budget_id" => secret
         }
       }}
    ])

    assert {:ok, %{digest: d, markdown: md, json: json}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: out)

    refute File.read!(md) =~ secret
    refute File.read!(json) =~ secret
    refute File.read!(json) =~ "raw issue body"
    refute File.read!(json) =~ "\"mandate\":"
    assert File.read!(md) =~ "[redacted: secret-shaped value]"
    # The numeric budget allowlist still lands.
    assert [budget] = d["health"]["last_budget_gate_state_by_node"]
    assert budget["coder_task_cap"] == 10 and budget["tokens_remaining"] == 8_000_000
  end

  test "needs-owner rows: dead letter, gated patch, exhausted unavailable, ladder, budget",
       %{audit: audit, out: out} do
    unavailable =
      for seq <- 1..3 do
        disposition(seq, "t-unavail", "coder", "unavailable", %{
          "filter_reason" => "admission_callback_invalid",
          "effective_mode" => "auto",
          "accept_mode" => "auto"
        })
      end

    write_audit(
      audit,
      unavailable ++
        [
          {4, "2026-12-10T11:00:00Z", "s1_item_dead_lettered",
           %{
             "node_id" => "n1",
             "item_id" => "issue-9",
             "item_version" => "v1",
             "kind" => "coder",
             "attempts" => 3
           }},
          {5, "2026-12-10T11:00:00Z", "s1_patch_gated",
           %{
             "node_id" => "n1",
             "item_id" => "issue-2",
             "item_version" => "v1",
             "status" => "verified",
             "files_changed" => ["a.ex"]
           }},
          {6, "2026-12-10T11:00:00Z", "s1_patch_gated",
           %{
             "node_id" => "n1",
             "item_id" => "issue-3",
             "item_version" => "v1",
             "status" => "rejected"
           }},
          {7, "2026-12-10T11:00:00Z", "algedonic_intervention",
           %{
             "child_id" => "n1",
             "rung" => "suspend",
             "signal" => "spend_runaway",
             "evidence" => %{"x" => 1}
           }},
          {8, "2026-12-10T11:00:00Z", "s1_task_denied",
           %{
             "node_id" => "n1",
             "item_id" => "issue-4",
             "kind" => "coder",
             "denial" => ["budget_gate", "token_ceiling_reached"]
           }}
        ]
    )

    assert {:ok, %{digest: d}} = FleetDigest.generate(audit_dir: audit, digest_dir: out)
    needs = d["needs_owner_now"]
    assert needs["dead_lettered"]["count"] == 1
    assert needs["patches_gated_verified_or_human_required"]["count"] == 1

    assert [%{"trigger_id" => "t-unavail", "unavailable_total" => 3}] =
             needs["unavailable_exhausted_retry"]["rows"]

    assert needs["ladder_suspend_or_retire"]["count"] == 1
    assert needs["budget_gate_closures"] == 1
  end

  test "batch packet: proposed threshold, unknown misclassifications, marks, kill checks",
       %{audit: audit, out: out, root: root} do
    woulds = for n <- 1..5, do: would(n, "t#{n}")
    # One received trigger nobody disposed: a kill-criteria row.
    write_audit(audit, woulds ++ [would(6, "t-triage", "triage"), received(7, "t-lost")])

    opts = [audit_dir: audit, digest_dir: out, mode: :batch_review]
    assert {:ok, %{digest: d, markdown: md}} = FleetDigest.generate(opts)
    assert Path.basename(md) == "batch-review-all.md"
    batch = d["batch_review"]
    assert batch["threshold"] =~ "proposal"
    assert batch["auto_graduation"] =~ "changes no mode"
    coder = Enum.find(batch["categories"], &(&1["category"] =~ "coder"))
    assert coder["would_acts"] == 5
    assert coder["misclassifications"] =~ "unknown"
    assert coder["eligibility_evidence"] =~ "not yet eligible"

    assert [%{"matched_rule" => "hinted-issue-intake", "matched_rule_version" => 1}] =
             coder["rules"]

    kill = batch["kill_criteria_checks"]
    assert kill["triggers_without_disposition"]["count"] == 1
    assert kill["admissions_in_window"]["count"] == 0
    assert kill["would_act_ledger_parity"] =~ "unknown"

    # Operator marks: one real misclassification, one unmatched.
    marks = Path.join(root, "marks.txt")
    File.write!(marks, "# reviewed\nt3\nt-not-a-would-act\n")
    assert {:ok, %{digest: d2}} = FleetDigest.generate(opts ++ [marks_file: marks])
    coder2 = Enum.find(d2["batch_review"]["categories"], &(&1["category"] =~ "coder"))
    assert coder2["misclassifications"] == 1
    assert coder2["eligibility_evidence"] =~ "not eligible"
    assert d2["batch_review"]["unmatched_marks"] == ["t-not-a-would-act"]

    # An empty marks file is the operator asserting zero found.
    File.write!(marks, "# reviewed, none wrong\n")
    assert {:ok, %{digest: d3}} = FleetDigest.generate(opts ++ [marks_file: marks])
    coder3 = Enum.find(d3["batch_review"]["categories"], &(&1["category"] =~ "coder"))
    assert coder3["misclassifications"] == 0
    assert coder3["eligibility_evidence"] =~ "eligible for an owner go-live ruling"
    triage = Enum.find(d3["batch_review"]["categories"], &(&1["category"] =~ "triage"))
    assert triage["eligibility_evidence"] == "below the proposed count"
  end

  test "directory contract fails plainly; daemon boot is not involved",
       %{audit: audit, out: out} do
    assert {:error, message} =
             FleetDigest.generate(audit_dir: audit, digest_dir: "relative/digest")

    assert message =~ "VAOS_FLEET_DIGEST_DIR must name an absolute"
    assert {:error, _} = FleetDigest.generate(audit_dir: audit, digest_dir: "")
    assert {:error, _} = FleetDigest.generate(audit_dir: "priv/audit", digest_dir: out)

    assert {:error, message} =
             FleetDigest.generate(audit_dir: Path.join(audit, "nope"), digest_dir: out)

    assert message =~ "does not exist"

    assert {:error, _} =
             FleetDigest.generate(
               audit_dir: audit,
               digest_dir: out,
               from: ~D[2026-12-11],
               to: ~D[2026-12-10]
             )
  end

  test "CLI: bin/digest arguments, env digest dir, unknown argument raises",
       %{audit: audit, out: out} do
    write_audit(audit, [would(1, "t1")])
    previous_audit = Application.get_env(:cybernetic, :audit_log_dir)
    previous_digest = Application.get_env(:cybernetic, :digest_dir)
    previous_env = System.get_env("VAOS_FLEET_DIGEST_DIR")
    Application.put_env(:cybernetic, :audit_log_dir, audit)
    Application.delete_env(:cybernetic, :digest_dir)
    System.put_env("VAOS_FLEET_DIGEST_DIR", out)

    on_exit(fn ->
      restore_env(:audit_log_dir, previous_audit)
      restore_env(:digest_dir, previous_digest)

      if previous_env,
        do: System.put_env("VAOS_FLEET_DIGEST_DIR", previous_env),
        else: System.delete_env("VAOS_FLEET_DIGEST_DIR")
    end)

    assert ExUnit.CaptureIO.capture_io(fn ->
             assert :ok =
                      FleetDigest.main([
                        "--from",
                        "2026-12-10",
                        "--to",
                        "2026-12-10",
                        "--batch-review"
                      ])
           end) =~ "batch-review-2026-12-10_2026-12-10.md"

    assert_raise RuntimeError, ~r/unknown or incomplete/, fn ->
      FleetDigest.main(["--send-email"])
    end

    assert_raise RuntimeError, ~r/YYYY-MM-DD/, fn -> FleetDigest.main(["--from", "soon"]) end
  end

  test "created digest directory is exactly 0700 under a setgid parent; existing is left as-is",
       %{audit: audit, root: root} do
    import Bitwise
    File.chmod!(root, 0o2770)
    fresh = Path.join(root, "digest")
    assert {:ok, _} = FleetDigest.generate(audit_dir: audit, digest_dir: fresh)
    assert (File.stat!(fresh).mode &&& 0o7777) == 0o700

    existing = Path.join(root, "operator-digest")
    File.mkdir_p!(existing)
    File.chmod!(existing, 0o2770)
    assert {:ok, _} = FleetDigest.generate(audit_dir: audit, digest_dir: existing)
    assert (File.stat!(existing).mode &&& 0o7777) == 0o2770
  end

  defp restore_env(key, nil), do: Application.delete_env(:cybernetic, key)
  defp restore_env(key, value), do: Application.put_env(:cybernetic, key, value)
end
