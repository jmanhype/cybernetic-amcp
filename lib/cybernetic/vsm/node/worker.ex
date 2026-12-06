defmodule Cybernetic.VSM.Node.Worker do
  @moduledoc """
  A worker kind: one kind of System 1 work a node can run
  (producing-S1 build, step 1; design:
  `RESEARCH-PRODUCING-S1.md` §2.2).

  The node's S1 is not one hardcoded job. It is a set of
  worker kinds — `:triage`, `:reviewer`, `:tester`,
  `:coder`, and (Track B, the Magg factory hookup)
  `:tool`, a governed registry-tool invocation — each
  implemented by a module following this
  behaviour, each run under a per-task
  `Cybernetic.VSM.Node.Mandate`. The workload classifies an
  item, builds the mandate, and offers
  `fn -> Worker.run(mandate, ctx) end` to the node's
  ChildS3 valve (`ChildS3.admit/3`, with the mandate's
  kind). Whether that kind may run at all is ChildS5's
  decision: the kind allowance lives in the child's
  envelope (the grant's `worker_kinds`), and widening it
  flows through the existing amendment path. Whether it
  runs now is ChildS3's valve. The worker itself holds no
  authority — it only does the work it was admitted to do.

  `ctx` is workload-supplied context (the node's config,
  the queue item, the cycle's plan id); its shape is each
  workload's own concern. The returned artifact is a map
  describing what the work produced (a triage record, a
  review verdict, a test verdict, a patch + evidence
  record); the worker records its outcome to the audit log
  as part of its run, in its kind's own audit verb.
  """

  alias Cybernetic.VSM.Node.Mandate

  @kinds [:triage, :reviewer, :tester, :coder, :tool]

  @doc "The closed set of worker kinds a mandate or an envelope allowance may name."
  @spec kinds() :: [atom()]
  def kinds, do: @kinds

  @doc "The worker kind this module implements (one of `kinds/0`)."
  @callback kind() :: atom()

  @doc """
  Run one mandated task. Returns `{:ok, artifact}` with the
  produced artifact map, `{:error, term()}` for a failed
  task, or `{:blocked, term()}` when the task cannot
  proceed and a human (or a later cycle) must unblock it.
  Budget exhaustion is an `{:error, ...}` or
  `{:blocked, ...}` outcome with the partial work
  preserved in the artifact — never a silent success.
  """
  @callback run(mandate :: Mandate.t(), ctx :: map()) ::
              {:ok, artifact :: map()} | {:error, term()} | {:blocked, term()}
end
