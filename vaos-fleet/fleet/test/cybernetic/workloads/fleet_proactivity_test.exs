defmodule Cybernetic.VSM.Node.FleetProactivityTest do
  @moduledoc """
  Fleet proactivity (Phase 1, spec §§9.3, 11): the
  standing fleet's boot operations and the global stop.

  - a recorded `:fleet_global_stop` (in production only
    the authenticated socket records one; see
    Cybernetic.FleetControlTest) makes the fleet's passes
    admit nothing on any path, while the pass record
    itself still lands (the stop loses no record);
  - a recorded lift restores normal passes;
  - a boot trigger runs intake for the one event that
    woke the run and completes with
    `:fleet_intake_complete`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  @recast "example-owner/example-repo"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "fleet_proactivity_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!(RecursiveSupervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({BeliefSet, node_id: "fleet-proactivity-test"})
    :ok
  end

  defp node_config(kinds \\ [:triage, :reviewer, :tester, :coder]) do
    feed = fn ->
      {:ok,
       %{
         demand: 1,
         quota_headroom: 0.9,
         items: [
           %{
             id: "issue-3",
             kind: :issue,
             number: 3,
             title: "Unhinted",
             body: "",
             age_days: 0,
             labels: [],
             version: "v1",
             author: "example-owner"
           }
         ]
       }}
    end

    %Config{
      node_id: "sdlc/example-repo",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{@recast}",
      worker_kinds: kinds,
      target: %{repo: @recast, feed: feed}
    }
  end

  defp start_fleet(opts) do
    start_supervised!(
      {Fleet, Keyword.merge([nodes: [node_config()], interval_ms: :manual], opts)}
    )
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == Atom.to_string(type)))
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) >= deadline -> false
      true -> Process.sleep(50) && do_eventually(fun, deadline)
    end
  end

  test "a recorded stop halts every pass until a lift is recorded" do
    start_fleet([])
    {:ok, _seq} = Log.record_sync(:fleet_global_stop, %{instruction_ref: "test-ref-1"})

    report = Fleet.run_once()
    assert report.cycles == %{}
    assert [%{"global_stop" => true}] = Enum.map(entries(:fleet_pass), & &1["payload"])
    assert entries(:sdlc_cycle) == []

    Log.record(:fleet_global_stop_lifted, %{instruction_ref: "test-ref-2", scope: "fleet"})
    AuditWait.await_counts!(%{"fleet_global_stop_lifted" => 1})

    report = Fleet.run_once()
    assert %{"sdlc/example-repo" => {:ok, _}} = report.cycles
  end

  test "a boot trigger runs intake and completes" do
    body = """
    Fix the thing.

    <!-- s1-proof
    work: coder
    scope_paths: src/, tests/
    acceptance_commands: python -m pytest tests/ -q
    -->
    """

    trigger = %{
      event_name: "issues",
      payload: %{
        "action" => "opened",
        "sender" => %{"login" => "example-owner", "type" => "User"},
        "repository" => %{"full_name" => @recast},
        "issue" => %{
          "number" => 7,
          "title" => "Fix the thing",
          "body" => body,
          "created_at" => "2026-12-09T00:00:00Z",
          "updated_at" => "2026-12-09T01:00:00Z",
          "labels" => [],
          "user" => %{"login" => "example-owner"}
        }
      }
    }

    start_fleet(boot_trigger: trigger)

    assert eventually(fn -> entries(:fleet_intake_complete) != [] end)

    assert [%{"disposition" => "would_accept"}] =
             Enum.map(entries(:fleet_trigger_disposition), & &1["payload"])
  end
end
