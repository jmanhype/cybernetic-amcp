defmodule Cybernetic.Workloads.SDLC.StandingTest do
  @moduledoc """
  B4 wiring leg (2026-12-28): the standing wiring layer
  — delegation to the demotion machine unchanged, the
  one promotion question, and the persistence form the
  workload stores the machine state in. The machine's
  own transitions are pinned in `demotion_test.exs`;
  these tests pin the seam.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Standing

  defp clean_cycle(id) do
    %{
      cycle_id: id,
      admitted: true,
      gate_complete: true,
      hygiene: :pass,
      escapes: 0,
      human_rescues: 0
    }
  end

  test "a fresh standing is graduated and auto-promotable" do
    state = Standing.new()
    assert state.standing == :graduated
    assert Standing.auto_promotable?(state)
  end

  test "an escape event quarantines through the seam and owes an incident" do
    {state, effects} = Standing.apply_event(Standing.new(), {:escape, "esc-1"})

    assert state.standing == :quarantined
    refute Standing.auto_promotable?(state)
    assert effects == [:quarantine, :incident_required]
    assert state.incident_owed
  end

  test "re-graduation through the seam fires only at the z1ca bar" do
    {state, _} = Standing.apply_event(Standing.new(), {:escape, "esc-1"})
    {state, []} = Standing.apply_event(state, {:incident_recorded, "inc-1"})

    # Nine clean cycles: below the bar, still quarantined.
    state =
      Enum.reduce(1..9, state, fn n, acc ->
        {acc, []} = Standing.apply_event(acc, {:cycle, clean_cycle("c#{n}")})
        acc
      end)

    assert state.standing == :quarantined
    refute Standing.auto_promotable?(state)

    # The tenth clean cycle meets the bar.
    {state, effects} = Standing.apply_event(state, {:cycle, clean_cycle("c10")})
    assert effects == [:regraduated]
    assert state.standing == :graduated
    assert Standing.auto_promotable?(state)
  end

  test "serialize/restore round-trips a mid-quarantine state exactly" do
    {state, _} = Standing.apply_event(Standing.new(), {:escape, "esc-1"})
    {state, _} = Standing.apply_event(state, {:incident_recorded, "inc-1"})
    {state, _} = Standing.apply_event(state, {:cycle, clean_cycle("c1")})
    {state, _} = Standing.apply_event(state, {:flake, "flake-1"})

    assert {:ok, restored} = Standing.restore(Standing.serialize(state))
    assert restored == state
  end

  test "the unrestorable fallback is quarantined with an incident owed and nothing trusted" do
    fallback = Standing.unrestorable_fallback()
    assert fallback.standing == :quarantined
    assert fallback.incident_owed == true
    assert fallback.window == []
    assert fallback.recorded_incidents == MapSet.new()
    refute Standing.auto_promotable?(fallback)
  end

  test "serialize/restore round-trips the fresh state" do
    assert {:ok, restored} = Standing.restore(Standing.serialize(Standing.new()))
    assert restored == Standing.new()
  end

  test "restore answers :error for anything malformed, never a partial state" do
    good = Standing.serialize(Standing.new())

    assert Standing.restore(nil) == :error
    assert Standing.restore(%{}) == :error
    assert Standing.restore("quarantined") == :error
    assert Standing.restore(%{good | standing: :bogus}) == :error
    assert Standing.restore(%{good | demotions: -1}) == :error
    assert Standing.restore(%{good | incident_owed: "yes"}) == :error
    assert Standing.restore(%{good | incident_ref: 42}) == :error
    assert Standing.restore(%{good | recorded_incidents: ["ok", 42]}) == :error
    assert Standing.restore(%{good | last_demotion: %{kind: :meteor, ref: "x"}}) == :error

    bad_cycle = %{clean_cycle("bad") | escapes: -1}
    assert Standing.restore(%{good | window: [bad_cycle]}) == :error

    float_cycle = %{clean_cycle("bad") | human_rescues: 0.5}
    assert Standing.restore(%{good | window: [float_cycle]}) == :error
  end
end
