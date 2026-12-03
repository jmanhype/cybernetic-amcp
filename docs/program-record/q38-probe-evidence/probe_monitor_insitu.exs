# Slate L7 probe, in-situ form — the REAL Health.Monitor, started
# unsupervised (linked to this trapping script process, exactly like the
# Q-26 B1 reproduction), with the AMQP URL configured to an ABSENT
# broker and nothing on Prometheus's port. Records whether the Monitor
# dies across several check cycles (interval 5s) and the exact exit
# reason, or survives with its checks map readable.
# Run with `mix run --no-start`.

{:ok, _} = Application.ensure_all_started(:amqp)
{:ok, _} = Application.ensure_all_started(:httpoison)
Application.put_env(:cybernetic, :amqp, url: "amqp://guest:guest@localhost:5672")

Process.flag(:trap_exit, true)
{:ok, pid} = Cybernetic.Health.Monitor.start_link([])
IO.puts("monitor_started=#{inspect(pid)}")
started = System.monotonic_time(:millisecond)

wait = fn wait, recv_wait ->
  receive do
    {:EXIT, ^pid, reason} ->
      elapsed = System.monotonic_time(:millisecond) - started
      IO.puts("MONITOR_EXITED_AFTER_MS=#{elapsed}")
      IO.puts("EXIT_REASON=#{inspect(reason, limit: 12, printable_limit: 400)}")
      :exited
  after
    recv_wait -> :timeout
  end
end

case wait.(nil, 22_000) do
  :exited ->
    :ok

  :timeout ->
    IO.puts("MONITOR_ALIVE_AFTER_22S alive=#{Process.alive?(pid)}")

    if Process.alive?(pid) do
      status =
        try do
          Cybernetic.Health.Monitor.detailed_status()
        rescue
          e -> {:raise, e.__struct__}
        catch
          :exit, r -> {:exit, r}
        end

      IO.puts("DETAILED_STATUS=#{inspect(status, limit: 10, printable_limit: 600)}")
    end
end

IO.puts("PROBE_MONITOR_INSITU_DONE")
