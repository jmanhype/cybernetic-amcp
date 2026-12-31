defmodule Cybernetic.Workloads.SDLC.Standing do
  @moduledoc """
  The wiring layer for the fleet's unattended standing
  (B4 wiring leg, 2026-12-28).

  The demotion state machine (UNI-787h,
  `Cybernetic.Workloads.SDLC.Demotion`) and its
  re-graduation thresholds (UNI-z1ca,
  `Cybernetic.Workloads.SDLC.Regraduation`) were built
  pure and deliberately unwired: the machine held no
  state anywhere, and its effects (`:quarantine`,
  `:incident_required`, `:regraduated`) obliged nobody.
  This module is the seam that makes them load-bearing:

    * The SDLC workload holds one machine state per
      node (restored at init, persisted on every
      transition — see `serialize/1` / `restore/1`) and
      feeds it recorded evidence events through
      `Cybernetic.Workloads.SDLC.record_standing_event/2`.
    * The workload's gate step feeds the current
      standing into the promotion decision
      (`Cybernetic.Trust.PromotionGate`): while the
      standing is `:quarantined`, an otherwise
      auto-promotable patch is held to the human path.
      That is what the machine's `:quarantine` effect
      *does* once wired; `:regraduated` is what lifts
      the hold, and it is emitted only when the z1ca
      bar is met — there is still no forcing event.

  Events remain what the machine's design says they
  are: recorded evidence, fed in by a caller. This
  wiring builds the entry point and the consequence;
  it does not fabricate detection. What notices an
  escape in production traffic, and the incident
  report that discharges the obligation (UNI-lgj8,
  Leg TH), are producers that feed this seam — the
  first named producer of `{:incident_recorded, ref}`
  is Leg TH's auto-report.

  Persistence form: the machine state contains a
  `MapSet` (`recorded_incidents`), which does not
  belong in the node's belief store as-is, so the
  state is stored in the plain form `serialize/1`
  produces (the set as a sorted list, cycle evidence
  as the plain maps it already is) under the belief
  key `"sdlc:standing"`, the same best-effort belief
  seam the workload persists its cycle counter
  through. `restore/1` validates the stored form
  field by field — cycle evidence through
  `Regraduation.validate!/1`, the shared boundary
  check — and answers `:error` for anything
  malformed, never a partially trusted record. What
  the workload does with `:error` is fail-closed
  (delta cures, Opus seat, 2026-12-28): a belief that
  exists but cannot be restored resumes as
  `unrestorable_fallback/0` — quarantined, incident
  owed — with the failure on the audit record. The
  same fallback covers a store that cannot be read
  at all: existence cannot be ruled out there, so it
  is not treated as absence. Only a not-found read —
  nothing was ever persisted — starts a node
  graduated. (Leg TG's recorded note:
  a persisted state predating a state-shape change
  is exactly the present-but-unrestorable case, and
  it now fails closed, not open. No standing was
  persisted before this leg, so no migration case
  exists yet.)

  The write side is best-effort, and its failure mode
  is named plainly: if a persist write fails, the
  in-memory standing and the audit record carry the
  transition, but a restart restores the last
  successfully persisted standing — which may lag
  the audit record. The audit chain, not the belief,
  is the authoritative account of standing events.
  """

  alias Cybernetic.Workloads.SDLC.Demotion
  alias Cybernetic.Workloads.SDLC.Regraduation

  @doc "A fresh standing: graduated, no evidence, no obligations (the machine's own `new/0`)."
  @spec new() :: Demotion.state()
  def new, do: Demotion.new()

  @doc """
  The fail-closed resumption for a persisted standing
  that exists but cannot be restored: quarantined,
  with an incident owed, an empty window, and no
  recorded incidents. Nothing about the unreadable
  record is trusted — not its standing, not its
  window, not its incident history (a replayed ref
  against this state is treated as new, which is the
  conservative direction: it can only discharge the
  fallback's own obligation, never rewind a trusted
  one, because there is none). Re-graduation from
  here runs the full z1ca bar, like any quarantine.
  """
  @spec unrestorable_fallback() :: Demotion.state()
  def unrestorable_fallback do
    %{new() | standing: :quarantined, incident_owed: true}
  end

  @doc """
  Feed one evidence event to the machine. Delegates to
  `Demotion.transition/2` unchanged — the transition
  table, the single-use incident rule, and the
  validate-before-reading discipline are the machine's;
  this layer adds no default and swallows no raise.
  """
  @spec apply_event(Demotion.state(), Demotion.event()) ::
          {Demotion.state(), [Demotion.effect()]}
  def apply_event(state, event), do: Demotion.transition(state, event)

  @doc """
  May gate-verified work auto-promote under this
  standing? True exactly while `:graduated` — the one
  question the promotion path asks of the machine.
  """
  @spec auto_promotable?(Demotion.state()) :: boolean()
  def auto_promotable?(state), do: state.standing == :graduated

  @doc """
  The machine state in plain, belief-storable form:
  the recorded-incidents set as a sorted list; every
  other field already plain. Round-trips through
  `restore/1`.
  """
  @spec serialize(Demotion.state()) :: map()
  def serialize(state) do
    %{
      standing: state.standing,
      window: state.window,
      incident_ref: state.incident_ref,
      incident_owed: state.incident_owed,
      recorded_incidents: state.recorded_incidents |> MapSet.to_list() |> Enum.sort(),
      demotions: state.demotions,
      last_demotion: state.last_demotion
    }
  end

  @doc """
  Rebuild a machine state from `serialize/1`'s plain
  form. Returns `{:ok, state}` or `:error` — never a
  partially validated state. Every field is checked:
  standing in the two named values, the window a list
  of cycle-evidence records that pass
  `Regraduation.validate!/1`, the incident ref a
  binary or nil, the obligation a boolean, the
  recorded incidents a list of binaries, the demotion
  count a non-negative integer, and the last demotion
  nil or a `%{kind: :escape | :flake, ref: binary}`
  record.
  """
  @spec restore(term()) :: {:ok, Demotion.state()} | :error
  def restore(%{
        standing: standing,
        window: window,
        incident_ref: incident_ref,
        incident_owed: incident_owed,
        recorded_incidents: recorded_incidents,
        demotions: demotions,
        last_demotion: last_demotion
      })
      when standing in [:graduated, :quarantined] and is_list(window) and
             (is_binary(incident_ref) or is_nil(incident_ref)) and
             is_boolean(incident_owed) and is_list(recorded_incidents) and
             is_integer(demotions) and demotions >= 0 do
    with true <- Enum.all?(recorded_incidents, &is_binary/1),
         true <- valid_last_demotion?(last_demotion),
         {:ok, window} <- validate_window(window) do
      {:ok,
       %{
         standing: standing,
         window: window,
         incident_ref: incident_ref,
         incident_owed: incident_owed,
         recorded_incidents: MapSet.new(recorded_incidents),
         demotions: demotions,
         last_demotion: last_demotion
       }}
    else
      _invalid -> :error
    end
  end

  def restore(_other), do: :error

  defp validate_window(window) do
    {:ok, Enum.map(window, &Regraduation.validate!/1)}
  rescue
    _malformed -> :error
  end

  defp valid_last_demotion?(nil), do: true

  defp valid_last_demotion?(%{kind: kind, ref: ref})
       when kind in [:escape, :flake] and is_binary(ref),
       do: true

  defp valid_last_demotion?(_other), do: false
end
