defmodule Cybernetic.Intelligence.Zombie.Detector do
  @moduledoc """
  Process heartbeat monitoring and zombie detection.

  Phase 5 (Cluster 3, §3.1–3.2, as revised by WC gate G1): the
  detector watches a **narrowed starter set** — processes with a
  real second signal — in two registrant classes:

  - **Class P (progress-bearing)** — judged on heartbeat, progress,
    and memory. Members: the five AMQP consumers
    (`Cybernetic.VSM.AMQPConsumer.S1/S2/S3/S5` and
    `Cybernetic.VSM.System4.AMQPConsumer`, AMQP-enabled
    configuration only — their progress is observed from the
    `[:cybernetic, :work, :finished | :failed]` telemetry, mapped
    system atom → registered consumer name), plus any process that
    calls `report_progress/2` from its own work path.
  - **Class H (heartbeat-only)** — long-lived singletons that
    heartbeat from a tick of their own. Judged on heartbeat and
    memory only; the progress reason is disabled per-registrant
    for this class, because a healthy idle singleton is the normal
    case, not a zombie.

  There is deliberately **no Pulse process**: a heartbeat sent on
  a process's behalf is not liveness evidence for that process,
  and tick-less processes are simply not in the starter set.

  ## Node level (Phase 5 §3.3, WC gate G2 — branch 2)

  The detector also keeps the arrival bookkeeping for cluster
  heartbeats: it subscribes to the `"cluster:heartbeat"` PubSub
  topic, records each peer's last heartbeat arrival on the
  monotonic clock (`:erlang.monotonic_time(:millisecond)` —
  LamportClock is not the substrate; it counts events, it does
  not timestamp arrivals, and it does not boot in AMQP-disabled
  deployments), and marks a member of `Node.list()` whose
  arrivals fall silent past `node_timeout_ms` as `:node_suspect`
  (audit entry; cleared with `:node_recovered` when arrivals
  resume). Suspect marking is bookkeeping only — there is
  deliberately **no routing exclusion and no re-sharding**
  behind it (named non-goals of the phase).

  **Production fact, stated plainly:** as this system is
  actually configured, cluster membership is permanently empty
  on the deployment VM — the configured libcluster Gossip
  discovery never forms a cluster there (WC P1: the configured
  cluster did not form; a raw `Node.connect/1` succeeds, so the
  gap is the discovery configuration, not distribution
  itself). `Node.list()` is therefore empty in production as
  configured, and the node level sits idle until a separate
  topology ruling changes that. The bars for this level are
  proven against a two-instance in-VM simulation (heartbeats
  over the real PubSub topic, silence by stopping one
  instance's broadcasts) and say so.

  ## Detection bounds (starter settings)

  The progress horizon is its own config (`progress_timeout_ms`,
  starter 20 s), decoupled from the heartbeat timeout — it is not
  the hardcoded 2× the pre-Phase-5 code used. At starter settings
  (heartbeat timeout 20 s, check interval 5 s, progress timeout
  20 s) the worst cases are: `:no_heartbeat` ≈25 s,
  `:no_progress` ≈25 s, `:memory_bloat` ≈5 s — all inside Issue
  #16's <30 s bound, and the claim is scoped to the starter set.
  The progress reason **arms only after the detector has observed
  at least one progress event** for a registrant since
  registration; silence from a process that has never had work is
  not evidence.

  ## Shadow posture (D2)

  Detection is born in shadow, per the Phase 2/3 discipline: on
  every transition into `:zombie` the detector records a
  `:zombie_verdict` audit entry (name, reason, ages, memory
  ratio) and emits telemetry. **Nothing acts on a verdict** — no
  automatic restart, drain, or intervention is wired. The
  promotion path is designed and named —
  `Cybernetic.VSM.System3.ControlSupervisor.intervene({:process, pid}, :restart_component, "zombie: <reason>")`,
  whose `{:process, pid}` form restarts only *supervised* targets
  (`Process.exit(pid, :restart)` semantics) — but connecting it
  is a later ruling on the shadow record, and Issue #16's <1%
  false-positive rate is not claimed by this phase.

  Registration is **best-effort self-registration**: a registrant
  calls `register_self/1` from its own `init`; the call never
  crashes the registrant when the detector is absent or
  restarting (including the minimal test tree, which boots no
  detector).

  ## Usage

      # Register a process for monitoring
      :ok = Detector.register(self(), %{name: "worker_1", timeout_ms: 60_000})

      # Best-effort self-registration from a registrant's init
      :ok = Detector.register_self(%{name: "worker_1", class: :heartbeat})

      # Send periodic heartbeats
      :ok = Detector.heartbeat(self())

      # Report progress (resets hung detection, arms the reason)
      :ok = Detector.report_progress(self(), %{items_processed: 100})

      # Check for zombies
      zombies = Detector.list_zombies()
  """
  use GenServer

  require Logger

  alias Cybernetic.VSM.AMQPConsumer
  alias Cybernetic.VSM.System4.AMQPConsumer, as: System4Consumer

  @type process_id :: pid() | {atom(), node()}
  @type process_state :: :healthy | :warning | :zombie | :dead
  @type registrant_class :: :progress | :heartbeat
  @type verdict_reason :: :no_heartbeat | :no_progress | :memory_bloat

  @type restart_spec :: {module(), atom(), list()} | nil

  @type monitored_process :: %{
          pid: process_id(),
          name: String.t(),
          ref: reference(),
          class: registrant_class(),
          system: atom() | nil,
          timeout_ms: pos_integer(),
          progress_timeout_ms: pos_integer() | nil,
          progress_armed: boolean(),
          last_heartbeat: DateTime.t(),
          last_progress: DateTime.t(),
          progress_data: map(),
          state: process_state(),
          memory_baseline: non_neg_integer(),
          restart_mfa: restart_spec(),
          registered_at: DateTime.t()
        }

  @default_timeout_ms 60_000
  @default_check_interval_ms 10_000
  # 5x baseline = zombie
  @memory_growth_threshold 5.0

  # MFA whitelist for restart security - only allow calls to known safe modules
  # Configure via Application.put_env(:cybernetic, :zombie_restart_whitelist, [MyModule])
  @default_mfa_whitelist [
    Supervisor,
    DynamicSupervisor,
    GenServer,
    Task.Supervisor,
    Registry
  ]

  @telemetry [:cybernetic, :intelligence, :zombie]

  # The Class P consumer mapping (Phase 5 §3.1, P4): work telemetry
  # carries a system atom and nothing else, so progress can be
  # attributed to exactly the five registered AMQP consumers.
  @consumer_systems %{
    system1: AMQPConsumer.S1,
    system2: AMQPConsumer.S2,
    system3: AMQPConsumer.S3,
    system4: System4Consumer,
    system5: AMQPConsumer.S5
  }

  @work_events [[:cybernetic, :work, :finished], [:cybernetic, :work, :failed]]

  # Client API

  @doc "Start the zombie detector"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "The Class P mapping: work-telemetry system atom → registered consumer name."
  @spec consumer_systems() :: %{atom() => module()}
  def consumer_systems, do: @consumer_systems

  @doc "Registered consumer name for a work-telemetry system atom, or nil."
  @spec consumer_name_for_system(atom()) :: module() | nil
  def consumer_name_for_system(system), do: Map.get(@consumer_systems, system)

  @doc """
  Best-effort self-registration from a registrant's own `init`.

  Never crashes the caller: an absent or restarting detector
  (including the minimal test tree, which boots none) makes this
  a no-op returning `:ok`. A missed registration is the
  registrant's to retry on its next tick.
  """
  @spec register_self(map()) :: :ok
  def register_self(config) do
    if Process.whereis(__MODULE__) do
      try do
        register(self(), config)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  @doc "Register a process for monitoring"
  @spec register(process_id(), map(), keyword()) ::
          {:ok, reference()} | {:error, :process_not_alive}
  def register(pid, config \\ %{}, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:register, pid, config})
  end

  @doc "Unregister a process"
  @spec unregister(process_id(), keyword()) :: :ok
  def unregister(pid, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:unregister, pid})
  end

  @doc "Send a heartbeat from a monitored process"
  @spec heartbeat(process_id(), keyword()) :: :ok
  def heartbeat(pid, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.cast(server, {:heartbeat, pid})
  end

  @doc """
  Best-effort heartbeat from the caller's own loop (a tick
  handler). A no-op when no detector is running, so registrants
  can call it unconditionally from their ticks.
  """
  @spec heartbeat_self() :: :ok
  def heartbeat_self do
    if Process.whereis(__MODULE__), do: heartbeat(self())
    :ok
  end

  @doc "Report progress (resets hung detection timer and arms the progress reason)"
  @spec report_progress(process_id(), map(), keyword()) :: :ok
  def report_progress(pid, progress_data, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.cast(server, {:progress, pid, progress_data})
  end

  @doc "List all zombie processes"
  @spec list_zombies(keyword()) :: [monitored_process()]
  def list_zombies(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :list_zombies)
  end

  @doc "List all monitored processes"
  @spec list_all(keyword()) :: [monitored_process()]
  def list_all(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :list_all)
  end

  @doc "Get status of a specific process"
  @spec get_status(process_id(), keyword()) :: {:ok, monitored_process()} | {:error, :not_found}
  def get_status(pid, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:get_status, pid})
  end

  @doc "Force restart a zombie process (if restart_fn provided)"
  @spec restart_zombie(process_id(), keyword()) :: :ok | {:error, term()}
  def restart_zombie(pid, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, {:restart_zombie, pid})
  end

  @doc "Nodes currently marked suspect by the node level."
  @spec node_suspects(GenServer.server()) :: [node()]
  def node_suspects(server \\ __MODULE__) do
    GenServer.call(server, :node_suspects)
  end

  @doc "Last recorded heartbeat arrival (monotonic ms) per node."
  @spec node_arrivals(GenServer.server()) :: %{node() => integer()}
  def node_arrivals(server \\ __MODULE__) do
    GenServer.call(server, :node_arrivals)
  end

  @doc """
  Simulation seam (bars are simulation-scoped, §3.3): replace
  the membership view (`Node.list()`) the suspect evaluation
  runs against. Pass `nil` to return to the real membership.
  """
  @spec simulate_membership(GenServer.server(), [node()] | nil) :: :ok
  def simulate_membership(server, nodes) do
    GenServer.call(server, {:simulate_membership, nodes})
  end

  @doc "Get statistics"
  @spec stats(keyword()) :: map()
  def stats(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    GenServer.call(server, :stats)
  end

  @doc """
  Telemetry handler for the Class P work events. Attached by the
  detector at init with its own pid; forwards the system atom to
  the detector, which attributes progress to the registered
  consumer for that system.
  """
  @spec handle_work_event([atom()], map(), map(), map()) :: :ok
  def handle_work_event(_event, _measurements, %{system: system}, %{detector: pid}) do
    if Process.alive?(pid), do: send(pid, {:work_progress, system})
    :ok
  end

  def handle_work_event(_event, _measurements, _meta, _config), do: :ok

  # Server Callbacks

  @impl true
  def init(opts) do
    Logger.info("Zombie Detector starting")

    node_heartbeat = Keyword.get(opts, :node_heartbeat, false)

    if node_heartbeat do
      Phoenix.PubSub.subscribe(Cybernetic.PubSub, "cluster:heartbeat")
      Process.send_after(self(), :node_heartbeat_tick, 250)
    end

    state = %{
      processes: %{},
      check_interval: Keyword.get(opts, :check_interval_ms, @default_check_interval_ms),
      default_timeout: Keyword.get(opts, :default_timeout_ms, @default_timeout_ms),
      progress_timeout: Keyword.get(opts, :progress_timeout_ms),
      # Optional callback
      on_zombie: Keyword.get(opts, :on_zombie, nil),
      stats: %{
        zombies_detected: 0,
        processes_restarted: 0,
        heartbeats_received: 0
      },
      # Phase 5 §3.3 node level: arrival bookkeeping on the
      # monotonic clock; identity used in heartbeat payloads
      # (Node.self() in production; simulated names in the
      # two-instance bars).
      node_heartbeat: node_heartbeat,
      node_name: Keyword.get(opts, :node_name, Node.self()),
      node_timeout_ms: Keyword.get(opts, :node_timeout_ms, @default_timeout_ms),
      node_heartbeat_interval_ms: Keyword.get(opts, :node_heartbeat_interval_ms, 5_000),
      node_arrivals: %{},
      node_suspects: MapSet.new(),
      membership_override: nil,
      node_started_at: System.monotonic_time(:millisecond)
    }

    attach_work_handlers()

    schedule_check(state.check_interval)

    {:ok, state}
  end

  @impl true
  def terminate(_reason, _state) do
    :telemetry.detach(work_handler_id())
    :ok
  end

  @impl true
  def handle_call({:register, pid, config}, _from, state) do
    # Verify process is alive before monitoring
    if not Process.alive?(pid) do
      {:reply, {:error, :process_not_alive}, state}
    else
      now = DateTime.utc_now()

      # Monitor the process for DOWN messages
      ref = Process.monitor(pid)

      # Get initial memory
      memory_baseline = get_process_memory(pid)

      # Convert restart_fn to MFA if provided as function (with warning)
      restart_mfa =
        normalize_restart_spec(Map.get(config, :restart_mfa) || Map.get(config, :restart_fn))

      process = %{
        pid: pid,
        name: Map.get(config, :name, inspect(pid)),
        ref: ref,
        class: Map.get(config, :class, :progress),
        system: Map.get(config, :system),
        timeout_ms: Map.get(config, :timeout_ms, state.default_timeout),
        progress_timeout_ms: Map.get(config, :progress_timeout_ms),
        progress_armed: false,
        last_heartbeat: now,
        last_progress: now,
        progress_data: %{},
        state: :healthy,
        memory_baseline: memory_baseline,
        restart_mfa: restart_mfa,
        registered_at: now
      }

      new_processes = Map.put(state.processes, pid, process)

      Logger.debug("Registered process for zombie monitoring",
        pid: inspect(pid),
        name: process.name
      )

      emit_telemetry(:process_registered, %{pid: inspect(pid), name: process.name})

      {:reply, {:ok, ref}, %{state | processes: new_processes}}
    end
  end

  @impl true
  def handle_call({:unregister, pid}, _from, state) do
    case Map.get(state.processes, pid) do
      nil ->
        {:reply, :ok, state}

      process ->
        Process.demonitor(process.ref, [:flush])
        new_processes = Map.delete(state.processes, pid)
        {:reply, :ok, %{state | processes: new_processes}}
    end
  end

  @impl true
  def handle_call(:list_zombies, _from, state) do
    zombies =
      state.processes
      |> Map.values()
      |> Enum.filter(&(&1.state == :zombie))

    {:reply, zombies, state}
  end

  @impl true
  def handle_call(:list_all, _from, state) do
    processes = Map.values(state.processes)
    {:reply, processes, state}
  end

  @impl true
  def handle_call({:get_status, pid}, _from, state) do
    case Map.get(state.processes, pid) do
      nil -> {:reply, {:error, :not_found}, state}
      process -> {:reply, {:ok, process}, state}
    end
  end

  @impl true
  def handle_call({:restart_zombie, pid}, _from, state) do
    case Map.get(state.processes, pid) do
      nil ->
        {:reply, {:error, :not_found}, state}

      %{state: :zombie, restart_mfa: {mod, fun, args}} = process ->
        # Validate MFA against whitelist before executing
        if mfa_whitelisted?(mod) do
          Logger.warning("Restarting zombie process", pid: inspect(pid), name: process.name)

          try do
            apply(mod, fun, args)

            new_stats = Map.update!(state.stats, :processes_restarted, &(&1 + 1))
            new_processes = Map.delete(state.processes, pid)

            emit_telemetry(:zombie_restarted, %{pid: inspect(pid), name: process.name})

            {:reply, :ok, %{state | processes: new_processes, stats: new_stats}}
          rescue
            e ->
              {:reply, {:error, Exception.message(e)}, state}
          end
        else
          Logger.warning("Rejected restart: module not whitelisted",
            pid: inspect(pid),
            module: mod,
            whitelist: mfa_whitelist()
          )

          {:reply, {:error, :module_not_whitelisted}, state}
        end

      %{state: :zombie} ->
        {:reply, {:error, :no_restart_mfa}, state}

      _ ->
        {:reply, {:error, :not_zombie}, state}
    end
  end

  @impl true
  def handle_call(:node_suspects, _from, state) do
    {:reply, MapSet.to_list(state.node_suspects), state}
  end

  def handle_call(:node_arrivals, _from, state) do
    {:reply, state.node_arrivals, state}
  end

  def handle_call({:simulate_membership, nodes}, _from, state) do
    {:reply, :ok, %{state | membership_override: nodes}}
  end

  def handle_call(:stats, _from, state) do
    stats =
      state.stats
      |> Map.put(:monitored_count, map_size(state.processes))
      |> Map.put(:healthy_count, count_by_state(state.processes, :healthy))
      |> Map.put(:warning_count, count_by_state(state.processes, :warning))
      |> Map.put(:zombie_count, count_by_state(state.processes, :zombie))

    {:reply, stats, state}
  end

  @impl true
  def handle_cast({:heartbeat, pid}, state) do
    new_state =
      case Map.get(state.processes, pid) do
        nil ->
          state

        process ->
          now = DateTime.utc_now()

          updated = %{
            process
            | last_heartbeat: now,
              state: if(process.state == :zombie, do: :healthy, else: process.state)
          }

          new_processes = Map.put(state.processes, pid, updated)
          new_stats = Map.update!(state.stats, :heartbeats_received, &(&1 + 1))

          %{state | processes: new_processes, stats: new_stats}
      end

    {:noreply, new_state}
  end

  @impl true
  def handle_cast({:progress, pid, progress_data}, state) do
    new_state =
      case Map.get(state.processes, pid) do
        nil ->
          state

        process ->
          updated = mark_progress(process, progress_data)
          new_processes = Map.put(state.processes, pid, updated)
          %{state | processes: new_processes}
      end

    {:noreply, new_state}
  end

  @impl true
  def handle_info({:work_progress, system}, state) do
    # Class P consumer progress, attributed by system atom. The
    # registrant for a system is the process that registered with
    # that :system (the consumers register from their own init).
    new_state =
      case Enum.find(state.processes, fn {_pid, p} -> p.system == system end) do
        nil ->
          state

        {pid, process} ->
          updated = mark_progress(process, %{})
          %{state | processes: Map.put(state.processes, pid, updated)}
      end

    {:noreply, new_state}
  end

  @impl true
  def handle_info({:node_heartbeat, from_node, _wall_ms}, state)
      when from_node == state.node_name do
    # Own broadcast heard back over the topic — not a peer.
    {:noreply, state}
  end

  def handle_info({:node_heartbeat, from_node, _wall_ms}, state) do
    now = :erlang.monotonic_time(:millisecond)
    state = %{state | node_arrivals: Map.put(state.node_arrivals, from_node, now)}

    state =
      if MapSet.member?(state.node_suspects, from_node) do
        Logger.info("Node #{inspect(from_node)} heartbeat resumed — suspect cleared")
        record_node_audit(:node_recovered, from_node, now, state)
        %{state | node_suspects: MapSet.delete(state.node_suspects, from_node)}
      else
        state
      end

    {:noreply, state}
  end

  def handle_info(:node_heartbeat_tick, state) do
    Phoenix.PubSub.broadcast(
      Cybernetic.PubSub,
      "cluster:heartbeat",
      {:node_heartbeat, state.node_name, System.system_time(:millisecond)}
    )

    state = evaluate_node_suspects(state)
    Process.send_after(self(), :node_heartbeat_tick, state.node_heartbeat_interval_ms)
    {:noreply, state}
  end

  @impl true
  def handle_info(:check_processes, state) do
    now = DateTime.utc_now()

    {new_processes, zombies_found} =
      Enum.reduce(state.processes, {%{}, 0}, fn {pid, process}, {acc, count} ->
        {updated_process, is_new_zombie} = check_process_health(process, now, state)

        {Map.put(acc, pid, updated_process), count + if(is_new_zombie, do: 1, else: 0)}
      end)

    # Execute zombie callback if configured
    if zombies_found > 0 and is_function(state.on_zombie) do
      zombies = Enum.filter(new_processes, fn {_pid, p} -> p.state == :zombie end)

      Enum.each(zombies, fn {pid, process} ->
        state.on_zombie.(pid, process)
      end)
    end

    new_stats =
      if zombies_found > 0 do
        Map.update!(state.stats, :zombies_detected, &(&1 + zombies_found))
      else
        state.stats
      end

    schedule_check(state.check_interval)

    {:noreply, %{state | processes: new_processes, stats: new_stats}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, reason}, state) do
    case find_by_ref(state.processes, ref) do
      nil ->
        {:noreply, state}

      {_pid, process} ->
        Logger.info("Monitored process died",
          pid: inspect(pid),
          name: process.name,
          reason: inspect(reason)
        )

        emit_telemetry(:process_died, %{
          pid: inspect(pid),
          name: process.name,
          reason: inspect(reason)
        })

        new_processes = Map.delete(state.processes, pid)
        {:noreply, %{state | processes: new_processes}}
    end
  end

  # Private Functions

  defp mark_progress(process, progress_data) do
    %{
      process
      | last_progress: DateTime.utc_now(),
        progress_data: Map.merge(process.progress_data, progress_data),
        progress_armed: true,
        state: :healthy
    }
  end

  # The effective progress horizon for a registrant: its own
  # config, else the detector's decoupled progress_timeout_ms,
  # else (ad-hoc registrations) the legacy 2x heartbeat timeout.
  @spec progress_timeout_for(monitored_process(), map()) :: pos_integer()
  defp progress_timeout_for(process, state) do
    process.progress_timeout_ms || state.progress_timeout || process.timeout_ms * 2
  end

  @spec check_process_health(monitored_process(), DateTime.t(), map()) ::
          {monitored_process(), boolean()}
  defp check_process_health(process, now, state) do
    heartbeat_age_ms = DateTime.diff(now, process.last_heartbeat, :millisecond)
    progress_age_ms = DateTime.diff(now, process.last_progress, :millisecond)
    current_memory = get_process_memory(process.pid)

    memory_ratio =
      if process.memory_baseline > 0 do
        current_memory / process.memory_baseline
      else
        1.0
      end

    verdict = %{
      heartbeat_age_ms: heartbeat_age_ms,
      progress_age_ms: progress_age_ms,
      memory_ratio: memory_ratio
    }

    cond do
      # Process is dead
      not Process.alive?(process.pid) ->
        {%{process | state: :dead}, false}

      # No heartbeat for too long = zombie
      heartbeat_age_ms > process.timeout_ms ->
        mark_zombie(process, :no_heartbeat, verdict)

      # No progress for too long = zombie. Class P only, and only
      # once the reason has armed (a first progress event observed
      # since registration); Class H registrants are never judged
      # on progress — healthy idleness is not a zombie.
      process.class == :progress and process.progress_armed and
          progress_age_ms > progress_timeout_for(process, state) ->
        mark_zombie(process, :no_progress, verdict)

      # Memory bloat = zombie
      memory_ratio > @memory_growth_threshold ->
        mark_zombie(process, :memory_bloat, verdict)

      # Warning threshold (50% of timeout)
      heartbeat_age_ms > process.timeout_ms * 0.5 ->
        {%{process | state: :warning}, false}

      # Healthy
      true ->
        {%{process | state: :healthy}, false}
    end
  end

  # On the transition into :zombie: telemetry + the shadow
  # verdict's audit entry (Phase 5 §3.2). Nothing acts on it.
  @spec mark_zombie(monitored_process(), verdict_reason(), map()) ::
          {monitored_process(), boolean()}
  defp mark_zombie(process, reason, verdict) do
    is_new = process.state != :zombie

    if is_new do
      Logger.warning("Zombie detected: #{reason}",
        pid: inspect(process.pid),
        name: process.name,
        heartbeat_age_ms: verdict.heartbeat_age_ms,
        progress_age_ms: verdict.progress_age_ms,
        memory_ratio: verdict.memory_ratio
      )

      emit_telemetry(:zombie_detected, %{
        pid: inspect(process.pid),
        name: process.name,
        reason: reason
      })

      Cybernetic.Audit.Log.record(:zombie_verdict, %{
        name: process.name,
        pid_inspect: inspect(process.pid),
        reason: reason,
        heartbeat_age_ms: verdict.heartbeat_age_ms,
        progress_age_ms: verdict.progress_age_ms,
        memory_ratio: verdict.memory_ratio
      })
    end

    {%{process | state: :zombie}, is_new}
  end

  @spec get_process_memory(process_id()) :: non_neg_integer()
  defp get_process_memory(pid) when is_pid(pid) do
    case Process.info(pid, :memory) do
      {:memory, bytes} -> bytes
      nil -> 0
    end
  end

  defp get_process_memory(_), do: 0

  @spec find_by_ref(map(), reference()) :: {pid(), monitored_process()} | nil
  defp find_by_ref(processes, ref) do
    Enum.find(processes, fn {_pid, process} -> process.ref == ref end)
  end

  @spec count_by_state(map(), process_state()) :: non_neg_integer()
  defp count_by_state(processes, state) do
    Enum.count(processes, fn {_pid, p} -> p.state == state end)
  end

  # A member is suspect when its arrivals (or, before the
  # first arrival, this detector's own start) are older than
  # node_timeout_ms. Members that leave the membership view
  # are forgotten silently — no verdict either way.
  @spec evaluate_node_suspects(map()) :: map()
  defp evaluate_node_suspects(state) do
    now = :erlang.monotonic_time(:millisecond)
    members = state.membership_override || Node.list()
    member_set = MapSet.new(members)

    arrivals = Map.take(state.node_arrivals, members)
    suspects = MapSet.intersection(state.node_suspects, member_set)

    suspects =
      Enum.reduce(members, suspects, fn node, acc ->
        last = Map.get(arrivals, node, state.node_started_at)

        if now - last > state.node_timeout_ms and not MapSet.member?(acc, node) do
          Logger.warning("Node #{inspect(node)} silent — marked suspect")
          record_node_audit(:node_suspect, node, now, state)
          MapSet.put(acc, node)
        else
          acc
        end
      end)

    %{state | node_arrivals: arrivals, node_suspects: suspects}
  end

  @spec record_node_audit(:node_suspect | :node_recovered, node(), integer(), map()) :: :ok
  defp record_node_audit(type, node, now, state) do
    last = Map.get(state.node_arrivals, node)

    Cybernetic.Audit.Log.record(type, %{
      node: to_string(node),
      last_arrival_age_ms: if(last, do: now - last, else: nil),
      node_timeout_ms: state.node_timeout_ms
    })

    :ok
  end

  defp schedule_check(interval) do
    Process.send_after(self(), :check_processes, interval)
  end

  defp work_handler_id, do: {__MODULE__, self()}

  defp attach_work_handlers do
    :telemetry.attach_many(
      work_handler_id(),
      @work_events,
      &__MODULE__.handle_work_event/4,
      %{detector: self()}
    )
  rescue
    ArgumentError -> :ok
  end

  @spec normalize_restart_spec(term()) :: restart_spec()
  defp normalize_restart_spec(nil), do: nil

  defp normalize_restart_spec({m, f, a}) when is_atom(m) and is_atom(f) and is_list(a),
    do: {m, f, a}

  defp normalize_restart_spec(fun) when is_function(fun, 0) do
    Logger.warning(
      "restart_fn as anonymous function is deprecated, use restart_mfa: {Mod, :fun, []} instead"
    )

    # Wrap function in a module call - but warn that this won't work across nodes
    nil
  end

  defp normalize_restart_spec(_), do: nil

  # MFA whitelist security helpers
  @spec mfa_whitelist() :: [module()]
  defp mfa_whitelist do
    Application.get_env(:cybernetic, :zombie_restart_whitelist, @default_mfa_whitelist)
  end

  @spec mfa_whitelisted?(module()) :: boolean()
  defp mfa_whitelisted?(mod) when is_atom(mod) do
    mod in mfa_whitelist()
  end

  @spec emit_telemetry(atom(), map()) :: :ok
  defp emit_telemetry(event, metadata) do
    :telemetry.execute(@telemetry ++ [event], %{count: 1}, metadata)
  end
end
