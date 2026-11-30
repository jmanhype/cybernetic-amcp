defmodule Cybernetic.VSM.System4.ServiceAvailabilityTest do
  @moduledoc """
  Mop-up M3 (Q-02): when the S4 Service process is not running,
  route_episode/1 and analyze_episode/1 must return
  {:error, :service_unavailable} — with a warning log — instead of the
  masked {:ok, %{provider: :null, content: "Service not available"}} that
  made an outage indistinguishable from an explicit Null-provider routing
  decision.

  This module is async: false and never starts the Service: in the minimal
  test tree the Service is not booted, and per-test start_supervised
  instances from other modules are gone by the time a non-async module
  runs, so the :noproc path is exercised against the real registered name.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Cybernetic.VSM.System4.{Episode, Service}

  test "route_episode/1 returns an honest error when the Service is down" do
    assert Process.whereis(Service) == nil

    log =
      capture_log(fn ->
        assert {:error, :service_unavailable} = Service.route_episode(%{id: "ep-mopup-1"})
      end)

    assert log =~ "S4 Service not running"
  end

  test "analyze_episode/1 returns an honest error when the Service is down" do
    assert Process.whereis(Service) == nil

    episode = %Episode{id: "ep-mopup-2", kind: :classification}

    log =
      capture_log(fn ->
        assert {:error, :service_unavailable} = Service.analyze_episode(episode)
      end)

    assert log =~ "S4 Service not running"
  end
end
