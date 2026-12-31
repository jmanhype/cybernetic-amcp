defmodule Cybernetic.Goldrush.BoundaryWitnessTest do
  @moduledoc """
  The GoldRush era-boundary witness (UNI-asy3,
  observe mode, leg 2026-12-25): every standing
  verification run records the derived era boundary;
  a later run deriving a different one records
  exactly one alarm-grade event with both values.
  The witness never writes to the chain and never
  gates the verification it rides.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.BoundaryWitness
  alias Cybernetic.Goldrush.SpendReconciled
  alias Cybernetic.Goldrush.SpentVerification

  # ---------------------------------------------------------------
  # Synthetic chain builders (decoded-entry shape, the
  # EraBoundaryTest shapes): five exercise items
  # (10+7+3+5+20 = 45, no caller cycle), then the first
  # live walk (2+1+1 = 4, committed_before 45 -> 49)
  # closed by the standing caller's cycle record.
  # ---------------------------------------------------------------

  defp entry(seq, type, payload), do: %{"seq" => seq, "type" => type, "payload" => payload}

  defp creation(decision_seq, batch_id, signal_id, cost, committed_before) do
    [
      entry(decision_seq, "goldrush_work_creation", %{
        "batch_id" => batch_id,
        "signal_id" => signal_id,
        "signal_version" => "v1",
        "decision" => "create_decided",
        "cost" => cost,
        "committed_before" => committed_before
      }),
      entry(decision_seq + 1, "goldrush_work_item", %{
        "batch_id" => batch_id,
        "item_id" => "goldrush-work:#{signal_id}@v1",
        "signal_id" => signal_id,
        "signal_version" => "v1",
        "cost" => cost,
        "decision_seq" => decision_seq
      })
    ]
  end

  defp exercise_entries do
    [
      {101, "ca-exercise-a", "ex-1", 10, 0},
      {103, "ca-exercise-a", "ex-2", 7, 10},
      {105, "ca-exercise-a", "ex-3", 3, 17},
      {107, "ca-exercise-k2", "ex-4", 5, 20},
      {109, "ca-exercise-b", "ex-5", 20, 25}
    ]
    |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
      creation(seq, batch, id, cost, before)
    end)
  end

  defp live_entries(cycle_overrides) do
    creations =
      [
        {201, "feed-x", "live-1", 2, 45},
        {203, "feed-x", "live-2", 1, 47},
        {205, "feed-x", "live-3", 1, 48}
      ]
      |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
        creation(seq, batch, id, cost, before)
      end)

    cycle_payload =
      Map.merge(
        %{
          "batch_id" => "feed-x",
          "outcome" => "walk_completed",
          "created" => 3,
          "failures" => 0,
          "spent_before" => 45,
          "committed" => 49
        },
        cycle_overrides
      )

    creations ++ [entry(207, "goldrush_caller_cycle", cycle_payload)]
  end

  defp full_chain(cycle_overrides \\ %{}),
    do: exercise_entries() ++ live_entries(cycle_overrides)

  # ---------------------------------------------------------------
  # Per-test witness state in its own tmp dir
  # ---------------------------------------------------------------

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "asy3-witness-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    {:ok,
     dir: dir,
     state_path: Path.join(dir, "boundary-witness.json"),
     events_path: Path.join(dir, "boundary-witness-events.jsonl")}
  end

  defp read_state!(state_path) do
    state_path |> File.read!() |> Jason.decode!()
  end

  # ---------------------------------------------------------------
  # (i) Baseline establishment
  # ---------------------------------------------------------------

  test "baseline: the first run records the derived boundary and fires no event",
       %{state_path: state_path, events_path: events_path} do
    assert {:ok, result} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert result.outcome == :baseline

    assert result.observation == %{
             status: :established,
             anchor_cycle_seq: 207,
             boundary_decision_seq: 201,
             boundary_item_seq: 202,
             batch_id: "feed-x"
           }

    recorded = read_state!(state_path)
    assert recorded["version"] == 1
    assert recorded["runs"] == 1
    assert recorded["baseline"] == true
    assert recorded["last_event"] == nil

    assert recorded["observation"] == %{
             "status" => "established",
             "anchor_cycle_seq" => 207,
             "boundary_decision_seq" => 201,
             "boundary_item_seq" => 202,
             "batch_id" => "feed-x"
           }

    # A baseline is a starting point, not a change:
    # no event was recorded anywhere.
    refute File.exists?(events_path)
  end

  # ---------------------------------------------------------------
  # (ii) Identical re-derivation: no event
  # ---------------------------------------------------------------

  test "no change: an identical re-derivation records no event, even as the chain grows",
       %{state_path: state_path, events_path: events_path} do
    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    # Routine later records do not move the boundary.
    grown = full_chain() ++ [entry(301, "audit_cycle", %{"kind" => "routine"})]

    assert {:ok, result} = BoundaryWitness.observe(grown, state_path: state_path)
    assert result.outcome == :no_change
    assert result.observation.status == :established

    recorded = read_state!(state_path)
    assert recorded["runs"] == 2
    assert recorded["head_seq"] == 301
    assert recorded["last_event"] == nil
    refute File.exists?(events_path)
  end

  # ---------------------------------------------------------------
  # (iii) A derivation change: exactly one event, both values
  # ---------------------------------------------------------------

  test "change: fallback baseline, then establishment, is exactly one event with both values",
       %{state_path: state_path, events_path: events_path} do
    assert {:ok, %{outcome: :baseline, observation: %{status: :fallback_chain_wide}}} =
             BoundaryWitness.observe(exercise_entries(), state_path: state_path)

    assert {:ok, result} = BoundaryWitness.observe(full_chain(), state_path: state_path)
    assert result.outcome == :changed
    assert result.previous == %{status: :fallback_chain_wide}
    assert result.event["kind"] == "boundary_changed"
    assert result.event["previous"] == %{"status" => "fallback_chain_wide"}

    assert result.event["current"] == %{
             "status" => "established",
             "anchor_cycle_seq" => 207,
             "boundary_decision_seq" => 201,
             "boundary_item_seq" => 202,
             "batch_id" => "feed-x"
           }

    # Durably recorded: exactly one event line, and
    # the state file's last_event is that event.
    lines = events_path |> File.read!() |> String.split("\n", trim: true)
    assert length(lines) == 1
    assert Jason.decode!(hd(lines)) == result.event
    assert read_state!(state_path)["last_event"] == result.event

    # The same derivation again: no second event.
    assert {:ok, %{outcome: :no_change}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert events_path |> File.read!() |> String.split("\n", trim: true) |> length() == 1
  end

  test "change: established to ambiguous is one event carrying the precise reason",
       %{state_path: state_path, events_path: events_path} do
    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    # The anchor now claims a committed the walk does
    # not reach: the derivation flips to ambiguous.
    assert {:ok, result} =
             BoundaryWitness.observe(full_chain(%{"committed" => 50}),
               state_path: state_path
             )

    assert result.outcome == :changed
    assert result.previous.status == :established
    assert result.observation.status == :ambiguous

    # The reason rides in the canonical tagged
    # encoding: the reason atom's name is in it.
    assert inspect(result.observation.detail) =~ "anchor_walk_does_not_reach_committed"
    assert result.event["current"]["status"] == "ambiguous"
    assert events_path |> File.read!() |> String.split("\n", trim: true) |> length() == 1
  end

  test "no change: an ambiguous derivation re-derived identically stays silent",
       %{state_path: state_path, events_path: events_path} do
    # The canonical-encoding round trip, pinned: the
    # prior state is decoded from JSON and compared
    # against a fresh derivation's encoding — if the
    # two encodings differed in shape, every ambiguous
    # run would fire a spurious event.
    entries = full_chain(%{"committed" => 50})

    assert {:ok, %{outcome: :baseline, observation: %{status: :ambiguous}}} =
             BoundaryWitness.observe(entries, state_path: state_path)

    assert {:ok, %{outcome: :no_change}} =
             BoundaryWitness.observe(entries, state_path: state_path)

    refute File.exists?(events_path)
    assert read_state!(state_path)["runs"] == 2
  end

  test "change: a different ambiguity reason is itself a change",
       %{state_path: state_path} do
    assert {:ok, %{outcome: :baseline, observation: first}} =
             BoundaryWitness.observe(full_chain(%{"committed" => 50}),
               state_path: state_path
             )

    assert first.status == :ambiguous

    # A different break: the anchor's spent_before no
    # longer matches the pre-era fold.
    assert {:ok, result} =
             BoundaryWitness.observe(full_chain(%{"spent_before" => 44}),
               state_path: state_path
             )

    assert result.outcome == :changed
    assert result.observation.status == :ambiguous
    assert result.observation.detail != first.detail
  end

  # ---------------------------------------------------------------
  # (iv) Missing/corrupt prior state: error, never a clean bill
  # ---------------------------------------------------------------

  test "corrupt prior state: a witness error is surfaced and nothing is written",
       %{state_path: state_path, events_path: events_path} do
    File.write!(state_path, "this is not json{{{")

    assert {:error, {:witness_state_unreadable, _detail}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    # The corrupt file is left exactly as found — the
    # witness never overwrites evidence it cannot
    # read, and never fabricates a "no change".
    assert File.read!(state_path) == "this is not json{{{"
    refute File.exists?(events_path)
  end

  test "wrong-shape prior state: a witness error, not a baseline reset",
       %{state_path: state_path, events_path: events_path} do
    contents = Jason.encode!(%{"version" => 99, "observation" => %{}})
    File.write!(state_path, contents)

    assert {:error, {:witness_state_unreadable, :invalid_shape}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert File.read!(state_path) == contents
    refute File.exists?(events_path)
  end

  test "change: established to fallback (the anchor lost) is one event with both values",
       %{state_path: state_path, events_path: events_path} do
    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert {:ok, result} =
             BoundaryWitness.observe(exercise_entries(), state_path: state_path)

    assert result.outcome == :changed
    assert result.previous.status == :established
    assert result.observation == %{status: :fallback_chain_wide}
    assert result.event["previous"]["status"] == "established"
    assert result.event["current"] == %{"status" => "fallback_chain_wide"}
    assert events_path |> File.read!() |> String.split("\n", trim: true) |> length() == 1
  end

  test "recorded_state: :no_prior before any run, the recorded state after",
       %{state_path: state_path} do
    assert :no_prior = BoundaryWitness.recorded_state(state_path: state_path)

    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert {:ok, recorded} = BoundaryWitness.recorded_state(state_path: state_path)
    assert recorded["observation"]["status"] == "established"
    assert recorded["observation"]["anchor_cycle_seq"] == 207
  end

  test "state missing but events present: an error, not a silent re-baseline",
       %{state_path: state_path, events_path: events_path} do
    # Events exist only because a change was once
    # recorded; a state file lost after the fact must
    # not quietly re-baseline.
    File.write!(events_path, Jason.encode!(%{"kind" => "boundary_changed"}) <> "\n")

    assert {:error, {:witness_state_unreadable, :state_missing_events_present}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    refute File.exists?(state_path)

    # An EMPTY events file is not evidence of a lost
    # state: the baseline proceeds.
    File.write!(events_path, "")

    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)
  end

  # ---------------------------------------------------------------
  # (iii, failure branches) The event/state ordering
  # ---------------------------------------------------------------

  test "event append failure: the error is returned and the state is not advanced",
       %{state_path: state_path, dir: dir} do
    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    # The events path is a directory: the append
    # fails, so the change must not be recorded as
    # seen — the state still holds the baseline.
    assert {:error, {:witness_event_write_failed, _reason}} =
             BoundaryWitness.observe(full_chain(%{"committed" => 50}),
               state_path: state_path,
               events_path: dir
             )

    recorded = read_state!(state_path)
    assert recorded["runs"] == 1
    assert recorded["observation"]["status"] == "established"
    assert recorded["last_event"] == nil
  end

  test "a landed event with an unadvanced state re-fires on the next run",
       %{dir: dir, state_path: state_path, events_path: events_path} do
    other_state = Path.join(dir, "other-witness.json")

    # The state-write-failure recovery shape, built
    # at the seam the failure leaves behind: a run
    # whose event landed but whose state never
    # advanced. Two state files share one events
    # log: the second file's run lands the event and
    # advances; the first file still holds the old
    # observation, so its next run must re-fire the
    # event — a duplicate — rather than lose it.
    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(), state_path: state_path)

    assert {:ok, %{outcome: :baseline}} =
             BoundaryWitness.observe(full_chain(),
               state_path: other_state,
               events_path: events_path
             )

    assert {:ok, %{outcome: :changed}} =
             BoundaryWitness.observe(full_chain(%{"committed" => 50}),
               state_path: other_state,
               events_path: events_path
             )

    assert {:ok, %{outcome: :changed}} =
             BoundaryWitness.observe(full_chain(%{"committed" => 50}),
               state_path: state_path,
               events_path: events_path
             )

    assert events_path |> File.read!() |> String.split("\n", trim: true) |> length() == 2
    assert read_state!(state_path)["observation"]["status"] == "ambiguous"
  end

  test "unreadable state path (a directory): a witness error, not a pass",
       %{dir: dir} do
    assert {:error, {:witness_state_unreadable, _detail}} =
             BoundaryWitness.observe(full_chain(), state_path: dir)
  end

  test "no state path configured: an error, never a silent pass" do
    previous = Application.get_env(:cybernetic, :goldrush_boundary_witness_state_path)
    Application.delete_env(:cybernetic, :goldrush_boundary_witness_state_path)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cybernetic, :goldrush_boundary_witness_state_path, previous)
    end)

    assert {:error, :witness_state_path_unconfigured} =
             BoundaryWitness.observe(full_chain(), [])
  end

  # ---------------------------------------------------------------
  # (v) The witness mutates nothing outside its own recording
  # ---------------------------------------------------------------

  defp start_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "asy3-witness-log-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  defp record_creation!(batch_id, signal_id, cost, committed_before) do
    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        batch_id: batch_id,
        signal_id: signal_id,
        signal_version: "v1",
        decision: :create_decided,
        cost: cost,
        committed_before: committed_before,
        repo: "example-repo"
      })

    {:ok, item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        batch_id: batch_id,
        item_id: "goldrush-work:#{signal_id}@v1",
        signal_id: signal_id,
        signal_version: "v1",
        cost: cost,
        decision_seq: decision_seq
      })

    {decision_seq, item_seq}
  end

  defp snapshot_tree(dir) do
    dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Map.new(fn path ->
      {Path.relative_to(path, dir), :crypto.hash(:sha256, File.read!(path))}
    end)
  end

  test "observe_current over the running log mutates nothing outside the witness's own files",
       %{state_path: state_path} do
    audit_dir = start_log!()

    # The exercise era, then the first live walk,
    # recorded on a real chain.
    for {batch, id, cost, before} <- [
          {"ca-exercise-a", "ex-1", 10, 0},
          {"ca-exercise-a", "ex-2", 7, 10},
          {"ca-exercise-a", "ex-3", 3, 17},
          {"ca-exercise-k2", "ex-4", 5, 20},
          {"ca-exercise-b", "ex-5", 20, 25}
        ] do
      record_creation!(batch, id, cost, before)
    end

    {_d, first_live_item} = record_creation!("feed-x", "live-1", 2, 45)
    record_creation!("feed-x", "live-2", 1, 47)
    record_creation!("feed-x", "live-3", 1, 48)

    {:ok, anchor_seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        batch_id: "feed-x",
        outcome: :walk_completed,
        created: 3,
        failures: 0,
        spent_before: 45,
        committed: 49
      })

    before = snapshot_tree(audit_dir)
    checkpoint_before = :crypto.hash(:sha256, File.read!(Log.checkpoint_path(audit_dir)))
    entries_before = Log.entries_between()

    assert {:ok, result} = BoundaryWitness.observe_current(state_path: state_path)
    assert result.outcome == :baseline
    assert result.observation.status == :established
    assert result.observation.anchor_cycle_seq == anchor_seq
    assert result.observation.boundary_item_seq == first_live_item

    # The audit tree is byte-identical — the
    # checkpoint file beside it too — and the chain
    # gained no record: the witness's only writes are
    # its own state file, outside the audit dir.
    assert snapshot_tree(audit_dir) == before
    assert :crypto.hash(:sha256, File.read!(Log.checkpoint_path(audit_dir))) ==
             checkpoint_before

    assert Log.entries_between() == entries_before
    assert File.exists?(state_path)
  end

  test "observe_current never raises: a dying audit-log process is an error, not a crash",
       %{state_path: state_path} do
    # A process registered under the log's name that
    # dies on the first call: the shell's own reads
    # (the path default, the entry read) run outside
    # observe/2's rescue scope, so observe_current
    # must be total itself — the witness cannot break
    # the verification it observes.
    dummy =
      spawn(fn ->
        receive do
          _message -> exit(:boom)
        end
      end)

    Process.register(dummy, Log)
    on_exit(fn -> if Process.alive?(dummy), do: Process.exit(dummy, :kill) end)

    assert {:error, :audit_unavailable} =
             BoundaryWitness.observe_current(state_path: state_path)

    refute File.exists?(state_path)
  end

  defp reply_loop(reply) do
    receive do
      {:"$gen_call", from, _message} ->
        GenServer.reply(from, reply)
        reply_loop(reply)

      _other ->
        reply_loop(reply)
    end
  end

  test "observe_current never raises: a raise inside the shell is a witness error" do
    # A log process that answers every call with a
    # non-list: the path default feeds the reply to
    # Path.dirname/1, which raises FunctionClauseError
    # inside observe_current's own scope (outside
    # observe/2's rescue). The shell's totality — not
    # the older exit-only catch — is what turns that
    # into a witness error.
    previous = Application.get_env(:cybernetic, :goldrush_boundary_witness_state_path)
    Application.delete_env(:cybernetic, :goldrush_boundary_witness_state_path)

    dummy = spawn(fn -> reply_loop(:not_a_list) end)
    Process.register(dummy, Log)

    on_exit(fn ->
      if Process.alive?(dummy), do: Process.exit(dummy, :kill)

      if previous,
        do: Application.put_env(:cybernetic, :goldrush_boundary_witness_state_path, previous)
    end)

    assert {:error, {:witness_failed, {FunctionClauseError, _message}}} =
             BoundaryWitness.observe_current()
  end

  # A log rooted one level down, so the derived
  # witness path lands inside this test's own tree:
  # hermetic — no shared /tmp state, cleaned up whole.
  defp start_log_nested! do
    parent =
      Path.join(
        System.tmp_dir!(),
        "asy3-witness-nested-#{System.unique_integer([:positive])}"
      )

    audit_dir = Path.join(parent, "audit")
    File.mkdir_p!(audit_dir)
    {:ok, log_pid} = Log.start_link(dir: audit_dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm(Log.checkpoint_path(audit_dir))
      File.rm_rf!(parent)
    end)

    {parent, audit_dir}
  end

  test "observe_current derives the default state path from the audit dir" do
    {parent, _audit_dir} = start_log_nested!()

    previous = Application.get_env(:cybernetic, :goldrush_boundary_witness_state_path)
    Application.delete_env(:cybernetic, :goldrush_boundary_witness_state_path)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cybernetic, :goldrush_boundary_witness_state_path, previous)
    end)

    derived = Path.join([parent, "goldrush", "boundary-witness.json"])

    assert {:ok, %{state_path: ^derived, outcome: :baseline}} =
             BoundaryWitness.observe_current()

    assert File.exists?(derived)
    assert {:ok, _recorded} = BoundaryWitness.recorded_state()
  end

  test "observe_current with no audit log running is an error, never a pass",
       %{state_path: state_path} do
    assert {:error, :audit_unavailable} =
             BoundaryWitness.observe_current(state_path: state_path)

    refute File.exists?(state_path)
  end

  # ---------------------------------------------------------------
  # The wiring: SpentVerification carries the witness
  # ---------------------------------------------------------------

  defp put_witness_path!(state_path) do
    previous = Application.get_env(:cybernetic, :goldrush_boundary_witness_state_path)
    Application.put_env(:cybernetic, :goldrush_boundary_witness_state_path, state_path)

    on_exit(fn ->
      if previous do
        Application.put_env(:cybernetic, :goldrush_boundary_witness_state_path, previous)
      else
        Application.delete_env(:cybernetic, :goldrush_boundary_witness_state_path)
      end
    end)
  end

  # The anchored chain on a real log: five exercise
  # creations (45), the first live walk (4), its
  # closing cycle record. Returns {anchor_seq,
  # first_live_item_seq}.
  defp record_anchored_chain! do
    for {batch, id, cost, before} <- [
          {"ca-exercise-a", "ex-1", 10, 0},
          {"ca-exercise-a", "ex-2", 7, 10},
          {"ca-exercise-a", "ex-3", 3, 17},
          {"ca-exercise-k2", "ex-4", 5, 20},
          {"ca-exercise-b", "ex-5", 20, 25}
        ] do
      record_creation!(batch, id, cost, before)
    end

    {_d, first_live_item} = record_creation!("feed-x", "live-1", 2, 45)
    record_creation!("feed-x", "live-2", 1, 47)
    record_creation!("feed-x", "live-3", 1, 48)

    {:ok, anchor_seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        batch_id: "feed-x",
        outcome: :walk_completed,
        created: 3,
        failures: 0,
        spent_before: 45,
        committed: 49
      })

    {anchor_seq, first_live_item}
  end

  # The reconciled record the verification
  # cross-checks against.
  defp record_reconciled! do
    {:ok, _seq} =
      Log.record_sync(:goldrush_origination_decision, %{
        signal_id: "watermark",
        decision: :would_originate
      })

    assert {:ok, :recorded, _} = SpendReconciled.record_current()
  end

  test "verify/0 carries the witness outcome in its report",
       %{state_path: state_path} do
    start_log!()
    put_witness_path!(state_path)
    {anchor_seq, first_live_item} = record_anchored_chain!()
    record_reconciled!()

    assert {:ok, report} = SpentVerification.verify()
    assert report.spent == 4
    assert report.exercise_spent == 45

    assert report.boundary_witness.outcome == :baseline
    assert report.boundary_witness.observation.status == :established
    assert report.boundary_witness.observation.anchor_cycle_seq == anchor_seq
    assert report.boundary_witness.observation.boundary_item_seq == first_live_item

    # A second verification: the witness reports no
    # change, and the verification still passes.
    assert {:ok, report2} = SpentVerification.verify()
    assert report2.boundary_witness.outcome == :no_change
  end

  test "verify/0 is not gated by a witness error: it rides in a passing report",
       %{state_path: state_path} do
    start_log!()
    put_witness_path!(state_path)
    record_anchored_chain!()
    record_reconciled!()

    # The witness cannot read its prior state: its
    # error must ride in the report while the
    # verification's own verdict and figures stand.
    File.write!(state_path, "corrupt{{{")

    assert {:ok, report} = SpentVerification.verify()
    assert report.spent == 4
    assert report.exercise_spent == 45
    assert report.total_spent == 49

    assert report.boundary_witness.outcome == :error
    assert {:witness_state_unreadable, _detail} = report.boundary_witness.error
  end

  test "verify/0 observes first: an ambiguous flip is recorded on the failing run",
       %{state_path: state_path, events_path: events_path} do
    start_log!()
    put_witness_path!(state_path)
    record_anchored_chain!()
    record_reconciled!()

    assert {:ok, report} = SpentVerification.verify()
    assert report.boundary_witness.outcome == :baseline
    refute File.exists?(events_path)

    # A caller cycle record naming an exercise batch
    # lands: that batch's pre-walk decisions can no
    # longer be presumed exercise, so the derivation
    # flips to ambiguous (prior caller activity). The
    # verification itself now fails — and the witness,
    # invoked first, has still recorded the flip.
    {:ok, _seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        batch_id: "ca-exercise-a",
        outcome: :walk_completed,
        created: 0,
        failures: 0
      })

    assert {:error, {:era_boundary_ambiguous, _detail}} = SpentVerification.verify()

    lines = events_path |> File.read!() |> String.split("\n", trim: true)
    assert length(lines) == 1
    event = Jason.decode!(hd(lines))
    assert event["previous"]["status"] == "established"
    assert event["current"]["status"] == "ambiguous"

    recorded = read_state!(state_path)
    assert recorded["observation"]["status"] == "ambiguous"
  end
end
