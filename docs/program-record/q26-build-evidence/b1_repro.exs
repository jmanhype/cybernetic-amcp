# Q-26 bar B1 reproduction probe — run on PRISTINE 2a5e070 (unfixed).
# Starts Cybernetic.Health.Monitor unsupervised (linked to this script
# process, exits trapped) in the minimal test environment, where
# Cybernetic.VSM.System4.Memory is absent. Records whether the Monitor
# dies and the exact exit reason.
{:ok, _} = Application.ensure_all_started(:cybernetic)

IO.puts("memory_present=#{inspect(Process.whereis(Cybernetic.VSM.System4.Memory))}")
IO.puts("service_present=#{inspect(Process.whereis(Cybernetic.VSM.System4.Service))}")
IO.puts("monitor_present_before=#{inspect(Process.whereis(Cybernetic.Health.Monitor))}")

Process.flag(:trap_exit, true)
started = System.monotonic_time(:millisecond)
{:ok, pid} = Cybernetic.Health.Monitor.start_link([])
IO.puts("monitor_started=#{inspect(pid)}")

receive do
  {:EXIT, ^pid, reason} ->
    elapsed = System.monotonic_time(:millisecond) - started
    IO.puts("MONITOR_EXITED_AFTER_MS=#{elapsed}")
    IO.puts("EXIT_REASON=#{inspect(reason)}")
after
  120_000 ->
    IO.puts("MONITOR_STILL_ALIVE_AFTER_120S alive=#{Process.alive?(pid)}")
end
