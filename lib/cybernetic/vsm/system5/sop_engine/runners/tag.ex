defmodule Cybernetic.VSM.System5.SOPEngine.Runners.Tag do
  @moduledoc """
  `tag` runner: puts a key/value pair into the execution accumulator.
  The original (and previously only) SOP action, kept unchanged.
  """

  @spec run(map(), map(), map()) :: {:ok, map(), map()} | {:error, term()}
  def run(%{"key" => key, "value" => value}, acc, _ctx) when is_binary(key) do
    {:ok, Map.put(acc, key, value), %{"key" => key}}
  end

  def run(step, _acc, _ctx), do: {:error, {:invalid_step, step}}
end
