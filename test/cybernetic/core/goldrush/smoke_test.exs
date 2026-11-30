defmodule Cybernetic.Core.Goldrush.SmokeTest do
  use ExUnit.Case

  alias Cybernetic.Core.Goldrush.Pipeline
  alias Cybernetic.Core.Goldrush.Plugins.TelemetryAlgedonic

  setup do
    # Ensure Pipeline is started (may be started by Application or needs manual start)
    pipeline_pid =
      case GenServer.whereis(Pipeline) do
        nil ->
          {:ok, pid} = Pipeline.start_link([])
          pid

        existing_pid ->
          existing_pid
      end

    # Restart the algedonic plugin for a clean aggregation window:
    # its metrics accumulate for the life of the process and it
    # emits only on zone transitions, so a shared instance would
    # make the signal assertions below order-dependent.
    algedonic_pid = fresh_algedonic()

    {:ok, pipeline: pipeline_pid, algedonic: algedonic_pid}
  end

  defp fresh_algedonic do
    case GenServer.whereis(TelemetryAlgedonic) do
      nil -> :ok
      pid -> GenServer.stop(pid)
    end

    case GenServer.whereis(TelemetryAlgedonic) do
      nil ->
        {:ok, pid} = TelemetryAlgedonic.start_link([])
        pid

      pid ->
        pid
    end
  end

  # The plugin emits its signals as telemetry events; capture them
  # into the test process mailbox.
  defp attach_algedonic(test_pid) do
    id = "smoke-algedonic-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      id,
      [[:goldrush, :algedonic, :pain], [:goldrush, :algedonic, :pleasure]],
      fn event, measurements, metadata, _config ->
        send(test_pid, {:algedonic_signal, event, measurements, metadata})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  test "failing work emits algedonic :pain, recovery emits :pleasure" do
    attach_algedonic(self())

    # The plugin counts only the AMQP dispatch events (Phase 2,
    # §5.2): :processed is a success, :error a failure. Five
    # failures put the window's success_rate at 0.0, below the
    # 0.3 pain threshold.
    for i <- 1..5 do
      :telemetry.execute(
        [:amqp, :message, :error],
        %{duration: 300 + i * 10},
        %{request_id: "req_#{i}"}
      )
    end

    assert_receive {:algedonic_signal, [:goldrush, :algedonic, :pain], measurements, metadata},
                   1_000

    # The signal fires on the transition into the pain zone — the
    # first failure already puts the rate at 0.0 — so its metrics
    # snapshot predates the remaining failures.
    assert measurements.success_rate == 0.0
    assert metadata.type == "algedonic.pain"
    assert metadata.metrics.failure == 1
    assert metadata.metrics.success == 0

    # Enough successes to push the window's success_rate above the
    # 0.95 pleasure threshold: 100 successes against 5 failures.
    for i <- 1..100 do
      :telemetry.execute(
        [:amqp, :message, :processed],
        %{duration: 10 + i},
        %{request_id: "req_fast_#{i}"}
      )
    end

    assert_receive {:algedonic_signal, [:goldrush, :algedonic, :pleasure], measurements,
                    metadata},
                   1_000

    # The pleasure signal fires at the crossing: the 96th success
    # is the first that lifts the rate above 0.95 (96/101).
    assert measurements.success_rate > 0.95
    assert metadata.type == "algedonic.pleasure"
    assert metadata.metrics.success == 96
    assert metadata.metrics.failure == 5
  end

  test "algedonic pain signal aggregates the fed events' metrics" do
    attach_algedonic(self())

    # Emit one failing dispatch with rich per-event context. The
    # plugin aggregates events into window metrics — the signal
    # carries the aggregates (counts, success rate, average
    # latency), not the per-event context.
    context = %{
      user_id: "user_123",
      session_id: "sess_456",
      action: "database_query",
      tags: ["slow", "critical"]
    }

    :telemetry.execute([:amqp, :message, :error], %{duration: 500}, context)

    assert_receive {:algedonic_signal, [:goldrush, :algedonic, :pain], measurements, metadata},
                   1_000

    assert measurements.success_rate == 0.0
    assert metadata.type == "algedonic.pain"
    assert metadata.metrics.failure == 1
    assert metadata.metrics.success == 0
    assert metadata.avg_latency == 500.0
    assert is_list(metadata.recommendations)
  end

  test "multiple plugins in pipeline" do
    attach_algedonic(self())

    # Emit various events across the pipeline's event families
    :telemetry.execute(
      [:cybernetic, :request, :start],
      %{system_time: System.system_time()},
      %{request_id: "multi_001"}
    )

    :telemetry.execute(
      [:cybernetic, :request, :stop],
      %{duration: 150, success: true},
      %{request_id: "multi_001", response_code: 200}
    )

    :telemetry.execute(
      [:cybernetic, :cache, :hit],
      %{latency: 5},
      %{key: "user:123", size: 1024}
    )

    :telemetry.execute(
      [:cybernetic, :cache, :miss],
      %{latency: 50},
      %{key: "user:456"}
    )

    # The pipeline survives the mixed event load
    assert Process.alive?(GenServer.whereis(Pipeline))
    assert Process.alive?(GenServer.whereis(TelemetryAlgedonic))

    # And the algedonic plugin still processes its counted events
    # afterwards: three failures drive the window to pain.
    for i <- 1..3 do
      :telemetry.execute([:amqp, :message, :error], %{duration: 400}, %{
        request_id: "multi_fail_#{i}"
      })
    end

    assert_receive {:algedonic_signal, [:goldrush, :algedonic, :pain], measurements, _metadata},
                   1_000

    assert measurements.success_rate == 0.0
  end
end
