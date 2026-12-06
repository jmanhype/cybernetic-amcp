defmodule Cybernetic.Intelligence.Embeddings do
  @moduledoc """
  The single embedding design parameter (DP) for the whole system.

  Before this module existed (Axiomatic Design coupling register #4/#5,
  Issue #86), three subsystems each generated their own counterfeit
  embeddings:

  - `Cybernetic.Capabilities.Registry` hashed text with SHA-256 and
    dressed the bytes up as a 16-dimension vector.
  - `Cybernetic.Content.SemanticContainer` fell back to the same
    hash-expansion trick whenever ReqLLM was unavailable.
  - `Cybernetic.VSM.System4.Memory` generated 768 *random* floats per
    query and never actually compared them to anything.

  All three now delegate here. This module calls a real embedding
  provider — the same `embed/2` implementations the S4 LLM providers
  already expose — and normalizes their result shapes to a plain
  `{:ok, [float()]}`.

  ## No pseudo fallback

  If the configured provider is unreachable or returns an error, that
  error is returned to the caller. This module will never fabricate a
  hash-based or random vector: a fake embedding is worse than no
  embedding, because every downstream similarity score computed from it
  is meaningless while looking meaningful. Callers decide how to
  degrade (skip indexing, keyword fallback, empty result set).
  Input errors return like provider errors: a non-binary input yields
  `{:error, :non_string_input}`, and callers degrade exactly as they
  do for a provider failure.

  ## Configuration

      config :cybernetic, :embeddings,
        provider: :ollama,
        model: "nomic-embed-text",
        dimensions: 768

  `provider` is `:ollama` (default, local, no API key), `:openai`
  (the S4 chat provider's endpoint), `:openai_http`
  (`Cybernetic.Intelligence.Embeddings.OpenAICompatible` — any
  OpenAI-shaped embeddings endpoint with its OWN base URL and key,
  for environments where Ollama does not exist and the chat endpoint
  serves no embeddings), or any module implementing
  `embed(text, opts)` — the module form is the seam tests use to
  inject a deterministic provider. `model` is passed through to the
  provider only when set; provider defaults apply otherwise.
  Per-call `opts` (`provider:`, `model:`) override config.
  `config/runtime.exs` selects provider/model/dimensions from the
  `EMBEDDINGS_PROVIDER` / `EMBEDDINGS_MODEL` / `EMBEDDINGS_DIMENSIONS`
  environment variables when they are set.

  ## Availability

  `status/0` is the queryable availability contract: it reports the
  configured provider, model, and dimensions plus the result of a
  live probe embed. Provider failures are also logged here (one
  warning per failed call) so a degraded run is visible in the record
  instead of silently returning empty semantic results.
  """

  require Logger

  alias Cybernetic.Intelligence.Embeddings.OpenAICompatible
  alias Cybernetic.VSM.System4.Providers.{Ollama, OpenAI}

  @type provider :: :ollama | :openai | :openai_http | module()

  @type status :: %{
          provider: provider(),
          model: String.t() | nil,
          dimensions: pos_integer() | nil,
          available: boolean(),
          probe: :ok | {:error, term()}
        }

  @doc """
  Embed `text` with the configured provider.

  Returns `{:ok, embedding}` with the provider's vector as a list of
  floats, or `{:error, reason}` when the provider fails. Provider
  errors are propagated unchanged — never replaced with a fabricated
  vector.
  """
  @spec embed(term(), keyword()) :: {:ok, [float()]} | {:error, term()}
  def embed(text, opts \\ []) when is_binary(text) do
    config = Application.get_env(:cybernetic, :embeddings, [])
    provider = Keyword.get(opts, :provider) || Keyword.get(config, :provider, :ollama)
    model = Keyword.get(opts, :model) || Keyword.get(config, :model)

    provider_opts = if model, do: [model: model], else: []

    result =
      case provider_module(provider) do
        {:ok, module} ->
          module
          |> apply(:embed, [text, provider_opts])
          |> normalize_result()
          |> validate_dimensions(config)

        {:error, _} = error ->
          error
      end

    case result do
      {:ok, _vector} ->
        result

      {:error, reason} ->
        Logger.warning(
          "Embeddings: provider #{inspect(provider)} failed (#{inspect(reason)}); " <>
            "semantic features degrade until it recovers"
        )

        result
    end
  end

  # Totality clause (Q-35): a non-binary input is an input error, not
  # a crash — it returns exactly like a provider failure so every
  # caller's {:error, _} degrade path engages.
  def embed(_text, _opts), do: {:error, :non_string_input}

  @doc """
  Report the embeddings layer's configuration and live availability.

  Performs one probe embed through the configured provider (a real,
  minimal provider call) and reports whether it succeeded. When the
  provider is down this returns `available: false` with the probe's
  error — it never raises and never claims availability it did not
  just demonstrate.
  """
  @spec status() :: status()
  def status do
    config = Application.get_env(:cybernetic, :embeddings, [])
    provider = Keyword.get(config, :provider, :ollama)

    probe =
      case embed("status probe") do
        {:ok, _vector} -> :ok
        {:error, _reason} = error -> error
      end

    %{
      provider: provider,
      model: Keyword.get(config, :model),
      dimensions: Keyword.get(config, :dimensions),
      available: probe == :ok,
      probe: probe
    }
  end

  # A vector of the wrong size is worse than an error: every index in
  # the system is built for the configured dimensions, and a
  # mismatched vector would corrupt similarity math silently. Refuse
  # it at this single choke point, for every provider.
  @spec validate_dimensions({:ok, [float()]} | {:error, term()}, keyword()) ::
          {:ok, [float()]} | {:error, term()}
  defp validate_dimensions({:ok, vector}, config) do
    case Keyword.get(config, :dimensions) do
      nil ->
        {:ok, vector}

      expected ->
        actual = length(vector)

        if actual == expected do
          {:ok, vector}
        else
          {:error, {:dimension_mismatch, expected, actual}}
        end
    end
  end

  defp validate_dimensions({:error, _reason} = error, _config), do: error

  @spec provider_module(provider()) ::
          {:ok, module()} | {:error, {:unknown_embedding_provider, term()}}
  defp provider_module(:ollama), do: {:ok, Ollama}
  defp provider_module(:openai), do: {:ok, OpenAI}
  defp provider_module(:openai_http), do: {:ok, OpenAICompatible}

  defp provider_module(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :embed, 2) do
      {:ok, module}
    else
      {:error, {:unknown_embedding_provider, module}}
    end
  end

  defp provider_module(other), do: {:error, {:unknown_embedding_provider, other}}

  # Providers return {:ok, %{embeddings: vector, dimensions: n, usage: _}}
  # (note: the S4 providers use the plural key `embeddings` for a single
  # vector). Accept that shape plus the plainer variants so new
  # providers and test doubles do not have to match it exactly.
  @spec normalize_result(term()) :: {:ok, [float()]} | {:error, term()}
  defp normalize_result({:ok, vector}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{embedding: vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{embeddings: vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{"embedding" => vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{"embeddings" => vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:error, _reason} = error), do: error

  defp normalize_result(other), do: {:error, {:unexpected_embedding_response, other}}
end
