defmodule Cybernetic.Workloads.SDLC.Workers.ToolCaller do
  @moduledoc """
  The `:tool` worker kind: invoke one registry tool for
  one queue item, through the node's governance gate
  (Track B: the Magg factory hookup).

  An item carrying a `:tool` hint — `%{name, params}` —
  names the registry tool and its arguments. The worker
  itself holds no authority: the invocation goes through
  `Cybernetic.VSM.Node.ToolAccess.invoke/4`, which
  decides against the node's live ChildS5 envelope
  (backend tools are the default ceiling; Magg management
  tools — a node acquiring capability — require the
  grant's tool-acquisition allowance), records the
  decision either way, and only then touches the
  registry. This worker records the S1 outcome as
  `:s1_tool_call` and keeps it as the `"tool:<item_id>"`
  belief, in the same shape as the other kinds.

  Outcomes: an invocation that ran is `{:ok, artifact}`
  with `outcome: :ok`; a governance refusal is
  `{:blocked, {:tool_access_denied, _}}` — the task
  cannot proceed until a human widens the grant through
  the amendment path, which is exactly the blocked
  contract; an invocation that ran and failed is
  `{:error, {:tool_invocation_failed, _}}`. A hint that
  names no tool is an invalid task, refused here before
  the gate: `{:error, :missing_tool_hint}`.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.VSM.Node.ToolAccess

  @max_result_text 500

  @impl true
  def kind, do: :tool

  @impl true
  @spec run(Mandate.t(), map()) ::
          {:ok, map()} | {:error, term()} | {:blocked, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config, item: item} = ctx) do
    case tool_hint(item) do
      {:ok, name, params} ->
        invoke(config, mandate, name, params, ctx)

      :error ->
        Log.record(
          :s1_tool_call,
          Map.merge(
            %{
              node_id: config.node_id,
              item_id: json_safe(mandate.item_id),
              outcome: :invalid,
              reason: :missing_tool_hint
            },
            Coordinates.from_ctx(ctx)
          )
        )

        {:error, :missing_tool_hint}
    end
  end

  defp invoke(config, mandate, name, params, ctx) do
    opts = if invoker = ctx[:tool_invoker], do: [invoker: invoker], else: []

    case ToolAccess.invoke(config.node_id, name, params, opts) do
      {:ok, result} ->
        record_outcome(config, mandate, name, :ok, result_text(result), ctx)
        {:ok, %{kind: :tool_call, tool: name, outcome: :ok, result: result}}

      {:error, {:tool_access_denied, _} = denial} ->
        record_outcome(config, mandate, name, :refused, nil, ctx)
        {:blocked, denial}

      {:error, reason} ->
        record_outcome(config, mandate, name, :error, nil, ctx)
        {:error, {:tool_invocation_failed, reason}}
    end
  end

  # The kind's own audit verb, plus the working-memory
  # belief (step 2.5's pattern: the audit record is the
  # evidence, the belief is what the node remembers).
  # The gate keeps its own records (:tool_invocation,
  # :tool_invocation_refused, :tool_acquisition); this
  # record is the S1 outcome for the item.
  defp record_outcome(config, mandate, name, outcome, text, ctx) do
    # `tool` observed, `tool_grants` (in the coordinates)
    # the authorized ceiling at dispatch.
    Log.record(
      :s1_tool_call,
      Map.merge(
        %{
          node_id: config.node_id,
          item_id: json_safe(mandate.item_id),
          tool: name,
          outcome: outcome,
          result_text: text
        },
        Coordinates.from_ctx(ctx)
      )
    )

    _ =
      Beliefs.put(
        config,
        "tool:#{mandate.item_id}",
        %{tool: name, outcome: outcome},
        ctx[:belief_opts] || []
      )

    :ok
  end

  # The text a tool answered with, when it answered in
  # the MCP content shape; anything else records as no
  # text (the full result rides the worker's return
  # value, and the gate's record carries the invocation).
  defp result_text(%{"content" => content}) when is_list(content) do
    text =
      content
      |> Enum.filter(&match?(%{"type" => "text"}, &1))
      |> Enum.map_join(" ", & &1["text"])

    case text do
      "" -> nil
      _ -> String.slice(text, 0, @max_result_text)
    end
  end

  defp result_text(_result), do: nil

  # The item's `:tool` hint: a map naming the registry
  # tool, with optional params. String or atom keys both
  # ride (feeds are external data; the hint a human wrote
  # should not need to care).
  defp tool_hint(item) when is_map(item) do
    case Map.get(item, :tool) || Map.get(item, "tool") do
      hint when is_map(hint) -> normalize_hint(hint)
      _other -> :error
    end
  end

  defp tool_hint(_item), do: :error

  defp normalize_hint(hint) do
    name = Map.get(hint, :name) || Map.get(hint, "name")
    params = Map.get(hint, :params) || Map.get(hint, "params") || %{}

    if is_binary(name) and name != "" and is_map(params) do
      {:ok, name, params}
    else
      :error
    end
  end

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); anything that is not already a JSON scalar is
  # recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
