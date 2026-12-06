defmodule Cybernetic.Intelligence.EmbeddingsOpenAIHttpTest.FailingProvider do
  @moduledoc "Embedding provider that always fails — for status/0 degradation tests."
  def embed(_text, _opts), do: {:error, :provider_unavailable}
end

defmodule Cybernetic.Intelligence.EmbeddingsOpenAIHttpTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.Embeddings
  alias Cybernetic.Intelligence.Embeddings.OpenAICompatible
  alias Cybernetic.TestSupport.EmbeddingsHTTPServer

  alias Cybernetic.Intelligence.EmbeddingsOpenAIHttpTest.FailingProvider

  @vector [0.1, 0.2, 0.3, 0.4]
  @dimensions 4

  setup do
    saved_embeddings = Application.get_env(:cybernetic, :embeddings)
    saved_provider = Application.get_env(:cybernetic, OpenAICompatible)
    saved_key = System.get_env("EMBEDDINGS_API_KEY")
    System.delete_env("EMBEDDINGS_API_KEY")

    on_exit(fn ->
      restore_env(:embeddings, saved_embeddings)
      restore_env(OpenAICompatible, saved_provider)

      if saved_key,
        do: System.put_env("EMBEDDINGS_API_KEY", saved_key),
        else: System.delete_env("EMBEDDINGS_API_KEY")
    end)

    :ok
  end

  defp restore_env(key, nil), do: Application.delete_env(:cybernetic, key)
  defp restore_env(key, value), do: Application.put_env(:cybernetic, key, value)

  defp configure(base_url, provider_opts \\ []) do
    Application.put_env(
      :cybernetic,
      :embeddings,
      provider: :openai_http,
      model: "test-embedding-model",
      dimensions: @dimensions
    )

    Application.put_env(
      :cybernetic,
      OpenAICompatible,
      Keyword.merge(
        [base_url: base_url, api_key: "test-key", path: "/embeddings"],
        provider_opts
      )
    )
  end

  defp ok_responder(vector) do
    fn _request ->
      body =
        Jason.encode!(%{
          "model" => "test-embedding-model",
          "data" => [%{"embedding" => vector, "index" => 0}],
          "usage" => %{"prompt_tokens" => 3, "total_tokens" => 3}
        })

      {200, body}
    end
  end

  describe "embed/2 through the OpenAI-compatible HTTP provider" do
    test "returns the provider's vector and sends the configured request" do
      {:ok, server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      configure(base_url)

      assert {:ok, @vector} = Embeddings.embed("ruby gemstone jewelry")

      request = EmbeddingsHTTPServer.last_request(server)
      assert request.method == "POST"
      assert request.path == "/embeddings"
      assert request.headers["authorization"] == "Bearer test-key"

      payload = Jason.decode!(request.body)
      assert payload["model"] == "test-embedding-model"
      assert payload["input"] == "ruby gemstone jewelry"
      assert payload["dimensions"] == @dimensions
    end

    test "the API key can come from the EMBEDDINGS_API_KEY env var" do
      {:ok, server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      configure(base_url, api_key: nil)
      System.put_env("EMBEDDINGS_API_KEY", "env-key")

      assert {:ok, @vector} = Embeddings.embed("anything")

      request = EmbeddingsHTTPServer.last_request(server)
      assert request.headers["authorization"] == "Bearer env-key"
    end

    test "a missing API key fails before any request is made" do
      {:ok, server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      configure(base_url, api_key: nil)

      assert {:error, :missing_api_key} = Embeddings.embed("anything")
      assert EmbeddingsHTTPServer.request_count(server) == 0
    end

    test "an HTTP error propagates — no fabricated vector" do
      {:ok, _server, base_url} =
        EmbeddingsHTTPServer.start_link(fn _request ->
          {500, Jason.encode!(%{"error" => %{"message" => "boom"}})}
        end)

      configure(base_url)

      assert {:error, {:http_error, 500, _body}} = Embeddings.embed("anything")
    end

    test "an unreachable provider propagates a network error" do
      {:ok, server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      GenServer.stop(server)
      configure(base_url)

      assert {:error, {:network_error, _reason}} = Embeddings.embed("anything")
    end

    test "a vector of the wrong dimension is an error, not a silent bad vector" do
      {:ok, _server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder([0.1, 0.2, 0.3]))

      configure(base_url)

      assert {:error, {:dimension_mismatch, @dimensions, 3}} =
               Embeddings.embed("anything")
    end
  end

  describe "status/0 — the queryable availability contract" do
    test "reports an available provider with its identity" do
      {:ok, _server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      configure(base_url)

      status = Embeddings.status()
      assert status.provider == :openai_http
      assert status.model == "test-embedding-model"
      assert status.dimensions == @dimensions
      assert status.available == true
      assert status.probe == :ok
    end

    test "reports a failing provider as unavailable and does not raise" do
      Application.put_env(
        :cybernetic,
        :embeddings,
        provider: FailingProvider,
        dimensions: @dimensions
      )

      status = Embeddings.status()
      assert status.provider == FailingProvider
      assert status.available == false
      assert status.probe == {:error, :provider_unavailable}
    end

    test "reports an unreachable HTTP provider as unavailable" do
      {:ok, server, base_url} =
        EmbeddingsHTTPServer.start_link(ok_responder(@vector))

      GenServer.stop(server)
      configure(base_url)

      status = Embeddings.status()
      assert status.available == false
      assert {:error, {:network_error, _reason}} = status.probe
    end
  end
end
