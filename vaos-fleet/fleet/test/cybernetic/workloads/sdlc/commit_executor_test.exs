defmodule Cybernetic.Workloads.SDLC.CommitExecutorTest do
  @moduledoc """
  UNI-073v commit executor: verified patch + fresh
  approved commit_local receipt + hygiene pass →
  local branch commit with hash read-back; every
  other shape refuses fail-closed and leaves the
  checkout untouched.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify}
  alias Cybernetic.Workloads.SDLC.CommitExecutor

  @now DateTime.to_unix(~U[2026-12-16 23:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  defp envelope do
    env = %{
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
      "signed_at" => "2026-12-16T04:07:06Z"
    }

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp receipt(action \\ "commit_local", now \\ @now) do
    {_verdict, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => action, "repo" => "recastroom-studio"},
        @keys,
        now
      )

    receipt
  end

  defp git!(args, cd) do
    {out, 0} =
      System.cmd("git", ["-c", "user.name=T", "-c", "user.email=t@localhost"] ++ args,
        cd: cd,
        stderr_to_stdout: true
      )

    String.trim(out)
  end

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "vaos-executor-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    git!(["init", "-b", "main"], dir)
    File.write!(Path.join(dir, "guard.py"), "MARKERS = []\n")
    git!(["add", "."], dir)
    git!(["commit", "-m", "base"], dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir, base: git!(["rev-parse", "HEAD"], dir)}
  end

  @patch """
  diff --git a/guard.py b/guard.py
  --- a/guard.py
  +++ b/guard.py
  @@ -1 +1 @@
  -MARKERS = []
  +MARKERS = ["/home/"]
  """

  defp opts(dir, overrides \\ %{}) do
    Map.merge(
      %{
        checkout_path: dir,
        patch: @patch,
        item_id: 13,
        files_changed: ["guard.py"],
        receipt: receipt(),
        gate_status: :verified,
        hygiene_verdict: :pass,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600,
        now: @now
      },
      overrides
    )
  end

  test "verified + fresh approved receipt + hygiene pass commits on branch, read back",
       %{dir: dir, base: base} do
    assert {:ok, %{branch: branch, commit: commit, base: ^base, files: ["guard.py"]}} =
             CommitExecutor.execute(opts(dir))

    assert branch =~ "vaos/promote-13-"
    # Base branch restored, promotion branch carries the commit.
    assert git!(["symbolic-ref", "--short", "HEAD"], dir) == "main"
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["rev-parse", branch], dir) == commit
    assert git!(["show", branch <> ":guard.py"], dir) =~ "/home/"
    assert git!(["status", "--porcelain"], dir) == ""
  end

  test "hygiene human_required refuses, checkout untouched", %{dir: dir, base: base} do
    assert {:error, :hygiene_not_pass} =
             CommitExecutor.execute(opts(dir, %{hygiene_verdict: :human_required}))

    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "stale receipt refuses", %{dir: dir} do
    stale = receipt("commit_local", @now - 7200)
    assert {:error, :receipt_stale} = CommitExecutor.execute(opts(dir, %{receipt: stale}))
  end

  test "unknown action receipt refuses", %{dir: dir} do
    unknown = receipt("deploy_everything")
    assert {:error, :unknown_action} = CommitExecutor.execute(opts(dir, %{receipt: unknown}))
  end

  test "missing receipt and unverified gate refuse", %{dir: dir} do
    assert {:error, :receipt_missing} = CommitExecutor.execute(opts(dir, %{receipt: nil}))

    assert {:error, :gate_not_verified} =
             CommitExecutor.execute(opts(dir, %{gate_status: :human_required}))
  end

  test "dirty checkout refuses untouched", %{dir: dir} do
    File.write!(Path.join(dir, "guard.py"), "dirty\n")
    assert {:error, :checkout_not_clean} = CommitExecutor.execute(opts(dir))
    assert File.read!(Path.join(dir, "guard.py")) == "dirty\n"
  end

  test "duplicate promotion branch refuses", %{dir: dir} do
    assert {:ok, _} = CommitExecutor.execute(opts(dir))
    assert {:error, :branch_exists} = CommitExecutor.execute(opts(dir))
  end

  test "checkout with remote or driver config refuses (fence)", %{dir: dir} do
    git!(["remote", "add", "origin", "https://example.invalid/x.git"], dir)
    assert {:error, :checkout_not_clean} = CommitExecutor.execute(opts(dir))
    git!(["remote", "remove", "origin"], dir)
    git!(["config", "filter.evil.clean", "touch /tmp/pwned"], dir)
    assert {:error, :checkout_not_clean} = CommitExecutor.execute(opts(dir))
  end

  test "integrated execute_promotion audits intent + promoted with commit", %{dir: dir} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-audit-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    promotion = %{status: :auto_promotable, receipt: receipt()}
    evidence = %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}}
    mandate = %{item_id: 13}
    artifact = %{patch: @patch}

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    # Receipt decided_at is @now (2026-12-16 23:00Z); executor
    # freshness uses wall clock, so re-decide at wall now.
    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    promotion = %{promotion | receipt: fresh}

    result =
      Cybernetic.Workloads.SDLC.execute_promotion(promotion, evidence, mandate, artifact, ctx)

    assert result.status == :auto_promoted
    assert is_binary(result.commit)
    assert is_integer(result.audit_seq)
    assert git!(["rev-parse", result.branch], dir) == result.commit

    entries = Cybernetic.Audit.Log.entries_between()
    types = Enum.map(entries, & &1["type"])
    assert "s1_patch_promotion_intent" in types
    assert "s1_patch_promoted" in types
    promoted = Enum.find(entries, &(&1["type"] == "s1_patch_promoted"))
    assert promoted["payload"]["commit"] == result.commit
    assert promoted["seq"] == result.audit_seq
  end

  test "audit provenance: forged receipt refuses, chained receipt commits", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-prov-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    forged = Map.put(receipt(), "audit_seq", 999_999)

    assert {:error, :receipt_provenance} =
             CommitExecutor.execute(
               opts(dir, %{receipt: forged, require_audit_provenance: true})
             )

    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""

    # A matching payload under the wrong entry type is
    # not provenance.
    wrong_type = receipt()

    {:ok, wrong_seq} =
      Cybernetic.Audit.Log.record_sync(
        :s1_patch_promoted,
        Map.merge(wrong_type, %{
          "source" => "unix_socket",
          "method" => "hmac_sha256",
          "actor" => "local_operator",
          "envelope_verification" => "fleet_control_cli_local"
        })
      )

    assert {:error, :receipt_provenance} =
             CommitExecutor.execute(
               opts(dir, %{
                 receipt: Map.put(wrong_type, "audit_seq", wrong_seq),
                 require_audit_provenance: true
               })
             )

    genuine = receipt()

    {:ok, seq} =
      Cybernetic.Audit.Log.record_sync(
        :envelope_policy_decision,
        Map.merge(genuine, %{
          "source" => "unix_socket",
          "method" => "hmac_sha256",
          "actor" => "local_operator",
          "envelope_verification" => "fleet_control_cli_local"
        })
      )
    chained = Map.put(genuine, "audit_seq", seq)

    assert {:ok, %{branch: branch, commit: commit}} =
             CommitExecutor.execute(
               opts(dir, %{receipt: chained, require_audit_provenance: true})
             )

    assert git!(["rev-parse", branch], dir) == commit
  end

  test "final audit failure rolls back promotion commit", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-final-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    promotion = %{status: :auto_promotable, receipt: fresh}
    evidence = %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}}
    mandate = %{item_id: 13}
    artifact = %{patch: @patch}
    test_pid = self()

    recorder = fn
      :s1_patch_promotion_intent, payload ->
        send(test_pid, {:intent, payload})
        Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, payload)

      :s1_patch_promoted, _payload ->
        {:error, :audit_down}
    end

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion_audit_recorder: recorder,
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    result =
      Cybernetic.Workloads.SDLC.execute_promotion(promotion, evidence, mandate, artifact, ctx)

    assert result.status == :promotion_audit_failed_rolled_back
    assert_received {:intent, intent}
    assert intent.branch == result.branch
    assert intent.patch_sha256 ==
             :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower)

    assert git!(["branch", "--list", "vaos/*"], dir) == ""
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["status", "--porcelain"], dir) == ""
  end

  test "audit unavailable after commit preserves branch unresolved", %{dir: dir} do
    assert Process.whereis(Cybernetic.Audit.Log) == nil

    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    recorder = fn
      :s1_patch_promotion_intent, _payload -> {:ok, 1}
      :s1_patch_promoted, _payload -> {:error, :timeout_may_have_landed}
    end

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion_audit_recorder: recorder,
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    # Reconciliation gates when chain unavailable, so
    # execute_promotion will not even start; branch
    # preservation is proven by no commit created and
    # recovery-failed status.
    result =
      Cybernetic.Workloads.SDLC.execute_promotion(
        %{status: :auto_promotable, receipt: fresh},
        %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}},
        %{item_id: 13},
        %{patch: @patch},
        ctx
      )

    assert result.status == :promotion_recovery_failed
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "ambiguous audit timeout that landed does not roll back", %{dir: dir} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-timeout-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    recorder = fn
      :s1_patch_promotion_intent, payload ->
        Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, payload)

      :s1_patch_promoted, payload ->
        {:ok, _seq} = Cybernetic.Audit.Log.record_sync(:s1_patch_promoted, payload)
        {:error, :timeout_may_have_landed}
    end

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion_audit_recorder: recorder,
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    result =
      Cybernetic.Workloads.SDLC.execute_promotion(
        %{status: :auto_promotable, receipt: fresh},
        %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}},
        %{item_id: 13},
        %{patch: @patch},
        ctx
      )

    assert result.status == :auto_promoted
    assert result.audit_recovered == true
    assert git!(["rev-parse", result.branch], dir) == result.commit
  end

  test "crash reconciliation resolves intent with landed commit", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-crash-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)

    {:ok, intent_seq} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    # Simulate death after commit, before final audit.
    assert {:ok, %{branch: ^branch, commit: commit, base: ^base}} =
             CommitExecutor.execute(opts(dir))

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    config = %{checkout_path: dir}
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, config)
    assert {:ok, 0} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, config)

    promoted =
      Enum.find(
        Cybernetic.Audit.Log.entries_between(),
        &(&1["type"] == "s1_patch_promoted")
      )

    assert promoted["payload"]["commit"] == commit
    assert promoted["payload"]["intent_seq"] == intent_seq
    assert promoted["payload"]["recovered"] == true
    assert git!(["rev-parse", branch], dir) == commit
  end

  test "unreconciled intent gates new promotion; pre-existing branch not promoted",
       %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-gate-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    # Pre-existing branch with a foreign commit, plus an
    # intent naming it: recovery must refuse identity,
    # and the new promotion must not execute.
    branch = CommitExecutor.promotion_branch(13, @patch)
    git!(["checkout", "-b", branch], dir)
    File.write!(Path.join(dir, "guard.py"), "foreign\n")
    git!(["add", "."], dir)
    git!(["commit", "-m", "foreign"], dir)
    git!(["checkout", "main"], dir)

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    result =
      Cybernetic.Workloads.SDLC.execute_promotion(
        %{status: :auto_promotable, receipt: fresh},
        %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}},
        %{item_id: 13},
        %{patch: @patch},
        ctx
      )

    assert result.status == :promotion_recovery_failed
    assert git!(["rev-parse", "HEAD"], dir) == base

    refute Enum.any?(
             Cybernetic.Audit.Log.entries_between(),
             &(&1["type"] == "s1_patch_promoted")
           )
  end

  test "reconciliation scoped to checkout and exact intent seq", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-scope-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)
    patch_hash = :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower)

    intent = fn checkout ->
      {:ok, seq} =
        Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
          node_id: "sdlc/recastroom-studio",
          item_id: 13,
          branch: branch,
          base: base,
          checkout_path: checkout,
          repo: "recastroom-studio",
          patch_sha256: patch_hash,
          files: ["guard.py"],
          promotion_decision_id: receipt()["decision_id"],
          promotion_envelope_hash: envelope()["full_coverage_hash"]
        })

      seq
    end

    # Intent for another checkout: reconciling this
    # checkout must not resolve it as absent.
    other_seq = intent.("/some/other/checkout")
    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:ok, 0} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})

    # Repeated attempt same branch+decision: first
    # intent resolved absent, second still reconciles.
    first = intent.(dir)
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    second = intent.(dir)
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert {:ok, 0} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})

    reconciled =
      Cybernetic.Audit.Log.entries_between()
      |> Enum.filter(&(&1["type"] == "s1_patch_promotion_reconciled"))
      |> Enum.map(& &1["payload"]["intent_seq"])

    assert Enum.sort(reconciled) == Enum.sort([first, second])
    refute other_seq in reconciled
  end

  test "rollback-failed intent stays unresolved until reconciled", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-rbfail-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)

    {:ok, intent_seq} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_failed, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        intent_seq: intent_seq,
        checkout_path: dir,
        repo: "recastroom-studio",
        reason: "{:promotion_failed_rollback_failed, :x, :y}",
        unresolved: true,
        promotion_decision_id: receipt()["decision_id"]
      })

    # Surviving promotion commit from the failed rollback.
    assert {:ok, %{branch: ^branch, commit: commit}} = CommitExecutor.execute(opts(dir))

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert {:ok, 0} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})

    promoted =
      Enum.find(Cybernetic.Audit.Log.entries_between(), &(&1["type"] == "s1_patch_promoted"))

    assert promoted["payload"]["commit"] == commit
    assert promoted["payload"]["intent_seq"] == intent_seq
  end

  test "absent branch with ignored residue stays unresolved", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-residue-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    File.write!(Path.join(dir, ".gitignore"), "new.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)
    File.write!(Path.join(dir, "new.txt"), "residue\n")
    branch = CommitExecutor.promotion_branch(13, @patch)

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["new.txt"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:error, _} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})

    refute Enum.any?(
             Cybernetic.Audit.Log.entries_between(),
             &(&1["type"] == "s1_patch_promotion_reconciled")
           )

    File.rm!(Path.join(dir, "new.txt"))
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    _ = base
  end

  test "empty branch with ignored residue stays unresolved", %{dir: dir, base: _base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-empty-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    File.write!(Path.join(dir, ".gitignore"), "new.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)
    branch = CommitExecutor.promotion_branch(13, @patch)
    git!(["branch", branch], dir)
    File.write!(Path.join(dir, "new.txt"), "residue\n")

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["new.txt"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:error, _} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert git!(["branch", "--list", branch], dir) != ""

    File.rm!(Path.join(dir, "new.txt"))
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert git!(["branch", "--list", branch], dir) == ""
  end

  test "empty branch at later HEAD not deleted by recovery", %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-later-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)
    File.write!(Path.join(dir, "other.txt"), "later\n")
    git!(["add", "."], dir)
    git!(["commit", "-m", "later"], dir)
    git!(["branch", branch], dir)

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:error, _} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert git!(["branch", "--list", branch], dir) != ""
  end

  test "crash with HEAD on promotion commit reconciles and restores base",
       %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-head-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)

    {:ok, intent_seq} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    assert {:ok, %{branch: ^branch, commit: commit}} = CommitExecutor.execute(opts(dir))
    git!(["checkout", branch], dir)
    assert git!(["rev-parse", "HEAD"], dir) == commit

    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert git!(["symbolic-ref", "--short", "HEAD"], dir) == "main"
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["rev-parse", branch], dir) == commit

    promoted =
      Enum.find(Cybernetic.Audit.Log.entries_between(), &(&1["type"] == "s1_patch_promoted"))

    assert promoted["payload"]["intent_seq"] == intent_seq
    assert promoted["payload"]["commit"] == commit
  end

  test "crash after branch creation with HEAD on empty branch reconciles",
       %{dir: dir, base: base} do
    audit_dir =
      Path.join(System.tmp_dir!(), "vaos-exec-branch-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}")

    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Cybernetic.Audit.Log.start_link(dir: audit_dir)
    on_exit(fn -> if Process.alive?(log_pid), do: GenServer.stop(log_pid) end)
    on_exit(fn -> File.rm_rf!(audit_dir) end)

    branch = CommitExecutor.promotion_branch(13, @patch)

    {:ok, _} =
      Cybernetic.Audit.Log.record_sync(:s1_patch_promotion_intent, %{
        node_id: "sdlc/recastroom-studio",
        item_id: 13,
        branch: branch,
        base: base,
        base_branch: "main",
        checkout_path: dir,
        repo: "recastroom-studio",
        patch_sha256: :crypto.hash(:sha256, @patch) |> Base.encode16(case: :lower),
        files: ["guard.py"],
        promotion_decision_id: receipt()["decision_id"],
        promotion_envelope_hash: envelope()["full_coverage_hash"]
      })

    git!(["checkout", "-b", branch], dir)
    ctx = %{config: %{node_id: "sdlc/recastroom-studio"}}
    assert {:ok, 1} = Cybernetic.Workloads.SDLC.reconcile_promotion_intents(ctx, %{checkout_path: dir})
    assert git!(["symbolic-ref", "--short", "HEAD"], dir) == "main"
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", branch], dir) == ""
  end

  test "pre-existing ignored declared file refuses before mutation", %{dir: dir, base: _base} do
    File.write!(Path.join(dir, ".gitignore"), "notes.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)
    File.write!(Path.join(dir, "notes.txt"), "original\n")

    patch = """
    diff --git a/notes.txt b/notes.txt
    --- a/notes.txt
    +++ b/notes.txt
    @@ -1 +1 @@
    -original
    +altered
    """

    assert {:error, :untracked_declared_file} =
             CommitExecutor.execute(opts(dir, %{patch: patch, files_changed: ["notes.txt"]}))

    assert File.read!(Path.join(dir, "notes.txt")) == "original\n"
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "audit log down: promotion does not execute, no commit", %{dir: dir, base: base} do
    # No Audit.Log running in this test process tree.
    assert Process.whereis(Cybernetic.Audit.Log) == nil

    {_v, fresh} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => "recastroom-studio"},
        @keys,
        System.os_time(:second)
      )

    promotion = %{status: :auto_promotable, receipt: fresh}
    evidence = %{status: :verified, files_changed: ["guard.py"], gates: %{hygiene: %{verdict: :pass}}}

    ctx = %{
      config: %{node_id: "sdlc/recastroom-studio"},
      promotion: %{
        checkout_path: dir,
        repo: "recastroom-studio",
        envelope_hash: envelope()["full_coverage_hash"],
        max_age_seconds: 3600
      }
    }

    result =
      Cybernetic.Workloads.SDLC.execute_promotion(
        promotion,
        evidence,
        %{item_id: 13},
        %{patch: @patch},
        ctx
      )

    assert result.status == :promotion_recovery_failed
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "rollback removes untracked files the patch created", %{dir: dir} do
    # Failure AFTER apply creates the untracked file:
    # new.txt is gitignored, so staging it fails, and
    # rollback must remove it, delete the branch,
    # restore base, and leave a clean tree.
    File.write!(Path.join(dir, ".gitignore"), "new.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)

    patch = """
    diff --git a/new.txt b/new.txt
    new file mode 100644
    --- /dev/null
    +++ b/new.txt
    @@ -0,0 +1 @@
    +hello
    """

    assert {:error, {:git_failed, _, _}} =
             CommitExecutor.execute(opts(dir, %{patch: patch, files_changed: ["new.txt"]}))

    refute File.exists?(Path.join(dir, "new.txt"))
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["symbolic-ref", "--short", "HEAD"], dir) == "main"
    assert git!(["status", "--porcelain"], dir) == ""
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "concurrent promotions serialize: one commits, other refuses", %{dir: dir} do
    results =
      [Task.async(fn -> CommitExecutor.execute(opts(dir)) end),
       Task.async(fn -> CommitExecutor.execute(opts(dir)) end)]
      |> Enum.map(&Task.await/1)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:error, :branch_exists}, &1)) == 1
    assert git!(["status", "--porcelain"], dir) == ""
    assert git!(["symbolic-ref", "--short", "HEAD"], dir) == "main"
  end

  test "undeclared new file in patch refuses before mutation", %{dir: dir, base: base} do
    patch = @patch <> """
    diff --git a/sneaky.txt b/sneaky.txt
    new file mode 100644
    --- /dev/null
    +++ b/sneaky.txt
    @@ -0,0 +1 @@
    +sneak
    """

    assert {:error, :patch_files_mismatch} = CommitExecutor.execute(opts(dir, %{patch: patch}))
    refute File.exists?(Path.join(dir, "sneaky.txt"))
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["status", "--porcelain"], dir) == ""
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "undeclared tracked path in patch refuses before mutation", %{dir: dir, base: base} do
    File.write!(Path.join(dir, "other.py"), "X = 1\n")
    git!(["add", "."], dir)
    git!(["commit", "-m", "other"], dir)
    base2 = git!(["rev-parse", "HEAD"], dir)

    patch = @patch <> """
    diff --git a/other.py b/other.py
    --- a/other.py
    +++ b/other.py
    @@ -1 +1 @@
    -X = 1
    +X = 2
    """

    assert {:error, :patch_files_mismatch} = CommitExecutor.execute(opts(dir, %{patch: patch}))
    assert git!(["rev-parse", "HEAD"], dir) == base2
    assert File.read!(Path.join(dir, "other.py")) == "X = 1\n"
    assert git!(["status", "--porcelain"], dir) == ""
    _ = base
  end

  test "appended traditional diff section with undeclared path refuses", %{dir: dir, base: base} do
    patch = @patch <> """
    --- /dev/null
    +++ b/sneaky.txt
    @@ -0,0 +1 @@
    +sneak
    """

    assert {:error, :patch_files_mismatch} = CommitExecutor.execute(opts(dir, %{patch: patch}))
    refute File.exists?(Path.join(dir, "sneaky.txt"))
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["status", "--porcelain"], dir) == ""
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "pre-existing ignored file survives failed apply rollback", %{dir: dir} do
    File.write!(Path.join(dir, ".gitignore"), "new.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)
    File.write!(Path.join(dir, "new.txt"), "mine, pre-existing\n")

    patch = """
    diff --git a/new.txt b/new.txt
    new file mode 100644
    --- /dev/null
    +++ b/new.txt
    @@ -0,0 +1 @@
    +hello
    """

    assert {:error, _} =
             CommitExecutor.execute(opts(dir, %{patch: patch, files_changed: ["new.txt"]}))

    assert File.read!(Path.join(dir, "new.txt")) == "mine, pre-existing\n"
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "pre-existing ignored dangling symlink survives failed apply", %{dir: dir} do
    File.write!(Path.join(dir, ".gitignore"), "new.txt\n")
    git!(["add", ".gitignore"], dir)
    git!(["commit", "-m", "ignore"], dir)
    base = git!(["rev-parse", "HEAD"], dir)
    File.ln_s!("/nonexistent-target", Path.join(dir, "new.txt"))

    patch = """
    diff --git a/new.txt b/new.txt
    new file mode 100644
    --- /dev/null
    +++ b/new.txt
    @@ -0,0 +1 @@
    +hello
    """

    assert {:error, _} =
             CommitExecutor.execute(opts(dir, %{patch: patch, files_changed: ["new.txt"]}))

    assert {:ok, "/nonexistent-target"} = File.read_link(Path.join(dir, "new.txt"))
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end

  test "unapplyable patch rolls back branch and tree", %{dir: dir, base: base} do
    bad = String.replace(@patch, "MARKERS = []", "NOPE = []")
    assert {:error, {:git_failed, _, _}} = CommitExecutor.execute(opts(dir, %{patch: bad}))
    assert git!(["rev-parse", "HEAD"], dir) == base
    assert git!(["status", "--porcelain"], dir) == ""
    assert git!(["branch", "--list", "vaos/*"], dir) == ""
  end
end
