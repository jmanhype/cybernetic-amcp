defmodule Cybernetic.VSM.System5.SOPEngine.Runners.Workflow do
  @moduledoc """
  `workflow` runner: hands a named event to WorkflowHooks'
  `process_event/2` — the IP-10/IP-37 seam, in the direction
  SOP → hooks (§3).

  WorkflowHooks is booted standalone by Phase 3 branch 5; until then
  (or whenever it is not running) the step fails closed with
  `{:error, :workflow_hooks_unavailable}` rather than dropping the
  event silently.
  """

  alias Cybernetic.Intelligence.CEP.WorkflowHooks

  @spec run(map(), map(), map()) :: {:ok, map(), map()} | {:error, term()}
  def run(step, acc, _ctx) do
    event = step["event"]

    cond do
      not is_map(event) ->
        {:error, {:invalid_step, step}}

      Process.whereis(WorkflowHooks) == nil ->
        {:error, :workflow_hooks_unavailable}

      true ->
        :ok = WorkflowHooks.process_event(event)
        {:ok, acc, %{"handed_off" => true}}
    end
  end
end
