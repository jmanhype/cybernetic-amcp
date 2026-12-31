defmodule Cybernetic.VSM.Node.Improvement.Change do
  @moduledoc """
  One typed improvement: the only shape the improvement
  engine can apply (Pedram-route redesign, step 3; spec
  `docs/PEDRAM-ROUTE-SPEC.md` §6.3).

  A change is constructed ONLY through
  `Cybernetic.VSM.Node.Improvement.new_change/3`, which
  validates the (type, key, value) triple against the
  closed vocabulary, and the apply seam re-validates every
  struct it is handed — so an improvement outside the
  vocabulary is *inexpressible* through the engine, not
  merely refused downstream. The never-change list (§6.4)
  — the gate stack, evidence rules, mandate ceilings, the
  cohesion ceiling, purpose, bound policies, algedonic
  thresholds, the vocabulary itself — has no key here at
  all.
  """

  @enforce_keys [:type, :key, :value]
  defstruct [:type, :key, :value]

  @type improvement_type :: :efficiency | :effectiveness | :potentiality

  @type t :: %__MODULE__{
          type: improvement_type(),
          key: atom(),
          value: term()
        }
end

defmodule Cybernetic.VSM.Node.Improvement do
  @moduledoc """
  The improvement engine of a node (Pedram-route redesign,
  step 3; spec `docs/PEDRAM-ROUTE-SPEC.md` §6): the organ
  that lets a viable unit improve *itself*, in Pedram's
  shape — analyze its own recorded performance, generate
  typed improvements, apply them — with the discipline his
  sketch did not carry and the spec adds as [elaboration]:
  every application is scored against measured outcomes
  over a fixed window, and a declining application is
  rolled back to its exact before-image.

  ## Placement

  The organ starts with the node organs, after ChildS4,
  for every child spawned from a `%Cybernetic.VSM.Node.Config{}`
  — legacy `spawn_child/2` children never see it (the kill
  test). It is invoked per cycle by the node's workload
  orchestration, after the cycle's settlement and work
  complete, exactly as ChildS4's forecast is invoked
  (`run_cycle/2`). It holds no authority of its own:
  generation is information, application is policy, and
  the policy is the unit's own ChildS5 — envelope-shaped
  changes go through the step-1 self-amendment seam
  (`Recursive.Supervisor.self_scale_child/3`), every other
  vocabulary item through ChildS5's improvement decision
  (`ChildS5.decide_improvement/2`), and trial sub-nodes
  through the step-2 spawner, whose derived grant the
  sub-node's own ChildS5 validates. The engine never
  reaches around ChildS5.

  ## Analyze: the three scores

  Deterministic — no LLM anywhere in this module (§11).
  The inputs are reads only: the node's own audit records
  and its ChildS5 envelope. Each score is in [0, 1], or
  `:no_data` when its measurements do not exist; a score
  with no measurements never generates anything, which is
  what keeps quiet nodes quiet.

  - **efficiency** — served demand per unit of envelope
    consumed: accepted tasks / (completed cycles x
    envelope workers), capped at 1.
  - **effectiveness** — the mean of the measured
    components among: forecast skill (ChildS4's
    calibration record against its persistence baseline:
    `baseline_error / (baseline_error + forecast_error)`;
    when the baseline carries no signal — flat demand,
    every baseline error zero — skill is scored as
    relative error against the demand level itself),
    settlement rate (settled / settled + rejected), and
    verification rate (gate-verified / gate-decided
    patches).
  - **potentiality** — the mean of the measured
    components among: kind exploration (distinct accepted
    kinds / granted kinds, only when the envelope carries
    an allowance) and demand representation (the fraction
    of forecast cycles whose observed demand fit inside
    the envelope). The spec's occupancy ingredient is
    deliberately absent: post-drain occupancy is ~0 by
    construction, so it would read ~1.0 always and make
    the score inert — a deviation from §6.2's ingredient
    list, recorded here rather than silently kept.

  ## Generate: one candidate per sub-0.7 score

  Pedram's threshold: a score below 0.7 generates at most
  one candidate of its type per cycle, by fixed rule:

  - effectiveness, when forecast skill is the dragging
    component on at least a full window of evidence (8
    calibration records): halve the forecast history
    window (floor 2; no candidate at window 4 or below —
    the lever is spent). Verification-rate and
    settlement-rate drags generate NO candidate: the
    honest levers for them are the gate stack and the
    settlement policy, both on the never-change list.
  - efficiency, on at least 3 completed cycles and 6
    offered tasks, when observed peak demand is at most
    half the envelope: tighten workers to the measured
    need, `ceil(accepted / cycles)`.
  - potentiality, when kind exploration drags on at
    least 6 accepted tasks and a granted kind is unused:
    point the `:issue` dispatch class at the first unused
    granted kind. When demand representation drags on at
    least 4 forecasts, no trial is live, and the unit is
    depth-1: spawn ONE trial sub-node (§6.3.5) with a
    fixed small carve, expiring with its scoring window.
    A trial is never spawned once the node's record shows
    its amendment path engaged — an amendment proposal
    outstanding, a self-amendment adopted, a settlement
    that proposed one: demand overflow is that path's
    signal, the governance channel senior to this engine,
    and a trial would double-handle it while consuming
    the subdivision budget the path may need.

  A change the engine has already applied or been refused
  in this incarnation is never re-proposed (the
  fingerprints are state, per incarnation). Experimental
  discipline governs timing: a score type with a window
  still open generates nothing (no second experiment is
  stacked on an unmeasured one), and every closed window
  — kept, rolled back, or unscored — puts its type into
  a one-window cooldown before it can generate again, so
  corrections land at most once per window per type and
  the engine cannot retry-loop its own failures.

  ## Apply, score, roll back

  Application order is policy and scorability before
  effect: ChildS5 decides first (its refusal is the
  engine's refusal, in ChildS5's own shapes, recorded as
  `:improvement_refused` — for envelope changes, whose
  decision and effect are one seam, a read-only fit check
  carries the decision ahead of the effect); a baseline
  measurement of the target score must then exist (an
  improvement whose score has no baseline is refused
  `:unscorable` — the step's kill criterion is an applied
  improvement that cannot be scored); only then does
  anything change. An applied improvement is recorded
  (`:improvement_applied`, before/after images, the
  baseline score) and opens a window of 3 cycles. At the
  window's close the target score is recomputed over the
  window's records alone (calibration records attribute
  by their prediction cycle; all others by audit
  sequence): at or above baseline it is kept
  (`:improvement_kept` — a kept trial is adopted as an
  ordinary sub-node, a second recorded decision); below
  baseline it is rolled back through the same seam that
  applied it (`:improvement_rolled_back`), and a rollback
  that cannot restore the before-image is recorded
  `:improvement_failed`, never papered over. A window
  with no measurements closes `:improvement_unscored`
  and keeps the change — except a trial, which is
  retired unadopted: an unscored improvement is never
  silently a success, and an unscored trial never becomes
  permanent by default. Windows still open when the
  incarnation ends are recorded `:improvement_unscored`
  at shutdown.

  ## Continuity (Pedram-route step 5)

  The organ's bookkeeping persists: open windows, the
  improvement counter, the refused/applied fingerprints,
  and the cooldowns are written to the node's belief
  namespace (`"improvement:windows"`) at every mutation
  and restored at start, alongside the parameters
  (`"improvement:params"`, step 3). A restart that is not
  a Lifecycle termination — a crash, a host restart under
  the Stage 2 daemon — resumes open windows, and they
  close on their scores. The final close at shutdown
  moved accordingly: Lifecycle termination is now the one
  ending that closes persisted windows as
  `:improvement_unscored` (`:incarnation_ended`, via
  `close_persisted_windows/2`). A window the record shows
  applied but no incarnation can account for (a crash
  mid-mutation) is reconciled at restore as
  `:improvement_unscored` with reason
  `:window_state_lost` — accounted for, never silently
  dropped and never resurrected from the log.

  ## Per-class scoring and the regression budget

  The aggregate verdict is not the whole story: a change
  can improve its target score while one class of work
  collapses underneath it. So every `:improvement_scored`
  record also carries a per-class table (`class_table/2`):
  for each worker kind with task records on either side,
  the class's decided-outcome rate in the baseline records
  and in the window's records, the delta, and the counts
  behind them. A class's decided outcomes are the terminal
  records its items already carry — gate verdicts for
  coder work, test verdicts, review verdicts, tool-call
  outcomes, completed triages — each attributed to its
  class by the item's own `:s1_task_accepted` record,
  never by the outcome record's say-so. A class with no
  decided outcomes on a side is `:unmeasured` there —
  absent is never reported as zero, and an unmeasured
  class can neither vindicate nor condemn a change.

  On top of the table sits a regression budget, in the
  parameter block beside the forecast parameters:
  `class_regression_floor` (default 4) and
  `class_regression_margin` (default 0.25). A class
  measured at or above the floor on BOTH sides whose rate
  drops by more than the margin vetoes a keep the
  aggregate alone would have granted: the window is
  scored `:declined`, the record names the class and its
  two rates under `:class_regression`, and the change is
  rolled back through the usual seam. The floor exists so
  a handful of outcomes cannot veto on noise; the margin
  exists so ordinary variance is recorded, not punished.
  The budget is scoring discipline, not a change type —
  the engine cannot move it (it is not in the vocabulary);
  it is set with the parameter block, by whoever founds
  or provisions the unit.

  ## Parameters and persistence

  The forecast parameters (history window, low-headroom
  threshold, tighten bias), the dispatch kind mix, the
  cycle cadence, and the per-class regression budget
  (floor and margin) live in one parameter block,
  persisted as the `"improvement:params"` belief through
  `Cybernetic.VSM.Node.Beliefs` and read pull-only by
  their consumers (ChildS4 reads its slice at every
  forecast; the workload reads the mix per cycle). A
  respawned unit resumes its parameters from the belief;
  an absent belief yields the shipped defaults, which
  reproduce the pre-step-3 behavior exactly (the kill
  test). Within Stage 1's episodic honesty (§8.2),
  scoring windows live and die inside one incarnation —
  no cross-run continuity is claimed or faked.
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Improvement.Change
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.Worker
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  @params_key "improvement:params"
  @windows_key "improvement:windows"
  @bound_keys [:workers, :rate_limit, :memory_mb]
  @mix_classes [:issue, :pr]
  @threshold 0.7
  @window_cycles 3
  @min_calibration_evidence 8
  @min_efficiency_cycles 3
  @min_efficiency_offered 6
  @min_mix_accepted 6
  @min_trial_forecasts 4
  @trial_budgets %{workers: 1, rate_limit: 10, memory_mb: 64}

  @default_params %{
    history_window: 8,
    low_headroom: 0.2,
    tighten_bias: 0.0,
    kind_mix: %{issue: :triage, pr: :triage},
    cycle_interval_ms: nil,
    class_regression_floor: 4,
    class_regression_margin: 0.25
  }

  # -- The closed vocabulary (construction seam) -----------

  @doc """
  The shipped default parameter block: history window 8,
  low-headroom threshold 0.2, no tighten bias, every
  dispatch class at `:triage`, no cadence override, and
  the per-class regression budget at a floor of 4 decided
  outcomes and a margin of 0.25. These are exactly the
  pre-step-3 constants, so a node with no
  `"improvement:params"` belief behaves bit-for-bit as it
  did before the engine existed.
  """
  @spec default_params() :: map()
  def default_params, do: @default_params

  @doc """
  Construct an improvement from the closed vocabulary
  (§6.3). Returns `{:ok, %Change{}}`, or
  `{:error, :inexpressible}` for anything outside it —
  a never-change key (§6.4), a key under the wrong
  improvement type, or an out-of-range value. There is no
  other constructor the apply seam accepts: it
  re-validates every struct against the same rules.
  """
  @spec new_change(Change.improvement_type(), atom(), term()) ::
          {:ok, Change.t()} | {:error, :inexpressible}
  def new_change(type, key, value) do
    case validate_change(type, key, value) do
      :ok -> {:ok, %Change{type: type, key: key, value: value}}
      {:error, :inexpressible} = error -> error
    end
  end

  @doc """
  The vocabulary check itself, shared by the constructor
  and the apply seam's re-validation.
  """
  @spec validate_change(term(), term(), term()) :: :ok | {:error, :inexpressible}
  def validate_change(type, key, value), do: validate_typed(type, key, value)

  defp validate_typed(:efficiency, :envelope, value), do: validate_envelope_value(value)

  defp validate_typed(:effectiveness, :history_window, value),
    do: validate_range(value, &is_integer/1, 2, 16)

  defp validate_typed(:effectiveness, :low_headroom, value),
    do: validate_range(value, &is_number/1, 0.05, 0.5)

  defp validate_typed(:effectiveness, :tighten_bias, value),
    do: validate_range(value, &is_number/1, -0.15, 0.15)

  defp validate_typed(type, :kind_mix, value)
       when type in [:effectiveness, :potentiality],
       do: validate_kind_mix(value)

  defp validate_typed(:efficiency, :cycle_interval_ms, value),
    do: validate_range(value, &is_integer/1, 1_000, 3_600_000)

  defp validate_typed(:potentiality, :trial_subnode, value), do: validate_trial(value)

  defp validate_typed(_type, _key, _value), do: {:error, :inexpressible}

  defp validate_range(value, check, low, high) do
    if check.(value) and value >= low and value <= high do
      :ok
    else
      {:error, :inexpressible}
    end
  end

  defp validate_envelope_value(value) when is_map(value) do
    keys = Map.keys(value)

    if keys != [] and Enum.all?(keys, &(&1 in @bound_keys)) and
         Enum.all?(value, fn {_k, v} -> is_integer(v) and v > 0 end) do
      :ok
    else
      {:error, :inexpressible}
    end
  end

  defp validate_envelope_value(_value), do: {:error, :inexpressible}

  defp validate_kind_mix(value) when is_map(value) do
    keys = Map.keys(value)

    if keys != [] and Enum.all?(keys, &(&1 in @mix_classes)) and
         Enum.all?(value, fn {_class, kind} -> kind in Worker.kinds() end) do
      :ok
    else
      {:error, :inexpressible}
    end
  end

  defp validate_kind_mix(_value), do: {:error, :inexpressible}

  defp validate_trial(value) when is_map(value) do
    segment = Map.get(value, :segment)
    budgets = Map.get(value, :budgets)
    trial_cycles = Map.get(value, :trial_cycles)

    if Map.keys(value) -- [:segment, :budgets, :trial_cycles] == [] and
         is_binary(segment) and segment != "" and
         not String.contains?(segment, "/") and
         validate_envelope_value(budgets) == :ok and
         is_integer(trial_cycles) and trial_cycles >= 1 do
      :ok
    else
      {:error, :inexpressible}
    end
  end

  defp validate_trial(_value), do: {:error, :inexpressible}

  # -- Parameters (the "improvement:params" belief) --------

  @doc """
  The node's effective parameter block: the
  `"improvement:params"` belief merged field-by-field
  over the shipped defaults, each stored field accepted
  only inside its vocabulary range. Pull-only — this read
  never involves the organ, so a crashed or absent organ
  leaves every reader at the last persisted block.
  """
  @spec read_params(Config.t()) :: map()
  def read_params(%Config{} = config), do: read_params_ns(Beliefs.namespace(config))

  @doc "The namespace form of `read_params/1`, for readers that hold a namespace (ChildS4)."
  @spec read_params_ns(String.t()) :: map()
  def read_params_ns(namespace) when is_binary(namespace) do
    case Beliefs.read_ns(namespace, @params_key) do
      {:ok, stored} when is_map(stored) -> merge_params(stored)
      _other -> @default_params
    end
  end

  defp merge_params(stored) do
    stored = normalize_param_keys(stored)

    %{
      history_window: param_or(stored, :history_window, &valid_history_window?/1),
      low_headroom: param_or(stored, :low_headroom, &valid_low_headroom?/1),
      tighten_bias: param_or(stored, :tighten_bias, &valid_tighten_bias?/1),
      kind_mix: param_or(stored, :kind_mix, &valid_kind_mix?/1),
      cycle_interval_ms: param_or(stored, :cycle_interval_ms, &valid_cycle_interval?/1),
      class_regression_floor: param_or(stored, :class_regression_floor, &valid_class_floor?/1),
      class_regression_margin: param_or(stored, :class_regression_margin, &valid_class_margin?/1)
    }
  end

  defp normalize_param_keys(stored) do
    Map.new(stored, fn
      {key, value} when is_binary(key) ->
        case key do
          "history_window" -> {:history_window, value}
          "low_headroom" -> {:low_headroom, value}
          "tighten_bias" -> {:tighten_bias, value}
          "kind_mix" -> {:kind_mix, normalize_mix(value)}
          "cycle_interval_ms" -> {:cycle_interval_ms, value}
          "class_regression_floor" -> {:class_regression_floor, value}
          "class_regression_margin" -> {:class_regression_margin, value}
          _other -> {:unknown, value}
        end

      {:kind_mix, value} ->
        {:kind_mix, normalize_mix(value)}

      pair ->
        pair
    end)
  end

  defp normalize_mix(mix) when is_map(mix) do
    Map.new(mix, fn
      {"issue", kind} -> {:issue, atomize_kind(kind)}
      {"pr", kind} -> {:pr, atomize_kind(kind)}
      {class, kind} when class in [:issue, :pr] -> {class, kind}
      pair -> pair
    end)
  end

  defp normalize_mix(other), do: other

  defp atomize_kind(kind) when is_binary(kind) do
    Enum.find(Worker.kinds(), kind, fn known -> Atom.to_string(known) == kind end)
  end

  defp atomize_kind(kind), do: kind

  defp param_or(stored, key, valid) do
    case Map.fetch(stored, key) do
      {:ok, value} -> if valid.(value), do: value, else: Map.fetch!(@default_params, key)
      :error -> Map.fetch!(@default_params, key)
    end
  end

  defp valid_history_window?(v), do: is_integer(v) and v >= 2 and v <= 16
  defp valid_low_headroom?(v), do: is_number(v) and v >= 0.05 and v <= 0.5
  defp valid_tighten_bias?(v), do: is_number(v) and v >= -0.15 and v <= 0.15
  defp valid_kind_mix?(v), do: validate_kind_mix(v) == :ok

  defp valid_cycle_interval?(nil), do: true
  defp valid_cycle_interval?(v), do: is_integer(v) and v >= 1_000 and v <= 3_600_000

  defp valid_class_floor?(v), do: is_integer(v) and v >= 1 and v <= 100
  defp valid_class_margin?(v), do: is_number(v) and v >= 0 and v <= 1

  # -- Analysis (pure) --------------------------------------

  @doc """
  The three scores over a set of the node's own audit
  entries (decoded, string-keyed, as
  `Cybernetic.Audit.Log.entries_between/0` returns them),
  against an envelope. Pure and deterministic: the same
  records and envelope always produce the same scores.
  Each score is a float in [0, 1] or `:no_data`; the
  measured components ride along under `:components`.
  """
  @spec scores([map()], map()) :: map()
  def scores(entries, envelope) when is_list(entries) and is_map(envelope) do
    components = %{
      forecast_skill: forecast_skill(entries),
      settlement_rate: settlement_rate(entries),
      verification_rate: verification_rate(entries),
      kind_exploration: kind_exploration(entries, envelope),
      demand_representation: demand_representation(entries, envelope)
    }

    %{
      efficiency: efficiency(entries, envelope),
      effectiveness:
        mean_of([
          components.forecast_skill,
          components.settlement_rate,
          components.verification_rate
        ]),
      potentiality: mean_of([components.kind_exploration, components.demand_representation]),
      components: components
    }
  end

  defp mean_of(components) do
    case Enum.filter(components, &match?({:ok, _}, &1)) do
      [] -> :no_data
      measured -> Enum.sum(Enum.map(measured, fn {:ok, v} -> v end)) / length(measured)
    end
  end

  defp of_type(entries, type) do
    Enum.filter(entries, fn e -> e["type"] == type end)
  end

  defp forecast_skill(entries) do
    case of_type(entries, "s4_calibration") do
      [] ->
        :no_data

      records ->
        fe = Enum.sum(Enum.map(records, &num(&1["payload"]["forecast_error"])))
        be = Enum.sum(Enum.map(records, &num(&1["payload"]["baseline_error"])))

        cond do
          be > 0 -> {:ok, be / (be + fe)}
          fe == 0 -> {:ok, 1.0}
          true -> {:ok, flat_baseline_skill(records, fe)}
        end
    end
  end

  # Flat demand: the persistence baseline is perfect and
  # carries no signal, so skill is the relative error
  # against the demand level itself.
  defp flat_baseline_skill(records, fe) do
    n = length(records)
    mean_fe = fe / n
    mean_actual = Enum.sum(Enum.map(records, &num(&1["payload"]["actual"]))) / n
    1.0 - min(1.0, mean_fe / max(mean_actual, 1.0))
  end

  defp settlement_rate(entries) do
    settled = length(of_type(entries, "s3_settlement"))
    rejected = length(of_type(entries, "s3_settlement_rejected"))

    if settled + rejected == 0 do
      :no_data
    else
      {:ok, settled / (settled + rejected)}
    end
  end

  defp verification_rate(entries) do
    case of_type(entries, "s1_patch_gated") do
      [] ->
        :no_data

      records ->
        verified = Enum.count(records, fn e -> e["payload"]["status"] == "verified" end)
        {:ok, verified / length(records)}
    end
  end

  # Efficiency is a top-level score, not a component: it
  # answers in the scores' own convention (a bare float
  # or :no_data), where the components answer {:ok, _}.
  defp efficiency(entries, envelope) do
    cycles =
      Enum.count(of_type(entries, "sdlc_cycle"), fn e ->
        not Map.has_key?(e["payload"], "outcome")
      end)

    accepted = length(of_type(entries, "s1_task_accepted"))
    denied = length(of_type(entries, "s1_task_denied"))
    workers = Map.get(envelope, :workers)

    if cycles == 0 or accepted + denied == 0 or not is_integer(workers) do
      :no_data
    else
      min(1.0, accepted / (cycles * workers))
    end
  end

  defp kind_exploration(entries, envelope) do
    case Map.get(envelope, :worker_kinds) do
      kinds when is_list(kinds) and kinds != [] -> exploration_ratio(entries, kinds)
      _other -> :no_data
    end
  end

  defp exploration_ratio(entries, kinds) do
    case of_type(entries, "s1_task_accepted") do
      [] ->
        :no_data

      accepted ->
        used =
          accepted
          |> Enum.map(fn e -> e["payload"]["kind"] end)
          |> Enum.filter(&is_binary/1)
          |> Enum.map(&atomize_kind/1)
          |> MapSet.new()

        granted = MapSet.new(kinds)
        {:ok, MapSet.size(MapSet.intersection(used, granted)) / MapSet.size(granted)}
    end
  end

  defp demand_representation(entries, envelope) do
    forecasts = of_type(entries, "s4_forecast")
    workers = Map.get(envelope, :workers)

    if forecasts == [] or not is_integer(workers) do
      :no_data
    else
      represented = Enum.count(forecasts, fn e -> num(e["payload"]["demand"]) <= workers end)
      {:ok, represented / length(forecasts)}
    end
  end

  defp num(value) when is_number(value), do: value * 1.0
  defp num(_value), do: 0.0

  # -- Per-class scoring (pure) ------------------------------

  @outcome_types ["s1_patch_gated", "s1_test_run", "s1_review", "s1_tool_call", "sdlc_triage"]

  @doc """
  The per-class breakdown of two record sets — a baseline
  set and a scoring-window set, both decoded audit entries
  of one node, in the same shape `scores/2` consumes.
  Pure and deterministic.

  One row per worker kind that has task records (accepted,
  denied, or decided outcomes) on either side, in
  `Cybernetic.VSM.Node.Worker.kinds/0` order. A class's
  rate is its favorable decided outcomes over its decided
  outcomes, where the decided outcomes are the terminal
  records the node's workers already write for an item —
  `:s1_patch_gated` (favorable: verified), `:s1_test_run`
  (pass), `:s1_review` (a formed verdict: approve, comment
  or request_changes — unparseable and unavailable are the
  review itself failing), `:s1_tool_call` (ok) and
  `:sdlc_triage` (a completed triage) — each attributed to
  a class by joining the record's item to the kind on the
  item's `:s1_task_accepted` record across both sets. An
  outcome whose item no acceptance record attributes is
  counted nowhere: the table never invents a class.

  A side with no decided outcomes for the class reports
  `:unmeasured` for its rate (and for the delta, when
  either side is unmeasured) — never zero. The counts
  ride along either way: `baseline_measured` /
  `window_measured` are the decided-outcome counts the
  rates rest on, beside the accepted and denied counts.
  """
  @spec class_table([map()], [map()]) :: [map()]
  def class_table(baseline_entries, window_entries)
      when is_list(baseline_entries) and is_list(window_entries) do
    kind_by_item = item_kinds(baseline_entries ++ window_entries)

    Worker.kinds()
    |> Enum.map(fn kind ->
      {kind, class_figures(baseline_entries, kind, kind_by_item),
       class_figures(window_entries, kind, kind_by_item)}
    end)
    |> Enum.filter(fn {_kind, baseline, window} ->
      class_present?(baseline) or class_present?(window)
    end)
    |> Enum.map(fn {kind, baseline, window} ->
      %{
        class: kind,
        baseline_rate: baseline.rate,
        window_rate: window.rate,
        delta: rate_delta(baseline.rate, window.rate),
        baseline_measured: baseline.decided,
        window_measured: window.decided,
        baseline_accepted: baseline.accepted,
        window_accepted: window.accepted,
        baseline_denied: baseline.denied,
        window_denied: window.denied
      }
    end)
  end

  # The item -> class map: an item's class is what its
  # acceptance record says the node dispatched it as.
  defp item_kinds(entries) do
    entries
    |> of_type("s1_task_accepted")
    |> Enum.reduce(%{}, fn e, acc ->
      item_id = e["payload"]["item_id"]
      kind = atomize_kind(e["payload"]["kind"])

      if is_binary(item_id) and kind in Worker.kinds() do
        Map.put(acc, item_id, kind)
      else
        acc
      end
    end)
  end

  defp class_present?(figures) do
    figures.accepted + figures.denied + figures.decided > 0
  end

  defp class_figures(entries, kind, kind_by_item) do
    accepted =
      Enum.count(of_type(entries, "s1_task_accepted"), fn e ->
        atomize_kind(e["payload"]["kind"]) == kind
      end)

    denied =
      Enum.count(of_type(entries, "s1_task_denied"), fn e ->
        atomize_kind(e["payload"]["kind"]) == kind
      end)

    {decided, favorable} =
      entries
      |> Enum.filter(fn e -> e["type"] in @outcome_types end)
      |> Enum.filter(fn e -> Map.get(kind_by_item, e["payload"]["item_id"]) == kind end)
      |> Enum.reduce({0, 0}, fn e, {decided, favorable} ->
        if favorable_outcome?(e) do
          {decided + 1, favorable + 1}
        else
          {decided + 1, favorable}
        end
      end)

    %{
      accepted: accepted,
      denied: denied,
      decided: decided,
      rate: if(decided > 0, do: favorable / decided, else: :unmeasured)
    }
  end

  # What counts as a favorable decided outcome, per
  # outcome record — the worker kinds' own vocabularies,
  # read as the node's record of whether the work landed.
  defp favorable_outcome?(%{"type" => "s1_patch_gated", "payload" => payload}),
    do: payload["status"] == "verified"

  defp favorable_outcome?(%{"type" => "s1_test_run", "payload" => payload}),
    do: payload["verdict"] == "pass"

  defp favorable_outcome?(%{"type" => "s1_review", "payload" => payload}),
    do: payload["verdict"] in ["approve", "comment", "request_changes"]

  defp favorable_outcome?(%{"type" => "s1_tool_call", "payload" => payload}),
    do: payload["outcome"] == "ok"

  defp favorable_outcome?(%{"type" => "sdlc_triage"}), do: true

  defp rate_delta(baseline_rate, window_rate)
       when is_float(baseline_rate) and is_float(window_rate),
       do: window_rate - baseline_rate

  defp rate_delta(_baseline_rate, _window_rate), do: :unmeasured

  # The regression budget over a per-class table: the
  # worst class collapse the budget cannot absorb, or nil.
  # A class is budget-eligible only when it is measured at
  # or above the floor on BOTH sides — below the floor, a
  # collapse is recorded in the table but cannot veto.
  defp class_regression(table, params) do
    floor = params.class_regression_floor
    margin = params.class_regression_margin

    table
    |> Enum.filter(fn row ->
      is_float(row.baseline_rate) and is_float(row.window_rate) and
        row.baseline_measured >= floor and row.window_measured >= floor and
        row.baseline_rate - row.window_rate > margin
    end)
    |> Enum.max_by(fn row -> row.baseline_rate - row.window_rate end, fn -> nil end)
  end

  # -- Client API -------------------------------------------

  @doc "Start a node's improvement organ (called by the child's supervisor, node children only)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Run one improvement cycle for the node: score any due
  windows, analyze the node's record, generate at most
  one candidate per sub-threshold score, and apply each
  through ChildS5. Returns `{:ok, report}` with the
  cycle's scores and what was generated, applied, refused
  and scored, or `{:error, :unavailable}` when the node's
  own ChildS5 cannot be read (no self-model, no cycle —
  the workload treats the engine as best-effort and the
  cycle's own outcome is unaffected).
  """
  @spec run_cycle(GenServer.server(), non_neg_integer()) :: {:ok, map()} | {:error, atom()}
  def run_cycle(server, cycle) when is_integer(cycle) do
    GenServer.call(server, {:run_cycle, cycle}, 60_000)
  end

  @doc """
  Apply one candidate through the unit's ChildS5 — the
  seam the engine itself uses, exposed so the apply path
  (scorability, decision, window) can be exercised
  directly. Returns `{:ok, improvement_id}` on adoption,
  `{:error, :refused, reason}` with ChildS5's own refusal
  shape (or `:unscorable` when the target score has no
  baseline measurement), `{:error, :already_refused}` /
  `{:error, :already_applied}` for a change this
  incarnation has already decided, and
  `{:error, :inexpressible}` for a struct that fails the
  vocabulary re-validation.
  """
  @spec apply_candidate(GenServer.server(), Change.t(), non_neg_integer()) ::
          {:ok, String.t()}
          | {:error, :refused, term()}
          | {:error, :already_refused | :already_applied | :inexpressible}
  def apply_candidate(server, %Change{} = change, cycle) when is_integer(cycle) do
    GenServer.call(server, {:apply_candidate, change, cycle}, 60_000)
  end

  @doc "The organ's state: effective parameters, open scoring windows, decision counts."
  @spec metrics(GenServer.server()) :: map()
  def metrics(server) do
    GenServer.call(server, :metrics)
  end

  # -- Server ------------------------------------------------

  @impl true
  def init(opts) do
    config = Keyword.get(opts, :config)

    # Trapping exits so the parent's own death is handled in
    # handle_info: a trapping child that ignored it would
    # orphan itself under a dead supervisor. (Before step 5
    # terminate/2 also closed open windows as unscored;
    # that finality now belongs to Lifecycle termination —
    # see terminate/2.)
    Process.flag(:trap_exit, true)

    state = %{
      config: config,
      node_id: Keyword.get(opts, :child_id),
      namespace: Beliefs.namespace(config),
      params: read_params(config),
      parent: parent_pid(),
      windows: [],
      refused: MapSet.new(),
      applied: MapSet.new(),
      cooldowns: %{},
      counter: 0
    }

    {:ok, restore_organ_state(state)}
  end

  # Continuity (Pedram-route step 5, spec §8 + §10 step
  # 5): the organ's bookkeeping — open scoring windows,
  # the improvement counter, the refused/applied
  # fingerprints, the cooldowns — persists in the node's
  # belief namespace at every mutation and restores here.
  # A window open across a restart that is not a Lifecycle
  # termination (a crash, a host restart) resumes and
  # closes on its score, not on an unscored technicality.
  #
  # Restore is exact or it is reported: a present but
  # malformed record starts the organ fresh under an
  # `:improvement_restore_failed` record, and any window
  # the audit record shows applied but neither persisted
  # nor closed (a crash mid-mutation) is closed honestly
  # as `:improvement_unscored` with reason
  # `:window_state_lost` — never silently dropped, never
  # resurrected from the log (the log is the record, not
  # working memory; spec §8.2's rule).
  defp restore_organ_state(state) do
    state =
      case Beliefs.read_ns(state.namespace, @windows_key) do
        {:ok, stored} -> apply_restored_state(state, stored)
        {:error, _reason} -> state
      end

    reconcile_lost_windows(state)
  end

  defp apply_restored_state(state, stored) do
    case decode_organ_state(stored) do
      {:ok, restored} ->
        if restored.windows != [] or restored.counter > 0 do
          Log.record(:improvement_restored, %{
            child_id: state.node_id,
            windows: length(restored.windows),
            counter: restored.counter
          })
        end

        %{
          state
          | windows: restored.windows,
            refused: restored.refused,
            applied: restored.applied,
            cooldowns: restored.cooldowns,
            counter: restored.counter
        }

      :error ->
        Log.record(:improvement_restore_failed, %{
          child_id: state.node_id,
          reason: :invalid_persisted_state
        })

        state
    end
  end

  defp decode_organ_state(%{
         windows: windows,
         counter: counter,
         refused: refused,
         applied: applied,
         cooldowns: cooldowns
       })
       when is_list(windows) and is_integer(counter) and counter >= 0 and is_list(refused) and
              is_list(applied) and is_map(cooldowns) do
    if Enum.all?(windows, &valid_window?/1) do
      {:ok,
       %{
         windows: windows,
         counter: counter,
         refused: MapSet.new(refused),
         applied: MapSet.new(applied),
         cooldowns: cooldowns
       }}
    else
      :error
    end
  end

  defp decode_organ_state(_other), do: :error

  defp valid_window?(window) when is_map(window) do
    is_binary(Map.get(window, :id)) and is_atom(Map.get(window, :type)) and
      is_atom(Map.get(window, :key)) and is_integer(Map.get(window, :applied_cycle)) and
      is_integer(Map.get(window, :applied_seq)) and is_map(Map.get(window, :before_image)) and
      is_map(Map.get(window, :after_image))
  end

  defp valid_window?(_other), do: false

  # Close, from the durable record, any window an earlier
  # incarnation applied but this incarnation cannot account
  # for: not among the restored windows, and never closed
  # by a scored / rolled-back / unscored record.
  defp reconcile_lost_windows(state) do
    entries = node_entries(state.node_id)

    applied_ids =
      MapSet.new(
        for %{"type" => "improvement_applied", "payload" => %{"improvement_id" => id}} <- entries,
            is_binary(id),
            do: id
      )

    closed_ids =
      MapSet.new(
        for %{"type" => type, "payload" => %{"improvement_id" => id}} <- entries,
            type in ["improvement_scored", "improvement_rolled_back", "improvement_unscored"],
            is_binary(id),
            do: id
      )

    open_ids = MapSet.new(Enum.map(state.windows, & &1.id))

    lost =
      applied_ids
      |> MapSet.difference(closed_ids)
      |> MapSet.difference(open_ids)

    Enum.each(lost, fn id ->
      Log.record(
        :improvement_unscored,
        %{child_id: state.node_id, improvement_id: id, reason: :window_state_lost}
        |> Map.merge(Coordinates.unknown_candidate())
        |> Map.put(:tool_grants, Coordinates.live_tool_grants(state.node_id))
      )
    end)

    state
  end

  # Persist the organ's bookkeeping after every mutation,
  # through the same belief seam the parameters use.
  # Best-effort, like every belief write; the audit record
  # remains canonical, and the restore-time reconciliation
  # above accounts for anything a crash kept from landing.
  defp persist_organ_state(state) do
    Beliefs.put_ns(state.namespace, @windows_key, %{
      windows: state.windows,
      counter: state.counter,
      refused: MapSet.to_list(state.refused),
      applied: MapSet.to_list(state.applied),
      cooldowns: state.cooldowns
    })

    state
  end

  @doc """
  Close a terminated unit's persisted open windows,
  finally (Pedram-route step 5). Called by Lifecycle when
  a termination actually executes: the unit's death is the
  one ending that closes windows as `:improvement_unscored`
  (`:incarnation_ended`) — a restart that is not a
  termination resumes them instead. The persisted
  bookkeeping is rewritten with the window list emptied;
  parameters, fingerprints, and the counter survive, as
  they did before step 5 (a respawn under the same id
  resumes its parameters).
  """
  @spec close_persisted_windows(Cybernetic.VSM.Node.Config.t(), String.t()) :: :ok
  def close_persisted_windows(%Cybernetic.VSM.Node.Config{} = config, node_id) do
    namespace = Beliefs.namespace(config)

    case Beliefs.read_ns(namespace, @windows_key) do
      {:ok, %{windows: windows} = stored} when is_list(windows) ->
        Enum.each(windows, fn window ->
          Log.record(
            :improvement_unscored,
            Map.merge(
              %{
                child_id: node_id,
                improvement_id: Map.get(window, :id),
                type: Map.get(window, :type),
                key: Map.get(window, :key),
                reason: :incarnation_ended
              },
              window_coordinates(node_id, window)
            )
          )
        end)

        Beliefs.put_ns(namespace, @windows_key, %{stored | windows: []})
        :ok

      _other ->
        :ok
    end
  end

  defp parent_pid do
    case Process.get(:"$ancestors") do
      [parent | _] when is_pid(parent) -> parent
      _other -> nil
    end
  end

  @impl true
  def handle_info({:EXIT, pid, _reason}, state) do
    if pid == state.parent do
      {:stop, :parent_exited, state}
    else
      {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def handle_call(:metrics, _from, state) do
    {:reply,
     %{
       node_id: state.node_id,
       params: state.params,
       windows: Enum.map(state.windows, &Map.take(&1, [:id, :type, :key, :applied_cycle])),
       refused_count: MapSet.size(state.refused),
       applied_count: MapSet.size(state.applied)
     }, state}
  end

  def handle_call({:run_cycle, cycle}, _from, state) do
    case current_envelope(state) do
      {:ok, envelope} ->
        entries = node_entries(state.node_id)
        {state, scored} = score_due_windows(state, cycle, entries, envelope)
        analysis = scores(entries, envelope)

        {state, generated, applied, refused} =
          generate_and_apply(state, cycle, analysis, entries, envelope)

        report = %{
          cycle: cycle,
          scores: Map.take(analysis, [:efficiency, :effectiveness, :potentiality]),
          generated: generated,
          applied: applied,
          refused: refused,
          scored: scored
        }

        {:reply, {:ok, report}, persist_organ_state(state)}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:apply_candidate, change, cycle}, _from, state) do
    case do_apply(state, change, cycle, node_entries(state.node_id)) do
      {:ok, state, improvement_id} ->
        {:reply, {:ok, improvement_id}, persist_organ_state(state)}

      {:error, state, reply} ->
        {:reply, reply, persist_organ_state(state)}
    end
  end

  @impl true
  def terminate(_reason, _state) do
    # Step 5 moved the final close of open windows out of
    # this callback: a shutdown that is not a Lifecycle
    # termination is a restart-to-come, and the persisted
    # windows resume in the next incarnation. Lifecycle
    # terminations close them finally, from the persisted
    # state, via close_persisted_windows/2 — the unit's
    # death is the only ending that closes a window
    # unscored on finality grounds (§6.5's honesty is
    # preserved: a window never vanishes silently — it is
    # scored, rolled back, closed at termination, or
    # reconciled as lost at restore).
    :ok
  end

  # -- Scoring windows ---------------------------------------

  defp score_due_windows(state, cycle, entries, envelope) do
    {due, open} =
      Enum.split_with(state.windows, fn w -> cycle >= w.applied_cycle + @window_cycles end)

    {scored, state} =
      Enum.map_reduce(due, state, fn window, acc ->
        {result, acc} = score_window(acc, window, cycle, entries, envelope)
        # Every closed window cools its type down for one
        # window: kept, declined, or unscored, the engine
        # waits before it may decide that score again.
        {result, put_in(acc.cooldowns[window.type], cycle + @window_cycles)}
      end)

    {%{state | windows: open}, scored}
  end

  defp score_window(state, window, cycle, entries, envelope) do
    window_set = window_entries(entries, window)
    window_score = scores(window_set, envelope)[window.type]

    table =
      class_table(
        baseline_entries(entries, window.applied_cycle, window.applied_seq),
        window_set
      )

    cond do
      window_score == :no_data ->
        Log.record(
          :improvement_unscored,
          unscored_payload(state, window, :no_measurements, cycle)
        )

        state = close_unscored_trial(state, window)
        {{window.id, :unscored}, state}

      window_score >= window.baseline_score ->
        case class_regression(table, state.params) do
          nil ->
            record_scored(state, window, cycle, window_score, :kept, table)
            Log.record(:improvement_kept, kept_payload(state, window, cycle))
            {{window.id, :kept}, state}

          regression ->
            # The aggregate improved and a measured class
            # collapsed underneath it: the regression
            # budget vetoes the keep, and the scored
            # record names the class and its two rates.
            record_scored(state, window, cycle, window_score, :declined, table, regression)
            state = roll_back(state, window, cycle)
            {{window.id, :declined}, state}
        end

      true ->
        record_scored(state, window, cycle, window_score, :declined, table)
        state = roll_back(state, window, cycle)
        {{window.id, :declined}, state}
    end
  end

  # The scored record: the aggregate comparison, the
  # per-class table it was judged beside, and — when the
  # regression budget cast the deciding vote — the class
  # whose collapse turned the verdict.
  defp record_scored(state, window, cycle, window_score, verdict, table, regression \\ nil) do
    payload = %{
      child_id: state.node_id,
      improvement_id: window.id,
      type: window.type,
      key: window.key,
      baseline_score: window.baseline_score,
      window_score: window_score,
      verdict: verdict,
      classes: table,
      cycle: cycle
    }

    payload =
      if regression do
        Map.put(payload, :class_regression, %{
          class: regression.class,
          baseline_rate: regression.baseline_rate,
          window_rate: regression.window_rate,
          drop: regression.baseline_rate - regression.window_rate
        })
      else
        payload
      end

    Log.record(:improvement_scored, Map.merge(payload, window_coordinates(state.node_id, window)))
  end

  defp unscored_payload(state, window, reason, cycle) do
    payload = %{
      child_id: state.node_id,
      improvement_id: window.id,
      type: window.type,
      key: window.key,
      reason: reason,
      cycle: cycle
    }

    payload =
      if window.key == :trial_subnode do
        Map.put(payload, :trial, :expired_unadopted)
      else
        payload
      end

    Map.merge(payload, window_coordinates(state.node_id, window))
  end

  defp kept_payload(state, window, cycle) do
    payload = %{
      child_id: state.node_id,
      improvement_id: window.id,
      type: window.type,
      key: window.key,
      cycle: cycle
    }

    payload =
      if window.key == :trial_subnode do
        Map.put(payload, :trial, :adopted)
      else
        payload
      end

    Map.merge(payload, window_coordinates(state.node_id, window))
  end

  # An unscored trial is retired unadopted: expiry without
  # evidence is a recorded outcome, never a permanence.
  defp close_unscored_trial(state, %{key: :trial_subnode} = window) do
    _ = Spawner.retire_subnode(state.config, window.after_image.sub_node_id)
    state
  end

  defp close_unscored_trial(state, _window), do: state

  defp roll_back(state, window, cycle) do
    case restore_before_image(state, window) do
      {:ok, state} ->
        Log.record(
          :improvement_rolled_back,
          Map.merge(
            %{
              child_id: state.node_id,
              improvement_id: window.id,
              type: window.type,
              key: window.key,
              restored_image: window.before_image,
              cycle: cycle
            },
            window_coordinates(state.node_id, window)
          )
        )

        state

      {:error, reason} ->
        Log.record(
          :improvement_failed,
          Map.merge(
            %{
              child_id: state.node_id,
              improvement_id: window.id,
              type: window.type,
              key: window.key,
              reason: format_reason(reason),
              cycle: cycle
            },
            window_coordinates(state.node_id, window)
          )
        )

        state
    end
  end

  defp restore_before_image(state, %{key: :envelope} = window) do
    bounds = Map.take(window.before_image, @bound_keys)

    case Recursive.self_scale_child(state.node_id, bounds, %{cycle: :rollback}) do
      {:ok, _envelope} -> {:ok, state}
      {:error, :amendment_refused, reason} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp restore_before_image(state, %{key: :trial_subnode} = window) do
    case Spawner.retire_subnode(state.config, window.after_image.sub_node_id) do
      :ok -> {:ok, state}
      {:error, :not_found} -> {:ok, state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp restore_before_image(state, window) do
    # A parameter change: the before-image is the full
    # parameter block, restored to the belief every reader
    # pulls from and to the organ's own state.
    case Beliefs.put(state.config, @params_key, window.before_image) do
      :ok -> {:ok, %{state | params: window.before_image}}
      {:error, reason} -> {:error, reason}
    end
  end

  # Window attribution: calibration records belong to the
  # window by their PREDICTION cycle (a prediction is
  # scored when the next scan lands, so the audit sequence
  # would misattribute the boundary record); every other
  # record attributes by sequence.
  defp window_entries(entries, window) do
    Enum.filter(entries, fn e ->
      if e["type"] == "s4_calibration" do
        prediction_cycle = e["payload"]["cycle"]
        is_integer(prediction_cycle) and prediction_cycle > window.applied_cycle
      else
        e["seq"] > window.applied_seq
      end
    end)
  end

  defp baseline_entries(entries, cycle, head_seq) do
    Enum.filter(entries, fn e ->
      if e["type"] == "s4_calibration" do
        prediction_cycle = e["payload"]["cycle"]
        is_integer(prediction_cycle) and prediction_cycle <= cycle
      else
        e["seq"] <= head_seq
      end
    end)
  end

  # -- Generation ---------------------------------------------

  defp generate_and_apply(state, cycle, analysis, entries, envelope) do
    candidates = generate(state, cycle, analysis, entries, envelope)

    Enum.reduce(candidates, {state, [], [], []}, fn change, {acc, gen, app, ref} ->
      Log.record(
        :improvement_generated,
        Map.merge(
          %{
            child_id: acc.node_id,
            type: change.type,
            key: change.key,
            change: change.value,
            score: analysis[change.type],
            cycle: cycle
          },
          candidate_coordinates(acc.node_id, change)
        )
      )

      case do_apply(acc, change, cycle, entries) do
        {:ok, acc, improvement_id} ->
          {acc, gen ++ [change], app ++ [improvement_id], ref}

        {:error, acc, {:error, :refused, reason}} ->
          {acc, gen ++ [change], app, ref ++ [{change, reason}]}

        {:error, acc, _other} ->
          {acc, gen ++ [change], app, ref}
      end
    end)
  end

  defp generate(state, cycle, analysis, entries, envelope) do
    []
    |> maybe_effectiveness_candidate(state, cycle, analysis, entries)
    |> maybe_efficiency_candidate(state, cycle, analysis, entries, envelope)
    |> maybe_potentiality_candidate(state, cycle, analysis, entries, envelope)
    |> Enum.reject(fn change ->
      fingerprint = fingerprint(change)
      MapSet.member?(state.refused, fingerprint) or MapSet.member?(state.applied, fingerprint)
    end)
  end

  defp fingerprint(%Change{} = change), do: {change.type, change.key, change.value}

  defp below?(analysis, type), do: below?(Map.get(analysis, type))
  defp below?(score) when is_float(score), do: score < @threshold
  defp below?(_score), do: false

  defp cooled?(state, type, cycle) do
    case Map.get(state.cooldowns, type) do
      nil -> false
      until -> cycle <= until
    end
  end

  # A type with a window still open generates nothing:
  # no second experiment is stacked on an unmeasured one.
  defp open?(state, type) do
    Enum.any?(state.windows, fn window -> window.type == type end)
  end

  defp maybe_effectiveness_candidate(candidates, state, cycle, analysis, entries) do
    window = state.params.history_window

    if effectiveness_ready?(state, cycle, analysis, entries) do
      case new_change(:effectiveness, :history_window, max(2, div(window, 2))) do
        {:ok, change} -> candidates ++ [change]
        {:error, :inexpressible} -> candidates
      end
    else
      candidates
    end
  end

  defp effectiveness_ready?(state, cycle, analysis, entries) do
    below?(analysis, :effectiveness) and not cooled?(state, :effectiveness, cycle) and
      not open?(state, :effectiveness) and forecast_is_the_drag?(analysis.components) and
      calibration_count(entries) >= @min_calibration_evidence and
      state.params.history_window > 4
  end

  # The forecast lever is generated only when forecast
  # skill is the component dragging effectiveness — the
  # lowest of the present components. A verification- or
  # settlement-rate drag has no honest lever in the
  # vocabulary (its levers sit on the §6.4 never-change
  # list), so it generates nothing rather than a gesture.
  defp forecast_is_the_drag?(components) do
    skill = components.forecast_skill

    match?({:ok, _}, skill) and
      (not match?({:ok, _}, components.verification_rate) or
         elem(skill, 1) <= elem(components.verification_rate, 1)) and
      (not match?({:ok, _}, components.settlement_rate) or
         elem(skill, 1) <= elem(components.settlement_rate, 1))
  end

  defp calibration_count(entries), do: length(of_type(entries, "s4_calibration"))

  defp maybe_efficiency_candidate(candidates, state, cycle, analysis, entries, envelope) do
    workers = Map.get(envelope, :workers)

    case efficiency_target(state, cycle, analysis, entries, workers) do
      nil ->
        candidates

      target ->
        case new_change(:efficiency, :envelope, %{workers: target}) do
          {:ok, change} -> candidates ++ [change]
          {:error, :inexpressible} -> candidates
        end
    end
  end

  # The sustained-utilization target, when every guard
  # holds: enough cycles and offered work to read a rate
  # off, and peak forecast demand inside half the
  # envelope — the shrink is sized off demonstrated
  # throughput, never off a forecast that would be cut.
  defp efficiency_target(state, cycle, analysis, entries, workers) do
    cycles = completed_cycles(entries)
    accepted = length(of_type(entries, "s1_task_accepted"))
    offered = accepted + length(of_type(entries, "s1_task_denied"))

    guards_hold? =
      below?(analysis, :efficiency) and not cooled?(state, :efficiency, cycle) and
        not open?(state, :efficiency) and cycles >= @min_efficiency_cycles and
        offered >= @min_efficiency_offered and is_integer(workers) and
        peak_demand(entries) <= workers / 2

    if guards_hold? do
      target = max(1, ceil(accepted / cycles))
      if target < workers, do: target, else: nil
    end
  end

  defp completed_cycles(entries) do
    Enum.count(of_type(entries, "sdlc_cycle"), fn e ->
      not Map.has_key?(e["payload"], "outcome")
    end)
  end

  defp peak_demand(entries) do
    case of_type(entries, "s4_forecast") do
      [] -> 0.0
      forecasts -> Enum.max(Enum.map(forecasts, &num(&1["payload"]["demand"])))
    end
  end

  defp maybe_potentiality_candidate(candidates, state, cycle, analysis, entries, envelope) do
    if below?(analysis, :potentiality) and not cooled?(state, :potentiality, cycle) and
         not open?(state, :potentiality) do
      own =
        []
        |> maybe_kind_mix_candidate(state, analysis, entries, envelope)
        |> maybe_trial_candidate(state, analysis, entries)

      candidates ++ own
    else
      candidates
    end
  end

  defp maybe_kind_mix_candidate(candidates, state, analysis, entries, envelope) do
    if mix_ready?(candidates, analysis.components, entries) do
      case first_unused_kind(entries, envelope) do
        nil ->
          candidates

        kind ->
          append_change(candidates, new_change(:potentiality, :kind_mix, mix_with(state, kind)))
      end
    else
      candidates
    end
  end

  defp first_unused_kind(entries, envelope) do
    granted = Map.get(envelope, :worker_kinds) || []

    used =
      entries
      |> of_type("s1_task_accepted")
      |> Enum.map(fn e -> atomize_kind(e["payload"]["kind"]) end)

    Enum.find(Worker.kinds(), fn kind -> kind in granted and kind not in used end)
  end

  defp mix_with(state, kind), do: Map.put(state.params.kind_mix, :issue, kind)

  # The construction seam's verdict as a list operation:
  # a constructed change is appended; an inexpressible
  # one leaves the candidate list untouched.
  defp append_change(candidates, {:ok, %Change{} = change}), do: candidates ++ [change]
  defp append_change(candidates, {:error, :inexpressible}), do: candidates

  defp mix_ready?(candidates, components, entries) do
    candidates == [] and match?({:ok, _}, components.kind_exploration) and
      elem(components.kind_exploration, 1) < @threshold and
      length(of_type(entries, "s1_task_accepted")) >= @min_mix_accepted
  end

  defp maybe_trial_candidate(candidates, state, analysis, entries) do
    if trial_ready?(candidates, state, analysis, entries) do
      case new_change(:potentiality, :trial_subnode, %{
             segment: "trial",
             budgets: @trial_budgets,
             trial_cycles: @window_cycles
           }) do
        {:ok, change} -> candidates ++ [change]
        {:error, :inexpressible} -> candidates
      end
    else
      candidates
    end
  end

  defp trial_ready?(candidates, state, analysis, entries) do
    components = analysis.components

    # The trial lever answers a demand-representation drag
    # specifically; a kind-exploration drag with no mix
    # candidate (allowance exhausted) is not one. The
    # evidence floor keeps a drag read off a handful of
    # forecasts — weather, not climate — from spawning,
    # and the deference check keeps the engine from
    # double-handling overflow the amendment path owns.
    candidates == [] and
      match?({:ok, _}, components.demand_representation) and
      elem(components.demand_representation, 1) < @threshold and
      not Enum.any?(state.windows, &(&1.key == :trial_subnode)) and
      state.config.parent_id == "root" and
      length(of_type(entries, "s4_forecast")) >= @min_trial_forecasts and
      not amendment_path_engaged?(entries)
  end

  defp amendment_path_engaged?(entries) do
    Enum.any?(entries, fn e ->
      e["type"] in ["s4_amendment_proposal", "self_amendment_adopted"] or
        (e["type"] == "s3_settlement" and e["payload"]["action"] == "amendment_proposed")
    end)
  end

  # -- Application ---------------------------------------------

  # Policy and scorability before effect, in every family:
  # ChildS5's decision surfaces first (the refusal
  # symmetry the proving bar asks for), a baseline
  # measurement of the target score must exist (an applied
  # improvement that cannot be scored is the step's kill
  # criterion), and only then does anything change, get
  # recorded, and open its window.
  defp do_apply(state, %Change{} = change, cycle, entries) do
    case validate_change(change.type, change.key, change.value) do
      :ok ->
        case check_fingerprint(state, change) do
          :ok -> apply_family(state, change, cycle, entries)
          {:error, reason} -> {:error, state, {:error, reason}}
        end

      {:error, :inexpressible} ->
        {:error, state, {:error, :inexpressible}}
    end
  end

  defp check_fingerprint(state, change) do
    fingerprint = fingerprint(change)

    cond do
      MapSet.member?(state.refused, fingerprint) -> {:error, :already_refused}
      MapSet.member?(state.applied, fingerprint) -> {:error, :already_applied}
      true -> :ok
    end
  end

  defp refused_result(state, change, reason, cycle) do
    {:error, refuse(state, change, reason, cycle), {:error, :refused, reason}}
  end

  # The baseline: the target score over the records that
  # precede the application (calibration records by their
  # prediction cycle, the rest by sequence), against the
  # envelope in force before it.
  defp baseline_score(change, cycle, entries, envelope) do
    {head_seq, _hash} = Log.head() || {0, ""}

    case scores(baseline_entries(entries, cycle, head_seq), envelope)[change.type] do
      :no_data -> {:error, :no_data}
      score -> {:ok, score}
    end
  end

  # Envelope-shaped changes ARE the self-amendment, whose
  # decision and effect are one seam — so the order is:
  # ChildS5's read-only fit check (its refusal, in its
  # shape, nothing recorded, nothing changed), the
  # scorability check, and only then the self-amendment
  # itself, whose own refusal remains possible on the
  # checks the fit check does not make (usage, the
  # constitutional ceilings).
  defp apply_family(state, %Change{key: :envelope} = change, cycle, entries) do
    case current_envelope(state) do
      {:error, reason} -> {:error, state, {:error, :refused, reason}}
      {:ok, before_image} -> apply_envelope_staged(state, change, cycle, entries, before_image)
    end
  end

  defp apply_envelope_staged(state, change, cycle, entries, before_image) do
    with :ok <- room_check(state, change.value),
         {:ok, baseline} <- baseline_or_unscorable(change, cycle, entries, before_image) do
      case Recursive.self_scale_child(state.node_id, change.value, %{cycle: cycle}) do
        {:ok, after_image} ->
          commit_application(
            state,
            change,
            cycle,
            {:envelope, before_image, after_image},
            baseline
          )

        {:error, :amendment_refused, reason} ->
          refused_result(state, change, reason, cycle)

        {:error, reason} ->
          refused_result(state, change, reason, cycle)
      end
    else
      {:error, reason} -> refused_result(state, change, reason, cycle)
    end
  end

  # The kill-criterion guard as a value: a change whose
  # target score has no baseline measurement is refused
  # `:unscorable` — never applied on faith.
  defp baseline_or_unscorable(change, cycle, entries, envelope) do
    case baseline_score(change, cycle, entries, envelope) do
      {:ok, baseline} -> {:ok, baseline}
      {:error, :no_data} -> {:error, :unscorable}
    end
  end

  # The decided families: ChildS5's decision changes
  # nothing itself, so it comes first; the effect (the
  # persisted parameter block, the trial spawn) is staged
  # only after scorability is proven.
  defp apply_family(state, %Change{} = change, cycle, entries) do
    case decide_via_s5(state, change) do
      {:error, reason} -> refused_result(state, change, reason, cycle)
      :ok -> apply_decided_staged(state, change, cycle, entries)
    end
  end

  defp apply_decided_staged(state, change, cycle, entries) do
    case current_envelope(state) do
      {:error, reason} ->
        {:error, state, {:error, :refused, reason}}

      {:ok, envelope} ->
        case baseline_or_unscorable(change, cycle, entries, envelope) do
          {:error, reason} -> refused_result(state, change, reason, cycle)
          {:ok, baseline} -> stage_and_commit(state, change, cycle, baseline)
        end
    end
  end

  defp stage_and_commit(state, %Change{key: :trial_subnode} = change, cycle, baseline) do
    sub_config = trial_config(state.config, change.value)

    case Spawner.spawn_subnode(state.config, sub_config) do
      {:ok, _pid, sub_id} ->
        after_image = %{
          sub_node_id: sub_id,
          budgets: change.value.budgets,
          trial_cycles: change.value.trial_cycles
        }

        commit_application(state, change, cycle, {:trial, after_image}, baseline)

      {:error, reason} ->
        refused_result(state, change, reason, cycle)

      {:error, reason, detail} ->
        refused_result(state, change, {reason, detail}, cycle)
    end
  end

  defp stage_and_commit(state, %Change{} = change, cycle, baseline) do
    before_params = state.params
    after_params = Map.put(state.params, change.key, change.value)

    case Beliefs.put(state.config, @params_key, after_params) do
      :ok ->
        commit_application(
          %{state | params: after_params},
          change,
          cycle,
          {:params, before_params, after_params},
          baseline
        )

      {:error, reason} ->
        refused_result(state, change, reason, cycle)
    end
  end

  defp room_check(state, bounds) do
    case Recursive.whereis(state.node_id, :s5) do
      nil ->
        {:error, :child_terminating}

      s5 ->
        try do
          ChildS5.self_amendment_room(s5, bounds)
        catch
          :exit, _ -> {:error, :child_terminating}
        end
    end
  end

  defp decide_via_s5(state, change) do
    case Recursive.whereis(state.node_id, :s5) do
      nil ->
        {:error, :child_terminating}

      s5 ->
        try do
          ChildS5.decide_improvement(s5, %{key: change.key, value: change.value})
        catch
          :exit, _ -> {:error, :child_terminating}
        end
    end
  end

  defp trial_config(parent, value) do
    %Config{
      node_id: parent.node_id <> "/" <> value.segment,
      parent_id: parent.node_id,
      workload: parent.workload,
      purpose: parent.purpose <> " — trial (improvement)",
      policies: parent.policies,
      s3_budgets: value.budgets,
      target: parent.target
    }
  end

  defp commit_application(state, change, cycle, staged, baseline) do
    counter = state.counter + 1
    improvement_id = "#{state.node_id}/imp-#{counter}"
    {before_image, after_image} = staged_images(state, staged)
    {head_seq, _hash} = Log.head() || {0, ""}

    coordinates = candidate_coordinates(state.node_id, change)

    Log.record(
      :improvement_applied,
      Map.merge(
        %{
          child_id: state.node_id,
          improvement_id: improvement_id,
          type: change.type,
          key: change.key,
          change: change.value,
          before_image: before_image,
          after_image: after_image,
          baseline_score: baseline,
          s5_decision: :adopted,
          cycle: cycle
        },
        coordinates
      )
    )

    window = %{
      id: improvement_id,
      candidate_id: coordinates.candidate_id,
      parent_candidate_id: coordinates.parent_candidate_id,
      type: change.type,
      key: change.key,
      change: change.value,
      before_image: before_image,
      after_image: after_image,
      baseline_score: baseline,
      applied_cycle: cycle,
      applied_seq: head_seq
    }

    state = %{
      state
      | counter: counter,
        windows: state.windows ++ [window],
        applied: MapSet.put(state.applied, fingerprint(change))
    }

    {:ok, state, improvement_id}
  end

  defp staged_images(_state, {:envelope, before_image, after_image}),
    do: {before_image, after_image}

  defp staged_images(_state, {:trial, after_image}), do: {nil, after_image}

  defp staged_images(_state, {:params, before_params, after_params}),
    do: {before_params, after_params}

  defp refuse(state, change, reason, cycle) do
    Log.record(
      :improvement_refused,
      Map.merge(
        %{
          child_id: state.node_id,
          type: change.type,
          key: change.key,
          change: change.value,
          reason: format_reason(reason),
          cycle: cycle
        },
        candidate_coordinates(state.node_id, change)
      )
    )

    %{state | refused: MapSet.put(state.refused, fingerprint(change))}
  end

  # Audit coordinates (Cybernetic.Audit.Coordinates): the
  # deterministic candidate id of this change, parent
  # unknown (no candidate derives from another here), and
  # the node's live tool grants. No accept mode — a
  # candidate has no category; the cycle record carries
  # the node's modes.
  defp candidate_coordinates(node_id, %Change{} = change) do
    node_id
    |> Coordinates.candidate(change.type, change.key, change.value)
    |> Map.put(:tool_grants, Coordinates.live_tool_grants(node_id))
  end

  # A window's coordinates: the stored candidate id, or —
  # for a window persisted before coordinates existed —
  # the same id derived from its stored change; unknown
  # only when the change itself is absent.
  defp window_coordinates(node_id, window) do
    candidate =
      cond do
        is_binary(Map.get(window, :candidate_id)) ->
          %{
            candidate_id: window.candidate_id,
            parent_candidate_id: Map.get(window, :parent_candidate_id) || "unknown"
          }

        is_atom(Map.get(window, :type)) and is_atom(Map.get(window, :key)) and
            Map.has_key?(window, :change) ->
          Coordinates.candidate(node_id, window.type, window.key, window.change)

        true ->
          Coordinates.unknown_candidate()
      end

    Map.put(candidate, :tool_grants, Coordinates.live_tool_grants(node_id))
  end

  defp format_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp format_reason({tag, detail}), do: "#{tag}:#{inspect(detail)}"
  defp format_reason(reason), do: inspect(reason)

  # -- Reads ----------------------------------------------------

  defp current_envelope(state) do
    case Recursive.whereis(state.node_id, :s5) do
      nil ->
        {:error, :unavailable}

      s5 ->
        try do
          {:ok, ChildS5.metrics(s5).envelope}
        catch
          :exit, _ -> {:error, :unavailable}
        end
    end
  end

  defp node_entries(node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["payload"]["child_id"] == node_id or e["payload"]["node_id"] == node_id
    end)
  end
end
