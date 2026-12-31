defmodule Cybernetic.Workloads.DemotionTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Demotion

  defp clean(id) do
    %{
      cycle_id: id,
      admitted: true,
      gate_complete: true,
      hygiene: :pass,
      escapes: 0,
      human_rescues: 0
    }
  end

  defp feed_cycles(state, cycles) do
    Enum.reduce(cycles, {state, []}, fn cycle, {state, _effects} ->
      Demotion.transition(state, {:cycle, cycle})
    end)
  end

  defp clean_cycles(n, prefix \\ "c") do
    Enum.map(1..n, fn i -> clean("#{prefix}-#{i}") end)
  end

  test "a fresh subject is graduated with no obligations" do
    state = Demotion.new()

    assert state.standing == :graduated
    assert state.window == []
    assert state.incident_ref == nil
    assert state.incident_owed == false
    assert state.recorded_incidents == MapSet.new()
    assert state.demotions == 0
    assert state.last_demotion == nil
  end

  test "an escape demotes from graduated: quarantine + incident owed" do
    {state, effects} = Demotion.transition(Demotion.new(), {:escape, "audit-123"})

    assert state.standing == :quarantined
    assert effects == [:quarantine, :incident_required]
    assert state.incident_owed == true
    assert state.demotions == 1
    assert state.last_demotion == %{kind: :escape, ref: "audit-123"}
    assert state.window == []
  end

  test "a flake demotes from graduated on the same terms" do
    {state, effects} = Demotion.transition(Demotion.new(), {:flake, "cycle-9"})

    assert state.standing == :quarantined
    assert effects == [:quarantine, :incident_required]
    assert state.last_demotion == %{kind: :flake, ref: "cycle-9"}
  end

  test "ordinary cycles while graduated change nothing" do
    state = Demotion.new()
    assert {^state, []} = Demotion.transition(state, {:cycle, clean("c-1")})
  end

  test "recording an incident while graduated is bookkeeping only" do
    {state, effects} = Demotion.transition(Demotion.new(), {:incident_recorded, "inc-1"})

    assert state.standing == :graduated
    assert state.incident_ref == "inc-1"
    assert effects == []
  end

  test "the full path back: incident + 10 clean cycles re-graduates, not 9" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, []} = Demotion.transition(state, {:incident_recorded, "inc-1"})

    {state, []} = feed_cycles(state, clean_cycles(9))
    assert state.standing == :quarantined
    assert length(state.window) == 9

    {state, effects} = Demotion.transition(state, {:cycle, clean("c-10")})
    assert state.standing == :graduated
    assert effects == [:regraduated]
    assert state.window == []
    assert state.incident_owed == false
  end

  test "a full streak without the incident does not re-graduate; the incident then completes it" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, []} = feed_cycles(state, clean_cycles(10))
    assert state.standing == :quarantined

    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    assert state.standing == :graduated
    assert effects == [:regraduated]
  end

  test "a rescued cycle breaks the streak; the count restarts" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = feed_cycles(state, clean_cycles(7, "a"))

    rescued = %{clean("r-1") | human_rescues: 1}
    {state, []} = Demotion.transition(state, {:cycle, rescued})

    {state, []} = feed_cycles(state, clean_cycles(9, "b"))
    assert state.standing == :quarantined

    {state, [:regraduated]} = Demotion.transition(state, {:cycle, clean("b-10")})
    assert state.standing == :graduated
  end

  test "no_work cycles during quarantine neither count nor break" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = feed_cycles(state, clean_cycles(5, "a"))

    no_work = %{clean("nw") | admitted: false, gate_complete: false}
    {state, []} = Demotion.transition(state, {:cycle, no_work})

    {state, [:regraduated]} = feed_cycles(state, clean_cycles(5, "b"))
    assert state.standing == :graduated
  end

  test "an escape during quarantine resets the window and re-arms the incident" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = feed_cycles(state, clean_cycles(5, "a"))

    {state, effects} = Demotion.transition(state, {:escape, "audit-2"})
    assert state.standing == :quarantined
    assert effects == [:incident_required]
    assert state.window == []
    assert state.demotions == 2
    assert state.incident_owed == true

    # The first incident no longer covers the case: a
    # full streak alone cannot re-graduate now.
    {state, []} = feed_cycles(state, clean_cycles(10, "b"))
    assert state.standing == :quarantined

    {state, [:regraduated]} = Demotion.transition(state, {:incident_recorded, "inc-2"})
    assert state.standing == :graduated
    assert state.incident_ref == "inc-2"
  end

  test "a flake during quarantine resets the window but not the incident" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = feed_cycles(state, clean_cycles(6, "a"))

    {state, effects} = Demotion.transition(state, {:flake, "cycle-77"})
    assert state.standing == :quarantined
    assert effects == []
    assert state.window == []
    assert state.incident_owed == false
    assert state.demotions == 1
    assert state.last_demotion == %{kind: :flake, ref: "cycle-77"}

    {state, [:regraduated]} = feed_cycles(state, clean_cycles(10, "b"))
    assert state.standing == :graduated
  end

  test "an escape-carrying cycle demotes and is consumed, not windowed" do
    escape_cycle = %{clean("bad-1") | escapes: 1}
    {state, effects} = Demotion.transition(Demotion.new(), {:cycle, escape_cycle})

    assert state.standing == :quarantined
    assert effects == [:quarantine, :incident_required]
    assert state.last_demotion == %{kind: :escape, ref: "bad-1"}
    assert state.window == []

    # And the way back is open: incident + a clean
    # streak re-graduates (no life sentence).
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, [:regraduated]} = feed_cycles(state, clean_cycles(10))
    assert state.standing == :graduated
  end

  test "an escape-carrying cycle during quarantine resets and re-arms" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = feed_cycles(state, clean_cycles(4, "a"))

    escape_cycle = %{clean("bad-2") | escapes: 2}
    {state, effects} = Demotion.transition(state, {:cycle, escape_cycle})

    assert state.standing == :quarantined
    assert effects == [:incident_required]
    assert state.window == []
    assert state.incident_owed == true
    assert state.demotions == 2
  end

  test "malformed events raise instead of defaulting" do
    assert_raise FunctionClauseError, fn ->
      Demotion.transition(Demotion.new(), {:unknown_event, "x"})
    end

    assert_raise MatchError, fn ->
      Demotion.transition(Demotion.new(), {:cycle, %{escapes: 1}})
    end
  end

  test "malformed cycle evidence raises while GRADUATED, not only in quarantine" do
    assert_raise MatchError, fn ->
      Demotion.transition(Demotion.new(), {:cycle, %{}})
    end

    assert_raise ArgumentError, fn ->
      Demotion.transition(Demotion.new(), {:cycle, "garbage"})
    end
  end

  test "a mistyped escape count raises instead of slipping past the graduated no-op" do
    float_escape = %{clean("bad-3") | escapes: 1.0}

    assert_raise ArgumentError, fn ->
      Demotion.transition(Demotion.new(), {:cycle, float_escape})
    end

    string_escape = %{clean("bad-4") | escapes: "1"}

    assert_raise ArgumentError, fn ->
      Demotion.transition(Demotion.new(), {:cycle, string_escape})
    end
  end

  test "replaying the first incident does not discharge a re-armed obligation" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = Demotion.transition(state, {:escape, "audit-2"})
    assert state.incident_owed == true

    # The replay: same ref, obligation re-armed — no discharge.
    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    assert effects == []
    assert state.incident_owed == true
    assert state.standing == :quarantined

    # A full streak cannot re-graduate over the replay.
    {state, []} = feed_cycles(state, clean_cycles(10, "b"))
    assert state.standing == :quarantined

    # A NEW incident for the second escape discharges.
    {state, [:regraduated]} = Demotion.transition(state, {:incident_recorded, "inc-2"})
    assert state.standing == :graduated
    assert state.incident_ref == "inc-2"
  end

  test "re-recording the same incident while NOT re-armed is idempotent" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "audit-1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})

    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    assert effects == []
    assert state.incident_owed == false
    assert state.incident_ref == "inc-1"
  end

  test "counterexample 1: replaying an OLDER incident ref does not discharge a re-armed obligation" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "a1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = Demotion.transition(state, {:escape, "a2"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-2"})
    assert state.incident_ref == "inc-2"

    {state, _} = Demotion.transition(state, {:escape, "a3"})
    assert state.incident_owed == true

    # inc-1 is not the latest ref — a latest-only guard
    # would let it discharge. The recorded-set rule does not.
    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    assert effects == []
    assert state.incident_owed == true
    assert state.incident_ref == "inc-2"

    {state, []} = feed_cycles(state, clean_cycles(10, "b"))
    assert state.standing == :quarantined

    {state, [:regraduated]} = Demotion.transition(state, {:incident_recorded, "inc-3"})
    assert state.standing == :graduated
  end

  test "counterexample 2: a late duplicate cannot rewind incident_ref to arm a later replay" do
    {state, _} = Demotion.transition(Demotion.new(), {:escape, "a1"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    {state, _} = Demotion.transition(state, {:escape, "a2"})
    {state, _} = Demotion.transition(state, {:incident_recorded, "inc-2"})

    # Late duplicate of inc-1, nothing owed: a no-op
    # that must NOT rewind incident_ref back to inc-1.
    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-1"})
    assert effects == []
    assert state.incident_ref == "inc-2"
    assert state.incident_owed == false

    {state, _} = Demotion.transition(state, {:escape, "a3"})
    assert state.incident_owed == true

    # The replay this setup was arming: inc-2, already
    # on record, must not discharge either.
    {state, effects} = Demotion.transition(state, {:incident_recorded, "inc-2"})
    assert effects == []
    assert state.incident_owed == true

    {state, []} = feed_cycles(state, clean_cycles(10, "b"))
    assert state.standing == :quarantined

    {state, [:regraduated]} = Demotion.transition(state, {:incident_recorded, "inc-3"})
    assert state.standing == :graduated
  end
end
