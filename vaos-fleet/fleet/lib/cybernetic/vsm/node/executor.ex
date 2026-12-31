defmodule Cybernetic.VSM.Node.Executor do
  @moduledoc """
  The executor: the "hands" a `:coder` worker kind runs
  through (producing-S1 build, step 3; RESEARCH-SIX-
  QUESTIONS.md Q4).

  The behaviour separates *deciding* from *doing*. The
  node's governance (mandate, ChildS5 envelope, ChildS3
  valve, the 5-gate stack) decides whether work may
  happen and whether its product counts; an executor only
  does the work: given a mandate and a job (a repo to work
  on, the item to work from, the LLM seam), it runs an
  external agent loop and returns the candidate patch.

  The first implementation
  (`Cybernetic.Workloads.SDLC.Executors.GLMExecutor`) runs
  the loop in-process and is built to run inside a GitHub
  Actions job — a job is the session: it can clone, it has
  Docker, it costs nothing beyond the plan, and the Stage
  1 fleet already proves this repo's nodes run there. The
  second (`Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor`,
  track C) drives the external oh-my-opencode harness as
  a process in the same isolated-copy discipline. Which
  one runs is the mandate's per-task choice
  (`mandate.executor`); an implementation that dispatches
  a separate workflow (or another host) changes nothing
  above this seam: the mandate, the gates, and the
  evidence record are identical.

  An executor never judges its own output: the patch it
  returns is a *candidate*, gated by
  `Cybernetic.Workloads.SDLC.Gates` under the workload's
  control, and never opened as a pull request by the
  system — a human promotes the verified patch.
  """

  alias Cybernetic.VSM.Node.Mandate

  @type job :: %{
          required(:repo_path) => String.t(),
          required(:item) => map(),
          optional(:llm) => (String.t() -> {:ok, String.t()} | {:error, term()}),
          optional(:work_root) => String.t(),
          optional(:opencode_runner) => (map() ->
                                           {:ok, %{exit_status: integer(), output: String.t()}}
                                           | {:error, term()})
        }

  @type result :: %{
          required(:patch) => String.t(),
          required(:files_changed) => [String.t()],
          required(:turns) => non_neg_integer(),
          required(:status) => :complete | :incomplete
        }

  @doc """
  Run the agent loop for one mandated coding task.
  `{:ok, result}` carries the candidate patch (which may
  be `:incomplete` — budget exhausted with the partial
  diff preserved, never labeled done); `{:error, term()}`
  means no candidate exists.
  """
  @callback execute(mandate :: Mandate.t(), job :: job()) ::
              {:ok, result()} | {:error, term()}
end
