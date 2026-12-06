defmodule Cybernetic.VSM.Node.SpawnerTest.Workload do
  @moduledoc "A contract-only workload for spawner tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Node.SpawnerTest do
  @moduledoc """
  Pedram-route redesign, step 2 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §5 + §10): depth-2 spawning.

  The proving bar, mapped:
  (a) a node spawns a sub-node whose grant validates and
      whose work flows through its own ChildS3 valve and
      gates — "spawn validates, work flows, gates hold";
  (b) the §5.3 subdivision sum invariant holds under
      concurrent spawn attempts (Lifecycle serializes);
  (c) a parent cannot shrink below live sub-node
      commitments (`:subnode_commitments`) on any of the
      three envelope paths — amendment, self-amendment,
      tightening;
  (d) parent death retires orphans by cascade, each
      recorded with cause `:parent_died`, none promoted
      to root — and deliberate retirement refuses leaves
      last (`{:subnodes_live, _}`);
  (e) a depth-3 spawn answers `:max_depth_reached`;
  (f) the kill test is the existing suite, unchanged —
      depth-1 behavior across it is the bar.

  Plus the refusal vocabulary around the bar: `:not_parent`,
  `:already_exists`, `:max_subnodes_reached`,
  `{:subdivision_exceeded, dimension}`, and grant refusal
  at the sub-node's own S5.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.SpawnerTest.Workload
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor

  @moduletag timeout: 120_000

  setup do
    # Random suffix: unique_integer restarts per VM, and a
    # leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "spawner_test_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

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

    start_supervised!(RecursiveSupervisor)
    :ok
  end

  # A depth-1 parent node with room to subdivide.
  defp parent_config(overrides \\ %{}) do
    struct!(
      Config,
      Map.merge(
        %{
          node_id: "sdlc/parent",
          parent_id: "root",
          workload: Workload,
          purpose: "parent purpose",
          s3_budgets: %{workers: 10, rate_limit: 100, memory_mb: 256}
        },
        overrides
      )
    )
  end

  # A depth-2 sub-node config under `parent_id`, addressed
  # by the path-shaped id the spec requires.
  defp sub_config(parent_id, segment, overrides \\ %{}) do
    struct!(
      Config,
      Map.merge(
        %{
          node_id: parent_id <> "/" <> segment,
          parent_id: parent_id,
          workload: Workload,
          purpose: "derived purpose for " <> segment,
          s3_budgets: %{workers: 2, rate_limit: 10, memory_mb: 32}
        },
        overrides
      )
    )
  end

  defp spawn_parent!(overrides \\ %{}) do
    config = parent_config(overrides)
    assert {:ok, _pid, node_id} = NodeSupervisor.spawn_node(config)
    assert node_id == config.node_id
    config
  end

  defp eventually(fun, timeout \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(50)
        do_eventually(fun, deadline)
    end
  end

  defp audit_entries(type) do
    Log.entries_between()
    |> Enum.filter(fn e -> e["type"] == Atom.to_string(type) end)
  end

  defp audit_entry_for(type, key, value) do
    Enum.find(audit_entries(type), fn e -> e["payload"][key] == value end)
  end

  # ----------------------------------------------------------------
  # Bar (a) — spawn validates, work flows, gates hold
  # ----------------------------------------------------------------

  test "bar (a): a node spawns a sub-node; its grant validates and work flows through its own valve and gates" do
    parent = spawn_parent!()

    sub =
      sub_config(parent.node_id, "child-a", %{
        worker_kinds: [:triage],
        s3_budgets: %{workers: 4, rate_limit: 20, memory_mb: 64}
      })

    assert {:ok, _pid, sub_id} = Spawner.spawn_subnode(parent, sub)
    assert sub_id == "sdlc/parent/child-a"
    assert Lifecycle.child_state(sub_id) == :live

    # The sub-node's own S5 holds the derived grant's envelope.
    sub_s5 = RecursiveSupervisor.whereis(sub_id, :s5)
    assert ChildS5.metrics(sub_s5).envelope.workers == 4

    # Work flows through the sub-node's own ChildS3 valve.
    sub_s3 = RecursiveSupervisor.whereis(sub_id, :s3)
    test_pid = self()

    assert {:ok, _task} =
             ChildS3.admit(sub_s3, fn -> send(test_pid, :sub_work_ran) end, :triage)

    assert_receive :sub_work_ran, 2_000

    # And its gates hold: a kind outside the sub-node's own
    # allowance is denied by its own S5.
    assert {:deny, :envelope, :worker_kind} =
             ChildS3.admit(sub_s3, fn -> send(test_pid, :should_not_run) end, :coder)

    refute_receive :should_not_run, 200

    # The spawn is recorded, with both purposes side by side.
    entry = audit_entry_for(:subnode_spawned, "child_id", sub_id)
    assert entry != nil
    assert entry["payload"]["parent_id"] == parent.node_id
    assert entry["payload"]["purpose"] == sub.purpose
    assert entry["payload"]["parent_purpose"] == parent.purpose
  end

  test "bar (a): a sub-node refuses its own founding terms — grant validation is the identical ChildS5 bar" do
    parent = spawn_parent!()

    # workers 200 is past the constitutional ceiling: the
    # derived grant fails validation before any start.
    sub =
      sub_config(parent.node_id, "too-big", %{
        s3_budgets: %{workers: 200, rate_limit: 10, memory_mb: 32}
      })

    assert {:error, :grant_refused, :exceeds_ceiling} = Spawner.spawn_subnode(parent, sub)
    assert Lifecycle.child_state(sub.node_id) == :unknown
  end

  # ----------------------------------------------------------------
  # Refusal vocabulary
  # ----------------------------------------------------------------

  test "a sub addressed to another parent is refused :not_parent, and a live id collision is :already_exists" do
    parent = spawn_parent!()
    other = spawn_parent!(%{node_id: "sdlc/other", purpose: "other purpose"})

    misaddressed = sub_config(other.node_id, "child-a")
    assert {:error, :not_parent} = Spawner.spawn_subnode(parent, misaddressed)

    sub = sub_config(parent.node_id, "child-a")
    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub)
    assert {:error, :already_exists} = Spawner.spawn_subnode(parent, sub)
  end

  test "a candidate that does not fit the parent's operative envelope is refused {:subdivision_exceeded, dimension}" do
    parent = spawn_parent!(%{s3_budgets: %{workers: 6, rate_limit: 100, memory_mb: 256}})

    too_wide =
      sub_config(parent.node_id, "wide", %{
        s3_budgets: %{workers: 7, rate_limit: 10, memory_mb: 32}
      })

    assert {:error, {:subdivision_exceeded, :workers}} = Spawner.spawn_subnode(parent, too_wide)
    assert Lifecycle.child_state(too_wide.node_id) == :unknown

    # The refusal is on the record.
    assert audit_entry_for(:subnode_spawn_refused, "child_id", too_wide.node_id) != nil

    # The sum, not just the single candidate: two sub-nodes
    # whose bounds together exceed the parent are refused
    # on the second.
    first =
      sub_config(parent.node_id, "first", %{
        s3_budgets: %{workers: 4, rate_limit: 10, memory_mb: 32}
      })

    second =
      sub_config(parent.node_id, "second", %{
        s3_budgets: %{workers: 3, rate_limit: 10, memory_mb: 32}
      })

    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, first)
    assert {:error, {:subdivision_exceeded, :workers}} = Spawner.spawn_subnode(parent, second)

    fits =
      sub_config(parent.node_id, "second", %{
        s3_budgets: %{workers: 2, rate_limit: 10, memory_mb: 32}
      })

    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, fits)
  end

  test "the per-parent cap refuses the fifth sub-node with :max_subnodes_reached" do
    parent =
      spawn_parent!(%{s3_budgets: %{workers: 100, rate_limit: 1_000, memory_mb: 2_048}})

    for i <- 1..4 do
      sub =
        sub_config(parent.node_id, "sub-#{i}", %{
          s3_budgets: %{workers: 1, rate_limit: 10, memory_mb: 16}
        })

      assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub)
    end

    fifth =
      sub_config(parent.node_id, "sub-5", %{
        s3_budgets: %{workers: 1, rate_limit: 10, memory_mb: 16}
      })

    assert {:error, :max_subnodes_reached} = Spawner.spawn_subnode(parent, fifth)
  end

  # ----------------------------------------------------------------
  # Bar (b) — the subdivision sum invariant under concurrency
  # ----------------------------------------------------------------

  test "bar (b): concurrent spawn attempts cannot over-commit the parent's envelope" do
    parent = spawn_parent!()

    results =
      1..6
      |> Task.async_stream(
        fn i ->
          sub =
            sub_config(parent.node_id, "racer-#{i}", %{
              s3_budgets: %{workers: 4, rate_limit: 10, memory_mb: 32}
            })

          Spawner.spawn_subnode(parent, sub)
        end,
        max_concurrency: 6,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    successes = Enum.filter(results, &match?({:ok, _pid, _id}, &1))
    failures = Enum.reject(results, &match?({:ok, _pid, _id}, &1))

    # Two candidates of 4 workers fit the parent's 10; a
    # third would over-commit. Lifecycle serializes the
    # admission, so the invariant holds however the six
    # attempts interleave.
    assert length(successes) == 2
    assert Enum.all?(failures, &(&1 == {:error, {:subdivision_exceeded, :workers}}))

    committed =
      successes
      |> Enum.map(fn {:ok, _pid, sub_id} ->
        RecursiveSupervisor.whereis(sub_id, :s5) |> ChildS5.metrics()
      end)
      |> Enum.map(& &1.envelope.workers)
      |> Enum.sum()

    assert committed <= 10
  end

  # ----------------------------------------------------------------
  # Bar (c) — no shrink below live sub-node commitments
  # ----------------------------------------------------------------

  test "bar (c): a parent cannot shrink below live sub-node commitments on any envelope path" do
    parent = spawn_parent!()

    sub =
      sub_config(parent.node_id, "committed", %{
        s3_budgets: %{workers: 6, rate_limit: 10, memory_mb: 32}
      })

    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub)

    # The parent (amendment) path.
    assert {:error, :amendment_refused, :subnode_commitments} =
             RecursiveSupervisor.scale_child(parent.node_id, %{workers: 5})

    # The self-amendment path (§4.2(d)).
    assert {:error, :amendment_refused, :subnode_commitments} =
             RecursiveSupervisor.self_scale_child(parent.node_id, %{workers: 5})

    # The unilateral tightening path.
    parent_s5 = RecursiveSupervisor.whereis(parent.node_id, :s5)

    assert {:error, :amendment_refused, :subnode_commitments} =
             ChildS5.tighten(parent_s5, %{workers: 5})

    # Shrinking TO the commitment line is allowed — the
    # refusal is below it, not at it.
    assert {:ok, envelope} = RecursiveSupervisor.scale_child(parent.node_id, %{workers: 6})
    assert envelope.workers == 6
  end

  # ----------------------------------------------------------------
  # Bar (d) — leaves-first retirement and the orphan cascade
  # ----------------------------------------------------------------

  test "bar (d): deliberate retirement of a parent with live sub-nodes refuses; leaves retire first" do
    parent = spawn_parent!()
    sub_a = sub_config(parent.node_id, "leaf-a")
    sub_b = sub_config(parent.node_id, "leaf-b")

    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub_a)
    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub_b)

    assert {:error, {:subnodes_live, ids}} = NodeSupervisor.retire_node(parent.node_id)
    assert Enum.sort(ids) == Enum.sort([sub_a.node_id, sub_b.node_id])

    # Retire through the spawner seam: parentage is checked.
    stranger = parent_config(%{node_id: "sdlc/stranger", purpose: "stranger"})
    assert {:error, :not_parent} = Spawner.retire_subnode(stranger, sub_a.node_id)
    assert {:error, :not_found} = Spawner.retire_subnode(parent, "sdlc/parent/nope")

    assert :ok = Spawner.retire_subnode(parent, sub_a.node_id)
    assert :ok = Spawner.retire_subnode(parent, sub_b.node_id)
    assert :ok = NodeSupervisor.retire_node(parent.node_id)
  end

  test "bar (d): a parent's death retires its orphans by cascade, each recorded, none promoted to root" do
    parent = spawn_parent!()
    sub_a = sub_config(parent.node_id, "orphan-a")
    sub_b = sub_config(parent.node_id, "orphan-b")

    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub_a)
    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub_b)

    # The parent dies without any retirement request — the
    # crash path, Lifecycle's monitor.
    parent_root = RecursiveSupervisor.whereis(parent.node_id, :root)
    Process.exit(parent_root, :kill)

    for sub <- [sub_a, sub_b] do
      assert eventually(fn -> Lifecycle.child_state(sub.node_id) == :terminated end),
             "orphan #{sub.node_id} was not cascade-retired"

      assert RecursiveSupervisor.whereis(sub.node_id, :s5) == nil

      entry =
        audit_entry_for(:child_terminated_confirmed, "child_id", sub.node_id)

      assert entry != nil
      assert entry["payload"]["cause"] == "parent_died"
    end

    # No orphan became a root: the directory holds neither
    # the parent nor its sub-nodes.
    live_ids = Enum.map(RecursiveSupervisor.list_children(), & &1.id)
    refute parent.node_id in live_ids
    refute sub_a.node_id in live_ids
    refute sub_b.node_id in live_ids
  end

  # ----------------------------------------------------------------
  # Bar (e) — depth is capped at 2
  # ----------------------------------------------------------------

  test "bar (e): a depth-2 node's spawn answers :max_depth_reached" do
    parent = spawn_parent!()
    sub = sub_config(parent.node_id, "middle")
    assert {:ok, _pid, _id} = Spawner.spawn_subnode(parent, sub)

    deep = sub_config(sub.node_id, "deep")
    assert {:error, :max_depth_reached} = Spawner.spawn_subnode(sub, deep)
    assert Lifecycle.child_state(deep.node_id) == :unknown
  end
end
