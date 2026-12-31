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

  Pagination (2026-12-10): the open issues list — PRs are
  rows in it, so this one read is the whole polled queue —
  follows GitHub's `Link rel="next"` header at 50 per page,
  bounded at 20 pages / 1,000 items. A next link is followed
  only when it is the same origin, this repo's issues
  path or GitHub's canonical `/repositories/:id` form with
  its `after` cursor (rows then bound by `repository_url`),
  the same `state`/`per_page`, and exactly the next page: the token header never rides to a URL the response
  invented. Completeness is exact or refused — a malformed
  or cyclic link, a duplicate item across pages (the queue
  shifted under the read), an error or exhausted rate limit
  mid-pagination, or a bound hit is an `{:error, _}`, never
  a silently truncated snapshot the cycle could admit from.
  A successful snapshot carries `:pagination` metadata
  (pages read and the bounds), which the cycle audit and
  digest surface.

  `snapshot/2` is the pure payload mapping, public so it
  can be verified against fixtures without HTTP.
  """

  @api "https://api.github.com"
  @per_page 50
  @max_pages 20
  @max_items 1_000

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
  `:http` (a module implementing `get/3` like `Cybernetic.HTTP` —
  for tests and alternate transports).
  """
  @spec for_repo(String.t(), keyword()) :: (-> {:ok, map()} | {:error, term()})
  def for_repo(repo, opts \\ []) when is_binary(repo) do
    token = Keyword.get(opts, :token) || System.get_env("GITHUB_TOKEN")
    http = Keyword.get(opts, :http, Cybernetic.HTTP)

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
    first = "#{@api}/repos/#{repo}/issues?state=open&per_page=#{@per_page}&page=1"

    with {:ok, issues, pages} <- fetch_pages(http, repo, headers, first, 1, [], MapSet.new()),
         {:ok, rate} <- get_json(http, "#{@api}/rate_limit", headers),
         {:ok, snapshot} <- snapshot(issues, rate) do
      {:ok,
       Map.put(snapshot, :pagination, %{
         pages: pages,
         per_page: @per_page,
         max_pages: @max_pages,
         max_items: @max_items,
         complete: true
       })}
    end
  end

  # One page, then exactly the validated next link or done.
  # Every refusal discards the pages already read: a partial
  # queue silently believed is worse than a dark feed.
  defp fetch_pages(http, repo, headers, url, page, acc, seen_urls) do
    seen_urls = MapSet.put(seen_urls, url)

    with {:ok, rows, response_headers} <- get_page(http, url, headers, page),
         :ok <- valid_rows(rows, page, repo),
         {:ok, acc} <- merge_page(acc, rows),
         {:ok, next} <- next_link(response_headers, repo, page, seen_urls) do
      cond do
        next == nil ->
          {:ok, acc, page}

        page >= @max_pages or length(acc) >= @max_items ->
          {:error,
           {:pagination, :bound_exceeded,
            %{pages: page, items: length(acc), max_pages: @max_pages, max_items: @max_items}}}

        rate_exhausted?(response_headers) ->
          {:error, {:pagination, :rate_limited, page}}

        true ->
          fetch_pages(http, repo, headers, next, page + 1, acc, seen_urls)
      end
    end
  end

  defp valid_rows(rows, page, repo) when is_list(rows) do
    # Real GitHub rows always carry repository_url; when present it
    # must be this repo, binding a canonical /repositories/:id
    # next link to the configured repo by its content.
    expected = "#{@api}/repos/#{repo}"

    if length(rows) <= @per_page and
         Enum.all?(rows, fn row ->
           is_map(row) and is_integer(row["number"]) and
             Map.get(row, "repository_url", expected) == expected
         end) do
      :ok
    else
      {:error, page_error(page, :malformed_payload)}
    end
  end

  defp valid_rows(_rows, page, _repo), do: {:error, page_error(page, :malformed_payload)}

  # Identity is the feed's own (kind + number). A repeat
  # means the queue shifted under the read, so items may
  # also have been skipped: refuse the whole set.
  defp merge_page(acc, rows) do
    ids = MapSet.new(acc, &row_id/1)

    Enum.reduce_while(rows, {:ok, acc, ids}, fn row, {:ok, items, ids} ->
      id = row_id(row)

      if MapSet.member?(ids, id) do
        {:halt, {:error, {:pagination, :duplicate_item, id}}}
      else
        {:cont, {:ok, items ++ [row], MapSet.put(ids, id)}}
      end
    end)
    |> case do
      {:ok, items, _ids} -> {:ok, items}
      {:error, _reason} = error -> error
    end
  end

  defp row_id(row) do
    kind = if Map.has_key?(row, "pull_request"), do: :pr, else: :issue
    "#{kind}-#{row["number"]}"
  end

  # The Link header, exactly or not at all. Absent means the
  # last page (GitHub omits it for a single page, full or
  # not). Present, every segment must parse, `next` may
  # appear once, and the next URL must be this repo's own
  # issues list at the same state/page size and exactly the
  # following page — same origin, no userinfo/fragment, no
  # extra query keys a response could smuggle filters in by.
  defp next_link(headers, repo, page, seen_urls) do
    case for {name, value} <- headers, String.downcase(name) == "link", do: value do
      [] ->
        {:ok, nil}

      values ->
        with {:ok, links} <- parse_links(Enum.join(values, ", "), page),
             {:ok, next} <- single_next(links, page) do
          validate_next(next, repo, page, seen_urls)
        end
    end
  end

  defp parse_links(value, page) do
    # A present-but-empty Link header is malformed, not a
    # last page: absent means done, present means exactly
    # parseable segments (fixture retest 2026-12-12).
    segments = String.split(value, ",", trim: true)

    if segments == [] do
      {:error, {:pagination, :malformed_link, page}}
    else
      parse_link_segments(segments, page)
    end
  end

  defp parse_link_segments(segments, page) do
    segments
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case Regex.run(~r/^\s*<([^<>\s]+)>\s*;\s*rel="([a-z]+)"\s*$/, segment) do
        [_, url, rel] -> {:cont, {:ok, [{rel, url} | acc]}}
        _other -> {:halt, {:error, {:pagination, :malformed_link, page}}}
      end
    end)
  end

  defp single_next(links, page) do
    case for {"next", url} <- links, do: url do
      [] -> {:ok, nil}
      [url] -> {:ok, url}
      _many -> {:error, {:pagination, :malformed_link, page}}
    end
  end

  defp validate_next(nil, _repo, _page, _seen_urls), do: {:ok, nil}

  defp validate_next(url, repo, page, seen_urls) do
    uri = URI.parse(url)

    with false <- MapSet.member?(seen_urls, url),
         {:ok, query} <- decode_query_strict(uri.query),
         true <-
           uri.scheme == "https" and uri.host == "api.github.com" and uri.port in [nil, 443] and
             uri.userinfo == nil and uri.fragment == nil and
             valid_next_target?(uri.path, query, repo, page) do
      {:ok, url}
    else
      true -> {:error, {:pagination, :cycle, page}}
      _other -> {:error, {:pagination, :malformed_link, page}}
    end
  end

  # The query, exactly: valid percent-escapes, valid UTF-8
  # after decoding, and no duplicate keys — `page=3&page=2`
  # must not smuggle an ambiguous page past the map compare
  # (fixture retest 2026-12-12).
  defp decode_query_strict(nil), do: {:ok, %{}}

  defp decode_query_strict(query) do
    if Regex.match?(~r/%(?![0-9A-Fa-f]{2})/, query) do
      :error
    else
      keys =
        query
        |> String.split("&")
        |> Enum.map(fn pair ->
          pair |> String.split("=", parts: 2) |> hd() |> URI.decode_www_form()
        end)

      decoded = URI.decode_query(query)

      if length(keys) == length(Enum.uniq(keys)) and
           Enum.all?(decoded, fn {key, value} ->
             String.valid?(key) and String.valid?(value)
           end) do
        {:ok, decoded}
      else
        :error
      end
    end
  rescue
    ArgumentError -> :error
  end

  # Two shapes, nothing else. Legacy/documented: this repo's own
  # path with exactly state/per_page/page. Real GitHub as measured
  # 2026-12-11 (phoenixframework/phoenix, 61 items, 2 pages): the
  # canonical /repositories/:id/issues path plus an opaque
  # `after` cursor, and a last page carrying only rel="prev".
  # The id is not trusted alone: valid_rows/3 requires every real
  # row's repository_url to be the configured repo, so a link to
  # another repository refuses the whole snapshot on its content.
  defp valid_next_target?(path, query, repo, page) do
    base = %{
      "state" => "open",
      "per_page" => Integer.to_string(@per_page),
      "page" => Integer.to_string(page + 1)
    }

    (path == "/repos/#{repo}/issues" and query == base) or
      (Regex.match?(~r|\A/repositories/[0-9]+/issues\z|, path || "") and
         Enum.sort(Map.keys(query)) == ["after", "page", "per_page", "state"] and
         Map.take(query, ["state", "per_page", "page"]) == base and
         is_binary(query["after"]) and byte_size(query["after"]) in 1..512 and
         not String.contains?(query["after"], [" ", "\t", "\n", "\r"]))
  end

  defp rate_exhausted?(headers) do
    Enum.any?(headers, fn {name, value} ->
      String.downcase(name) == "x-ratelimit-remaining" and String.trim(value) == "0"
    end)
  end

  # Page 1 keeps the feed's original error shapes; a later
  # page names itself, so the audit shows the set was partial.
  defp page_error(1, reason), do: reason
  defp page_error(page, reason), do: {:pagination, :page_failed, page, reason}

  defp get_page(http, url, headers, page) do
    case http.get(url, headers, recv_timeout: 15_000, timeout: 15_000) do
      {:ok, %{status_code: 200, body: body, headers: response_headers}} ->
        case Jason.decode(body) do
          {:ok, decoded} -> {:ok, decoded, response_headers || []}
          {:error, _} -> {:error, page_error(page, :malformed_payload)}
        end

      {:ok, %{status_code: status, headers: response_headers}}
      when status in [403, 429] ->
        if status == 429 or rate_exhausted?(response_headers || []) do
          {:error, {:pagination, :rate_limited, page}}
        else
          {:error, page_error(page, {:http_status, status})}
        end

      {:ok, %{status_code: status}} ->
        {:error, page_error(page, {:http_status, status})}

      {:error, reason} ->
        {:error, page_error(page, {:http_error, reason})}
    end
  rescue
    e -> {:error, page_error(page, {:http_error, Exception.message(e)})}
  catch
    :exit, _ -> {:error, page_error(page, :http_exit)}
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
