defmodule Cybernetic.VSM.System5.AlgedonicWitnessTest do
  @moduledoc """
  Mop-up M7 bars (design §6, gates G6–G8):

  - both delivery shapes (AMQP-consumer-shaped: operation "default"
    with the type in the payload; Policy-shaped: operation "unknown")
    return {:ok, :recorded} and write exactly one :algedonic_signal
    audit entry carrying S3's payload keys and the signal's id;
  - S5-witnessed entries at ReviewCycle's storm threshold produce
    the algedonic_storm finding in the review report;
  - a repeat arrival writes exactly one :algedonic_duplicate, returns
    {:ok, :duplicate}, and adds no second :algedonic_signal (the
    storm count does not inflate);
  - non-algedonic traffic is untouched: unknown operations still
    return {:error, :unknown_operation} and default operations still
    fall through to the default handler;
  - with the witness not running, an algedonic arrival fails closed
    with {:error, :witness_unavailable}.
  """

  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.System5.AlgedonicWitness
  alias Cybernetic.VSM.System5.MessageHandler
  alias Cybernetic.VSM.System5.PolicyIntelligence
  alias Cybernetic.VSM.System5.ReviewCycle
  alias Cybernetic.VSM.System5.SOPEngine

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "algedonic-witness-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)
    restart_witness()

    on_exit(fn ->
      stop_if_running(AlgedonicWitness)
      stop_if_running(ReviewCycle)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "consumer-shaped arrival (operation \"default\") is witnessed with S3's entry shape" do
    payload = %{
      "type" => "algedonic.pain",
      "intensity" => 0.9,
      "source_system" => "s1",
      "signal_id" => "sig-consumer-1"
    }

    assert {:ok, :recorded} = MessageHandler.handle_message("default", payload, %{})

    [entry] = entries_of_type("algedonic_signal")
    assert entry["payload"]["signal_id"] == "sig-consumer-1"
    assert entry["payload"]["signal_type"] == "pain"
    assert entry["payload"]["intensity"] == 0.9
    assert entry["payload"]["source"] == "s1"
  end

  test "Policy-shaped arrival (operation \"unknown\") is witnessed the same way" do
    payload = %{
      "type" => "algedonic.pleasure",
      "severity" => "euphoric",
      "source_system" => "s4",
      "signal_id" => "sig-policy-1"
    }

    assert {:ok, :recorded} = MessageHandler.handle_message("unknown", payload, %{})

    [entry] = entries_of_type("algedonic_signal")
    assert entry["payload"]["signal_id"] == "sig-policy-1"
    assert entry["payload"]["signal_type"] == "pleasure"
    assert entry["payload"]["intensity"] == 0.95
    assert entry["payload"]["source"] == "s4"
  end

  test "the \"algedonic\" operation shape is recognised" do
    payload = %{"signal_type" => "pain", "intensity" => 0.7, "signal_id" => "sig-op-1"}

    assert {:ok, :recorded} = MessageHandler.handle_message("algedonic", payload, %{})

    [entry] = entries_of_type("algedonic_signal")
    assert entry["payload"]["signal_id"] == "sig-op-1"
    assert entry["payload"]["signal_type"] == "pain"
  end

  test "a repeat arrival is a witnessed duplicate and never a second signal" do
    payload = %{
      "type" => "algedonic.pain",
      "intensity" => 0.9,
      "source_system" => "s1",
      "signal_id" => "sig-dup-1"
    }

    assert {:ok, :recorded} = MessageHandler.handle_message("default", payload, %{})
    assert {:ok, :duplicate} = MessageHandler.handle_message("default", payload, %{})

    assert length(entries_of_type("algedonic_signal")) == 1

    [duplicate] = entries_of_type("algedonic_duplicate")
    assert duplicate["payload"]["signal_id"] == "sig-dup-1"
    assert duplicate["payload"]["origin"] == "s1"
    assert duplicate["payload"]["via"] == "system5"
  end

  test "witnessed entries cross ReviewCycle's storm threshold; duplicates do not inflate it" do
    start_if_needed(SOPEngine)
    start_if_needed(PolicyIntelligence)
    restart_review_cycle()

    for i <- 1..3 do
      payload = %{
        "type" => "algedonic.pain",
        "intensity" => 0.9,
        "source_system" => "s1",
        "signal_id" => "sig-storm-#{i}"
      }

      assert {:ok, :recorded} = MessageHandler.handle_message("default", payload, %{})
    end

    # One duplicate arrival: witnessed, but the signal count stays 3.
    dup = %{
      "type" => "algedonic.pain",
      "intensity" => 0.9,
      "source_system" => "s1",
      "signal_id" => "sig-storm-1"
    }

    assert {:ok, :duplicate} = MessageHandler.handle_message("default", dup, %{})

    {:ok, report} = ReviewCycle.run_cycle(window(storm_threshold: 3))

    storms =
      Enum.filter(report.findings, &(&1.evidence.kind == "algedonic_storm"))

    assert length(storms) == 1
    [storm] = storms
    assert storm.evidence.count == 3
  end

  test "non-algedonic traffic is untouched by the pre-case" do
    assert {:error, :unknown_operation} =
             MessageHandler.handle_message("unknown", %{"type" => "something_else"}, %{})

    assert :ok = MessageHandler.handle_message("default", %{"type" => "something_else"}, %{})

    assert entries_of_type("algedonic_signal") == []
    assert entries_of_type("algedonic_duplicate") == []
  end

  test "witness down: an algedonic arrival fails closed" do
    stop_if_running(AlgedonicWitness)
    assert Process.whereis(AlgedonicWitness) == nil

    payload = %{"type" => "algedonic.pain", "signal_id" => "sig-down-1"}

    assert {:error, :witness_unavailable} =
             MessageHandler.handle_message("default", payload, %{})

    assert entries_of_type("algedonic_signal") == []
  end

  ## Helpers

  defp window(extra \\ []) do
    from = DateTime.add(DateTime.utc_now(), -3600, :second)
    to = DateTime.add(DateTime.utc_now(), 60, :second)
    Keyword.merge([from: from, to: to], extra)
  end

  defp entries_of_type(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp fresh_log(dir) do
    stop_if_running(Log)
    {:ok, _pid} = Log.start_link(dir: dir)
    :ok
  end

  defp restart_witness do
    stop_if_running(AlgedonicWitness)
    {:ok, _pid} = AlgedonicWitness.start_link([])
    :ok
  end

  defp restart_review_cycle do
    stop_if_running(ReviewCycle)
    {:ok, _pid} = ReviewCycle.start_link(schedule: false)
    :ok
  end

  defp start_if_needed(module) do
    if Process.whereis(module) == nil do
      {:ok, _pid} = module.start_link([])
    end

    :ok
  end

  defp stop_if_running(module) do
    case Process.whereis(module) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid)
    end
  end
end
