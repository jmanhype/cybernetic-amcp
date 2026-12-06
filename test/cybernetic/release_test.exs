defmodule Cybernetic.ReleaseFleetPassTest do
  @moduledoc """
  `Cybernetic.Release.fleet_pass/1` against a running
  fleet: it waits for the Fleet, runs the requested
  passes, and returns their reports.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "release_fleet_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!(Intervention)

    feed = fn ->
      {:ok,
       %{
         demand: 1,
         quota_headroom: 0.9,
         items: [%{id: "i-1", kind: :issue, number: 1, age_days: 1, labels: []}]
       }}
    end

    config = %Config{
      node_id: "sdlc/release-pass",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:release-pass",
      target: %{repo: "test/release-pass", feed: feed}
    }

    start_supervised!({Fleet, nodes: [config], interval_ms: :manual})
    :ok
  end

  test "fleet_pass runs the requested passes against the running fleet" do
    assert {:ok, [first, second]} =
             Cybernetic.Release.fleet_pass(passes: 2, interval_ms: 10, wait_timeout_ms: 5_000)

    assert first.spawned == ["sdlc/release-pass"]
    assert {:ok, %{admitted: 1}} = first.cycles["sdlc/release-pass"]
    assert second.already_live == ["sdlc/release-pass"]
    assert {:ok, %{admitted: 0}} = second.cycles["sdlc/release-pass"]

    assert :ok = NodeSupervisor.retire_node("sdlc/release-pass")
  end
end

defmodule Cybernetic.ReleaseFleetDownTest do
  @moduledoc "fleet_pass with no fleet running is an honest error."
  use ExUnit.Case, async: false

  test "returns :fleet_not_running when the Fleet is not up" do
    assert {:error, :fleet_not_running} =
             Cybernetic.Release.fleet_pass(passes: 1, interval_ms: 1, wait_timeout_ms: 100)
  end
end
