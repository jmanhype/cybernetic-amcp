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

  @moduletag timeout: 120_000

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

  defp snap(demand, items \\ []), do: %{demand: demand, quota_headroom: 0.9, items: items}

  defp item(id, kind \\ :issue), do: %{id: id, kind: kind, number: 1, age_days: 1, labels: []}

  defp spawn_sdlc(node_id, feed, budgets \\ %{}, extra \\ %{}) do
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
            target: %{repo: "test/#{node_id}", feed: feed}
          },
          extra
        )
      )

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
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
    _a_workload =
      spawn_sdlc("sdlc/doomed", scripted_feed([snap(0)]), %{memory_mb: 16}, %{
        governor_check_interval_ms: 100
      })

    b_workload = spawn_sdlc("sdlc/survivor", scripted_feed([snap(1, [item("b-1")])]))

    a_s3 = NodeSupervisor.whereis("sdlc/doomed", :s3)

    # Real budget exhaustion: A's own admitted work blows
    # A's memory envelope (a live subtree idles at ~0.05 MB,
    # so the envelope only fires when work actually spends
    # against it — the task below holds ~32 MB of heap).
    assert {:ok, _fat_task} =
             ChildS3.admit(a_s3, fn ->
               _big = Enum.reduce(1..2_000_000, [], fn i, acc -> [i | acc] end)
               Process.sleep(30_000)
             end)

    assert eventually(fn -> ChildS3.metrics(a_s3).gate_open == false end),
           "expected A's gate to close under its memory quota"

    # While A's gate is closed, B admits.
    b_s3 = NodeSupervisor.whereis("sdlc/survivor", :s3)
    assert {:ok, _task} = ChildS3.admit(b_s3, fn -> :ok end)

    assert_receive {:algedonic, _, %{child_id: "sdlc/doomed", kind: :quota_violation}}, 2_000

    # A dies by its own ladder (no kill_child from anyone).
    assert eventually(fn -> is_nil(NodeSupervisor.whereis("sdlc/doomed", :root)) end),
           "expected A to self-stop at the fourth violation"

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
