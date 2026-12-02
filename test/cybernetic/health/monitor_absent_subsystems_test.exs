defmodule Cybernetic.Health.StallServer do
  @moduledoc """
  Test stub (Q-26): a GenServer that accepts calls and never replies,
  used to register under a checked subsystem's name and drive the
  health checks' timeout paths (bar B3).
  """
  use GenServer

  def start_link(name) do
    GenServer.start_link(__MODULE__, :ok, name: name)
  end

  @impl true
  def init(:ok), do: {:ok, %{}}

  @impl true
  def handle_call(_msg, _from, state), do: {:noreply, state}
end

defmodule Cybernetic.Health.FakeBreakerServer do
  @moduledoc """
  Test stub (Q-26): registers in the breaker Registry and answers
  :get_state with a fixed, deliberately unclassifiable reply, used to
  prove the emitter path classifies it :unknown (bar B7).
  """
  use GenServer

  def start_link({registry, name, reply}) do
    GenServer.start_link(__MODULE__, reply, name: {:via, Registry, {registry, name}})
  end

  @impl true
  def init(reply), do: {:ok, reply}

  @impl true
  def handle_call(:get_state, _from, reply), do: {:reply, reply, reply}
end

defmodule Cybernetic.Health.MonitorAbsentSubsystemsTest do
  @moduledoc """
  Q-26 bars B1–B4, B7–B9, B11 (design Q26-DESIGN-V2 §§3–4, 7):
  the Health Monitor must survive — and honestly report — absent,
  hung, and stopped-after-success in-tree subsystems.

  B1's pristine-tree reproduction (Monitor started unsupervised with
  Memory absent dies with exit reason
  {:noproc, {GenServer, :call, [Cybernetic.VSM.System4.Memory, :stats, 5000]}})
  was executed on 2a5e070 before the fix and is recorded in the build
  evidence (q26-build-evidence/b1-repro-output.txt); the B1 test below
  is its regression form.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Resilience.AdaptiveCircuitBreaker
  alias Cybernetic.Health.{FakeBreakerServer, Monitor, StallServer}
  alias Cybernetic.VSM.System4.{Memory, Service}

  @registry AdaptiveCircuitBreaker.Registry

  # Poll detailed_status until a check cycle has completed (last_check
  # set). While the Monitor is blocked inside a cycle the call itself
  # times out and detailed_status/0 returns its error map — polling
  # simply treats that as "not yet".
  defp await_cycle(deadline_ms \\ 60_000) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_await_cycle(deadline, nil)
  end

  # Poll until a SECOND cycle completes after the given last_check.
  defp await_next_cycle(after_ts, deadline_ms \\ 60_000) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_await_cycle(deadline, after_ts)
  end

  defp do_await_cycle(deadline, after_ts) do
    detailed = Monitor.detailed_status()

    cond do
      is_map(detailed[:components]) and detailed.last_check != nil and
          (after_ts == nil or DateTime.compare(detailed.last_check, after_ts) == :gt) ->
        detailed

      System.monotonic_time(:millisecond) > deadline ->
        raise "Monitor cycle did not complete in time; last detailed_status: #{inspect(detailed)}"

      true ->
        Process.sleep(250)
        do_await_cycle(deadline, after_ts)
    end
  end

  defp start_monitor! do
    start_supervised!(Supervisor.child_spec({Monitor, []}, restart: :temporary))
  end

  test "B1 regression: Monitor survives its first cycle with Memory absent" do
    assert Process.whereis(Memory) == nil
    Process.flag(:trap_exit, true)
    {:ok, pid} = Monitor.start_link([])

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid)
    end)

    detailed = await_cycle()
    assert detailed.components.memory_system == :down
    assert Process.alive?(pid)
    refute_received {:EXIT, ^pid, _reason}, 100
  end

  test "B2: two full cycles with Memory and Service absent — survival, honest values, agreement" do
    assert Process.whereis(Memory) == nil
    assert Process.whereis(Service) == nil
    monitor = start_monitor!()

    first = await_cycle()
    second = await_next_cycle(first.last_check)

    assert Process.alive?(monitor)
    assert second.components.memory_system == :down
    assert second.components.s4_service == :down

    # The same process, the same answer, from both checks (§2 row 3):
    # the vsm_layers leg already reported System4 :down; s4_service
    # must agree instead of masking the absence as :healthy.
    assert second.components.vsm_layers.system4 == :down
    assert second.components.s4_service == second.components.vsm_layers.system4

    # §4 accounting: absence counts in update_failures/2 exactly like
    # failure — after two completed cycles both absent components
    # carry a failure count. (Overall-status thresholds are not
    # asserted here: in a standalone tree the vsm_layers clause drives
    # overall to :critical before the memory value matters, per §4.)
    assert second.failures.memory_system >= 2
    assert second.failures.s4_service >= 2

    # B8 separate assertion block — the os_mon pair. The pre-fix probe
    # (build evidence, q26-build-evidence/osmon-probe-output.txt)
    # found :os_mon STARTED in this environment (rabbit_common lists
    # it in its applications) and both sampler calls returning real
    # data, so no exit wrap was earned and the unstarted-sampler
    # :unknown case does not occur here. What is asserted is that both
    # checks return values from their honest, data-driven sets.
    assert second.components.disk_space in [:healthy, :critical, :unknown]
    assert second.components.memory_usage in [:healthy, :warning, :critical, :unknown]
  end

  test "B3: hung Memory (accepts, never replies) reads :unhealthy; Monitor survives the cycle" do
    start_supervised!(
      Supervisor.child_spec({StallServer, Memory}, id: :stall_memory, restart: :temporary)
    )

    monitor = start_monitor!()
    detailed = await_cycle()

    assert detailed.components.memory_system == :unhealthy
    assert Process.alive?(monitor)
  end

  test "B3: hung Service (accepts, never replies) reads :unhealthy; Monitor survives the cycle" do
    start_supervised!(
      Supervisor.child_spec({StallServer, Service}, id: :stall_service, restart: :temporary)
    )

    monitor = start_monitor!()
    detailed = await_cycle()

    assert detailed.components.s4_service == :unhealthy
    assert Process.alive?(monitor)
  end

  test "B4: positive controls — live Memory and live Service both read :healthy" do
    start_supervised!(
      Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
    )

    start_supervised!(Supervisor.child_spec({Memory, []}, restart: :temporary))

    start_supervised!(
      Supervisor.child_spec({Service, providers: [:anthropic]}, restart: :temporary)
    )

    monitor = start_monitor!()
    detailed = await_cycle()

    assert detailed.components.memory_system == :healthy
    assert detailed.components.s4_service == :healthy
    assert Process.alive?(monitor)
  end

  test "B9: stop-after-success — Memory stopped after a healthy cycle reads :down, Monitor alive" do
    memory_pid = start_supervised!(Supervisor.child_spec({Memory, []}, restart: :temporary))
    monitor = start_monitor!()

    healthy = await_cycle()
    assert healthy.components.memory_system == :healthy

    GenServer.stop(memory_pid)
    assert Process.whereis(Memory) == nil

    send(monitor, :perform_checks)
    after_stop = await_next_cycle(healthy.last_check)

    assert after_stop.components.memory_system == :down
    assert Process.alive?(monitor)

    # §4 accounting: the absence now counts (it did not freeze at the
    # cleared healthy state).
    assert after_stop.failures.memory_system >= 1
  end

  test "B7: Registry killed between cycles — emitter completes, Monitor survives" do
    test_pid = self()

    :telemetry.attach(
      :q26_b7_emitter,
      [:cybernetic, :health, :circuit_breakers],
      fn _event, measurements, metadata, _config ->
        send(test_pid, {:breaker_health, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(:q26_b7_emitter) end)

    registry_pid =
      start_supervised!(
        Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
      )

    monitor = start_monitor!()
    send(monitor, :perform_checks)
    assert_receive {:breaker_health, _, _}, 10_000

    GenServer.stop(registry_pid)
    assert Process.whereis(@registry) == nil

    send(monitor, :perform_checks)
    assert_receive {:breaker_health, measurements, _metadata}, 10_000
    assert measurements.total_count == 0
    assert Process.alive?(monitor)
  end

  test "B7: an unclassifiable breaker state classifies :unknown — never :healthy, never counted" do
    test_pid = self()

    :telemetry.attach(
      :q26_b7_unclassifiable,
      [:cybernetic, :health, :circuit_breakers],
      fn _event, measurements, metadata, _config ->
        send(test_pid, {:breaker_health, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(:q26_b7_unclassifiable) end)

    start_supervised!(
      Supervisor.child_spec({Registry, keys: :unique, name: @registry}, restart: :temporary)
    )

    start_supervised!(
      Supervisor.child_spec(
        {FakeBreakerServer, {@registry, :q26_unclassifiable_breaker, %{bogus: true}}},
        id: :q26_fake_breaker,
        restart: :temporary
      )
    )

    monitor = start_monitor!()
    send(monitor, :perform_checks)

    assert_receive {:breaker_health, measurements, metadata}, 10_000
    # The unclassifiable breaker is not counted as healthy — it is
    # not counted at all (classify :unknown, rejected from the event).
    assert measurements.total_count == 0
    assert measurements.healthy_count == 0
    assert metadata.individual_status == %{}
    assert Process.alive?(monitor)
  end

  test "B11: on-demand check_component returns the absent value with the Monitor alive" do
    assert Process.whereis(Memory) == nil
    assert Process.whereis(Service) == nil
    monitor = start_monitor!()

    assert Monitor.check_component(:memory_system) == :down
    assert Monitor.check_component(:s4_service) == :down
    assert Process.alive?(monitor)
  end
end
