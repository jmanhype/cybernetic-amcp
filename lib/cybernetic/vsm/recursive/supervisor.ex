defmodule Cybernetic.VSM.Recursive.Supervisor do
  @moduledoc """
  Recursive VSM — spawns and manages child VSM instances at
  depth 1 (Phase 5 §5; structural, not a roadmap item: a child
  exposes no spawn API of its own).

  Phase 5 repair record: as found, `spawn_child/2` could never
  succeed — it passed the string child_id as a Supervisor
  `name:` (WC probe P3: `{:error, {:bad_return_value, ...}}`
  naming the invalid name). Children are now named through a
  dedicated `Cybernetic.VSM.Recursive.Registry` (started beside
  the DynamicSupervisor under this plain Supervisor) via
  `{:via, Registry, {registry, {child_id, role}}}` tuples; no
  atoms are minted from child ids.

  ## What is actually enforced / measured / absent

  - **Workers — enforced.** Each child's MiniS1 Task.Supervisor
    carries `max_children: quotas.workers`; the platform
    refuses work beyond it.
  - **Memory — enforced, on the child's own subtree.** The
    ResourceGovernor measures the child's process subtree
    (never `:erlang.memory(:total)` — the pre-Phase-5 governor
    compared the whole VM against a child's quota, a self-kill
    aimed at the wrong quantity) and counts CONSECUTIVE
    violations; on the 4th consecutive violation it records
    `:child_terminated` in the audit log and terminates the
    child. Every violation is recorded as `:quota_violation`.
  - **Rate — measured at a real seam.** MiniS2's `submit/2` is
    a sliding-window (1 s) counter; submissions beyond
    `quotas.rate_limit` in the window are refused with
    `{:error, :rate_limited}`. Callers that never call
    `submit/2` are not governed — the seam is the contract.
  - **CPU share — absent, by ruling.** `cpu_share` was struck
    in Phase 5: it was validated, stored, and never enforced
    or measured by anything. There is no CPU quota.
  - **Metrics — real or absent.** `get_child_metrics/1` reads
    the governor's own state (last subtree measurement,
    violation count), the MiniS2 window count, the
    Task.Supervisor's active count, and child uptime. The
    pre-Phase-5 random-number metrics are gone.
  """
  use Supervisor
  require Logger

  # The dedicated registry's name (an atom, not a module —
  # Elixir's built-in Registry runs under it).
  @registry_name Cybernetic.VSM.Recursive.Registry

  @default_quotas %{
    workers: 10,
    # msg/sec
    rate_limit: 100,
    memory_mb: 256
  }

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    # Track all child VSMs in ETS for quota enforcement. The
    # tables stay here, in the DynamicSupervisor-hosting
    # supervisor's init (Phase 5 §5.1: the pre-dissolution
    # StateKeeper justification — a claimed second ETS crash on
    # restart — was refuted by execution in the WC pass; the
    # tables die with their owner and are recreated here).
    :ets.new(:vsm_children, [:set, :public, :named_table])
    :ets.new(:vsm_quotas, [:set, :public, :named_table])

    children = [
      {Elixir.Registry, keys: :unique, name: @registry_name},
      {DynamicSupervisor, strategy: :one_for_one, name: Cybernetic.VSM.Recursive.DynamicSup}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  The via tuple naming a process of a child VSM:
  `{:via, Registry, {registry, {child_id, role}}}` where role
  is `:root | :governor | :s1 | :s2 | :s3 | :s4 | :s5 | :task_sup`.
  """
  @spec via(String.t(), atom()) :: {:via, module(), {module(), {String.t(), atom()}}}
  def via(child_id, role) do
    {:via, Elixir.Registry, {@registry_name, {child_id, role}}}
  end

  @doc "The pid registered for a child VSM role, or nil."
  @spec whereis(String.t(), atom()) :: pid() | nil
  def whereis(child_id, role) do
    case Elixir.Registry.lookup(@registry_name, {child_id, role}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc """
  Spawn a child VSM with specified quotas and configuration.

  ## Options (in `spec`)
    * `:purpose` - Operational purpose (e.g., "edge_processing")
    * `:policies` - Initial S5 policies to inherit
    * `:governor_check_interval_ms` - Governor measurement
      cadence (default 5_000; a test seam)

  `limits` merges over the default quotas
  (`workers`, `rate_limit`, `memory_mb`; see the moduledoc
  for what is enforced, measured, and absent).

  Returns `{:ok, pid, child_id}`.
  """
  def spawn_child(spec, limits \\ %{}) do
    child_id = generate_child_id()
    quotas = Map.merge(@default_quotas, limits)

    case validate_quotas(quotas) do
      :ok ->
        child_spec = build_child_spec(child_id, spec, quotas)

        case DynamicSupervisor.start_child(
               Cybernetic.VSM.Recursive.DynamicSup,
               child_spec
             ) do
          {:ok, pid} ->
            register_child(child_id, pid, quotas, spec)

            :telemetry.execute(
              [:cybernetic, :vsm, :recursive, :spawned],
              %{count: 1},
              %{child_id: child_id, purpose: Map.get(spec, :purpose, "unknown")}
            )

            Logger.info("Spawned child VSM #{child_id} with quotas: #{inspect(quotas)}")
            {:ok, pid, child_id}

          {:error, reason} = error ->
            Logger.error("Failed to spawn child VSM: #{inspect(reason)}")
            error
        end

      {:error, reason} = error ->
        Logger.warning("Quota validation failed: #{inspect(reason)}")
        error
    end
  end

  @doc """
  Terminate a child VSM and reclaim its resources.
  """
  def kill_child(child_id) do
    case :ets.lookup(:vsm_children, child_id) do
      [{^child_id, pid, _quotas, _spec}] ->
        DynamicSupervisor.terminate_child(Cybernetic.VSM.Recursive.DynamicSup, pid)

        :ets.delete(:vsm_children, child_id)
        :ets.delete(:vsm_quotas, child_id)

        :telemetry.execute(
          [:cybernetic, :vsm, :recursive, :terminated],
          %{count: 1},
          %{child_id: child_id}
        )

        Logger.info("Terminated child VSM #{child_id}")
        :ok

      [] ->
        {:error, :not_found}
    end
  end

  @doc """
  Scale a child VSM by adjusting its quotas.
  """
  def scale_child(child_id, new_quotas) do
    case :ets.lookup(:vsm_children, child_id) do
      [{^child_id, _pid, old_quotas, _spec}] ->
        merged_quotas = Map.merge(old_quotas, new_quotas)

        case validate_quotas(merged_quotas) do
          :ok ->
            :ets.update_element(:vsm_children, child_id, {3, merged_quotas})
            :ets.insert(:vsm_quotas, {child_id, merged_quotas})

            case whereis(child_id, :governor) do
              nil -> :ok
              governor -> send(governor, {:quota_update, merged_quotas})
            end

            :telemetry.execute(
              [:cybernetic, :vsm, :recursive, :scaled],
              %{count: 1},
              %{child_id: child_id, old_quotas: old_quotas, new_quotas: merged_quotas}
            )

            Logger.info(
              "Scaled child VSM #{child_id}: #{inspect(old_quotas)} -> #{inspect(merged_quotas)}"
            )

            :ok

          error ->
            error
        end

      [] ->
        {:error, :not_found}
    end
  end

  @doc """
  List all active child VSMs with their quotas and metrics.
  """
  def list_children do
    :ets.tab2list(:vsm_children)
    |> Enum.map(fn {id, pid, quotas, spec} ->
      %{
        id: id,
        pid: pid,
        alive: Process.alive?(pid),
        quotas: quotas,
        purpose: Map.get(spec, :purpose, "unknown"),
        metrics: get_child_metrics(id)
      }
    end)
  end

  @doc """
  Real metrics for a child VSM, read from the governor's own
  state and the child's live processes: last measured subtree
  memory, consecutive violation count, MiniS2 submissions in
  the current 1 s window, Task.Supervisor active count, and
  uptime. Fields are nil when the child (or the measured
  process) is gone.
  """
  def get_child_metrics(child_id) do
    governor_state =
      case whereis(child_id, :governor) do
        nil ->
          nil

        governor ->
          try do
            Cybernetic.VSM.Recursive.ResourceGovernor.metrics(governor)
          catch
            :exit, _ -> nil
          end
      end

    %{
      memory_used_mb: governor_state && governor_state.memory_mb,
      quota_violations: governor_state && governor_state.violations,
      submissions_in_window:
        case whereis(child_id, :s2) do
          nil ->
            nil

          s2 ->
            try do
              Cybernetic.VSM.Recursive.MiniS2.window_count(s2)
            catch
              :exit, _ -> nil
            end
        end,
      workers_active:
        case whereis(child_id, :task_sup) do
          nil -> nil
          task_sup -> Supervisor.count_children(task_sup).active
        end,
      uptime_seconds:
        governor_state &&
          div(System.monotonic_time(:millisecond) - governor_state.started_at_ms, 1000)
    }
  end

  # Private functions

  defp generate_child_id do
    "vsm_child_#{:erlang.unique_integer([:positive])}"
  end

  defp validate_quotas(quotas) do
    total_children = :ets.info(:vsm_children, :size)

    cond do
      quotas.workers > 100 ->
        {:error, :workers_exceed_limit}

      quotas.memory_mb > 2048 ->
        {:error, :memory_exceed_limit}

      total_children >= 10 ->
        {:error, :max_children_reached}

      true ->
        :ok
    end
  end

  defp build_child_spec(child_id, spec, quotas) do
    %{
      id: child_id,
      start:
        {Cybernetic.VSM.Recursive.ChildVSM, :start_link,
         [
           [
             name: via(child_id, :root),
             child_id: child_id,
             quotas: quotas,
             parent: self(),
             spec: spec,
             governor_check_interval_ms: Map.get(spec, :governor_check_interval_ms, 5_000)
           ]
         ]},
      restart: :temporary,
      type: :supervisor
    }
  end

  defp register_child(child_id, pid, quotas, spec) do
    :ets.insert(:vsm_children, {child_id, pid, quotas, spec})
    :ets.insert(:vsm_quotas, {child_id, quotas})
  end
end

defmodule Cybernetic.VSM.Recursive.ChildVSM do
  @moduledoc """
  A child VSM instance with its own S1-S5 systems, named
  through the Recursive Registry by `{child_id, role}` via
  tuples. Operates within parent-imposed quotas. Depth 1 is
  structural: a ChildVSM exposes no spawn API.
  """
  use Supervisor
  require Logger

  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    child_id = Keyword.get(opts, :child_id)
    quotas = Keyword.get(opts, :quotas)
    spec = Keyword.get(opts, :spec, %{})

    Logger.info("Initializing child VSM #{child_id} with quotas: #{inspect(quotas)}")

    # Create isolated AMQP namespace for this child
    amqp_namespace = "vsm.#{child_id}"

    children = [
      # Resource governor enforces quotas on this child's own
      # subtree (rooted here — self() is the ChildVSM pid).
      {Cybernetic.VSM.Recursive.ResourceGovernor,
       name: Recursive.via(child_id, :governor),
       quotas: quotas,
       child_id: child_id,
       root_pid: self(),
       check_interval_ms: Keyword.get(opts, :governor_check_interval_ms, 5_000)},

      # Mini S1 - Operational (worker quota enforced by the
      # Task.Supervisor's max_children)
      {Cybernetic.VSM.Recursive.MiniS1,
       name: Recursive.via(child_id, :s1),
       child_id: child_id,
       max_workers: quotas.workers,
       namespace: amqp_namespace},

      # Mini S2 - Coordinator (rate measured at its submit seam)
      {Cybernetic.VSM.Recursive.MiniS2,
       name: Recursive.via(child_id, :s2),
       rate_limit: quotas.rate_limit,
       namespace: amqp_namespace},

      # Mini S3 - Control
      {Cybernetic.VSM.Recursive.MiniS3,
       name: Recursive.via(child_id, :s3), namespace: amqp_namespace},

      # Mini S4 - Intelligence (labelled placeholder, see its moduledoc)
      {Cybernetic.VSM.Recursive.MiniS4,
       name: Recursive.via(child_id, :s4), namespace: amqp_namespace},

      # Mini S5 - Policy (reads the Phase 3 Pipeline at
      # evaluation time; inherits nothing at spawn)
      {Cybernetic.VSM.Recursive.MiniS5,
       name: Recursive.via(child_id, :s5),
       parent_policies: Map.get(spec, :policies, %{}),
       namespace: amqp_namespace}
    ]

    Supervisor.init(children, strategy: :one_for_all)
  end
end

defmodule Cybernetic.VSM.Recursive.ResourceGovernor do
  @moduledoc """
  Enforces the memory quota for one child VSM, measured on the
  child's own process subtree (Phase 5 §5.2).

  Each check walks the subtree rooted at the ChildVSM
  supervisor (recursing only into children a supervisor reports
  as `:supervisor` type) and sums `Process.info(pid, :memory)`.
  A check above `quotas.memory_mb` is a violation; violations
  count CONSECUTIVELY (a clean check resets the count — the
  pre-Phase-5 cumulative count killed slow-leaking and
  bursty-but-recovering children alike), and the 4th consecutive
  violation terminates the child. Every violation is written to
  the audit log as `:quota_violation`; the termination is
  written as `:child_terminated` before it is requested.
  """
  use GenServer
  require Logger

  @kill_after_violations 4

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc "The governor's own measurement state (metrics source)."
  @spec metrics(GenServer.server()) :: map()
  def metrics(governor) do
    GenServer.call(governor, :metrics)
  end

  @impl true
  def init(opts) do
    quotas = Keyword.get(opts, :quotas)
    child_id = Keyword.get(opts, :child_id)

    Process.send_after(self(), :check_resources, 1_000)

    {:ok,
     %{
       quotas: quotas,
       child_id: child_id,
       root_pid: Keyword.get(opts, :root_pid),
       check_interval_ms: Keyword.get(opts, :check_interval_ms, 5_000),
       violations: 0,
       memory_mb: 0.0,
       started_at_ms: System.monotonic_time(:millisecond),
       last_check: System.monotonic_time(:millisecond)
     }}
  end

  @impl true
  def handle_call(:metrics, _from, state) do
    {:reply, Map.take(state, [:memory_mb, :violations, :started_at_ms, :quotas]), state}
  end

  def handle_call({:check_quota, :workers, requested}, _from, state) do
    {:reply, requested <= state.quotas.workers, state}
  end

  def handle_call({:check_quota, :rate, current_rate}, _from, state) do
    {:reply, current_rate <= state.quotas.rate_limit, state}
  end

  @impl true
  def handle_info(:check_resources, state) do
    memory_mb = subtree_memory_mb(state.root_pid)
    state = %{state | memory_mb: memory_mb, last_check: System.monotonic_time(:millisecond)}

    state =
      if memory_mb > state.quotas.memory_mb do
        violations = state.violations + 1

        Logger.warning(
          "Child VSM #{state.child_id} exceeding memory quota: #{memory_mb}MB > #{state.quotas.memory_mb}MB (consecutive violation #{violations})"
        )

        Cybernetic.Audit.Log.record(:quota_violation, %{
          child_id: state.child_id,
          memory_mb: memory_mb,
          quota_mb: state.quotas.memory_mb,
          violations: violations
        })

        state = %{state | violations: violations}

        if violations >= @kill_after_violations do
          Logger.error(
            "Child VSM #{state.child_id} violating memory quota #{violations} consecutive checks, terminating"
          )

          Cybernetic.Audit.Log.record(:child_terminated, %{
            child_id: state.child_id,
            reason: :memory_quota,
            memory_mb: memory_mb,
            quota_mb: state.quotas.memory_mb,
            violations: violations
          })

          # The termination takes this governor down with the
          # child tree; the call may exit mid-flight.
          try do
            Cybernetic.VSM.Recursive.Supervisor.kill_child(state.child_id)
          catch
            :exit, _ -> :ok
          end
        end

        state
      else
        %{state | violations: 0}
      end

    Process.send_after(self(), :check_resources, state.check_interval_ms)
    {:noreply, state}
  end

  def handle_info({:quota_update, new_quotas}, state) do
    Logger.info("Governor #{state.child_id} received quota update: #{inspect(new_quotas)}")
    {:noreply, %{state | quotas: new_quotas, violations: 0}}
  end

  @doc """
  Check if an operation is allowed under current quotas.
  """
  def check_quota(governor, resource, amount) do
    GenServer.call(governor, {:check_quota, resource, amount})
  end

  # Sum Process.info(:memory) over the subtree rooted at pid.
  # Recursion follows only children a supervisor reports with
  # type :supervisor, so worker GenServers are never sent a
  # :which_children call they cannot answer.
  @spec subtree_memory_mb(pid() | nil) :: float()
  defp subtree_memory_mb(nil), do: 0.0

  defp subtree_memory_mb(root_pid) do
    root_pid
    |> subtree_pids()
    |> Enum.reduce(0, fn pid, acc ->
      case Process.info(pid, :memory) do
        {:memory, bytes} -> acc + bytes
        nil -> acc
      end
    end)
    |> Kernel./(1_048_576)
  end

  @spec subtree_pids(pid()) :: [pid()]
  defp subtree_pids(pid) do
    {direct, supervisors} =
      try do
        pid
        |> Supervisor.which_children()
        |> Enum.reduce({[], []}, fn
          {_id, cpid, :supervisor, _mods}, {d, s} when is_pid(cpid) ->
            {[cpid | d], [cpid | s]}

          {_id, cpid, _type, _mods}, {d, s} when is_pid(cpid) ->
            {[cpid | d], s}

          _other, acc ->
            acc
        end)
      catch
        :exit, _ -> {[], []}
      end

    [pid] ++ direct ++ Enum.flat_map(supervisors, &subtree_pids/1)
  end
end

# Mini VSM Systems (simplified versions for child VSMs)

defmodule Cybernetic.VSM.Recursive.MiniS1 do
  @moduledoc """
  Minimal S1 Operational system for a child VSM: a supervisor
  over a Task.Supervisor whose `max_children` IS the worker
  quota (the one quota the platform itself enforces).
  """
  use Supervisor

  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  def init(opts) do
    max_workers = Keyword.get(opts, :max_workers, 5)
    child_id = Keyword.get(opts, :child_id)

    children = [
      {Task.Supervisor, name: Recursive.via(child_id, :task_sup), max_children: max_workers}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end

defmodule Cybernetic.VSM.Recursive.MiniS2 do
  @moduledoc """
  Minimal S2 Coordinator for a child VSM, with the rate seam:
  `submit/2` records the submission in a 1-second sliding
  window and refuses with `{:error, :rate_limited}` once the
  window holds more than the configured `rate_limit`
  submissions. `window_count/1` exposes the window for metrics.
  """
  use GenServer

  @window_ms 1_000

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Submit work through the rate seam. Returns `:ok`, or
  `{:error, :rate_limited}` when the sliding window is full.
  """
  @spec submit(GenServer.server(), term()) :: :ok | {:error, :rate_limited}
  def submit(server, _work \\ :work) do
    GenServer.call(server, :submit)
  end

  @doc "Submissions inside the current sliding window."
  @spec window_count(GenServer.server()) :: non_neg_integer()
  def window_count(server) do
    GenServer.call(server, :window_count)
  end

  @impl true
  def init(opts) do
    {:ok,
     %{
       rate_limit: Keyword.get(opts, :rate_limit, 100),
       namespace: Keyword.get(opts, :namespace),
       submissions: []
     }}
  end

  @impl true
  def handle_call(:submit, _from, state) do
    now = System.monotonic_time(:millisecond)
    window = prune(state.submissions, now)

    if length(window) >= state.rate_limit do
      {:reply, {:error, :rate_limited}, %{state | submissions: window}}
    else
      {:reply, :ok, %{state | submissions: [now | window]}}
    end
  end

  def handle_call(:window_count, _from, state) do
    now = System.monotonic_time(:millisecond)
    window = prune(state.submissions, now)
    {:reply, length(window), %{state | submissions: window}}
  end

  defp prune(submissions, now) do
    Enum.filter(submissions, fn ts -> now - ts < @window_ms end)
  end
end

defmodule Cybernetic.VSM.Recursive.MiniS3 do
  @moduledoc "Minimal S3 Control for child VSM"
  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  def init(opts) do
    {:ok, %{namespace: Keyword.get(opts, :namespace)}}
  end
end

defmodule Cybernetic.VSM.Recursive.MiniS4 do
  @moduledoc """
  PLACEHOLDER — labelled as such (Phase 5 §5.2).

  MiniS4 is a shell: it holds its namespace and does nothing
  else. There is no mini-intelligence in a child VSM today;
  audit, prediction, and learning live in the parent's S4.
  This module exists so the child's S1–S5 shape is complete
  and addressable, and it must not be cited as an intelligence
  capability.
  """
  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  def init(opts) do
    {:ok, %{namespace: Keyword.get(opts, :namespace)}}
  end
end

defmodule Cybernetic.VSM.Recursive.MiniS5 do
  @moduledoc """
  Minimal S5 Policy for a child VSM.

  Policy is NOT inherited as data at spawn (the pre-Phase-5
  `parent_policies` map was a snapshot nothing read). A child
  evaluates policy by reading the Phase 3 artifact Pipeline at
  evaluation time: `evaluate/2` resolves the policy's ACTIVE
  version and returns that version's artifact envelope, so a
  promotion is visible to the child on its next evaluation and
  a shadow update is not. With no active version it fails
  closed: `{:error, :no_active_policy}`.
  """
  use GenServer

  alias Cybernetic.Intelligence.Policy.Pipeline

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Evaluate the child's view of a policy: the artifact envelope
  of the policy's currently active version, read from the
  Pipeline at evaluation time.

  Returns `{:ok, artifact}`, `{:error, :no_active_policy}` when
  the policy has no active version (fail-closed), or
  `{:error, :not_found}` when the active version's artifact is
  missing.
  """
  @spec evaluate(GenServer.server(), String.t()) ::
          {:ok, map()} | {:error, :no_active_policy | :not_found}
  def evaluate(server, policy_id) do
    GenServer.call(server, {:evaluate, policy_id})
  end

  @impl true
  def init(opts) do
    {:ok,
     %{
       namespace: Keyword.get(opts, :namespace),
       parent_policies: Keyword.get(opts, :parent_policies, %{})
     }}
  end

  @impl true
  def handle_call({:evaluate, policy_id}, _from, state) do
    result =
      case Pipeline.get_active_version(policy_id) do
        {:ok, version} -> Pipeline.get_artifact(policy_id, version)
        {:error, :not_found} -> {:error, :no_active_policy}
      end

    {:reply, result, state}
  end
end
