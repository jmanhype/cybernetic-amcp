defmodule Cybernetic.Workloads.SDLCStandingUnreadableTest do
  @moduledoc """
  B4 wiring leg, delta cure round 2 (Opus seat basis
  2): when the belief store cannot be read at all, a
  persisted quarantine cannot be ruled out, so the
  node resumes fail-closed — quarantined, incident
  owed — with `:s1_standing_restore_failed` reason
  `:unreadable` on the audit record. Only a not-found
  read starts a node graduated. This module's setup
  deliberately does NOT start the BeliefSet: every
  belief read answers
  `{:error, :belief_store_unavailable}`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.TestSupport.CycleGate
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC

  @moduletag timeout: 120_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_standing_unreadable_test_#{suffix}")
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

    %{suffix: suffix}
  end

  defp eventually(fun, attempts \\ 60)
  defp eventually(_fun, 0), do: false

  defp eventually(fun, attempts) do
    if fun.() do
      true
    else
      Process.sleep(50)
      eventually(fun, attempts - 1)
    end
  end

  test "a node spawned against an unreadable store resumes quarantined, on the record", ctx do
    node_id = "sdlc/standing-unreadable-#{ctx.suffix}"

    snapshot = %{demand: 0, quota_headroom: 0.9, items: []}

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage],
      belief_namespace: "standing-unreadable-#{ctx.suffix}",
      target: %{repo: "test/standing", feed: fn -> {:ok, snapshot} end}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis(node_id, :workload)

    standing = SDLC.standing(workload)
    assert standing.standing == :quarantined
    assert standing.incident_owed == true

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(fn e ->
               e["type"] == "s1_standing_restore_failed" and
                 e["payload"]["node_id"] == node_id and
                 e["payload"]["restored_as"] == "quarantined" and
                 e["payload"]["reason"] == "unreadable"
             end)
           end)

    # The same dead store makes the standing persist
    # write fail too: the transition still applies and
    # answers, and the failure is itself recorded
    # (Opus observation, delta round 2 — Beliefs.put
    # answers {:error, _} rather than raising).
    assert {:ok, %{standing: :quarantined}} =
             SDLC.record_standing_event(workload, {:escape, "esc-unreadable"})

    assert eventually(fn ->
             Log.entries_between()
             |> Enum.any?(fn e ->
               e["type"] == "s1_standing_persist_failed" and
                 e["payload"]["node_id"] == node_id
             end)
           end)

    assert :ok = NodeSupervisor.retire_node(node_id)
  end
end
