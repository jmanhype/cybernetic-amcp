defmodule Cybernetic.Goldrush.EngineShadowTest do
  @moduledoc """
  Phase 2 (§2, §6.3, §8) Engine bars:

  - Shadow end-to-end: a synthetic burst matching `burst_traffic`
    in `:shadow` lands a `:rule_match` in the audit log and zero
    `:algedonic_signal`s; after a gated promotion via
    `set_mode/2`, the same burst produces exactly one
    `:algedonic_signal` carrying the rule's signal_id.
  - The promotion gate fails closed at the Engine: a rule with
    no fixture evidence and an FP-only label history cannot be
    promoted (recalibrated bar, WC G4).
  - `denial_spike` reads its denials from the audit log;
    `cost_anomaly` and `tool_failure_burst` fire on their §6
    inputs - all in shadow, all verdict-only.
  - Pipeline funnel: slow work through the real Pipeline yields
    one gated signal with origin `:goldrush_pipeline`; fifty
    more slow jobs in the same episode yield no more.
  - Aggregator hook (IP-09): a rule match appears in
    CentralAggregator's next `:facts` summary.

  Burst events use duration 100 ms - above the Pipeline's
  pleasure threshold and below its pain threshold - so the
  Pipeline (started by other suites and left running) stays
  out of the burst assertions.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.Aggregator.CentralAggregator
  alias Cybernetic.Core.Goldrush.Pipeline
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.System3.ControlSupervisor

  @burst [:cybernetic, :work, :finished]

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "engine-shadow-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)
    fresh(ControlSupervisor)

    on_exit(fn ->
      stop_if_running(Engine)
      Application.delete_env(:cybernetic, :goldrush_promotion)
      stop_pid(log_pid)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  # Starts a fresh instance of a named GenServer (stopping any
  # instance an earlier suite left running).
  defp fresh(module) do
    case Process.whereis(module) do
      nil ->
        {:ok, pid} = module.start_link([])
        pid

      existing ->
        GenServer.stop(existing)
        {:ok, pid} = module.start_link([])
        pid
    end
  end

  # Teardown stops race the linked test process's own exit:
  # a process checked alive microseconds earlier can already
  # be gone when the stop lands. Tolerate that - the goal is
  # "not running afterwards", not the stop itself.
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

  defp burst(count, duration \\ 100) do
    for _ <- 1..count do
      :telemetry.execute(@burst, %{duration: duration}, %{})
    end

    :sys.get_state(Engine)
    :ok
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp rule_matches(rule) do
    entries("rule_match") |> Enum.filter(&(&1["payload"]["rule"] == rule))
  end

  defp signals, do: entries("algedonic_signal")

  defp await_entries(type, count, attempts \\ 100) do
    found = entries(type)

    if length(found) >= count or attempts == 0 do
      found
    else
      Process.sleep(20)
      await_entries(type, count, attempts - 1)
    end
  end

  # The recalibrated bar at test scale: same shape, small
  # numbers. Production defaults are the ruled ones (fixtures
  # >= 100 windows / >= 30 TP / >= 30 near-miss, online >= 14
  # days / >= 200 traffic windows / >= 10 matches).
  defp lower_bar do
    Application.put_env(:cybernetic, :goldrush_promotion, %{
      fixture_min_windows: 1,
      fixture_min_true_positives: 1,
      fixture_min_near_miss: 0,
      fixture_max_fp_share: 0.05,
      online_min_days: 0,
      online_min_traffic_windows: 0,
      online_min_matches: 1,
      online_max_fp_share: 0.05,
      label_sample_every: 1
    })
  end

  test "shadow burst records a verdict and no signal; promoted, the same burst emits exactly one" do
    lower_bar()

    start_engine(
      rules: [
        %{
          name: "burst_traffic",
          evaluator: :burst_traffic,
          mode: :shadow,
          # min_count 10 against a 60-event burst: the wide
          # headroom keeps a load-slowed burst (executes
          # spanning the 1 s trailing window, count dipping
          # as early events age out) from re-arming and
          # firing a second transition.
          params: %{window_s: 1, min_count: 10, multiplier: 3}
        }
      ],
      tick_ms: 100
    )

    test_pid = self()

    :telemetry.attach(
      "engine-test-match-#{System.unique_integer([:positive])}",
      [:cybernetic, :goldrush, :match],
      fn _event, _meas, meta, _cfg -> send(test_pid, {:match_telemetry, meta[:rule]}) end,
      nil
    )

    # Shadow half: the burst matches, the verdict is recorded,
    # the match telemetry fires - and no signal reaches S3.
    burst(60)

    matches = await_entries("rule_match", 1)
    assert length(matches) == 1
    assert hd(matches)["payload"]["mode"] == "shadow"
    assert_received {:match_telemetry, "burst_traffic"}
    assert signals() == []
    assert ControlSupervisor.get_status().metrics.algedonic_signals == 0

    # Build the promotion evidence: label the verdict
    # confirmed, record fixture evidence (the recalibrated bar
    # is fixtures-primary), and flush the evaluation summary.
    seq = hd(matches)["seq"]

    Log.record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: seq,
      label: :confirmed,
      actor: "test"
    })

    Log.record(:fixture_run, %{
      rule: "burst_traffic",
      evaluated_windows: 10,
      true_positives: 1,
      false_positives: 0,
      false_negatives: 0,
      near_miss_negatives: 0,
      recorded_by: "test"
    })

    _ = Log.head()
    Engine.flush_summaries()

    assert :ok = Engine.set_mode("burst_traffic", :active, actor: "test")

    mode_changes = await_entries("rule_mode_changed", 1)
    assert length(mode_changes) == 1
    change = hd(mode_changes)
    assert change["payload"]["from"] == "shadow"
    assert change["payload"]["to"] == "active"
    assert change["payload"]["stats"]["matches"] == 1
    assert change["payload"]["stats"]["fp_share"] == 0.0
    # The snapshot prints its denominators: zero incidents, so
    # recall is stated to rest on fixtures.
    assert change["payload"]["stats"]["incidents"] == 0
    assert change["payload"]["stats"]["recall_basis"] == "fixtures_only"
    assert change["payload"]["stats"]["fixtures"]["true_positives"] == 1

    # Let the 1 s window slide so the rule leaves its match
    # state, then run the same burst again.
    Process.sleep(1_200)
    Engine.evaluate_now()
    burst(60)

    emitted = await_entries("algedonic_signal", 1)
    assert length(emitted) == 1
    signal = hd(emitted)
    assert signal["payload"]["source"] == "goldrush_engine"
    assert ControlSupervisor.get_status().metrics.algedonic_signals == 1

    # The active match's verdict carries the emitted signal's id.
    active_match =
      entries("rule_match")
      |> Enum.filter(&(&1["payload"]["mode"] == "active"))
      |> hd()

    assert active_match["payload"]["would_be_signal"]["signal_id"] ==
             signal["payload"]["signal_id"]
  end

  test "promotion refuses a rule with no fixture evidence and an FP-only label history" do
    lower_bar()

    start_engine(
      rules: [
        %{
          name: "burst_traffic",
          evaluator: :burst_traffic,
          mode: :shadow,
          params: %{window_s: 1, min_count: 5, multiplier: 3}
        }
      ],
      tick_ms: 60_000
    )

    # 30 events against min_count 5: same re-arm headroom as
    # the shadow/promotion test above.
    burst(30)
    matches = await_entries("rule_match", 1)
    assert length(matches) == 1

    Log.record(:rule_label, %{
      rule: "burst_traffic",
      target_seq: hd(matches)["seq"],
      label: :false_positive,
      actor: "test"
    })

    _ = Log.head()
    Engine.flush_summaries()

    assert {:error, reasons} = Engine.set_mode("burst_traffic", :active, actor: "test")
    assert :fixture_evidence_missing in reasons
    assert :online_fp_share_exceeded in reasons
    assert Engine.get_rules()["burst_traffic"].mode == :shadow
    assert entries("rule_mode_changed") == []
    assert signals() == []
  end

  test "denial_spike fires on audit-log budget denials, in shadow" do
    start_engine(
      rules: [%{name: "denial_spike", evaluator: :denial_spike, mode: :shadow}],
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
    Engine.evaluate_now()

    matches = rule_matches("denial_spike")
    assert length(matches) == 1
    assert hd(matches)["payload"]["window"]["denials"] == 10
    assert signals() == []
  end

  test "cost_anomaly and tool_failure_burst fire on their inputs, in shadow" do
    start_engine(
      rules: [
        %{name: "cost_anomaly", evaluator: :cost_anomaly, mode: :shadow},
        %{name: "tool_failure_burst", evaluator: :tool_failure_burst, mode: :shadow}
      ],
      tick_ms: 60_000
    )

    # 12_000 tokens in the hour crosses the 10_000 floor (the
    # trailing-24h median is zero on a fresh engine).
    for _ <- 1..12 do
      :telemetry.execute([:cybernetic, :s4, :usage], %{tokens_in: 600, tokens_out: 400}, %{
        provider: :test
      })
    end

    # Four failed MCP invocations inside five minutes.
    for _ <- 1..4 do
      :telemetry.execute(
        [:cybernetic, :mcp, :tool, :invocation],
        %{duration: 5},
        %{tool: "vsm_query", success: false}
      )
    end

    :sys.get_state(Engine)

    cost = rule_matches("cost_anomaly")
    assert length(cost) == 1
    assert hd(cost)["payload"]["window"]["tokens_last_hour"] >= 10_000

    failures = rule_matches("tool_failure_burst")
    assert length(failures) == 1
    assert hd(failures)["payload"]["window"]["failures"] == 4

    assert signals() == []
  end

  test "pipeline funnel: fifty slow jobs in one episode produce one gated signal" do
    fresh(Pipeline)

    start_engine(
      rules: [
        %{name: "burst_traffic", evaluator: :burst_traffic, mode: :shadow},
        %{name: "high_latency", evaluator: :high_latency, mode: :shadow}
      ],
      tick_ms: 60_000
    )

    # One slow job through the real Pipeline: LatencyToAlgedonic
    # calls it pain at 300 ms; the funnel gates it into S3 once.
    burst(1, 300)
    :sys.get_state(Pipeline)
    :sys.get_state(Engine)

    emitted = await_entries("algedonic_signal", 1)
    assert length(emitted) == 1
    assert hd(emitted)["payload"]["source"] == "goldrush_pipeline"

    # Fifty more slow jobs, same episode: the funnel's
    # transition gate holds - still exactly one signal. (The
    # burst rule crosses its threshold too, but it is shadow:
    # a verdict, not a signal.)
    burst(50, 300)
    :sys.get_state(Pipeline)
    :sys.get_state(Engine)
    :sys.get_state(ControlSupervisor)
    Process.sleep(100)

    assert length(signals()) == 1
    assert ControlSupervisor.get_status().metrics.algedonic_signals == 1
    assert length(rule_matches("burst_traffic")) == 1
  end

  test "aggregator hook: a rule match appears in the next :facts summary" do
    fresh(CentralAggregator)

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

    test_pid = self()

    :telemetry.attach(
      "engine-test-facts-#{System.unique_integer([:positive])}",
      [:cybernetic, :aggregator, :facts],
      fn _event, meas, _meta, _cfg -> send(test_pid, {:facts, meas.facts}) end,
      nil
    )

    burst(10)
    assert length(rule_matches("burst_traffic")) == 1

    GenServer.cast(CentralAggregator, :tick)

    assert_receive {:facts, facts}, 2_000

    assert Enum.any?(facts, fn fact ->
             String.contains?(fact["source"], "goldrush") and
               String.contains?(fact["source"], "match") and fact["count"] >= 1
           end)
  end
end
