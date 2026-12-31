defmodule Cybernetic.VSM.Node.StubWorkload do
  @moduledoc "A no-op workload for foundation tests (step 1 ships the contract, not a workload)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Node.NodeSupervisorTest do
  @moduledoc """
  Step 1 of the node foundation (sketch:
  docs/VSM-NODE-FOUNDATION-SKETCH.md): the spawner and config
  struct. Spawn 1 node under a caller-supplied id → inspect it
  through the registry → retire it. Plus the two refusals the
  foundation adds: invalid configs and id collisions.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.StubWorkload
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor

  @moduletag timeout: 120_000

  setup do
    dir =
      Path.join(System.tmp_dir!(), "node_test_#{:erlang.unique_integer([:positive])}")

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

  defp config(overrides \\ %{}) do
    struct!(
      Config,
      Map.merge(
        %{
          node_id: "sdlc/test-repo",
          parent_id: "root",
          workload: StubWorkload,
          purpose: "sdlc:test-repo"
        },
        overrides
      )
    )
  end

  defp eventually(fun, timeout \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    if fun.() do
      true
    else
      if System.monotonic_time(:millisecond) >= deadline do
        false
      else
        Process.sleep(50)
        do_eventually(fun, deadline)
      end
    end
  end

  test "via/2 is the standing tuple shape — Registry, {node_id, role}, no generated atoms" do
    assert NodeSupervisor.via("sdlc/test-repo", :s3) ==
             {:via, Registry, {Cybernetic.VSM.Registry, {"sdlc/test-repo", :s3}}}

    assert NodeSupervisor.via("sdlc/test-repo", :workload) ==
             {:via, Registry, {Cybernetic.VSM.Registry, {"sdlc/test-repo", :workload}}}
  end

  test "spawn 1 node end-to-end: caller-supplied id, registry resolution, listing, retire" do
    assert {:ok, pid, "sdlc/test-repo"} = NodeSupervisor.spawn_node(config())
    assert Process.alive?(pid)

    for role <- [:root, :s5, :s3] do
      assert is_pid(NodeSupervisor.whereis("sdlc/test-repo", role)),
             "expected #{inspect(role)} to resolve through the registry"
    end

    assert NodeSupervisor.whereis("sdlc/test-repo", :root) == pid

    listing = NodeSupervisor.list_nodes()
    assert [%{id: "sdlc/test-repo", purpose: "sdlc:test-repo"}] = listing

    assert :ok = NodeSupervisor.retire_node("sdlc/test-repo")

    assert eventually(fn -> is_nil(NodeSupervisor.whereis("sdlc/test-repo", :root)) end),
           "retired node's root should leave the registry"

    assert NodeSupervisor.list_nodes() == []
  end

  test "s3_budgets in the config become the node's operative bounds" do
    assert {:ok, _pid, id} =
             NodeSupervisor.spawn_node(config(%{s3_budgets: %{workers: 2}}))

    assert eventually(fn -> NodeSupervisor.node_metrics(id).worker_bound == 2 end),
           "expected the node's worker bound to be the config's 2"

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "a second spawn of a live node_id is refused, never a takeover" do
    assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(config())
    assert {:error, :already_exists} = NodeSupervisor.spawn_node(config())
    assert :ok = NodeSupervisor.retire_node("sdlc/test-repo")
  end

  test "an invalid config is refused before the spawner is touched" do
    assert {:error, {:invalid_config, :purpose_required}} =
             NodeSupervisor.spawn_node(config(%{purpose: ""}))

    assert {:error, {:invalid_config, :node_id_required}} =
             NodeSupervisor.spawn_node(config(%{node_id: ""}))

    assert NodeSupervisor.list_nodes() == []
  end

  test "retiring an unknown node is a clean not_found" do
    assert {:error, :not_found} = NodeSupervisor.retire_node("sdlc/never-existed")
  end
end
