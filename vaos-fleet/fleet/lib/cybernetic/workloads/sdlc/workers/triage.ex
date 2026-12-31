defmodule Cybernetic.Workloads.SDLC.Workers.Triage do
  @moduledoc """
  The `:triage` worker kind: classify one queue item
  (issue or PR) and record the verdict (producing-S1
  build, step 1).

  This is the node's original System 1 work, re-expressed
  as a worker kind so the dispatch seam — mandate,
  kind-governed admission, recorded outcome — is the only
  path any work takes into the node. The behavior is the
  pre-seam behavior exactly: the classification comes from
  `Cybernetic.Workloads.SDLC.triage/1`, the outcome is
  recorded as `:sdlc_triage`, and within a cycle the
  verdict is contributed to the cycle's plan. The ctx is
  `%{config: %Config{}, item: map(), plan_id: id | nil}`.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC

  @impl true
  def kind, do: :triage

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()}
  def run(%Mandate{} = _mandate, %{config: %Config{} = config, item: item} = ctx) do
    result = SDLC.triage(item)

    Log.record(
      :sdlc_triage,
      Map.merge(
        %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: result.item_id,
          kind: result.kind,
          priority: result.priority
        },
        Coordinates.from_ctx(ctx)
      )
    )

    # What the kind learned, kept as a belief under the
    # node's namespace (step 2.5) — the node's working
    # memory alongside the audit record. Best-effort: a
    # belief write never fails the work.
    _ =
      Beliefs.put(
        config,
        "triage:#{result.item_id}",
        %{priority: result.priority, kind: result.kind},
        ctx[:belief_opts] || []
      )

    if plan_id = ctx[:plan_id] do
      PlanBoard.submit_contribution(plan_id, %{
        system: :sdlc,
        steps: [
          %{
            id: "triage-#{result.item_id}",
            action: "triage",
            system: :sdlc,
            inputs: %{item_id: result.item_id, node_id: config.node_id},
            outputs: [:triage_record],
            dependencies: []
          }
        ],
        resources: [],
        priority: board_priority(result.priority)
      })
    end

    :telemetry.execute([:cybernetic, :work, :finished], %{count: 1}, %{
      node_id: config.node_id,
      kind: :sdlc_triage,
      item_id: result.item_id
    })

    {:ok, result}
  end

  # The Plan Board orders contributions by integer priority.
  defp board_priority(:high), do: 3
  defp board_priority(:medium), do: 2
  defp board_priority(:normal), do: 1
end
