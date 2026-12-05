defmodule Cybernetic.Intelligence.Zombie.ShadowVerdictTest do
  @moduledoc """
  Phase 5 branch 1 bars (§6): shadow verdicts are audit entries
  and nothing acts on them; the Class P system→consumer mapping
  is pinned; the progress reason arms only on a first observed
  progress event; the 90 s false-positive bar runs both fixture
  legs (Class P and Class H) at the starter cadence.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Zombie.Detector

  # A fixture that heartbeats and/or reports progress from its
  # own loop, at the cadences the test configures.
  defmodule Fixture do
    use GenServer

    def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

    @impl true
    def init(opts) do
      detector = Keyword.fetch!(opts, :detector)

      if hb = Keyword.get(opts, :heartbeat_ms) do
        Process.send_after(self(), {:tick, :heartbeat, hb}, hb)
      end

      if pg = Keyword.get(opts, :progress_ms) do
        Process.send_after(self(), {:tick, :progress, pg}, pg)
      end

      {:ok, %{detector: detector}}
    end

    @impl true
    def handle_info({:tick, :heartbeat, ms}, state) do
      Detector.heartbeat(self(), server: state.detector)
      Process.send_after(self(), {:tick, :heartbeat, ms}, ms)
      {:noreply, state}
    end

    def handle_info({:tick, :progress, ms}, state) do
      Detector.report_progress(self(), %{}, server: state.detector)
      Process.send_after(self(), {:tick, :progress, ms}, ms)
      {:noreply, state}
    end
  end

  defp eventually(fun, timeout_ms \\ 3_000) do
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
        Process.sleep(25)
        poll(fun, deadline)
      end
    end
  end

  defp audit_entries_of_type(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
  end

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "audit-p5-b1-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, _log} = start_supervised({Log, [dir: dir]})
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok
  end

  test "bar (b)+(d): silent registrant is marked zombie, verdict is audit-recorded, and nothing acts on it" do
    {:ok, _det} =
      start_supervised(
        {Detector, [name: :p5_b1_detector, check_interval_ms: 50, progress_timeout_ms: 200]}
      )

    silent = spawn(fn -> Process.sleep(:infinity) end)

    {:ok, _ref} =
      Detector.register(silent, %{name: "silent_fixture", timeout_ms: 200},
        server: :p5_b1_detector
      )

    assert eventually(fn ->
             match?(
               {:ok, %{state: :zombie}},
               Detector.get_status(silent, server: :p5_b1_detector)
             )
           end),
           "silent fixture was never marked zombie"

    # The verdict is in the audit log with the right reason.
    assert eventually(fn ->
             Enum.any?(audit_entries_of_type("zombie_verdict"), fn e ->
               e["payload"]["name"] == "silent_fixture" and
                 e["payload"]["reason"] == "no_heartbeat"
             end)
           end),
           "no :zombie_verdict audit entry with reason no_heartbeat"

    # Shadow bar (d): the verdict produced NO intervention — the
    # fixture is alive, unrestarted (same pid), and no
    # intervention-shaped audit entry exists.
    assert Process.alive?(silent)

    assert {:ok, %{state: :zombie, pid: ^silent}} =
             Detector.get_status(silent, server: :p5_b1_detector)

    assert audit_entries_of_type("intervention") == []
    assert Detector.stats(server: :p5_b1_detector).processes_restarted == 0

    Process.exit(silent, :kill)
  end

  test "mapping: the five Class P consumers are pinned by system atom" do
    assert Detector.consumer_systems() == %{
             system1: Cybernetic.VSM.AMQPConsumer.S1,
             system2: Cybernetic.VSM.AMQPConsumer.S2,
             system3: Cybernetic.VSM.AMQPConsumer.S3,
             system4: Cybernetic.VSM.System4.AMQPConsumer,
             system5: Cybernetic.VSM.AMQPConsumer.S5
           }

    assert Detector.consumer_name_for_system(:system4) ==
             Cybernetic.VSM.System4.AMQPConsumer

    assert Detector.consumer_name_for_system(:nope) == nil
  end

  test "arming: an idle-from-boot Class P registrant draws no progress verdict until its first progress event" do
    {:ok, _det} =
      start_supervised(
        {Detector, [name: :p5_b1_arming, check_interval_ms: 50, progress_timeout_ms: 200]}
      )

    {:ok, fixture} =
      Fixture.start_link(detector: :p5_b1_arming, heartbeat_ms: 50)

    {:ok, _ref} =
      Detector.register(
        fixture,
        %{name: "arming_fixture", class: :progress, timeout_ms: 60_000},
        server: :p5_b1_arming
      )

    # Heartbeating, never any progress: past the progress horizon
    # several times over, still not a zombie — the reason is unarmed.
    Process.sleep(600)
    assert {:ok, %{state: state}} = Detector.get_status(fixture, server: :p5_b1_arming)
    assert state != :zombie

    # First progress event arms the reason; silence after it is evidence.
    Detector.report_progress(fixture, %{}, server: :p5_b1_arming)

    # Suspend the fixture so its heartbeats stop while the verdict
    # state is observed. A heartbeat resurrects a zombie registrant
    # to :healthy (the no_heartbeat recovery path), so a live
    # heartbeating fixture oscillates :zombie <-> :healthy at the
    # 50 ms cadence and a get_status poll can miss every zombie
    # window when the detector processes queued casts in bursts
    # under full-suite load (observed on the PR #87 runner: the
    # fixture was marked — the audit verdict lands — yet no poll
    # sample ever caught the state). Suspended, no heartbeat can
    # resurrect it; the heartbeat horizon is 60 s, far beyond this
    # test, so the verdict that fires is the armed no_progress
    # reason at its 200 ms horizon. The polls keep a 15 s window
    # for scheduler starvation under load.
    :sys.suspend(fixture)

    assert eventually(
             fn ->
               match?(
                 {:ok, %{state: :zombie}},
                 Detector.get_status(fixture, server: :p5_b1_arming)
               )
             end,
             15_000
           ),
           "armed fixture was never marked zombie on progress silence"

    assert eventually(
             fn ->
               Enum.any?(audit_entries_of_type("zombie_verdict"), fn e ->
                 e["payload"]["name"] == "arming_fixture" and
                   e["payload"]["reason"] == "no_progress"
               end)
             end,
             15_000
           )

    :sys.resume(fixture)
    GenServer.stop(fixture)
  end

  @tag timeout: 150_000
  test "bar (c): 90 s false-positive bar — Class P and Class H fixtures at starter cadence are never marked" do
    {:ok, _det} =
      start_supervised(
        {Detector,
         [
           name: :p5_b1_fp,
           check_interval_ms: 5_000,
           default_timeout_ms: 20_000,
           progress_timeout_ms: 20_000
         ]}
      )

    # Class P leg: heartbeats from its own tick every 5 s,
    # reports progress every 10 s.
    {:ok, class_p} =
      Fixture.start_link(detector: :p5_b1_fp, heartbeat_ms: 5_000, progress_ms: 10_000)

    {:ok, _ref} =
      Detector.register(
        class_p,
        %{name: "fp_class_p", class: :progress, timeout_ms: 20_000},
        server: :p5_b1_fp
      )

    # Class H leg: heartbeat-only every 5 s; progress reason
    # disabled for its class, so its total progress silence is
    # not evidence.
    {:ok, class_h} = Fixture.start_link(detector: :p5_b1_fp, heartbeat_ms: 5_000)

    {:ok, _ref} =
      Detector.register(
        class_h,
        %{name: "fp_class_h", class: :heartbeat, timeout_ms: 20_000},
        server: :p5_b1_fp
      )

    # 90 s: >= 3x the 20 s progress horizon and >= 3x the 25 s
    # worst-case detection bound.
    Process.sleep(90_000)

    assert {:ok, %{state: p_state}} = Detector.get_status(class_p, server: :p5_b1_fp)
    assert p_state != :zombie, "Class P fixture was falsely marked zombie"

    assert {:ok, %{state: h_state}} = Detector.get_status(class_h, server: :p5_b1_fp)
    assert h_state != :zombie, "Class H fixture was falsely marked zombie"

    assert Detector.list_zombies(server: :p5_b1_fp) == []

    GenServer.stop(class_p)
    GenServer.stop(class_h)
  end
end
