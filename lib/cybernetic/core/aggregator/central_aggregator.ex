defmodule Cybernetic.Core.Aggregator.CentralAggregator do
  @moduledoc """
  Central Aggregator - The Fact Bus for the Cybernetic system.

  Collects events from telemetry & Goldrush, maintains a rolling window,
  generates facts, detects episodes, and feeds S4 intelligence.

  Facts: Immutable, timestamped observations
  Episodes: Coherent sequences of facts forming a narrative

  Emits:
  - [:cybernetic, :aggregator, :facts] - Raw facts every 5s; the
    measurements also carry `suppressed_episodes`, the number of
    episode detections the cooldown suppressed since the last
    emit (flushed and reset every emit)
  - [:cybernetic, :aggregator, :episode] - Detected episodes
    (Phase 4 §6): a failure burst — the window's
    [:cybernetic, :work, :failed] count at or over the threshold
    (config :cybernetic, :aggregator, episode_error_threshold,
    default 5) with severity synthesised "high" — or a goldrush
    pattern match, carrying the match's real severity. At most
    one episode per {shape, group} per 60 s window; repeats are
    counted as suppressed. Every fired episode is also recorded
    in the Phase 1 audit log as an :episode entry.
  """
  use GenServer
  require Logger

  @table :cyb_agg_window
  @counts_table :cyb_agg_counts
  # Rolling totals table for O(labels) summarize instead of O(buckets * labels)
  @totals_table :cyb_agg_totals
  @emit_every_ms 5_000
  @window_ms 60_000
  # Bucket counts by second to avoid scanning the full window table on every emit.
  # Note: Window boundaries are bucketed (≤1s approximation).
  @bucket_ms 1_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    # P1 Fix: Use :ordered_set for efficient pruning by timestamp
    # Key is {timestamp, unique_ref} to prevent collision when multiple events arrive in same ms
    case :ets.whereis(@table) do
      :undefined ->
        :ets.new(
          @table,
          [:ordered_set, :public, :named_table, read_concurrency: true, write_concurrency: true]
        )

      _ ->
        # Table already exists, clear it
        :ets.delete_all_objects(@table)
    end

    case :ets.whereis(@counts_table) do
      :undefined ->
        :ets.new(
          @counts_table,
          [:ordered_set, :public, :named_table, read_concurrency: true, write_concurrency: true]
        )

      _ ->
        :ets.delete_all_objects(@counts_table)
    end

    # Rolling totals for O(labels) summarize - keyed by {source, severity, labels}
    case :ets.whereis(@totals_table) do
      :undefined ->
        :ets.new(
          @totals_table,
          [:set, :public, :named_table, read_concurrency: true, write_concurrency: true]
        )

      _ ->
        :ets.delete_all_objects(@totals_table)
    end

    attach_sources()
    Process.send_after(self(), :emit, @emit_every_ms)
    {:ok, %{last_emit: now_ms(), last_episode_at: %{}, suppressed: %{}}}
  end

  @impl true
  def terminate(_reason, _state) do
    # Telemetry handlers are global and must be detached on shutdown to avoid
    # callbacks firing after ETS tables are gone (e.g., in tests or restarts).
    _ = :telemetry.detach({__MODULE__, :goldrush})
    :ok
  end

  defp attach_sources do
    # Detach any existing handlers first
    _ = :telemetry.detach({__MODULE__, :goldrush})

    # Goldrush matches → [:cybernetic, :goldrush, :match]
    result =
      :telemetry.attach_many(
        {__MODULE__, :goldrush},
        [
          [:cybernetic, :goldrush, :match],
          [:cybernetic, :work, :finished],
          [:cybernetic, :work, :failed]
        ],
        &__MODULE__.handle_source/4,
        %{}
      )

    case result do
      :ok ->
        Logger.info("CentralAggregator telemetry handlers attached")

      {:error, reason} ->
        Logger.warning("Failed to attach CentralAggregator handlers: #{inspect(reason)}")
    end
  end

  @doc false
  def handle_source(event, meas, meta, _cfg) do
    entry = %{
      at: System.system_time(:millisecond),
      source: event,
      severity: meta[:severity] || "info",
      labels: meta[:labels] || %{},
      data: meas
    }

    case {:ets.whereis(@table), :ets.whereis(@counts_table)} do
      {:undefined, _} ->
        Logger.warning("CentralAggregator: ETS table #{@table} not found during handle_source")

      {_, :undefined} ->
        Logger.warning(
          "CentralAggregator: ETS table #{@counts_table} not found during handle_source"
        )

        :ets.insert(@table, {{entry.at, make_ref()}, entry})

      {_, _} ->
        # P1 Fix: Use compound key {timestamp, unique_ref} to prevent collision
        :ets.insert(@table, {{entry.at, make_ref()}, entry})

        bucket = div(entry.at, @bucket_ms)
        count_key = {bucket, entry.source, entry.severity, entry.labels}
        totals_key = {entry.source, entry.severity, entry.labels}

        # Increment bucket count
        :ets.update_counter(
          @counts_table,
          count_key,
          {2, 1},
          {count_key, 0}
        )

        # Increment rolling totals for O(labels) summarize
        :ets.update_counter(
          @totals_table,
          totals_key,
          {2, 1},
          {totals_key, 0}
        )
    end
  end

  @impl true
  def handle_info(:emit, state), do: {:noreply, do_emit(state)}

  @impl true
  def handle_continue(:emit, state), do: {:noreply, do_emit(state)}

  @impl true
  def handle_cast(:tick, state), do: {:noreply, do_emit(state)}

  defp do_emit(state) do
    prune()
    facts = summarize()
    state = detect_episodes(state, facts)

    :telemetry.execute(
      [:cybernetic, :aggregator, :facts],
      %{facts: facts, suppressed_episodes: suppressed_total(state)},
      %{window: "60s"}
    )

    Process.send_after(self(), :emit, @emit_every_ms)
    %{state | last_emit: now_ms(), suppressed: %{}}
  end

  # ----------------------------------------------------------------
  # Episode detection (Phase 4 §6, revised per the WC pass).
  #
  # Two shapes, both read from the tables — never from
  # summarize/0's stringified output:
  # - failure burst: the totals table's count for the source
  #   [:cybernetic, :work, :failed] (any severity/labels — the
  #   work consumers emit no severity, so the episode's severity
  #   is synthesised "high"; the WC pass showed the old
  #   severity-keyed shape could never fire);
  # - pattern: any [:cybernetic, :goldrush, :match] entry in the
  #   window table, grouped by rule label, carrying the match's
  #   real severity ("info" for engine matches, which lands
  #   :normal at LLMBridge — stated honestly, not inflated).
  #
  # Cooldown: at most one fire per {shape, group} per window
  # (@window_ms); repeats increment the suppressed counter,
  # whose total flushes in the next :facts measurements and
  # resets (see do_emit/1). Totals/window divergence (the totals
  # table is pruned on bucket boundaries, the window on
  # timestamps) is tolerated, not fixed.
  # ----------------------------------------------------------------

  @failure_source [:cybernetic, :work, :failed]
  @match_source [:cybernetic, :goldrush, :match]

  defp detect_episodes(state, facts) do
    now = now_ms()

    state =
      if burst_count() >= episode_threshold() do
        maybe_fire(state, :failure_burst, @failure_source, "high", facts, now)
      else
        state
      end

    Enum.reduce(match_groups(), state, fn {label, severity}, acc ->
      maybe_fire(acc, :pattern, {:match, label}, severity, facts, now)
    end)
  end

  @spec burst_count() :: non_neg_integer()
  defp burst_count do
    case :ets.whereis(@totals_table) do
      :undefined ->
        0

      _ ->
        @totals_table
        |> :ets.tab2list()
        |> Enum.filter(fn {{src, _sev, _labels}, _count} -> src == @failure_source end)
        |> Enum.map(fn {_key, count} -> count end)
        |> Enum.sum()
    end
  end

  # One {rule_label, severity} per distinct rule in the window;
  # the first entry seen for a rule supplies its severity.
  @spec match_groups() :: [{String.t(), String.t()}]
  defp match_groups do
    case :ets.whereis(@table) do
      :undefined ->
        []

      _ ->
        @table
        |> :ets.tab2list()
        |> Enum.filter(fn {_key, entry} -> entry.source == @match_source end)
        |> Enum.reduce(%{}, fn {_key, entry}, acc ->
          label = rule_label(entry)
          Map.put_new(acc, label, entry.severity)
        end)
        |> Map.to_list()
    end
  end

  defp rule_label(entry) do
    entry.labels[:rule] || entry.labels["rule"] || entry.data[:pattern] ||
      entry.data["pattern"] || "unknown"
  end

  defp maybe_fire(state, shape, group, severity, facts, now) do
    key = {shape, group}

    if now - Map.get(state.last_episode_at, key, 0) >= @window_ms do
      episode = build_episode(severity, facts, now)
      :telemetry.execute([:cybernetic, :aggregator, :episode], %{}, %{episode: episode})
      record_episode_audit(episode)
      put_in(state.last_episode_at[key], now)
    else
      update_in(state.suppressed[key], fn count -> (count || 0) + 1 end)
    end
  end

  # The episode map LLMBridge consumes (Phase 4 §6.2): string
  # keys, integer-millisecond window bounds.
  @spec build_episode(String.t(), [map()], integer()) :: map()
  defp build_episode(severity, facts, now) do
    %{
      "id" => "episode-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower),
      "type" => "anomaly_detection",
      "severity" => severity,
      "window_start" => now - @window_ms,
      "window_end" => now,
      "facts" => facts
    }
  end

  # D7: episodes are :episode entries in the Phase 1 audit log —
  # no new store. The entry cites the episode by id; the facts
  # are digested, not duplicated.
  defp record_episode_audit(episode) do
    Cybernetic.Audit.Log.record(:episode, %{
      episode_id: episode["id"],
      type: episode["type"],
      severity: episode["severity"],
      window_start: episode["window_start"],
      window_end: episode["window_end"],
      facts_digest: facts_digest(episode["facts"])
    })
  end

  @spec facts_digest([map()]) :: String.t()
  defp facts_digest(facts) do
    :crypto.hash(:sha256, :erlang.term_to_binary(facts))
    |> Base.encode16(case: :lower)
  end

  @spec suppressed_total(map()) :: non_neg_integer()
  defp suppressed_total(state) do
    state.suppressed |> Map.values() |> Enum.sum()
  end

  @spec episode_threshold() :: pos_integer()
  defp episode_threshold do
    Application.get_env(:cybernetic, :aggregator, [])
    |> Keyword.get(:episode_error_threshold, 5)
  end

  defp prune do
    case :ets.whereis(@table) do
      :undefined ->
        Logger.warning("CentralAggregator: ETS table #{@table} not found during prune")
        :ok

      _ ->
        cutoff = now_ms() - @window_ms
        # P1 Fix: Use ordered_set efficient range deletion with compound key {timestamp, ref}
        # Match spec: key is {timestamp, ref}, select where timestamp < cutoff
        match_spec = [{{{:"$1", :_}, :_}, [{:<, :"$1", cutoff}], [true]}]
        :ets.select_delete(@table, match_spec)

        prune_counts(cutoff)
    end
  end

  defp prune_counts(cutoff_ms) do
    case :ets.whereis(@counts_table) do
      :undefined ->
        Logger.warning(
          "CentralAggregator: ETS table #{@counts_table} not found during prune_counts"
        )

        :ok

      _ ->
        cutoff_bucket = div(cutoff_ms, @bucket_ms)

        # First, subtract pruned bucket counts from totals
        subtract_pruned_from_totals(cutoff_bucket)

        # Then delete the pruned buckets
        match_spec = [{{{:"$1", :_, :_, :_}, :_}, [{:<, :"$1", cutoff_bucket}], [true]}]
        :ets.select_delete(@counts_table, match_spec)
    end
  end

  # Subtract counts from buckets being pruned from rolling totals
  defp subtract_pruned_from_totals(cutoff_bucket) do
    # Match buckets older than cutoff
    match_spec = [
      {{{:"$1", :"$2", :"$3", :"$4"}, :"$5"}, [{:<, :"$1", cutoff_bucket}],
       [{{{{:"$2", :"$3", :"$4"}}, :"$5"}}]}
    ]

    case :ets.whereis(@counts_table) do
      :undefined ->
        :ok

      _ ->
        @counts_table
        |> :ets.select(match_spec)
        |> Enum.each(fn {{totals_key}, count} ->
          # Subtract count from totals, with floor at 0
          case :ets.whereis(@totals_table) do
            :undefined ->
              :ok

            _ ->
              :ets.update_counter(
                @totals_table,
                totals_key,
                {2, -count, 0, 0}
              )
          end
        end)
    end
  end

  defp summarize do
    # O(labels) instead of O(buckets * labels) - read directly from rolling totals
    case :ets.whereis(@totals_table) do
      :undefined ->
        Logger.warning("CentralAggregator: ETS table #{@totals_table} not found during summarize")
        []

      _ ->
        @totals_table
        |> :ets.tab2list()
        |> Enum.filter(fn {_key, count} -> count > 0 end)
        |> Enum.map(fn {{src, sev, labels}, count} ->
          %{
            "source" => Enum.join(Enum.map(src, &inspect/1), "/"),
            "severity" => sev,
            "labels" => labels,
            "count" => count
          }
        end)
    end
  end

  defp now_ms, do: System.system_time(:millisecond)
end
