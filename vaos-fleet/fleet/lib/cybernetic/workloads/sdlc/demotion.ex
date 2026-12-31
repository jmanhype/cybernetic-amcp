defmodule Cybernetic.Workloads.SDLC.Demotion do
  @moduledoc """
  UNI-787h (B4, opened 2026-12-26): the demotion state
  machine — the internal half of UNI-nw0w
  (auto-demotion/incident). Its exit conditions are
  UNI-z1ca (`Cybernetic.Workloads.SDLC.Regraduation`);
  the two items are one design, per the B4 opening map.

  The story (UNI-nw0w acceptance): **escape/flake
  demotes, quarantines, incident, re-graduates on
  evidence.** The subject is the fleet's unattended
  standing — the standing that lets gate-verified work
  promote without a human in the loop. The machine has
  two standings:

    * `:graduated` — full standing. Work flows.
    * `:quarantined` — demoted. The machine performs
      no act itself (see "pure" below); the `:quarantine`
      effect it returns is the instruction a future
      wiring acts on: auto-promotion stops until this
      machine says `:regraduated`.

  Events are recorded evidence, fed in by the caller:

    * `{:escape, ref}` — something the gates exist to
      catch got through: a promoted diff later found to
      have removed assertions the hygiene gate should
      have flagged, a red main attributable to a
      promoted patch, a gate bypass discovered after
      the fact. An escape **demotes from any standing**
      and, from `:quarantined`, resets the evidence
      window and re-arms the incident obligation (a
      second escape is a second incident, not a footnote
      to the first).
    * `{:flake, ref}` — a nondeterministic failure: the
      same code passing and failing across runs with no
      change in between. A flake demotes from
      `:graduated` on the story's plain text — a gate
      stack that flakes cannot certify determinism,
      which is the thing standing rests on. From
      `:quarantined` a flake resets the evidence window
      (the window's cycles were measured against a
      flaky stack) but does not re-arm the incident:
      the flake is recorded in the demotion history,
      and the standing incident covers the quarantine.
    * `{:cycle, cycle_evidence}` — one cycle's recorded
      evidence, in the `Regraduation` shape. A cycle
      carrying `escapes > 0` is an escape first and a
      cycle second: it demotes exactly as
      `{:escape, cycle_id}` would, and is consumed by
      that demotion — it does not also enter the fresh
      window (a window that permanently contains its
      own demoting escape could never satisfy the
      0-escapes limb, and a subject that can never
      re-graduate has a life sentence, not a
      quarantine). Any other cycle is appended to the
      window; while `:quarantined`, the window is
      re-evaluated against the z1ca bar after every
      append.
    * `{:incident_recorded, ref}` — the demotion's
      incident obligation is discharged (UNI-lgj8,
      Leg TH, builds the report; this machine records
      only that it exists). Clears `incident_owed` for
      the currently armed obligation and re-evaluates
      the bar. One guard, and it is total: **an
      incident ref is single-use, forever.** A ref
      already on record is a no-op in every standing —
      it never discharges and never rewinds
      `incident_ref`. Event feeds duplicate and
      redeliver in batches; without the recorded-set
      rule, replaying any earlier incident after a
      later escape re-arms the obligation would become
      a path back. (One incident recorded after two
      escapes that both preceded it discharges the
      obligation once: the obligation is a boolean, and
      the incident report — Leg TH's — is written
      against the demotions on record at that time.)

  Re-graduation is never an event. It is a conclusion
  the machine draws when, while `:quarantined`, an
  append or an incident recording makes
  `Regraduation.evaluate/2` return `meets?: true` —
  10 consecutive clean cycles, 0 escapes in the
  window, incident recorded. The transition then
  returns to `:graduated`, clears the window, and
  emits `:regraduated`. There is no path back that
  skips the bar, and no event a caller can feed to
  force one: that is the point of the machine.

  **Pure, on purpose.** Like `MachineHygiene`, this
  module holds no process, writes nothing, and calls
  nothing. `transition/2` takes a state and an event
  and returns `{new_state, effects}`; the effects
  (`:quarantine`, `:incident_required`, `:regraduated`)
  are the caller's obligations, recorded here so the
  obligation itself is testable. Cycle evidence is
  validated (`Regraduation.validate!/1`) before any
  branch reads it, in both standings — a malformed
  record raises there (`MatchError` / `ArgumentError`),
  and an unrecognized event raises
  `FunctionClauseError`: a caller feeding misshapen
  evidence has a bug, and a demotion machine must
  never paper over one with a default — least of all
  by letting an unread escape slip past the graduated
  no-op.

  **Wired (B4 wiring leg, 2026-12-28).** This machine
  was built unwired (Leg TG); the wiring layer is
  `Cybernetic.Workloads.SDLC.Standing`, and the SDLC
  workload holds one machine state per node: events
  enter through `Cybernetic.Workloads.SDLC.
  record_standing_event/2`, the state persists across
  restarts as a belief, and the gate step feeds the
  standing to `PromotionGate` — so a demotion now
  actually stops auto-promotion (the `:quarantine`
  effect is the hold the promotion path applies) and
  a re-graduation restores it. The machine itself is
  unchanged: still pure, still no writes, still no
  callers but the wiring layer. What notices an escape
  in production traffic remains a producer's job, as
  designed — events are recorded evidence fed in by a
  caller; Leg TH's incident auto-report is the first
  named producer of `{:incident_recorded, ref}`.
  """

  alias Cybernetic.Workloads.SDLC.Regraduation

  @type standing :: :graduated | :quarantined

  @type state :: %{
          standing: standing(),
          window: [Regraduation.cycle_evidence()],
          incident_ref: String.t() | nil,
          incident_owed: boolean(),
          recorded_incidents: MapSet.t(String.t()),
          demotions: non_neg_integer(),
          last_demotion: %{kind: :escape | :flake, ref: String.t()} | nil
        }

  @type event ::
          {:escape, String.t()}
          | {:flake, String.t()}
          | {:incident_recorded, String.t()}
          | {:cycle, Regraduation.cycle_evidence()}

  @type effect :: :quarantine | :incident_required | :regraduated

  @doc "A fresh subject: graduated, no evidence, no obligations."
  @spec new() :: state()
  def new do
    %{
      standing: :graduated,
      window: [],
      incident_ref: nil,
      incident_owed: false,
      recorded_incidents: MapSet.new(),
      demotions: 0,
      last_demotion: nil
    }
  end

  @doc """
  Feed one evidence event. Returns `{new_state, effects}`
  — see the moduledoc for the transition table. Effects
  are in the order the caller must discharge them.
  """
  @spec transition(state(), event()) :: {state(), [effect()]}

  def transition(state, {:escape, ref}) when is_binary(ref) do
    demote(state, :escape, ref, _rearm_incident = true)
  end

  def transition(%{standing: :graduated} = state, {:flake, ref}) when is_binary(ref) do
    demote(state, :flake, ref, _rearm_incident = true)
  end

  def transition(%{standing: :quarantined} = state, {:flake, ref}) when is_binary(ref) do
    # A flake during quarantine: the window was measured
    # against a flaky stack, so it resets; the standing
    # incident already covers this quarantine, so the
    # obligation is not re-armed. History still records
    # the flake as the latest demotion event.
    {%{state | window: [], last_demotion: %{kind: :flake, ref: ref}}, []}
  end

  def transition(state, {:cycle, cycle}) do
    # Validated BEFORE any branch is chosen, in both
    # standings (Leg TG cure, Opus seat): an escape
    # whose count arrives mistyped (a float, a string)
    # must raise here — if it reached the branch guard
    # unread it would fail the integer check, fall
    # through to the graduated no-op, and an escape
    # would silently fail to demote.
    cycle = Regraduation.validate!(cycle)

    if cycle.escapes > 0 do
      # Consumed as an escape (see moduledoc): the
      # cycle does not enter the fresh window.
      demote(state, :escape, cycle.cycle_id, _rearm_incident = true)
    else
      append_cycle(state, cycle)
    end
  end

  def transition(state, {:incident_recorded, ref}) when is_binary(ref) do
    if MapSet.member?(state.recorded_incidents, ref) do
      # An incident ref is single-use, forever (Leg TG
      # micro-cure, Opus seat): a ref already on record
      # is a no-op in every standing — it never
      # discharges (armed or not) and never rewinds
      # incident_ref. Event feeds redeliver in batches;
      # without this, replaying ANY earlier incident —
      # not just the latest — would discharge a
      # re-armed obligation, and a late duplicate could
      # rewind the recorded ref so a different old ref
      # slips past a latest-only guard.
      {state, []}
    else
      state = %{
        state
        | incident_ref: ref,
          incident_owed: false,
          recorded_incidents: MapSet.put(state.recorded_incidents, ref)
      }

      maybe_regraduate(state)
    end
  end

  # Demotion applies from either standing. The window
  # always resets (evidence from before the demoting
  # event certifies nothing after it) and the demotion
  # is counted. `:quarantine` is emitted only on the
  # transition into quarantine; `:incident_required`
  # whenever this demotion arms the obligation.
  defp demote(state, kind, ref, rearm_incident) do
    was_graduated = state.standing == :graduated
    incident_owed = rearm_incident or state.incident_owed

    state = %{
      state
      | standing: :quarantined,
        window: [],
        incident_owed: incident_owed,
        demotions: state.demotions + 1,
        last_demotion: %{kind: kind, ref: ref}
    }

    effects =
      []
      |> add_if(was_graduated, :quarantine)
      |> add_if(rearm_incident, :incident_required)

    {state, effects}
  end

  defp append_cycle(%{standing: :graduated} = state, _cycle) do
    # While graduated, ordinary cycles are not evidence
    # the machine tracks: standing is lost on events,
    # not eroded by traffic. (An escape-carrying cycle
    # never reaches this clause.)
    {state, []}
  end

  defp append_cycle(%{standing: :quarantined} = state, cycle) do
    state = %{state | window: state.window ++ [cycle]}
    maybe_regraduate(state)
  end

  defp maybe_regraduate(%{standing: :quarantined} = state) do
    incident_recorded? = state.incident_ref != nil and not state.incident_owed
    evaluation = Regraduation.evaluate(state.window, incident_recorded?)

    if evaluation.meets? do
      {%{
         state
         | standing: :graduated,
           window: [],
           incident_owed: false
       }, [:regraduated]}
    else
      {state, []}
    end
  end

  defp maybe_regraduate(state), do: {state, []}

  defp add_if(list, true, item), do: list ++ [item]
  defp add_if(list, false, _item), do: list
end
