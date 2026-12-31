defmodule Cybernetic.Workloads.SDLCObserveGatingTest do
  @moduledoc """
  Observe cycle gating: polling is discovery, not a bypass.
  A polled Item is admitted only from a positive disposition
  recorded in the same pass, final Category `auto`, admission
  explicitly enabled, no global stop. Everything else --
  hand-set producing included -- dispatches no worker, LLM,
  executor, or embeddings probe.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.{Accounting, Config}
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.{AuditWait, EmbeddingsHTTPServer}
  alias Cybernetic.Workloads.SDLC.{Admission, GitHubFeed, Intake}

  @moduletag timeout: 120_000
  @repo "example-owner/gated-repo"
  @now ~U[2026-12-10 14:00:00Z]

  defmodule SpyWorker do
    @moduledoc false
    def run(mandate, ctx) do
      send(Application.get_env(:cybernetic, :gating_test_pid), {:worker_called, mandate.kind})
      if is_function(ctx[:llm], 1), do: ctx.llm.("prompt")
      {:ok, %{kind: :done, item_id: mandate.item_id}}
    end
  end

  defmodule SpyEmbeddings do
    @moduledoc false
    def embed(_text, _opts) do
      send(Application.get_env(:cybernetic, :gating_test_pid), :embeddings_probed)
      {:ok, List.duplicate(0.1, 64)}
    end
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_gating_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!({BeliefSet, node_id: "gating-test"})
    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    previous_intake = Application.get_env(:cybernetic, Intake, [])
    previous_embeddings = Application.get_env(:cybernetic, :embeddings)
    Application.put_env(:cybernetic, :gating_test_pid, self())

    Application.put_env(:cybernetic, :embeddings,
      provider: SpyEmbeddings,
      model: "spy",
      dimensions: 64
    )

    on_exit(fn ->
      Application.put_env(:cybernetic, Intake, previous_intake)
      Application.delete_env(:cybernetic, :gating_test_pid)

      if previous_embeddings,
        do: Application.put_env(:cybernetic, :embeddings, previous_embeddings),
        else: Application.delete_env(:cybernetic, :embeddings)
    end)

    {:ok, suffix: suffix}
  end

  test "hand-set producing + observe (+ admission enabled) dispatches nothing",
       %{suffix: suffix} do
    modes(%{coder: :observe, triage: :observe, reviewer: :observe})
    items = [hinted(1, :coder), hinted(2, :triage), hinted(3, :reviewer)]
    node = make_node(suffix, items, initialize: true)

    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.new_items == 3
    assert report.admitted == 0 and report.denied == 0 and report.gated == 3
    assert report.settlement == :no_eligible_admissions
    assert_no_dispatch(node)
    assert dispositions(3) |> Enum.map(& &1["disposition"]) |> Enum.uniq() == ["would_accept"]
    retire(node)
  end

  test "auto without explicitly enabled admission dispatches nothing", %{suffix: suffix} do
    modes(%{coder: :auto})
    node = make_node(suffix, [hinted(1, :coder)], enabled: false)
    assert {:ok, %{admitted: 0, gated: 1}} = SDLC.run_cycle(node.pid)
    assert_no_dispatch(node)
    retire(node)
  end

  test "non-owner, deferred unhinted, and off never admit under enabled auto",
       %{suffix: suffix} do
    modes(%{coder: :auto, triage: :auto, reviewer: :off})

    items = [
      %{hinted(1, :coder) | author: "someone-else"},
      %{id: "issue-2", kind: :issue, number: 2, labels: [], author: "example-owner"},
      hinted(3, :reviewer)
    ]

    node = make_node(suffix, items, initialize: true)
    assert {:ok, %{admitted: 0, gated: 3}} = SDLC.run_cycle(node.pid)
    assert_no_dispatch(node)

    assert Enum.sort(Enum.map(dispositions(3), & &1["disposition"])) ==
             ["deferred_to_backstop", "ignored_filtered", "ignored_filtered"]

    retire(node)
  end

  test "global stop: enabled auto admits nothing", %{suffix: suffix} do
    modes(%{coder: :auto})
    node = make_node(suffix, [hinted(1, :coder)], initialize: true)
    Log.record(:fleet_global_stop, %{instruction_ref: "gating-test"})
    AuditWait.await_counts!(%{"fleet_global_stop" => 1})
    assert {:ok, %{admitted: 0, gated: 1}} = SDLC.run_cycle(node.pid)
    assert_no_dispatch(node)
    assert [%{"filter_reason" => "global_stop"}] = dispositions(1)
    retire(node)
  end

  test "duplicate: prior observe version is never revived by a later auto", %{suffix: suffix} do
    modes(%{coder: :observe})
    item = hinted(1, :coder)
    node = make_node(suffix, [item], initialize: true, spawn: false)
    # Decided in observe first; mode changes are prospective.
    assert map_size(Intake.discover([item], node.config)) == 1
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})
    modes(%{coder: :auto})
    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(node.config)
    pid = NodeSupervisor.whereis(node.config.node_id, :workload)
    assert {:ok, %{admitted: 0, gated: 1}} = SDLC.run_cycle(pid)
    assert_no_dispatch(node)
    retire(node)
  end

  test "enabled auto control: coder runs once through accounting; direct trigger ignored",
       %{suffix: suffix} do
    modes(%{coder: :auto})
    node = make_node(suffix, [hinted(1, :coder)], initialize: true)

    assert {:ignore, _state} =
             SDLC.handle_trigger({:item, hinted(9, :coder)}, %{config: node.config})

    assert {:ok, %{admitted: 1, gated: 0}} = SDLC.run_cycle(node.pid)
    assert_received {:worker_called, :coder}
    assert_received :llm_called
    assert_received :embeddings_probed

    assert [%{status: :settled, path: :backstop}] =
             Map.values(Accounting.restore(node.config).reservations)

    # Audit coordinates on the enabled-auto path: final
    # mode auto (not merely configured), live grants, and
    # the cycle's per-kind table.
    AuditWait.await_counts!(%{
      "s1_task_accepted" => 1,
      "s1_accounting_reserved" => 1,
      "sdlc_cycle" => 1
    })

    assert [accepted] = entries("s1_task_accepted", node.config.node_id)
    assert accepted["payload"]["accept_mode"] == "auto"
    assert accepted["payload"]["effective_mode"] == "auto"
    assert accepted["payload"]["tool_grants"]["magg_management"] == "none"
    assert [reserved] = entries("s1_accounting_reserved", node.config.node_id)
    assert reserved["payload"]["effective_mode"] == "auto"
    assert [cycle] = entries("sdlc_cycle", node.config.node_id)

    assert cycle["payload"]["accept_modes"]["coder"] == %{
             "configured" => "auto",
             "effective" => "auto"
           }

    assert cycle["payload"]["admission_enabled"] == true

    retire(node)
  end

  test "gate_reasons: observe would_accept items name category_not_auto per item",
       %{suffix: suffix} do
    modes(%{coder: :observe, triage: :observe})
    node = make_node(suffix, [hinted(1, :coder), hinted(2, :triage)], initialize: true)

    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.gated == 2
    assert length(report.gate_reasons) == report.gated

    assert [
             %{
               item_id: "issue-1",
               number: 1,
               reason: "category_not_auto",
               disposition: "would_accept",
               filter_reason: nil,
               category: %{repo: @repo, kind: "coder"},
               accept_mode: "observe",
               trigger_id: trigger_id
             },
             %{item_id: "issue-2", reason: "category_not_auto", accept_mode: "observe"}
           ] = report.gate_reasons

    assert is_binary(trigger_id)
    assert_no_dispatch(node)

    # The audit cycle record carries the same entries,
    # JSON-shaped.
    assert [cycle] = entries("sdlc_cycle", node.config.node_id)
    assert cycle["payload"]["gated"] == 2

    assert [
             %{
               "item_id" => "issue-1",
               "reason" => "category_not_auto",
               "disposition" => "would_accept",
               "category" => %{"repo" => @repo, "kind" => "coder"},
               "accept_mode" => "observe"
             },
             %{"item_id" => "issue-2", "reason" => "category_not_auto"}
           ] = cycle["payload"]["gate_reasons"]

    retire(node)
  end

  test "gate_reasons: non-owner, deferred, and off name disposition_not_positive",
       %{suffix: suffix} do
    modes(%{coder: :auto, triage: :auto, reviewer: :off})

    items = [
      %{hinted(1, :coder) | author: "someone-else"},
      %{id: "issue-2", kind: :issue, number: 2, labels: [], author: "example-owner"},
      hinted(3, :reviewer)
    ]

    node = make_node(suffix, items, initialize: true)
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.gated == 3
    assert length(report.gate_reasons) == 3

    assert Enum.map(report.gate_reasons, &{&1.item_id, &1.reason, &1.disposition}) == [
             {"issue-1", "disposition_not_positive", "ignored_filtered"},
             {"issue-2", "disposition_not_positive", "deferred_to_backstop"},
             {"issue-3", "disposition_not_positive", "ignored_filtered"}
           ]

    assert Enum.map(report.gate_reasons, & &1.filter_reason) ==
             ["sender_not_owner", nil, "category_off"]

    assert_no_dispatch(node)
    retire(node)
  end

  test "gate_reasons: admission disabled and global stop name the outer gate",
       %{suffix: suffix} do
    modes(%{coder: :auto})
    node = make_node(suffix, [hinted(1, :coder)], enabled: false)
    assert {:ok, report} = SDLC.run_cycle(node.pid)

    assert [
             %{
               reason: "admission_disabled",
               disposition: "would_accept",
               accept_mode: "auto"
             }
           ] = report.gate_reasons

    assert_no_dispatch(node)
    retire(node)

    node = make_node(suffix <> "b", [hinted(2, :coder)], initialize: true)
    Log.record(:fleet_global_stop, %{instruction_ref: "gating-test"})
    AuditWait.await_counts!(%{"fleet_global_stop" => 1})
    assert {:ok, report} = SDLC.run_cycle(node.pid)

    assert [
             %{
               reason: "global_stop",
               disposition: "ignored_filtered",
               filter_reason: "global_stop"
             }
           ] = report.gate_reasons

    retire(node)
  end

  test "gate_reasons: prior observe version names prior_disposition_not_revived",
       %{suffix: suffix} do
    modes(%{coder: :observe})
    item = hinted(1, :coder)
    node = make_node(suffix, [item], initialize: true, spawn: false)
    assert map_size(Intake.discover([item], node.config)) == 1
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})
    modes(%{coder: :auto})
    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(node.config)
    pid = NodeSupervisor.whereis(node.config.node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(pid)
    assert report.gated == 1

    # The restart case: the disposition IS on record, and
    # the reason says so, with its evidence and trigger id.
    assert [
             %{
               item_id: "issue-1",
               reason: "prior_disposition_not_revived",
               disposition: "would_accept",
               category: %{repo: @repo, kind: "coder"},
               accept_mode: "auto",
               trigger_id: trigger_id,
               prior_disposition: true
             }
           ] = report.gate_reasons

    assert is_binary(trigger_id)
    assert_no_dispatch(node)
    retire(node)
  end

  test "gate_reasons: mixed cycle partitions eligible from gated in feed order",
       %{suffix: suffix} do
    modes(%{coder: :auto, triage: :observe})
    items = [hinted(1, :triage), hinted(2, :coder), hinted(3, :triage)]
    node = make_node(suffix, items, initialize: true)
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.admitted == 1 and report.eligible == 1 and report.gated == 2
    assert_received {:worker_called, :coder}

    assert Enum.map(report.gate_reasons, &{&1.item_id, &1.reason}) == [
             {"issue-1", "category_not_auto"},
             {"issue-3", "category_not_auto"}
           ]

    AuditWait.await_counts!(%{"sdlc_cycle" => 1})
    assert [cycle] = entries("sdlc_cycle", node.config.node_id)
    assert length(cycle["payload"]["gate_reasons"]) == cycle["payload"]["gated"]
    retire(node)
  end

  test "gate_reasons: duplicate items keep length == gated", %{suffix: suffix} do
    modes(%{coder: :observe})
    item = hinted(1, :coder)
    node = make_node(suffix, [item, item], initialize: true)
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.new_items == 2 and report.gated == 2
    assert length(report.gate_reasons) == 2
    assert Enum.all?(report.gate_reasons, &(&1.reason == "category_not_auto"))
    assert_no_dispatch(node)
    retire(node)
  end

  test "gate_reasons: revived auto-positive gated by a later observe mode",
       %{suffix: suffix} do
    modes(%{coder: :auto})
    item = hinted(1, :coder)
    node = make_node(suffix, [item], initialize: true, spawn: false)
    assert map_size(Intake.discover([item], node.config)) == 1
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})
    modes(%{coder: :observe})
    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(node.config)
    pid = NodeSupervisor.whereis(node.config.node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(pid)
    assert report.gated == 1

    # accept_mode is live config (observe), not the stored
    # auto the prior disposition recorded.
    assert [
             %{
               reason: "category_not_auto",
               disposition: "would_accept",
               accept_mode: "observe",
               prior_disposition: true
             }
           ] = report.gate_reasons

    assert_no_dispatch(node)
    retire(node)
  end

  test "gate_reasons: revived disposition for another repo names category_repo_mismatch",
       %{suffix: suffix} do
    modes(%{coder: :auto})
    item = hinted(1, :coder)
    node = make_node(suffix, [item], initialize: true, spawn: false)

    trigger_id =
      "fleet:v1:#{@repo}:issues:1:#{Cybernetic.Workloads.SDLC.SeenSet.version(item)}"

    Log.record(:fleet_trigger_received, %{trigger_id: trigger_id})

    Log.record(:fleet_trigger_disposition, %{
      trigger_id: trigger_id,
      disposition: "would_accept",
      accept_mode: "auto",
      category: {"other-owner/other-repo", :coder},
      filter_reason: nil,
      seen_state: nil
    })

    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})
    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(node.config)
    pid = NodeSupervisor.whereis(node.config.node_id, :workload)
    assert {:ok, report} = SDLC.run_cycle(pid)
    assert report.admitted == 0 and report.gated == 1

    assert [
             %{
               reason: "category_repo_mismatch",
               disposition: "would_accept",
               category: %{repo: "other-owner/other-repo", kind: "coder"},
               prior_disposition: true
             }
           ] = report.gate_reasons

    assert_no_dispatch(node)
    retire(node)
  end

  test "gate_reasons: an eligible cycle records an empty list", %{suffix: suffix} do
    modes(%{coder: :auto})
    node = make_node(suffix, [hinted(1, :coder)], initialize: true)
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.admitted == 1 and report.gated == 0
    assert report.gate_reasons == []
    AuditWait.await_counts!(%{"sdlc_cycle" => 1})
    assert [cycle] = entries("sdlc_cycle", node.config.node_id)
    assert cycle["payload"]["gate_reasons"] == []
    retire(node)
  end

  defmodule LoopbackHTTP do
    @moduledoc false
    # Rewrites the GitHub API origin to the test's loopback stub.
    def get(url, headers, opts) do
      base = Application.get_env(:cybernetic, :gating_stub_base)
      Cybernetic.HTTP.get(String.replace(url, "https://api.github.com", base), headers, opts)
    end
  end

  test "loopback stub cycle: real GitHubFeed poll in observe records and admits nothing",
       %{suffix: suffix} do
    modes(%{coder: :observe})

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

    Application.put_env(:cybernetic, :gating_stub_base, base)
    on_exit(fn -> Application.delete_env(:cybernetic, :gating_stub_base) end)
    feed = GitHubFeed.for_repo(@repo, token: nil, http: LoopbackHTTP)
    node = make_node(suffix, [], initialize: true, feed: feed)

    assert {:ok, %{new_items: 1, admitted: 0, gated: 1}} = SDLC.run_cycle(node.pid)
    # One poll only: no forecaster second scan in observe.
    assert EmbeddingsHTTPServer.request_count(server) == 2
    assert_no_dispatch(node)
    assert [%{"disposition" => "would_accept"}] = dispositions(1)
    retire(node)
  end

  test "loopback paginated poll in observe: all pages recorded, zero admissions",
       %{suffix: suffix} do
    modes(%{coder: :observe})

    row = fn n ->
      %{
        "number" => n,
        "title" => "Fix #{n}",
        "body" =>
          "Fix.\n<!-- s1-proof\nwork: coder\nscope_paths: src/\nacceptance_commands: true\n-->",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "example-owner"}
      }
    end

    next =
      {"link",
       ~s(<https://api.github.com/repos/#{@repo}/issues?state=open&per_page=50&page=2>; rel="next")}

    {:ok, server, base} =
      EmbeddingsHTTPServer.start_link(fn request ->
        cond do
          String.contains?(request.path, "rate_limit") ->
            {200,
             Jason.encode!(%{"resources" => %{"core" => %{"limit" => 60, "remaining" => 59}}})}

          String.contains?(request.path, "page=2") ->
            {200, Jason.encode!(Enum.map(51..60, row))}

          true ->
            {200, [next], Jason.encode!(Enum.map(1..50, row))}
        end
      end)

    Application.put_env(:cybernetic, :gating_stub_base, base)
    on_exit(fn -> Application.delete_env(:cybernetic, :gating_stub_base) end)
    feed = GitHubFeed.for_repo(@repo, token: nil, http: LoopbackHTTP)
    node = make_node(suffix, [], initialize: true, feed: feed)

    assert {:ok, %{new_items: 60, admitted: 0, gated: 60}} = SDLC.run_cycle(node.pid)
    assert EmbeddingsHTTPServer.request_count(server) == 3
    assert_no_dispatch(node)
    assert length(dispositions(60)) == 60

    assert [%{"snapshot_items" => 60, "feed_pages" => 2}] =
             entries("sdlc_cycle", node.config.node_id) |> Enum.map(& &1["payload"])

    retire(node)
  end

  # ----------------------------------------------------------------

  defp assert_no_dispatch(node) do
    # Absence needs a sentinel, not a sleep: the cycle record is
    # cast after the dispositions and the worker drain, so once
    # it lands, anything the cycle dispatched would already have
    # announced itself and recorded.
    AuditWait.await!("sdlc_cycle for #{node.config.node_id}", fn entries ->
      Enum.any?(entries, fn e ->
        e["type"] == "sdlc_cycle" and e["payload"]["node_id"] == node.config.node_id
      end)
    end)

    refute_received {:worker_called, _kind}
    refute_received :llm_called
    refute_received :embeddings_probed
    assert entries("s1_task_accepted", node.config.node_id) == []
    assert entries("sdlc_triage", node.config.node_id) == []
    assert entries("embeddings_status", node.config.node_id) == []
  end

  defp modes(by_kind) do
    Application.put_env(:cybernetic, Intake,
      accept_modes: Enum.map(by_kind, fn {kind, mode} -> {@repo, kind, mode} end),
      producing_repos: [@repo],
      owner: "example-owner"
    )
  end

  defp hinted(n, kind) do
    %{
      id: "issue-#{n}",
      kind: :issue,
      number: n,
      age_days: 1,
      labels: [],
      author: "example-owner",
      work: kind,
      title: "Item #{n}",
      scope: %{paths: ["src/"], max_files: nil},
      acceptance: %{tests: [], commands: ["true"]}
    }
  end

  defp make_node(suffix, items, opts) do
    test_pid = self()
    snapshot = %{demand: length(items), quota_headroom: 0.9, items: items}

    config = %Config{
      node_id: "gated-#{suffix}",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:gated-#{suffix}",
      worker_kinds: [:triage, :reviewer, :tester, :coder, :tool],
      target: %{
        repo: @repo,
        feed: Keyword.get(opts, :feed, fn -> {:ok, snapshot} end),
        workers: Map.new([:triage, :reviewer, :tester, :coder, :tool], &{&1, SpyWorker}),
        llm: fn _prompt -> send(test_pid, :llm_called) end,
        admission: [enabled: Keyword.get(opts, :enabled, true), clock: fn -> @now end]
      }
    }

    if Keyword.get(opts, :initialize) do
      {:ok, settings} = Admission.settings(config)
      :ok = Admission.initialize(config, settings)
    end

    if Keyword.get(opts, :spawn, true) do
      assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(config)
    end

    %{config: config, pid: NodeSupervisor.whereis(config.node_id, :workload)}
  end

  defp entries(type, node_id) do
    Enum.filter(Log.entries_between(), fn e ->
      e["type"] == type and e["payload"]["node_id"] == node_id
    end)
  end

  defp dispositions(expected) do
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => expected})
    |> Enum.filter(&(&1["type"] == "fleet_trigger_disposition"))
    |> Enum.map(& &1["payload"])
  end

  defp retire(node), do: NodeSupervisor.retire_node(node.config.node_id)
end
