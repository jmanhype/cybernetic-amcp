defmodule WCQ27.Probe2ServiceClosedPortTest do
  @moduledoc """
  WC Q-27 probe 2: drive the REAL S4 Service with both providers'
  base_url pointed at a closed local port (deterministic
  {:error, {:network_error, :econnrefused}}, zero external network).
  Run on pristine 638441d (expect: caller exit, Service dead) and again
  on the Option-B-patched build copy (expect: {:error, "No providers
  available"} value, Service + both breakers alive, failure_count >= 1).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker
  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{Episode, Memory, Service}

  @moduletag capture_log: true

  test "closed-port analyze" do
    Process.flag(:trap_exit, true)

    Application.put_env(:cybernetic, Cybernetic.VSM.System4.Providers.Anthropic,
      base_url: "https://127.0.0.1:59998"
    )

    Application.put_env(:cybernetic, Cybernetic.VSM.System4.Providers.OpenAI,
      base_url: "https://127.0.0.1:59999"
    )

    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!(
        {Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry}
      )
    end

    if Process.whereis(RateLimiter) == nil, do: start_supervised!(RateLimiter)
    if Process.whereis(Memory) == nil, do: start_supervised!({Memory, []})

    if Process.whereis(Service) == nil do
      start_supervised!({Service, providers: [:anthropic, :openai]})
    end

    episode = Episode.new(:classification, "wc probe", %{}, priority: :normal)

    result =
      try do
        {:returned, Service.analyze_episode(episode)}
      catch
        :exit, reason -> {:exit, reason}
      end

    service_alive = Process.whereis(Service) != nil

    breaker_info =
      for p <- [:anthropic, :openai] do
        name = :"s4_provider_#{p}"

        state =
          try do
            {:state, AdaptiveCircuitBreaker.get_state(name)}
          catch
            :exit, r -> {:get_state_exit, r}
          end

        {p, state}
      end

    IO.inspect(
      %{call: result, service_alive: service_alive, breakers: breaker_info},
      label: "PROBE2"
    )
  end
end
