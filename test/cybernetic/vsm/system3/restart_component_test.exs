defmodule Cybernetic.VSM.System3.RestartComponentTest.Dummy do
  @moduledoc false
  use GenServer

  def start_link(name), do: GenServer.start_link(__MODULE__, :ok, name: name)

  @impl true
  def init(:ok), do: {:ok, %{}}
end

defmodule Cybernetic.VSM.System3.RestartComponentTest do
  @moduledoc """
  The S3 automatic-restart intervention must address VSM.Supervisor
  children by their real ids (the child modules). Addressing them as
  :"system\#{n}" returns {:error, :not_found} - and the result used
  to be discarded, so restarts reported success while never
  happening. These tests prove a restart addressed as {:system, 2}
  really restarts the System2.Coordinator child, and that an
  unresolvable target reports an error instead of fake success.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System2.Coordinator
  alias Cybernetic.VSM.System3.ControlSupervisor
  alias Cybernetic.VSM.System3.RestartComponentTest.Dummy

  setup do
    # Stand in a VSM.Supervisor that, like the real one, has a child
    # whose id is the Coordinator module itself. Linked to the test
    # process; dies with it.
    ensure_coherent_supervisor()

    stop_control_supervisor()

    cs_pid =
      case ControlSupervisor.start_link() do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    {:ok, cs: cs_pid}
  end

  # This test depends on a COHERENT pair: a registered
  # VSM.Supervisor whose Coordinator child is the process
  # registered as Coordinator. Setup used to verify only the
  # Coordinator name. That is not enough: several suites improvise
  # around this one global name (empty stand-in supervisors in
  # PolicyArtifactsTest, ControlSupervisorHealthTest and
  # ReviewCycleTest; the real supervisor started ad hoc in
  # VSMMessagingTest; this module's own Dummy stand-in), and a
  # dying tree unregisters its supervisor before its children's
  # names clear. Setup could therefore observe a still-registered
  # Coordinator whose supervisor was already gone, and the
  # intervene call then failed with
  # {:error, :vsm_supervisor_not_running} (observed on the
  # post-PR-#88 main runner, run 47255029095: 1 of 1,508).
  #
  # Poll until the pair is coherent: both names registered and
  # the supervisor's child list ties them together. When neither
  # name is registered, start this module's stand-in, which is
  # coherent by construction. Any other combination is a
  # transition — a foreign stand-in whose owner already finished,
  # a child mid-restart, a tree mid-shutdown — and clears within
  # moments.
  defp ensure_coherent_supervisor(attempts \\ 100) do
    sup = Process.whereis(Cybernetic.VSM.Supervisor)
    coord = Process.whereis(Coordinator)

    cond do
      coherent_pair?(sup, coord) ->
        :ok

      is_nil(sup) and is_nil(coord) ->
        children = [
          %{id: Coordinator, start: {Dummy, :start_link, [Coordinator]}}
        ]

        {:ok, _pid} =
          Supervisor.start_link(children, strategy: :one_for_one, name: Cybernetic.VSM.Supervisor)

        :ok

      attempts > 0 ->
        Process.sleep(100)
        ensure_coherent_supervisor(attempts - 1)

      true ->
        raise "no coherent VSM.Supervisor/Coordinator pair after 10s " <>
                "(supervisor: #{inspect(sup)}, coordinator: #{inspect(coord)})"
    end
  end

  defp coherent_pair?(sup, coord) when is_pid(sup) and is_pid(coord) do
    sup
    |> Supervisor.which_children()
    |> Enum.any?(fn
      {Coordinator, pid, _type, _modules} -> pid == coord
      _child -> false
    end)
  catch
    :exit, _ -> false
  end

  defp coherent_pair?(_sup, _coord), do: false

  defp wait_for(fun, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for(fun, deadline)
  end

  defp do_wait_for(fun, deadline) do
    case fun.() do
      nil ->
        if System.monotonic_time(:millisecond) > deadline do
          nil
        else
          Process.sleep(25)
          do_wait_for(fun, deadline)
        end

      value ->
        value
    end
  end

  defp stop_control_supervisor do
    if pid = Process.whereis(ControlSupervisor) do
      try do
        GenServer.stop(pid, :normal, 1_000)
      catch
        :exit, _ -> :ok
      end
    end
  end

  test "intervene restart on {:system, 2} really restarts the Coordinator child" do
    before_pid = wait_for(fn -> Process.whereis(Coordinator) end)
    assert is_pid(before_pid)

    assert {:ok, _intervention_id} =
             ControlSupervisor.intervene({:system, 2}, :restart_component, :test_restart)

    # The restarted child re-registers under the same name; poll
    # for the replacement pid instead of sampling once.
    after_pid =
      wait_for(fn ->
        case Process.whereis(Coordinator) do
          pid when is_pid(pid) and pid != before_pid -> pid
          _ -> nil
        end
      end)

    assert is_pid(after_pid)
    assert Process.alive?(after_pid)
  end

  test "intervene restart on an unknown system reports an error, not fake success" do
    assert {:error, :invalid_target} =
             ControlSupervisor.intervene({:system, 9}, :restart_component, :test_restart)
  end
end
