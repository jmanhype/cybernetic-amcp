# Slate L7 stall probe, in-situ form — silent TCP listener on 5672
# (accepts, never speaks AMQP), AMQP URL configured to it, REAL
# Health.Monitor started unsupervised. Records whether the Monitor's
# first check cycle completes and whether the Monitor answers calls.
# Run with `mix run --no-start`.

{:ok, _} = Application.ensure_all_started(:amqp)
{:ok, _} = Application.ensure_all_started(:httpoison)

{:ok, listen} = :gen_tcp.listen(5672, [:binary, packet: :raw, active: false, reuseaddr: true])

acceptor =
  spawn(fn ->
    Stream.repeatedly(fn ->
      case :gen_tcp.accept(listen) do
        {:ok, _sock} -> Process.sleep(:infinity)
        _ -> :ok
      end
    end)
    |> Enum.to_list()
  end)

Application.put_env(:cybernetic, :amqp, url: "amqp://guest:guest@localhost:5672")

Process.flag(:trap_exit, true)
{:ok, pid} = Cybernetic.Health.Monitor.start_link([])
IO.puts("monitor_started=#{inspect(pid)}")

Process.sleep(12_000)
IO.puts("MONITOR_ALIVE_AFTER_12S alive=#{Process.alive?(pid)}")
IO.puts("MONITOR_QUEUE_LEN=#{inspect(Process.info(pid, :message_queue_len))}")

status =
  try do
    GenServer.call(Cybernetic.Health.Monitor, :detailed_status, 3_000)
  catch
    :exit, reason -> {:exit, reason}
  end

IO.puts("DETAILED_STATUS_CALL=#{inspect(status, limit: 8, printable_limit: 400)}")
Process.exit(acceptor, :kill)
:gen_tcp.close(listen)
IO.puts("PROBE_MONITOR_STALL_DONE")
