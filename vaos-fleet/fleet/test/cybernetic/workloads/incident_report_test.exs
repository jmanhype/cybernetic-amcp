defmodule Cybernetic.Workloads.IncidentReportTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Demotion
  alias Cybernetic.Workloads.SDLC.IncidentReport

  defp escape(ref, standing_before \\ :graduated) do
    %{kind: :escape, ref: ref, standing_before: standing_before}
  end

  defp flake(ref, standing_before \\ :graduated) do
    %{kind: :flake, ref: ref, standing_before: standing_before}
  end

  test "a single escape from graduated: listed, covered, armed" do
    report = IncidentReport.build([escape("audit-123")], "inc-1")

    assert report.type == :standing_incident_report
    assert report.ref == "inc-1"
    assert report.covers == ["audit-123"]
    assert report.demotion_count == 1
    assert report.armed_count == 1
    assert report.quarantine_internal_flakes == []

    assert [
             %{
               kind: :escape,
               ref: "audit-123",
               standing_before: :graduated,
               armed_incident: true,
               quarantine_internal: false
             }
           ] = report.demotions
  end

  test "every demotion since the last discharge is listed and covered, in order" do
    history = [escape("e-1"), escape("e-2", :quarantined), flake("f-1", :quarantined)]
    report = IncidentReport.build(history, "inc-2")

    assert report.covers == ["e-1", "e-2", "f-1"]
    assert report.demotion_count == 3
    assert Enum.map(report.demotions, & &1.ref) == ["e-1", "e-2", "f-1"]
  end

  test "armed derivation matches the machine's transition table" do
    # escape arms from either standing; flake arms only from graduated.
    assert IncidentReport.armed_incident?(escape("e", :graduated)) == true
    assert IncidentReport.armed_incident?(escape("e", :quarantined)) == true
    assert IncidentReport.armed_incident?(flake("f", :graduated)) == true
    assert IncidentReport.armed_incident?(flake("f", :quarantined)) == false
  end

  test "armed flags agree with the machine's own effects, event for event" do
    # The cross-component control: feed the same events to the
    # demotion machine and check the report's derived armed flags
    # against the :incident_required effects the machine emits.
    events = [
      {:escape, "e-1"},
      {:escape, "e-2"},
      {:flake, "f-1"},
      {:incident_recorded, "inc-x"},
      {:flake, "f-2"}
    ]

    {_state, machine_armed} =
      Enum.reduce(events, {Demotion.new(), []}, fn
        {:incident_recorded, _ref} = event, {state, acc} ->
          {state, _effects} = Demotion.transition(state, event)
          {state, acc}

        {kind, ref} = event, {state, acc} ->
          standing_before = state.standing
          {state, effects} = Demotion.transition(state, event)

          record = %{
            kind: kind,
            ref: ref,
            standing_before: standing_before,
            machine_armed: :incident_required in effects
          }

          {state, acc ++ [record]}
      end)

    assert length(machine_armed) == 4

    Enum.each(machine_armed, fn record ->
      demotion = Map.take(record, [:kind, :ref, :standing_before])
      assert IncidentReport.armed_incident?(demotion) == record.machine_armed
    end)
  end

  test "a flake from :graduated arms on the machine, and the report agrees" do
    # The fourth arming case, exercised against the machine
    # itself (Leg TH delta round, curing the review's
    # coverage basis): a fresh machine stands :graduated,
    # so its first flake must quarantine AND require an
    # incident — and the report's derivation must agree.
    machine = Demotion.new()
    assert machine.standing == :graduated

    {machine, effects} = Demotion.transition(machine, {:flake, "flake-grad-1"})
    assert machine.standing == :quarantined
    assert :quarantine in effects
    assert :incident_required in effects

    demotion = flake("flake-grad-1", :graduated)
    assert IncidentReport.armed_incident?(demotion) == true

    report = IncidentReport.build([demotion], "incident-flake-grad")
    assert [%{armed_incident: true, quarantine_internal: false}] = report.demotions
    assert report.armed_count == 1
  end

  test "a quarantine-internal flake surfaces in the report and arms nothing" do
    history = [escape("e-1"), flake("f-9", :quarantined)]
    report = IncidentReport.build(history, "inc-3")

    assert report.quarantine_internal_flakes == ["f-9"]
    assert report.armed_count == 1
    assert report.covers == ["e-1", "f-9"]

    assert %{
             ref: "f-9",
             armed_incident: false,
             quarantine_internal: true
           } = Enum.find(report.demotions, &(&1.ref == "f-9"))
  end

  test "a built report satisfies the discharge predicate against its own history" do
    history = [escape("e-1"), flake("f-1"), escape("e-2", :quarantined)]
    report = IncidentReport.build(history, "inc-4")

    assert IncidentReport.covers_all?(report.covers, history)
  end

  test "covers_all?/2 refuses a partial cover and accepts a superset" do
    history = [escape("e-1"), escape("e-2", :quarantined)]

    assert IncidentReport.covers_all?(["e-1", "e-2"], history)
    assert IncidentReport.covers_all?(["e-0", "e-1", "e-2"], history)
    refute IncidentReport.covers_all?(["e-1"], history)
    refute IncidentReport.covers_all?([], history)
  end

  test "a redelivered demotion ref is covered once" do
    history = [escape("e-1"), escape("e-1")]
    report = IncidentReport.build(history, "inc-5")

    assert report.covers == ["e-1"]
    assert report.demotion_count == 2
    assert IncidentReport.covers_all?(report.covers, history)
  end

  test "an empty history raises: a report covering nothing discharges nothing" do
    assert_raise ArgumentError, ~r/no demotions since the last discharge/, fn ->
      IncidentReport.build([], "inc-6")
    end
  end

  test "a non-binary report ref raises" do
    assert_raise ArgumentError, ~r/ref must be a binary/, fn ->
      IncidentReport.build([escape("e-1")], :inc_7)
    end
  end

  test "malformed demotion records raise before any field is read" do
    assert_raise ArgumentError, ~r/kind must be one of/, fn ->
      IncidentReport.build([%{kind: :breach, ref: "x", standing_before: :graduated}], "inc-8")
    end

    assert_raise ArgumentError, ~r/ref must be a binary/, fn ->
      IncidentReport.build([%{kind: :escape, ref: 42, standing_before: :graduated}], "inc-8")
    end

    assert_raise ArgumentError, ~r/standing_before must be one of/, fn ->
      IncidentReport.build([%{kind: :escape, ref: "x", standing_before: :demoted}], "inc-8")
    end

    assert_raise MatchError, fn ->
      IncidentReport.build([%{kind: :escape, ref: "x"}], "inc-8")
    end

    assert_raise ArgumentError, ~r/must be a map/, fn ->
      IncidentReport.build([:not_a_map], "inc-8")
    end
  end

  test "covers_all?/2 validates the history it judges" do
    assert_raise ArgumentError, ~r/kind must be one of/, fn ->
      IncidentReport.covers_all?(["x"], [%{kind: :breach, ref: "x", standing_before: :graduated}])
    end
  end

  @tag :tmp_dir
  test "write_record/2 writes the BootGate-pattern JSON record beside the directory", %{
    tmp_dir: tmp_dir
  } do
    audit_dir = Path.join(tmp_dir, "audit")
    File.mkdir_p!(audit_dir)

    history = [escape("e-1"), flake("f-9", :quarantined)]
    report = IncidentReport.build(history, "inc-9")

    path = IncidentReport.write_record(audit_dir, report)

    assert is_binary(path)
    assert Path.dirname(path) == tmp_dir
    assert Path.basename(path) =~ ~r/^standing-incident-\d+-[0-9a-f]{8}\.json$/

    record = path |> File.read!() |> Jason.decode!()

    assert record["type"] == "standing_incident_report"
    assert record["ref"] == "inc-9"
    assert record["covers"] == ["e-1", "f-9"]
    assert record["demotion_count"] == 2
    assert record["armed_count"] == 1
    assert record["quarantine_internal_flakes"] == ["f-9"]
    assert record["generated_at"] =~ ~r/^\d{4}-\d{2}-\d{2}T/

    assert [
             %{"kind" => "escape", "ref" => "e-1", "standing_before" => "graduated"},
             %{
               "kind" => "flake",
               "ref" => "f-9",
               "standing_before" => "quarantined",
               "quarantine_internal" => true
             }
           ] = record["demotions"]
  end

  test "write_record/2 is best-effort: an unwritable destination returns nil, never raises" do
    report = IncidentReport.build([escape("e-1")], "inc-10")
    missing_dir = Path.join(System.tmp_dir!(), "no-such-dir-#{System.unique_integer([:positive])}/audit")

    assert IncidentReport.write_record(missing_dir, report) == nil
  end
end
