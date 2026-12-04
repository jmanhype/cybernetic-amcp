defmodule Cybernetic.VSM.System3.CrashOnStatsStub do
  @moduledoc """
  Test stub (Q-38): a GenServer registered under the S4 Service
  name that raises on :stats — the dies-mid-call shape from the
  SLATE-L78-PROBE line-8 probe.
  """
  use GenServer

  @impl true
  def init(_), do: {:ok, %{}}

  @impl true
  def handle_call(:stats, _from, _state), do: raise("simulated mid-call crash")
end

defmodule Cybernetic.VSM.System3.ControlSupervisorStatsExitTest do
  @moduledoc """
  Q-38 (SLATE-L78-PROBE line 8): build_audit_report/3's bare
  Service.stats() call (control_supervisor.ex, the s4_service:
  field) must not be able to kill the ControlSupervisor.
  Service.stats/0 catches only {:noproc, _} internally, so a hung
  Service exited the caller at the 5 s call timeout and a Service
  dying mid-call exited it with the crash — both bare exits into a
  non-trapping, catch-free caller (Q-26's kill mechanism at the
  site Q-26 excluded by name). The fix catches :exit at the call
  site, reason-matched: absence keeps the callee's wording,
  timeout/other exits report "Service not responding".

  The pristine-tree reproduction (the probe's caller-shape runs of
  the real Service.stats/0: hung → caller exited at 5,001 ms;
  mid-call crash → caller exited at 9 ms) was executed on 6279a25
  before the fix with q38-probe-evidence/probe_service_stats.exs;
  the tests below drive the real call chain
  (get_audit_report → generate_audit_report → build_audit_report)
  and are its regression form.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System3.{ControlSupervisor, CrashOnStatsStub}
  alias Cybernetic.VSM.System4.Service

  setup do
    # The Service name must be free before a test registers its
    # own stand-in, but absence is only eventual: the previous
    # test's registered process is killed from on_exit and its
    # unregistration can lag into this setup (run 47258480952
    # found the name still held). Poll for the name to clear,
    # then assert on the settled state.
    wait_for_unregistered(Service)
    assert Process.whereis(Service) == nil

    pid =
      case ControlSupervisor.start_link() do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
    end)

    {:ok, cs: pid}
  end

  defp wait_for_unregistered(name, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for_unregistered(name, deadline)
  end

  defp do_wait_for_unregistered(name, deadline) do
    if Process.whereis(name) == nil or System.monotonic_time(:millisecond) > deadline do
      :ok
    else
      Process.sleep(25)
      do_wait_for_unregistered(name, deadline)
    end
  end

  # Call with a generous timeout: in the hung-Service case the
  # reply can only arrive after stats/0's own 5 s call timeout
  # expires inside the ControlSupervisor.
  defp audit_report! do
    GenServer.call(ControlSupervisor, {:get_audit_report, nil, nil}, 20_000)
  end

  test "absent Service: the report carries the not-running error map and the ControlSupervisor survives",
       %{cs: cs} do
    report = audit_report!()

    assert report.audit.s4_service == %{error: "Service not running"}
    assert Process.alive?(cs)
  end

  test "hung Service: the audit completes with not-responding and the ControlSupervisor survives",
       %{cs: cs} do
    sleeper = spawn(fn -> Process.sleep(:infinity) end)
    true = Process.register(sleeper, Service)
    on_exit(fn -> if Process.alive?(sleeper), do: Process.exit(sleeper, :kill) end)

    report = audit_report!()

    assert report.audit.s4_service == %{error: "Service not responding"}
    assert Process.alive?(cs)
  end

  test "Service dies mid-call: the audit completes with not-responding and the ControlSupervisor survives",
       %{cs: cs} do
    {:ok, stub} = GenServer.start(CrashOnStatsStub, nil, name: Service)
    on_exit(fn -> if Process.alive?(stub), do: Process.exit(stub, :kill) end)

    report = audit_report!()

    assert report.audit.s4_service == %{error: "Service not responding"}
    assert Process.alive?(cs)
  end
end
