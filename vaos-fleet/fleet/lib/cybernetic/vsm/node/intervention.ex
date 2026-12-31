defmodule Cybernetic.VSM.Node.Intervention do
  @moduledoc """
  The algedonic intervention ladder — the parent's only
  coercive instrument over the node fleet (Pedram-route
  redesign, step 4; spec `docs/PEDRAM-ROUTE-SPEC.md` §7).

  Step 4 is the step where the parent lets go. Children
  hold real S5 authority (step 1), spawn under their own
  governance (step 2), and improve themselves through
  their own policy organ (step 3); the routine settlement
  layer that used to sit above them is removed, and what
  remains above the organism is exactly Beer's cohesion
  model: the two grant channels, and this ladder —
  intervention that is exceptional, never routine. Most
  signals live and die at witness. The ladder exists for
  the unit that is hurting the whole and cannot stop
  itself.

  ## Evaluation

  The Fleet drives one evaluation per pass
  (`evaluate/0`); tests and operators may call it directly.
  An evaluation reads the audit record and the live
  directory, computes the §7.2 signal set per node, and
  advances each node's ladder episode by at most one rung:

  - **L0 — Witness.** The signal is recorded
    (`:algedonic_intervention`, rung `:witness`, with the
    deciding evidence) and surfaced. No action on the unit.
  - **L1 — Attenuate.** The parent pushes a tightening
    through the amendment protocol
    (`Cybernetic.VSM.Recursive.Supervisor.scale_child/2`):
    the operative `workers` and `rate_limit` bounds are
    halved (floored at 1; `memory_mb` is not attenuated —
    it is the unit's survival bound, and squeezing it would
    trip the unit's own violation ladder and muddy this
    ladder's record). ChildS5's refusal rights apply
    exactly as to any proposal: a refused attenuation is
    recorded with its reason, and the ladder does NOT
    escalate on the refusal — it escalates, next
    evaluation, on the signal's persistence, with the
    refusal in evidence.
  - **L2 — Suspend.** A hold is placed through
    `Lifecycle.set_hold/2`: the
    node lives — it measures, forecasts, settles — but its
    valve refuses admissions (`{:error, :suspended}`). The
    rung's RELEASE is a cooldown and a half-open probe
    (fleet-governance build, 2026-12-07): while the
    signal persists, the hold stands through a cooldown
    of evaluations, then lifts for a probe window. The
    probe is judged on the record the window itself
    produced — a gate verdict for the node with no fresh
    runaway beside it clears the episode
    (`:algedonic_cleared` with `probe: :passed`); a fresh
    runaway inside the window, or a window that expires
    with the signal still standing and no judged work to
    show, re-engages the hold and stands as the episode's
    one failed probe. The classic shape, deliberately:
    the signal a spend episode trips on is history — a
    day's accumulated acceptances cannot un-happen — so
    persistence alone no longer climbs from suspend to
    retire; demonstrated behavior under watch does. A
    passed probe closes its episode; a signal that still
    stands afterward (the day's burn is still over the
    line) is a NEW episode's business, witnessed fresh —
    the ladder never pretends the burn didn't happen, it
    only refuses to let history alone hold a node that
    has since done judged work.
  - **L3 — Retire.** The node is retired with cause
    `:algedonic_intervention` through
    `Cybernetic.VSM.Recursive.Supervisor.kill_child/2`:
    sub-nodes first, forcibly, the drain guard overridden
    at this rung only, each override recorded with the
    in-flight count it interrupted. From L2, retire is
    reached on persistence past a failed probe's fresh
    cooldown — the unit was given its window under watch
    and failed it, or produced nothing in it.

  Each rung requires the episode's signal to persist into
  a later evaluation — one rung per evaluation, never a
  slide from witness to retire inside a single pass. Each
  rung is audit-recorded as `:algedonic_intervention` with
  rung, signal, intensity, and deciding evidence. When
  the signal is absent across a full window (two
  consecutive evaluations), the episode closes with an
  `:algedonic_cleared` record and any standing hold is
  lifted — de-escalation is recorded with the same care
  as escalation.

  A node that is not live cannot be acted on: episodes
  open only on live units, and an open episode holds its
  rung, unrecorded, while its unit is dead, until the
  unit is live again or the signal clears. A unit that
  stopped itself (ChildS3's own ladder) is witnessed once
  per death — rung `:witness`, signal `:self_stop` — and
  never escalated against: the parent does not intervene
  on a corpse, it records that the algedonic channel
  worked.

  ## The signal set (§7.2, thresholds as specified there)

  - `:spend_runaway` (7) — family accounting over
    `:s1_task_accepted`: the family rooted at a node
    (itself plus descendants by id path) has accepted more
    than half its daily posture — the §5.3 per-node daily
    cap of 10 coder tasks, the family's budget — inside
    the first quarter of the UTC day. The accounting
    counts DISTINCT items (fleet-governance build,
    2026-12-07): the same item accepted repeatedly is one
    unit of work, recorded upstream as
    `:s1_duplicate_acceptance`, and no longer burns the
    posture it once suspended a node with. Coder-kind
    acceptances are the burn the posture caps; token burn
    is not in the record (the default LLM path does not
    meter it) and is not estimated here.
  - `:loop_unclosed` (6) — two or more `:sdlc_cycle`
    records with outcome `:drain_timeout` for the node in
    the trailing hour (the drain rule's loud failures,
    a reference change).
  - `:gate_stuck` (6) — the node's admission gate read
    closed at 12 consecutive evaluations (the parent poll
    of ChildS3's metrics) while the node lives: it has not
    self-stopped, and it is not working.
  - `:crash_loop` (8) — three or more `:child_died`
    records for the node id in the trailing hour.
  - `:memory_loss` (5) — the node's beliefs probe
    (`Cybernetic.VSM.Node.Beliefs.read_all/1`) fails at 3
    consecutive evaluations. The probe runs only when the
    belief store is part of the deployment (its process
    exists): a store that was never booted is an absent
    seam, not a failing one, and is not counted.
  - `:self_stop` (9) — the node's own ChildS3 ladder
    ended it (Lifecycle's `:child_terminated_confirmed`
    with cause `:self_stop`). Witness-only, by the rule
    above.

  ## State

  Ladder state lives in this process: episodes, poll
  counters, witnessed self-stops. What survives a
  restart is rebuilt at the ladder's FIRST evaluation,
  never at init — the boot order makes init the wrong
  moment: this process boots mid-tree, before the audit
  log (which boots at the end of the assembly) and
  before the continuity restore worker (which runs
  last), so an init-time read finds neither the
  recovered record nor the re-asserted snapshot. That
  ordering is the episode-restore repair's founding
  fact (2026-12-07): through a reference change the init-time
  replay below read a log that was not running yet in
  every real boot and rebuilt nothing, so each fleet run
  opened with an empty ladder while the ChildS3 holds —
  re-derived at node spawn, when the log IS up — stood
  on, and a suspended node's episode simply did not
  exist to release it. By the first evaluation the boot
  has completed, and three sources are merged, in this
  order:

  - the **replay** of this ladder's own
    `:algedonic_intervention` and `:algedonic_cleared`
    records in sequence order: an episode resumes at its
    recorded rung — persistence of the signal escalates
    from there, never back at witness — and a self-stop
    witnessed before the restart is not witnessed twice;
  - the **persisted episode map**
    (`Cybernetic.VSM.Node.Intervention.Episodes`), the
    ladder's own bookkeeping carried in the belief store
    under the fleet namespace and across run boundaries
    by the Step 5 snapshot. It is merged OVER the replay
    per node: the persisted word is the ladder's latest,
    and it carries what the replay cannot rebuild — the
    cooldown count, the absence count, the open probe,
    the failed-probe mark. The ladder re-persists the map
    after every evaluation that changed it. Restore is
    exact-or-refused, the Step 5 discipline: a corrupt
    or shape-mismatched map restores as no episodes, and
    the two sources below still account for the fleet;
  - the **bare-hold reconciliation**: a live node whose
    ChildS3 hold stands in the record with no episode
    from either source above it — its ladder records
    lost, or placed by an incarnation whose restore was
    refused — is given a minimal episode at the suspended
    rung (`:algedonic_episode_reconciled`), so the
    release machinery evaluates it forward like any
    other: it does NOT clear at restore, and it does NOT
    stand forever — the cooldown runs, the probe opens,
    and the episode resolves by the ordinary rules.

  The poll counters (`:gate_stuck`, `:memory_loss`)
  cannot be rebuilt — polls are observations, not
  records — and restart fresh. The audit record — not
  this process — remains the durable account of every
  rung.

  A probe left open across the restart never verdicts —
  its window's evidence is split by the boundary — and
  its lifted hold is re-placed by the first suspended
  evaluation that finds it standing down
  (reconcile_hold/1), so the resumed episode's cooldown
  is served under the hold like any other. (Before the
  repair, the replay also lost the cooldown and the
  failed-probe mark; the persisted map carries both
  now, and only the open probe itself is still dropped,
  deliberately, on the ground above.)
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Intervention.Episodes
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  # The §7.2 thresholds (spec: [elaboration] there; the
  # daily posture itself is §5.3 — the owner's program caps,
  # family-accounted). Code constants, not grant terms:
  # no unit can amend them.
  @daily_task_posture 10
  @spend_burn_fraction 0.5
  @spend_day_fraction 0.25
  @drain_threshold 2
  @drain_window_s 3_600
  @crash_threshold 3
  @crash_window_s 3_600
  @gate_stuck_polls 12
  @memory_loss_probes 3
  @clear_evaluations 2
  # The L2 release's rhythm (fleet-governance build,
  # 2026-12-07): evaluations the hold stands under a
  # persisting signal before the half-open probe opens,
  # and evaluations the probe window stays open awaiting
  # its evidence. Both follow the ladder's existing
  # two-evaluation window (@clear_evaluations).
  @probe_cooldown_evaluations 2
  @probe_window_evaluations 2

  @intensities %{
    spend_runaway: 7,
    loop_unclosed: 6,
    gate_stuck: 6,
    crash_loop: 8,
    memory_loss: 5,
    self_stop: 9
  }

  @rung_names %{0 => :witness, 1 => :attenuate, 2 => :suspend, 3 => :retire}

  # ------------------------------------------------------------------
  # Client API
  # ------------------------------------------------------------------

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}
  end

  @doc """
  Run one ladder evaluation over the fleet's recorded
  state and advance every open episode by at most one
  rung. Returns `{:ok, report}` where the report carries
  the `:algedonic_intervention` payloads recorded this
  evaluation (`interventions`), the `:algedonic_cleared`
  payloads (`cleared`), and the episodes still open
  (`open_episodes`, node id → rung name).
  """
  @spec evaluate() :: {:ok, map()}
  def evaluate do
    GenServer.call(__MODULE__, :evaluate, 30_000)
  end

  # ------------------------------------------------------------------
  # Server
  # ------------------------------------------------------------------

  @impl true
  def init(opts) do
    state = %{
      clock: Keyword.get(opts, :clock, &DateTime.utc_now/0),
      episodes: %{},
      gate_polls: %{},
      memory_probes: %{},
      witnessed: MapSet.new(),
      restored: false,
      persisted: %{},
      # The ladder's audit replay (refresh_audit/1): a
      # cursor this process owns, beside the record types
      # its rebuild, reconciliation, signals, and probes
      # read, in sequence order
      audit_cursor: nil,
      audit_entries: []
    }

    {:ok, rebuild_state(state)}
  end

  # Continuity (Pedram-route step 5): rebuild the episodes
  # and the witnessed set from the ladder's own records,
  # in sequence order. A rung record for a non-self-stop
  # signal opens or advances the node's episode to that
  # rung (the rung-2 record's evidence carries the rung-1
  # outcome as `prior_attenuation`; both shapes are read);
  # a retire record or an all-clear record closes it.
  # Self-stop witnessing is reconstructed by pairing: each
  # self-stop intervention record answers the oldest
  # still-unwitnessed self-stop confirmation for that
  # child, in order — deaths nobody witnessed (the ladder
  # was down) stay unwitnessed and are witnessed by the
  # first evaluation after the restart, exactly as
  # witness_self_stops/2 would have done live.
  #
  # This runs at init AND again at the first evaluation
  # (ensure_restored/1): at init, in the real boot, the
  # log is not running yet and the replay finds nothing —
  # the episode-restore repair's founding fact (see the
  # moduledoc's State section). Re-running it when the
  # record is actually there is what makes the rebuild
  # real; it is a pure function of the record, so the
  # second run simply sees more of it.
  defp rebuild_state(state) do
    state = refresh_audit(state)

    {episodes, witnessed, _pending} =
      Enum.reduce(state.audit_entries, {state.episodes, state.witnessed, %{}}, &replay_entry/2)

    %{state | episodes: episodes, witnessed: witnessed}
  end

  # The record this ladder reads, kept current over the
  # log's proven tail (Log.entries_since/1): the first
  # refresh of an incarnation — and any cursor the barrier
  # cannot prove — is the full snapshot, later ones decode
  # only new entries. Only the types the rebuild, the
  # reconciliation, the signals, and the probes read are
  # retained, in sequence order, so every consumer below
  # sees exactly the entries its own filters would have
  # kept from a whole-chain read; the in-memory scans over
  # those retained types still grow with their history, the
  # read and decode do not. A down log is the empty record,
  # as the whole-chain read answered, and the cursor drops
  # with it.
  @audit_types [
    "child_terminated_confirmed",
    "algedonic_intervention",
    "algedonic_episode_reconciled",
    "algedonic_cleared",
    "node_hold_placed",
    "node_hold_lifted",
    "s1_task_accepted",
    "s1_patch_gated",
    "sdlc_cycle",
    "child_died"
  ]

  defp refresh_audit(state) do
    case Log.entries_since(state.audit_cursor) do
      :not_running ->
        %{state | audit_cursor: nil, audit_entries: []}

      {:full, entries, cursor} ->
        %{state | audit_cursor: cursor, audit_entries: relevant(entries)}

      {:tail, entries, cursor} ->
        %{state | audit_cursor: cursor, audit_entries: state.audit_entries ++ relevant(entries)}
    end
  end

  defp relevant(entries), do: Enum.filter(entries, &(&1["type"] in @audit_types))

  # The first evaluation's restore (episode-restore
  # repair, 2026-12-07): merge the three durable sources
  # — replay, persisted episodes, bare-hold
  # reconciliation — and mark the ladder restored, so the
  # merge runs exactly once per incarnation. Later
  # incarnations restore again from the then-current
  # sources. The merged map is also the persistence
  # baseline: an evaluation that changes nothing writes
  # nothing.
  defp ensure_restored(%{restored: true} = state), do: state

  defp ensure_restored(state) do
    state = rebuild_state(state)
    episodes = Map.merge(state.episodes, Episodes.restore())
    state = %{state | episodes: episodes}
    state = reconcile_bare_holds(state)
    %{state | restored: true, persisted: state.episodes}
  end

  # Persist the episode map whenever an evaluation
  # changed it — the carry the next incarnation restores
  # from. Best-effort through the belief seam, like every
  # continuity write: a lost write is accounted for by
  # the replay and the reconciliation, never silently
  # (the map is re-persisted at the next change).
  defp persist_episodes(state) do
    if state.episodes != state.persisted do
      _ = Episodes.persist(state.episodes)
      %{state | persisted: state.episodes}
    else
      state
    end
  end

  # ------------------------------------------------------------------
  # Bare-hold reconciliation
  # ------------------------------------------------------------------

  # A hold can outlive its episode: the record carries
  # the placement (ChildS3 re-derives the flag from it at
  # spawn, so the hold is IN FORCE) while no source above
  # restored the episode that governed it. Left alone,
  # that hold stands forever — nothing exists to age it.
  # Reconciliation gives every such node a minimal
  # episode at the suspended rung, recorded as
  # `:algedonic_episode_reconciled`, and the ordinary
  # machinery takes it from there: the signal's absence
  # ages the all-clear (which lifts the hold), its
  # persistence serves the cooldown and opens the probe.
  # The episode is deliberately minimal — fresh counters,
  # no attenuation outcome, no failed probe: everything
  # the record cannot account for starts at its honest
  # zero, and the watermark is the hold's own placement,
  # so the episode claims nothing from before it.
  defp reconcile_bare_holds(state) do
    state = refresh_audit(state)
    entries = state.audit_entries
    children = Recursive.list_children()
    live_ids = MapSet.new(children, & &1.id)

    Enum.reduce(children, state, fn %{id: node_id}, st ->
      reconcile_bare_hold(node_id, entries, live_ids, st)
    end)
  end

  defp reconcile_bare_hold(node_id, entries, live_ids, state) do
    with true <- MapSet.member?(live_ids, node_id),
         nil <- Map.get(state.episodes, node_id),
         {:ok, hold_seq} <- standing_hold(entries, node_id),
         %{held: true} <- safe_metrics(node_id) do
      episode = %{
        signal: last_ladder_signal(entries, node_id) || :spend_runaway,
        rung: 2,
        attenuation: nil,
        clear: 0,
        cooldown: 0,
        probe: nil,
        probe_failed: false,
        started_seq: hold_seq,
        reconciled: true
      }

      Log.record(:algedonic_episode_reconciled, %{
        child_id: node_id,
        signal: episode.signal,
        from: :standing_hold,
        hold_seq: hold_seq
      })

      put_in(state.episodes[node_id], episode)
    else
      _other -> state
    end
  end

  # The record's verdict on a node's hold, in the shape
  # ChildS3's own re-derivation reads: the latest of
  # placement, lift, and termination for the child
  # decides. `{:ok, placement_seq}` when the latest word
  # is a placement, `:none` otherwise (no hold records at
  # all, a lift, or a termination — the flag dies with
  # the unit it held).
  defp standing_hold(entries, node_id) do
    Enum.reduce(entries, :none, fn
      %{"type" => "node_hold_placed", "seq" => seq, "payload" => %{"child_id" => ^node_id}},
      _acc ->
        {:ok, seq}

      %{"type" => type, "payload" => %{"child_id" => ^node_id}}, _acc
      when type in ["node_hold_lifted", "child_terminated_confirmed"] ->
        :none

      _entry, acc ->
        acc
    end)
  end

  # The signal of the node's most recent ladder record —
  # the reconciled episode's driving signal. A hold with
  # no ladder record at all (placed by an incarnation
  # whose records were lost) falls back to the caller.
  defp last_ladder_signal(entries, node_id) do
    Enum.reduce(entries, nil, fn
      %{"type" => "algedonic_intervention", "payload" => %{"child_id" => ^node_id} = payload},
      _acc ->
        signal_named(payload["signal"])

      _entry, acc ->
        acc
    end)
  end

  defp safe_metrics(node_id) do
    Recursive.get_child_metrics(node_id)
  catch
    :exit, _ -> %{}
  end

  defp replay_entry(
         %{"type" => "child_terminated_confirmed", "seq" => seq, "payload" => payload},
         acc
       ) do
    {episodes, witnessed, pending} = acc

    if payload["cause"] == "self_stop" do
      queue = Map.get(pending, payload["child_id"], [])
      {episodes, witnessed, Map.put(pending, payload["child_id"], queue ++ [seq])}
    else
      acc
    end
  end

  defp replay_entry(
         %{"type" => "algedonic_intervention", "seq" => seq, "payload" => payload},
         acc
       ) do
    {episodes, witnessed, pending} = acc
    child_id = payload["child_id"]

    case payload["signal"] do
      "self_stop" ->
        case Map.get(pending, child_id, []) do
          [seq | rest] ->
            {episodes, MapSet.put(witnessed, {child_id, seq}), Map.put(pending, child_id, rest)}

          [] ->
            acc
        end

      signal_name ->
        case rung_number(payload["rung"]) do
          nil ->
            acc

          3 ->
            {Map.delete(episodes, child_id), witnessed, pending}

          rung ->
            episode = %{
              signal: signal_named(signal_name),
              rung: rung,
              attenuation:
                Episodes.decode_attenuation(
                  payload["evidence"]["attenuation"] || payload["evidence"]["prior_attenuation"]
                ),
              clear: 0,
              cooldown: 0,
              probe: nil,
              probe_failed: false,
              started_seq: seq,
              reconciled: false
            }

            {Map.put(episodes, child_id, episode), witnessed, pending}
        end
    end
  end

  # A reconciliation record answers a standing hold with
  # no episode: replay restores the minimal episode it
  # created, so a second restart reconciles nothing twice
  # and the episode ages from its recorded watermark. A
  # later rung record for the node overwrites it, as any
  # rung record does.
  defp replay_entry(
         %{"type" => "algedonic_episode_reconciled", "payload" => payload},
         acc
       ) do
    {episodes, witnessed, pending} = acc

    episode = %{
      signal: signal_named(payload["signal"]) || :spend_runaway,
      rung: 2,
      attenuation: nil,
      clear: 0,
      cooldown: 0,
      probe: nil,
      probe_failed: false,
      started_seq: payload["hold_seq"] || 0,
      reconciled: true
    }

    {Map.put(episodes, payload["child_id"], episode), witnessed, pending}
  end

  defp replay_entry(%{"type" => "algedonic_cleared", "payload" => payload}, acc) do
    {episodes, witnessed, pending} = acc
    {Map.delete(episodes, payload["child_id"]), witnessed, pending}
  end

  defp replay_entry(_entry, acc), do: acc

  defp rung_number(name) do
    Enum.find_value(@rung_names, fn {number, rung} ->
      if Atom.to_string(rung) == name, do: number
    end)
  end

  defp signal_named(name) do
    Enum.find(Map.keys(@intensities), fn signal -> Atom.to_string(signal) == name end)
  end

  @impl true
  def handle_call(:evaluate, _from, state) do
    state = ensure_restored(state)
    {report, state} = run_evaluation(state)
    {:reply, {:ok, report}, persist_episodes(state)}
  end

  # ------------------------------------------------------------------
  # The evaluation
  # ------------------------------------------------------------------

  defp run_evaluation(state) do
    now = state.clock.()
    state = refresh_audit(state)
    entries = state.audit_entries
    children = Recursive.list_children()
    live_ids = MapSet.new(children, & &1.id)

    gate_polls = update_gate_polls(state.gate_polls, children)
    memory_probes = update_memory_probes(state.memory_probes, children)

    ctx = %{
      entries: entries,
      now: now,
      roots: family_roots(entries, live_ids),
      all_ids: candidate_ids(entries, live_ids),
      gate_polls: gate_polls,
      memory_probes: memory_probes
    }

    {witnessed_records, state} =
      witness_self_stops(entries, %{
        state
        | gate_polls: gate_polls,
          memory_probes: memory_probes
      })

    node_ids =
      MapSet.union(ctx.all_ids, MapSet.new(Map.keys(state.episodes)))

    {records, state} =
      Enum.reduce(node_ids, {[], state}, fn node_id, {records, st} ->
        signals = active_signals(node_id, ctx)
        {new_records, st} = step_node(node_id, signals, MapSet.member?(live_ids, node_id), st)
        {records ++ new_records, st}
      end)

    interventions = Enum.filter(records, &(&1.type == :algedonic_intervention))
    cleared = Enum.filter(records, &(&1.type == :algedonic_cleared))

    report = %{
      interventions: witnessed_records ++ interventions,
      cleared: cleared,
      open_episodes: Map.new(state.episodes, fn {id, ep} -> {id, @rung_names[ep.rung]} end)
    }

    {report, state}
  end

  # ------------------------------------------------------------------
  # Self-stop witnessing (never an episode)
  # ------------------------------------------------------------------

  # A unit that ended itself is witnessed once per death:
  # the confirmation's sequence number is the death's
  # identity, so a fleet respawn under the same id that
  # self-stops again is witnessed again, and the same
  # death is never counted twice.
  defp witness_self_stops(entries, state) do
    {records, witnessed} =
      Enum.reduce(entries, {[], state.witnessed}, fn entry, {records, witnessed} ->
        with "child_terminated_confirmed" <- entry["type"],
             "self_stop" <- entry["payload"]["cause"],
             key = {entry["payload"]["child_id"], entry["seq"]},
             false <- MapSet.member?(witnessed, key) do
          payload = %{
            child_id: entry["payload"]["child_id"],
            rung: :witness,
            signal: :self_stop,
            intensity: @intensities.self_stop,
            evidence: %{cause: :self_stop}
          }

          Log.record(:algedonic_intervention, payload)

          {[%{type: :algedonic_intervention, payload: payload} | records],
           MapSet.put(witnessed, key)}
        else
          _ -> {records, witnessed}
        end
      end)

    {Enum.reverse(records), %{state | witnessed: witnessed}}
  end

  # ------------------------------------------------------------------
  # The episode machine — one rung per evaluation
  # ------------------------------------------------------------------

  defp step_node(node_id, signals, live?, state) do
    episode = Map.get(state.episodes, node_id)

    cond do
      episode == nil ->
        maybe_open_episode(node_id, signals, live?, state)

      reconciled_suspended?(episode) ->
        escalate_suspended(node_id, episode, signals, live?, state)

      signal_active?(episode, signals) ->
        escalate(node_id, episode, signals, live?, state)

      true ->
        age_clear(node_id, episode, live?, state)
    end
  end

  # A reconciled episode (bare-hold reconciliation) is
  # evaluated forward on the suspended rung's own path —
  # cooldown, then probe — whether or not its signal
  # currently computes: the all-clear shortcut would
  # release the hold on absence alone, before the unit
  # has shown any judged work, and the reconciliation
  # exists precisely to make the release earned. Once
  # its probe resolves, the mark is spent (close_probe/5
  # clears it; a pass closes the episode) and the
  # ordinary signal-driven rules govern what remains.
  defp reconciled_suspended?(episode), do: episode.reconciled and episode.rung == 2

  defp escalate_suspended(node_id, episode, signals, live?, state) do
    episode = %{episode | clear: 0}
    state = put_in(state.episodes[node_id], episode)

    if live? do
      rung_suspended(node_id, episode, evidence_for(episode.signal, signals), state)
    else
      {[], state}
    end
  end

  # Episodes open only on live units: a dead id's signals
  # are already in the record (its deaths are Lifecycle's
  # entries), and there is nothing to act on. If the id is
  # live again — a fleet respawn — the persisting evidence
  # opens its episode then.
  defp maybe_open_episode(node_id, signals, live?, state) do
    if live? do
      case driving_signal(signals) do
        nil -> {[], state}
        signal -> open_episode(node_id, signal, state)
      end
    else
      {[], state}
    end
  end

  defp open_episode(node_id, signal, state) do
    payload = record_intervention(node_id, 0, signal.signal, signal.evidence)

    episode = %{
      signal: signal.signal,
      rung: 0,
      attenuation: nil,
      clear: 0,
      cooldown: 0,
      probe: nil,
      probe_failed: false,
      started_seq: head_seq(),
      reconciled: false
    }

    {[payload], put_in(state.episodes[node_id], episode)}
  end

  # The audit sequence number of the record just
  # written — an episode's watermark for the bare-hold
  # reconciliation (a hold placed after the episode's
  # current rung opened is a different hold from the one
  # the episode placed). 0 when the log is not running:
  # no record, no watermark to claim.
  defp head_seq do
    case Log.head() do
      {seq, _hash} -> seq
      nil -> 0
    end
  end

  defp escalate(node_id, episode, signals, live?, state) do
    episode = %{episode | clear: 0}
    state = put_in(state.episodes[node_id], episode)

    if live? do
      evidence = evidence_for(episode.signal, signals)

      case episode.rung do
        0 -> rung_attenuate(node_id, episode, evidence, state)
        1 -> rung_suspend(node_id, episode, evidence, state)
        2 -> rung_suspended(node_id, episode, evidence, state)
      end
    else
      # Nothing to act on: the episode holds its rung,
      # unrecorded, until the unit is live again or the
      # signal clears.
      {[], state}
    end
  end

  defp rung_attenuate(node_id, episode, evidence, state) do
    outcome = attenuate(node_id)

    payload =
      record_intervention(
        node_id,
        1,
        episode.signal,
        Map.put(evidence, :attenuation, outcome)
      )

    episode = %{episode | rung: 1, attenuation: outcome}
    {[payload], put_in(state.episodes[node_id], episode)}
  end

  defp rung_suspend(node_id, episode, evidence, state) do
    outcome =
      case Lifecycle.set_hold(node_id, true) do
        :ok -> %{result: :placed}
        {:error, reason} -> %{result: :error, reason: inspect(reason)}
      end

    evidence =
      evidence
      |> Map.put(:hold, outcome)
      |> Map.put(:prior_attenuation, episode.attenuation)

    payload = record_intervention(node_id, 2, episode.signal, evidence)
    {[payload], put_in(state.episodes[node_id], %{episode | rung: 2, cooldown: 0})}
  end

  # ------------------------------------------------------------------
  # L2 in force — the cooldown and the half-open probe
  # ------------------------------------------------------------------

  # The suspended rung's persistence path (fleet-governance
  # build, 2026-12-07). The signal a spend episode trips on
  # is history — a day's accumulated acceptances cannot
  # un-happen — so persistence alone can no longer be the
  # road from suspend to retire: the unit would climb for
  # having behaved badly EARLIER today, however it behaves
  # now. Instead the hold stands through a cooldown of
  # evaluations, then lifts for a probe window; the probe
  # is judged on the record the window itself produced
  # (probe_verdict/3), and only a probe that failed —
  # re-tripped, or expired with the signal still standing
  # and no judged work to show — leaves the unit on the
  # road to retire. A signal that goes absent at any
  # point takes the ordinary all-clear path (age_clear/4)
  # and none of this runs.
  defp rung_suspended(node_id, episode, evidence, state) do
    cond do
      episode.probe != nil ->
        probe_verdict(node_id, episode, state)

      episode.cooldown < @probe_cooldown_evaluations ->
        reconcile_hold(node_id)
        {[], put_in(state.episodes[node_id], %{episode | cooldown: episode.cooldown + 1})}

      episode.probe_failed ->
        rung_retire(node_id, episode, evidence, state)

      true ->
        open_probe(node_id, episode, evidence, state)
    end
  end

  # Outside a probe, a suspended episode's hold must
  # actually stand. It can fail to after a restart that
  # caught a probe open: the record's last word on the
  # hold is the probe's lift, and the rebuilt episode
  # resumes at its rung with no probe to verdict. The
  # metrics say whether the hold stands; re-place it only
  # when it does not — the normal path (hold placed at
  # the suspend rung, never lifted since) calls nothing
  # and records nothing.
  defp reconcile_hold(node_id) do
    case Recursive.get_child_metrics(node_id) do
      %{held: false} -> Lifecycle.set_hold(node_id, true)
      _other -> :ok
    end
  catch
    :exit, _ -> :ok
  end

  # Open the probe: lift the hold and mark the record's
  # head, so the verdict can judge only what the window
  # produced. A lift the Lifecycle refuses (the unit left
  # the directory between the liveness check and here)
  # opens nothing: the episode stands at its rung and the
  # cooldown restarts.
  defp open_probe(node_id, episode, evidence, state) do
    case Lifecycle.set_hold(node_id, false) do
      :ok ->
        opened_seq =
          case Log.head() do
            {seq, _hash} -> seq
            nil -> 0
          end

        evidence =
          evidence
          |> Map.put(:hold, %{result: :lifted})
          |> Map.put(:probe, :opened)
          |> Map.put(:prior_attenuation, episode.attenuation)

        payload = record_intervention(node_id, 2, episode.signal, evidence)
        episode = %{episode | probe: %{opened_seq: opened_seq, window: 0}, cooldown: 0}
        {[payload], put_in(state.episodes[node_id], episode)}

      {:error, reason} ->
        record = record_probe_open_failed(node_id, episode, evidence, reason)
        episode = %{episode | cooldown: 0}
        {[record], put_in(state.episodes[node_id], episode)}
    end
  end

  defp record_probe_open_failed(node_id, episode, evidence, reason) do
    evidence =
      evidence
      |> Map.put(:hold, %{result: :error, reason: inspect(reason)})
      |> Map.put(:probe, :open_failed)
      |> Map.put(:prior_attenuation, episode.attenuation)

    record_intervention(node_id, 2, episode.signal, evidence)
  end

  # The probe's verdict, judged on the window's own
  # record:
  #
  # - a FRESH runaway inside the window (the family's
  #   distinct coder acceptances since the probe opened
  #   themselves past the burn threshold) re-trips it;
  # - a gate verdict for the node since the probe opened
  #   — terminal judged work, produced while the hold was
  #   lifted, with no fresh runaway beside it — passes
  #   it: the episode closes on an `:algedonic_cleared`
  #   record carrying `probe: :passed`;
  # - neither within the window expires it.
  #
  # A probe that does not pass re-engages the hold and
  # stands as the episode's one failed probe
  # (close_probe/5): persistence past a fresh cooldown
  # then retires the unit (rung_suspended/4).
  defp probe_verdict(node_id, episode, state) do
    probe = episode.probe
    # Refreshed here, not read from the evaluation's
    # snapshot: the probe's evidence is judged as of now,
    # as its whole-chain read judged it.
    state = refresh_audit(state)
    entries = state.audit_entries
    fresh = fresh_distinct_count(entries, node_id, probe.opened_seq)

    cond do
      fresh > @daily_task_posture * @spend_burn_fraction ->
        close_probe(node_id, episode, state, :retripped, %{
          fresh_distinct_coder_items: fresh
        })

      gated_since?(entries, node_id, probe.opened_seq) ->
        payload = %{
          child_id: node_id,
          signal: episode.signal,
          from_rung: :suspend,
          evaluations_absent: episode.clear,
          probe: :passed
        }

        Log.record(:algedonic_cleared, payload)

        {[%{type: :algedonic_cleared, payload: payload}],
         %{state | episodes: Map.delete(state.episodes, node_id)}}

      probe.window + 1 >= @probe_window_evaluations ->
        close_probe(node_id, episode, state, :expired, %{})

      true ->
        episode = %{episode | probe: %{probe | window: probe.window + 1}}
        {[], put_in(state.episodes[node_id], episode)}
    end
  end

  defp close_probe(node_id, episode, state, outcome, extra_evidence) do
    hold =
      case Lifecycle.set_hold(node_id, true) do
        :ok -> %{result: :placed}
        {:error, reason} -> %{result: :error, reason: inspect(reason)}
      end

    evidence =
      %{probe: outcome, hold: hold, prior_attenuation: episode.attenuation}
      |> Map.merge(extra_evidence)

    payload = record_intervention(node_id, 2, episode.signal, evidence)
    episode = %{episode | probe: nil, probe_failed: true, cooldown: 0, reconciled: false}
    {[payload], put_in(state.episodes[node_id], episode)}
  end

  # The family's distinct coder items accepted since a
  # sequence number — the probe window's fresh burn.
  defp fresh_distinct_count(entries, node_id, opened_seq) do
    entries
    |> Enum.filter(fn entry ->
      entry["type"] == "s1_task_accepted" and
        entry["payload"]["kind"] == "coder" and
        family_member?(entry["payload"]["node_id"], node_id) and
        entry["seq"] > opened_seq
    end)
    |> distinct_items()
  end

  # A gate verdict for the node itself since a sequence
  # number — the probe item, judged.
  defp gated_since?(entries, node_id, opened_seq) do
    Enum.any?(entries, fn entry ->
      entry["type"] == "s1_patch_gated" and
        entry["payload"]["node_id"] == node_id and
        entry["seq"] > opened_seq
    end)
  end

  defp rung_retire(node_id, episode, evidence, state) do
    outcome =
      case Recursive.kill_child(node_id, :algedonic_intervention) do
        :ok -> %{result: :retired}
        {:error, reason} -> %{result: :error, reason: inspect(reason)}
      end

    payload =
      record_intervention(
        node_id,
        3,
        episode.signal,
        Map.put(evidence, :retirement, outcome)
      )

    {[payload], %{state | episodes: Map.delete(state.episodes, node_id)}}
  end

  defp age_clear(node_id, episode, live?, state) do
    clear = episode.clear + 1

    if clear >= @clear_evaluations do
      if episode.rung >= 2 and live? do
        Lifecycle.set_hold(node_id, false)
      end

      payload = %{
        child_id: node_id,
        signal: episode.signal,
        from_rung: @rung_names[episode.rung],
        evaluations_absent: clear
      }

      Log.record(:algedonic_cleared, payload)

      {[%{type: :algedonic_cleared, payload: payload}],
       %{state | episodes: Map.delete(state.episodes, node_id)}}
    else
      {[], put_in(state.episodes[node_id], %{episode | clear: clear})}
    end
  end

  defp record_intervention(node_id, rung, signal, evidence) do
    payload = %{
      child_id: node_id,
      rung: @rung_names[rung],
      signal: signal,
      intensity: @intensities[signal],
      evidence: evidence
    }

    Log.record(:algedonic_intervention, payload)
    %{type: :algedonic_intervention, payload: payload}
  end

  # ------------------------------------------------------------------
  # L1 — attenuation through the amendment protocol
  # ------------------------------------------------------------------

  # Halve the throughput bounds of the node's operative
  # envelope (see the moduledoc for why memory is left
  # alone). The child's own S5 decides: adoption and
  # refusal are both outcomes, recorded by the caller.
  defp attenuate(node_id) do
    envelope = Recursive.get_child_metrics(node_id).envelope

    if envelope do
      bounds = %{
        workers: max(1, div(envelope.workers, 2)),
        rate_limit: max(1, div(envelope.rate_limit, 2))
      }

      case Recursive.scale_child(node_id, bounds) do
        {:ok, _new_envelope} -> %{result: :adopted, bounds: bounds}
        {:error, :amendment_refused, reason} -> %{result: :refused, reason: reason}
        {:error, reason} -> %{result: :error, reason: inspect(reason)}
      end
    else
      %{result: :error, reason: "not_live"}
    end
  end

  # ------------------------------------------------------------------
  # Signal accounting (§7.2)
  # ------------------------------------------------------------------

  defp active_signals(node_id, ctx) do
    [
      spend_signal(node_id, ctx),
      loop_signal(node_id, ctx),
      gate_signal(node_id, ctx),
      crash_signal(node_id, ctx),
      memory_signal(node_id, ctx)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp driving_signal([]), do: nil
  defp driving_signal(signals), do: Enum.max_by(signals, & &1.intensity)

  defp signal_active?(episode, signals) do
    Enum.any?(signals, &(&1.signal == episode.signal))
  end

  defp evidence_for(signal, signals) do
    case Enum.find(signals, &(&1.signal == signal)) do
      nil -> %{}
      found -> found.evidence
    end
  end

  # Family burn over the accepted-task record: the family
  # rooted at this node (itself plus descendants by id
  # path) against the §5.3 daily posture, inside the
  # day's first quarter. Computed for family roots only —
  # a sub-node's burn is its root's signal, accounted
  # once, there.
  #
  # The count is DISTINCT items (fleet-governance build,
  # 2026-12-07): the same item accepted ten times is one
  # unit of work attempted ten times, not ten units of
  # runaway throughput — the circuit-breaker canon counts
  # only signals that mean the system is runaway. The
  # duplicates themselves are recorded upstream as
  # `:s1_duplicate_acceptance` (a data-quality signal);
  # the raw count rides the evidence for the record, and
  # the threshold judges the distinct count.
  defp spend_signal(node_id, ctx) do
    if MapSet.member?(ctx.roots, node_id) do
      today = DateTime.to_date(ctx.now)
      fraction = day_fraction(ctx.now)
      accepted = family_coder_acceptances(ctx.entries, node_id, today)
      distinct = distinct_items(accepted)

      if distinct > @daily_task_posture * @spend_burn_fraction and
           fraction < @spend_day_fraction do
        %{
          signal: :spend_runaway,
          intensity: @intensities.spend_runaway,
          evidence: %{
            accepted_coder_today: length(accepted),
            distinct_coder_items_today: distinct,
            daily_posture: @daily_task_posture,
            day_fraction: fraction
          }
        }
      end
    end
  end

  # The family's coder acceptances on a UTC day — the
  # raw material of the burn accounting, shared by the
  # signal and the probe's fresh-burst check.
  defp family_coder_acceptances(entries, root, date) do
    Enum.filter(entries, fn entry ->
      entry["type"] == "s1_task_accepted" and
        entry["payload"]["kind"] == "coder" and
        family_member?(entry["payload"]["node_id"], root) and
        entry_date(entry) == date
    end)
  end

  # Distinct item identities in an acceptance list, keyed
  # by (node, item). An acceptance carrying no item
  # identity counts as its own item — the conservative
  # reading, and the only one available for records that
  # predate the identity.
  defp distinct_items(accepted) do
    accepted
    |> Enum.map(fn entry ->
      case entry["payload"]["item_id"] do
        nil -> {:seq, entry["seq"]}
        item_id -> {:item, entry["payload"]["node_id"], item_id}
      end
    end)
    |> Enum.uniq()
    |> length()
  end

  defp loop_signal(node_id, ctx) do
    count =
      Enum.count(ctx.entries, fn entry ->
        entry["type"] == "sdlc_cycle" and
          entry["payload"]["node_id"] == node_id and
          entry["payload"]["outcome"] == "drain_timeout" and
          within_window?(entry, ctx.now, @drain_window_s)
      end)

    if count >= @drain_threshold do
      %{
        signal: :loop_unclosed,
        intensity: @intensities.loop_unclosed,
        evidence: %{drain_failures_in_window: count, window_seconds: @drain_window_s}
      }
    end
  end

  defp gate_signal(node_id, ctx) do
    polls = Map.get(ctx.gate_polls, node_id, 0)

    if polls >= @gate_stuck_polls do
      %{
        signal: :gate_stuck,
        intensity: @intensities.gate_stuck,
        evidence: %{consecutive_closed_polls: polls}
      }
    end
  end

  defp crash_signal(node_id, ctx) do
    count =
      Enum.count(ctx.entries, fn entry ->
        entry["type"] == "child_died" and
          entry["payload"]["child_id"] == node_id and
          within_window?(entry, ctx.now, @crash_window_s)
      end)

    if count >= @crash_threshold do
      %{
        signal: :crash_loop,
        intensity: @intensities.crash_loop,
        evidence: %{deaths_in_window: count, window_seconds: @crash_window_s}
      }
    end
  end

  defp memory_signal(node_id, ctx) do
    probes = Map.get(ctx.memory_probes, node_id, 0)

    if probes >= @memory_loss_probes do
      %{
        signal: :memory_loss,
        intensity: @intensities.memory_loss,
        evidence: %{consecutive_failed_probes: probes}
      }
    end
  end

  # ------------------------------------------------------------------
  # Poll counters — gate state and the beliefs probe
  # ------------------------------------------------------------------

  defp update_gate_polls(polls, children) do
    # Counters belong to live nodes only: a dead node's
    # count is dropped, so its gate signal clears from the
    # accounting instead of freezing at the threshold.
    polls = Map.take(polls, Enum.map(children, & &1.id))

    Enum.reduce(children, polls, fn %{id: id, metrics: metrics}, acc ->
      if metrics && metrics.gate_open == false do
        Map.update(acc, id, 1, &(&1 + 1))
      else
        Map.delete(acc, id)
      end
    end)
  end

  # The beliefs probe counts a node's consecutive seam
  # failures. It runs only when the store is deployed
  # (see the moduledoc): with no store process there is
  # nothing to lose, and live nodes' counters stand (a
  # dead node's counter is pruned with its row either
  # way).
  defp update_memory_probes(probes, children) do
    deployed = Process.whereis(BeliefSet) != nil
    probes = Map.take(probes, Enum.map(children, & &1.id))

    Enum.reduce(children, probes, fn %{id: id}, acc ->
      count_memory_probe(acc, id, deployed)
    end)
  end

  defp count_memory_probe(acc, _id, false), do: acc

  defp count_memory_probe(acc, id, true) do
    case memory_probe(id) do
      :failed -> Map.update(acc, id, 1, &(&1 + 1))
      _other -> Map.delete(acc, id)
    end
  end

  # One beliefs probe: :failed only when the node has a
  # config and its store answers an error; anything else
  # (a read that answers, a child with no node config)
  # clears the count.
  defp memory_probe(node_id) do
    with {:ok, config} <- NodeSupervisor.node_config(node_id),
         {:error, _reason} <- Beliefs.read_all(config) do
      :failed
    else
      _other -> :ok
    end
  end

  # ------------------------------------------------------------------
  # Record reading helpers
  # ------------------------------------------------------------------

  # Every node id the evaluation considers: live nodes,
  # plus every id the record names (a dead node's crash
  # loop is still its signal).
  defp candidate_ids(entries, live_ids) do
    from_entries =
      Enum.flat_map(entries, fn
        %{"type" => "s1_task_accepted", "payload" => %{"node_id" => id}} -> [id]
        %{"type" => "sdlc_cycle", "payload" => %{"node_id" => id}} -> [id]
        %{"type" => "child_died", "payload" => %{"child_id" => id}} -> [id]
        %{"type" => "child_terminated_confirmed", "payload" => %{"child_id" => id}} -> [id]
        _other -> []
      end)

    MapSet.new(Enum.concat(live_ids, from_entries))
  end

  # Family roots among the candidates: ids with no
  # ancestor (by id path) among the candidates. Depth-1
  # fleet ids contain slashes themselves (`sdlc/<repo>`),
  # so ancestry is tested against whole candidate ids,
  # never against path segments.
  defp family_roots(entries, live_ids) do
    ids = candidate_ids(entries, live_ids)

    Enum.reject(ids, fn id ->
      Enum.any?(ids, fn other -> other != id and family_member?(id, other) end)
    end)
    |> MapSet.new()
  end

  defp family_member?(id, root) when is_binary(id) and is_binary(root) do
    id == root or String.starts_with?(id, root <> "/")
  end

  defp family_member?(_id, _root), do: false

  defp entry_date(entry) do
    case DateTime.from_iso8601(entry["ts"]) do
      {:ok, ts, _offset} -> DateTime.to_date(ts)
      _other -> nil
    end
  end

  defp within_window?(entry, now, window_s) do
    case DateTime.from_iso8601(entry["ts"]) do
      {:ok, ts, _offset} -> DateTime.diff(now, ts, :second) <= window_s
      _other -> false
    end
  end

  defp day_fraction(now) do
    (now.hour * 3_600 + now.minute * 60 + now.second) / 86_400
  end
end
