defmodule Cybernetic.Intelligence.CRDT.BeliefSet do
  @moduledoc """
  A convergent belief store: an **LWW element set** with delta
  propagation across distributed nodes.

  Phase 5 (Cluster 3, §4.1-4.2, WC gate G7): the semantics are
  named honestly. Every entry's write stamp is a lexicographic
  `{counter, node_id}` pair (counter = the origin node's local
  write version, node_id = its stable identity), and conflicts
  resolve per element by last-writer-wins under that total
  order: every replica given the same entries resolves every
  conflict identically, regardless of arrival order. This is
  **not an OR-Set** — a concurrent, never-observed add can be
  killed by a higher-stamped remove (add-wins would preserve
  it); that loss is accepted and stated, per the Phase 5
  ruling. (The pre-Phase-5 code compared bare per-node counters
  across nodes, which is not an ordering at all, and could
  diverge permanently — proven by execution in the WC pass,
  probe P2.)

  Beliefs carry **confidence** (0.0-1.0, set at `add`, refreshed
  by re-`add`), and **decay is computed at read, never written**:
  reads return each belief with its effective confidence
  `confidence * 0.5^(age / half_life)` when a `half_life_ms` is
  configured. Stored state is never mutated by decay, so merge
  order stays unobservable.

  ## Sync (Phase 5 §4.3, WC gate G2 — branch 4)

  With `:sync` enabled, instances converge over PubSub (topic
  `"beliefs:delta"`): a local mutation broadcasts its delta; a
  30 s anti-entropy cycle advertises each node's `index_seq`
  and requests whatever it has not consumed. Two counters,
  kept separate on purpose: `write_version` (this node's write
  counter — the counter inside its `{counter, node_id}`
  stamps) and `index_seq` (this node's delta index — every
  entry this node can serve, its own writes and merge-learned
  entries alike, numbered in arrival order). Deltas are
  denominated in the SERVING node's `index_seq`, and each node
  tracks per-sender consumed positions; no counter ever
  absorbs a remote counter (the pre-branch-4
  `version := max(version, remote to_version)` fold conflated
  the two spaces and is deleted). Merge-learned entries are
  indexed on merge — before this branch, an entry learned by
  merge was invisible to `get_delta` and died with its origin
  (WC H7, proven by execution). Convergence is observable:
  `[:cybernetic, :intelligence, :crdt, :convergence]` fires on
  every sync merge with `%{divergent_entries, clock_distance}`.

  ## Persistence (Phase 5 §4.4, WC gate G3)

  With `:persistence` enabled, state snapshots land in the
  `belief_snapshots` table keyed by the stable node id: a
  local mutation is not acked until its snapshot write lands
  (write-through; a failed write refuses the mutation with
  `{:error, :persistence_failed}`), merge-learned state is
  snapshotted on a 60 s timer and at terminate — the accepted
  loss window for learned state is ≤ 60 s of merges, stated
  here as written in the ruling. Init load is best-effort: no
  Repo (or no table) degrades to an empty set with a telemetry
  signal, never a crash. Tombstone GC is DISABLED whenever
  sync is enabled (a TTL-collected tombstone plus an
  un-merged peer is a resurrection; the stability-gated GC is
  a separate follow-up ruling) — the TTL runs only in
  non-sync mode, and the tombstone count is in `stats`.

  ## Usage

      # Create belief set for a node
      {:ok, _} = BeliefSet.start_link(node_id: "node_1")

      # Add a belief (optionally with confidence)
      :ok = BeliefSet.add("user_preference", %{theme: "dark"})
      :ok = BeliefSet.add("user_mood", "calm", confidence: 0.8)

      # Remove a belief
      :ok = BeliefSet.remove("user_preference")

      # Get beliefs (value + effective confidence)
      {:ok, %{value: v, confidence: c}} = BeliefSet.get("user_mood")
      beliefs = BeliefSet.get_all()

      # Get delta since version
      {:ok, delta} = BeliefSet.get_delta(5)

      # Merge remote delta
      :ok = BeliefSet.merge_delta(remote_delta)
  """
  use GenServer

  require Logger

  alias Cybernetic.Intelligence.Utils

  @type belief_id :: String.t()
  @type version :: non_neg_integer()
  @type node_id :: String.t()

  @type stamp :: {version(), node_id()}

  @type belief_entry :: %{
          id: belief_id(),
          value: term(),
          added_by: node_id(),
          added_at: stamp(),
          added_timestamp: non_neg_integer(),
          confidence: float(),
          updated_at_ms: non_neg_integer(),
          tombstone: boolean(),
          removed_at: stamp() | nil,
          removed_timestamp: non_neg_integer() | nil
        }

  @type delta :: %{
          node_id: node_id(),
          from_version: version(),
          to_version: version(),
          entries: [belief_entry()],
          timestamp: DateTime.t()
        }

  @gc_interval :timer.minutes(5)
  @tombstone_ttl :timer.hours(24)
  @max_beliefs 100_000
  # 1MB per value
  @max_value_size 1024 * 1024

  @telemetry [:cybernetic, :intelligence, :crdt]

  # Client API

  @doc "Start the belief set server"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Add a belief to the set. Re-adding an existing id is a
  re-assertion: it refreshes the value, the confidence, and the
  decay timestamp, under a new write stamp.

  Options: `:server`, `:confidence` (0.0-1.0, default 1.0).
  """
  @spec add(belief_id(), term(), keyword()) :: :ok | {:error, term()}
  def add(id, value, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    confidence = Keyword.get(opts, :confidence, 1.0)
    GenServer.call(server, {:add, id, value, confidence})
  end

  @doc "Remove a belief from the set"
  @spec remove(belief_id(), keyword()) :: :ok | {:error, :not_found}
  def remove(id, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:remove, id})
  end

  @doc """
  Get a specific belief, with its effective (decayed)
  confidence. Options: `:server`, `:now_ms` (the read clock —
  the decay injection seam; defaults to the wall clock).
  """
  @spec get(belief_id(), keyword()) ::
          {:ok, %{value: term(), confidence: float()}} | {:error, :not_found}
  def get(id, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:get, id, Keyword.get(opts, :now_ms)})
  end

  @doc """
  Get all active beliefs, each with its effective (decayed)
  confidence. Options: `:server`, `:now_ms` (see `get/2`).
  """
  @spec get_all(keyword()) :: %{belief_id() => %{value: term(), confidence: float()}}
  def get_all(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:get_all, Keyword.get(opts, :now_ms)})
  end

  @doc "Check if belief exists"
  @spec exists?(belief_id(), keyword()) :: boolean()
  def exists?(id, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:exists, id})
  end

  @doc """
  Get the delta of entries indexed after `since_seq` — a
  position in THIS node's delta index (`index_seq`), not a
  write version (§4.3: the two counters are separate).
  """
  @spec get_delta(version(), keyword()) :: {:ok, delta()}
  def get_delta(since_version, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:get_delta, since_version})
  end

  @doc "Merge a remote delta"
  @spec merge_delta(delta(), keyword()) :: :ok
  def merge_delta(delta, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:merge_delta, delta})
  end

  @doc """
  Run one anti-entropy round now (advertise this node's
  index position to peers). The 30 s timer runs the same step;
  this is the harness seam.
  """
  @spec sync_now(keyword()) :: :ok
  def sync_now(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :sync_now)
  end

  @doc "Get current version"
  @spec version(keyword()) :: version()
  def version(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :version)
  end

  @doc "Get statistics"
  @spec stats(keyword()) :: map()
  def stats(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :stats)
  end

  @doc """
  The store's complete persisted state, exactly the shape
  the database snapshot carries (beliefs including
  tombstones and stamps, version clock, delta index) plus
  the node id and the two counters the snapshot row holds
  beside it. Session state the database never persisted —
  consumed peer positions, statistics, configuration — is
  not in it. This is the continuity file's format-2 seam.
  """
  @spec export_state(keyword()) :: map()
  def export_state(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :export_state)
  end

  @doc """
  Restore a validated `export_state/1` shape, atomically:
  the whole candidate is computed and (with persistence)
  written through before any of it becomes the store, so a
  refusal or a failed write changes nothing.

  A pristine store (no beliefs, counters, index, or clock)
  under the snapshot's own node id adopts it verbatim —
  tombstones, stamps, index, and counters alike. Every
  other case merges by the store's own LWW rule: per id
  the greater decisive stamp wins wholesale (a newer
  tombstone kills an older active copy, a newer active
  copy survives an older tombstone, a stale snapshot never
  clobbers a newer database), ids the snapshot does not
  carry are never deleted, learned entries are appended
  to this node's delta index, the version clock merges by
  maximum, and this node's write version is raised past
  every stamp it could otherwise reuse. Equal decisive
  stamps carrying different entries are the same write
  claimed two ways: `{:error, :stamp_conflict}`, whole
  restore refused. A restore that would change nothing is
  `:noop` — no writes, no persistence touch.
  """
  @spec restore_state(map(), keyword()) :: :ok | :noop | {:error, term()}
  def restore_state(snapshot, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:restore_state, snapshot})
  end

  # Server Callbacks

  @impl true
  def init(opts) do
    node_id = Keyword.get(opts, :node_id, Utils.generate_node_id())

    Logger.info("BeliefSet CRDT starting", node_id: node_id)

    # ETS table for version index: {version, belief_id} ordered_set for efficient range queries
    version_index = :ets.new(:belief_version_index, [:ordered_set, :private])

    sync_enabled = Keyword.get(opts, :sync, false)
    persistence = Keyword.get(opts, :persistence, false)

    if sync_enabled do
      Phoenix.PubSub.subscribe(Cybernetic.PubSub, "beliefs:delta")

      Process.send_after(
        self(),
        :anti_entropy,
        Keyword.get(opts, :anti_entropy_interval_ms, 30_000)
      )
    end

    restored =
      if persistence do
        load_snapshot(node_id)
      else
        nil
      end

    {beliefs0, write_version0, index_seq0, clock0, index0} =
      case restored do
        {:ok, snap} ->
          Enum.each(snap.index, fn {seq, id} -> :ets.insert(version_index, {seq, id}) end)
          {snap.beliefs, snap.write_version, snap.index_seq, snap.version_clock, snap.index}

        _other ->
          {%{}, 0, 0, %{}, %{}}
      end

    state = %{
      node_id: node_id,
      beliefs: beliefs0,
      write_version: write_version0,
      index_seq: index_seq0,
      index: index0,
      version_clock: clock0,
      version_index: version_index,
      sync_enabled: sync_enabled,
      persistence: persistence,
      anti_entropy_interval_ms: Keyword.get(opts, :anti_entropy_interval_ms, 30_000),
      consumed: %{},
      snapshot_pending: false,
      max_beliefs: Keyword.get(opts, :max_beliefs, @max_beliefs),
      max_value_size: Keyword.get(opts, :max_value_size, @max_value_size),
      half_life_ms: Keyword.get(opts, :half_life_ms),
      confidence_floor: Keyword.get(opts, :confidence_floor, 0.5),
      stats: %{
        adds: 0,
        removes: 0,
        merges: 0,
        conflicts_resolved: 0,
        gc_runs: 0,
        tombstones_collected: 0,
        rejected_size: 0
      }
    }

    if persistence and restored == :unavailable do
      :telemetry.execute(@telemetry ++ [:persistence_degraded], %{count: 1}, %{node_id: node_id})

      Logger.warning("BeliefSet persistence degraded: no snapshot loaded (empty start)",
        node_id: node_id
      )
    end

    schedule_gc()

    {:ok, state}
  end

  @impl true
  def handle_call({:add, id, value, confidence}, _from, state) do
    # Validate value size
    value_size = estimate_term_size(value)

    cond do
      value_size > state.max_value_size ->
        new_stats = Map.update!(state.stats, :rejected_size, &(&1 + 1))
        {:reply, {:error, :value_too_large}, %{state | stats: new_stats}}

      map_size(state.beliefs) >= state.max_beliefs and not Map.has_key?(state.beliefs, id) ->
        {:reply, {:error, :max_beliefs_reached}, state}

      true ->
        do_add(state, id, value, confidence)
    end
  end

  @impl true
  def handle_call({:remove, id}, _from, state) do
    case Map.get(state.beliefs, id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      entry when entry.tombstone ->
        {:reply, {:error, :not_found}, state}

      entry ->
        new_write = state.write_version + 1
        new_seq = state.index_seq + 1
        now_ms = System.system_time(:millisecond)

        updated_entry = %{
          entry
          | tombstone: true,
            removed_at: {new_write, state.node_id},
            removed_timestamp: now_ms
        }

        candidate = %{
          state
          | beliefs: Map.put(state.beliefs, id, updated_entry),
            write_version: new_write,
            index_seq: new_seq,
            index: Map.put(state.index, new_seq, id),
            version_clock: Map.put(state.version_clock, state.node_id, new_write),
            stats: Map.update!(state.stats, :removes, &(&1 + 1))
        }

        case commit_local_mutation(state, candidate) do
          {:ok, committed} ->
            :ets.insert(state.version_index, {new_seq, id})
            Logger.debug("Belief removed", id: id, version: new_write)
            emit_telemetry(:remove, %{id: id, version: new_write})
            broadcast_delta(committed, [updated_entry])
            {:reply, :ok, committed}

          {:error, _reason} ->
            {:reply, {:error, :persistence_failed}, state}
        end
    end
  end

  @impl true
  def handle_call({:get, id, now_ms}, _from, state) do
    case Map.get(state.beliefs, id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      entry when entry.tombstone ->
        {:reply, {:error, :not_found}, state}

      entry ->
        {:reply, {:ok, read_view(entry, state, now_ms)}, state}
    end
  end

  @impl true
  def handle_call({:get_all, now_ms}, _from, state) do
    active =
      state.beliefs
      |> Enum.reject(fn {_id, entry} -> entry.tombstone end)
      |> Enum.into(%{}, fn {id, entry} -> {id, read_view(entry, state, now_ms)} end)

    {:reply, active, state}
  end

  @impl true
  def handle_call({:exists, id}, _from, state) do
    exists =
      case Map.get(state.beliefs, id) do
        nil -> false
        entry -> not entry.tombstone
      end

    {:reply, exists, state}
  end

  @impl true
  def handle_call({:get_delta, since_seq}, _from, state) do
    {:reply, {:ok, build_delta(state, since_seq)}, state}
  end

  @impl true
  def handle_call({:merge_delta, delta}, _from, state) do
    {new_state, _learned} = apply_delta(state, delta)
    {:reply, :ok, new_state}
  end

  @impl true
  def handle_call(:sync_now, _from, state) do
    advertise(state)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call(:version, _from, state) do
    {:reply, state.write_version, state}
  end

  @impl true
  def handle_call(:stats, _from, state) do
    stats =
      state.stats
      |> Map.put(:active_beliefs, count_active(state.beliefs))
      |> Map.put(:tombstones, count_tombstones(state.beliefs))
      |> Map.put(:version, state.write_version)
      |> Map.put(:write_version, state.write_version)
      |> Map.put(:index_seq, state.index_seq)
      |> Map.put(:sync_enabled, state.sync_enabled)
      |> Map.put(:node_id, state.node_id)
      |> Map.put(:below_confidence_floor, count_below_floor(state))

    {:reply, stats, state}
  end

  @impl true
  def handle_call(:export_state, _from, state) do
    {:reply,
     %{
       node_id: state.node_id,
       beliefs: state.beliefs,
       version_clock: state.version_clock,
       index: state.index,
       write_version: state.write_version,
       index_seq: state.index_seq
     }, state}
  end

  @impl true
  def handle_call({:restore_state, snapshot}, _from, state) do
    case restore_candidate(state, snapshot) do
      {:error, _reason} = error ->
        {:reply, error, state}

      {:ok, candidate} ->
        cond do
          persisted_core(candidate) === persisted_core(state) ->
            {:reply, :noop, state}

          map_size(candidate.beliefs) > state.max_beliefs ->
            {:reply, {:error, :max_beliefs_reached}, state}

          true ->
            case commit_local_mutation(state, candidate) do
              {:ok, committed} ->
                # ETS only after the write-through lands, so a
                # refused restore leaves the index untouched.
                :ets.delete_all_objects(state.version_index)

                Enum.each(committed.index, fn {seq, id} ->
                  :ets.insert(state.version_index, {seq, id})
                end)

                {:reply, :ok, committed}

              {:error, _reason} ->
                {:reply, {:error, :persistence_failed}, state}
            end
        end
    end
  end

  # The persisted core a restore may change; everything
  # else in the state (identity, config, session counters)
  # is the running store's own.
  defp persisted_core(state) do
    {state.beliefs, state.version_clock, state.index, state.write_version, state.index_seq}
  end

  defp restore_candidate(state, snapshot) do
    pristine? =
      state.beliefs == %{} and state.version_clock == %{} and state.index == %{} and
        state.write_version == 0 and state.index_seq == 0

    if pristine? and snapshot.node_id == state.node_id do
      clock = absorb_stamp_clocks(snapshot.version_clock, Map.values(snapshot.beliefs))

      {:ok,
       %{
         state
         | beliefs: snapshot.beliefs,
           version_clock: clock,
           index: snapshot.index,
           write_version: max(snapshot.write_version, Map.get(clock, state.node_id, 0)),
           index_seq: snapshot.index_seq
       }}
    else
      merge_snapshot(state, snapshot)
    end
  end

  # LWW merge (see restore_state/2): entries in id order so
  # the appended delta index is deterministic, a stamp
  # conflict anywhere refuses the whole candidate.
  defp merge_snapshot(state, snapshot) do
    entries = snapshot.beliefs |> Map.values() |> Enum.sort_by(& &1.id)

    merged =
      Enum.reduce_while(entries, {:ok, state.beliefs, []}, fn remote, {:ok, beliefs, learned} ->
        case Map.get(beliefs, remote.id) do
          nil ->
            {:cont, {:ok, Map.put(beliefs, remote.id, remote), [remote.id | learned]}}

          ^remote ->
            {:cont, {:ok, beliefs, learned}}

          local ->
            cond do
              decisive_stamp(remote) > decisive_stamp(local) ->
                {:cont, {:ok, Map.put(beliefs, remote.id, remote), [remote.id | learned]}}

              decisive_stamp(remote) < decisive_stamp(local) ->
                {:cont, {:ok, beliefs, learned}}

              true ->
                {:halt, {:error, :stamp_conflict}}
            end
        end
      end)

    case merged do
      {:error, _reason} = error ->
        error

      {:ok, beliefs, learned} ->
        clock =
          state.version_clock
          |> Map.merge(snapshot.version_clock, fn _node, a, b -> max(a, b) end)
          |> absorb_stamp_clocks(entries)

        {index, index_seq} =
          learned
          |> Enum.reverse()
          |> Enum.reduce({state.index, state.index_seq}, fn id, {index, seq} ->
            {Map.put(index, seq + 1, id), seq + 1}
          end)

        snapshot_write = if snapshot.node_id == state.node_id, do: snapshot.write_version, else: 0

        {:ok,
         %{
           state
           | beliefs: beliefs,
             version_clock: clock,
             index: index,
             index_seq: index_seq,
             write_version:
               Enum.max([state.write_version, snapshot_write, Map.get(clock, state.node_id, 0)])
         }}
    end
  end

  # Get belief IDs changed since a version using ETS ordered_set range query
  # O(log n + k) where k = number of entries since version
  @spec get_ids_since_version(:ets.tid(), version()) :: [belief_id()]
  defp get_ids_since_version(version_index, since_version) do
    # :ets.next(table, key) returns first key STRICTLY GREATER than key
    # So next(table, since_version) gives us the first key > since_version
    collect_ids_from(version_index, :ets.next(version_index, since_version), [])
  end

  # Tail-recursive collector: iterate through ordered_set keys
  @spec collect_ids_from(:ets.tid(), term(), [belief_id()]) :: [belief_id()]
  defp collect_ids_from(_table, :"$end_of_table", acc), do: Enum.reverse(acc)

  defp collect_ids_from(table, current_key, acc) do
    [{^current_key, id}] = :ets.lookup(table, current_key)
    collect_ids_from(table, :ets.next(table, current_key), [id | acc])
  end

  @impl true
  def handle_info(:gc, %{sync_enabled: true} = state) do
    # §4.4: tombstone GC is disabled whenever sync is enabled —
    # a TTL-collected tombstone plus an un-merged peer is a
    # resurrection. The count stays visible in stats.
    schedule_gc()
    {:noreply, state}
  end

  def handle_info(:gc, state) do
    now_ms = System.system_time(:millisecond)

    # Remove old tombstones based on actual timestamp
    {new_beliefs, removed_ids, removed_count} =
      Enum.reduce(state.beliefs, {%{}, [], 0}, fn {id, entry}, {acc, ids, count} ->
        if entry.tombstone and tombstone_age_ms(entry, now_ms) > @tombstone_ttl do
          {acc, [id | ids], count + 1}
        else
          {Map.put(acc, id, entry), ids, count}
        end
      end)

    # Clean up version_index entries for removed beliefs
    new_index =
      if removed_count > 0 do
        cleanup_version_index(state.version_index, removed_ids)
        Map.reject(state.index, fn {_seq, id} -> id in removed_ids end)
      else
        state.index
      end

    new_stats =
      if removed_count > 0 do
        Logger.debug("CRDT garbage collection", removed: removed_count)

        state.stats
        |> Map.update!(:gc_runs, &(&1 + 1))
        |> Map.update!(:tombstones_collected, &(&1 + removed_count))
      else
        Map.update!(state.stats, :gc_runs, &(&1 + 1))
      end

    schedule_gc()

    {:noreply, %{state | beliefs: new_beliefs, stats: new_stats, index: new_index}}
  end

  # Remove version_index entries for garbage-collected beliefs
  @spec cleanup_version_index(:ets.tid(), [belief_id()]) :: :ok
  defp cleanup_version_index(version_index, removed_ids) do
    removed_set = MapSet.new(removed_ids)

    # Scan version_index and delete entries for removed IDs
    :ets.foldl(
      fn {version, id}, acc ->
        if MapSet.member?(removed_set, id) do
          :ets.delete(version_index, version)
        end

        acc
      end,
      :ok,
      version_index
    )
  end

  @impl true
  def handle_info({:belief_delta, %{node_id: from_node}, _audience}, state)
      when from_node == state.node_id do
    # Own delta heard back over the topic — not a merge.
    {:noreply, state}
  end

  def handle_info({:belief_delta, delta, audience}, state) do
    if audience == :broadcast or audience == state.node_id do
      consumed_before = Map.get(state.consumed, delta.node_id, 0)

      divergent =
        Enum.count(delta.entries, fn e ->
          case Map.get(state.beliefs, e.id) do
            nil -> true
            local -> decisive_stamp(local) != decisive_stamp(normalize_entry(e))
          end
        end)

      {new_state, learned} = apply_delta(state, delta)

      new_state = %{
        new_state
        | consumed:
            Map.update(new_state.consumed, delta.node_id, delta.to_version, fn existing ->
              max(existing, delta.to_version)
            end)
      }

      :telemetry.execute(
        @telemetry ++ [:convergence],
        %{
          divergent_entries: divergent,
          clock_distance: max(delta.to_version - consumed_before, 0)
        },
        %{node_id: delta.node_id}
      )

      {:noreply, maybe_schedule_snapshot(new_state, learned)}
    else
      {:noreply, state}
    end
  end

  def handle_info({:belief_advertise, from_node, advertised_seq}, state) do
    consumed = Map.get(state.consumed, from_node, 0)

    if from_node != state.node_id and consumed < advertised_seq do
      Phoenix.PubSub.broadcast(
        Cybernetic.PubSub,
        "beliefs:delta",
        {:belief_delta_request, state.node_id, from_node, consumed}
      )
    end

    {:noreply, state}
  end

  def handle_info({:belief_delta_request, requester, to_node, since_seq}, state)
      when to_node == state.node_id do
    Phoenix.PubSub.broadcast(
      Cybernetic.PubSub,
      "beliefs:delta",
      {:belief_delta, build_delta(state, since_seq), requester}
    )

    {:noreply, state}
  end

  def handle_info(:anti_entropy, state) do
    advertise(state)
    Process.send_after(self(), :anti_entropy, state.anti_entropy_interval_ms)
    {:noreply, state}
  end

  def handle_info({:belief_delta_request, _requester, _to_node, _since_seq}, state) do
    # A delta request addressed to another node — not ours to
    # serve.
    {:noreply, state}
  end

  def handle_info(:persist_snapshot, state) do
    if state.persistence do
      case persist_snapshot(state) do
        :ok ->
          :ok

        {:error, reason} ->
          Logger.warning("BeliefSet snapshot persist failed: #{inspect(reason)}")
      end
    end

    {:noreply, %{state | snapshot_pending: false}}
  end

  @impl true
  def terminate(_reason, state) do
    # §4.4: a final snapshot at terminate covers merge-learned
    # state inside the 60 s window when the shutdown is clean.
    if state.persistence do
      persist_snapshot(state)
    end

    # Clean up version index ETS table
    :ets.delete(state.version_index)
    :ok
  end

  # Private Functions

  defp do_add(state, id, value, confidence) do
    new_write = state.write_version + 1
    new_seq = state.index_seq + 1
    now_ms = System.system_time(:millisecond)

    entry = %{
      id: id,
      value: value,
      added_by: state.node_id,
      added_at: {new_write, state.node_id},
      added_timestamp: now_ms,
      confidence: clamp_confidence(confidence),
      updated_at_ms: now_ms,
      tombstone: false,
      removed_at: nil,
      removed_timestamp: nil
    }

    candidate = %{
      state
      | beliefs: Map.put(state.beliefs, id, entry),
        write_version: new_write,
        index_seq: new_seq,
        index: Map.put(state.index, new_seq, id),
        version_clock: Map.put(state.version_clock, state.node_id, new_write),
        stats: Map.update!(state.stats, :adds, &(&1 + 1))
    }

    case commit_local_mutation(state, candidate) do
      {:ok, committed} ->
        :ets.insert(state.version_index, {new_seq, id})
        Logger.debug("Belief added", id: id, version: new_write)
        emit_telemetry(:add, %{id: id, version: new_write})
        broadcast_delta(committed, [entry])
        {:reply, :ok, committed}

      {:error, _reason} ->
        {:reply, {:error, :persistence_failed}, state}
    end
  end

  # The delta this node serves for everything indexed after
  # `since_seq` — denominated in THIS node's index_seq (§4.3).
  @spec build_delta(map(), version()) :: delta()
  defp build_delta(state, since_seq) do
    changed_ids = get_ids_since_version(state.version_index, since_seq)

    entries =
      changed_ids
      |> Enum.uniq()
      |> Enum.map(&Map.get(state.beliefs, &1))
      |> Enum.reject(&is_nil/1)

    %{
      node_id: state.node_id,
      from_version: since_seq,
      to_version: state.index_seq,
      entries: entries,
      timestamp: DateTime.utc_now()
    }
  end

  # Apply a remote delta: LWW-merge every entry, index every
  # entry whose stored form changed (learned entries are
  # re-servable from this node — the G2 repair), and feed the
  # version clock from entry stamps only. No remote counter is
  # ever folded into a local counter.
  @spec apply_delta(map(), delta()) :: {map(), non_neg_integer()}
  defp apply_delta(state, delta) do
    delta = %{delta | entries: Enum.map(delta.entries, &normalize_entry/1)}

    {new_beliefs, new_index_seq, new_index, conflicts, learned} =
      Enum.reduce(delta.entries, {state.beliefs, state.index_seq, state.index, 0, 0}, fn
        remote_entry, {beliefs, seq, index, conflict_count, learned_count} ->
          case Map.get(beliefs, remote_entry.id) do
            nil ->
              seq = seq + 1
              :ets.insert(state.version_index, {seq, remote_entry.id})

              {Map.put(beliefs, remote_entry.id, remote_entry), seq,
               Map.put(index, seq, remote_entry.id), conflict_count, learned_count + 1}

            local_entry ->
              {merged, had_conflict} = merge_entries(local_entry, remote_entry)
              new_count = if had_conflict, do: conflict_count + 1, else: conflict_count

              if merged == remote_entry and merged != local_entry do
                seq = seq + 1
                :ets.insert(state.version_index, {seq, remote_entry.id})

                {Map.put(beliefs, remote_entry.id, merged), seq,
                 Map.put(index, seq, remote_entry.id), new_count, learned_count + 1}
              else
                {Map.put(beliefs, remote_entry.id, merged), seq, index, new_count, learned_count}
              end
          end
      end)

    new_clock = absorb_stamp_clocks(state.version_clock, delta.entries)

    new_stats =
      state.stats
      |> Map.update!(:merges, &(&1 + 1))
      |> Map.update!(:conflicts_resolved, &(&1 + conflicts))

    Logger.debug("Delta merged",
      from_node: delta.node_id,
      entries: length(delta.entries),
      conflicts: conflicts
    )

    emit_telemetry(:merge, %{
      from_node: delta.node_id,
      entries: length(delta.entries),
      conflicts: conflicts
    })

    new_state = %{
      state
      | beliefs: new_beliefs,
        index_seq: new_index_seq,
        index: new_index,
        version_clock: new_clock,
        stats: new_stats
    }

    {new_state, learned}
  end

  # Write-through (§4.4): with persistence on, a local mutation
  # commits only once its snapshot has landed; a failed write
  # refuses the mutation and the state is untouched.
  @spec commit_local_mutation(map(), map()) :: {:ok, map()} | {:error, term()}
  defp commit_local_mutation(_state, candidate) do
    if candidate.persistence do
      case persist_snapshot(candidate) do
        :ok -> {:ok, candidate}
        {:error, _} = error -> error
      end
    else
      {:ok, candidate}
    end
  end

  @spec broadcast_delta(map(), [belief_entry()]) :: :ok
  defp broadcast_delta(%{sync_enabled: true} = state, entries) do
    delta = %{
      node_id: state.node_id,
      from_version: state.index_seq - length(entries),
      to_version: state.index_seq,
      entries: entries,
      timestamp: DateTime.utc_now()
    }

    Phoenix.PubSub.broadcast(
      Cybernetic.PubSub,
      "beliefs:delta",
      {:belief_delta, delta, :broadcast}
    )

    :ok
  end

  defp broadcast_delta(_state, _entries), do: :ok

  @spec advertise(map()) :: :ok
  defp advertise(%{sync_enabled: true} = state) do
    Phoenix.PubSub.broadcast(
      Cybernetic.PubSub,
      "beliefs:delta",
      {:belief_advertise, state.node_id, state.index_seq}
    )

    :ok
  end

  defp advertise(_state), do: :ok

  @spec maybe_schedule_snapshot(map(), non_neg_integer()) :: map()
  defp maybe_schedule_snapshot(state, learned) do
    if state.persistence and learned > 0 and not state.snapshot_pending do
      Process.send_after(self(), :persist_snapshot, 60_000)
      %{state | snapshot_pending: true}
    else
      state
    end
  end

  # Snapshot persistence (§4.4). The payload is this node's own
  # term serialization in its own table — decoded only from
  # there. Every failure mode degrades to an error tuple, never
  # a raise: no Repo, no table, no row, DB down.
  alias Cybernetic.Intelligence.CRDT.BeliefSnapshot

  @spec persist_snapshot(map()) :: :ok | {:error, term()}
  defp persist_snapshot(state) do
    if Process.whereis(Cybernetic.Repo) do
      payload =
        :erlang.term_to_binary(%{
          beliefs: state.beliefs,
          version_clock: state.version_clock,
          index: state.index
        })

      row = %BeliefSnapshot{
        node_id: state.node_id,
        snapshot: payload,
        write_version: state.write_version,
        index_seq: state.index_seq
      }

      case Cybernetic.Repo.insert(row, on_conflict: :replace_all, conflict_target: :node_id) do
        {:ok, _} -> :ok
        {:error, _} = error -> error
      end
    else
      {:error, :repo_unavailable}
    end
  rescue
    e -> {:error, e}
  catch
    :exit, reason -> {:error, reason}
  end

  @spec load_snapshot(node_id()) :: {:ok, map()} | :empty | :unavailable
  defp load_snapshot(node_id) do
    if Process.whereis(Cybernetic.Repo) do
      case Cybernetic.Repo.get(BeliefSnapshot, node_id) do
        nil ->
          :empty

        row ->
          payload = :erlang.binary_to_term(row.snapshot)

          {:ok,
           %{
             beliefs: payload.beliefs,
             version_clock: payload.version_clock,
             index: payload.index,
             write_version: row.write_version,
             index_seq: row.index_seq
           }}
      end
    else
      :unavailable
    end
  rescue
    _ -> :unavailable
  catch
    :exit, _ -> :unavailable
  end

  # LWW under the {counter, node_id} total order (§4.1): an
  # entry's decisive stamp is its remove stamp when tombstoned,
  # else its add stamp. The greater stamp wins, wholesale — the
  # winner carries its value, confidence, and timestamps. Equal
  # stamps are the same write; not a conflict.
  @spec merge_entries(belief_entry(), belief_entry()) :: {belief_entry(), boolean()}
  defp merge_entries(local, remote) do
    local_stamp = decisive_stamp(local)
    remote_stamp = decisive_stamp(remote)

    cond do
      remote_stamp > local_stamp -> {remote, true}
      remote_stamp < local_stamp -> {local, true}
      true -> {local, false}
    end
  end

  @spec decisive_stamp(belief_entry()) :: stamp()
  defp decisive_stamp(%{tombstone: true, removed_at: stamp}) when not is_nil(stamp), do: stamp
  defp decisive_stamp(entry), do: entry.added_at

  # Entries arriving from a pre-Phase-5 peer (or a hand-built
  # delta) may carry bare-integer stamps and lack the confidence
  # fields; normalize them into the current entry shape. A bare
  # counter `n` from node `m` is the stamp `{n, m}`.
  @spec normalize_entry(map()) :: belief_entry()
  defp normalize_entry(entry) do
    entry
    |> Map.put_new(:confidence, 1.0)
    |> Map.put_new(:updated_at_ms, Map.get(entry, :added_timestamp, 0))
    |> Map.update!(:added_at, &normalize_stamp(&1, entry.added_by))
    |> Map.update!(:removed_at, fn
      nil -> nil
      stamp -> normalize_stamp(stamp, entry.added_by)
    end)
  end

  @spec normalize_stamp(stamp() | version(), node_id()) :: stamp()
  defp normalize_stamp({counter, node}, _added_by), do: {counter, node}
  defp normalize_stamp(counter, added_by) when is_integer(counter), do: {counter, added_by}

  # Fold every stamp an entry carries into the version clock:
  # clock[node] is the highest write counter observed from that
  # node, whatever entry shape it arrived on.
  @spec absorb_stamp_clocks(map(), [belief_entry()]) :: map()
  defp absorb_stamp_clocks(clock, entries) do
    Enum.reduce(entries, clock, fn entry, acc ->
      stamps = [entry.added_at, entry.removed_at] |> Enum.reject(&is_nil/1)

      Enum.reduce(stamps, acc, fn {counter, node}, acc2 ->
        Map.update(acc2, node, counter, fn existing -> max(existing, counter) end)
      end)
    end)
  end

  @spec clamp_confidence(number()) :: float()
  defp clamp_confidence(c) when is_number(c), do: c |> max(0.0) |> min(1.0) |> Kernel.+(0.0)

  # The read view of an entry: value + effective confidence.
  # Decay is a pure function of stored state + the read clock;
  # it is never written back (§4.2).
  @spec read_view(belief_entry(), map(), non_neg_integer() | nil) :: %{
          value: term(),
          confidence: float()
        }
  defp read_view(entry, state, now_ms) do
    %{value: entry.value, confidence: effective_confidence(entry, state, now_ms)}
  end

  @spec effective_confidence(belief_entry(), map(), non_neg_integer() | nil) :: float()
  defp effective_confidence(entry, %{half_life_ms: half_life_ms}, now_ms)
       when is_integer(half_life_ms) and half_life_ms > 0 do
    now = now_ms || System.system_time(:millisecond)
    age_ms = max(now - entry.updated_at_ms, 0)
    entry.confidence * :math.pow(0.5, age_ms / half_life_ms)
  end

  defp effective_confidence(entry, _state, _now_ms), do: entry.confidence

  @spec count_below_floor(map()) :: non_neg_integer()
  defp count_below_floor(state) do
    now = System.system_time(:millisecond)

    Enum.count(state.beliefs, fn {_id, entry} ->
      not entry.tombstone and
        effective_confidence(entry, state, now) < state.confidence_floor
    end)
  end

  @spec tombstone_age_ms(belief_entry(), non_neg_integer()) :: non_neg_integer()
  defp tombstone_age_ms(entry, now_ms) do
    # Compute actual age from timestamp
    case entry.removed_timestamp do
      nil -> 0
      removed_ts when is_integer(removed_ts) -> now_ms - removed_ts
    end
  end

  @spec estimate_term_size(term()) :: non_neg_integer()
  defp estimate_term_size(term) do
    :erlang.external_size(term)
  end

  @spec count_active(map()) :: non_neg_integer()
  defp count_active(beliefs) do
    Enum.count(beliefs, fn {_id, entry} -> not entry.tombstone end)
  end

  @spec count_tombstones(map()) :: non_neg_integer()
  defp count_tombstones(beliefs) do
    Enum.count(beliefs, fn {_id, entry} -> entry.tombstone end)
  end

  defp schedule_gc do
    Process.send_after(self(), :gc, @gc_interval)
  end

  @spec emit_telemetry(atom(), map()) :: :ok
  defp emit_telemetry(event, metadata) do
    :telemetry.execute(@telemetry ++ [event], %{count: 1}, metadata)
  end
end
