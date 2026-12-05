defmodule Cybernetic.Core.Resilience.AlertSinkTest.CaptureServer do
  @moduledoc false

  # Minimal HTTP/1.1 capture endpoint built on :gen_tcp, for the
  # alert-sink bars. In :respond mode it reads one request, reports
  # it to the test process, and replies 200. In :hang mode it accepts
  # the connection and holds it without ever replying.

  def start(test_pid, mode \\ :respond) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept_loop(listen, test_pid, mode) end)
    {:ok, port}
  end

  defp accept_loop(listen, test_pid, mode) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        spawn(fn -> handle(socket, test_pid, mode) end)
        accept_loop(listen, test_pid, mode)

      {:error, _closed} ->
        :ok
    end
  end

  defp handle(socket, test_pid, :hang) do
    send(test_pid, {:capture_connected, self()})
    # Hold the connection open without responding. The client's own
    # receive timeout (or the end of the test) ends this.
    Process.sleep(30_000)
    :gen_tcp.close(socket)
  end

  defp handle(socket, test_pid, :respond) do
    case read_request(socket, "") do
      {:ok, raw} ->
        {head, body} =
          case String.split(raw, "\r\n\r\n", parts: 2) do
            [head, body] -> {head, body}
            [head] -> {head, ""}
          end

        [request_line | _] = String.split(head, "\r\n")
        [method, path | _] = String.split(request_line, " ")
        send(test_pid, {:capture_request, %{method: method, path: path, body: body}})

        :gen_tcp.send(
          socket,
          "HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\nok"
        )

      {:error, _reason} ->
        :ok
    end

    :gen_tcp.close(socket)
  end

  defp read_request(socket, acc) do
    if complete?(acc) do
      {:ok, acc}
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_request(socket, acc <> data)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp complete?(acc) do
    case String.split(acc, "\r\n\r\n", parts: 2) do
      [head, body] ->
        case content_length(head) do
          nil -> true
          len -> byte_size(body) >= len
        end

      _no_separator_yet ->
        false
    end
  end

  defp content_length(head) do
    head
    |> String.split("\r\n")
    |> Enum.find_value(fn line ->
      case String.split(line, ":", parts: 2) do
        [name, value] ->
          if String.downcase(String.trim(name)) == "content-length" do
            String.to_integer(String.trim(value))
          end

        _ ->
          nil
      end
    end)
  end
end

