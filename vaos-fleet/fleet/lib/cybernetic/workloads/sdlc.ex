defmodule Cybernetic.Workloads.SDLC do
  @moduledoc """
  The SDLC workload: one node per sandbox repo (the owner's
  2026-12-04 ruling; foundation sketch
  `docs/VSM-NODE-FOUNDATION-SKETCH.md`).

  A node's work cycle, driven by `run_cycle/1`:

  1. **Trigger.** The node's feed (injected in
     `config.target.feed`, a 0-arity function) returns the
     repo's queue snapshot: `%{demand, quota_headroom,
     items}` — open issues and PRs with kind, age, and
     labels. Items the node has already processed are
     deduplicated by id; each new item is emitted as
     `[:cybernetic, :work, :started]` telemetry. The
     dedup is two-layered (fleet-governance build,
     2026-12-07): the in-process set above, and the
     persistent seen/attempted set
     (`Cybernetic.Workloads.SDLC.SeenSet`) the node
     restores from its beliefs at start and persists
     after every cycle — an item version this node has
     already carried to a gate verdict, or exhausted its
     per-item attempt cap on, is not re-offered on a
     later run; a changed version (an edited issue) is
     new work and resets the count. A coder admission
     past the cap is refused at dispatch with an
     `:s1_item_dead_lettered` record, and the cycle's
     record lists the snapshot's dead-lettered items. On a
     bus-enabled node (`config.target.bus == :amqp`,
     Track E) the snapshot additionally drains the node's
     AMQP work queue (`Cybernetic.VSM.Node.Bus`) into the
     same item list, so a bus-delivered item takes this
     exact path; with the bus off the feed is the only
     input, as before.
  2. **Goldrush.** The node registered a `:burst_traffic`
     rule (shadow) over its work stream at start; each cycle
     asks the Engine to evaluate now, so the rule's view of
     the node's trigger stream lands in the audit record.
  3. **Child S4.** The node's S4 scans the same feed, and
     its forecast goes to ChildS3's settlement
     (`ChildS3.settle_cycle/2`). A settled tightening is
     executed here — the caller orchestrates the ChildS5
     push, per the codebase's amendment rule — and a settled
     amendment need is routed by the node's cohesion frame
     (Pedram-route redesign, step 1): an ask that fits the
     frame its grant carries is executed through the
     self-amendment seam, decided by the node's own S5; an
     ask with no room — every legacy node — is recorded as
     a proposal on the existing parent path, exactly as
     before. A rejected forecast is recorded
     by ChildS3 and the cycle proceeds on the standing
     trajectory: S4 informs, it never gates the work.
     After the settlement the workload persists S4's trend
     state as the `"s4:state"` belief under the node's
     namespace (step 2.5), so the memory survives the
     process: a respawned node's S4 hydrates from it,
     pull-only — S4 itself never writes.
  4. **Plan Board.** One plan per cycle
     (`PlanBoard.request_plan/3`); each triage outcome is a
     contribution; the plan is finalized when the cycle's
     tasks drain.
  5. **S1.** The work itself, dispatched per new queue
     item as a worker kind under a per-task mandate
     (`Cybernetic.VSM.Node.Mandate`): the workload builds
     the mandate, offers the worker to ChildS3's valve with
     its kind (`ChildS3.admit/3` — ChildS5 authorization,
     including the envelope's worker-kind allowance, plus
     gate, rate, occupancy), and records the dispatch
     outcome (`:s1_task_accepted` with the mandate, or
     `:s1_task_denied` with the refusal). An item is triage
     by default — the classification this node has always
     done, recorded as `:sdlc_triage` exactly as before —
     and an item carrying a `:work` hint naming another
     worker kind (with its `:acceptance` / `:scope` hints)
     is dispatched to that kind instead: `:reviewer` and
     `:tester` since step 2 of the producing-S1 build, and
     `:coder` since step 3 — whose candidate patches are
     judged by the 5-gate stack
     (`Cybernetic.Workloads.SDLC.Gates`) here in the
     workload, outside the worker's control, and recorded
     as `:s1_patch_gated`. The coder deliverable is the
     patch plus its evidence record; the system never
     opens a pull request. Denials are counted and
     recorded with the cycle, never retried inside the
     cycle.

     An item carrying a `:tool` hint instead (Track B, the
     Magg factory hookup) is dispatched to the `:tool`
     kind: one registry-tool invocation through the node's
     governance gate (`Cybernetic.VSM.Node.ToolAccess`),
     which decides against the node's live ChildS5
     envelope — aggregated backend tools are the default
     ceiling, Magg's management tools (a node acquiring
     capability) require the grant's tool-acquisition
     allowance, and every decision is audit-recorded by
     the gate alongside the worker's `:s1_tool_call`.

  **The drain rule.** A cycle is done only when the
  node's admitted workers have actually drained
  (ChildS3's live worker count reaches zero). The wait
  is bounded by the node's `target.drain_timeout_ms`
  (default thirty minutes, capped there — see the sizing
  note at `@default_drain_timeout_ms`), and a timeout FAILS the
  cycle: `{:error, :drain_timeout}` to the caller, an
  `:sdlc_cycle` record carrying the outcome and the
  in-flight count, and the plan left open for the tasks
  still contributing to it. A cycle never closes over
  in-flight work — and a deliberate retirement refuses
  the same way
  (`Cybernetic.VSM.Recursive.Supervisor.kill_child/2`),
  so no path retires a node onto a live task.

  **Observe gating.** Polling is discovery only: steps 2-5
  run only for items the cycle gate admits (positive
  owner-locked disposition, final Category `auto`,
  admission explicitly enabled, no global stop — see
  `classify_items/3`). A cycle with no eligible item
  records dispositions and its cycle record, and runs
  nothing else. Every gated (new but not eligible) item
  is named in the cycle record's `gate_reasons` — one
  entry per gated item, in feed order, carrying the
  first gate check it failed (`admission_disabled`,
  `global_stop`, `discovery_failed`,
  `prior_disposition_not_revived`, `seen_version_recorded`,
  `prior_trigger_undecided`, `disposition_not_positive`,
  `category_repo_mismatch`, `category_malformed`, or
  `category_not_auto`) beside its disposition,
  filter reason, category, configured accept mode, and
  trigger id when one was recorded — so a cycle that
  admits nothing says why, per item, instead of only
  counting the gated. Recording only: the reasons are
  derived in the same single classification pass that
  decides eligibility, and nothing branches on them.

  **Embeddings observability (dogfood gap G4).** A cycle
  with eligible admissions records the embeddings status
  (`Cybernetic.Intelligence.Embeddings.status/0`) as an
  `:embeddings_status` entry — provider, model,
  dimensions, and the live probe's verdict — so a run's
  own record can prove or refute that semantic discovery
  was available to it. Recording only: no cycle behavior
  branches on the result.

  The workload holds no authority of its own: admission is
  ChildS3's, authorization is ChildS5's, the trajectory is
  settled by ChildS3 with ChildS4's forecast as an input.

  **The improvement engine (Pedram-route step 3).** A
  completed cycle closes by invoking the node's
  improvement organ (`Cybernetic.VSM.Node.Improvement`)
  with the cycle number: the organ scores any due
  improvement windows against the record this cycle
  extended, analyzes the node's three scores, and applies
  any generated improvement through the node's own
  ChildS5. The invocation is best-effort — the organ's
  absence or failure never changes the cycle's report —
  the organ's kind-mix parameter no longer re-derives a
  dispatch kind: the admitted kind is the intake
  disposition's final kind, always.

  **The repo's own board (post-build directive 2).** When
  the target repo carries an EOS board, the feed
  composition (`Cybernetic.Workloads.SDLC.EOSFeed`) folds
  the board into the same snapshot ChildS4 scans — ready
  cards, the stale-evidence scan, the Owner Inbox — and
  its summary rides this workload's `:sdlc_cycle` record.
  A coder whose item is board-linked claims its card
  before editing (see the Coder worker), and the gate
  step completes the card here: the gate record is bound
  into the epic's evidence with the same section hash
  EOS's audit overlay computes, the card is released at
  the mapped status, and the post-completion stale scan
  joins the evidence record — a stale verdict is
  surfaced, never bypassed. EOS is environment on both
  sides of the seam; nothing about the board grants or
  withholds authority here.

  **Tracing (Track F, part 2).** The cycle path is
  spanned (`Cybernetic.Telemetry.OTEL`): `sdlc.cycle`
  over the whole cycle, `sdlc.settle` over the
  settlement, `sdlc.worker` over each admitted
  worker's run, and `sdlc.gates` over the gate
  evaluation of a coder candidate. The spans are
  recorded by the OTel SDK and exported only when a
  collector endpoint is configured
  (`OTEL_EXPORTER_OTLP_ENDPOINT`, config/runtime.exs);
  without one, export is off and the cycle runs
  exactly as it did before the spans existed.
  """
  use GenServer
  require Logger
  require Cybernetic.Telemetry.OTEL

  @behaviour Cybernetic.VSM.Node.Workload

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.Embeddings
  alias Cybernetic.Telemetry.OTEL
  alias Cybernetic.Trust.PromotionGate
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Bus
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Improvement
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.VSM.Node.Worker
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS4
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor
  alias Cybernetic.Workloads.SDLC.Admission
  alias Cybernetic.Workloads.SDLC.EOS
  alias Cybernetic.Workloads.SDLC.CommitExecutor
  alias Cybernetic.Workloads.SDLC.Gates
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.SeenSet
  alias Cybernetic.Workloads.SDLC.Standing
  alias Cybernetic.Workloads.SDLC.Workers.Coder
  alias Cybernetic.Workloads.SDLC.Workers.Reviewer
  alias Cybernetic.Workloads.SDLC.Workers.Tester
  alias Cybernetic.Workloads.SDLC.Workers.ToolCaller
  alias Cybernetic.Workloads.SDLC.Workers.Triage

  # The drain rule's bounds (see the moduledoc): the wait
  # for admitted workers to finish is polled, and its
  # default bound is sized for producing cycles from
  # measured dispatch-gate costs (2026-12-13, Z690 cache
  # proof + poll 8): a coder task reached the gates in
  # ~108 s; the 16-check gate stack (6 setup + regression
  # + reproduction, base and patched) with the base
  # snapshot pre-warmed in the remote cache costs one
  # patched populate (~346 s measured for a 341 MB
  # snapshot) + 15 cache hits (~27 s each measured) +
  # container runtimes beyond the probe (~45 s) ≈ 800 s
  # of gates, ≈ 910 s of drain expected. The bound must
  # also absorb variance: a populate can run to the
  # 600 s snapshot-prepare cap, hits can double, and the
  # coder model can take minutes — worst plausible
  # ≈ 1,800 s. The old 900 s bound sat exactly on the
  # expected value, so a healthy producing cycle would
  # fail its drain by variance alone. The cap is the
  # same 1,800 s: a target may shorten the wait, never
  # extend it past the sized bound. Every caller timeout
  # above the drain is sized off this number (run_cycle
  # call, Fleet cycle deadline, fleet-control client);
  # the stack ordering is pinned by test.
  @default_drain_timeout_ms 1_800_000
  @max_drain_timeout_ms 1_800_000
  # run_cycle call bound: drain cap + cycle overhead
  # (intake, spawn, close) margin.
  @run_cycle_timeout_ms 1_920_000
  @drain_poll_ms 50

  @doc false
  @spec drain_timeout_ms(map()) :: pos_integer()
  def drain_timeout_ms(target) when is_map(target) do
    case Map.get(target, :drain_timeout_ms) do
      ms when is_integer(ms) and ms > 0 -> min(ms, @max_drain_timeout_ms)
      _unset_or_invalid -> @default_drain_timeout_ms
    end
  end

  @doc false
  @spec run_cycle_timeout_ms() :: pos_integer()
  def run_cycle_timeout_ms, do: @run_cycle_timeout_ms

  # Client API

  @doc "Start the SDLC workload process for a node (called by the node's supervisor)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.get(opts, :name)
    config = Keyword.get(opts, :config)
    GenServer.start_link(__MODULE__, config, name: name)
  end

  @doc """
  Run one full work cycle synchronously and return its
  report. The call waits for the cycle's admitted work to
  drain under the drain rule (see the moduledoc), so its
  timeout is sized for producing cycles, not triage
  seconds; a drain timeout answers
  `{:error, :drain_timeout}`.
  """
  @spec run_cycle(GenServer.server()) :: {:ok, map()} | {:error, atom()}
  def run_cycle(server) do
    GenServer.call(server, :run_cycle, @run_cycle_timeout_ms)
  end

  @doc """
  Admit one assessed event in the workload that owns SeenSet
  state (default-off; see `Admission`). Admission only --
  the worker runs async -- so the call is bounded at the
  credential's minute. Returns the disposition map.
  """
  @spec admit_event(GenServer.server(), map()) :: map()
  def admit_event(server, request) do
    GenServer.call(server, {:admit_event, request}, 60_000)
  end

  @doc """
  Feed one recorded standing-evidence event to the
  node's demotion state machine (UNI-787h; B4 wiring,
  2026-12-28 — see `Cybernetic.Workloads.SDLC.Standing`).

  Events are the machine's: `{:escape, ref}`,
  `{:flake, ref}`, `{:incident_recorded, ref}`, and
  `{:cycle, cycle_evidence}` in the
  `Cybernetic.Workloads.SDLC.Regraduation` shape. The
  transition is applied to the node's held standing,
  the new state is persisted (best-effort belief seam,
  like the cycle counter), and the event, its effects,
  and the resulting standing join the audit record as
  `:s1_standing_event`.

  Returns `{:ok, summary}` — the resulting standing
  atom, the effects the caller must discharge
  (`:quarantine`, `:incident_required`,
  `:regraduated`), whether an incident is owed, and
  the demotion count — or `{:error,
  {:invalid_standing_event, message}}` for a malformed
  event, which changes nothing: the machine's
  validate-before-reading raises are refused at this
  boundary rather than crashing the workload over a
  caller's misshapen evidence. The pure machine still
  raises for direct callers; the boundary contract is
  this workload's.
  """
  @spec record_standing_event(GenServer.server(), tuple()) ::
          {:ok, map()} | {:error, term()}
  def record_standing_event(server, event) do
    GenServer.call(server, {:standing_event, event}, 60_000)
  end

  @doc """
  The node's current unattended standing state — the
  demotion machine's state, verbatim (standing, the
  evidence window, the incident obligation, the
  recorded incidents, the demotion count).
  """
  @spec standing(GenServer.server()) :: map()
  def standing(server) do
    GenServer.call(server, :standing, 60_000)
  end

  @doc """
  The triage classification: a pure function of the queue
  item. Bugs and stale items are `:high`, pull requests
  `:medium`, everything else `:normal`.
  """
  @spec triage(map()) :: %{item_id: term(), kind: atom(), priority: atom()}
  def triage(item) do
    priority =
      cond do
        "bug" in (item[:labels] || []) -> :high
        (item[:age_days] || 0) > 30 -> :high
        item[:kind] == :pr -> :medium
        true -> :normal
      end

    %{item_id: item[:id], kind: item[:kind], priority: priority}
  end

  # Workload behaviour

  @impl Cybernetic.VSM.Node.Workload
  def init(%Config{} = config) do
    register_goldrush_rule(config.node_id)

    {:ok,
     %{
       config: config,
       cycle: restored_cycle(config),
       seen: MapSet.new(),
       attempts: SeenSet.restore(config),
       standing: restored_standing(config),
       workers: worker_modules(config)
     }}
  end

  # In-memory seen key is id+version (poll-3 bug: id-only
  # rejected edited issues in same boot; SeenSet already
  # versioned, this set must match).
  defp seen_key(item), do: {SeenSet.key(item), SeenSet.version(item)}

  # Continuity (Pedram-route step 5): the cycle counter is
  # governing state — it numbers the cycle records, the
  # plans, and the improvement organ's scoring windows —
  # so it resumes from the forecaster state the previous
  # incarnation's workload persisted after every cycle
  # (the same `"s4:state"` belief ChildS4 hydrates from).
  # Without this, a restart renumbers the cycles while the
  # forecaster's own numbering continues, and an open
  # scoring window's due cycle silently recedes. A first
  # incarnation finds no belief and starts at 0, exactly
  # as before.
  defp restored_cycle(config) do
    case Beliefs.read(config, "s4:state") do
      {:ok, %{cycle: cycle}} when is_integer(cycle) and cycle >= 0 -> cycle
      _other -> 0
    end
  end

  # The unattended standing is governing state in the
  # same sense as the cycle counter (B4 wiring,
  # 2026-12-28): a quarantine that evaporated on a
  # restart would silently restore the auto-promotion
  # a demotion stopped. It resumes from the belief the
  # standing-event path persists after every
  # transition, in the plain form
  # `Standing.serialize/1` writes. The failure
  # directions are asymmetric, deliberately (delta
  # cures, Opus seat): only a NOT-FOUND read — nothing
  # was ever persisted — starts the node graduated,
  # the state a first incarnation has always had.
  # Every other failure resumes FAIL-CLOSED as
  # `Standing.unrestorable_fallback/0` (quarantined,
  # incident owed) and joins the audit record: a
  # belief that exists but cannot be restored
  # (corrupt, foreign, or written in a superseded
  # state shape, reason `:unrestorable`), and a store
  # that cannot be read at all, where a persisted
  # quarantine cannot be ruled out (reason
  # `:unreadable`). A standing that cannot be proven
  # graduated must never become an auto-promotion.
  defp restored_standing(config) do
    case Beliefs.read(config, "sdlc:standing") do
      {:ok, stored} ->
        case Standing.restore(stored) do
          {:ok, standing} -> standing
          :error -> standing_restore_failed(config, :unrestorable)
        end

      {:error, :not_found} ->
        Standing.new()

      {:error, _unreadable} ->
        standing_restore_failed(config, :unreadable)
    end
  end

  defp standing_restore_failed(config, reason) do
    Log.record(:s1_standing_restore_failed, %{
      node_id: config.node_id,
      restored_as: :quarantined,
      reason: reason
    })

    Standing.unrestorable_fallback()
  end

  # Best-effort, like every belief write in the work
  # path: a failed write never fails the transition
  # that produced the state (the audit record carries
  # the event regardless).
  defp persist_standing(config, standing) do
    case Beliefs.put(config, "sdlc:standing", Standing.serialize(standing)) do
      :ok ->
        :ok

      {:error, reason} ->
        # The lag the Standing moduledoc discloses,
        # made detectable: the transition stands (the
        # audit record of the event carries it), but a
        # restart would restore an older standing, and
        # the chain says so.
        Log.record(:s1_standing_persist_failed, %{
          node_id: config.node_id,
          reason: inspect(reason)
        })

        :ok
    end
  end

  # No direct-trigger admission road exists: an Item handed
  # here carries no intake disposition, owner check, accept
  # mode, accounting, or SeenSet decision, so it is ignored
  # in every mode. Work enters only through a gated cycle
  # or the explicitly enabled event admission path.
  @impl Cybernetic.VSM.Node.Workload
  def handle_trigger(_trigger, state), do: {:ignore, state}

  # Server

  @impl true
  def handle_call(:run_cycle, _from, state) do
    OTEL.with_span(
      "sdlc.cycle",
      %{"node_id" => state.config.node_id, "cycle" => state.cycle + 1},
      fn -> do_run_cycle(state) end
    )
  end

  def handle_call({:admit_event, request}, _from, state) do
    {disposition, state} = do_admit_event(state, request.trigger, request.assessment)
    {:reply, disposition, state}
  end

  def handle_call(:standing, _from, state) do
    {:reply, state.standing, state}
  end

  def handle_call({:standing_event, event}, _from, state) do
    case apply_standing_event(state.standing, event) do
      {:ok, standing, effects} ->
        state = %{state | standing: standing}
        persist_standing(state.config, standing)

        Log.record(:s1_standing_event, %{
          node_id: state.config.node_id,
          event: standing_event_kind(event),
          ref: standing_event_ref(event),
          effects: effects,
          standing: standing.standing,
          incident_owed: standing.incident_owed,
          demotions: standing.demotions
        })

        summary = %{
          standing: standing.standing,
          effects: effects,
          incident_owed: standing.incident_owed,
          demotions: standing.demotions
        }

        {:reply, {:ok, summary}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  # The boundary refusal (see `record_standing_event/2`):
  # the machine's raises on misshapen evidence become an
  # error reply and no state change; a well-formed event
  # transitions exactly as the pure machine defines.
  defp apply_standing_event(standing, event) do
    {new_standing, effects} = Standing.apply_event(standing, event)
    {:ok, new_standing, effects}
  rescue
    e in [FunctionClauseError, MatchError, ArgumentError, KeyError] ->
      {:error, {:invalid_standing_event, Exception.message(e)}}
  end

  defp standing_event_kind({:escape, _ref}), do: :escape
  defp standing_event_kind({:flake, _ref}), do: :flake
  defp standing_event_kind({:incident_recorded, _ref}), do: :incident_recorded
  defp standing_event_kind({:cycle, _evidence}), do: :cycle
  defp standing_event_kind(_other), do: :unknown

  defp standing_event_ref({:cycle, %{cycle_id: cycle_id}}), do: cycle_id
  defp standing_event_ref({_kind, ref}) when is_binary(ref), do: ref
  defp standing_event_ref(_other), do: nil

  defp do_run_cycle(state) do
    config = state.config
    cycle = state.cycle + 1

    case fetch_snapshot(config) do
      {:ok, snapshot} ->
        # The gate fold: verdicts the node's workers
        # recorded in earlier cycles — or earlier runs;
        # the audit log is carried across the boundary —
        # close those item versions in the persistent
        # seen/attempted set before anything is offered,
        # so a judged version is never re-offered and an
        # edited issue (a new version) always is.
        attempts =
          SeenSet.fold_gate_outcomes(state.attempts, Log.entries_between(), config.node_id)

        state = %{state | attempts: attempts}

        # In-flight guard (Opus poll-4 review): an edit
        # landing while a coder run on the prior version
        # is live must not double-admit the issue. The
        # new version is offered once workers drain.
        in_flight = workers_active(config.node_id) > 0

        new_items =
          snapshot.items
          |> Enum.reject(&MapSet.member?(state.seen, seen_key(&1)))
          |> Enum.filter(&SeenSet.offer?(attempts, &1))
          |> Enum.reject(
            &(in_flight and SeenSet.attempted_other_version?(attempts, &1))
          )

        # Observe gating: polling is discovery, not a
        # bypass. Every newly offered Item version -- the
        # workflow repo included; no event transport ships
        # that could have decided it elsewhere, and a
        # version already recorded is absent and therefore
        # ineligible -- gets its owner-locked intake
        # disposition first. Only a positive disposition
        # whose final Category is configured `auto`, with
        # admission explicitly enabled and no global stop,
        # may be admitted (classify_items/3). Observe/off,
        # non-owner, deferred/ineligible, duplicate, stopped,
        # and unrecorded Items dispatch nothing: no worker
        # (deterministic triage included), no LLM/executor,
        # no embeddings probe, no forecast/settlement, plan,
        # or improvement cycle. Intake classification needed
        # to record the disposition is all that runs.
        dispositions = Intake.discover(new_items, config)
        {eligible, gate_reasons} = classify_items(config, new_items, dispositions)

        {settlement, plan_id, admitted, denied, attempts} =
          if eligible == [] do
            {:no_eligible_admissions, nil, 0, 0, attempts}
          else
            record_embeddings_status(config, cycle)
            settlement = run_forecast_and_settlement(config)
            plan_id = open_plan(config, cycle)
            {admitted, denied, attempts} = admit_items(state, eligible, plan_id)
            {settlement, plan_id, admitted, denied, attempts}
          end

        seen = Enum.reduce(new_items, state.seen, &MapSet.put(&2, seen_key(&1)))

        # The set is persisted at admission time, not at
        # cycle close: the acceptances are the burn the
        # cap counts, and a drain timeout must not lose
        # them.
        persist_attempts(config, attempts)
        dead_lettered = SeenSet.dead_lettered_among(attempts, snapshot.items)

        case wait_for_drain(config) do
          :ok ->
            close_plan(plan_id)
            if eligible != [], do: evaluate_goldrush()

            Log.record(
              :sdlc_cycle,
              Map.merge(
                %{
                  node_id: config.node_id,
                  cycle: cycle,
                  items_new: length(new_items),
                  snapshot_items: length(snapshot.items),
                  feed_pages: get_in(snapshot, [:pagination, :pages]),
                  admitted: admitted,
                  denied: denied,
                  eligible: length(eligible),
                  gated: length(new_items) - length(eligible),
                  gate_reasons: gate_reasons,
                  dead_lettered: dead_lettered,
                  settlement: settlement_label(settlement),
                  eos: snapshot[:eos]
                },
                cycle_coordinates(config)
              )
            )

            if eligible != [], do: run_improvement_cycle(config, cycle)

            report = %{
              cycle: cycle,
              new_items: length(new_items),
              admitted: admitted,
              denied: denied,
              eligible: length(eligible),
              gated: length(new_items) - length(eligible),
              gate_reasons: gate_reasons,
              settlement: settlement
            }

            {:reply, {:ok, report}, %{state | cycle: cycle, seen: seen, attempts: attempts}}

          {:error, {:drain_timeout, active}} ->
            # The drain rule's loud failure: the cycle does
            # not close over in-flight work. The plan stays
            # open (its tasks are still contributing), the
            # record carries the outcome and the in-flight
            # count, and the caller hears the error. The
            # items stay seen — they were admitted, and
            # their workers will record their own outcomes
            # when they land.
            Log.record(
              :sdlc_cycle,
              Map.merge(
                %{
                  node_id: config.node_id,
                  cycle: cycle,
                  outcome: :drain_timeout,
                  workers_active: active,
                  items_new: length(new_items),
                  snapshot_items: length(snapshot.items),
                  feed_pages: get_in(snapshot, [:pagination, :pages]),
                  admitted: admitted,
                  denied: denied,
                  eligible: length(eligible),
                  gated: length(new_items) - length(eligible),
                  gate_reasons: gate_reasons,
                  dead_lettered: dead_lettered,
                  settlement: settlement_label(settlement)
                },
                cycle_coordinates(config)
              )
            )

            {:reply, {:error, :drain_timeout},
             %{state | cycle: cycle, seen: seen, attempts: attempts}}
        end

      {:error, reason} ->
        Log.record(
          :sdlc_cycle,
          Map.merge(
            %{
              node_id: config.node_id,
              cycle: cycle,
              outcome: :feed_unavailable,
              reason: json_safe(reason)
            },
            cycle_coordinates(config)
          )
        )

        {:reply, {:error, :feed_unavailable}, state}
    end
  end

  # The cycle gate. The ONLY polling admissions are the
  # already-built explicitly enabled auto/admission path:
  # admission enabled (`Admission.settings/1`), no standing
  # global stop, a positive (`would_accept`) disposition
  # recorded in this same pass -- which already enforced
  # the owner lock, repo, SeenSet/duplicate, rules/hint, and
  # stop checks -- and the disposition's FINAL Category
  # configured `auto`. Hand-set producing repos, worker
  # kinds, or environment widen nothing here: producing
  # only shapes the envelope/rules, never the mode. The
  # admitted kind is the disposition's final kind, never a
  # kind-mix or hint re-derivation. Coder work then takes
  # the existing accounting backstop (reserve/valve/void/
  # settle); the event path keeps its trust locks; promotion
  # stays human-only. No new way to enable auto exists.
  # Audit coordinates (Cybernetic.Audit.Coordinates), read
  # at dispatch/record time: the final category's configured
  # mode, that mode after clamping (auto only with admission
  # explicitly enabled and no standing stop), and the node's
  # live tool grants.
  defp work_coordinates(config, kind) do
    {enabled, stopped} = admission_state(config)

    Coordinates.work(
      config.node_id,
      Intake.accept_mode(Map.get(config.target, :repo), kind),
      enabled,
      stopped
    )
  end

  defp admission_state(config) do
    case Admission.settings(config) do
      {:ok, settings} -> {true, Admission.stopped?(settings)}
      :disabled -> {false, Intake.stopped?()}
    end
  end

  # A cycle describes the whole node: per-kind configured +
  # effective modes, never one invented mode.
  defp cycle_coordinates(config) do
    {enabled, stopped} = admission_state(config)
    repo = Map.get(config.target, :repo)

    %{
      accept_modes:
        Map.new(config.worker_kinds || Worker.kinds(), fn kind ->
          configured = Intake.accept_mode(repo, kind)

          {Atom.to_string(kind),
           %{
             configured: Atom.to_string(configured),
             effective: Coordinates.effective_mode(configured, enabled, stopped)
           }}
        end),
      admission_enabled: enabled,
      tool_grants: Coordinates.live_tool_grants(config.node_id)
    }
  end

  # One classification pass over the cycle's new items:
  # the eligible list the admission path consumes and,
  # for every other item, its gate reason — derived from
  # the same admission/stop/mode reads that decided
  # eligibility, never re-read afterwards, so a reason
  # always explains the decision actually taken (a stop
  # placed or lifted mid-cycle cannot rewrite it). The
  # two lists partition `items` in feed order, so
  # `length(gate_reasons) == gated` by construction.
  # `reason` names the FIRST check the item failed, in
  # the gate's own order; the entry still carries the
  # disposition evidence beneath it, so an
  # `admission_disabled` item that was also non-owner
  # shows both layers. Recording only — eligibility is
  # exactly the pre-existing rule, unchanged.
  defp classify_items(config, items, dispositions) do
    gate =
      case Admission.settings(config) do
        :disabled -> :admission_disabled
        {:ok, settings} -> if Admission.stopped?(settings), do: :global_stop, else: :open
      end

    {eligible, gate_reasons} =
      Enum.reduce(items, {[], []}, fn item, {eligible, gate_reasons} ->
        disposition = Map.get(dispositions, {SeenSet.key(item), SeenSet.version(item)})

        case gate_verdict(config, gate, disposition) do
          {:eligible, kind} ->
            {[{item, kind, disposition} | eligible], gate_reasons}

          {:gated, reason} ->
            {eligible, [gate_reason_entry(item, disposition, reason) | gate_reasons]}
        end
      end)

    {Enum.reverse(eligible), Enum.reverse(gate_reasons)}
  end

  defp gate_verdict(_config, :admission_disabled, _disposition),
    do: {:gated, "admission_disabled"}

  defp gate_verdict(_config, :global_stop, _disposition), do: {:gated, "global_stop"}

  # Absence from the discovery map now means discovery
  # itself failed (its rescue returns an empty map): every
  # recorded prior decision comes back as a marker below,
  # so this label never claims a recorded disposition
  # does not exist.
  defp gate_verdict(_config, :open, nil), do: {:gated, "discovery_failed"}

  defp gate_verdict(config, :open, disposition) do
    case disposition do
      %{prior_not_revived: true, prior_kind: :seen_version} ->
        {:gated, "seen_version_recorded"}

      %{prior_not_revived: true, prior_kind: :trigger_received} ->
        {:gated, "prior_trigger_undecided"}

      %{prior_not_revived: true} ->
        {:gated, "prior_disposition_not_revived"}

      %{disposition: "would_accept", category: {repo, kind}}
      when is_binary(repo) and is_atom(kind) ->
        cond do
          repo != Map.get(config.target, :repo) -> {:gated, "category_repo_mismatch"}
          Intake.accept_mode(repo, kind) != :auto -> {:gated, "category_not_auto"}
          true -> {:eligible, kind}
        end

      %{disposition: "would_accept"} ->
        # Positive but its final Category is missing or
        # malformed: it cannot name this node's repo.
        {:gated, "category_malformed"}

      _not_positive ->
        {:gated, "disposition_not_positive"}
    end
  end

  # The per-item gate-reason entry, JSON-safe as built:
  # strings, an integer-or-nil number, a boolean, and a
  # repo/kind map or nil. `disposition`/`filter_reason`/
  # `seen_state`/`trigger_id` are carried verbatim from
  # the intake disposition — fresh this pass, revived, or
  # the prior not-revived marker's recorded evidence;
  # nil only when discovery failed or the record holds
  # no disposition for the version. `prior_disposition`
  # says the evidence predates this cycle. `accept_mode`
  # is the configured mode for the disposition's final
  # Category, read in this pass (live config, which may
  # differ from the mode a prior disposition recorded).
  defp gate_reason_entry(item, disposition, reason) do
    category =
      case disposition do
        %{category: {repo, kind}} when is_binary(repo) and is_atom(kind) ->
          %{repo: repo, kind: Atom.to_string(kind)}

        _other ->
          nil
      end

    %{
      item_id: SeenSet.key(item),
      item_version: SeenSet.version(item),
      number: if(is_integer(item[:number]), do: item[:number]),
      reason: reason,
      disposition: disposition_field(disposition, :disposition),
      filter_reason: disposition_field(disposition, :filter_reason),
      seen_state: disposition_field(disposition, :seen_state),
      category: category,
      accept_mode:
        if category do
          Atom.to_string(Intake.accept_mode(category.repo, disposition_kind(disposition)))
        end,
      trigger_id: disposition_field(disposition, :trigger_id),
      prior_disposition: is_map(disposition) and Map.get(disposition, :prior) == true
    }
  end

  defp disposition_kind(%{category: {_repo, kind}}) when is_atom(kind), do: kind
  defp disposition_kind(_disposition), do: nil

  defp disposition_field(disposition, field) when is_map(disposition) do
    case Map.get(disposition, field) do
      value when is_binary(value) -> value
      _other -> nil
    end
  end

  defp disposition_field(_disposition, _field), do: nil

  # The embeddings leg's in-run observability (dogfood
  # gap G4): a cycle WITH eligible admissions records the
  # layer's status — observe cycles never probe —
  # provider, model, dimensions, and the live probe's
  # verdict — as an `:embeddings_status` entry, so a run's
  # own record can prove (or refute) that the layer was
  # available to it. Recording only: nothing on the cycle
  # path branches on the result, and a layer that cannot
  # even report records `available: false` rather than
  # failing the cycle.
  defp record_embeddings_status(config, cycle) do
    status = embeddings_status()

    Log.record(:embeddings_status, %{
      node_id: config.node_id,
      cycle: cycle,
      provider: json_safe(status.provider),
      model: status.model,
      dimensions: status.dimensions,
      available: status.available,
      probe: json_safe(status.probe)
    })
  end

  defp embeddings_status do
    Embeddings.status()
  rescue
    _ ->
      %{
        provider: nil,
        model: nil,
        dimensions: nil,
        available: false,
        probe: {:error, :status_failed}
      }
  catch
    :exit, _ ->
      %{
        provider: nil,
        model: nil,
        dimensions: nil,
        available: false,
        probe: {:error, :status_failed}
      }
  end

  # Cycle stages

  defp fetch_snapshot(config) do
    feed = Map.get(config.target, :feed)

    if is_function(feed, 0) do
      case call_feed(feed) do
        {:ok, snapshot} -> {:ok, merge_bus_items(config, snapshot)}
        {:error, _reason} = error -> error
      end
    else
      {:error, :no_feed}
    end
  end

  # The node's AMQP inbox (Track E): on a bus-enabled node,
  # items delivered over the bus are drained into the same
  # snapshot the injected feed produced, so they take the
  # cycle's one work path — dedup by id against `seen`,
  # admission through ChildS3's valve, the same audit
  # records. (ChildS4's forecast still scans the injected
  # feed, as it always has; bus items are work, not a
  # second scan source.) With the bus off (or
  # the consumer unreachable) the snapshot is byte-identical
  # to the pre-bus behavior: the injected feed is the only
  # input.
  defp merge_bus_items(config, snapshot) do
    if Bus.enabled?(config) do
      case Bus.drain(config.node_id) do
        {:ok, items} -> %{snapshot | items: snapshot.items ++ items}
        {:error, _reason} -> snapshot
      end
    else
      snapshot
    end
  end

  defp call_feed(feed) do
    feed.() |> interpret_snapshot()
  rescue
    _ -> {:error, :feed_raised}
  catch
    :exit, _ -> {:error, :feed_exit}
  end

  defp interpret_snapshot({:ok, %{items: items} = snapshot}) when is_list(items) do
    {:ok, snapshot}
  end

  defp interpret_snapshot({:ok, _malformed}), do: {:error, :malformed_snapshot}
  defp interpret_snapshot({:error, reason}), do: {:error, reason}
  defp interpret_snapshot(_other), do: {:error, :malformed_snapshot}

  defp run_forecast_and_settlement(config) do
    node_id = config.node_id

    with s4 when is_pid(s4) <- Supervisor.whereis(node_id, :s4),
         {:ok, forecast} <- ChildS4.forecast(s4),
         s3 when is_pid(s3) <- Supervisor.whereis(node_id, :s3) do
      settle_and_persist(config, s4, s3, forecast)
    else
      _ -> :no_forecast
    end
  end

  # The improvement engine's per-cycle invocation
  # (Pedram-route step 3): after the cycle's record is
  # written, the node's improvement organ analyzes the
  # record, scores any due windows, and applies any
  # generated improvement through the node's own ChildS5.
  # Best-effort by design: the organ's absence (a node
  # tree without one) or failure never changes the
  # cycle's outcome — the engine's own records are its
  # account of itself. A drain-timeout cycle does not
  # invoke it: windows count completed cycles only.
  defp run_improvement_cycle(config, cycle) do
    case Supervisor.whereis(config.node_id, :improvement) do
      nil ->
        :ok

      organ ->
        try do
          Improvement.run_cycle(organ, cycle)
        catch
          :exit, _ -> :ok
        end

        :ok
    end
  end

  # Settle the forecast with ChildS3, execute the caller's
  # half of the outcome, and persist ChildS4's trend state
  # as a belief (step 2.5): the workload writes `"s4:state"`
  # under the node's namespace so a respawned node's S4
  # hydrates its demand history and calibration state from
  # the store instead of starting empty. S4 itself never
  # writes — persistence is the workload's hand, exactly
  # like the ChildS5 push above.
  defp settle_and_persist(config, s4, s3, forecast) do
    result =
      OTEL.with_span(
        "sdlc.settle",
        %{"node_id" => config.node_id, "cycle" => forecast.cycle},
        fn -> settle_forecast(config, s3, forecast) end
      )

    persist_s4_state(config, s4)
    result
  end

  defp settle_forecast(config, s3, forecast) do
    node_id = config.node_id

    result =
      case ChildS3.settle_cycle(s3, forecast) do
        {:settled, {:tighten, bounds}} ->
          execute_tighten(config, bounds)
          {:settled, :tighten}

        {:settled, :amendment_proposed} ->
          execute_amendment_outcome(config, forecast)
          {:settled, :amendment_proposed}

        {:settled, :hold} ->
          {:settled, :hold}

        {:rejected, reason} ->
          {:rejected, reason}
      end

    result
  end

  # Best-effort, like every belief write: a store that is
  # down or refuses the value leaves the cycle's outcome
  # untouched — the audit log already holds the record.
  defp persist_s4_state(config, s4) do
    metrics = ChildS4.metrics(s4)

    _ =
      Beliefs.put(config, "s4:state", %{
        history: metrics.history,
        cycle: metrics.cycle,
        pending: metrics.pending_prediction
      })

    :ok
  catch
    :exit, _ -> :ok
  end

  # The caller orchestrates the ChildS5 push (ChildS5 never
  # calls ChildS3; ChildS3 does not push its own bounds).
  # tighten/2's client function performs the push itself.
  defp execute_tighten(config, bounds) do
    case Supervisor.whereis(config.node_id, :s5) do
      nil -> {:error, :s5_unavailable}
      s5 -> ChildS5.tighten(s5, bounds)
    end
  end

  # The Pedram-route seam (spec §4.2): a settled amendment
  # need is the child's own ask, and the child's own S5 is
  # its decider — inside the cohesion ceiling its grant
  # carries. When the concluded amendment fits the frame
  # (the read-only room check, which records nothing), the
  # workload executes it through the self-amendment seam
  # and the self-amendment records are the trail: nothing
  # is proposed upward. When it does not fit — a legacy
  # child with zero room, or an ask past the ceiling — the
  # ask escalates on the parent path exactly as before:
  # the bargain channel is the recourse for what the frame
  # does not cover, not a second decider for what it does.
  defp execute_amendment_outcome(config, forecast) do
    if self_amendment_fits?(config.node_id, forecast.amendment) do
      Supervisor.self_scale_child(config.node_id, forecast.amendment, %{
        cycle: forecast.cycle
      })
    else
      escalate_amendment_proposal(config, forecast)
    end

    :ok
  end

  defp self_amendment_fits?(node_id, amendment) do
    case Supervisor.whereis(node_id, :s5) do
      nil ->
        false

      s5 ->
        try do
          ChildS5.self_amendment_room(s5, amendment) == :ok
        catch
          :exit, _ -> false
        end
    end
  end

  # The legacy escalation, unchanged: the proposal record
  # and the algedonic signal on the existing vertical
  # fabric, attributed by node_id.
  defp escalate_amendment_proposal(config, forecast) do
    node_id = config.node_id

    Log.record(:s4_amendment_proposal, %{
      child_id: node_id,
      cycle: forecast.cycle,
      amendment: forecast.amendment
    })

    # The proposal escalates on the existing vertical
    # fabric (telemetry [:cybernetic, :algedonic]),
    # attributed by node_id, alongside the audit record.
    :telemetry.execute([:cybernetic, :algedonic], %{intensity: 5}, %{
      child_id: node_id,
      kind: :amendment_proposal,
      cycle: forecast.cycle
    })

    # On a bus-enabled node the same escalation is also
    # published over AMQP (Track E) — the algedonic
    # channel is the one upward publication the bus
    # carries (Bus.publish_algedonic/3 refuses anything
    # carrying the forecast itself, §7). It rides only
    # this escalation path: when the child self-amends
    # inside its cohesion ceiling nothing escalates, on
    # any channel. Best-effort, like the telemetry: a
    # failed publish never changes the outcome.
    if Bus.enabled?(config) do
      _ =
        Bus.publish_algedonic(config, %{
          kind: :amendment_proposal,
          intensity: 5,
          detail: %{cycle: forecast.cycle}
        })

      :ok
    end

    :ok
  end

  defp open_plan(config, cycle) do
    if Process.whereis(PlanBoard) do
      goal = "SDLC cycle #{cycle} — #{Map.get(config.target, :repo)}"

      case PlanBoard.request_plan(goal, %{node_id: config.node_id, cycle: cycle}) do
        {:ok, plan_id} -> plan_id
        {:error, _} -> nil
      end
    end
  end

  defp close_plan(nil), do: :ok

  defp close_plan(plan_id) do
    PlanBoard.finalize_plan(plan_id)
    :ok
  end

  defp admit_items(state, eligible, plan_id) do
    s3 = Supervisor.whereis(state.config.node_id, :s3)

    Enum.reduce(eligible, {0, 0, state.attempts}, fn {item, kind, disposition}, counts ->
      admit_one(state, s3, item, kind, disposition, plan_id, counts)
    end)
  end

  # One item's dispatch: build its mandate, offer the
  # worker kind to the valve with the kind named, and
  # record the outcome either way — the mandate on
  # acceptance (what the node was asked to do, under what
  # limits), the refusal on denial.
  defp admit_one(state, s3, item, kind, disposition, plan_id, {admitted, denied, attempts}) do
    config = state.config

    :telemetry.execute([:cybernetic, :work, :started], %{count: 1}, %{
      node_id: config.node_id,
      kind: :sdlc_trigger,
      item_id: item[:id]
    })

    strength = if disposition.strength == "explicit", do: :explicit, else: :inferred

    case build_mandate(config, item, nil, %{kind: kind, strength: strength}) do
      {:ok, mandate} ->
        dispatch(state, s3, mandate, item, plan_id, {admitted, denied, attempts})

      {:error, reason} ->
        Log.record(
          :s1_task_denied,
          Map.merge(
            %{
              node_id: config.node_id,
              item_id: json_safe(item[:id]),
              kind: kind,
              denial: json_safe({:invalid_mandate, reason})
            },
            work_coordinates(config, kind)
          )
        )

        {admitted, denied + 1, attempts}
    end
  end

  defp dispatch(state, s3, mandate, item, plan_id, {_admitted, _denied, attempts} = counts) do
    config = state.config

    cond do
      mandate.kind == :coder and SeenSet.at_cap?(attempts, item) ->
        refuse_dead_lettered(config, mandate, item, counts)

      settings = coder_settings(config, mandate) ->
        dispatch_backstop(state, s3, mandate, item, plan_id, counts, settings)

      true ->
        valve_counts(state, s3, mandate, item, plan_id, counts, nil)
    end
  end

  defp coder_settings(config, %{kind: :coder}) do
    case Admission.settings(config) do
      {:ok, settings} -> settings
      :disabled -> nil
    end
  end

  defp coder_settings(_config, _mandate), do: nil

  # Backstop accounting (enabled coder only): stop recheck,
  # reserve, valve, void on denial. No trust loop on this
  # road -- see Admission's stated limit.
  defp dispatch_backstop(state, s3, mandate, item, plan_id, counts, settings) do
    config = state.config
    {_admitted, _denied, attempts} = counts
    now = Admission.now(settings)

    if Admission.stopped?(settings) do
      denied_counts(config, mandate, item, counts, "global_stop", %{})
    else
      id =
        "backstop:#{config.node_id}:#{SeenSet.key(item)}:#{SeenSet.version(item)}:" <>
          "#{SeenSet.coder_attempts(attempts, item) + 1}"

      case Admission.reserve_coder(config, mandate, :backstop, id, settings, now) do
        {:ok, reservation} ->
          reservation = Map.merge(reservation, %{settings: settings, path: :backstop})
          valve_counts(state, s3, mandate, item, plan_id, counts, reservation)

        {:error, reason, gate_state} ->
          denied_counts(config, mandate, item, counts, json_safe({:budget_gate, reason}), %{
            gate_state: gate_state
          })
      end
    end
  end

  defp valve_counts(state, s3, mandate, item, plan_id, {admitted, denied, attempts}, reservation) do
    config = state.config

    case offer(state, s3, mandate, item, plan_id, reservation) do
      {:ok, _task} ->
        attempts = record_acceptance(config, attempts, item, mandate)
        Log.record(:s1_task_accepted, accepted_record(config, mandate, item, reservation, %{}))
        {admitted + 1, denied, attempts}

      {:denied, denial} ->
        denied_counts(config, mandate, item, {admitted, denied, attempts}, json_safe(denial), %{})
    end
  end

  defp denied_counts(config, mandate, item, {admitted, denied, attempts}, denial, extra) do
    Log.record(
      :s1_task_denied,
      Map.merge(
        %{
          node_id: config.node_id,
          item_id: json_safe(item[:id]),
          kind: mandate.kind,
          denial: denial
        }
        |> Map.merge(work_coordinates(config, mandate.kind)),
        extra
      )
    )

    {admitted, denied + 1, attempts}
  end

  # ChildS3 starts the task inside admit, so any reservation
  # already stands; a denial voids the never-started one.
  defp offer(state, s3, mandate, item, plan_id, reservation) do
    work = fn -> run_worker_admitted(state, mandate, item, plan_id, reservation) end

    case ChildS3.admit(s3, work, mandate.kind) do
      {:ok, task} ->
        {:ok, task}

      denial ->
        if reservation do
          Admission.void_unadmitted(
            state.config,
            reservation.reservation_id,
            denial,
            reservation.settings,
            Admission.now(reservation.settings)
          )
        end

        {:denied, denial}
    end
  end

  defp accepted_record(config, mandate, item, reservation, extra) do
    base = %{
      node_id: config.node_id,
      item_id: json_safe(item[:id]),
      item_version: SeenSet.version(item),
      kind: mandate.kind,
      mandate: Mandate.to_audit(mandate)
    }

    accounted =
      if reservation do
        %{
          reservation_id: reservation.reservation_id,
          path: reservation.path,
          reserved_tokens: reservation.reserved_tokens,
          actual_tokens: nil,
          token_basis: "mandate_cap_unmetered",
          ceiling_basis: "worst_case_reservations_not_actuals",
          gate_state: reservation.gate_state
        }
      else
        %{}
      end

    base
    |> Map.merge(work_coordinates(config, mandate.kind))
    |> Map.merge(accounted)
    |> Map.merge(extra)
  end

  # Completion seam: settlement after gates/EOS/evidence, on
  # crash too (original crash preserved). Nil reservation is
  # today's run_worker exactly.
  defp run_worker_admitted(state, mandate, item, plan_id, nil) do
    run_worker(state, mandate, item, plan_id)
  end

  defp run_worker_admitted(state, mandate, item, plan_id, reservation) do
    result = run_worker(state, mandate, item, plan_id)

    Admission.settle_completion(
      state.config,
      reservation.reservation_id,
      result,
      reservation.settings
    )

    result
  rescue
    error ->
      Admission.settle_completion(
        state.config,
        reservation.reservation_id,
        :crashed,
        reservation.settings
      )

      reraise error, __STACKTRACE__
  catch
    kind, reason ->
      Admission.settle_completion(
        state.config,
        reservation.reservation_id,
        :crashed,
        reservation.settings
      )

      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  # ------------------------------------------------------------------
  # Event admission (in the workload, state coherent)

  defp do_admit_event(state, trigger, assessment) do
    case Admission.settings(state.config) do
      {:ok, settings} ->
        if Admission.event_ready?(settings) do
          revalidate_event(state, trigger, assessment, settings)
        else
          {assessment.base, state}
        end

      :disabled ->
        {assessment.base, state}
    end
  end

  defp revalidate_event(state, trigger, assessment, settings) do
    item = trigger.item
    seen = SeenSet.current_state(state.attempts, item)

    cond do
      Admission.stopped?(settings) ->
        {event_refusal(assessment, "ignored_filtered", "global_stop"), state}

      seen != nil ->
        disposition =
          assessment.base
          |> Map.merge(%{disposition: "duplicate", seen_state: Atom.to_string(seen)})

        {disposition, state}

      assessment.kind == :coder and SeenSet.at_cap?(state.attempts, item) ->
        {event_refusal(assessment, "ignored_filtered", "revalidation_failed:budget"), state}

      assessment.kind == :coder and workers_active(state.config.node_id) > 0 and
          SeenSet.attempted_other_version?(state.attempts, item) ->
        {event_refusal(assessment, "ignored_filtered", "revalidation_failed:in_flight"), state}

      assessment.hint_complete? and not Intake.complete_hint?(item) ->
        {event_refusal(assessment, "ignored_filtered", "revalidation_failed:rule"), state}

      true ->
        build_event_mandate(state, trigger, assessment, settings)
    end
  end

  defp event_refusal(assessment, disposition, reason) do
    Map.merge(assessment.base, %{
      disposition: disposition,
      filter_reason: reason,
      effective_mode: "auto",
      accept_mode: "auto"
    })
  end

  defp build_event_mandate(state, trigger, assessment, settings) do
    strength = if assessment.base.strength == "explicit", do: :explicit, else: :inferred
    overrides = %{kind: assessment.kind, strength: strength}

    case build_mandate(state.config, trigger.item, nil, overrides) do
      {:ok, mandate} ->
        trust_event(state, trigger, assessment, settings, mandate)

      {:error, _reason} ->
        {event_refusal(assessment, "ignored_filtered", "revalidation_failed:rule"), state}
    end
  end

  defp trust_event(state, trigger, assessment, settings, mandate) do
    now = Admission.now(settings)
    reservation_id = if mandate.kind == :coder, do: trigger.identity

    request = %{
      config: state.config,
      trigger: trigger,
      assessment: assessment,
      mandate: mandate,
      now: now,
      reservation_id: reservation_id
    }

    perform = fn _credential, _context ->
      perform_event(state, mandate, trigger.item, settings, now, reservation_id)
    end

    case Admission.run_trust_event(request, settings, perform) do
      {:admitted, info} -> event_admitted(state, trigger, assessment, mandate, info)
      {:not_admitted, info} -> {event_not_admitted(assessment, info), state}
    end
  end

  # Perform is admission only (60s credential): stop recheck,
  # reserve, valve. Worker execution is async and unconfirmed
  # by the kernel.
  defp perform_event(state, mandate, item, settings, now, reservation_id) do
    if Admission.stopped?(settings) do
      {:error, :global_stop}
    else
      case event_reservation(state, mandate, settings, now, reservation_id) do
        {:ok, reservation} -> offer_event(state, mandate, item, reservation)
        {:error, _reason} = error -> error
      end
    end
  end

  defp event_reservation(_state, %{kind: kind}, _settings, _now, _id) when kind != :coder,
    do: {:ok, nil}

  defp event_reservation(state, mandate, settings, now, id) do
    case Admission.reserve_coder(state.config, mandate, :event, id, settings, now) do
      {:ok, reservation} -> {:ok, Map.merge(reservation, %{settings: settings, path: :event})}
      {:error, reason, gate_state} -> {:error, {:budget_refused, reason, gate_state}}
    end
  end

  defp offer_event(state, mandate, item, reservation) do
    s3 = Supervisor.whereis(state.config.node_id, :s3)

    case offer(state, s3, mandate, item, nil, reservation) do
      {:ok, _task} ->
        {:ok,
         %{
           reservation_id: reservation && reservation.reservation_id,
           reserved_tokens: reservation && reservation.reserved_tokens,
           gate_state: reservation && reservation.gate_state,
           reservation: reservation && Map.delete(reservation, :settings),
           item_key: SeenSet.key(item),
           path: :event
         }}

      {:denied, denial} ->
        {:error, {:valve_denied, denial}}
    end
  end

  defp event_admitted(state, trigger, assessment, mandate, info) do
    item = trigger.item
    perform = info.perform || %{}
    reservation = perform[:reservation] && Map.put(perform.reservation, :path, :event)
    attempts = record_acceptance(state.config, state.attempts, item, mandate)
    persist_attempts(state.config, attempts)

    extra = %{
      path: :event,
      trigger_id: trigger.identity,
      matched_rule: assessment.rule_id,
      trust_audit_failed: info.trust_audit_failed
    }

    Log.record(
      :s1_task_accepted,
      accepted_record(state.config, mandate, item, reservation, extra)
    )

    state = %{state | attempts: attempts, seen: MapSet.put(state.seen, seen_key(item))}
    {accepted_disposition(assessment, mandate, info, perform), state}
  end

  defp accepted_disposition(assessment, mandate, info, perform) do
    record = info.record || %{}

    Map.merge(assessment.base, %{
      disposition: "accepted",
      filter_reason: nil,
      effective_mode: "auto",
      accept_mode: "auto",
      reservation_id: perform[:reservation_id],
      reserved_tokens: perform[:reserved_tokens],
      actual_tokens: nil,
      token_basis: if(mandate.kind == :coder, do: "mandate_cap_unmetered"),
      ceiling_basis: "worst_case_reservations_not_actuals",
      gate_state: perform[:gate_state] || info.gate_state,
      claim_id: record[:claim_id],
      audit_chain: record[:audit_chain],
      credential: record[:credential],
      trust_audit_failed: info.trust_audit_failed,
      promotion: :human_only,
      auto_merge: false
    })
  end

  defp event_not_admitted(assessment, info) do
    assessment.base
    |> Map.merge(%{
      disposition: info.disposition,
      filter_reason: info.filter_reason,
      effective_mode: "auto",
      accept_mode: "auto"
    })
    |> Map.merge(Map.take(info, [:gate_state, :claim_id, :detail]))
  end

  # The per-item attempt cap's refusal (SeenSet): the
  # item version has spent its accepted coder attempts
  # without reaching a gate verdict. The refusal is
  # recorded as a dead-lettering — the item is
  # quarantined for a human, listed on the cycle record
  # and the fleet verdict — alongside the standard denial
  # record, and the item is never offered to the valve.
  defp refuse_dead_lettered(config, mandate, item, {admitted, denied, attempts}) do
    attempts = SeenSet.record_dead_letter(attempts, item)

    coordinates = work_coordinates(config, mandate.kind)

    Log.record(
      :s1_item_dead_lettered,
      Map.merge(
        %{
          node_id: config.node_id,
          item_id: SeenSet.key(item),
          item_version: SeenSet.version(item),
          kind: mandate.kind,
          attempts: SeenSet.max_coder_attempts()
        },
        coordinates
      )
    )

    Log.record(
      :s1_task_denied,
      Map.merge(
        %{
          node_id: config.node_id,
          item_id: json_safe(item[:id]),
          kind: mandate.kind,
          denial: json_safe({:error, :dead_lettered})
        },
        coordinates
      )
    )

    {admitted, denied + 1, attempts}
  end

  # Acceptance accounting for the persistent set: the
  # acceptance joins the item version's history, and a
  # coder acceptance of a version already attempted is
  # recorded as what it is — a duplicate, the
  # data-quality signal the ladder's distinct-item
  # accounting answers (the acceptance itself stands;
  # it is the counting that changes).
  defp record_acceptance(config, attempts, item, mandate) do
    {attempts, attempt} = SeenSet.record_acceptance(attempts, item, mandate.kind)

    if mandate.kind == :coder and attempt > 1 do
      Log.record(
        :s1_duplicate_acceptance,
        Map.merge(
          %{
            node_id: config.node_id,
            item_id: SeenSet.key(item),
            item_version: SeenSet.version(item),
            attempt: attempt
          },
          work_coordinates(config, mandate.kind)
        )
      )
    end

    attempts
  end

  # Best-effort, like every belief write in the work
  # path: a store that refuses the set leaves the cycle's
  # outcome untouched — the audit log already holds the
  # record the set is derived from.
  defp persist_attempts(config, attempts) do
    _ = SeenSet.persist(config, attempts)
    :ok
  end

  # The worker-kind registry for this node: the built-in
  # kinds, with `config.target.workers` as the injection
  # seam (tests substitute scripted workers per kind).
  defp worker_modules(config) do
    Map.merge(
      %{triage: Triage, reviewer: Reviewer, tester: Tester, coder: Coder, tool: ToolCaller},
      Map.get(config.target, :workers, %{})
    )
  end

  # The dispatch decision: which worker kind an item gets.
  # An item carrying a `:tool` hint is a tool invocation
  # (the `:tool` kind, Track B) — the more specific
  # instruction wins over a `:work` hint. An item carrying
  # a `:work` hint naming a known kind is dispatched to
  # that kind. Everything else falls to the node's
  # dispatch kind mix (Pedram-route step 3, §6.3.3): the
  # `"improvement:params"` block's per-class default,
  # which the improvement engine may move inside the
  # envelope's existing allowance. The shipped mix is
  # `:triage` for every class — the behavior every
  # pre-seam feed already gets.
  defp kind_for_item(item, mix) do
    cond do
      tool_hint?(item) -> :tool
      item[:work] in Worker.kinds() -> item[:work]
      true -> Map.get(mix, item[:kind], :triage)
    end
  end

  defp tool_hint?(item) do
    hint = item[:tool]
    is_map(hint) and (is_binary(hint[:name]) or is_binary(hint["name"]))
  end

  # A feed-noticed item is inferred work (the observe rung):
  # the node noticed it itself; no human assigned it. An
  # item may carry its own `:acceptance` / `:scope` /
  # `:base_ref` / `:strength` / `:executor` hints (operator-
  # or feed-authored task data), which ride into the
  # mandate. The mandate's budget defaults to the program
  # caps; its executor defaults to `:glm`.
  defp build_mandate(config, item, mix \\ nil, overrides \\ %{}) do
    mix = mix || Improvement.read_params(config).kind_mix

    Mandate.new(%{
      node_id: config.node_id,
      item_id: item[:id],
      kind: overrides[:kind] || kind_for_item(item, mix),
      repo: Map.get(config.target, :repo),
      base_ref: item[:base_ref],
      scope: item[:scope] || %{paths: [], max_files: nil},
      acceptance: item[:acceptance] || %{tests: [], commands: []},
      strength: overrides[:strength] || item[:strength] || :inferred,
      executor: item[:executor] || :glm
    })
  end

  defp run_worker(state, mandate, item, plan_id) do
    OTEL.with_span(
      "sdlc.worker",
      %{
        "node_id" => state.config.node_id,
        "item_id" => json_safe(mandate.item_id),
        "kind" => Atom.to_string(mandate.kind)
      },
      fn -> do_run_worker(state, mandate, item, plan_id) end
    )
  end

  defp do_run_worker(state, mandate, item, plan_id) do
    case Map.get(state.workers, mandate.kind) do
      nil ->
        {:error, :worker_unavailable}

      worker ->
        ctx = %{
          config: state.config,
          item: item,
          plan_id: plan_id,
          llm: Map.get(state.config.target, :llm),
          repo_path: Map.get(state.config.target, :repo_path),
          runner: Map.get(state.config.target, :runner),
          db_lookup: Map.get(state.config.target, :db_lookup),
          executor: Map.get(state.config.target, :executor),
          craft_invoker: Map.get(state.config.target, :craft_invoker),
          opencode_runner: Map.get(state.config.target, :opencode_runner),
          eos: Map.get(state.config.target, :eos),
          eos_runner: Map.get(state.config.target, :eos_runner),
          tool_invoker: Map.get(state.config.target, :tool_invoker),
          audit_coordinates: work_coordinates(state.config, mandate.kind),
          belief_opts: Map.get(state.config.target, :belief_opts, []),
          promotion: Map.get(state.config.target, :promotion)
        }

        case worker.run(mandate, ctx) do
          {:ok, %{kind: :patch} = artifact} -> gate_patch(state, mandate, item, artifact, ctx)
          other -> other
        end
    end
  end

  # The gate step (producing-S1 build, step 3): a coder
  # candidate is evaluated by the 5-gate stack here, in
  # the workload, outside the worker's control. The
  # verdict joins the audit record, the artifact that
  # drains carries the gate status, and — when the node is
  # configured with an evidence dir — the patch and its
  # evidence record are written there. Nothing here, or
  # anywhere in the system, opens a pull request: a human
  # promotes a verified patch.
  defp gate_patch(state, mandate, item, artifact, ctx) do
    evidence =
      OTEL.with_span(
        "sdlc.gates",
        %{
          "node_id" => state.config.node_id,
          "item_id" => json_safe(mandate.item_id)
        },
        fn ->
          Gates.evaluate(mandate, artifact, %{
            repo_path: ctx.repo_path,
            item: item,
            runner: ctx.runner
          })
        end
      )

    # B1 slice 3: the envelope policy gate is load-bearing
    # in the promotion path. Verified + in-envelope
    # commit_local auto-promotes (signed envelope replaces
    # the human tap); refused blocks; hygiene stays human;
    # unconfigured keeps the legacy human path. Local
    # promotion only — push/merge stay envelope-denied.
    #
    # B4 wiring (2026-12-28): the node's unattended
    # standing rides the promotion config — while the
    # demotion machine holds the node quarantined,
    # PromotionGate holds an otherwise auto-promotable
    # decision to the human path (see
    # `promotion_config/2`).
    promotion = PromotionGate.decide(evidence.status, promotion_config(state, ctx))

    # UNI-073v commit executor (Jay ruling 2026-12-16):
    # decision-level is not promotion. When the gate
    # says auto-promotable and a promotion checkout is
    # configured, execute the local branch commit and
    # audit it synchronously; the artifact carries the
    # commit hash read back from the checkout.
    promotion = execute_promotion(promotion, evidence, mandate, artifact, ctx)

    Log.record(
      :s1_patch_gated,
      Map.merge(
        %{
          node_id: state.config.node_id,
          item_id: json_safe(mandate.item_id),
          item_version: SeenSet.version(item),
          status: evidence.status,
          promotion_status: promotion.status,
          promotion_held_by: promotion[:held_by],
          promotion_decision_id: promotion.receipt && promotion.receipt["decision_id"],
          promotion_envelope_hash:
            promotion.receipt && promotion.receipt["envelope_hash"],
          gates: Map.new(evidence.gates, fn {gate, result} -> {gate, result.verdict} end),
          ratchet_hits: Enum.map(evidence.gates.ratchet.hits, & &1.id),
          files_changed: evidence.files_changed
        },
        Coordinates.from_ctx(ctx)
      )
    )

    eos_completion =
      complete_eos_claim(state, mandate, artifact, evidence, ctx)

    write_evidence(state.config, mandate, artifact, evidence, eos_completion)

    # The gated state is the node's settled belief about
    # the item (step 2.5): it supersedes the coder's
    # proposal belief on the same key, now carrying the
    # gate verdict the worker never saw. Best-effort.
    _ =
      Beliefs.put(
        state.config,
        "code:#{mandate.item_id}",
        %{
          executor_status: artifact.executor_status,
          files_changed: evidence.files_changed,
          turns: artifact.turns,
          gate_status: evidence.status
        },
        ctx[:belief_opts] || []
      )

    {:ok,
     artifact
     |> Map.put(:gate_status, evidence.status)
     |> Map.put(:promotion_status, promotion.status)
     |> Map.put(:promotion_receipt, promotion.receipt)
     |> Map.put(:promotion_commit, promotion[:commit])
     |> Map.put(:promotion_branch, promotion[:branch])
     |> Map.put(:promotion_audit_seq, promotion[:audit_seq])}
  end

  # The promotion config the gate step decides over:
  # the target's configured promotion (possibly nil —
  # the unconfigured legacy path, which has no decision
  # for standing to hold and keeps its exact shape) with
  # the node's current standing merged in. Only a map
  # config gains the key; anything else passes through
  # untouched, as PromotionGate's fail-closed clauses
  # expect.
  defp promotion_config(state, ctx) do
    case ctx[:promotion] do
      %{} = promotion -> Map.put(promotion, :standing, state.standing.standing)
      other -> other
    end
  end

  @doc false
  def execute_promotion(%{status: :auto_promotable} = promotion, evidence, mandate, artifact, ctx) do
    config = ctx[:promotion]

    if is_map(config) and is_binary(config[:checkout_path]) do
      # Whole promotion (recovery, preflight, intent,
      # commit, final audit) serialized per checkout:
      # no concurrent invocation can reconcile another
      # invocation's in-progress branch.
      lock = {{:vaos_promotion, config.checkout_path}, self()}

      :global.trans(lock, fn ->
        execute_promotion_locked(promotion, evidence, mandate, artifact, ctx, config)
      end)
    else
      promotion
    end
  end

  defp execute_promotion_locked(promotion, evidence, mandate, artifact, ctx, config) do
    branch = CommitExecutor.promotion_branch(mandate.item_id, artifact.patch)

    with {:ok, _recovered} <- reconcile_promotion_intents_locked(ctx, config),
         {:ok, %{base: base, base_branch: base_branch}} <-
           CommitExecutor.promotion_preflight(config.checkout_path, branch) do
      # Intent only after ownership preflight (branch
      # absent, checkout clean, base recorded), so
      # recovery can distinguish this invocation's
      # commit from any pre-existing branch.
      intent =
        promotion_audit(ctx, :s1_patch_promotion_intent,
          Map.merge(
            %{
              node_id: ctx.config.node_id,
              item_id: json_safe(mandate.item_id),
              branch: branch,
              base: base,
              base_branch: base_branch,
              checkout_path: config.checkout_path,
              repo: config.repo,
              patch_sha256:
                :crypto.hash(:sha256, artifact.patch) |> Base.encode16(case: :lower),
              files: evidence.files_changed,
              promotion_decision_id: promotion.receipt["decision_id"],
              promotion_envelope_hash: promotion.receipt["envelope_hash"]
            },
            Coordinates.from_ctx(ctx)
          )
        )

      case intent do
        {:error, reason} ->
          Map.merge(promotion, %{
            status: :promotion_audit_failed,
            audit_error: inspect(reason)
          })

        {:ok, intent_seq} ->
          do_execute_promotion(promotion, evidence, mandate, artifact, ctx, config, intent_seq)
      end
    else
      {:error, reason} ->
        # Recovery failure or preflight refusal gates
        # the new promotion: nothing executes.
        Map.merge(promotion, %{
          status: :promotion_recovery_failed,
          error: inspect(reason)
        })
    end
  end

  defp do_execute_promotion(promotion, evidence, mandate, artifact, ctx, config, intent_seq) do
      result =
        CommitExecutor.execute(%{
          checkout_path: config.checkout_path,
          patch: artifact.patch,
          item_id: mandate.item_id,
          files_changed: evidence.files_changed,
          receipt: promotion.receipt,
          gate_status: evidence.status,
          hygiene_verdict: evidence.gates.hygiene.verdict,
          repo: config.repo,
          envelope_hash: config.envelope_hash,
          max_age_seconds: Map.get(config, :max_age_seconds, 3600),
          require_audit_provenance: Map.get(config, :require_audit_provenance, false)
        })

      case result do
        {:ok, %{branch: branch, commit: commit, base: base, files: files}} ->
          audit =
            promotion_audit(ctx, :s1_patch_promoted,
              Map.merge(
                %{
                  node_id: ctx.config.node_id,
                  item_id: json_safe(mandate.item_id),
                  branch: branch,
                  commit: commit,
                  base: base,
                  files: files,
                  intent_seq: intent_seq,
                  checkout_path: config.checkout_path,
                  repo: config.repo,
                  promotion_decision_id: promotion.receipt["decision_id"],
                  promotion_envelope_hash: promotion.receipt["envelope_hash"]
                },
                Coordinates.from_ctx(ctx)
              )
            )

          case audit do
            {:ok, seq} ->
              Map.merge(promotion, %{
                status: :auto_promoted,
                branch: branch,
                commit: commit,
                audit_seq: seq
              })

            {:error, reason} ->
              # Ambiguous timeout: the promoted entry may
              # have landed. The snapshot read queues
              # behind the append in the log mailbox, so
              # this lookup resolves it authoritatively —
              # never roll back a promotion the chain
              # already records.
              case promoted_entry(branch, commit, promotion.receipt["decision_id"]) do
                {:error, lookup_reason} ->
                  # Chain unavailable is not proof of
                  # absence: preserve branch, intent stays
                  # unresolved for reconciliation.
                  Map.merge(promotion, %{
                    status: :promotion_audit_failed,
                    branch: branch,
                    commit: commit,
                    audit_error: inspect(reason),
                    rollback_error: inspect(lookup_reason)
                  })

                %{"seq" => seq} ->
                  Map.merge(promotion, %{
                    status: :auto_promoted,
                    branch: branch,
                    commit: commit,
                    audit_seq: seq,
                    audit_recovered: true
                  })

                nil ->
                  rollback_after_audit_failure(
                    promotion,
                    config,
                    branch,
                    commit,
                    base,
                    reason
                  )
              end
          end

        {:error, reason} ->
          _ =
            Log.record_sync(
              :s1_patch_promotion_failed,
              Map.merge(
                %{
                  node_id: ctx.config.node_id,
                  item_id: json_safe(mandate.item_id),
                  branch: CommitExecutor.promotion_branch(mandate.item_id, artifact.patch),
                  intent_seq: intent_seq,
                  checkout_path: config.checkout_path,
                  repo: config.repo,
                  reason: inspect(reason),
                  unresolved:
                    match?({:promotion_failed_rollback_failed, _, _}, reason),
                  promotion_decision_id: promotion.receipt["decision_id"]
                },
                Coordinates.from_ctx(ctx)
              )
            )

          Map.merge(promotion, %{status: :promotion_failed, error: inspect(reason)})
      end
  end

  defp promoted_entry(branch, commit, decision_id) do
    # Single snapshot barrier: verify and read the
    # exact same prefix, so log death between calls
    # cannot turn landed entry into apparent absence.
    case verified_entries() do
      {:ok, entries} -> promoted_entry_verified(entries, branch, commit, decision_id)
      {:error, reason} -> {:error, {:audit_unavailable, reason}}
    end
  end

  defp verified_entries do
    case Log.read_snapshot() do
      nil ->
        {:error, :not_running}

      snapshot ->
        case Log.verify_snapshot(snapshot) do
          {:ok, _chain} -> {:ok, Log.entries_snapshot(snapshot, nil, nil)}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp promoted_entry_verified(entries, branch, commit, decision_id) do
    Enum.find(entries, fn e ->
      e["type"] == "s1_patch_promoted" and
        get_in(e, ["payload", "branch"]) == branch and
        get_in(e, ["payload", "commit"]) == commit and
        get_in(e, ["payload", "promotion_decision_id"]) == decision_id
    end)
  end

  defp rollback_after_audit_failure(promotion, config, branch, commit, base, reason) do
    # Fail-closed across the commit-to-audit window: a
    # commit whose final audit write failed (and did
    # not land) is rolled back, so no unaudited
    # promotion survives. Rollback failure names
    # branch+commit for reconciliation.
    case CommitExecutor.rollback_promotion(config.checkout_path, branch, commit, base) do
      :ok ->
        Map.merge(promotion, %{
          status: :promotion_audit_failed_rolled_back,
          branch: branch,
          commit: commit,
          audit_error: inspect(reason)
        })

      {:error, rollback_reason} ->
        Map.merge(promotion, %{
          status: :promotion_audit_failed,
          branch: branch,
          commit: commit,
          audit_error: inspect(reason),
          rollback_error: inspect(rollback_reason)
        })
    end
  end

  @doc false
  def reconcile_promotion_intents(ctx, config) do
    lock = {{:vaos_promotion, config.checkout_path}, self()}
    :global.trans(lock, fn -> reconcile_promotion_intents_locked(ctx, config) end)
  end

  defp reconcile_promotion_intents_locked(ctx, config) do
    case verified_entries() do
      {:ok, entries} -> reconcile_promotion_intents_verified(ctx, config, entries)
      {:error, reason} -> {:error, {:audit_unavailable, reason}}
    end
  end

  defp reconcile_promotion_intents_verified(ctx, config, entries) do

    # Resolution binds the exact intent sequence, and
    # reconciliation only touches intents recorded for
    # THIS checkout — another checkout's unresolved
    # intent is never resolved against this tree.
    resolved =
      entries
      |> Enum.filter(fn e ->
        e["type"] in ["s1_patch_promoted", "s1_patch_promotion_reconciled"] or
          (e["type"] == "s1_patch_promotion_failed" and
             get_in(e, ["payload", "unresolved"]) != true)
      end)
      |> MapSet.new(&get_in(&1, ["payload", "intent_seq"]))

    intents =
      Enum.filter(entries, fn e ->
        e["type"] == "s1_patch_promotion_intent" and
          is_binary(get_in(e, ["payload", "branch"])) and
          get_in(e, ["payload", "checkout_path"]) == config.checkout_path and
          not MapSet.member?(resolved, e["seq"])
      end)

    results = Enum.map(intents, &reconcile_intent(ctx, config, &1))

    if Enum.all?(results, &(&1 == :ok)),
      do: {:ok, length(results)},
      else: {:error, results}
  end

  defp reconcile_intent(ctx, config, intent) do
    payload = intent["payload"]
    branch = payload["branch"]

    base_payload = %{
      node_id: ctx.config.node_id,
      item_id: payload["item_id"],
      branch: branch,
      intent_seq: intent["seq"],
      patch_sha256: payload["patch_sha256"],
      files: payload["files"],
      promotion_decision_id: payload["promotion_decision_id"],
      promotion_envelope_hash: payload["promotion_envelope_hash"],
      recovered: true
    }

    case CommitExecutor.promotion_tip(config.checkout_path, branch) do
      :absent ->
        # Absent branch is not proof of cleanup: ignored
        # patch residue hides from git status. Only
        # resolve absent when declared files match base.
        case CommitExecutor.promotion_residue(
               config.checkout_path,
               payload["base"],
               payload["files"]
             ) do
          :clean ->
            audit_result(
              promotion_audit(
                ctx,
                :s1_patch_promotion_reconciled,
                Map.put(base_payload, :outcome, "absent")
              )
            )

          {:residue, paths} ->
            {:error, {:unreconciled_intent, branch, {:residue, paths}}}
        end

      {:ok, tip} ->
        cond do
          tip.commit == tip.head and tip.commit == payload["base"] ->
            # Empty branch at intent base (interrupted
            # rollback): residue check gates resolution.
            case CommitExecutor.promotion_residue(
                   config.checkout_path,
                   payload["base"],
                   payload["files"]
                 ) do
              :clean ->
                # Crash after checkout -b leaves HEAD on
                # the empty branch; restore recorded base
                # first so branch deletion can succeed.
                restored =
                  if is_binary(payload["base_branch"]) do
                    CommitExecutor.restore_base(
                      config.checkout_path,
                      payload["base_branch"],
                      payload["base"]
                    )
                  else
                    :ok
                  end

                case restored do
                  :ok ->
                    case CommitExecutor.rollback_promotion(
                           config.checkout_path,
                           branch,
                           tip.commit,
                           tip.head
                         ) do
                  :ok ->
                    audit_result(
                      promotion_audit(
                        ctx,
                        :s1_patch_promotion_reconciled,
                        Map.put(base_payload, :outcome, "absent")
                      )
                    )

                      {:error, reason} ->
                        {:error, reason}
                    end

                  {:error, reason} ->
                    {:error, {:unreconciled_intent, branch, reason}}
                end

              {:residue, paths} ->
                {:error, {:unreconciled_intent, branch, {:residue, paths}}}
            end

          not promotion_commit_identity?(tip, payload) ->
            {:error, {:unreconciled_intent, branch, :commit_identity_mismatch}}

          tip.head == payload["base"] ->
            audit_result(
              promotion_audit(
                ctx,
                :s1_patch_promoted,
                Map.merge(base_payload, %{commit: tip.commit, base: tip.parent})
              )
            )

          tip.head == tip.commit and is_binary(payload["base_branch"]) ->
            # Crash after commit, before base checkout:
            # identity proven, restore base, then audit.
            case CommitExecutor.restore_base(
                   config.checkout_path,
                   payload["base_branch"],
                   payload["base"]
                 ) do
              :ok ->
                audit_result(
                  promotion_audit(
                    ctx,
                    :s1_patch_promoted,
                    Map.merge(base_payload, %{commit: tip.commit, base: tip.parent})
                  )
                )

              {:error, reason} ->
                {:error, {:unreconciled_intent, branch, reason}}
            end

          true ->
            {:error, {:unreconciled_intent, branch, :head_not_base_or_promotion}}
        end

      other ->
        {:error, {:unreconciled_intent, branch, inspect(other)}}
    end
  end

  # Commit identity for recovery: parent is the base
  # recorded at intent (branch was absent then),
  # changed files equal the intent set, author is the
  # fleet executor, message names item + decision.
  defp promotion_commit_identity?(tip, payload) do
    tip.parent == payload["base"] and
      tip.files == Enum.sort(payload["files"] || []) and
      tip.author_email == "vaos-fleet@localhost" and
      String.contains?(
        tip.message,
        "vaos: promote verified patch for item #{payload["item_id"]}"
      ) and
      String.contains?(
        tip.message,
        "Envelope decision #{payload["promotion_decision_id"]}"
      ) and
      String.contains?(tip.message, "Patch sha256 #{payload["patch_sha256"]}")
  end

  defp audit_result({:ok, _seq}), do: :ok
  defp audit_result({:error, reason}), do: {:error, reason}

  # Audit seam for promotion records; tests inject a
  # recorder to prove the commit-to-audit failure
  # window rolls back. Production is Log.record_sync.
  defp promotion_audit(ctx, type, payload) do
    case ctx[:promotion_audit_recorder] do
      recorder when is_function(recorder, 2) -> recorder.(type, payload)
      _ -> Log.record_sync(type, payload)
    end
  end

  def execute_promotion(promotion, _evidence, _mandate, _artifact, _ctx), do: promotion

  defp write_evidence(config, mandate, artifact, evidence, eos_completion) do
    case Map.get(config.target, :evidence_dir) do
      dir when is_binary(dir) ->
        File.mkdir_p!(dir)
        base = Path.join(dir, "#{mandate.item_id}")
        File.write!(base <> ".patch", artifact.patch)

        payload = %{
          node_id: config.node_id,
          item_id: mandate.item_id,
          mandate: Mandate.to_audit(mandate),
          status: evidence.status,
          gates: evidence.gates,
          setup: evidence[:setup],
          files_changed: evidence.files_changed,
          executor_status: artifact.executor_status,
          turns: artifact.turns,
          craft_study: artifact[:craft_study],
          eos: eos_completion
        }

        File.write!(base <> ".evidence.json", Jason.encode!(payload, pretty: true))
        :ok

      _other ->
        :ok
    end
  end

  # --- EOS card completion (directive 2) --------------
  #
  # When the coder claimed a board card for this item,
  # the gate verdict completes it: the gate record is
  # bound into the epic's evidence (hash-bound — a later
  # change to the bound section, e.g. a re-verification
  # after the verified files move, makes `epic.py stale`
  # flag the claim), the card is released at the status
  # the verdict maps to, and the post-completion stale
  # scan is returned so it lands in the node's evidence
  # record. A completion failure is recorded and returned
  # as an error slice — never hidden, never retried
  # silently, and it never un-gates the patch: the gate
  # verdict stands on its own audit record either way.
  defp complete_eos_claim(state, mandate, artifact, evidence, ctx) do
    case artifact[:eos_claim] do
      %{card_id: card_id, epic: epic, agent: agent} ->
        do_complete_eos_claim(state, mandate, artifact, evidence, ctx, %{
          card_id: card_id,
          epic: epic,
          agent: agent
        })

      _other ->
        nil
    end
  end

  defp do_complete_eos_claim(state, mandate, artifact, evidence, ctx, claim) do
    opts = if runner = ctx[:eos_runner], do: [runner: runner], else: []
    binding = eos_binding(ctx.repo_path, mandate, artifact, evidence, claim.card_id)

    completion = %{
      release_status: eos_release_status(evidence.status),
      note: "SDLC gate verdict: #{evidence.status}",
      binding: binding
    }

    ident = %{card_id: claim.card_id, agent: claim.agent}

    case EOS.complete_card(ctx.repo_path, claim.epic, ident, completion, opts) do
      {:ok, %{stale: stale}} ->
        Log.record(
          :s1_eos_completion,
          Map.merge(
            %{
              node_id: state.config.node_id,
              item_id: json_safe(mandate.item_id),
              card_id: claim.card_id,
              gate_status: evidence.status,
              release_status: completion.release_status,
              stale_count: stale.count,
              stale_items: stale.items
            },
            Coordinates.from_ctx(ctx)
          )
        )

        %{
          card_id: claim.card_id,
          claim_id: binding && binding.claim_id,
          gate_status: evidence.status,
          release_status: completion.release_status,
          stale_count: stale.count,
          stale_items: stale.items
        }

      {:error, reason} ->
        Log.record(
          :s1_eos_completion_failed,
          Map.merge(
            %{
              node_id: state.config.node_id,
              item_id: json_safe(mandate.item_id),
              card_id: claim.card_id,
              gate_status: evidence.status,
              reason: inspect(reason)
            },
            Coordinates.from_ctx(ctx)
          )
        )

        %{card_id: claim.card_id, gate_status: evidence.status, error: inspect(reason)}
    end
  end

  # The claim binding for a gated candidate. The
  # per-file hashes are of the PATCHED tree (what the
  # gates actually evaluated), recomputed from the
  # patch itself; if they cannot be computed the
  # binding is skipped — the card still completes and
  # the stale scan still runs, but no hash claim is
  # made the adapter cannot stand behind.
  defp eos_binding(repo_path, mandate, artifact, evidence, card_id) do
    case EOS.patched_file_hashes(repo_path, artifact.patch, evidence.files_changed) do
      {:ok, hashes} ->
        %{
          card_id: card_id,
          claim_id: "AMCP-" <> card_id,
          title: "SDLC gate record for card #{card_id} (#{mandate.item_id})",
          summary:
            "The coder candidate for #{mandate.item_id} was evaluated by the SDLC 5-gate stack: #{evidence.status}.",
          reuse:
            "Promote only while this binding is fresh; re-verify after any change to the bound files.",
          remaining: eos_remaining(evidence.status),
          verdict: eos_verdict(evidence.status),
          resolution: eos_resolution(evidence.status),
          heading: "Gate record — #{mandate.item_id}",
          section_body: eos_section_body(mandate, evidence, hashes)
        }

      {:error, _reason} ->
        nil
    end
  end

  defp eos_section_body(mandate, evidence, hashes) do
    gate_lines =
      evidence.gates
      |> Enum.sort_by(fn {gate, _result} -> Atom.to_string(gate) end)
      |> Enum.map_join("; ", fn {gate, result} -> "#{gate}: #{result.verdict}" end)

    hash_lines =
      hashes
      |> Enum.sort()
      |> Enum.map_join("", fn {path, sha} -> "- #{path} sha256 (patched tree): #{sha}\n" end)

    "- Item: #{mandate.item_id}\n" <>
      "- Gate status: #{evidence.status}\n" <>
      "- Gates: #{gate_lines}\n" <>
      "- Files changed: #{Enum.join(evidence.files_changed, ", ")}\n" <>
      hash_lines <>
      "- Full patch + JSON evidence: the node's evidence record (:s1_patch_gated) and its evidence dir.\n"
  end

  defp eos_release_status(:verified), do: "done"
  defp eos_release_status(:human_required), do: "blocked"
  defp eos_release_status(:incomplete), do: "todo"
  defp eos_release_status(:rejected), do: "blocked"
  defp eos_release_status(_other), do: "blocked"

  defp eos_verdict(:verified), do: "established"
  defp eos_verdict(:human_required), do: "conditional"
  defp eos_verdict(:rejected), do: "refuted"
  defp eos_verdict(_other), do: "open"

  defp eos_resolution(:verified), do: "answered"
  defp eos_resolution(:rejected), do: "answered"
  defp eos_resolution(:human_required), do: "partial"
  defp eos_resolution(_other), do: "open"

  defp eos_remaining(:verified), do: "A human promotes the verified patch to a draft PR."

  defp eos_remaining(:rejected),
    do: "The candidate was rejected by the gates; see the gate record."

  defp eos_remaining(:human_required), do: "A human reviews the flagged gate outcomes."
  defp eos_remaining(_other), do: "The gate run was incomplete; see the gate record."

  # The drain rule (see the moduledoc): admitted tasks are
  # owned by ChildS3, and the cycle is done only when the
  # node's live worker count actually reaches zero. The
  # wait is bounded by the node's `target.drain_timeout_ms`
  # (default and cap thirty minutes; sizing note at
  # `@default_drain_timeout_ms`), and a timeout is a loud cycle
  # failure — `{:error, {:drain_timeout, active}}` with the
  # in-flight count — never a silent pass. (The bound this
  # replaces was ~10 seconds and returned `:ok` either
  # way, so a cycle could close — and its node retire —
  # over a live coder task; the step-4.5 re-proof's
  # missing-belief anomaly traced to exactly that.)
  defp wait_for_drain(config) do
    timeout = drain_timeout_ms(config.target)
    deadline = System.monotonic_time(:millisecond) + timeout
    poll_drain(config.node_id, deadline)
  end

  defp poll_drain(node_id, deadline) do
    case workers_active(node_id) do
      0 ->
        :ok

      active ->
        if System.monotonic_time(:millisecond) >= deadline do
          {:error, {:drain_timeout, active}}
        else
          Process.sleep(@drain_poll_ms)
          poll_drain(node_id, deadline)
        end
    end
  end

  defp workers_active(node_id) do
    case Supervisor.whereis(node_id, :s3) do
      nil ->
        0

      s3 ->
        try do
          ChildS3.metrics(s3).workers_active
        catch
          :exit, _ -> 0
        end
    end
  end

  defp register_goldrush_rule(node_id) do
    if Process.whereis(Engine) do
      try do
        Engine.register_rule(%{
          name: "sdlc-burst-#{node_id}",
          evaluator: :burst_traffic,
          mode: :shadow,
          params: %{}
        })
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  defp evaluate_goldrush do
    if Process.whereis(Engine) do
      try do
        Engine.evaluate_now()
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  defp settlement_label({:settled, action}), do: action
  defp settlement_label({:rejected, _reason}), do: :rejected
  defp settlement_label(:no_forecast), do: :no_forecast
  defp settlement_label(:no_eligible_admissions), do: :no_eligible_admissions

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); a feed's error term is feed-shaped, so anything
  # that is not already a JSON scalar is recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
