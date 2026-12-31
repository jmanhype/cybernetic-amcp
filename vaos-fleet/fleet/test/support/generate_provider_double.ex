defmodule Cybernetic.TestSupport.GenerateProviderDouble do
  @moduledoc """
  Scripted `generate/2` provider double for tests ONLY.

  Stands in for a System 4 LLM provider (the OpenAI-shaped
  one in production) behind
  `Cybernetic.Workloads.SDLC.DefaultLLM`. Results are
  shaped EXACTLY like the real OpenAI provider's
  `generate/2` result — `{:ok, %{text: ..., tokens: ...,
  usage: ..., tool_calls: [], finish_reason: :stop}}` —
  so a default-path test proves the shipped wiring can
  consume what production actually returns. No network,
  no live model: the script is a queue of canned results
  held in an agent whose pid lives in this module's
  application env.
  """

  @doc """
  Starts a fresh script: a queue of `generate/2` results,
  one per call, in order. Prompts received are recorded
  for `prompts/0`. Linked to the caller, so the script
  dies with the test process.
  """
  @spec script([{:ok, map()} | {:error, term()}]) :: {:ok, pid()}
  def script(results) when is_list(results) do
    {:ok, pid} = Agent.start_link(fn -> %{results: results, prompts: [], opts: []} end)
    Application.put_env(:cybernetic, __MODULE__, agent: pid)
    {:ok, pid}
  end

  @doc "The prompts the double has received, in order."
  @spec prompts() :: [String.t()]
  def prompts do
    Agent.get(agent!(), & &1.prompts)
  end

  @doc "The opts each `generate/2` call received, in order."
  @spec call_opts() :: [keyword()]
  def call_opts do
    Agent.get(agent!(), & &1.opts)
  end

  @doc """
  A `generate/2` result shaped exactly like the real
  OpenAI provider's: the model's raw reply under `:text`,
  token counts, usage, no tool calls, `:stop` finish.
  """
  @spec ok_result(String.t()) :: {:ok, map()}
  def ok_result(text) when is_binary(text) do
    {:ok,
     %{
       text: text,
       tokens: %{input: 11, output: 7},
       usage: %{cost_usd: 0.0, latency_ms: 1},
       tool_calls: [],
       finish_reason: :stop
     }}
  end

  @doc """
  The behaviour's raw-generation operation: pops the
  next scripted result and records the prompt.
  """
  @spec generate(String.t() | list(), keyword()) :: {:ok, map()} | {:error, term()}
  def generate(prompt, opts \\ []) do
    Agent.get_and_update(agent!(), fn state ->
      state = %{state | prompts: state.prompts ++ [prompt], opts: state.opts ++ [opts]}

      case state.results do
        [head | tail] -> {head, %{state | results: tail}}
        [] -> {{:error, :script_exhausted}, state}
      end
    end)
  end

  defp agent! do
    :cybernetic
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:agent)
  end
end
