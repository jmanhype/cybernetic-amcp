# Slate L7 probe — Health.Monitor.check_rabbitmq/0 and check_prometheus/0
# (Q-38 / amcp-430a). Run with `mix run --no-start`.
#
# The two check functions are private, so this probe runs, in spawned
# UNSUPERVISED (monitored, unlinked) processes:
#   (a) the underlying library calls exactly as the check bodies make them,
#   (b) verbatim replicas of the two check bodies (try/rescue ONLY, no
#       catch — copied from lib/cybernetic/health/monitor.ex at 65b5c2d),
# with the subsystem absent. A caller that exits reports its exact exit
# reason via the monitor DOWN message; a caller that returns reports
# its value. Hung-target cases run against silent TCP listeners with a
# bounded observation window.

{:ok, _} = Application.ensure_all_started(:amqp)
{:ok, _} = Application.ensure_all_started(:httpoison)
IO.puts("amqp_started=#{:amqp in (Application.started_applications() |> Enum.map(&elem(&1, 0)))}")
IO.puts("hackney_started=#{:hackney in (Application.started_applications() |> Enum.map(&elem(&1, 0)))}")
IO.puts("broker_listening_5672=#{match?({:ok, _}, :gen_tcp.connect(~c"localhost", 5672, [], 500))}")
IO.puts("prom_listening_9090=#{match?({:ok, _}, :gen_tcp.connect(~c"localhost", 9090, [], 500))}")

# --- verbatim replica of check_rabbitmq/0 at 65b5c2d (rescue only) ---
check_rabbitmq = fn ->
  try do
    config = Application.get_env(:cybernetic, :amqp, [])

    case config[:url] do
      url when is_binary(url) and url != "" ->
        case AMQP.Connection.open(url) do
          {:ok, conn} ->
            AMQP.Connection.close(conn)
            :healthy

          _ ->
            :unhealthy
        end

      _ ->
        :unhealthy
    end
  rescue
    _ -> :unhealthy
  end
end

# --- verbatim replica of check_prometheus/0 at 65b5c2d (rescue only) ---
check_prometheus = fn ->
  try do
    case HTTPoison.get("http://localhost:9090/-/healthy") do
      {:ok, %{status_code: 200}} -> :healthy
      _ -> :unhealthy
    end
  rescue
    _ -> :unhealthy
  end
end

run_case = fn label, fun, wait_ms ->
  {pid, ref} = spawn_monitor(fun)
  started = System.monotonic_time(:millisecond)

  receive do
    {:DOWN, ^ref, :process, ^pid, reason} ->
      elapsed = System.monotonic_time(:millisecond) - started
      IO.puts("#{label}=CALLER_EXITED_AFTER_MS=#{elapsed} REASON=#{inspect(reason, limit: 12, printable_limit: 300)}")
  after
    wait_ms ->
      IO.puts("#{label}=STILL_BLOCKED_AFTER_MS=#{wait_ms} (killing caller)")
      Process.exit(pid, :kill)
      receive do {:DOWN, ^ref, :process, ^pid, _} -> :ok after 2_000 -> :ok end
  end
end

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
      IO.puts("#{label}=CALLER_EXITED_AFTER_MS=#{elapsed} REASON=#{inspect(reason, limit: 12, printable_limit: 300)}")
  after
    wait_ms ->
      IO.puts("#{label}=STILL_BLOCKED_AFTER_MS=#{wait_ms} (killing caller)")
      Process.exit(pid, :kill)
      receive do {:DOWN, ^ref, :process, ^pid, _} -> :ok after 2_000 -> :ok end
  end
end

absent_url = "amqp://guest:guest@localhost:5672"

# A. Direct library call, broker absent (nothing on 5672)
run_value.("A_amqp_open_absent_broker", fn -> AMQP.Connection.open(absent_url) end, 30_000)

# B. Replica check_rabbitmq, URL configured, broker absent
Application.put_env(:cybernetic, :amqp, url: absent_url)
run_value.("B_check_rabbitmq_absent_broker", check_rabbitmq, 30_000)

# C. Replica check_rabbitmq, no URL configured (shipped test-env shape)
Application.put_env(:cybernetic, :amqp, enabled: false)
run_value.("C_check_rabbitmq_no_url", check_rabbitmq, 10_000)

# D. Direct library call, Prometheus absent (nothing on 9090)
run_value.("D_httpoison_get_absent_prometheus", fn -> HTTPoison.get("http://localhost:9090/-/healthy") end, 30_000)

# E. Replica check_prometheus, Prometheus absent
run_value.("E_check_prometheus_absent", check_prometheus, 30_000)

# F. Hung Prometheus: listener accepts on 9090 and never replies.
{:ok, listen} = :gen_tcp.listen(9090, [:binary, packet: :raw, active: false, reuseaddr: true])
acceptor = spawn(fn -> {:ok, _sock} = :gen_tcp.accept(listen); Process.sleep(:infinity) end)
run_value.("F_check_prometheus_hung_listener", check_prometheus, 45_000)
Process.exit(acceptor, :kill)
:gen_tcp.close(listen)

# G. Hung broker: listener accepts on 5672 and never speaks AMQP.
{:ok, listen2} = :gen_tcp.listen(5672, [:binary, packet: :raw, active: false, reuseaddr: true])
acceptor2 = spawn(fn -> {:ok, _sock} = :gen_tcp.accept(listen2); Process.sleep(:infinity) end)
Application.put_env(:cybernetic, :amqp, url: absent_url)
run_value.("G_check_rabbitmq_silent_listener", check_rabbitmq, 45_000)
Process.exit(acceptor2, :kill)
:gen_tcp.close(listen2)

IO.puts("PROBE_HEALTH_LIBS_DONE")
