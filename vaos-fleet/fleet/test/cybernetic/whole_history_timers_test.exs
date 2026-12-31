defmodule Cybernetic.WholeHistoryTimersTest do
  @moduledoc """
  The two whole-history timers on cursors (2026-12-11): the
  Goldrush `denial_spike` tick and the System 3* audit cycle
  must answer exactly what their whole-chain decodes answered
  — same windows, counts, violations, and reconciliation,
  nothing duplicated or missed across tails — fall back to the
  full read on anything the barrier cannot prove, and never
  queue a tick behind the tick that is running. The cycle's
  full `verify_chain` is not a cursor's to replace and stays.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.System3.ControlSupervisor

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "timers-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, clock_pid} = Agent.start_link(fn -> DateTime.utc_now() end)

    %{
      dir: Path.join(dir, "audit"),
      clock_pid: clock_pid,
      clock: fn -> Agent.get(clock_pid, & &1) end
    }
  end

  defp start_log(dir, clock) do
    {:ok, pid} = Log.start_link(dir: dir, clock: clock)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    pid
  end

  defp set_clock(pid, datetime), do: Agent.update(pid, fn _ -> datetime end)

  defp record_at(clock_pid, datetime, type, payload) do
    set_clock(clock_pid, datetime)
    {:ok, _seq} = Log.record_sync(type, payload)
  end

  defp start_engine(opts) do
    {:ok, pid} =
      Engine.start_link(
        Keyword.merge(
          [
            rules: [
              %{
                name: "denial_spike",
                evaluator: :denial_spike,
                mode: :shadow,
                params: %{window_s: 600, min_denials: 2, min_share: 0.2}
              }
            ],
            tick_ms: 3_600_000,
            summary_flush_ms: 3_600_000,
            tap_inputs: false
          ],
          opts
        )
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    pid
  end

  defp rule_matches do
    Log.entries_between() |> Enum.filter(&(&1["type"] == "rule_match"))
  end

  test "denial_spike judges the same window over tails, nothing duplicated or missed",
       %{dir: dir, clock_pid: clock_pid, clock: clock} do
    start_log(dir, clock)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    # One denial an hour old (outside the 600 s window), one
    # fresh, and history that is not denials at all.
    record_at(clock_pid, DateTime.add(now, -3600, :second), :budget_denial, %{budget_key: "a"})
    record_at(clock_pid, DateTime.add(now, -60, :second), :budget_denial, %{budget_key: "a"})
    for i <- 1..5, do: record_at(clock_pid, now, :drill_event, %{n: i})

    start_engine([])
    assert :ok = Engine.evaluate_now()
    assert rule_matches() == []

    # The second fresh denial arrives in the tail: the match
    # counts exactly the window's two, not the hour-old one
    # and not the tail twice.
    record_at(clock_pid, now, :budget_denial, %{budget_key: "b"})
    assert :ok = Engine.evaluate_now()
    assert [match] = rule_matches()
    assert match["payload"]["window"]["denials"] == 2
    assert match["payload"]["window"]["requests"] == 2

    # An empty tail changes nothing: transition gating holds,
    # no second match is minted from re-read history.
    assert :ok = Engine.evaluate_now()
    assert [_one] = rule_matches()
    assert Engine.get_rules()["denial_spike"].in_match
  end

  test "foreign bytes invalidate the denial cursor to the full read",
       %{dir: dir, clock_pid: clock_pid, clock: clock} do
    start_log(dir, clock)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    record_at(clock_pid, now, :budget_denial, %{budget_key: "a"})

    start_engine([])
    assert :ok = Engine.evaluate_now()
    assert rule_matches() == []

    # Bytes the log did not append (UNI-ro5k runtime
    # corruption): the next append is refused and the log
    # latches corrupt instead of silently extending a
    # broken chain; the second denial never lands.
    file = Path.join(dir, Log.file_name(DateTime.to_date(now)))
    File.write!(file, File.read!(file) <> "not an entry\n")
    set_clock(clock_pid, now)
    assert {:error, :audit_corrupt} = Log.record_sync(:budget_denial, %{budget_key: "b"})
    assert Log.corrupt_detail() != nil

    assert :ok = Engine.evaluate_now()
    assert rule_matches() == []
  end

  test "a tick is scheduled after its work, never queued behind itself",
       %{dir: dir, clock: clock} do
    log_pid = start_log(dir, clock)

    # The log suspended, the first tick (10 ms out) blocks at
    # its barrier call. Scheduled before the work, the next
    # tick would land in the engine's queue 10 ms later and
    # every tick after it back to back; scheduled after, the
    # queue stays empty however long the work takes.
    :sys.suspend(log_pid)
    engine_pid = start_engine(tick_ms: 10)

    wait_until(fn -> Process.info(log_pid, :message_queue_len) == {:message_queue_len, 1} end)
    Process.sleep(100)
    assert Process.info(engine_pid, :message_queue_len) == {:message_queue_len, 0}

    :sys.resume(log_pid)
    assert %{"denial_spike" => _rule} = Engine.get_rules()
  end

  defp wait_until(fun, attempts \\ 200)
  defp wait_until(_fun, 0), do: raise("condition never held")

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(10)
      wait_until(fun, attempts - 1)
    end
  end

  defp cycle_state do
    %ControlSupervisor{
      metrics: %{algedonic_signals: 1},
      audit_cursor: nil,
      audit_retained: [],
      audit_logged_algedonic: 0,
      audit_horizon: nil
    }
  end

  # The reports' own generation time is the one field two
  # builds cannot share.
  defp comparable(report), do: Map.delete(report, :timestamp)

  test "successive audit cycles equal the full report, across tails and a stepped-back clock",
       %{dir: dir, clock_pid: clock_pid, clock: clock} do
    start_log(dir, clock)
    base = DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")
    at = fn seconds -> DateTime.add(base, seconds, :second) end

    # History before the first period, algedonic included: the
    # reconciliation total is whole-chain, the period is not.
    record_at(clock_pid, at.(-7200), :algedonic_signal, %{signal_type: :pain, source: :s1})
    record_at(clock_pid, at.(-30), :algedonic_signal, %{signal_type: :pain, source: :s1})
    record_at(clock_pid, at.(-20), :intervention, %{outcome: "ok:throttled"})
    record_at(clock_pid, at.(-10), :budget_denial, %{budget_key: "a"})
    set_clock(clock_pid, base)

    state = cycle_state()
    {cycle, state} = ControlSupervisor.build_cycle_audit_report(state, at.(-60), base)

    assert comparable(cycle) ==
             comparable(ControlSupervisor.build_audit_report(state, at.(-60), base))

    assert cycle.events.total == 3
    assert cycle.reconciliation.algedonic_signals.logged_total == 2
    assert cycle.compliance.chain_verified

    # The next period's entries arrive in the tail, a violation
    # among them; the first period's are pruned below the new
    # horizon and counted nowhere twice.
    record_at(clock_pid, at.(30), :policy_violation, %{policy_id: "p1"})
    record_at(clock_pid, at.(40), :algedonic_signal, %{signal_type: :pleasure, source: :s2})
    set_clock(clock_pid, at.(90))

    {cycle, state} = ControlSupervisor.build_cycle_audit_report(state, at.(30), at.(90))

    assert comparable(cycle) ==
             comparable(ControlSupervisor.build_audit_report(state, at.(30), at.(90)))

    assert cycle.events.total == 2
    assert [%{type: "policy_violation"}] = cycle.compliance.violations
    refute cycle.compliance.compliant
    assert cycle.reconciliation.algedonic_signals.logged_total == 3

    # An empty tail over a later period is the empty period.
    {cycle, state} = ControlSupervisor.build_cycle_audit_report(state, at.(120), at.(180))

    assert comparable(cycle) ==
             comparable(ControlSupervisor.build_audit_report(state, at.(120), at.(180)))

    assert cycle.events.total == 0
    assert cycle.reconciliation.algedonic_signals.logged_total == 3

    # A clock stepped backwards starts before the retained
    # horizon: the cursor is discarded and the full read
    # answers, pruned entries and all.
    {cycle, _state} = ControlSupervisor.build_cycle_audit_report(state, at.(-60), base)

    assert comparable(cycle) ==
             comparable(ControlSupervisor.build_audit_report(state, at.(-60), base))

    assert cycle.events.total == 3
  end

  test "foreign bytes fall the cycle back to full, and the full verify still says so",
       %{dir: dir, clock_pid: clock_pid, clock: clock} do
    start_log(dir, clock)
    base = DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")
    at = fn seconds -> DateTime.add(base, seconds, :second) end

    record_at(clock_pid, at.(-30), :algedonic_signal, %{signal_type: :pain, source: :s1})
    set_clock(clock_pid, base)

    state = cycle_state()
    {cycle, state} = ControlSupervisor.build_cycle_audit_report(state, at.(-60), base)
    assert cycle.compliance.chain_verified

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    File.write!(file, File.read!(file) <> "not an entry\n")
    set_clock(clock_pid, at.(30))
    assert {:error, :audit_corrupt} = Log.record_sync(:budget_denial, %{budget_key: "a"})
    set_clock(clock_pid, at.(90))

    {cycle, state} = ControlSupervisor.build_cycle_audit_report(state, at.(30), at.(90))

    assert comparable(cycle) ==
             comparable(ControlSupervisor.build_audit_report(state, at.(30), at.(90)))

    assert cycle.events.total == 0
    assert cycle.reconciliation.algedonic_signals.logged_total == 1
    # The counts fell back; the verification was never the
    # cursor's, and it reports the foreign bytes plainly.
    refute cycle.compliance.chain_verified
    assert [{:audit_chain_unverified, _detail}] = cycle.anomalies
  end
end
