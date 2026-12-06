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
    `Cybernetic.VSM.Recursive.Lifecycle.set_hold/2`: the
    node lives — it measures, forecasts, settles — but its
    valve refuses admissions (`{:error, :suspended}`).
  - **L3 — Retire.** The node is retired with cause
    `:algedonic_intervention` through
    `Cybernetic.VSM.Recursive.Supervisor.kill_child/2`:
    sub-nodes first, forcibly, the drain guard overridden
    at this rung only, each override recorded with the
    in-flight count it interrupted.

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
    the first quarter of the UTC day. Coder-kind
    acceptances are the burn the posture caps; token burn
    is not in the record (the default LLM path does not
    meter it) and is not estimated here.
  - `:loop_unclosed` (6) — two or more `:sdlc_cycle`
    records with outcome `:drain_timeout` for the node in
    the trailing hour (the drain rule's loud failures,
    PR #118).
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
  counters, witnessed self-stops. Step 5 rebuilds what
  the durable record can account for: at start, open
  episodes and the witnessed set are reconstructed by
  replaying this ladder's own `:algedonic_intervention`
  and `:algedonic_cleared` records in sequence order, so
  an episode resumes at its recorded rung — persistence
  of the signal escalates from there, never back at
  witness — and a self-stop witnessed before the restart
  is not witnessed twice. The poll counters
  (`:gate_stuck`, `:memory_loss`) cannot be rebuilt —
  polls are observations, not records — and restart
  fresh; a hold placed before the restart stands in the
  node's ChildS3 (which re-derives it from the record at
  its own start) until the node dies or a later episode's
  all-clear lifts it. The audit record — not this
  process — remains the durable account of every rung.
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  # The §7.2 thresholds (spec: [elaboration] there; the
  # daily posture itself is §5.3 — Jay's program caps,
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
      witnessed: MapSet.new()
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
  defp rebuild_state(state) do
    {episodes, witnessed, _pending} =
      Enum.reduce(Log.entries_between(), {state.episodes, state.witnessed, %{}}, &replay_entry/2)

    %{state | episodes: episodes, witnessed: witnessed}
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

  defp replay_entry(%{"type" => "algedonic_intervention", "payload" => payload}, acc) do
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
                payload["evidence"]["attenuation"] || payload["evidence"]["prior_attenuation"],
              clear: 0
            }

            {Map.put(episodes, child_id, episode), witnessed, pending}
        end
    end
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
    {report, state} = run_evaluation(state)
    {:reply, {:ok, report}, state}
  end

  # ------------------------------------------------------------------
  # The evaluation
  # ------------------------------------------------------------------

  defp run_evaluation(state) do
    now = state.clock.()
    entries = Log.entries_between()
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

      signal_active?(episode, signals) ->
        escalate(node_id, episode, signals, live?, state)

      true ->
        age_clear(node_id, episode, live?, state)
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

    episode = %{signal: signal.signal, rung: 0, attenuation: nil, clear: 0}
    {[payload], put_in(state.episodes[node_id], episode)}
  end

  defp escalate(node_id, episode, signals, live?, state) do
    episode = %{episode | clear: 0}
    state = put_in(state.episodes[node_id], episode)

    if live? do
      evidence = evidence_for(episode.signal, signals)

      case episode.rung do
        0 -> rung_attenuate(node_id, episode, evidence, state)
        1 -> rung_suspend(node_id, episode, evidence, state)
        2 -> rung_retire(node_id, episode, evidence, state)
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
      case Cybernetic.VSM.Recursive.Lifecycle.set_hold(node_id, true) do
        :ok -> %{result: :placed}
        {:error, reason} -> %{result: :error, reason: inspect(reason)}
      end

    evidence =
      evidence
      |> Map.put(:hold, outcome)
      |> Map.put(:prior_attenuation, episode.attenuation)

    payload = record_intervention(node_id, 2, episode.signal, evidence)
    {[payload], put_in(state.episodes[node_id], %{episode | rung: 2})}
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
        Cybernetic.VSM.Recursive.Lifecycle.set_hold(node_id, false)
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
  defp spend_signal(node_id, ctx) do
    if MapSet.member?(ctx.roots, node_id) do
      today = DateTime.to_date(ctx.now)
      fraction = day_fraction(ctx.now)

      count =
        Enum.count(ctx.entries, fn entry ->
          entry["type"] == "s1_task_accepted" and
            entry["payload"]["kind"] == "coder" and
            family_member?(entry["payload"]["node_id"], node_id) and
            entry_date(entry) == today
        end)

      if count > @daily_task_posture * @spend_burn_fraction and
           fraction < @spend_day_fraction do
        %{
          signal: :spend_runaway,
          intensity: @intensities.spend_runaway,
          evidence: %{
            accepted_coder_today: count,
            daily_posture: @daily_task_posture,
            day_fraction: fraction
          }
        }
      end
    end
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
