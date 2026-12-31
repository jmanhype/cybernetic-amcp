defmodule Cybernetic.VSM.Recursive.Supervisor do
  @moduledoc """
  Recursive VSM — spawns and manages child VSM instances.

  Depth was structural at Q-46: a child exposed no spawn
  API of its own. Pedram-route step 2 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §5) adds the second level: a
  node may spawn sub-nodes through
  `Cybernetic.VSM.Node.Spawner` — its own ChildS5 deciding,
  Lifecycle's serialized admission constraining (three
  population counts plus budget subdivision) — hosted flat
  under this same DynamicSupervisor, depth expressed by
  `parent_id` and the path-shaped id, never by nested
  supervisors. Depth is capped at 2.

  Reshaped by Q-46 (2026-12-03) to the adopted recursion spec —
  the owner's ruling, in his own words: *"System one embeds its own
  sub systems 3 4 5."* A child unit IS a System 1; it embeds
  its own 3 (control) and 5 (policy). It embeds no S1 (it is
  the operation) and no S2 (coordination is a between-units
  function, exercised by the parent level). The pre-Q-46 shape
  — MiniS1–MiniS5 replica children governed from above by a
  ResourceGovernor — is deleted.

  Naming history: children were originally unspawnable (the
  string child_id was passed as a Supervisor `name:`); Phase 5
  named them through the dedicated
  `Cybernetic.VSM.Registry` via
  `{:via, Registry, {registry, {child_id, role}}}` tuples, and
  that substrate survives unchanged. No atoms are minted from
  child ids. Registered roles are now exactly
  `:root | :s3 | :s5`.

  ## Authority — who decides what, and where it is enforced

  - **Grant.** The parent proposes a child's founding terms
    (purpose, policy bindings, limits); the child's own S5
    validates them at start and can refuse them
    (`{:error, :grant_refused, reason}` — no child starts).
    Purpose is required: it is the unit's binding answer to
    what it is for, and the `resource` identity of every
    policy evaluation.
  - **Amendment.** `scale_child/2` is a verdict-carrying
    protocol, not a write: the child's S5 adopts or refuses
    (`:exceeds_ceiling`, `:below_current_usage`,
    `:child_terminating`). Adoption means *in force* — the
    operative bounds are pushed to the child's S3 and acked
    before the reply is sent. The child may also tighten its
    own envelope unilaterally (`ChildS5.tighten/2`); it may
    only narrow, never widen past its grant.
  - **Admission.** Work enters a child only through
    `ChildS3.admit/2`: authorization by the child's S5 first,
    then the valve (gate, rate window, live worker occupancy),
    then the task start — the only task-start call on a child's
    Task.Supervisor in the tree. The `:task_sup` via-name is
    retired; the Task.Supervisor is reached by pid.
  - **Termination.** A child ends itself on its own S3's
    verdict (4th consecutive memory violation): it sends an
    asynchronous self-stop request to
    `Cybernetic.VSM.Recursive.Lifecycle` and never blocks on
    its own tree's death. Lifecycle — outside every child's
    tree, the directory's single writer — executes the
    termination and writes the confirmation record *after* the
    death. Parent override exists for enumerated causes only
    (`:operator_kill`, `:policy_directive`); there is no
    quota-driven parent kill path. First termination request
    wins; the loser is recorded as a `:termination_conflict`.

  ## What is actually enforced / measured / absent

  - **Embedded 3 (ChildS3) — real.** Measures the child's own
    process subtree (set-based walk: every process counted
    once — the pre-Q-46 governor counted every nested
    supervisor twice), counts CONSECUTIVE violations of the
    memory bound, closes the admission gate at the 1st
    violation, reopens it at the first clean sample, and
    requests self-stop at the 4th. It is also the admission
    valve: sliding-window (1 s) rate refusals
    (`{:error, :rate_limited}`) and worker refusals against
    LIVE occupancy (`{:error, :worker_limit}`).
  - **Embedded 5 (ChildS5) — real.** Holds the envelope;
    validates grants; decides amendments; authorizes work
    admission on two legs — the parent leg
    (`Pipeline.evaluate/3` over the child's bound policies,
    default-deny; a bound policy with no active version is a
    deny, `:policy_error`) and the envelope leg (the unit must
    not already stand outside its envelope). Both legs must
    allow. With no bound policy the decision is the envelope
    leg's alone and is recorded `basis: :envelope_only`.
    `read_active/1` is an inspection read of the active policy
    artifact — present-tense per read; it decides nothing.
  - **Embedded 4 — ABSENT (spec-unmet).** No ChildS4 exists
    and no `:s4` role is registered. There is no consumer for
    a per-child intelligence output and no outcome flow
    through children for one to consume; a digest nobody is
    required to act on would be reporting wearing the name.
    Revival condition: when work actually flows through
    children, a later design gives 4 its job — first candidate,
    forecasting envelope breach from the child's own trend for
    a named consumer required to act on the forecast.
  - **Workers — enforced at the valve.** The operative bound
    lives in ChildS3 and is enforced against live occupancy,
    so an adopted amendment moves it on a running child; a
    reduction below occupancy refuses admissions and kills no
    running task. The Task.Supervisor's own `max_children` is
    set to the constitutional ceiling (100) as a backstop,
    not the operative bound.
  - **Memory — enforced by measurement.** The envelope is
    enforced against the supervision subtree's memory, counted
    once per process. Work started around the valve still
    counts against the child's memory and can still end the
    child. Coverage limit: processes a task spawns *unlinked*
    are outside the supervision tree and outside the
    measurement.
  - **The valve's claim, scoped.** No named or supported path
    around the valve exists in the tree, and the resource
    consequences of any bypass are measured and enforced.
    Inside one BEAM VM there is no capability security: a
    process that discovers a child pid can call it. "Control"
    is claimed for admission-through-the-API and for memory —
    the two things mechanized — and for nothing else.
  - **CPU share — absent, by ruling.** `cpu_share` was struck
    in Phase 5: validated, stored, never enforced or measured.
    There is no CPU quota.
  - **Audit durability — stated plainly.** Records a child
    writes about itself (`:quota_violation`,
    `:amendment_refused`, `:amendment_adopted`,
    `:envelope_tightened`, the `:child_terminated` intent) are
    best-effort witnessing — `Audit.Log.record/2` is a
    fire-and-forget cast. The records the claims rest on —
    termination confirmations (`:child_terminated_confirmed`,
    `:child_died`) — are written by Lifecycle, a survivor
    process, after the death.
  - **Metrics — real or absent.** `get_child_metrics/1` reads
    ChildS3's own state (last subtree measurement, violation
    count, gate state, admissions in window, live occupancy)
    and ChildS5's envelope. `submissions_in_window` counts
    admissions through the valve. Fields are nil when the
    child (or the measured process) is gone.
  - **Amendments are in-memory.** An adopted amendment or a
    local tightening lives in ChildS5/ChildS3 state; a
    whole-unit restart (`:one_for_all`) reverts the unit to
    its grant envelope. The parent keeps no copy to re-push
    (the `:vsm_quotas` table is gone by design), so a
    restart narrows a widened child back to its grant —
    recorded here as a known limit.
  - **Termination-outcome memory is capped.** Lifecycle
    remembers the last 64 termination outcomes; a repeated
    termination request older than that answers
    `:not_found` instead of the recorded
    `:termination_conflict`.
  """
  use Supervisor
  require Logger

  # Full-path aliases (no brace expansion): the Q-19
  # phantom-reference bar regex-reads a brace prefix as a
  # referenced name, and the bare namespace prefix is not
  # a module.
  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Lifecycle

  # The dedicated registry's name (an atom, not a module —
  # Elixir's built-in Registry runs under it).
  @registry_name Cybernetic.VSM.Registry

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
    # The directory table lives here, in the
    # DynamicSupervisor-hosting supervisor's init (the tables
    # die with their owner and are recreated here). Its single
    # WRITER is Lifecycle. The pre-Q-46 `:vsm_quotas` table is
    # deleted outright: limits live in the child (its S5 holds
    # the envelope); the parent keeps no copy.
    :ets.new(:vsm_children, [:set, :public, :named_table])

    # The GoldRush widening kill fence (issue #8): owned
    # here so it outlives the widening ledger worker and
    # every child; the worker asserts the durable kill
    # state into it, and self_scale_child/3 reads it
    # directly (no call into the worker on the seam path).
    :ets.new(:goldrush_widening_kill, [:set, :public, :named_table])

    children = [
      {Elixir.Registry, keys: :unique, name: @registry_name},
      {DynamicSupervisor, strategy: :one_for_one, name: Cybernetic.VSM.Recursive.DynamicSup},
      {Lifecycle, []}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  The via tuple naming a process of a child VSM:
  `{:via, Registry, {registry, {child_id, role}}}` where role
  is `:root | :s3 | :s5`.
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
  Spawn a child VSM under a grant.

  The grant is `%{purpose, policies, limits, worker_kinds}`
  assembled from `spec` and `limits`: `spec.purpose` is
  REQUIRED (a grant with no purpose binding is refused),
  `spec.policies` is the list of parent policy ids bound to
  the child, and `limits` merges over the default quotas
  (`workers`, `rate_limit`, `memory_mb`).

  ## Options (in `spec`)
    * `:purpose` - Operational purpose (required)
    * `:policies` - Policy ids bound to the child (list)
    * `:worker_kinds` - Worker-kind allowance (producing-S1
      build): a non-empty list of `Cybernetic.VSM.Node.Worker`
      kinds the child may run, carried in the grant and
      folded into ChildS5's envelope at start. Absent = no
      allowance in force (admission stays kind-blind, the
      legacy behavior). Widening it later flows through
      `scale_child/2`, the amendment path.
    * `:cohesion_ceiling` - Self-amendment frame (Pedram-route
      redesign, step 1): a map over the bound keys naming how
      far the child's own S5 may widen its envelope on its
      own authority (`self_scale_child/2`). Set here, by the
      level above, at founding; dimensions the map omits
      carry no room beyond the founding grant. Absent = zero
      self-widening room — the founding envelope IS the
      ceiling, the legacy behavior.
    * `:cohesion_kinds` - The worker-kind superset inside
      which the child's S5 may widen its own kind allowance
      by self-amendment. Must cover the grant's
      `worker_kinds` when both are present. Absent = the
      allowance is fixed for self-amendment.
    * `:tool_acquisition` - Tool-acquisition allowance
      (Track B): `true` founds the child's right to invoke
      Magg's management tools (adding/enabling an MCP
      server is self-widening, so it is granted, never
      assumed) in ChildS5's envelope at start. Absent or
      `false` = the default ceiling (aggregated backend
      tools only). Widening it later flows through
      `scale_child/2`, the amendment path — the cohesion
      frame budgets no tool dimension, so
      `self_scale_child/2` can never grant it. The gate is
      `Cybernetic.VSM.Node.ToolAccess`.
    * `:id` - Caller-supplied child id (the node path,
      `Cybernetic.VSM.Node.Supervisor.spawn_node/1`, always
      supplies one). When absent, an id is generated. A supplied
      id that is already live (or terminating) is refused with
      `{:error, :already_exists}` — identity is stable on the
      node path and a collision is a caller error, never a
      silent takeover.
    * `:governor_check_interval_ms` - ChildS3 measurement
      cadence (default 5_000; a test seam)

  Returns `{:ok, pid, child_id}`,
  `{:error, :grant_refused, reason}` when the grant fails
  validation (parent-side or by the child's own S5 at start),
  `{:error, :already_exists}` for a colliding supplied id,
  or `{:error, :max_children_reached}` when the global
  population count (40 — the three-count accounting of
  Pedram-route step 2, spec §5.3) is reached.
  """
  def spawn_child(spec, limits \\ %{}) do
    grant = build_grant(spec, limits)

    case ChildS5.validate_grant(grant) do
      :ok ->
        do_spawn(spec, grant, &Lifecycle.admit_spawn/0, &Lifecycle.release/0)

      {:error, reason} ->
        Logger.warning("Grant refused: #{inspect(reason)}")
        {:error, :grant_refused, reason}
    end
  end

  @doc """
  Spawn a child under a live parent node (Pedram-route
  redesign, step 2; the seam
  `Cybernetic.VSM.Node.Spawner` orchestrates).

  The grant is assembled and validated exactly as
  `spawn_child/2`'s — the sub-node's own S5 re-validates
  it at start on the identical bar — but admission is
  Lifecycle's sub-node admission: the three population
  counts and the §5.3 subdivision check against the
  parent's operative envelope, serialized in Lifecycle so
  concurrent spawns cannot race the sum. Returns
  `{:ok, pid, child_id}`, `{:error, :grant_refused, reason}`
  (grant validation, or the parent's operative state
  unreadable), `{:error, :already_exists}`,
  `{:error, :max_subnodes_reached}`,
  `{:error, :population_ceiling}`, or
  `{:error, {:subdivision_exceeded, dimension}}`.
  """
  @spec spawn_child_under(map(), map(), String.t()) ::
          {:ok, pid(), String.t()}
          | {:error, :grant_refused, term()}
          | {:error, :already_exists}
          | {:error, :max_subnodes_reached}
          | {:error, :population_ceiling}
          | {:error, {:subdivision_exceeded, atom()}}
  def spawn_child_under(spec, limits, parent_id) do
    grant = build_grant(spec, limits)

    case ChildS5.validate_grant(grant) do
      :ok ->
        admit = fn -> Lifecycle.admit_subnode(parent_id, grant.limits) end
        release = fn -> Lifecycle.release(parent_id) end

        case do_spawn(spec, grant, admit, release) do
          {:error, :parent_not_live} -> {:error, :grant_refused, :parent_not_live}
          other -> other
        end

      {:error, reason} ->
        Logger.warning("Grant refused: #{inspect(reason)}")
        {:error, :grant_refused, reason}
    end
  end

  defp build_grant(spec, limits) do
    %{
      purpose: Map.get(spec, :purpose),
      policies: normalize_policies(Map.get(spec, :policies)),
      limits: Map.merge(@default_quotas, limits),
      worker_kinds: Map.get(spec, :worker_kinds),
      cohesion_ceiling: Map.get(spec, :cohesion_ceiling),
      cohesion_kinds: Map.get(spec, :cohesion_kinds),
      tool_acquisition: Map.get(spec, :tool_acquisition)
    }
  end

  defp do_spawn(spec, grant, admit, release) do
    requested_id = Map.get(spec, :id)

    if requested_id && Lifecycle.child_state(requested_id) in [:live, :terminating] do
      {:error, :already_exists}
    else
      case admit.() do
        :ok -> start_child(spec, grant, requested_id, release)
        {:error, _reason} = error -> error
      end
    end
  end

  defp start_child(spec, grant, requested_id, release) do
    child_id = requested_id || generate_child_id()
    child_spec = build_child_spec(child_id, spec, grant)

    case DynamicSupervisor.start_child(
           Cybernetic.VSM.Recursive.DynamicSup,
           child_spec
         ) do
      {:ok, pid} ->
        :ok = Lifecycle.register(child_id, pid, grant.purpose, spec)

        # Registration contraction handshake: organ init
        # checks the standing fence/marker, but a kill can
        # land after both organs initialized (restoring a
        # widened belief) and before this registration —
        # its enumeration would have missed the child.
        # Registration is the first moment enumeration is
        # guaranteed to see the child, so revalidate here:
        # a child registering under a standing contraction
        # installs founding only, in both organs, before
        # spawn returns. A kill landing after this check
        # enumerates the now-registered child itself.
        contract_if_standing(child_id)

        :telemetry.execute(
          [:cybernetic, :vsm, :recursive, :spawned],
          %{count: 1},
          %{child_id: child_id, purpose: grant.purpose}
        )

        Logger.info("Spawned child VSM #{child_id} under grant: #{inspect(grant)}")
        {:ok, pid, child_id}

      {:error, reason} = error ->
        release.()
        Logger.error("Failed to spawn child VSM: #{inspect(reason)}")

        case extract_grant_refusal(reason) do
          {:grant_refused, refusal} -> {:error, :grant_refused, refusal}
          nil -> error
        end
    end
  end

  # The registration half of standing-contraction
  # enforcement (organ init is the other half). The
  # handshake also validates the scope stamp ChildS5
  # captured at init and carried through registration:
  # a kill and owner resume completing after organ init
  # installed a widened belief, but before registration,
  # leave no standing contraction to observe — the
  # acceptance evidence for this scope, compared
  # against the init stamp inside ChildS5's handler, is
  # what governs, and founding installs before spawn
  # returns. Failure to contract here is a recovery
  # debt the widening ledger collects live, never a
  # silent widened start.
  defp contract_if_standing(child_id) do
    # The handshake's originating stamp, captured before
    # any organ call: a failure reported after an owner
    # resume carries this stamp, never a re-read current
    # one, so it cannot acquire post-resume authority.
    stamp = Cybernetic.Goldrush.Widening.contraction_stamp(child_id)

    try do
      with s5 when is_pid(s5) <- whereis(child_id, :s5),
           s3 when is_pid(s3) <- whereis(child_id, :s3) do
        founding = ChildS5.metrics(s5).founding_envelope
        contracted? = Cybernetic.Goldrush.Widening.contracted?(child_id)

        # ChildS5 decides against its own init stamp, in
        # its handler: acceptance for this scope after
        # init contracts a belief-restored envelope to
        # founding and reports the installed sequence.
        {:ok, init_seq, _envelope, init_contracted?} =
          ChildS5.validate_init_stamp(s5)

        if contracted? or init_contracted? do
          {generation, epoch} = stamp

          restore_result =
            if contracted? do
              ChildS5.restore_guarded(
                s5,
                founding,
                founding,
                stamp,
                :registration_contraction
              )
            else
              {:ok, init_seq, founding}
            end

          result =
            with {:ok, seq, _installed} <- restore_result,
                 :ok <-
                   ChildS3.set_bounds(
                     s3,
                     Map.take(founding, [:workers, :rate_limit, :memory_mb]),
                     {:restore, generation, epoch, seq}
                   ) do
              if Cybernetic.Goldrush.Widening.fenced?(child_id) do
                with :ok <- ChildS5.verify_contraction(s5, stamp),
                     :ok <- ChildS3.verify_contraction(s3, stamp) do
                  :ok
                else
                  _other -> :error
                end
              else
                # Post-resume handshake contraction: the
                # founding envelope stands, but no kill
                # does — clear the contraction marker the
                # founding install published, so the child
                # is not left contracted by a resume that
                # already accepted its state.
                Cybernetic.Goldrush.Widening.clear_contraction(child_id)
                :ok
              end
            else
              _other -> :error
            end

          if result == :error and Process.whereis(Cybernetic.Goldrush.Widening) do
            GenServer.cast(
              Cybernetic.Goldrush.Widening,
              {:schedule_recovery, child_id, nil, :registration_contraction_failed, stamp,
               Cybernetic.Goldrush.Widening.envelope_seq(child_id)}
            )
          end
        end
      end

      :ok
    catch
      :exit, _ ->
        if Process.whereis(Cybernetic.Goldrush.Widening) do
          GenServer.cast(
            Cybernetic.Goldrush.Widening,
            {:schedule_recovery, child_id, nil, :registration_contraction_failed, stamp,
             Cybernetic.Goldrush.Widening.envelope_seq(child_id)}
          )
        end

        :ok
    end
  end

  @doc """
  Terminate a child VSM. `kill_child/1` is termination for
  cause `:operator_kill`; `kill_child/2` takes the cause
  explicitly (`:operator_kill | :policy_directive` — the only
  override causes that exist; there is no quota-driven parent
  kill path).

  The third cause, `:algedonic_intervention` (Pedram-route
  redesign, step 4; spec `docs/PEDRAM-ROUTE-SPEC.md` §7.3),
  is the intervention ladder's L3 rung and follows NONE of
  the deliberate-retirement discipline below: the drain
  guard and the sub-nodes-live refusal are overridden at
  this rung only. Sub-nodes are retired first — forcibly,
  leaves before roots, each with the algedonic cause (never
  `:parent_died`: that is the cascade of an unplanned
  death, and this death is planned) — then the node itself.
  Every forced retirement is recorded (`:node_retire_forced`)
  with the in-flight worker count it interrupted. The
  ladder reaches this rung only through witness and
  attenuation and suspension, on a signal that persisted
  through all three; nothing else in the tree calls it.

  A deliberate retirement never lands on in-flight work: if
  the child's ChildS3 still has active workers when the
  retire is decided, the retirement is refused with
  `{:error, {:workers_in_flight, count}}` and the refusal is
  audit-recorded (`:node_retire_refused`) — the caller waits
  for the work to drain and retries.

  Nor does a deliberate retirement land on live sub-nodes
  (Pedram-route redesign, step 2; spec §5.5): a child with
  live sub-nodes is refused with
  `{:error, {:subnodes_live, ids}}` — sub-nodes are retired
  first, leaves before roots. The refusal is checked before
  the drain and is audit-recorded the same way. Death paths
  that do not pass through here (self-stop, crash) cascade
  instead — see `Cybernetic.VSM.Recursive.Lifecycle`. The decision first
  gives the count a short grace to settle: ChildS3 reaps a
  finished task when it processes the completion, so a task
  that has already landed can still read as active for a
  few milliseconds. The grace absorbs that bookkeeping lag
  only — it never waits out real work (the workload's own
  drain rule is what waits for those). (Lifecycle's own
  terminations for cause do not pass through here and are
  not guarded: a child being stopped for cause is stopped.)

  Returns `:ok`, `{:error, :not_found}` for an unknown child,
  `{:error, {:workers_in_flight, count}}` or
  `{:error, {:subnodes_live, ids}}` as above, or
  `{:error, :termination_conflict}` when a termination for
  this child already won (the conflict is recorded by
  Lifecycle, with winner and loser named).
  """
  def kill_child(child_id), do: kill_child(child_id, :operator_kill)

  def kill_child(child_id, :algedonic_intervention) do
    force_retire(child_id, :algedonic_intervention)
  end

  # Global stop (UNI-67ry, B1 gap fix 2026-12-16): the kill
  # switch does not wait for workers to drain — a deliberate
  # retire's workers-in-flight refusal would leave children
  # running under a standing stop. Same forced protocol as
  # the algedonic rung, cause recorded as :global_stop.
  def kill_child(child_id, :global_stop) do
    force_retire(child_id, :global_stop)
  end

  def kill_child(child_id, cause) when cause in [:operator_kill, :policy_directive] do
    case Lifecycle.children_of(child_id) do
      [] ->
        retire_drained(child_id, cause)

      subnodes ->
        Log.record(:node_retire_refused, %{
          child_id: child_id,
          cause: cause,
          subnode_ids: subnodes,
          reason: "subnodes_live"
        })

        Logger.warning(
          "Refused to retire child VSM #{child_id} (#{cause}): " <>
            "#{length(subnodes)} sub-node(s) still live"
        )

        {:error, {:subnodes_live, subnodes}}
    end
  end

  defp retire_drained(child_id, cause) do
    case await_drain(child_id) do
      0 ->
        request_stop(child_id, cause)

      active ->
        Log.record(:node_retire_refused, %{
          child_id: child_id,
          cause: cause,
          workers_active: active,
          reason: "workers_in_flight"
        })

        Logger.warning(
          "Refused to retire child VSM #{child_id} (#{cause}): #{active} worker(s) in flight"
        )

        {:error, {:workers_in_flight, active}}
    end
  end

  # The L3 forced retirement (see kill_child/2's doc):
  # sub-nodes first, recursively — leaves before roots —
  # then the node itself, each recorded with the in-flight
  # count the override interrupted. A node that is not live
  # is not recorded as forced: its death already has its
  # own record, and the ladder's rung is answered
  # {:error, :not_found} like any other stop request
  # against a dead id.
  defp force_retire(child_id, cause) do
    if Lifecycle.child_state(child_id) == :live do
      child_id
      |> Lifecycle.children_of()
      |> Enum.each(&force_retire(&1, cause))

      active = workers_in_flight(child_id)

      Log.record(:node_retire_forced, %{
        child_id: child_id,
        cause: cause,
        workers_active: active
      })

      request_stop(child_id, cause)
    else
      {:error, :not_found}
    end
  end

  # The retire decision's settle grace (see kill_child/2's
  # doc): poll the in-flight count briefly so a task that
  # has landed but is not yet reaped does not refuse a
  # retire it should not. Sized for bookkeeping lag
  # (milliseconds), never for work (seconds to minutes).
  @retire_grace_ms 2_000
  @retire_poll_ms 25

  defp await_drain(child_id, budget_ms \\ @retire_grace_ms) do
    case workers_in_flight(child_id) do
      0 ->
        0

      active when budget_ms <= 0 ->
        active

      _active ->
        Process.sleep(@retire_poll_ms)
        await_drain(child_id, budget_ms - @retire_poll_ms)
    end
  end

  defp request_stop(child_id, cause) do
    case Lifecycle.request_stop(child_id, cause) do
      :ok ->
        :telemetry.execute(
          [:cybernetic, :vsm, :recursive, :terminated],
          %{count: 1},
          %{child_id: child_id}
        )

        Logger.info("Terminated child VSM #{child_id} (#{cause})")
        :ok

      {:error, _reason} = error ->
        error
    end
  end

  # The child's own ChildS3 count at decision time. A child
  # with no live S3 has no work in flight by construction.
  defp workers_in_flight(child_id) do
    case whereis(child_id, :s3) do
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

  @doc """
  Propose an amendment to a child's envelope.

  The child's S5 decides: adoption returns `{:ok, envelope}`
  and means the new bounds are IN FORCE (pushed to the
  child's S3 and acked before the reply). Refusal returns
  `{:error, :amendment_refused, reason}` with reason
  `:exceeds_ceiling | :below_current_usage | :invalid_bounds |
  :below_rate_limit_floor | :txn_retired` (`:txn_retired` when
  the operation expired or was retired before its closure
  could be confirmed — success is never reported for an
  operation the organ no longer holds)
  and the envelope unchanged. A child that is terminating (or
  already terminated) answers `{:error, :child_terminating}`;
  an unknown child answers `{:error, :not_found}`. The
  amendment path never consults the spawn ceiling.
  """
  def scale_child(child_id, new_bounds, opts \\ []) do
    # The parent operation carries the contraction stamp
    # current at its entrance — or, for a contracting
    # restore, the originating operation's stamp passed
    # in by the caller, so a restore paused past an owner
    # resume cannot acquire post-resume authority by
    # re-entering here. Its push and any cleanup restore
    # are verified against that stamp in both organs: if
    # a kill/resume/rollback moved the stamp
    # mid-operation, a non-founding restore is refused and
    # the founding envelope stands instead (see
    # ChildS5.restore_guarded/5 and ChildS3.set_bounds/3).
    stamp =
      Keyword.get(opts, :contraction_stamp) ||
        {Cybernetic.Goldrush.Widening.current_generation(),
         Cybernetic.Goldrush.Widening.child_epoch(child_id)}

    case Lifecycle.child_state(child_id) do
      :live ->
        case whereis(child_id, :s5) do
          nil ->
            {:error, :child_terminating}

          s5 ->
            try do
              case ChildS5.amend(s5, new_bounds, stamp) do
                {:ok, envelope, previous, _child_id, seq, txn} ->
                  {generation, epoch} = stamp

                  push_bounds(
                    child_id,
                    envelope,
                    previous,
                    {:parent, generation, epoch, seq, txn}
                  )

                other ->
                  other
              end
            catch
              :exit, _ -> {:error, :child_terminating}
            end
        end

      :terminating ->
        {:error, :child_terminating}

      :terminated ->
        {:error, :child_terminating}

      :unknown ->
        {:error, :not_found}
    end
  end

  @doc """
  Execute a child's self-amendment (Pedram-route redesign,
  step 1; spec `docs/PEDRAM-ROUTE-SPEC.md` §4.2).

  The child's own S5 decides, on its own authority, inside
  the cohesion ceiling its founding grant carries: adoption
  returns `{:ok, envelope}` and means the new bounds are IN
  FORCE (pushed to the child's S3 and acked before the
  reply, through the same completion `scale_child/2` uses).
  Refusal returns `{:error, :amendment_refused, reason}` —
  `:exceeds_cohesion_ceiling` when the ask widens past the
  ceiling (a grant with no ceiling field has zero room, so
  every widening ask from a legacy child is refused this
  way), plus the amendment path's own `:exceeds_ceiling`,
  `:below_current_usage`, `:invalid_bounds`,
  `:below_rate_limit_floor` and `:txn_retired` (the
  operation expired or was retired before closure could
  be confirmed) — and the envelope is unchanged. A terminating child answers
  `{:error, :child_terminating}`; an unknown child answers
  `{:error, :not_found}`.

  This seam is the unit's own hand, not a settler's: the
  caller (a workload whose settlement concluded the child
  needs envelope) presents the ask the child's S4/S3
  produced, and S5 alone decides it. `context` is
  record-keeping only — `:cycle`, when present, is carried
  into the adoption/refusal audit records so the deciding
  cycle is named in the trail.
  """
  @spec self_scale_child(String.t(), map(), map()) ::
          {:ok, map()}
          | {:error, :amendment_refused, atom()}
          | {:error, :child_terminating | :not_found}
  def self_scale_child(child_id, new_bounds, context \\ %{}) do
    # Capture the kill generation / rollback epoch this
    # amendment is authorized under (the widening service
    # passes its reserve-time guard; a direct caller gets
    # the guard current at the seam entrance). Adoption
    # (ChildS5) and push (ChildS3) revalidate it at the
    # mutation boundaries, so a kill or rollback landing
    # after this entrance check still invalidates the
    # amendment before it can go in force.
    context =
      context
      |> Map.put_new(
        :widening_generation,
        Cybernetic.Goldrush.Widening.current_generation()
      )
      |> Map.put_new(:widening_epoch, Cybernetic.Goldrush.Widening.child_epoch(child_id))
      |> Map.put_new(:txn, :erlang.unique_integer([:positive, :monotonic]))

    if Cybernetic.Goldrush.Widening.fenced?(child_id) do
      # The GoldRush kill switch fences the real seam, not
      # just the widening worker: a direct self-amendment
      # while killed is refused, and the refusal is
      # recorded. Contracting paths (scale_child/2, the
      # parent path rollback rides) are never fenced.
      Log.record(:amendment_refused, %{
        child_id: child_id,
        proposed: new_bounds,
        reason: :widening_killed
      })

      {:error, :amendment_refused, :widening_killed}
    else
      self_scale_child_live(child_id, new_bounds, context)
    end
  end

  defp self_scale_child_live(child_id, new_bounds, context) do
    case Lifecycle.child_state(child_id) do
      :live -> run_self_amendment(child_id, new_bounds, context)
      :terminating -> {:error, :child_terminating}
      :terminated -> {:error, :child_terminating}
      :unknown -> {:error, :not_found}
    end
  end

  defp run_self_amendment(child_id, new_bounds, context) do
    case whereis(child_id, :s5) do
      nil ->
        {:error, :child_terminating}

      s5 ->
        try do
          case ChildS5.self_amend(s5, new_bounds, context) do
            {:ok, envelope, previous, _child_id, seq} ->
              guard =
                {:self, Map.get(context, :widening_generation),
                 Map.get(context, :widening_epoch, 0), seq, Map.get(context, :txn)}

              push_bounds(child_id, envelope, previous, guard)

            other ->
              other
          end
        catch
          :exit, _ -> {:error, :child_terminating}
        end
    end
  end

  # Adoption is completed here, by a caller that sits in
  # neither organ's loop: ChildS5 adopts locally and never
  # calls ChildS3 (ChildS3 calls ChildS5 synchronously in
  # authorize/2 — a synchronous S5→S3 call from inside the
  # amendment would close a deadlock cycle). This function
  # pushes the adopted bounds into ChildS3 and returns only
  # after the ack, so {:ok, envelope} from scale_child/2
  # still means IN FORCE. If ChildS3 refuses the push
  # because termination has begun, ChildS5 restores the
  # prior envelope and the amendment is answered
  # {:error, :child_terminating} — the §3.2 serialization
  # outcome, reached without the cycle.
  # Two-organ generation-stamped contraction verification:
  # every push and every cleanup restore carries the
  # contraction stamp {kill generation, rollback epoch}
  # captured when the operation was authorized. Each organ
  # re-verifies that stamp in its own handler, against its
  # OWN founding envelope/bounds: a restore carrying a
  # stale stamp — or landing under a standing kill fence —
  # may install the founding envelope only, never a
  # pre-kill widened envelope, wherever it lands in either
  # organ's queue. The caller never supplies a trusted
  # fallback target; the organs decide.
  defp push_bounds(child_id, envelope, previous, guard) do
    if guard_stale?(child_id, guard) do
      # Kill/rollback/resume landed between adoption and
      # push: the adopted envelope must not go in force,
      # and cleanup is decided by the organs under the
      # stale stamp — founding, never the pre-ask envelope.
      cleanup_restore(child_id, previous, guard)
      {:error, :amendment_refused, :widening_killed}
    else
      push_bounds_live(child_id, envelope, previous, guard)
    end
  end

  # Cleanup restore + re-push, transaction-aware: the
  # guard carries the originating transaction, and
  # ChildS5 unwinds exactly that transaction — plus any
  # predecessor whose push was never acknowledged —
  # rebasing successors over the remaining base. The
  # previous-envelope snapshot is never restored as-is:
  # it may itself carry a predecessor whose push was
  # already refused, and a successor's cleanup must not
  # resurrect refused authority. The re-push carries the
  # sequence of the envelope the restore actually
  # installed, so ChildS3 refuses it if it lands after
  # yet another envelope change.
  defp cleanup_restore(child_id, previous, guard) do
    {seq, installed} = restore_guarded(child_id, previous, guard)
    repush_guarded(child_id, installed || previous, guard, seq)
  end

  # A self-amendment stamp is stale when the fence stands
  # or the stamp moved. A parent stamp is stale only when
  # it moved: parent authority may still act under a fence
  # it started after, but a parent operation authorized
  # before a kill/resume/rollback may not complete a
  # non-founding restore afterwards.
  defp guard_stale?(child_id, {:self, generation, epoch, _seq, _txn}) do
    Cybernetic.Goldrush.Widening.fenced?(child_id) or
      not Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp guard_stale?(child_id, {:parent, generation, epoch, _seq, _txn}) do
    not Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp guard_stale?(_child_id, _guard), do: false

  defp guard_stamp({:self, generation, epoch, _seq, _txn}), do: {generation, epoch}
  defp guard_stamp({:parent, generation, epoch, _seq, _txn}), do: {generation, epoch}
  defp guard_stamp({:self, generation, epoch, _seq}), do: {generation, epoch}
  defp guard_stamp({:parent, generation, epoch, _seq}), do: {generation, epoch}
  defp guard_stamp(_guard), do: nil

  defp guard_seq({_kind, _generation, _epoch, seq, _txn}), do: seq
  defp guard_seq({_kind, _generation, _epoch, seq}), do: seq
  defp guard_seq(_guard), do: nil

  defp guard_txn({_kind, _generation, _epoch, _seq, txn}), do: txn
  defp guard_txn(_guard), do: nil

  defp push_bounds_live(child_id, envelope, previous, guard) do
    case whereis(child_id, :s3) do
      nil ->
        # Adopted locally and persisted, but never pushed:
        # restore so a refused amendment cannot become
        # operative on a later restart. The organ decides
        # the target under the stamp (founding if stale or
        # fenced, otherwise the prior envelope).
        restore_guarded(child_id, previous, guard)
        {:error, :child_terminating}

      s3 ->
        try do
          case ChildS3.set_bounds(s3, envelope, guard) do
            :ok ->
              # The operation succeeded end to end: close
              # its transaction identity in ChildS5. Until
              # this close, the acknowledged transaction
              # stays nameable on the adoption stack, so a
              # timeout caller's cleanup can still unwind
              # exactly its contribution; after it, the
              # transaction folds into the base as history
              # and a delayed cleanup acts on nothing.
              # Closure is transaction-specific: success
              # is reported only when ChildS5 confirms
              # THIS transaction closed (or already
              # folded as committed history). An
              # operation expiry retired while its caller
              # was delayed answers refused, never
              # {:ok, envelope} over organs that have
              # already converged without it.
              case close_txn(child_id, guard_txn(guard)) do
                :ok -> {:ok, envelope}
                {:error, _reason} -> {:error, :amendment_refused, :txn_retired}
              end

            {:error, :widening_killed} ->
              # ChildS3 rejected the push at its own
              # boundary: the stamp went stale after
              # adoption. Cleanup under the same stale
              # stamp installs founding in both organs.
              cleanup_restore(child_id, previous, guard)
              {:error, :amendment_refused, :widening_killed}

            {:error, :stale_convergence} ->
              # A newer envelope superseded this adoption
              # before its push landed (a cancellation
              # unwind rebased it, or a later adoption
              # replaced it). ChildS3 has already reported
              # the refusal to ChildS5 by transaction, in
              # handler order: ChildS5 unwinds this
              # transaction — refused means refused,
              # regardless of successor state, and a
              # convergence queued by an earlier unwind
              # never carries a refused transaction into
              # force — and rebases any successor over the
              # remaining base, recomputing the convergence
              # target without it. No snapshot cleanup here
              # — restoring the pre-ask envelope would
              # resurrect exactly what the unwind
              # cancelled. Sync with ChildS5 before
              # returning: the outcome cast was queued
              # before ChildS3 replied here, so a metrics
              # call behind it returns only after the
              # refusal unwind has been processed — the
              # refusal is final when this caller is told.
              sync_s5(child_id)
              {:error, :amendment_refused, :stale_envelope_sequence}

            {:error, :child_terminating} ->
              cleanup_restore(child_id, previous, guard)
              {:error, :child_terminating}
          end
        catch
          :exit, _ ->
            # Push timeout / exit: the push may still land
            # late in ChildS3, where its stamp is
            # revalidated when the handler runs. Restore
            # ChildS5 and re-push behind the late landing;
            # both cleanup messages carry the operation's
            # stamp, so if a kill landed in the meantime
            # each organ installs its own founding bounds
            # instead of the pre-ask envelope, wherever the
            # messages land in the queues. No fallback
            # target is computed here: a target chosen
            # before the kill could itself be widened.
            cleanup_restore(child_id, previous, guard)

            if guard_stale?(child_id, guard) do
              {:error, :amendment_refused, :widening_killed}
            else
              {:error, :child_terminating}
            end
        end
    end
  end

  # Returns {installed_sequence, installed_envelope};
  # {nil, nil} when the organ could not be reached, in
  # which case the re-push is founding-only in ChildS3.
  defp restore_guarded(child_id, previous, guard) do
    case whereis(child_id, :s5) do
      nil ->
        {nil, nil}

      s5 ->
        try do
          {:ok, seq, installed} =
            ChildS5.restore_guarded(
              s5,
              previous,
              previous,
              guard_stamp(guard),
              :child_terminating,
              guard_seq(guard),
              guard_txn(guard)
            )

          {seq, installed}
        catch
          :exit, _ -> {nil, nil}
        end
    end
  end

  defp sync_s5(child_id) do
    case whereis(child_id, :s5) do
      nil -> :ok
      s5 -> ChildS5.metrics(s5)
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  # Close a transaction whose push ChildS3 acknowledged
  # to its caller, and learn whether closure actually
  # happened: a synchronous call, because the answer
  # decides what the seam reports. `:ok` only when
  # ChildS5 holds the transaction (it closes and folds
  # or persists as committed history in the handler) or
  # already folded it as committed history. A missing
  # transaction — expiry unwound it while the caller was
  # delayed, a refusal retired it, the organ is gone —
  # is `{:error, :txn_retired}`: fail-closed, success is
  # never reported for an operation that is no longer
  # in force. A nil transaction names no operation to
  # close and stays `:ok` (legacy guards).
  defp close_txn(_child_id, nil), do: :ok

  defp close_txn(child_id, txn) do
    case whereis(child_id, :s5) do
      nil ->
        {:error, :txn_retired}

      s5 ->
        GenServer.call(s5, {:close_txn, txn})
    end
  catch
    :exit, _ -> {:error, :txn_retired}
  end

  defp repush_guarded(child_id, bounds, guard, seq) do
    case whereis(child_id, :s3) do
      nil ->
        :ok

      s3 ->
        {generation, epoch} = guard_stamp(guard) || {nil, 0}

        try do
          ChildS3.set_bounds(s3, bounds, {:restore, generation, epoch, seq})
        catch
          :exit, _ -> :ok
        end
    end
  end

  @doc """
  List all registered child VSMs with their purpose, envelope
  and metrics. The directory is Lifecycle's; rows exist only
  for live children (every death path removes its row).
  """
  @doc """
  Ids of all live registered children, read from the
  directory table only (no per-child metrics calls, so a
  suspended child cannot stall the enumeration). The
  global kill switch uses this to contract every live
  child — including one widened through the direct seam,
  which leaves no widening-ledger record.
  """
  @spec live_child_ids() :: [String.t()]
  def live_child_ids do
    registered =
      if :ets.info(:vsm_children) == :undefined do
        []
      else
        :ets.select(:vsm_children, [{{:"$1", :_, :_, :_}, [], [:"$1"]}])
      end

    # Organs register in the Registry at start, before
    # Lifecycle registration: a child between organ init
    # and registration is already live and widened-able
    # by restore, so kill enumeration must see it there
    # too — the directory alone has a blind gap.
    organs =
      try do
        Elixir.Registry.select(@registry_name, [{{{:"$1", :s5}, :_, :_}, [], [:"$1"]}])
      rescue
        _ -> []
      catch
        :exit, _ -> []
      end

    Enum.uniq(registered ++ organs)
  end

  def list_children do
    :ets.tab2list(:vsm_children)
    |> Enum.map(fn {id, pid, purpose, spec} ->
      %{
        id: id,
        pid: pid,
        alive: Process.alive?(pid),
        purpose: purpose,
        spec: spec,
        envelope: child_envelope(id),
        metrics: get_child_metrics(id)
      }
    end)
  end

  @doc """
  The spawn spec retained for a live child, if any. Node
  children carry their `%Cybernetic.VSM.Node.Config{}` in
  `spec.config` (see `Cybernetic.VSM.Node.Supervisor.node_config/1`).
  """
  @spec retained_spec(String.t()) :: {:ok, term()} | :error
  def retained_spec(child_id) do
    if :ets.info(:vsm_children) != :undefined do
      case :ets.lookup(:vsm_children, child_id) do
        [{^child_id, _pid, _purpose, spec}] -> {:ok, spec}
        [] -> :error
      end
    else
      :error
    end
  end

  @doc """
  Real metrics for a child VSM, read from the child's own
  processes: ChildS3's last measured subtree memory,
  consecutive violation count, gate state, admissions in the
  current 1 s window, live worker occupancy and operative
  worker bound, plus ChildS5's envelope and uptime. Fields
  are nil when the child (or the measured process) is gone.
  """
  def get_child_metrics(child_id) do
    s3_state =
      case whereis(child_id, :s3) do
        nil ->
          nil

        s3 ->
          try do
            ChildS3.metrics(s3)
          catch
            :exit, _ -> nil
          end
      end

    %{
      memory_used_mb: s3_state && s3_state.memory_mb,
      quota_violations: s3_state && s3_state.violations,
      gate_open: s3_state && s3_state.gate_open,
      held: s3_state && s3_state.held,
      submissions_in_window: s3_state && s3_state.submissions_in_window,
      workers_active: s3_state && s3_state.workers_active,
      worker_bound: s3_state && s3_state.bounds.workers,
      envelope: child_envelope(child_id),
      uptime_seconds:
        s3_state &&
          div(System.monotonic_time(:millisecond) - s3_state.started_at_ms, 1000)
    }
  end

  # Private functions

  defp child_envelope(child_id) do
    case whereis(child_id, :s5) do
      nil ->
        nil

      s5 ->
        try do
          ChildS5.metrics(s5).envelope
        catch
          :exit, _ -> nil
        end
    end
  end

  defp generate_child_id do
    "vsm_child_#{:erlang.unique_integer([:positive])}"
  end

  defp normalize_policies(nil), do: []
  defp normalize_policies(policies) when is_list(policies), do: policies
  defp normalize_policies(policies) when is_map(policies), do: Map.keys(policies)
  defp normalize_policies(other), do: other

  # A child-side grant refusal surfaces from the failed start
  # as a nested supervisor error; extract the refusal reason.
  defp extract_grant_refusal({:grant_refused, reason}), do: {:grant_refused, reason}

  defp extract_grant_refusal(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.find_value(&extract_grant_refusal/1)
  end

  defp extract_grant_refusal(term) when is_list(term) do
    Enum.find_value(term, &extract_grant_refusal/1)
  end

  defp extract_grant_refusal(term) when is_map(term) do
    term
    |> Map.values()
    |> Enum.find_value(&extract_grant_refusal/1)
  end

  defp extract_grant_refusal(_term), do: nil

  defp build_child_spec(child_id, spec, grant) do
    %{
      id: child_id,
      start:
        {Cybernetic.VSM.Recursive.ChildVSM, :start_link,
         [
           [
             name: via(child_id, :root),
             child_id: child_id,
             grant: grant,
             spec: spec,
             governor_check_interval_ms: Map.get(spec, :governor_check_interval_ms, 5_000)
           ]
         ]},
      restart: :temporary,
      type: :supervisor
    }
  end
end

defmodule Cybernetic.VSM.Recursive.Lifecycle do
  @moduledoc """
  The Recursive subtree's lifecycle registrar: a GenServer
  started by `Cybernetic.VSM.Recursive.Supervisor` alongside
  the Registry and the DynamicSupervisor. It is outside every
  child's tree and survives every child death.

  Lifecycle is the single writer of the `:vsm_children`
  directory and the only process that terminates children:

  - **Spawn admission.** Admission counts live registrations
    plus reserved slots inside this one process, so the
    population ceilings cannot be raced by concurrent spawns.
    A caller that crashes between admission and `register/3`
    can leak one reserved slot until Lifecycle restarts —
    bounded and disclosed. Depth-1 admission (`admit_spawn/0`)
    consults the global count only. Sub-node admission
    (`admit_subnode/2`, Pedram-route redesign step 2 — spec
    `docs/PEDRAM-ROUTE-SPEC.md` §5.3) replaces the old flat
    live-child ceiling (10) with three counts — per-parent
    (4), per-subtree (16), global (40) — and adds the budget
    subdivision check to the same serialized step: the
    parent's own measured usage is reserved first, then the
    sum of its live sub-nodes' envelope bounds plus any
    reserved candidates plus the candidate must fit the
    parent's operative envelope, per dimension. No level
    mints budget.
  - **Registration.** `register/3` inserts the directory row
    and monitors the child's root pid.
  - **Termination.** Self-stop (a cast from the child's S3)
    and parent override (`request_stop/2`) serialize here:
    the first request wins and executes
    `DynamicSupervisor.terminate_child/2` synchronously from
    outside the tree; the directory row is deleted; the
    confirmation (`:child_terminated_confirmed`, with the
    cause) is written by this survivor process after the
    death. A later request against the same id is recorded as
    `:termination_conflict` (winner and loser named) and
    answered with that outcome — never a crash, never silence.
  - **Crash cleanup.** A monitor DOWN Lifecycle did not
    initiate removes the row and records `:child_died`. Every
    death path — self-stop, override, operator kill, crash —
    ends with the directory row gone.
  - **Orphan cascade (step 2).** Rows carry their parentage
    (derived from the retained spawn spec; the parent level
    itself is `"root"`). When a node with live sub-nodes dies
    on any path — termination executed here, self-stop, or
    crash — its orphans are retired by cascade with cause
    `:parent_died`, each recorded (`:subnode_cascade` plus
    the survivor-written `:child_terminated_confirmed`). An
    orphan never silently becomes a root. Deliberate
    retirement is the opposite shape: it refuses while
    sub-nodes live (see `Recursive.Supervisor.kill_child/2`),
    so the cascade is only ever reached by death, never by
    a retire request.
  - **Holds (step 4).** `set_hold/2` is the intervention
    ladder's L2 seam (spec §7.3): a hold is placed on a live
    node by pushing it into the node's ChildS3 — the valve
    refuses admissions (`{:error, :suspended}`) while it
    stands — and the placement is recorded
    (`:node_hold_placed` / `:node_hold_lifted`) only once
    the push is acked, so a recorded hold is a hold in
    force. Holds are placed and lifted only by the ladder;
    the set Lifecycle keeps is the ladder's bookkeeping (the
    operative flag is ChildS3's), it is not rebuilt across
    a Lifecycle restart, and a node's death drops its entry
    — the flag dies with the unit it held. Step 5 closes
    the restart half of that sentence: ChildS3 re-derives
    its flag at start from the placement/lift/termination
    records, so a hold survives any restart that is not
    the unit's termination, while a termination still
    closes it exactly as step 4 specified.
  - **Own restart.** If Lifecycle itself restarts, `init/1`
    rebuilds its rows from the `:vsm_children` table (owned
    by the parent supervisor, which outlives it) and
    re-monitors every live root, so children stay governed
    across the registrar's own failure.
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Improvement
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  # The population counts of the Pedram-route spec §5.3,
  # replacing the pre-step-2 flat live-child ceiling (10).
  # They are code constants, not grant terms: no unit can
  # amend them.
  @max_subnodes_per_parent 4
  @max_subtree 16
  @max_population 40
  @recent_cap 64
  @bound_keys [:workers, :memory_mb, :rate_limit]

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Reserve a depth-1 spawn slot against the global
  population count (40). The refusal keeps its legacy atom
  — the depth-1 surface is unchanged.
  """
  @spec admit_spawn() :: :ok | {:error, :max_children_reached}
  def admit_spawn do
    GenServer.call(__MODULE__, :admit_spawn)
  end

  @doc """
  Reserve a sub-node spawn slot under a live parent node
  (Pedram-route redesign, step 2), checking — inside this
  process's serialization, so concurrent attempts cannot
  race it — the three population counts and the §5.3
  budget subdivision against the parent's operative
  envelope. `candidate_limits` is the candidate's full
  grant limits (`workers` / `memory_mb` / `rate_limit`).
  The reservation is held until `register/4` converts it
  to a directory row or `release/1` frees it, and reserved
  candidates count toward every check below, so two
  in-flight spawns cannot each pass against the same room.
  """
  @spec admit_subnode(String.t(), map()) ::
          :ok
          | {:error, :max_subnodes_reached}
          | {:error, :population_ceiling}
          | {:error, {:subdivision_exceeded, atom()}}
          | {:error, :parent_not_live}
  def admit_subnode(parent_id, candidate_limits) do
    # The handler reads the parent's live organs; under
    # load that can outlast the default 5 s call timeout.
    GenServer.call(__MODULE__, {:admit_subnode, parent_id, candidate_limits}, 30_000)
  end

  @doc "The live child ids whose parent is `parent_id`, sorted."
  @spec children_of(String.t()) :: [String.t()]
  def children_of(parent_id) do
    GenServer.call(__MODULE__, {:children_of, parent_id})
  end

  @doc """
  The summed envelope bounds of a node's live sub-nodes,
  per dimension — the commitments a shrink of the node's
  own envelope may not cross (`:subnode_commitments`,
  spec §5.3). Dimensions with no commitments read 0.
  """
  @spec subnode_commitments(String.t()) ::
          %{
            workers: non_neg_integer(),
            memory_mb: non_neg_integer(),
            rate_limit: non_neg_integer()
          }
  def subnode_commitments(parent_id) do
    GenServer.call(__MODULE__, {:subnode_commitments, parent_id})
  end

  @doc "Register a started child: directory row + root monitor."
  @spec register(String.t(), pid(), term()) :: :ok
  def register(child_id, root_pid, purpose) do
    register(child_id, root_pid, purpose, nil)
  end

  @doc """
  Register a started child, retaining its spawn spec in the
  directory row. The retained spec is how the fleet can be
  described after the fact — a live node's config is read
  from it by the node facade and the intervention ladder;
  nothing executes from the retained copy.
  """
  @spec register(String.t(), pid(), term(), term()) :: :ok
  def register(child_id, root_pid, purpose, spec) do
    GenServer.call(__MODULE__, {:register, child_id, root_pid, purpose, spec})
  end

  @doc "Release a reserved spawn slot (the start failed)."
  @spec release() :: :ok
  def release do
    GenServer.call(__MODULE__, :release)
  end

  @doc """
  Release the reservation held for a sub-node spawn under
  `parent_id` (the start failed). Reservations are fungible
  within a parent except for their candidate limits, which
  the subdivision check accounts — the most recent matching
  reservation is the one freed.
  """
  @spec release(String.t()) :: :ok
  def release(parent_id) when is_binary(parent_id) do
    GenServer.call(__MODULE__, {:release, parent_id})
  end

  @doc """
  Request termination of a child for an enumerated cause
  (`:operator_kill | :policy_directive |
  :algedonic_intervention`). First request wins.
  """
  @spec request_stop(String.t(), atom()) ::
          :ok | {:error, :not_found} | {:error, :termination_conflict}
  def request_stop(child_id, cause) do
    # Termination executes a full tree shutdown synchronously
    # inside the call; the default 5 s timeout could expire
    # in the CALLER while the termination completes and is
    # recorded. 30 s covers a nested shutdown stack.
    GenServer.call(__MODULE__, {:request_stop, child_id, cause}, 30_000)
  end

  @doc """
  Place or lift a hold on a live node (Pedram-route
  redesign, step 4; spec §7.3, rung L2).

  The hold is pushed into the node's ChildS3 and this call
  returns only after the push is acked, so `:ok` means the
  hold is IN FORCE: the node's valve refuses admissions
  with `{:error, :suspended}` while it stands, and the node
  otherwise lives — it measures, forecasts, settles. The
  placement is audit-recorded (`:node_hold_placed` /
  `:node_hold_lifted`) after the ack. An unknown node
  answers `{:error, :not_found}`; a node whose termination
  has begun answers `{:error, :child_terminating}` and no
  hold is recorded — a hold that is not in force is not
  written into the record as if it were.

  Holds are placed and lifted only by the intervention
  ladder (`Cybernetic.VSM.Node.Intervention`); this seam
  executes, it does not decide.
  """
  @spec set_hold(String.t(), boolean()) ::
          :ok | {:error, :not_found} | {:error, :child_terminating}
  def set_hold(child_id, held) when is_binary(child_id) and is_boolean(held) do
    GenServer.call(__MODULE__, {:set_hold, child_id, held}, 30_000)
  end

  @doc "Request a child's self-stop (cast from its own S3; never blocks the tree)."
  @spec self_stop(String.t(), atom()) :: :ok
  def self_stop(child_id, reason) do
    GenServer.cast(__MODULE__, {:self_stop, child_id, reason})
  end

  @doc "The directory's view of a child: `:live | :terminating | :terminated | :unknown`."
  @spec child_state(String.t()) :: :live | :terminating | :terminated | :unknown
  def child_state(child_id) do
    GenServer.call(__MODULE__, {:child_state, child_id})
  end

  # Server

  @impl true
  def init(_opts) do
    # On a restart, rebuild the directory view from the ETS
    # table (owned by Recursive.Supervisor; it survives this
    # process) and re-monitor every live root: without this,
    # a Lifecycle crash would orphan every live child —
    # unkillable by id, uncleaned at death, and invisible to
    # the ceiling count. A root that died while Lifecycle was
    # down produces an immediate DOWN that cleans its row.
    rows =
      if :ets.info(:vsm_children) != :undefined do
        Map.new(:ets.tab2list(:vsm_children), fn {child_id, pid, purpose, spec} ->
          {child_id,
           %{
             pid: pid,
             purpose: purpose,
             spec: spec,
             parent_id: parent_id_of(spec),
             ref: Process.monitor(pid)
           }}
        end)
      else
        %{}
      end

    {:ok, %{rows: rows, pending: [], recent: [], holds: MapSet.new()}}
  end

  @impl true
  def handle_call(:admit_spawn, _from, state) do
    if population(state) >= @max_population do
      {:reply, {:error, :max_children_reached}, state}
    else
      reservation = %{parent_id: "root", limits: nil}
      {:reply, :ok, %{state | pending: [reservation | state.pending]}}
    end
  end

  def handle_call({:admit_subnode, parent_id, candidate}, _from, state) do
    cond do
      not Map.has_key?(state.rows, parent_id) ->
        {:reply, {:error, :parent_not_live}, state}

      population(state) >= @max_population ->
        {:reply, {:error, :population_ceiling}, state}

      subnode_count(state, parent_id) >= @max_subnodes_per_parent ->
        {:reply, {:error, :max_subnodes_reached}, state}

      subtree_count(state, parent_id) >= @max_subtree ->
        {:reply, {:error, :population_ceiling}, state}

      true ->
        case subdivision_check(state, parent_id, candidate) do
          :ok ->
            reservation = %{parent_id: parent_id, limits: candidate}
            {:reply, :ok, %{state | pending: [reservation | state.pending]}}

          {:error, _reason} = error ->
            {:reply, error, state}
        end
    end
  end

  def handle_call({:children_of, parent_id}, _from, state) do
    {:reply, children_in_rows(state, parent_id), state}
  end

  def handle_call({:subnode_commitments, parent_id}, _from, state) do
    {:reply, commitments_in_rows(state, parent_id), state}
  end

  def handle_call({:register, child_id, root_pid, purpose, spec}, _from, state) do
    ref = Process.monitor(root_pid)
    :ets.insert(:vsm_children, {child_id, root_pid, purpose, spec})
    parent_id = parent_id_of(spec)

    state = %{
      state
      | rows:
          Map.put(state.rows, child_id, %{
            pid: root_pid,
            purpose: purpose,
            spec: spec,
            parent_id: parent_id,
            ref: ref
          }),
        pending: drop_reservation(state.pending, parent_id)
    }

    {:reply, :ok, state}
  end

  def handle_call(:release, _from, state) do
    {:reply, :ok, %{state | pending: drop_reservation(state.pending, nil)}}
  end

  def handle_call({:release, parent_id}, _from, state) do
    {:reply, :ok, %{state | pending: drop_reservation(state.pending, parent_id)}}
  end

  def handle_call({:request_stop, child_id, cause}, _from, state) do
    cond do
      Map.has_key?(state.rows, child_id) ->
        state =
          state
          |> execute_termination(child_id, cause, nil)
          |> cascade_orphans([child_id])

        {:reply, :ok, state}

      recent_outcome(state, child_id) != nil ->
        case recent_outcome(state, child_id) do
          {winner, :termination} ->
            Log.record(:termination_conflict, %{
              child_id: child_id,
              winner: winner,
              loser: cause
            })

            {:reply, {:error, :termination_conflict}, state}

          {_cause, :crash} ->
            # The child died on its own; there was no
            # termination race to lose.
            {:reply, {:error, :not_found}, state}
        end

      true ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call({:set_hold, child_id, held}, _from, state) do
    if Map.has_key?(state.rows, child_id) do
      set_hold_on_live_child(state, child_id, held)
    else
      {:reply, {:error, :not_found}, state}
    end
  end

  defp set_hold_on_live_child(state, child_id, held) do
    case push_hold(child_id, held) do
      :ok ->
        Log.record(if(held, do: :node_hold_placed, else: :node_hold_lifted), %{
          child_id: child_id
        })

        holds =
          if held,
            do: MapSet.put(state.holds, child_id),
            else: MapSet.delete(state.holds, child_id)

        {:reply, :ok, %{state | holds: holds}}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:child_state, child_id}, _from, state) do
    reply =
      cond do
        Map.has_key?(state.rows, child_id) -> :live
        match?({_cause, :termination}, recent_outcome(state, child_id)) -> :terminated
        true -> :unknown
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_cast({:self_stop, child_id, reason}, state) do
    cond do
      Map.has_key?(state.rows, child_id) ->
        state =
          state
          |> execute_termination(child_id, :self_stop, reason)
          |> cascade_orphans([child_id])

        {:noreply, state}

      match?({_winner, :termination}, recent_outcome(state, child_id)) ->
        {winner, :termination} = recent_outcome(state, child_id)

        Log.record(:termination_conflict, %{
          child_id: child_id,
          winner: winner,
          loser: :self_stop
        })

        {:noreply, state}

      true ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Enum.find(state.rows, fn {_id, row} -> row.ref == ref end) do
      {child_id, _row} ->
        :ets.delete(:vsm_children, child_id)

        Log.record(:child_died, %{
          child_id: child_id,
          reason: inspect(reason)
        })

        state = %{
          state
          | rows: Map.delete(state.rows, child_id),
            recent: remember(state.recent, child_id, :child_died, :crash),
            holds: MapSet.delete(state.holds, child_id)
        }

        {:noreply, cascade_orphans(state, [child_id])}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  # Terminate a child from outside its tree, delete its
  # directory row, and record the outcome — in that order,
  # from this survivor process. Termination executes
  # synchronously inside the handler, so requests serialize
  # on this process's mailbox: there is no in-flight state
  # to track. If the child already died on its own (the
  # DOWN is still queued), the outcome is recorded as a
  # death, not attributed to the termination cause — the
  # confirmation records are the load-bearing ones and
  # their causes must be true.
  defp execute_termination(state, child_id, cause, self_stop_reason) do
    row = Map.fetch!(state.rows, child_id)

    Process.demonitor(row.ref, [:flush])

    outcome =
      try do
        DynamicSupervisor.terminate_child(Cybernetic.VSM.Recursive.DynamicSup, row.pid)
      catch
        :exit, _ -> {:error, :not_found}
      end

    :ets.delete(:vsm_children, child_id)

    recent =
      case outcome do
        :ok ->
          payload =
            %{child_id: child_id, cause: cause}
            |> then(fn p ->
              if self_stop_reason, do: Map.put(p, :reason, self_stop_reason), else: p
            end)

          Log.record(:child_terminated_confirmed, payload)
          close_improvement_windows(row, child_id)
          Logger.info("Child VSM #{child_id} terminated (#{cause})")
          remember(state.recent, child_id, cause, :termination)

        {:error, :not_found} ->
          Log.record(:child_died, %{
            child_id: child_id,
            reason: "already_dead_when_termination_executed"
          })

          remember(state.recent, child_id, :child_died, :crash)
      end

    %{
      state
      | rows: Map.delete(state.rows, child_id),
        recent: recent,
        holds: MapSet.delete(state.holds, child_id)
    }
  end

  # Step 5: a termination that actually executes is the
  # final end of the unit's incarnation, so its persisted
  # open improvement windows close here, from the survivor,
  # in the same step as the confirmation — the organ itself
  # no longer closes them at shutdown, because a shutdown
  # that is not a termination is a restart-to-come and its
  # windows resume. A child already dead when the
  # termination executes (the {:error, :not_found} outcome
  # above) is NOT closed: its death was a crash, and a
  # respawn resumes its windows. Legacy rows (no Config in
  # the retained spec) have no organ and nothing to close.
  defp close_improvement_windows(row, child_id) do
    case row.spec do
      %{config: %Config{} = config} ->
        Improvement.close_persisted_windows(config, child_id)

      _other ->
        :ok
    end
  end

  # Push a hold into the node's ChildS3 (the set_hold/2
  # seam's in-force step, orchestrated here for the same
  # reason the amendment push is orchestrated by its
  # caller: ChildS3 never calls Lifecycle synchronously —
  # its self-stop is a cast — so this call closes no cycle).
  # A node whose S3 cannot be reached, or that refuses
  # because its termination has begun, answers
  # :child_terminating and the caller records nothing.
  defp push_hold(child_id, held) do
    case Recursive.whereis(child_id, :s3) do
      nil ->
        {:error, :child_terminating}

      s3 ->
        try do
          ChildS3.set_hold(s3, held)
        catch
          :exit, _ -> {:error, :child_terminating}
        end
    end
  end

  # Retire every live sub-node of a dead node, leaves
  # first, each with cause `:parent_died` and its own
  # records — the step-2 cascade rule (spec §5.5). The
  # recursion covers depth below the orphans (structurally
  # impossible past depth 2, but the rule is stated
  # generally: a cascade never leaves a live descendant of
  # a dead node behind, and never promotes one to root —
  # the orphan's row is deleted by its termination, not
  # re-parented).
  defp cascade_orphans(state, dead_ids) do
    orphans =
      state.rows
      |> Enum.filter(fn {_id, row} -> row.parent_id in dead_ids end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    Enum.reduce(orphans, state, fn orphan_id, state ->
      case Map.fetch(state.rows, orphan_id) do
        {:ok, row} ->
          Log.record(:subnode_cascade, %{
            child_id: orphan_id,
            parent_id: row.parent_id,
            cause: :parent_died
          })

          state
          |> execute_termination(orphan_id, :parent_died, nil)
          |> cascade_orphans([orphan_id])

        :error ->
          state
      end
    end)
  end

  # The parentage a spawn spec declares: node children
  # carry their `%Config{}` in the spec, and the config's
  # `parent_id` is the parent node's id (or `"root"` at
  # depth 1). Legacy `spawn_child/2` children carry no
  # config — the parent level itself is their parent.
  defp parent_id_of(spec) when is_map(spec) do
    case Map.get(spec, :config) do
      %Config{parent_id: parent_id} -> parent_id
      _other -> "root"
    end
  end

  defp parent_id_of(_spec), do: "root"

  # Live rows plus reserved slots: the population every
  # ceiling counts.
  defp population(state), do: map_size(state.rows) + length(state.pending)

  # Live sub-nodes of a parent plus its reserved candidates.
  defp subnode_count(state, parent_id) do
    live = state.rows |> Enum.count(fn {_id, row} -> row.parent_id == parent_id end)
    reserved = Enum.count(state.pending, &(&1.parent_id == parent_id))
    live + reserved
  end

  # The size of the subtree rooted at the depth-1 ancestor
  # of `parent_id`, counting live rows and reserved
  # candidates alike.
  defp subtree_count(state, parent_id) do
    root = subtree_root(state, parent_id)

    live =
      Enum.count(state.rows, fn {id, _row} -> subtree_root(state, id) == root end)

    reserved =
      Enum.count(state.pending, fn reservation ->
        subtree_root(state, reservation.parent_id) == root
      end)

    live + reserved
  end

  # The depth-1 ancestor of a node: walk parentage until
  # the parent is the root level itself. A node whose
  # parent is "root" is its own subtree root.
  defp subtree_root(state, node_id) do
    case Map.get(state.rows, node_id) do
      %{parent_id: "root"} -> node_id
      %{parent_id: parent_id} -> subtree_root(state, parent_id)
      nil -> node_id
    end
  end

  defp children_in_rows(state, parent_id) do
    state.rows
    |> Enum.filter(fn {_id, row} -> row.parent_id == parent_id end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  # The §5.3 subdivision check, run inside admission's
  # serialization: the parent's own measured usage is
  # reserved first, then its live sub-nodes' envelope
  # bounds, then its reserved candidates' limits, then
  # the candidate — the sum must fit the parent's
  # operative envelope on every dimension. The parent's
  # organs are read live; a parent whose envelope or
  # measurement cannot be read is going down, and the
  # spawn is refused `:parent_not_live` rather than
  # admitted against a guess.
  defp subdivision_check(state, parent_id, candidate) do
    with {:ok, envelope} <- read_envelope(parent_id),
         {:ok, usage} <- read_usage(parent_id) do
      committed = commitments_in_rows(state, parent_id)
      reserved = reserved_in_pending(state, parent_id)

      exceeded =
        Enum.find(@bound_keys, fn key ->
          usage[key] + committed[key] + reserved[key] + candidate[key] > envelope[key]
        end)

      case exceeded do
        nil -> :ok
        key -> {:error, {:subdivision_exceeded, key}}
      end
    end
  end

  defp read_envelope(node_id) do
    case Recursive.whereis(node_id, :s5) do
      nil ->
        {:error, :parent_not_live}

      s5 ->
        try do
          {:ok, ChildS5.metrics(s5).envelope}
        catch
          :exit, _ -> {:error, :parent_not_live}
        end
    end
  end

  defp read_usage(node_id) do
    case Recursive.whereis(node_id, :s3) do
      nil ->
        {:error, :parent_not_live}

      s3 ->
        try do
          metrics = ChildS3.metrics(s3)

          {:ok,
           %{
             workers: metrics.workers_active,
             memory_mb: metrics.memory_mb,
             rate_limit: metrics.submissions_in_window
           }}
        catch
          :exit, _ -> {:error, :parent_not_live}
        end
    end
  end

  # The summed envelope bounds of a parent's live
  # sub-nodes, per dimension (0 where a dimension is
  # absent). A sub-node whose S5 cannot be read — it is
  # restarting as a unit or dying — is counted at its
  # founding limits from the retained config, never at
  # zero: commitments fail closed.
  defp commitments_in_rows(state, parent_id) do
    zero = Map.new(@bound_keys, &{&1, 0})

    state.rows
    |> Enum.filter(fn {_id, row} -> row.parent_id == parent_id end)
    |> Enum.reduce(zero, fn {child_id, row}, acc ->
      bounds = row_bounds(state, child_id, row)
      Map.new(@bound_keys, fn key -> {key, acc[key] + Map.get(bounds, key, 0)} end)
    end)
  end

  defp row_bounds(_state, child_id, row) do
    case read_envelope(child_id) do
      {:ok, envelope} ->
        envelope

      {:error, :parent_not_live} ->
        case row.spec do
          %{config: %Config{} = config} ->
            Map.merge(%{workers: 10, rate_limit: 100, memory_mb: 256}, config.s3_budgets)

          _other ->
            %{}
        end
    end
  end

  # The summed candidate limits of a parent's reserved
  # (admitted, not yet registered) spawns.
  defp reserved_in_pending(state, parent_id) do
    zero = Map.new(@bound_keys, &{&1, 0})

    state.pending
    |> Enum.filter(&(&1.parent_id == parent_id and is_map(&1.limits)))
    |> Enum.reduce(zero, fn reservation, acc ->
      Map.new(@bound_keys, fn key -> {key, acc[key] + Map.get(reservation.limits, key, 0)} end)
    end)
  end

  # Free one reservation: the most recent for `parent_id`,
  # or the most recent overall when `parent_id` is nil
  # (the depth-1 release). No matching reservation is a
  # no-op — the pre-step-2 counter clamped at zero the
  # same way.
  defp drop_reservation(pending, parent_id) do
    index =
      Enum.find_index(pending, fn reservation ->
        parent_id == nil or reservation.parent_id == parent_id
      end)

    case index do
      nil -> pending
      i -> List.delete_at(pending, i)
    end
  end

  # The remembered outcome for a child: {cause, kind} with
  # kind :termination | :crash, or nil. A crash is not a
  # termination race and never produces a conflict.
  defp recent_outcome(state, child_id) do
    case List.keyfind(state.recent, child_id, 0) do
      {^child_id, cause, kind} -> {cause, kind}
      nil -> nil
    end
  end

  defp remember(recent, child_id, cause, kind) do
    [{child_id, cause, kind} | List.keydelete(recent, child_id, 0)]
    |> Enum.take(@recent_cap)
  end
end

defmodule Cybernetic.VSM.Recursive.ChildVSM do
  @moduledoc """
  A child VSM instance: a System 1 unit embedding its own
  subsystems 3 (ChildS3, control) and 5 (ChildS5, policy) —
  the adopted recursion spec (Q-46). There is no embedded S1
  (the unit IS the operation; its operational capacity is the
  Task.Supervisor) and no embedded S2 (coordination is a
  between-units function of the parent level).

  Children spawned from a `%Cybernetic.VSM.Node.Config{}`
  (the node foundation, step 2) additionally carry an
  embedded S4 (`Cybernetic.VSM.Recursive.ChildS4`, per
  `docs/CHILD-SYSTEM-4-SPEC.md` — activated for the SDLC
  class by the owner's 2026-12-04 ruling), the improvement
  organ (`Cybernetic.VSM.Node.Improvement`, Pedram-route
  step 3), and, when its workload module is startable,
  the workload process. Legacy `spawn_child/2` children
  keep the exact Q-46 tree below: no S4, no workload, no
  improvement organ.

  Children, in start order:

  1. `ChildS5` — validates the grant in its init; a refused
     grant fails the whole start before anything else runs.
  2. `ChildS3` — measurement, the violation ladder and gate,
     and the admission valve.
  3. `ChildS4` — node children only: scan + model + forecast
     into ChildS3's per-cycle settlement.
  4. The workload process — node children with a startable
     workload module only.
  5. The bus consumer — bus-enabled node children only
     (`Cybernetic.VSM.Node.BusConsumer`, Track E): consumes
     the node's own AMQP work queue into the workload's
     cycle.
  6. The improvement organ — node children only
     (`Cybernetic.VSM.Node.Improvement`): analyzes the
     unit's recorded performance and applies scored,
     rollback-armed improvements through ChildS5.
  7. `Task.Supervisor` — the unit's operational capacity,
     unnamed (reached by pid through this root), with
     `max_children` at the constitutional ceiling as a
     backstop; the operative worker bound lives in ChildS3.

  Strategy `:one_for_all`: a child's organs live and die
  together — the death of any of them restarts the whole
  unit, which under the spec is the unit failing as a unit.
  A ChildVSM still exposes no spawn API of its own: the
  depth-2 spawn seam is `Cybernetic.VSM.Node.Spawner`,
  orchestrated by the unit's workload (the parent's S5
  decides, its S3's subdivision state constrains — spec
  §5.4), and sub-nodes are hosted flat by Lifecycle beside
  their parent, not nested under this supervisor.
  """
  use Supervisor
  require Logger

  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  # Constitutional ceiling for the Task.Supervisor backstop
  # (the operative worker bound is ChildS3's, from the grant).
  @worker_ceiling 100

  def start_link(opts) do
    name = Keyword.get(opts, :name)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    child_id = Keyword.get(opts, :child_id)
    grant = Keyword.get(opts, :grant)
    spec = Keyword.get(opts, :spec) || %{}
    config = Map.get(spec, :config)

    Logger.info("Initializing child VSM #{child_id} under grant: #{inspect(grant)}")

    children =
      [
        # Embedded S5 — Policy. Validates the grant at start;
        # holds the envelope; decides amendments and work
        # authorization. Node children (spawned from a Config)
        # also carry their belief namespace so the operative
        # envelope persists and restores across restarts
        # (Pedram-route step 5, spec §8); legacy children get
        # no namespace and keep the exact pre-step-5 behavior.
        {Cybernetic.VSM.Recursive.ChildS5,
         name: Recursive.via(child_id, :s5),
         child_id: child_id,
         grant: grant,
         belief_namespace: belief_namespace_for(config)},

        # Embedded S3 — Control. Measures the child's own
        # subtree (rooted here — self() is the ChildVSM pid),
        # runs the violation ladder and gate, and is the sole
        # admission valve for work.
        {Cybernetic.VSM.Recursive.ChildS3,
         name: Recursive.via(child_id, :s3),
         child_id: child_id,
         quotas: grant.limits,
         cohesion_ceiling: Map.get(grant, :cohesion_ceiling),
         root_pid: self(),
         check_interval_ms: Keyword.get(opts, :governor_check_interval_ms, 5_000)}
      ] ++
        node_organs(config, child_id) ++
        [
          # Operational capacity — unnamed; reached by pid through
          # this root's which_children. max_children is the
          # constitutional ceiling as backstop only.
          {Task.Supervisor, max_children: @worker_ceiling}
        ]

    Supervisor.init(children, strategy: :one_for_all)
  end

  # The belief namespace a node's ChildS5 persists its
  # operative envelope under (Pedram-route step 5). Legacy
  # children (no Config) get nil: no persistence, no restore,
  # no restore records — the founding envelope is all they
  # ever run under.
  #
  # Widening boundary (slice-7 host proof, 2026-12-12): a
  # legacy `spawn_child/2` child without a `%Node.Config{}`
  # therefore also gets no widening persistence — a widened
  # envelope does not survive restart and fails safe to
  # founding, with no clamp/restore record. Production fleet
  # children always carry a Config (Node.Supervisor.spawn_node/1)
  # and persist/restore normally. This is by design, not a
  # widening defect; do not widen legacy children expecting
  # durability.
  defp belief_namespace_for(nil), do: nil

  defp belief_namespace_for(%Cybernetic.VSM.Node.Config{} = config) do
    Cybernetic.VSM.Node.Beliefs.namespace(config)
  end

  # The node organs (foundation step 2): present only when the
  # child was spawned from a %Cybernetic.VSM.Node.Config{} —
  # legacy spawn_child/2 children keep the exact Q-46 tree
  # (S5, S3, Task.Supervisor; no S4, no workload), which is
  # what the Child S4 spec's kill test requires.
  #
  # ChildS4 starts whenever a config is present. The workload
  # process starts only when the config's workload module can
  # actually be started (a contract-only module — step 1's
  # stubs — leaves the node organ-less, by design).
  defp node_organs(nil, _child_id), do: []

  defp node_organs(config, child_id) do
    s4 =
      {Cybernetic.VSM.Recursive.ChildS4,
       name: Recursive.via(child_id, :s4),
       child_id: child_id,
       feed: Map.get(config.target, :feed),
       belief_namespace: config.belief_namespace}

    workload =
      if startable_workload?(config.workload) do
        [{config.workload, name: Recursive.via(child_id, :workload), config: config}]
      else
        []
      end

    # The improvement organ (Pedram-route step 3): present
    # for every node child, contract-only workloads
    # included — it is driven per cycle by whatever
    # orchestration the node has, and applies only through
    # the unit's own ChildS5.
    improvement =
      {Cybernetic.VSM.Node.Improvement,
       name: Recursive.via(child_id, :improvement), child_id: child_id, config: config}

    [s4] ++ workload ++ bus_consumer(config, child_id) ++ [improvement]
  end

  # The node's bus consumer (Track E): present only when
  # the node's target opts into the AMQP bus
  # (`Cybernetic.VSM.Node.Bus.enabled?/1`). It consumes the
  # node's own work queue and buffers items for the
  # workload's cycle; with the bus off the tree is exactly
  # the pre-bus tree. The consumer idles without a broker
  # (retry timer, never a crash), so its presence cannot
  # fail the node's :one_for_all start in AMQP-disabled
  # environments.
  defp bus_consumer(config, child_id) do
    if Cybernetic.VSM.Node.Bus.enabled?(config) do
      [
        {Cybernetic.VSM.Node.BusConsumer, name: Recursive.via(child_id, :bus), node_id: child_id}
      ]
    else
      []
    end
  end

  defp startable_workload?(module) when is_atom(module) and not is_nil(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :start_link, 1)
  end

  defp startable_workload?(_other), do: false
end

defmodule Cybernetic.VSM.Recursive.ChildS3 do
  @moduledoc """
  The embedded 3 of a child VSM: control.

  Three instruments, all mechanized:

  - **Measurement.** Every check walks the child's supervision
    subtree (rooted at the ChildVSM) accumulating a SET of
    pids — every process counted once — and sums
    `Process.info(:memory)` over it. (The pre-Q-46 governor's
    list walk counted every nested supervisor twice; bar (b)'s
    enforcement fired on the inflated figure.) Coverage is
    every process reachable by recursive
    `Supervisor.which_children/1` from the root at the sample
    instant; processes a task spawns unlinked are outside the
    tree and outside coverage.
  - **The violation ladder and gate.** A sample above the
    memory bound is a violation; violations count
    CONSECUTIVELY (a clean sample resets the count). The
    admission gate closes at the 1st consecutive violation and
    reopens at the first clean sample. At the 4th consecutive
    violation S3 records its intent and sends an asynchronous
    self-stop request to `Recursive.Lifecycle` — it never
    blocks on its own tree's death.
  - **The admission valve.** `admit/2` is the only path that
    starts work in the child: ChildS5 authorization first,
    then the valve — gate, sliding-window (1 s) rate, live
    worker occupancy — then the task start, the only
    task-start call on a child's Task.Supervisor in the tree.
    The operative worker bound lives here (not in the
    Task.Supervisor's init-fixed `max_children`), so an
    adopted amendment moves it on a running child; a reduction
    below occupancy refuses admissions and kills no task.
  - **The hold (Pedram-route redesign, step 4).** The
    intervention ladder's L2 rung places a hold on the node
    through `Cybernetic.VSM.Recursive.Lifecycle.set_hold/2`,
    which pushes it here: while the hold stands the valve
    refuses every admission with `{:error, :suspended}` —
    checked after authorization, before the gate — and the
    unit otherwise lives: it measures, forecasts, settles.
    The flag is local state set only by that push; nothing
    inside the unit sets or lifts it. Step 5 adds one
    reader: at start, the flag is re-derived from the audit
    record — a hold whose placement was never followed by
    a lift or a termination still stands across a restart
    that is not a termination (a crash, a host restart);
    a termination closes it, as step 4 specified.
  - **Restored bounds (step 5).** The valve's bounds start
    as ChildS5's envelope bound keys — identical to the
    grant quotas at founding, and the restored envelope's
    bounds after a restart, so the valve and the policy
    organ never disagree about the operative limits.
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  # Full-path aliases, as in Recursive.Supervisor above
  # (the Q-19 phantom bar reads brace prefixes as names).
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Lifecycle
  alias Cybernetic.VSM.Recursive.Supervisor

  @kill_after_violations 4
  @window_ms 1_000

  # The ratchet floor (see ChildS5, which owns it): the
  # smallest `rate_limit` the valve will run under.
  @min_rate_limit 10

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Admit work to the child through the valve.

  `work` is a 0-arity function, started as a task on the
  child's Task.Supervisor only after ChildS5 authorization
  and the valve checks pass. The returned `Task.t()` is an
  identity handle: the task is owned by ChildS3
  (`async_nolink`), so a caller must NOT `Task.await/1` it —
  results are observable through the work's own effects and
  the child's metrics. Returns:

  - `{:ok, task}` — admitted and started
  - `{:deny, :parent_policy}` / `{:deny, :policy_error, reason}` /
    `{:deny, :envelope, bound}` — ChildS5 authorization denied
    (returned verbatim; no task exists)
  - `{:error, :gate_closed}` — the violation gate is closed
  - `{:error, :suspended}` — the intervention ladder's hold
    stands on this node (step 4; see the moduledoc)
  - `{:error, :rate_limited}` — the 1 s window is full
  - `{:error, :worker_limit}` — live occupancy is at the
    operative worker bound
  - `{:error, :invalid_work}` — `work` is not a 0-arity function

  `admit/2` offers the work unkinded (`kind: nil`).
  """
  @spec admit(GenServer.server(), (-> term())) ::
          {:ok, Task.t()}
          | {:deny, atom()}
          | {:deny, :policy_error, term()}
          | {:deny, :envelope, atom()}
          | {:error, atom()}
  def admit(server, work) when is_function(work, 0) do
    admit(server, work, nil)
  end

  def admit(_server, _work), do: {:error, :invalid_work}

  @doc """
  Admit work of a named worker kind (producing-S1 build).

  Same valve as `admit/2`, with the offered `kind` (a
  `Cybernetic.VSM.Node.Worker` kind, or `nil`) carried into
  the authorization snapshot: when the child's envelope
  carries a worker-kind allowance, ChildS5 authorizes the
  kind as an envelope bound and an unlisted kind — or
  unkinded work — is denied
  `{:deny, :envelope, :worker_kind}`. With no allowance in
  the envelope the kind is inert and admission behaves
  exactly as `admit/2`.
  """
  @spec admit(GenServer.server(), (-> term()), atom() | nil) ::
          {:ok, Task.t()}
          | {:deny, atom()}
          | {:deny, :policy_error, term()}
          | {:deny, :envelope, atom()}
          | {:error, atom()}
  def admit(server, work, kind)
      when is_function(work, 0) and (is_nil(kind) or is_atom(kind)) do
    GenServer.call(server, {:admit, work, kind})
  end

  def admit(_server, _work, _kind), do: {:error, :invalid_work}

  @doc "ChildS3's own state: measurement, ladder, gate, valve (metrics source)."
  @spec metrics(GenServer.server()) :: map()
  def metrics(server) do
    GenServer.call(server, :metrics)
  end

  @doc """
  Settle one work-cycle with a ChildS4 forecast as an input
  (the §4 homeostat decision of
  `docs/CHILD-SYSTEM-4-SPEC.md`).

  ChildS3 settles: the forecast changes its information, not
  its authority. A forecast is settled only when it is this
  child's, for a cycle newer than the last settled cycle,
  with a known recommendation. Returns:

  - `{:settled, :hold}` — the forward trajectory stands
  - `{:settled, {:tighten, bounds}}` — settled with a
    narrowing the CALLER executes through
    `ChildS5.tighten/2` (ChildS5 never calls ChildS3, and
    ChildS3 does not push its own bounds; the orchestration
    rule is the caller's, as with every amendment)
  - `{:settled, :amendment_proposed}` — the settled
    trajectory needs envelope the child does not have; the
    forecast's amendment is recorded with the settlement and
    the caller executes the amendment outcome (the
    self-amendment seam when the child's cohesion frame
    carries room for the ask, else the proposal on the
    existing parent path — Pedram-route redesign, step 1)
  - `{:rejected, reason}` — `:foreign_forecast`,
    `:stale_forecast`, `:invalid_forecast`,
    `:invalid_tighten`, or `:child_terminating`. Rejection is
    a settlement outcome, recorded like any other; ChildS4
    cannot compel, bypass, or retry a refusal into acceptance.

  Every call — settled or rejected — is written to the audit
  log, so an unanswered forecast is visible as an absence
  (the spec's homeostat-liveness bar).
  """
  @spec settle_cycle(GenServer.server(), map()) ::
          {:settled, :hold | {:tighten, map()} | :amendment_proposed}
          | {:rejected, atom()}
  def settle_cycle(server, forecast) do
    GenServer.call(server, {:settle_cycle, forecast})
  end

  @doc """
  Push adopted bounds into the valve (the amendment
  protocol's in-force step). Refused with
  `{:error, :child_terminating}` once this child's
  termination has begun.
  """
  @spec set_bounds(GenServer.server(), map()) :: :ok | {:error, :child_terminating}
  def set_bounds(server, bounds), do: set_bounds(server, bounds, :parent)

  @doc """
  Push bounds under a contraction stamp and an envelope
  sequence. `:parent` is the legacy unstamped parent
  push: under a standing contraction it installs
  founding bounds only. `{:self, generation, epoch,
  seq, txn}` is a self-amendment push and `{:parent,
  generation, epoch, seq, txn}` a stamped parent push:
  both revalidated HERE, when the handler runs — not
  when the caller queued them — refused
  `:widening_killed` if a kill or rollback invalidated
  the stamp, and refused `:stale_convergence` if the
  envelope sequence moved (a cancellation unwind or
  newer adoption superseded the envelope being pushed;
  a delayed ordinary push must never resurrect
  cancelled bounds over the converged valve). The
  outcome is reported to ChildS5 by transaction, in
  handler order, so a refused predecessor is unwound
  and successors rebased before any later cleanup can
  restore its envelope. `{:restore, generation, epoch,
  seq}` is a cleanup re-push naming the sequence of
  the envelope ChildS5 actually installed: under a
  standing contraction it installs this organ's OWN
  founding bounds — the caller-supplied fallback is
  never trusted, because a fallback chosen before a
  kill can itself be widened — under a moved sequence
  it is refused, the newer envelope owning the valve,
  and under an obsolete stamp with no contraction
  standing it is refused outright: a retired cleanup
  must not contract legitimate post-resume authority.
  Convergence pushes follow the same rule.
  """
  @spec set_bounds(GenServer.server(), map(), term()) ::
          :ok | {:error, :child_terminating | :widening_killed | :stale_convergence}
  def set_bounds(server, bounds, guard) do
    GenServer.call(server, {:set_bounds, bounds, guard})
  end

  @doc """
  Verify this organ stands at its founding bounds under
  contraction stamp `{generation, epoch}` (the S3 half of
  two-organ contraction verification). Records the stamp
  when verified; a kill/cancel/cleanup is not complete
  until BOTH organs verify.
  """
  @spec verify_contraction(GenServer.server(), {integer() | nil, integer()}) ::
          :ok | {:error, {:not_at_founding, map()}}
  def verify_contraction(server, stamp) do
    GenServer.call(server, {:verify_contraction, stamp})
  end

  @doc """
  Set or clear the intervention hold (the push behind
  `Cybernetic.VSM.Recursive.Lifecycle.set_hold/2`, which is
  the seam the ladder calls — this function is its
  in-force step, not a second entrance). While the hold
  stands, the valve refuses admissions with
  `{:error, :suspended}`. Refused with
  `{:error, :child_terminating}` once this child's
  termination has begun, so the caller records no hold that
  is not in force.
  """
  @spec set_hold(GenServer.server(), boolean()) :: :ok | {:error, :child_terminating}
  def set_hold(server, held) when is_boolean(held) do
    GenServer.call(server, {:set_hold, held})
  end

  # Server

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :check_interval_ms, 5_000)
    Process.send_after(self(), :check_resources, interval)
    child_id = Keyword.get(opts, :child_id)

    # This organ's own founding bounds (the grant
    # quotas): the only target a stale-stamp cleanup
    # restore may install, decided here, never supplied
    # by the caller.
    founding_bounds =
      Map.take(Keyword.get(opts, :quotas) || %{}, [:workers, :rate_limit, :memory_mb])

    # Scope stamp captured before the envelope read and
    # carried in state: revalidation after the read, and
    # again at install, checks progression of events
    # that applied to THIS child's scope — a kill and
    # owner resume both completing during the read retire
    # the widened envelope the read returned, and this
    # start installs founding only. Global movement from
    # an unrelated scope governs nothing here.
    init_scope_stamp = Cybernetic.Goldrush.Widening.scope_stamp(child_id)

    bounds =
      if Cybernetic.Goldrush.Widening.contracted?(child_id) do
        founding_bounds
      else
        restored =
          restored_bounds(
            child_id,
            Keyword.get(opts, :quotas),
            Keyword.get(opts, :cohesion_ceiling)
          )

        if Cybernetic.Goldrush.Widening.contracted?(child_id) or
             Cybernetic.Goldrush.Widening.scope_stamp(child_id) != init_scope_stamp do
          founding_bounds
        else
          restored
        end
      end

    # Install-time revalidation: the scope stamp is
    # checked once more at the moment the bounds become
    # this organ's state, narrowing the window between
    # the post-read check and install; the registration
    # handshake validates ChildS5's carried init stamp
    # for whatever still slips between install and
    # registration.
    bounds =
      if Cybernetic.Goldrush.Widening.contracted?(child_id) or
           Cybernetic.Goldrush.Widening.scope_stamp(child_id) != init_scope_stamp do
        founding_bounds
      else
        bounds
      end

    {:ok,
     %{
       # Standing-fence enforcement at init: under a kill
       # fence or contraction marker the valve starts at
       # founding bounds only, whatever envelope ChildS5
       # or persisted belief would otherwise hand it — a
       # verified contraction must not resurrect widened
       # authority through an organ restart.
       bounds: bounds,
       init_scope_stamp: init_scope_stamp,
       child_id: child_id,
       founding_bounds: founding_bounds,
       contraction_stamp: nil,
       root_pid: Keyword.get(opts, :root_pid),
       check_interval_ms: interval,
       violations: 0,
       memory_mb: 0.0,
       gate_open: true,
       held: standing_hold?(child_id),
       terminating: false,
       last_settled_cycle: 0,
       submissions: [],
       started_at_ms: System.monotonic_time(:millisecond),
       last_check: System.monotonic_time(:millisecond)
     }}
  end

  @bound_keys [:workers, :rate_limit, :memory_mb]

  # Continuity (Pedram-route step 5): ChildS5 starts before
  # this process in the ChildVSM tree and has already
  # restored (or founded) its envelope; the valve's bounds
  # are that envelope's bound keys, so a restored envelope
  # governs admissions from the first call — not the grant
  # quotas a restart would otherwise silently revert to.
  # At founding the two are identical, so this changes
  # nothing until an envelope has actually moved. When no
  # S5 answers (standalone starts), the quotas stand.
  defp restored_bounds(child_id, quotas, cohesion_ceiling) do
    case Supervisor.whereis(child_id, :s5) do
      nil ->
        raise_rate_limit_to_floor(child_id, quotas, cohesion_ceiling)

      s5 ->
        s5
        |> ChildS5.metrics()
        |> Map.fetch!(:envelope)
        |> Map.take(@bound_keys)
    end
  catch
    :exit, _ -> quotas
  end

  # The valve-side half of the ratchet floor, on the quotas
  # fallback only (no ChildS5 answering): bounds that reach
  # the valve below the floor are raised to it and the
  # raise is recorded under the same event as ChildS5's
  # restore heal, never silent. When ChildS5 answers, its
  # envelope is mirrored EXACTLY — the valve and the policy
  # organ never disagree — and any heal is ChildS5's own,
  # recorded once, at its restore.
  defp raise_rate_limit_to_floor(child_id, bounds, cohesion_ceiling) when is_map(bounds) do
    case Map.get(bounds, :rate_limit) do
      rate_limit when is_integer(rate_limit) and rate_limit < @min_rate_limit ->
        # The heal never exceeds the cohesion ceiling: a
        # frame that budgets rate below the floor keeps
        # the frame's bound, not the floor's.
        ceiling_rate =
          case cohesion_ceiling do
            %{rate_limit: rate} when is_integer(rate) -> rate
            _other -> @min_rate_limit
          end

        healed = min(@min_rate_limit, max(rate_limit, ceiling_rate))

        if healed > rate_limit do
          Log.record(:envelope_bound_raised_to_floor, %{
            child_id: child_id,
            field: :rate_limit,
            from: rate_limit,
            to: healed
          })

          Map.put(bounds, :rate_limit, healed)
        else
          bounds
        end

      _other ->
        bounds
    end
  end

  defp raise_rate_limit_to_floor(_child_id, bounds, _cohesion_ceiling), do: bounds

  # A hold placed by the algedonic ladder (step 4) stands
  # in this process's `held` flag and in the audit record:
  # Lifecycle writes `:node_hold_placed` / `:node_hold_lifted`
  # only after this process acks the push. A restart that
  # is not a termination — a crash, a host restart — leaves
  # no termination record after the placement, so the hold
  # resumes from the record: the latest of placement, lift,
  # and termination for this child decides. A lift or a
  # termination after the placement closes it — the flag
  # dies with the unit it held (step 4), and a respawn
  # after a deliberate retirement starts unheld. Nothing is
  # recorded here; the original placement record stands in
  # the same durable log.
  # Folded incrementally over the log's proven tail
  # (Log.replay_cached/3), one standing verdict per child
  # the record names: a spawn no longer re-decodes the
  # whole chain, and an unprovable cursor reads it in full.
  defp standing_hold?(child_id) do
    case Log.replay_cached(:node_standing_holds, %{}, fn
           %{"type" => type, "payload" => %{"child_id" => id}}, holds
           when type in ["node_hold_placed", "node_hold_lifted", "child_terminated_confirmed"] ->
             Map.put(holds, id, type == "node_hold_placed")

           _entry, holds ->
             holds
         end) do
      {:ok, holds} -> Map.get(holds, child_id, false)
      :not_running -> false
    end
  end

  @impl true
  def handle_call(:metrics, _from, state) do
    now = System.monotonic_time(:millisecond)
    window = prune(state.submissions, now)

    {:reply,
     %{
       memory_mb: state.memory_mb,
       violations: state.violations,
       gate_open: state.gate_open,
       held: state.held,
       bounds: state.bounds,
       founding_bounds: state.founding_bounds,
       init_scope_stamp: state.init_scope_stamp,
       contraction_stamp: state.contraction_stamp,
       submissions_in_window: length(window),
       workers_active: active_count(state),
       started_at_ms: state.started_at_ms
     }, %{state | submissions: window}}
  end

  def handle_call({:set_bounds, bounds}, from, state) do
    handle_call({:set_bounds, bounds, :parent}, from, state)
  end

  def handle_call({:set_bounds, bounds, guard}, _from, state) do
    # The amendment push (orchestrated by the calling API —
    # see Recursive.Supervisor.push_bounds/4): adoption is
    # in force when this acks. Bounds are operative
    # immediately; no running task is ever killed by a
    # tightened bound. A push that arrives after this
    # child's termination began is refused. A push whose
    # contraction stamp went stale while it queued is
    # refused at this boundary. Cleanup and convergence
    # messages carry their originating operation's stamp:
    # under a standing contraction they install this
    # organ's own founding bounds — never a caller-chosen
    # fallback, which may carry a widened pre-kill target
    # — and under an obsolete stamp with no contraction
    # standing they act on nothing, so a retired cleanup
    # cannot contract legitimate post-resume authority.
    # Ordinary push outcomes are reported to ChildS5 by
    # transaction from inside this handler, so the report
    # is ordered before any cleanup a later operation
    # sends: a refused predecessor is unwound and its
    # successors rebased in ChildS5, never restored by a
    # successor's cleanup snapshot.
    cond do
      state.terminating ->
        {:reply, {:error, :child_terminating}, state}

      ordinary_push?(guard) and elem(guard, 0) == :self and
          stamp_stale?(state.child_id, guard) ->
        report_push_outcome(state, guard, {:refused, :widening_killed})
        {:reply, {:error, :widening_killed}, state}

      ordinary_push?(guard) and elem(guard, 0) == :parent and
          not stamp_current?(state.child_id, guard) ->
        report_push_outcome(state, guard, {:refused, :widening_killed})
        {:reply, {:error, :widening_killed}, state}

      # Ordinary pushes are sequence-bound exactly like
      # convergence pushes: the stamp alone cannot tell
      # a current envelope from one a cancellation
      # unwind superseded under the same stamp.
      ordinary_push?(guard) and
          elem(guard, 3) != envelope_seq(state.child_id) ->
        report_push_outcome(state, guard, {:refused, :stale_convergence})
        {:reply, {:error, :stale_convergence}, state}

      # Legacy unsequenced guards carry no sequence to
      # check and are refused outright: accepting them
      # would reopen the delayed-push hole.
      legacy_push?(guard) ->
        {:reply, {:error, :stale_convergence}, state}

      # Legacy unstamped parent push under a standing
      # contraction: founding bounds only, never a
      # widened target chosen before the kill.
      guard == :parent and
          Cybernetic.Goldrush.Widening.contracted?(state.child_id) ->
        {:reply, :ok,
         %{
           state
           | bounds: state.founding_bounds,
             contraction_stamp: current_stamp(state.child_id)
         }}

      # Retired cleanup re-push: obsolete originating
      # stamp, no contraction standing. It acts on
      # nothing — installing founding here would contract
      # legitimate post-resume authority in this organ
      # while ChildS5 stands widened.
      match?({:restore, _generation, _epoch, _seq}, guard) and
        not stamp_current?(state.child_id, guard) and
          not Cybernetic.Goldrush.Widening.contracted?(state.child_id) ->
        {:reply, {:error, :stale_convergence}, state}

      match?({:restore, _generation, _epoch, _seq}, guard) and
          (Cybernetic.Goldrush.Widening.contracted?(state.child_id) or
             elem(guard, 3) == nil) ->
        {:reply, :ok,
         %{
           state
           | bounds: state.founding_bounds,
             contraction_stamp: current_stamp(state.child_id)
         }}

      match?({:restore, _generation, _epoch, _seq}, guard) and
          elem(guard, 3) != envelope_seq(state.child_id) ->
        {:reply, {:error, :stale_convergence}, state}

      # Retired convergence push: same rule. A delayed
      # convergence from before a kill, delivered after
      # resume and a legitimate re-widening, must not
      # leave this organ contracted while ChildS5 stands
      # widened.
      match?({:converge, _seq, _generation, _epoch}, guard) and
        not Cybernetic.Goldrush.Widening.guard_valid?(
          state.child_id,
          {elem(guard, 2), elem(guard, 3)}
        ) and
          not Cybernetic.Goldrush.Widening.contracted?(state.child_id) ->
        {:reply, {:error, :stale_convergence}, state}

      # Convergence under a standing contraction with an
      # obsolete stamp: founding bounds stand.
      match?({:converge, _seq, _generation, _epoch}, guard) and
        Cybernetic.Goldrush.Widening.contracted?(state.child_id) and
          not Cybernetic.Goldrush.Widening.guard_valid?(
            state.child_id,
            {elem(guard, 2), elem(guard, 3)}
          ) ->
        {:reply, :ok,
         %{
           state
           | bounds: state.founding_bounds,
             contraction_stamp: current_stamp(state.child_id)
         }}

      # Convergence push after a cancelled transaction was
      # unwound in ChildS5: applies only while it still
      # names ChildS5's latest envelope sequence. A newer
      # adoption moved the sequence, and its own push owns
      # the valve — a delayed convergence must not
      # overwrite it.
      match?({:converge, _seq, _generation, _epoch}, guard) and
          elem(guard, 1) != envelope_seq(state.child_id) ->
        {:reply, {:error, :stale_convergence}, state}

      true ->
        if ordinary_push?(guard), do: report_push_outcome(state, guard, :acked)
        {:reply, :ok, %{state | bounds: bounds}}
    end
  end

  # Report an ordinary push outcome to ChildS5 by
  # transaction identity AND the envelope sequence the
  # push carried — its push generation. A cast, never a
  # call: ChildS5 unwinds/rebases its adoption stack
  # from it, and this handler must not wait on that
  # work. The sequence lets ChildS5 refuse to alias a
  # pre-rebase outcome onto the rebased transaction: a
  # stale acknowledgement acks nothing, while a refusal
  # unwinds the transaction it names.
  defp report_push_outcome(state, guard, outcome) do
    {txn, seq} =
      case guard do
        {_kind, _generation, _epoch, seq, txn} -> {txn, seq}
        _other -> {nil, nil}
      end

    if txn != nil do
      case Supervisor.whereis(state.child_id, :s5) do
        nil -> :ok
        s5 -> GenServer.cast(s5, {:push_outcome, txn, seq, outcome})
      end
    end

    :ok
  end

  def handle_call({:verify_contraction, stamp}, _from, state) do
    cond do
      not stamp_current?(state.child_id, {:verify, elem(stamp, 0), elem(stamp, 1)}) ->
        {:reply, {:error, {:stale_contraction_stamp, stamp}}, state}

      Map.take(state.bounds, @bound_keys) == state.founding_bounds ->
        {:reply, :ok, %{state | contraction_stamp: advance_stamp(state.contraction_stamp, stamp)}}

      true ->
        {:reply, {:error, {:not_at_founding, state.bounds}}, state}
    end
  end

  # ChildS5's latest envelope sequence, published on
  # every envelope change (see ChildS5). Convergence
  # pushes name the sequence they converge to.
  defp envelope_seq(child_id) do
    table = Cybernetic.Goldrush.Widening.fence_table()

    if :ets.info(table) == :undefined do
      nil
    else
      case :ets.lookup(table, {:envelope_seq, child_id}) do
        [{{:envelope_seq, ^child_id}, seq}] -> seq
        [] -> nil
      end
    end
  end

  def handle_call({:set_hold, held}, _from, state) do
    # The hold push (orchestrated by Lifecycle.set_hold/2 —
    # see Recursive.Supervisor's Lifecycle): the hold is in
    # force when this acks. A push that arrives after this
    # child's termination began is refused, so the ladder
    # records no hold that does not stand.
    if state.terminating do
      {:reply, {:error, :child_terminating}, state}
    else
      {:reply, :ok, %{state | held: held}}
    end
  end

  # A stamp is stale for self/cleanup purposes when the
  # fence stands or the stamp no longer matches the
  # current kill generation / rollback epoch.
  defp stamp_stale?(child_id, {:self, generation, epoch, _seq}),
    do: stamp_stale?(child_id, {:restore, generation, epoch, nil})

  defp stamp_stale?(child_id, {:self, generation, epoch, _seq, _txn}),
    do: stamp_stale?(child_id, {:restore, generation, epoch, nil})

  defp stamp_stale?(child_id, {:restore, generation, epoch, _seq}) do
    Cybernetic.Goldrush.Widening.fenced?(child_id) or
      not Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp stamp_current?(child_id, {_kind, generation, epoch}) do
    Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp stamp_current?(child_id, {_kind, generation, epoch, _seq}) do
    Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp stamp_current?(child_id, {_kind, generation, epoch, _seq, _txn}) do
    Cybernetic.Goldrush.Widening.guard_valid?(child_id, {generation, epoch})
  end

  defp ordinary_push?({kind, _generation, _epoch, _seq, _txn}), do: kind in [:self, :parent]
  defp ordinary_push?({kind, _generation, _epoch, _seq}), do: kind in [:self, :parent]
  defp ordinary_push?(_guard), do: false

  defp legacy_push?({kind, _generation, _epoch}), do: kind in [:self, :parent]
  defp legacy_push?(_guard), do: false

  defp current_stamp(child_id) do
    {Cybernetic.Goldrush.Widening.current_generation(),
     Cybernetic.Goldrush.Widening.child_epoch(child_id)}
  end

  # Recorded verification stamps only move forward.
  defp advance_stamp(nil, stamp), do: stamp

  defp advance_stamp({generation, epoch} = recorded, {new_generation, new_epoch} = stamp) do
    if {new_generation || 0, new_epoch} >= {generation || 0, epoch},
      do: stamp,
      else: recorded
  end

  def handle_call({:settle_cycle, forecast}, _from, state) do
    case validate_forecast(forecast, state) do
      :ok ->
        action =
          case forecast.recommendation do
            :hold -> :hold
            :tighten -> {:tighten, forecast.tighten_to}
            :request_amendment -> :amendment_proposed
          end

        Log.record(:s3_settlement, %{
          child_id: state.child_id,
          cycle: forecast.cycle,
          recommendation: forecast.recommendation,
          predicted_demand: forecast.predicted_demand,
          action: settlement_action_name(action)
        })

        {:reply, {:settled, action}, %{state | last_settled_cycle: forecast.cycle}}

      {:error, reason} ->
        Log.record(:s3_settlement_rejected, %{
          child_id: state.child_id,
          reason: reason,
          forecast_child_id: json_safe(forecast_child_id(forecast)),
          forecast_cycle: json_safe(forecast_cycle(forecast))
        })

        {:reply, {:rejected, reason}, state}
    end
  end

  def handle_call({:admit, work, kind}, _from, state) do
    # Order per §3.5: authorization first, then the valve —
    # hold, gate, rate window, live worker occupancy. The
    # hold is the ladder's (§7.3): while it stands, no
    # admission passes, whatever the gate says.
    case authorize(state, kind) do
      :allow ->
        cond do
          state.held ->
            {:reply, {:error, :suspended}, state}

          state.gate_open ->
            valve_and_start(work, state)

          true ->
            {:reply, {:error, :gate_closed}, state}
        end

      {:deny, _} = denial ->
        {:reply, denial, state}

      {:deny, _, _} = denial ->
        {:reply, denial, state}
    end
  end

  @impl true
  def handle_info(:check_resources, state) do
    memory_mb = subtree_memory_mb(state.root_pid)
    state = %{state | memory_mb: memory_mb, last_check: System.monotonic_time(:millisecond)}

    # Push the fresh measurement to ChildS5 (a cast: S5
    # never calls back into S3). This is the usage figure
    # lethal memory amendments are refused against.
    case Supervisor.whereis(state.child_id, :s5) do
      nil -> :ok
      s5 -> ChildS5.usage_sample(s5, memory_mb)
    end

    state =
      if memory_mb > state.bounds.memory_mb do
        violations = state.violations + 1

        Logger.warning(
          "Child VSM #{state.child_id} exceeding memory quota: #{memory_mb}MB > #{state.bounds.memory_mb}MB (consecutive violation #{violations})"
        )

        Log.record(:quota_violation, %{
          child_id: state.child_id,
          memory_mb: memory_mb,
          quota_mb: state.bounds.memory_mb,
          violations: violations
        })

        state = %{state | violations: violations, gate_open: false}

        # Algedonic escalation on the gate-close transition:
        # the child's pain signal leaves on the existing
        # vertical fabric (telemetry [:cybernetic, :algedonic],
        # consumed by the Goldrush algedonic path and the
        # parent's witnesses), attributed by child_id. With no
        # handler attached this is a no-op — the ladder's
        # behavior is unchanged.
        if violations == 1 do
          :telemetry.execute([:cybernetic, :algedonic], %{intensity: 3}, %{
            child_id: state.child_id,
            kind: :quota_violation
          })
        end

        if violations >= @kill_after_violations and not state.terminating do
          Logger.error(
            "Child VSM #{state.child_id} violating memory quota #{violations} consecutive checks, requesting self-stop"
          )

          # Intent record — best-effort witnessing (a cast). The
          # load-bearing confirmation is written by Lifecycle
          # after the death.
          Log.record(:child_terminated, %{
            child_id: state.child_id,
            reason: :memory_quota,
            memory_mb: memory_mb,
            quota_mb: state.bounds.memory_mb,
            violations: violations
          })

          :telemetry.execute([:cybernetic, :algedonic], %{intensity: 9}, %{
            child_id: state.child_id,
            kind: :self_stop,
            reason: :memory_quota
          })

          # Asynchronous self-stop: no synchronous call into
          # any supervisor from inside the tree being stopped.
          Lifecycle.self_stop(state.child_id, :memory_quota)

          %{state | terminating: true}
        else
          state
        end
      else
        # First clean sample: ladder resets, gate reopens.
        %{state | violations: 0, gate_open: true}
      end

    Process.send_after(self(), :check_resources, state.check_interval_ms)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # The §4 settlement's gate: a forecast settles only when it
  # is this child's, newer than the last settled cycle, and
  # shaped as ChildS4 issues it. Anything else is rejected
  # and recorded — ChildS4 holds no power to compel.
  defp validate_forecast(forecast, state) do
    if state.terminating do
      {:error, :child_terminating}
    else
      check_forecast(forecast, state)
    end
  end

  defp check_forecast(forecast, state) do
    with :ok <- forecast_shape(forecast),
         :ok <- forecast_owner(forecast, state),
         :ok <- forecast_freshness(forecast, state) do
      forecast_action(forecast, state)
    end
  end

  defp forecast_shape(forecast) do
    if is_map(forecast) and is_integer(Map.get(forecast, :cycle)) and
         Map.get(forecast, :recommendation) in [:hold, :tighten, :request_amendment] do
      :ok
    else
      {:error, :invalid_forecast}
    end
  end

  defp forecast_owner(forecast, state) do
    if Map.get(forecast, :child_id) == state.child_id do
      :ok
    else
      {:error, :foreign_forecast}
    end
  end

  defp forecast_freshness(forecast, state) do
    if forecast.cycle > state.last_settled_cycle do
      :ok
    else
      {:error, :stale_forecast}
    end
  end

  defp forecast_action(%{recommendation: :tighten} = forecast, state) do
    if valid_tighten?(forecast, state), do: :ok, else: {:error, :invalid_tighten}
  end

  defp forecast_action(%{recommendation: :request_amendment} = forecast, _state) do
    if is_map(Map.get(forecast, :amendment)), do: :ok, else: {:error, :invalid_forecast}
  end

  defp forecast_action(_forecast, _state), do: :ok

  # A tightening may only narrow: every proposed bound a
  # positive integer at or below the operative bound.
  defp valid_tighten?(forecast, state) do
    tighten_to = Map.get(forecast, :tighten_to)

    is_map(tighten_to) and map_size(tighten_to) > 0 and
      Enum.all?(tighten_to, fn {key, value} ->
        is_integer(value) and value > 0 and is_integer(Map.get(state.bounds, key)) and
          value <= Map.get(state.bounds, key)
      end)
  end

  defp settlement_action_name(:hold), do: :hold
  defp settlement_action_name({:tighten, _bounds}), do: :tighten
  defp settlement_action_name(:amendment_proposed), do: :amendment_proposed

  defp forecast_child_id(forecast) when is_map(forecast), do: Map.get(forecast, :child_id)
  defp forecast_child_id(_forecast), do: nil

  defp forecast_cycle(forecast) when is_map(forecast), do: Map.get(forecast, :cycle)
  defp forecast_cycle(_forecast), do: nil

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); a rejected forecast is caller-shaped, so anything
  # that is not already a JSON scalar is recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)

  # Authorization via the child's own S5. The snapshot is
  # gathered here, from S3's own state, and passed in — S5
  # never calls back into S3 (no synchronous cycle).
  defp authorize(state, kind) do
    snapshot = %{
      active: active_count(state),
      window_count: length(prune(state.submissions, System.monotonic_time(:millisecond))),
      memory_mb: state.memory_mb,
      kind: kind
    }

    case Supervisor.whereis(state.child_id, :s5) do
      nil ->
        {:deny, :policy_error, :s5_unavailable}

      s5 ->
        try do
          ChildS5.authorize(s5, snapshot)
        catch
          :exit, _ -> {:deny, :policy_error, :s5_unavailable}
        end
    end
  end

  defp valve_and_start(work, state) do
    now = System.monotonic_time(:millisecond)
    window = prune(state.submissions, now)
    state = %{state | submissions: window}

    cond do
      length(window) >= state.bounds.rate_limit ->
        {:reply, {:error, :rate_limited}, state}

      active_count(state) >= state.bounds.workers ->
        {:reply, {:error, :worker_limit}, state}

      true ->
        case task_sup_pid(state) do
          nil ->
            {:reply, {:error, :task_supervisor_unavailable}, state}

          task_sup ->
            task = Task.Supervisor.async_nolink(task_sup, work)
            {:reply, {:ok, task}, %{state | submissions: [now | window]}}
        end
    end
  end

  # The child's Task.Supervisor, reached by pid through the
  # ChildVSM root (it is registered under no name).
  defp task_sup_pid(state) do
    state.root_pid
    |> Elixir.Supervisor.which_children()
    |> Enum.find_value(fn
      {Task.Supervisor, pid, :supervisor, _} when is_pid(pid) -> pid
      _other -> nil
    end)
  catch
    :exit, _ -> nil
  end

  defp active_count(state) do
    case task_sup_pid(state) do
      nil -> 0
      task_sup -> Elixir.Supervisor.count_children(task_sup).active
    end
  end

  defp prune(submissions, now) do
    Enum.filter(submissions, fn ts -> now - ts < @window_ms end)
  end

  # Sum Process.info(:memory) over the subtree rooted at pid,
  # counted once per process. The walk accumulates a SET:
  # supervisor children are recursed into, and the set absorbs
  # the head-of-recursion add that made the pre-Q-46 list walk
  # count every nested supervisor twice. Recursion follows
  # only children a supervisor reports with type :supervisor,
  # so worker processes are never sent a :which_children call
  # they cannot answer.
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
  defp subtree_pids(root_pid) do
    root_pid
    |> walk(MapSet.new())
    |> MapSet.to_list()
  end

  defp walk(pid, acc) do
    acc = MapSet.put(acc, pid)

    children =
      try do
        Elixir.Supervisor.which_children(pid)
      catch
        :exit, _ -> []
      end

    Enum.reduce(children, acc, fn
      {_id, cpid, :supervisor, _mods}, acc when is_pid(cpid) ->
        walk(cpid, acc)

      {_id, cpid, _type, _mods}, acc when is_pid(cpid) ->
        MapSet.put(acc, cpid)

      _other, acc ->
        acc
    end)
  end
end

defmodule Cybernetic.VSM.Recursive.ChildS5 do
  @moduledoc """
  The embedded 5 of a child VSM: policy.

  ChildS5 holds the child's envelope — the limits it was
  granted — and exercises the authority the grant creates:

  - **Grant validation.** At start, S5 validates the grant
    against the constitutional ceilings and shape rules
    (every bound a positive integer, `rate_limit` included;
    purpose required). A grant that fails is refused: this
    process does not start, the ChildVSM start fails, and
    `spawn_child/2` surfaces `{:error, :grant_refused, reason}`.
    The child's refusal right over its own founding terms is
    the first piece of authority that is mechanized rather
    than asserted.
  - **Amendments.** A parent proposal is adopted or refused
    with named criteria (`:exceeds_ceiling`,
    `:below_current_usage`, `:child_terminating`); adoption
    is defined as *in force* — the operative bounds are
    pushed to ChildS3 and acked before the proposing API
    replies. S5 is the envelope's single writer, and it
    never calls ChildS3: ChildS3 calls S5 synchronously in
    `authorize/2`, so a synchronous return call would close
    a deadlock cycle. The push is therefore orchestrated by
    the caller, and the usage figure a lethal memory
    amendment is refused against is ChildS3's latest
    measurement, PUSHED to S5 on every check tick and every
    authorization — never pulled. The child may also
    tighten its own envelope unilaterally (`tighten/2`); it
    may only narrow, never widen past its grant. Every path
    — bargain, self-amendment, tightening — also refuses a
    `rate_limit` below the ratchet floor
    (`:below_rate_limit_floor`): the bound guards ChildS3's
    burst-shaped admission valve, and sizing it under the
    floor is a mis-sized bound, not a choice any proposer
    may make.
  - **Self-amendment (Pedram-route redesign, step 1).** The
    grant may carry a `cohesion_ceiling` (and
    `cohesion_kinds` for the worker-kind allowance): the
    frame inside which S5 may widen its OWN envelope on its
    own authority, through the same machinery — shape
    validation, named refusals, adoption completed by the
    caller pushing the bounds into ChildS3. The ceiling is
    set by the level above at founding and is amendable
    only from above; purpose and the bound policies are
    never self-amendable (an amendment map carrying them
    fails the shape validation every path shares). A grant
    without the field defaults to zero room — the founding
    envelope IS the ceiling — so a legacy child's widening
    asks stay on the bargain path above, exactly as before.
  - **Subdivision commitments (Pedram-route step 2).** A
    unit with live sub-nodes holds budget it has carved
    out for them (§5.3 of the spec): no envelope path —
    amendment, self-amendment, or tightening — may shrink
    a bound below the summed bounds of its live sub-nodes.
    The refusal is `:subnode_commitments`. The sums are
    computed by the calling client from Lifecycle's
    directory and presented with the ask; this process
    only compares, so the no-return-call discipline holds.
  - **Continuity (Pedram-route step 5).** A node child's
    operative envelope persists in its belief namespace
    (`"s5:envelope"`, written at every adoption through the
    `Node.Beliefs` seam) and is restored at start — exactly
    as recorded, or not at all: a missing, unreadable, or
    invalid record starts the unit at its founding envelope
    with an `:envelope_restore_failed` record, never a
    silent revert and never a merge that could widen past
    the record. The one exception is the ratchet floor: a
    recorded `rate_limit` below it is raised to it at
    restore, recorded as `:envelope_bound_raised_to_floor`
    ahead of the `:envelope_restored` record that carries
    the envelope actually in force. The cohesion ceiling and kinds are
    grant-derived and recomputed at every start; they are
    never persisted, and the restore DOES consult them
    (issue #8): a recorded envelope beyond the ceiling now
    in force is clamped to the frame, on the record
    (`:envelope_restore_clamped`), so a restart never
    restores widening room the parent has since withdrawn.
    Legacy children carry no namespace and none of this.
  - **Authorization.** `authorize/2` decides whether this unit
    may admit work, joining three legs: the parent leg
    (`Pipeline.evaluate/3` over the child's bound policies —
    a single ETS-resident evaluation of each policy's ACTIVE
    version, default-deny; `:deny` denies as
    `:parent_policy`, an evaluation error — including a bound
    policy with no active version — denies as `:policy_error`,
    fail-closed), the kind leg (producing-S1: when the
    envelope carries a worker-kind allowance, the offered
    kind must be in it, else `:envelope` / `:worker_kind`),
    and the envelope leg (the unit must not
    already stand outside its envelope: live occupancy or
    window count beyond the bound denies as `:envelope`).
    All legs must allow. With no bound policy, the decision
    is the envelope leg's alone and is recorded with
    `basis: :envelope_only`. The eval context is filled
    honestly: an internal, unauthenticated principal naming
    the child itself — a parent policy that conditions on
    authenticated principals will deny children, which is
    fail-closed working as designed.
  - **Inspection.** `read_active/1` returns the active
    artifact envelope of a policy, read from the Pipeline at
    evaluation time (a promotion moves the read; a shadow
    version is not served). It is present-tense per read, not
    linearizable, and it decides nothing.
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Worker
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  # Constitutional ceilings: no grant or amendment may exceed
  # them, from any proposer.
  @ceilings %{workers: 100, memory_mb: 2048}
  @bound_keys [:workers, :rate_limit, :memory_mb]

  # The ratchet floor: the smallest `rate_limit` any
  # amendment path may set, and the value a persisted
  # envelope below it is raised to at restore. Admissions
  # arrive in single-cycle bursts against ChildS3's
  # 1-second valve window, so a bound sized to average
  # demand starves every burst past the bound — the Dec-7
  # ratchet halved one node's bound 100 -> 3 in five
  # auto-adopted forecast amendments, and persistence froze
  # it there. 10 sits above the largest observed
  # single-cycle burst (7) with headroom, far below the
  # founding default (100): a floor, not a target.
  @min_rate_limit 10

  # The belief key the operative envelope persists under
  # (Pedram-route step 5, spec §8 requirement 2): written
  # through the Node.Beliefs seam at every adoption, read
  # back at start.
  @envelope_belief_key "s5:envelope"

  # Client API

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
  end

  @doc """
  Validate a grant: purpose required; every limit a positive
  integer; no limit above its constitutional ceiling;
  policies a list of policy ids; `worker_kinds`, when
  present, a non-empty list of known worker kinds
  (producing-S1 build); `cohesion_ceiling`, when present, a
  map over the bound keys with no dimension below the
  founding limit or above its constitutional ceiling, and
  `cohesion_kinds`, when present, a non-empty list of known
  kinds covering the grant's `worker_kinds` (Pedram-route
  redesign, step 1); `tool_acquisition`, when present, a
  boolean (Track B). Used by the parent before the spawn
  and by ChildS5 itself at start — a grant that passes one
  layer and fails the other is still refused.
  """
  @spec validate_grant(map()) :: :ok | {:error, atom()}
  def validate_grant(grant) do
    # A non-map grant is refused, not crashed on: the
    # refusal shape is the contract at every entry point.
    grant = if is_map(grant), do: grant, else: %{}
    limits = Map.get(grant, :limits) || %{}
    policies = Map.get(grant, :policies) || []

    cond do
      not valid_purpose?(Map.get(grant, :purpose)) ->
        {:error, :purpose_required}

      true ->
        grant_terms_error(grant, limits, policies)
    end
  end

  defp grant_terms_error(grant, limits, policies) do
    cond do
      not valid_limits?(limits) ->
        {:error, :invalid_limits}

      limits.workers > @ceilings.workers or limits.memory_mb > @ceilings.memory_mb ->
        {:error, :exceeds_ceiling}

      not valid_policies?(policies) ->
        {:error, :invalid_policies}

      not valid_worker_kinds?(Map.get(grant, :worker_kinds)) ->
        {:error, :invalid_worker_kinds}

      true ->
        frame_terms_error(grant, limits)
    end
  end

  # The frame terms of a grant: the cohesion ceiling and
  # kinds (Pedram-route step 1) and the tool-acquisition
  # allowance (Track B) — the parts of the grant that
  # bound what the node may become, checked after the
  # base terms.
  defp frame_terms_error(grant, limits) do
    cond do
      not valid_cohesion_ceiling?(Map.get(grant, :cohesion_ceiling), limits) ->
        {:error, :invalid_cohesion_ceiling}

      not valid_cohesion_kinds?(grant) ->
        {:error, :invalid_cohesion_kinds}

      not valid_tool_acquisition?(Map.get(grant, :tool_acquisition)) ->
        {:error, :invalid_tool_acquisition}

      true ->
        :ok
    end
  end

  defp valid_worker_kinds?(nil), do: true

  defp valid_worker_kinds?(kinds) when is_list(kinds) do
    kinds != [] and Enum.all?(kinds, &(&1 in Worker.kinds()))
  end

  defp valid_worker_kinds?(_other), do: false

  # The cohesion ceiling is a frame, not a second grant: a
  # dimension below the founding limit would found the
  # child already outside its own frame, and a dimension
  # above the constitutional ceiling would let
  # self-amendment outrun the constitution. rate_limit has
  # no constitutional ceiling, so its frame is bounded by
  # the founding limit alone.
  defp valid_cohesion_ceiling?(nil, _limits), do: true

  defp valid_cohesion_ceiling?(ceiling, limits) when is_map(ceiling) do
    keys = Map.keys(ceiling)

    Enum.all?(keys, &(&1 in @bound_keys)) and
      Enum.all?(keys, fn k ->
        v = ceiling[k]
        is_integer(v) and v >= limits[k] and v <= Map.get(@ceilings, k, v)
      end)
  end

  defp valid_cohesion_ceiling?(_other, _limits), do: false

  # The cohesion kinds must cover the founding allowance:
  # a frame narrower than the envelope it frames would make
  # the child's current state a violation of its own frame.
  defp valid_cohesion_kinds?(grant) do
    case Map.get(grant, :cohesion_kinds) do
      nil ->
        true

      kinds when is_list(kinds) ->
        valid_worker_kinds?(kinds) and
          covers_grant_kinds?(kinds, Map.get(grant, :worker_kinds))

      _other ->
        false
    end
  end

  defp covers_grant_kinds?(_cohesion_kinds, nil), do: true

  defp covers_grant_kinds?(cohesion_kinds, grant_kinds) when is_list(grant_kinds) do
    Enum.all?(grant_kinds, &(&1 in cohesion_kinds))
  end

  defp covers_grant_kinds?(_cohesion_kinds, _other), do: false

  # The tool-acquisition allowance is a boolean when it is
  # carried at all; an absent key is the legacy grant (no
  # allowance in force, the default ceiling).
  defp valid_tool_acquisition?(nil), do: true
  defp valid_tool_acquisition?(value), do: is_boolean(value)

  @doc """
  Decide an amendment proposal (called by
  `Recursive.Supervisor.scale_child/2`, which completes
  the adoption by pushing the bounds into ChildS3).
  Returns `{:ok, envelope, previous_envelope, child_id,
  envelope_seq, txn}` when adopted locally — the
  sequence names this envelope for the ChildS3 push, so
  a push delayed past a cancellation unwind or a newer
  adoption is refused there instead of resurrecting
  superseded bounds, and the transaction names this
  adoption on the organ's stack, so its cleanup unwinds
  exactly it (and any unacknowledged predecessor)
  instead of restoring a snapshot — `{:error,
  :amendment_refused, reason}` on refusal, or
  `{:error, :child_terminating}`. The originating
  operation's stamp is verified at adoption: an
  amendment whose stamp a resume retired is refused,
  never adopted over post-resume authority.
  """
  @spec amend(GenServer.server(), map(), {integer() | nil, integer()} | nil) ::
          {:ok, map(), map(), String.t(), integer(), integer()}
          | {:error, :amendment_refused, atom()}
          | {:error, :child_terminating}
  def amend(server, new_bounds, stamp \\ nil) do
    txn = :erlang.unique_integer([:positive, :monotonic])
    stamp = stamp || stamp_for(server)

    case GenServer.call(
           server,
           {:amend, new_bounds, commitments_for(server), deadline(), txn, stamp}
         ) do
      {:ok, _envelope, _previous, _child_id, _seq, ^txn} = reply ->
        GenServer.cast(server, {:finalize_self_amendment, txn})
        reply

      other ->
        other
    end
  end

  # Adoption requests carry a deadline: a request that sat
  # queued past its caller's timeout is stale and must be
  # refused when it finally reaches the handler, never
  # adopted after the caller was told it failed.
  defp deadline, do: System.monotonic_time(:millisecond) + 5_000

  defp stale?(deadline), do: System.monotonic_time(:millisecond) > deadline

  # The live sub-node commitments a shrink of this child's
  # envelope may not cross (Pedram-route step 2, spec
  # §5.3/§4.2(d)). Computed by the CLIENT, in the caller's
  # process, from Lifecycle's directory — ChildS5's handler
  # never calls out (the same discipline as the usage
  # figure: decided from state presented to it, so the
  # S5→S3 deadlock cycle cannot form). A child with no
  # Lifecycle directory to consult (a standalone test
  # organ) has no sub-nodes by construction and answers
  # zero commitments.
  defp commitments_for(server) do
    case metrics(server) do
      %{child_id: child_id} when is_binary(child_id) ->
        Cybernetic.VSM.Recursive.Lifecycle.subnode_commitments(child_id)

      _other ->
        zero_commitments()
    end
  rescue
    _ -> zero_commitments()
  catch
    :exit, _ -> zero_commitments()
  end

  defp zero_commitments, do: %{workers: 0, memory_mb: 0, rate_limit: 0}

  @doc """
  Decide a self-amendment (Pedram-route redesign, step 1):
  the child widening — or narrowing — its own envelope on
  its own authority, framed by the cohesion ceiling in its
  founding grant. Called by
  `Recursive.Supervisor.self_scale_child/3`, which
  completes an adoption by pushing the bounds into ChildS3
  (ChildS5 itself never calls ChildS3, exactly as on the
  amendment path). Returns `{:ok, envelope,
  previous_envelope, child_id, envelope_seq}` when
  adopted locally,
  `{:error, :amendment_refused, reason}` on refusal.
  `context` is record-keeping only: a `:cycle` in it is
  carried into the adoption and refusal records.
  """
  @spec self_amend(GenServer.server(), map(), map()) ::
          {:ok, map(), map(), String.t(), integer()}
          | {:error, :amendment_refused, atom()}
  def self_amend(server, new_bounds, context \\ %{}) do
    # Transaction identity: if this caller times out while
    # the handler is still running (stalled in processing
    # or in synchronous belief persistence), the timeout
    # casts a cancellation naming the transaction. The
    # adoption is recorded on the organ's transaction
    # stack until this caller receives the reply and
    # finalizes it; a cancellation unwinds exactly that
    # transaction (replaying any later ones over the
    # pre-transaction envelope), and under a stale
    # contraction stamp or a standing fence the unwind
    # target is the founding envelope — a timed-out
    # amendment never stays operative, persisted, or
    # inherited by a later amendment.
    txn =
      Map.get(context, :txn) || :erlang.unique_integer([:positive, :monotonic])

    context = Map.put(context, :txn, txn)
    deadline = deadline()
    commitments = commitments_for(server)

    try do
      case GenServer.call(server, {:self_amend, new_bounds, context, commitments, deadline}) do
        {:ok, _envelope, _previous, _child_id, _seq} = reply ->
          GenServer.cast(server, {:finalize_self_amendment, txn})
          reply

        other ->
          other
      end
    catch
      :exit, reason ->
        GenServer.cast(server, {:cancel_self_amendment, txn})
        exit(reason)
    end
  end

  @doc """
  Read-only fit check: would `proposed` pass the shape and
  cohesion-frame checks of a self-amendment right now?
  Answers `:ok` or `{:error, reason}` and records NOTHING —
  the seam a caller uses to route an amendment ask
  (execute it inside the unit, or escalate it on the
  parent path) without writing a speculative record.
  """
  @spec self_amendment_room(GenServer.server(), map()) :: :ok | {:error, atom()}
  def self_amendment_room(server, proposed) do
    GenServer.call(server, {:self_amendment_room, proposed, commitments_for(server)})
  end

  @doc """
  Decide an improvement descriptor (Pedram-route redesign,
  step 3; spec `docs/PEDRAM-ROUTE-SPEC.md` §6.4): the
  non-envelope half of the improvement vocabulary —
  forecast parameters, the dispatch kind mix, the cycle
  cadence, a trial sub-node's shape. S5 is the applier
  for the whole vocabulary: envelope-shaped items arrive
  as self-amendments, and these arrive here, where the
  same posture holds — the descriptor is re-validated
  against the vocabulary's ranges (`:invalid_bounds`), a
  kind mix naming a kind outside the envelope's current
  allowance is refused `:exceeds_cohesion_ceiling` (the
  mix is a dispatch preference inside the allowance,
  never a widening of it), and any key outside the
  vocabulary is `{:error, :inexpressible}`. The decision
  records nothing — the engine's application records
  carry the outcome — and changes nothing in S5's state:
  the parameters themselves live in the node's
  `"improvement:params"` belief, written by the engine
  only after this decision allows it.
  """
  @spec decide_improvement(GenServer.server(), map()) :: :ok | {:error, atom()}
  def decide_improvement(server, descriptor) do
    GenServer.call(server, {:decide_improvement, descriptor})
  end

  @doc """
  Narrow the child's own envelope, unilaterally. Only
  narrowing is permitted; a proposal that would widen any
  bound past the current envelope is refused. Adoption is
  completed by this client function pushing the bounds
  into ChildS3 (ChildS5 itself never calls ChildS3).
  Returns `{:ok, envelope}` when adopted and in force.
  """
  @spec tighten(GenServer.server(), map()) ::
          {:ok, map()} | {:error, :amendment_refused, atom()} | {:error, :child_terminating}
  def tighten(server, bounds) do
    # The whole operation carries the contraction stamp
    # current at its entrance; push and cleanup are
    # verified against it in both organs.
    {generation, epoch} = stamp_for(server)
    txn = :erlang.unique_integer([:positive, :monotonic])

    case GenServer.call(
           server,
           {:tighten, bounds, commitments_for(server), deadline(), txn, {generation, epoch}}
         ) do
      {:ok, envelope, previous, child_id, seq} ->
        GenServer.cast(server, {:finalize_self_amendment, txn})

        case Recursive.whereis(child_id, :s3) do
          nil ->
            restore_guarded_quietly(server, previous, previous, {generation, epoch}, seq, txn)
            {:error, :child_terminating}

          s3 ->
            try do
              # Guarded like a self push: a tighten adopted
              # from a widened envelope must not land in
              # S3 after a kill restored founding.
              case ChildS3.set_bounds(s3, envelope, {:self, generation, epoch, seq, txn}) do
                :ok ->
                  # Operation final only when closure is
                  # confirmed (see the seam's close): the
                  # synchronous call folds/persists
                  # committed history before success is
                  # reported, and a transaction expiry
                  # retired while this caller was delayed
                  # answers refused, never success over
                  # organs converged without it. (An
                  # expiry-folded tighten is committed
                  # history, so its close still confirms.)
                  case GenServer.call(server, {:close_txn, txn}) do
                    :ok -> {:ok, envelope}
                    {:error, _reason} -> {:error, :amendment_refused, :txn_retired}
                  end

                {:error, :stale_convergence} ->
                  # Superseded before the push landed: the
                  # refusal outcome retains the tighten in
                  # ChildS5 (unwinding a narrowing would
                  # widen) and convergence carries the
                  # tightened envelope into the valve.
                  # Restoring the pre-tighten envelope here
                  # would resurrect what superseded it.
                  # Sync behind the outcome cast so the
                  # retention is processed before returning.
                  _ = metrics(server)
                  {:error, :amendment_refused, :stale_envelope_sequence}

                {:error, :widening_killed} ->
                  restore_guarded_quietly(
                    server,
                    previous,
                    previous,
                    {generation, epoch},
                    seq,
                    txn
                  )

                  {:error, :child_terminating}

                {:error, :child_terminating} ->
                  restore_guarded_quietly(
                    server,
                    previous,
                    previous,
                    {generation, epoch},
                    seq,
                    txn
                  )

                  {:error, :child_terminating}
              end
            catch
              :exit, _ ->
                # A push that timed out may land late (its
                # stamp is revalidated at S3); restore in
                # S5 and re-push behind it, both carrying
                # the stamp so a stale stamp installs each
                # organ's own founding bounds, not the
                # pre-tighten envelope.
                {installed_seq, installed} =
                  restore_guarded_quietly(
                    server,
                    previous,
                    previous,
                    {generation, epoch},
                    seq,
                    txn
                  )

                try do
                  ChildS3.set_bounds(
                    s3,
                    installed || previous,
                    {:restore, generation, epoch, installed_seq}
                  )
                catch
                  :exit, _ -> :ok
                end

                {:error, :child_terminating}
            end
        end

      other ->
        other
    end
  end

  defp stamp_for(server) do
    child_id = metrics(server).child_id

    {Cybernetic.Goldrush.Widening.current_generation(),
     Cybernetic.Goldrush.Widening.child_epoch(child_id)}
  catch
    :exit, _ -> {Cybernetic.Goldrush.Widening.current_generation(), 0}
  end

  defp restore_guarded_quietly(server, previous, founding, guard, expected_seq \\ nil, txn \\ nil) do
    {:ok, seq, installed} =
      restore_guarded(server, previous, founding, guard, :child_terminating, expected_seq, txn)

    {seq, installed}
  catch
    :exit, _ -> {nil, nil}
  end

  @doc """
  Restore a prior envelope after an adoption's ChildS3
  push was refused (termination began mid-amendment), or
  install a contraction target. Records the amendment
  as refused with the given reason. `expected_seq`,
  when given, binds the restore to the envelope
  sequence the caller decided against: if the sequence
  moved, a newer envelope owns the organ and the
  restore is a no-op. Under a standing contraction a
  non-founding target installs founding only. Returns
  `{:ok, envelope_seq, installed_envelope}`.
  """
  @spec restore(GenServer.server(), map(), atom(), integer() | nil) ::
          {:ok, integer(), map()}
  def restore(server, previous_envelope, reason, expected_seq \\ nil) do
    GenServer.call(server, {:restore, previous_envelope, reason, expected_seq})
  end

  @doc """
  Guarded cleanup restore under the originating
  operation's contraction stamp `{generation, epoch}`
  and transaction identity. With a transaction, cleanup
  unwinds exactly that transaction — plus any
  predecessor whose push was never acknowledged —
  rebasing successors over the remaining base; the
  previous-envelope snapshot is never restored as-is,
  because it may carry an already-refused predecessor.
  Under a standing contraction the restore installs
  this organ's OWN founding envelope instead — the
  caller-supplied fallback is never trusted, because a
  fallback chosen before a kill can itself be widened.
  Under an obsolete stamp with no contraction standing
  the restore acts on nothing: a retired cleanup must
  not contract legitimate post-resume authority.
  Returns `{:ok, envelope_seq, installed_envelope}`.
  """
  @spec restore_guarded(
          GenServer.server(),
          map(),
          map(),
          term(),
          atom(),
          integer() | nil,
          integer() | nil
        ) :: {:ok, integer(), map()}
  def restore_guarded(
        server,
        previous_envelope,
        fallback_envelope,
        guard,
        reason,
        expected_seq \\ nil,
        txn \\ nil
      ) do
    GenServer.call(
      server,
      {:restore_guarded, previous_envelope, fallback_envelope, guard, reason, expected_seq, txn}
    )
  end

  @doc """
  Verify this organ stands at its founding envelope under
  contraction stamp `{generation, epoch}` (the S5 half of
  two-organ contraction verification). Records the stamp
  when verified; a kill/cancel/cleanup is not complete
  until BOTH organs verify.
  """
  @spec verify_contraction(GenServer.server(), {integer() | nil, integer()}) ::
          :ok | {:error, {:not_at_founding, map()}}
  def verify_contraction(server, stamp) do
    GenServer.call(server, {:verify_contraction, stamp})
  end

  @doc """
  Record ChildS3's latest measured usage (a cast from
  ChildS3's check tick). The figure lethal memory
  amendments are refused against — pushed, never pulled,
  so ChildS5 makes no call into ChildS3.
  """
  @spec usage_sample(GenServer.server(), float()) :: :ok
  def usage_sample(server, memory_mb) do
    GenServer.cast(server, {:usage_sample, memory_mb})
  end

  @doc """
  Authorize a work admission. Called by ChildS3 from inside
  `admit/2`, before any task start, with ChildS3's own
  snapshot of live occupancy and window count. Returns
  `:allow` or a `{:deny, ...}` verdict.
  """
  @spec authorize(GenServer.server(), map()) ::
          :allow
          | {:deny, :parent_policy}
          | {:deny, :policy_error, term()}
          | {:deny, :envelope, atom()}
  def authorize(server, snapshot) do
    GenServer.call(server, {:authorize, snapshot})
  end

  @doc """
  Inspection read: the artifact envelope of a policy's
  currently active version, read from the Pipeline at
  evaluation time. Returns `{:ok, artifact}`,
  `{:error, :no_active_policy}` when the policy has no
  active version, or `{:error, :not_found}` when the active
  version's artifact is missing. Decides nothing.
  """
  @spec read_active(GenServer.server(), String.t()) ::
          {:ok, map()} | {:error, :no_active_policy | :not_found}
  def read_active(server, policy_id) do
    GenServer.call(server, {:read_active, policy_id})
  end

  @doc "ChildS5's state: envelope, purpose, bindings, last authorization decision."
  @spec metrics(GenServer.server(), timeout()) :: map()
  def metrics(server, timeout \\ 5_000) do
    GenServer.call(server, :metrics, timeout)
  end

  @doc """
  Validate the scope stamp this organ captured at init
  and carried through registration, against owner-resume
  acceptance for this child's scope. The registration
  handshake calls this: if a resume accepted this scope
  after init installed a belief-restored envelope, that
  envelope is retired authority and founding installs
  here, in the handler, before spawn returns. Returns
  `{:ok, envelope_seq, envelope, contracted?}` where
  `contracted?` says this validation installed founding.
  An envelope adopted after the acceptance (a stacked
  transaction stamped at or after it) is legitimate
  post-resume authority and stands.
  """
  @spec validate_init_stamp(GenServer.server()) ::
          {:ok, integer(), map(), boolean()}
  def validate_init_stamp(server) do
    GenServer.call(server, :validate_init_stamp)
  end

  # Server

  @impl true
  def init(opts) do
    grant = Keyword.get(opts, :grant)

    case validate_grant(grant) do
      :ok ->
        child_id = Keyword.get(opts, :child_id)
        namespace = Keyword.get(opts, :belief_namespace)
        founding = envelope_for(grant)

        ceiling = cohesion_ceiling_for(grant)
        cohesion_kinds = Map.get(grant, :cohesion_kinds)

        # Standing-fence enforcement at init: under a kill
        # fence or contraction marker this organ installs
        # its founding envelope only, regardless of what
        # persisted belief says. A verified contraction
        # whose belief persistence failed leaves the old
        # widened record in the store; restore must not
        # resurrect it. The founding envelope is then
        # persisted over the stale record, and a failure
        # to persist is a recovery debt retried until it
        # lands (see persist_envelope/1).
        contracted? = Cybernetic.Goldrush.Widening.contracted?(child_id)

        # Scope stamp captured before the belief read,
        # compared after it and again at install, and
        # carried in state through the registration
        # handshake: standing contraction alone is a
        # point-in-time boolean a kill+resume pair can
        # slip through, leaving a widened belief
        # installable after both completed. Progression
        # of events that applied to THIS child's scope
        # governs the start; global movement from an
        # unrelated scope does not.
        stamp_before_read = Cybernetic.Goldrush.Widening.scope_stamp(child_id)

        envelope =
          if contracted? do
            Log.record(:envelope_restore_contracted, %{
              child_id: child_id,
              envelope: founding,
              founding_envelope: founding
            })

            founding
          else
            restored =
              restore_envelope(child_id, founding, namespace, ceiling, cohesion_kinds)

            # Revalidate after the (possibly slow) belief
            # read: a kill landing during it governs this
            # start, and so does a kill+resume pair
            # completing during it — the stamp moved, so
            # the widened record the read returned is
            # retired authority and founding stands. A
            # kill landing after this check is caught by
            # enumeration (organs are Registry-visible) or
            # by the registration handshake.
            if Cybernetic.Goldrush.Widening.contracted?(child_id) or
                 Cybernetic.Goldrush.Widening.scope_stamp(child_id) != stamp_before_read do
              Log.record(:envelope_restore_contracted, %{
                child_id: child_id,
                envelope: founding,
                founding_envelope: founding
              })

              founding
            else
              restored
            end
          end

        contracted? =
          contracted? or Cybernetic.Goldrush.Widening.contracted?(child_id) or
            Cybernetic.Goldrush.Widening.scope_stamp(child_id) != stamp_before_read

        state = %{
          child_id: child_id,
          purpose: grant.purpose,
          policies: Map.get(grant, :policies) || [],
          envelope: envelope,
          founding_envelope: founding,
          cohesion_ceiling: ceiling,
          cohesion_kinds: cohesion_kinds,
          belief_namespace: namespace,
          last_decision: nil,
          last_usage_mb: 0.0,
          cancelled_txns: MapSet.new(),
          # Identities folded as committed history
          # (closed, or accepted by owner resume): a
          # delayed close naming one confirms success,
          # while a close naming an identity in neither
          # set nor stack was retired unfinished and
          # must answer refused. Bounded like
          # cancelled_txns (see note_closed_txn/2).
          closed_txns: MapSet.new(),
          # Scope stamp this organ initialized under,
          # carried through registration: the handshake
          # validates it against owner-resume acceptance
          # for this scope (see validate_init_stamp/1).
          init_scope_stamp: stamp_before_read,
          # Amendment transactions (self, parent, tighten),
          # oldest first. Each entry carries its previous
          # envelope, proposed bounds, deadline, originating
          # contraction stamp, finalized flag, whether
          # ChildS3 acknowledged its push, the push
          # generation (envelope sequence) its outcome must
          # name, and whether its operation closed. An
          # acknowledged transaction stays nameable until
          # it closes, so a timeout caller's cleanup can
          # unwind exactly its contribution; a cancellation
          # or cleanup unwinds its transaction — plus any
          # unacknowledged non-tighten predecessor —
          # rebasing the rest.
          self_adoptions: [],
          # Envelope before the oldest stacked transaction:
          # the base cancellations replay the remaining
          # stack over.
          adoption_base: envelope,
          # Monotonic envelope sequence, published on every
          # change; convergence pushes to ChildS3 name it.
          envelope_seq: next_envelope_seq(child_id),
          # Belief persistence debt: the envelope in force
          # is not yet the envelope a restart would read.
          persist_debt: false,
          persist_retry_timer: nil,
          contraction_stamp: nil
        }

        # Install-time revalidation: the scope stamp is
        # checked once more at the moment the envelope
        # becomes this organ's state. A kill+resume pair
        # completing between the post-read check and
        # install still governs; whatever slips between
        # install and registration is caught by the
        # handshake validating the carried init stamp.
        {state, contracted?} =
          if not contracted? and
               (Cybernetic.Goldrush.Widening.contracted?(child_id) or
                  Cybernetic.Goldrush.Widening.scope_stamp(child_id) != stamp_before_read) do
            Log.record(:envelope_restore_contracted, %{
              child_id: child_id,
              envelope: founding,
              founding_envelope: founding
            })

            {%{state | envelope: founding, adoption_base: founding}, true}
          else
            {state, contracted?}
          end

        publish_envelope_seq(state)

        state =
          if contracted? do
            # The marker stands only while a contraction
            # actually stands: a kill+resume pair that
            # already completed leaves founding installed
            # and persisted, but no standing kill for the
            # marker to enforce.
            if Cybernetic.Goldrush.Widening.contracted?(child_id) do
              Cybernetic.Goldrush.Widening.note_contraction(
                child_id,
                current_stamp(child_id)
              )
            else
              Cybernetic.Goldrush.Widening.clear_contraction(child_id)
            end

            persist_envelope(state)
          else
            state
          end

        {:ok, state}

      {:error, reason} ->
        # The child's refusal of its own founding terms: the
        # start fails and no other organ of the child runs.
        {:stop, {:grant_refused, reason}}
    end
  end

  # Continuity (Pedram-route step 5, spec §8 requirement
  # 2): a node child's operative envelope is restored from
  # its belief namespace at start. The recorded envelope is
  # adopted EXACTLY or not at all — a restore never merges,
  # so it can never widen the unit past its last recorded
  # envelope (the step's kill criterion). The single
  # exception is the ratchet floor: a recorded `rate_limit`
  # below it is raised to it (never past it), on the record
  # (`:envelope_bound_raised_to_floor`) — a raise of the
  # safety bound, not a widening of any grant. A record that
  # fails validation, cannot be read, or is absent starts
  # the unit at its founding envelope and says so in the
  # audit record (`:envelope_restore_failed`); a silent
  # revert is the one unacceptable outcome. Legacy children
  # (no namespace) skip this entirely: the founding
  # envelope is all they ever run under, bit-for-bit as
  # before step 5.
  defp restore_envelope(_child_id, founding, nil, _ceiling, _cohesion_kinds), do: founding

  defp restore_envelope(child_id, founding, namespace, ceiling, cohesion_kinds) do
    case Beliefs.read_ns(namespace, @envelope_belief_key) do
      {:ok, recorded} ->
        if valid_recorded_envelope?(recorded) do
          # Restore checks cohesion (issue #8 Critical): a
          # widened envelope recorded under a wider frame
          # must not come back beyond the ceiling this
          # start was granted. Clamp to the frame, on the
          # record, before the ratchet-floor heal.
          {clamped, changed?} =
            Cybernetic.Goldrush.WideningPolicy.clamp_to_frame(
              recorded,
              founding,
              ceiling,
              cohesion_kinds
            )

          if changed? do
            Log.record(:envelope_restore_clamped, %{
              child_id: child_id,
              recorded_envelope: recorded,
              clamped_envelope: clamped,
              founding_envelope: founding,
              cohesion_ceiling: ceiling
            })
          end

          healed = raise_rate_limit_to_floor(child_id, clamped)

          # Final frame validation: the floor heal must
          # never carry the restored envelope past the
          # ceiling now in force (founding rate 3, ceiling
          # 4, floor 10 restores at most 4). The frame
          # wins over the floor, on the record.
          final =
            Enum.reduce(@bound_keys, healed, fn k, acc ->
              Map.put(acc, k, min(Map.fetch!(acc, k), Map.fetch!(ceiling, k)))
            end)

          if final != healed do
            Log.record(:envelope_restore_clamped, %{
              child_id: child_id,
              recorded_envelope: healed,
              clamped_envelope: final,
              founding_envelope: founding,
              cohesion_ceiling: ceiling
            })
          end

          Log.record(:envelope_restored, %{
            child_id: child_id,
            envelope: final,
            founding_envelope: founding
          })

          final
        else
          Log.record(:envelope_restore_failed, %{
            child_id: child_id,
            reason: :invalid_recorded_envelope
          })

          founding
        end

      {:error, reason} ->
        Log.record(:envelope_restore_failed, %{child_id: child_id, reason: reason})
        founding
    end
  end

  # The restore-side half of the ratchet floor: a recorded
  # envelope whose `rate_limit` sits below the floor is
  # raised TO the floor — the one sanctioned deviation from
  # exact restore, and never a silent one: the raise is its
  # own audit record, written ahead of `:envelope_restored`,
  # which then carries the envelope actually in force. The
  # heal is in force only; restore never writes, so the
  # stored record still holds the pre-heal bound and
  # adoptions remain the envelope's only writes. A bound at
  # or above the floor — and every other field, always —
  # restores exactly as recorded.
  defp raise_rate_limit_to_floor(child_id, recorded) do
    if recorded.rate_limit < @min_rate_limit do
      Log.record(:envelope_bound_raised_to_floor, %{
        child_id: child_id,
        field: :rate_limit,
        from: recorded.rate_limit,
        to: @min_rate_limit
      })

      %{recorded | rate_limit: @min_rate_limit}
    else
      recorded
    end
  end

  # A recorded envelope is restorable only in the exact
  # shape an adoption could have produced: the three
  # bounds (positive integers inside the constitutional
  # ceilings), optionally a valid worker-kind allowance and
  # a boolean tool-acquisition allowance, and nothing else.
  # Shape only; the cohesion frame is consulted by the
  # clamp in restore_envelope/5, not here.
  defp valid_recorded_envelope?(recorded) when is_map(recorded) do
    allowed = @bound_keys ++ [:worker_kinds, :tool_acquisition]

    Enum.all?(Map.keys(recorded), &(&1 in allowed)) and
      Enum.all?(@bound_keys, fn k ->
        v = Map.get(recorded, k)
        is_integer(v) and v > 0
      end) and
      recorded.workers <= @ceilings.workers and
      recorded.memory_mb <= @ceilings.memory_mb and
      valid_worker_kinds?(Map.get(recorded, :worker_kinds)) and
      valid_tool_acquisition?(Map.get(recorded, :tool_acquisition))
  end

  defp valid_recorded_envelope?(_other), do: false

  # Persist the envelope now in force. A failed write is
  # NOT discarded: it is a persistence debt on this organ,
  # retried on a timer until it lands, and — when the
  # envelope in force is the founding envelope, i.e. a
  # contraction — a durable recovery debt in the widening
  # ledger, because the store still holds the widened
  # record a restart would otherwise resurrect.
  # Verification refuses to call a contraction complete
  # while this debt stands.
  defp persist_envelope(%{belief_namespace: nil} = state) do
    %{state | persist_debt: false}
  end

  defp persist_envelope(state) do
    # Only the COMMITTED envelope is persisted: completed
    # operations replayed in stack order plus retained
    # tightens as clamps (see committed_envelope/1). A
    # candidate adoption whose
    # push has not succeeded end to end is never the
    # record a restart restores — restart must not
    # promote an unfinished adoption into accepted
    # history, and a retained tighten must survive it.
    case Beliefs.put_ns(state.belief_namespace, @envelope_belief_key, committed_envelope(state)) do
      :ok ->
        if state.persist_retry_timer do
          Process.cancel_timer(state.persist_retry_timer)
        end

        if state.persist_debt and at_founding?(state, state.envelope) do
          notify_ledger({:contraction_persisted, state.child_id})
        end

        %{state | persist_debt: false, persist_retry_timer: nil}

      {:error, _reason} ->
        if at_founding?(state, state.envelope) do
          notify_ledger(
            {:schedule_recovery, state.child_id, nil, :contraction_not_persisted,
             current_stamp(state.child_id), state.envelope_seq}
          )
        end

        timer =
          state.persist_retry_timer ||
            Process.send_after(self(), :retry_envelope_persist, 1_000)

        %{state | persist_debt: true, persist_retry_timer: timer}
    end
  end

  defp notify_ledger(message) do
    if Process.whereis(Cybernetic.Goldrush.Widening) do
      GenServer.cast(Cybernetic.Goldrush.Widening, message)
    end

    :ok
  end

  # Every envelope change: sequence bump + publication
  # (convergence pushes name the sequence), contraction
  # marker maintenance (founding installs the marker a
  # restart obeys; a non-founding adoption clears it),
  # and belief persistence with its debt tracking.
  defp envelope_changed(state) do
    state = %{state | envelope_seq: state.envelope_seq + 1}
    publish_envelope_seq(state)

    if at_founding?(state, state.envelope) do
      Cybernetic.Goldrush.Widening.note_contraction(
        state.child_id,
        current_stamp(state.child_id)
      )
    else
      Cybernetic.Goldrush.Widening.clear_contraction(state.child_id)
    end

    persist_envelope(state)
  end

  defp next_envelope_seq(child_id) do
    table = Cybernetic.Goldrush.Widening.fence_table()

    if :ets.info(table) == :undefined do
      0
    else
      case :ets.lookup(table, {:envelope_seq, child_id}) do
        [{{:envelope_seq, ^child_id}, seq}] -> seq + 1
        [] -> 0
      end
    end
  end

  defp publish_envelope_seq(state) do
    table = Cybernetic.Goldrush.Widening.fence_table()

    if :ets.info(table) != :undefined do
      :ets.insert(table, {{:envelope_seq, state.child_id}, state.envelope_seq})
    end

    :ok
  end

  @impl true
  def handle_call(:metrics, _from, state) do
    {:reply,
     %{
       child_id: state.child_id,
       envelope: state.envelope,
       founding_envelope: state.founding_envelope,
       purpose: state.purpose,
       policies: state.policies,
       cohesion_ceiling: state.cohesion_ceiling,
       cohesion_kinds: state.cohesion_kinds,
       contraction_stamp: state.contraction_stamp,
       init_scope_stamp: state.init_scope_stamp,
       envelope_seq: state.envelope_seq,
       persist_debt: state.persist_debt,
       last_decision: state.last_decision
     }, state}
  end

  def handle_call(:validate_init_stamp, _from, state) do
    {init_generation, _epoch} = state.init_scope_stamp
    accepted = Cybernetic.Goldrush.Widening.accepted_generation(state.child_id)

    # Acceptance after init retires a belief-restored
    # envelope — unless a stacked transaction was adopted
    # at or after the acceptance, which is legitimate
    # post-resume authority the handshake must not
    # contract. The decision and the founding install
    # happen in this handler, so no adoption can slip
    # between the check and the install.
    post_acceptance_adoption? =
      accepted != nil and
        Enum.any?(state.self_adoptions, fn adoption ->
          {generation, _epoch} = adoption.stamp
          generation != nil and generation >= accepted
        end)

    if accepted != nil and
         (init_generation == nil or accepted > init_generation) and
         not at_founding?(state, state.envelope) and
         not post_acceptance_adoption? do
      Log.record(:envelope_restore_contracted, %{
        child_id: state.child_id,
        envelope: state.founding_envelope,
        founding_envelope: state.founding_envelope
      })

      state =
        Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
          retire_txn(acc, adoption.txn)
        end)

      new_state =
        envelope_changed(%{
          state
          | envelope: state.founding_envelope,
            self_adoptions: [],
            adoption_base: state.founding_envelope,
            contraction_stamp: current_stamp(state.child_id)
        })

      # No kill stands after a resume: the marker the
      # founding install published is cleared unless a
      # contraction actually stands for this scope.
      unless Cybernetic.Goldrush.Widening.fenced?(state.child_id) do
        Cybernetic.Goldrush.Widening.clear_contraction(state.child_id)
      end

      {:reply, {:ok, new_state.envelope_seq, new_state.envelope, true}, new_state}
    else
      {:reply, {:ok, state.envelope_seq, state.envelope, false}, state}
    end
  end

  def handle_call({:amend, new_bounds, commitments, deadline, txn, stamp}, _from, state) do
    state = sweep_expired_adoptions(state)

    cond do
      stale?(deadline) ->
        refuse_amendment(state, new_bounds, :stale_request)

      # Originating-stamp binding at the adoption
      # boundary: an amendment authorized before a
      # kill/resume/rollback moved the stamp is refused
      # here, never adopted over the newer operation's
      # authority. A contracting restore re-stamps only
      # while a contraction stands (see Widening), so
      # this refusal falls to emergency contraction.
      not stamp_current?(state, stamp) ->
        refuse_amendment(state, new_bounds, :stale_contraction_stamp)

      true ->
        amend_live(state, new_bounds, commitments, deadline, txn, stamp)
    end
  end

  defp amend_live(state, new_bounds, commitments, deadline, txn, stamp) do
    case validate_amendment(new_bounds) do
      :ok ->
        merged = Map.merge(state.envelope, new_bounds)

        cond do
          merged.workers > @ceilings.workers or merged.memory_mb > @ceilings.memory_mb ->
            refuse_amendment(state, new_bounds, :exceeds_ceiling)

          commitments_exceeded?(merged, commitments) ->
            refuse_amendment(state, new_bounds, :subnode_commitments)

          merged.memory_mb < state.last_usage_mb ->
            refuse_amendment(state, new_bounds, :below_current_usage)

          stale?(deadline) or not stamp_current?(state, stamp) ->
            # Deadline and originating stamp rechecked at
            # the adoption boundary: a request that stalled
            # during processing past its caller's timeout,
            # or whose stamp a resume retired, is refused,
            # not adopted late.
            refuse_amendment(state, new_bounds, :stale_request)

          true ->
            {:reply, {:ok, envelope, previous, child_id, seq}, new_state} =
              adopt_local(state, merged, :amendment_adopted, %{proposed: new_bounds}, %{
                txn: txn,
                proposed: new_bounds,
                deadline: deadline,
                stamp: stamp,
                kind: :parent
              })

            {:reply, {:ok, envelope, previous, child_id, seq, txn}, new_state}
        end

      {:error, reason} ->
        refuse_amendment(state, new_bounds, reason)
    end
  end

  def handle_call({:self_amend, new_bounds, context, commitments, deadline}, _from, state) do
    state = sweep_expired_adoptions(state)

    # The kill fence and the captured guard are enforced at
    # the adoption boundary, not only at the seam entrance:
    # a call that passed the entrance check before the
    # kill/rollback still cannot adopt.
    cond do
      stale?(deadline) or cancelled?(state, context) ->
        refuse_self_amendment(state, new_bounds, :stale_request, context)

      self_guard_stale?(state, context) ->
        refuse_self_amendment(state, new_bounds, :widening_killed, context)

      true ->
        self_amend_live(state, new_bounds, context, commitments, deadline)
    end
  end

  defp cancelled?(state, context) do
    case Map.get(context, :txn) do
      nil -> false
      txn -> MapSet.member?(state.cancelled_txns, txn)
    end
  end

  defp self_guard_stale?(state, context) do
    Cybernetic.Goldrush.Widening.fenced?(state.child_id) or
      (Map.has_key?(context, :widening_generation) and
         not Cybernetic.Goldrush.Widening.guard_valid?(
           state.child_id,
           {Map.get(context, :widening_generation), Map.get(context, :widening_epoch, 0)}
         ))
  end

  defp self_amend_live(state, new_bounds, context, commitments, deadline) do
    with :ok <- validate_amendment(new_bounds),
         merged = Map.merge(state.envelope, new_bounds),
         :ok <- cohesion_check(state, merged, new_bounds),
         :ok <- constitutional_check(merged),
         :ok <- commitments_check(merged, commitments),
         :ok <- usage_check(state, merged) do
      cond do
        stale?(deadline) or cancelled?(state, context) ->
          refuse_self_amendment(state, new_bounds, :stale_request, context)

        self_guard_stale?(state, context) ->
          refuse_self_amendment(state, new_bounds, :widening_killed, context)

        true ->
          adopt_self(state, merged, new_bounds, context, deadline)
      end
    else
      {:error, reason} -> refuse_self_amendment(state, new_bounds, reason, context)
    end
  end

  def handle_call({:self_amendment_room, proposed, commitments}, _from, state) do
    reply =
      case validate_amendment(proposed) do
        :ok ->
          merged = Map.merge(state.envelope, proposed)

          case cohesion_check(state, merged, proposed) do
            :ok -> commitments_check(merged, commitments)
            {:error, _reason} = error -> error
          end

        {:error, _reason} = error ->
          error
      end

    {:reply, reply, state}
  end

  def handle_call({:decide_improvement, descriptor}, _from, state) do
    {:reply, decide_improvement_local(state, descriptor), state}
  end

  def handle_call({:tighten, bounds, commitments, deadline, txn, stamp}, _from, state) do
    state = sweep_expired_adoptions(state)

    cond do
      stale?(deadline) ->
        refuse_amendment(state, bounds, :stale_request)

      not stamp_current?(state, stamp) ->
        refuse_amendment(state, bounds, :stale_contraction_stamp)

      true ->
        tighten_live(state, bounds, commitments, deadline, txn, stamp)
    end
  end

  defp tighten_live(state, bounds, commitments, deadline, txn, stamp) do
    case validate_amendment(bounds) do
      :ok ->
        merged = Map.merge(state.envelope, bounds)

        cond do
          Enum.any?(@bound_keys, fn k -> merged[k] > state.envelope[k] end) or
            kinds_widen?(state.envelope, bounds) or
              tool_acquisition_widens?(state.envelope, bounds) ->
            refuse_amendment(state, bounds, :would_widen)

          commitments_exceeded?(merged, commitments) ->
            refuse_amendment(state, bounds, :subnode_commitments)

          stale?(deadline) or not stamp_current?(state, stamp) ->
            refuse_amendment(state, bounds, :stale_request)

          true ->
            adopt_local(state, merged, :envelope_tightened, %{proposed: bounds}, %{
              txn: txn,
              proposed: bounds,
              deadline: deadline,
              stamp: stamp,
              kind: :tighten
            })
        end

      {:error, reason} ->
        refuse_amendment(state, bounds, reason)
    end
  end

  def handle_call({:restore, previous, reason, expected_seq}, _from, state) do
    cond do
      # Sequence-bound: a newer envelope superseded the
      # one this restore was decided against; it stands.
      expected_seq != nil and expected_seq != state.envelope_seq ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      true ->
        # Unstamped parent restore: under a standing
        # contraction a non-founding target is refused
        # and the founding envelope stands — no restore
        # path may re-install widened authority under a
        # kill.
        target =
          if Cybernetic.Goldrush.Widening.contracted?(state.child_id) and
               not at_founding?(state, previous) do
            state.founding_envelope
          else
            previous
          end

        Log.record(:amendment_refused, %{
          child_id: state.child_id,
          proposed: state.envelope,
          reason: reason,
          restored: true
        })

        # The reverted envelope is the one in force; it
        # is also the one a restart must restore (step
        # 5). A restore is a new base: every stacked
        # transaction is closed and retired, so a delayed
        # cleanup, cancellation, or push outcome naming
        # one acts on nothing.
        state =
          Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
            retire_txn(acc, adoption.txn)
          end)

        new_state =
          envelope_changed(%{
            state
            | envelope: target,
              self_adoptions: [],
              adoption_base: target,
              contraction_stamp:
                if(at_founding?(state, target),
                  do: current_stamp(state.child_id),
                  else: state.contraction_stamp
                )
          })

        {:reply, {:ok, new_state.envelope_seq, target}, new_state}
    end
  end

  def handle_call({:authorize, snapshot}, _from, state) do
    decision = decide(state, snapshot)

    record = %{
      decision: decision,
      basis: if(state.policies == [], do: :envelope_only, else: :parent_policy),
      at_ms: System.monotonic_time(:millisecond)
    }

    state = %{
      state
      | last_decision: record,
        last_usage_mb: Map.get(snapshot, :memory_mb, state.last_usage_mb)
    }

    {:reply, decision, state}
  end

  def handle_call({:read_active, policy_id}, _from, state) do
    result =
      case Pipeline.get_active_version(policy_id) do
        {:ok, version} -> Pipeline.get_artifact(policy_id, version)
        {:error, :not_found} -> {:error, :no_active_policy}
      end

    {:reply, result, state}
  end

  def handle_call(
        {:restore_guarded, previous, _fallback, stamp, reason, expected_seq, txn},
        _from,
        state
      ) do
    # Resolve the originating transaction: explicit, or
    # the stack top naming the expected sequence for a
    # legacy cleanup message. Cleanup is transaction
    # aware — it unwinds its transaction and any
    # unacknowledged predecessor, rebasing successors —
    # never a previous-envelope snapshot, which may carry
    # an already-refused predecessor.
    txn = txn || cleanup_txn_for_seq(state, expected_seq)
    entry = txn && Enum.find(state.self_adoptions, &(&1.txn == txn))
    contracted? = Cybernetic.Goldrush.Widening.contracted?(state.child_id)
    fenced? = Cybernetic.Goldrush.Widening.fenced?(state.child_id)

    cond do
      # Already unwound or refused: the transaction is
      # retired and this cleanup acts on nothing.
      txn != nil and entry == nil and MapSet.member?(state.cancelled_txns, txn) ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      # Closed transaction: its operation succeeded end
      # to end and its identity folded as history. A
      # delayed cleanup naming it acts on nothing — the
      # cleanup window closed with the success report,
      # not with the valve acknowledgement.
      entry != nil and entry.closed ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      # Retired cleanup: an owner resume for THIS scope
      # accepted the envelope after the transaction's
      # stamp, and no contraction stands. It acts on
      # nothing — the post-resume envelope stands. Its
      # transaction (and unacknowledged predecessors)
      # fold into the adoption base as accepted history,
      # so a later successor cleanup rebases over the
      # envelope the owner resume accepted, not over a
      # pre-resume one. Global generation movement from
      # an unrelated scope is not this evidence and
      # never folds a transaction.
      entry != nil and retired_stamp?(state, entry.stamp) and not contracted? ->
        {unwound, remaining} = split_cleanup(state, entry)
        state = fold_retired(state, unwound, remaining)
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      # Retired snapshot cleanup naming no transaction:
      # acceptance for this scope after its stamp, no
      # contraction standing — acts on nothing, whatever
      # sequence it carries.
      entry == nil and stamp_retired?(state, stamp) and not contracted? ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      # No fence and no contraction, but the envelope
      # sequence moved and no transaction names this
      # cleanup: a cancellation unwind or newer adoption
      # superseded it. The newer envelope stands.
      not fenced? and not contracted? and entry == nil and
        expected_seq != nil and expected_seq != state.envelope_seq ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      # Transaction cleanup: unwind the transaction and
      # unacknowledged non-tighten predecessors, rebase
      # successors over the remaining base. This applies
      # even when the sequence moved — a successor
      # adoption is exactly the case where the snapshot
      # would resurrect refused authority — and even
      # when the stamp is obsolete for reasons short of
      # scope acceptance (an unrelated scope's kill, a
      # rollback epoch): without acceptance evidence for
      # this scope, the transaction was never accepted,
      # and its own cleanup unwinds it. An acknowledged
      # but unclosed transaction unwinds here too: the
      # valve ack did not discard its identity.
      entry != nil and not fenced? and not contracted? ->
        {unwound, remaining} = split_cleanup(state, entry)

        # A tighten entry is retained, not unwound
        # (unwinding a narrowing would widen); force the
        # convergence so the valve installs the rebased
        # tightened envelope the re-push then names.
        new_state =
          unwind_adoptions(state, unwound, remaining, entry.kind == :tighten)

        {:reply, {:ok, new_state.envelope_seq, new_state.envelope}, new_state}

      # Identity-less, sequence-less snapshot cleanup
      # under a current stamp with no fence or
      # contraction standing acts on nothing: it names
      # no transaction and no envelope sequence, so it
      # carries no authority to narrow committed history
      # a newer closed operation established (clamping
      # it would still silently regress that history).
      # The fenced/contracted founding path below is
      # unchanged — contraction authority never rides
      # this branch.
      entry == nil and txn == nil and expected_seq == nil and
        not fenced? and not contracted? and stamp_current?(state, stamp) ->
        {:reply, {:ok, state.envelope_seq, state.envelope}, state}

      true ->
        # The organ decides the target against its OWN
        # founding envelope: previous is installed only
        # under a current stamp with no fence standing.
        # Under a standing contraction founding stands
        # instead. A snapshot restore is a new base: every
        # stacked transaction is closed and retired, so a
        # delayed cleanup or push outcome naming one acts
        # on nothing.
        target =
          if stamp_current?(state, stamp) and not fenced? do
            # Identity-less snapshot cleanup never widens
            # past the envelope in force (see
            # clamp_snapshot/2): a delayed cleanup whose
            # transaction was pruned or lost across a
            # restart cannot undo a committed tighten.
            clamp_snapshot(previous, state.envelope)
          else
            state.founding_envelope
          end

        Log.record(:amendment_refused, %{
          child_id: state.child_id,
          proposed: state.envelope,
          reason: reason,
          restored: true
        })

        state =
          Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
            retire_txn(acc, adoption.txn)
          end)

        state = if txn, do: retire_txn(state, txn), else: state

        new_state =
          envelope_changed(%{
            state
            | envelope: target,
              self_adoptions: [],
              adoption_base: target,
              contraction_stamp:
                if(at_founding?(state, target),
                  do: current_stamp(state.child_id),
                  else: state.contraction_stamp
                )
          })

        {:reply, {:ok, new_state.envelope_seq, target}, new_state}
    end
  end

  defp cleanup_txn_for_seq(_state, nil), do: nil

  defp cleanup_txn_for_seq(state, expected_seq) do
    case List.last(state.self_adoptions) do
      %{seq: ^expected_seq, txn: txn} -> txn
      _other -> nil
    end
  end

  # Split the stack for a cleanup of `entry`: the entry
  # and every predecessor whose push ChildS3 never
  # acknowledged are unwound; acknowledged predecessors
  # and all successors remain, rebased over the base.
  # A predecessor whose push was refused is therefore
  # never restored by a successor's cleanup, whether or
  # not its refusal report has been processed yet — an
  # unacknowledged push can no longer land current
  # after this cleanup moves the sequence.
  #
  # Tighten transactions are the exception: they are
  # retained, never unwound by a successor's cleanup, a
  # refusal, or a cancellation, because unwinding a
  # narrowing widens the envelope back past the
  # tightened bound. A retained tighten rebases as a
  # clamp (see rebase_stack/2), so it can never widen
  # the rebased envelope either. Remaining entries keep
  # their original stack order for the replay.
  defp split_cleanup(state, entry) do
    index = Enum.find_index(state.self_adoptions, &(&1.txn == entry.txn))
    {predecessors, _successors} = Enum.split(state.self_adoptions, index)

    unwound =
      Enum.filter(predecessors, fn adoption ->
        not adoption.push_acked and adoption.kind != :tighten
      end) ++ if(entry.kind == :tighten, do: [], else: [entry])

    unwound_txns = MapSet.new(Enum.map(unwound, & &1.txn))

    remaining =
      Enum.reject(state.self_adoptions, fn adoption ->
        MapSet.member?(unwound_txns, adoption.txn)
      end)

    {unwound, remaining}
  end

  defp retire_txn(state, txn) do
    cancelled =
      if MapSet.size(state.cancelled_txns) > 10_000 do
        MapSet.new([txn])
      else
        MapSet.put(state.cancelled_txns, txn)
      end

    %{state | cancelled_txns: cancelled}
  end

  # Record an identity folded as committed history, so
  # a delayed close can distinguish "already committed"
  # from "retired unfinished". Bounded like retire_txn:
  # past 10,000 identities the set resets, and a close
  # older than that answers refused rather than
  # confirming history it can no longer name.
  defp note_closed_txn(state, txn) do
    closed =
      if MapSet.size(state.closed_txns) > 10_000 do
        MapSet.new([txn])
      else
        MapSet.put(state.closed_txns, txn)
      end

    %{state | closed_txns: closed}
  end

  def handle_call({:verify_contraction, stamp}, _from, state) do
    cond do
      not stamp_current?(state, stamp) ->
        {:reply, {:error, {:stale_contraction_stamp, stamp}}, state}

      not at_founding?(state, state.envelope) ->
        {:reply, {:error, {:not_at_founding, state.envelope}}, state}

      true ->
        # Verification covers persistence, not only the
        # in-memory envelope: a contraction whose founding
        # envelope never reached the belief store is not
        # complete, because a restart would resurrect the
        # widened record. Retry the write here; only a
        # persisted founding envelope verifies.
        state = if state.persist_debt, do: persist_envelope(state), else: state

        if state.persist_debt do
          {:reply, {:error, {:contraction_not_persisted, state.envelope}}, state}
        else
          Cybernetic.Goldrush.Widening.note_contraction(state.child_id, stamp)

          {:reply, :ok,
           %{state | contraction_stamp: advance_stamp(state.contraction_stamp, stamp)}}
        end
    end
  end

  def handle_call({:close_txn, txn}, _from, state) do
    # The seam's push was acknowledged to its caller and
    # the caller asks to close the operation — with a
    # transaction-specific answer, because expiry may
    # have retired the operation while the caller was
    # delayed. The retention sweep runs first, here, so
    # expiry is deterministic at close: an operation
    # past deadline+grace unwinds before its delayed
    # close is judged, never after success is reported.
    #
    # - On the stack: it closes (finalized, acked,
    #   closed) and folds/persists as committed history
    #   — only now may it fold into the base (once every
    #   predecessor has folded), and a delayed cleanup
    #   naming it acts on nothing. This close — not the
    #   valve acknowledgement — ends the cleanup window,
    #   so an acknowledged-but-unclosed transaction
    #   remains nameable by a timeout caller. Closing an
    #   already-closed entry still on the stack (behind
    #   an unfinished predecessor) confirms again.
    # - Absent but folded as committed history
    #   (closed_txns, including an expiry-folded
    #   tighten): closure already happened; confirm.
    # - Absent otherwise: expiry, refusal, or cleanup
    #   retired it unfinished. Answer
    #   {:error, :txn_retired} and change nothing — the
    #   caller must not report success over organs that
    #   converged without this operation.
    state = sweep_expired_adoptions(state)

    cond do
      Enum.any?(state.self_adoptions, &(&1.txn == txn)) ->
        stack =
          Enum.map(state.self_adoptions, fn adoption ->
            if adoption.txn == txn do
              %{adoption | finalized: true, push_acked: true, closed: true}
            else
              adoption
            end
          end)

        {:reply, :ok, fold_closed(%{state | self_adoptions: stack})}

      MapSet.member?(state.closed_txns, txn) ->
        {:reply, :ok, state}

      true ->
        {:reply, {:error, :txn_retired}, state}
    end
  end

  @impl true
  def handle_info(:retry_envelope_persist, state) do
    {:noreply, persist_envelope(%{state | persist_retry_timer: nil})}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_cast({:usage_sample, memory_mb}, state) do
    {:noreply, %{state | last_usage_mb: memory_mb}}
  end

  def handle_cast({:finalize_self_amendment, txn}, state) do
    # The caller received its adoption reply: the
    # transaction is final against caller-timeout
    # cancellation. It is marked, not removed, and not
    # folded into the base — folding waits for the
    # operation to close, because a push refused after
    # this reply must still unwind the transaction and
    # rebase its successors, and a timeout caller's
    # cleanup must still be able to name it.
    stack =
      Enum.map(state.self_adoptions, fn adoption ->
        if adoption.txn == txn, do: %{adoption | finalized: true}, else: adoption
      end)

    {:noreply, fold_closed(%{state | self_adoptions: stack})}
  end

  def handle_cast({:convergence_acked, envelope_seq}, state) do
    # A convergence push landed in the valve under this
    # sequence: transactions rebased onto that push
    # generation are valve-acknowledged. They stay
    # nameable until they close — convergence is an
    # acknowledgement, not an operation closure.
    stack =
      Enum.map(state.self_adoptions, fn adoption ->
        if adoption.push_seq == envelope_seq do
          %{adoption | push_acked: true}
        else
          adoption
        end
      end)

    {:noreply, fold_closed(%{state | self_adoptions: stack})}
  end

  # ChildS3 push outcome, reported by transaction and
  # push generation (the envelope sequence the push
  # carried) from inside the valve handler.
  #
  # Acknowledgement marks the transaction valve-acked
  # under its current push generation; it does NOT fold
  # the identity into the base — folding waits for the
  # operation to close, so a timeout caller's cleanup
  # can still name an acknowledged transaction and
  # unwind exactly its contribution. An acknowledgement
  # naming a superseded push generation acks nothing:
  # a pre-rebase outcome never aliases onto the rebased
  # transaction.
  #
  # Refusal unwinds the transaction (and unacknowledged
  # non-tighten predecessors) and rebases successors,
  # so refused authority never stays operative through
  # a successor's envelope — including the latest
  # transaction's stale-sequence refusal: refused means
  # refused regardless of successor state, and a
  # convergence queued by an earlier unwind recomputes
  # without it instead of carrying it into force. Only
  # a successor that itself acknowledged stays operative
  # over a refused predecessor. A tighten refusal
  # retains the tighten (unwinding a narrowing would
  # widen) and converges the valve to the tightened
  # envelope. A refusal naming a retired transaction —
  # owner resume for this scope accepted the envelope
  # after its stamp, no contraction standing — folds it
  # as accepted history and acts on nothing; global
  # generation movement from an unrelated scope is not
  # that evidence.
  def handle_cast({:push_outcome, txn, seq, outcome}, state) do
    case Enum.find(state.self_adoptions, &(&1.txn == txn)) do
      nil ->
        # Already unwound, refused, or folded: the late
        # outcome acts on nothing in either organ — the
        # valve refused or superseded its push by
        # sequence, and this organ retired its identity.
        {:noreply, retire_txn(state, txn)}

      %{closed: true} ->
        {:noreply, state}

      entry ->
        case outcome do
          :acked ->
            if seq == entry.push_seq do
              stack =
                Enum.map(state.self_adoptions, fn adoption ->
                  if adoption.txn == txn do
                    %{adoption | finalized: true, push_acked: true}
                  else
                    adoption
                  end
                end)

              {:noreply, fold_closed(%{state | self_adoptions: stack})}
            else
              {:noreply, state}
            end

          {:refused, _reason} ->
            cond do
              retired_stamp?(state, entry.stamp) ->
                remaining = Enum.reject(state.self_adoptions, &(&1.txn == txn))
                {:noreply, fold_retired(state, [entry], remaining)}

              entry.kind == :tighten ->
                # Retain and close the tighten; unwind any
                # unacknowledged non-tighten predecessor
                # and converge the valve to the rebased
                # tightened envelope.
                state = mark_txn(state, txn, %{finalized: true, closed: true})
                entry = Enum.find(state.self_adoptions, &(&1.txn == txn))
                {unwound, remaining} = split_cleanup(state, entry)
                {:noreply, unwind_adoptions(state, unwound, remaining, true)}

              true ->
                {unwound, remaining} = split_cleanup(state, entry)
                {:noreply, unwind_adoptions(state, unwound, remaining)}
            end
        end
    end
  end

  def handle_cast({:cancel_self_amendment, txn}, state) do
    state = retire_txn(state, txn)

    # Late completion reconciliation, per transaction: the
    # handler adopted (and persisted) after its caller
    # timed out. Unwind exactly that transaction from the
    # stack — replaying and REBASING any later
    # transactions over the adoption base, so successive
    # cancellations cannot resurrect an already-cancelled
    # widening through a stale previous-envelope snapshot,
    # and finalized later changes are preserved. Under a
    # standing contraction the only lawful target is the
    # founding envelope: a cancellation that arrives
    # after a kill read a founding snapshot cannot restore
    # the previous widened envelope and undo the kill.
    # Under a stamp an owner resume for this scope
    # retired, with no contraction standing, the
    # cancellation acts on nothing: it folds as accepted
    # history under the post-resume envelope. A finalized
    # or closed transaction is not cancellable: its
    # caller received the adoption. A tighten is retained:
    # cancelling a narrowing would widen.
    case Enum.find(state.self_adoptions, &(&1.txn == txn)) do
      nil ->
        {:noreply, state}

      %{finalized: true} ->
        {:noreply, state}

      %{closed: true} ->
        {:noreply, state}

      %{kind: :tighten} ->
        {:noreply, mark_txn(state, txn, %{finalized: true, closed: true})}

      adoption ->
        remaining = Enum.reject(state.self_adoptions, &(&1.txn == txn))
        {:noreply, unwind_adoptions(state, [adoption], remaining)}
    end
  end

  defp mark_txn(state, txn, updates) do
    stack =
      Enum.map(state.self_adoptions, fn adoption ->
        if adoption.txn == txn, do: Map.merge(adoption, updates), else: adoption
      end)

    %{state | self_adoptions: stack}
  end

  # Retention sweep, run before any later amendment
  # merges so a later amendment can never inherit a
  # refused-by-timeout widening (or push it into
  # ChildS3 as part of its own envelope):
  #
  # - Expired unfinalized transactions unwind (their
  #   caller never received the adoption), except
  #   tightens, which are retained closed — unwinding
  #   a narrowing would widen.
  # - Finalized transactions whose retention window
  #   (deadline + grace) expired without a close report
  #   unwind, acknowledged or not: elapsed time does
  #   not establish that the caller reported success,
  #   and there is no enforced bound on how long a
  #   timeout caller's cleanup may be delayed. Expiry
  #   retires identity conservatively — it unwinds or
  #   refuses, it never folds an unfinished operation
  #   into accepted history. A delayed cleanup after
  #   expiry then acts on a retired identity.
  # - Tightens are the exception: retained and folded
  #   as the clamped base, with their identity
  #   tombstoned (fold_closed/1), so a delayed cleanup
  #   can never undo the narrowing.
  @txn_retention_grace_ms 60_000
  defp sweep_expired_adoptions(state) do
    now = System.monotonic_time(:millisecond)

    expired_unfinalized =
      Enum.filter(state.self_adoptions, fn adoption ->
        not adoption.finalized and adoption.deadline < now
      end)

    state =
      Enum.reduce(expired_unfinalized, state, fn adoption, acc ->
        if adoption.kind == :tighten do
          mark_txn(acc, adoption.txn, %{finalized: true, closed: true})
        else
          acc
        end
      end)

    unwind_now =
      Enum.filter(state.self_adoptions, fn adoption ->
        adoption.kind != :tighten and not adoption.closed and
          ((not adoption.finalized and adoption.deadline < now) or
             (adoption.finalized and
                adoption.deadline + @txn_retention_grace_ms < now))
      end)

    state =
      Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
        cond do
          adoption.deadline + @txn_retention_grace_ms >= now ->
            acc

          adoption.kind == :tighten and adoption.finalized and not adoption.closed ->
            # An expired tighten closes and folds (with
            # its identity tombstoned): the narrowing is
            # retained history, never accepted widening.
            mark_txn(acc, adoption.txn, %{closed: true, push_acked: true})

          adoption.kind == :tighten and adoption.closed and not adoption.push_acked ->
            # The convergence window closed without a
            # valve acknowledgement: the tightened
            # envelope is this organ's operative state
            # and folds as the clamped base; a successor
            # push carries the full envelope to the valve.
            mark_txn(acc, adoption.txn, %{push_acked: true})

          true ->
            acc
        end
      end)

    state = fold_closed(state)

    unwound =
      Enum.filter(unwind_now, fn adoption ->
        Enum.any?(state.self_adoptions, &(&1.txn == adoption.txn))
      end)

    if unwound == [] do
      state
    else
      unwound_txns = MapSet.new(Enum.map(unwound, & &1.txn))

      remaining =
        Enum.reject(state.self_adoptions, fn adoption ->
          MapSet.member?(unwound_txns, adoption.txn)
        end)

      unwind_adoptions(state, unwound, remaining)
    end
  end

  # Replay a stack over its base, rebasing every entry's
  # previous/envelope snapshots to the replayed chain.
  # Proposed bounds are absolute per key and were each
  # cohesion-checked at adoption against a static grant
  # ceiling, so a replayed subset cannot exceed the frame
  # the originals were checked against. A tighten entry
  # rebases as a clamp, never a merge: its proposed
  # values were adopted as a narrowing of the envelope
  # then in force, so replaying it over a smaller base
  # (a refused widening predecessor unwound) must not
  # widen the rebased envelope up to the tightened
  # value, and replaying it over a wider base must not
  # exceed the audited tightened bound.
  defp rebase_stack(base, stack) do
    {target, rebased} =
      Enum.reduce(stack, {base, []}, fn adoption, {envelope, acc} ->
        merged = apply_proposed(envelope, adoption)
        {merged, acc ++ [%{adoption | previous: envelope, envelope: merged}]}
      end)

    {target, rebased}
  end

  defp apply_proposed(envelope, %{kind: :tighten, proposed: proposed}) do
    Enum.reduce(proposed, envelope, fn
      {key, value}, acc when key in @bound_keys and is_integer(value) ->
        Map.put(acc, key, min(Map.fetch!(acc, key), value))

      {:worker_kinds, kinds}, acc when is_list(kinds) ->
        case Map.get(acc, :worker_kinds) do
          nil -> Map.put(acc, :worker_kinds, kinds)
          current -> Map.put(acc, :worker_kinds, Enum.filter(current, &(&1 in kinds)))
        end

      {:tool_acquisition, false}, acc ->
        Map.delete(acc, :tool_acquisition)

      {_key, _value}, acc ->
        acc
    end)
  end

  defp apply_proposed(envelope, %{proposed: proposed}) do
    Map.merge(envelope, proposed)
  end

  # Fold leading closed, valve-acknowledged transactions
  # into the base: their operations succeeded end to
  # end, so they are permanent history now, and the
  # remaining stack rebases over the folded base.
  # Acknowledged-but-unclosed transactions never fold:
  # their identity stays nameable for a timeout
  # caller's cleanup. Unacknowledged transactions never
  # fold: their push may still be refused, and the
  # refusal must unwind them.
  defp prune_closed(base, [%{push_acked: true, closed: true} = adoption | rest]) do
    prune_closed(apply_proposed(base, adoption), rest)
  end

  defp prune_closed(base, stack) do
    {target, rebased} = rebase_stack(base, stack)
    {base, rebased, target}
  end

  # Fold closed history into the base AND tombstone every
  # folded identity: pruning must never lose the identity
  # that stops a delayed cleanup from acting. A cleanup
  # naming a folded transaction — widening or tighten —
  # finds it retired and acts on nothing, instead of
  # falling through to snapshot restoration that could
  # undo a committed tighten. The committed envelope is
  # persisted so a restart restores exactly this history.
  defp fold_closed(state) do
    {base, stack, _target} = prune_closed(state.adoption_base, state.self_adoptions)
    surviving = MapSet.new(Enum.map(stack, & &1.txn))

    state =
      Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
        if MapSet.member?(surviving, adoption.txn) do
          acc
        else
          acc |> retire_txn(adoption.txn) |> note_closed_txn(adoption.txn)
        end
      end)

    persist_envelope(%{state | self_adoptions: stack, adoption_base: base})
  end

  # The envelope a restart may restore: the adoption
  # stack replayed in order over the base, keeping
  # exactly the completed and narrowing contributions.
  # A closed, valve-acknowledged entry applies wherever
  # it sits — a completed successor survives restart
  # even behind an unfinished predecessor, so its
  # restriction (or widening) is never discarded with
  # the predecessor. A tighten entry applies as a clamp
  # whether closed or merely retained, so a narrowing
  # is never lost. Every other entry — unacked,
  # unclosed, merely acknowledged, or closed without a
  # valve acknowledgement — contributes nothing:
  # candidate authority is never promoted into accepted
  # history by persistence or restart. (Folding into
  # the base stays leading-prefix only in prune_closed:
  # identity remains nameable until predecessors fold;
  # only this persistence replay looks past them.)
  defp committed_envelope(state) do
    Enum.reduce(state.self_adoptions, state.adoption_base, fn adoption, acc ->
      cond do
        adoption.closed and adoption.push_acked ->
          apply_proposed(acc, adoption)

        adoption.kind == :tighten ->
          apply_proposed(acc, adoption)

        true ->
          acc
      end
    end)
  end

  # A snapshot cleanup target never widens past the
  # envelope now in force: bound keys clamp to the
  # current values, the kind allowance intersects, and
  # tool acquisition stands only if it stands now. This
  # is the identity-less backstop behind the tombstones —
  # a delayed cleanup whose transaction identity is gone
  # (pruned, or lost across an organ restart) still
  # cannot undo a committed tighten or resurrect a
  # refused widening by restoring its previous snapshot.
  defp clamp_snapshot(previous, current) do
    clamped =
      Enum.reduce(@bound_keys, previous, fn key, acc ->
        Map.put(acc, key, min(Map.fetch!(acc, key), Map.fetch!(current, key)))
      end)

    clamped =
      case {Map.get(previous, :worker_kinds), Map.get(current, :worker_kinds)} do
        {_prev, nil} ->
          clamped

        {nil, current_kinds} ->
          Map.put(clamped, :worker_kinds, current_kinds)

        {prev_kinds, current_kinds} ->
          Map.put(clamped, :worker_kinds, Enum.filter(prev_kinds, &(&1 in current_kinds)))
      end

    if Map.get(previous, :tool_acquisition) == true and
         Map.get(current, :tool_acquisition) == true do
      clamped
    else
      Map.delete(clamped, :tool_acquisition)
    end
  end

  # A stamp an owner resume retired: acceptance for THIS
  # child's scope recorded after the stamp, and no
  # contraction standing. Global generation movement
  # from an unrelated child's kill or resume is not
  # acceptance of this child's operation and retires
  # nothing; an epoch-only move is a rollback —
  # contraction authority, not retirement. Retired
  # transactions fold into the base as accepted history;
  # they never contract the post-resume envelope.
  defp retired_stamp?(state, {generation, _epoch}) do
    Cybernetic.Goldrush.Widening.accepted_after?(state.child_id, generation) and
      not Cybernetic.Goldrush.Widening.contracted?(state.child_id)
  end

  defp retired_stamp?(_state, _stamp), do: false

  defp stamp_retired?(state, stamp), do: retired_stamp?(state, stamp)

  defp fold_retired(state, entries, remaining) do
    base =
      Enum.reduce(entries, state.adoption_base, fn adoption, acc ->
        apply_proposed(acc, adoption)
      end)

    {_target, stack} = rebase_stack(base, remaining)

    state =
      Enum.reduce(entries, state, fn adoption, acc ->
        acc |> retire_txn(adoption.txn) |> note_closed_txn(adoption.txn)
      end)

    persist_envelope(%{state | adoption_base: base, self_adoptions: stack})
  end

  defp unwind_adoptions(state, unwound, remaining, force_convergence \\ false) do
    if Cybernetic.Goldrush.Widening.contracted?(state.child_id) do
      # Standing contraction: founding only, stack closed.
      Enum.each(unwound, fn adoption ->
        Log.record(:amendment_refused, %{
          child_id: state.child_id,
          proposed: adoption.envelope,
          reason: :stale_request,
          restored: true
        })
      end)

      state =
        Enum.reduce(unwound ++ remaining, state, fn adoption, acc ->
          retire_txn(acc, adoption.txn)
        end)

      install_unwound(state, state.founding_envelope, state.founding_envelope, [])
    else
      {retired, active} =
        Enum.split_with(unwound, fn adoption -> retired_stamp?(state, adoption.stamp) end)

      state = fold_retired(state, retired, remaining)

      if active == [] and not force_convergence do
        state
      else
        {base, stack, target} = prune_closed(state.adoption_base, state.self_adoptions)
        surviving = MapSet.new(Enum.map(stack, & &1.txn))

        state =
          Enum.reduce(state.self_adoptions, state, fn adoption, acc ->
            if MapSet.member?(surviving, adoption.txn) do
              acc
            else
              acc |> retire_txn(adoption.txn) |> note_closed_txn(adoption.txn)
            end
          end)

        Enum.each(active, fn adoption ->
          Log.record(:amendment_refused, %{
            child_id: state.child_id,
            proposed: adoption.envelope,
            reason: :stale_request,
            restored: true
          })
        end)

        state =
          Enum.reduce(active, state, fn adoption, acc -> retire_txn(acc, adoption.txn) end)

        install_unwound(state, target, base, stack)
      end
    end
  end

  defp install_unwound(state, target, base, stack) do
    # The remaining stack installs BEFORE the envelope
    # change persists, so the committed record reflects
    # exactly the surviving transactions — never the
    # pre-unwind stack replayed over the new base.
    new_state =
      envelope_changed(%{
        state
        | envelope: target,
          adoption_base: base,
          self_adoptions: stack,
          contraction_stamp:
            if(at_founding?(state, target),
              do: current_stamp(state.child_id),
              else: state.contraction_stamp
            )
      })

    # Remaining transactions were rebased onto this
    # envelope: their push generation advances to this
    # sequence, which the convergence below carries into
    # the valve. A pre-rebase push outcome naming the
    # old generation can neither ack nor fold them.
    stack =
      Enum.map(stack, fn adoption ->
        %{adoption | push_seq: new_state.envelope_seq}
      end)

    new_state = %{new_state | self_adoptions: stack}

    # Converge the valve: a later transaction may already
    # have pushed an envelope inheriting the unwound
    # widening into ChildS3. ChildS5 never calls ChildS3;
    # the widening ledger spawns the stamp- and
    # sequence-guarded convergence push, bound to this
    # unwind's stamp and sequence so a retired delivery
    # acts on nothing.
    Cybernetic.Goldrush.Widening.converge_envelope(
      state.child_id,
      target,
      new_state.envelope_seq,
      current_stamp(state.child_id)
    )

    new_state
  end

  defp at_founding?(state, envelope) do
    Map.take(envelope, @bound_keys) ==
      Map.take(state.founding_envelope, @bound_keys) and
      Map.get(envelope, :worker_kinds) ==
        Map.get(state.founding_envelope, :worker_kinds) and
      Map.get(envelope, :tool_acquisition) ==
        Map.get(state.founding_envelope, :tool_acquisition)
  end

  defp stamp_current?(_state, nil), do: false

  defp stamp_current?(state, {generation, epoch}) do
    Cybernetic.Goldrush.Widening.guard_valid?(state.child_id, {generation, epoch})
  end

  defp stamp_current?(_state, _other), do: false

  defp current_stamp(child_id) do
    {Cybernetic.Goldrush.Widening.current_generation(),
     Cybernetic.Goldrush.Widening.child_epoch(child_id)}
  end

  defp advance_stamp(nil, stamp), do: stamp

  defp advance_stamp({generation, epoch} = recorded, {new_generation, new_epoch} = stamp) do
    if {new_generation || 0, new_epoch} >= {generation || 0, epoch},
      do: stamp,
      else: recorded
  end

  # The envelope a child is founded with: its grant limits,
  # plus the worker-kind allowance when the grant carries
  # one (producing-S1 build). Folding the allowance into the
  # envelope means every existing envelope mechanism —
  # amendment, tightening, restore, metrics — carries it
  # unchanged, and a grant with no allowance produces the
  # exact pre-seam envelope.
  #
  # The tool-acquisition allowance (Track B) folds the
  # same way, with one asymmetry: it is folded only when
  # granted (`true`), so a grant that withholds it produces
  # the exact legacy envelope, and the gate reads absence
  # as the default ceiling.
  defp envelope_for(grant) do
    envelope =
      case Map.get(grant, :worker_kinds) do
        nil -> grant.limits
        kinds -> Map.put(grant.limits, :worker_kinds, kinds)
      end

    if Map.get(grant, :tool_acquisition) == true do
      Map.put(envelope, :tool_acquisition, true)
    else
      envelope
    end
  end

  # The effective cohesion ceiling: the grant's ceiling
  # merged over the founding limits — a dimension the
  # ceiling map omits carries no room beyond founding. A
  # grant with no ceiling field at all has its founding
  # envelope AS its ceiling: zero self-widening room, the
  # legacy behavior stated as a value rather than a
  # special case.
  defp cohesion_ceiling_for(grant) do
    case Map.get(grant, :cohesion_ceiling) do
      nil -> grant.limits
      ceiling -> Map.merge(grant.limits, ceiling)
    end
  end

  # The three-leg join. Parent leg first (any deny denies);
  # kind leg second (producing-S1: when the envelope carries
  # a worker-kind allowance, the offered kind must be in
  # it); envelope leg last (the unit must not already stand
  # outside its envelope — occupancy or window count beyond
  # the bound; the valve in ChildS3 refuses the admission
  # that would itself cross the bound).
  defp decide(state, snapshot) do
    case parent_leg(state) do
      :allow ->
        case kind_leg(state, snapshot) do
          :allow -> envelope_leg(state, snapshot)
          denial -> denial
        end

      {:deny, _} = denial ->
        denial

      {:deny, _, _} = denial ->
        denial
    end
  end

  defp envelope_leg(state, snapshot) do
    cond do
      snapshot.active > state.envelope.workers -> {:deny, :envelope, :workers}
      snapshot.window_count > state.envelope.rate_limit -> {:deny, :envelope, :rate_limit}
      true -> :allow
    end
  end

  # The kind leg. An envelope with no `:worker_kinds` key —
  # every legacy grant — leaves admission kind-blind. With
  # an allowance in force the offered kind must be a member;
  # unkinded work (kind nil) is denied too, fail-closed:
  # the allowance is not a bypass around itself.
  defp kind_leg(state, snapshot) do
    case Map.get(state.envelope, :worker_kinds) do
      nil ->
        :allow

      kinds ->
        if Map.get(snapshot, :kind) in kinds do
          :allow
        else
          {:deny, :envelope, :worker_kind}
        end
    end
  end

  defp parent_leg(%{policies: []}), do: :allow

  defp parent_leg(state) do
    eval_context = %{
      action: :admit_work,
      resource: %{child_id: state.child_id, purpose: state.purpose},
      environment: %{},
      context: %{
        principal: "vsm_child:" <> state.child_id,
        authenticated: false,
        source: :recursive_child
      }
    }

    Enum.reduce_while(state.policies, :allow, fn policy_id, _acc ->
      case safe_evaluate(policy_id, eval_context) do
        :allow -> {:cont, :allow}
        :deny -> {:halt, {:deny, :parent_policy}}
        {:error, reason} -> {:halt, {:deny, :policy_error, reason}}
      end
    end)
  end

  # Pipeline.evaluate/3 reads ETS directly; an unavailable
  # Pipeline (or a bound policy with no active version, which
  # the Pipeline answers {:error, :policy_not_found}) is a
  # deny, fail-closed — never an allow and never a crash of
  # the child's S5.
  defp safe_evaluate(policy_id, eval_context) do
    Pipeline.evaluate(policy_id, eval_context)
  rescue
    _ -> {:error, :pipeline_unavailable}
  catch
    :exit, _ -> {:error, :pipeline_unavailable}
  end

  # Local adoption: the envelope changes here, and the
  # CALLER (scale_child/2, tighten/2) completes the
  # adoption by pushing the bounds into ChildS3 before it
  # replies — so "adopted" still means in force at the
  # API surface, while ChildS5 itself never calls ChildS3.
  # (ChildS3 calls ChildS5 synchronously in authorize/2;
  # a synchronous return call from inside an amendment
  # would close a deadlock cycle, and the usage figure is
  # therefore pushed to ChildS5 by ChildS3, never pulled.)
  defp adopt_local(state, merged, record_type, extra, entry) do
    Log.record(
      record_type,
      Map.merge(%{child_id: state.child_id, envelope: merged}, extra)
    )

    # Every adoption is also the continuity write (step 5):
    # the envelope now in force is the one a restart
    # restores. Every adoption — self, parent, tighten —
    # stacks its transaction over the existing stack: a
    # successor never silently absorbs an unacknowledged
    # predecessor into a new base, because that
    # predecessor's push may still be refused, and the
    # refusal must rebase this successor instead of
    # leaving refused authority operative through it.
    base =
      if state.self_adoptions == [],
        do: state.envelope,
        else: state.adoption_base

    # The transaction stacks BEFORE the envelope change
    # persists, so the committed record envelope_changed
    # writes can never include this unfinished candidate:
    # committed history is folded entries plus retained
    # tightens only. envelope_changed/1 bumps the
    # sequence by exactly one, so the entry names the
    # sequence the change is about to publish.
    adoption = %{
      txn: entry.txn,
      kind: entry.kind,
      previous: state.envelope,
      envelope: merged,
      proposed: entry.proposed,
      deadline: entry.deadline,
      finalized: false,
      push_acked: false,
      # Operation closure: false until the seam reports
      # push success end to end. Acknowledgement alone
      # never folds the entry — its identity and
      # contribution stay nameable for a timeout
      # caller's cleanup, and retention expiry unwinds
      # it conservatively instead of accepting it.
      closed: false,
      stamp: entry.stamp,
      seq: state.envelope_seq + 1,
      # Push generation: the envelope sequence an outcome
      # must name to ack this entry. A rebase advances it
      # to the convergence sequence, so a pre-rebase
      # outcome cannot alias onto the rebased entry.
      push_seq: state.envelope_seq + 1
    }

    new_state =
      envelope_changed(%{
        state
        | envelope: merged,
          adoption_base: base,
          self_adoptions: state.self_adoptions ++ [adoption]
      })

    {:reply, {:ok, merged, state.envelope, state.child_id, new_state.envelope_seq}, new_state}
  end

  defp refuse_amendment(state, proposed, reason) do
    Log.record(:amendment_refused, %{
      child_id: state.child_id,
      proposed: proposed,
      reason: reason
    })

    {:reply, {:error, :amendment_refused, reason}, state}
  end

  # The cohesion frame check (self-amendment only): the
  # merged candidate may not exceed the effective ceiling
  # on any bound, and a worker-kind widening must stay
  # inside the grant's cohesion kinds. The frame binds the
  # child's own authority only — the parent path
  # (amend/2) never consults it.
  defp cohesion_check(state, merged, proposed) do
    if Enum.any?(@bound_keys, fn k -> merged[k] > state.cohesion_ceiling[k] end) or
         kinds_beyond_cohesion?(state, proposed) or
         tool_acquisition_beyond_cohesion?(state, proposed) do
      {:error, :exceeds_cohesion_ceiling}
    else
      :ok
    end
  end

  # The cohesion frame budgets no tool dimension: the
  # ceiling's vocabulary is the numeric bounds and the
  # cohesion kinds, and neither denominates Magg-mediated
  # tool acquisition (Track B). A self-amendment flipping
  # the tool-acquisition allowance on is therefore always
  # beyond the frame — acquisition is granted by the level
  # above (founding grant or the amendment path), never
  # self-granted. Turning it off is the tightening
  # direction and needs no room.
  defp tool_acquisition_beyond_cohesion?(state, proposed) do
    tool_acquisition_widens?(state.envelope, proposed)
  end

  # Only a widening is framed. Narrowing the allowance —
  # including setting the first one, which narrows from
  # unrestricted — is the tightening direction and needs
  # no room. A widening is within the frame only when the
  # grant carries cohesion kinds and the proposed set is
  # inside them.
  defp kinds_beyond_cohesion?(state, proposed) do
    case Map.fetch(proposed, :worker_kinds) do
      :error ->
        false

      {:ok, kinds} ->
        kinds_widen?(state.envelope, proposed) and
          not within_cohesion_kinds?(state, kinds)
    end
  end

  defp within_cohesion_kinds?(%{cohesion_kinds: nil}, _kinds), do: false

  defp within_cohesion_kinds?(state, kinds) do
    Enum.all?(kinds, &(&1 in state.cohesion_kinds))
  end

  defp constitutional_check(merged) do
    if merged.workers > @ceilings.workers or merged.memory_mb > @ceilings.memory_mb do
      {:error, :exceeds_ceiling}
    else
      :ok
    end
  end

  defp usage_check(state, merged) do
    if merged.memory_mb < state.last_usage_mb do
      {:error, :below_current_usage}
    else
      :ok
    end
  end

  # The subdivision-commitments check (Pedram-route
  # step 2, spec §5.3 + §4.2(d)): a candidate envelope —
  # on the amendment, self-amendment, and tightening
  # paths alike — may not fall below the summed bounds of
  # the unit's live sub-nodes on any dimension. The
  # commitments are computed by the client from
  # Lifecycle's directory and presented with the ask,
  # exactly as the usage figure is pushed rather than
  # pulled; the handler only compares.
  defp commitments_exceeded?(merged, commitments) do
    Enum.any?(@bound_keys, fn k -> merged[k] < Map.get(commitments, k, 0) end)
  end

  defp commitments_check(merged, commitments) do
    if commitments_exceeded?(merged, commitments) do
      {:error, :subnode_commitments}
    else
      :ok
    end
  end

  # Self-adoption: the same local adoption as the amendment
  # path (the caller completes it by pushing the bounds
  # into ChildS3), recorded under its own type with the
  # before/after envelopes and the ceiling the ask was
  # checked against, so the trail shows the unit deciding
  # inside its frame.
  defp adopt_self(state, merged, proposed, context, deadline) do
    extra =
      %{
        proposed: proposed,
        previous_envelope: state.envelope,
        cohesion_ceiling: state.cohesion_ceiling
      }
      |> with_cycle(context)

    adopt_local(state, merged, :self_amendment_adopted, extra, %{
      txn: Map.get(context, :txn),
      proposed: proposed,
      deadline: deadline,
      kind: :self,
      stamp:
        {Map.get(context, :widening_generation) ||
           Cybernetic.Goldrush.Widening.current_generation(),
         Map.get(context, :widening_epoch) ||
           Cybernetic.Goldrush.Widening.child_epoch(state.child_id)}
    })
  end

  defp refuse_self_amendment(state, proposed, reason, context) do
    record =
      %{
        child_id: state.child_id,
        proposed: proposed,
        reason: reason,
        envelope: state.envelope,
        cohesion_ceiling: state.cohesion_ceiling
      }
      |> with_cycle(context)

    Log.record(:amendment_refused, record)

    {:reply, {:error, :amendment_refused, reason}, state}
  end

  defp with_cycle(record, context) do
    case Map.fetch(context, :cycle) do
      {:ok, cycle} -> Map.put(record, :cycle, cycle)
      :error -> record
    end
  end

  # Widening, for the kind allowance, is set growth: a
  # tightening may only drop kinds (or add the first
  # allowance where none was in force — narrowing from
  # unrestricted), never add a kind the current envelope
  # does not already allow.
  defp kinds_widen?(envelope, bounds) do
    case {Map.get(envelope, :worker_kinds), Map.fetch(bounds, :worker_kinds)} do
      {_current, :error} -> false
      {nil, {:ok, _proposed}} -> false
      {current, {:ok, proposed}} -> not Enum.all?(proposed, &(&1 in current))
    end
  end

  defp validate_amendment(bounds) when is_map(bounds) do
    keys = Map.keys(bounds)
    limit_keys = Enum.filter(keys, &(&1 in @bound_keys))

    cond do
      keys == [] ->
        {:error, :invalid_bounds}

      not valid_amendment_keys?(keys) ->
        {:error, :invalid_bounds}

      not Enum.all?(limit_keys, fn k ->
        v = Map.fetch!(bounds, k)
        is_integer(v) and v > 0
      end) ->
        {:error, :invalid_bounds}

      rate_limit_below_floor?(bounds) ->
        {:error, :below_rate_limit_floor}

      not valid_amendment_allowances?(bounds) ->
        {:error, :invalid_bounds}

      true ->
        :ok
    end
  end

  defp validate_amendment(_bounds), do: {:error, :invalid_bounds}

  # The ratchet floor, enforced here so every path that
  # shares this validation — amendment, self-amendment,
  # tightening, and the self-amendment room check — refuses
  # it identically (the room answer can never promise what
  # adoption would refuse). A `rate_limit` at the floor is
  # lawful; the refusal is strictly below it.
  defp rate_limit_below_floor?(bounds) do
    case Map.fetch(bounds, :rate_limit) do
      {:ok, rate_limit} -> rate_limit < @min_rate_limit
      :error -> false
    end
  end

  # An amendment may name only the numeric bounds, the
  # worker-kind allowance, and the tool-acquisition
  # allowance (Track B) — anything else is not an
  # amendment this seam decides.
  defp valid_amendment_keys?(keys) do
    Enum.all?(keys, &(&1 in @bound_keys or &1 == :worker_kinds or &1 == :tool_acquisition))
  end

  # The amendment's allowances: the kind list and the
  # tool-acquisition flag, each valid in its own terms.
  defp valid_amendment_allowances?(bounds) do
    valid_amendment_kinds?(bounds) and valid_amendment_tool_acquisition?(bounds)
  end

  # An amendment's kind allowance may be any list of known
  # kinds — including the empty list (a full stop on kinded
  # work) — but never an unknown kind.
  defp valid_amendment_kinds?(bounds) do
    case Map.fetch(bounds, :worker_kinds) do
      :error -> true
      {:ok, kinds} -> is_list(kinds) and Enum.all?(kinds, &(&1 in Worker.kinds()))
    end
  end

  # An amendment's tool-acquisition allowance is a boolean
  # when it is carried at all (Track B).
  defp valid_amendment_tool_acquisition?(bounds) do
    case Map.fetch(bounds, :tool_acquisition) do
      :error -> true
      {:ok, value} -> is_boolean(value)
    end
  end

  # Widening, for the tool-acquisition allowance, is the
  # flip onto granted: a tightening may only drop the
  # allowance (or restate it where it already stands),
  # never grant it — granting is the amendment path's
  # deliberate act, not a settlement's side effect.
  defp tool_acquisition_widens?(envelope, bounds) do
    case Map.fetch(bounds, :tool_acquisition) do
      :error -> false
      {:ok, true} -> Map.get(envelope, :tool_acquisition) != true
      {:ok, _other} -> false
    end
  end

  # The improvement decision (step 3): S5 re-validates
  # the non-envelope vocabulary against its own statement
  # of the ranges — an independent decider does not take
  # the generator's word for the vocabulary, any more
  # than it takes a proposer's word for an amendment's
  # shape. The ranges restated here ARE the vocabulary
  # (§6.3); the engine's construction seam states them
  # too, and the two statements are kept in agreement by
  # the proving-bar tests that drive both.
  defp decide_improvement_local(state, %{key: key, value: value}) do
    case key do
      :history_window -> improvement_range(value, &is_integer/1, 2, 16)
      :low_headroom -> improvement_range(value, &is_number/1, 0.05, 0.5)
      :tighten_bias -> improvement_range(value, &is_number/1, -0.15, 0.15)
      :cycle_interval_ms -> improvement_range(value, &is_integer/1, 1_000, 3_600_000)
      :kind_mix -> decide_kind_mix(state, value)
      :trial_subnode -> decide_trial(value)
      _other -> {:error, :inexpressible}
    end
  end

  defp decide_improvement_local(_state, _descriptor), do: {:error, :inexpressible}

  defp improvement_range(value, check, low, high) do
    if check.(value) and value >= low and value <= high do
      :ok
    else
      {:error, :invalid_bounds}
    end
  end

  # The kind mix is a dispatch preference INSIDE the
  # allowance in force: with an allowance, every kind the
  # mix names must already be allowed — a mix that named
  # an outside kind would be an allowance widening
  # smuggled through a preference, and is refused with
  # the frame's own reason. With no allowance in force
  # the unit is kind-unrestricted and any known kind may
  # be preferred.
  defp decide_kind_mix(state, value) when is_map(value) do
    if mix_shape_valid?(value) do
      mix_within_allowance(state, value)
    else
      {:error, :invalid_bounds}
    end
  end

  defp decide_kind_mix(_state, _value), do: {:error, :invalid_bounds}

  defp mix_shape_valid?(value) do
    keys = Map.keys(value)

    keys != [] and Enum.all?(keys, &(&1 in [:issue, :pr])) and
      Enum.all?(value, fn {_class, kind} -> kind in Worker.kinds() end)
  end

  defp mix_within_allowance(state, value) do
    case Map.get(state.envelope, :worker_kinds) do
      nil -> :ok
      allowed -> allowance_verdict(value, allowed)
    end
  end

  defp allowance_verdict(value, allowed) do
    if Enum.all?(value, fn {_class, kind} -> kind in allowed end) do
      :ok
    else
      {:error, :exceeds_cohesion_ceiling}
    end
  end

  # A trial sub-node's shape: one clean id segment,
  # positive budgets over the bound keys, a real expiry.
  # Whether the subdivision can afford it is the
  # spawner's question at spawn time, not this decision's.
  defp decide_trial(value) when is_map(value) do
    segment = Map.get(value, :segment)
    budgets = Map.get(value, :budgets)
    trial_cycles = Map.get(value, :trial_cycles)

    if trial_shape_valid?(value, segment) and trial_budgets_valid?(budgets) and
         is_integer(trial_cycles) and trial_cycles >= 1 do
      :ok
    else
      {:error, :invalid_bounds}
    end
  end

  defp decide_trial(_value), do: {:error, :invalid_bounds}

  defp trial_shape_valid?(value, segment) do
    Map.keys(value) -- [:segment, :budgets, :trial_cycles] == [] and
      is_binary(segment) and segment != "" and not String.contains?(segment, "/")
  end

  defp trial_budgets_valid?(budgets) do
    is_map(budgets) and budgets != %{} and
      Enum.all?(budgets, fn {k, v} -> k in @bound_keys and is_integer(v) and v > 0 end)
  end

  defp valid_purpose?(purpose) when is_binary(purpose), do: purpose != ""
  defp valid_purpose?(nil), do: false
  defp valid_purpose?(_other), do: true

  defp valid_limits?(limits) when is_map(limits) do
    Enum.all?(@bound_keys, fn k ->
      v = Map.get(limits, k)
      is_integer(v) and v > 0
    end)
  end

  defp valid_limits?(_limits), do: false

  defp valid_policies?(policies) when is_list(policies) do
    Enum.all?(policies, &is_binary/1)
  end

  defp valid_policies?(_policies), do: false
end
