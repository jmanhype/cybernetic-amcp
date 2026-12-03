# Slate L8 probe — ControlSupervisor's bare Service.stats() call
# (control_supervisor.ex:1199, inside build_audit_report/3).
# Run with `mix run --no-start`.
#
# Service.stats/0 is public, so this probe calls the REAL function from
# spawned UNSUPERVISED (monitored, unlinked) processes — the same caller
# shape as the ControlSupervisor (a non-trapping GenServer making a bare
# call with no try/rescue/catch around it) — under three Service states:
#   A. absent (nothing registered under the Service name)
#   B. hung (a process registered under the name that never replies)
#   C. dies mid-call (a stub GenServer under the name that raises on :stats)

alias Cybernetic.VSM.System4.Service

IO.puts("service_present=#{inspect(Process.whereis(Service))}")
IO.puts("cs_trap_exit_note=control_supervisor.ex contains no trap_exit and no try/catch around build_audit_report (static census)")

run_value = fn label, fun, wait_ms ->
  parent = self()
  wrapped = fn -> send(parent, {:probe_value, label, fun.()}) end
  {pid, ref} = spawn_monitor(wrapped)
  started = System.monotonic_time(:millisecond)

  receive do
    {:probe_value, ^label, value} ->
      elapsed = System.monotonic_time(:millisecond) - started
      receive do {:DOWN, ^ref, :process, ^pid, :normal} -> :ok after 1_000 -> :ok end
      IO.puts("#{label}=RETURNED_AFTER_MS=#{elapsed} VALUE=#{inspect(value, limit: 8, printable_limit: 300)}")

    {:DOWN, ^ref, :process, ^pid, reason} ->
      elapsed = System.monotonic_time(:millisecond) - started
      IO.puts("#{label}=CALLER_EXITED_AFTER_MS=#{elapsed} REASON=#{inspect(reason, limit: 12, printable_limit: 400)}")
  after
    wait_ms ->
      IO.puts("#{label}=STILL_BLOCKED_AFTER_MS=#{wait_ms} (killing caller)")
      Process.exit(pid, :kill)
      receive do {:DOWN, ^ref, :process, ^pid, _} -> :ok after 2_000 -> :ok end
  end
end

# A. Service absent
run_value.("A_stats_service_absent", fn -> Service.stats() end, 15_000)

# B. Service hung: sleeper registered under the Service name
sleeper = spawn(fn -> Process.sleep(:infinity) end)
true = Process.register(sleeper, Service)
run_value.("B_stats_service_hung", fn -> Service.stats() end, 20_000)
Process.exit(sleeper, :kill)

# C. Service dies mid-call: stub GenServer that raises on :stats
defmodule CrashStub do
  use GenServer
  def init(_), do: {:ok, %{}}
  def handle_call(:stats, _from, state), do: raise("simulated mid-call crash")
end

{:ok, stub} = GenServer.start(CrashStub, nil, name: Service)
run_value.("C_stats_service_crashes_mid_call", fn -> Service.stats() end, 15_000)
if Process.alive?(stub), do: Process.exit(stub, :kill)

IO.puts("PROBE_SERVICE_STATS_DONE")
