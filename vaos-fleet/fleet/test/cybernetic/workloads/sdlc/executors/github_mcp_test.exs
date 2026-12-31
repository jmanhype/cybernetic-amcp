defmodule Cybernetic.Workloads.SDLC.Executors.GitHubMCPTest do
  @moduledoc """
  Hermetic contract tests for the GitHub MCP adapter:
  the closed capability map, refusals before transport,
  normalization into the feed's own item mapping, atomic
  fallback to the proven REST path, and the off-by-default
  posture. The fake server records every touch; no live
  GitHub or MCP call exists in this suite.
  """

  use ExUnit.Case, async: true

  alias Cybernetic.TestSupport.GitHubMCPFakeServer, as: Fake
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GitHubMCP
  alias Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Capabilities
  alias Cybernetic.Workloads.SDLC.Executors.GitHubMCP.RegistryTransport

  @repo "acme/widgets"

  # The GraphQL-backed list_issues shape: camelCase,
  # wrapped, labels as nodes, author not user.
  defp issues_payload do
    %{
      "issues" => [
        %{
          "number" => 7,
          "title" => "Fix the valve",
          "body" => "It leaks.\n\n<!-- s1-proof\nwork: coder\n-->",
          "state" => "OPEN",
          "createdAt" => "2026-12-01T00:00:00Z",
          "updatedAt" => "2026-12-08T12:00:00Z",
          "author" => %{"login" => "owner"},
          "labels" => %{"nodes" => [%{"name" => "bug"}]}
        },
        %{
          "number" => 3,
          "title" => "Already done",
          "body" => "",
          "state" => "CLOSED",
          "createdAt" => "2026-11-01T00:00:00Z",
          "updatedAt" => "2026-11-02T00:00:00Z",
          "author" => %{"login" => "owner"},
          "labels" => %{"nodes" => []}
        }
      ],
      "pageInfo" => %{"hasNextPage" => false}
    }
  end

  # The REST-backed list_pull_requests shape: a bare list,
  # snake_case, user, label maps.
  defp prs_payload do
    [
      %{
        "number" => 9,
        "title" => "Tighten the valve",
        "body" => nil,
        "state" => "open",
        "created_at" => "2026-12-05T00:00:00Z",
        "updated_at" => "2026-12-09T09:30:00Z",
        "user" => %{"login" => "owner"},
        "labels" => []
      }
    ]
  end

  defp fake(opts \\ []) do
    results =
      Map.merge(
        %{
          "list_issues" => {:ok, Fake.text_result(issues_payload())},
          "list_pull_requests" => {:ok, Fake.text_result(prs_payload())}
        },
        Keyword.get(opts, :results, %{})
      )

    Fake.start(Keyword.put(opts, :results, results))
  end

  defp audit_recorder do
    test = self()
    fn type, payload -> send(test, {:audit, type, payload}) end
  end

  defp opts(pid, extra \\ []) do
    Keyword.merge(
      [transport: Fake, fake: pid, audit: audit_recorder(), node_id: "node-1"],
      extra
    )
  end

  defp rate_http do
    __MODULE__.RateHTTP
  end

  defmodule RateHTTP do
    @moduledoc "The feed's HTTP seam, answering only the rate-limit read."
    @spec get(String.t(), list(), keyword()) :: {:ok, map()}
    def get("https://api.github.com/rate_limit", _headers, _opts) do
      body = Jason.encode!(%{"resources" => %{"core" => %{"remaining" => 4000, "limit" => 5000}}})
      {:ok, %{status_code: 200, body: body}}
    end
  end

  describe "the closed capability map" do
    test "maps exactly the fleet's reads, rate limit honestly unmapped" do
      assert Capabilities.actions() == [:list_open_issues, :list_open_pull_requests, :rate_limit]
      assert Capabilities.tool_for(:list_open_issues) == {:ok, "list_issues"}
      assert Capabilities.tool_for(:list_open_pull_requests) == {:ok, "list_pull_requests"}
      assert Capabilities.tool_for(:rate_limit) == {:error, :unmapped}
      assert Enum.all?(Capabilities.all(), &(&1.access == :read))
    end

    test "no write or unperformed read is expressible, by any name" do
      for action <- [
            :add_issue_comment,
            :comment,
            :create_issue,
            :create_pull_request,
            :merge_pull_request,
            :merge,
            :push_files,
            :issue_write,
            :read_issue,
            :issue_read,
            :pull_request_read,
            :search_issues,
            "list_issues",
            "merge_pull_request",
            nil
          ] do
        assert {:error, {:unknown_action, ^action}} = Capabilities.tool_for(action)
        assert Capabilities.write?(action)
      end

      refute Capabilities.write?(:list_open_issues)
      refute Capabilities.write?(:rate_limit)
    end

    test "arguments are built from the repo alone, at the feed's depth" do
      assert Capabilities.arguments(:list_open_issues, @repo) ==
               {:ok,
                %{"owner" => "acme", "repo" => "widgets", "state" => "OPEN", "perPage" => 50}}

      assert Capabilities.arguments(:list_open_pull_requests, @repo) ==
               {:ok,
                %{"owner" => "acme", "repo" => "widgets", "state" => "open", "perPage" => 50}}
    end

    test "a repo that is not exactly owner/name is refused" do
      for repo <- ["widgets", "a/b/c", "/widgets", "acme/", " acme/widgets", "", nil] do
        assert Capabilities.arguments(:list_open_issues, repo) == {:error, :invalid_repo}
      end
    end
  end

  describe "refusals happen before transport" do
    test "unknown, write, and unmapped actions touch nothing and are audited" do
      pid = fake()

      assert {:error, {:refused, {:unknown_action, :merge_pull_request}}} =
               GitHubMCP.call(:merge_pull_request, @repo, opts(pid))

      assert {:error, {:refused, {:unknown_action, :add_issue_comment}}} =
               GitHubMCP.call(:add_issue_comment, @repo, opts(pid))

      assert {:error, {:refused, :unmapped_action}} =
               GitHubMCP.call(:rate_limit, @repo, opts(pid))

      assert Fake.touches(pid) == []
      assert_received {:audit, :github_mcp_refused, %{repo: @repo}}
    end

    test "a mandate for another repo is refused, never widened" do
      pid = fake()

      {:ok, mandate} =
        Mandate.new(%{node_id: "node-1", item_id: "issue-7", kind: :coder, repo: "acme/other"})

      assert {:error, {:refused, :mandate_repo_mismatch}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid, mandate: mandate))

      assert Fake.touches(pid) == []
    end

    test "an invalid mandate is refused on revalidation" do
      pid = fake()
      mandate = %Mandate{node_id: "node-1", item_id: "issue-7", kind: :overlord, repo: @repo}

      assert {:error, {:refused, {:invalid_mandate, :invalid_kind}}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid, mandate: mandate))

      assert Fake.touches(pid) == []
    end

    test "a mandate for this repo runs" do
      pid = fake()

      {:ok, mandate} =
        Mandate.new(%{node_id: "node-1", item_id: "issue-7", kind: :coder, repo: @repo})

      assert {:ok, [_row]} = GitHubMCP.call(:list_open_issues, @repo, opts(pid, mandate: mandate))
    end
  end

  describe "the MCP contract" do
    test "discovery first, then the exact tool and arguments" do
      pid = fake()
      assert {:ok, [row]} = GitHubMCP.call(:list_open_issues, @repo, opts(pid))

      assert Fake.touches(pid) == [
               :list_tools,
               {:call_tool, "list_issues",
                %{"owner" => "acme", "repo" => "widgets", "state" => "OPEN", "perPage" => 50}}
             ]

      # Normalized to the REST row GitHubFeed maps; the
      # closed row the server also returned is not work.
      assert row["number"] == 7
      assert row["updated_at"] == "2026-12-08T12:00:00Z"
      assert row["labels"] == [%{"name" => "bug"}]
      assert row["user"] == %{"login" => "owner"}
      refute Map.has_key?(row, "pull_request")
      assert_received {:audit, :github_mcp_call, %{tool: "list_issues", rows: 1}}
    end

    test "the REST credential never rides into the transport" do
      pid = fake()

      assert {:ok, [_row]} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid, token: "fake-test-value"))

      for seen <- Fake.seen_opts(pid) do
        refute Keyword.has_key?(seen, :token)
        refute Keyword.has_key?(seen, :mandate)
      end
    end

    test "a tool the server does not advertise is never called" do
      pid = fake(tools: ["list_pull_requests", "merge_pull_request"])

      assert {:error, {:unavailable, {:tool_not_advertised, "list_issues"}}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid))

      assert Fake.touches(pid) == [:list_tools]
    end

    test "transport and tool errors are unavailable, not refusals" do
      pid = fake(results: %{"list_issues" => {:error, :timeout}})

      assert {:error, {:unavailable, :timeout}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid))

      pid = fake(results: %{"list_issues" => {:ok, Fake.error_result("API rate limit")}})

      assert {:error, {:unavailable, {:tool_error, "API rate limit"}}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid))

      pid = fake(list_error: :server_down)

      assert {:error, {:unavailable, :server_down}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid))
    end

    test "a row without identity or version fails the whole call" do
      broken = %{"issues" => [%{"number" => 7, "title" => "No timestamp"}]}
      pid = fake(results: %{"list_issues" => {:ok, Fake.text_result(broken)}})

      assert {:error, {:unavailable, :malformed_payload}} =
               GitHubMCP.call(:list_open_issues, @repo, opts(pid))
    end

    test "structuredContent is read when the server sends it" do
      result = %{"structuredContent" => issues_payload()}
      pid = fake(results: %{"list_issues" => {:ok, result}})
      assert {:ok, [_row]} = GitHubMCP.call(:list_open_issues, @repo, opts(pid))
    end
  end

  describe "the feed seam" do
    test "off by default: the proven path itself, MCP untouched" do
      pid = fake()
      test = self()

      fallback = fn ->
        send(test, :fallback_ran)
        {:ok, %{demand: 0, quota_headroom: 1.0, items: []}}
      end

      refute GitHubMCP.enabled?([])
      feed = GitHubMCP.for_repo(@repo, opts(pid, fallback: fallback))
      assert {:ok, %{demand: 0}} = feed.()
      assert_received :fallback_ran
      assert Fake.touches(pid) == []
    end

    test "enabled: one snapshot through the feed's own mapping" do
      pid = fake()

      feed =
        GitHubMCP.for_repo(
          @repo,
          opts(pid, enabled: true, http: rate_http(), fallback: fn -> {:error, :must_not_run} end)
        )

      assert {:ok, snapshot} = feed.()
      assert snapshot.demand == 2
      assert snapshot.quota_headroom == 0.8

      assert [issue, pr] = snapshot.items
      # Same identity, version, and hint parsing as REST.
      assert issue.id == "issue-7"
      assert issue.version == "2026-12-08T12:00:00Z"
      assert issue.work == :coder
      assert issue.strength == :explicit
      assert pr.id == "pr-9"
      assert pr.kind == :pr
    end

    test "any MCP failure falls back atomically, once, audited" do
      pid = fake(results: %{"list_pull_requests" => {:error, :timeout}})
      test = self()

      fallback = fn ->
        send(test, :fallback_ran)
        {:ok, %{demand: 5, quota_headroom: 0.5, items: []}}
      end

      feed =
        GitHubMCP.for_repo(@repo, opts(pid, enabled: true, http: rate_http(), fallback: fallback))

      # The REST snapshot whole — never the MCP issues
      # that succeeded before the PR read failed.
      assert {:ok, %{demand: 5}} = feed.()
      assert_received :fallback_ran
      refute_received :fallback_ran
      assert_received {:audit, :github_mcp_fallback, %{repo: @repo, reason: reason}}
      assert reason =~ "timeout"
    end

    test "a full MCP page is unproven completeness: atomic REST fallback" do
      many =
        %{
          "issues" =>
            Enum.map(1..50, fn n ->
              %{
                "number" => n,
                "title" => "Item #{n}",
                "body" => "",
                "state" => "OPEN",
                "createdAt" => "2026-12-01T00:00:00Z",
                "updatedAt" => "2026-12-08T12:00:00Z",
                "author" => %{"login" => "owner"},
                "labels" => %{"nodes" => []}
              }
            end)
        }

      pid = fake(results: %{"list_issues" => {:ok, Fake.text_result(many)}})
      test = self()

      fallback = fn ->
        send(test, :fallback_ran)
        {:ok, %{demand: 123, quota_headroom: 0.5, items: []}}
      end

      feed =
        GitHubMCP.for_repo(@repo, opts(pid, enabled: true, http: rate_http(), fallback: fallback))

      assert {:ok, %{demand: 123}} = feed.()
      assert_received :fallback_ran
      assert_received {:audit, :github_mcp_fallback, %{reason: reason}}
      assert reason =~ "mcp_pagination_unproven"
    end

    test "a refusal is never routed around through fallback" do
      pid = fake()

      {:ok, mandate} =
        Mandate.new(%{node_id: "node-1", item_id: "issue-7", kind: :coder, repo: "acme/other"})

      feed =
        GitHubMCP.for_repo(
          @repo,
          opts(pid,
            enabled: true,
            mandate: mandate,
            http: rate_http(),
            fallback: fn -> {:error, :must_not_run} end
          )
        )

      assert {:error, {:refused, :mandate_repo_mismatch}} = feed.()
      assert Fake.touches(pid) == []
    end

    test "fallback failure is the proven path's honest error" do
      pid = fake(list_error: :server_down)

      feed =
        GitHubMCP.for_repo(
          @repo,
          opts(pid, enabled: true, fallback: fn -> {:error, {:http_status, 503}} end)
        )

      assert {:error, {:http_status, 503}} = feed.()
    end
  end

  describe "the registry transport" do
    test "lists only the GitHub backend's tools, unprefixed" do
      lister = fn ->
        {:ok,
         [
           %{name: "magg_github_list_issues"},
           %{name: "magg_github_merge_pull_request"},
           %{name: "magg_magg_add_server"},
           %{name: "vsm_query"}
         ]}
      end

      assert RegistryTransport.list_tools(lister: lister) ==
               {:ok, ["list_issues", "merge_pull_request"]}
    end

    test "invokes through the node's gate under the registry name" do
      test = self()

      invoker = fn node_id, tool, arguments, _opts ->
        send(test, {:invoked, node_id, tool, arguments})
        {:ok, %{"content" => []}}
      end

      assert {:ok, %{"content" => []}} =
               RegistryTransport.call_tool("list_issues", %{"owner" => "acme"},
                 node_id: "node-1",
                 invoker: invoker
               )

      assert_received {:invoked, "node-1", "magg_github_list_issues", %{"owner" => "acme"}}
    end

    test "without a node there is no envelope, so no call" do
      invoker = fn _node, _tool, _args, _opts -> raise "must not run" end

      assert {:error, :node_id_required} =
               RegistryTransport.call_tool("list_issues", %{}, invoker: invoker)
    end

    test "a gate denial rides through as an error" do
      invoker = fn _node, _tool, _args, _opts -> {:error, :envelope_unavailable} end

      assert {:error, :envelope_unavailable} =
               RegistryTransport.call_tool("list_issues", %{}, node_id: "n", invoker: invoker)
    end
  end
end
