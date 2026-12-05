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

  `snapshot/2` is the pure payload mapping, public so it
  can be verified against fixtures without HTTP.
  """

  @api "https://api.github.com"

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
    items =
      Enum.map(issues, fn issue ->
        kind = if Map.has_key?(issue, "pull_request"), do: :pr, else: :issue

        %{
          id: "#{kind}-#{issue["number"]}",
          kind: kind,
          number: issue["number"],
          age_days: age_days(issue["created_at"]),
          labels: Enum.map(issue["labels"] || [], & &1["name"])
        }
      end)

    {:ok, items}
  rescue
    _ -> {:error, :malformed_payload}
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
