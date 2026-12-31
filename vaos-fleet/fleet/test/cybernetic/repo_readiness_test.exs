defmodule Cybernetic.Repo.ReadinessTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Repo.Readiness

  defp ready_fun do
    fn
      "SELECT to_regclass" <> _, [], _t -> {:ok, %{rows: [[true, true]]}}
      "SELECT 1 FROM schema_migrations" <> _, [20_251_217_000_015], _t -> {:ok, %{rows: [[1]]}}
    end
  end

  test "ready database passes and the gate child ignores itself" do
    assert :ok = Readiness.check(query_fun: ready_fun(), timeout_ms: 1_000)
    assert :ignore = Readiness.start_link(query_fun: ready_fun(), timeout_ms: 1_000)
  end

  test "unavailable database fails typed and secret-free within the bound" do
    fun = fn _sql, _p, _t ->
      {:error, %DBConnection.ConnectionError{message: "host=db.internal user=x"}}
    end

    started = System.monotonic_time(:millisecond)

    assert {:error, {:db_not_ready, :unavailable, details}} =
             Readiness.check(query_fun: fun, timeout_ms: 600)

    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed >= 600 and elapsed < 2_000
    assert details.required_migration == 20_251_217_000_015
    assert details.timeout_ms == 600
    assert details.attempts >= 2
    refute inspect(details) =~ "db.internal"
  end

  test "pool exits and raises count as unavailable, never reported" do
    assert {:error, {:db_not_ready, :unavailable, _}} =
             Readiness.check(query_fun: fn _, _, _ -> exit(:pool_down) end, timeout_ms: 200)

    assert {:error, {:db_not_ready, :unavailable, _}} =
             Readiness.check(query_fun: fn _, _, _ -> raise "boom" end, timeout_ms: 200)
  end

  test "missing tables or missing migration version is unmigrated" do
    no_tables = fn _sql, _p, _t -> {:ok, %{rows: [[false, false]]}} end

    assert {:error, {:db_not_ready, :unmigrated, _}} =
             Readiness.check(query_fun: no_tables, timeout_ms: 200)

    no_version = fn
      "SELECT to_regclass" <> _, [], _t -> {:ok, %{rows: [[true, true]]}}
      _sql, _p, _t -> {:ok, %{rows: []}}
    end

    assert {:error, {:db_not_ready, :unmigrated, _}} =
             Readiness.check(query_fun: no_version, timeout_ms: 200)
  end

  test "a database that becomes ready inside the bound passes" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    fun = fn sql, params, t ->
      n = Agent.get_and_update(counter, &{&1, &1 + 1})
      if n < 2, do: {:error, :down}, else: ready_fun().(sql, params, t)
    end

    assert :ok = Readiness.check(query_fun: fun, timeout_ms: 5_000)
  end

  test "out-of-range bounds are refused, not clamped or disabled" do
    for bad <- [0, 99, 300_001, "30000", nil] do
      assert {:error, {:db_not_ready, :invalid_config, _}} =
               Readiness.check(query_fun: ready_fun(), timeout_ms: bad)
    end
  end

  test "gate child stops the supervisor start on a down database" do
    fun = fn _sql, _p, _t -> {:error, :down} end
    # A supervisor whose child fails init exits linked to its
    # caller; trap so the typed error term can be asserted.
    Process.flag(:trap_exit, true)

    assert {:error,
            {:shutdown, {:failed_to_start_child, Readiness, {:db_not_ready, :unavailable, _}}}} =
             Supervisor.start_link([{Readiness, query_fun: fun, timeout_ms: 200}],
               strategy: :one_for_one
             )
  end
end
