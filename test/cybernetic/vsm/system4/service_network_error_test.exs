defmodule Cybernetic.VSM.System4.ServiceNetworkErrorTest do
  @moduledoc """
  Q-27: deterministic Service-level tests for the provider-error
  path. Both providers' `base_url` config seams are pointed at
  closed local ports, so every provider attempt fails fast with
  `{:error, {:network_error, :econnrefused}}` — no live network, no
  TLS, no API keys.

  Before the Q-27 fix, the first provider's error was thrown out of
  the circuit breaker's wrapped fun, escaped its `handle_call` as an
  illegal return value, and killed the breaker and the Service: the
  caller of `analyze_episode/1` received an exit
  (`{:bad_return_value, {:error, {:network_error, :econnrefused}}}`)
  instead of a value, and the fallback chain never ran. These tests
  pin the fixed behaviour: the chain advances through every provider,
  each failure is recorded on its breaker, and total failure comes
  back as the honest `{:error, "No providers available"}`.

  ENVIRONMENT CONDITION (design gate G2 — load-bearing): the proxy
  environment MUST be scrubbed for these tests, and the setup below
  does it. This VM's egress proxy env (`http_proxy` et al.) makes
  hackney route even loopback connects through the proxy, where a
  closed local port hangs past 120 s instead of refusing; with the
  proxy vars cleared, the same connect returns `:econnrefused` in
  ~56 ms. An unscrubbed run does not fail these tests the Q-27 way —
  it dies on the 5 s breaker call timeout, which is Q-29's defect,
  not this one's. The scrub is process-wide, so this module is
  `async: false`; the original values are restored on exit.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker
  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{Episode, Memory, Providers, Service}

  @moduletag capture_log: true

  @proxy_vars ~w(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)
  @closed_port_anthropic "https://127.0.0.1:59998"
  @closed_port_openai "https://127.0.0.1:59999"

  setup do
    scrub_proxy_env!()
    point_providers_at_closed_ports!()

    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!({Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry})
    end

    # Q-29: attempts and chains run as tasks under the
    # BreakerTaskSupervisor, and the breakers are parented by the
    # BreakerSupervisor — the Service no longer starts them itself.
    if Process.whereis(Cybernetic.Core.Resilience.BreakerTaskSupervisor) == nil do
      start_supervised!({Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor})
    end

    if Process.whereis(Cybernetic.VSM.System4.BreakerSupervisor) == nil do
      start_supervised!(Cybernetic.VSM.System4.BreakerSupervisor)
    end

    if Process.whereis(RateLimiter) == nil, do: start_supervised!(RateLimiter)
    if Process.whereis(Memory) == nil, do: start_supervised!({Memory, []})

    if Process.whereis(Service) == nil do
      start_supervised!({Service, providers: [:anthropic, :openai]})
    end

    :ok
  end

  test "total provider failure returns {:error, \"No providers available\"} as a value and every process lives" do
    episode = Episode.new(:classification, "q27 closed-port analysis", %{}, priority: :normal)

    # A value, not an exit: pre-fix this call raised
    # {:bad_return_value, {:error, {:network_error, :econnrefused}}}
    # in the caller and the Service died with it.
    assert {:error, "No providers available"} = Service.analyze_episode(episode)

    assert Process.whereis(Service) != nil

    # Both breakers recorded the failure and lived — proof the chain
    # advanced past the first provider's failure instead of dying on
    # it (the fallback bar).
    for provider <- [:anthropic, :openai] do
      stats = AdaptiveCircuitBreaker.get_state(:"s4_provider_#{provider}")
      assert stats.failure_count >= 1
    end
  end

  # The G2 scrub: clear the proxy env for the duration of the test
  # and restore the original values afterwards. Without it the
  # closed-port connects hang inside hackney (see the moduledoc).
  defp scrub_proxy_env! do
    saved = Map.new(@proxy_vars, fn var -> {var, System.get_env(var)} end)
    Enum.each(@proxy_vars, &System.delete_env/1)

    on_exit(fn ->
      Enum.each(saved, fn
        {var, nil} -> System.delete_env(var)
        {var, value} -> System.put_env(var, value)
      end)
    end)
  end

  defp point_providers_at_closed_ports! do
    saved_anthropic = Application.get_env(:cybernetic, Providers.Anthropic)
    saved_openai = Application.get_env(:cybernetic, Providers.OpenAI)

    Application.put_env(:cybernetic, Providers.Anthropic, base_url: @closed_port_anthropic)
    Application.put_env(:cybernetic, Providers.OpenAI, base_url: @closed_port_openai)

    on_exit(fn ->
      restore_env(Providers.Anthropic, saved_anthropic)
      restore_env(Providers.OpenAI, saved_openai)
    end)
  end

  defp restore_env(mod, nil), do: Application.delete_env(:cybernetic, mod)
  defp restore_env(mod, value), do: Application.put_env(:cybernetic, mod, value)
end
