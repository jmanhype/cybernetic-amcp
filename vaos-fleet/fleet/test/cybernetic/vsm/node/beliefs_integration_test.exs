defmodule Cybernetic.VSM.Node.BeliefsIntegrationTest do
  @moduledoc """
  Producing-S1 build, step 2.5: beliefs at the node
  level, against the real (default-named) BeliefSet
  store the application boots in production.

  Three properties, proven end to end:

  - **Workers write what they learn.** A triage cycle
    leaves the item's classification as a belief under
    the node's own namespace.
  - **Isolation.** A second node's namespace holds none
    of the first node's beliefs — there is no inter-node
    channel; the prefix is the boundary.
  - **ChildS4 never writes, and its memory survives.**
    A direct forecast leaves the store byte-identical
    (S4 reads pull-only), while the demand history and
    calibration state the WORKLOAD persists as beliefs
    let a freshly respawned node's S4 pick up its trend
    history — and score its predecessor's pending
    prediction — instead of starting empty.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS4
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 180_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "beliefs_integration_#{suffix}")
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
    start_supervised!({BeliefSet, node_id: "beliefs-integration"})
    :ok
  end

  # retire_node returns once termination is requested;
  # the child's registered names can outlive the call by
  # a beat. Poll until the old S4 is actually gone before
  # respawning the same node identity.
  defp wait_until_gone(node_id, attempts \\ 100)

  defp wait_until_gone(_node_id, 0), do: raise("node processes did not terminate in time")

  defp wait_until_gone(node_id, attempts) do
    case NodeSupervisor.whereis(node_id, :s4) do
      nil ->
        :ok

      _pid ->
        Process.sleep(50)
        wait_until_gone(node_id, attempts - 1)
    end
  end

  defp spawn_sdlc(node_id, feed) do
    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage, :reviewer, :tester, :coder],
      target: %{repo: "test/sandbox", feed: CycleGate.feed(feed)}
    }

    assert {:ok, _pid, ^node_id} =
             NodeSupervisor.spawn_node(CycleGate.enabled(config, initialize: false))

    {config, NodeSupervisor.whereis(node_id, :workload)}
  end

  test "a triage cycle writes the classification as a belief under the node's namespace" do
    items = [%{id: "issue-1", kind: :issue, number: 1, age_days: 40, labels: []}]
    snapshot = %{demand: 1, quota_headroom: 0.9, items: items}
    {config, workload} = spawn_sdlc("sdlc/belief-writer", fn -> {:ok, snapshot} end)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    assert {:ok, belief} = Beliefs.read(config, "triage:issue-1")
    assert belief.priority == :high
    assert belief.kind == :issue

    assert :ok = NodeSupervisor.retire_node("sdlc/belief-writer")
  end

  test "two nodes: beliefs written under one namespace are invisible to the other" do
    items = [%{id: "issue-1", kind: :issue, number: 1, age_days: 40, labels: []}]
    snapshot = %{demand: 1, quota_headroom: 0.9, items: items}

    {config_a, workload_a} = spawn_sdlc("sdlc/belief-a", fn -> {:ok, snapshot} end)
    {config_b, _workload_b} = spawn_sdlc("sdlc/belief-b", fn -> {:ok, snapshot} end)

    assert {:ok, _} = SDLC.run_cycle(workload_a)

    assert {:ok, %{"triage:issue-1" => _}} = Beliefs.read_all(config_a)
    assert {:error, :not_found} = Beliefs.read(config_b, "triage:issue-1")
    assert {:ok, %{}} = Beliefs.read_all(config_b)

    assert :ok = NodeSupervisor.retire_node("sdlc/belief-a")
    assert :ok = NodeSupervisor.retire_node("sdlc/belief-b")
  end

  test "ChildS4 never writes beliefs: a direct forecast leaves the store untouched" do
    snapshot = %{demand: 3, quota_headroom: 0.9, items: []}
    {_config, _workload} = spawn_sdlc("sdlc/belief-s4", fn -> {:ok, snapshot} end)

    before_all = BeliefSet.get_all()
    before_stats = BeliefSet.stats()

    s4 = NodeSupervisor.whereis("sdlc/belief-s4", :s4)
    assert {:ok, _forecast} = ChildS4.forecast(s4)

    assert BeliefSet.get_all() == before_all
    assert BeliefSet.stats().adds == before_stats.adds

    assert :ok = NodeSupervisor.retire_node("sdlc/belief-s4")
  end

  test "restart: a respawned node's S4 recovers its demand history and calibration from beliefs" do
    {:ok, demand_agent} = Agent.start_link(fn -> 10 end)
    set_demand = fn d -> Agent.update(demand_agent, fn _ -> d end) end

    feed = fn ->
      demand = Agent.get(demand_agent, & &1)

      {:ok,
       %{
         demand: demand,
         quota_headroom: 0.9,
         items: [%{id: "issue-#{demand}", kind: :issue, number: demand, labels: []}]
       }}
    end

    {config, workload} = spawn_sdlc("sdlc/belief-restart", feed)

    # Two cycles of history: demand 10, then 14. The
    # workload persists S4's trend state as beliefs after
    # each cycle's settlement.
    assert {:ok, _} = SDLC.run_cycle(workload)
    set_demand.(14)
    assert {:ok, _} = SDLC.run_cycle(workload)

    assert {:ok, persisted} = Beliefs.read(config, "s4:state")
    assert persisted.history == [10, 14]
    assert persisted.cycle == 2
    assert persisted.pending.predicted == 18

    assert :ok = NodeSupervisor.retire_node("sdlc/belief-restart")
    wait_until_gone("sdlc/belief-restart")

    # Respawn the same node identity: every process is
    # new; only the belief store (and the audit log)
    # survive.
    {_config, workload2} = spawn_sdlc("sdlc/belief-restart", feed)
    set_demand.(21)
    assert {:ok, _} = SDLC.run_cycle(workload2)

    s4 = NodeSupervisor.whereis("sdlc/belief-restart", :s4)
    metrics = ChildS4.metrics(s4)

    # The trend history was recovered, not restarted: the
    # new S4's third cycle builds on [10, 14].
    assert metrics.history == [10, 14, 21]
    assert metrics.cycle == 3

    # And the predecessor's pending prediction was scored
    # against the demand this cycle actually observed —
    # calibration state survived the restart too.
    calibration =
      Enum.filter(Log.entries_between(), fn entry ->
        entry["type"] == "s4_calibration" and
          entry["payload"]["child_id"] == "sdlc/belief-restart" and
          entry["payload"]["cycle"] == 2
      end)

    assert [entry] = calibration
    assert entry["payload"]["predicted"] == 18
    assert entry["payload"]["actual"] == 21

    assert :ok = NodeSupervisor.retire_node("sdlc/belief-restart")
  end
end
