defmodule Cybernetic.Workloads.SDLC.DefaultLLM do
  @moduledoc """
  The shipped default brain for the SDLC worker kinds
  (producing-S1 build, step 4.5).

  Both the `:reviewer` kind and the coder's GLM executor
  take an injectable llm fun; this module is what runs
  when nothing is injected. It is generate-backed: it
  calls the configured System 4 provider's `generate/2`
  operation — the behaviour's raw-generation operation,
  which carries no analysis system prompt — and extracts
  the model's raw reply from the result's `:text`.

  The analysis path (`analyze_episode`) cannot serve
  these workers: its payload forces a JSON analysis
  object, so neither the reviewer's `VERDICT:` first
  line nor the coder's FILE-block protocol survives it,
  and its result handling invited the `:content`/`:text`
  mismatch step 4 proved live. Step 4's proof therefore
  ran both kinds through an injected generate-backed
  fun; this module makes that wiring the default.

  The provider is the OpenAI-shaped System 4 provider
  (`Cybernetic.VSM.System4.Providers.OpenAI`) — GLM in
  production via `config/runtime.exs` (base URL + key) —
  and can be pointed elsewhere (another provider, a
  test double) through application config:

      config :cybernetic, Cybernetic.Workloads.SDLC.DefaultLLM,
        provider: MyProvider

  Callers may pass provider options through `generate/2`
  — a per-call envelope (`max_tokens`, `recv_timeout`,
  ...) for callers whose replies are not the short
  analysis shape the provider defaults are sized for.
  The coder executor does (executor fix, 2026-12-06);
  callers that pass nothing get the provider defaults,
  exactly as before the passthrough existed.
  """

  @default_provider Cybernetic.VSM.System4.Providers.OpenAI

  @doc """
  Generates a raw completion for `prompt` through the
  configured provider and returns the model's reply
  text. `opts` are the provider's own generation
  options, passed through untouched. A provider error
  propagates as `{:error, _}` — surfaced honestly by
  the callers, never masked.
  """
  @spec generate(String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def generate(prompt, opts \\ [])

  def generate(prompt, opts) when is_binary(prompt) do
    case provider().generate(prompt, opts) do
      {:ok, result} when is_map(result) -> {:ok, extract_text(result)}
      {:ok, other} -> {:ok, inspect(other)}
      {:error, reason} -> {:error, reason}
    end
  end

  # Provider results are not one shape: the OpenAI-shaped
  # provider carries the model's raw reply under `:text`
  # (with `:summary` as its parsed fallback), others use
  # `:content`. Prefer the raw reply — that is where the
  # VERDICT line and the FILE blocks live — and fall
  # back to the summary, then to the inspected map (which
  # parses :unparseable / no-blocks rather than inventing
  # a verdict or a patch).
  defp extract_text(result) do
    cond do
      is_binary(result[:text]) -> result.text
      is_binary(result[:content]) -> result.content
      is_binary(result[:summary]) -> result.summary
      true -> inspect(result)
    end
  end

  defp provider do
    :cybernetic
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:provider, @default_provider)
  end
end
