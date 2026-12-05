defmodule Cybernetic.Goldrush.EngineRecalibrationTest do
  @moduledoc """
  Phase 2 bars added by the WC recalibration (ruled
  2026-11-28), at the Engine:

  - The raw-input tap (G5): while any rule is `:shadow`, the
    Engine records its inputs as `:raw_input` audit entries so
    the first shadow period is captured for fixture replay; an
    all-active engine records nothing.
  - Window accounting (G4): summaries count evaluated windows
    and traffic-bearing windows separately - a window with no
    inputs is evaluated but not traffic-bearing.
  - Declared drills (G4): `declare_drill/2` records the drill
    window, and a match inside it counts as a drill match in
    ShadowReport.
  - Denial completions (G3): usage events the Router marks
    `status: :error` do not count as completed requests for
    `denial_spike`'s share; successful ones do.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Goldrush.ShadowReport

  @burst [:cybernetic, :work, :finished]
  @usage [:cybernetic, :s4, :usage]

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "engine-recalibration-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      stop_if_running(Engine)
      stop_pid(log_pid)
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

  defp start_engine(opts) do
    stop_if_running(Engine)
    {:ok, pid} = Engine.start_link(opts)
    pid
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp work(count) do
    for _ <- 1..count do
      :telemetry.execute(@burst, %{duration: 100}, %{})
    end

    :sys.get_state(Engine)
    :ok
  end

  test "raw-input tap records inputs while a rule is shadow, and nothing when all rules are active" do
    rule = %{
      name: "burst_traffic",
      evaluator: :burst_traffic,
      mode: :shadow,
      params: %{window_s: 60, min_count: 100}
    }

    start_engine(rules: [rule], tick_ms: 60_000)
    work(3)

    tapped = entries("raw_input")
    assert length(tapped) == 3
    assert hd(tapped)["payload"]["event"] == "cybernetic.work.finished"

    start_engine(rules: [%{rule | mode: :active}], tick_ms: 60_000)
    work(2)

    assert length(entries("raw_input")) == 3
  end

  test "window accounting: traffic-bearing windows are counted separately from evaluated windows" do
    start_engine(
      rules: [
        %{
          name: "burst_traffic",
          evaluator: :burst_traffic,
          mode: :shadow,
          params: %{window_s: 1, min_count: 5, multiplier: 3}
        }
      ],
      tick_ms: 50,
      summary_flush_ms: 3_600_000
    )

    # Traffic only in the first one-second window.
    work(3)
    Process.sleep(2_300)
    Engine.flush_summaries()

    summaries =
      entries("rule_evaluation_summary")
      |> Enum.filter(&(&1["payload"]["rule"] == "burst_traffic"))

    assert length(summaries) == 1
    summary = hd(summaries)["payload"]
    assert summary["windows"] >= 2
    assert summary["traffic_bearing_windows"] == 1
  end

  test "declared drills are recorded and matches inside them count as drill matches" do
    start_engine(
      rules: [
        %{
          name: "burst_traffic",
          evaluator: :burst_traffic,
          mode: :shadow,
          params: %{window_s: 60, min_count: 5, multiplier: 3}
        }
      ],
      tick_ms: 60_000
    )

    assert {:error, :unknown_rule} = Engine.declare_drill("no_such_rule", 1_000)
    assert :ok = Engine.declare_drill("burst_traffic", 60_000)
    assert length(entries("drill_declared")) == 1

    work(10)
    assert length(entries("rule_match")) == 1

    stats = ShadowReport.compute(Log.entries_between())
    assert stats["burst_traffic"].drill_matches == 1
    assert stats["burst_traffic"].matches == 1
  end

  test "denial_spike: error-status usage does not dilute the denial share; success does" do
    start_engine(
      rules: [
        %{
          name: "denial_spike",
          evaluator: :denial_spike,
          mode: :shadow,
          params: %{window_s: 60, min_denials: 5, min_requests: 1, max_denial_share: 0.5}
        }
      ],
      tick_ms: 60_000
    )

    for _ <- 1..10 do
      Log.record(:budget_denial, %{
        budget_key: "s4_llm",
        resource_type: "llm",
        reason: "exhausted"
      })
    end

    _ = Log.head()

    # Ten failed Router calls: visible as usage, but they are
    # not completions, so the share stays 10/10 and the rule
    # fires.
    for _ <- 1..10 do
      :telemetry.execute(@usage, %{tokens_in: 0, tokens_out: 0}, %{
        provider: :test,
        status: :error
      })
    end

    :sys.get_state(Engine)
    Engine.evaluate_now()

    matches =
      entries("rule_match") |> Enum.filter(&(&1["payload"]["rule"] == "denial_spike"))

    assert length(matches) == 1
    assert hd(matches)["payload"]["window"]["requests"] == 10

    # Thirty successful completions dilute the share to 10/40;
    # the verdict clears and no second match is recorded.
    for _ <- 1..30 do
      :telemetry.execute(@usage, %{tokens_in: 10, tokens_out: 5}, %{
        provider: :test,
        status: :success
      })
    end

    :sys.get_state(Engine)
    Engine.evaluate_now()

    matches =
      entries("rule_match") |> Enum.filter(&(&1["payload"]["rule"] == "denial_spike"))

    assert length(matches) == 1
  end
end
