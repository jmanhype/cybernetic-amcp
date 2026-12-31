defmodule Cybernetic.Workloads.SDLCDrainTest.BlockingWorker do
  @moduledoc false

  # A scripted `:triage` worker that occupies its ChildS3
  # slot until the test releases it: it announces itself
  # (pid + item) to the pid in `target.notify`, then blocks
  # on `:release`. This is the slow worker the drain rule
  # exists for — work that legitimately runs far past the
  # seconds a real triage takes.
  @behaviour Cybernetic.VSM.Node.Worker

  @impl true
  def kind, do: :triage

  @impl true
  def run(mandate, ctx) do
    if notify = ctx.config.target[:notify] do
      send(notify, {:blocking_worker_started, self(), mandate.item_id})
    end

    receive do
      :release -> :ok
    end

    {:ok, %{item_id: mandate.item_id, kind: :triage, priority: :normal}}
  end
end

defmodule Cybernetic.Workloads.SDLCDrainTest do
  @moduledoc """
  The drain rule (producing-S1 fleet wiring, companion
  fix): a cycle is done only when its admitted workers
  have actually drained. A worker that outlasts the
  drain bound fails the cycle loudly — never a silent
  pass — and a deliberate retirement refuses while work
  is in flight. The pre-fix bound was ~10 seconds and
  returned `:ok` either way, so a cycle could close (and
  its node retire) over a live coder task; the step-4.5
  re-proof's missing-belief anomaly traced to that.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate
  alias Cybernetic.Workloads.SDLCDrainTest.BlockingWorker

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/drain")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # Random-byte suffix: unique across VM invocations (a
    # leftover dir from an earlier run would be recovered
    # by the fresh log and poison its entries).
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_drain_test_#{suffix}")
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
    :ok
  end

  defp audit_entries(type, key, value) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"][key] == value
    end)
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

  defp spawn_blocked_node(node_id, drain_timeout_ms) do
    item = %{id: "issue-1", kind: :issue, number: 1, age_days: 1, labels: []}
    snapshot = %{demand: 1, quota_headroom: 0.9, items: [CycleGate.hint(item)]}

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage],
      target: %{
        repo: "test/drain",
        feed: fn -> {:ok, snapshot} end,
        workers: %{triage: BlockingWorker},
        notify: self(),
        drain_timeout_ms: drain_timeout_ms
      }
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  test "a cycle that outlasts the drain bound fails loudly; retirement refuses until the worker lands" do
    workload = spawn_blocked_node("sdlc/drain-timeout", 300)

    cycle = Task.async(fn -> SDLC.run_cycle(workload) end)
    assert_receive {:blocking_worker_started, worker_pid, "issue-1"}, 5_000

    # The worker is still blocked; the cycle must NOT
    # report success over it.
    assert {:error, :drain_timeout} = Task.await(cycle, 15_000)

    assert eventually(fn ->
             entries = audit_entries(:sdlc_cycle, "node_id", "sdlc/drain-timeout")

             length(entries) == 1 and hd(entries)["payload"]["outcome"] == "drain_timeout" and
               hd(entries)["payload"]["workers_active"] == 1 and
               hd(entries)["payload"]["gate_reasons"] == []
           end)

    # Retirement refuses the same way, with the refusal on
    # the record — the node is not torn down over live work.
    assert {:error, {:workers_in_flight, 1}} = NodeSupervisor.retire_node("sdlc/drain-timeout")

    assert eventually(fn ->
             entries = audit_entries(:node_retire_refused, "child_id", "sdlc/drain-timeout")
             length(entries) == 1 and hd(entries)["payload"]["workers_active"] == 1
           end)

    # Let the work land; only then does retirement proceed.
    send(worker_pid, :release)

    assert eventually(fn ->
             NodeSupervisor.node_metrics("sdlc/drain-timeout").workers_active == 0
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/drain-timeout")
  end

  test "a cycle waits for real drain: it returns only after the in-flight worker lands" do
    workload = spawn_blocked_node("sdlc/drain-waits", 30_000)

    cycle = Task.async(fn -> SDLC.run_cycle(workload) end)
    assert_receive {:blocking_worker_started, worker_pid, "issue-1"}, 5_000

    # Well past any triage's runtime, the cycle is still
    # open: it has not closed over the in-flight worker.
    assert nil == Task.yield(cycle, 600)

    send(worker_pid, :release)

    assert {:ok, report} = Task.await(cycle, 15_000)
    assert report.admitted == 1
    assert report.denied == 0

    assert eventually(fn ->
             entries = audit_entries(:sdlc_cycle, "node_id", "sdlc/drain-waits")
             length(entries) == 1 and not Map.has_key?(hd(entries)["payload"], "outcome")
           end)

    assert :ok = NodeSupervisor.retire_node("sdlc/drain-waits")
  end
  test "edited issue (new version) is re-offered in same boot; same version is not (poll-3 bug)" do
    {:ok, feed_agent} = Agent.start_link(fn -> "v1" end)

    feed = fn ->
      version = Agent.get(feed_agent, & &1)
      item = %{id: "issue-1", kind: :issue, number: 1, age_days: 1, labels: [], version: version}
      {:ok, %{demand: 1, quota_headroom: 0.9, items: [CycleGate.hint(item)]}}
    end

    config = %Config{
      node_id: "sdlc/seen-version",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:sdlc/seen-version",
      worker_kinds: [:triage],
      target: %{
        repo: "test/drain",
        feed: feed,
        workers: %{triage: BlockingWorker},
        notify: self(),
        drain_timeout_ms: 30_000
      }
    }

    assert {:ok, _pid, "sdlc/seen-version"} =
             NodeSupervisor.spawn_node(CycleGate.enabled(config))

    workload = NodeSupervisor.whereis("sdlc/seen-version", :workload)

    cycle = Task.async(fn -> SDLC.run_cycle(workload) end)
    assert_receive {:blocking_worker_started, pid1, "issue-1"}, 5_000
    send(pid1, :release)
    assert {:ok, %{new_items: 1}} = Task.await(cycle, 15_000)

    # Same version: not new.
    assert {:ok, %{new_items: 0}} = SDLC.run_cycle(workload)

    # Edited upstream: new version offered in same boot.
    Agent.update(feed_agent, fn _ -> "v2" end)
    cycle = Task.async(fn -> SDLC.run_cycle(workload) end)
    assert_receive {:blocking_worker_started, pid2, "issue-1"}, 5_000
    send(pid2, :release)
    assert {:ok, %{new_items: 1}} = Task.await(cycle, 15_000)

    assert :ok = NodeSupervisor.retire_node("sdlc/seen-version")
  end

  test "drain bound sized for dispatch gates; caller timeout stack above it" do
    # Measured 2026-12-13 (Z690 cache proof + poll 8): a
    # producing cycle with the base snapshot pre-warmed
    # expects ~910 s of drain (coder ~108 s + one patched
    # populate ~346 s + 15 cache hits ~27 s + container
    # runtimes), with worst-plausible variance ~1,800 s.
    # The default and cap are that bound; a target may
    # shorten, never extend.
    assert SDLC.drain_timeout_ms(%{}) == 1_800_000
    assert SDLC.drain_timeout_ms(%{drain_timeout_ms: 300}) == 300
    assert SDLC.drain_timeout_ms(%{drain_timeout_ms: 999_999_999}) == 1_800_000
    assert SDLC.drain_timeout_ms(%{drain_timeout_ms: 0}) == 1_800_000
    assert SDLC.drain_timeout_ms(%{drain_timeout_ms: "soon"}) == 1_800_000

    # Every caller above the drain waits longer than the
    # drain cap, in order: run_cycle call < Fleet cycle
    # deadline < fleet-control run_once client. A bound
    # under the drain would report a healthy producing
    # cycle as timed out while its work continues (the
    # old fleet-control client bound was 420 s).
    drain_cap = SDLC.drain_timeout_ms(%{})
    assert SDLC.run_cycle_timeout_ms() > drain_cap
    assert Cybernetic.VSM.Node.Fleet.cycle_timeout_ms() > SDLC.run_cycle_timeout_ms()

    assert Cybernetic.FleetControl.run_once_timeout_ms() >
             Cybernetic.VSM.Node.Fleet.cycle_timeout_ms() + 30_000
  end
end
