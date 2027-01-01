defmodule Cybernetic.VSM.Recursive.OperatorBudgetsRestoreTest.Workload do
  @moduledoc "A contract-only workload for operator-budgets restore tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Recursive.OperatorBudgetsRestoreTest do
  @moduledoc """
  Decision 29 regression: a node spec's explicit `s3_budgets`
  must reach the valve at founding even when a recorded
  envelope stands in the node's belief namespace.

  The defect (era-4 run 53095220486): ChildS5's restore
  adopts the recorded envelope exactly and discards the
  founding envelope, and ChildS3 takes its bounds from the
  restored envelope — so Decision 28's
  `s3_budgets: %{memory_mb: 1024}` never reached the valve
  while a `memory_mb: 256` record stood (written 2026-12-07
  and carried ever since). The founding grant itself was
  correct; the restore is the hop that drops it.

  The fix: the level above's explicit budgets are plumbed
  to ChildS5 as `:operator_budgets`; at restore a recorded
  bound key in the heal's scope is raised to the operator's
  explicit value when that value is higher — never
  narrowed — and each raise is recorded as
  `:envelope_bound_raised_to_founding` ahead of
  `:envelope_restored`, the same shape as the
  ratchet-floor heal. The scope is memory_mb only:
  workers and rate_limit are adoption-governed keys whose
  recorded narrowings exact restore exists to protect
  (the floor and continuity suites pin this), while the
  recorded memory_mb is the inherited founding value, not
  an adopted narrowing. Keys the operator did not set,
  keys outside the heal's scope, and nodes without
  explicit budgets restore exactly as recorded, as before.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  alias Cybernetic.VSM.Recursive.OperatorBudgetsRestoreTest.Workload

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "operator_budgets_restore_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    clock = fn ->
      DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
    end

    start_supervised!({Log, dir: dir, name: Log, clock: clock})
    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({BeliefSet, node_id: "operator-budgets-test"})
    start_supervised!({Intervention, clock: clock})
    :ok
  end

  # -- Helpers (the continuity suite's shapes) --------------

  defp spawn_direct_node(node_id, opts \\ []) do
    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: Workload,
      purpose: "operator budgets restore test node #{node_id}",
      s3_budgets: Keyword.get(opts, :s3_budgets, %{}),
      target: %{feed: nil}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    config
  end

  defp s3(node_id), do: Supervisor.whereis(node_id, :s3)
  defp s5(node_id), do: Supervisor.whereis(node_id, :s5)

  defp envelope_of(node_id) do
    node_id |> s5() |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  defp s3_bounds(node_id) do
    node_id |> s3() |> ChildS3.metrics() |> Map.fetch!(:bounds)
  end

  defp node_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and
        (e["payload"]["child_id"] == node_id or e["payload"]["node_id"] == node_id)
    end)
  end

  test "a recorded envelope does not swallow the spec's explicit memory budget" do
    node_id = "opbudgets/raise"

    # The standing record, in the shape the fleet carries:
    # narrowed by past adoptions, memory never raised.
    :ok =
      Beliefs.put_ns(node_id, "s5:envelope", %{
        workers: 7,
        rate_limit: 25,
        memory_mb: 256,
        worker_kinds: [:triage, :reviewer, :tester, :coder]
      })

    _config = spawn_direct_node(node_id, s3_budgets: %{memory_mb: 1024})

    # The operator's explicit budget is in force — in S5's
    # envelope and in the valve's bounds alike.
    assert envelope_of(node_id).memory_mb == 1024
    assert s3_bounds(node_id).memory_mb == 1024

    # Keys the operator did not set restore exactly as
    # recorded: the heal never touches them.
    assert envelope_of(node_id).workers == 7
    assert envelope_of(node_id).rate_limit == 25
    assert s3_bounds(node_id).workers == 7

    # The raise is its own record, ahead of the restore
    # record that carries the envelope actually in force.
    assert [raise] = node_entries(:envelope_bound_raised_to_founding, node_id)
    assert raise["payload"]["field"] == "memory_mb"
    assert raise["payload"]["from"] == 256
    assert raise["payload"]["to"] == 1024
    assert raise["payload"]["source"] == "operator_budgets"

    assert [restored] = node_entries(:envelope_restored, node_id)
    assert restored["payload"]["envelope"]["memory_mb"] == 1024
    assert restored["payload"]["envelope"]["workers"] == 7

    # Restore never writes: the stored record still holds
    # the pre-heal bound; adoptions remain the only writes.
    assert {:ok, %{memory_mb: 256}} = Beliefs.read_ns(node_id, "s5:envelope")

    assert :ok = NodeSupervisor.retire_node(node_id)
  end

  test "founding budgets do not re-widen adopted narrowings on adoption-governed keys" do
    node_id = "opbudgets/scoped"

    :ok =
      Beliefs.put_ns(node_id, "s5:envelope", %{
        workers: 7,
        rate_limit: 25,
        memory_mb: 256,
        worker_kinds: [:triage, :reviewer, :tester, :coder]
      })

    _config =
      spawn_direct_node(node_id,
        s3_budgets: %{memory_mb: 1024, workers: 10, rate_limit: 100}
      )

    # In scope: the operator's memory raise takes effect.
    assert envelope_of(node_id).memory_mb == 1024
    assert s3_bounds(node_id).memory_mb == 1024

    # Out of scope: the adopted narrowings on workers and
    # rate_limit persist exactly, even though the founding
    # budgets restate the founding values for those keys.
    assert envelope_of(node_id).workers == 7
    assert envelope_of(node_id).rate_limit == 25
    assert s3_bounds(node_id).workers == 7
    assert s3_bounds(node_id).rate_limit == 25

    # Exactly one raise was recorded — memory_mb's.
    assert [raise] = node_entries(:envelope_bound_raised_to_founding, node_id)
    assert raise["payload"]["field"] == "memory_mb"

    assert :ok = NodeSupervisor.retire_node(node_id)
  end

  test "control: no recorded envelope — the founding grant stands as today" do
    node_id = "opbudgets/fresh"
    _config = spawn_direct_node(node_id, s3_budgets: %{memory_mb: 1024})

    assert envelope_of(node_id).memory_mb == 1024
    assert s3_bounds(node_id).memory_mb == 1024

    assert node_entries(:envelope_bound_raised_to_founding, node_id) == []

    assert :ok = NodeSupervisor.retire_node(node_id)
  end

  test "control: a spec without s3_budgets restores the record exactly, as today" do
    node_id = "opbudgets/plain"

    :ok =
      Beliefs.put_ns(node_id, "s5:envelope", %{
        workers: 7,
        rate_limit: 25,
        memory_mb: 256,
        worker_kinds: [:triage, :reviewer, :tester, :coder]
      })

    _config = spawn_direct_node(node_id)

    assert envelope_of(node_id).memory_mb == 256
    assert s3_bounds(node_id).memory_mb == 256
    assert envelope_of(node_id).workers == 7

    assert node_entries(:envelope_bound_raised_to_founding, node_id) == []

    assert :ok = NodeSupervisor.retire_node(node_id)
  end
end
