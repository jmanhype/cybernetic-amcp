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

  @doc "Get delta since a version"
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

  # Server Callbacks

  @impl true
  def init(opts) do
    node_id = Keyword.get(opts, :node_id, Utils.generate_node_id())

    Logger.info("BeliefSet CRDT starting", node_id: node_id)

    # ETS table for version index: {version, belief_id} ordered_set for efficient range queries
    version_index = :ets.new(:belief_version_index, [:ordered_set, :private])

    state = %{
      node_id: node_id,
      beliefs: %{},
      version: 0,
      version_clock: %{},
      version_index: version_index,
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
        new_version = state.version + 1
        now_ms = System.system_time(:millisecond)

        updated_entry = %{
          entry
          | tombstone: true,
            removed_at: {new_version, state.node_id},
            removed_timestamp: now_ms
        }

        new_beliefs = Map.put(state.beliefs, id, updated_entry)
        new_clock = Map.put(state.version_clock, state.node_id, new_version)
        new_stats = Map.update!(state.stats, :removes, &(&1 + 1))

        # Add to version index for efficient get_delta
        :ets.insert(state.version_index, {new_version, id})

        Logger.debug("Belief removed", id: id, version: new_version)
        emit_telemetry(:remove, %{id: id, version: new_version})

        {:reply, :ok,
         %{
           state
           | beliefs: new_beliefs,
             version: new_version,
             version_clock: new_clock,
             stats: new_stats
         }}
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
  def handle_call({:get_delta, since_version}, _from, state) do
    # Use version index for O(log n + k) lookup where k = number of entries changed
    # Instead of O(n) scan of all beliefs
    changed_ids = get_ids_since_version(state.version_index, since_version)

    entries =
      changed_ids
      # Dedupe: same ID may appear at multiple versions (add then remove)
      |> Enum.uniq()
      |> Enum.map(&Map.get(state.beliefs, &1))
      |> Enum.reject(&is_nil/1)

    delta = %{
      node_id: state.node_id,
      from_version: since_version,
      to_version: state.version,
      entries: entries,
      timestamp: DateTime.utc_now()
    }

    {:reply, {:ok, delta}, state}
  end

  @impl true
  def handle_call({:merge_delta, delta}, _from, state) do
    delta = %{delta | entries: Enum.map(delta.entries, &normalize_entry/1)}

    {new_beliefs, conflicts} =
      Enum.reduce(delta.entries, {state.beliefs, 0}, fn remote_entry, {beliefs, conflict_count} ->
        case Map.get(beliefs, remote_entry.id) do
          nil ->
            {Map.put(beliefs, remote_entry.id, remote_entry), conflict_count}

          local_entry ->
            {merged, had_conflict} = merge_entries(local_entry, remote_entry)
            new_count = if had_conflict, do: conflict_count + 1, else: conflict_count
            {Map.put(beliefs, remote_entry.id, merged), new_count}
        end
      end)

    new_clock =
      state.version_clock
      |> Map.update(delta.node_id, delta.to_version, fn existing ->
        max(existing, delta.to_version)
      end)
      |> absorb_stamp_clocks(delta.entries)

    new_version = max(state.version, delta.to_version)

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

    {:reply, :ok,
     %{
       state
       | beliefs: new_beliefs,
         version: new_version,
         version_clock: new_clock,
         stats: new_stats
     }}
  end

  @impl true
  def handle_call(:version, _from, state) do
    {:reply, state.version, state}
  end

  @impl true
  def handle_call(:stats, _from, state) do
    stats =
      state.stats
      |> Map.put(:active_beliefs, count_active(state.beliefs))
      |> Map.put(:tombstones, count_tombstones(state.beliefs))
      |> Map.put(:version, state.version)
      |> Map.put(:node_id, state.node_id)
      |> Map.put(:below_confidence_floor, count_below_floor(state))

    {:reply, stats, state}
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
    if removed_count > 0 do
      cleanup_version_index(state.version_index, removed_ids)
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

    {:noreply, %{state | beliefs: new_beliefs, stats: new_stats}}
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
  def terminate(_reason, state) do
    # Clean up version index ETS table
    :ets.delete(state.version_index)
    :ok
  end

  # Private Functions

  defp do_add(state, id, value, confidence) do
    new_version = state.version + 1
    now_ms = System.system_time(:millisecond)

    entry = %{
      id: id,
      value: value,
      added_by: state.node_id,
      added_at: {new_version, state.node_id},
      added_timestamp: now_ms,
      confidence: clamp_confidence(confidence),
      updated_at_ms: now_ms,
      tombstone: false,
      removed_at: nil,
      removed_timestamp: nil
    }

    new_beliefs = Map.put(state.beliefs, id, entry)
    new_clock = Map.put(state.version_clock, state.node_id, new_version)
    new_stats = Map.update!(state.stats, :adds, &(&1 + 1))

    # Add to version index for efficient get_delta
    :ets.insert(state.version_index, {new_version, id})

    Logger.debug("Belief added", id: id, version: new_version)
    emit_telemetry(:add, %{id: id, version: new_version})

    {:reply, :ok,
     %{
       state
       | beliefs: new_beliefs,
         version: new_version,
         version_clock: new_clock,
         stats: new_stats
     }}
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