defmodule Cybernetic.Core.Resilience.AlertSinkTest do
  @moduledoc """
  Branch-4 bars for the alert sink (Q-16 / design B8, gate G7):
  webhook capture, audit entry, slow-endpoint isolation, and the
  config gate. Bars (c), (d), (g), (h) live in their own files / the
  branch report.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.Resilience.{AdaptiveCircuitBreaker, CircuitBreakerAlerts}
  alias Cybernetic.Core.Resilience.AlertSinkTest.CaptureServer

  @registry Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry
  @delivery_supervisor Cybernetic.Core.Resilience.AlertDeliverySupervisor

  # ---------- helpers ----------

  defp set_alerts_config(config) do
    previous = Application.get_env(:cybernetic, :circuit_breaker_alerts)
    Application.put_env(:cybernetic, :circuit_breaker_alerts, config)

    on_exit(fn ->
      if previous do
        Application.put_env(:cybernetic, :circuit_breaker_alerts, previous)
      else
        Application.delete_env(:cybernetic, :circuit_breaker_alerts)
      end
    end)
  end

  defp start_alerts! do
    # The module attaches its telemetry handlers in init and detaches
    # them in terminate; make sure a leaked handler can never survive
    # a test and raise (send to the dead name) inside another test's
    # breaker, which would make telemetry detach it mid-suite.
    on_exit(fn ->
      :telemetry.detach(:circuit_breaker_alerts)
      :telemetry.detach(:circuit_breaker_health_alerts)
    end)

    start_supervised!(Supervisor.child_spec({CircuitBreakerAlerts, []}, restart: :temporary))
  end

  defp start_delivery_supervisor! do
    start_supervised!(
      Supervisor.child_spec({Task.Supervisor, name: @delivery_supervisor}, restart: :temporary)
    )
  end

  defp start_audit_log! do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "alert-sink-audit-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    start_supervised!(Supervisor.child_spec({Log, [dir: dir]}, restart: :temporary))
    dir
  end

  # The alerts module's real input: the telemetry an opening breaker
  # emits (adaptive_circuit_breaker.ex, transition_to_open/1).
  defp fire_opened(provider, health_score) do
    :telemetry.execute(
      [:cyb, :circuit_breaker, :opened],
      %{
        failure_count: 5,
        success_count: 0,
        health_score: health_score,
        adaptive_threshold: 5,
        state_numeric: 1
      },
      %{
        circuit_breaker: provider,
        state: :open,
        health_score: health_score,
        adaptive_threshold: 5
      }
    )
  end

  defp await_audit_entry(fun, timeout_ms \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_audit_entry(fun, deadline)
  end

  defp poll_audit_entry(fun, deadline) do
    found = Log.entries_between() |> Enum.find(fun)

    cond do
      found ->
        found

      System.monotonic_time(:millisecond) > deadline ->
        nil

      true ->
        Process.sleep(25)
        poll_audit_entry(fun, deadline)
    end
  end

  # ---------- bar (a): webhook capture + cooldown ----------

  test "bar (a): opening a breaker delivers one webhook POST; a re-open inside the cooldown delivers none" do
    {:ok, port} = CaptureServer.start(self())
    url = "http://127.0.0.1:#{port}/alerts"

    set_alerts_config(audit_handler: false, webhook_url: url, webhook_min_severity: :warning)
    start_delivery_supervisor!()
    start_alerts!()

    start_supervised!(
      Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
    )

    provider = :"sink_provider_#{System.unique_integer([:positive])}"

    start_supervised!(
      Supervisor.child_spec({AdaptiveCircuitBreaker, name: provider, failure_threshold: 5},
        id: provider,
        restart: :temporary
      )
    )

    # A real breaker, driven open by failures (health score decays
    # to ~0.0, so the alert is :critical and passes the :warning
    # floor).
    for _ <- 1..5, do: AdaptiveCircuitBreaker.record_failure(provider, :boom)
    stats = AdaptiveCircuitBreaker.get_state(provider)
    assert stats.state == :open
    assert stats.health_score < 0.01

    assert_receive {:capture_request, %{method: "POST", body: body}}, 3_000
    payload = Jason.decode!(body)
    assert payload["severity"] == "critical"
    assert payload["provider"] == Atom.to_string(provider)
    assert payload["alert_key"] == "critical_circuit_breaker:#{provider}"
    assert is_binary(payload["message"])

    # A second opening for the same provider inside the 5-minute
    # cooldown is suppressed at the alerts module: no second POST.
    fire_opened(provider, 0.0)
    refute_receive {:capture_request, _request}, 400
  end

  # ---------- bar (b): audit handler ----------

  test "bar (b): a fired alert lands as a :circuit_breaker_alert entry in a booted Audit.Log" do
    set_alerts_config(audit_handler: true)
    start_audit_log!()
    start_alerts!()

    provider = :"audit_provider_#{System.unique_integer([:positive])}"
    fire_opened(provider, 0.1)

    entry = await_audit_entry(fn e -> e["type"] == "circuit_breaker_alert" end)

    assert entry, "no :circuit_breaker_alert entry in the audit log"
    assert entry["payload"]["severity"] == "critical"
    assert entry["payload"]["provider"] == Atom.to_string(provider)
    assert is_list(entry["payload"]["alert_key"])
  end

  # ---------- bar (e): slow endpoint isolation (G7) ----------

  test "bar (e): a hanging webhook does not delay a second alert's dispatch to the audit handler" do
    {:ok, port} = CaptureServer.start(self(), :hang)
    url = "http://127.0.0.1:#{port}/alerts"

    set_alerts_config(audit_handler: true, webhook_url: url, webhook_min_severity: :info)
    start_audit_log!()
    start_delivery_supervisor!()
    start_alerts!()

    suffix = System.unique_integer([:positive])
    provider_a = :"hang_a_#{suffix}"
    provider_b = :"hang_b_#{suffix}"

    # First alert: its webhook delivery is now hanging at the
    # endpoint (the endpoint holds for 30 s; the webhook receive
    # timeout is 2 s).
    fire_opened(provider_a, 0.1)
    assert_receive {:capture_connected, _conn}, 2_000

    # Second alert: its audit dispatch must complete well inside the
    # webhook timeout — with synchronous delivery the alerts process
    # would still be blocked in the first alert's POST here.
    started = System.monotonic_time(:millisecond)
    fire_opened(provider_b, 0.1)

    entry =
      await_audit_entry(
        fn e ->
          e["type"] == "circuit_breaker_alert" and
            e["payload"]["provider"] == Atom.to_string(provider_b)
        end,
        1_500
      )

    elapsed = System.monotonic_time(:millisecond) - started

    assert entry, "second alert's audit entry not written while the webhook hung"
    assert Process.alive?(Process.whereis(CircuitBreakerAlerts))
    assert %{registered_handlers: 3} = CircuitBreakerAlerts.get_alert_status()

    # The observed latency is reported by the branch, not asserted as
    # a bound (design §6 branch 4 bar (e)); it is printed so the run
    # log carries it.
    IO.puts("bar (e) observed second-alert audit dispatch latency: #{elapsed} ms")
  end

  # ---------- bar (f): config gating ----------

  test "bar (f): with handlers disabled, an alert dispatches nothing and default behaviour is unchanged" do
    set_alerts_config(audit_handler: false)
    start_audit_log!()

    test_pid = self()

    :telemetry.attach(
      :alert_sink_test_default_handler,
      [:cybernetic, :alerts, :circuit_breaker],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:default_alert, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(:alert_sink_test_default_handler) end)

    start_alerts!()

    provider = :"quiet_provider_#{System.unique_integer([:positive])}"
    fire_opened(provider, 0.1)

    # The default handler still ran (its telemetry re-emit is the
    # observable half of today's behaviour) and the alert counted.
    assert_receive {:default_alert, %{alert_key: {:critical_circuit_breaker, ^provider}}}, 2_000
    assert %{active_alerts: 1, registered_handlers: 1} = CircuitBreakerAlerts.get_alert_status()

    # Nothing reached the audit log: no sink was registered.
    Process.sleep(200)

    assert Log.entries_between()
           |> Enum.filter(&(&1["type"] == "circuit_breaker_alert")) == []
  end
end
