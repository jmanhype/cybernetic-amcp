defmodule Cybernetic.Intelligence.Zombie.NodeSuspectTest do
  @moduledoc """
  Phase 5 branch 2 bars (§6), SIMULATION-SCOPED as the design
  states: two detector instances in one VM, heartbeats over the
  real `"cluster:heartbeat"` PubSub topic under simulated node
  names, silence simulated by stopping one instance. The
  configured-cluster membership is empty on this VM (WC P1);
  nothing here claims otherwise.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Zombie.Detector

  @moduletag timeout: 60_000

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "audit_node_suspect_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    %{audit_dir: dir}
  end

  defp eventually(fun, timeout_ms \\ 10_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    if fun.() do
      true
    else
      if System.monotonic_time(:millisecond) > deadline do
        false
      else
        Process.sleep(50)
        poll(fun, deadline)
      end
    end
  end

  defp audit_entries(type) do
    Log.entries_between()
    |> Enum.filter(fn e -> e["type"] == Atom.to_string(type) end)
  end

  defp detector_opts(name, node_name) do
    [
      name: name,
      node_heartbeat: true,
      node_name: node_name,
      node_timeout_ms: 400,
      node_heartbeat_interval_ms: 100,
      check_interval_ms: 50,
      default_timeout_ms: 60_000
    ]
  end

  test "bars (a)+(b): silence marks the peer suspect with an audit entry; resumed heartbeats recover it" do
    start_supervised!({Detector, detector_opts(:node_det_a, :peer_a@sim)}, id: :node_det_a)
    start_supervised!({Detector, detector_opts(:node_det_b, :peer_b@sim)}, id: :node_det_b)

    # Both instances see each other's heartbeats over the topic.
    assert eventually(fn ->
             Map.has_key?(Detector.node_arrivals(:node_det_a), :peer_b@sim)
           end),
           "A never recorded B's heartbeat arrivals"

    assert Detector.node_suspects(:node_det_a) == []

    # Silence: stop B. A's view of the membership still holds B
    # (the simulation seam stands in for Node.list()).
    :ok = Detector.simulate_membership(:node_det_a, [:peer_b@sim])
    :ok = stop_supervised(:node_det_b)

    assert eventually(fn -> Detector.node_suspects(:node_det_a) == [:peer_b@sim] end),
           "A never marked the silent peer suspect"

    assert eventually(fn ->
             Enum.any?(audit_entries(:node_suspect), fn e ->
               e["payload"]["node"] == "peer_b@sim"
             end)
           end),
           "no :node_suspect audit entry for the silent peer"

    # Recovery: B resumes broadcasting; A clears the suspect.
    start_supervised!({Detector, detector_opts(:node_det_b, :peer_b@sim)}, id: :node_det_b)

    assert eventually(fn -> Detector.node_suspects(:node_det_a) == [] end),
           "A never cleared the suspect after heartbeats resumed"

    assert eventually(fn ->
             Enum.any?(audit_entries(:node_recovered), fn e ->
               e["payload"]["node"] == "peer_b@sim"
             end)
           end),
           "no :node_recovered audit entry"
  end

  test "bar (c): single-node boot — no suspects, no crash, membership empty" do
    start_supervised!({Detector, detector_opts(:node_det_solo, Node.self())}, id: :node_det_solo)

    Process.sleep(1_200)

    assert Detector.node_suspects(:node_det_solo) == []
    assert audit_entries(:node_suspect) == []
    assert Process.alive?(Process.whereis(:node_det_solo))
  end
end
