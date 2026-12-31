defmodule Cybernetic.Workloads.SDLC.Workers.Coder do
  @moduledoc """
  The `:coder` worker kind: dispatch one mandated coding
  task to an executor and record the candidate patch
  (producing-S1 build, step 3).

  The worker proposes; it does not judge. The actual loop
  runs through a `Cybernetic.VSM.Node.Executor` — a module
  implementing the behaviour, or a fun of the same shape.
  Which executor runs is the *mandate's* choice (track C):
  `mandate.executor` names `:glm` (the default; the
  in-process GLM loop) or `:opencode` (the oh-my-opencode
  harness as an external process). An executor injected as
  `ctx.executor` (`config.target.executor`) still wins —
  that is the test seam — but in production nothing sets
  it, so the mandate decides, per task. A mandate naming
  `:opencode` never falls back to the GLM executor: an
  opencode failure is recorded as an opencode failure.
  What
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

  EOS claim-before-edit (post-build directive 2): when
  the work item is linked to a card on the target repo's
  own EOS board (`:eos_card` on the item, an `:eos`
  target config), the worker claims the card — under the
  mandate's scope paths as the ownership reservation —
  BEFORE the executor runs, and the artifact carries the
  claim (`:eos_claim`) so the gate step can complete the
  card with hash-bound evidence. A refused claim aborts
  the work: editing without the reservation is exactly
  what the board exists to prevent. An executor failure
  after a successful claim releases the card back to
  todo. EOS stays environment: the claim is
  coordination, never authority — the mandate and the
  ChildS3 seam govern whether this worker runs at all.

  Craft study-before-edit (Track A hookup): when the
  work item carries a `:study` hint, the item's target
  is studied with Craft Anything through the Hermes
  registry (`Cybernetic.Workloads.SDLC.CraftStudy`)
  after any EOS claim and BEFORE the executor runs. The
  study rides the artifact (`:craft_study`) into the
  evidence record the gate step files — measured
  evidence about the target, next to the patch it
  informed. An unavailable Craft path never blocks the
  work: the study records itself unavailable and the
  dispatch proceeds exactly as it did before the
  hookup.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.CraftStudy
  alias Cybernetic.Workloads.SDLC.EOS
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor
  alias Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor

  @impl true
  def kind, do: :coder

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()} | {:error, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config} = ctx) do
    with {:ok, repo_path} <- repo_path(ctx),
         {:ok, claim} <- maybe_claim(ctx, config, mandate, repo_path),
         study = maybe_study(ctx, config, mandate, repo_path),
         {:ok, result} <- dispatch_guarded(ctx, config, mandate, repo_path, claim) do
      artifact =
        %{
          item_id: mandate.item_id,
          kind: :patch,
          patch: result.patch,
          files_changed: result.files_changed,
          turns: result.turns,
          executor: mandate.executor,
          executor_status: result.status
        }
        |> put_claim(claim)
        |> put_study(study)

      Log.record(
        :s1_patch_proposed,
        Map.merge(
          %{
            node_id: config.node_id,
            repo: Map.get(config.target, :repo),
            item_id: mandate.item_id,
            executor: mandate.executor,
            executor_status: result.status,
            files_changed: result.files_changed,
            turns: result.turns,
            patch_bytes: byte_size(result.patch)
          },
          Coordinates.from_ctx(ctx)
        )
      )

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
        Log.record(
          :s1_patch_failed,
          Map.merge(
            %{
              node_id: config.node_id,
              repo: Map.get(config.target, :repo),
              item_id: mandate.item_id,
              executor: mandate.executor,
              reason: inspect(reason)
            },
            Coordinates.from_ctx(ctx)
          )
        )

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

  # --- EOS claim-before-edit (directive 2) ------------

  # Claims the item's board card when the item is
  # board-linked and the target carries an EOS config;
  # otherwise there is nothing to claim and the work
  # proceeds exactly as before the adapter existed.
  defp maybe_claim(ctx, config, mandate, repo_path) do
    item = ctx[:item] || %{}
    eos = ctx[:eos]
    card = item[:eos_card]

    if is_binary(card) and is_map(eos) and is_binary(eos[:epic]) and
         EOS.available?(repo_path) do
      agent = eos[:agent] || default_agent(config)
      attempt_claim(ctx, config, mandate, repo_path, eos.epic, card, agent)
    else
      {:ok, nil}
    end
  end

  defp attempt_claim(ctx, config, mandate, repo_path, epic, card, agent) do
    result = EOS.claim(repo_path, epic, card, agent, mandate.scope.paths, eos_opts(ctx))

    case result do
      :ok ->
        record_claim(ctx, config, mandate, card, :claimed, agent: agent)
        {:ok, %{card_id: card, epic: epic, agent: agent}}

      {:error, {:claim_refused, output}} ->
        record_claim(ctx, config, mandate, card, :refused, reason: output)
        {:error, {:eos_claim_refused, output}}

      {:error, reason} ->
        record_claim(ctx, config, mandate, card, :error, reason: inspect(reason))
        {:error, {:eos_claim_failed, reason}}
    end
  end

  defp record_claim(ctx, config, mandate, card, outcome, extra) do
    payload =
      Map.merge(
        %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: mandate.item_id,
          card_id: card,
          outcome: outcome
        },
        Map.new(extra)
      )
      |> Map.merge(Coordinates.from_ctx(ctx))

    Log.record(:s1_eos_claim, payload)
  end

  # Runs the executor; on failure with a live claim,
  # releases the card back to todo first — the board
  # must never be left holding a claim nobody is
  # working under.
  defp dispatch_guarded(ctx, config, mandate, repo_path, claim) do
    case dispatch(ctx, mandate, repo_path, ctx[:item] || %{}) do
      {:ok, result} ->
        {:ok, result}

      {:error, reason} = error ->
        if claim, do: release_after_failure(ctx, config, mandate, repo_path, claim, reason)
        error
    end
  end

  defp release_after_failure(ctx, config, mandate, repo_path, claim, reason) do
    result =
      EOS.release(
        repo_path,
        claim.epic,
        claim.card_id,
        claim.agent,
        "todo",
        "executor failed: #{inspect(reason)}",
        eos_opts(ctx)
      )

    Log.record(
      :s1_eos_release,
      Map.merge(
        %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: mandate.item_id,
          card_id: claim.card_id,
          status: "todo",
          outcome: if(match?(:ok, result), do: :released, else: :release_failed)
        },
        Coordinates.from_ctx(ctx)
      )
    )

    :ok
  end

  defp put_claim(artifact, nil), do: artifact
  defp put_claim(artifact, claim), do: Map.put(artifact, :eos_claim, claim)

  # --- Craft study-before-edit (Track A hookup) ------
  #
  # Runs the item's Craft study when it carries a
  # `:study` hint; returns the study map for the
  # artifact, or nil when no study was requested (the
  # artifact then stays exactly what it was before the
  # hookup). The outcome is audit-recorded either way a
  # study was requested — completed with an excerpt of
  # the engine's output, or unavailable with the reason.
  # A study never fails the work: CraftStudy.run/2
  # degrades to {:unavailable, _} on any Craft failure.
  defp maybe_study(ctx, config, mandate, repo_path) do
    item = ctx[:item] || %{}

    case CraftStudy.run(item,
           invoker: ctx[:craft_invoker],
           default_target: repo_path
         ) do
      :not_requested ->
        nil

      {outcome, study} ->
        record_study(ctx, config, mandate, outcome, study)
        study
    end
  end

  defp record_study(ctx, config, mandate, outcome, study) do
    payload =
      %{
        node_id: config.node_id,
        repo: Map.get(config.target, :repo),
        item_id: mandate.item_id,
        outcome: if(outcome == :ok, do: :completed, else: :unavailable),
        target: study.target
      }
      |> put_study_details(outcome, study)
      |> Map.merge(Coordinates.from_ctx(ctx))

    Log.record(:s1_craft_study, payload)
  end

  defp put_study_details(payload, :ok, study) do
    Map.merge(payload, %{
      tools: study.tools,
      output_chars: study.output_chars,
      truncated: study.truncated,
      excerpt: String.slice(study.output, 0, 500)
    })
  end

  defp put_study_details(payload, :unavailable, study) do
    Map.put(payload, :reason, study.reason)
  end

  defp put_study(artifact, nil), do: artifact
  defp put_study(artifact, study), do: Map.put(artifact, :craft_study, study)

  defp default_agent(%Config{node_id: node_id}) do
    "amcp-" <> String.replace(node_id, "/", "-")
  end

  defp eos_opts(ctx) do
    if runner = ctx[:eos_runner], do: [runner: runner], else: []
  end

  defp dispatch(ctx, mandate, repo_path, item) do
    job = %{
      repo_path: repo_path,
      item: item,
      llm: ctx[:llm],
      work_root: ctx[:work_root],
      opencode_runner: ctx[:opencode_runner]
    }

    case ctx[:executor] || executor_module(mandate) do
      executor when is_atom(executor) -> executor.execute(mandate, job)
      executor when is_function(executor, 2) -> executor.(mandate, job)
      _other -> {:error, :invalid_executor}
    end
  end

  # The mandate names the hands (track C): `:opencode`
  # runs the oh-my-opencode executor; anything else —
  # `:glm`, the default every pre-seam mandate carries —
  # runs the GLM executor, exactly as before the seam
  # existed.
  defp executor_module(%Mandate{executor: :opencode}), do: OpencodeExecutor
  defp executor_module(%Mandate{}), do: GLMExecutor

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
