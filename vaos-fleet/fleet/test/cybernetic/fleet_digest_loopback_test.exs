defmodule Cybernetic.FleetDigestLoopbackTest do
  @moduledoc """
  Loopback stub cycle -> digest, reusing the observe-gating test's
  stub pattern: a real GitHubFeed poll against 127.0.0.1 in
  observe records a would-act, and the manual digest over that
  audit directory carries it, with zero admissions. No network
  beyond loopback.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.FleetDigest
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.{AuditWait, EmbeddingsHTTPServer}
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.Workloads.SDLC.{GitHubFeed, Intake}

  @moduletag timeout: 120_000
  @repo "example-owner/gated-repo"

  defmodule LoopbackHTTP do
    @moduledoc false
    def get(url, headers, opts) do
      base = Application.get_env(:cybernetic, :digest_stub_base)
      Cybernetic.HTTP.get(String.replace(url, "https://api.github.com", base), headers, opts)
    end
  end

  test "observe stub cycle lands in the digest as a would-act, nothing admitted" do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "fleet_digest_loop_#{suffix}")
    audit = Path.join(root, "audit")
    File.mkdir_p!(audit)
    start_supervised!({Log, dir: audit, name: Log})
    start_supervised!({BeliefSet, node_id: "digest-test"})
    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    previous_intake = Application.get_env(:cybernetic, Intake, [])

    on_exit(fn ->
      Application.put_env(:cybernetic, Intake, previous_intake)
      Application.delete_env(:cybernetic, :digest_stub_base)
      File.rm_rf(root)
    end)

    Application.put_env(:cybernetic, Intake,
      accept_modes: [{@repo, :coder, :observe}],
      producing_repos: [@repo],
      owner: "example-owner"
    )

    issue = %{
      "number" => 7,
      "title" => "Fix it",
      "body" =>
        "Fix.\n<!-- s1-proof\nwork: coder\nscope_paths: src/\nacceptance_commands: true\n-->",
      "created_at" => "2026-12-09T00:00:00Z",
      "updated_at" => "2026-12-09T01:00:00Z",
      "labels" => [],
      "user" => %{"login" => "example-owner"}
    }

    {:ok, server, base} =
      EmbeddingsHTTPServer.start_link(fn request ->
        if String.contains?(request.path, "rate_limit") do
          {200, Jason.encode!(%{"resources" => %{"core" => %{"limit" => 60, "remaining" => 59}}})}
        else
          {200, Jason.encode!([issue])}
        end
      end)

    Application.put_env(:cybernetic, :digest_stub_base, base)

    config = %Config{
      node_id: "digest-#{suffix}",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:digest-#{suffix}",
      worker_kinds: [:triage, :reviewer, :tester, :coder, :tool],
      target: %{
        repo: @repo,
        feed: GitHubFeed.for_repo(@repo, token: nil, http: LoopbackHTTP)
      }
    }

    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(config)
    pid = NodeSupervisor.whereis(config.node_id, :workload)
    assert {:ok, %{new_items: 1, admitted: 0, gated: 1}} = SDLC.run_cycle(pid)
    assert EmbeddingsHTTPServer.request_count(server) == 2
    # Audit casts are asynchronous: await the disposition and the
    # cycle record cast after it before reading files.
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1, "sdlc_cycle" => 1})
    NodeSupervisor.retire_node(config.node_id)

    assert {:ok, %{digest: d, markdown: md}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: Path.join(root, "digest"))

    assert d["corrupt_lines"]["count"] == 0
    assert [row] = d["activity"]["would_acts"]["rows"]
    assert row["trigger_id"] =~ "fleet:v1:example-owner/gated-repo:issues:7:"
    assert row["category"] == %{"repo" => @repo, "kind" => "coder"}
    assert row["accept_mode"] == "observe"
    assert d["activity"]["admissions"]["count"] == 0
    assert d["activity"]["cycles"]["totals"]["gated"] == 1
    assert d["needs_owner_now"]["global_stop"]["standing"] == false
    assert File.read!(md) =~ "would_accept 1"
    assert row["effective_mode"] == "observe"
    assert row["tool_grants"]["magg_management"] == "none"
    assert [cycle] = d["activity"]["cycles"]["rows"]

    assert cycle["accept_modes"]["coder"] == %{
             "configured" => "observe",
             "effective" => "observe"
           }

    assert cycle["admission_enabled"] == false
  end
end
