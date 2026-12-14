defmodule Cybernetic.Workloads.SDLC do
  @moduledoc """
  The SDLC workload: one node per sandbox repo (Jay's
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
  (default five minutes — producing work runs far past
  the seconds a triage takes), and a timeout FAILS the
  cycle: `{:error, :drain_timeout}` to the caller, an
  `:sdlc_cycle` record carrying the outcome and the
  in-flight count, and the plan left open for the tasks
  still contributing to it. A cycle never closes over
  in-flight work — and a deliberate retirement refuses
  the same way
  (`Cybernetic.VSM.Recursive.Supervisor.kill_child/2`),
  so no path retires a node onto a live task.

  **Embeddings observability (dogfood gap G4).** Every
  cycle records the embeddings layer's status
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
  and the dispatch above reads the organ's one workload-
  facing parameter, the kind mix, from the
  `"improvement:params"` belief at each cycle: an item
  with no hint is dispatched to the mix's kind for its
  class (`:issue` / `:pr`), which at the shipped defaults
  is `:triage` for both, exactly as before the seam
  existed.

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

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.Embeddings
  alias Cybernetic.Telemetry.OTEL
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
  alias Cybernetic.Workloads.SDLC.Gates
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.SeenSet
  alias Cybernetic.Workloads.SDLC.Workers.Coder
  alias Cybernetic.Workloads.SDLC.Workers.Reviewer
  alias Cybernetic.Workloads.SDLC.Workers.Tester
  alias Cybernetic.Workloads.SDLC.Workers.ToolCaller
  alias Cybernetic.Workloads.SDLC.Workers.Triage

  # The drain rule's bounds (see the moduledoc): the wait
  # for admitted workers to finish is polled, and its
  # default bound is sized for producing cycles — a coder
  # task plus its gate stack runs for minutes.
  @default_drain_timeout_ms 300_000
  @drain_poll_ms 50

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
    GenServer.call(server, :run_cycle, 360_000)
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
       workers: worker_modules(config)
     }}
  end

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

  @impl Cybernetic.VSM.Node.Workload
  def handle_trigger({:item, item}, state) do
    # The trigger contract returns the work function only;
    # the driver that admits it on a kind-governed node
    # offers it with the mandate's kind (ChildS3.admit/3),
    # as run_cycle/1 does.
    case build_mandate(state.config, item) do
      # Dormant bypass guard: enabled admission refuses coder
      # work here, where no accounting/SeenSet/audit exists.
      {:ok, mandate} ->
        trigger_work(state, mandate, item)

      {:error, _reason} ->
        {:ignore, state}
    end
  end

  def handle_trigger(_trigger, state), do: {:ignore, state}

  defp trigger_work(state, mandate, item) do
    if mandate.kind == :coder and match?({:ok, _}, Admission.settings(state.config)) do
      {:ignore, state}
    else
      {:admit, fn -> run_worker(state, mandate, item, nil) end, state}
    end
  end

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

  defp do_run_cycle(state) do
    config = state.config
    cycle = state.cycle + 1
    record_embeddings_status(config, cycle)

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

        new_items =
          snapshot.items
          |> Enum.reject(&MapSet.member?(state.seen, &1[:id]))
          |> Enum.filter(&SeenSet.offer?(attempts, &1))

        # Fleet proactivity (spec §3.3 transport choice):
        # this pass is the discovery road for repos whose
        # events cannot reach the fleet workflow. Record
        # one intake trigger per newly offered Item version
        # — ahead of admission, best-effort, and never
        # allowed to change the cycle's own work.
        record_discovery_triggers(config, new_items)

        settlement = run_forecast_and_settlement(config)
        plan_id = open_plan(config, cycle)
        {admitted, denied, attempts} = admit_items(state, new_items, plan_id)
        seen = Enum.reduce(new_items, state.seen, &MapSet.put(&2, &1[:id]))

        # The set is persisted at admission time, not at
        # cycle close: the acceptances are the burn the
        # cap counts, and a drain timeout must not lose
        # them.
        persist_attempts(config, attempts)
        dead_lettered = SeenSet.dead_lettered_among(attempts, snapshot.items)

        case wait_for_drain(config) do
          :ok ->
            close_plan(plan_id)
            evaluate_goldrush()

            Log.record(:sdlc_cycle, %{
              node_id: config.node_id,
              cycle: cycle,
              items_new: length(new_items),
              admitted: admitted,
              denied: denied,
              dead_lettered: dead_lettered,
              settlement: settlement_label(settlement),
              eos: snapshot[:eos]
            })

            run_improvement_cycle(config, cycle)

            report = %{
              cycle: cycle,
              new_items: length(new_items),
              admitted: admitted,
              denied: denied,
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
            Log.record(:sdlc_cycle, %{
              node_id: config.node_id,
              cycle: cycle,
              outcome: :drain_timeout,
              workers_active: active,
              items_new: length(new_items),
              admitted: admitted,
              denied: denied,
              dead_lettered: dead_lettered,
              settlement: settlement_label(settlement)
            })

            {:reply, {:error, :drain_timeout},
             %{state | cycle: cycle, seen: seen, attempts: attempts}}
        end

      {:error, reason} ->
        Log.record(:sdlc_cycle, %{
          node_id: config.node_id,
          cycle: cycle,
          outcome: :feed_unavailable,
          reason: json_safe(reason)
        })

        {:reply, {:error, :feed_unavailable}, state}
    end
  end

  # Fleet proactivity's discovery road (§3.3): the fleet
  # workflow lives in `jmanhype/cybernetic-amcp`, whose own
  # events arrive as real triggers; every other fleet repo
  # is discovered by its backstop passes. The intake stage
  # dedupes by Item version, so a pass records each version
  # at most once across the whole carried record.
  @workflow_repo "jmanhype/cybernetic-amcp"

  defp record_discovery_triggers(%Config{} = config, new_items) do
    if Map.get(config.target, :repo) != @workflow_repo do
      Intake.record_discovery(new_items, config)
    end

    :ok
  end

  # The embeddings leg's in-run observability (dogfood
  # gap G4): every cycle records the layer's status —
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

  defp admit_items(state, items, plan_id) do
    s3 = Supervisor.whereis(state.config.node_id, :s3)
    mix = Improvement.read_params(state.config).kind_mix

    Enum.reduce(items, {0, 0, state.attempts}, fn item, counts ->
      admit_one(state, s3, item, plan_id, counts, mix)
    end)
  end

  # One item's dispatch: build its mandate, offer the
  # worker kind to the valve with the kind named, and
  # record the outcome either way — the mandate on
  # acceptance (what the node was asked to do, under what
  # limits), the refusal on denial.
  defp admit_one(state, s3, item, plan_id, {admitted, denied, attempts}, mix) do
    config = state.config

    :telemetry.execute([:cybernetic, :work, :started], %{count: 1}, %{
      node_id: config.node_id,
      kind: :sdlc_trigger,
      item_id: item[:id]
    })

    case build_mandate(config, item, mix) do
      {:ok, mandate} ->
        dispatch(state, s3, mandate, item, plan_id, {admitted, denied, attempts})

      {:error, reason} ->
        Log.record(:s1_task_denied, %{
          node_id: config.node_id,
          item_id: json_safe(item[:id]),
          denial: json_safe({:invalid_mandate, reason})
        })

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
        },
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

    base |> Map.merge(accounted) |> Map.merge(extra)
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

    state = %{state | attempts: attempts, seen: MapSet.put(state.seen, item[:id])}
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

    Log.record(:s1_item_dead_lettered, %{
      node_id: config.node_id,
      item_id: SeenSet.key(item),
      item_version: SeenSet.version(item),
      kind: mandate.kind,
      attempts: SeenSet.max_coder_attempts()
    })

    Log.record(:s1_task_denied, %{
      node_id: config.node_id,
      item_id: json_safe(item[:id]),
      kind: mandate.kind,
      denial: json_safe({:error, :dead_lettered})
    })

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
      Log.record(:s1_duplicate_acceptance, %{
        node_id: config.node_id,
        item_id: SeenSet.key(item),
        item_version: SeenSet.version(item),
        attempt: attempt
      })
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
          belief_opts: Map.get(state.config.target, :belief_opts, [])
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

    Log.record(:s1_patch_gated, %{
      node_id: state.config.node_id,
      item_id: json_safe(mandate.item_id),
      item_version: SeenSet.version(item),
      status: evidence.status,
      gates: Map.new(evidence.gates, fn {gate, result} -> {gate, result.verdict} end),
      ratchet_hits: Enum.map(evidence.gates.ratchet.hits, & &1.id),
      files_changed: evidence.files_changed
    })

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

    {:ok, Map.put(artifact, :gate_status, evidence.status)}
  end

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
        Log.record(:s1_eos_completion, %{
          node_id: state.config.node_id,
          item_id: json_safe(mandate.item_id),
          card_id: claim.card_id,
          gate_status: evidence.status,
          release_status: completion.release_status,
          stale_count: stale.count,
          stale_items: stale.items
        })

        %{
          card_id: claim.card_id,
          claim_id: binding && binding.claim_id,
          gate_status: evidence.status,
          release_status: completion.release_status,
          stale_count: stale.count,
          stale_items: stale.items
        }

      {:error, reason} ->
        Log.record(:s1_eos_completion_failed, %{
          node_id: state.config.node_id,
          item_id: json_safe(mandate.item_id),
          card_id: claim.card_id,
          gate_status: evidence.status,
          reason: inspect(reason)
        })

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
  # (default five minutes), and a timeout is a loud cycle
  # failure — `{:error, {:drain_timeout, active}}` with the
  # in-flight count — never a silent pass. (The bound this
  # replaces was ~10 seconds and returned `:ok` either
  # way, so a cycle could close — and its node retire —
  # over a live coder task; the step-4.5 re-proof's
  # missing-belief anomaly traced to exactly that.)
  defp wait_for_drain(config) do
    timeout = Map.get(config.target, :drain_timeout_ms) || @default_drain_timeout_ms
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

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); a feed's error term is feed-shaped, so anything
  # that is not already a JSON scalar is recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
