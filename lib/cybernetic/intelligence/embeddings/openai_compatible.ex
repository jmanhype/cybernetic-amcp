defmodule Cybernetic.Intelligence.Embeddings.OpenAICompatible do
  @moduledoc """
  Embeddings over any OpenAI-shaped HTTP embeddings endpoint.

  This provider exists because the layer's original options do not
  reach the environments the SDLC factory actually runs in: Ollama is
  a dev-machine local process (absent from the fleet container), and
  the S4 `Providers.OpenAI` module's base URL belongs to the *chat*
  configuration (in the fleet that is the z.ai coding endpoint, whose
  account serves no embedding models — verified 2026-12-05: the model
  list is chat-only and every embedding model name returns
  "Unknown Model").

  This provider carries its OWN base URL, path, model, and key, so the
  embeddings endpoint can differ from the chat endpoint. Any
  OpenAI-compatible embeddings API works — for example Google's
  Gemini OpenAI-compatibility endpoint
  (`https://generativelanguage.googleapis.com/v1beta/openai`) with
  model `gemini-embedding-001`, which serves real 768-dimension
  vectors when asked for `dimensions: 768`.

  ## Configuration

      config :cybernetic, Cybernetic.Intelligence.Embeddings.OpenAICompatible,
        base_url: "https://generativelanguage.googleapis.com/v1beta/openai",
        path: "/embeddings",
        api_key: {:system, "EMBEDDINGS_API_KEY"},
        model: "gemini-embedding-001"

  Every key falls back to an environment variable so credentials are
  never hardcoded: `EMBEDDINGS_BASE_URL`, `EMBEDDINGS_PATH`,
  `EMBEDDINGS_API_KEY`, `EMBEDDINGS_MODEL`. The `:api_key` config
  also accepts a plain binary (tests, local config).
  `config/runtime.exs` populates this config from those variables
  (plus `EMBEDDINGS_PROVIDER` / `EMBEDDINGS_DIMENSIONS` for the
  `Cybernetic.Intelligence.Embeddings` selection itself).

  When the configured `:embeddings` dimensions are set, they are sent
  as the request's `dimensions` parameter (OpenAI's
  text-embedding-3 family and Gemini's endpoint both honor it), so
  the returned vector matches the size the system's indexes were
  built with.

  ## Failure behavior

  No key configured → `{:error, :missing_api_key}` before any request.
  HTTP and transport failures propagate as
  `{:error, {:http_error, status, body}}` /
  `{:error, {:network_error, reason}}` — this provider never
  fabricates a vector.

  ## HTTP client and proxy

  Requests go through Req, not HTTPoison: hackney silently routes
  even loopback traffic through the `http_proxy` environment
  variable and hangs against local endpoints (executed on this VM;
  the same finding is recorded in
  `Cybernetic.Core.Resilience.AlertHandlers`, which uses Req for the
  same reason). Req/Finch ignores proxy env vars, so on hosts whose
  egress is proxy-only this provider passes the
  `https_proxy`/`HTTPS_PROXY` value to Finch explicitly as a CONNECT
  proxy — except for loopback targets and `no_proxy`/`NO_PROXY`
  hosts, which always go direct. No proxy env → direct everywhere.
  """

  require Logger

  @default_base_url "https://api.openai.com/v1"
  @default_path "/embeddings"
  @default_model "text-embedding-3-small"
  @timeout_ms 30_000

  @doc """
  Embed `text` with the configured OpenAI-compatible endpoint.

  Returns the S4 provider shape
  `{:ok, %{embeddings: vector, dimensions: n, usage: usage}}` or
  `{:error, reason}` — see the moduledoc for the failure contract.
  """
  @spec embed(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def embed(text, opts \\ []) do
    case api_key() do
      nil ->
        {:error, :missing_api_key}

      key ->
        text
        |> build_payload(opts)
        |> post(key)
        |> parse_result()
    end
  end

  @doc """
  Probe the endpoint with a one-word embed.

  Returns `:ok` when a real vector comes back, `{:error, reason}`
  otherwise. This performs a live (billable, minimal) API call — it
  is an operator probe, not a per-request check.
  """
  @spec health_check() :: :ok | {:error, term()}
  def health_check do
    case embed("health", []) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  ## Request

  defp build_payload(text, opts) do
    payload = %{
      "model" => Keyword.get(opts, :model) || config(:model) || @default_model,
      "input" => text
    }

    case dimensions(opts) do
      nil -> payload
      dims -> Map.put(payload, "dimensions", dims)
    end
  end

  defp dimensions(opts) do
    Keyword.get(opts, :dimensions) ||
      Application.get_env(:cybernetic, :embeddings, [])
      |> Keyword.get(:dimensions)
  end

  defp post(payload, key) do
    url = "#{base_url()}#{path()}"

    Req.post(url,
      json: payload,
      headers: [{"authorization", "Bearer #{key}"}],
      connect_options: [timeout: @timeout_ms] ++ proxy_connect_options(url),
      receive_timeout: @timeout_ms,
      retry: false
    )
  end

  defp parse_result({:ok, %Req.Response{status: 200, body: body}}) do
    parse_response(body)
  end

  defp parse_result({:ok, %Req.Response{status: status, body: body}}) do
    Logger.warning("Embeddings HTTP provider: HTTP #{status} from embeddings endpoint")
    {:error, {:http_error, status, body}}
  end

  defp parse_result({:error, %Req.TransportError{reason: reason}}) do
    {:error, {:network_error, reason}}
  end

  defp parse_result({:error, exception}) do
    {:error, {:network_error, Exception.message(exception)}}
  end

  defp parse_response(%{"data" => [%{"embedding" => vector} | _]} = response)
       when is_list(vector) do
    {:ok,
     %{
       embeddings: vector,
       dimensions: length(vector),
       usage: Map.get(response, "usage", %{})
     }}
  end

  defp parse_response(other), do: {:error, {:unexpected_embedding_response, other}}

  ## Configuration

  defp config(key) do
    :cybernetic
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key)
  end

  defp api_key do
    raw =
      case config(:api_key) do
        {:system, env_var} -> System.get_env(env_var)
        key when is_binary(key) -> key
        _other -> System.get_env("EMBEDDINGS_API_KEY")
      end

    case raw do
      nil -> nil
      "" -> nil
      key -> key
    end
  end

  defp base_url do
    url = config(:base_url) || System.get_env("EMBEDDINGS_BASE_URL") || @default_base_url
    String.trim_trailing(url, "/")
  end

  defp path, do: config(:path) || System.get_env("EMBEDDINGS_PATH") || @default_path

  ## Proxy (Finch/Mint CONNECT options, from the proxy env vars)

  defp proxy_connect_options(url) do
    with proxy_url when is_binary(proxy_url) and proxy_url != "" <-
           System.get_env("https_proxy") || System.get_env("HTTPS_PROXY"),
         false <- proxy_bypassed?(url) do
      finch_proxy_options(proxy_url)
    else
      _no_proxy -> []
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
