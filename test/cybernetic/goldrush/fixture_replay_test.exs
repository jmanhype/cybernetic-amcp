defmodule Cybernetic.Goldrush.FixtureReplayTest do
  @moduledoc """
  Phase 2 G5 closer, end to end: a shadow Engine's raw-input
  tap captures a real traffic period; FixtureReplay replays
  the captured inputs against declared incident windows and
  computes the fixture statistics the recalibrated promotion
  bar consumes - a burst window is a true positive, a quiet
  incident window is a false negative, a just-under-threshold
  bucket is a near-miss negative - and records the
  `:fixture_run` into the source log.

  Replay refuses to run while a log (or engine) is already
  running: the audit log has one writer.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Goldrush.FixtureReplay

  @burst [:cybernetic, :work, :finished]
  @rule %{
    name: "burst_traffic",
    evaluator: :burst_traffic,
    mode: :shadow,
    params: %{window_s: 1, min_count: 5, multiplier: 3}
  }

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "fixture-replay-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)

    on_exit(fn ->
      stop_if_running(Engine)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  # See EngineShadowTest: teardown stops race the linked
  # test process's exit; tolerate an already-dead pid.
  defp stop_if_running(module) do
    case Process.whereis(module) do
      nil -> :ok
      pid -> stop_pid(pid)
    end
  end

  defp stop_pid(pid) do
    if Process.alive?(pid) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  # Emit inside a single epoch-second bucket: the burst rule
  # counts per-second buckets, so a burst straddling a boundary
  # would split.
  defp align_bucket do
    if rem(System.system_time(:millisecond), 1_000) > 300 do
      Process.sleep(750)
    end

    :ok
  end

  defp iso(ms) do
    ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()
  end

  test "replay refuses while a log is running", %{dir: dir} do
    {:ok, _pid} = Log.start_link(dir: dir)
    assert {:error, :log_running} = FixtureReplay.run(dir, rules: [@rule])
  end

  test "captured shadow traffic replays into hand-checkable fixture statistics", %{dir: dir} do
    {:ok, log_pid} = Log.start_link(dir: dir)
    {:ok, engine_pid} = Engine.start_link(rules: [@rule], tick_ms: 50)

    # Bucket A: a real burst (10 completions in one second).
    align_bucket()
    burst_start = System.system_time(:millisecond)
    for _ <- 1..10, do: :telemetry.execute(@burst, %{duration: 100}, %{})
    :sys.get_state(Engine)

    # Bucket B, over a second later: a near miss (4 of 5).
    Process.sleep(1_150)
    align_bucket()
    for _ <- 1..4, do: :telemetry.execute(@burst, %{duration: 100}, %{})
    :sys.get_state(Engine)

    # Bucket C: quiet - the incident window nobody fired on.
    Process.sleep(1_150)
    quiet_at = System.system_time(:millisecond)

    tapped = Log.entries_between() |> Enum.filter(&(&1["type"] == "raw_input"))
    assert length(tapped) == 14

    Log.record(:incident_label, %{
      rule: "burst_traffic",
      label: "incident",
      incident_start: iso(burst_start - 200),
      incident_end: iso(burst_start + 800),
      actor: "test"
    })

    # The quiet window starts at quiet_at itself: bucket B
    # ended at least 150 ms earlier, so the window cannot
    # swallow the near-miss bucket into an incident bucket.
    Log.record(:incident_label, %{
      rule: "burst_traffic",
      label: "incident",
      incident_start: iso(quiet_at),
      incident_end: iso(quiet_at + 300),
      actor: "test"
    })

    _ = Log.head()
    GenServer.stop(engine_pid)
    GenServer.stop(log_pid)

    assert {:ok, stats} = FixtureReplay.run(dir, rules: [@rule])
    burst = stats["burst_traffic"]

    assert burst.true_positives == 1
    assert burst.false_negatives == 1
    assert burst.false_positives == 0
    assert burst.near_miss_negatives >= 1
    assert burst.evaluated_windows >= 2

    # The run recorded its evidence into the source log.
    {:ok, verify_pid} = Log.start_link(dir: dir)

    fixture_runs =
      Log.entries_between()
      |> Enum.filter(&(&1["type"] == "fixture_run" and &1["payload"]["rule"] == "burst_traffic"))

    assert length(fixture_runs) == 1
    assert hd(fixture_runs)["payload"]["true_positives"] == 1
    assert hd(fixture_runs)["payload"]["false_negatives"] == 1

    GenServer.stop(verify_pid)
  end
end
