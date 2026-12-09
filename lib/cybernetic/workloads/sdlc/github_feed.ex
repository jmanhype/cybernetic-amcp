defmodule Cybernetic.Workloads.SDLC.GitHubFeed do
  @moduledoc """
  The production E1 feed for an SDLC node: the target repo's
  own work queue, read from the GitHub API — open issues and
  PRs as work items, demand as their count, and quota
  headroom from the rate-limit endpoint (the two sources
  named for the SDLC class in the foundation sketch).

  `for_repo/2` returns the 0-arity feed fun the node's
  ChildS4 and workload consume. The token comes from
  `opts[:token]` or the `GITHUB_TOKEN` environment
  variable; without one the feed still works against the
  unauthenticated rate limit. Every failure — network,
  HTTP status, malformed payload — is an honest
  `{:error, term}`: the consumers record a feed miss and
  produce no forecast, so a dark feed can never fabricate
  demand.

  Items carry the issue's `title` and `body` (the
  reviewer and coder kinds work from them), the issue's
  `updated_at` as `:version` (the seen/attempted set's
  version marker — an upstream edit is new work, an
  unchanged issue is the same item; see
  `Cybernetic.Workloads.SDLC.SeenSet`), a fenced
  ```diff block extracted as `:diff` when present, and —
  the operator's task-data protocol, proven by the
  step-4 live-proof driver and promoted here — an
  `<!-- s1-proof ... -->` hint block parsed into the
  item's dispatch fields: `work:` names the worker kind
  (whitelisted; anything else is ignored, never an atom
  minted from queue text), `executor:` names the coder
  executor (`glm` / `opencode`, whitelisted the same way;
  track C), `tool:` names a registry tool for the `:tool`
  worker kind (dogfood gap G1: the name rides verbatim —
  it is data for the node's ToolAccess gate to classify,
  never an atom minted here) with `tool_params:` carrying
  its arguments as a single-line JSON object (string keys;
  malformed JSON leaves the invocation unparameterized),
  `scope_paths:` / `max_files:`
  the mandate scope, `acceptance_tests:` /
  `acceptance_commands:` the mandate acceptance checks,
  `reproduction:` the coder gate's reproduction
  command, and `study:` a Craft Anything study of the
  named target (or, with no value, of the node's repo
  path) that the coder runs before it edits. An item
  carrying a hint block is
  operator-authored task data, so its mandate strength is
  `:explicit`; an unhinted item keeps the feed default
  (`:inferred` — the node noticed it itself).

  `snapshot/2` is the pure payload mapping, public so it
  can be verified against fixtures without HTTP.
  """

  @api "https://api.github.com"

  # The hint block's `work:` values, whitelisted: queue
  # text never mints atoms.
  @hint_kinds %{
    "triage" => :triage,
    "reviewer" => :reviewer,
    "tester" => :tester,
    "coder" => :coder,
    "tool" => :tool
  }

  # The hint block's `executor:` values, whitelisted the
  # same way: queue text never mints executors.
  @hint_executors %{
    "glm" => :glm,
    "opencode" => :opencode
  }

  @doc """
  Build the feed fun for `repo` ("owner/name"). Options:
  `:token` (defaults to the `GITHUB_TOKEN` env var) and
  `:http` (a module implementing `get/3` like HTTPoison's —
  for tests and alternate transports).
  """
  @spec for_repo(String.t(), keyword()) :: (-> {:ok, map()} | {:error, term()})
  def for_repo(repo, opts \\ []) when is_binary(repo) do
    token = Keyword.get(opts, :token) || System.get_env("GITHUB_TOKEN")
    http = Keyword.get(opts, :http, HTTPoison)

    fn -> fetch(http, repo, token) end
  end

  @doc """
  Map decoded GitHub payloads to a feed snapshot:
  `snapshot(issues, rate_limit)` where `issues` is the
  decoded `GET /repos/:repo/issues` list and `rate_limit`
  the decoded `GET /rate_limit` body.
  """
  @spec snapshot([map()], map()) :: {:ok, map()} | {:error, :malformed_payload}
  def snapshot(issues, rate_limit) when is_list(issues) and is_map(rate_limit) do
    with {:ok, items} <- map_items(issues),
         {:ok, headroom} <- headroom(rate_limit) do
      {:ok, %{demand: length(items), quota_headroom: headroom, items: items}}
    end
  end

  def snapshot(_issues, _rate_limit), do: {:error, :malformed_payload}

  # ------------------------------------------------------------------

  defp fetch(http, repo, token) do
    headers = headers(token)

    with {:ok, issues} <-
           get_json(http, "#{@api}/repos/#{repo}/issues?state=open&per_page=50", headers),
         {:ok, rate} <- get_json(http, "#{@api}/rate_limit", headers) do
      snapshot(issues, rate)
    end
  end

  defp headers(nil), do: [{"accept", "application/vnd.github+json"}]

  defp headers(token) do
    [{"accept", "application/vnd.github+json"}, {"authorization", "Bearer #{token}"}]
  end

  defp get_json(http, url, headers) do
    case http.get(url, headers, recv_timeout: 15_000, timeout: 15_000) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> {:error, :malformed_payload}
        end

      {:ok, %{status_code: status}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  rescue
    e -> {:error, {:http_error, Exception.message(e)}}
  catch
    :exit, _ -> {:error, :http_exit}
  end

  defp map_items(issues) do
    {:ok, Enum.map(issues, &item_from_payload/1)}
  rescue
    _ -> {:error, :malformed_payload}
  end

  @doc """
  Map one decoded GitHub issue/PR payload — the shape the
  list endpoint returns, and the shape an `issues` /
  `pull_request` webhook event carries under its `issue` /
  `pull_request` key — to a feed item. Public so event
  intake (`Cybernetic.Workloads.SDLC.Intake`) builds the
  very item the pass path would build for the same source:
  one mapping, one identity, one version.
  """
  @spec item_from_payload(map()) :: map()
  def item_from_payload(issue) do
    kind = if Map.has_key?(issue, "pull_request"), do: :pr, else: :issue
    body = issue["body"] || ""

    %{
      id: "#{kind}-#{issue["number"]}",
      kind: kind,
      number: issue["number"],
      title: issue["title"],
      body: body,
      age_days: age_days(issue["created_at"]),
      version: issue["updated_at"],
      labels: Enum.map(issue["labels"] || [], & &1["name"]),
      author: get_in(issue, ["user", "login"])
    }
    |> put_diff(body)
    |> put_hints(body)
  end

  defp put_diff(item, body) do
    case Regex.run(~r/```diff\n(.*?)```/s, body) do
      [_, diff] -> Map.put(item, :diff, diff)
      _ -> item
    end
  end

  # The `<!-- s1-proof ... -->` hint block: `key: value`
  # lines inside an HTML comment, parsed into the item's
  # dispatch fields (see the moduledoc). No block — or a
  # block with no recognized keys — leaves the item a
  # plain feed item.
  defp put_hints(item, body) do
    case parse_hint_block(body) do
      nil ->
        item

      hints ->
        item
        |> Map.put(:strength, :explicit)
        |> put_work(hints)
        |> put_executor(hints)
        |> put_tool(hints)
        |> put_scope(hints)
        |> put_acceptance(hints)
        |> put_reproduction(hints)
        |> put_study(hints)
    end
  end

  defp parse_hint_block(body) do
    case Regex.run(~r/<!--\s*s1-proof(.*?)-->/s, body || "") do
      [_, block] -> parse_hint_lines(block)
      _ -> nil
    end
  end

  defp parse_hint_lines(block) do
    block
    |> String.split("\n", trim: true)
    |> Enum.reduce(%{}, fn line, acc ->
      case String.split(line, ":", parts: 2) do
        [key, value] -> Map.put(acc, String.trim(key), String.trim(value))
        _ -> acc
      end
    end)
  end

  defp put_work(item, hints) do
    case Map.fetch(@hint_kinds, hints["work"] || "") do
      {:ok, kind} -> Map.put(item, :work, kind)
      :error -> item
    end
  end

  defp put_executor(item, hints) do
    case Map.fetch(@hint_executors, hints["executor"] || "") do
      {:ok, executor} -> Map.put(item, :executor, executor)
      :error -> item
    end
  end

  # `tool:` names the registry tool a `:tool`-kind item
  # invokes through the node's ToolAccess gate (Track B).
  # The dispatcher's `tool_hint?/1` reads exactly this map
  # shape (`%{name, params}`); the name is queue-authored
  # data and rides as a string — classification and
  # permission are the gate's, never the feed's. An empty
  # value names nothing and is ignored, like an unknown
  # `work:` value.
  defp put_tool(item, hints) do
    case hints["tool"] do
      name when is_binary(name) and name != "" ->
        Map.put(item, :tool, %{name: name, params: parse_tool_params(hints["tool_params"])})

      _other ->
        item
    end
  end

  # `tool_params:` is a single-line JSON object. Decoded
  # keys stay strings (the ToolCaller's hint contract
  # accepts them); anything that is not a JSON object —
  # malformed JSON, a bare scalar — leaves the invocation
  # unparameterized rather than failing the item.
  defp parse_tool_params(nil), do: %{}

  defp parse_tool_params(value) do
    case Jason.decode(value) do
      {:ok, params} when is_map(params) -> params
      _other -> %{}
    end
  end

  defp put_scope(item, hints) do
    if hints["scope_paths"] || hints["max_files"] do
      paths =
        (hints["scope_paths"] || "")
        |> String.split(",", trim: true)
        |> Enum.map(&String.trim/1)

      max_files =
        case hints["max_files"] do
          nil -> nil
          value -> parse_max_files(value)
        end

      Map.put(item, :scope, %{paths: paths, max_files: max_files})
    else
      item
    end
  end

  defp parse_max_files(value) do
    case Integer.parse(value) do
      {count, _rest} -> count
      :error -> nil
    end
  end

  defp put_acceptance(item, hints) do
    if hints["acceptance_tests"] || hints["acceptance_commands"] do
      Map.put(item, :acceptance, %{
        tests: List.wrap(hints["acceptance_tests"]),
        commands: List.wrap(hints["acceptance_commands"])
      })
    else
      item
    end
  end

  defp put_reproduction(item, hints) do
    if hints["reproduction"] do
      Map.put(item, :reproduction, hints["reproduction"])
    else
      item
    end
  end

  # `study:` asks the coder for a Craft Anything study
  # before it edits (see Cybernetic.Workloads.SDLC.
  # CraftStudy). A value names the study target; an
  # empty value (or `repo`) means the node's own repo
  # path, resolved by the worker at run time.
  defp put_study(item, hints) do
    case Map.fetch(hints, "study") do
      :error -> item
      {:ok, ""} -> Map.put(item, :study, %{})
      {:ok, "repo"} -> Map.put(item, :study, %{})
      {:ok, target} -> Map.put(item, :study, %{target: target})
    end
  end

  defp age_days(nil), do: 0

  defp age_days(created_at) do
    case DateTime.from_iso8601(created_at) do
      {:ok, dt, _offset} -> max(DateTime.diff(DateTime.utc_now(), dt, :day), 0)
      _other -> 0
    end
  end

  defp headroom(%{"resources" => %{"core" => %{"remaining" => rem, "limit" => lim}}})
       when is_number(rem) and is_number(lim) and lim > 0 do
    {:ok, rem / lim}
  end

  defp headroom(_other), do: {:error, :malformed_payload}
end
