defmodule Cybernetic.VSM.System5.SOPEngine.Runners do
  @moduledoc """
  The bounded SOP step-runner vocabulary (Phase 3 §3, IP-37).

  Each action is a named runner module; a step is a data map with an
  `"action"` key — an SOP carries data, never code. Steps run in
  order against an accumulator (the execution input, threaded); a
  failed step halts the SOP and the failure is recorded with the
  results of the steps that did run.

  Deliberately not in the vocabulary: a general `"http"` runner and a
  general `"mfa"`/function runner (§3 — each arrives only as its own
  ruling).
  """

  alias Cybernetic.VSM.System5.SOPEngine.Runners

  @runners %{
    "tag" => Runners.Tag,
    "publish" => Runners.Publish,
    "audit_note" => Runners.AuditNote,
    "sop" => Runners.Sop,
    "workflow" => Runners.Workflow
  }

  @doc """
  Runs `steps` against `acc`. Returns `{:ok, acc, step_results}` or
  `{:error, reason, step_results}` where `step_results` covers every
  step attempted, in order, including the failed one.
  """
  @spec run_steps([term()], map(), map()) ::
          {:ok, map(), [map()]} | {:error, term(), [map()]}
  def run_steps(steps, acc, ctx), do: do_run(steps, acc, ctx, 0, [])

  defp do_run([], acc, _ctx, _index, results), do: {:ok, acc, Enum.reverse(results)}

  defp do_run([step | rest], acc, ctx, index, results) do
    case dispatch(step, acc, ctx) do
      {:ok, acc, detail} ->
        entry =
          Map.merge(%{"index" => index, "action" => action_of(step), "outcome" => "ok"}, detail)

        do_run(rest, acc, ctx, index + 1, [entry | results])

      {:error, reason} ->
        entry = %{
          "index" => index,
          "action" => action_of(step),
          "outcome" => "error",
          "reason" => inspect(reason)
        }

        {:error, reason, Enum.reverse([entry | results])}
    end
  end

  defp dispatch(step, acc, ctx) when is_map(step) do
    case Map.fetch(@runners, step["action"]) do
      {:ok, runner} -> runner.run(step, acc, ctx)
      :error -> {:error, {:unknown_step, step}}
    end
  end

  defp dispatch(step, _acc, _ctx), do: {:error, {:unknown_step, step}}

  defp action_of(step) when is_map(step), do: step["action"]
  defp action_of(_step), do: nil
end
