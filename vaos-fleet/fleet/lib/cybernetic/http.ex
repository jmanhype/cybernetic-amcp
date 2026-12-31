defmodule Cybernetic.HTTP do
  @moduledoc """
  The fleet's small internal HTTP client, over Req/Finch.

  This replaced HTTPoison/hackney (2026-12-10): hackney 4's `h2`
  dependency and the OpenTelemetry exporter's
  `grpcbox -> chatterbox` chain ship the same four `h2_*` modules,
  so `mix release` refused to assemble at all, and `mix run` only
  tolerated the pair by code-path shadowing. Req was already a
  direct dependency; retiring the second HTTP stack removes the
  collision without touching OTLP transport (the exporter's
  `http_protobuf` option would not have: `grpcbox` is a hard
  dependency and application of `opentelemetry_exporter` either
  way).

  The surface is deliberately the shape the callers already used —
  `get/3` and `post/4` returning
  `{:ok, %Cybernetic.HTTP.Response{status_code, body, headers}}` or
  `{:error, %Cybernetic.HTTP.Error{reason}}` — so provider retry,
  status, and error-classification logic did not change with the
  transport. Options are exactly `:timeout` (connect, ms) and
  `:recv_timeout` (response wait, ms); anything else raises rather
  than being silently dropped.

  Semantics pinned against Req's defaults, because several differ
  from the old stack:

    * `retry: false` — Req retries safe transient failures by
      default; every caller here owns its own retry policy (or
      honestly wants one attempt), so the transport never retries.
    * `redirect: false` — a 3xx is returned to the caller, as
      before; no caller opted into following redirects.
    * `decode_body: false` — the body is the raw binary; callers
      decode JSON themselves and see decode failures.
    * Response headers are a list of `{name, value}` tuples with
      downcased names (Req's map of lists is flattened; a repeated
      header yields one tuple per value).
    * Transport failures keep their reason atom (`:timeout`,
      `:econnrefused`, ...) so existing matches keep working;
      other Req exceptions carry the exception struct as the
      reason.

  Pooling is Finch's per-origin pool under `Req.Finch`. The old
  `:ollama_pool` / `:together_pool` hackney pool names were never
  configured or started anywhere in the kit, so no pool sizing was
  lost; pool checkout is bounded by the caller's `:timeout`
  instead of Finch's 5 s default.

  Proxy: hackney honoured the proxy environment; Req/Finch ignores
  it. To keep proxy-only egress hosts working, the scheme's
  `http_proxy`/`https_proxy` (or uppercase) value is passed to
  Finch explicitly as a CONNECT proxy — except for loopback
  targets and `no_proxy`/`NO_PROXY` hosts, which always go direct
  (hackney proxied even loopback and hung against local endpoints;
  direct loopback is a deliberate improvement, matching the
  embeddings provider's earlier finding). No proxy env, direct
  everywhere.
  """

  defmodule Response do
    @moduledoc "A completed HTTP response: status, raw body, header tuples."
    @type t :: %__MODULE__{
            status_code: non_neg_integer(),
            body: binary(),
            headers: [{String.t(), String.t()}]
          }
    defstruct status_code: nil, body: "", headers: []
  end

  defmodule Error do
    @moduledoc "A transport failure. `reason` is an atom where the transport named one."
    @type t :: %__MODULE__{reason: term()}
    defstruct [:reason]
  end

  @default_timeout_ms 8_000
  @default_recv_timeout_ms 5_000

  @doc "GET `url` with header tuples. Options: `:timeout`, `:recv_timeout` (ms)."
  @spec get(String.t(), [{String.t(), String.t()}], keyword()) ::
          {:ok, Response.t()} | {:error, Error.t()}
  def get(url, headers \\ [], options \\ []) do
    request(:get, url, nil, headers, options)
  end

  @doc "POST raw `body` to `url`. Options: `:timeout`, `:recv_timeout` (ms)."
  @spec post(String.t(), iodata(), [{String.t(), String.t()}], keyword()) ::
          {:ok, Response.t()} | {:error, Error.t()}
  def post(url, body, headers \\ [], options \\ []) do
    request(:post, url, body, headers, options)
  end

  defp request(method, url, body, headers, options) do
    case Keyword.keys(options) -- [:timeout, :recv_timeout] do
      [] -> :ok
      unknown -> raise ArgumentError, "unsupported Cybernetic.HTTP options: #{inspect(unknown)}"
    end

    timeout = Keyword.get(options, :timeout, @default_timeout_ms)
    recv_timeout = Keyword.get(options, :recv_timeout, @default_recv_timeout_ms)

    req_options =
      [
        method: method,
        url: url,
        headers: headers,
        connect_options: [timeout: timeout] ++ proxy_connect_options(url),
        receive_timeout: recv_timeout,
        pool_timeout: timeout,
        retry: false,
        redirect: false,
        decode_body: false
      ]
      |> then(fn opts -> if body == nil, do: opts, else: Keyword.put(opts, :body, body) end)

    case Req.request(req_options) do
      {:ok, %Req.Response{status: status, body: response_body, headers: response_headers}} ->
        {:ok,
         %Response{
           status_code: status,
           body: response_body || "",
           headers: header_tuples(response_headers)
         }}

      {:error, %Req.TransportError{reason: reason}} ->
        {:error, %Error{reason: reason}}

      {:error, exception} ->
        {:error, %Error{reason: exception}}
    end
  end

  defp header_tuples(headers) when is_map(headers) do
    Enum.flat_map(headers, fn {name, values} ->
      Enum.map(List.wrap(values), fn value -> {String.downcase(name), value} end)
    end)
  end

  defp header_tuples(headers) when is_list(headers), do: headers

  @doc """
  Finch/Mint CONNECT proxy options for `url`, from the proxy env
  vars (see the moduledoc). Shared with the embeddings provider so
  the fleet has one proxy reading, not two.
  """
  @spec proxy_connect_options(String.t()) :: keyword()
  def proxy_connect_options(url) do
    with proxy_url when is_binary(proxy_url) and proxy_url != "" <- proxy_env(url),
         false <- proxy_bypassed?(url) do
      finch_proxy_options(proxy_url)
    else
      _no_proxy -> []
    end
  end

  defp proxy_env(url) do
    case URI.parse(url).scheme do
      "https" -> System.get_env("https_proxy") || System.get_env("HTTPS_PROXY")
      _other -> System.get_env("http_proxy") || System.get_env("HTTP_PROXY")
    end
  end

  defp finch_proxy_options(proxy_url) do
    uri = URI.parse(proxy_url)

    proxy_headers =
      case uri.userinfo do
        nil -> []
        "" -> []
        userinfo -> [{"proxy-authorization", "Basic " <> Base.encode64(userinfo)}]
      end

    [
      proxy: {:http, uri.host, uri.port, []},
      proxy_headers: proxy_headers
    ]
  end

  defp proxy_bypassed?(url) do
    host = url |> URI.parse() |> Map.get(:host) || ""

    loopback?(host) or
      Enum.any?(no_proxy_entries(), fn entry ->
        entry == "*" or String.ends_with?(host, entry)
      end)
  end

  defp loopback?(host), do: host in ["localhost", "127.0.0.1", "::1", "[::1]"]

  defp no_proxy_entries do
    (System.get_env("no_proxy") || System.get_env("NO_PROXY") || "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
  end
end
