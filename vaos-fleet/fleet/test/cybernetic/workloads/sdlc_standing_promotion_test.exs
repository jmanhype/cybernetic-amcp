defmodule Cybernetic.Workloads.SDLCStandingPromotionTest do
  @moduledoc """
  B4 wiring leg, delta cure (Opus seat basis 2,
  2026-12-28): the standing hold, exercised end to end
  through real cycles. A graduated node's verified
  patch auto-promotes and commits in the promotion
  checkout; after an escape is recorded, the same
  shape of cycle is held — the gated audit record
  carries `human_promotion`, `held_by:
  standing_quarantine`, and the retained approved
  receipt's decision id — and no commit lands; after
  re-graduation (incident + the z1ca bar of clean
  cycles), auto-promotion resumes and commits again.
  Harnesses mirror `sdlc_dispatch_test.exs` (cycle +
  fixture repo) and `promotion_gate_test.exs`
  (envelope fixture; fixture key only).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.TestSupport.CycleGate
  alias Cybernetic.Trust.EnvelopeVerify
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/standing-promotion")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_standing_promotion_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({Cybernetic.Intelligence.CRDT.BeliefSet, node_id: "standing-promotion"})

    %{suffix: suffix}
  end

  defp envelope do
    env = %{
      "repos" => [
        %{
          "path_glob" => "cybernetic-amcp/**",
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

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp fixture_repo(suffix) do
    repo = Path.join(System.tmp_dir!(), "sdlc_standing_promotion_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/check_test.sh"), "true\n")
    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    repo
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "sdlc_standing_promotion_patch_#{suffix}")
    {:ok, _} = File.cp_r(repo, copy)

    for {path, content} <- edits do
      full = Path.join(copy, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, content)
    end

    git!(copy, ["add", "-A"])
    {patch, 0} = System.cmd("git", ["diff", "--cached"], cd: copy, stderr_to_stdout: true)
    File.rm_rf(copy)
    patch
  end

  defp coder_item(id) do
    %{
      id: id,
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: ["bug"],
      work: :coder,
      title: "Fix the answer",
      body: "answer.txt must say fixed.",
      reproduction: "grep -q fixed answer.txt",
      acceptance: %{tests: ["true"], commands: ["true"]},
      scope: %{paths: ["answer.txt", "test/"], max_files: nil}
    }
  end

  defp clean_cycle(id) do
    %{
      cycle_id: id,
      admitted: true,
      gate_complete: true,
      hygiene: :pass,
      escapes: 0,
      human_rescues: 0
    }
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  # Every commit reachable from any ref in the checkout:
  # the base commit plus one per landed promotion.
  defp commit_count(checkout) do
    {out, 0} =
      System.cmd("git", ["rev-list", "--all", "--count"], cd: checkout, stderr_to_stdout: true)

    String.trim(out) |> String.to_integer()
  end

  test "quarantine holds a live cycle's promotion; re-graduation restores it", ctx do
    repo = fixture_repo(ctx.suffix)
    checkout = fixture_repo(ctx.suffix <> "co")
    patch = make_patch(repo, [{"answer.txt", "fixed\n"}])
    node_id = "sdlc/standing-promotion-#{ctx.suffix}"
    now = System.os_time(:second)

    {:ok, feed_agent} = Agent.start_link(fn -> [coder_item("issue-1")] end)

    feed = fn ->
      items = Agent.get(feed_agent, & &1)
      {:ok, %{demand: length(items), quota_headroom: 0.9, items: CycleGate.hints(items)}}
    end

    executor = fn _mandate, _job ->
      {:ok, %{patch: patch, files_changed: ["answer.txt"], turns: 1, status: :complete}}
    end

    env = envelope()

    promotion = %{
      envelope: env,
      keys: @keys,
      repo: "cybernetic-amcp/fleet",
      now: now,
      checkout_path: checkout,
      envelope_hash: env["full_coverage_hash"]
    }

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:coder],
      belief_namespace: "standing-promotion-#{ctx.suffix}",
      target: %{
        repo: "test/standing-promotion",
        feed: feed,
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2,
        promotion: promotion
      }
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis(node_id, :workload)

    # Cycle 1, graduated: the verified patch
    # auto-promotes and the commit lands.
    assert commit_count(checkout) == 1
    assert {:ok, _report} = SDLC.run_cycle(workload)
    gated = audit_entries(:s1_patch_gated, node_id)
    assert length(gated) == 1
    assert hd(gated)["payload"]["promotion_status"] == "auto_promoted"
    assert hd(gated)["payload"]["promotion_held_by"] == nil
    assert length(audit_entries(:s1_patch_promoted, node_id)) == 1
    assert commit_count(checkout) == 2

    # The escape lands; the node is quarantined.
    assert {:ok, %{standing: :quarantined}} =
             SDLC.record_standing_event(workload, {:escape, "esc-1"})

    # Cycle 2, quarantined: the envelope still approves
    # (the decision id is on the record), but standing
    # holds the promotion and no commit lands.
    Agent.update(feed_agent, fn _ -> [coder_item("issue-2")] end)
    assert {:ok, _report} = SDLC.run_cycle(workload)
    gated = audit_entries(:s1_patch_gated, node_id)
    assert length(gated) == 2

    held = Enum.find(gated, fn e -> e["payload"]["item_id"] == "issue-2" end)
    assert held["payload"]["promotion_status"] == "human_promotion"
    assert held["payload"]["promotion_held_by"] == "standing_quarantine"
    assert is_binary(held["payload"]["promotion_decision_id"])
    assert length(audit_entries(:s1_patch_promoted, node_id)) == 1
    assert commit_count(checkout) == 2

    # Re-graduation: incident recorded, then the bar.
    assert {:ok, _} = SDLC.record_standing_event(workload, {:incident_recorded, "inc-1"})

    for n <- 1..10 do
      assert {:ok, _} =
               SDLC.record_standing_event(workload, {:cycle, clean_cycle("rc#{n}")})
    end

    assert SDLC.standing(workload).standing == :graduated

    # Cycle 3, re-graduated: auto-promotion resumes and
    # the commit lands.
    Agent.update(feed_agent, fn _ -> [coder_item("issue-3")] end)
    assert {:ok, _report} = SDLC.run_cycle(workload)
    gated = audit_entries(:s1_patch_gated, node_id)
    assert length(gated) == 3

    resumed = Enum.find(gated, fn e -> e["payload"]["item_id"] == "issue-3" end)
    assert resumed["payload"]["promotion_status"] == "auto_promoted"
    assert length(audit_entries(:s1_patch_promoted, node_id)) == 2
    assert commit_count(checkout) == 3

    assert :ok = NodeSupervisor.retire_node(node_id)
  end
end
