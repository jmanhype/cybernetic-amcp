defmodule Cybernetic.Goldrush.OriginationTest do
  @moduledoc """
  UNI-g647 origination in shadow (Leg BJ, 2026-12-20):
  ranked signals → audited origination decisions under
  the budget ceiling, dedupe vs the SeenSet, and the
  independent GoldRush kill fence honored before any
  origination. Every decision is asserted IN the audit
  chain (record_sync is synchronous — no waiting), with
  whole-chain verification over chains that contain them.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill

  # ---------------------------------------------------------------
  # Helpers (the EventGate audit-test pattern, Leg BE)
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bj-kit-audit-#{System.unique_integer([:positive])}"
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

  defp origination_decisions do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_origination_decision"))
    |> Enum.map(& &1["payload"])
  end

  defp signal(id, score, cost, extra \\ %{}) do
    Map.merge(%{id: id, score: score, cost: cost}, extra)
  end

  defp context(ceiling, spent \\ 0, seen \\ SeenSet.new()) do
    %{ceiling: ceiling, spent: spent, seen: seen}
  end

  # A seen set in which `item`'s current version stands
  # terminal — the SeenSet's own suppression shape.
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
  # Origination under ceiling
  # ---------------------------------------------------------------

  test "originates ranked signals under the ceiling, each decision in the audit chain" do
    dir = start_audit_log!()

    signals = [
      signal("issue-2", 0.4, 3),
      signal("issue-1", 0.9, 4),
      signal("issue-3", 0.7, 2)
    ]

    assert {:ok, summary} = Origination.originate(signals, context(10))

    assert summary.mode == :shadow
    assert summary.ceiling == 10
    assert summary.spent_before == 0
    assert summary.committed == 9

    # Rank order: score descending (issue-1, issue-3, issue-2).
    assert [
             %{signal_id: "issue-1", rank: 1, decision: :would_originate, committed_before: 0},
             %{signal_id: "issue-3", rank: 2, decision: :would_originate, committed_before: 4},
             %{signal_id: "issue-2", rank: 3, decision: :would_originate, committed_before: 6}
           ] = summary.decisions

    # The decisions are in the chain, in the same order,
    # carrying the bounded payload (identity, score, cost,
    # ceiling — no sender content).
    assert [r1, r2, r3] = origination_decisions()
    assert r1["decision"] == "would_originate"
    assert r1["signal_id"] == "issue-1"
    assert r1["mode"] == "shadow"
    assert r1["ceiling"] == 10
    assert r1["cost"] == 4
    assert r2["signal_id"] == "issue-3"
    assert r3["signal_id"] == "issue-2"
    assert r3["committed_before"] == 6

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 3
    assert info.checkpoint_state == :current
  end

  test "spent counts against the ceiling" do
    start_audit_log!()

    assert {:ok, summary} =
             Origination.originate([signal("issue-1", 1.0, 4)], context(10, 7))

    assert [%{decision: :over_ceiling_defer, reason: :exceeds_budget_ceiling}] =
             summary.decisions

    assert summary.committed == 7
  end

  # ---------------------------------------------------------------
  # Dedupe
  # ---------------------------------------------------------------

  test "dedupe hit: a terminal SeenSet version is skipped and audited" do
    dir = start_audit_log!()
    item = signal("issue-9", 0.9, 2, %{version: "v1"})
    fresh = signal("issue-10", 0.8, 2)

    assert {:ok, summary} =
             Origination.originate([item, fresh], context(10, 0, seen_terminal(item)))

    assert [
             %{signal_id: "issue-9", decision: :dedupe_skip, reason: :already_seen},
             %{signal_id: "issue-10", decision: :would_originate}
           ] = summary.decisions

    # The skipped signal consumed no budget.
    assert summary.committed == 2

    assert [skip, _originated] = origination_decisions()
    assert skip["decision"] == "dedupe_skip"
    assert skip["reason"] == "already_seen"
    assert skip["signal_id"] == "issue-9"
    assert skip["signal_version"] == "v1"

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 2
    assert info.checkpoint_state == :current
  end

  test "dedupe: a new version of a seen item is new work (the SeenSet redrive rule)" do
    start_audit_log!()
    old = signal("issue-9", 0.9, 2, %{version: "v1"})
    new_version = signal("issue-9", 0.9, 2, %{version: "v2"})

    assert {:ok, summary} =
             Origination.originate([new_version], context(10, 0, seen_terminal(old)))

    assert [%{decision: :would_originate, signal_version: "v2"}] = summary.decisions
  end

  test "dedupe: the same identity+version twice in one batch originates once" do
    start_audit_log!()
    item = signal("issue-5", 0.9, 2, %{version: "v1"})

    assert {:ok, summary} = Origination.originate([item, item], context(10))

    assert [
             %{decision: :would_originate},
             %{decision: :dedupe_skip, reason: :originated_this_batch}
           ] = summary.decisions

    assert summary.committed == 2
  end

  # ---------------------------------------------------------------
  # Over-ceiling defer
  # ---------------------------------------------------------------

  test "over-ceiling signals defer, and a cheaper lower-ranked signal still fits" do
    dir = start_audit_log!()

    signals = [
      signal("big", 0.9, 8),
      signal("medium", 0.8, 5),
      signal("small", 0.7, 2)
    ]

    assert {:ok, summary} = Origination.originate(signals, context(10))

    assert [
             %{signal_id: "big", decision: :would_originate, committed_before: 0},
             %{
               signal_id: "medium",
               decision: :over_ceiling_defer,
               reason: :exceeds_budget_ceiling,
               committed_before: 8
             },
             %{signal_id: "small", decision: :would_originate, committed_before: 8}
           ] = summary.decisions

    assert summary.committed == 10

    assert [_o1, defer, _o2] = origination_decisions()
    assert defer["decision"] == "over_ceiling_defer"
    assert defer["signal_id"] == "medium"

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 3
    assert info.checkpoint_state == :current
  end

  # ---------------------------------------------------------------
  # Kill fence
  # ---------------------------------------------------------------

  test "kill fence refusal: a standing GoldRush kill originates nothing, audited" do
    dir = start_audit_log!()

    # The fence the widening ledger maintains, in its
    # killed state (kill(:all) inserts :kill_all; the
    # table is created by Recursive.Supervisor in the
    # daemon — here the test owns it, as the unit under
    # test reads the table directly, never a worker).
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    :ets.insert(@fence_table, {:kill_all, true})
    :ets.insert(@fence_table, {:loaded, true})

    on_exit(fn ->
      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, :kill_all)
        :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    signals = [signal("issue-1", 0.9, 1), signal("issue-2", 0.8, 1)]

    assert {:error, :goldrush_killed} = Origination.originate(signals, context(10))

    # One run-level record; no per-signal origination.
    assert [record] = origination_decisions()
    assert record["decision"] == "killed"
    assert record["reason"] == "goldrush_killed"
    assert record["signals_suppressed"] == 2
    assert record["scope"] == Origination.scope()

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 1
    assert info.checkpoint_state == :current
  end

  test "kill fence refusal: a kill on the origination scope alone fences it (Opus residual 5)" do
    start_audit_log!()

    # The fence layer of Widening.kill(Origination.scope()):
    # set_fence inserts {:kill, scope} (the ledger call and
    # contraction belong to the widening worker; the fence
    # itself is the ETS row this path reads).
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])
    :ets.insert(@fence_table, {{:kill, Origination.scope()}, true})
    :ets.insert(@fence_table, {:loaded, true})

    on_exit(fn ->
      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, {:kill, Origination.scope()})
        :ets.delete(@fence_table, :loaded)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    assert {:error, :goldrush_killed} =
             Origination.originate([signal("issue-1", 0.9, 1)], context(10))

    assert [record] = origination_decisions()
    assert record["decision"] == "killed"
    assert record["signals_suppressed"] == 1
  end

  # ---------------------------------------------------------------
  # Fail-closed audit + shape discipline
  # ---------------------------------------------------------------

  test "decisions are not claimed when no audit log is running" do
    assert Process.whereis(Log) == nil

    assert {:error, :audit_unavailable} =
             Origination.originate([signal("issue-1", 1.0, 1)], context(10))
  end

  test "an invalid signal is refused per-signal, audited, and consumes no budget" do
    start_audit_log!()

    signals = [
      %{id: "issue-bad", score: 0.95, cost: 0},
      signal("issue-good", 0.5, 3)
    ]

    assert {:ok, summary} = Origination.originate(signals, context(10))

    assert [
             %{signal_id: nil, decision: :refused, reason: :invalid_signal},
             %{signal_id: "issue-good", decision: :would_originate}
           ] = summary.decisions

    assert summary.committed == 3

    assert [refused, _originated] = origination_decisions()
    assert refused["decision"] == "refused"
    assert refused["reason"] == "invalid_signal"
    assert refused["signal_id"] == nil
  end

  test "an invalid context records nothing and refuses" do
    start_audit_log!()

    assert {:error, :invalid_context} =
             Origination.originate([signal("issue-1", 1.0, 1)], %{ceiling: -1, spent: 0, seen: %{}})

    assert origination_decisions() == []
  end
end
