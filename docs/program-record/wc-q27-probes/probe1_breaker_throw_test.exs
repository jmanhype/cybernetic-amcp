defmodule WCQ27.Probe1BreakerThrowTest do
  @moduledoc """
  WC Q-27 probe 1: drive the REAL AdaptiveCircuitBreaker with wrapped
  funs that throw, on pristine 638441d. Records the breaker's fate for:
  an {:error, _} throw, a non-error throw, an {:ok, _}-shaped throw,
  a plain-atom throw, and a throw on the half-open recovery path.
  Assertions are written to REPORT (via IO.inspect) rather than to pin
  expected behaviour — every test passes unless the harness itself dies;
  the printed PROBE1 lines are the evidence.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker

  @moduletag capture_log: true

  setup do
    if Process.whereis(AdaptiveCircuitBreaker.Registry) == nil do
      start_supervised!({Registry, keys: :unique, name: AdaptiveCircuitBreaker.Registry})
    end

    :ok
  end

  defp breaker_pid(name) do
    case Registry.lookup(AdaptiveCircuitBreaker.Registry, name) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp drive(label, opts, fun) do
    name = :"wc_probe_#{System.unique_integer([:positive])}"
    {:ok, pid} = AdaptiveCircuitBreaker.start_link([name: name] ++ opts)

    result =
      try do
        {:returned, AdaptiveCircuitBreaker.call(name, fun)}
      catch
        :exit, reason -> {:exit, reason}
      end

    # give a linked-death a beat to land (breaker is linked to test pid?
    # no — start_link links it; an abnormal death would kill the test.
    # Trap exits so we can observe instead of dying with it.)
    alive = breaker_pid(name) != nil and Process.alive?(breaker_pid(name))

    state =
      if alive do
        try do
          {:state, AdaptiveCircuitBreaker.get_state(name)}
        catch
          :exit, r -> {:get_state_exit, r}
        end
      else
        :dead
      end

    IO.inspect(%{label: label, call: result, breaker_alive: alive, state: state},
      label: "PROBE1"
    )

    # cleanup if it survived
    if alive, do: GenServer.stop(pid, :normal)
    :ok
  end

  test "throw behaviours" do
    Process.flag(:trap_exit, true)

    drive("throw {:error, {:network_error, :stubbed}}", [failure_threshold: 3], fn ->
      throw({:error, {:network_error, :stubbed}})
    end)

    drive("throw :hello (non-error atom)", [failure_threshold: 3], fn -> throw(:hello) end)

    drive("throw {:ok, :impostor}", [failure_threshold: 3], fn -> throw({:ok, :impostor}) end)

    drive("throw plain string", [failure_threshold: 3], fn -> throw("boom-string") end)
  end

  test "throw on half-open recovery path" do
    Process.flag(:trap_exit, true)
    name = :"wc_probe_ho_#{System.unique_integer([:positive])}"

    {:ok, _pid} =
      AdaptiveCircuitBreaker.start_link(
        name: name,
        failure_threshold: 1,
        success_threshold: 2,
        timeout_ms: 100
      )

    assert {:error, _} = AdaptiveCircuitBreaker.call(name, fn -> raise "boom" end)

    # wait for the recovery timer to half-open it
    deadline = System.monotonic_time(:millisecond) + 3_000

    wait_half_open = fn wait ->
      cond do
        AdaptiveCircuitBreaker.get_state(name).state == :half_open ->
          :ok

        System.monotonic_time(:millisecond) > deadline ->
          :timeout

        true ->
          Process.sleep(20)
          wait.(wait)
      end
    end

    ho = wait_half_open.(wait_half_open)
    IO.inspect(%{half_open_reached: ho}, label: "PROBE1-HALFOPEN-PRE")

    result =
      try do
        {:returned,
         AdaptiveCircuitBreaker.call(name, fn -> throw({:error, {:network_error, :stubbed}}) end)}
      catch
        :exit, reason -> {:exit, reason}
      end

    pid = breaker_pid(name)
    alive = pid != nil and Process.alive?(pid)

    IO.inspect(%{label: "throw in half-open", call: result, breaker_alive: alive},
      label: "PROBE1-HALFOPEN"
    )

    if alive, do: GenServer.stop(pid, :normal)
  end
end
