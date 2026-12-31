defmodule Cybernetic.Goldrush.KillControlTest do
  @moduledoc """
  UNI-j0h2 kill surface (Leg BU, 2026-12-21): the
  GoldRush-scoped kill as a standing control — the real
  `Widening.kill(Origination.scope())` path behind
  `KillControl`, with the audit preflight halt, the
  owner-token resume, and the independence terms
  (other scopes and the fleet global stop untouched).
  The rig mirrors Leg BL's proven eval setup: fence
  table owned by the test, an empty VSM Registry (so
  the origination scope stands outside the widening
  topology — its contraction verifies as not
  applicable, the recovery-cure shape), and a real
  widening ledger on a throwaway state file with a
  fixture owner token.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.KillControl
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Workloads.SDLC.SeenSet

  @fence_table :goldrush_widening_kill
  @owner_token "test-owner-token-not-a-real-secret"

  setup context do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bu-kill-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    log_pid =
      unless context[:no_log] do
        {:ok, pid} = Log.start_link(dir: Path.join(dir, "audit"))
        pid
      end

    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])

    {registry_pid, registry_started_here} =
      case Registry.start_link(keys: :unique, name: Cybernetic.VSM.Registry) do
        {:ok, pid} -> {pid, true}
        {:error, {:already_started, pid}} -> {pid, false}
      end

    # This rig runs no belief store. Declare the
    # deployment store-less, statically: the cure's
    # persisted-envelope limb reads the declaration
    # (application config), never the store process's
    # liveness — a store that should exist but is down
    # would leave every target applicable, fail closed.
    Application.put_env(:cybernetic, Widening, belief_store: :absent)

    state_path = Path.join(dir, "widening_state.json")
    {:ok, ledger_pid} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

    on_exit(fn ->
      Application.delete_env(:cybernetic, Widening)
      safe_stop(ledger_pid)
      safe_stop(log_pid)
      if registry_started_here, do: safe_stop(registry_pid)

      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, {:kill, Origination.scope()})
        :ets.delete(@fence_table, :kill_all)
        unless table_existed, do: :ets.delete(@fence_table)
      end

      File.rm_rf!(dir)
      if log_pid, do: File.rm(Log.checkpoint_path(Path.join(dir, "audit")))
    end)

    {:ok, dir: dir, state_path: state_path}
  end

  # Processes started with start_link from the test
  # process may already be dead (link semantics) when
  # on_exit runs; a stop that races that death is not
  # a failure.
  defp safe_stop(nil), do: :ok

  defp safe_stop(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    :ok
  catch
    :exit, _ -> :ok
  end

  defp entries(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp signal(id, score, cost), do: %{id: id, score: score, cost: cost}

  defp context, do: %{ceiling: 10, spent: 0, seen: SeenSet.new()}

  # ---------------------------------------------------------------
  # Kill: scope-only, global stop untouched
  # ---------------------------------------------------------------

  test "kill fences origination only — other scopes and the global stop untouched" do
    refute KillControl.killed?()

    assert {:ok, report} = KillControl.kill()
    assert report.scope == Origination.scope()
    assert report.killed == true
    # The origination scope is not a widened child:
    # there is no founding envelope to restore, and the
    # report says so instead of hiding it.
    assert report.contraction == :not_applicable
    assert report.durability == :persisted
    assert is_integer(report.kill_record_seq)

    assert KillControl.killed?()
    assert Widening.fenced?(Origination.scope())
    # No other scope fenced; no kill(:all) engaged.
    refute Widening.fenced?("some-other-child")
    assert Widening.status().kill_all == false
    assert Widening.status().killed_children == [Origination.scope()]
    assert KillControl.status() == %{
             scope: Origination.scope(),
             killed: true,
             kill_all_engaged: false
           }

    # The fleet global stop was neither engaged nor
    # needed: no global-stop record exists on the chain.
    assert entries("fleet_global_stop") == []
    assert entries("fleet_global_stop_lifted") == []

    # Origination refuses while killed, audited.
    assert {:error, :goldrush_killed} =
             Origination.originate([signal("issue-1", 0.9, 1)], context())

    # The kill is audited at both layers: the control
    # record and the ledger's own widening_killed.
    assert [control] = entries("goldrush_kill_control")
    assert control["payload"]["action"] == "kill"
    assert control["payload"]["scope"] == Origination.scope()

    assert [killed] = entries("widening_killed")
    assert killed["payload"]["scope"] == Origination.scope()
    assert killed["seq"] == report.kill_record_seq

    assert {:ok, info} = Log.verify_with_checkpoint(Log.dir())
    assert info.checkpoint_state == :current
  end

  test "kill does not require the widening worker's children or the global stop to exist" do
    # No Recursive tree, no children, no global stop
    # anywhere in this rig — the scope kill stands on
    # the widening fence alone.
    assert {:ok, _report} = KillControl.kill()
    assert KillControl.killed?()
  end

  # ---------------------------------------------------------------
  # Resume: owner token, restoration of origination
  # ---------------------------------------------------------------

  test "resume requires the owner token and restores origination" do
    assert {:ok, _} = KillControl.kill()
    assert KillControl.killed?()

    assert {:error, :unauthenticated} = KillControl.resume("wrong-token")
    assert {:error, :unauthenticated} = KillControl.resume(nil)
    assert KillControl.killed?()

    assert {:ok, report} = KillControl.resume(@owner_token)
    assert report.killed == false
    assert report.durability == :persisted
    refute KillControl.killed?()

    # Origination works again after the clear.
    assert {:ok, summary} = Origination.originate([signal("issue-1", 0.9, 1)], context())
    assert [%{decision: :would_originate}] = summary.decisions

    assert [resumed] = entries("widening_resumed")
    assert resumed["payload"]["scope"] == Origination.scope()

    control_actions =
      entries("goldrush_kill_control") |> Enum.map(& &1["payload"]["action"])

    assert control_actions == ["kill", "resume", "resume", "resume"]

    # The owner token is never written to the chain.
    all_payloads =
      Log.entries_between()
      |> Enum.map(&inspect(&1["payload"]))
      |> Enum.join("\n")

    refute String.contains?(all_payloads, @owner_token)
  end

  # ---------------------------------------------------------------
  # Durability: the kill is the ledger's persisted state
  # ---------------------------------------------------------------

  test "the kill survives a widening worker restart (persisted, not in-memory)", %{
    state_path: state_path
  } do
    assert {:ok, _} = KillControl.kill()
    assert KillControl.killed?()

    GenServer.stop(Widening)
    assert KillControl.killed?()

    {:ok, _ledger} = Widening.start_link(state_path: state_path, owner_token: @owner_token)
    assert KillControl.killed?()
    assert Widening.status().killed_children == [Origination.scope()]

    assert {:ok, _} = KillControl.resume(@owner_token)
    refute KillControl.killed?()

    # Stop the restarted ledger here: the setup's
    # on_exit only knows the first ledger's pid.
    GenServer.stop(Widening)
  end

  # ---------------------------------------------------------------
  # Fail-closed: audit unavailable halts before the fence moves
  # ---------------------------------------------------------------

  @tag :no_log
  test "audit unavailable halts kill and resume — the fence is not touched" do
    assert Process.whereis(Log) == nil
    refute KillControl.killed?()

    assert {:error, :audit_unavailable} = KillControl.kill()
    refute KillControl.killed?()
    assert Widening.status().killed_children == []

    assert {:error, :audit_unavailable} = KillControl.resume(@owner_token)
    refute KillControl.killed?()
  end

  # ---------------------------------------------------------------
  # kill_record_seq binding: this kill's record, never an
  # earlier kill's (Opus round-1 defect 1)
  # ---------------------------------------------------------------

  test "kill_record_seq binds to each kill's own record across kill cycles" do
    assert {:ok, first} = KillControl.kill()
    assert is_integer(first.kill_record_seq)
    assert {:ok, _} = KillControl.resume(@owner_token)

    assert {:ok, second} = KillControl.kill()
    assert is_integer(second.kill_record_seq)
    assert second.kill_record_seq > first.kill_record_seq

    killed_seqs =
      Log.entries_between()
      |> Enum.filter(fn entry ->
        entry["type"] == "widening_killed" and
          entry["payload"]["scope"] == Origination.scope()
      end)
      |> Enum.map(& &1["seq"])

    assert killed_seqs == [first.kill_record_seq, second.kill_record_seq]
    assert {:ok, _} = KillControl.resume(@owner_token)
  end

  test "kill_record_seq_after never names an earlier kill's record" do
    entry = fn seq, scope ->
      %{"seq" => seq, "type" => "widening_killed", "payload" => %{"scope" => scope}}
    end

    scope = Origination.scope()

    # Only an earlier kill's record exists (the live
    # chain's Leg BL shape): after a later control
    # record, the lookup reads nil — not the stale seq.
    assert KillControl.kill_record_seq_after([entry.(5, scope)], 10) == nil

    # This kill's own record, after the control seq.
    assert KillControl.kill_record_seq_after(
             [entry.(5, scope), entry.(12, scope)],
             10
           ) == 12

    # Another scope's record never counts.
    assert KillControl.kill_record_seq_after([entry.(12, "other:scope")], 10) ==
             nil

    assert KillControl.kill_record_seq_after([], 10) == nil
  end

  # The operator surface's ref (UNI-asy3 term T5,
  # wiring leg 2026-12-24): a supplied instruction_ref
  # rides into the control records of both actions;
  # an omitted one leaves the records exactly as
  # they were before the surface existed.
  test "instruction_ref rides into the control records when supplied" do
    assert {:ok, _report} = KillControl.kill(instruction_ref: "asy3-wiring-test")
    assert {:ok, _report} = KillControl.resume(@owner_token, instruction_ref: "asy3-wiring-test")

    assert [kill_record, resume_record] = entries("goldrush_kill_control")
    assert kill_record["payload"]["instruction_ref"] == "asy3-wiring-test"
    assert resume_record["payload"]["instruction_ref"] == "asy3-wiring-test"
  end

  test "control records carry no instruction_ref when none is supplied" do
    assert {:ok, _report} = KillControl.kill()
    assert {:ok, _report} = KillControl.resume(@owner_token)

    assert [kill_record, resume_record] = entries("goldrush_kill_control")
    refute Map.has_key?(kill_record["payload"], "instruction_ref")
    refute Map.has_key?(resume_record["payload"], "instruction_ref")
  end

  # A supplied-but-invalid ref is a validation
  # failure, not a detail to drop: both actions
  # refuse before any record lands and the fence
  # never moves. (Both review seats asked for this
  # over the silent drop.)
  test "a supplied but invalid instruction_ref refuses both actions before any record" do
    for bad_ref <- ["", String.duplicate("x", 129), nil, 42] do
      assert {:error, :invalid_instruction_ref} = KillControl.kill(instruction_ref: bad_ref)
      assert {:error, :invalid_instruction_ref} = KillControl.resume(@owner_token, instruction_ref: bad_ref)
    end

    assert entries("goldrush_kill_control") == []
    refute KillControl.killed?()
  end

  # ---------------------------------------------------------------
  # Recovery-debt cure (UNI-asy3 recovery-cure leg, 2026-12-24)
  #
  # The origination scope is not a widening child: its
  # contraction is verified NOT APPLICABLE by the ledger's
  # restore path, so a kill of the scope leaves no recovery
  # debt — not at kill time, not after a reconcile pass,
  # not across a restart. Before the cure, the restore's
  # permanent :child_unavailable became a persisted debt
  # whose reason mutated to reconcile_failed, which resume
  # could not retire: the fence read closed forever after
  # a fully-recorded kill + resume (live chain 20091-20103).
  # ---------------------------------------------------------------

  defp assert_eventually(fun, attempts \\ 50) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condition not met in time")

      true ->
        Process.sleep(100)
        assert_eventually(fun, attempts - 1)
    end
  end

  defp rollback_results do
    entries("widening_rollback") |> Enum.map(& &1["payload"]["result"])
  end

  # The full payloads behind rollback_results/0 — the
  # scope each rollback record discharged, not just its
  # result string.
  defp rollback_payloads do
    entries("widening_rollback") |> Enum.map(& &1["payload"])
  end

  test "kill verifies the not-applicable contraction — no recovery debt stands" do
    assert {:ok, report} = KillControl.kill()
    assert report.contraction == :not_applicable

    # The kill's own restore verified the contraction as
    # not applicable and the kill-contraction debt the
    # ledger established was discharged inside the kill:
    # no debt stands when the kill returns.
    assert Widening.status().recoveries == %{}

    # The verification is on the chain, in the restore's
    # own record — one record, carrying the outcome and
    # the scope it discharged.
    assert rollback_results() == ["{:ok, :not_applicable}"]
    assert [%{"child_id" => "goldrush:origination"}] = rollback_payloads()

    # A reconcile pass (the 1s retry cadence) finds
    # nothing to retry: no debt appears, no further
    # rollback record is written.
    Process.sleep(1_600)
    assert Widening.status().recoveries == %{}
    assert rollback_results() == ["{:ok, :not_applicable}"]

    # Resume is clean — the fence verifiably clears.
    assert {:ok, resume_report} = KillControl.resume(@owner_token)
    assert resume_report.killed == false
    refute KillControl.killed?()
    assert Widening.status().recoveries == %{}

    assert {:ok, summary} = Origination.originate([signal("issue-1", 0.9, 1)], context())
    assert [%{decision: :would_originate}] = summary.decisions
  end

  test "resume after a reconcile pass is clean, and a restart writes no new debt",
       %{state_path: state_path} do
    assert {:ok, _} = KillControl.kill()

    # Let a full reconcile cycle pass over the killed
    # scope before resuming (the live failure needed
    # exactly this gap).
    Process.sleep(1_600)
    assert Widening.status().recoveries == %{}

    assert {:ok, _} = KillControl.resume(@owner_token)
    refute KillControl.killed?()
    assert rollback_results() == ["{:ok, :not_applicable}"]

    # Restart the ledger over the same durable state:
    # nothing is owed, so the boot reconciliation writes
    # no new rollback record and no debt reappears.
    GenServer.stop(Widening)
    {:ok, ledger2} = Widening.start_link(state_path: state_path, owner_token: @owner_token)
    Process.sleep(1_600)

    assert Widening.status().recoveries == %{}
    assert rollback_results() == ["{:ok, :not_applicable}"]
    refute KillControl.killed?()

    GenServer.stop(ledger2)
  end

  test "the historical reconcile_failed debt clears through reconciliation itself",
       %{state_path: state_path} do
    # The live deployment's persisted shape (2026-12-24):
    # a reconcile_failed debt for the origination scope,
    # id widening-6200e3fd59a75b8e, no origin field, the
    # kill long since resumed (killed_children empty).
    # Written here as a fixture INPUT — the cure must
    # clear it through the ledger's normal reconciliation
    # path at boot, not by editing it away.
    GenServer.stop(Widening)

    fixture =
      Jason.encode!(%{
        "kill_all" => false,
        "killed_children" => [],
        "widenings" => %{},
        "counter" => 0,
        "generation" => 59,
        "epochs" => %{},
        "pending_kills" => [],
        "audit_outbox" => [],
        "applied_kills" => %{},
        "accepted_generations" => %{},
        "accepted_all" => nil,
        "recoveries" => %{
          Origination.scope() => %{
            "id" => "widening-6200e3fd59a75b8e",
            "widening_id" => nil,
            "reason" => "reconcile_failed",
            "generation" => 59,
            "epoch" => 0
          }
        },
        "last_widening_id" => nil
      })

    File.write!(state_path, fixture)

    {:ok, ledger2} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

    # The debt stands at boot (the fence reads closed on
    # it) and reconciliation — not a resume, not an edit —
    # retires it: the restore verifies the contraction as
    # not applicable and the debt is discharged.
    assert_eventually(fn -> Widening.status().recoveries == %{} end)
    refute KillControl.killed?()
    assert rollback_results() == ["{:ok, :not_applicable}"]
    assert [%{"child_id" => "goldrush:origination"}] = rollback_payloads()

    # And it stays cleared in the durable state itself.
    persisted = state_path |> File.read!() |> Jason.decode!()
    assert persisted["recoveries"] == %{}

    GenServer.stop(ledger2)
  end
end
