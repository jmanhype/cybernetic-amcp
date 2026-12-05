defmodule Cybernetic.Core.Aggregator.EpisodeEmissionTest do
  @moduledoc """
  Phase 4 §7 branch-5 bars: episode emission.

  (a) one goldrush match produces exactly one episode event in
      the shape LLMBridge consumes — the fixture doubles as the
      first real to_episode/1 contract test;
  (b) a failure burst at threshold produces one "high" episode;
      the identical window on the next tick produces none
      (cooldown), with the suppression visible in :facts;
  (c) end-to-end in the named three-process harness: a
      hand-started CentralAggregator + an Audit.Log on a temp
      dir + this test's own LLMBridge (override_chain: [:null])
      — the S4 request telemetry fires and an :episode audit
      entry cites the episode id.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.Aggregator.CentralAggregator
  alias Cybernetic.VSM.System4.LLMBridge

  setup do
    test_pid = self()

    :telemetry.attach_many(
      {__MODULE__, :capture, test_pid},
      [
        [:cybernetic, :aggregator, :episode],
        [:cybernetic, :aggregator, :facts],
        [:cybernetic, :s4, :llm, :request]
      ],
      fn event, measurements, metadata, _config ->
        send(test_pid, {:captured, event, measurements, metadata})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach({__MODULE__, :capture, test_pid}) end)

    child_spec = Supervisor.child_spec({CentralAggregator, []}, restart: :temporary)
    pid = start_supervised!(child_spec)
    wait_for_tables()

    %{aggregator: pid}
  end

  defp wait_for_tables(attempts \\ 50)
  defp wait_for_tables(0), do: raise("aggregator tables never appeared")

  defp wait_for_tables(attempts) do
    if :ets.whereis(:cyb_agg_window) != :undefined do
      :ok
    else
      Process.sleep(10)
      wait_for_tables(attempts - 1)
    end
  end

  defp tick(pid) do
    GenServer.cast(pid, :tick)
    _ = :sys.get_state(pid)
    :ok
  end

  defp collect_episodes(acc \\ []) do
    receive do
      {:captured, [:cybernetic, :aggregator, :episode], _meas, %{episode: episode}} ->
        collect_episodes([episode | acc])
    after
      150 -> Enum.reverse(acc)
    end
  end

  defp drain_mailbox do
    receive do
      _ -> drain_mailbox()
    after
      0 -> :ok
    end
  end

  test "bar (a): one goldrush match -> exactly one episode, in LLMBridge's shape", %{
    aggregator: pid
  } do
    rule = "probe-rule-#{System.unique_integer([:positive])}"

    :telemetry.execute(
      [:cybernetic, :goldrush, :match],
      %{count: 1},
      %{rule: rule, mode: :live, severity: "info", labels: %{rule: rule}}
    )

    tick(pid)
    episodes = collect_episodes()
    assert length(episodes) == 1
    [episode] = episodes

    assert episode["type"] == "anomaly_detection"
    assert episode["severity"] == "info"
    assert is_binary(episode["id"])
    assert is_integer(episode["window_start"])
    assert is_integer(episode["window_end"])
    assert episode["window_end"] - episode["window_start"] == 60_000
    assert is_list(episode["facts"])

    # The contract half: LLMBridge consumes this exact map. Its
    # :request telemetry metadata is meta/1's take of the map.
    start_supervised!(
      Supervisor.child_spec(
        {LLMBridge, [router_opts: [override_chain: [:null]], subscribe: fn _pid -> :ok end]},
        restart: :temporary
      )
    )

    send(LLMBridge, {:episode, episode})

    assert_receive {:captured, [:cybernetic, :s4, :llm, :request], %{count: 1}, %{episode: meta}},
                   1_000

    assert meta["id"] == episode["id"]
    assert meta["severity"] == "info"
    assert meta["window_start"] == episode["window_start"]
    assert meta["window_end"] == episode["window_end"]
  end

  test "bar (b): failure burst fires once at threshold; the repeat is suppressed and reported",
       %{aggregator: pid} do
    for _ <- 1..5 do
      :telemetry.execute([:cybernetic, :work, :failed], %{count: 1}, %{labels: %{}})
    end

    tick(pid)
    episodes = collect_episodes()
    assert length(episodes) == 1
    assert hd(episodes)["severity"] == "high"

    drain_mailbox()
    tick(pid)
    assert collect_episodes() == []

    assert_receive {:captured, [:cybernetic, :aggregator, :facts], measurements, _meta}, 500
    assert measurements.suppressed_episodes == 1
  end

  test "bar (c): three-process harness — S4 request fires and the audit log cites the episode",
       %{aggregator: pid} do
    log_started? = Process.whereis(Log) != nil

    unless log_started? do
      dir =
        Path.join(
          System.tmp_dir!(),
          # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
          "p4-episode-audit-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
        )

      File.mkdir_p!(dir)
      start_supervised!(Supervisor.child_spec({Log, [dir: dir]}, restart: :temporary))
    end

    start_supervised!(
      Supervisor.child_spec({LLMBridge, [router_opts: [override_chain: [:null]]]},
        restart: :temporary
      )
    )

    rule = "harness-rule-#{System.unique_integer([:positive])}"

    :telemetry.execute(
      [:cybernetic, :goldrush, :match],
      %{count: 1},
      %{rule: rule, mode: :live, severity: "info", labels: %{rule: rule}}
    )

    tick(pid)
    episodes = collect_episodes()
    assert length(episodes) == 1
    [episode] = episodes

    assert_receive {:captured, [:cybernetic, :s4, :llm, :request], %{count: 1}, %{episode: meta}},
                   1_000

    assert meta["id"] == episode["id"]

    # The audit cast is asynchronous; poll briefly for the entry.
    entry =
      Enum.reduce_while(1..20, nil, fn _attempt, _acc ->
        found =
          Log.entries_between()
          |> Enum.find(fn e ->
            e["type"] == "episode" and e["payload"]["episode_id"] == episode["id"]
          end)

        if found,
          do: {:halt, found},
          else:
            (
              Process.sleep(50)
              {:cont, nil}
            )
      end)

    assert entry, "no :episode audit entry cited episode #{episode["id"]}"
    assert entry["payload"]["severity"] == "info"
    assert is_integer(entry["payload"]["window_start"])
    assert is_integer(entry["payload"]["window_end"])
    assert is_binary(entry["payload"]["facts_digest"])
  end
end
