defmodule Cybernetic.HTTPTest do
  @moduledoc """
  Loopback transport tests for the Req/Finch adapter that replaced
  HTTPoison/hackney: the caller shapes, and the Req defaults that
  had to be pinned off (retry, redirect, body decoding).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.EmbeddingsHTTPServer, as: Server

  setup do
    # The adapter must go direct to loopback even with a proxy env
    # that would otherwise swallow the request.
    saved =
      for name <- ~w(http_proxy HTTP_PROXY https_proxy HTTPS_PROXY no_proxy NO_PROXY),
          do: {name, System.get_env(name)}

    System.put_env("http_proxy", "http://127.0.0.1:1")
    System.put_env("https_proxy", "http://127.0.0.1:1")
    System.delete_env("no_proxy")
    System.delete_env("NO_PROXY")

    on_exit(fn ->
      Enum.each(saved, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)

    :ok
  end

  test "POST preserves method, headers, raw body; JSON body is not decoded" do
    {:ok, server, base} = Server.start_link(fn _req -> {200, ~s({"ok":true})} end)

    assert {:ok, %Cybernetic.HTTP.Response{status_code: 200, body: ~s({"ok":true})}} =
             Cybernetic.HTTP.post(
               base <> "/v1/chat",
               ~s({"a":1}),
               [{"Content-Type", "application/json"}, {"authorization", "Bearer test"}],
               timeout: 5_000,
               recv_timeout: 5_000
             )

    request = Server.last_request(server)
    assert request.method == "POST"
    assert request.path == "/v1/chat"
    assert request.body == ~s({"a":1})
    assert request.headers["authorization"] == "Bearer test"
    assert request.headers["content-type"] == "application/json"
  end

  test "429 is returned with header tuples callers can read retry-after from" do
    {:ok, _server, base} =
      Server.start_link(fn _req -> {429, [{"retry-after", "7"}], "slow down"} end)

    assert {:ok, %Cybernetic.HTTP.Response{status_code: 429, headers: headers}} =
             Cybernetic.HTTP.post(base, "{}", [], timeout: 5_000, recv_timeout: 5_000)

    assert {"retry-after", "7"} in headers
  end

  test "GET 503 is one attempt: transport retry is off" do
    {:ok, server, base} = Server.start_link(fn _req -> {503, "down"} end)

    assert {:ok, %Cybernetic.HTTP.Response{status_code: 503}} =
             Cybernetic.HTTP.get(base, [], timeout: 5_000, recv_timeout: 5_000)

    assert Server.request_count(server) == 1
  end

  test "3xx is returned, not followed" do
    {:ok, server, base} =
      Server.start_link(fn _req -> {302, [{"location", "/elsewhere"}], ""} end)

    assert {:ok, %Cybernetic.HTTP.Response{status_code: 302}} =
             Cybernetic.HTTP.get(base, [], timeout: 5_000, recv_timeout: 5_000)

    assert Server.request_count(server) == 1
  end

  test "receive timeout keeps the :timeout reason providers match on" do
    {:ok, _server, base} =
      Server.start_link(fn _req ->
        Process.sleep(600)
        {200, "{}"}
      end)

    assert {:error, %Cybernetic.HTTP.Error{reason: :timeout}} =
             Cybernetic.HTTP.get(base, [], timeout: 5_000, recv_timeout: 100)
  end

  test "connection refused keeps :econnrefused" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listen)
    :gen_tcp.close(listen)

    assert {:error, %Cybernetic.HTTP.Error{reason: :econnrefused}} =
             Cybernetic.HTTP.get("http://127.0.0.1:#{port}", [],
               timeout: 5_000,
               recv_timeout: 5_000
             )
  end

  test "unknown options raise instead of being dropped" do
    assert_raise ArgumentError, ~r/unsupported/, fn ->
      Cybernetic.HTTP.get("http://127.0.0.1:1", [], hackney: [pool: :x])
    end
  end

  test "proxy options: loopback direct, remote proxied, no_proxy honoured" do
    assert Cybernetic.HTTP.proxy_connect_options("http://127.0.0.1:11434/api") == []
    assert Cybernetic.HTTP.proxy_connect_options("http://localhost:11434/api") == []

    assert [proxy: {:http, "127.0.0.1", 1, []}, proxy_headers: []] =
             Cybernetic.HTTP.proxy_connect_options("https://api.example.com/v1")

    System.put_env("no_proxy", "example.com")
    assert Cybernetic.HTTP.proxy_connect_options("https://api.example.com/v1") == []
  end
end
