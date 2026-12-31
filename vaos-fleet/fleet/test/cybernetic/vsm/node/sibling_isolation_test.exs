defmodule Cybernetic.VSM.Node.SiblingIsolationTest do
  @moduledoc """
  Step 3 of the node foundation: two sibling SDLC nodes
  under the same DynamicSupervisor. The isolation contract
  from the sketch, proven mechanically:

  - noisy traffic and budget exhaustion on node A (rate
    denials, quota gate, self-stop) never change node B's
    bounds, gate, or admission outcomes;
  - audit and work attribution stay per-node (A's items are
    never triaged by B, B's never by A);
  - escalations from BOTH nodes arrive on the existing
    vertical fabric (telemetry [:cybernetic, :algedonic]),
    each attributed by its own node_id;
  - A's death frees its Lifecycle slot and leaves B fully
    operational.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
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
    dir = Path.join(System.tmp_dir!(), "sibling_test_#{suffix}")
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

    handler_id = "algedonic-capture-#{:erlang.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach(
      handler_id,
      [:cybernetic, :algedonic],
      fn _event, measurements, metadata, _config ->
        send(test_pid, {:algedonic, measurements, metadata})
      end,
      %{}
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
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

  defp spawn_sdlc(node_id, feed, budgets \\ %{}, extra \\ %{}) do
    CycleGate.auto!("test/#{node_id}")

    config =
      struct!(
        Config,
        Map.merge(
          %{
            node_id: node_id,
            parent_id: "root",
            workload: SDLC,
            purpose: "sdlc:#{node_id}",
            s3_budgets: budgets,
            target: %{repo: "test/#{node_id}", feed: CycleGate.feed(feed)}
          },
          extra
        )
      )

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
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

  defp triage_ids(node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == "sdlc_triage" and e["payload"]["node_id"] == node_id
    end)
    |> Enum.map(fn e -> e["payload"]["item_id"] end)
    |> Enum.sort()
  end

  test "noisy sibling: A's rate denials never touch B's bounds, gate, or outcomes" do
    a_items = for n <- 1..6, do: item("a-#{n}")
    b_items = [item("b-1"), item("b-2", :pr)]

    a_workload = spawn_sdlc("sdlc/noisy", scripted_feed([snap(6, a_items)]), %{rate_limit: 2})
    b_workload = spawn_sdlc("sdlc/quiet", scripted_feed([snap(2, b_items)]))

    assert {:ok, a_report} = SDLC.run_cycle(a_workload)
    assert a_report.admitted == 2
    assert a_report.denied >= 3

    assert {:ok, b_report} = SDLC.run_cycle(b_workload)
    assert b_report.admitted == 2
    assert b_report.denied == 0

    b_s3 = NodeSupervisor.whereis("sdlc/quiet", :s3)
    b_metrics = ChildS3.metrics(b_s3)
    assert b_metrics.bounds.rate_limit == 100
    assert b_metrics.gate_open == true

    assert triage_ids("sdlc/noisy") == ["a-1", "a-2"]
    assert triage_ids("sdlc/quiet") == ["b-1", "b-2"]

    assert :ok = NodeSupervisor.retire_node("sdlc/noisy")
    assert :ok = NodeSupervisor.retire_node("sdlc/quiet")
  end

  test "escalations from both siblings arrive on the algedonic fabric, attributed per node" do
    a_workload =
      spawn_sdlc("sdlc/escalates-a", scripted_feed([snap(1), snap(1), snap(5), snap(5)]), %{
        workers: 3
      })

    b_workload =
      spawn_sdlc("sdlc/escalates-b", scripted_feed([snap(1), snap(1), snap(4), snap(4)]), %{
        workers: 2
      })

    assert {:ok, _} = SDLC.run_cycle(a_workload)
    assert {:ok, _} = SDLC.run_cycle(b_workload)
    assert {:ok, a2} = SDLC.run_cycle(a_workload)
    assert {:ok, b2} = SDLC.run_cycle(b_workload)
    assert a2.settlement == {:settled, :amendment_proposed}
    assert b2.settlement == {:settled, :amendment_proposed}

    assert_receive {:algedonic, _, %{child_id: "sdlc/escalates-a", kind: :amendment_proposal}},
                   2_000

    assert_receive {:algedonic, _, %{child_id: "sdlc/escalates-b", kind: :amendment_proposal}},
                   2_000

    assert :ok = NodeSupervisor.retire_node("sdlc/escalates-a")
    assert :ok = NodeSupervisor.retire_node("sdlc/escalates-b")
  end

  test "A's quota death leaves B standing, frees A's slot, and B never escalates" do
    # The automatic cadence is parked and the samples below
    # are driven one at a time (the bar (b') pattern). At the
    # old 100 ms cadence this raced itself in milder form:
    # A's subtree crosses 16 MB part-way through allocating
    # the list, the gate-closed window between violations 1
    # and 4 was ~300 ms wide, and the test polled A's metrics
    # every 50 ms inside it — under full-suite load the test
    # process could be scheduled out past the 4th sample and
    # then call metrics on a dead S3. Driving the same
    # :check_resources message the timer sends keeps the
    # measurement, the verdict, the gate, and the self-stop
    # entirely A's own; only when a sample happens is
    # synchronized. (That the timer fires at all is proven
    # by the intervention hog test at a 1 s cadence, which
    # observes no intermediate state, and by the automatic
    # measurement tests in recursive_vsm_test.exs.)
    _a_workload =
      spawn_sdlc("sdlc/doomed", scripted_feed([snap(0)]), %{memory_mb: 16}, %{
        governor_check_interval_ms: 3_600_000
      })

    b_workload = spawn_sdlc("sdlc/survivor", scripted_feed([snap(1, [item("b-1")])]))

    a_s3 = NodeSupervisor.whereis("sdlc/doomed", :s3)
    a_root = NodeSupervisor.whereis("sdlc/doomed", :root)
    test_pid = self()

    # Real budget exhaustion: A's own admitted work blows
    # A's memory envelope (a live subtree idles at ~0.05 MB,
    # so the envelope only fires when work actually spends
    # against it — the task below holds ~32 MB of heap).
    # No sample can run until allocation is done, however
    # long it takes under load.
    assert {:ok, _fat_task} =
             ChildS3.admit(a_s3, fn ->
               data = Enum.reduce(1..2_000_000, [], fn i, acc -> [i | acc] end)
               send(test_pid, :allocated)
               Process.sleep(:infinity)
               data
             end)

    assert_receive :allocated, 30_000

    # Violation 1: signal ordering between this process and
    # S3 makes the metrics call a barrier — it is answered
    # only after the sample before it ran.
    send(a_s3, :check_resources)
    a_metrics = ChildS3.metrics(a_s3)
    assert a_metrics.violations == 1
    assert a_metrics.memory_mb > 16
    assert a_metrics.gate_open == false
    assert ChildS3.admit(a_s3, fn -> :ok end) == {:error, :gate_closed}
    assert Process.alive?(a_root)

    # While A's gate is closed, B admits.
    b_s3 = NodeSupervisor.whereis("sdlc/survivor", :s3)
    assert {:ok, _task} = ChildS3.admit(b_s3, fn -> :ok end)

    assert_receive {:algedonic, _, %{child_id: "sdlc/doomed", kind: :quota_violation}}, 2_000

    # Violations 2-3: exact count, gate still closed, A
    # still standing, B untouched.
    for violation <- 2..3 do
      send(a_s3, :check_resources)
      a_metrics = ChildS3.metrics(a_s3)
      assert a_metrics.violations == violation
      assert a_metrics.memory_mb > 16
      assert a_metrics.gate_open == false
      assert Process.alive?(a_root)
      assert ChildS3.metrics(b_s3).gate_open == true
    end

    # The 4th consecutive violation: A dies by its own
    # ladder (no kill_child from anyone).
    send(a_s3, :check_resources)

    assert eventually(fn -> is_nil(NodeSupervisor.whereis("sdlc/doomed", :root)) end),
           "expected A to self-stop at the fourth violation"

    # Exactly the four driven samples were recorded —
    # polled, because the audit records are casts.
    assert eventually(fn ->
             Log.entries_between()
             |> Enum.count(fn e ->
               e["type"] == "quota_violation" and
                 e["payload"]["child_id"] == "sdlc/doomed"
             end) == 4
           end),
           "quota_violation records are not exactly the four driven samples"

    assert_receive {:algedonic, _, %{child_id: "sdlc/doomed", kind: :self_stop}}, 2_000

    # B is fully operational after A's death, and the
    # directory holds only B.
    assert {:ok, b_report} = SDLC.run_cycle(b_workload)
    assert b_report.admitted == 1
    assert [%{id: "sdlc/survivor"}] = NodeSupervisor.list_nodes()

    # No algedonic signal ever carried B's id.
    refute_received {:algedonic, _, %{child_id: "sdlc/survivor"}}

    assert :ok = NodeSupervisor.retire_node("sdlc/survivor")
  end
end
