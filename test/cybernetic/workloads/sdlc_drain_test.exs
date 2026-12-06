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
  alias Cybernetic.Workloads.SDLCDrainTest.BlockingWorker

  @moduletag timeout: 120_000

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
    snapshot = %{demand: 1, quota_headroom: 0.9, items: [item]}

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

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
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
               hd(entries)["payload"]["workers_active"] == 1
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
end
