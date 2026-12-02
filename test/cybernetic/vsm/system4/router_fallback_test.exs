defmodule Cybernetic.VSM.System4.RouterFallbackTest do
  @moduledoc """
  Q-28: the S4 Router's fallback decision. Before this fix, the
  fallback whitelist at the `try_chain/4` decision point matched
  almost nothing the providers actually return — a provider that
  failed with a network/transport error was declared "failed
  permanently", its error returned to the caller, and the remaining
  healthy providers in the chain were never tried. These tests pin
  the classified-fallback behaviour of Q28-DESIGN-V2:

  - `classify_error/1` is a pure function; every row of the design's
    §2 table is fed to it as a literal term.
  - The boundary bars drive real provider modules: a closed local
    port (transport class), and a canned-response TCP stub at the
    `base_url` seam returning 401 (auth class → fallback) and 400
    (malformed class → permanent, no fallback, next leg never
    attempted).

  ENVIRONMENT CONDITIONS (design §7 / Gate 7 — load-bearing):
  the proxy env is scrubbed per test (unscrubbed, hackney routes
  loopback connects through this VM's egress proxy and a closed
  port hangs instead of refusing — the Q-27 G2 finding); dummy
  API keys are set so `analyze_episode` reaches the network instead
  of returning `:missing_api_key`; the legacy stack is forced (under
  `:req_llm_pipeline` every provider atom, `:null` included, maps to
  ReqLLMProvider and the chains below would not mean what they say);
  and the S3 RateLimiter is running with a reset `:s4_llm` budget so
  attempts reach the providers. All env mutation is process- or
  app-wide, so this module is `async: false` and restores everything
  on exit.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{Episode, Providers, Router}

  @moduletag capture_log: true

  @proxy_vars ~w(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)
  @closed_port_anthropic "https://127.0.0.1:59998"
  @closed_port_openai "https://127.0.0.1:59999"

  describe "classify_error/1 — legacy stack shapes (design §2)" do
    test "transport and provider-local failures fall back" do
      assert Router.classify_error({:network_error, :econnrefused}) == :fallback
      assert Router.classify_error(:max_retries_exceeded) == :fallback
      assert Router.classify_error({:json_decode_error, %Jason.DecodeError{}}) == :fallback
      assert Router.classify_error({:unexpected_response_format, %{"nope" => true}}) == :fallback
      assert Router.classify_error(:missing_api_key) == :fallback
      assert Router.classify_error(:server_unavailable) == :fallback
      assert Router.classify_error(:server_error) == :fallback
    end

    test "the Router's own conversions and the legacy whitelist atoms fall back" do
      assert Router.classify_error(:rate_limited) == :fallback
      assert Router.classify_error(:timeout) == :fallback
      assert Router.classify_error(:invalid_response) == :fallback
      assert Router.classify_error(:circuit_open) == :fallback
    end

    test "http_error is classified by status class" do
      assert Router.classify_error({:http_error, 401, %{}}) == :fallback
      assert Router.classify_error({:http_error, 403, %{}}) == :fallback
      assert Router.classify_error({:http_error, 404, %{}}) == :fallback
      assert Router.classify_error({:http_error, 500, %{}}) == :fallback
      assert Router.classify_error({:http_error, 503, %{}}) == :fallback
      # RP3: 3xx and stray non-200 2xx are provider-local anomalies.
      assert Router.classify_error({:http_error, 302, %{}}) == :fallback
      assert Router.classify_error({:http_error, 201, %{}}) == :fallback
    end

    test "the malformed-request class does not fall back" do
      assert Router.classify_error({:http_error, 400, %{}}) == :permanent
      assert Router.classify_error({:http_error, 422, %{}}) == :permanent
      assert Router.classify_error({:http_error, 418, %{}}) == :permanent
    end

    test "unknowable and shared-data failures do not fall back" do
      assert Router.classify_error(:request_failed) == :permanent
      # RP4: encoding runs over a payload derived from the shared episode.
      assert Router.classify_error(%Jason.EncodeError{}) == :permanent
      assert Router.classify_error({:llm_error, %RuntimeError{message: "boom"}}) == :permanent
    end

    test "unlisted shapes fail closed (today's behaviour)" do
      assert Router.classify_error(:some_future_error) == :permanent
      assert Router.classify_error({:unlisted, :tuple}) == :permanent
      assert Router.classify_error("a string reason") == :permanent
    end
  end

  describe "classify_error/1 — ReqLLM stack shapes (design §2, D5)" do
    test "tagged shapes classify by tag" do
      assert Router.classify_error({:error, :rate_limited, %{}}) == :fallback
      assert Router.classify_error({:error, :provider_error, %{}}) == :fallback
      assert Router.classify_error({:error, :authentication_error, %{}}) == :fallback
      assert Router.classify_error({:error, :timeout, :timeout}) == :fallback
      assert Router.classify_error({:error, :invalid_request, %{}}) == :permanent
      assert Router.classify_error({:error, :some_future_tag, %{}}) == :permanent
    end

    test ":unknown_error is decided by its detail element (D5)" do
      # normalize_error/1 maps only 401 and 400 to tags; 403/422 and
      # transport failures arrive here with the detail preserved.
      assert Router.classify_error({:error, :unknown_error, %{status: 403}}) == :fallback
      assert Router.classify_error({:error, :unknown_error, %{status: 401}}) == :fallback
      assert Router.classify_error({:error, :unknown_error, %{status: 422}}) == :permanent
      assert Router.classify_error({:error, :unknown_error, %{status: 400}}) == :permanent
      assert Router.classify_error({:error, :unknown_error, %{status: 503}}) == :fallback

      assert Router.classify_error({:error, :unknown_error, {:error, %{status: 403}}}) ==
               :fallback

      assert Router.classify_error({:error, :unknown_error, :econnrefused}) == :fallback
      assert Router.classify_error({:error, :unknown_error, :timeout}) == :fallback

      assert Router.classify_error(
               {:error, :unknown_error, %Req.TransportError{reason: :econnrefused}}
             ) == :fallback

      assert Router.classify_error(
               {:error, :unknown_error, %Mint.TransportError{reason: :closed}}
             ) == :fallback

      assert Router.classify_error(
               {:error, :unknown_error, %HTTPoison.Error{reason: :connect_timeout}}
             ) == :fallback
    end

    test ":unknown_error with an unclassifiable detail fails closed" do
      assert Router.classify_error({:error, :unknown_error, "opaque prose"}) == :permanent
      assert Router.classify_error({:error, :unknown_error, %{unrelated: true}}) == :permanent
      assert Router.classify_error({:error, :unknown_error, nil}) == :permanent
    end
  end

  describe "route/2 at real provider boundaries (design §7, Gate 8)" do
    setup do
      scrub_proxy_env!()
      set_dummy_api_keys!()
      force_legacy_stack!()
      ensure_budget!()
      :ok
    end

    test "closed port: transport failure falls back to the next provider (Gate 8i)" do
      point_provider_at!(Providers.Anthropic, base_url: @closed_port_anthropic)
      attach_fallback_handler!()
      attach_provider_result_handler!()

      episode = Episode.new(:classification, "q28 closed-port probe", %{}, priority: :normal)

      assert {:ok, _result, %{provider: :null, attempts: 2}} =
               Router.route(episode, override_chain: [:anthropic, :null])

      # Exactly one fallback event, carrying the ORIGINAL reason —
      # and the run produced no Protocol.UndefinedError (Gate 1: a
      # tuple reason driven through the branch's logging, telemetry,
      # and recursion).
      assert_receive {:fallback_event,
                      %{provider: :anthropic, reason: {:network_error, :econnrefused}}}

      refute_receive {:fallback_event, _}, 100

      # RP2: the failed attempt is telemetered as :error, not :success.
      assert_receive {:provider_result, :anthropic, :error}
      assert_receive {:provider_result, :null, :success}
    end

    test "stub 401: auth-class failure falls back (Gate 8ii)" do
      port = start_http_stub!(401, ~s({"error":{"message":"invalid api key"}}))
      point_provider_at!(Providers.Anthropic, base_url: "http://127.0.0.1:#{port}")
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q28 stub 401 probe", %{}, priority: :normal)

      assert {:ok, _result, %{provider: :null, attempts: 2}} =
               Router.route(episode, override_chain: [:anthropic, :null])

      assert_receive {:stub_request, _request}
      assert_receive {:fallback_event, %{provider: :anthropic, reason: {:http_error, 401, _body}}}
      refute_receive {:fallback_event, _}, 100
    end

    test "stub 400: malformed class is permanent — no fallback, next leg never attempted (Gate 8iii)" do
      port = start_http_stub!(400, ~s({"error":{"message":"bad request"}}))
      point_provider_at!(Providers.Anthropic, base_url: "http://127.0.0.1:#{port}")
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q28 stub 400 probe", %{}, priority: :normal)

      assert {:error, {:http_error, 400, _body}} =
               Router.route(episode, override_chain: [:anthropic, :null])

      assert_receive {:stub_request, _request}
      # Zero fallback events: the Null leg was never attempted (had it
      # run, route/2 would have returned {:ok, ...} instead).
      refute_receive {:fallback_event, _}, 100
    end

    test "terminal fallback fires its event but does not sleep (Gate 2 / D8)" do
      point_provider_at!(Providers.Anthropic, base_url: @closed_port_anthropic)
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q28 terminal probe", %{}, priority: :normal)

      {elapsed_us, result} =
        :timer.tc(fn -> Router.route(episode, override_chain: [:anthropic]) end)

      assert {:error, :all_providers_failed} = result

      # RP1/Gate 9: the terminal attempt still emits its fallback
      # event with the original reason, even though the chain exhausts.
      assert_receive {:fallback_event,
                      %{provider: :anthropic, reason: {:network_error, :econnrefused}}}

      # calculate_backoff(0) sleeps at least 1_000 ms; a terminal
      # attempt has no next attempt to space, so no sleep may occur.
      assert elapsed_us < 1_000_000,
             "terminal attempt slept (elapsed #{div(elapsed_us, 1_000)} ms)"
    end

    test "full-chain exhaustion preserves the honest shape and one event per attempt (Gate 9)" do
      point_provider_at!(Providers.Anthropic, base_url: @closed_port_anthropic)
      point_provider_at!(Providers.OpenAI, base_url: @closed_port_openai)
      attach_fallback_handler!()

      episode = Episode.new(:classification, "q28 exhaustion probe", %{}, priority: :normal)

      assert {:error, :all_providers_failed} =
               Router.route(episode, override_chain: [:anthropic, :openai])

      assert_receive {:fallback_event,
                      %{provider: :anthropic, reason: {:network_error, :econnrefused}}}

      assert_receive {:fallback_event,
                      %{provider: :openai, reason: {:network_error, :econnrefused}}}

      refute_receive {:fallback_event, _}, 100
    end
  end

  # -- setup helpers -------------------------------------------------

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

  defp set_dummy_api_keys! do
    for var <- ["ANTHROPIC_API_KEY", "OPENAI_API_KEY"] do
      saved = System.get_env(var)
      System.put_env(var, "q28-test-dummy-key")

      on_exit(fn ->
        if saved, do: System.put_env(var, saved), else: System.delete_env(var)
      end)
    end
  end

  defp force_legacy_stack! do
    saved = Application.get_env(:cybernetic, :llm_stack)
    Application.put_env(:cybernetic, :llm_stack, stack: :legacy_httpoison)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:cybernetic, :llm_stack, saved),
        else: Application.delete_env(:cybernetic, :llm_stack)
    end)
  end

  defp ensure_budget! do
    if Process.whereis(RateLimiter) == nil, do: start_supervised!(RateLimiter)
    RateLimiter.reset_budget(:s4_llm)
    on_exit(fn -> RateLimiter.reset_budget(:s4_llm) end)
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

  defp attach_fallback_handler! do
    test_pid = self()
    handler = "q28-fallback-#{System.unique_integer([:positive])}"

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

  defp attach_provider_result_handler! do
    test_pid = self()
    handler = "q28-provider-result-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:cyb, :s4, :provider, :result],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:provider_result, metadata.provider, metadata.status})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  # -- canned-response TCP stub --------------------------------------
  # Test-support only (Gate 8): serves exactly one request on an
  # ephemeral loopback port with the given status and JSON body, and
  # reports the raw request to the test pid.

  defp start_http_stub!(status, body) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    test_pid = self()
    spawn(fn -> serve_stub_once(listen, status, body, test_pid) end)
    on_exit(fn -> :gen_tcp.close(listen) end)
    port
  end

  defp serve_stub_once(listen, status, body, test_pid) do
    case :gen_tcp.accept(listen, 15_000) do
      {:ok, socket} ->
        request = read_stub_request(socket, "")
        send(test_pid, {:stub_request, request})

        response =
          "HTTP/1.1 #{status} #{reason_phrase(status)}\r\n" <>
            "content-type: application/json\r\n" <>
            "content-length: #{byte_size(body)}\r\n" <>
            "connection: close\r\n\r\n" <> body

        :gen_tcp.send(socket, response)
        :gen_tcp.close(socket)

      {:error, _} ->
        :ok
    end
  end

  defp read_stub_request(socket, acc) do
    if stub_request_complete?(acc) do
      acc
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_stub_request(socket, acc <> data)
        {:error, _} -> acc
      end
    end
  end

  defp stub_request_complete?(acc) do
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

  defp reason_phrase(400), do: "Bad Request"
  defp reason_phrase(401), do: "Unauthorized"
  defp reason_phrase(_), do: "X"
end
