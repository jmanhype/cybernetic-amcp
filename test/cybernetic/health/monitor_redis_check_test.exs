defmodule Cybernetic.Health.FakeRedis do
  @moduledoc """
  Test stub (Q-26, bar B5): a minimal fake RESP listener on port
  6379. It records every command it receives (reported to the test
  process as {:redis_command, conn_id, args}) and answers according
  to its mode:

    * `:pong`   — PING gets +PONG, AUTH gets +OK.
    * `:noauth` — on the first connection PING gets -NOAUTH (a
      requirepass server facing a passwordless client); later
      connections behave like `:pong`.
    * `:silent` — accepts and records, but never replies.
  """

  def start(mode, test_pid) do
    {:ok, listen} =
      :gen_tcp.listen(6379, [:binary, packet: :raw, active: false, reuseaddr: true])

    acceptor = spawn_link(fn -> accept_loop(listen, mode, test_pid, 0) end)
    {:ok, listen, acceptor}
  end

  def stop(listen, acceptor) do
    :gen_tcp.close(listen)
    Process.exit(acceptor, :kill)
    :ok
  end

  defp accept_loop(listen, mode, test_pid, conn_id) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        next = conn_id + 1
        spawn_link(fn -> serve(socket, mode, test_pid, next, "") end)
        accept_loop(listen, mode, test_pid, next)

      {:error, _} ->
        :ok
    end
  end

  defp serve(socket, mode, test_pid, conn_id, buffer) do
    case :gen_tcp.recv(socket, 0, 30_000) do
      {:ok, data} ->
        {commands, rest} = parse_commands(buffer <> data)

        Enum.each(commands, fn args ->
          send(test_pid, {:redis_command, conn_id, args})
          reply(socket, mode, conn_id, args)
        end)

        serve(socket, mode, test_pid, conn_id, rest)

      {:error, _} ->
        :gen_tcp.close(socket)
    end
  end

  defp reply(_socket, :silent, _conn_id, _args), do: :ok

  defp reply(socket, mode, conn_id, args) do
    response =
      case Enum.map(args, &String.upcase/1) do
        ["PING"] ->
          if mode == :noauth and conn_id == 1,
            do: "-NOAUTH Authentication required.\r\n",
            else: "+PONG\r\n"

        ["AUTH" | _] ->
          "+OK\r\n"

        _ ->
          "+OK\r\n"
      end

    :gen_tcp.send(socket, response)
  end

  # Minimal RESP array parser: returns {commands, leftover_buffer}.
  defp parse_commands(buffer), do: parse_commands(buffer, [])

  defp parse_commands(buffer, acc) do
    case parse_array(buffer) do
      {:ok, args, rest} -> parse_commands(rest, [args | acc])
      :incomplete -> {Enum.reverse(acc), buffer}
    end
  end

  defp parse_array(<<"*", rest::binary>>) do
    with {:ok, n, rest} <- parse_line(rest),
         {:ok, args, rest} <- parse_bulks(rest, n, []) do
      {:ok, args, rest}
    else
      _ -> :incomplete
    end
  end

  defp parse_array(_other), do: :incomplete

  defp parse_line(bin) do
    case :binary.split(bin, "\r\n") do
      [line, rest] -> {:ok, String.to_integer(line), rest}
      _incomplete -> :incomplete
    end
  end

  defp parse_bulks(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp parse_bulks(<<"$", rest::binary>>, n, acc) when n > 0 do
    with {:ok, len, rest} <- parse_line(rest),
         <<arg::binary-size(len), "\r\n", rest2::binary>> <- rest do
      parse_bulks(rest2, n - 1, [arg | acc])
    else
      _ -> :incomplete
    end
  end

  defp parse_bulks(_other, _n, _acc), do: :incomplete
end

defmodule Cybernetic.Health.MonitorRedisCheckTest do
  @moduledoc """
  Q-26 bar B5 (design Q26-DESIGN-V2 §3.3): the Redis check's
  :healthy is unreachable without a PING — in BOTH branches. The
  password branch in particular returned :healthy after start_link
  alone on the pristine tree, with no command ever issued.
  """
  use ExUnit.Case, async: false
  @moduletag :requires_free_redis_port

  alias Cybernetic.Health.{FakeRedis, Monitor}

  @test_redis_password "q40-test-only-redis-password"

  # Q-40: the Monitor password branch reads only configured env
  # (REDIS_URL userinfo, else REDIS_PASSWORD). Tests set/delete both
  # vars deterministically and restore the prior values on exit.
  defp with_redis_env(redis_url, redis_password) do
    saved = {System.get_env("REDIS_URL"), System.get_env("REDIS_PASSWORD")}
    set_or_delete("REDIS_URL", redis_url)
    set_or_delete("REDIS_PASSWORD", redis_password)

    on_exit(fn ->
      {url, password} = saved
      set_or_delete("REDIS_URL", url)
      set_or_delete("REDIS_PASSWORD", password)
    end)

    :ok
  end

  defp set_or_delete(name, nil), do: System.delete_env(name)
  defp set_or_delete(name, value), do: System.put_env(name, value)

  defp start_monitor! do
    start_supervised!(Supervisor.child_spec({Monitor, []}, restart: :temporary))
  end

  defp await_redis_value(expected, deadline_ms \\ 30_000) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_await_redis(expected, deadline)
  end

  defp do_await_redis(expected, deadline) do
    detailed = Monitor.detailed_status()

    cond do
      is_map(detailed[:components]) and detailed.components[:redis] == expected ->
        detailed

      System.monotonic_time(:millisecond) > deadline ->
        raise "redis check did not reach #{inspect(expected)}; last: #{inspect(detailed)}"

      true ->
        Process.sleep(250)
        do_await_redis(expected, deadline)
    end
  end

  defp collect_commands(acc \\ []) do
    receive do
      {:redis_command, conn_id, args} -> collect_commands([{conn_id, args} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "B5: no-password branch — :healthy only after the listener receives a PING" do
    {:ok, listen, acceptor} = FakeRedis.start(:pong, self())
    on_exit(fn -> FakeRedis.stop(listen, acceptor) end)

    monitor = start_monitor!()
    detailed = await_redis_value(:healthy)

    assert detailed.components.redis == :healthy
    commands = collect_commands()

    assert Enum.any?(commands, fn {_conn, args} ->
             Enum.map(args, &String.upcase/1) == ["PING"]
           end)

    assert Process.alive?(monitor)
  end

  test "B5: password branch — :healthy only after AUTH then PING on the authed connection" do
    with_redis_env(nil, @test_redis_password)
    {:ok, listen, acceptor} = FakeRedis.start(:noauth, self())
    on_exit(fn -> FakeRedis.stop(listen, acceptor) end)

    monitor = start_monitor!()
    detailed = await_redis_value(:healthy)

    assert detailed.components.redis == :healthy
    commands = collect_commands()

    authed_conn =
      Enum.find_value(commands, fn {conn_id, args} ->
        if hd(Enum.map(args, &String.upcase/1)) == "AUTH", do: conn_id
      end)

    assert authed_conn != nil,
           "expected an AUTH attempt (password branch); commands: #{inspect(commands)}"

    # The PING that earned :healthy went over the authed connection.
    assert Enum.any?(commands, fn {conn_id, args} ->
             conn_id == authed_conn and Enum.map(args, &String.upcase/1) == ["PING"]
           end),
           "expected a PING on the authed connection #{authed_conn}; commands: #{inspect(commands)}"

    assert Process.alive?(monitor)
  end

  test "Q-40: REDIS_URL userinfo supplies the password branch credential" do
    with_redis_env("redis://default:#{@test_redis_password}@localhost:6379", nil)
    {:ok, listen, acceptor} = FakeRedis.start(:noauth, self())
    on_exit(fn -> FakeRedis.stop(listen, acceptor) end)

    monitor = start_monitor!()
    detailed = await_redis_value(:healthy)

    assert detailed.components.redis == :healthy
    commands = collect_commands()

    assert Enum.any?(commands, fn {_conn, args} ->
             hd(Enum.map(args, &String.upcase/1)) == "AUTH"
           end)

    assert Process.alive?(monitor)
  end

  test "Q-40: no configured password — password branch skipped, no AUTH, :unhealthy" do
    with_redis_env(nil, nil)
    {:ok, listen, acceptor} = FakeRedis.start(:noauth, self())
    on_exit(fn -> FakeRedis.stop(listen, acceptor) end)

    monitor = start_monitor!()
    detailed = await_redis_value(:unhealthy)

    assert detailed.components.redis == :unhealthy
    commands = collect_commands()

    refute Enum.any?(commands, fn {_conn, args} ->
             hd(Enum.map(args, &String.upcase/1)) == "AUTH"
           end),
           "expected no AUTH attempt without a configured password; commands: #{inspect(commands)}"

    assert Process.alive?(monitor)
  end

  test "B5: listener accepts but never answers PING — :unhealthy, Monitor alive, cycle bounded" do
    {:ok, listen, acceptor} = FakeRedis.start(:silent, self())
    on_exit(fn -> FakeRedis.stop(listen, acceptor) end)

    monitor = start_monitor!()
    started = System.monotonic_time(:millisecond)
    detailed = await_redis_value(:unhealthy, 45_000)
    elapsed = System.monotonic_time(:millisecond) - started

    assert detailed.components.redis == :unhealthy
    # No :infinity stop can hang the cycle: two branch attempts, each
    # bounded by Redix's own timeouts (~5 s), plus the rest of the
    # cycle — far inside this bound.
    assert elapsed < 40_000
    assert Process.alive?(monitor)
  end

  test "B5: dead Redis (nothing listening) — :unhealthy, Monitor alive" do
    monitor = start_monitor!()
    detailed = await_redis_value(:unhealthy)

    assert detailed.components.redis == :unhealthy
    assert Process.alive?(monitor)
  end
end
