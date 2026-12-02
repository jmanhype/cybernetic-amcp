defmodule Cybernetic.VSM.System4.ServiceSlowProviderTest do
  @moduledoc """
  Q-29 design §11: the slow-provider bars. A controllable HTTP stub
  sits behind Anthropic's `base_url` seam (the Q-27 route, proxy env
  scrubbed per the Q-27 G2 condition — unscrubbed, hackney routes
  loopback through this VM's egress proxy and nothing here is
  deterministic).

  §11.2 slow success inside the deadline · §11.3 caller patience
  expiring mid-attempt (Gate 9's case) · §11.4 a `Retry-After`
  overrun cut at the breaker deadline (Gate 6's case) · §11.5 a 5xx
  backoff sequence cut mid-sleep. Survival assertions monitor the
  SPECIFIC pids captured before the attempt, so a supervisor restart
  can never satisfy them.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker
  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{BreakerSupervisor, Episode, Memory, Providers, Service}

  @moduletag capture_log: true
  @moduletag timeout: 120_000

  @proxy_vars ~w(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)
  @providers [:anthropic, :openai, :together, :ollama]

  setup do
    scrub_proxy_env!()
    stub = start_stub!()
    point_anthropic_at_stub!(stub.port)
    ensure_api_key!()
    capture_breaker_failure_telemetry!()

    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!({Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry})
    end

    if Process.whereis(Cybernetic.Core.Resilience.BreakerTaskSupervisor) == nil do
      start_supervised!({Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor})
    end

    if Process.whereis(BreakerSupervisor) == nil, do: start_supervised!(BreakerSupervisor)
    if Process.whereis(RateLimiter) == nil, do: start_supervised!(RateLimiter)
    if Process.whereis(Memory) == nil, do: start_supervised!({Memory, []})

    {:ok, stub: stub}
  end

  describe "S4 Service against the delay stub" do
    test "§11.2 slow success inside the deadline: value returned, every pid survives, attempt recorded",
         %{stub: stub} do
      put_service_config!(attempt_deadline_ms: 20_000, request_timeout_ms: 30_000)
      set_delay(stub, 8_000)
      start_supervised!({Service, providers: [:anthropic, :openai]})

      service_pid = Process.whereis(Service)
      pids = breaker_pids()
      assert Enum.all?(pids, fn {_p, pid} -> is_pid(pid) end)

      episode =
        Episode.new(:classification, "q29 slow success", "q29 slow success data",
          priority: :normal
        )

      assert {:ok, result} = Service.analyze_episode(episode)
      assert result.provider == :anthropic

      assert Process.whereis(Service) == service_pid
      assert breaker_pids() == pids
      assert AdaptiveCircuitBreaker.get_state(:s4_provider_anthropic).success_count == 1
    end

    test "§11.3 caller patience expires mid-attempt: caller exits, the attempt still records, a later call succeeds on the same pids",
         %{stub: stub} do
      put_service_config!(attempt_deadline_ms: 20_000, request_timeout_ms: 5_000)
      set_delay(stub, 8_000)
      start_supervised!({Service, providers: [:anthropic, :openai]})

      service_pid = Process.whereis(Service)
      pids = breaker_pids()

      episode =
        Episode.new(:classification, "q29 patience", "q29 patience data", priority: :normal)

      exit_reason =
        try do
          Service.analyze_episode(episode)
          :no_exit
        catch
          :exit, reason -> reason
        end

      # The caller's own GenServer.call patience expired. The shape
      # is the single-level timeout exit — NOT the nested shape of
      # §11.1/§2, which is produced by the Service DYING mid-call
      # (the pristine fate). Post-fix the Service lives, so nothing
      # wraps the timeout. (Deviation from §11.3's "nested" wording,
      # reported with the build: the nesting is a death artifact,
      # and Gate 9's substance — exit at ~5 s, survival, recording —
      # is what is asserted here.)
      assert {:timeout, {GenServer, :call, _}} = exit_reason

      # Nothing died: not the Service, not any breaker.
      assert Process.whereis(Service) == service_pid
      assert breaker_pids() == pids

      # The attempt completes anyway and is recorded (D8 / Gate 6).
      assert_eventually(
        fn -> AdaptiveCircuitBreaker.get_state(:s4_provider_anthropic).success_count == 1 end,
        20_000
      )

      # A subsequent fast call succeeds against the same pids.
      set_delay(stub, 0)
      assert {:ok, result} = Service.analyze_episode(episode)
      assert result.provider == :anthropic
      assert Process.whereis(Service) == service_pid
      assert breaker_pids() == pids
      assert AdaptiveCircuitBreaker.get_state(:s4_provider_anthropic).success_count == 2
    end

    test "§11.4 Gate 6: a Retry-After overrun is cut at the deadline — Service and all breakers survive, the deadline failure is recorded",
         %{stub: stub} do
      put_service_config!(attempt_deadline_ms: 3_000, request_timeout_ms: 30_000)
      set_status(stub, 429, [{"Retry-After", "120"}])
      start_supervised!({Service, providers: [:anthropic]})

      service_pid = Process.whereis(Service)
      pids = breaker_pids()

      episode = Episode.new(:classification, "q29 overrun", "q29 overrun data", priority: :normal)

      started = System.monotonic_time(:millisecond)
      assert {:error, "No providers available"} = Service.analyze_episode(episode)
      elapsed = System.monotonic_time(:millisecond) - started

      # Deadline-scale time (3 s), never the 120 s the server named.
      assert elapsed >= 2_000
      assert elapsed < 30_000

      assert Process.whereis(Service) == service_pid
      assert breaker_pids() == pids

      stats = AdaptiveCircuitBreaker.get_state(:s4_provider_anthropic)
      assert stats.failure_count == 1
      assert stats.success_count == 0

      # The three sibling breakers were never touched.
      for provider <- [:openai, :together, :ollama] do
        sibling = AdaptiveCircuitBreaker.get_state(:"s4_provider_#{provider}")
        assert sibling.failure_count == 0
        assert sibling.success_count == 0
      end

      # The recorded failure is the deadline outcome, distinctly.
      assert_received {:cb_failure, :attempt_timeout}
    end

    test "§11.5 a 5xx backoff sequence is cut mid-backoff at the deadline and recorded as the deadline outcome",
         %{stub: stub} do
      put_service_config!(attempt_deadline_ms: 5_000, request_timeout_ms: 30_000)
      set_status(stub, 500, [])
      start_supervised!({Service, providers: [:anthropic]})

      service_pid = Process.whereis(Service)
      pids = breaker_pids()

      episode =
        Episode.new(:classification, "q29 backoff cut", "q29 backoff cut data", priority: :normal)

      started = System.monotonic_time(:millisecond)
      assert {:error, "No providers available"} = Service.analyze_episode(episode)
      elapsed = System.monotonic_time(:millisecond) - started

      # Anthropic's 5xx path sleeps 2 s then 4 s between attempts;
      # the 5 s deadline lands inside the second sleep.
      assert elapsed >= 4_000
      assert elapsed < 30_000

      assert Process.whereis(Service) == service_pid
      assert breaker_pids() == pids
      assert AdaptiveCircuitBreaker.get_state(:s4_provider_anthropic).failure_count == 1
      assert_received {:cb_failure, :attempt_timeout}
    end
  end

  describe "breaker deadline mechanics" do
    test "get_state answers while an attempt is in flight, and the slow success records" do
      breaker = :"q29_slow_#{System.unique_integer([:positive])}"
      start_supervised!({AdaptiveCircuitBreaker, [name: breaker, failure_threshold: 5]})

      test_pid = self()

      caller =
        spawn(fn ->
          result =
            AdaptiveCircuitBreaker.call(
              breaker,
              fn ->
                Process.sleep(3_000)
                :slow_ok
              end,
              10_000
            )

          send(test_pid, {:caller_result, result})
        end)

      caller_ref = Process.monitor(caller)

      # While the attempt runs, the breaker's mailbox is not blocked
      # behind it (Gate 5, discharged by construction).
      Process.sleep(300)
      assert %{state: :closed} = AdaptiveCircuitBreaker.get_state(breaker)

      assert_receive {:caller_result, {:ok, :slow_ok}}, 10_000
      assert AdaptiveCircuitBreaker.get_state(breaker).success_count == 1
      assert_receive {:DOWN, ^caller_ref, :process, ^caller, _reason}, 5_000
    end

    test "an overrun is terminated at the deadline, recorded as :attempt_timeout, and the breaker lives" do
      breaker = :"q29_overrun_#{System.unique_integer([:positive])}"
      start_supervised!({AdaptiveCircuitBreaker, [name: breaker, failure_threshold: 5]})
      breaker_pid = registry_pid(breaker)

      started = System.monotonic_time(:millisecond)

      assert {:error, :attempt_timeout} =
               AdaptiveCircuitBreaker.call(
                 breaker,
                 fn -> Process.sleep(60_000) end,
                 500
               )

      elapsed = System.monotonic_time(:millisecond) - started
      assert elapsed < 5_000

      stats = AdaptiveCircuitBreaker.get_state(breaker)
      assert stats.failure_count == 1
      assert Process.alive?(breaker_pid)

      # The breaker still serves: a fast attempt succeeds.
      assert {:ok, :fast} = AdaptiveCircuitBreaker.call(breaker, fn -> :fast end, 5_000)
      assert AdaptiveCircuitBreaker.get_state(breaker).success_count == 1
    end
  end

  # -- helpers -------------------------------------------------------

  defp breaker_pids do
    Map.new(@providers, fn p -> {p, registry_pid(:"s4_provider_#{p}")} end)
  end

  defp registry_pid(name) do
    case Registry.lookup(AdaptiveCircuitBreaker.Registry, name) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp put_service_config!(config) do
    saved = Application.get_env(:cybernetic, Service)
    Application.put_env(:cybernetic, Service, config)

    on_exit(fn ->
      case saved do
        nil -> Application.delete_env(:cybernetic, Service)
        value -> Application.put_env(:cybernetic, Service, value)
      end
    end)
  end

  defp capture_breaker_failure_telemetry! do
    test_pid = self()
    handler_id = {__MODULE__, System.unique_integer([:positive])}

    :telemetry.attach(
      handler_id,
      [:cyb, :circuit_breaker, :failure],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:cb_failure, Map.get(metadata, :error_type)})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp scrub_proxy_env! do
    saved = Map.new(@proxy_vars, fn var -> {var, System.get_env(var)} end)
    Enum.each(@proxy_vars, &System.delete_env/1)

    # hackney reads the proxy env ONCE and caches it in its application
    # env (hackney:get_proxy_env/1), so in a shared suite VM an earlier
    # module's first request pins the proxy for every later request and
    # the OS-env scrub alone never takes effect — loopback requests then
    # hang inside the egress proxy. Clear the cached entries so the next
    # request re-reads the scrubbed env; restore them on exit.
    hackney_keys = [:http_proxy, :https_proxy, :no_proxy]
    saved_hackney = Map.new(hackney_keys, fn key -> {key, Application.get_env(:hackney, key)} end)
    Enum.each(hackney_keys, &Application.delete_env(:hackney, &1))

    on_exit(fn ->
      Enum.each(saved, fn
        {var, nil} -> System.delete_env(var)
        {var, value} -> System.put_env(var, value)
      end)

      Enum.each(saved_hackney, fn
        {key, nil} -> Application.delete_env(:hackney, key)
        {key, value} -> Application.put_env(:hackney, key, value)
      end)
    end)
  end

  defp point_anthropic_at_stub!(port) do
    saved = Application.get_env(:cybernetic, Providers.Anthropic)
    Application.put_env(:cybernetic, Providers.Anthropic, base_url: "http://127.0.0.1:#{port}")

    on_exit(fn ->
      case saved do
        nil -> Application.delete_env(:cybernetic, Providers.Anthropic)
        value -> Application.put_env(:cybernetic, Providers.Anthropic, value)
      end
    end)
  end

  defp ensure_api_key! do
    case System.get_env("ANTHROPIC_API_KEY") do
      nil ->
        System.put_env("ANTHROPIC_API_KEY", "q29-test-key")
        on_exit(fn -> System.delete_env("ANTHROPIC_API_KEY") end)

      _ ->
        :ok
    end
  end

  defp assert_eventually(fun, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_assert_eventually(fun, deadline)
  end

  defp do_assert_eventually(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("condition not met within deadline")

      true ->
        Process.sleep(25)
        do_assert_eventually(fun, deadline)
    end
  end

  # -- the stub ------------------------------------------------------
  # Behaviour lives in an Agent so a test can change it between
  # calls: {:delay, ms} sleeps then answers 200 with an
  # Anthropic-shaped body; {:status, code, headers} answers at once.

  defp start_stub! do
    {:ok, agent} = Agent.start_link(fn -> {:delay, 0} end)

    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, port} = :inet.port(listen)
    acceptor = spawn(fn -> accept_loop(listen, agent) end)

    on_exit(fn ->
      :gen_tcp.close(listen)
      if Process.alive?(acceptor), do: Process.exit(acceptor, :kill)
      if Process.alive?(agent), do: Agent.stop(agent)
    end)

    %{port: port, agent: agent}
  end

  defp set_delay(stub, ms), do: Agent.update(stub.agent, fn _ -> {:delay, ms} end)

  defp set_status(stub, code, headers),
    do: Agent.update(stub.agent, fn _ -> {:status, code, headers} end)

  defp accept_loop(listen, agent) do
    case :gen_tcp.accept(listen, 30_000) do
      {:ok, socket} ->
        spawn(fn -> serve(socket, agent) end)
        accept_loop(listen, agent)

      {:error, _} ->
        :ok
    end
  end

  defp serve(socket, agent) do
    _ = read_request(socket, "")

    {status, headers, body} =
      case Agent.get(agent, & &1) do
        {:delay, ms} ->
          Process.sleep(ms)
          {200, [], ok_body()}

        {:status, code, extra_headers} ->
          {code, extra_headers, "{}"}
      end

    _ = :gen_tcp.send(socket, http_response(status, headers, body))
    :gen_tcp.close(socket)
  end

  defp ok_body do
    Jason.encode!(%{
      "content" => [%{"type" => "text", "text" => "stub analysis"}],
      "usage" => %{"input_tokens" => 1, "output_tokens" => 1}
    })
  end

  defp http_response(status, extra_headers, body) do
    reason =
      case status do
        200 -> "OK"
        429 -> "Too Many Requests"
        500 -> "Internal Server Error"
        _ -> "Status"
      end

    headers =
      [
        {"Content-Type", "application/json"},
        {"Content-Length", Integer.to_string(byte_size(body))},
        {"Connection", "close"}
      ] ++ extra_headers

    header_lines = Enum.map_join(headers, "\r\n", fn {k, v} -> "#{k}: #{v}" end)
    "HTTP/1.1 #{status} #{reason}\r\n#{header_lines}\r\n\r\n" <> body
  end

  defp read_request(socket, acc) do
    if request_complete?(acc) do
      acc
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_request(socket, acc <> data)
        {:error, _} -> acc
      end
    end
  end

  defp request_complete?(acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [headers, body] ->
        case Regex.run(~r/content-length: (\d+)/i, headers) do
          [_, len] -> byte_size(body) >= String.to_integer(len)
          _ -> true
        end

      _ ->
        false
    end
  end
end
