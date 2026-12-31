defmodule Cybernetic.Goldrush.FenceHealthTest.StubLedger do
  @moduledoc """
  A stand-in for the widening ledger that answers `:status`
  with whatever reply (or raise) the test seeds — the
  malformed-reply fixtures for the fail-closed report path.
  """
  use GenServer

  def start_link(reply), do: GenServer.start_link(__MODULE__, reply)

  @impl true
  def init(reply), do: {:ok, reply}

  @impl true
  def handle_call(:status, _from, :raise), do: raise("stub ledger boom")
  def handle_call(:status, _from, reply), do: {:reply, reply, reply}
end

defmodule Cybernetic.Goldrush.FenceHealthTest do
  @moduledoc """
  Fence-health readout (asy3 fence-health leg, 2026-12-24):
  the read-only fold over the widening ledger's published
  state (`Widening.status/1`). Fixtures are published-state
  maps in exactly the shape the ledger persists and serves;
  the live test starts a real ledger on a throwaway state
  file carrying a standing kill and reads the report through
  the ledger itself. The readout must never write: the live
  test also pins that the ledger state is byte-identical
  after a report.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Goldrush.FenceHealth
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Widening

  @scope Origination.scope()
  @historical_debt_id "widening-6200e3fd59a75b8e"
  @fence_table :goldrush_widening_kill

  defp clean_status do
    %{
      kill_all: false,
      killed_children: [],
      widenings: %{},
      last_widening_id: nil,
      generation: 172,
      epochs: %{},
      pending_kills: [],
      applied_kills: %{@scope => 171},
      accepted_generations: %{@scope => 172},
      accepted_all: nil,
      recoveries: %{},
      audit_outbox: [],
      state_file_ok: true
    }
  end

  test "clean state: every scope open, zero debts, no anomaly" do
    health = FenceHealth.from_status(clean_status())

    assert health["state"] == "ok"
    assert health["kill_all"] == false
    assert health["debts_outstanding"] == 0
    assert health["debt_anomaly"] == false

    assert [
             %{
               "scope" => @scope,
               "killed" => false,
               "fenced" => false,
               "debts_outstanding" => 0,
               "debt_ids" => []
             }
           ] = health["scopes"]

    assert health["line"] =~ "fence-health:"
    assert health["line"] =~ "#{@scope} killed=false fenced=false debts=0"
  end

  test "persisted recovery debt: scope fenced, debt counted and named, anomaly raised" do
    status =
      Map.put(clean_status(), :recoveries, %{
        @scope => %{
          "id" => @historical_debt_id,
          "child_id" => @scope,
          "reason" => "reconcile_failed",
          "origin" => "kill_contraction"
        }
      })

    health = FenceHealth.from_status(status)

    assert health["debts_outstanding"] == 1
    assert health["debt_anomaly"] == true

    assert [
             %{
               "scope" => @scope,
               "killed" => false,
               "fenced" => true,
               "debts_outstanding" => 1,
               "debt_ids" => [@historical_debt_id]
             }
           ] = health["scopes"]

    assert health["line"] =~ "debts_outstanding=1"
    assert health["line"] =~ "debt_anomaly=true"
  end

  test "killed scope shows killed and fenced; kill_all fences every scope" do
    killed = FenceHealth.from_status(Map.put(clean_status(), :killed_children, [@scope]))

    assert [
             %{"scope" => @scope, "killed" => true, "fenced" => true, "debts_outstanding" => 0}
           ] = killed["scopes"]

    # A standing kill is operator intent, not a debt anomaly.
    assert killed["debt_anomaly"] == false

    all = FenceHealth.from_status(Map.put(clean_status(), :kill_all, true))
    assert all["kill_all"] == true
    assert [%{"scope" => @scope, "killed" => true, "fenced" => true}] = all["scopes"]
  end

  test "a debt on an unlisted scope surfaces as its own row" do
    status =
      Map.put(clean_status(), :recoveries, %{
        "some:other-child" => %{"id" => "widening-debt-x", "child_id" => "some:other-child"}
      })

    health = FenceHealth.from_status(status)

    assert Enum.map(health["scopes"], & &1["scope"]) == [@scope, "some:other-child"]

    assert %{"killed" => false, "fenced" => true, "debts_outstanding" => 1, "debt_ids" => ["widening-debt-x"]} =
             Enum.find(health["scopes"], &(&1["scope"] == "some:other-child"))

    assert health["debt_anomaly"] == true
  end

  test "no ledger answering reports unavailable, never a fabricated clean bill" do
    assert {:error, :widening_unavailable} =
             FenceHealth.report(server: :fence_health_no_such_ledger)
  end

  test "live fence closed while published state says open: fenced wins (fail closed)" do
    table_existed = :ets.info(@fence_table) != :undefined
    unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])

    on_exit(fn ->
      if :ets.info(@fence_table) != :undefined do
        :ets.delete(@fence_table, {:kill, @scope})
        :ets.delete(@fence_table, :kill_all)
        unless table_existed, do: :ets.delete(@fence_table)
      end
    end)

    # Per-scope kill entry: ground truth first (the fence
    # itself reads closed), then the fold must agree even
    # though the published state says open.
    :ets.insert(@fence_table, {{:kill, @scope}, {172, 0}})
    assert Widening.fenced?(@scope) == true

    health = FenceHealth.from_status(clean_status())

    assert [
             %{"scope" => @scope, "killed" => false, "fenced" => true, "debts_outstanding" => 0}
           ] = health["scopes"]

    assert health["debt_anomaly"] == false

    # The kill_all entry fences every scope the same way.
    :ets.delete(@fence_table, {:kill, @scope})
    :ets.insert(@fence_table, {:kill_all, {172, 0}})
    assert Widening.fenced?(@scope) == true

    health = FenceHealth.from_status(clean_status())

    # killed derives from the published state (which says
    # open here); the fence read is what closes the scope.
    assert [
             %{"scope" => @scope, "killed" => false, "fenced" => true, "debts_outstanding" => 0}
           ] = health["scopes"]
  end

  test "an ill-shaped recovery record still counts as a debt (fail closed)" do
    status = Map.put(clean_status(), :recoveries, %{@scope => "not-a-recovery-map"})

    health = FenceHealth.from_status(status)

    assert [
             %{
               "scope" => @scope,
               "killed" => false,
               "fenced" => true,
               "debts_outstanding" => 1,
               "debt_ids" => []
             }
           ] = health["scopes"]

    assert health["debt_anomaly"] == true
  end

  test "malformed or raising ledger replies report unavailable, never raise" do
    alias Cybernetic.Goldrush.FenceHealthTest.StubLedger

    for reply <- [%{recoveries: "not-a-map"}, "not-a-status-map", :raise] do
      # Unlinked on purpose: the :raise case crashes the stub,
      # and that crash must not take the test process with it.
      {:ok, stub} = GenServer.start(StubLedger, reply)

      try do
        assert {:error, :widening_unavailable} = FenceHealth.report(server: stub)
      after
        if Process.alive?(stub), do: GenServer.stop(stub)
      end
    end
  end

  describe "live ledger" do
    setup do
      dir =
        Path.join(System.tmp_dir!(), "fence-health-#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)

      table_existed = :ets.info(@fence_table) != :undefined
      unless table_existed, do: :ets.new(@fence_table, [:set, :public, :named_table])

      {registry_pid, registry_started_here} =
        case Registry.start_link(keys: :unique, name: Cybernetic.VSM.Registry) do
          {:ok, pid} -> {pid, true}
          {:error, {:already_started, pid}} -> {pid, false}
        end

      on_exit(fn ->
        if registry_started_here, do: safe_stop(registry_pid)

        if :ets.info(@fence_table) != :undefined do
          :ets.delete(@fence_table, {:kill, @scope})
          :ets.delete(@fence_table, {:recovery, @scope})
          :ets.delete(@fence_table, :kill_all)
          unless table_existed, do: :ets.delete(@fence_table)
        end

        File.rm_rf!(dir)
      end)

      {:ok, dir: dir}
    end

    test "report reads the ledger's own state and writes nothing", %{dir: dir} do
      state_path = Path.join(dir, "widening_state.json")

      File.write!(
        state_path,
        Jason.encode!(%{
          "counter" => 0,
          "killed_children" => [@scope],
          "kill_all" => false,
          "generation" => 172,
          "epochs" => %{},
          "applied_kills" => %{@scope => 171},
          "accepted_generations" => %{},
          "accepted_all" => nil,
          "widenings" => %{},
          "recoveries" => %{},
          "audit_outbox" => [],
          "pending_kills" => [],
          "last_widening_id" => nil
        })
      )

      {:ok, ledger} =
        Widening.start_link(state_path: state_path, owner_token: "fence-health-test-token")

      on_exit(fn -> safe_stop(ledger) end)

      before = File.read!(state_path)

      fence_before =
        if :ets.info(@fence_table) != :undefined,
          do: @fence_table |> :ets.tab2list() |> Enum.sort()

      outbox_before = Widening.status(ledger).audit_outbox

      assert {:ok, health} = FenceHealth.report(server: ledger)

      assert [
               %{
                 "scope" => @scope,
                 "killed" => true,
                 "fenced" => true,
                 "debts_outstanding" => 0
               }
             ] = health["scopes"]

      assert health["debt_anomaly"] == false

      # Purely observational: the persisted ledger state, the
      # ETS fence contents, and the audit outbox are all
      # untouched by the read.
      assert File.read!(state_path) == before
      assert Widening.status(ledger).recoveries == %{}
      assert Widening.status(ledger).audit_outbox == outbox_before

      if fence_before do
        assert @fence_table |> :ets.tab2list() |> Enum.sort() == fence_before
      end
    end

    test "a debt seeded in the ledger's real persisted shape reads through report/1",
         %{dir: dir} do
      state_path = Path.join(dir, "widening_state.json")
      child = "some:child"

      # The seeded child's widening record stands in an
      # active status, so its contraction stays applicable
      # and reconciliation cannot discharge the debt as
      # not-applicable: the debt stands while we read it —
      # the shape the historical debt had, through the real
      # ledger, not a hand-folded map.
      File.write!(
        state_path,
        Jason.encode!(%{
          "counter" => 1,
          "killed_children" => [],
          "kill_all" => false,
          "generation" => 172,
          "epochs" => %{},
          "applied_kills" => %{},
          "accepted_generations" => %{},
          "accepted_all" => nil,
          "widenings" => %{
            "widening-seed-1" => %{"child_id" => child, "status" => "adopted", "seq" => 1}
          },
          "recoveries" => %{
            child => %{
              "id" => "widening-seed-debt",
              "child_id" => child,
              "reason" => "kill_restore_failed",
              "origin" => "kill_contraction"
            }
          },
          "audit_outbox" => [],
          "pending_kills" => [],
          "last_widening_id" => "widening-seed-1"
        })
      )

      {:ok, ledger} =
        Widening.start_link(state_path: state_path, owner_token: "fence-health-test-token")

      on_exit(fn -> safe_stop(ledger) end)

      assert {:ok, health} = FenceHealth.report(server: ledger)

      assert %{
               "scope" => ^child,
               "killed" => false,
               "fenced" => true,
               "debts_outstanding" => 1,
               "debt_ids" => ["widening-seed-debt"]
             } = Enum.find(health["scopes"], &(&1["scope"] == child))

      assert health["debts_outstanding"] == 1
      assert health["debt_anomaly"] == true
    end
  end

  defp safe_stop(pid) do
    if Process.alive?(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end
end
