defmodule Cybernetic.VSM.System4.RouterLegDeadlineTest do
  @moduledoc """
  Q-37 (SLATE-L6, Option B): the S4 Router per-leg deadline.

  Before this fix the Router imposed no deadline of its own at any
  layer: one `route/2` leg ran synchronously in the caller's process
  for as long as the provider took — bounded worst ≈194–252 s per
  leg on the legacy stack, and UNBOUNDED where a provider slept on
  an uncapped `Retry-After` header or a ReqLLM pipeline leg carried
  no timeout at all.

  These tests pin the Option B bars (design J6):

  - a hanging leg is cut at the deadline and returns
    `{:error, :attempt_timeout}`; the attempt task is terminated,
    the caller survives;
  - `:attempt_timeout` classifies as `:fallback`, so the chain
    advances to the next provider;
  - a `Retry-After: 3600` leg is cut at the deadline (the sleep runs
    inside the leg task and is charged to the leg's clock);
  - the same bound holds on the `:req_llm_pipeline` stack;
  - a slow success inside the deadline, and the pre-existing
    exception-to-error mapping for raised provider errors, are
    unchanged;
  - the shipped default deadline is 260 s (design J3).

  Stub provider modules are injected through the public
  `Router.try_provider/5` seam; HTTP-level bars drive the real
  Anthropic provider against a local TCP stub (proxy env scrubbed,
  per the Q-28 Gate 7 condition).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.BreakerTaskSupervisor
  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{Episode, Providers, Router}

  @moduletag capture_log: true
  @moduletag timeout: 30_000

  @proxy_vars ~w(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)
  @deadline_ms 300

  # -- stub provider modules (injected via try_provider/5) ---------

  defmodule HangingProvider do
    def analyze_episode(_episode, opts) do
      if pid = Keyword.get(opts, :notify), do: send(pid, {:stub_leg_started, self()})
      Process.sleep(60_000)
      {:ok, %{summary: "never"}}
    end
  end

  defmodule SlowProvider do
    def analyze_episode(_episode, opts) do
      Process.sleep(Keyword.get(opts, :sleep_ms, 50))
      {:ok, %{summary: "slow ok"}}
    end
  end

  defmodule StatusRaisingProvider do
    defmodule StatusError do
      defexception status: 503, message: "upstream down"
    end

    def analyze_episode(_episode, _opts), do: raise(StatusError)
  end

  defmodule PlainRaisingProvider do
    def analyze_episode(_episode, _opts), do: raise("kaboom")
  end

  setup do
    scrub_proxy_env!()
    ensure_supervisor!()
    ensure_budget!()
    :ok
  end

  describe "per-leg deadline at the try_provider/5 seam" do
    test "a hanging leg is cut at the deadline: :attempt_timeout, task terminated, caller alive" do
      put_router_config!(leg_deadline_ms: @deadline_ms)
      episode = Episode.new(:classification, "q37 hanging leg", %{}, priority: :normal)

      {elapsed_us, result} =
        :timer.tc(fn ->
          Router.try_provider(episode, HangingProvider, :null, [notify: self()], 0)
        end)

      assert {:error, :attempt_timeout} = result
      assert_received {:stub_leg_started, task_pid}

      assert elapsed_us < 5_000_000,
             "leg was not cut at the deadline (elapsed #{div(elapsed_us, 1_000)} ms)"

      # The attempt task is terminated, not left sleeping.
      refute Process.alive?(task_pid)
      # The caller survived (this assertion runs in it) and the
      # supervisor is intact.
      assert Process.whereis(BreakerTaskSupervisor) != nil
    end

    test "a slow success inside the deadline returns its value unchanged" do
      put_router_config!(leg_deadline_ms: 5_000)
      episode = Episode.new(:classification, "q37 slow ok", %{}, priority: :normal)

      assert {:ok, %{summary: "slow ok"}} =
               Router.try_provider(episode, SlowProvider, :null, [sleep_ms: 50], 0)
    end

    test "raised provider errors keep the pre-existing exception mapping" do
      put_router_config!(leg_deadline_ms: 5_000)
      episode = Episode.new(:classification, "q37 raise", %{}, priority: :normal)

      assert {:error, :server_error} =
               Router.try_provider(episode, StatusRaisingProvider, :null, [], 0)

      assert {:error, :request_failed} =
               Router.try_provider(episode, PlainRaisingProvider, :null, [], 0)
    end

    test ":attempt_timeout classifies as :fallback so the chain advances" do
      assert Router.classify_error(:attempt_timeout) == :fallback
    end

    test "the shipped default deadline is 260 s (design J3)" do
      # No per-test override in this test: config/config.exs is the
      # source of truth.
      assert Application.get_env(:cybernetic, Router) |> Keyword.get(:leg_deadline_ms) ==
               260_000
    end
  end

  describe "route/2 at real provider boundaries" do
    setup do
      set_dummy_api_keys!()
      :ok
    end

    test "hanging-stub bar (legacy stack): leg cut at deadline, chain advances to :null" do
      force_stack!(:legacy_httpoison)
      put_router_config!(leg_deadline_ms: @deadline_ms)
      port = start_hanging_stub!()
      point_provider_at!(Providers.Anthropic, base_url: "http://127.0.0.1:#{port}")
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q37 hanging stub", %{}, priority: :normal)

      {elapsed_us, result} =
        :timer.tc(fn -> Router.route(episode, override_chain: [:anthropic, :null]) end)

      assert {:ok, _result, %{provider: :null, attempts: 2}} = result

      assert elapsed_us < 5_000_000,
             "chain was not bounded by the leg deadline (elapsed #{div(elapsed_us, 1_000)} ms)"

      assert_receive {:fallback_event, %{provider: :anthropic, reason: :attempt_timeout}}
    end

    test "Retry-After: 3600 bar (legacy stack): the uncapped sleep is cut at the deadline" do
      force_stack!(:legacy_httpoison)
      put_router_config!(leg_deadline_ms: @deadline_ms)
      port = start_canned_stub!(429, ~s({"error":{"message":"slow down"}}), "3600")
      point_provider_at!(Providers.Anthropic, base_url: "http://127.0.0.1:#{port}")
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q37 retry-after", %{}, priority: :normal)

      {elapsed_us, result} =
        :timer.tc(fn -> Router.route(episode, override_chain: [:anthropic, :null]) end)

      assert {:ok, _result, %{provider: :null, attempts: 2}} = result

      assert elapsed_us < 5_000_000,
             "Retry-After sleep was not cut (elapsed #{div(elapsed_us, 1_000)} ms)"

      assert_receive {:fallback_event, %{provider: :anthropic, reason: :attempt_timeout}}
    end

    test "hanging-stub bar (req_llm_pipeline stack): the timeout-free leg is cut at the deadline" do
      force_stack!(:req_llm_pipeline)
      put_router_config!(leg_deadline_ms: @deadline_ms)
      port = start_hanging_stub!()
      set_env_var!("ANTHROPIC_BASE_URL", "http://127.0.0.1:#{port}")
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q37 reqllm hanging", %{}, priority: :normal)

      {elapsed_us, result} =
        :timer.tc(fn -> Router.route(episode, override_chain: [:anthropic]) end)

      assert {:error, :all_providers_failed} = result

      assert elapsed_us < 10_000_000,
             "req_llm leg was not bounded (elapsed #{div(elapsed_us, 1_000)} ms)"

      assert_receive {:fallback_event, %{provider: :anthropic, reason: :attempt_timeout}}
    end
  end

  # -- setup helpers -------------------------------------------------

  defp ensure_supervisor! do
    if Process.whereis(BreakerTaskSupervisor) == nil do
      start_supervised!({Task.Supervisor, name: BreakerTaskSupervisor})
    end
  end

  defp ensure_budget! do
    if Process.whereis(RateLimiter) == nil, do: start_supervised!(RateLimiter)
    RateLimiter.reset_budget(:s4_llm)
    on_exit(fn -> RateLimiter.reset_budget(:s4_llm) end)
  end

  defp put_router_config!(config) do
    saved = Application.get_env(:cybernetic, Router)
    Application.put_env(:cybernetic, Router, config)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:cybernetic, Router, saved),
        else: Application.delete_env(:cybernetic, Router)
    end)
  end

  defp force_stack!(stack) do
    saved = Application.get_env(:cybernetic, :llm_stack)
    Application.put_env(:cybernetic, :llm_stack, stack: stack)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:cybernetic, :llm_stack, saved),
        else: Application.delete_env(:cybernetic, :llm_stack)
    end)
  end

  defp point_provider_at!(provider_mod, config) do
    saved = Application.get_env(:cybernetic, provider_mod)
    Application.put_env(:cybernetic, provider_mod, config)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:cybernetic, provider_mod, saved),
        else: Application.delete_env(:cybernetic, provider_mod)
    end)
  end

  defp set_dummy_api_keys! do
    for var <- ["ANTHROPIC_API_KEY", "OPENAI_API_KEY"] do
      set_env_var!(var, "q37-test-dummy-key")
    end
  end

  defp set_env_var!(var, value) do
    saved = System.get_env(var)
    System.put_env(var, value)

    on_exit(fn ->
      if saved, do: System.put_env(var, saved), else: System.delete_env(var)
    end)
  end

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

  defp attach_fallback_handler! do
    test_pid = self()
    handler = "q37-fallback-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:cyb, :s4, :fallback],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:fallback_event, metadata})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  # -- TCP stubs -------------------------------------------------------
  # Hanging stub: accepts and never responds (the design's §3
  # no-progress peer). Canned stub: serves one response with the
  # given status and a Retry-After header.

  defp start_hanging_stub! do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)

    spawn(fn ->
      case :gen_tcp.accept(listen, 30_000) do
        {:ok, _socket} -> Process.sleep(30_000)
        {:error, _} -> :ok
      end
    end)

    on_exit(fn -> :gen_tcp.close(listen) end)
    port
  end

  defp start_canned_stub!(status, body, retry_after) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)

    spawn(fn -> serve_canned_once(listen, status, body, retry_after) end)
    on_exit(fn -> :gen_tcp.close(listen) end)
    port
  end

  defp serve_canned_once(listen, status, body, retry_after) do
    case :gen_tcp.accept(listen, 15_000) do
      {:ok, socket} ->
        _ = read_request(socket, "")

        response =
          "HTTP/1.1 #{status} X\r\n" <>
            "content-type: application/json\r\n" <>
            "retry-after: #{retry_after}\r\n" <>
            "content-length: #{byte_size(body)}\r\n" <>
            "connection: close\r\n\r\n" <> body

        :gen_tcp.send(socket, response)
        :gen_tcp.close(socket)

      {:error, _} ->
        :ok
    end
  end

  defp read_request(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [headers, body] ->
        case Regex.run(~r/content-length: (\d+)/i, headers) do
          [_, len] ->
            if byte_size(body) >= String.to_integer(len),
              do: acc,
              else: recv_more(socket, acc)

          _ ->
            acc
        end

      _ ->
        recv_more(socket, acc)
    end
  end

  defp recv_more(socket, acc) do
    case :gen_tcp.recv(socket, 0, 5_000) do
      {:ok, data} -> read_request(socket, acc <> data)
      {:error, _} -> acc
    end
  end
end
