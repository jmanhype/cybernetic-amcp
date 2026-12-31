defmodule Cybernetic.Workloads.SDLC.Regraduation do
  @moduledoc """
  UNI-z1ca (B4, opened 2026-12-26): the re-graduation
  thresholds — the exit conditions of the demotion state
  machine (UNI-787h, `Cybernetic.Workloads.SDLC.Demotion`)
  — as pure threshold logic over recorded cycle evidence.

  The story (UNI-nw0w): an escape or a flake demotes and
  quarantines; the subject re-graduates **on evidence**.
  This module is the definition of that evidence. It
  holds no state and performs no writes: given the cycle
  evidence recorded since a demotion, it says whether
  the bar is met, and when it is not, exactly which limb
  is short — the shortfall is the result, not a detail.

  A **clean cycle** is one piece of evidence with every
  limb green:

    * `admitted: true` and `gate_complete: true` — the
      cycle actually ran the gate stack to a verdict
      (a `no_work`, prep-failed, or gate-incomplete
      cycle is absence of evidence, never a clean
      cycle);
    * `hygiene: :pass` — the UNI-dwaz machine hygiene
      check (`MachineHygiene.check/2`) certified the
      cycle's diff: zero assertions removed, nothing
      disabled, whole patch seen. A cycle whose hygiene
      was never machine-checked (`:not_run`) or that a
      human had to judge (`:human_required`) is not
      clean: re-graduation is a machine-evidence claim,
      and a human-judged cycle is evidence about the
      human path, not about unattended standing;
    * `escapes: 0` — nothing the gates were supposed to
      catch got through on this cycle;
    * `human_rescues: 0` — the cycle needed no human
      rescue. A rescued cycle is positive evidence the
      autonomy needed a human, so it does not merely
      fail to count: it **breaks the streak** (below).

  The **bar** (threshold values are policy; this leg
  proposes them, the seats review them, Jay rules any
  change — they are constants here, not config, so a
  change is a reviewed code change):

    * a streak of **10 consecutive clean cycles** —
      the fleet's standing evidence quantum: the dwaz
      wiring precondition is >=10 admitted cycles /
      0 escapes, and UNI-jkpd's unattended bar was
      10/10 on the same shape of evidence;
    * **0 escapes across the whole window** since the
      demotion (not just inside the streak): an escape
      is the demoting event itself recurring, and no
      streak built on either side of one certifies
      anything;
    * the demotion's **incident recorded** — the state
      machine owes an incident on every demotion
      (UNI-lgj8 builds the report in Leg TH); a subject
      whose incident was never recorded has an open
      obligation, not a re-graduation case.

  Streak semantics: the streak counts consecutive clean
  cycles at the **end** of the window. A dirty evidence
  cycle resets it to zero. A cycle that is not admitted
  or not gate-complete is normally transparent — it
  neither builds nor breaks the streak — with two
  fail-closed exceptions: a non-evidence cycle that
  records a **human rescue** or a hygiene **`:fail`**
  verdict resets the streak too. The case most likely
  to need a human is the one where the gate stack
  could not finish; skipping that cycle would let a
  re-graduation certify straight over the rescue that
  interrupted it. (Leg TG cure, Opus seat.)

  Evidence is **validated, never trusted**:
  `validate!/1` requires the full record shape — all
  six keys, a binary `cycle_id`, boolean `admitted` /
  `gate_complete`, `hygiene` in the four named values,
  and non-negative **integer** `escapes` /
  `human_rescues`. `evaluate/2` and `clean_cycle?/1`
  validate every record they touch; a malformed record
  (a negative or float escape count above all — one
  that could cancel a real escape in the sum, or slip
  past a `> 0` guard) raises instead of being read.

  **Wired (B4 wiring leg, 2026-12-28).** The demotion
  state machine this module serves is wired into the
  SDLC workload's standing (see
  `Cybernetic.Workloads.SDLC.Standing`): a `:meets`
  verdict now restores auto-promotion for real, by
  lifting the promotion hold a demotion imposed. The
  thresholds are unchanged — the bar is load-bearing
  exactly as defined here, and a change to it is still
  a reviewed code change, never config drift.
  """

  @required_clean_streak 10

  @type cycle_evidence :: %{
          required(:cycle_id) => String.t(),
          required(:admitted) => boolean(),
          required(:gate_complete) => boolean(),
          required(:hygiene) => :pass | :human_required | :fail | :not_run,
          required(:escapes) => non_neg_integer(),
          required(:human_rescues) => non_neg_integer()
        }

  @type evaluation :: %{
          meets?: boolean(),
          clean_streak: non_neg_integer(),
          required_clean_streak: pos_integer(),
          escapes_in_window: non_neg_integer(),
          incident_recorded?: boolean(),
          reasons: [atom()]
        }

  @doc "The proposed clean-streak threshold (policy; see moduledoc)."
  @spec required_clean_streak() :: pos_integer()
  def required_clean_streak, do: @required_clean_streak

  @hygiene_values [:pass, :human_required, :fail, :not_run]

  @doc """
  Validate one cycle-evidence record's shape, returning
  it unchanged. Raises `MatchError` on a missing key or
  a non-map, `ArgumentError` on a wrong-typed or
  out-of-range value. Every public reader in this
  module — and the demotion state machine, which shares
  this function rather than copying it — validates
  before reading a single field.
  """
  @spec validate!(cycle_evidence()) :: cycle_evidence()
  def validate!(cycle) when is_map(cycle) do
    %{
      cycle_id: cycle_id,
      admitted: admitted,
      gate_complete: gate_complete,
      hygiene: hygiene,
      escapes: escapes,
      human_rescues: human_rescues
    } = cycle

    cond do
      not is_binary(cycle_id) ->
        raise ArgumentError, "cycle evidence: cycle_id must be a binary"

      not is_boolean(admitted) ->
        raise ArgumentError, "cycle evidence: admitted must be a boolean"

      not is_boolean(gate_complete) ->
        raise ArgumentError, "cycle evidence: gate_complete must be a boolean"

      hygiene not in @hygiene_values ->
        raise ArgumentError,
              "cycle evidence: hygiene must be one of #{inspect(@hygiene_values)}"

      not (is_integer(escapes) and escapes >= 0) ->
        raise ArgumentError, "cycle evidence: escapes must be a non-negative integer"

      not (is_integer(human_rescues) and human_rescues >= 0) ->
        raise ArgumentError, "cycle evidence: human_rescues must be a non-negative integer"

      true ->
        cycle
    end
  end

  def validate!(other) do
    raise ArgumentError, "cycle evidence must be a map, got: #{inspect(other)}"
  end

  @doc """
  Is one cycle-evidence record clean? The single
  definition, shared by the demotion state machine —
  never copied. Validates the record first.
  """
  @spec clean_cycle?(cycle_evidence()) :: boolean()
  def clean_cycle?(cycle) do
    cycle = validate!(cycle)

    cycle.admitted == true and cycle.gate_complete == true and
      cycle.hygiene == :pass and cycle.escapes == 0 and
      cycle.human_rescues == 0
  end

  @doc """
  Does this cycle count as evidence at all? Only an
  admitted, gate-complete cycle says anything about
  unattended standing; every other cycle is skipped by
  the streak, in both directions — except the two
  fail-closed cases in `breaks_streak?/1`.
  """
  @spec evidence?(cycle_evidence()) :: boolean()
  def evidence?(cycle) do
    cycle = validate!(cycle)
    cycle.admitted == true and cycle.gate_complete == true
  end

  @doc """
  Does this cycle reset the clean streak without being
  a clean candidate itself? True for any dirty evidence
  cycle, and — fail-closed — for a non-evidence cycle
  that records a human rescue or a hygiene `:fail`:
  both are positive evidence against unattended
  standing, recorded on exactly the cycles (gate stack
  could not finish) a plain skip would hide.
  """
  @spec breaks_streak?(cycle_evidence()) :: boolean()
  def breaks_streak?(cycle) do
    cycle = validate!(cycle)

    cond do
      evidence?(cycle) -> not clean_cycle?(cycle)
      cycle.human_rescues > 0 -> true
      cycle.hygiene == :fail -> true
      true -> false
    end
  end

  @doc """
  Evaluate the window of cycle evidence recorded since
  a demotion against the re-graduation bar.

  `cycles` is in chronological order (oldest first).
  `incident_recorded?` says whether the demotion's
  incident obligation has been discharged. Returns the
  evaluation map described in the moduledoc; `reasons`
  names every unmet limb (`:clean_streak_short`,
  `:escapes_in_window`, `:incident_not_recorded`) and
  is empty exactly when `meets?` is true.
  """
  @spec evaluate([cycle_evidence()], boolean()) :: evaluation()
  def evaluate(cycles, incident_recorded?)
      when is_list(cycles) and is_boolean(incident_recorded?) do
    Enum.each(cycles, &validate!/1)
    streak = clean_streak(cycles)
    escapes = Enum.sum(Enum.map(cycles, & &1.escapes))

    reasons =
      []
      |> add_if(streak < @required_clean_streak, :clean_streak_short)
      |> add_if(escapes > 0, :escapes_in_window)
      |> add_if(not incident_recorded?, :incident_not_recorded)

    %{
      meets?: reasons == [],
      clean_streak: streak,
      required_clean_streak: @required_clean_streak,
      escapes_in_window: escapes,
      incident_recorded?: incident_recorded?,
      reasons: reasons
    }
  end

  # Consecutive clean cycles at the end of the window.
  # A clean evidence cycle extends the streak; any
  # streak-breaking cycle (dirty evidence, or a
  # non-evidence cycle carrying a rescue / hygiene
  # :fail) resets it; every other non-evidence cycle
  # is transparent.
  defp clean_streak(cycles) do
    Enum.reduce(cycles, 0, fn cycle, streak ->
      cond do
        evidence?(cycle) and clean_cycle?(cycle) -> streak + 1
        breaks_streak?(cycle) -> 0
        true -> streak
      end
    end)
  end

  defp add_if(reasons, true, reason), do: reasons ++ [reason]
  defp add_if(reasons, false, _reason), do: reasons
end
