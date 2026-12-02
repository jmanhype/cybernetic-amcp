defmodule Cybernetic.Health.CollectorAbsentSubsystemsTest do
  @moduledoc """
  Q-26 bar B10 (design Q26-DESIGN-V2 §3.6, gate G15): the Health
  Collector — the Health tree's other long-lived process — must
  survive absent Memory/Service, returning its per-site defaults,
  and must return real readings when the sources are present.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Health.Collector
  alias Cybernetic.VSM.System4.{Memory, Service}

  defp start_collector! do
    start_supervised!(Supervisor.child_spec({Collector, []}, restart: :temporary))
  end

  defp collect_and_read(collector) do
    send(collector, :collect)
    # :current_metrics is processed after the :collect info message.
    Collector.current_metrics()
  end

  test "B10: collection with Memory and Service absent completes with defaults; Collector alive" do
    assert Process.whereis(Memory) == nil
    assert Process.whereis(Service) == nil
    collector = start_collector!()

    metrics = collect_and_read(collector)

    assert metrics.s4_requests == 0
    assert metrics.s4_memory_entries == 0
    assert metrics.active_episodes == 0
    assert metrics.provider_stats == %{}
    assert Process.alive?(collector)
  end

  test "B10: with the sources present, the readings return real values" do
    start_supervised!(
      Supervisor.child_spec(
        {Registry,
         keys: :unique, name: Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry},
        restart: :temporary
      )
    )

    start_supervised!(Supervisor.child_spec({Memory, []}, restart: :temporary))

    start_supervised!(
      Supervisor.child_spec({Service, providers: [:anthropic]}, restart: :temporary)
    )

    # Give Memory a real entry so its readings are distinguishable
    # from the absent-source defaults.
    Memory.store("q26-episode", :user, "hello", %{})
    _ = Memory.stats()

    collector = start_collector!()
    metrics = collect_and_read(collector)

    assert metrics.s4_memory_entries == 1
    assert metrics.active_episodes == 1
    assert metrics.s4_requests == 0
    assert is_map(metrics.provider_stats)
    assert Process.alive?(collector)
  end
end
