defmodule Cybernetic.Workloads.SDLC.Workers.Coder do
  @moduledoc """
  The `:coder` worker kind: dispatch one mandated coding
  task to an executor and record the candidate patch
  (producing-S1 build, step 3).

  The worker proposes; it does not judge. The actual loop
  runs through a `Cybernetic.VSM.Node.Executor` — a module
  implementing the behaviour, or a fun of the same shape —
  injected as `ctx.executor` (`config.target.executor`),
  defaulting to
  `Cybernetic.Workloads.SDLC.Executors.GLMExecutor`. What
  comes back is a *candidate*: the workload runs it
  through the 5-gate stack
  (`Cybernetic.Workloads.SDLC.Gates`) outside this
  worker's control, and the deliverable is the patch plus
  its evidence record — never an auto-opened pull
  request. A human promotes a verified patch.

  Outcomes are recorded as `:s1_patch_proposed` (a
  candidate exists, with its executor status — `:complete`
  or `:incomplete`) or `:s1_patch_failed` (no candidate),
  and written as the node's belief about the item through
  the step-2.5 seam (`"code:<item_id>"`) — the workload's
  gate step then supersedes that belief with the gated
  state once the 5-gate verdict lands.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor

  @impl true
  def kind, do: :coder

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()} | {:error, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config} = ctx) do
    with {:ok, repo_path} <- repo_path(ctx),
         {:ok, result} <- dispatch(ctx, mandate, repo_path, ctx[:item] || %{}) do
      artifact = %{
        item_id: mandate.item_id,
        kind: :patch,
        patch: result.patch,
        files_changed: result.files_changed,
        turns: result.turns,
        executor_status: result.status
      }

      Log.record(:s1_patch_proposed, %{
        node_id: config.node_id,
        repo: Map.get(config.target, :repo),
        item_id: mandate.item_id,
        executor_status: result.status,
        files_changed: result.files_changed,
        turns: result.turns,
        patch_bytes: byte_size(result.patch)
      })

      # What the kind learned, kept as a belief under the
      # node's namespace (step 2.5) — a candidate exists,
      # with its completeness and scope. Best-effort: a
      # belief write never fails the work.
      _ =
        Beliefs.put(
          config,
          "code:#{mandate.item_id}",
          %{
            executor_status: result.status,
            files_changed: result.files_changed,
            turns: result.turns
          },
          ctx[:belief_opts] || []
        )

      contribute(ctx, mandate)
      {:ok, artifact}
    else
      {:error, reason} ->
        Log.record(:s1_patch_failed, %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: mandate.item_id,
          reason: inspect(reason)
        })

        _ =
          Beliefs.put(
            config,
            "code:#{mandate.item_id}",
            %{executor_status: :failed, reason: inspect(reason)},
            ctx[:belief_opts] || []
          )

        {:error, reason}
    end
  end

  defp repo_path(ctx) do
    case ctx[:repo_path] do
      path when is_binary(path) -> {:ok, path}
      _ -> {:error, :no_repo_path}
    end
  end

  defp dispatch(ctx, mandate, repo_path, item) do
    job = %{repo_path: repo_path, item: item, llm: ctx[:llm], work_root: ctx[:work_root]}

    case ctx[:executor] || GLMExecutor do
      executor when is_atom(executor) -> executor.execute(mandate, job)
      executor when is_function(executor, 2) -> executor.(mandate, job)
      _other -> {:error, :invalid_executor}
    end
  end

  defp contribute(ctx, mandate) do
    if plan_id = ctx[:plan_id] do
      PlanBoard.submit_contribution(plan_id, %{
        system: :sdlc,
        steps: [
          %{
            id: "patch-#{mandate.item_id}",
            action: "code",
            system: :sdlc,
            inputs: %{item_id: mandate.item_id, node_id: ctx.config.node_id},
            outputs: [:patch_record],
            dependencies: []
          }
        ],
        resources: [],
        priority: 2
      })
    end

    :ok
  end
end
