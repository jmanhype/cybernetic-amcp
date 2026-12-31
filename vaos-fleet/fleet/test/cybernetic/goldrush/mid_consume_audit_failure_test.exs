defmodule Cybernetic.Goldrush.MidConsumeAuditFailureTest do
  @moduledoc """
  The mid-consume audit-failure test owed before UNI-asy3
  closes (filed by the UNI-hlok closure review, 2026-12-24;
  built by the asy3 closure-review leg, 2026-12-25).

  An audit-chain write failure lands in the middle of the
  standing caller consuming a certified batch: the test sink
  — the one seam inside `WorkCreation.create/4` between an
  item's decision record and its item record — appends the
  second item's outbox line and then kills the audit Log
  process, so the walk dies exactly there.

  Pinned behavior:
  - the walk halts `{:error, :audit_unavailable}`;
  - no partial creation is committed (the second item has a
    decision record and NO item record; the spent fold counts
    only the completed item);
  - the batch stays pending (no completion record);
  - on recovery the standing caller skips the orphan sink
    line WITH a record (`no_chain_item`), re-walks the batch,
    creates the interrupted item exactly once, and hands
    every item to intake exactly once.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.CreationCaller
  alias Cybernetic.Goldrush.ScoringFeed
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Goldrush.WorkCreation
  alias Cybernetic.Trust.DoorbellPolicyFeed
  alias Cybernetic.Trust.EnvelopeVerify
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill
  @now DateTime.to_unix(~U[2026-12-24 12:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "asy3-midconsume-#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(dir)
    audit_dir = Path.join(dir, "audit")
    {:ok, log_pid} = Log.start_link(dir: audit_dir)

    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    :ets.insert(@fence_table, {:loaded, true})

    outbox = Path.join(dir, "outbox.jsonl")
    File.write!(outbox, "")

    on_exit(fn ->
      if pid = Process.whereis(Log), do: GenServer.stop(pid)

      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, :kill_all)
        :ets.delete(@fence_table, {:kill, "goldrush:origination"})
        :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end

      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(audit_dir))
    end)

    {:ok, dir: dir, audit_dir: audit_dir, outbox: outbox, log_pid: log_pid}
  end

  # ---------------------------------------------------------------
  # Fixtures (the creation-caller suite's shapes)
  # ---------------------------------------------------------------

  defp feed_envelope do
    env = %{
      "repos" => [
        %{"path_glob" => "example-repo/**", "actions" => ["read_only", "branch", "commit_local"]}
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

  defp emit_feed!(dir) do
    path = Path.join(dir, "receipt.json")

    assert {:ok, receipt} =
             DoorbellPolicyFeed.emit(feed_envelope(), @keys, "example-repo", path, @now)

    %{
      receipt_path: path,
      envelope_hash: receipt["envelope_hash"],
      fleet_owner: "example-owner"
    }
  end

  defp rule_match!(rule, intensity, window) do
    {:ok, _seq} =
      Log.record_sync(:rule_match, %{
        rule: rule,
        mode: :shadow,
        window: window,
        would_be_signal: %{type: :pain, intensity: intensity}
      })

    :ok
  end

  # One certified feed batch: a burst candidate (cost 2)
  # and a denial candidate (cost 1), in rank order.
  defp certified_batch! do
    state = ScoringFeed.new_state(tick_ms: nil)
    {report, state} = ScoringFeed.run_cycle(state)
    assert report.status == :cursor_established

    rule_match!("burst_traffic", 0.85, %{count: 140, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})

    {report, _state} = ScoringFeed.run_cycle(state)
    assert report.status == :batch_certified
    report.batch_id
  end

  defp payloads(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["payload"])
  end

  defp decisions_for(signal_id) do
    payloads("goldrush_work_creation")
    |> Enum.filter(&(&1["signal_id"] == signal_id))
  end

  # The caller's sink shape (creation_caller.ex sink_fun/2):
  # one JSON line per created item, batch id closed over.
  defp append_line!(outbox, batch_id, item) do
    line =
      Jason.encode!(%{
        item_id: item.item_id,
        signal_id: item.signal_id,
        signal_version: item.signal_version,
        score: item.score,
        cost: item.cost,
        repo: item.repo,
        batch_id: batch_id
      })

    File.write!(outbox, line <> "\n", [:append])
    :ok
  end

  # ---------------------------------------------------------------
  # The test
  # ---------------------------------------------------------------

  test "audit failure mid-consume: halt, no partial creation, exactly-once recovery",
       %{dir: dir, audit_dir: audit_dir, outbox: outbox, log_pid: log_pid} do
    batch_id = certified_batch!()
    policy = emit_feed!(dir)

    # The caller's own signals for this batch, derived
    # exactly as CreationCaller.create_batch/3 derives
    # them — so the hand drive below IS the caller's walk,
    # signal identities and versions included.
    {:ok, ranking} =
      Cybernetic.Goldrush.ScoringReadback.reconstruct(Log.entries_between(), batch_id)

    signals =
      Enum.map(ranking, fn entry ->
        %{
          id: entry.signal_id,
          version: entry.signal_version,
          score: entry.final_score,
          cost: entry.cost,
          repo: "example-repo"
        }
      end)

    assert length(signals) == 2
    assert Enum.map(signals, & &1.cost) |> Enum.sort() == [1, 2]
    [first_signal, second_signal] = signals
    assert first_signal.cost == 2

    # -- Act 1: the failure, injected at the sink seam. The
    # sink's second call appends the second item's line and
    # then kills the audit Log: the walk dies between that
    # item's decision record and its item record.
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    killing_sink = fn item ->
      :ok = append_line!(outbox, batch_id, item)
      call = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
      if call == 2, do: GenServer.stop(log_pid)
      :ok
    end

    context = %{
      ceiling: 50,
      seen: SeenSet.new(),
      policy: policy,
      batch_id: batch_id,
      sink: killing_sink,
      now: @now
    }

    assert {:error, :audit_unavailable} = WorkCreation.create_work(signals, context)
    assert Process.whereis(Log) == nil

    # -- Act 2: the post-failure chain, read after a Log
    # restart on the same audit dir (the daemon-restart
    # shape: the chain on disk is all the state there is).
    {:ok, _pid2} = Log.start_link(dir: audit_dir)

    items = payloads("goldrush_work_item")
    assert length(items) == 1
    assert hd(items)["signal_id"] == first_signal.id
    assert hd(items)["batch_id"] == batch_id

    # Item 2: a decision on the record, no item — attempted,
    # not lost, not created.
    denial_decisions = decisions_for(second_signal.id)
    assert length(denial_decisions) == 1
    assert hd(denial_decisions)["decision"] == "create_decided"
    assert Enum.filter(items, &(&1["signal_id"] == second_signal.id)) == []

    # The spent fold counts the completed item only.
    assert {:ok, probe} = WorkCreation.create_work([], %{context | sink: nil})
    assert probe.spent_before == 2
    assert probe.committed == 2

    # No completion record: the batch is still pending by
    # the caller's own completion rule.
    assert payloads("goldrush_caller_cycle") == []

    # Both sink lines are in the outbox — item 2's line
    # exists with no chain item behind it (the T9 shape).
    assert length(File.read!(outbox) |> String.split("\n", trim: true)) == 2

    # -- Act 3: recovery through the standing caller, a
    # fresh incarnation (latch un-verified, offset folded
    # from the chain).
    assert {:ok, :recorded, _} = SpendReconciled.record_current()

    test_pid = self()

    caller =
      CreationCaller.new_state(
        outbox_path: outbox,
        repo: "example-repo",
        full_repo: "example-owner/example-repo",
        fleet_owner: "example-owner",
        policy: policy,
        enabled: true,
        intake_context: %{},
        intake_fun: fn trigger, _context ->
          send(test_pid, {:intake, trigger})
          {:ok, %{disposition: "deferred_to_backstop"}}
        end,
        now_fun: fn -> @now end,
        tick_ms: nil
      )

    # Cycle 1: drain hands item 1 to intake and SKIPS item
    # 2's orphan line on the record; creation re-walks the
    # batch and creates item 2 exactly once.
    {report, caller} = CreationCaller.run_cycle(caller)
    assert report.drained == 1
    assert report.skipped == 1
    assert %{batch_id: ^batch_id, outcome: "walk_completed", created: 1, failures: 0} = report.creation

    skips = payloads("goldrush_caller_outbox_line_skipped")
    assert length(skips) == 1
    assert hd(skips)["reason"] == "no_chain_item"

    assert_received {:intake, trigger1}
    assert trigger1.item.id == hd(items)["item_id"]
    refute_received {:intake, _}

    # Item 2 now exists exactly once, under a SECOND
    # decision (the orphan stands beside it).
    items = payloads("goldrush_work_item")
    assert length(items) == 2
    assert length(Enum.filter(items, &(&1["signal_id"] == second_signal.id))) == 1
    assert length(decisions_for(second_signal.id)) == 2

    # Cycle 2: item 2's recovery line drains; intake has
    # now seen each item exactly once.
    {report, _caller} = CreationCaller.run_cycle(caller)
    assert report.drained == 1
    assert report.creation == :no_pending_batch

    assert_received {:intake, trigger2}
    assert trigger2.item.id != trigger1.item.id
    refute_received {:intake, _}

    # Spent counted once across the whole episode: the
    # chain-wide total is 2 + 1 = 3, and that total is
    # what the ceiling fold reads here. The era boundary
    # is NOT established on this history — by design:
    # EraBoundary's anchor must be the caller's first
    # creating walk, reconstructed along the
    # committed_before chain from its spent_before, and
    # this batch's earliest decision (the failed drive's
    # first item, committed_before 0) does not continue
    # that chain from the recovery cycle's spent_before
    # (2), so the derivation reports
    # {:ambiguous, :anchor_walk_empty} and Decision 21's
    # prescribed fallback binds: the chain-wide (stricter)
    # figure, never a silent zero.
    split = Cybernetic.Goldrush.EraBoundary.split(Log.entries_between())
    assert split.total_spent == 3
    assert {:ambiguous, %{reason: :anchor_walk_empty}} = split.era

    assert {:ok, probe} = WorkCreation.create_work([], %{context | sink: nil})
    assert probe.spent_before == 3
    assert probe.committed == 3

    cycles =
      payloads("goldrush_caller_cycle")
      |> Enum.filter(&(&1["batch_id"] == batch_id))

    assert [%{"outcome" => "walk_completed", "failures" => 0}] = cycles
  end
end
