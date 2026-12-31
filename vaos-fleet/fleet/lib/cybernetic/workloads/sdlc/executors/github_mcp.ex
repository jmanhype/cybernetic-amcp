defmodule Cybernetic.Workloads.SDLC.Executors.GitHubMCP do
  @moduledoc """
  The GitHub MCP adapter: the fleet's GitHub reads through
  the official MCP tool surface (VAOS Fleet product
  blueprint §3.2 — uniform, inspectable, harness-portable
  hands), off by default, with the proven REST path as
  the fallback and the closed capability map
  (`...GitHubMCP.Capabilities`) as the ceiling.

  ## Posture

  Standardization, not a fix — and never a widening. The
  running fleet's GitHub surface is two reads (the open
  issue/PR queue and the rate limit; see Capabilities for
  the audit), so this adapter can express exactly those:
  the queue through `list_issues` + `list_pull_requests`,
  the rate limit on REST (no documented MCP tool for it;
  see Capabilities). No comment, label, create, push,
  or merge capability exists here in any form — there is
  no function that accepts a tool name or an argument map
  from a caller, so human-only promotion and no
  auto-merge / auto-PR hold by construction, not by
  configuration. The global stop and mandate
  revalidation live upstream (intake, admission) and are
  untouched; a mandate handed to this adapter is
  revalidated and its repo enforced before any transport
  is touched.

  ## Failure behavior

  Two failure classes, never blurred:

    * **Refused** (`{:error, {:refused, reason}}`) —
      unknown action, unmapped action, invalid repo,
      invalid mandate, mandate/repo mismatch. Decided
      before transport, audit-recorded as
      `:github_mcp_refused`, and *never* fallen back from:
      a refusal is a governance answer, and routing around
      it through REST would widen the mandate by another
      name.
    * **Unavailable** (`{:error, {:unavailable, reason}}`)
      — transport error, tool not advertised by the
      server, tool-level error result, malformed payload.
      At the feed seam the whole snapshot then falls back,
      once, to the proven `GitHubFeed` path, audit-recorded
      as `:github_mcp_fallback` with the reason. Fallback
      is atomic per snapshot: a queue is never half MCP,
      half REST, and a malformed MCP queue is never
      partially believed.

  ## Configuration (default unchanged)

  Nothing here runs unless opted in:

      config :cybernetic, :github_mcp, enabled: false

  With `enabled` absent or `false`, `for_repo/2` returns
  the proven `GitHubFeed.for_repo/2` fun itself — no
  wrapper, no audit noise, behavior identical to before
  this module existed. This module is not wired into the
  fleet; the integration seam is one call site
  (`fleet.ex`'s feed construction) a deployment may point
  here, supplying the node's `:node_id` (the registry
  transport invokes through the node's ToolAccess gate)
  and the same `:token` the REST feed would use (the
  rate-limit read stays REST; without a token it reads
  the unauthenticated limit, so an enabled deployment
  should pass one).

  Options: `:enabled`, `:transport` (a
  `...GitHubMCP.Transport`; default the registry
  transport), `:node_id`, `:mandate`, `:token`, `:http`
  (the feed's HTTP seam), `:fallback` (0-arity feed fun),
  `:audit` (2-arity recorder; default
  `Cybernetic.Audit.Log.record/2`). Remaining options
  ride through to the transport.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Capabilities
  alias Cybernetic.Workloads.SDLC.Executors.GitHubMCP.RegistryTransport
  alias Cybernetic.Workloads.SDLC.GitHubFeed

  @api "https://api.github.com"

  @typedoc "A governance refusal: decided pre-transport, never fallen back from."
  @type refusal :: {:refused, term()}

  @typedoc "An MCP-side failure the feed seam may fall back from."
  @type unavailable :: {:unavailable, term()}

  @doc """
  Whether the MCP path is opted in: the `:enabled` option
  when given, else `config :cybernetic, :github_mcp`.
  Absent config is off.
  """
  @spec enabled?(keyword()) :: boolean()
  def enabled?(opts \\ []) do
    case Keyword.fetch(opts, :enabled) do
      {:ok, enabled} -> enabled == true
      :error -> Application.get_env(:cybernetic, :github_mcp, [])[:enabled] == true
    end
  end

  @doc """
  The feed fun for `repo`, shaped exactly like
  `GitHubFeed.for_repo/2`'s. Disabled (the default), it
  *is* that fun. Enabled, each call reads the queue
  through MCP and the rate limit through REST and maps
  both through `GitHubFeed.snapshot/2` — one item mapping,
  one identity, one version, whichever hands fetched —
  falling back atomically to the proven path on any
  MCP-side failure, and returning refusals untouched.
  """
  @spec for_repo(String.t(), keyword()) :: (-> {:ok, map()} | {:error, term()})
  def for_repo(repo, opts \\ []) when is_binary(repo) do
    fallback =
      Keyword.get(opts, :fallback) ||
        GitHubFeed.for_repo(repo, Keyword.take(opts, [:token, :http]))

    if enabled?(opts) do
      fn -> fetch(repo, opts, fallback) end
    else
      fallback
    end
  end

  @doc """
  Perform one closed action against `repo` through MCP,
  returning rows normalized to the REST payload shape
  `GitHubFeed` consumes. Unknown and unmapped actions,
  invalid repos, and mandate violations are refused
  before the transport is touched; a tool the server does
  not advertise is unavailable, never called on hope.
  """
  @spec call(term(), String.t(), keyword()) ::
          {:ok, [map()]} | {:error, refusal() | unavailable()}
  def call(action, repo, opts \\ []) do
    with {:ok, tool} <- mapped_tool(action, repo, opts),
         {:ok, arguments} <- arguments(action, repo, opts),
         :ok <- mandate_ok(repo, opts) do
      invoke(action, tool, arguments, repo, opts)
    end
  end

  # ------------------------------------------------------------------
  # Refusals: everything decided before a transport exists

  defp mapped_tool(action, repo, opts) do
    case Capabilities.tool_for(action) do
      {:ok, tool} -> {:ok, tool}
      {:error, :unmapped} -> refuse(opts, action, repo, :unmapped_action)
      {:error, reason} -> refuse(opts, action, repo, reason)
    end
  end

  defp arguments(action, repo, opts) do
    case Capabilities.arguments(action, repo) do
      {:ok, arguments} -> {:ok, arguments}
      {:error, reason} -> refuse(opts, action, repo, reason)
    end
  end

  # A mandate, when one governs the call, is revalidated
  # and its repo is the scope: reading another repo under
  # it would widen the task, so it is refused — and, like
  # every refusal, never routed around through fallback.
  # The feed itself runs before any task mandate exists;
  # there the node's configured repo is the scope.
  defp mandate_ok(repo, opts) do
    case Keyword.get(opts, :mandate) do
      nil -> :ok
      %Mandate{} = mandate -> check_mandate(mandate, repo, opts)
      _other -> refuse(opts, nil, repo, :invalid_mandate)
    end
  end

  defp check_mandate(mandate, repo, opts) do
    case Mandate.validate(mandate) do
      {:ok, %Mandate{repo: mandated}} when mandated in [nil, repo] ->
        :ok

      {:ok, _mandate} ->
        refuse(opts, nil, repo, :mandate_repo_mismatch)

      {:error, reason} ->
        refuse(opts, nil, repo, reason)
    end
  end

  defp refuse(opts, action, repo, reason) do
    audit(opts, :github_mcp_refused, %{
      action: json_safe(action),
      repo: json_safe(repo),
      reason: json_safe(reason),
      node_id: Keyword.get(opts, :node_id)
    })

    {:error, {:refused, reason}}
  end

  # ------------------------------------------------------------------
  # Invocation

  defp invoke(action, tool, arguments, repo, opts) do
    transport = Keyword.get(opts, :transport, RegistryTransport)

    # The transport sees only its own options: the REST
    # token, fallback, mandate, and audit seam are this
    # module's, and a credential never rides into a
    # transport (or its logs) that has no use for it.
    transport_opts =
      Keyword.drop(opts, [:token, :fallback, :http, :audit, :mandate, :enabled, :transport])

    with {:ok, advertised} <- transport_result(transport.list_tools(transport_opts)),
         :ok <- advertised?(advertised, tool),
         {:ok, result} <-
           transport_result(transport.call_tool(tool, arguments, transport_opts)),
         {:ok, rows} <- normalize(action, result) do
      audit(opts, :github_mcp_call, %{
        action: action,
        tool: tool,
        repo: repo,
        node_id: Keyword.get(opts, :node_id),
        rows: length(rows)
      })

      {:ok, rows}
    else
      {:error, reason} -> {:error, {:unavailable, reason}}
    end
  end

  defp transport_result({:ok, value}), do: {:ok, value}
  defp transport_result({:error, reason}), do: {:error, reason}
  defp transport_result(_other), do: {:error, :unexpected_transport_response}

  defp advertised?(advertised, tool) when is_list(advertised) do
    if tool in advertised, do: :ok, else: {:error, {:tool_not_advertised, tool}}
  end

  defp advertised?(_other, _tool), do: {:error, :unexpected_tool_list}

  # ------------------------------------------------------------------
  # The feed seam

  defp fetch(repo, opts, fallback) do
    result =
      with {:ok, issues} <- call(:list_open_issues, repo, opts),
           {:ok, prs} <- call(:list_open_pull_requests, repo, opts),
           :ok <- complete?(issues, prs),
           {:ok, rate} <- rate_limit(opts) do
        GitHubFeed.snapshot(issues ++ prs, rate)
      end

    case result do
      {:ok, _snapshot} = ok ->
        ok

      {:error, {:refused, _reason}} = refused ->
        refused

      {:error, reason} ->
        audit(opts, :github_mcp_fallback, %{
          repo: repo,
          node_id: Keyword.get(opts, :node_id),
          reason: json_safe(reason)
        })

        fallback.()
    end
  end

  # No live-proven MCP cursor ships here, and the REST feed
  # now paginates exact-or-refused. A full MCP page of
  # either kind may be truncated, so it is unavailable --
  # the whole snapshot falls back to the paginated REST
  # read instead of silently seeing less than REST would.
  defp complete?(issues, prs) do
    if length(issues) >= Capabilities.per_page() or
         length(prs) >= Capabilities.per_page() do
      {:error, {:unavailable, :mcp_pagination_unproven}}
    else
      :ok
    end
  end

  # The one REST read: no rate-limit tool is documented
  # on the official MCP surface. Same endpoint, headers,
  # and honest-error shape as GitHubFeed's own read; the
  # token is the caller's option, never read from the
  # environment here.
  defp rate_limit(opts) do
    http = Keyword.get(opts, :http, Cybernetic.HTTP)
    headers = headers(Keyword.get(opts, :token))

    case http.get("#{@api}/rate_limit", headers, recv_timeout: 15_000, timeout: 15_000) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
          _other -> {:error, {:unavailable, :malformed_rate_limit}}
        end

      {:ok, %{status_code: status}} ->
        {:error, {:unavailable, {:http_status, status}}}

      {:error, reason} ->
        {:error, {:unavailable, {:http_error, reason}}}
    end
  rescue
    e -> {:error, {:unavailable, {:http_error, Exception.message(e)}}}
  catch
    :exit, _ -> {:error, {:unavailable, :http_exit}}
  end

  defp headers(nil), do: [{"accept", "application/vnd.github+json"}]

  defp headers(token) do
    [{"accept", "application/vnd.github+json"}, {"authorization", "Bearer #{token}"}]
  end

  # ------------------------------------------------------------------
  # Normalization: MCP result -> the REST rows GitHubFeed maps
  #
  # The official server answers with JSON in a text content
  # block (newer versions may add structuredContent), the
  # GraphQL-backed issue rows camelCase what REST
  # snake_cases, and list wrappers differ per tool. All of
  # that is absorbed here, exactly or not at all: a row
  # without the fields identity and version are built from
  # (number, title, updated timestamp) fails the whole
  # call as malformed — a partial queue silently believed
  # is worse than a fallback.

  defp normalize(_action, %{"isError" => true} = result) do
    {:error, {:tool_error, result_text(result)}}
  end

  defp normalize(action, result) when is_map(result) do
    with {:ok, payload} <- payload(result),
         {:ok, rows} <- rows(payload) do
      normalize_rows(action, rows)
    end
  end

  defp normalize(_action, _other), do: {:error, :malformed_payload}

  defp payload(%{"structuredContent" => structured}) when is_map(structured) do
    {:ok, structured}
  end

  defp payload(result) do
    case result_text(result) do
      nil ->
        {:error, :malformed_payload}

      text ->
        case Jason.decode(text) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _reason} -> {:error, :malformed_payload}
        end
    end
  end

  defp result_text(%{"content" => content}) when is_list(content) do
    Enum.find_value(content, fn
      %{"type" => "text", "text" => text} when is_binary(text) -> text
      _other -> nil
    end)
  end

  defp result_text(_other), do: nil

  defp rows(rows) when is_list(rows), do: {:ok, rows}

  defp rows(payload) when is_map(payload) do
    Enum.find_value(["issues", "pull_requests", "pullRequests", "items", "nodes"], fn key ->
      case Map.get(payload, key) do
        rows when is_list(rows) -> {:ok, rows}
        _other -> nil
      end
    end) || {:error, :malformed_payload}
  end

  defp rows(_other), do: {:error, :malformed_payload}

  defp normalize_rows(action, rows) do
    rows
    |> Enum.reduce_while({:ok, []}, fn row, {:ok, acc} ->
      case normalize_row(action, row) do
        {:ok, nil} -> {:cont, {:ok, acc}}
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        :error -> {:halt, {:error, :malformed_payload}}
      end
    end)
    |> case do
      {:ok, normalized} -> {:ok, Enum.reverse(normalized)}
      {:error, _reason} = error -> error
    end
  end

  # A row the server returned closed — whatever the state
  # enum of the pinned version — is not open work and is
  # dropped here, so the queue's meaning never rests on an
  # upstream default alone.
  defp normalize_row(action, row) when is_map(row) do
    if open?(row) do
      build_row(action, row)
    else
      {:ok, nil}
    end
  end

  defp normalize_row(_action, _other), do: :error

  defp open?(row) do
    case Map.get(row, "state") do
      nil -> true
      state when is_binary(state) -> String.downcase(state) == "open"
      _other -> false
    end
  end

  defp build_row(action, row) do
    number = Map.get(row, "number")
    title = Map.get(row, "title")
    updated = Map.get(row, "updated_at") || Map.get(row, "updatedAt")
    body = Map.get(row, "body")

    if is_integer(number) and is_binary(title) and is_binary(updated) and
         (is_binary(body) or is_nil(body)) do
      {:ok,
       %{
         "number" => number,
         "title" => title,
         "body" => body || "",
         "created_at" => Map.get(row, "created_at") || Map.get(row, "createdAt"),
         "updated_at" => updated,
         "labels" => labels(Map.get(row, "labels")),
         "user" => %{"login" => author(row)}
       }
       |> mark_pull_request(action)}
    else
      :error
    end
  end

  # REST marks a PR row with a `pull_request` key and
  # GitHubFeed keys on its presence; the MCP row's origin
  # tool is the same fact, translated.
  defp mark_pull_request(row, :list_open_pull_requests),
    do: Map.put(row, "pull_request", %{})

  defp mark_pull_request(row, _action), do: row

  defp labels(%{"nodes" => nodes}) when is_list(nodes), do: labels(nodes)

  defp labels(labels) when is_list(labels) do
    for label <- labels, name = label_name(label), is_binary(name), do: %{"name" => name}
  end

  defp labels(_other), do: []

  defp label_name(%{"name" => name}), do: name
  defp label_name(name) when is_binary(name), do: name
  defp label_name(_other), do: nil

  defp author(row) do
    get_in(row, ["user", "login"]) || get_in(row, ["author", "login"]) ||
      case Map.get(row, "author") do
        login when is_binary(login) -> login
        _other -> nil
      end
  end

  # ------------------------------------------------------------------

  # The one closed enumerated tool ceiling in the kit,
  # recorded beside (never derived from) the observed
  # `tool`/`action`: the adapter's read tools and whether
  # the adapter is enabled. No accept mode — the feed runs
  # before any category exists.
  defp audit(opts, type, payload) do
    recorder = Keyword.get(opts, :audit, &Log.record/2)

    payload =
      Map.merge(payload, %{
        tool_grants: %{
          github_mcp_read_tools:
            Capabilities.all() |> Enum.map(& &1.tool) |> Enum.reject(&is_nil/1)
        },
        github_mcp_enabled: enabled?(opts)
      })

    recorder.(type, payload)
  end

  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
