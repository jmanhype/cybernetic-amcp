defmodule Cybernetic.VSM.Recursive.ChildS4Test.Workload do
  @moduledoc "A contract-only workload: no start_link/1, so the node starts no workload process."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Recursive.ChildS4Test do
  @moduledoc """
  Step 2 of the node foundation: ChildS4 against the §6
  proving bar of docs/CHILD-SYSTEM-4-SPEC.md — scored
  forecast log (calibration beats the persistence baseline),
  homeostat liveness (every forecast has a recorded
  settlement), refusal symmetry (S3 rejects stale/foreign
  forecasts; S5 refuses a ceiling-breaking amendment), and
  the kill test (no S4 → the Q-46 behavior; S4 crashed →
  the unit restarts and admission is unchanged).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS4
  alias Cybernetic.VSM.Recursive.ChildS4Test.Workload
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor

  @moduletag timeout: 120_000

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "child_s4_test_#{suffix}")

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

  # A feed that answers snapshots in script order, repeating
  # the last one when the script runs out.
  defp scripted_feed(snapshots) do
    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fun = fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end

    fun
  end

  defp snap(demand, headroom \\ 0.9), do: %{demand: demand, quota_headroom: headroom, items: []}

  defp spawn_node(node_id, feed, budgets \\ %{}) do
    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: Workload,
      purpose: "sdlc:#{node_id}",
      s3_budgets: budgets,
      target: %{repo: "test/sandbox", feed: feed}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    node_id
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

  defp audit_entries(type, child_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["child_id"] == child_id
    end)
  end

  defp audit_count(type, child_id), do: length(audit_entries(type, child_id))

  test "node children carry an S4; a steady forecast holds and is settled" do
    id = spawn_node("sdlc/steady", scripted_feed([snap(2), snap(2)]))

    s4 = NodeSupervisor.whereis(id, :s4)
    assert is_pid(s4), "expected the node child to register an :s4"

    assert {:ok, forecast} = ChildS4.forecast(s4)
    assert forecast.recommendation == :hold
    assert forecast.predicted_demand == 2
    assert forecast.cycle == 1

    s3 = NodeSupervisor.whereis(id, :s3)
    assert {:settled, :hold} = ChildS3.settle_cycle(s3, forecast)

    assert eventually(fn -> audit_count(:s4_forecast, id) == 1 end)
    assert eventually(fn -> audit_count(:s3_settlement, id) == 1 end)

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "rising demand past the envelope recommends an amendment S5 can still refuse" do
    id = spawn_node("sdlc/rising", scripted_feed([snap(1), snap(5)]), %{workers: 3})

    s4 = NodeSupervisor.whereis(id, :s4)
    s3 = NodeSupervisor.whereis(id, :s3)

    assert {:ok, first} = ChildS4.forecast(s4)
    assert {:settled, :hold} = ChildS3.settle_cycle(s3, first)

    assert {:ok, second} = ChildS4.forecast(s4)
    assert second.recommendation == :request_amendment
    assert second.amendment == %{workers: 9}
    assert {:settled, :amendment_proposed} = ChildS3.settle_cycle(s3, second)

    # Refusal symmetry: the proposal cannot compel — an
    # amendment above the constitutional ceiling is refused.
    assert {:error, :amendment_refused, :exceeds_ceiling} =
             RecursiveSupervisor.scale_child(id, %{workers: 10_000})

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "stale and foreign forecasts are rejected, and the rejections are recorded" do
    id = spawn_node("sdlc/refused", scripted_feed([snap(2)]))

    s4 = NodeSupervisor.whereis(id, :s4)
    s3 = NodeSupervisor.whereis(id, :s3)

    assert {:ok, forecast} = ChildS4.forecast(s4)
    assert {:settled, :hold} = ChildS3.settle_cycle(s3, forecast)
    assert {:rejected, :stale_forecast} = ChildS3.settle_cycle(s3, forecast)

    foreign = %{forecast | child_id: "sdlc/someone-else", cycle: 99}
    assert {:rejected, :foreign_forecast} = ChildS3.settle_cycle(s3, foreign)

    assert eventually(fn -> audit_count(:s3_settlement_rejected, id) == 2 end)

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "calibration: the trend forecast beats the persistence baseline on an accelerating queue" do
    id = spawn_node("sdlc/accel", scripted_feed([snap(2), snap(4), snap(7)]))

    s4 = NodeSupervisor.whereis(id, :s4)
    assert {:ok, _} = ChildS4.forecast(s4)
    assert {:ok, _} = ChildS4.forecast(s4)
    assert {:ok, _} = ChildS4.forecast(s4)

    assert eventually(fn -> audit_count(:s4_calibration, id) == 2 end)

    cycle2 =
      Enum.find(audit_entries(:s4_calibration, id), fn e -> e["payload"]["cycle"] == 2 end)

    assert cycle2, "expected a calibration entry for cycle 2"
    assert cycle2["payload"]["predicted"] == 6
    assert cycle2["payload"]["actual"] == 7
    assert cycle2["payload"]["forecast_error"] < cycle2["payload"]["baseline_error"]

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "a failing feed is a recorded miss, no forecast, and admission is untouched" do
    failing = fn -> {:error, :boom} end
    id = spawn_node("sdlc/dark", failing)

    s4 = NodeSupervisor.whereis(id, :s4)
    assert {:error, :feed_unavailable} = ChildS4.forecast(s4)

    assert eventually(fn -> audit_count(:s4_feed_miss, id) == 1 end)
    assert audit_count(:s4_forecast, id) == 0

    s3 = NodeSupervisor.whereis(id, :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)

    assert :ok = NodeSupervisor.retire_node(id)
  end

  test "kill test, absent: a legacy child has no S4 and admits exactly as before" do
    assert {:ok, _pid, id} =
             RecursiveSupervisor.spawn_child(%{purpose: "legacy", policies: []})

    assert is_nil(RecursiveSupervisor.whereis(id, :s4))

    s3 = RecursiveSupervisor.whereis(id, :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)

    assert :ok = RecursiveSupervisor.kill_child(id)
  end

  test "kill test, crashed: S4 dies, the unit restarts, admission is unchanged" do
    id = spawn_node("sdlc/fragile", scripted_feed([snap(2)]))

    s4 = NodeSupervisor.whereis(id, :s4)
    s3_before = NodeSupervisor.whereis(id, :s3)
    Process.exit(s4, :kill)

    assert eventually(fn ->
             s3 = NodeSupervisor.whereis(id, :s3)
             is_pid(s3) and s3 != s3_before and Process.alive?(s3)
           end),
           "expected the one_for_all unit to restart with a fresh S3"

    s3 = NodeSupervisor.whereis(id, :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)
    assert is_pid(NodeSupervisor.whereis(id, :s4))

    assert :ok = NodeSupervisor.retire_node(id)
  end
end
