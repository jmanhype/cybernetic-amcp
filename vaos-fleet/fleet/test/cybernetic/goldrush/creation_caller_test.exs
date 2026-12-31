defmodule Cybernetic.Goldrush.CreationCallerTest do
  @moduledoc """
  The standing GoldRush creation caller (UNI-asy3
  checklist C1, wiring leg 2026-12-24): certified
  batches in, audited creations out, items handed to
  intake by the same single process — under the
  enablement gate, the spent-verification latch
  (T2), the receipt-feed policy (Decision 19), and
  the serialized drain (T8/T9).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.CreationCaller
  alias Cybernetic.Goldrush.ScoringFeed
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Trust.DoorbellPolicyFeed
  alias Cybernetic.Trust.EnvelopeVerify

  @fence_table :goldrush_widening_kill
  @now DateTime.to_unix(~U[2026-12-24 12:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "asy3-caller-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: Path.join(dir, "audit"))

    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    :ets.insert(@fence_table, {:loaded, true})

    outbox = Path.join(dir, "outbox.jsonl")
    File.write!(outbox, "")

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)

      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, :kill_all)
        :ets.delete(@fence_table, {:kill, "goldrush:origination"})
        :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end

      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(Path.join(dir, "audit")))
    end)

    {:ok, dir: dir, outbox: outbox}
  end

  # ---------------------------------------------------------------
  # Fixtures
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

  # One certified feed batch on the chain: two burst
  # verdicts (one candidate, cost 2) and one denial
  # verdict (one candidate, cost 1).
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

  defp record_reconciled! do
    assert {:ok, :recorded, _} = SpendReconciled.record_current()
    :ok
  end

  defp caller_state(outbox, extra) do
    test_pid = self()

    defaults = [
      outbox_path: outbox,
      repo: "example-repo",
      full_repo: "example-owner/example-repo",
      fleet_owner: "example-owner",
      intake_context: %{},
      intake_fun: fn trigger, _context ->
        send(test_pid, {:intake, trigger})
        {:ok, %{disposition: "deferred_to_backstop"}}
      end,
      now_fun: fn -> @now end,
      tick_ms: nil
    ]

    CreationCaller.new_state(Keyword.merge(defaults, extra))
  end

  defp payloads(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["payload"])
  end

  # ---------------------------------------------------------------
  # The standing cycle: certify -> verify -> create -> drain
  # ---------------------------------------------------------------

  test "an enabled caller creates a certified batch's items and drains them to intake next cycle",
       %{dir: dir, outbox: outbox} do
    batch_id = certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    state = caller_state(outbox, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert report.drained == 0
    assert %{batch_id: ^batch_id, outcome: "walk_completed", created: 2} = report.creation

    # The creations are on the chain, under the batch,
    # with the feed receipt's decision on them.
    items = payloads("goldrush_work_item")
    assert length(items) == 2
    assert Enum.all?(items, &(&1["batch_id"] == batch_id))

    # And in the outbox, in creation order.
    lines = File.read!(outbox) |> String.split("\n", trim: true)
    assert length(lines) == 2
    assert Enum.all?(lines, &String.contains?(&1, batch_id))

    # The next cycle drains them to intake — goldrush
    # namespace triggers, no fabricated issue identity.
    {report, _state} = CreationCaller.run_cycle(state)
    assert report.drained == 2
    assert report.creation == :no_pending_batch

    assert_received {:intake, trigger1}
    assert_received {:intake, _trigger2}
    assert trigger1.transport == "goldrush_caller"
    assert String.starts_with?(trigger1.identity, "goldrush:v1:goldrush-work:")
    assert trigger1.repo == "example-owner/example-repo"
    assert trigger1.sender == "example-owner"
    assert trigger1.number == nil

    cursors = payloads("goldrush_caller_outbox_cursor")
    assert length(cursors) == 2
    assert Enum.all?(cursors, &(&1["disposition"] == "deferred_to_backstop"))
  end

  test "a disabled caller creates nothing and writes nothing", %{dir: _dir, outbox: outbox} do
    batch_id = certified_batch!()
    record_reconciled!()

    state = caller_state(outbox, enabled: false)
    {report, _state} = CreationCaller.run_cycle(state)

    assert report.creation == :disabled
    assert payloads("goldrush_work_item") == []
    assert payloads("goldrush_caller_cycle") == []
    assert File.read!(outbox) == ""
    _ = batch_id
  end

  test "creation halts on a failed spent verification and proceeds once the account verifies",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    policy = emit_feed!(dir)
    state = caller_state(outbox, policy: policy, enabled: true)

    # No reconciled record yet: the T2 check has
    # nothing to check against, so creation halts.
    {report, state} = CreationCaller.run_cycle(state)
    assert {:spent_verification_failed, :no_reconciled_record} = report.creation
    assert payloads("goldrush_work_item") == []

    # The failure is ON THE CHAIN, not only in the
    # log: one record naming the reason (GLM bundle-1
    # H-1 — the moduledoc's "is recorded" claim).
    failures = payloads("goldrush_caller_spent_verification_failed")
    assert length(failures) == 1
    assert hd(failures)["reason"] == "no_reconciled_record"

    # A second failing cycle does not write the same
    # record again (once per reason per incarnation).
    {report, state} = CreationCaller.run_cycle(state)
    assert {:spent_verification_failed, :no_reconciled_record} = report.creation
    assert length(payloads("goldrush_caller_spent_verification_failed")) == 1

    record_reconciled!()

    {report, _state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
    assert length(payloads("goldrush_work_item")) == 2
  end

  test "an enabled caller with no policy refuses the batch as an audited invalid context, once",
       %{outbox: outbox} do
    certified_batch!()
    record_reconciled!()

    state = caller_state(outbox, policy: nil, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "invalid_context"} = report.creation
    assert length(payloads("goldrush_caller_cycle")) == 1
    assert length(payloads("goldrush_work_creation")) >= 1
    assert payloads("goldrush_work_item") == []

    # The same refusal next cycle does not write the
    # same cycle record again.
    {report, _state} = CreationCaller.run_cycle(state)
    assert %{outcome: "invalid_context"} = report.creation
    assert length(payloads("goldrush_caller_cycle")) == 1
  end

  test "a stale policy receipt leaves the batch pending, and a fresh one completes it",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    later = @now + 7200
    state = caller_state(outbox, policy: policy, enabled: true, now_fun: fn -> later end)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "policy_unavailable"} = report.creation
    assert payloads("goldrush_work_item") == []

    # The producer refreshes; the same batch completes.
    assert {:ok, _receipt} =
             DoorbellPolicyFeed.emit(feed_envelope(), @keys, "example-repo", policy.receipt_path, later)

    {report, _state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
  end

  # ---------------------------------------------------------------
  # The drain's own discipline
  # ---------------------------------------------------------------

  test "the drain skips a poison line with a record and holds a partial line for completion",
       %{outbox: outbox} do
    File.write!(outbox, "not json at all\n" <> "{\"item_id\": \"torn")
    state = caller_state(outbox, enabled: false)

    {report, state} = CreationCaller.run_cycle(state)
    assert report.drained == 0
    assert report.skipped == 1

    assert [%{"reason" => "undecodable"}] = payloads("goldrush_caller_outbox_line_skipped")
    refute_received {:intake, _trigger}

    # Completing the torn line makes it a complete
    # line — and the chain holds no such item, so it
    # is refused as unproven, with its own record.
    File.write!(
      outbox,
      "\", \"signal_id\": \"goldrush:y\", \"signal_version\": \"v2\", \"batch_id\": \"feed-1-1-1\"}\n",
      [:append]
    )

    {report, _state} = CreationCaller.run_cycle(state)
    assert report.drained == 0
    assert report.skipped == 1
    refute_received {:intake, _trigger}

    reasons =
      payloads("goldrush_caller_outbox_line_skipped") |> Enum.map(& &1["reason"]) |> Enum.sort()

    assert reasons == ["no_chain_item", "undecodable"]
  end

  test "a well-formed line naming no chain item is refused, and the chain-backed line behind it drains",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    unchained =
      Jason.encode!(%{
        item_id: "goldrush-work:goldrush:ghost@v9",
        signal_id: "goldrush:ghost",
        signal_version: "v9",
        score: 0.1,
        cost: 1,
        repo: "example-repo",
        batch_id: "feed-0-0-0"
      })

    File.write!(outbox, unchained <> "\n")
    state = caller_state(outbox, policy: policy, enabled: true)

    # Cycle 1: the drain refuses the ghost line; the
    # creation phase then writes the real items.
    {report, state} = CreationCaller.run_cycle(state)
    assert report.skipped == 1
    assert %{outcome: "walk_completed", created: 2} = report.creation
    refute_received {:intake, _trigger}

    # Cycle 2: the real items drain.
    {report, _state} = CreationCaller.run_cycle(state)
    assert report.drained == 2
    assert_received {:intake, _trigger}
    assert_received {:intake, _trigger}
  end

  test "a torn tail is terminated by the next sink append and the appended item still drains",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    # A crash left a fragment with no newline.
    File.write!(outbox, "{\"item_id\": \"frag")
    state = caller_state(outbox, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation

    lines = File.read!(outbox) |> String.split("\n", trim: true)
    assert hd(lines) == "{\"item_id\": \"frag"
    assert length(lines) == 3

    {report, _state} = CreationCaller.run_cycle(state)
    assert report.skipped == 1
    assert report.drained == 2
  end

  test "an intake crash on one line is recorded and skipped; the line behind it drains",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    # run_cycle/1 runs in the test process, so self()
    # inside the stub is the test process at call time.
    test_pid = self()

    crashing = fn trigger, _context ->
      if String.contains?(trigger.identity, "burst_traffic") do
        raise "intake blew up on this one"
      else
        send(test_pid, {:intake, trigger})
        {:ok, %{disposition: "deferred_to_backstop"}}
      end
    end

    state = caller_state(outbox, policy: policy, enabled: true, intake_fun: crashing)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation

    {report, _state} = CreationCaller.run_cycle(state)
    assert report.skipped == 1
    assert report.drained == 1
    assert_received {:intake, _trigger}

    assert [failure] = payloads("goldrush_caller_intake_failed")
    assert failure["kind"] == "raised"
    assert failure["error_class"] == "RuntimeError"
  end

  test "a returned intake refusal halts the drain unconsumed under its own reason, recorded once",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    refusing = fn _trigger, _context -> {:error, :fenced} end
    state = caller_state(outbox, policy: policy, enabled: true, intake_fun: refusing)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation

    {report, state} = CreationCaller.run_cycle(state)
    assert report.halted == :intake_error
    assert report.drained == 0
    assert length(payloads("goldrush_caller_intake_failed")) == 1
    assert payloads("goldrush_caller_outbox_cursor") == []

    # Same refusal next cycle: still halted, still one
    # failure record — the latch holds.
    {report, state} = CreationCaller.run_cycle(state)
    assert report.halted == :intake_error
    assert length(payloads("goldrush_caller_intake_failed")) == 1

    # The refusal clears: the same lines drain.
    ok_state = %{state | intake_fun: fn trigger, _context ->
      send(self(), {:intake, trigger})
      {:ok, %{disposition: "deferred_to_backstop"}}
    end}

    {report, _state} = CreationCaller.run_cycle(ok_state)
    assert report.drained == 2
  end

  test "a recorded offset past the end of a shrunk outbox halts under its own reason, recorded once",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)
    state = caller_state(outbox, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
    {report, state} = CreationCaller.run_cycle(state)
    assert report.drained == 2

    # The outbox is replaced by an empty file under
    # the recorded offset.
    File.write!(outbox, "")

    {report, state} = CreationCaller.run_cycle(state)
    assert report.halted == :outbox_shorter_than_cursor
    assert length(payloads("goldrush_caller_drain_halted")) == 1

    {report, _state} = CreationCaller.run_cycle(state)
    assert report.halted == :outbox_shorter_than_cursor
    assert length(payloads("goldrush_caller_drain_halted")) == 1
  end

  # ---------------------------------------------------------------
  # Partway walks stay pending (the completion rule)
  # ---------------------------------------------------------------

  test "a batch with an item already created but no clean walk record is re-walked, not abandoned",
       %{dir: dir, outbox: outbox} do
    batch_id = certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    # The shape a partway walk leaves: the first
    # signal created under the batch (a direct
    # one-signal walk in the caller's place), no
    # caller cycle record at all.
    alias Cybernetic.Goldrush.ScoringReadback
    alias Cybernetic.Goldrush.WorkCreation

    {:ok, ranking} = ScoringReadback.reconstruct(Log.entries_between(), batch_id)
    first = hd(ranking)

    assert {:ok, %{created: [_one]}} =
             WorkCreation.create_work(
               [
                 %{
                   id: first.signal_id,
                   version: first.signal_version,
                   score: first.final_score,
                   cost: first.cost,
                   repo: "example-repo"
                 }
               ],
               %{
                 ceiling: 50,
                 seen: Cybernetic.Workloads.SDLC.SeenSet.new(),
                 policy: policy,
                 batch_id: batch_id,
                 sink: fn _item -> :ok end,
                 now: @now
               }
             )

    state = caller_state(outbox, policy: policy, enabled: true)
    {report, _state} = CreationCaller.run_cycle(state)

    # The re-walk creates only the unreached signal;
    # the chain holds exactly two items, no duplicate.
    assert %{outcome: "walk_completed", created: 1} = report.creation
    items = payloads("goldrush_work_item")
    assert length(items) == 2
    assert items |> Enum.map(& &1["item_id"]) |> Enum.uniq() |> length() == 2
  end

  test "a batch whose sink appends all fail stays pending and completes once the sink works — one state threaded",
       %{dir: dir} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    # The outbox path is a directory: every sink open
    # fails. One state is threaded through all three
    # cycles — a fresh state would hide the completion
    # record's suppression bug the second review round
    # caught (the change latch keyed on outcome alone
    # suppressed the clean record after a failed one).
    broken = Path.join(dir, "outbox-as-dir")
    File.mkdir_p!(broken)
    state = caller_state(broken, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", failures: 2} = report.creation
    assert payloads("goldrush_work_item") == []

    File.rm_rf!(broken)
    File.write!(broken, "")

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2, failures: 0} = report.creation
    assert length(payloads("goldrush_work_item")) == 2

    clean_records =
      Enum.filter(payloads("goldrush_caller_cycle"), fn payload ->
        payload["outcome"] == "walk_completed" and payload["failures"] == 0
      end)

    assert length(clean_records) == 1

    # The third cycle finds nothing pending and
    # writes no new creation decisions — the batch is
    # complete, not re-walked every tick.
    decisions_before = length(payloads("goldrush_work_creation"))
    {report, _state} = CreationCaller.run_cycle(state)
    assert report.creation == :no_pending_batch
    assert length(payloads("goldrush_work_creation")) == decisions_before
  end

  test "a shrunk outbox is a sticky structural halt: creation is blocked while it stands",
       %{dir: dir, outbox: outbox} do
    policy = emit_feed!(dir)

    # Batch 1 through the standing feed, threaded.
    feed = ScoringFeed.new_state(tick_ms: nil)
    {report, feed} = ScoringFeed.run_cycle(feed)
    assert report.status == :cursor_established
    rule_match!("burst_traffic", 0.85, %{count: 140, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("burst_traffic", 0.7, %{count: 87, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35, window_s: 600})
    {report, feed} = ScoringFeed.run_cycle(feed)
    assert report.status == :batch_certified
    record_reconciled!()

    state = caller_state(outbox, policy: policy, enabled: true)
    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
    {report, state} = CreationCaller.run_cycle(state)
    assert report.drained == 2

    # The outbox is truncated under the recorded
    # offset, and a second batch certifies.
    File.write!(outbox, "")
    rule_match!("burst_traffic", 0.9, %{count: 200, threshold: 50.0, median: 12.0, window_s: 60})
    rule_match!("denial_spike", 0.8, %{denials: 20, requests: 44, share: 0.45, window_s: 600})
    {report, _feed} = ScoringFeed.run_cycle(feed)
    assert report.status == :batch_certified

    {report, state} = CreationCaller.run_cycle(state)
    assert report.halted == :outbox_shorter_than_cursor
    assert {:drain_halted, :outbox_shorter_than_cursor} = report.creation
    assert length(payloads("goldrush_work_item")) == 2
    assert length(payloads("goldrush_caller_drain_halted")) == 1

    # Still halted next cycle; batch 2 never creates
    # under the halt.
    {report, _state} = CreationCaller.run_cycle(state)
    assert report.halted == :outbox_shorter_than_cursor
    assert {:drain_halted, :outbox_shorter_than_cursor} = report.creation
    assert length(payloads("goldrush_work_item")) == 2
    assert length(payloads("goldrush_caller_drain_halted")) == 1
  end

  test "a missing outbox under a nonzero offset is the same structural halt",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)
    state = caller_state(outbox, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
    {report, state} = CreationCaller.run_cycle(state)
    assert report.drained == 2

    File.rm!(outbox)

    {report, _state} = CreationCaller.run_cycle(state)
    assert report.halted == :outbox_missing
    assert {:drain_halted, :outbox_missing} = report.creation
    assert length(payloads("goldrush_caller_drain_halted")) == 1
  end

  test "a fenced batch stays pending and creates after the fence lifts",
       %{dir: dir, outbox: outbox} do
    certified_batch!()
    record_reconciled!()
    policy = emit_feed!(dir)

    :ets.insert(:goldrush_widening_kill, {{:kill, "goldrush:origination"}, true})
    state = caller_state(outbox, policy: policy, enabled: true)

    {report, state} = CreationCaller.run_cycle(state)
    assert %{outcome: "goldrush_killed"} = report.creation
    assert payloads("goldrush_work_item") == []

    :ets.delete(:goldrush_widening_kill, {:kill, "goldrush:origination"})

    {report, _state} = CreationCaller.run_cycle(state)
    assert %{outcome: "walk_completed", created: 2} = report.creation
  end

  # ---------------------------------------------------------------
  # Start validation (Decision 19, code-enforced)
  # ---------------------------------------------------------------

  test "start_link refuses the keyed policy shape" do
    assert_raise ArgumentError, ~r/refuses the keyed policy shape/, fn ->
      CreationCaller.start_link(
        outbox_path: "/tmp/never-used-outbox",
        repo: "example-repo",
        full_repo: "example-owner/example-repo",
        fleet_owner: "example-owner",
        intake_context: %{},
        policy: %{envelope: %{}, keys: %{}},
        name: :"caller_keyed_refusal_#{System.unique_integer([:positive])}"
      )
    end
  end

  test "start_link refuses a half-shaped feed policy" do
    assert_raise ArgumentError, ~r/receipt-feed shape/, fn ->
      CreationCaller.start_link(
        outbox_path: "/tmp/never-used-outbox",
        repo: "example-repo",
        full_repo: "example-owner/example-repo",
        fleet_owner: "example-owner",
        intake_context: %{},
        policy: %{receipt_path: "/tmp/receipt.json"},
        name: :"caller_half_feed_#{System.unique_integer([:positive])}"
      )
    end
  end
end
