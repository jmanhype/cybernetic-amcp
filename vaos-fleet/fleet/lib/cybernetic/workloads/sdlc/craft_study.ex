defmodule Cybernetic.Workloads.SDLC.CraftStudy do
  @moduledoc """
  The coder's Craft Anything study step.

  Before the executor runs on a work item that asks for
  it, the item's target is studied with Craft Anything —
  the clean-room reverse-engineering engine bridged into
  the Hermes tool registry by
  `Cybernetic.Core.MCP.CraftBridge` — and the study
  output rides the candidate artifact into the evidence
  record the gate step files. The study is evidence, not
  authority: it informs the record a human reviews, it
  never admits work, widens a mandate, or touches the
  gates.

  ## Trigger

  An item requests a study by carrying a `:study` hint
  (the GitHub feed parses a `study:` line in the
  `<!-- s1-proof -->` hint block into it):

    * `%{study: true}` or `%{study: %{}}` — study the
      node's repo path (the default target);
    * `%{study: %{target: path}}` — study `path`.

  No hint — the behavior every pre-hookup item gets —
  means no study, no registry traffic, no audit record.

  ## The study

  Three deterministic engine calls through the registry,
  in order: open the target (`core_target_open`), say
  what it is (`core_target_triage`), and inventory it
  (`core_archive_show` — every file with kind, role and
  sha256). These are engine reads, not AI study chats:
  no LLM backend, no step budget, nothing generated —
  the output is the engine's own measurement of the
  target, which is exactly what belongs in an evidence
  record.

  The Craft server is a single shared session (one
  active target), so concurrent studies can interleave
  their opens; a study is advisory evidence gathered
  best-effort, and a garbled interleaving degrades the
  excerpt, never the patch pipeline.

  ## Degradation

  The bridge down, the binary missing, a tool
  unregistered or erroring — every failure lands in the
  same place: the study is `{:unavailable, study}` with
  the reason recorded, and the coder proceeds exactly as
  it did before this hookup existed. A study never
  crashes the worker and never fabricates output: an
  unavailable study says so.

  The registry call is injectable as `opts[:invoker]`
  (a `fun(tool_name, params) :: {:ok, result} |
  {:error, term}`) for tests and alternate transports;
  the default invokes through the Hermes registry, the
  seam the bridge registers into.
  """

  alias Cybernetic.Core.MCP.Hermes.Registry

  # The study's tool sequence: {registry name, remote
  # name}. The registry names are the bridge's
  # `craft_`-prefixed registrations.
  @tools [
    {"craft_core_target_open", "core_target_open"},
    {"craft_core_target_triage", "core_target_triage"},
    {"craft_core_archive_show", "core_archive_show"}
  ]

  # The study output kept on the artifact / evidence
  # record is bounded: an inventory of a large tree is
  # evidence about the target, not a copy of it.
  @max_output_chars 16_384

  @typedoc """
  A completed or unavailable study. `:output` is present
  only on a completed study; `:reason` only on an
  unavailable one.
  """
  @type t :: %{
          required(:status) => :completed | :unavailable,
          required(:target) => String.t() | nil,
          optional(:tools) => [String.t()],
          optional(:output) => String.t(),
          optional(:output_chars) => non_neg_integer(),
          optional(:truncated) => boolean(),
          optional(:reason) => String.t()
        }

  @doc """
  Whether an item requests a Craft study (carries a
  truthy `:study` hint).
  """
  @spec requested?(map()) :: boolean()
  def requested?(item) when is_map(item) do
    case Map.get(item, :study) do
      nil -> false
      false -> false
      _other -> true
    end
  end

  @doc """
  Run the study an item requests.

  Returns `:not_requested` when the item carries no
  `:study` hint, `{:ok, study}` with the engine's output
  on success, and `{:unavailable, study}` — never an
  error tuple, never a raise — when any part of the
  Craft path is down. Options: `:invoker` (see the
  moduledoc) and `:default_target` (the target when the
  hint names none — the coder passes the node's repo
  path).
  """
  @spec run(map(), keyword()) :: :not_requested | {:ok, t()} | {:unavailable, t()}
  def run(item, opts \\ []) do
    if requested?(item) do
      target = target_for(item, opts)
      invoker = Keyword.get(opts, :invoker) || (&default_invoker/2)
      do_run(target, invoker)
    else
      :not_requested
    end
  end

  # The hint's own target wins; `true` / `%{}` mean "the
  # default target" (the node's repo path, supplied by
  # the caller).
  defp target_for(item, opts) do
    case Map.get(item, :study) do
      %{target: target} when is_binary(target) and target != "" -> target
      %{"target" => target} when is_binary(target) and target != "" -> target
      _other -> Keyword.get(opts, :default_target)
    end
  end

  defp do_run(nil, _invoker) do
    {:unavailable, %{status: :unavailable, target: nil, reason: "no study target"}}
  end

  defp do_run(target, invoker) do
    result =
      Enum.reduce_while(@tools, [], fn {registry_name, remote_name}, sections ->
        case call(invoker, registry_name, target) do
          {:ok, text} -> {:cont, [{remote_name, text} | sections]}
          {:error, reason} -> {:halt, {:error, remote_name, reason}}
        end
      end)

    case result do
      {:error, remote_name, reason} ->
        {:unavailable,
         %{
           status: :unavailable,
           target: target,
           reason: "craft tool #{remote_name} failed: #{inspect(reason)}"
         }}

      sections ->
        output =
          sections
          |> Enum.reverse()
          |> Enum.map_join("\n\n", fn {remote_name, text} ->
            "== #{remote_name} ==\n" <> text
          end)

        {:ok,
         %{
           status: :completed,
           target: target,
           tools: Enum.map(@tools, fn {_registry, remote} -> remote end),
           output: String.slice(output, 0, @max_output_chars),
           output_chars: String.length(output),
           truncated: String.length(output) > @max_output_chars
         }}
    end
  end

  # One registry invocation, armored: the registry call
  # is a GenServer.call into a process that may not be
  # running (bridge-less boot) and the bridged handler
  # raises on tool errors — both land as {:error, _}
  # here so the study degrades instead of crashing the
  # worker.
  defp call(invoker, registry_name, target) do
    case invoker.(registry_name, %{path: target}) do
      {:ok, result} -> {:ok, extract_text(result)}
      {:error, reason} -> {:error, reason}
      other -> {:error, {:unexpected_result, other}}
    end
  rescue
    error -> {:error, {:raised, error}}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp default_invoker(registry_name, params) do
    Registry.invoke_tool(registry_name, params, %{})
  end

  # MCP results carry their payload as a content list of
  # text items. Anything else is rendered by inspect —
  # the study records what the tool actually returned.
  defp extract_text(%{"content" => content}) when is_list(content) do
    Enum.map_join(content, "\n", fn
      %{"text" => text} when is_binary(text) -> text
      other -> inspect(other)
    end)
  end

  defp extract_text(%{"text" => text}) when is_binary(text), do: text
  defp extract_text(other), do: inspect(other)
end
