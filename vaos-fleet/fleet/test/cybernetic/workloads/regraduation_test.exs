defmodule Cybernetic.Workloads.RegraduationTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Regraduation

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

  defp clean_cycles(n, prefix \\ "c") do
    Enum.map(1..n, fn i -> clean("#{prefix}-#{i}") end)
  end

  describe "clean_cycle?/1 — every limb is load-bearing" do
    test "the all-green record is clean" do
      assert Regraduation.clean_cycle?(clean("x"))
    end

    test "not admitted is not clean" do
      refute Regraduation.clean_cycle?(%{clean("x") | admitted: false})
    end

    test "gate-incomplete is not clean" do
      refute Regraduation.clean_cycle?(%{clean("x") | gate_complete: false})
    end

    test "hygiene short of a machine pass is not clean" do
      for hygiene <- [:human_required, :fail, :not_run] do
        refute Regraduation.clean_cycle?(%{clean("x") | hygiene: hygiene}),
               "hygiene #{hygiene} must not be clean"
      end
    end

    test "one escape is not clean" do
      refute Regraduation.clean_cycle?(%{clean("x") | escapes: 1})
    end

    test "one human rescue is not clean" do
      refute Regraduation.clean_cycle?(%{clean("x") | human_rescues: 1})
    end
  end

  describe "evidence?/1" do
    test "admitted + gate-complete counts; anything less is skipped" do
      assert Regraduation.evidence?(clean("x"))
      refute Regraduation.evidence?(%{clean("x") | admitted: false})
      refute Regraduation.evidence?(%{clean("x") | gate_complete: false})
    end
  end

  describe "evaluate/2" do
    test "an empty window meets nothing; the shortfall is named" do
      result = Regraduation.evaluate([], true)

      refute result.meets?
      assert result.clean_streak == 0
      assert result.required_clean_streak == 10
      assert result.escapes_in_window == 0
      assert result.reasons == [:clean_streak_short]
    end

    test "10 clean cycles + incident recorded meets the bar exactly" do
      result = Regraduation.evaluate(clean_cycles(10), true)

      assert result.meets?
      assert result.clean_streak == 10
      assert result.reasons == []
    end

    test "9 clean cycles is one short, and says so" do
      result = Regraduation.evaluate(clean_cycles(9), true)

      refute result.meets?
      assert result.clean_streak == 9
      assert result.reasons == [:clean_streak_short]
    end

    test "the incident limb binds even with a full streak" do
      result = Regraduation.evaluate(clean_cycles(10), false)

      refute result.meets?
      assert result.clean_streak == 10
      assert result.reasons == [:incident_not_recorded]
    end

    test "an escape anywhere in the window binds even under a full trailing streak" do
      escape = %{clean("esc") | escapes: 1}
      result = Regraduation.evaluate([escape] ++ clean_cycles(10), true)

      refute result.meets?
      assert result.clean_streak == 10
      assert result.escapes_in_window == 1
      assert result.reasons == [:escapes_in_window]
    end

    test "escapes are summed over the whole window, including non-evidence cycles" do
      no_work_escape = %{clean("nw") | admitted: false, escapes: 2}
      result = Regraduation.evaluate(clean_cycles(10) ++ [no_work_escape], true)

      refute result.meets?
      assert result.escapes_in_window == 2
      assert result.reasons == [:escapes_in_window]
    end

    test "a dirty evidence cycle at the end resets the streak to zero" do
      rescued = %{clean("r") | human_rescues: 1}
      result = Regraduation.evaluate(clean_cycles(10) ++ [rescued], true)

      refute result.meets?
      assert result.clean_streak == 0
      assert result.reasons == [:clean_streak_short]
    end

    test "a dirty cycle mid-window leaves only the trailing streak" do
      dirty = %{clean("d") | hygiene: :human_required}
      cycles = clean_cycles(6, "a") ++ [dirty] ++ clean_cycles(4, "b")
      result = Regraduation.evaluate(cycles, true)

      refute result.meets?
      assert result.clean_streak == 4
    end

    test "non-evidence cycles neither build nor break the streak" do
      no_work = %{clean("nw") | admitted: false, gate_complete: false}
      cycles = clean_cycles(5, "a") ++ [no_work] ++ clean_cycles(5, "b")
      result = Regraduation.evaluate(cycles, true)

      assert result.meets?
      assert result.clean_streak == 10
    end

    test "all three limbs can be unmet at once, all named" do
      escape = %{clean("esc") | escapes: 1}
      result = Regraduation.evaluate([escape] ++ clean_cycles(3), false)

      refute result.meets?
      assert result.reasons == [:clean_streak_short, :escapes_in_window, :incident_not_recorded]
    end
  end

  describe "validate!/1 — evidence is validated, never trusted" do
    test "a well-formed record passes through unchanged" do
      assert Regraduation.validate!(clean("x")) == clean("x")
    end

    test "a missing key raises" do
      assert_raise MatchError, fn -> Regraduation.validate!(%{escapes: 1}) end
    end

    test "a non-map raises" do
      assert_raise ArgumentError, fn -> Regraduation.validate!("garbage") end
    end

    test "an unknown hygiene value raises" do
      assert_raise ArgumentError, fn ->
        Regraduation.validate!(%{clean("x") | hygiene: :unknown})
      end
    end

    test "a negative escape count raises — it could cancel a real escape in the sum" do
      poisoned = %{clean("p") | escapes: -1}

      assert_raise ArgumentError, fn -> Regraduation.evaluate([poisoned], true) end
      assert_raise ArgumentError, fn -> Regraduation.clean_cycle?(poisoned) end
    end

    test "a float escape count raises — it could slip past a > 0 guard" do
      poisoned = %{clean("p") | escapes: 1.0}

      assert_raise ArgumentError, fn -> Regraduation.evaluate([poisoned], true) end
      assert_raise ArgumentError, fn -> Regraduation.clean_cycle?(poisoned) end
    end

    test "a negative rescue count raises" do
      assert_raise ArgumentError, fn ->
        Regraduation.validate!(%{clean("x") | human_rescues: -1})
      end
    end
  end

  describe "streak-breaking on non-evidence cycles (fail-closed)" do
    test "a rescued gate-incomplete cycle mid-window resets the streak" do
      interrupted = %{clean("int") | gate_complete: false, human_rescues: 1}
      cycles = clean_cycles(5, "a") ++ [interrupted] ++ clean_cycles(5, "b")
      result = Regraduation.evaluate(cycles, true)

      refute result.meets?
      assert result.clean_streak == 5
      assert result.reasons == [:clean_streak_short]
    end

    test "a hygiene :fail on a non-evidence cycle resets the streak" do
      failed = %{clean("f") | admitted: false, hygiene: :fail}
      cycles = clean_cycles(5, "a") ++ [failed] ++ clean_cycles(5, "b")
      result = Regraduation.evaluate(cycles, true)

      refute result.meets?
      assert result.clean_streak == 5
    end

    test "a quiet non-evidence cycle (no rescue, no verdict) stays transparent" do
      quiet = %{clean("q") | admitted: false, gate_complete: false, hygiene: :not_run}
      cycles = clean_cycles(5, "a") ++ [quiet] ++ clean_cycles(5, "b")

      assert Regraduation.evaluate(cycles, true).meets?
    end
  end
end
