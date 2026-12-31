defmodule Cybernetic.VSM.System4.BreakerSupervisor do
  @moduledoc """
  Static supervisor for the S4 provider circuit breakers (Q-29
  design §7, D7).

  Before Q-29 the Service `start_link`ed the four breakers from its
  own `init/1`, so any Service death — in particular the 5 s breaker
  call-timeout kill chain — took all four breakers and their
  accumulated state down with it. The breakers now live here, as a
  direct child of the root supervisor immediately before the
  Service: a Service death restarts the Service alone and breaker
  state survives it; one breaker's death zeroes only its own state.

  The provider set is fixed at boot, so the child specs are static,
  with the exact opts the Service's deleted `init_circuit_breakers/1`
  used (`failure_threshold: 3`, `success_threshold: 2`,
  `timeout_ms: 30_000`), each `:permanent`.
  """
  use Supervisor

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  @default_providers [:anthropic, :openai, :together, :ollama]

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    providers = Keyword.get(opts, :providers, @default_providers)

    children =
      for provider <- providers do
        breaker_name = :"s4_provider_#{provider}"

        Supervisor.child_spec(
          {AdaptiveCircuitBreaker,
           name: breaker_name, failure_threshold: 3, success_threshold: 2, timeout_ms: 30_000},
          id: breaker_name
        )
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
