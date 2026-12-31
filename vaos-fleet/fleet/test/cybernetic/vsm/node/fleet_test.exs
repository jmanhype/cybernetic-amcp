defmodule Cybernetic.VSM.Node.FleetTest do
  @moduledoc """
  The standing fleet: configured nodes are ensured spawned
  and cycled on each pass, and each pass closes with the
  intervention ladder's evaluation over the record the
  passes produce (Pedram-route step 4 — settlement is
  gone: a pass full of amendment pressure produces no
  proposal and no spawn; the ask is decided inside the
  unit, and a healthy fleet draws zero interventions).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!([])
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered by
    # the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "fleet_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!(Intervention)
    :ok
  end

  defp scripted_feed(snapshots) do
    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end
  end

  defp snap(demand, items \\ nil) do
    items = items || if(demand > 0, do: [item("issue-#{demand}")], else: [])
    %{demand: demand, quota_headroom: 0.9, items: items}
  end

  defp item(id, kind \\ :issue),
    do: %{id: id, kind: kind, number: :erlang.phash2(id), age_days: 1, labels: []}

  defp config(node_id, feed, budgets \\ %{}) do
    CycleGate.auto!("test/#{node_id}")

    CycleGate.enabled(%Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      s3_budgets: budgets,
      target: %{repo: "test/#{node_id}", feed: CycleGate.feed(feed)}
    })
  end

  defp start_fleet(nodes) do
    start_supervised!({Fleet, nodes: nodes, interval_ms: :manual})
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp fleet_passes do
    Log.entries_between() |> Enum.filter(&(&1["type"] == "fleet_pass"))
  end

  defp stopped_passes do
    Enum.filter(fleet_passes(), &(&1["payload"]["global_stop"] == true))
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        do_eventually(fun, deadline)
    end
  end

  test "a pass spawns the configured nodes and cycles each of them" do
    a = config("sdlc/fleet-a", scripted_feed([snap(2, [item("a-1"), item("a-2")])]))
    b = config("sdlc/fleet-b", scripted_feed([snap(1, [item("b-1", :pr)])]))
    start_fleet([a, b])

    assert %{nodes: [%{live: false}, %{live: false}]} = Fleet.status()

    report = Fleet.run_once()
    assert Enum.sort(report.spawned) == ["sdlc/fleet-a", "sdlc/fleet-b"]
    assert report.already_live == []
    assert {:ok, %{admitted: 2}} = report.cycles["sdlc/fleet-a"]
    assert {:ok, %{admitted: 1}} = report.cycles["sdlc/fleet-b"]
    assert report.interventions == 0

    assert %{nodes: [%{live: true}, %{live: true}]} = Fleet.status()

    # Second pass: nodes already live, queues deduped.
    report2 = Fleet.run_once()
    assert report2.spawned == []
    assert Enum.sort(report2.already_live) == ["sdlc/fleet-a", "sdlc/fleet-b"]
    assert {:ok, %{admitted: 0, new_items: 0}} = report2.cycles["sdlc/fleet-a"]

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.count(&(&1["type"] == "fleet_pass"))
             |> Kernel.==(2)
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/fleet-a")
    assert :ok = NodeSupervisor.retire_node("sdlc/fleet-b")
  end

  test "passes settle nothing: amendment pressure is decided inside the unit, never above it" do
    feed = scripted_feed([snap(1), snap(1), snap(5), snap(5), snap(5), snap(5)])
    start_fleet([config("sdlc/pressured", feed, %{workers: 3})])

    assert %{interventions: 0} = Fleet.run_once()
    assert %{interventions: 0} = Fleet.run_once()
    assert %{interventions: 0} = Fleet.run_once()

    # The fleet is still one node. Under the retired
    # settlement layer the third pass would have created a
    # sibling spawn proposal from this record; the proposal
    # queue is abolished, so the record carries none — the
    # pressure is real (the unit's amendment asks are in
    # the record, decided inside the unit or escalated as
    # cohesion data), and nothing above the unit acted.
    assert [%{id: "sdlc/pressured"}] = NodeSupervisor.list_nodes()

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(&(&1["type"] == "s4_amendment_proposal"))
           end)

    entries = Log.entries_between()
    refute Enum.any?(entries, &(&1["type"] == "s4_spawn_proposal"))
    refute Enum.any?(entries, &(&1["type"] == "s4_proposal_settled"))

    assert :ok = NodeSupervisor.retire_node("sdlc/pressured")
  end

  test "a repo spec's worker_kinds and paths reach the node's envelope and target" do
    start_fleet([
      %{
        repo: "test/producing-sandbox",
        worker_kinds: [:triage, :reviewer, :tester, :coder],
        repo_path: "/tmp/fleet-test-checkout",
        evidence_dir: "/tmp/fleet-test-evidence"
      },
      %{repo: "test/triage-only"}
    ])

    # Repo-spec normalization above is the real product path
    # (and wires the real GitHubFeed — a repo spec has no feed
    # seam, deliberately). Before any pass can cycle, swap
    # only the normalized entries' target feed for an offline
    # stub through the existing target-feed seam, so the
    # default suite never contacts GitHub. Each cycle is then
    # an honest feed error — the grant and target assertions
    # below are what this test is about, not the cycles.
    :sys.replace_state(Fleet, fn state ->
      entries =
        Enum.map(state.entries, fn config ->
          %{config | target: Map.put(config.target, :feed, fn -> {:error, :offline} end)}
        end)

      %{state | entries: entries}
    end)

    report = Fleet.run_once()
    assert Enum.sort(report.spawned) == ["sdlc/producing-sandbox", "sdlc/triage-only"]
    assert {:error, :feed_unavailable} = report.cycles["sdlc/producing-sandbox"]

    # The producing spec's grant is the node's founding
    # ChildS5 envelope, and its checkout/evidence paths
    # ride the target the producing kinds work from.
    assert {:ok, config} = NodeSupervisor.node_config("sdlc/producing-sandbox")
    assert config.worker_kinds == [:triage, :reviewer, :tester, :coder]
    assert config.target.repo_path == "/tmp/fleet-test-checkout"
    assert config.target.evidence_dir == "/tmp/fleet-test-evidence"

    assert NodeSupervisor.node_metrics("sdlc/producing-sandbox").envelope.worker_kinds ==
             [:triage, :reviewer, :tester, :coder]

    # A bare repo spec keeps the triage-only default and
    # no paths: the widening is per-node, never global.
    assert {:ok, triage} = NodeSupervisor.node_config("sdlc/triage-only")
    assert triage.worker_kinds == [:triage]
    refute Map.has_key?(triage.target, :repo_path)
    refute Map.has_key?(triage.target, :evidence_dir)
    assert NodeSupervisor.node_metrics("sdlc/triage-only").envelope.worker_kinds == [:triage]

    assert :ok = NodeSupervisor.retire_node("sdlc/producing-sandbox")
    assert :ok = NodeSupervisor.retire_node("sdlc/triage-only")
  end

  test "timer fires after one interval, repeats in observe, and a global stop blocks it" do
    # Injected stub feed only: no GitHub, no network. Observe
    # with admission absent, overriding this file's auto setup
    # (the setup snapshot is restored on exit).
    repo = "timer-owner/timer-repo"

    Application.put_env(:cybernetic, Cybernetic.Workloads.SDLC.Intake,
      accept_modes: [{repo, :triage, :observe}],
      producing_repos: [],
      owner: "timer-owner"
    )

    {:ok, feed_calls} = Agent.start_link(fn -> 0 end)

    hinted = %{
      id: "issue-1",
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: [],
      author: "timer-owner",
      work: :triage,
      title: "Timer item",
      scope: %{paths: ["src/"], max_files: nil},
      acceptance: %{tests: [], commands: ["true"]}
    }

    feed = fn ->
      Agent.update(feed_calls, &(&1 + 1))
      {:ok, %{demand: 1, quota_headroom: 0.9, items: [hinted]}}
    end

    config = %Config{
      node_id: "sdlc/timer",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{repo}",
      worker_kinds: [:triage],
      target: %{repo: repo, feed: feed}
    }

    interval_ms = 800
    started_at = System.monotonic_time(:millisecond)
    start_supervised!({Fleet, nodes: [config], interval_ms: interval_ms})

    # First pass one interval after boot, not at boot: poll
    # with a deadline rather than sleeping an exact duration.
    assert eventually(fn -> fleet_passes() != [] end)
    assert System.monotonic_time(:millisecond) - started_at >= interval_ms - 50

    # And a subsequent timer pass, with no run_once anywhere.
    assert eventually(fn -> length(fleet_passes()) >= 2 end)
    assert Agent.get(feed_calls, & &1) >= 2

    entries = Log.entries_between()
    cycles = Enum.filter(entries, &(&1["type"] == "sdlc_cycle"))
    assert cycles != []
    assert Enum.all?(cycles, &(&1["payload"]["admitted"] == 0))
    refute Enum.any?(entries, &(&1["type"] in ["s1_task_accepted", "sdlc_triage"]))

    # Global stop: a pass already in flight may finish first,
    # so the feed assertion is made across a later stopped
    # pass — passes are serialized, so once a stopped pass has
    # landed no unstopped pass can still call the feed.
    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "timer-test"})
    assert eventually(fn -> stopped_passes() != [] end)
    calls_when_stopped = Agent.get(feed_calls, & &1)
    stopped_count = length(stopped_passes())
    assert eventually(fn -> length(stopped_passes()) > stopped_count end)
    assert Agent.get(feed_calls, & &1) == calls_when_stopped

    # The standing stop halted the child process itself
    # (UNI-67ry), not only admission: root is gone and the
    # stopped pass recorded the per-child halted read-back.
    assert NodeSupervisor.whereis("sdlc/timer", :root) == nil

    assert Enum.any?(stopped_passes(), fn pass ->
             Enum.any?(pass["payload"]["halted"] || [], fn child ->
               child["node_id"] == "sdlc/timer" and child["halted"] == true and
                 child["live"] == false
             end)
           end)
  end
  test "halt_children terminates every live child; resume_children respawns them (UNI-67ry)" do
    a = config("sdlc/halt-a", scripted_feed([snap(1, [item("h-1")])]))
    b = config("sdlc/halt-b", scripted_feed([snap(1, [item("h-2")])]))
    start_fleet([a, b])
    assert %{spawned: spawned} = Fleet.run_once()
    assert Enum.sort(spawned) == ["sdlc/halt-a", "sdlc/halt-b"]
    assert %{nodes: [%{live: true}, %{live: true}]} = Fleet.status()

    halted = Fleet.halt_children()
    by_id = Map.new(halted, &{&1.node_id, &1})
    assert by_id["sdlc/halt-a"] == %{node_id: "sdlc/halt-a", halted: true, live: false}
    assert by_id["sdlc/halt-b"] == %{node_id: "sdlc/halt-b", halted: true, live: false}
    assert NodeSupervisor.whereis("sdlc/halt-a", :root) == nil
    assert NodeSupervisor.whereis("sdlc/halt-b", :root) == nil
    assert %{nodes: [%{live: false}, %{live: false}]} = Fleet.status()

    # No resurrection under a standing stop: direct spawn
    # and resume both refuse to bring children back.
    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "halt-test"})
    assert {:error, :global_stop} = NodeSupervisor.spawn_node(a)
    assert Enum.all?(Fleet.resume_children(), &(not &1.live))
    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "halt-test"})

    resumed = Fleet.resume_children()
    assert Enum.all?(resumed, & &1.live)
    assert %{nodes: [%{live: true}, %{live: true}]} = Fleet.status()

    assert :ok = NodeSupervisor.retire_node("sdlc/halt-a")
    assert :ok = NodeSupervisor.retire_node("sdlc/halt-b")
  end

  test "spawn-vs-stop race: concurrent spawn never survives halt enumeration (UNI-67ry)" do
    a = config("sdlc/race-a", scripted_feed([snap(1, [item("r-1")])]))
    start_fleet([a])
    assert %{spawned: ["sdlc/race-a"]} = Fleet.run_once()

    # 20 iterations: from halted+lifted, race a spawn
    # against stop-record + halt enumeration. Whichever
    # side wins the spawn gate, no child may be live
    # after the stop settles; lift respawns configured
    # only. Each stop must land inside the 60 s bound.
    for i <- 1..20 do
      _ = Fleet.halt_children()
      assert eventually(fn -> NodeSupervisor.whereis("sdlc/race-a", :root) == nil end)

      spawn_task = Task.async(fn -> NodeSupervisor.spawn_node(a) end)
      started = System.monotonic_time(:millisecond)

      assert {:ok, _seq} =
               Log.record_sync(:fleet_global_stop, %{instruction_ref: "race-#{i}"})

      halted = Fleet.halt_children()
      spawn_result = Task.await(spawn_task, 55_000)
      elapsed = System.monotonic_time(:millisecond) - started

      assert elapsed < 60_000
      assert match?({:ok, _pid, "sdlc/race-a"}, spawn_result) or
               spawn_result == {:error, :global_stop}

      assert Enum.all?(halted, & &1.halted)
      assert NodeSupervisor.whereis("sdlc/race-a", :root) == nil

      # Spawn under the standing stop refuses outright.
      assert {:error, :global_stop} = NodeSupervisor.spawn_node(a)

      assert {:ok, _seq} =
               Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "race-#{i}"})

      assert [%{node_id: "sdlc/race-a", live: true}] = Fleet.resume_children()
    end

    assert :ok = NodeSupervisor.retire_node("sdlc/race-a")
  end

  # Deterministic gate orderings (UNI-67ry, dual-failure
  # leg): a gate holder forces each interleaving instead
  # of racing and hoping. Enumerated orderings:
  #   1. spawn completes, then stop+halt -> halted.
  #   2. stop recorded, then spawn/subnode -> refused.
  #   3. spawn + halt both queued behind a held gate with
  #      the stop already recorded -> whichever takes the
  #      gate first, spawn re-reads the stop and refuses;
  #      no live child after settle.
  #   4. subnode spawn + halt queued behind a held gate
  #      with the stop recorded -> subnode refuses
  #      (:global_stop inside the gate, or parent-not-live
  #      if its pre-gate checks run after the halt); no
  #      live subnode or parent after settle.
  #   5. in-flight pass (feed blocked) + stop+halt ->
  #      halt lands <60s while the pass is still blocked;
  #      after the pass drains, nothing respawned.
  # Lift respawns configured nodes only in every case.
  defp hold_gate(test_pid) do
    Task.async(fn ->
      NodeSupervisor.with_spawn_gate(fn ->
        send(test_pid, :gate_held)

        receive do
          :release_gate -> :ok
        end
      end)
    end)
  end

  test "deterministic orderings: spawn/halt/subnode vs stop (UNI-67ry)" do
    parent = config("sdlc/det-a", scripted_feed([snap(1, [item("d-1")])]))
    start_fleet([parent])

    sub = %Config{
      node_id: "sdlc/det-a/child",
      parent_id: "sdlc/det-a",
      workload: SDLC,
      purpose: "derived purpose for child",
      worker_kinds: [:triage],
      s3_budgets: %{workers: 2, rate_limit: 10, memory_mb: 32},
      target: parent.target
    }

    # Ordering 1: spawn completes before stop+halt.
    # Ordering 2: stop standing with parent still live,
    # spawn and subnode both refuse :global_stop inside
    # the gate (subnode pre-gate checks pass: parent live).
    assert %{spawned: ["sdlc/det-a"]} = Fleet.run_once()
    assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "det-1"})
    assert {:error, :global_stop} = NodeSupervisor.spawn_node(parent)
    assert {:error, :global_stop} = Spawner.spawn_subnode(parent, sub)
    started = System.monotonic_time(:millisecond)
    assert [%{node_id: "sdlc/det-a", halted: true, live: false}] = Fleet.halt_children()
    assert System.monotonic_time(:millisecond) - started < 60_000
    assert eventually(fn -> NodeSupervisor.whereis("sdlc/det-a", :root) == nil end)
    assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "det-1"})
    assert [%{node_id: "sdlc/det-a", live: true}] = Fleet.resume_children()

    # Ordering 4 setup check: subnode spawns normally
    # with no stop, so ordering 4's refusal is the stop,
    # not a broken sub config. Halt takes subnode+parent.
    assert {:ok, _pid, "sdlc/det-a/child"} = Spawner.spawn_subnode(parent, sub)
    assert NodeSupervisor.whereis("sdlc/det-a/child", :root) != nil
    assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "det-2"})
    halted = Fleet.halt_children()
    assert Enum.sort(Enum.map(halted, & &1.node_id)) == ["sdlc/det-a", "sdlc/det-a/child"]
    assert Enum.all?(halted, &(&1.halted and not &1.live))
    assert NodeSupervisor.whereis("sdlc/det-a/child", :root) == nil
    assert NodeSupervisor.whereis("sdlc/det-a", :root) == nil
    assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "det-2"})
    # Lift respawns configured only: parent back, sub not.
    assert [%{node_id: "sdlc/det-a", live: true}] = Fleet.resume_children()
    assert NodeSupervisor.whereis("sdlc/det-a/child", :root) == nil

    # Ordering 3: gate held, stop recorded, spawn + halt
    # queued behind the gate; release. Spawn must refuse
    # on the re-read stop whichever order the gate grants.
    _ = Fleet.halt_children()
    assert NodeSupervisor.whereis("sdlc/det-a", :root) == nil
    holder = hold_gate(self())
    assert_receive :gate_held, 5_000
    assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "det-3"})
    spawn_task = Task.async(fn -> NodeSupervisor.spawn_node(parent) end)
    halt_task = Task.async(fn -> Fleet.halt_children() end)
    send(holder.pid, :release_gate)
    assert :ok = Task.await(holder, 10_000)
    assert {:error, :global_stop} = Task.await(spawn_task, 10_000)
    assert Enum.all?(Task.await(halt_task, 10_000), & &1.halted)
    assert NodeSupervisor.whereis("sdlc/det-a", :root) == nil
    assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "det-3"})
    assert [%{node_id: "sdlc/det-a", live: true}] = Fleet.resume_children()

    # Ordering 4: gate held, stop recorded, subnode spawn
    # + halt queued; release. No live subnode or parent
    # after settle, subnode result is a refusal.
    holder = hold_gate(self())
    assert_receive :gate_held, 5_000
    assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "det-4"})
    sub_task = Task.async(fn -> Spawner.spawn_subnode(parent, sub) end)
    halt_task = Task.async(fn -> Fleet.halt_children() end)
    started = System.monotonic_time(:millisecond)
    send(holder.pid, :release_gate)
    assert :ok = Task.await(holder, 10_000)
    sub_result = Task.await(sub_task, 10_000)
    assert Enum.all?(Task.await(halt_task, 10_000), & &1.halted)
    assert System.monotonic_time(:millisecond) - started < 60_000

    assert sub_result == {:error, :global_stop} or
             sub_result == {:error, :grant_refused, :parent_not_live}

    assert NodeSupervisor.whereis("sdlc/det-a/child", :root) == nil
    assert NodeSupervisor.whereis("sdlc/det-a", :root) == nil
    assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "det-4"})
    assert [%{node_id: "sdlc/det-a", live: true}] = Fleet.resume_children()
    assert NodeSupervisor.whereis("sdlc/det-a/child", :root) == nil

    assert :ok = NodeSupervisor.retire_node("sdlc/det-a")
  end

  test "in-flight pass: stop+halt lands <60s while pass blocked, no respawn (UNI-67ry)" do
    test_pid = self()
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    feed = fn ->
      case Agent.get_and_update(calls, fn n -> {n, n + 1} end) do
        0 ->
          {:ok, snap(1, [item("p-1")])}

        _later ->
          send(test_pid, {:pass_in_feed, self()})

          receive do
            :release_feed -> {:ok, snap(1, [item("p-1")])}
          end
      end
    end

    a = config("sdlc/pass-a", feed)
    start_fleet([a])
    assert %{spawned: ["sdlc/pass-a"]} = Fleet.run_once()
    assert NodeSupervisor.whereis("sdlc/pass-a", :root) != nil

    # Second pass blocks inside the feed: genuinely
    # in-flight when the stop lands.
    pass_task = Task.async(fn -> Fleet.run_once() end)
    assert_receive {:pass_in_feed, feed_pid}, 10_000

    assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "pass-1"})
    started = System.monotonic_time(:millisecond)
    assert [%{node_id: "sdlc/pass-a", halted: true, live: false}] = Fleet.halt_children()
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed < 60_000
    assert NodeSupervisor.whereis("sdlc/pass-a", :root) == nil

    # Drain the pass: it must not respawn the child or
    # resurrect work under the standing stop.
    send(feed_pid, :release_feed)
    report = Task.await(pass_task, 55_000)
    assert is_map(report)
    assert NodeSupervisor.whereis("sdlc/pass-a", :root) == nil
    assert {:error, :global_stop} = NodeSupervisor.spawn_node(a)

    assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "pass-1"})
    assert [%{node_id: "sdlc/pass-a", live: true}] = Fleet.resume_children()
    assert :ok = NodeSupervisor.retire_node("sdlc/pass-a")
  end

  # Instrumented gate-order proof (UNI-67ry): observer
  # traces prove each acquisition order actually occurred,
  # not merely that queued tasks settled safely. Contested
  # rounds alternate launch order behind a held gate;
  # attempt traces pin queue order, acquired traces (sent
  # while holding the gate) pin acquisition order.
  # Counters must show spawn-first AND halt-first, and
  # subnode-first AND halt-first, each at least once.
  defp drain_gate_traces(acc \\ []) do
    receive do
      {:spawn_gate, event, label, _pid, _ts} -> drain_gate_traces([{event, label} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp acquired_order(traces, labels) do
    traces
    |> Enum.filter(fn {event, label} -> event == :acquired and label in labels end)
    |> Enum.map(fn {_event, label} -> label end)
  end

  test "instrumented gate orders: both orders occur, spawn and subnode (UNI-67ry)" do
    Application.put_env(:cybernetic, :spawn_gate_observer, self())
    on_exit(fn -> Application.delete_env(:cybernetic, :spawn_gate_observer) end)

    parent = config("sdlc/ord-a", scripted_feed([snap(1, [item("o-1")])]))

    sub = %Config{
      node_id: "sdlc/ord-a/child",
      parent_id: "sdlc/ord-a",
      workload: SDLC,
      purpose: "derived purpose for child",
      worker_kinds: [:triage],
      s3_budgets: %{workers: 2, rate_limit: 10, memory_mb: 32},
      target: parent.target
    }

    start_fleet([parent])
    assert %{spawned: ["sdlc/ord-a"]} = Fleet.run_once()
    _ = drain_gate_traces()

    counters =
      Enum.reduce(1..12, %{spawn: %{}, subnode: %{}}, fn round, counters ->
        counters =
          if map_size(counters.spawn) < 2 do
            first = if rem(round, 2) == 1, do: :spawn, else: :halt
            _ = Fleet.halt_children()
            _ = drain_gate_traces()
            holder = hold_gate(self())
            assert_receive :gate_held, 5_000
            assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "ord-s-#{round}"})

            launch = fn
              :spawn -> Task.async(fn -> NodeSupervisor.spawn_node(parent) end)
              :halt -> Task.async(fn -> Fleet.halt_children() end)
            end

            t1 = launch.(first)
            assert_receive {:spawn_gate, :attempt, ^first, _pid, _ts}, 5_000
            second = if first == :spawn, do: :halt, else: :spawn
            t2 = launch.(second)
            assert_receive {:spawn_gate, :attempt, ^second, _pid, _ts}, 5_000
            send(holder.pid, :release_gate)
            assert :ok = Task.await(holder, 10_000)
            results = [Task.await(t1, 10_000), Task.await(t2, 10_000)]
            assert {:error, :global_stop} in results
            assert NodeSupervisor.whereis("sdlc/ord-a", :root) == nil
            order = acquired_order(drain_gate_traces(), [:spawn, :halt])
            assert length(order) == 2
            assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "ord-s-#{round}"})
            assert [%{node_id: "sdlc/ord-a", live: true}] = Fleet.resume_children()
            _ = drain_gate_traces()
            put_in(counters, [:spawn, hd(order)], (counters.spawn[hd(order)] || 0) + 1)
          else
            counters
          end

        if map_size(counters.subnode) < 2 do
          first = if rem(round, 2) == 1, do: :subnode_spawn, else: :halt
          _ = drain_gate_traces()
          holder = hold_gate(self())
          assert_receive :gate_held, 5_000
          assert {:ok, _} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "ord-u-#{round}"})

          launch = fn
            :subnode_spawn -> Task.async(fn -> Spawner.spawn_subnode(parent, sub) end)
            :halt -> Task.async(fn -> Fleet.halt_children() end)
          end

          t1 = launch.(first)
          assert_receive {:spawn_gate, :attempt, ^first, _pid, _ts}, 5_000
          second = if first == :subnode_spawn, do: :halt, else: :subnode_spawn
          t2 = launch.(second)
          assert_receive {:spawn_gate, :attempt, ^second, _pid, _ts}, 5_000
          started = System.monotonic_time(:millisecond)
          send(holder.pid, :release_gate)
          assert :ok = Task.await(holder, 10_000)
          _results = [Task.await(t1, 10_000), Task.await(t2, 10_000)]
          assert System.monotonic_time(:millisecond) - started < 60_000
          assert NodeSupervisor.whereis("sdlc/ord-a/child", :root) == nil
          assert NodeSupervisor.whereis("sdlc/ord-a", :root) == nil
          order = acquired_order(drain_gate_traces(), [:subnode_spawn, :halt])
          assert length(order) == 2
          assert {:ok, _} = Log.record_sync(:fleet_global_stop_lifted, %{instruction_ref: "ord-u-#{round}"})
          assert [%{node_id: "sdlc/ord-a", live: true}] = Fleet.resume_children()
          assert NodeSupervisor.whereis("sdlc/ord-a/child", :root) == nil
          _ = drain_gate_traces()
          put_in(counters, [:subnode, hd(order)], (counters.subnode[hd(order)] || 0) + 1)
        else
          counters
        end
      end)

    # Both orders actually occurred for both pairings.
    assert counters.spawn[:spawn] >= 1
    assert counters.spawn[:halt] >= 1
    assert counters.subnode[:subnode_spawn] >= 1
    assert counters.subnode[:halt] >= 1
    IO.inspect(counters, label: "gate_order_counters")
    assert :ok = NodeSupervisor.retire_node("sdlc/ord-a")
  end

  test "runtime audit corruption: pass halts children, latches, refuses (UNI-ro5k)" do
    a = config("sdlc/corrupt-a", scripted_feed([snap(1, [item("c-1")])]))
    start_fleet([a])
    assert %{spawned: ["sdlc/corrupt-a"]} = Fleet.run_once()
    assert NodeSupervisor.whereis("sdlc/corrupt-a", :root) != nil

    # Corrupt an earlier entry at runtime (same size).
    dir = Log.dir()
    file = Path.join(dir, Log.file_name(Date.utc_today()))
    lines = File.read!(file) |> String.split("\n", trim: true)
    tampered = List.update_at(lines, 0, &String.replace(&1, ~s("seq":1), ~s("seq":9)))
    assert tampered != lines
    File.write!(file, Enum.join(tampered, "\n") <> "\n")

    report = Fleet.run_once()
    assert report.audit_corrupt == true
    assert report.cycles == %{}
    assert report.spawned == []
    assert [%{node_id: "sdlc/corrupt-a", halted: true, live: false}] = report.halted
    assert NodeSupervisor.whereis("sdlc/corrupt-a", :root) == nil
    assert Log.corrupt_detail() != nil
    assert {:error, :audit_corrupt} = Log.record_sync(:after_corruption, %{})

    incidents =
      Path.dirname(dir)
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "audit-incident-"))

    assert incidents != []
    # Second pass: still refused, no resurrection.
    assert %{audit_corrupt: true, cycles: %{}} = Fleet.run_once()
    assert NodeSupervisor.whereis("sdlc/corrupt-a", :root) == nil
  end
end
