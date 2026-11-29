defmodule Cybernetic.Intelligence.CRDT.BeliefOrderingTest do
  @moduledoc """
  Phase 5 branch 3 bars (§6): the ordering fix and the
  confidence/decay layer.

  Bar (a) is the WC probe P2 fixture, run as a test: pre-fix,
  the same exchange DIVERGED permanently (A kept `x` live, B
  held it tombstoned; a second full exchange did not heal it —
  `wc5-probes/wc_p2_divergence.exs`). The fix simulation on the
  identical fixture converged (`wc_p2_fix_sim.exs`). These tests
  are that evidence, carried into the suite.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.CRDT.BeliefSet

  defp start_instance(name, node_id, opts \\ []) do
    {:ok, _pid} =
      start_supervised({BeliefSet, [name: name, node_id: node_id] ++ opts}, id: name)

    name
  end

  defp exchange(from, to) do
    {:ok, delta} = BeliefSet.get_delta(0, server: from)
    :ok = BeliefSet.merge_delta(delta, server: to)
  end

  defp values(server) do
    BeliefSet.get_all(server: server)
    |> Map.new(fn {id, %{value: v}} -> {id, v} end)
  end

  test "bar (a): the P2 fixture converges — add/remove conflict, merged in both orders" do
    # Order 1: A -> B, then B -> A, then a second full exchange.
    a = start_instance(:ord_a1, "nodeA")
    b = start_instance(:ord_b1, "nodeB")

    # A: filler (v1), then x (v2). B: x (v1), then remove x (v2).
    :ok = BeliefSet.add("filler", :from_a, server: a)
    :ok = BeliefSet.add("x", :from_a, server: a)
    :ok = BeliefSet.add("x", :from_b, server: b)
    :ok = BeliefSet.remove("x", server: b)

    exchange(a, b)
    exchange(b, a)
    # Second full exchange: convergence is stable, not luck.
    exchange(a, b)
    exchange(b, a)

    assert values(a) == values(b)
    # The {2, "nodeB"} remove beats the {2, "nodeA"} add on both.
    assert values(a) == %{"filler" => :from_a}
    refute BeliefSet.exists?("x", server: a)
    refute BeliefSet.exists?("x", server: b)

    # Order 2: fresh instances, exchanges in the opposite order.
    a2 = start_instance(:ord_a2, "nodeA")
    b2 = start_instance(:ord_b2, "nodeB")

    :ok = BeliefSet.add("filler", :from_a, server: a2)
    :ok = BeliefSet.add("x", :from_a, server: a2)
    :ok = BeliefSet.add("x", :from_b, server: b2)
    :ok = BeliefSet.remove("x", server: b2)

    exchange(b2, a2)
    exchange(a2, b2)

    assert values(a2) == values(b2)
    assert values(a2) == values(a)
  end

  test "bar (a): concurrent adds of the same id resolve identically on both replicas" do
    a = start_instance(:ord_a3, "nodeA")
    b = start_instance(:ord_b3, "nodeB")

    # A writes k twice (stamps {1,A}, {2,A}); B writes k once ({1,B}).
    :ok = BeliefSet.add("k", "a_first", server: a)
    :ok = BeliefSet.add("k", "a_second", server: a)
    :ok = BeliefSet.add("k", "b_first", server: b)

    exchange(b, a)
    exchange(a, b)

    assert values(a) == %{"k" => "a_second"}
    assert values(b) == %{"k" => "a_second"}
  end

  test "bar (b): decay halves read confidence after one half-life under an injected clock, stored entry untouched" do
    s = start_instance(:ord_decay, "nodeD", half_life_ms: 1_000)

    :ok = BeliefSet.add("belief", "v", server: s)

    # Capture the stored entry before any decayed read.
    stored_before = :sys.get_state(s).beliefs["belief"]
    t0 = stored_before.updated_at_ms

    {:ok, %{value: "v", confidence: fresh}} = BeliefSet.get("belief", server: s, now_ms: t0)
    assert_in_delta fresh, 1.0, 0.001

    {:ok, %{confidence: halved}} = BeliefSet.get("belief", server: s, now_ms: t0 + 1_000)
    assert_in_delta halved, 0.5, 0.001

    {:ok, %{confidence: quartered}} = BeliefSet.get("belief", server: s, now_ms: t0 + 2_000)
    assert_in_delta quartered, 0.25, 0.001

    # Decay is never written: the stored entry is byte-identical.
    stored_after = :sys.get_state(s).beliefs["belief"]
    assert stored_after == stored_before
    assert stored_after.confidence == 1.0
  end

  test "bar (c): re-add refreshes confidence and timestamp; the refreshed entry wins merges on both replicas" do
    a = start_instance(:ord_a4, "nodeA")
    b = start_instance(:ord_b4, "nodeB")

    :ok = BeliefSet.add("k", "v1", confidence: 0.4, server: a)
    exchange(a, b)
    assert {:ok, %{value: "v1", confidence: 0.4}} = BeliefSet.get("k", server: b)

    first_stamp = :sys.get_state(a).beliefs["k"].updated_at_ms
    Process.sleep(5)

    # Re-assertion on A: new stamp, refreshed confidence/timestamp.
    :ok = BeliefSet.add("k", "v2", confidence: 0.9, server: a)
    refreshed = :sys.get_state(a).beliefs["k"]
    assert refreshed.confidence == 0.9
    assert refreshed.updated_at_ms >= first_stamp

    exchange(a, b)
    assert {:ok, %{value: "v2", confidence: 0.9}} = BeliefSet.get("k", server: b)
    assert {:ok, %{value: "v2", confidence: 0.9}} = BeliefSet.get("k", server: a)
  end

  test "stats reports beliefs decayed below the confidence floor" do
    s = start_instance(:ord_floor, "nodeF", half_life_ms: 10, confidence_floor: 0.5)

    :ok = BeliefSet.add("fresh", "v", server: s)
    assert BeliefSet.stats(server: s).below_confidence_floor == 0

    Process.sleep(50)
    assert BeliefSet.stats(server: s).below_confidence_floor == 1
  end
end
