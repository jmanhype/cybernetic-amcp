defmodule Cybernetic.VSM.System4.Router do
  @moduledoc """
  Intelligent routing for S4 LLM providers based on episode type, capabilities,
  and provider health. Implements fallback chains: every provider error is
  classified by `classify_error/1`, and errors in the fallback class advance
  the chain to the next provider instead of failing the request.

  ## Per-leg deadline (Q-37)

  Each leg's `analyze_episode` call runs as a task under
  `Cybernetic.Core.Resilience.BreakerTaskSupervisor` (the Q-29 task
  shape), wrapped by a per-leg deadline (`leg_deadline_ms` in config
  under `:cybernetic, Cybernetic.VSM.System4.Router`; default
  260,000 ms — see config/config.exs for the sizing arithmetic). The
  deadline wraps the ENTIRE leg — every provider retry and every
  sleep inside it, including uncapped `Retry-After` sleeps on the
  legacy stack and the timeout-free ReqLLM pipeline legs — so every
  leg on both stacks is bounded with no provider-module changes. On
  expiry the task is terminated and the leg returns
  `{:error, :attempt_timeout}`, which `classify_error/1` routes to
  `:fallback`, so the chain still advances. Callers stay synchronous
  and see the same return contract; they block for the now-bounded
  chain duration (deadline × legs + inter-leg backoffs).
  """

  require Logger
  require OpenTelemetry.Tracer
  alias Cybernetic.Core.Resilience.BreakerTaskSupervisor
  alias Cybernetic.VSM.System4.Episode

  # Fallback matching the config/config.exs default (Q-37 design
  # J3): 260 s covers the slowest bounded legit leg (Ollama, 252 s)
  # and truncates nothing that succeeds today. Config is the source
  # of truth; this exists so a missing key degrades to the
  # documented default, never to an unbounded wait.
  @default_leg_deadline_ms 260_000

  @telemetry_prefix [:cyb, :s4, :route]

  @doc """
  Route an episode to the best available provider chain.

  ## Parameters

  - episode: Episode struct
  - opts: Routing options

  ## Returns

  {:ok, result, provider_info} | {:error, reason}
  """
  def route(%Episode{} = episode, opts \\ []) do
    start_time = System.monotonic_time(:millisecond)

    OpenTelemetry.Tracer.with_span "s4.route", %{
      attributes: %{
        episode_id: episode.id,
        episode_kind: episode.kind,
        priority: episode.priority
      }
    } do
      chain = select_chain(episode, opts)
      attempts = 0

      result = try_chain(episode, chain, opts, attempts)

      # Phase 1 (IP-35): the pre-existing s4.route span gains the
      # provider that actually served the episode.
      case result do
        {:ok, _result, %{provider: provider}} ->
          OpenTelemetry.Span.set_attribute(
            OpenTelemetry.Tracer.current_span_ctx(),
            :provider,
            to_string(provider)
          )

        _other ->
          :ok
      end

      latency = System.monotonic_time(:millisecond) - start_time

      emit_route_telemetry(episode, chain, result, latency, attempts)

      result
    end
  end

  @doc """
  Select provider chain based on episode kind and routing policy.
  """
  def select_chain(%Episode{} = episode, opts) do
    # Check for override chain first
    case Keyword.get(opts, :override_chain) do
      nil -> select_chain_by_kind(episode.kind)
      override_chain -> override_chain
    end
  end

  defp select_chain_by_kind(kind) do
    chain = base_chain_by_kind(kind)

    if prefer_local_ollama_first?() do
      [:ollama | Enum.reject(chain, &(&1 == :ollama))]
    else
      chain
    end
  end

  # Provider order is tuned for typical production quality/cost tradeoffs.
  # When developing locally, `prefer_local_ollama_first?/0` can place Ollama first.
  defp base_chain_by_kind(:policy_review), do: [:anthropic, :openai, :ollama]
  defp base_chain_by_kind(:code_gen), do: [:anthropic, :openai, :together]
  defp base_chain_by_kind(:root_cause), do: [:anthropic, :openai, :together]
  defp base_chain_by_kind(:anomaly_detection), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:compliance_check), do: [:anthropic, :openai, :ollama]
  defp base_chain_by_kind(:optimization), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:prediction), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:classification), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(_), do: default_chain()

  defp prefer_local_ollama_first? do
    if System.get_env("PREFER_LOCAL_OLLAMA_FIRST") == "false" do
      false
    else
      env = Application.get_env(:cybernetic, :environment, :prod)

      Application.get_env(:cybernetic, :s4, [])
      |> Keyword.get(:prefer_local_ollama_first, env == :dev)
    end
  end

  @doc """
  Get default provider chain from configuration.
  """
  def default_chain do
    Application.get_env(:cybernetic, :s4, [])
    |> Keyword.get(:default_chain, [:ollama])
    |> Enum.map(fn
      {provider, _config} -> provider
      provider when is_atom(provider) -> provider
    end)
  end

  @doc """
  Try provider chain with classified fallback and exponential backoff.

  Each provider error is passed to `classify_error/1`: `:fallback`
  errors emit the `[:cyb, :s4, :fallback]` telemetry event with the
  original reason, sleep with backoff (never after the final
  provider — there is no next attempt to space), and advance the
  chain; `:permanent` errors are returned to the caller unchanged.
  Chain exhaustion returns `{:error, :all_providers_failed}`.
  """
  def try_chain(episode, chain, opts, attempts) do
    do_try_chain(episode, chain, opts, attempts, nil)
  end

  defp do_try_chain(_episode, [], _opts, attempts, nil) do
    Logger.error("S4 Router: All providers failed after #{attempts} attempts")
    {:error, :all_providers_failed}
  end

  defp do_try_chain(_episode, [], _opts, attempts, {last_provider, last_reason}) do
    Logger.error(
      "S4 Router: All providers failed after #{attempts} attempts; " <>
        "last provider #{last_provider} failed: #{inspect(last_reason)}"
    )

    {:error, :all_providers_failed}
  end

  defp do_try_chain(episode, [provider | rest], opts, attempts, last_failure) do
    case get_provider_module(provider) do
      {:ok, module} ->
        case try_provider(episode, module, provider, opts, attempts) do
          {:ok, result} ->
            {:ok, result, %{provider: provider, attempts: attempts + 1}}

          {:error, reason} ->
            case classify_error(reason) do
              :fallback ->
                Logger.warning(
                  "S4 Router: Provider #{provider} failed: #{inspect(reason)}, trying next"
                )

                emit_fallback_telemetry(episode, provider, reason)

                # Exponential backoff with jitter — skipped when this
                # was the last provider in the chain (D8): the sleep
                # only spaces a next attempt, and there is none.
                if rest != [] do
                  Process.sleep(calculate_backoff(attempts))
                end

                do_try_chain(episode, rest, opts, attempts + 1, {provider, reason})

              :permanent ->
                Logger.error(
                  "S4 Router: Provider #{provider} failed permanently: #{inspect(reason)}"
                )

                {:error, reason}
            end
        end

      {:error, reason} ->
        Logger.error("S4 Router: Provider #{provider} not available: #{inspect(reason)}")
        do_try_chain(episode, rest, opts, attempts, last_failure)
    end
  end

  @doc """
  Classify a provider error reason for the fallback decision.

  Returns `:fallback` when the failure is observed at one provider
  and the next provider in the chain should be tried, or `:permanent`
  when the chain is abandoned and the error returned to the caller.
  The classification reads the reason; it never replaces it — logs
  and fallback telemetry carry the original term.

  The table covers the legacy HTTPoison providers' return shapes,
  the Router's own conversions (`:rate_limited` from the budget
  check, `:server_error` / `:request_failed` from the exception
  rescue), and the ReqLLM pipeline's double-wrapped
  `{:error, tag, detail}` shapes. Unlisted shapes fail closed as
  `:permanent` — exactly the pre-classification behaviour — until
  the table is amended.
  """
  @spec classify_error(term()) :: :fallback | :permanent
  def classify_error(reason)

  # Router-internal conversions and the legacy whitelist atoms.
  def classify_error(:rate_limited), do: :fallback
  def classify_error(:timeout), do: :fallback
  # Q-37: a leg cut by the Router's own per-leg deadline is a
  # provider-local failure — the next provider may well answer.
  def classify_error(:attempt_timeout), do: :fallback
  def classify_error(:invalid_response), do: :fallback
  def classify_error(:circuit_open), do: :fallback

  # Legacy provider returns: provider-local failures fall back.
  def classify_error(:max_retries_exceeded), do: :fallback
  def classify_error(:missing_api_key), do: :fallback
  def classify_error(:server_unavailable), do: :fallback
  def classify_error(:server_error), do: :fallback
  def classify_error({:network_error, _reason}), do: :fallback
  def classify_error({:json_decode_error, _reason}), do: :fallback
  def classify_error({:unexpected_response_format, _response}), do: :fallback
  def classify_error({:http_error, status, _body}), do: classify_http_status(status)

  # Unknowable raises and failures that implicate the shared episode
  # data (request encoding runs over a locally built payload derived
  # from it) do not fall back.
  def classify_error(:request_failed), do: :permanent
  def classify_error(%Jason.EncodeError{}), do: :permanent
  def classify_error({:llm_error, _exception}), do: :permanent

  # ReqLLM pipeline shapes arrive double-wrapped.
  def classify_error({:error, tag, detail}), do: classify_reqllm_error(tag, detail)

  # Bare string reasons carry no structured status; parsing prose
  # for one is rejected, so they fail closed.
  def classify_error(reason) when is_binary(reason), do: :permanent

  # Fail-closed default: any unlisted shape behaves as errors did
  # before classification existed.
  def classify_error(_reason), do: :permanent

  # `{:http_error, status, _}` is returned for every status other
  # than 200/429/>=500 handled earlier in the providers, so it is
  # classified by status class, not as a single family.
  defp classify_http_status(status) when is_integer(status) do
    cond do
      # Credentials and model/endpoint configuration are per-provider.
      status in [401, 403, 404] -> :fallback
      status >= 500 -> :fallback
      # The malformed-request class: the provider's judgment of the
      # request built from the shared episode.
      status >= 400 -> :permanent
      # 3xx and stray non-200 2xx: a provider-local response-handling
      # anomaly, not a judgment on the request.
      true -> :fallback
    end
  end

  defp classify_http_status(_status), do: :permanent

  defp classify_reqllm_error(:rate_limited, _detail), do: :fallback
  defp classify_reqllm_error(:provider_error, _detail), do: :fallback
  defp classify_reqllm_error(:authentication_error, _detail), do: :fallback
  defp classify_reqllm_error(:timeout, _detail), do: :fallback
  defp classify_reqllm_error(:invalid_request, _detail), do: :permanent
  defp classify_reqllm_error(:unknown_error, detail), do: classify_reqllm_detail(detail)
  defp classify_reqllm_error(_tag, _detail), do: :permanent

  # The pipeline's normalize_error/1 maps only 401 -> :authentication_error
  # and only 400 -> :invalid_request; every other ReqLLM failure lands
  # in :unknown_error with the original error term preserved as the
  # detail. The detail is therefore the only place a 403/422 status or
  # a transport failure can be read on this stack.
  defp classify_reqllm_detail(%{status: status}) when is_integer(status) do
    classify_http_status(status)
  end

  defp classify_reqllm_detail({:error, inner}), do: classify_reqllm_detail(inner)

  defp classify_reqllm_detail(%mod{reason: _reason})
       when mod in [Req.TransportError, Mint.TransportError, HTTPoison.Error],
       do: :fallback

  defp classify_reqllm_detail({:tls_alert, _detail}), do: :fallback

  defp classify_reqllm_detail(reason) when is_atom(reason) do
    if reason in [
         :timeout,
         :econnrefused,
         :econnreset,
         :econnaborted,
         :closed,
         :nxdomain,
         :enetunreach,
         :ehostunreach,
         :etimedout,
         :connect_timeout
       ] do
      :fallback
    else
      :permanent
    end
  end

  defp classify_reqllm_detail(_detail), do: :permanent

  @doc """
  Try a specific provider with budget checks.
  """
  def try_provider(episode, module, provider, opts, attempts) do
    # Check S3 rate limiter budget before proceeding
    case check_budget(provider, episode) do
      :ok ->
        do_try_provider(episode, module, provider, opts, attempts)

      {:error, :budget_exhausted} ->
        emit_budget_deny_telemetry(provider, episode)
        {:error, :rate_limited}
    end
  end

  defp do_try_provider(episode, module, provider, opts, _attempts) do
    start_time = System.monotonic_time(:millisecond)

    OpenTelemetry.Tracer.with_span "s4.request", %{
      attributes: %{
        provider: provider,
        episode_id: episode.id,
        episode_kind: episode.kind
      }
    } do
      provider_opts = get_provider_config(provider, opts)
      # Pass the provider through opts so req_llm knows which to use
      provider_opts = Keyword.put(provider_opts, :provider, provider)

      case run_leg_with_deadline(module, episode, provider_opts) do
        {:returned, result} ->
          latency = System.monotonic_time(:millisecond) - start_time
          emit_provider_telemetry(provider, provider_result_status(result), latency, result)

          result

        {:raised, exception} ->
          latency = System.monotonic_time(:millisecond) - start_time
          emit_provider_telemetry(provider, :error, latency, {:error, exception})

          case exception do
            %{status: 429} -> {:error, :rate_limited}
            %{status: 408} -> {:error, :timeout}
            %{status: status} when is_integer(status) and status >= 500 -> {:error, :server_error}
            _ -> {:error, :request_failed}
          end

        {:exit, reason} ->
          # Pre-deadline behaviour: a provider exit propagated to the
          # caller. The task shape captures it; re-raising preserves
          # the contract exactly.
          exit(reason)

        {:thrown, value} ->
          throw(value)
      end
    end
  end

  # Q-37: run one leg as an async_nolink task under the existing
  # BreakerTaskSupervisor (the Q-29 task shape) and wait for its
  # normalized outcome, bounded by the per-leg deadline. On expiry
  # the task is terminated and the leg returns
  # `{:error, :attempt_timeout}` as a returned outcome. If the
  # supervisor is not running (contexts that never started it), the
  # leg runs inline through the same outcome normalization — the
  # pre-Q-37 execution shape, with no deadline to enforce.
  defp run_leg_with_deadline(module, episode, provider_opts) do
    fun = fn -> module.analyze_episode(episode, provider_opts) end

    if Process.whereis(BreakerTaskSupervisor) do
      deadline_ms = leg_deadline_ms()
      task = Task.Supervisor.async_nolink(BreakerTaskSupervisor, fn -> run_leg_attempt(fun) end)

      receive do
        {ref, outcome} when ref == task.ref ->
          Process.demonitor(task.ref, [:flush])
          outcome

        {:DOWN, ref, :process, _pid, reason} when ref == task.ref ->
          # The wrapper catches raises, exits, and throws, so a task
          # that dies without reporting was killed externally.
          {:exit, reason}
      after
        deadline_ms ->
          Task.Supervisor.terminate_child(BreakerTaskSupervisor, task.pid)
          Process.demonitor(task.ref, [:flush])
          {:returned, {:error, :attempt_timeout}}
      end
    else
      run_leg_attempt(fun)
    end
  end

  # The leg wrapper (Q-29's run_attempt shape): runs the provider
  # call and returns a normalized outcome term as the task result —
  # returned value, raised exception, exit, or throw — so the caller
  # applies exactly the conversions the synchronous code applied.
  defp run_leg_attempt(fun) do
    try do
      {:returned, fun.()}
    rescue
      exception -> {:raised, exception}
    catch
      :exit, reason -> {:exit, reason}
      :throw, value -> {:thrown, value}
    end
  end

  defp leg_deadline_ms do
    Application.get_env(:cybernetic, __MODULE__, [])
    |> Keyword.get(:leg_deadline_ms, @default_leg_deadline_ms)
  end

  @doc """
  Get provider module for a given provider atom.

  Checks the :llm_stack configuration to determine whether to use
  the legacy HTTPoison-based providers or the new req_llm pipeline.
  """
  def get_provider_module(provider) do
    # Check if we should use the new req_llm pipeline
    case Application.get_env(:cybernetic, :llm_stack, [])[:stack] do
      :req_llm_pipeline ->
        # Use unified req_llm provider for all providers
        {:ok, Cybernetic.VSM.System4.Providers.ReqLLMProvider}

      _ ->
        # Use legacy providers
        get_legacy_provider_module(provider)
    end
  end

  defp get_legacy_provider_module(:anthropic) do
    {:ok, Cybernetic.VSM.System4.Providers.Anthropic}
  end

  defp get_legacy_provider_module(:openai) do
    {:ok, Cybernetic.VSM.System4.Providers.OpenAI}
  end

  defp get_legacy_provider_module(:ollama) do
    {:ok, Cybernetic.VSM.System4.Providers.Ollama}
  end

  defp get_legacy_provider_module(:together) do
    {:ok, Cybernetic.VSM.System4.Providers.Together}
  end

  defp get_legacy_provider_module(:null) do
    {:ok, Cybernetic.VSM.System4.Providers.Null}
  end

  defp get_legacy_provider_module(provider) do
    {:error, {:unknown_provider, provider}}
  end

  @doc """
  Get provider-specific configuration.
  """
  def get_provider_config(provider, opts) do
    base_config = Application.get_env(:cybernetic, provider_config_key(provider), [])
    Keyword.merge(base_config, opts)
  end

  defp provider_config_key(:null), do: Cybernetic.VSM.System4.Providers.Null
  defp provider_config_key(:anthropic), do: Cybernetic.VSM.System4.Providers.Anthropic
  defp provider_config_key(:openai), do: Cybernetic.VSM.System4.Providers.OpenAI
  defp provider_config_key(:ollama), do: Cybernetic.VSM.System4.Providers.Ollama
  defp provider_config_key(:together), do: Cybernetic.VSM.System4.Providers.Together

  @doc """
  Check S3 rate limiter budget for provider.
  """
  def check_budget(provider, episode) do
    # TODO: Integrate with S3 RateLimiter
    # For now, always allow
    case Cybernetic.VSM.System3.RateLimiter.request_tokens(:s4_llm, provider, episode.priority) do
      :ok -> :ok
      {:error, :rate_limited} -> {:error, :budget_exhausted}
    end
  rescue
    # Fallback if RateLimiter not available
    _ -> :ok
  catch
    # request_tokens/3 is a GenServer.call: a dead, hung, or mid-call-dying
    # RateLimiter EXITS the caller, and rescue cannot see an exit (Q-36;
    # the Service path's check_rate_limit/1 already catches exactly this).
    # The limiter made no budget decision, so the documented fallback
    # applies: allow the request.
    :exit, reason ->
      Logger.warning("S4 Router: RateLimiter unavailable (#{inspect(reason)}), allowing request")

      :ok
  end

  @doc """
  Calculate exponential backoff with jitter.
  """
  def calculate_backoff(attempts) do
    # 1 second base
    base_delay = 1000
    # 30 seconds max
    max_delay = 30_000

    delay = min(base_delay * :math.pow(2, attempts), max_delay)
    jitter = :rand.uniform() * 0.5 * delay

    # Ensure final result doesn't exceed max_delay
    min(round(delay + jitter), max_delay)
  end

  # Telemetry emission functions

  # The provider-result event's status is derived from the returned
  # shape: a returned {:error, _} is an error, not a success.
  defp provider_result_status({:ok, _result}), do: :success
  defp provider_result_status({:error, _reason}), do: :error
  defp provider_result_status(_other), do: :success

  defp emit_route_telemetry(episode, chain, result, latency, attempts) do
    measurements = %{latency_ms: latency, attempts: attempts}

    metadata = %{
      episode: %{id: episode.id, kind: episode.kind, priority: episode.priority},
      chain: chain,
      result: format_result(result)
    }

    :telemetry.execute(@telemetry_prefix, measurements, metadata)
  end

  defp emit_fallback_telemetry(episode, provider, reason) do
    :telemetry.execute(
      [:cyb, :s4, :fallback],
      %{},
      %{
        episode_id: episode.id,
        provider: provider,
        reason: reason
      }
    )
  end

  defp emit_provider_telemetry(provider, status, latency, result) do
    measurements = %{latency_ms: latency}

    # Phase 2 (§6) + amendment (WC G3): this is the reflex
    # layer's third producer seam (the Router), named as such -
    # D4's two consumer seams carry no cost data. The usage
    # event fires on ERROR paths too, not only on success: a
    # retry storm across providers is the most cost-anomalous
    # pattern there is, and a success-only seam is blind to it.
    # Error-path calls carry whatever tokens the result knows
    # (usually none: zeros), the call's status, and the
    # provider's finish_reason when one survived - refusals and
    # content filters are no longer erased upstream (the
    # provider map_finish_reason/map_stop_reason clauses keep
    # :content_filter / :refusal as themselves).
    #
    # Tokens, not dollars: the only prices in this repo are
    # stale hard-coded 2024 per-provider constants behind the
    # providers' cost_usd field; they are not used here and no
    # cost figure is computed or claimed at this seam.
    {tokens, finish_reason} =
      case result do
        {:ok, %{tokens: tokens} = res} -> {tokens, Map.get(res, :finish_reason)}
        {:error, %{tokens: tokens} = res} -> {tokens, Map.get(res, :finish_reason)}
        _ -> {nil, nil}
      end

    usage_meta =
      %{provider: provider, status: status}
      |> then(fn meta ->
        if finish_reason, do: Map.put(meta, :finish_reason, finish_reason), else: meta
      end)

    measurements =
      case tokens do
        nil ->
          :telemetry.execute(
            [:cybernetic, :s4, :usage],
            %{tokens_in: 0, tokens_out: 0},
            usage_meta
          )

          measurements

        tokens ->
          tokens_in = Map.get(tokens, :input, 0)
          tokens_out = Map.get(tokens, :output, 0)

          :telemetry.execute(
            [:cybernetic, :s4, :usage],
            %{tokens_in: tokens_in, tokens_out: tokens_out},
            usage_meta
          )

          Map.merge(measurements, %{
            tokens_in: tokens_in,
            tokens_out: tokens_out
          })
      end

    metadata = %{provider: provider, status: status}

    :telemetry.execute([:cyb, :s4, :provider, :result], measurements, metadata)
  end

  defp emit_budget_deny_telemetry(provider, episode) do
    :telemetry.execute(
      [:cyb, :s3, :budget, :deny],
      %{},
      %{
        provider: provider,
        episode_id: episode.id,
        reason: :s4_llm_budget_exhausted
      }
    )
  end

  defp format_result({:ok, _, _}), do: :success
  defp format_result({:ok, _}), do: :success
  defp format_result({:error, reason}), do: reason
end
