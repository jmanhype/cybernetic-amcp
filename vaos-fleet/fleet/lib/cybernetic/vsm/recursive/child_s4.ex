defmodule Cybernetic.VSM.Recursive.ChildS4 do
  @moduledoc """
  The embedded 4 of a node VSM: intelligence.

  Built to `docs/CHILD-SYSTEM-4-SPEC.md` (v2), activated for
  the SDLC child class by the owner's 2026-12-04 ruling. The
  function is the spec's verified minimum — scan + model +
  one closed decision:

  - **Scan (E1).** The child's own local environment, read
    through an injected feed: a 0-arity function returning
    `{:ok, snapshot}` where snapshot is
    `%{demand: non_neg_integer, quota_headroom: float}` (a
    workload's feed may carry more; S4 reads only its two
    fields). Parent policy is NOT part of the scan — it
    reaches the child as its envelope, per spec §2. A feed
    that is absent, errors, or answers malformed is a
    recorded feed miss and produces NO forecast: an S4 with
    nothing to say stays silent, so silence is never an
    unanswered output.
  - **Model (E2).** A niche model — the demand history and a
    trend forecast over it — joined to a self-model populated
    by PULL-ONLY reads of what ChildS3 and ChildS5 already
    measure (`ChildS3.metrics/1`, `ChildS5.metrics/1`).
    ChildS3 and ChildS5 gain no duties and emit no new
    messages for S4's sake; if S4 is down, nothing about
    them changes.
  - **The closed decision (E3).** `forecast/1` issues one
    forecast per call; the forecast is an INPUT to
    ChildS3's per-cycle settlement
    (`ChildS3.settle_cycle/2`), never a command. The
    recommendation is one of `:hold`, `:tighten` (a
    narrowing the caller executes through ChildS5), or
    `:request_amendment` (the settled trajectory needs
    envelope the child does not have — the caller routes the
    ask: the self-amendment seam when the child's cohesion
    frame carries room, else the proposal on the existing
    parent path). Consequences flow only
    through those existing seams; S4 is never on the
    termination path and holds no spawning role.

  Calibration (spec §6): every forecast after the first is
  scored when the next scan lands — predicted demand against
  the demand actually observed, alongside the class baseline
  (persistence: next cycle's demand equals the last
  observed). Both errors are written to the audit log as
  `:s4_calibration`, so a ChildS4 that cannot beat its
  baseline is visible in the record, not in anyone's opinion.

  Memory (producing-S1 step 2.5): the trend state — demand
  history, cycle count, pending prediction — is the node's
  working memory, persisted by the WORKLOAD as the
  `"s4:state"` belief under the node's namespace after each
  cycle's settlement. S4 hydrates from that belief at its
  first forecast: a pull-only READ through
  `Cybernetic.VSM.Node.Beliefs`, the same posture as its
  S3/S5 self-model. S4 never writes beliefs; a store that
  is down or holds no state for this node simply means
  starting empty, as a first incarnation does.

  Forecast parameters (Pedram-route step 3): the history
  window and the low-headroom threshold (with its tighten
  bias) are no longer compile-time constants — they are
  the node's improvement parameters, read pull-only from
  the `"improvement:params"` belief at every forecast
  through `Cybernetic.VSM.Node.Improvement.read_params_ns/1`.
  The shipped defaults (window 8, threshold 0.2, bias 0)
  are the exact constants this module ran with before the
  improvement engine existed, so a node whose parameters
  were never improved forecasts bit-for-bit as it always
  did. S4's posture is unchanged: it reads, it never
  writes, and the parameters reach it only as data — the
  engine that may change them applies through ChildS5,
  never through S4.

  Boundaries held (spec §7): no S4-to-S4 channel in either
  direction — this process reads only its own child's S3/S5
  and its own feed, and delivers its forecast only to its
  caller. Parent System 4's inputs exclude child forecasts;
  no upward delivery is defined or made.
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Improvement
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  # Client API

  @doc "Start a child's S4 (called by the child's supervisor, node children only)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Run one scan + model + forecast cycle.

  Returns `{:ok, forecast}` where forecast is the map
  `ChildS3.settle_cycle/2` consumes, `{:error,
  :feed_unavailable}` when the scan produced nothing (a
  recorded feed miss, not a forecast), or `{:error,
  :s3_unavailable}` when the child's own S3 cannot be read
  (no self-model, no forecast).
  """
  @spec forecast(GenServer.server()) :: {:ok, map()} | {:error, atom()}
  def forecast(server) do
    GenServer.call(server, :forecast, 30_000)
  end

  @doc "ChildS4's own state: cycle, demand history, pending prediction, feed misses."
  @spec metrics(GenServer.server()) :: map()
  def metrics(server) do
    GenServer.call(server, :metrics)
  end

  # Server

  @impl true
  def init(opts) do
    child_id = Keyword.get(opts, :child_id)

    {:ok,
     %{
       child_id: child_id,
       feed: Keyword.get(opts, :feed),
       namespace: Beliefs.namespace_for(child_id, Keyword.get(opts, :belief_namespace)),
       hydrated: false,
       cycle: 0,
       history: [],
       pending: nil,
       feed_misses: 0
     }}
  end

  @impl true
  def handle_call(:metrics, _from, state) do
    {:reply,
     %{
       cycle: state.cycle,
       history: state.history,
       pending_prediction: state.pending,
       feed_misses: state.feed_misses
     }, state}
  end

  def handle_call(:forecast, _from, state) do
    state = hydrate(state)

    case scan(state) do
      {:ok, snapshot} ->
        state = score_pending(state, snapshot)
        build_forecast(state, snapshot)

      {:error, reason} ->
        Log.record(:s4_feed_miss, %{
          child_id: state.child_id,
          cycle: state.cycle + 1,
          reason: reason
        })

        {:reply, {:error, :feed_unavailable}, %{state | feed_misses: state.feed_misses + 1}}
    end
  end

  # Hydration: once per incarnation, before the first
  # scan, recover the trend state a previous incarnation's
  # workload persisted as the `"s4:state"` belief. A read
  # and only a read — any failure (no store, no belief, a
  # malformed value) leaves the state exactly as init made
  # it: a first incarnation and a memory-less restart are
  # the same forecast, honestly empty.
  defp hydrate(%{hydrated: true} = state), do: state

  defp hydrate(state) do
    state = %{state | hydrated: true}

    case Beliefs.read_ns(state.namespace, "s4:state") do
      {:ok, %{history: history, cycle: cycle, pending: pending}}
      when is_list(history) and is_integer(cycle) ->
        %{state | history: history, cycle: cycle, pending: pending}

      _other ->
        state
    end
  end

  # The scan: the injected feed, shape-checked. Anything
  # else is a miss with a named reason.
  defp scan(state) do
    if is_function(state.feed, 0) do
      call_feed(state.feed)
    else
      {:error, :no_feed}
    end
  end

  defp call_feed(feed) do
    feed.() |> interpret_snapshot()
  rescue
    _ -> {:error, :feed_raised}
  catch
    :exit, _ -> {:error, :feed_exit}
  end

  defp interpret_snapshot({:ok, %{demand: demand, quota_headroom: headroom}})
       when is_integer(demand) and demand >= 0 and is_number(headroom) do
    {:ok, %{demand: demand, quota_headroom: headroom * 1.0}}
  end

  defp interpret_snapshot({:ok, _malformed}), do: {:error, :malformed_snapshot}
  defp interpret_snapshot({:error, reason}), do: {:error, reason}
  defp interpret_snapshot(_other), do: {:error, :malformed_snapshot}

  # Score the previous forecast against the demand this scan
  # actually observed, against the persistence baseline.
  defp score_pending(%{pending: nil} = state, _snapshot), do: state

  defp score_pending(state, snapshot) do
    pending = state.pending
    actual = snapshot.demand

    Log.record(:s4_calibration, %{
      child_id: state.child_id,
      cycle: pending.cycle,
      predicted: pending.predicted,
      actual: actual,
      baseline: pending.baseline,
      forecast_error: abs(pending.predicted - actual),
      baseline_error: abs(pending.baseline - actual)
    })

    %{state | pending: nil}
  end

  defp build_forecast(state, snapshot) do
    case self_model(state.child_id) do
      {:ok, s3_metrics, envelope} ->
        params = Improvement.read_params_ns(state.namespace)
        history = Enum.take(state.history ++ [snapshot.demand], -params.history_window)
        predicted = trend(history)
        cycle = state.cycle + 1

        {recommendation, extra} =
          recommend(predicted, snapshot, s3_metrics, envelope, params)

        forecast =
          Map.merge(
            %{
              child_id: state.child_id,
              cycle: cycle,
              predicted_demand: predicted,
              recommendation: recommendation
            },
            extra
          )

        Log.record(:s4_forecast, %{
          child_id: state.child_id,
          cycle: cycle,
          predicted_demand: predicted,
          recommendation: recommendation,
          demand: snapshot.demand,
          quota_headroom: snapshot.quota_headroom
        })

        state = %{
          state
          | cycle: cycle,
            history: history,
            pending: %{cycle: cycle, predicted: predicted, baseline: snapshot.demand}
        }

        {:reply, {:ok, forecast}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  # The self-model: pull-only reads of the child's own S3
  # (measurements) and S5 (envelope). No writes, no new
  # messages asked of either.
  defp self_model(child_id) do
    with s3 when is_pid(s3) <- Supervisor.whereis(child_id, :s3),
         {:ok, s3_metrics} <- call_metrics(ChildS3, s3),
         s5 when is_pid(s5) <- Supervisor.whereis(child_id, :s5),
         {:ok, s5_metrics} <- call_metrics(ChildS5, s5) do
      {:ok, s3_metrics, s5_metrics.envelope}
    else
      _ -> {:error, :s3_unavailable}
    end
  end

  defp call_metrics(module, pid) do
    {:ok, module.metrics(pid)}
  catch
    :exit, _ -> {:error, :unavailable}
  end

  # Trend over the demand history: last value plus the mean
  # per-cycle slope, clamped at zero. With fewer than two
  # observations the forecast is the last observation (which
  # is also the baseline — the first forecast claims no edge).
  defp trend([last]), do: last

  defp trend(history) do
    first = hd(history)
    last = List.last(history)
    slope = (last - first) / (length(history) - 1)
    max(0, round(last + slope))
  end

  defp recommend(predicted, snapshot, s3_metrics, envelope, params) do
    envelope_workers = Map.get(envelope, :workers) || s3_metrics.bounds.workers
    tighten_threshold = min(1.0, max(0.0, params.low_headroom + params.tighten_bias))

    cond do
      predicted > envelope_workers ->
        {:request_amendment, %{amendment: %{workers: predicted}}}

      snapshot.quota_headroom < tighten_threshold ->
        halved = max(1, div(s3_metrics.bounds.rate_limit, 2))

        if halved < s3_metrics.bounds.rate_limit do
          {:tighten, %{tighten_to: %{rate_limit: halved}}}
        else
          {:hold, %{}}
        end

      true ->
        {:hold, %{}}
    end
  end
end
