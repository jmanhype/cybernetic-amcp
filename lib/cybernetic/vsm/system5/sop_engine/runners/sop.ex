defmodule Cybernetic.VSM.System5.SOPEngine.Runners.Sop do
  @moduledoc """
  `sop` runner: invokes another SOP by id — composition without a
  general call mechanism.

  The invocation goes through `SOPEngine.execute_internal/3`, the
  engine's in-process execution path (never the public API, so it
  cannot self-call). Depth and cycle discipline live there: maximum
  nesting depth 3, and an SOP may not appear twice in one invocation
  stack. The nested SOP's result becomes the accumulator; the nested
  execution is gated and audit-recorded exactly like a top-level one.
  """

  alias Cybernetic.VSM.System5.SOPEngine

  @spec run(map(), map(), map()) :: {:ok, map(), map()} | {:error, term()}
  def run(step, acc, ctx) do
    case step["sop_id"] do
      target when is_binary(target) ->
        child_ctx = %{ctx | depth: ctx.depth + 1, stack: [target | ctx.stack]}

        case SOPEngine.execute_internal(target, acc, child_ctx) do
          {:ok, %{exec_id: exec_id, result: result}} ->
            {:ok, result, %{"sop_id" => target, "exec_id" => exec_id}}

          {:error, reason} ->
            {:error, reason}
        end

      _ ->
        {:error, {:invalid_step, step}}
    end
  end
end
