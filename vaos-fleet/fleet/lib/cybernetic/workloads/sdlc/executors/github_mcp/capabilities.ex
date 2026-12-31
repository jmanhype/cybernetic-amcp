defmodule Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Capabilities do
  @moduledoc """
  The closed capability map between the fleet's GitHub
  actions and the official GitHub MCP server's tool names
  (VAOS Fleet product blueprint §3.2, "Hands — GitHub MCP").

  ## What the fleet actually does today (audited 2026-12-09)

  The whole GitHub surface of the running fleet at base
  the reference base is `Cybernetic.Workloads.SDLC.GitHubFeed`, and
  it is read-only — exactly two REST reads:

    * `GET /repos/:owner/:repo/issues?state=open&per_page=50`
      — the open work queue (Link-paginated exact-or-refused
      since 2026-12-10; the audit above is the 2026-12-09 base). GitHub's REST issues endpoint
      returns issues *and* pull requests in one list (a PR
      carries a `pull_request` key), which is how
      `GitHubFeed.item_from_payload/1` tells them apart.
    * `GET /rate_limit` — quota headroom for the forecast.

  Nothing else. No comments, no labels, no issue or PR
  creation, no merges, no pushes: the fleet workflow's
  job permissions are `contents/issues/pull-requests:
  read`, checkouts are `actions/checkout` (CI plumbing,
  not a fleet action), and event intake consumes webhook
  payloads it is handed rather than fetching. (The legacy
  `self-improve.yml` workflow's `gh` calls are not the
  fleet and grant this map nothing.)

  ## The map, and why it has this shape

  The official GitHub MCP server splits what REST combined:
  `list_issues` (GraphQL-backed; deliberately excludes
  PRs) and `list_pull_requests`. Preserving the feed's
  semantics therefore takes both tools, so the one REST
  read maps to two closed actions:

    * `:list_open_issues` → `"list_issues"`
    * `:list_open_pull_requests` → `"list_pull_requests"`

  No rate-limit tool appears in the official server's
  documented tool lists checked 2026-12-09, so
  `:rate_limit` is recorded here as unmapped (`nil`) and
  stays on the proven REST path in this adapter — the map
  states the gap instead of hiding it, and a deployment
  pinning a server version re-verifies it.

  ## Refusal is the default

  This map is a ceiling, not a menu. An action not in it —
  every write the MCP server offers (`add_issue_comment`,
  `issue_write`, `create_pull_request`,
  `merge_pull_request`, `push_files`, …) and every read
  the fleet does not already perform — is refused here,
  before any transport exists. There is no function in
  this adapter that accepts a tool name from a caller, so
  queue text, model output, and task data cannot name a
  tool into existence; callers name a closed action atom
  or nothing. Adding a capability is a code change to this
  file under a new mandate, never configuration: human-only
  promotion and no auto-merge / auto-PR are invariants,
  and this file is where they are made inexpressible on
  the MCP path.

  Tool-name and argument shapes follow the official
  `github/github-mcp-server` (post-GraphQL `list_issues`:
  `state: "OPEN"`, `perPage`; REST-backed
  `list_pull_requests`: `state: "open"`, `perPage`). They
  are contract-tested hermetically against a fake server
  and are **not yet verified against a live server** —
  upstream renames tools and enums between versions, so a
  deployment must pin a server version and re-verify this
  map against its `tools/list` before enabling.
  """

  @typedoc "A GitHub action the fleet already performs. The set is closed."
  @type action :: :list_open_issues | :list_open_pull_requests | :rate_limit

  @typedoc "An action with an MCP tool."
  @type mcp_action :: :list_open_issues | :list_open_pull_requests

  @typedoc "One row of the capability map."
  @type capability :: %{
          action: action(),
          tool: String.t() | nil,
          access: :read,
          rest: String.t()
        }

  # One MCP page of each kind. The REST feed paginates to
  # completeness (20 pages / 1,000 items, exact or refused);
  # this adapter has no live-proven MCP cursor, so a full
  # page here is unproven completeness and the feed seam
  # falls back atomically to REST rather than believing a
  # possibly truncated queue (see GitHubMCP.fetch/3).
  @per_page 50

  @capabilities [
    %{
      action: :list_open_issues,
      tool: "list_issues",
      access: :read,
      rest: "GET /repos/:owner/:repo/issues?state=open&per_page=50, Link-paginated (issue rows)"
    },
    %{
      action: :list_open_pull_requests,
      tool: "list_pull_requests",
      access: :read,
      rest:
        "GET /repos/:owner/:repo/issues?state=open&per_page=50, Link-paginated (pull_request rows)"
    },
    %{
      action: :rate_limit,
      tool: nil,
      access: :read,
      rest: "GET /rate_limit (no documented MCP tool; REST in this adapter)"
    }
  ]

  @doc "Rows requested per MCP list call; a full page is unproven completeness."
  @spec per_page() :: pos_integer()
  def per_page, do: @per_page

  @doc "The whole capability map, including the unmapped `:rate_limit` row."
  @spec all() :: [capability()]
  def all, do: @capabilities

  @doc "The closed action vocabulary."
  @spec actions() :: [action()]
  def actions, do: Enum.map(@capabilities, & &1.action)

  @doc """
  The MCP tool for an action. `{:error, :unmapped}` for
  `:rate_limit` (a real fleet action with no MCP tool);
  `{:error, {:unknown_action, action}}` for anything
  outside the closed set — writes included, whatever
  they are named.
  """
  @spec tool_for(term()) ::
          {:ok, String.t()} | {:error, :unmapped | {:unknown_action, term()}}
  def tool_for(action) do
    case Enum.find(@capabilities, &(&1.action == action)) do
      %{tool: tool} when is_binary(tool) -> {:ok, tool}
      %{tool: nil} -> {:error, :unmapped}
      nil -> {:error, {:unknown_action, action}}
    end
  end

  @doc """
  Whether an action is a write. No mapped action is — the
  fleet performs no GitHub writes — so this is `false`
  for the closed set. Anything outside it classifies
  `true`, fail-closed: an unknown name is treated as the
  most dangerous thing it could be, and refused either
  way.
  """
  @spec write?(term()) :: boolean()
  def write?(action) do
    case Enum.find(@capabilities, &(&1.action == action)) do
      %{access: :read} -> false
      _other -> true
    end
  end

  @doc """
  Build the MCP arguments for a mapped action against
  `repo` ("owner/name"). Arguments are constructed here
  from the repo alone — callers supply no argument map,
  so no caller can widen state, page size, or filters
  past what the proven REST read asks for. A repo that is
  not exactly `owner/name` is refused.
  """
  @spec arguments(mcp_action(), String.t()) ::
          {:ok, map()} | {:error, :invalid_repo | {:unknown_action, term()}}
  def arguments(action, repo) when action in [:list_open_issues, :list_open_pull_requests] do
    case split_repo(repo) do
      {:ok, owner, name} ->
        {:ok,
         %{
           "owner" => owner,
           "repo" => name,
           "state" => state_for(action),
           "perPage" => @per_page
         }}

      :error ->
        {:error, :invalid_repo}
    end
  end

  def arguments(action, _repo), do: {:error, {:unknown_action, action}}

  @doc """
  Split "owner/name" into its parts, refusing anything
  else: extra segments, empty parts, whitespace, and
  non-binaries. The repo string reaches a transport, so
  its shape is checked here, once.
  """
  @spec split_repo(term()) :: {:ok, String.t(), String.t()} | :error
  def split_repo(repo) when is_binary(repo) do
    case String.split(repo, "/") do
      [owner, name] ->
        if valid_part?(owner) and valid_part?(name) do
          {:ok, owner, name}
        else
          :error
        end

      _other ->
        :error
    end
  end

  def split_repo(_other), do: :error

  # `list_issues` is GraphQL-backed upstream (enum
  # "OPEN"); `list_pull_requests` is REST-backed ("open").
  # See the moduledoc's version-pin warning.
  defp state_for(:list_open_issues), do: "OPEN"
  defp state_for(:list_open_pull_requests), do: "open"

  defp valid_part?(part), do: part != "" and String.trim(part) == part
end
