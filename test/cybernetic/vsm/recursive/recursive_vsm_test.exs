defmodule Cybernetic.VSM.Recursive.RecursiveVSMTest do
  @moduledoc """
  Phase 5 branch 5 bars (§6) — Recursive's first tests.

  Bar (a)'s before-state is the WC probe P3 execution: the
  pre-fix `spawn_child` died on the string supervisor name
  (`{:error, {:bad_return_value, {{:badmatch, {:error,
  {:invalid_name, ...}}}}}` — preserved in wc5-probes/).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.Recursive.{MiniS2, MiniS5, Supervisor}

  @moduletag timeout: 120_000

  setup do
    dir =
      Path.join(System.tmp_dir!(), "recursive_test_#{:erlang.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})
    Process.put(:audit_clock_agent, clock_agent)

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Supervisor)
    %{audit_dir: dir}
  end

  # Run `fun` with the audit log's clock shifted `hours` into the
  # past, then restore it. Entries recorded inside the block are
  # stamped by the log's own clock (its documented `:clock` option)
  # — the test layer's own stubbing, in place of the struck
  # `opts[:now]` injection in Pipeline.set_status/3 (Q-07): the
  # promotion floors read the recorded timestamps against the
  # real clock, exactly as in production.
  defp with_aged_log(hours, fun) do
    agent = Process.get(:audit_clock_agent)
    Agent.update(agent, fn _offset -> -hours * 3600 end)

    try do
      result = fun.()
      # A call orders after the casts recorded inside the block, so
      # the aged stamps are written before the clock is restored.
      Log.entries_between()
      result
    after
      Agent.update(agent, fn _offset -> 0 end)
    end
  end

  defp eventually(fun, timeout_ms \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(50)
        poll(fun, deadline)
    end
  end

  defp audit_entries(type) do
    Log.entries_between()
    |> Enum.filter(fn e -> e["type"] == Atom.to_string(type) end)
  end

  test "bar (a): spawn_child returns {:ok, pid, child_id} with the full child tree alive and addressable" do
    assert {:ok, pid, child_id} = Supervisor.spawn_child(%{purpose: "bar_a"})
    assert Process.alive?(pid)

    for role <- [:root, :governor, :s1, :s2, :s3, :s4, :s5, :task_sup] do
      found = Supervisor.whereis(child_id, role)
      assert is_pid(found), "role #{role} not registered for #{child_id}"
      assert Process.alive?(found), "role #{role} not alive for #{child_id}"
    end

    assert Supervisor.whereis(child_id, :root) == pid
    assert Enum.any?(Supervisor.list_children(), &(&1.id == child_id))

    assert :ok = Supervisor.kill_child(child_id)
    assert eventually(fn -> Supervisor.whereis(child_id, :root) == nil end)
    refute Enum.any?(Supervisor.list_children(), &(&1.id == child_id))
  end

  test "bar (b): the governor terminates an over-quota child on consecutive violations; the sibling is untouched" do
    assert {:ok, _pid, sibling_id} =
             Supervisor.spawn_child(%{purpose: "sibling"}, %{memory_mb: 256})

    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "hog", governor_check_interval_ms: 100}, %{
               memory_mb: 32
             })

    task_sup = Supervisor.whereis(child_id, :task_sup)
    test_pid = self()

    # Drive the child's subtree past its 32 MB quota with heap
    # allocated inside its own Task.Supervisor, then hold it.
    Task.Supervisor.async_nolink(task_sup, fn ->
      data = List.duplicate(123_456_789, 4_000_000)
      send(test_pid, :allocated)
      Process.sleep(:infinity)
      data
    end)

    assert_receive :allocated, 5_000

    assert eventually(fn -> Supervisor.whereis(child_id, :root) == nil end, 20_000),
           "over-quota child was never terminated"

    violations =
      Enum.filter(audit_entries(:quota_violation), fn e ->
        e["payload"]["child_id"] == child_id
      end)

    assert length(violations) >= 4

    assert Enum.any?(audit_entries(:child_terminated), fn e ->
             e["payload"]["child_id"] == child_id
           end),
           "no :child_terminated audit entry for the over-quota child"

    # The sibling at 256 MB is untouched.
    assert is_pid(Supervisor.whereis(sibling_id, :root))
    assert Process.alive?(Supervisor.whereis(sibling_id, :root))
    assert Enum.any?(Supervisor.list_children(), &(&1.id == sibling_id))
  end

  test "bar (c): metrics come from governor state and live processes, not a random source" do
    assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "metrics"})

    s2 = Supervisor.whereis(child_id, :s2)
    assert :ok = MiniS2.submit(s2, :one)
    assert :ok = MiniS2.submit(s2, :two)
    assert :ok = MiniS2.submit(s2, :three)

    metrics = Supervisor.get_child_metrics(child_id)
    assert metrics.submissions_in_window == 3
    assert metrics.workers_active == 0
    assert is_float(metrics.memory_used_mb) and metrics.memory_used_mb >= 0
    assert metrics.quota_violations == 0
    assert metrics.uptime_seconds >= 0

    # The MiniS2 window is a real seam: a child with rate_limit
    # 2 refuses the third submission inside the window.
    assert {:ok, _pid, limited_id} =
             Supervisor.spawn_child(%{purpose: "limited"}, %{rate_limit: 2})

    limited_s2 = Supervisor.whereis(limited_id, :s2)
    assert :ok = MiniS2.submit(limited_s2)
    assert :ok = MiniS2.submit(limited_s2)
    assert {:error, :rate_limited} = MiniS2.submit(limited_s2)
  end

  test "bar (d): MiniS5 reads the active version at evaluation time; promotion moves the read; no active version fails closed" do
    start_supervised!(Pipeline)
    # The promotion floors run the governance detector
    # (Phase 3 §6.3): without PolicyIntelligence running,
    # set_status refuses with :detector_unavailable.
    start_supervised!(Cybernetic.VSM.System5.PolicyIntelligence)

    s5 =
      case Supervisor.spawn_child(%{purpose: "policy_reader"}) do
        {:ok, _pid, child_id} -> Supervisor.whereis(child_id, :s5)
      end

    policy_id = "mini_s5_#{:erlang.unique_integer([:positive])}"

    # Nothing registered: fail closed.
    assert {:error, :no_active_policy} = MiniS5.evaluate(s5, policy_id)

    # v1 through the Phase 3 lifecycle (shadow verdict seeded,
    # as in Phase 3's own bars).
    assert {:ok, 1} = Pipeline.register(policy_id, "allow")
    promote!(policy_id, 1)

    assert {:ok, artifact_v1} = MiniS5.evaluate(s5, policy_id)
    assert artifact_v1.version == 1

    # An update is born into the lifecycle, not active: the
    # read still returns v1.
    assert {:ok, 2} = Pipeline.register(policy_id, "deny")
    seed_verdict(policy_id, 2)

    with_aged_log(25, fn ->
      :ok = Pipeline.set_status(policy_id, :shadow, version: 2)
    end)

    assert {:ok, still_v1} = MiniS5.evaluate(s5, policy_id)
    assert still_v1.version == 1

    # Promote the update: the next read returns v2.
    :ok = Pipeline.set_status(policy_id, :active, version: 2)
    assert {:ok, artifact_v2} = MiniS5.evaluate(s5, policy_id)
    assert artifact_v2.version == 2
  end

  defp seed_verdict(id, version) do
    Log.record(:policy_shadow_verdict, %{
      artifact_id: id,
      version: version,
      seam: "test",
      verdict: "allow",
      input_digest: "seeded",
      active_verdict: nil
    })

    # record/2 is a cast; give it a beat to land before the
    # Pipeline's floors read the log.
    Process.sleep(50)
  end

  defp promote!(id, version) do
    seed_verdict(id, version)
    with_aged_log(25, fn -> :ok = Pipeline.set_status(id, :shadow, version: version) end)
    :ok = Pipeline.set_status(id, :active, version: version)
  end
end
