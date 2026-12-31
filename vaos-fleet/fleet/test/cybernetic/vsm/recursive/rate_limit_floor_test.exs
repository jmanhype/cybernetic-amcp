defmodule Cybernetic.VSM.Recursive.RateLimitFloorAmendmentTest do
  @moduledoc """
  The ratchet floor, amendment half: no amendment path —
  parent bargain, self-amendment, tightening (all share
  ChildS5's `validate_amendment/1`) — may set a child's
  `rate_limit` below the floor of 10.

  The bound the floor defends against is the Dec-7
  incident: forecast-driven amendments halved the sandbox
  node's `rate_limit` 100 -> 3 in five auto-adoptions,
  sizing the bound to average predicted demand while the
  SDLC workload admits each cycle's items in a single
  sub-second burst against ChildS3's 1-second valve
  window — so every item past the third was refused
  `{:error, :rate_limited}`, deterministically, forever
  (Step 5 persistence restored the 3 verbatim each run).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "rate_limit_floor_amendment_test_#{suffix}")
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

    start_supervised!(Supervisor)
    :ok
  end

  defp entries_for(type, child_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["child_id"] == child_id
    end)
  end

  defp envelope_of(child_id) do
    child_id |> Supervisor.whereis(:s5) |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  defp s3_bounds(child_id) do
    child_id |> Supervisor.whereis(:s3) |> ChildS3.metrics() |> Map.fetch!(:bounds)
  end

  test "(a) the parent path refuses a rate_limit below the floor; the bound stands, the refusal is recorded" do
    assert {:ok, _pid, "floor-a"} =
             Supervisor.spawn_child(%{purpose: "floor", id: "floor-a"}, %{rate_limit: 100})

    assert {:error, :amendment_refused, :below_rate_limit_floor} =
             Supervisor.scale_child("floor-a", %{rate_limit: 5})

    # The envelope is unchanged, in S5 and in force in S3.
    assert envelope_of("floor-a").rate_limit == 100
    assert s3_bounds("floor-a").rate_limit == 100

    # The refusal is in the record, with the ask it refused.
    assert [refusal] = entries_for(:amendment_refused, "floor-a")
    assert refusal["payload"]["reason"] == "below_rate_limit_floor"
    assert refusal["payload"]["proposed"]["rate_limit"] == 5
    assert entries_for(:amendment_adopted, "floor-a") == []

    assert :ok = Supervisor.kill_child("floor-a")
  end

  test "(a) the self-amendment path refuses a rate_limit below the floor the same way" do
    assert {:ok, _pid, "floor-b"} =
             Supervisor.spawn_child(%{purpose: "floor", id: "floor-b"}, %{rate_limit: 100})

    # A tightening ask (100 -> 3) that the cohesion frame
    # would otherwise allow: the floor is what refuses it.
    assert {:error, :amendment_refused, :below_rate_limit_floor} =
             Supervisor.self_scale_child("floor-b", %{rate_limit: 3})

    assert envelope_of("floor-b").rate_limit == 100
    assert s3_bounds("floor-b").rate_limit == 100

    assert [refusal] = entries_for(:amendment_refused, "floor-b")
    assert refusal["payload"]["reason"] == "below_rate_limit_floor"
    assert entries_for(:self_amendment_adopted, "floor-b") == []

    assert :ok = Supervisor.kill_child("floor-b")
  end

  test "(b) amendments at or above the floor adopt normally, in force; one below is refused again" do
    assert {:ok, _pid, "floor-c"} =
             Supervisor.spawn_child(%{purpose: "floor", id: "floor-c"}, %{rate_limit: 100})

    assert {:ok, envelope} = Supervisor.scale_child("floor-c", %{rate_limit: 25})
    assert envelope.rate_limit == 25
    assert s3_bounds("floor-c").rate_limit == 25

    # The floor itself is adoptable — the refusal is
    # strictly below it.
    assert {:ok, envelope} = Supervisor.scale_child("floor-c", %{rate_limit: 10})
    assert envelope.rate_limit == 10
    assert s3_bounds("floor-c").rate_limit == 10

    assert {:error, :amendment_refused, :below_rate_limit_floor} =
             Supervisor.scale_child("floor-c", %{rate_limit: 9})

    assert envelope_of("floor-c").rate_limit == 10

    assert :ok = Supervisor.kill_child("floor-c")
  end
end

defmodule Cybernetic.VSM.Recursive.RateLimitFloorRestoreTest.Workload do
  @moduledoc "A contract-only workload for ratchet-floor restore tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Recursive.RateLimitFloorRestoreTest do
  @moduledoc """
  The ratchet floor, restore half: a persisted envelope
  whose `rate_limit` sits below the floor is raised TO the
  floor at restore — recorded as
  `:envelope_bound_raised_to_floor`, never silent — and
  every other field restores exactly as recorded. This is
  the reset for the sandbox node's frozen bound of 3: no
  hand-edit of live data; the heal happens through the
  machinery, on the record, at the next start.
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
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor

  alias Cybernetic.VSM.Recursive.RateLimitFloorRestoreTest.Workload

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "rate_limit_floor_restore_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    clock = fn ->
      DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
    end

    start_supervised!({Log, dir: dir, name: Log, clock: clock})
    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({BeliefSet, node_id: "ratchet-floor-test"})
    start_supervised!({Intervention, clock: clock})
    :ok
  end

  # -- Helpers (the continuity suite's shapes) --------------

  defp spawn_direct_node(node_id, opts \\ []) do
    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: Workload,
      purpose: "ratchet floor test node #{node_id}",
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

  defp node_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and
        (e["payload"]["child_id"] == node_id or e["payload"]["node_id"] == node_id)
    end)
  end

  defp wait_until(fun, attempts \\ 60)
  defp wait_until(_fun, 0), do: :timeout

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(100)
      wait_until(fun, attempts - 1)
    end
  end

  defp crash_node(node_id) do
    root = NodeSupervisor.whereis(node_id, :root)
    assert is_pid(root)
    Process.exit(root, :kill)
    assert :ok = wait_until(fn -> NodeSupervisor.whereis(node_id, :root) == nil end)
    assert :ok = wait_until(fn -> s3(node_id) == nil end)
    assert :ok = wait_until(fn -> Lifecycle.child_state(node_id) == :unknown end)
  end

  test "(c) a persisted bound below the floor heals to the floor at restore, on the record, and the burst fits" do
    node_id = "floor/heal"
    budgets = %{workers: 10, rate_limit: 100, memory_mb: 256}
    _config = spawn_direct_node(node_id, s3_budgets: budgets)
    assert envelope_of(node_id).rate_limit == 100

    # The frozen record, in the shape the Dec-7 ratchet
    # left the sandbox in: a lawful envelope in every
    # field but the collapsed rate_limit.
    :ok =
      Beliefs.put_ns(node_id, "s5:envelope", %{
        workers: 10,
        rate_limit: 3,
        memory_mb: 256
      })

    crash_node(node_id)
    _config = spawn_direct_node(node_id, s3_budgets: budgets)

    # Raised to the floor, in S5 and in the valve alike.
    assert envelope_of(node_id).rate_limit == 10
    assert ChildS3.metrics(s3(node_id)).bounds.rate_limit == 10

    # The raise is its own record, ahead of the restore
    # record that carries the envelope actually in force.
    assert [raise] = node_entries(:envelope_bound_raised_to_floor, node_id)
    assert raise["payload"]["field"] == "rate_limit"
    assert raise["payload"]["from"] == 3
    assert raise["payload"]["to"] == 10

    assert [restored] = node_entries(:envelope_restored, node_id)
    assert restored["payload"]["envelope"]["rate_limit"] == 10
    assert restored["payload"]["envelope"]["workers"] == 10
    assert restored["payload"]["founding_envelope"]["rate_limit"] == 100

    # Restore never writes: the stored record still holds
    # the pre-heal bound; adoptions remain the only writes.
    assert {:ok, %{rate_limit: 3}} = Beliefs.read_ns(node_id, "s5:envelope")

    # The healed node admits the burst that starved at 3:
    # seven back-to-back admissions, none rate-limited.
    for _ <- 1..7 do
      assert {:ok, _task} = ChildS3.admit(s3(node_id), fn -> :ok end)
    end

    assert :ok = NodeSupervisor.retire_node(node_id)
  end

  test "(d) a persisted bound above the floor restores verbatim, with no raise record" do
    node_id = "floor/verbatim"
    budgets = %{workers: 10, rate_limit: 100, memory_mb: 256}
    _config = spawn_direct_node(node_id, s3_budgets: budgets)

    :ok =
      Beliefs.put_ns(node_id, "s5:envelope", %{
        workers: 10,
        rate_limit: 25,
        memory_mb: 256
      })

    crash_node(node_id)
    _config = spawn_direct_node(node_id, s3_budgets: budgets)

    assert envelope_of(node_id).rate_limit == 25
    assert ChildS3.metrics(s3(node_id)).bounds.rate_limit == 25

    assert [restored] = node_entries(:envelope_restored, node_id)
    assert restored["payload"]["envelope"]["rate_limit"] == 25
    assert node_entries(:envelope_bound_raised_to_floor, node_id) == []

    assert :ok = NodeSupervisor.retire_node(node_id)
  end
end
