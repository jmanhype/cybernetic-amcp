defmodule Cybernetic.Workloads.SDLC.Workers.Reviewer do
  @moduledoc """
  The `:reviewer` worker kind: an LLM review of one queue
  item (an issue or a pull request), producing a recorded
  verdict (producing-S1 build, step 2).

  The brain is the System 4 provider pipeline — the same
  seam the Dec 3 live smoke proved — reached through an
  injectable function so tests (and other hosts) can
  substitute their own: `ctx.llm` is
  `fun.(prompt) :: {:ok, text} | {:error, term}`; the
  default is the generate-backed
  `Cybernetic.Workloads.SDLC.DefaultLLM` (step 4.5).

  The prompt demands a machine-checkable first line —
  `VERDICT: approve|request_changes|comment` — and the
  verdict recorded is the one parsed from that line. A
  response with no parseable verdict is recorded
  `:unparseable`, never laundered into an approval; a
  failed LLM call is recorded `:unavailable` and returned
  as an error. The review is read-only: this worker never
  touches a repo — it reads the item the feed supplied
  (title, body, and diff fields when present) and records
  its verdict as `:s1_review`.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.DefaultLLM

  @verdicts %{
    "approve" => :approve,
    "request_changes" => :request_changes,
    "comment" => :comment
  }

  @impl true
  def kind, do: :reviewer

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()} | {:error, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config, item: item} = ctx) do
    llm = ctx[:llm] || (&default_llm/1)

    case llm.(review_prompt(item)) do
      {:ok, text} when is_binary(text) ->
        verdict = parse_verdict(text)
        summary = summarize(text)

        record(config, mandate, verdict, summary, ctx)
        contribute(ctx, mandate, verdict)

        {:ok,
         %{
           item_id: mandate.item_id,
           kind: :review,
           verdict: verdict,
           summary: summary
         }}

      {:error, reason} ->
        record(config, mandate, :unavailable, nil, ctx)
        {:error, {:llm_unavailable, reason}}

      other ->
        record(config, mandate, :unavailable, nil, ctx)
        {:error, {:llm_unavailable, other}}
    end
  end

  # The default brain: the generate-backed DefaultLLM
  # over the System 4 provider pipeline, GLM-backed in
  # production via the OpenAI-compatible provider
  # (config/runtime.exs). A provider failure surfaces as
  # {:error, _} — recorded :unavailable, never masked.
  defp default_llm(prompt), do: DefaultLLM.generate(prompt)

  defp review_prompt(item) do
    """
    You are the reviewer worker of an SDLC node. Review the
    queue item below and answer with a first line of exactly
    one of:

    VERDICT: approve
    VERDICT: request_changes
    VERDICT: comment

    followed by a short rationale (at most a few sentences).
    Judge only what is in front of you.

    Item kind: #{inspect(item[:kind])}
    Title: #{item[:title] || "(untitled)"}
    Labels: #{inspect(item[:labels] || [])}

    Body:
    #{item[:body] || "(no body supplied)"}

    Diff:
    #{item[:diff] || "(no diff supplied)"}
    """
  end

  defp parse_verdict(text) do
    case Regex.run(~r/VERDICT:\s*(approve|request_changes|comment)/i, text) do
      [_, token] -> Map.fetch!(@verdicts, String.downcase(token))
      _ -> :unparseable
    end
  end

  defp summarize(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(String.upcase(&1), "VERDICT:"))
    |> Enum.join(" ")
    |> String.slice(0, 500)
  end

  defp record(config, mandate, verdict, summary, ctx) do
    Log.record(
      :s1_review,
      Map.merge(
        %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: mandate.item_id,
          verdict: verdict,
          summary: summary
        },
        Coordinates.from_ctx(ctx)
      )
    )

    # The verdict is also the node's belief about the item
    # (step 2.5): later cycles — and the node's S4 — can
    # read what the reviewer concluded without replaying
    # the audit log. Best-effort, like every belief write.
    _ =
      Beliefs.put(
        config,
        "review:#{mandate.item_id}",
        %{verdict: verdict, summary: summary},
        ctx[:belief_opts] || []
      )

    :ok
  end

  defp contribute(ctx, mandate, verdict) do
    if plan_id = ctx[:plan_id] do
      PlanBoard.submit_contribution(plan_id, %{
        system: :sdlc,
        steps: [
          %{
            id: "review-#{mandate.item_id}",
            action: "review",
            system: :sdlc,
            inputs: %{item_id: mandate.item_id, node_id: ctx.config.node_id},
            outputs: [:review_record],
            dependencies: []
          }
        ],
        resources: [],
        priority: if(verdict == :request_changes, do: 3, else: 2)
      })
    end

    :ok
  end
end
