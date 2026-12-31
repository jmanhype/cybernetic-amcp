defmodule Cybernetic.Goldrush.WorkCreationTest do
  @moduledoc """
  UNI-eubx work creation under the ceiling (Leg BZ,
  2026-12-21): ranked signals → audited creation
  decisions → work items, under cap, with chain-derived
  dedupe/spent, an envelope check per creation, the kill
  fence rechecked per decision, and the four inherited
  g647 requirements (Decision 16) as named acceptance
  tests:

  - #1 invalid-context refusals write a run-level audit
    record on this path;
  - #2 the two-versions-of-one-item-in-a-batch decision
    (first in rank order creates; the other skips),
    decided and tested here;
  - #3 the kill fence is rechecked per decision, not
    once per batch;
  - #4/#5′ the `fenced?/1` missing-table case fails
    closed on the creation path.

  All envelope material is fixture-signed with a fixture
  key, shaped like the doorbell policy tests; no real
  key, no real envelope.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.WorkCreation
  alias Cybernetic.Trust.EnvelopeVerify
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill
  @sandbox "example-owner/example-sandbox"
  @recast "example-owner/example-repo"
  @ungranted "example-owner/example-fleet"

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  # ---------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bz-kit-audit-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  # The fence table in its running, loaded, unkilled
  # state (the table is created by Recursive.Supervisor
  # in the daemon; here the test owns it, as the unit
  # under test reads the table directly). Cleanup
  # restores exactly what the test found.
  defp ensure_fence_table! do
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    loaded_existed = :ets.lookup(@fence_table, :loaded) != []
    :ets.insert(@fence_table, {:loaded, true})

    on_exit(fn ->
      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, :kill_all)
        :ets.delete(@fence_table, {:kill, Origination.scope()})
        unless loaded_existed, do: :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    :ok
  end

  defp creation_records do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_work_creation"))
    |> Enum.map(& &1["payload"])
  end

  defp item_records do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_work_item"))
    |> Enum.map(& &1["payload"])
  end

  defp signal(id, score, cost, extra \\ %{}) do
    Map.merge(%{id: id, score: score, cost: cost, repo: @sandbox}, extra)
  end

  # Fixture-signed envelope (fixture key only): grants
  # read_only on the sandbox and recast repos; the fleet
  # repo is deliberately NOT granted.
  defp envelope do
    env = %{
      "repos" => [
        %{
          "path_glob" => "example-owner/example-sandbox/**",
          "actions" => ["read_only", "branch", "commit_local"]
        },
        %{
          "path_glob" => "example-owner/example-repo/**",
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

  defp context(ceiling, extra \\ []) do
    base = %{
      ceiling: ceiling,
      seen: SeenSet.new(),
      policy: %{envelope: envelope(), keys: @keys},
      now: @now
    }

    Enum.reduce(extra, base, fn
      {:seen, seen}, acc -> %{acc | seen: seen}
      {key, value}, acc -> Map.put(acc, key, value)
    end)
  end

  defp seen_terminal(item) do
    %{
      SeenSet.key(item) => %{
        version: SeenSet.version(item),
        coder_attempts: 1,
        terminal: true,
        dead_lettered: false
      }
    }
  end

  # ---------------------------------------------------------------
  # Creation under ceiling (shadow)
  # ---------------------------------------------------------------

  test "creates work under the ceiling in shadow: decisions, items, and totals land in the chain" do
    dir = start_audit_log!()
    ensure_fence_table!()

    signals = [
      signal("issue-2", 0.4, 3),
      signal("issue-1", 0.9, 4),
      signal("issue-3", 0.7, 2)
    ]

    assert {:ok, summary} = WorkCreation.create_work(signals, context(10))

    assert summary.mode == :shadow
    assert summary.ceiling == 10
    assert summary.spent_before == 0
    assert summary.committed == 9

    assert [
             %{signal_id: "issue-1", rank: 1, decision: :created, committed_before: 0},
             %{signal_id: "issue-3", rank: 2, decision: :created, committed_before: 4},
             %{signal_id: "issue-2", rank: 3, decision: :created, committed_before: 6}
           ] = summary.decisions

    assert [%{item_id: "goldrush-work:issue-1@" <> _}, _, _] = summary.created

    # The chain holds, per created signal, the audited
    # decision (with the envelope receipt id) BEFORE the
    # item record, and the item carries the decision's
    # seq.
    assert [d1, d2, d3] = creation_records()
    assert d1["decision"] == "create_decided"
    assert d1["signal_id"] == "issue-1"
    assert is_binary(d1["envelope_decision_id"])
    assert d1["envelope_verdict"] == "approved"
    assert d2["signal_id"] == "issue-3"
    assert d3["signal_id"] == "issue-2"

    assert [i1, i2, i3] = item_records()
    assert i1["signal_id"] == "issue-1"
    assert i1["cost"] == 4
    assert i1["mode"] == "shadow"
    assert i2["signal_id"] == "issue-3"
    assert i3["signal_id"] == "issue-2"

    # decision_seq is the decision record's actual chain
    # seq, not just an integer: each item points at its
    # own create_decided entry.
    decided_entries =
      Log.entries_between()
      |> Enum.filter(
        &(&1["type"] == "goldrush_work_creation" and &1["payload"]["decision"] == "create_decided")
      )

    assert [e1, e2, e3] = decided_entries
    assert i1["decision_seq"] == e1["seq"]
    assert i2["decision_seq"] == e2["seq"]
    assert i3["decision_seq"] == e3["seq"]

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.checkpoint_state == :current
  end

  test "over-ceiling signals defer, a cheaper lower-ranked signal still creates, the cap is never crossed" do
    start_audit_log!()
    ensure_fence_table!()

    signals = [
      signal("big", 0.9, 8),
      signal("medium", 0.8, 5),
      signal("small", 0.7, 2)
    ]

    assert {:ok, summary} = WorkCreation.create_work(signals, context(10))

    assert [
             %{signal_id: "big", decision: :created},
             %{signal_id: "medium", decision: :over_ceiling_defer, reason: :exceeds_budget_ceiling},
             %{signal_id: "small", decision: :created}
           ] = summary.decisions

    assert summary.committed == 10
    assert length(summary.created) == 2
    assert length(item_records()) == 2
  end

  # ---------------------------------------------------------------
  # Chain-derived dedupe and spent (restart-safe)
  # ---------------------------------------------------------------

  test "chain-derived dedupe: a second call over the same chain does not create the same version twice" do
    start_audit_log!()
    ensure_fence_table!()
    item = signal("issue-5", 0.9, 2, %{version: "v1"})

    assert {:ok, first} = WorkCreation.create_work([item], context(10))
    assert [%{decision: :created}] = first.decisions

    # A fresh call — a restarted caller's posture: no
    # process state is carried; the chain is the truth.
    assert {:ok, second} = WorkCreation.create_work([item], context(10))
    assert [%{decision: :dedupe_skip, reason: :already_created}] = second.decisions
    assert second.created == []
    assert second.spent_before == 2
    assert second.committed == 2

    assert length(item_records()) == 1
  end

  test "chain-derived spent: creations from an earlier call count against a later call's ceiling" do
    start_audit_log!()
    ensure_fence_table!()

    assert {:ok, _} = WorkCreation.create_work([signal("issue-1", 0.9, 4)], context(10))

    assert {:ok, summary} =
             WorkCreation.create_work([signal("issue-2", 0.9, 4)], context(6))

    assert summary.spent_before == 4
    assert [%{decision: :over_ceiling_defer, reason: :exceeds_budget_ceiling}] = summary.decisions
    assert summary.committed == 4
  end

  test "dedupe: a terminal SeenSet version is skipped and audited, consuming no budget" do
    start_audit_log!()
    ensure_fence_table!()
    item = signal("issue-9", 0.9, 2, %{version: "v1"})

    assert {:ok, summary} =
             WorkCreation.create_work([item], context(10, seen: seen_terminal(item)))

    assert [%{decision: :dedupe_skip, reason: :already_seen}] = summary.decisions
    assert summary.committed == 0
    assert item_records() == []

    assert [record] = creation_records()
    assert record["decision"] == "dedupe_skip"
    assert record["reason"] == "already_seen"
  end

  # ---------------------------------------------------------------
  # Acceptance #2: two versions of one item in a batch
  # ---------------------------------------------------------------

  test "acceptance #2 (residual 2): two versions of one item in a batch create once — first in rank order — the other is skipped, audited" do
    start_audit_log!()
    ensure_fence_table!()

    older = signal("issue-7", 0.5, 2, %{version: "v1"})
    newer = signal("issue-7", 0.9, 2, %{version: "v2"})

    assert {:ok, summary} = WorkCreation.create_work([older, newer], context(10))

    # The higher-ranked (newer) version creates; the
    # other version of the same id in the same batch is
    # skipped — one item, one creation.
    assert [
             %{signal_version: "v2", decision: :created},
             %{signal_version: "v1", decision: :dedupe_skip, reason: :other_version_in_batch}
           ] = summary.decisions

    assert summary.committed == 2
    assert [%{"signal_version" => "v2"}] = item_records()

    assert [_decided, skip] = creation_records()
    assert skip["decision"] == "dedupe_skip"
    assert skip["reason"] == "other_version_in_batch"
    assert skip["signal_version"] == "v1"
  end

  test "acceptance #2 (residual 2): rank order, not version order, picks the creating version" do
    start_audit_log!()
    ensure_fence_table!()

    # Here the OLDER version outranks the newer one; the
    # rule is still exactly one creation — the first in
    # rank order — so the batch never double-creates.
    older = signal("issue-7", 0.9, 2, %{version: "v1"})
    newer = signal("issue-7", 0.5, 2, %{version: "v2"})

    assert {:ok, summary} = WorkCreation.create_work([newer, older], context(10))

    assert [
             %{signal_version: "v1", decision: :created},
             %{signal_version: "v2", decision: :dedupe_skip, reason: :other_version_in_batch}
           ] = summary.decisions

    assert length(item_records()) == 1
  end

  test "acceptance #2 (residual 2): a new version in a LATER batch creates — the redrive rule survives" do
    start_audit_log!()
    ensure_fence_table!()

    assert {:ok, _} =
             WorkCreation.create_work([signal("issue-7", 0.9, 2, %{version: "v1"})], context(10))

    assert {:ok, summary} =
             WorkCreation.create_work([signal("issue-7", 0.9, 2, %{version: "v2"})], context(10))

    assert [%{decision: :created, signal_version: "v2"}] = summary.decisions
    assert length(item_records()) == 2
  end

  test "acceptance #2 (residual 2): when the first-ranked version already stands created on the chain, the other version in the batch does NOT create behind it" do
    start_audit_log!()
    ensure_fence_table!()

    # The chain gains {"issue-7", "v2"} from an earlier
    # call (the redrive that already happened).
    assert {:ok, _} =
             WorkCreation.create_work([signal("issue-7", 0.9, 2, %{version: "v2"})], context(10))

    # The next batch carries v2 (rank 1) and v1 (rank 2).
    # v2 skips as already_created — and its claim on the
    # id means v1 must NOT now create the older version
    # of an item that already exists.
    batch = [
      signal("issue-7", 0.9, 2, %{version: "v2"}),
      signal("issue-7", 0.5, 2, %{version: "v1"})
    ]

    assert {:ok, summary} = WorkCreation.create_work(batch, context(10))

    assert [
             %{signal_version: "v2", decision: :dedupe_skip, reason: :already_created},
             %{signal_version: "v1", decision: :dedupe_skip, reason: :other_version_in_batch}
           ] = summary.decisions

    assert summary.created == []
    # Still exactly one item on the chain: the original v2.
    assert [%{"signal_version" => "v2"}] = item_records()
  end

  test "acceptance #2 (residual 2): when the first-ranked version defers over the ceiling, the other version in the batch does not create in its place" do
    start_audit_log!()
    ensure_fence_table!()

    batch = [
      signal("issue-7", 0.9, 8, %{version: "v2"}),
      signal("issue-7", 0.5, 2, %{version: "v1"})
    ]

    assert {:ok, summary} = WorkCreation.create_work(batch, context(5))

    assert [
             %{signal_version: "v2", decision: :over_ceiling_defer},
             %{signal_version: "v1", decision: :dedupe_skip, reason: :other_version_in_batch}
           ] = summary.decisions

    assert summary.created == []
    assert item_records() == []
  end

  test "the same identity+version twice in one batch creates once" do
    start_audit_log!()
    ensure_fence_table!()
    item = signal("issue-5", 0.9, 2, %{version: "v1"})

    assert {:ok, summary} = WorkCreation.create_work([item, item], context(10))

    assert [
             %{decision: :created},
             %{decision: :dedupe_skip, reason: :created_this_batch}
           ] = summary.decisions

    assert summary.committed == 2
    assert length(item_records()) == 1
  end

  # ---------------------------------------------------------------
  # Acceptance #1: invalid context is audited
  # ---------------------------------------------------------------

  test "acceptance #1 (residual 1): an invalid context writes a run-level audit record before refusing" do
    dir = start_audit_log!()
    ensure_fence_table!()

    assert {:error, :invalid_context} =
             WorkCreation.create_work([signal("issue-1", 1.0, 1)], %{
               ceiling: -1,
               seen: %{},
               policy: %{envelope: envelope(), keys: @keys}
             })

    assert [record] = creation_records()
    assert record["decision"] == "refused"
    assert record["reason"] == "invalid_context"
    assert record["signals_suppressed"] == 1
    assert record["scope"] == Origination.scope()
    assert item_records() == []

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.checkpoint_state == :current
  end

  test "acceptance #1 (residual 1): a non-list signals argument is refused through the same audited run-level record" do
    start_audit_log!()
    ensure_fence_table!()

    assert {:error, :invalid_context} =
             WorkCreation.create_work(:not_a_list, context(10))

    assert [record] = creation_records()
    assert record["decision"] == "refused"
    assert record["reason"] == "invalid_context"
    assert record["signals_suppressed"] == nil
    assert item_records() == []
  end

  test "acceptance #1 (residual 1): missing policy material is an invalid context, audited — never a silent pass" do
    start_audit_log!()
    ensure_fence_table!()

    assert {:error, :invalid_context} =
             WorkCreation.create_work([signal("issue-1", 1.0, 1)], %{
               ceiling: 10,
               seen: SeenSet.new()
             })

    assert [record] = creation_records()
    assert record["reason"] == "invalid_context"
    assert item_records() == []
  end

  # ---------------------------------------------------------------
  # Acceptance #3: per-decision fence recheck
  # ---------------------------------------------------------------

  test "acceptance #3 (residual 3): the kill fence is rechecked before every decision — a kill landing mid-batch halts creation" do
    start_audit_log!()
    ensure_fence_table!()

    # A fence check that stands open for the first
    # decision and kills from the second on: the walk
    # must create the first signal, then halt at the
    # recheck — a once-per-batch check would have
    # created both.
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    fence_check = fn ->
      call = Agent.get_and_update(counter, fn n -> {n, n + 1} end)
      if call == 0, do: :ok, else: :killed
    end

    signals = [signal("issue-1", 0.9, 1), signal("issue-2", 0.8, 1)]

    assert {:error, :goldrush_killed} =
             WorkCreation.create_work(signals, context(10, fence_check: fence_check))

    # Exactly one item was created (the first signal);
    # the second was never decided, and the run-level
    # killed record closed the walk.
    assert [%{"signal_id" => "issue-1"}] = item_records()

    records = creation_records()
    assert List.last(records)["decision"] == "killed"
    assert List.last(records)["reason"] == "goldrush_killed"
    refute Enum.any?(records, &(&1["signal_id"] == "issue-2" and &1["decision"] == "create_decided"))
  end

  test "a standing scope kill refuses the whole run before any creation, audited" do
    start_audit_log!()
    ensure_fence_table!()
    :ets.insert(@fence_table, {{:kill, Origination.scope()}, true})

    signals = [signal("issue-1", 0.9, 1), signal("issue-2", 0.8, 1)]

    assert {:error, :goldrush_killed} = WorkCreation.create_work(signals, context(10))

    assert [record] = creation_records()
    assert record["decision"] == "killed"
    assert record["reason"] == "goldrush_killed"
    assert item_records() == []
  end

  # ---------------------------------------------------------------
  # Acceptance #4/#5′: the missing fence table fails closed
  # ---------------------------------------------------------------

  test "acceptance #4 (missing-table): with no fence table, creation refuses fail-closed and creates nothing" do
    start_audit_log!()

    # The named case: fenced?/1's table does not exist.
    # The shadow walk reads that as "not fenced"; the
    # creation path must refuse — its kill switch cannot
    # be read, so it does not create.
    if :ets.info(@fence_table) != :undefined, do: :ets.delete(@fence_table)
    assert :ets.info(@fence_table) == :undefined
    assert Cybernetic.Goldrush.Widening.fenced?(Origination.scope()) == false

    assert {:error, :fence_unavailable} =
             WorkCreation.create_work([signal("issue-1", 0.9, 1)], context(10))

    assert [record] = creation_records()
    assert record["decision"] == "refused"
    assert record["reason"] == "fence_table_missing"
    assert item_records() == []
  end

  # ---------------------------------------------------------------
  # Envelope check per creation
  # ---------------------------------------------------------------

  test "envelope refusal: a repo the envelope does not grant is refused per creation, audited, nothing created" do
    start_audit_log!()
    ensure_fence_table!()

    ungranted = signal("issue-1", 0.9, 2, %{repo: @ungranted})
    granted = signal("issue-2", 0.8, 2, %{repo: @recast})

    assert {:ok, summary} = WorkCreation.create_work([ungranted, granted], context(10))

    assert [
             %{signal_id: "issue-1", decision: :refused, reason: :envelope_refused},
             %{signal_id: "issue-2", decision: :created}
           ] = summary.decisions

    assert [%{"signal_id" => "issue-2"}] = item_records()

    assert [refused, _decided] = creation_records()
    assert refused["decision"] == "refused"
    assert refused["reason"] == "envelope_refused"
    assert is_binary(refused["envelope_decision_id"])
  end

  test "envelope unavailable: a signal with no repo cannot be envelope-checked and is refused, audited" do
    start_audit_log!()
    ensure_fence_table!()
    no_repo = %{id: "goldrush:burst_traffic", score: 0.9, cost: 1}

    assert {:ok, summary} = WorkCreation.create_work([no_repo], context(10))

    assert [%{decision: :refused, reason: :envelope_unavailable}] = summary.decisions
    assert item_records() == []

    assert [record] = creation_records()
    assert record["reason"] == "envelope_unavailable"
  end

  # ---------------------------------------------------------------
  # Sink seam (the boot/exercise path's, never invented here)
  # ---------------------------------------------------------------

  test "sink: a supplied sink receives each created item, and the summary reports sink mode" do
    start_audit_log!()
    ensure_fence_table!()
    test_pid = self()
    sink = fn item -> send(test_pid, {:sink_item, item}); :ok end

    assert {:ok, summary} =
             WorkCreation.create_work([signal("issue-1", 0.9, 2)], context(10, sink: sink))

    assert summary.mode == :sink
    assert [%{item_id: item_id}] = summary.created
    assert_received {:sink_item, %{item_id: ^item_id, signal_id: "issue-1", repo: @sandbox}}
    assert [%{"mode" => "sink"}] = item_records()
  end

  test "sink failure is recorded, commits no cost, and a later call may create the item" do
    start_audit_log!()
    ensure_fence_table!()
    failing = fn _item -> {:error, :intake_down} end
    item = signal("issue-1", 0.9, 2)

    assert {:ok, summary} = WorkCreation.create_work([item], context(10, sink: failing))
    assert [%{decision: :create_failed, reason: :sink_failed}] = summary.decisions
    assert summary.committed == 0
    assert item_records() == []

    assert [_decided, failed] = creation_records()
    assert failed["decision"] == "create_failed"
    assert failed["reason"] == "sink_failed"

    # The failed creation left no created state: the
    # same version creates on a later call.
    assert {:ok, retry} = WorkCreation.create_work([item], context(10))
    assert [%{decision: :created}] = retry.decisions
    assert length(item_records()) == 1
  end

  # ---------------------------------------------------------------
  # Fail-closed audit + shape discipline
  # ---------------------------------------------------------------

  test "decisions are not claimed when no audit log is running" do
    ensure_fence_table!()
    assert Process.whereis(Log) == nil

    assert {:error, :audit_unavailable} =
             WorkCreation.create_work([signal("issue-1", 1.0, 1)], context(10))
  end

  test "an invalid signal is refused per-signal, audited, and consumes no budget" do
    start_audit_log!()
    ensure_fence_table!()

    signals = [
      %{id: "issue-bad", score: 0.95, cost: 0, repo: @sandbox},
      signal("issue-good", 0.5, 3)
    ]

    assert {:ok, summary} = WorkCreation.create_work(signals, context(10))

    assert [
             %{signal_id: nil, decision: :refused, reason: :invalid_signal},
             %{signal_id: "issue-good", decision: :created}
           ] = summary.decisions

    assert summary.committed == 3
    assert length(item_records()) == 1
  end

  test "batch linkage: a batch_id in context is carried on decision and item records" do
    start_audit_log!()
    ensure_fence_table!()

    assert {:ok, _summary} =
             WorkCreation.create_work([signal("issue-1", 0.9, 1)], context(10, batch_id: "feed-1-2-3"))

    assert [decided] = creation_records()
    assert decided["batch_id"] == "feed-1-2-3"
    assert [item] = item_records()
    assert item["batch_id"] == "feed-1-2-3"
  end

  # ---------------------------------------------------------------
  # The receipt-feed policy shape (Decision 19/20,
  # UNI-asy3 wiring leg 2026-12-24)
  # ---------------------------------------------------------------

  # Fixture-signed envelope in the LIVE shape: grants
  # name repos by their canonical (owner-less) names,
  # as the signed live envelope does — the receipt
  # feed's producer decides under those names.
  defp feed_envelope do
    env = %{
      "repos" => [
        %{"path_glob" => "example-repo/**", "actions" => ["read_only", "branch", "commit_local"]},
        %{"path_glob" => "example-sandbox/**", "actions" => ["read_only", "branch", "commit_local"]}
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

  # Produce a real chain-bound receipt on the test's
  # chain (the producer's in-process form) and return
  # {receipt_path, receipt}.
  defp emit_feed!(repo \\ "example-repo") do
    path =
      Path.join(
        System.tmp_dir!(),
        "asy3-feed-receipt-#{System.unique_integer([:positive])}.json"
      )

    on_exit(fn -> File.rm(path) end)

    assert {:ok, receipt} =
             Cybernetic.Trust.DoorbellPolicyFeed.emit(feed_envelope(), @keys, repo, path, @now)

    {path, receipt}
  end

  defp feed_context(path, receipt, extra \\ []) do
    base = %{
      ceiling: 10,
      seen: SeenSet.new(),
      policy: %{
        receipt_path: path,
        envelope_hash: receipt["envelope_hash"],
        fleet_owner: "example-owner"
      },
      now: @now
    }

    Enum.reduce(extra, base, fn {key, value}, acc -> Map.put(acc, key, value) end)
  end

  defp feed_signal(id, score, cost, repo \\ "example-repo") do
    %{id: id, score: score, cost: cost, repo: repo}
  end

  test "feed policy: creates under a chain-bound approved receipt, decision_id on the records" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    assert {:ok, summary} =
             WorkCreation.create_work(
               [feed_signal("issue-1", 0.9, 4)],
               feed_context(path, receipt)
             )

    assert summary.committed == 4
    assert [item] = summary.created
    assert item.repo == "example-repo"
    # The summary's decision maps carry the decision
    # id too, at parity with the keyed seam (GLM
    # bundle-1 note).
    assert [summary_decision] = summary.decisions
    assert summary_decision.envelope_decision_id == receipt["decision_id"]

    assert [decided] =
             Enum.filter(creation_records(), &(&1["decision"] == "create_decided"))

    assert decided["envelope_decision_id"] == receipt["decision_id"]
    assert decided["envelope_hash"] == receipt["envelope_hash"]
    assert decided["envelope_verdict"] == "approved"
  end

  test "feed policy: a missing receipt file refuses policy_unavailable, audited, nothing created" do
    start_audit_log!()
    ensure_fence_table!()
    {_path, receipt} = emit_feed!()

    missing =
      Path.join(System.tmp_dir!(), "asy3-no-such-receipt-#{System.unique_integer([:positive])}.json")

    assert {:error, :policy_unavailable} =
             WorkCreation.create_work(
               [feed_signal("issue-1", 0.9, 4)],
               feed_context(missing, receipt)
             )

    assert [refusal] = creation_records()
    assert refusal["decision"] == "refused"
    assert refusal["reason"] == "policy_unavailable"
    assert refusal["signals_suppressed"] == 1
    assert refusal["envelope_decision_id"] == nil
    assert item_records() == []
  end

  test "feed policy: a tampered receipt (repo rewritten after issue) refuses policy_unavailable" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    tampered = receipt |> Map.put("repo", "example-sandbox") |> Jason.encode!()
    File.write!(path, tampered)

    assert {:error, :policy_unavailable} =
             WorkCreation.create_work(
               [feed_signal("issue-1", 0.9, 4)],
               feed_context(path, receipt)
             )

    assert item_records() == []
  end

  test "feed policy: a receipt transplanted to a chain that never decided it refuses policy_unavailable" do
    dir = start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    # A second, fresh chain: the receipt file survives,
    # its chain binding does not.
    :ok = GenServer.stop(Log)
    File.rm(Log.checkpoint_path(dir))
    {:ok, _pid} = Log.start_link(dir: Path.join(dir, "second"))

    on_exit(fn ->
      if pid = Process.whereis(Log), do: GenServer.stop(pid)
      File.rm(Log.checkpoint_path(Path.join(dir, "second")))
    end)

    assert {:error, :policy_unavailable} =
             WorkCreation.create_work(
               [feed_signal("issue-1", 0.9, 4)],
               feed_context(path, receipt)
             )

    assert item_records() == []
  end

  test "feed policy: a stale receipt refuses policy_unavailable" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    context =
      feed_context(path, receipt, now: @now + 7200)
      |> Map.update!(:policy, &Map.put(&1, :max_age_seconds, 3600))

    assert {:error, :policy_unavailable} =
             WorkCreation.create_work([feed_signal("issue-1", 0.9, 4)], context)

    assert item_records() == []
  end

  test "feed policy: a configured envelope hash the receipt does not name refuses policy_unavailable" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    context =
      feed_context(path, receipt)
      |> Map.update!(:policy, &Map.put(&1, :envelope_hash, String.duplicate("0", 64)))

    assert {:error, :policy_unavailable} =
             WorkCreation.create_work([feed_signal("issue-1", 0.9, 4)], context)

    assert item_records() == []
  end

  test "feed policy: a signal naming another repo has no applicable decision and is refused per-signal" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    assert {:ok, summary} =
             WorkCreation.create_work(
               [
                 feed_signal("issue-other", 0.9, 4, "example-sandbox"),
                 feed_signal("issue-1", 0.8, 3, "example-repo")
               ],
               feed_context(path, receipt)
             )

    assert [
             %{signal_id: "issue-other", decision: :refused, reason: :envelope_unavailable},
             %{signal_id: "issue-1", decision: :created}
           ] = summary.decisions

    assert summary.committed == 3
    assert length(item_records()) == 1
  end

  test "feed policy: an unguarded max_age_seconds is an invalid context, audited" do
    start_audit_log!()
    ensure_fence_table!()
    {path, receipt} = emit_feed!()

    context =
      feed_context(path, receipt)
      |> Map.update!(:policy, &Map.put(&1, :max_age_seconds, "3600"))

    assert {:error, :invalid_context} =
             WorkCreation.create_work([feed_signal("issue-1", 0.9, 4)], context)

    assert [%{"reason" => "invalid_context"}] = creation_records()
    assert item_records() == []
  end

  # ---------------------------------------------------------------
  # Decision 21: the ceiling binds live-era spend only
  # ---------------------------------------------------------------

  # The live chain's shape, built through the real
  # path: five hand-run exercise items (10+7+3, 5, 20
  # = 45) under ca-exercise batch ids, then the
  # standing caller's first live walk (2+1+1 = 4)
  # under a certified batch. Returns the live batch's
  # signals. The caller cycle record that closes the
  # walk is appended separately (append_anchor_cycle!/0)
  # so a test can sit on either side of the boundary
  # landing.
  defp seed_exercise_and_live! do
    live_signals = seed_exercise_and_live_walk!()
    append_anchor_cycle!()
    live_signals
  end

  defp seed_exercise_and_live_walk! do
    exercise = [
      {"ca-exercise-test-a", [signal("ex-1", 0.9, 10), signal("ex-2", 0.8, 7), signal("ex-3", 0.7, 3)]},
      {"ca-exercise-test-k2", [signal("ex-4", 0.9, 5)]},
      {"ca-exercise-test-b", [signal("ex-5", 0.9, 20)]}
    ]

    for {batch_id, signals} <- exercise do
      assert {:ok, _summary} =
               WorkCreation.create_work(signals, context(50, batch_id: batch_id))
    end

    live_signals = [
      signal("live-1", 0.9, 2),
      signal("live-2", 0.8, 1),
      signal("live-3", 0.7, 1)
    ]

    assert {:ok, live_summary} =
             WorkCreation.create_work(live_signals, context(50, batch_id: "feed-test-1"))

    # The walk still folded chain-wide (no anchor on
    # the chain yet): it measured the whole 45 before
    # it, exactly as the live enablement walk did.
    assert live_summary.spent_before == 45
    assert live_summary.committed == 49

    live_signals
  end

  # The caller cycle record the caller itself writes
  # on a completed walk — the anchor the era
  # derivation reads.
  defp append_anchor_cycle! do
    assert {:ok, _seq} =
             Log.record_sync(:goldrush_caller_cycle, %{
               outbox_id: "goldrush-outbox-test",
               batch_id: "feed-test-1",
               outcome: "walk_completed",
               created: 3,
               failures: 0,
               spent_before: 45,
               committed: 49
             })

    :ok
  end

  test "era split: at 49/50 the same signal refuses before the anchor and is admitted after it" do
    start_audit_log!()
    ensure_fence_table!()
    seed_exercise_and_live_walk!()

    # No anchor on the chain yet: the fold is
    # chain-wide, spent is 49 of 50, and a 10-unit
    # signal defers — the pre-Decision-21 world,
    # asserted, not commented.
    assert {:ok, refused} =
             WorkCreation.create_work(
               [signal("live-4", 0.9, 10)],
               context(50, batch_id: "feed-test-2")
             )

    assert refused.spent_before == 49
    assert refused.committed == 49
    assert [%{decision: :over_ceiling_defer}] = refused.decisions

    # The anchor lands (the caller's cycle record for
    # the first live walk). The very same signal —
    # never created, so no dedupe — is now measured
    # against the live era: 4 of 50, admitted.
    append_anchor_cycle!()

    assert {:ok, admitted} =
             WorkCreation.create_work(
               [signal("live-4", 0.9, 10)],
               context(50, batch_id: "feed-test-2")
             )

    assert admitted.spent_before == 4
    assert admitted.committed == 14
    assert [%{decision: :created}] = admitted.decisions
  end

  test "era split: the ceiling binds live-era spend once the boundary is on the chain" do
    start_audit_log!()
    ensure_fence_table!()
    seed_exercise_and_live!()

    # Live-era spent is 4 of 50. A 10-unit signal the
    # chain-wide fold would have refused at 49/50 is
    # admitted at 4/50.
    assert {:ok, summary} =
             WorkCreation.create_work(
               [signal("live-4", 0.9, 10)],
               context(50, batch_id: "feed-test-2")
             )

    assert summary.spent_before == 4
    assert summary.committed == 14
    assert [%{decision: :created}] = summary.decisions

    # And the ceiling still binds the live era: 37
    # more would push live spend to 51.
    assert {:ok, refused} =
             WorkCreation.create_work(
               [signal("live-5", 0.9, 37)],
               context(50, batch_id: "feed-test-3")
             )

    assert refused.spent_before == 14
    assert refused.committed == 14
    assert [%{decision: :over_ceiling_defer}] = refused.decisions
  end

  test "era split: no anchor on the chain keeps the chain-wide fold" do
    start_audit_log!()
    ensure_fence_table!()

    # Exercise-era shape only: hand-run items, no
    # caller cycle anywhere. The fold is the
    # chain-wide one — the stricter count.
    assert {:ok, _} =
             WorkCreation.create_work(
               [signal("ex-1", 0.9, 10), signal("ex-2", 0.8, 7), signal("ex-3", 0.7, 3)],
               context(50, batch_id: "ca-exercise-test-a")
             )

    assert {:ok, summary} =
             WorkCreation.create_work(
               [signal("ex-6", 0.9, 31)],
               context(50, batch_id: "ca-exercise-test-c")
             )

    assert summary.spent_before == 20
    assert [%{decision: :over_ceiling_defer}] = summary.decisions
  end

  test "era split: re-walking a consumed batch creates nothing twice" do
    start_audit_log!()
    ensure_fence_table!()
    live_signals = seed_exercise_and_live!()

    items_before = item_records()
    assert length(items_before) == 8

    # The restart case (Decision 21 test (v)): under
    # the era fold the caller re-walks the consumed
    # certified batch; dedupe truth is chain-wide, so
    # every signal skips as already created and no
    # item lands twice.
    assert {:ok, summary} =
             WorkCreation.create_work(live_signals, context(50, batch_id: "feed-test-1"))

    assert summary.created == []
    assert summary.spent_before == 4
    assert summary.committed == 4

    assert Enum.all?(
             summary.decisions,
             &(&1.decision == :dedupe_skip and &1.reason == :already_created)
           )

    assert item_records() == items_before

    # Exercise-era work is protected the same way:
    # the created set never narrowed to the live era.
    assert {:ok, exercise_rewalk} =
             WorkCreation.create_work(
               [signal("ex-1", 0.9, 10)],
               context(50, batch_id: "ca-exercise-test-a")
             )

    assert exercise_rewalk.created == []
    assert [%{decision: :dedupe_skip, reason: :already_created}] = exercise_rewalk.decisions
    assert item_records() == items_before
  end
end
