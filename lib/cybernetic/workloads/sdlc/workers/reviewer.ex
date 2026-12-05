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
  default builds a `:policy_review` episode and calls
  `Cybernetic.VSM.System4.Service.analyze_episode/1`.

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

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.VSM.System4.Episode
  alias Cybernetic.VSM.System4.Service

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

  # The default brain: the System 4 provider pipeline,
  # GLM-backed in production via the OpenAI-compatible
  # provider (config/runtime.exs). The service answers
  # {:error, :service_unavailable} when it is not running —
  # surfaced honestly, never masked.
  defp default_llm(prompt) do
    episode =
      Episode.new(:policy_review, "SDLC worker review", prompt, source_system: :sdlc_reviewer)

    case Service.analyze_episode(episode) do
      {:ok, result} when is_map(result) -> {:ok, extract_text(result)}
      {:ok, other} -> {:ok, inspect(other)}
      {:error, reason} -> {:error, reason}
    end
  end

  # Provider results are not one shape: the OpenAI-shaped
  # provider carries the model's raw reply under `:text`
  # (with `:summary` as its parsed fallback), others use
  # `:content`. Prefer the raw reply — that is where the
  # VERDICT line lives — and fall back to the summary,
  # then to the inspected map (which parses :unparseable
  # rather than inventing a verdict).
  defp extract_text(result) do
    cond do
      is_binary(result[:text]) -> result.text
      is_binary(result[:content]) -> result.content
      is_binary(result[:summary]) -> result.summary
      true -> inspect(result)
    end
  end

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
    Log.record(:s1_review, %{
      node_id: config.node_id,
      repo: Map.get(config.target, :repo),
      item_id: mandate.item_id,
      verdict: verdict,
      summary: summary
    })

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
