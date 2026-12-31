defmodule Cybernetic.Workloads.SDLC.GitHubFeedPaginationTest do
  @moduledoc """
  Link pagination against a 127.0.0.1 stub: completeness is
  exact or refused. No real GitHub call exists in this suite;
  the stub answers the feed's own URLs rewritten to loopback,
  and Link headers carry the real API origin the validator
  demands.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.EmbeddingsHTTPServer
  alias Cybernetic.Workloads.SDLC.GitHubFeed

  @repo "example-owner/paged-repo"

  defmodule LoopbackHTTP do
    @moduledoc false
    def get(url, headers, opts) do
      base = Application.get_env(:cybernetic, :pagination_stub_base)
      Cybernetic.HTTP.get(String.replace(url, "https://api.github.com", base), headers, opts)
    end
  end

  test "123 open items across 3 pages, PR rows included, GETs only" do
    test = self()

    feed =
      stub(fn request ->
        send(test, {:request, request.method, request.path, request.headers["authorization"]})
        page = page_of(request)

        cond do
          rate?(request) -> rate()
          page == 1 -> {200, [link(2, 3)], Jason.encode!(rows(1..50))}
          page == 2 -> {200, [link(3, 3)], Jason.encode!(rows(51..100))}
          page == 3 -> {200, Jason.encode!(rows(101..122) ++ [pr(123)])}
        end
      end)

    assert {:ok, snapshot} = feed.()
    assert snapshot.demand == 123

    assert snapshot.pagination == %{
             pages: 3,
             per_page: 50,
             max_pages: 20,
             max_items: 1_000,
             complete: true
           }

    assert List.last(snapshot.items).id == "pr-123"
    assert Enum.uniq_by(snapshot.items, & &1.id) |> length() == 123

    for _ <- 1..4 do
      assert_received {:request, "GET", _path, "Bearer test-token-not-real"}
    end
  end

  test "real GitHub shape: canonical id path, after cursor, prev-only last page" do
    # Shape measured 2026-12-11 unauthenticated against a real
    # 61-item repo (cursor and id here invented, rows stubbed).
    mine = fn rows ->
      Enum.map(rows, &Map.put(&1, "repository_url", "https://api.github.com/repos/#{@repo}"))
    end

    next_link =
      {"link",
       ~s(<https://api.github.com/repositories/12345/issues?state=open&per_page=50&page=2&after=Y3Vyc29yOnYyOpLPAAABlcnN%3D%3D>; rel="next")}

    prev_link =
      {"link",
       ~s(<https://api.github.com/repositories/12345/issues?state=open&per_page=50&page=1&before=Y3Vyc29yOnYyOpLPAAABk83P%3D%3D>; rel="prev")}

    feed =
      stub(fn r ->
        cond do
          rate?(r) -> rate()
          page_of(r) == 1 -> {200, [next_link], Jason.encode!(mine.(rows(1..50)))}
          true -> {200, [prev_link], Jason.encode!(mine.(rows(51..61)))}
        end
      end)

    assert {:ok, %{demand: 61, pagination: %{pages: 2, complete: true}}} = feed.()

    # A canonical link landing on another repository's rows is
    # refused whole by repository_url, never believed.
    foreign =
      stub(fn r ->
        cond do
          rate?(r) ->
            rate()

          page_of(r) == 1 ->
            {200, [next_link], Jason.encode!(mine.(rows(1..50)))}

          true ->
            rows =
              Enum.map(
                rows(51..61),
                &Map.put(&1, "repository_url", "https://api.github.com/repos/other/repo")
              )

            {200, [prev_link], Jason.encode!(rows)}
        end
      end)

    assert {:error, {:pagination, :page_failed, 2, :malformed_payload}} = foreign.()
  end

  test "exact boundaries: full single page, and full last page, both complete" do
    feed = stub(fn r -> if rate?(r), do: rate(), else: {200, Jason.encode!(rows(1..50))} end)
    assert {:ok, %{demand: 50, pagination: %{pages: 1}}} = feed.()

    feed =
      stub(fn r ->
        cond do
          rate?(r) -> rate()
          page_of(r) == 1 -> {200, [link(2, 2)], Jason.encode!(rows(1..50))}
          true -> {200, Jason.encode!(rows(51..100))}
        end
      end)

    assert {:ok, %{demand: 100, pagination: %{pages: 2}}} = feed.()
  end

  test "malformed, foreign, and filter-smuggling links are refused whole" do
    for bad <- [
          "not a link header",
          ~s(<https://evil.example/repos/#{@repo}/issues?state=open&per_page=50&page=2>; rel="next"),
          ~s(<https://api.github.com/repos/#{@repo}/issues?state=open&per_page=50&page=2&labels=x>; rel="next"),
          ~s(<https://api.github.com/repos/other/repo/issues?state=open&per_page=50&page=2>; rel="next")
        ] do
      feed =
        stub(fn r ->
          if rate?(r), do: rate(), else: {200, [{"link", bad}], Jason.encode!(rows(1..50))}
        end)

      assert {:error, {:pagination, :malformed_link, 1}} = feed.()
    end
  end

  test "empty Link header, duplicate query keys, bad escapes are refused whole" do
    # Fixture retest 2026-12-12: each of these was accepted
    # before the fix — an empty Link read as a complete
    # 50-item snapshot, `page=3&page=2` was followed, and a
    # cursor with invalid percent-escapes / non-UTF-8 bytes
    # was followed to the API.
    for bad <- [
          "",
          ~s(<https://api.github.com/repos/#{@repo}/issues?state=open&per_page=50&page=3&page=2>; rel="next"),
          ~s(<https://api.github.com/repositories/12345/issues?state=open&per_page=50&page=2&after=%ZZ>; rel="next"),
          ~s(<https://api.github.com/repositories/12345/issues?state=open&per_page=50&page=2&after=%FF%FE>; rel="next")
        ] do
      feed =
        stub(fn r ->
          if rate?(r), do: rate(), else: {200, [{"link", bad}], Jason.encode!(rows(1..50))}
        end)

      assert {:error, {:pagination, :malformed_link, 1}} = feed.()
    end
  end

  test "a cyclic next link is refused" do
    first = "https://api.github.com/repos/#{@repo}/issues?state=open&per_page=50&page=1"

    feed =
      stub(fn r ->
        cond do
          rate?(r) -> rate()
          page_of(r) == 1 -> {200, [link(2, 2)], Jason.encode!(rows(1..50))}
          true -> {200, [{"link", ~s(<#{first}>; rel="next")}], Jason.encode!(rows(51..60))}
        end
      end)

    assert {:error, {:pagination, :cycle, 2}} = feed.()
  end

  test "rate limit and errors mid-pagination refuse the partial set" do
    exhausted =
      stub(fn r ->
        if rate?(r),
          do: rate(),
          else: {200, [link(2, 2), {"x-ratelimit-remaining", "0"}], Jason.encode!(rows(1..50))}
      end)

    assert {:error, {:pagination, :rate_limited, 1}} = exhausted.()

    for {status, expected} <- [
          {429, {:pagination, :rate_limited, 2}},
          {500, {:pagination, :page_failed, 2, {:http_status, 500}}}
        ] do
      feed =
        stub(fn r ->
          cond do
            rate?(r) -> rate()
            page_of(r) == 1 -> {200, [link(2, 2)], Jason.encode!(rows(1..50))}
            true -> {status, "{}"}
          end
        end)

      assert {:error, ^expected} = feed.()
    end
  end

  test "a duplicate across pages means the queue shifted: refused" do
    feed =
      stub(fn r ->
        cond do
          rate?(r) -> rate()
          page_of(r) == 1 -> {200, [link(2, 2)], Jason.encode!(rows(1..50))}
          true -> {200, Jason.encode!(rows(50..60))}
        end
      end)

    assert {:error, {:pagination, :duplicate_item, "issue-50"}} = feed.()
  end

  test "bound hit at 20 pages / 1,000 items is a named error, never truncation" do
    {:ok, server, feed} =
      stub_server(fn r ->
        page = page_of(r)
        first = (page - 1) * 50 + 1
        {200, [link(page + 1, 99)], Jason.encode!(rows(first..(first + 49)))}
      end)

    assert {:error,
            {:pagination, :bound_exceeded,
             %{pages: 20, items: 1_000, max_pages: 20, max_items: 1_000}}} = feed.()

    # Exactly the bounded pages; no page 21, no rate-limit read.
    assert EmbeddingsHTTPServer.request_count(server) == 20
  end

  # ----------------------------------------------------------------

  defp stub(responder) do
    {:ok, _server, feed} = stub_server(responder)
    feed
  end

  defp stub_server(responder) do
    {:ok, server, base} = EmbeddingsHTTPServer.start_link(responder)
    Application.put_env(:cybernetic, :pagination_stub_base, base)
    on_exit(fn -> Application.delete_env(:cybernetic, :pagination_stub_base) end)
    {:ok, server, GitHubFeed.for_repo(@repo, token: "test-token-not-real", http: LoopbackHTTP)}
  end

  defp rate?(request), do: String.contains?(request.path, "rate_limit")

  defp rate do
    {200, Jason.encode!(%{"resources" => %{"core" => %{"limit" => 5_000, "remaining" => 4_900}}})}
  end

  defp page_of(request) do
    request.path
    |> URI.parse()
    |> Map.get(:query)
    |> Kernel.||("")
    |> URI.decode_query()
    |> Map.get("page", "1")
    |> String.to_integer()
  end

  defp link(next, last) do
    url = fn page ->
      "https://api.github.com/repos/#{@repo}/issues?state=open&per_page=50&page=#{page}"
    end

    {"link", ~s(<#{url.(next)}>; rel="next", <#{url.(last)}>; rel="last")}
  end

  defp rows(range), do: Enum.map(range, &row/1)

  defp row(n) do
    %{
      "number" => n,
      "title" => "Item #{n}",
      "body" => "",
      "created_at" => "2026-12-09T00:00:00Z",
      "updated_at" => "2026-12-09T01:00:00Z",
      "labels" => [],
      "user" => %{"login" => "example-owner"}
    }
  end

  defp pr(n), do: Map.put(row(n), "pull_request", %{"url" => "https://api.github.com/x"})
end
