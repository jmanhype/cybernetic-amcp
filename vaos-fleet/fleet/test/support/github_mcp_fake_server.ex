defmodule Cybernetic.TestSupport.GitHubMCPFakeServer do
  @moduledoc """
  A hermetic fake of the official GitHub MCP server, at
  the adapter's transport seam: it advertises a tool list,
  answers `tools/call` from canned results, and records
  every touch — so contract tests can prove not only what
  the adapter sends, but that refusals send nothing at
  all. No process is spawned, no socket opened, no live
  GitHub or MCP call exists anywhere in the suite.

  State lives in an Agent the test starts; the transport
  callbacks find it in `opts[:fake]`. Canned answers are
  MCP-shaped results (JSON in a text content block, the
  official server's shape) built by `text_result/1`, or
  `{:error, term}` for transport failures.
  """

  @behaviour Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Transport

  @type t :: pid()

  @doc """
  Start a fake. Options: `:tools` (advertised names,
  default both mapped tools plus write tools the adapter
  must never name), `:results` (tool name =>
  `{:ok, result} | {:error, term}`), `:list_error`.
  """
  @spec start(keyword()) :: t()
  def start(opts \\ []) do
    state = %{
      tools:
        Keyword.get(opts, :tools, [
          "list_issues",
          "list_pull_requests",
          "add_issue_comment",
          "create_pull_request",
          "merge_pull_request"
        ]),
      results: Keyword.get(opts, :results, %{}),
      list_error: Keyword.get(opts, :list_error),
      touches: [],
      seen_opts: []
    }

    {:ok, pid} = Agent.start_link(fn -> state end)
    pid
  end

  @doc "Every transport touch, in order: `:list_tools` or `{:call_tool, tool, arguments}`."
  @spec touches(t()) :: [term()]
  def touches(pid), do: Agent.get(pid, &Enum.reverse(&1.touches))

  @doc "The options each transport touch was handed, in order."
  @spec seen_opts(t()) :: [keyword()]
  def seen_opts(pid), do: Agent.get(pid, &Enum.reverse(&1.seen_opts))

  @doc "An MCP result carrying `payload` as JSON in a text content block."
  @spec text_result(term()) :: map()
  def text_result(payload) do
    %{"content" => [%{"type" => "text", "text" => Jason.encode!(payload)}]}
  end

  @doc "A tool-level MCP error result."
  @spec error_result(String.t()) :: map()
  def error_result(message) do
    %{"isError" => true, "content" => [%{"type" => "text", "text" => message}]}
  end

  @impl true
  @spec list_tools(keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def list_tools(opts) do
    pid = Keyword.fetch!(opts, :fake)

    Agent.get_and_update(pid, fn state ->
      reply =
        case state.list_error do
          nil -> {:ok, state.tools}
          reason -> {:error, reason}
        end

      {reply,
       %{state | touches: [:list_tools | state.touches], seen_opts: [opts | state.seen_opts]}}
    end)
  end

  @impl true
  @spec call_tool(String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_tool(tool, arguments, opts) do
    pid = Keyword.fetch!(opts, :fake)

    Agent.get_and_update(pid, fn state ->
      reply = Map.get(state.results, tool, {:error, {:no_canned_result, tool}})

      {reply,
       %{
         state
         | touches: [{:call_tool, tool, arguments} | state.touches],
           seen_opts: [opts | state.seen_opts]
       }}
    end)
  end
end
