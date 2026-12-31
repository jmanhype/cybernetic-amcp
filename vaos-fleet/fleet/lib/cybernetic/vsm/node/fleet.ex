defmodule Cybernetic.VSM.Node.Fleet do
  @moduledoc """
  The standing fleet: the node foundation running on a
  cadence instead of being driven by proof scripts.

  The Fleet owns a configured set of nodes (one SDLC node
  per repo). Each pass:

  1. **ensures** every configured node is spawned —
     a configured node that is not live is spawned through
     `Cybernetic.VSM.Node.Supervisor.spawn_node/1` (the
     usual grant validation and Lifecycle ceiling apply; a
     refusal is reported, never retried inside the pass);
  2. **cycles** every live node's workload once
     (`Cybernetic.Workloads.SDLC.run_cycle/1`), concurrently,
     each cycle isolated — a node whose cycle crashes or
     whose workload died mid-pass reports an error and
     affects nothing else;
  3. **evaluates** the parent's algedonic intervention
     ladder (`Cybernetic.VSM.Node.Intervention.evaluate/0`)
     over the recorded state: cohesion signals the passes
     produced are witnessed, and a unit in genuine distress
     is attenuated, suspended, or — on persistence —
     retired. The Fleet settles nothing: routine
     settlement ended at Pedram-route step 4, and what a
     unit does inside its own governance is its own.

  Passes run on a timer (`:interval_ms`, default 60 s) and
  on demand via `run_once/0`. A timer pass that finds the
  previous pass still running skips its turn rather than
  stacking cycles.

  ## Configuration

  Nodes come from `start_link` opts or, in the application
  tree, from:

      config :cybernetic, Cybernetic.VSM.Node.Fleet,
        nodes: [...],
        interval_ms: 60_000

  An entry is either a full `%Cybernetic.VSM.Node.Config{}`
  (used as-is — tests and embedders inject feeds this way)
  or a repo spec map `%{repo: "owner/name"}` (optionally
  with `:node_id`, `:s3_budgets`, `:worker_kinds`,
  `:tool_acquisition`, and — for kinds that work a local
  tree — `:repo_path` and `:evidence_dir`, which land in
  the node's target), which the Fleet turns into an SDLC
  config fed by `Cybernetic.Workloads.SDLC.GitHubFeed`.
  In `runtime.exs` the `SDLC_FLEET_REPOS` env var
  (comma-separated `owner/name` list) populates the
  repo-spec form, the `SDLC_FLEET_PRODUCING_REPOS` subset
  of it is granted the producing worker kinds, the
  `SDLC_FLEET_TOOL_ACQUISITION_REPOS` subset is granted
  the tool-acquisition allowance (Track B: Magg management
  tools, governed by `Cybernetic.VSM.Node.ToolAccess`),
  `SDLC_FLEET_CHECKOUT_DIR` / `SDLC_FLEET_EVIDENCE_DIR`
  give producing nodes their host-prepared checkout and
  evidence paths, and `SDLC_FLEET_INTERVAL_MS` overrides
  the cadence. The shipped default is an empty fleet: the
  scheduler boots and idles.

  Fleet proactivity (Phase 1, spec
  `docs/PROACTIVITY-SPEC.md`): a run may additionally
  carry a **boot op** — `:boot_trigger`, one GitHub event
  to run through `Cybernetic.Workloads.SDLC.Intake` —
  executed once the audit log and the continuity restore
  are up. The §9.3 global stop is not a boot op: it is
  recorded only over the authenticated Unix-socket
  control road (`Cybernetic.FleetControl`; the old
  unauthenticated `FLEET_CONTROL` env road was removed
  2026-12-10). While a stop stands in the record, passes
  admit nothing on any path; the pass record itself still
  lands.
  """

  use GenServer

  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Continuity
  alias Cybernetic.VSM.Node.Intervention
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.Workloads.SDLC.Admission
  alias Cybernetic.Workloads.SDLC.GitHubFeed
  alias Cybernetic.Workloads.SDLC.Intake

  @default_interval_ms 60_000
  # A pass waits for every node's cycle under one shared
  # deadline; a producing cycle (LLM review, test runs, a
  # coder task plus its dispatch gate stack) runs for
  # many minutes, so the deadline sits above the
  # workload's own run_cycle call timeout (drain cap
  # 1,800 s + overhead; sizing note in
  # `Cybernetic.Workloads.SDLC`), never below it — a
  # deadline under the drain would report a healthy
  # producing cycle as a pass timeout while its work
  # continues. Stack ordering is pinned by test.
  @cycle_timeout_ms 1_950_000

  @doc false
  @spec cycle_timeout_ms() :: pos_integer()
  def cycle_timeout_ms, do: @cycle_timeout_ms

  # ------------------------------------------------------------------
  # Client API
  # ------------------------------------------------------------------

  @doc """
  Start the fleet. Options: `:nodes` (entries as described
  in the moduledoc) and `:interval_ms` (pass cadence, or
  `:manual` for no timer — passes then run only via
  `run_once/0`). Both default to the
  `Cybernetic.VSM.Node.Fleet` application env.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}
  end

  @doc """
  Run one fleet pass now and return its report:
  `%{spawned: [node_id], already_live: [node_id],
  spawn_errors: %{node_id => term},
  cycles: %{node_id => {:ok, cycle_report} | {:error, term}},
  interventions: non_neg_integer}` — the count of
  `:algedonic_intervention` records the pass's ladder
  evaluation wrote (zero on a healthy fleet).
  """
  @spec run_once() :: map()
  def run_once, do: GenServer.call(__MODULE__, :run_once, @cycle_timeout_ms + 30_000)

  @doc "The fleet's configured nodes and their liveness."
  @spec status(timeout()) :: map()
  def status(timeout \\ 5_000), do: GenServer.call(__MODULE__, :status, timeout)

  @doc """
  Operator ceiling raise for the fleet's single configured
  node (refused when the fleet does not hold exactly one
  node, so a raise can never land on an ambiguous target).
  Serialized through this process, so it cannot interleave
  a pass. See `Admission.raise_token_ceiling/4`.
  """
  @spec raise_token_ceiling(term(), term()) :: {:ok, map()} | {:error, atom()}
  def raise_token_ceiling(delta, instruction_ref) do
    GenServer.call(__MODULE__, {:raise_token_ceiling, delta, instruction_ref}, 30_000)
  end

  @doc """
  On-demand budget check / auto-raise trigger for the
  fleet's single configured node. Consumes nothing; see
  `Admission.check_budget/3`. Serialized through this
  process, so it cannot interleave a pass.
  """
  @spec check_budget(term()) :: {:ok, map()} | {:error, atom(), map()}
  def check_budget(tokens) do
    GenServer.call(__MODULE__, {:check_budget, tokens}, 30_000)
  end

  @doc """
  Halt every live child node for the global stop
  (UNI-67ry): enumerate the live children, force-terminate
  each (sub-nodes first, workers in flight do not block),
  and read back per-child state. Runs in the caller, never
  through this GenServer, so a synchronous pass holding the
  Fleet process cannot delay the kill past its bound.
  Returns `[%{node_id, halted, live}]` — `halted` is true
  only when the child's root process is actually gone.
  """
  @spec halt_children() ::
          [%{node_id: String.t(), halted: boolean(), live: boolean()}] | :unavailable
  def halt_children do
    # Under the spawn gate (UNI-67ry): enumeration and
    # termination are serialized against every spawn's
    # check-to-spawn sequence, so an in-flight spawn
    # either lands before this enumeration (and is
    # halted here) or waits behind it and then refuses
    # on the standing stop. No post-stop resurrection.
    NodeSupervisor.with_spawn_gate(:halt, fn ->
      case live_child_ids() do
        :unavailable ->
          :unavailable

        ids ->
          # One shared read-back deadline for the whole
          # enumeration, so the kill bound holds for any
          # child count, not 5 s per child.
          deadline = System.monotonic_time(:millisecond) + 50_000
          Enum.each(ids, fn node_id -> _ = NodeSupervisor.halt_node(node_id) end)

          Enum.map(ids, fn node_id ->
            live = wait_gone(node_id, deadline)
            %{node_id: node_id, halted: not live, live: live}
          end)
      end
    end)
  end

  # Termination is asynchronous in the registry: poll the
  # read-back briefly so halted means actually gone, not
  # merely asked. Bounded well inside the 60 s kill bound;
  # a child still live after it reports live honestly.
  defp wait_gone(node_id, deadline), do: do_wait_gone(node_id, deadline)

  defp do_wait_gone(node_id, deadline) do
    cond do
      NodeSupervisor.whereis(node_id, :root) == nil ->
        false

      System.monotonic_time(:millisecond) >= deadline ->
        true

      true ->
        Process.sleep(10)
        do_wait_gone(node_id, deadline)
    end
  end

  # Enumeration failure is :unavailable, never an empty
  # success: a stop that cannot enumerate its children
  # must not report all-halted. No recursive supervisor
  # running at all genuinely means no children exist.
  defp live_child_ids do
    cond do
      Process.whereis(Cybernetic.VSM.Recursive.Supervisor) == nil ->
        []

      :ets.info(:vsm_children) == :undefined ->
        :unavailable

      true ->
        NodeSupervisor.list_nodes()
        |> Enum.filter(& &1.alive)
        |> Enum.map(& &1.id)
        |> Enum.sort()
    end
  rescue
    _error -> :unavailable
  catch
    :exit, _reason -> :unavailable
  end

  @doc """
  Respawn the configured nodes after a global-stop lift:
  the same ensure-spawned step a live pass runs, serialized
  through this process so it cannot interleave a pass.
  Returns per-child read-back `[%{node_id, halted, live}]`;
  a node that fails to spawn reports `live: false` honestly
  (the next live pass retries the spawn).
  """
  @spec resume_children() ::
          [%{node_id: String.t(), halted: boolean(), live: boolean()}] | :unavailable
  def resume_children do
    GenServer.call(__MODULE__, :resume_children, 55_000)
  catch
    :exit, _reason -> :unavailable
  end

  # ------------------------------------------------------------------
  # Server
  # ------------------------------------------------------------------

  @impl true
  def init(opts) do
    env = Application.get_env(:cybernetic, __MODULE__, [])

    entries =
      (Keyword.get(opts, :nodes) || Keyword.get(env, :nodes, []))
      |> Enum.map(&normalize_entry/1)

    interval_ms =
      Keyword.get(opts, :interval_ms) || Keyword.get(env, :interval_ms, @default_interval_ms)

    # Fleet proactivity (Phase 1): a run may be woken by a
    # single event (boot trigger), via opts or the fleet's
    # app env (runtime.exs fills it from the workflow's
    # env), executed as a boot op once the audit log and
    # the continuity restore are up — the log boots after
    # the fleet in the tree, and the restore after the log.
    # Stop/lift is never a boot op (see the moduledoc).
    boot_op = Keyword.get(opts, :boot_trigger) || Keyword.get(env, :boot_trigger)

    state = %{
      entries: entries,
      interval_ms: interval_ms,
      pass_running: false,
      stopped: :unknown,
      boot_op: boot_op,
      boot_op_attempts: 0,
      boot_started_at: DateTime.utc_now() |> DateTime.to_iso8601()
    }

    if state.boot_op != nil do
      Process.send_after(self(), :boot_op, 250)
    end

    if is_integer(interval_ms) and entries != [] do
      Process.send_after(self(), :tick, interval_ms)
    end

    {:ok, state}
  end

  @impl true
  def handle_call(:run_once, _from, state) do
    {report, state} = do_pass(state)
    {:reply, report, state}
  end

  def handle_call({:raise_token_ceiling, delta, instruction_ref}, _from, state) do
    result =
      case state.entries do
        [config] ->
          case Admission.settings(config) do
            {:ok, settings} ->
              Admission.raise_token_ceiling(config, settings, delta, instruction_ref)

            :disabled ->
              {:error, :admission_disabled}
          end

        _other ->
          {:error, :ambiguous_fleet}
      end

    {:reply, result, state}
  end

  def handle_call({:check_budget, tokens}, _from, state) do
    result =
      case state.entries do
        [config] ->
          case Admission.settings(config) do
            {:ok, settings} -> Admission.check_budget(config, settings, tokens)
            :disabled -> {:error, :admission_disabled, %{known: false}}
          end

        _other ->
          {:error, :ambiguous_fleet, %{known: false}}
      end

    {:reply, result, state}
  end

  def handle_call(:resume_children, _from, state) do
    state = resolve_stopped(state)

    children =
      if state.stopped == true do
        # A lift that did not land (or a newer stop) must
        # never resurrect children under a standing stop.
        Enum.map(state.entries, fn config ->
          live = NodeSupervisor.whereis(config.node_id, :root) != nil
          %{node_id: config.node_id, halted: not live, live: live}
        end)
      else
        {_spawned, _already_live, _errors} = ensure_spawned(state.entries)

        Enum.map(state.entries, fn config ->
          live = NodeSupervisor.whereis(config.node_id, :root) != nil
          %{node_id: config.node_id, halted: not live, live: live}
        end)
      end

    {:reply, children, state}
  end

  def handle_call(:status, _from, state) do
    stopped = Intake.stopped?()

    nodes =
      Enum.map(state.entries, fn config ->
        live = NodeSupervisor.whereis(config.node_id, :root) != nil
        %{node_id: config.node_id, live: live, halted: stopped and not live}
      end)

    {:reply, %{nodes: nodes, interval_ms: state.interval_ms, pass_running: state.pass_running},
     state}
  end

  @impl true
  def handle_info(:tick, state) do
    state =
      if state.pass_running do
        state
      else
        fleet = self()

        Task.start(fn ->
          {report, _state} = do_pass(state)
          send(fleet, {:pass_done, report})
        end)

        %{state | pass_running: true}
      end

    Process.send_after(self(), :tick, state.interval_ms)
    {:noreply, state}
  end

  def handle_info({:pass_done, _report}, state) do
    {:noreply, %{state | pass_running: false}}
  end

  # The boot op (proactivity Phase 1): executed once the
  # audit log answers and — when continuity is configured
  # — this boot's restore has finished. Until then
  # it retries on a short fuse; after two minutes it
  # proceeds regardless and the record shows what it found.
  def handle_info(:boot_op, %{boot_op: nil} = state), do: {:noreply, state}

  def handle_info(:boot_op, state) do
    if boot_ready?(state) or state.boot_op_attempts >= 240 do
      state = execute_boot_op(state)
      {:noreply, %{state | boot_op: nil}}
    else
      Process.send_after(self(), :boot_op, 500)
      {:noreply, %{state | boot_op_attempts: state.boot_op_attempts + 1}}
    end
  end

  def handle_info({:cycle_done, _node_id, _result}, state) do
    # A cycle launched by a synchronous pass that already
    # timed out waiting for it: its outcome is in the
    # workload's own audit record; nothing to do here.
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # ------------------------------------------------------------------
  # The pass
  # ------------------------------------------------------------------

  defp do_pass(state) do
    case verify_audit_runtime() do
      :ok ->
        do_pass_verified(state)

      {:error, detail} ->
        # Runtime corruption (UNI-ro5k): halt every child,
        # latch the log corrupt (incident record written
        # once, later appends refused), admit/cycle/spawn
        # nothing. No silent continue on a broken chain.
        _ = Log.mark_corrupt(detail)

        halted =
          case halt_children() do
            :unavailable -> [%{node_id: "unknown", halted: false, live: true}]
            children -> children
          end

        report = %{
          spawned: [],
          already_live: [],
          spawn_errors: %{},
          cycles: %{},
          interventions: 0,
          audit_corrupt: true,
          audit_detail: %{
            reason: to_string(detail[:reason] || "unknown"),
            seq: detail[:seq]
          },
          halted: halted
        }

        {report, state}
    end
  end

  # Full chain+checkpoint verification before admission on
  # every pass. A log that is not running fails closed:
  # no admission on an unauditable fleet.
  defp verify_audit_runtime do
    case Log.dir() do
      nil ->
        {:error, %{reason: :audit_log_not_running, seq: nil, file: nil}}

      dir ->
        case Log.verify_with_checkpoint(dir) do
          {:ok, _info} -> :ok
          {:error, detail} -> {:error, detail}
        end
    end
  end

  defp do_pass_verified(state) do
    state = resolve_stopped(state)

    if state.stopped == true do
      # The global stop (§9.3): a stop halts every stream.
      # No node is cycled; the pass record still lands and
      # the continuity snapshot still carries — the stop
      # itself loses no record. Any configured child still
      # live under the standing stop (spawned before a
      # restart, or a halt that missed) is halted here:
      # the kill is per-child process state, not only
      # admission gating (UNI-67ry).
      halted =
        case halt_children() do
          :unavailable -> [%{node_id: "unknown", halted: false, live: true}]
          children -> children
        end
      beliefs_snapshot = snapshot_beliefs()

      report = %{
        spawned: [],
        already_live: [],
        spawn_errors: %{},
        cycles: %{},
        interventions: 0,
        global_stop: true,
        halted: halted
      }

      Log.record(:fleet_pass, %{
        spawned: [],
        already_live: [],
        cycles_ok: 0,
        cycles_error: 0,
        interventions: 0,
        beliefs_snapshot: beliefs_snapshot,
        global_stop: true,
        halted: halted
      })

      {report, state}
    else
      do_live_pass(state)
    end
  end

  defp do_live_pass(state) do
    initialize_named(state.entries)
    {spawned, already_live, spawn_errors} = ensure_spawned(state.entries)
    cycles = run_cycles(state.entries)
    interventions = evaluate_interventions()
    beliefs_snapshot = snapshot_beliefs()

    report = %{
      spawned: spawned,
      already_live: already_live,
      spawn_errors: spawn_errors,
      cycles: cycles,
      interventions: interventions
    }

    Log.record(:fleet_pass, %{
      spawned: spawned,
      already_live: already_live,
      cycles_ok: Enum.count(cycles, fn {_id, result} -> match?({:ok, _}, result) end),
      cycles_error: Enum.count(cycles, fn {_id, result} -> match?({:error, _}, result) end),
      interventions: interventions,
      beliefs_snapshot: beliefs_snapshot
    })

    {report, state}
  end

  # ------------------------------------------------------------------
  # Boot ops and the global stop (proactivity Phase 1)
  # ------------------------------------------------------------------

  defp boot_ready?(state) do
    Process.whereis(Log) != nil and
      (not Application.get_env(:cybernetic, :continuity_restore, false) or
         continuity_done?(state.boot_started_at))
  end

  defp continuity_done?(since) do
    # The worker flag first: a cold or already-current boot
    # restore writes no audit record, so waiting for one
    # would hold the boot op for the full retry budget. The
    # record check stays for shapes that restore without
    # the worker.
    Continuity.restore_done?() or
      Log.entries_between()
      |> Enum.any?(fn entry ->
        entry["type"] in ["belief_state_restored", "belief_state_restore_failed"] and
          entry["ts"] >= since
      end)
  end

  defp execute_boot_op(%{boot_op: trigger_spec} = state) do
    run_boot_intake(trigger_spec, state)
    state
  end

  # Intake for the one event that woke the run. Every
  # failure lands as an `unavailable` completion record
  # (§10's infrastructure class) rather than a crashed
  # fleet: the workflow is waiting on this record, and a
  # crash-restart would only re-run the same failure.
  defp run_boot_intake(trigger_spec, state) do
    initialize_named(state.entries)

    case Intake.trigger_from_event(trigger_spec.event_name, trigger_spec.payload) do
      {:ok, trigger} ->
        {:ok, disposition} = Intake.process_trigger(trigger, intake_context(state))

        Log.record(:fleet_intake_complete, %{
          trigger_id: trigger.identity,
          disposition: disposition.disposition
        })

      {:error, reason} ->
        Log.record(:fleet_intake_complete, %{
          disposition: "unavailable",
          reason: inspect(reason)
        })
    end
  rescue
    e ->
      Log.record(:fleet_intake_complete, %{
        disposition: "unavailable",
        reason: Exception.message(e)
      })
  catch
    :exit, reason ->
      Log.record(:fleet_intake_complete, %{
        disposition: "unavailable",
        reason: inspect(reason)
      })
  end

  # The intake context for this fleet's entries (see
  # `Intake.context_for/1`); every Category defaults to
  # observe.
  defp intake_context(state) do
    context = Intake.context_for(state.entries)

    # Only this boot-trigger path may supply admission, and
    # only when a node is explicitly enabled with trust
    # clients. Discovery (inside a cycle) never sees it.
    if Enum.any?(state.entries, &event_ready?/1) do
      Map.put(context, :admission, &fleet_admit/3)
    else
      context
    end
  end

  defp event_ready?(config) do
    case Admission.settings(config) do
      {:ok, settings} -> Admission.event_ready?(settings)
      :disabled -> false
    end
  end

  defp fleet_admit(config, trigger, assessment) do
    if event_ready?(config) do
      {_spawned, _live, errors} = ensure_one(config, {[], [], %{}})

      case {errors, NodeSupervisor.whereis(config.node_id, :workload)} do
        {errors, workload} when map_size(errors) == 0 and is_pid(workload) ->
          SDLC.admit_event(workload, %{trigger: trigger, assessment: assessment})

        _other ->
          Map.merge(assessment.base, %{
            disposition: "unavailable",
            filter_reason: "node_spawn_failed",
            effective_mode: "auto"
          })
      end
    else
      assessment.base
    end
  end

  # Explicit, named first initialization only (see Admission);
  # known ledgers no-op, unknown/corrupt stay unspendable.
  defp initialize_named(entries) do
    Enum.each(entries, fn config ->
      with {:ok, settings} <- Admission.settings(config),
           true <- config.node_id in settings.initialize_nodes do
        Admission.initialize(config, settings)
      end
    end)
  end

  # Stop state is derived from the audit record on every
  # pass (the log boots after the fleet, and a stop or
  # lift may be recorded by another hand between passes;
  # the record is canonical).
  defp resolve_stopped(state) do
    if Process.whereis(Log) == nil do
      state
    else
      %{state | stopped: Intake.stopped?()}
    end
  end

  # Step 5: the belief store's cross-restart carry — the
  # snapshot the next boot restores (the next run, on
  # Stage 1; the next daemon start, on Stage 2). Written
  # only in the fleet shape (`:continuity_restore` set by
  # runtime config when a fleet is configured); everywhere
  # else the pass records `:skipped` and writes nothing.
  defp snapshot_beliefs do
    if Application.get_env(:cybernetic, :continuity_restore, false) do
      Continuity.write_snapshot()
    else
      :skipped
    end
  end

  defp ensure_spawned(entries) do
    Enum.reduce(entries, {[], [], %{}}, fn config, acc ->
      ensure_one(config, acc)
    end)
  end

  defp ensure_one(config, {spawned, live, errors}) do
    node_id = config.node_id

    if NodeSupervisor.whereis(node_id, :root) != nil do
      {spawned, [node_id | live], errors}
    else
      case NodeSupervisor.spawn_node(config) do
        {:ok, _pid, ^node_id} -> {[node_id | spawned], live, errors}
        {:error, reason} -> {spawned, live, Map.put(errors, node_id, reason)}
      end
    end
  end

  defp run_cycles(entries) do
    fleet = self()
    launched = Enum.flat_map(entries, &launch_cycle(&1, fleet))
    collect_cycles(launched, %{}, System.monotonic_time(:millisecond) + @cycle_timeout_ms)
  end

  defp launch_cycle(config, fleet) do
    case NodeSupervisor.whereis(config.node_id, :workload) do
      nil ->
        []

      workload ->
        Task.start(fn ->
          send(fleet, {:cycle_done, config.node_id, safe_cycle(workload)})
        end)

        [config.node_id]
    end
  end

  defp collect_cycles([], acc, _deadline), do: acc

  defp collect_cycles(pending, acc, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      Enum.reduce(pending, acc, fn node_id, acc ->
        Map.put(acc, node_id, {:error, :timeout})
      end)
    else
      receive do
        {:cycle_done, node_id, result} ->
          collect_cycles(pending -- [node_id], Map.put(acc, node_id, result), deadline)
      after
        remaining -> collect_cycles(pending, acc, deadline)
      end
    end
  end

  defp safe_cycle(workload) do
    SDLC.run_cycle(workload)
  rescue
    e -> {:error, {:cycle_raised, Exception.message(e)}}
  catch
    :exit, reason -> {:error, {:cycle_exit, reason}}
  end

  # The pass's ladder evaluation. A tree without the
  # ladder booted (minimal test trees) evaluates nothing —
  # the same whereis discipline the settlement evaluation
  # had, kept because the Fleet must never fail a pass on
  # an absent parent organ.
  defp evaluate_interventions do
    if Process.whereis(Intervention) do
      case Intervention.evaluate() do
        {:ok, report} -> length(report.interventions)
        _other -> 0
      end
    else
      0
    end
  rescue
    _ -> 0
  catch
    :exit, _ -> 0
  end

  # ------------------------------------------------------------------
  # Entry normalization
  # ------------------------------------------------------------------

  defp normalize_entry(%Config{} = config), do: config

  defp normalize_entry(%{repo: repo} = spec) when is_binary(repo) do
    node_id = Map.get(spec, :node_id) || "sdlc/" <> (repo |> String.split("/") |> List.last())

    %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{repo}",
      s3_budgets: Map.get(spec, :s3_budgets, %{}),
      # Fleet nodes are kind-governed from the start
      # (producing-S1 build): the founding grant defaults
      # to triage only. A repo spec may grant more — the
      # producing kinds — and that grant becomes the
      # node's ChildS5 envelope at spawn; widening a LIVE
      # node's allowance afterwards is an amendment
      # (scale_child/2), never a config edit. An explicit
      # `worker_kinds` in the repo spec wins.
      worker_kinds: Map.get(spec, :worker_kinds, [:triage]),
      # The tool-acquisition allowance rides the same
      # founding grant (Track B): a repo spec carries it
      # only when the host explicitly grants it — the
      # runtime's SDLC_FLEET_TOOL_ACQUISITION_REPOS subset —
      # and every other node stays at the default ceiling.
      tool_acquisition: Map.get(spec, :tool_acquisition, false),
      target:
        %{repo: repo, credential_ref: "github-token", feed: GitHubFeed.for_repo(repo)}
        |> put_target_path(:repo_path, Map.get(spec, :repo_path))
        |> put_target_path(:evidence_dir, Map.get(spec, :evidence_dir))
        |> put_promotion_opt_in(Map.get(spec, :promotion))
        |> put_bus_opt_in()
    }
  end

  # Per-node AMQP bus (Track E): when the deployment opts
  # in (`config :cybernetic, :node_bus, enabled: true` —
  # SDLC_NODE_BUS=amqp in runtime config), fleet nodes run
  # with the bus as an additional input and their algedonic
  # escalations ride it. Without the opt-in the target is
  # byte-identical to before.
  defp put_bus_opt_in(target) do
    if Application.get_env(:cybernetic, :node_bus, [])[:enabled] == true do
      Map.put(target, :bus, :amqp)
    else
      target
    end
  end

  # The producing kinds work a local tree: a repo spec may
  # name the node's checkout (`:repo_path` — the tester and
  # coder copy it, never write it) and where gated patch +
  # evidence records land (`:evidence_dir`). Absent or
  # non-string values leave the target without the key, so
  # a triage-only node is byte-identical to before.
  # B1 slice 4: a repo spec may carry the envelope
  # promotion receipt-feed config; only a well-shaped
  # map lands in the target, anything else leaves the
  # node on the legacy human promotion path.
  defp put_promotion_opt_in(target, %{receipt_path: path, repo: repo, envelope_hash: hash} = promotion)
       when is_binary(path) and is_binary(repo) and is_binary(hash) do
    Map.put(target, :promotion, promotion)
  end

  defp put_promotion_opt_in(target, _other), do: target

  defp put_target_path(target, _key, nil), do: target

  defp put_target_path(target, key, path) when is_binary(path),
    do: Map.put(target, key, path)

  defp put_target_path(target, _key, _other), do: target
end
