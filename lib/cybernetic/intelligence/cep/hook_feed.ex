defmodule Cybernetic.Intelligence.CEP.HookFeed do
  @moduledoc """
  Feed (a) for workflow hooks (Phase 3 §5, WC G6): Engine
  rule-match transitions, via the telemetry channel.

  The Goldrush Engine's `fire/3` produces two different things:
  the `:rule_match` audit entry (the evidence record) and the
  telemetry event `[:cybernetic, :goldrush, :match]`. Hooks are a
  live trigger surface and the audit log has no fan-out mechanism,
  so the telemetry channel is the feed. This adapter — following
  CentralAggregator's attach precedent — attaches to that event
  and converts `(measurements, metadata)` into the event map
  `WorkflowHooks.process_event/2` matches on:

      %{type: :rule_match, name: rule_id, mode: mode,
        severity: severity, labels: labels,
        measurements: measurements, source: :goldrush_engine}

  Semantics, stated because they bound what hooks can promise:
  Engine emission is transition-gated (once per entry into match
  state), so hooks see rule-match *transitions*, not every
  evaluation. A consumer needing per-evaluation traffic reads the
  audit record, not this feed.
  """

  use GenServer
  require Logger

  alias Cybernetic.Intelligence.CEP.WorkflowHooks

  @handler_id "cybernetic-hook-feed"
  @events [[:cybernetic, :goldrush, :match]]

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @impl true
  def init(_opts) do
    # Detach any lingering handler first (the CentralAggregator
    # precedent): a restarted adapter must not double-deliver.
    _ = :telemetry.detach(@handler_id)

    case :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, %{}) do
      :ok ->
        Logger.info("HookFeed attached to #{inspect(@events)}")
        {:ok, %{}}

      {:error, reason} ->
        Logger.warning("HookFeed attach failed: #{inspect(reason)}")
        {:ok, %{}}
    end
  end

  @impl true
  def terminate(_reason, _state) do
    _ = :telemetry.detach(@handler_id)
    :ok
  end

  @doc """
  The telemetry handler: converts a rule-match event and casts it
  to WorkflowHooks. Runs in the emitter's process — it does the
  minimum (build the map, cast) and never raises into the Engine.
  """
  def handle_event([:cybernetic, :goldrush, :match], measurements, metadata, _config) do
    event = %{
      type: :rule_match,
      name: Map.get(metadata, :rule),
      mode: Map.get(metadata, :mode),
      severity: Map.get(metadata, :severity),
      labels: Map.get(metadata, :labels),
      measurements: measurements,
      source: :goldrush_engine
    }

    if Process.whereis(WorkflowHooks) != nil do
      WorkflowHooks.process_event(event, [])
    end

    :ok
  rescue
    _ -> :ok
  end
end
