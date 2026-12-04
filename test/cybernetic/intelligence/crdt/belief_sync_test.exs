defmodule Cybernetic.Intelligence.CRDT.BeliefSyncTest do
  @moduledoc """
  Phase 5 branch 4 bars (§6): substrate repairs, PubSub sync,
  G3 persistence.

  The before-state evidence is WC-executed, not re-derived:
  H7 (`wc5-probes/wc_p2b_delta_index.exs`) — an entry learned
  by merge was never indexed, so `get_delta` from the learner
  served nothing and the entry died with its origin.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.Repo

  @moduletag timeout: 120_000

  defp start_sync(name, node_id, extra \\ []) do
    opts = [name: name, node_id: node_id, sync: true, anti_entropy_interval_ms: 100] ++ extra
    {:ok, _pid} = start_supervised({BeliefSet, opts}, id: name)
    name
  end

  defp eventually(fun, timeout_ms \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) > deadline -> false
      true -> Process.sleep(50) && poll(fun, deadline)
    end
  end

  defp values(server) do
    BeliefSet.get_all(server: server)
    |> Map.new(fn {id, %{value: v}} -> {id, v} end)
  end

  test "bar (a): two instances converge via PubSub alone — no merge_delta calls — and the counters stay separate" do
    a = start_sync(:sync_a, "nodeA")
    b = start_sync(:sync_b, "nodeB")

    :ok = BeliefSet.add("from_a", 1, server: a)
    :ok = BeliefSet.add("a2", 2, server: a)
    :ok = BeliefSet.add("from_b", 3, server: b)

    assert eventually(fn -> values(a) == values(b) end), "instances never converged"
    assert values(a) == %{"from_a" => 1, "a2" => 2, "from_b" => 3}

    # Removes propagate the same way.
    :ok = BeliefSet.remove("a2", server: a)
    assert eventually(fn -> not BeliefSet.exists?("a2", server: b) end)

    # The G2 counter split, observable: A's write_version counts
    # only A's writes (add, add, remove = 3); its index_seq
    # counts everything it can serve, learned entries included.
    stats_a = BeliefSet.stats(server: a)
    stats_b = BeliefSet.stats(server: b)
    assert stats_a.write_version == 3
    assert stats_b.write_version == 1
    assert stats_a.index_seq == stats_b.index_seq
    assert stats_a.index_seq >= 4
  end

  test "bar (b): convergence telemetry fires on sync merges, with divergent_entries reaching 0 on re-service" do
    test_pid = self()

    :telemetry.attach(
      "belief-sync-test-#{:erlang.unique_integer([:positive])}",
      [:cybernetic, :intelligence, :crdt, :convergence],
      fn _event, measurements, _meta, _config ->
        send(test_pid, {:convergence, measurements})
      end,
      %{}
    )

    a = start_sync(:sync_ta, "nodeTA")
    b = start_sync(:sync_tb, "nodeTB")
    _c = start_sync(:sync_tc, "nodeTC")

    :ok = BeliefSet.add("tele", "v", server: a)

    # First propagation: a merge with genuinely divergent
    # entries.
    assert_receive {:convergence, %{divergent_entries: d}} when d >= 1, 10_000

    # B learned the entry and indexed it (the H7 repair): when
    # B advertises its position, a peer that already holds the
    # entry requests a re-service and merges it with zero
    # divergence.
    assert eventually(fn -> BeliefSet.exists?("tele", server: b) end)
    :ok = BeliefSet.sync_now(server: b)

    assert eventually(fn ->
             receive do
               {:convergence, %{divergent_entries: 0}} -> true
             after
               0 -> false
             end
           end),
           "no zero-divergence convergence event after re-service"
  end

  test "bar (e): origin death — a late joiner converges through a survivor's re-service" do
    a = start_sync(:sync_ea, "nodeEA")
    b = start_sync(:sync_eb, "nodeEB")

    :ok = BeliefSet.add("shared", "from_origin", server: a)
    assert eventually(fn -> BeliefSet.exists?("shared", server: b) end)

    # The origin dies.
    :ok = stop_supervised(:sync_ea)
    assert Process.whereis(:sync_ea) == nil

    # A late joiner can only learn the belief from B's
    # re-service — impossible before the index-on-merge repair.
    d = start_sync(:sync_ed, "nodeED")

    assert eventually(fn -> BeliefSet.exists?("shared", server: d) end),
           "late joiner never received the origin's belief through the survivor"

    assert {:ok, %{value: "from_origin"}} = BeliefSet.get("shared", server: d)
    assert :sys.get_state(d).beliefs["shared"].added_by == "nodeEA"
    _ = b
  end

  @tag :db_required
  test "bar (c): brutal kill — write-through snapshot restores the belief and the version clock" do
    # The G3 harness precondition: the Repo is started and the
    # BeliefSet processes hold sandbox access — here via the
    # shared-mode pattern Phase 4's own Repo harnesses use, so
    # the init load inside start_link can read.
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    node_id = "persist_node_#{:erlang.unique_integer([:positive])}"
    opts = [name: :persist_beliefs, node_id: node_id, persistence: true]

    {:ok, pid} = BeliefSet.start_link(opts)

    :ok = BeliefSet.add("durable", "yes", server: :persist_beliefs)
    assert BeliefSet.stats(server: :persist_beliefs).write_version == 1

    # Brutal kill: no terminate/2, no snapshot-on-exit.
    # Unlink first — start_link linked the set to this test
    # process, and :kill would propagate straight back.
    Process.unlink(pid)
    Process.exit(pid, :kill)
    assert eventually(fn -> not Process.alive?(pid) end)
    assert eventually(fn -> Process.whereis(:persist_beliefs) == nil end)

    {:ok, pid2} = BeliefSet.start_link(opts)

    assert {:ok, %{value: "yes"}} = BeliefSet.get("durable", server: :persist_beliefs)
    assert BeliefSet.stats(server: :persist_beliefs).write_version == 1
    assert :sys.get_state(pid2).version_clock == %{node_id => 1}

    GenServer.stop(pid2)
  end

  test "write-through refusal: with persistence on and no Repo access, a mutation is refused, not silently kept" do
    node_id = "persist_refuse_#{:erlang.unique_integer([:positive])}"
    opts = [name: :persist_refuse, node_id: node_id, persistence: true]

    # No sandbox allowance for this pid: its snapshot writes
    # cannot land, so the mutation must be refused.
    {:ok, pid} = BeliefSet.start_link(opts)

    assert {:error, :persistence_failed} = BeliefSet.add("nope", 1, server: :persist_refuse)
    assert {:error, :not_found} = BeliefSet.get("nope", server: :persist_refuse)

    GenServer.stop(pid)
  end

  test "tombstone GC runs in non-sync mode and is disabled under sync" do
    ancient = %{
      id: "ancient",
      value: "gone",
      added_by: "old_node",
      added_at: {1, "old_node"},
      added_timestamp: System.system_time(:millisecond) - 25 * 3_600_000,
      confidence: 1.0,
      updated_at_ms: System.system_time(:millisecond) - 25 * 3_600_000,
      tombstone: true,
      removed_at: {2, "old_node"},
      removed_timestamp: System.system_time(:millisecond) - 25 * 3_600_000
    }

    delta = %{
      node_id: "old_node",
      from_version: 0,
      to_version: 2,
      entries: [ancient],
      timestamp: DateTime.utc_now()
    }

    # Non-sync: the 24 h TTL collects the ancient tombstone.
    {:ok, _} = start_supervised({BeliefSet, [name: :gc_plain, node_id: "gcPlain"]}, id: :gc_plain)
    :ok = BeliefSet.merge_delta(delta, server: :gc_plain)
    assert BeliefSet.stats(server: :gc_plain).tombstones == 1
    send(Process.whereis(:gc_plain), :gc)
    assert eventually(fn -> BeliefSet.stats(server: :gc_plain).tombstones == 0 end)

    # Sync: GC is disabled — the same tombstone survives,
    # because a collected tombstone plus an un-merged peer is
    # a resurrection.
    sync = start_sync(:gc_sync, "gcSync")
    :ok = BeliefSet.merge_delta(delta, server: sync)
    assert BeliefSet.stats(server: sync).tombstones == 1
    send(Process.whereis(:gc_sync), :gc)
    Process.sleep(300)
    assert BeliefSet.stats(server: sync).tombstones == 1
  end
end
