defmodule Cybernetic.Health.SilentBroker do
  @moduledoc """
  Test stub (Q-38): a TCP listener on the AMQP port that accepts
  connections and never speaks — the degraded-present broker shape
  whose handshake wait blocked AMQP.Connection.open/1 past the
  probe's 45 s window (SLATE-L78-PROBE, line 7 target B).
  """

  def start(port) do
    {:ok, listen} =
      :gen_tcp.listen(port, [:binary, packet: :raw, active: false, reuseaddr: true])

    acceptor =
      spawn(fn ->
        accept_loop(listen)
      end)

    {:ok, listen, acceptor}
  end

  def stop(listen, acceptor) do
    :gen_tcp.close(listen)
    Process.exit(acceptor, :kill)
    :ok
  end

  defp accept_loop(listen) do
    case :gen_tcp.accept(listen) do
      {:ok, _socket} ->
        # Hold the accepted socket open and never send a byte.
        accept_loop(listen)

      {:error, _} ->
        :ok
    end
  end
end

defmodule Cybernetic.Health.MonitorRabbitmqStallTest do
  @moduledoc """
  Q-38 (SLATE-L78-PROBE line 7, target B): check_rabbitmq/0 must
  survive every broker shape. An absent broker already returned
  {:error, :econnrefused}; a SILENT broker (TCP accepted, AMQP
  handshake never completed) blocked AMQP.Connection.open/1
  indefinitely and wedged the Monitor inside its first check
  cycle — no cycle completed, last_check never advanced,
  detailed_status went unanswered. The fix runs the connection
  attempt in a spawned, monitored process under a bounded wait
  (mechanism-matched to a BLOCK, per the Q-26 pattern) and
  returns :unhealthy on expiry.

  The pristine-tree reproduction (real Monitor, silent listener:
  alive after 12 s but detailed_status call timed out at 3 s) was
  executed on 6279a25 before the fix with the probe's own script
  (q38-probe-evidence/probe_monitor_stall.exs); the first test
  below is its regression form.
  """
  use ExUnit.Case, async: false
  @moduletag :requires_free_amqp_port

  alias Cybernetic.Health.{Monitor, SilentBroker}

  @amqp_port 5672
  @amqp_url "amqp://guest:guest@localhost:#{@amqp_port}"

  setup do
    {:ok, _} = Application.ensure_all_started(:amqp)
    original = Application.get_env(:cybernetic, :amqp)

    on_exit(fn ->
      if original do
        Application.put_env(:cybernetic, :amqp, original)
      else
        Application.delete_env(:cybernetic, :amqp)
      end
    end)

    :ok
  end

  # Poll detailed_status until a check cycle has completed
  # (last_check set). While the Monitor is blocked inside a cycle
  # the call itself times out and detailed_status/0 returns its
  # error map — polling treats that as "not yet", exactly as the
  # Q-26 absent-subsystems suite does.
  defp await_cycle(deadline_ms) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_await_cycle(deadline)
  end

  defp do_await_cycle(deadline) do
    detailed = Monitor.detailed_status()

    cond do
      is_map(detailed[:components]) and detailed.last_check != nil ->
        detailed

      System.monotonic_time(:millisecond) > deadline ->
        raise "Monitor cycle did not complete in time; last detailed_status: #{inspect(detailed)}"

      true ->
        Process.sleep(250)
        do_await_cycle(deadline)
    end
  end

  defp start_monitor! do
    {:ok, pid} = Monitor.start_link([])

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
    end)

    pid
  end

  test "silent broker: the cycle completes, rabbitmq is :unhealthy, the Monitor stays responsive" do
    {:ok, listen, acceptor} = SilentBroker.start(@amqp_port)
    on_exit(fn -> SilentBroker.stop(listen, acceptor) end)

    Application.put_env(:cybernetic, :amqp, url: @amqp_url)
    monitor = start_monitor!()

    # Fixed shape: first check at ~1 s, the bounded open expires at
    # 5 s, the cycle completes shortly after. 30 s is a generous
    # deadline; on pristine code no cycle EVER completes.
    detailed = await_cycle(30_000)

    assert detailed.components.rabbitmq == :unhealthy
    assert Process.alive?(monitor)

    # The Monitor answers calls after the stalled check — the
    # in-situ probe's detailed_status timeout is gone.
    assert %{components: %{rabbitmq: :unhealthy}} = Monitor.detailed_status()
  end

  test "absent broker: rabbitmq is :unhealthy and the cycle completes" do
    assert :gen_tcp.connect(~c"localhost", @amqp_port, [], 500) ==
             {:error, :econnrefused}

    Application.put_env(:cybernetic, :amqp, url: @amqp_url)
    monitor = start_monitor!()

    detailed = await_cycle(30_000)

    assert detailed.components.rabbitmq == :unhealthy
    assert Process.alive?(monitor)
  end

  test "no AMQP URL configured: rabbitmq is :unhealthy without any connection attempt" do
    Application.put_env(:cybernetic, :amqp, enabled: false)
    monitor = start_monitor!()

    detailed = await_cycle(30_000)

    assert detailed.components.rabbitmq == :unhealthy
    assert Process.alive?(monitor)
  end
end
