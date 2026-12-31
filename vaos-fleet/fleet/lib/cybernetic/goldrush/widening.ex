defmodule Cybernetic.Goldrush.Widening do
  @moduledoc """
  Live GoldRush widening (issue #8, Pedram route): a child
  that matches a rule acts immediately, widening its own
  envelope through the existing self-amendment seam
  (`Cybernetic.VSM.Recursive.Supervisor.self_scale_child/3`)
  — only inside the parent-set cohesion ceiling, with every
  widening audit-logged, and with kill / rollback restoring
  the founding envelope at any time.

  ## Where the work runs

  The GenServer is a short-transition ledger only: reserve,
  complete, kill, resume. It never calls the seam and never
  scans the audit log, so kill and rollback cannot queue
  behind widening work. The seam call, the audit writes, and
  the rollback push run in the CALLER's process (the same
  orchestration shape ChildS5's tighten client uses).

  The kill fence itself is an ETS table owned by
  `Cybernetic.VSM.Recursive.Supervisor` (it outlives this
  worker and every child), read directly by
  `self_scale_child/3` — a direct call to the seam is fenced
  while killed, with no synchronous call into this worker.
  Kill sets the fence in the caller before anything else, so
  the fence is in force even if the ledger call or the audit
  write is slow. Kill state is also persisted to a state
  file (atomic rename) and re-asserted into ETS at worker
  start: a worker restart does not release a kill. If the
  fence table is recreated while this worker is alive but
  has not re-asserted, `fenced?/1` fails closed.

  ## Refusal finality

  A widening is reserved in the durable ledger, then an
  `:widening_intent` record is written synchronously; only
  then is the seam called. No durable audit, no widening.
  If the seam refuses, the envelope is verified unchanged;
  a late landing (push timeout, empty ledger, a kill that
  arrived mid-flight) is rolled back to the pre-ask envelope
  and recorded. A refusal is never left to become operative
  later.

  ## Rollback authority

  Rollback restores the founding envelope read from ChildS5
  (grant-derived, always present), through the parent path
  (`scale_child/2`, which the kill fence does not block —
  contracting authority is never fenced). A transient read
  failure is retried and never deletes the widening record:
  the authority to roll back survives it.

  ## Two-organ contraction verification

  Kill, cancel, and cleanup carry a contraction stamp
  {kill generation, rollback epoch}. ChildS5 and ChildS3
  each re-verify the stamp in their own handler against
  their own founding envelope/bounds: a restore carrying
  a stale stamp, or landing under a standing fence, may
  install the founding envelope only — never a pre-kill
  widened envelope, and never a caller-supplied fallback
  target. A contraction is complete only when BOTH
  organs verify at founding under the stamp; anything
  less is a persisted recovery debt that reconciliation
  retries during normal operation, not only at startup.
  Verification is bound to the stamp and to the recovery
  identity it discharges: a stale stamp never verifies,
  a delayed completion retires only its own debt, and a
  completion naming a retired identity — debt already
  discharged or retired by an owner resume — acts on
  nothing: it cannot recreate debt, re-fence, or revoke
  a legitimate post-resume widening. Debt-creating casts
  are likewise bound to the stamp and envelope sequence
  they were decided under. Ordinary ChildS3 pushes
  carry the adoption's envelope sequence, so a push
  delayed past a cancellation unwind is refused at the
  valve instead of resurrecting cancelled bounds.
  Organ init revalidates the standing contraction after
  its belief read, kill enumeration sees organs before
  Lifecycle registration, and registration itself is a
  contraction handshake: a child registering under a
  standing kill installs founding only.

  ## Not-applicable contractions, and debt origins

  A contraction is owed only by a contraction subject:
  a child that may hold widened state, evidenced by an
  organ (ChildS5 or ChildS3 — a suspended organ is
  still an organ), by live-child registration, by a
  widening record in the ledger in a non-terminal
  status, or by a persisted envelope belief (ChildS5's
  durable state outlives its process — the Astra
  R4/R5/R6 rounds pin that a child holding only a
  widened belief still owes its contraction). A kill
  scope that names no child — the GoldRush origination
  scope is the standing example — is a fence, not a
  subject: it has no founding envelope and nothing to
  restore. Debt creation stays
  conservative (a kill establishes its debts before
  acknowledgement, whoever the targets are), but at
  the verification point a restore that fails
  `:child_unavailable` against a target with NONE of
  that evidence is verified complete as
  `{:ok, :not_applicable}` instead of becoming a
  recovery debt: there is provably nothing to restore.
  Anything that cannot be proven outside the topology
  (the ledger unreachable, an organ present, a record
  standing) keeps the failure and the debt — fail
  closed. Before this cure, the origination scope's
  restore failure became a persisted debt that
  reconciliation retried forever and no resume could
  retire (below), and every daemon boot wrote another
  rollback record against it.

  Every recovery debt also records its ORIGIN — the
  reason it was created under — beside its current
  reason. The distinction matters because a failed
  reconciliation re-puts its debt as
  `:reconcile_failed`: the current reason mutates, the
  origin does not. An owner resume retires kill debts
  by origin (debts persisted before origins were
  recorded fall back to their current reason, and a
  debt still carrying its deterministic `kill-` id is
  a kill debt by construction; a pre-origin debt whose
  id a failed reconcile already re-minted carries no
  surviving kill evidence and stands until
  reconciliation verifies its contraction); rollback,
  persistence, and convergence debts keep their own
  origins and still owe verified founding after any
  resume.

  ## Operation-lifetime binding

  Every completion, cleanup, convergence, and
  reconciliation message carries the identity of the
  operation that originated it — contraction stamp,
  envelope sequence, transaction, or recovery attempt —
  captured when that operation started, never re-read
  when a delayed message is finally sent. Handlers
  refuse, or treat as founding-only under a standing
  contraction, anything whose originating identity a
  resume has retired: a retired operation acts on
  nothing and cannot recreate debt, re-fence, or
  contract legitimate post-resume authority. Cleanup of
  a failed amendment unwinds its transaction and any
  unacknowledged predecessor from the adoption stack,
  rebasing successors over the remaining base, so a
  refused predecessor's envelope is never restored by a
  successor's cleanup. Organ init also compares the
  contraction stamp across its belief read: a kill and
  resume completing during the read still govern the
  start, which installs founding only.

  Transaction lifetime runs beyond the valve
  acknowledgement: an acknowledged transaction stays
  nameable on ChildS5's adoption stack — with its
  envelope contribution — until its operation closes
  (the seam reports push success, a cleanup names it,
  or the retention window expires at a later amendment
  sweep). A timeout caller's cleanup naming an
  acknowledged-but-unclosed transaction therefore
  unwinds exactly that contribution and rebases
  successors, instead of no-oping over a widening the
  caller was told failed. A refused push is refused
  regardless of successor state: the latest
  transaction's stale-sequence refusal unwinds it and
  recomputes the convergence target without it; only
  a successor that itself acknowledged stays operative
  over a refused predecessor. Retirement evidence is
  scope-specific: a transaction folds as accepted
  history only when an owner resume for THIS child (or
  for all children) accepted the envelope after the
  transaction's stamp. Global generation movement from
  an unrelated child's kill or resume is not acceptance
  of this child's unfinished operation, and a guard
  stamp is invalidated only by a kill, resume, or
  rollback that actually applied to this child's scope.

  A kill establishes its contraction
  debt in the ledger before it is acknowledged — if the
  kill caller dies before verified restoration, the debt
  (not the caller) drives reconciliation. Stamp
  verification covers restart and persistence, not only
  in-memory organs: an organ that starts under a standing
  fence or contraction marker installs its founding
  envelope only, whatever persisted belief says, and a
  contraction whose belief persistence failed stays an
  unverified recovery debt until the founding envelope
  is actually persisted.

  ## Authentication

  `resume/3` requires the owner token configured at start
  (`:owner_token` option or `:goldrush_widening_owner_token`
  application config). With no token configured, resume is
  always refused — fail closed. Kill needs no token:
  contracting authority is safe to exercise.
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.WideningPolicy
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor, as: Recursive

  @fence_table :goldrush_widening_kill
  @active_statuses [
    "adopted",
    "reserved",
    "prepared",
    "refused_unverified",
    "interrupted",
    "rollback_failed"
  ]
  @audit_timeout_ms 5_000
  @contract_audit_timeout_ms 500

  # ----------------------------------------------------------------
  # Client: widening (runs in the caller)
  # ----------------------------------------------------------------

  @doc """
  Act on a rule match immediately: widen `ask.child_id`
  toward `ask.bounds` inside its cohesion ceiling.

  Returns `{:ok, envelope, widening_id}` when the widening
  is in force and audit-logged; `{:error, :hard_ban, ban}`
  for a banned ask; `{:error, :exceeds_cohesion_ceiling}`
  verbatim when the ask exceeds the frame (including the
  zero-room no-ceiling case); `{:error, :widening_killed}`
  while the kill switch stands; `{:error, :audit_unavailable}`
  when no durable audit record can be written (nothing is
  widened); or the seam's refusal reason.
  """
  @spec widen(map(), keyword()) ::
          {:ok, map(), String.t()}
          | {:error, :hard_ban, WideningPolicy.ban()}
          | {:error, atom()}
  def widen(ask, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)

    with :ok <- validate_or_refuse(ask),
         {:ok, widening_id, generation, epoch} <- reserve(server, ask) do
      case child_snapshot(ask.child_id) do
        {:ok, snapshot} ->
          execute(server, ask, widening_id, generation, epoch, snapshot)

        {:error, reason} ->
          audit_best_effort(:widening_refused, %{
            widening_id: widening_id,
            rule_id: ask.rule_id,
            child_id: ask.child_id,
            proposed: ask.bounds,
            reason: reason
          })

          complete(server, widening_id, :refused, %{reason: reason})
          {:error, reason}
      end
    else
      {:error, :hard_ban, _ban} = error ->
        error

      {:error, reason} ->
        audit_best_effort(:widening_refused, %{
          widening_id: nil,
          rule_id: Map.get(ask, :rule_id),
          child_id: Map.get(ask, :child_id),
          proposed: Map.get(ask, :bounds),
          reason: reason
        })

        {:error, reason}
    end
  end

  @doc "Act-on-match entry point: a rule match plus its widening ask."
  @spec act_on_match(map(), map(), keyword()) ::
          {:ok, map(), String.t()} | {:error, :hard_ban, WideningPolicy.ban()} | {:error, atom()}
  def act_on_match(match, ask, opts \\ []) when is_map(match) and is_map(ask) do
    widen(Map.put_new(ask, :match, match), opts)
  end

  defp validate_or_refuse(ask) do
    case WideningPolicy.validate_ask(ask) do
      :ok ->
        :ok

      {:error, :hard_ban, ban} ->
        audit_best_effort(:widening_refused, %{
          widening_id: nil,
          rule_id: Map.get(ask, :rule_id),
          child_id: Map.get(ask, :child_id),
          proposed: Map.get(ask, :bounds),
          reason: ban,
          hard_ban: true
        })

        {:error, :hard_ban, ban}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp reserve(server, ask) do
    GenServer.call(server, {:reserve, ask})
  catch
    :exit, _ -> {:error, :widening_unavailable}
  end

  defp execute(server, ask, widening_id, generation, epoch, snapshot) do
    ceiling =
      WideningPolicy.effective_ceiling(snapshot.founding, snapshot.cohesion_ceiling_raw)

    cond do
      fenced?(ask.child_id) or not guard_valid?(ask.child_id, {generation, epoch}) ->
        refuse(server, ask, widening_id, snapshot, ceiling, :widening_killed)

      true ->
        case WideningPolicy.check_ceiling(
               snapshot.current,
               ask.bounds,
               ceiling,
               snapshot.cohesion_kinds
             ) do
          :ok -> intent_then_seam(server, ask, widening_id, generation, epoch, snapshot, ceiling)
          {:error, reason} -> refuse(server, ask, widening_id, snapshot, ceiling, reason)
        end
    end
  end

  defp intent_then_seam(server, ask, widening_id, generation, epoch, snapshot, ceiling) do
    intent = %{
      widening_id: widening_id,
      rule_id: ask.rule_id,
      child_id: ask.child_id,
      proposed: ask.bounds,
      before_envelope: snapshot.current,
      founding_envelope: snapshot.founding,
      cohesion_ceiling: ceiling
    }

    # Persist the recovery target before acting: if this
    # caller dies after the seam adopts, startup
    # reconciliation knows the founding envelope to restore.
    complete(server, widening_id, :prepared, %{
      before: snapshot.current,
      founding: snapshot.founding
    })

    case safe_record_sync(:widening_intent, intent, @audit_timeout_ms) do
      {:ok, _seq} ->
        if fenced?(ask.child_id) or not guard_valid?(ask.child_id, {generation, epoch}) do
          refuse(server, ask, widening_id, snapshot, ceiling, :widening_killed)
        else
          call_seam(server, ask, widening_id, generation, epoch, snapshot, ceiling)
        end

      {:error, :not_running} ->
        # No durable audit, no widening. The refusal stands
        # even though it cannot be recorded either.
        complete(server, widening_id, :refused, %{reason: :audit_unavailable})
        {:error, :audit_unavailable}

      {:error, :timeout_may_have_landed} ->
        # The intent may land late, but the seam is never
        # called, so nothing becomes operative.
        complete(server, widening_id, :refused, %{reason: :audit_timeout})
        {:error, :audit_unavailable}
    end
  end

  defp call_seam(server, ask, widening_id, generation, epoch, snapshot, ceiling) do
    context = %{
      widening_id: widening_id,
      rule_id: ask.rule_id,
      widening_generation: generation,
      widening_epoch: epoch
    }

    context = if Map.get(ask, :cycle), do: Map.put(context, :cycle, ask.cycle), else: context

    case Recursive.self_scale_child(ask.child_id, ask.bounds, context) do
      {:ok, envelope} ->
        cond do
          fenced?(ask.child_id) or not guard_valid?(ask.child_id, {generation, epoch}) ->
            # Kill (or a resume/reconcile generation bump)
            # landed mid-flight: cleanup restores the
            # FOUNDING envelope, never the pre-ask envelope,
            # which may itself have been widened earlier.
            rollback_late_landing(
              server,
              ask,
              widening_id,
              snapshot,
              :kill_during_widening,
              snapshot.founding,
              {generation, epoch}
            )

            {:error, :widening_killed}

          true ->
            adopted = %{
              widening_id: widening_id,
              rule_id: ask.rule_id,
              child_id: ask.child_id,
              before_envelope: snapshot.current,
              after_envelope: envelope,
              founding_envelope: snapshot.founding,
              cohesion_ceiling: ceiling
            }

            case safe_record_sync(:widening_adopted, adopted, @audit_timeout_ms) do
              {:ok, _seq} ->
                # Revalidate after the audit: a kill or
                # rollback that landed while the record was
                # being written is final, and cleanup goes
                # to the founding envelope, never back to a
                # previously widened pre-ask envelope.
                if fenced?(ask.child_id) or
                     not guard_valid?(ask.child_id, {generation, epoch}) do
                  rollback_late_landing(
                    server,
                    ask,
                    widening_id,
                    snapshot,
                    :kill_during_widening,
                    snapshot.founding,
                    {generation, epoch}
                  )

                  {:error, :widening_killed}
                else
                  complete(server, widening_id, :adopted, %{
                    before: snapshot.current,
                    after: envelope,
                    founding: snapshot.founding
                  })

                  {:ok, envelope, widening_id}
                end

              {:error, _reason} ->
                # The widening landed but its adoption record
                # could not be made durable: undo it rather
                # than run unaudited. The undo target is
                # decided against the CURRENT kill/guard
                # state inside rollback_late_landing/7: if a
                # kill completed while the audit was
                # failing, cleanup restores founding, never
                # the pre-ask envelope (which may itself
                # have been widened earlier).
                result =
                  rollback_late_landing(
                    server,
                    ask,
                    widening_id,
                    snapshot,
                    :audit_unavailable,
                    snapshot.current,
                    {generation, epoch}
                  )

                if fenced?(ask.child_id) or
                     not guard_valid?(ask.child_id, {generation, epoch}) do
                  _ = result
                  {:error, :widening_killed}
                else
                  {:error, :audit_unavailable}
                end
            end
        end

      {:error, :amendment_refused, reason} ->
        verify_refusal_final(server, ask, widening_id, generation, epoch, snapshot, reason)
        refuse(server, ask, widening_id, snapshot, ceiling, reason)

      {:error, reason} ->
        verify_refusal_final(server, ask, widening_id, generation, epoch, snapshot, reason)
        refuse(server, ask, widening_id, snapshot, ceiling, reason)
    end
  end

  # A refused widening must not later become operative: if
  # the envelope moved despite the refusal (a push that
  # landed late), put it back and record the rollback. A
  # transient read failure keeps the record — and with it
  # the rollback authority — instead of deleting it.
  defp verify_refusal_final(
         server,
         ask,
         widening_id,
         generation,
         epoch,
         snapshot,
         reason \\ nil
       ) do
    # A stale-sequence refusal means a newer envelope
    # already superseded this adoption in both organs
    # (cancellation unwind or later adoption): the
    # envelope having moved is that supersession, not a
    # late landing of this ask, and rolling back to the
    # pre-ask snapshot would resurrect what the unwind
    # cancelled. The refusal is already final.
    if reason == :stale_envelope_sequence do
      :ok
    else
      verify_refusal_final_live(server, ask, widening_id, generation, epoch, snapshot)
    end
  end

  defp verify_refusal_final_live(server, ask, widening_id, generation, epoch, snapshot) do
    case child_snapshot(ask.child_id) do
      {:ok, %{current: current}} ->
        if envelope_moved?(current, snapshot.current) do
          target =
            if fenced?(ask.child_id) or
                 not guard_valid?(ask.child_id, {generation, epoch}) do
              snapshot.founding
            else
              snapshot.current
            end

          rollback_late_landing(
            server,
            ask,
            widening_id,
            snapshot,
            :refused_but_landed,
            target,
            {generation, epoch}
          )
        else
          :ok
        end

      {:error, _reason} ->
        complete(server, widening_id, :refused_unverified, %{before: snapshot.current})
        :ok
    end
  end

  # Cleanup after a widening that must not stand. The
  # target is re-decided against the kill/guard state at
  # cleanup time, and again after the restore: a kill that
  # completed before or during cleanup makes the founding
  # envelope the only lawful target — restoring a stale
  # pre-ask envelope (itself possibly widened earlier)
  # through the parent path would re-enable widened
  # authority under a standing kill. A kill that lands
  # after the final check runs its own founding
  # restoration after this restore, so no ordering leaves
  # the pre-ask envelope operative under a kill.
  defp rollback_late_landing(server, ask, widening_id, snapshot, reason, target, guard) do
    killed? = fenced?(ask.child_id) or not guard_valid?(ask.child_id, guard)
    effective = if killed?, do: snapshot.founding, else: target
    result = restore_envelope(ask.child_id, effective, guard, snapshot.envelope_seq)

    {effective, result} =
      if effective != snapshot.founding and
           (fenced?(ask.child_id) or not guard_valid?(ask.child_id, guard)) do
        {snapshot.founding,
         restore_envelope(ask.child_id, snapshot.founding, guard, snapshot.envelope_seq)}
      else
        {effective, result}
      end

    audit =
      audit_contract(server, :widening_rolled_back, %{
        widening_id: widening_id,
        rule_id: ask.rule_id,
        child_id: ask.child_id,
        reason: reason,
        restored_envelope: effective,
        founding_envelope: snapshot.founding,
        restore_result: inspect(result)
      })

    # Only a successful, audit-queued restore earns the
    # rolled_back status; a failed restore — or an audit
    # record that could neither land nor queue — stays
    # visible to kill selection and live reconciliation
    # as rollback_failed. The audit failure is surfaced
    # in the result, never discarded.
    status =
      if match?({:ok, _}, result) and not match?({:error, _}, audit),
        do: :rolled_back,
        else: :rollback_failed

    complete(server, widening_id, status, %{reason: reason, before: snapshot.current})

    if status == :rollback_failed do
      schedule_recovery(server, ask.child_id, widening_id, :rollback_failed, guard)
    end

    case {result, audit} do
      {{:ok, _envelope}, {:error, _reason}} -> {:error, {:audit_not_queued, audit}}
      _other -> result
    end
  end

  @doc "The current kill generation (monotonic; bumped by every kill/resume)."
  @spec current_generation() :: integer() | nil
  def current_generation do
    if :ets.info(@fence_table) == :undefined do
      nil
    else
      case :ets.lookup(@fence_table, :generation) do
        [{:generation, generation}] -> generation
        [] -> nil
      end
    end
  end

  @doc "The current invalidation epoch for a child (bumped by operator rollback)."
  @spec child_epoch(String.t()) :: integer()
  def child_epoch(child_id) do
    if :ets.info(@fence_table) == :undefined do
      0
    else
      case :ets.lookup(@fence_table, {:epoch, child_id}) do
        [{{:epoch, ^child_id}, epoch}] -> epoch
        [] -> 0
      end
    end
  end

  @doc """
  Is a captured `{generation, epoch}` guard still current
  for `child_id`? Checked at the adoption boundary
  (ChildS5) and the push boundary (ChildS3), so a kill or
  rollback that lands between the seam entrance check and
  the actual mutation invalidates the in-flight widening.
  Invalidation is scope-specific: only a kill or owner
  resume that actually applied to this child (or to all
  children) after the stamp was captured, or a rollback
  epoch move for this child, retires the guard. Global
  generation movement from an unrelated child's kill or
  resume proves nothing about this child's operation and
  leaves its guard current. A nil generation (no fence
  table when captured) is current only while no
  scope event has applied to this child.
  """
  @spec guard_valid?(String.t(), {integer() | nil, integer()} | nil) :: boolean()
  def guard_valid?(_child_id, nil), do: true

  def guard_valid?(child_id, {generation, epoch}) do
    child_epoch(child_id) == epoch and
      not scope_event_after?(child_id, generation)
  end

  # The highest generation at which a kill or an owner
  # resume actually applied to this child's scope (its
  # own scope, or the all-children scope), or nil when
  # no scope event has applied. Published in the fence
  # table by the kill caller alongside the fence itself,
  # and by the ledger when a resume is applied, so the
  # evidence is visible at the same boundaries the fence
  # is — never inferred from the global counter.
  @spec scope_generation(String.t()) :: integer() | nil
  def scope_generation(child_id) do
    [ets_generation({:scope_generation, child_id}), ets_generation(:scope_generation_all)]
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
  end

  @doc """
  The generation at which an owner resume last accepted
  this child's envelope state (its own scope, or the
  all-children scope), or nil when no resume has. This
  is the scope-specific retirement evidence: a
  transaction stamped before it folds as accepted
  history; a transaction stamped at or after it, or
  with no acceptance recorded, does not.
  """
  @spec accepted_generation(String.t()) :: integer() | nil
  def accepted_generation(child_id) do
    [ets_generation({:accepted_generation, child_id}), ets_generation(:accepted_generation_all)]
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
  end

  @doc """
  Did an owner resume accept this child's envelope state
  after `generation` was captured? A nil generation (no
  fence table when captured) is superseded by any
  recorded acceptance for this scope.
  """
  @spec accepted_after?(String.t(), integer() | nil) :: boolean()
  def accepted_after?(child_id, generation) do
    case accepted_generation(child_id) do
      nil -> false
      accepted -> generation == nil or accepted > generation
    end
  end

  @doc """
  The scope stamp for a child: the generation of the
  last kill/resume that applied to its scope, with its
  rollback epoch. Organ init captures this across its
  belief/envelope read; progression means an event for
  THIS scope governed the start, where global counter
  movement alone would also fire on unrelated scopes.
  """
  @spec scope_stamp(String.t()) :: {integer() | nil, integer()}
  def scope_stamp(child_id), do: {scope_generation(child_id), child_epoch(child_id)}

  defp scope_event_after?(child_id, generation) do
    case scope_generation(child_id) do
      nil -> false
      scope -> generation == nil or scope > generation
    end
  end

  defp ets_generation(key) do
    if :ets.info(@fence_table) == :undefined do
      nil
    else
      case :ets.lookup(@fence_table, key) do
        [{^key, generation}] when is_integer(generation) -> generation
        _other -> nil
      end
    end
  end

  defp bump_epoch(child_id) do
    if :ets.info(@fence_table) != :undefined do
      :ets.update_counter(@fence_table, {:epoch, child_id}, {2, 1}, {{:epoch, child_id}, 0})
    else
      0
    end
  end

  defp refuse(server, ask, widening_id, snapshot, ceiling, reason) do
    audit_best_effort(:widening_refused, %{
      widening_id: widening_id,
      rule_id: ask.rule_id,
      child_id: ask.child_id,
      proposed: ask.bounds,
      before_envelope: snapshot.current,
      founding_envelope: snapshot.founding,
      cohesion_ceiling: ceiling,
      reason: reason
    })

    complete(server, widening_id, :refused, %{reason: reason, before: snapshot.current})
    {:error, reason}
  end

  defp complete(server, widening_id, status, details) do
    GenServer.call(server, {:complete, widening_id, status, details})
  catch
    :exit, _ -> :ok
  end

  # ----------------------------------------------------------------
  # Client: kill / resume / rollback (contracting authority)
  # ----------------------------------------------------------------

  @doc """
  Kill switch: fence widening for `scope` (`:all` or a
  child id) immediately, persist the kill durably, restore
  the founding envelope for affected children with adopted
  widenings, and record `:widening_killed` carrying the
  latest widening id. The fence is set in the caller first —
  it never waits behind widening work or a slow audit log.
  """
  @spec kill(:all | String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def kill(scope, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    # Bump first, then fence with that generation as the
    # fence version: the ledger records the version it
    # applied FOR THIS SCOPE, so a later resume can tell an
    # applied fence from a pending concurrent kill it must
    # not erase. The version is also the contraction stamp
    # both organs verify founding under.
    version = bump_generation()
    set_fence(scope, version)

    {children, widening_ids, ledger} =
      case ledger_call(server, {:kill, scope, version}, 1_000) do
        {:ok, %{children: children, widening_ids: widening_ids}} ->
          {children, widening_ids, :persisted}

        {:error, {:persist_failed, reason, children, widening_ids}} ->
          # The ledger applied the kill in memory but the
          # durable write failed. Contraction still
          # proceeds, a retry is queued in the ledger, and
          # the caller is told the kill is not durable —
          # never a plain ok over a state file that still
          # says "not killed".
          GenServer.cast(server, {:kill_deferred, scope, version, self()})
          {children, widening_ids, {:persist_failed, reason}}

        {:error, _reason} ->
          # The ledger is busy or absent: kill does not wait
          # behind it. The fence and generation already
          # stand; affected children are read from the
          # durable state file, restoration proceeds, and
          # persistence is deferred to the ledger as a cast.
          # Durability is re-checked below; a kill whose
          # ledger never acknowledges is reported NOT
          # durable, never ok — a dropped cast is not
          # durable recovery.
          GenServer.cast(server, {:kill_deferred, scope, version, self()})
          {children, widening_ids} = affected_from_state_file(scope, opts)
          {children, widening_ids, :deferred}
      end

    # Contraction targets are actual live envelopes, not
    # only ledger records: a global kill enumerates every
    # live child (a direct-seam widening leaves no record
    # here and must still contract), and a child-scope
    # kill contracts that child even with no record.
    children =
      case scope do
        :all -> Enum.uniq(children ++ Recursive.live_child_ids())
        child_id -> Enum.uniq([child_id | children])
      end

    # Operation-lifetime binding: each child's contraction
    # stamp is captured here, when this kill operation
    # starts restoring — before restoration, before the
    # audit, before any failure scheduling. A failure
    # reported after an owner resume and a legitimate
    # re-widening therefore carries this kill's retired
    # stamp, never the current one, and the ledger drops
    # it instead of recreating debt over the new envelope.
    bindings = Map.new(children, fn child_id -> {child_id, {version, child_epoch(child_id)}} end)

    restore = fn child_id, ids, stamp ->
      restore_founding(
        server,
        child_id,
        Map.get(ids, child_id),
        Keyword.put(opts, :contraction_stamp, stamp)
      )
    end

    restored =
      children
      |> Task.async_stream(
        fn child_id -> restore.(child_id, widening_ids, Map.fetch!(bindings, child_id)) end,
        timeout: 30_000,
        on_timeout: :kill_task
      )
      |> Enum.zip(children)
      |> Enum.map(fn
        {{:ok, result}, _child_id} -> result
        {{:exit, reason}, child_id} -> {child_id, {:error, reason}}
      end)

    # Deferred durability gets one bounded re-check after
    # restoration (the ledger has had the restoration
    # window to apply the cast).
    {ledger, restored, widening_ids, bindings} =
      case ledger do
        :deferred ->
          case ledger_call(server, {:kill, scope, version}, 1_000) do
            {:ok, %{children: more, widening_ids: more_ids}} ->
              extra = (more ++ Recursive.live_child_ids()) -- children
              extra = if scope == :all, do: extra, else: more -- children

              extra_bindings =
                Map.new(extra, fn child_id -> {child_id, {version, child_epoch(child_id)}} end)

              extra_restored =
                Enum.map(extra, fn child_id ->
                  restore.(child_id, more_ids, Map.fetch!(extra_bindings, child_id))
                end)

              {:persisted, restored ++ extra_restored, Map.merge(widening_ids, more_ids),
               Map.merge(bindings, extra_bindings)}

            {:error, {:persist_failed, reason, _children, _ids}} ->
              {{:persist_failed, reason}, restored, widening_ids, bindings}

            {:error, _reason} ->
              {:deferred, restored, widening_ids, bindings}
          end

        other ->
          {other, restored, widening_ids, bindings}
      end

    # Discharge this kill's contraction debts for every
    # child verified at founding in both organs. The debt
    # was established in the ledger when the kill was
    # applied, before acknowledgement; only verified
    # completion retires it, and only the debt carrying
    # this kill's version — a newer kill's debt stands.
    Enum.each(restored, fn
      {child_id, {:ok, _envelope}} ->
        ledger_call(server, {:contraction_verified, child_id, version}, 1_000)

      {_child_id, _result} ->
        :ok
    end)

    widening_id =
      case scope do
        :all -> nil
        child_id -> Map.get(widening_ids, child_id)
      end

    audit =
      audit_contract(server, :widening_killed, %{
        widening_id: widening_id,
        widening_ids: widening_ids,
        scope: scope_name(scope),
        ledger: inspect(ledger),
        contraction_generation: version,
        restored:
          Enum.map(restored, fn {child_id, result} ->
            %{child_id: child_id, result: inspect(result)}
          end)
      })

    failures =
      Enum.filter(restored, fn {_child_id, result} -> match?({:error, _}, result) end)

    # Every unverified contraction is a persisted recovery
    # debt, retried live by reconciliation — not left
    # until a restart or a later kill.
    Enum.each(failures, fn {child_id, _result} ->
      schedule_recovery(
        server,
        child_id,
        Map.get(widening_ids, child_id),
        :kill_restore_failed,
        Map.get(bindings, child_id, {version, child_epoch(child_id)})
      )
    end)

    cond do
      failures != [] ->
        {:error, {:kill_restore_failed, failures}}

      match?({:persist_failed, _reason}, ledger) ->
        {:persist_failed, reason} = ledger
        {:error, {:kill_not_durable, reason}}

      ledger == :deferred ->
        # Fence and contraction stand, but no ledger ever
        # acknowledged the kill: fail closed, do not
        # report ok over volatile state alone.
        {:error, {:kill_not_durable, :ledger_unavailable}}

      match?({:error, _reason}, audit) ->
        {:error, {:audit_not_queued, audit}}

      true ->
        {:ok,
         %{
           scope: scope,
           widening_id: widening_id,
           widening_ids: widening_ids,
           restored: restored,
           durability: ledger,
           audit: audit,
           contraction_generation: version
         }}
    end
  end

  # Ask the ledger to persist and schedule live
  # reconciliation for a child whose contraction is not
  # yet verified in both organs.
  # Debt creation is bound to the ORIGINATING operation's
  # contraction stamp, captured when that operation
  # started and passed in by the caller — never re-read
  # here, where a pause (audit, scheduling) past an owner
  # resume and a legitimate new widening would let a
  # retired failure acquire current authority. The
  # envelope sequence is read at decision time only to
  # prove the envelope has not moved since the failure
  # was decided; the stamp is the authority, and a
  # retired stamp is dropped by the ledger instead of
  # recreating debt over the new envelope.
  defp schedule_recovery(server, child_id, widening_id, reason, stamp) do
    GenServer.cast(
      server,
      {:schedule_recovery, child_id, widening_id, reason, stamp, envelope_seq(child_id)}
    )
  end

  defp affected_from_state_file(scope, opts) do
    path =
      Keyword.get(opts, :state_path) ||
        Application.get_env(:cybernetic, :goldrush_widening_state_path) ||
        Path.join("priv", "goldrush_widening_state.json")

    case File.read(path) do
      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, decoded} ->
            records =
              decoded
              |> Map.get("widenings", %{})
              |> Enum.filter(fn {_id, record} ->
                record["status"] in @active_statuses and
                  (scope == :all or record["child_id"] == scope)
              end)

            children = records |> Enum.map(fn {_id, r} -> r["child_id"] end) |> Enum.uniq()

            widening_ids =
              Map.new(children, fn child_id ->
                {id, _record} =
                  records
                  |> Enum.filter(fn {_id, r} -> r["child_id"] == child_id end)
                  |> Enum.max_by(fn {_id, r} -> r["seq"] || 0 end)

                {child_id, id}
              end)

            {children, widening_ids}

          _other ->
            {[], %{}}
        end

      {:error, _reason} ->
        {[], %{}}
    end
  end

  @doc """
  Resume widening for `scope`. Requires the owner token;
  a wrong or missing token (or no token configured) is
  `{:error, :unauthenticated}` and the fence stands.
  Records `:widening_resumed` carrying the latest widening
  id. Resume never re-widens anything.
  """
  @spec resume(:all | String.t(), term(), keyword()) :: {:ok, map()} | {:error, atom()}
  def resume(scope, token, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)

    case ledger_call(server, {:resume, scope, token}) do
      {:ok, %{widening_id: widening_id, widening_ids: widening_ids} = reply} ->
        audit =
          audit_contract(server, :widening_resumed, %{
            widening_id: widening_id,
            widening_ids: widening_ids,
            scope: scope_name(scope)
          })

        durability = Map.get(reply, :durability, :persisted)

        cond do
          match?({:persist_failed, _reason}, durability) ->
            {:persist_failed, reason} = durability
            {:error, {:resume_not_durable, reason}}

          match?({:error, _reason}, audit) ->
            {:error, {:audit_not_queued, audit}}

          true ->
            {:ok,
             %{
               scope: scope,
               widening_id: widening_id,
               widening_ids: widening_ids,
               durability: durability,
               audit: audit
             }}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Roll a child back to its founding envelope (parent path;
  never fenced by the kill switch). Transient read failures
  are retried; the widening record is kept either way, so
  rollback authority is never lost to a failed read. A
  failed rollback is a persisted recovery debt that
  reconciliation retries live.
  """
  @spec rollback(String.t(), keyword()) :: {:ok, map() | :not_applicable} | {:error, term()}
  def rollback(child_id, opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)

    # Invalidate outstanding widenings for this child
    # BEFORE restoring: an in-flight widening captured the
    # old epoch, and every boundary now refuses it. The
    # new epoch is this rollback's contraction stamp.
    generation = current_generation()
    epoch = bump_epoch(child_id)
    GenServer.cast(server, {:invalidate, child_id})

    widening_id = Keyword.get(opts, :widening_id) || latest_widening_id(server, child_id)
    stamp = {generation, epoch}
    opts = Keyword.put(opts, :contraction_stamp, stamp)

    case restore_founding(server, child_id, widening_id, opts) do
      {^child_id, {:ok, envelope}} ->
        complete(server, widening_id, :rolled_back, %{reason: :operator_rollback})
        {:ok, envelope}

      {^child_id, {:error, reason}} ->
        complete(server, widening_id, :rollback_failed, %{reason: reason})
        schedule_recovery(server, child_id, widening_id, :rollback_failed, stamp)
        {:error, reason}
    end
  end

  # Restore founding and VERIFY both organs at founding
  # under the contraction stamp. An S5 snapshot at founding
  # is never proof on its own: ChildS3 may still carry
  # widened bounds (the timeout-cancellation interleaving),
  # and a queued stale restore may land in either organ
  # after the snapshot. Verification runs in each organ's
  # own handler; a failed verification re-contracts and
  # re-verifies, bounded, then reports the debt.
  defp restore_founding(server, child_id, widening_id, opts) do
    retries = Keyword.get(opts, :retries, 1)
    stamp = Keyword.get(opts, :contraction_stamp) || contraction_stamp(child_id)

    # A contraction carrying a superseded stamp must not
    # execute against whatever envelope stands now if a
    # resume superseded it: the newer operation owns the
    # child's state. But a newer kill/rollback is the
    # same contraction authority — the standing fence or
    # marker proves it — so the restore re-stamps to the
    # current stamp and proceeds to founding; verification
    # itself always binds the exact current stamp.
    stamp = effective_stamp(child_id, stamp)

    result =
      if stamp == :stale do
        {:error, {:stale_contraction_stamp, Keyword.get(opts, :contraction_stamp)}}
      else
        with {:ok, snapshot} <- snapshot_with_retries(child_id, retries) do
          contract_and_verify(child_id, snapshot, stamp, 3)
        end
      end

    # Not-applicable contraction: a snapshot that fails
    # :child_unavailable against a target OUTSIDE the
    # widening topology — no ChildS5, no ChildS3, not a
    # live child, and no widening record standing in the
    # ledger — is not a failed restore. There is no
    # founding envelope anywhere to restore and no
    # widened state that could exist: the contraction is
    # verified complete as not applicable, here at the
    # verification point, so no recovery debt can outlive
    # the first verification pass on any path that reaches
    # a restore (kill, rollback, reconciliation). The
    # origination kill scope is such a target — a fence
    # scope, never a widened child. Anything that cannot
    # be PROVEN outside the topology (an organ exists, a
    # record stands, the ledger cannot be asked) keeps
    # the error and the debt: fail closed.
    result =
      case result do
        {:error, :child_unavailable} ->
          if contraction_applicable?(server, child_id) do
            result
          else
            {:ok, :not_applicable}
          end

        _other ->
          result
      end

    audit =
      audit_contract(server, :widening_rollback, %{
        widening_id: widening_id,
        child_id: child_id,
        contraction_stamp: inspect(stamp),
        result: inspect(result)
      })

    result =
      case {result, audit} do
        {{:ok, _envelope}, {:error, _reason}} ->
          # Contraction stands, but its audit record could
          # neither land nor queue durably: surface it as a
          # recovery debt instead of discarding it.
          {:error, {:audit_not_queued, audit}}

        _other ->
          result
      end

    {child_id, result}
  end

  # Is a contraction owed for this child at all? A child
  # is a contraction subject while any evidence says it
  # may hold widened state: an organ exists (a suspended
  # organ is still an organ — its envelope is real and
  # unverified), it is registered as a live child, the
  # ledger holds a widening record for it in a
  # non-terminal status (the durable evidence, which
  # survives the child's own downtime: a widened child
  # whose organs are down still owes its contraction,
  # and its restart installs founding only while the
  # debt stands), or an envelope belief is PERSISTED
  # for it — ChildS5's durable state, which outlives
  # the organ process itself: a child whose organs are
  # down or still reading their beliefs holds exactly
  # the widened envelope that belief records, and its
  # restart is governed by the standing fence precisely
  # because the contraction is still owed (the Astra
  # R4/R5/R6 rounds pin this). A target with NONE of
  # that evidence — the origination kill scope is the
  # standing example — holds nothing and owes nothing.
  # A query that cannot be answered (ledger unreachable,
  # belief store unanswering or missing) proves
  # nothing either way, so it answers applicable: fail
  # closed. (A deployment that statically declares
  # itself store-less is different — see
  # persisted_envelope?/1.)
  defp contraction_applicable?(server, child_id) do
    Recursive.whereis(child_id, :s5) != nil or
      Recursive.whereis(child_id, :s3) != nil or
      child_id in Recursive.live_child_ids() or
      open_widening?(server, child_id) or
      persisted_envelope?(child_id)
  end

  # The persisted-envelope limb of the applicability
  # evidence. The probe reads the child's belief
  # namespace through the same resolver ChildS5 uses
  # (Beliefs.namespace_for/2; no child in the widening
  # topology carries a configured namespace — the
  # Config default is nil — so the namespace is the
  # child's own id, which is where ChildS5 persists
  # "s5:envelope").
  #
  # Only a definitive not-found clears this limb:
  # - a store that cannot answer (suspended, exiting
  #   mid-read — read_ns catches the exit) leaves the
  #   child applicable;
  # - a store that SHOULD exist but is momentarily
  #   unregistered (crashed, restarting, supervisor
  #   gave up) also leaves the child applicable: its
  #   absence is an outage, not evidence;
  # - the limb holds no evidence ONLY where the
  #   deployment declares itself store-less, statically,
  #   through application config
  #   (`config :cybernetic, Cybernetic.Goldrush.Widening,
  #   belief_store: :absent`) — never inferred from
  #   whether the process happens to be alive. The
  #   fleet daemon runs the store; the store-less
  #   KillControl rig declares it. And the declaration
  #   is not trusted against reality: a store that IS
  #   registered contradicts it and is read anyway, so
  #   a wrong setting fails closed.
  defp persisted_envelope?(child_id) do
    cond do
      # Declared store-less AND no store is in fact
      # running: the limb holds no evidence. A store
      # that IS registered contradicts the declaration —
      # a wrong setting then fails closed (the store is
      # read anyway) instead of opening the fence.
      belief_store_absent?() and Process.whereis(BeliefSet) == nil ->
        false

      Process.whereis(BeliefSet) == nil ->
        true

      true ->
        case Beliefs.read_ns(Beliefs.namespace_for(child_id, nil), "s5:envelope") do
          {:ok, _envelope} -> true
          {:error, :not_found} -> false
          {:error, _unavailable} -> true
        end
    end
  end

  defp belief_store_absent? do
    :cybernetic
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:belief_store, :expected) == :absent
  end

  defp open_widening?(server, child_id) do
    case ledger_call(server, {:open_widening, child_id}, 1_000) do
      {:ok, open?} -> open?
      {:error, _reason} -> true
    end
  end

  # Resolve a contraction stamp at execution time: a
  # stamp no scope event for this child has superseded
  # stands as captured (global movement from unrelated
  # scopes does not retire it); a superseded stamp
  # re-stamps to current only while a contraction still
  # stands for the child (newer kill/rollback/debt —
  # same founding target); otherwise an owner resume for
  # this scope superseded it and the restore must not
  # execute.
  defp effective_stamp(child_id, stamp) do
    cond do
      guard_valid?(child_id, stamp) -> stamp
      contracted?(child_id) -> contraction_stamp(child_id)
      true -> :stale
    end
  end

  defp contract_and_verify(child_id, snapshot, stamp, attempts) do
    case effective_stamp(child_id, stamp) do
      :stale -> {:error, {:stale_contraction_stamp, stamp}}
      effective -> contract_and_verify_current(child_id, snapshot, effective, attempts)
    end
  end

  defp contract_and_verify_current(child_id, snapshot, stamp, attempts) do
    result =
      if envelope_moved?(snapshot.current, snapshot.founding) or
           s3_moved?(child_id, snapshot.founding) do
        restore_envelope(child_id, snapshot.founding, stamp, snapshot.envelope_seq)
      else
        {:ok, snapshot.current}
      end

    case {result, verify_both_organs(child_id, stamp)} do
      {{:ok, _envelope}, :ok} ->
        {:ok, snapshot.founding}

      _other when attempts > 1 ->
        case child_snapshot(child_id) do
          {:ok, fresh} -> contract_and_verify(child_id, fresh, stamp, attempts - 1)
          {:error, reason} -> {:error, reason}
        end

      {{:ok, _envelope}, {:error, reason}} ->
        {:error, {:contraction_unverified, reason}}

      {{:error, reason}, _verify} ->
        {:error, reason}
    end
  end

  defp verify_both_organs(child_id, stamp) do
    with s5 when is_pid(s5) <- Recursive.whereis(child_id, :s5),
         s3 when is_pid(s3) <- Recursive.whereis(child_id, :s3),
         :ok <- safe_verify(fn -> ChildS5.verify_contraction(s5, stamp) end),
         :ok <- safe_verify(fn -> ChildS3.verify_contraction(s3, stamp) end) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, :organ_unavailable}
    end
  end

  defp safe_verify(fun) do
    fun.()
  catch
    :exit, _ -> {:error, :organ_unavailable}
  end

  defp s3_moved?(child_id, founding) do
    case Recursive.whereis(child_id, :s3) do
      nil ->
        true

      s3 ->
        try do
          bounds = ChildS3.metrics(s3).bounds

          Map.take(bounds, WideningPolicy.bound_keys()) !=
            Map.take(founding, WideningPolicy.bound_keys())
        catch
          :exit, _ -> true
        end
    end
  end

  # Contracting restore rides the parent path: the kill
  # fence blocks self-widening, never the way back. If the
  # ordinary amendment constraints refuse the contraction,
  # emergency contraction sets the envelope directly in
  # ChildS5 and pushes it to ChildS3, then verifies both
  # organs against the target. The originating
  # operation's stamp threads through every leg: a
  # restore paused past an owner resume and a legitimate
  # re-widening is refused or no-ops in both organs
  # instead of contracting the new envelope, while a
  # standing contraction still installs founding only.
  defp restore_envelope(child_id, envelope, stamp, expected_seq \\ nil) do
    bounds =
      envelope
      |> Map.take(WideningPolicy.bound_keys() ++ [:worker_kinds, :tool_acquisition])

    result =
      try do
        case Recursive.scale_child(child_id, bounds, contraction_stamp: stamp) do
          {:ok, restored} -> {:ok, restored}
          # Any parent-path refusal or absence (unknown
          # to Lifecycle because still registering, say)
          # falls to direct organ contraction: the kill
          # enumerates by organs, so restoration must be
          # able to reach an unregistered child too.
          {:error, _reason} -> emergency_contract(child_id, envelope, stamp, expected_seq)
          {:error, _kind, _reason} -> emergency_contract(child_id, envelope, stamp, expected_seq)
        end
      catch
        # The parent path can exit on a busy or absent
        # Lifecycle (a child still registering, say):
        # contraction authority must not die with that
        # call — emergency contraction talks to the
        # organs directly.
        :exit, _ -> emergency_contract(child_id, envelope, stamp, expected_seq)
      end

    case result do
      {:ok, _restored} ->
        if envelope_at?(child_id, envelope) do
          {:ok, envelope}
        else
          emergency_contract(child_id, envelope, stamp, expected_seq)
        end

      error ->
        error
    end
  end

  defp envelope_at?(child_id, envelope) do
    case child_snapshot(child_id) do
      {:ok, snapshot} ->
        not envelope_moved?(snapshot.current, envelope) and
          not s3_moved?(child_id, envelope)

      {:error, _reason} ->
        false
    end
  end

  defp emergency_contract(child_id, envelope, stamp, expected_seq) do
    with s5 when is_pid(s5) <- Recursive.whereis(child_id, :s5),
         {:ok, seq, installed} <- safe_restore(s5, envelope, stamp, expected_seq),
         :ok <- push_contracted(child_id, installed, seq, stamp),
         true <- envelope_at?(child_id, envelope) do
      {:ok, envelope}
    else
      _other -> {:error, :contraction_failed}
    end
  end

  defp safe_restore(s5, envelope, stamp, expected_seq) do
    ChildS5.restore_guarded(s5, envelope, envelope, stamp, :emergency_contraction, expected_seq)
  catch
    :exit, _ -> {:error, :s5_unavailable}
  end

  # The emergency push is sequence-bound like every
  # ordinary push: it names the sequence of the envelope
  # ChildS5 just installed, so a delayed landing after a
  # newer envelope change is refused at the valve.
  defp push_contracted(child_id, envelope, seq, stamp) do
    case Recursive.whereis(child_id, :s3) do
      nil ->
        {:error, :s3_unavailable}

      s3 ->
        {generation, epoch} = stamp

        try do
          ChildS3.set_bounds(
            s3,
            Map.take(envelope, WideningPolicy.bound_keys()),
            {:restore, generation, epoch, seq}
          )
        catch
          :exit, _ -> {:error, :s3_unavailable}
        end
    end
  end

  defp latest_widening_id(server, child_id) do
    case ledger_call(server, {:latest_widening_id, child_id}, 500) do
      {:ok, widening_id} -> widening_id
      {:error, _reason} -> nil
    end
  end

  defp ledger_call(server, message, timeout \\ 5_000) do
    GenServer.call(server, message, timeout)
  catch
    :exit, _ -> {:error, :widening_unavailable}
  end

  # ----------------------------------------------------------------
  # Fence (read directly by the seam; no worker call)
  # ----------------------------------------------------------------

  @doc """
  Is self-widening fenced for `child_id` right now? Reads
  the ETS fence directly. No table (Recursive tree not
  running) is not fenced — the seam fails on its own terms.
  A table without this worker's loaded marker, while the
  worker is alive, fails closed: the table was recreated
  and the durable kill state has not been re-asserted yet.
  With no worker ever started, the legacy seam behavior
  stands.
  """
  @spec fenced?(String.t()) :: boolean()
  def fenced?(child_id) do
    if :ets.info(@fence_table) == :undefined do
      false
    else
      cond do
        :ets.lookup(@fence_table, :kill_all) != [] -> true
        :ets.lookup(@fence_table, {:kill, child_id}) != [] -> true
        # An outstanding recovery debt fences self-widening
        # until its contraction is verified: no new widening
        # may stack on an unverified contraction, and a
        # delayed reconciliation can then never undo a
        # legitimate post-debt widening.
        :ets.lookup(@fence_table, {:recovery, child_id}) != [] -> true
        :ets.lookup(@fence_table, :loaded) == [] -> Process.whereis(__MODULE__) != nil
        true -> false
      end
    end
  end

  @doc "The fence table name (created by Recursive.Supervisor, asserted by this worker)."
  @spec fence_table() :: atom()
  def fence_table, do: @fence_table

  @doc "The current contraction stamp for a child: {kill generation, rollback epoch}."
  @spec contraction_stamp(String.t()) :: {integer() | nil, integer()}
  def contraction_stamp(child_id), do: {current_generation(), child_epoch(child_id)}

  @doc "ChildS5's latest published envelope sequence for a child, or nil."
  @spec envelope_seq(String.t()) :: integer() | nil
  def envelope_seq(child_id) do
    if :ets.info(@fence_table) == :undefined do
      nil
    else
      case :ets.lookup(@fence_table, {:envelope_seq, child_id}) do
        [{{:envelope_seq, ^child_id}, seq}] -> seq
        [] -> nil
      end
    end
  end

  @doc """
  Does a standing contraction govern `child_id` at organ
  start? True under a kill fence, under a contraction
  marker an organ or the ledger published when a
  contraction to founding was installed (kill, rollback,
  cancel, or an outstanding recovery debt), or when the
  fence table was recreated and the durable state has
  not been re-asserted yet. An organ starting under a
  standing contraction installs its founding envelope
  only, regardless of what persisted belief says — a
  verified contraction whose belief persistence failed
  must not resurrect widened authority on restart.
  """
  @spec contracted?(String.t()) :: boolean()
  def contracted?(child_id) do
    if :ets.info(@fence_table) == :undefined do
      false
    else
      fenced?(child_id) or
        :ets.lookup(@fence_table, {:contracted, child_id}) != [] or
        :ets.lookup(@fence_table, :contracted_all) != []
    end
  end

  @doc """
  Publish the standing contraction marker for a child
  whose founding envelope was just installed. The marker
  survives organ restart (the table is owned by
  Recursive.Supervisor) and is re-asserted from durable
  kill/recovery state if the table itself is recreated.
  A later non-founding adoption clears it.
  """
  @spec note_contraction(String.t(), term()) :: :ok
  def note_contraction(child_id, stamp) do
    if :ets.info(@fence_table) != :undefined do
      :ets.insert(@fence_table, {{:contracted, child_id}, stamp})
    end

    :ok
  end

  @doc "Clear a child's contraction marker (a non-founding envelope was adopted)."
  @spec clear_contraction(String.t()) :: :ok
  def clear_contraction(child_id) do
    if :ets.info(@fence_table) != :undefined do
      :ets.delete(@fence_table, {:contracted, child_id})
    end

    :ok
  end

  @doc """
  Converge ChildS3 to the envelope ChildS5 just installed
  by unwinding a cancelled transaction. ChildS5 never
  calls ChildS3 (deadlock discipline); the push runs in
  a spawned process under the contraction stamp and the
  envelope sequence, so a delayed convergence can neither
  resurrect a cancelled widening in the valve nor
  overwrite a newer envelope. Failure leaves a recovery
  debt reconciliation collects.
  """
  @spec converge_envelope(String.t(), map(), integer(), term()) :: :ok
  def converge_envelope(child_id, envelope, envelope_seq, stamp) do
    case Process.whereis(__MODULE__) do
      nil ->
        spawn_convergence(child_id, envelope, envelope_seq, stamp)

      _pid ->
        GenServer.cast(__MODULE__, {:converge_envelope, child_id, envelope, envelope_seq, stamp})
    end

    :ok
  end

  defp spawn_convergence(child_id, envelope, envelope_seq, stamp) do
    spawn(fn ->
      {generation, epoch} = stamp

      result =
        case Recursive.whereis(child_id, :s3) do
          nil ->
            {:error, :s3_unavailable}

          s3 ->
            try do
              ChildS3.set_bounds(
                s3,
                Map.take(envelope, WideningPolicy.bound_keys()),
                {:converge, envelope_seq, generation, epoch}
              )
            catch
              :exit, _ -> {:error, :s3_unavailable}
            end
        end

      case result do
        :ok ->
          # The valve now holds the envelope this sequence
          # names: report it to ChildS5 by sequence, so
          # transactions rebased onto this sequence are
          # marked valve-acknowledged under their rebased
          # push generation — a pre-rebase push outcome
          # can neither ack nor fold them by aliasing.
          case Recursive.whereis(child_id, :s5) do
            nil -> :ok
            s5 -> GenServer.cast(s5, {:convergence_acked, envelope_seq})
          end

          :ok

        # A newer envelope superseded this convergence;
        # its own push (or its own convergence) owns S3.
        {:error, :stale_convergence} ->
          :ok

        {:error, _reason} ->
          if Process.whereis(__MODULE__) do
            GenServer.cast(
              __MODULE__,
              {:schedule_recovery, child_id, nil, :convergence_failed, stamp, envelope_seq}
            )
          end
      end
    end)
  end

  # The fence and the scope evidence publish together,
  # in the kill caller, before any ledger work: a guard
  # stamp captured before this kill is invalidated for
  # exactly the scope the kill applies to, at the same
  # instant the fence stands.
  defp set_fence(:all, version) do
    publish_max(:kill_all, version)
    publish_max(:scope_generation_all, version)
  end

  defp set_fence(child_id, version) when is_binary(child_id) do
    publish_max({:kill, child_id}, version)
    publish_max({:scope_generation, child_id}, version)
  end

  # Atomic monotonic publication of a versioned fence row:
  # the stored version only ever moves up, in one ETS
  # operation, so concurrent kill callers and ledger
  # asserts can never downgrade a fence, a generation, or
  # an epoch by writing back a value they read earlier.
  # insert_new covers the absent row; select_replace with
  # a version guard covers the present row (a legacy
  # `true` row is upgraded to the version).
  defp publish_max(key, version) when is_integer(version) do
    if :ets.info(@fence_table) != :undefined do
      publish_max_retry(key, version)
    end

    :ok
  end

  defp publish_max(_key, _version), do: :ok

  # The publish/delete gap: insert_new fails because a
  # fence row exists, a concurrent resume then deletes
  # that row, and select_replace finds nothing to replace
  # — returning zero while publication reported success
  # and the newer kill stood unfenced until ledger
  # application. Retry whenever the row disappeared (or
  # still sits below the version) until the row provably
  # carries at least this version.
  defp publish_max_retry(key, version) do
    if :ets.insert_new(@fence_table, {key, version}) do
      :ok
    else
      replaced =
        :ets.select_replace(@fence_table, [
          {{key, :"$1"}, [{:andalso, {:is_integer, :"$1"}, {:<, :"$1", version}}],
           [{{{:const, key}, version}}]},
          {{key, true}, [], [{{{:const, key}, version}}]}
        ])

      cond do
        replaced > 0 ->
          :ok

        match?(
          [{^key, existing}] when is_integer(existing) and existing >= version,
          :ets.lookup(@fence_table, key)
        ) ->
          :ok

        true ->
          publish_max_retry(key, version)
      end
    end
  end

  # Atomic conditional fence deletion: the row is removed
  # in the same ETS operation that checks its version, so
  # a concurrent kill that upgrades the row between a
  # resume's read and delete cannot be erased by that
  # resume. Only a version at or below the generation the
  # ledger applied FOR THAT SCOPE is deletable; the global
  # counter alone proves nothing about a particular kill.
  defp delete_fence_if_applied(key, applied_generation) do
    if :ets.info(@fence_table) != :undefined and is_integer(applied_generation) do
      :ets.select_delete(@fence_table, [
        {{key, :"$1"}, [{:andalso, {:is_integer, :"$1"}, {:"=<", :"$1", applied_generation}}],
         [true]},
        {{key, true}, [], [true]}
      ])
    end

    :ok
  end

  # Invalidate every in-flight widening: callers captured
  # the generation at reserve and refuse to complete (or
  # clean up to the founding envelope) when it moves.
  # Atomic and monotonic: concurrent kills each get a
  # distinct, increasing generation; no ledger assert can
  # move it backwards (see assert_fence/1).
  defp bump_generation do
    if :ets.info(@fence_table) != :undefined do
      :ets.update_counter(@fence_table, :generation, {2, 1}, {:generation, 0})
    else
      0
    end
  end

  defp scope_name(:all), do: "all"
  defp scope_name(child_id), do: child_id

  # ----------------------------------------------------------------
  # Child snapshot (founding / current / frame from ChildS5)
  # ----------------------------------------------------------------

  defp child_snapshot(child_id) do
    case Recursive.whereis(child_id, :s5) do
      nil ->
        {:error, :child_unavailable}

      s5 ->
        try do
          metrics = ChildS5.metrics(s5, 1_000)

          {:ok,
           %{
             current: metrics.envelope,
             founding: metrics.founding_envelope,
             # ChildS5's metrics ceiling is already the
             # effective ceiling (founding merged); passing
             # it as the grant ceiling re-derives the same
             # value through the policy.
             cohesion_ceiling_raw: metrics.cohesion_ceiling,
             cohesion_kinds: metrics.cohesion_kinds,
             envelope_seq: metrics.envelope_seq
           }}
        catch
          :exit, _ -> {:error, :child_unavailable}
        end
    end
  end

  defp snapshot_with_retries(child_id, retries) do
    case child_snapshot(child_id) do
      {:ok, snapshot} ->
        {:ok, snapshot}

      {:error, reason} ->
        if retries > 0 do
          Process.sleep(10)
          snapshot_with_retries(child_id, retries - 1)
        else
          {:error, reason}
        end
    end
  end

  defp envelope_moved?(a, b) do
    Map.take(a, WideningPolicy.bound_keys()) != Map.take(b, WideningPolicy.bound_keys()) or
      Map.get(a, :worker_kinds) != Map.get(b, :worker_kinds) or
      Map.get(a, :tool_acquisition) != Map.get(b, :tool_acquisition)
  end

  # ----------------------------------------------------------------
  # Audit helpers
  # ----------------------------------------------------------------

  # Refusals and rollbacks are recorded synchronously when
  # the log is there; a missing log never blocks a refusal
  # or a contraction (only a widening requires the record
  # first).
  # An audit-process crash mid-call must not terminate the
  # caller: it is an unavailable audit, handled as such.
  defp safe_record_sync(type, payload, timeout_ms) do
    Log.record_sync(type, payload, timeout_ms: timeout_ms)
  catch
    :exit, _ -> {:error, :not_running}
  end

  defp audit_best_effort(type, payload) do
    safe_record_sync(type, payload, @audit_timeout_ms)
    :ok
  end

  # Contracting audit: short timeout so kill/rollback never
  # wait on the log; a record that cannot land goes to the
  # durable outbox in the ledger and is flushed when the
  # log returns, never silently dropped.
  defp audit_contract(server, type, payload) do
    case safe_record_sync(type, payload, @contract_audit_timeout_ms) do
      {:ok, _seq} ->
        :ok

      {:error, _reason} ->
        # Acknowledged enqueue: :queued is returned only
        # after the ledger has persisted the outbox entry.
        # A ledger that cannot persist it says so, and the
        # caller gets the error instead of a false claim
        # of eventual delivery.
        case ledger_call(server, {:audit_outbox, type, payload}, 1_000) do
          :ok -> :queued
          {:error, reason} -> {:error, {:audit_not_queued, reason}}
        end
    end
  end

  # ----------------------------------------------------------------
  # Ledger worker (short transitions only)
  # ----------------------------------------------------------------

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Ledger state for inspection: kill scopes and widening records."
  @spec status(GenServer.server()) :: map()
  def status(server \\ __MODULE__) do
    GenServer.call(server, :status)
  end

  @impl true
  def init(opts) do
    state_path =
      Keyword.get(opts, :state_path) ||
        Application.get_env(:cybernetic, :goldrush_widening_state_path) ||
        Path.join("priv", "goldrush_widening_state.json")

    token =
      Keyword.get(opts, :owner_token) ||
        Application.get_env(:cybernetic, :goldrush_widening_owner_token)

    loaded = load_state(state_path)

    state = %{
      state_path: state_path,
      owner_token_hash: token && :crypto.hash(:sha256, token),
      kill_all: loaded.kill_all,
      killed_children: loaded.killed_children,
      widenings: loaded.widenings,
      last_widening_id: loaded.last_widening_id,
      counter: loaded.counter,
      generation: loaded.generation,
      epochs: loaded.epochs,
      pending_kills: MapSet.new(loaded.pending_kills),
      # Generation the ledger applied for each kill scope
      # ("all" / child id): the only proof a fence may be
      # removed by resume.
      applied_kills: loaded.applied_kills,
      # Owner-resume acceptance generations by scope: the
      # scope-specific retirement evidence (see
      # accepted_generation/1), persisted so a restart
      # keeps it.
      accepted_generations: loaded.accepted_generations,
      accepted_all: loaded.accepted_all,
      # Persisted recovery debts by child id: contractions
      # not yet verified in both organs.
      recoveries: loaded.recoveries,
      monitors: %{},
      # Kill callers monitored until their contraction
      # debts are verified discharged: caller death with
      # debt outstanding schedules reconciliation, so a
      # durable kill never waits on a dead caller.
      kill_monitors: %{},
      recursive_ref: nil,
      audit_outbox: loaded.audit_outbox,
      outbox_flush_ms: Keyword.get(opts, :outbox_flush_ms, 5_000),
      outbox_timer: nil,
      outbox_dirty: false,
      reconcile_attempts: 0,
      reconcile_timer: nil,
      reconcile_started: false,
      # Live reconciliation attempts by child id. Every
      # dispatched attempt carries an identity — the
      # recovery debt's own id, or a minted attempt id for
      # a record-only target with no debt yet — registered
      # here before dispatch and retired by owner resume
      # or verified discharge. A completion naming no
      # identity, or a retired one, acts on nothing.
      reconcile_inflight: %{},
      state_file_ok: loaded.ok
    }

    # Adopt any fence rows already standing in ETS: a kill
    # whose deferred persistence was lost with a previous
    # worker (or whose durable write failed) left its
    # fence in the table Recursive owns, and that fence is
    # a pending kill this worker now owns and persists.
    # Fences are never dropped here.
    state = adopt_standing_fences(state)
    state = assert_fence(state)
    state = monitor_recursive(state)
    persist(state)
    {:ok, state, {:continue, :reconcile}}
  end

  # Reconciliation: incomplete widenings (caller died
  # mid-flight), adopted widenings under a standing kill,
  # persisted recovery debts, and — at startup — every
  # live child under a standing kill (direct-seam widening
  # leaves no record) are restored to founding and verified
  # in both organs. This runs at startup AND whenever a
  # recovery debt is recorded during normal operation;
  # unresolved debts retry with a capped delay and are
  # never retired unverified. Runs in a spawned process so
  # the ledger loop stays short; results come back as casts.
  @impl true
  def handle_continue(:reconcile, state) do
    state = flush_outbox(state)

    # One live attempt per child: a target already being
    # reconciled is not dispatched twice, and every
    # dispatched attempt is bound to an identity before
    # it starts — the debt's id when a debt stands, a
    # minted attempt id for a record-only target. There
    # is no identity-less reconciliation: a nil identity
    # completing late can never recreate retired debt.
    targets =
      state
      |> reconcile_targets()
      |> Enum.reject(fn {child_id, _widening_id, _recovery_id} ->
        Map.has_key?(state.reconcile_inflight, child_id)
      end)
      |> Enum.map(fn {child_id, widening_id, recovery_id} ->
        {child_id, widening_id, recovery_id || "reconcile-" <> mint_id()}
      end)

    state = %{state | reconcile_started: true}

    if targets != [] do
      version = bump_generation()

      inflight =
        Enum.reduce(targets, state.reconcile_inflight, fn {child_id, _widening_id, recovery_id},
                                                          acc ->
          Map.put(acc, child_id, recovery_id)
        end)

      state = %{
        state
        | generation: max(state.generation, version),
          reconcile_inflight: inflight
      }

      state = assert_fence(state)
      server = self()

      spawn(fn ->
        Enum.each(targets, fn {child_id, widening_id, recovery_id} ->
          stamp = {version, child_epoch(child_id)}

          result =
            try do
              restore_founding(server, child_id, widening_id, contraction_stamp: stamp)
            rescue
              error -> {child_id, {:error, error}}
            catch
              :exit, reason -> {child_id, {:error, reason}}
            end

          GenServer.cast(server, {:reconciled, child_id, widening_id, recovery_id, result})
        end)
      end)

      persist(state)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info(:reconcile_retry, state) do
    state = %{state | reconcile_timer: nil, reconcile_attempts: state.reconcile_attempts + 1}
    {:noreply, state, {:continue, :reconcile}}
  end

  def handle_info(:flush_outbox, state) do
    {:noreply, flush_outbox(%{state | outbox_timer: nil})}
  end

  def handle_info({:kill_retry, scope}, state) do
    if MapSet.member?(state.pending_kills, scope) do
      state = apply_kill(state, scope)

      case persist(state) do
        :ok ->
          state = %{state | pending_kills: MapSet.delete(state.pending_kills, scope)}
          # The retried kill re-established its contraction
          # debts; if its caller already discharged or died,
          # reconciliation collects whatever remains.
          {:noreply, schedule_reconcile(state, 5_000)}

        {:error, _reason} ->
          Process.send_after(self(), {:kill_retry, scope}, 5_000)
          {:noreply, state}
      end
    else
      {:noreply, state}
    end
  end

  # The fence table's owner died: the table is recreated
  # empty by the restarted Recursive supervisor, and
  # until re-assertion `fenced?/1` fails closed and organ
  # init installs founding only. Re-assert the durable
  # kill/contraction state into the new table.
  def handle_info(:reassert_fence, state) do
    if :ets.info(@fence_table) == :undefined do
      Process.send_after(self(), :reassert_fence, 200)
      {:noreply, state}
    else
      state = state |> assert_fence() |> monitor_recursive()
      persist(state)
      {:noreply, schedule_reconcile(state, 1_000)}
    end
  end

  # A widening caller that dies after preparation (before
  # a terminal completion) leaves a recovery debt: the
  # seam may have adopted in ChildS5 with nobody left to
  # verify or roll back. Reconciliation collects it live.
  # A kill caller that dies with its contraction debts
  # still outstanding likewise hands them to
  # reconciliation — the debt was established when the
  # kill was applied, before acknowledgement, precisely
  # so restoration never depends on that caller living.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    cond do
      ref == state.recursive_ref ->
        Process.send_after(self(), :reassert_fence, 200)
        {:noreply, %{state | recursive_ref: nil}}

      Map.has_key?(state.kill_monitors, ref) ->
        {{_pid, version}, kill_monitors} = Map.pop(state.kill_monitors, ref)
        state = %{state | kill_monitors: kill_monitors}

        if kill_debts_outstanding?(state, version) do
          {:noreply, schedule_reconcile(state, 500)}
        else
          {:noreply, state}
        end

      true ->
        case Map.pop(state.monitors, ref) do
          {nil, _monitors} ->
            {:noreply, state}

          {widening_id, monitors} ->
            state = %{state | monitors: monitors}

            case Map.fetch(state.widenings, widening_id) do
              {:ok, %{"status" => status, "child_id" => child_id} = record}
              when status in ["reserved", "prepared"] ->
                if record_stamp_live?(state, record) do
                  state =
                    put_in(state.widenings[widening_id]["status"], "interrupted")

                  state = put_recovery(state, child_id, widening_id, :caller_died)
                  state = assert_fence(state)
                  persist(state)
                  {:noreply, schedule_reconcile(state, 1_000)}
                else
                  # The DOWN was delayed past a resume that
                  # superseded this widening: no debt over
                  # whatever envelope stands now.
                  {:noreply, state}
                end

              _other ->
                {:noreply, state}
            end
        end
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp schedule_reconcile(state, delay) do
    if state.reconcile_timer do
      state
    else
      %{state | reconcile_timer: Process.send_after(self(), :reconcile_retry, delay)}
    end
  end

  # Every recovery debt carries its own identity: a
  # completion retires only the debt it verified, so a
  # delayed success from an older contraction can never
  # delete a newer debt created after a resume, another
  # widening, and a failed new kill.
  defp put_recovery(state, child_id, widening_id, reason, id \\ nil) do
    # The debt's ORIGIN — the reason it was created
    # under — is recorded beside its current reason and
    # survives the one re-put that mutates the reason:
    # a failed reconciliation re-puts its own debt under
    # :reconcile_failed (same id, same obligation, new
    # attempt state). An owner resume retires KILL debts
    # by origin (see the resume handler): without the
    # origin, one failed reconcile attempt made a kill
    # debt unretirable by resume while its fence stood —
    # the origination scope's permanent debt. A re-put
    # under the SAME id keeps the standing origin; a new
    # debt (a fresh or minted id) takes its creating
    # reason as its origin.
    origin =
      case {id, Map.get(state.recoveries, child_id)} do
        {nil, _existing} ->
          Atom.to_string(reason)

        {debt_id, %{"id" => existing_id} = existing} when debt_id == existing_id ->
          existing["origin"] || existing["reason"] || Atom.to_string(reason)

        {_debt_id, _existing} ->
          Atom.to_string(reason)
      end

    recovery = %{
      "id" => id || mint_id(),
      "widening_id" => widening_id,
      "reason" => Atom.to_string(reason),
      "origin" => origin,
      "generation" => current_generation(),
      "epoch" => child_epoch(child_id)
    }

    %{state | recoveries: Map.put(state.recoveries, child_id, recovery)}
  end

  # A widening record's contraction stamp is live while
  # no owner resume for this child's scope has accepted
  # the envelope after it, or while a contraction stands
  # for the child (a newer kill or rollback owns the
  # founding target either way). A record superseded by
  # an owner resume for its scope can no longer create
  # recovery debt or reconciliation targets over a
  # legitimate post-resume envelope; global generation
  # movement from an unrelated scope retires nothing.
  # Records predating stamp capture (no fields) are
  # treated as live.
  defp record_stamp_live?(state, record) do
    child_id = record["child_id"]

    cond do
      not Map.has_key?(record, "generation") -> true
      killed?(state, child_id) -> true
      contracted?(child_id) -> true
      true -> not accepted_after?(child_id, record["generation"])
    end
  end

  defp kill_debt_id(version, child_id), do: "kill-#{version}-#{child_id}"

  # Was this recovery debt created by a kill (its
  # contraction establishment or its restore failure)?
  # A debt carrying an origin is judged by the origin
  # alone — retirement is never widened past it. Only a
  # pre-origin debt falls back: to its current reason,
  # or to its deterministic kill id
  # (`kill-<version>-<child>`, minted only by
  # apply_kill), which is kill evidence by construction.
  # A pre-origin debt whose id was already re-minted by
  # a failed reconcile carries no surviving kill
  # evidence and is not retired by resume — it stands
  # until reconciliation verifies its contraction (the
  # origination scope's historical debt clears exactly
  # that way, as not applicable).
  defp kill_debt?(recovery) do
    case recovery["origin"] do
      nil ->
        recovery["reason"] in ["kill_contraction", "kill_restore_failed"] or
          String.starts_with?(recovery["id"] || "", "kill-")

      origin ->
        origin in ["kill_contraction", "kill_restore_failed"]
    end
  end

  defp kill_debts_outstanding?(state, version) do
    prefix = "kill-#{version}-"

    Enum.any?(state.recoveries, fn {_child_id, recovery} ->
      String.starts_with?(recovery["id"] || "", prefix)
    end)
  end

  defp monitor_recursive(state) do
    case Process.whereis(Recursive) do
      nil -> state
      pid -> %{state | recursive_ref: Process.monitor(pid)}
    end
  end

  defp monitor_kill_caller(state, pid, version) when is_pid(pid) do
    if pid == self() do
      state
    else
      ref = Process.monitor(pid)
      %{state | kill_monitors: Map.put(state.kill_monitors, ref, {pid, version})}
    end
  end

  defp monitor_kill_caller(state, _pid, _version), do: state

  # Targets keyed by child (one contraction per child per
  # pass), widening id carried for the record/audit and
  # recovery identity carried so completion retires only
  # the debt this pass verified.
  defp reconcile_targets(state) do
    from_records =
      state.widenings
      |> Enum.filter(fn {_id, record} ->
        (record["status"] in [
           "reserved",
           "prepared",
           "interrupted",
           "refused_unverified",
           "rollback_failed"
         ] and
           (Map.has_key?(state.recoveries, record["child_id"]) or
              record_stamp_live?(state, record))) or
          (record["status"] == "adopted" and killed?(state, record["child_id"]))
      end)
      |> Map.new(fn {id, record} ->
        recovery_id = get_in(state.recoveries, [record["child_id"], "id"])
        {record["child_id"], {id, recovery_id}}
      end)

    from_recoveries =
      Map.new(state.recoveries, fn {child_id, recovery} ->
        {child_id, {recovery["widening_id"], recovery["id"]}}
      end)

    from_live_killed =
      if state.reconcile_started do
        %{}
      else
        Recursive.live_child_ids()
        |> Enum.filter(&killed?(state, &1))
        |> Map.new(fn child_id -> {child_id, {nil, nil}} end)
      end

    from_live_killed
    |> Map.merge(from_recoveries)
    |> Map.merge(from_records)
    |> Enum.map(fn {child_id, {widening_id, recovery_id}} ->
      {child_id, widening_id, recovery_id}
    end)
  end

  defp flush_outbox(state) do
    remaining =
      Enum.reject(state.audit_outbox, fn entry ->
        case safe_record_sync(entry["type"], entry["payload"], @contract_audit_timeout_ms) do
          {:ok, _seq} -> true
          {:error, _reason} -> false
        end
      end)

    delivered? = remaining != state.audit_outbox
    state = %{state | audit_outbox: remaining}

    # Persist after any delivery — including delivery of
    # the last entry, whose removal must reach disk or a
    # restart replays it — and retry persistence itself
    # while dirty: an enqueue whose write failed is
    # retained in memory, flushed when the log returns,
    # and re-persisted when the filesystem returns — never
    # stranded with no timer.
    state =
      if delivered? or remaining != [] or state.outbox_dirty do
        case persist(state) do
          :ok -> %{state | outbox_dirty: false}
          {:error, _reason} -> %{state | outbox_dirty: true}
        end
      else
        state
      end

    if state.audit_outbox != [] or state.outbox_dirty do
      schedule_outbox_flush(state)
    else
      state
    end
  end

  defp schedule_outbox_flush(state) do
    if state.outbox_timer do
      state
    else
      %{state | outbox_timer: Process.send_after(self(), :flush_outbox, state.outbox_flush_ms)}
    end
  end

  @impl true
  def handle_call({:reserve, ask}, {owner_pid, _tag}, state) do
    cond do
      not state.state_file_ok ->
        {:reply, {:error, :widening_state_unavailable}, state}

      killed?(state, ask.child_id) or fenced?(ask.child_id) or
          Map.has_key?(state.recoveries, ask.child_id) ->
        {:reply, {:error, :widening_killed}, state}

      true ->
        widening_id = mint_id()

        generation = max(state.generation, current_generation() || 0)
        epoch = max(Map.get(state.epochs, ask.child_id, 0), child_epoch(ask.child_id))

        record = %{
          "child_id" => ask.child_id,
          "rule_id" => ask.rule_id,
          "status" => "reserved",
          "proposed" => json_safe(ask.bounds),
          "seq" => state.counter + 1,
          # The contraction stamp this widening is
          # authorized under: delayed completions and
          # caller-death debts bind against it, so a
          # resume superseding the record retires its
          # power to create debt.
          "generation" => generation,
          "epoch" => epoch
        }

        state = %{
          state
          | widenings: Map.put(state.widenings, widening_id, record),
            last_widening_id: widening_id,
            counter: state.counter + 1,
            generation: generation,
            epochs: Map.put(state.epochs, ask.child_id, epoch)
        }

        case persist(state) do
          :ok ->
            # Monitor the widening caller: death after
            # preparation, before a terminal completion,
            # becomes a live recovery debt (see DOWN).
            ref = Process.monitor(owner_pid)
            state = %{state | monitors: Map.put(state.monitors, ref, widening_id)}
            {:reply, {:ok, widening_id, generation, epoch}, state}

          {:error, _reason} ->
            {:reply, {:error, :widening_state_unavailable}, state}
        end
    end
  end

  def handle_call({:complete, widening_id, status, details}, _from, state) do
    {state, reconcile?} =
      case Map.fetch(state.widenings, widening_id) do
        {:ok, record} ->
          # Unresolved recovery is never overwritten by a
          # plain refusal: refused_unverified and
          # rollback_failed both still owe a verified
          # restoration, and the refuse that follows a
          # failed verification must not erase that debt.
          status =
            cond do
              # A completion delayed past an owner resume
              # that superseded this record cannot create
              # recovery debt over the post-resume
              # envelope: the debt statuses downgrade to
              # a plain refusal.
              status in [:rollback_failed, :refused_unverified] and
                  not record_stamp_live?(state, record) ->
                :refused

              record["status"] in ["refused_unverified", "rollback_failed"] and
                  status == :refused ->
                String.to_existing_atom(record["status"])

              status == :adopted and killed?(state, record["child_id"]) ->
                # Adoption completing under a standing kill
                # is not operative authority; it is a
                # restoration debt reconciliation collects.
                :rollback_failed

              true ->
                status
            end

          record =
            record
            |> Map.put("status", Atom.to_string(status))
            |> Map.merge(json_safe(details))

          state = %{state | widenings: Map.put(state.widenings, widening_id, record)}

          state =
            if status in [:rollback_failed, :refused_unverified] do
              put_recovery(state, record["child_id"], widening_id, status)
            else
              state
            end

          {state, status in [:rollback_failed, :refused_unverified]}

        :error ->
          {state, false}
      end

    state =
      if status_terminal?(state, widening_id) do
        demonitor_widening(state, widening_id)
      else
        state
      end

    state = if reconcile?, do: assert_fence(state), else: state
    persist(state)
    state = if reconcile?, do: schedule_reconcile(state, 1_000), else: state
    {:reply, :ok, state}
  end

  def handle_call({:kill, scope, version}, {caller_pid, _tag}, state) do
    # Debt before acknowledgement: apply_kill establishes
    # the contraction debts and this handler monitors the
    # caller until verified discharge, so caller death
    # hands restoration to reconciliation instead of
    # leaving a durable fence over a widened child.
    state = state |> apply_kill(scope, version) |> monitor_kill_caller(caller_pid, version)
    {children, widening_ids} = affected(state, scope)

    case persist(state) do
      :ok ->
        state = %{state | pending_kills: MapSet.delete(state.pending_kills, scope)}
        {:reply, {:ok, %{children: children, widening_ids: widening_ids}}, state}

      {:error, reason} ->
        state = %{state | pending_kills: MapSet.put(state.pending_kills, scope)}
        Process.send_after(self(), {:kill_retry, scope}, 1_000)
        {:reply, {:error, {:persist_failed, reason, children, widening_ids}}, state}
    end
  end

  def handle_call({:resume, scope, token}, _from, state) do
    if authenticated?(state, token) do
      # Only fences this ledger has applied FOR THAT SCOPE
      # are removed, atomically by version. A fence with a
      # higher version is a concurrent kill still in
      # flight — even if the global generation counter has
      # already passed it, that proves nothing about this
      # kill — and resume must not erase it; its ledger
      # application will stand after this resume.
      remove_applied_fences(state, scope)
      remove_contraction_markers(scope)

      state =
        case scope do
          :all ->
            %{
              state
              | kill_all: false,
                killed_children: MapSet.new(),
                pending_kills: MapSet.new(),
                state_file_ok: true
            }

          child_id ->
            %{
              state
              | killed_children: MapSet.delete(state.killed_children, child_id),
                pending_kills: MapSet.delete(state.pending_kills, child_id)
            }
        end

      # Owner resume accepts the current envelope state
      # for the resumed scope: kill contraction debts for
      # that scope are retired by the owner's decision
      # (other debts — rollback, persistence, convergence
      # — still owe verified founding and stand).
      # Retirement is by the debt's ORIGIN, not its
      # current reason: a kill debt reconciliation has
      # already attempted carries :reconcile_failed as
      # its reason, and retiring on the current reason
      # made exactly those debts unretirable while their
      # fence stood. Debts written before origins were
      # recorded fall back to their current reason.
      recoveries =
        Map.reject(state.recoveries, fn {child_id, recovery} ->
          kill_debt?(recovery) and (scope == :all or scope == child_id)
        end)

      # Live reconciliation attempts for the resumed
      # scope are retired with the kill: their delayed
      # completions name a retired identity and act on
      # nothing, so they cannot recreate debt over a
      # legitimate post-resume widening. A debt that
      # still stands (rollback, persistence, convergence)
      # is re-collected by a fresh attempt.
      reconcile_inflight =
        Map.reject(state.reconcile_inflight, fn {child_id, _attempt_id} ->
          scope == :all or scope == child_id
        end)

      state = %{state | recoveries: recoveries, reconcile_inflight: reconcile_inflight}
      state = %{state | generation: max(state.generation, current_generation() || 0) + 1}

      # Scope-specific acceptance evidence, recorded and
      # published before the resume replies: this resume
      # accepts the current envelope state for exactly
      # its scope at the new generation. Transactions
      # stamped before it for that scope fold as accepted
      # history; transactions for other scopes are
      # untouched by this generation movement. Persisted
      # with the ledger state below, so a restart does
      # not lose the evidence and re-litigate retirement
      # from the global counter.
      state =
        case scope do
          :all ->
            publish_max(:accepted_generation_all, state.generation)
            publish_max(:scope_generation_all, state.generation)
            %{state | accepted_all: max(state.accepted_all || 0, state.generation)}

          child_id ->
            publish_max({:accepted_generation, child_id}, state.generation)
            publish_max({:scope_generation, child_id}, state.generation)

            %{
              state
              | accepted_generations:
                  Map.update(
                    state.accepted_generations,
                    child_id,
                    state.generation,
                    &max(&1, state.generation)
                  )
            }
        end

      state = assert_fence(state)

      durability =
        case persist(state) do
          :ok -> :persisted
          # A resume that cannot persist fails closed on
          # restart (the durable kill re-asserts); the
          # caller is told, not silently ok'd.
          {:error, reason} -> {:persist_failed, reason}
        end

      {_children, widening_ids} = affected(state, scope)

      widening_id =
        case scope do
          :all -> nil
          child_id -> Map.get(widening_ids, child_id)
        end

      {:reply,
       {:ok, %{widening_id: widening_id, widening_ids: widening_ids, durability: durability}},
       state}
    else
      {:reply, {:error, :unauthenticated}, state}
    end
  end

  # Verified discharge of one kill's contraction debt for
  # one child. Only the debt carrying this kill's version
  # is retired; a newer kill's debt for the same child is
  # a different identity and stands.
  def handle_call({:contraction_verified, child_id, version}, _from, state) do
    state =
      case Map.get(state.recoveries, child_id) do
        %{"id" => id} ->
          if id == kill_debt_id(version, child_id) do
            # Verified discharge also retires any live
            # reconciliation attempt naming this debt: its
            # delayed completion must not recreate it.
            inflight =
              if Map.get(state.reconcile_inflight, child_id) == id do
                Map.delete(state.reconcile_inflight, child_id)
              else
                state.reconcile_inflight
              end

            %{
              state
              | recoveries: Map.delete(state.recoveries, child_id),
                reconcile_inflight: inflight
            }
          else
            state
          end

        _other ->
          state
      end

    state =
      if kill_debts_outstanding?(state, version) do
        state
      else
        {refs, kill_monitors} =
          Enum.split_with(state.kill_monitors, fn {_ref, {_pid, v}} -> v == version end)

        Enum.each(refs, fn {ref, _} -> Process.demonitor(ref, [:flush]) end)
        %{state | kill_monitors: Map.new(kill_monitors)}
      end

    state = assert_fence(state)
    persist(state)
    {:reply, :ok, state}
  end

  # Does the ledger hold a widening record for this
  # child in a non-terminal status — the durable half of
  # the contraction-applicability evidence (see
  # contraction_applicable?/2)? A refused or rolled-back
  # record is terminal history: nothing stands to
  # restore under it.
  def handle_call({:open_widening, child_id}, _from, state) do
    open? =
      Enum.any?(state.widenings, fn {_id, record} ->
        record["child_id"] == child_id and record["status"] in @active_statuses
      end)

    {:reply, {:ok, open?}, state}
  end

  def handle_call({:latest_widening_id, child_id}, _from, state) do
    widening_id =
      state.widenings
      |> Enum.filter(fn {_id, record} -> record["child_id"] == child_id end)
      |> Enum.max_by(fn {_id, record} -> record["seq"] || 0 end, fn -> nil end)
      |> case do
        {id, _record} -> id
        nil -> nil
      end

    {:reply, {:ok, widening_id || state.last_widening_id}, state}
  end

  def handle_call(:status, _from, state) do
    {:reply,
     %{
       kill_all: state.kill_all,
       killed_children: MapSet.to_list(state.killed_children),
       widenings: state.widenings,
       last_widening_id: state.last_widening_id,
       generation: state.generation,
       epochs: state.epochs,
       pending_kills: MapSet.to_list(state.pending_kills),
       applied_kills: state.applied_kills,
       accepted_generations: state.accepted_generations,
       accepted_all: state.accepted_all,
       recoveries: state.recoveries,
       audit_outbox: state.audit_outbox,
       state_file_ok: state.state_file_ok
     }, state}
  end

  def handle_call({:audit_outbox, type, payload}, _from, state) do
    entry = %{"type" => Atom.to_string(type), "payload" => json_safe(payload)}
    state = %{state | audit_outbox: state.audit_outbox ++ [entry]}

    case persist(state) do
      :ok ->
        {:reply, :ok, schedule_outbox_flush(state)}

      {:error, reason} ->
        # Retained in memory with a flush/persist retry
        # scheduled, and the caller is told it is not
        # queued durably — never silently discarded.
        state = schedule_outbox_flush(%{state | outbox_dirty: true})
        {:reply, {:error, reason}, state}
    end
  end

  defp status_terminal?(state, widening_id) do
    case Map.fetch(state.widenings, widening_id) do
      {:ok, %{"status" => status}} ->
        status in ["adopted", "refused", "rolled_back"]

      :error ->
        true
    end
  end

  defp demonitor_widening(state, widening_id) do
    {refs, monitors} =
      Enum.split_with(state.monitors, fn {_ref, id} -> id == widening_id end)

    Enum.each(refs, fn {ref, _id} -> Process.demonitor(ref, [:flush]) end)
    %{state | monitors: Map.new(monitors)}
  end

  @impl true
  def handle_cast({:kill_deferred, scope, version, caller_pid}, state) do
    state = state |> apply_kill(scope, version) |> monitor_kill_caller(caller_pid, version)

    state =
      case persist(state) do
        :ok ->
          %{state | pending_kills: MapSet.delete(state.pending_kills, scope)}

        {:error, _reason} ->
          Process.send_after(self(), {:kill_retry, scope}, 1_000)
          %{state | pending_kills: MapSet.put(state.pending_kills, scope)}
      end

    {:noreply, state}
  end

  def handle_cast({:invalidate, child_id}, state) do
    epoch = max(Map.get(state.epochs, child_id, 0), child_epoch(child_id))
    state = %{state | epochs: Map.put(state.epochs, child_id, epoch)}
    persist(state)
    {:noreply, state}
  end

  def handle_cast({:schedule_recovery, child_id, widening_id, reason, stamp, seq}, state) do
    # Bound debt creation: the cast carries its
    # originating operation's stamp, captured at that
    # operation's start. Accept while a kill stands for
    # the child (the founding target is owed regardless
    # of which operation asks), or while no scope event
    # for this child has superseded the originating
    # stamp and the envelope sequence the failure was
    # decided under is still current. A retired
    # operation — paused past an owner resume for this
    # scope and a legitimate new widening, no kill
    # standing — meets neither condition and is dropped:
    # it must not recreate debt over the new envelope.
    # Global movement from an unrelated scope supersedes
    # nothing and does not drop the debt.
    if killed?(state, child_id) or
         (guard_valid?(child_id, stamp) and seq == envelope_seq(child_id)) do
      state = state |> put_recovery(child_id, widening_id, reason) |> assert_fence()
      persist(state)
      {:noreply, schedule_reconcile(state, 1_000)}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:converge_envelope, child_id, envelope, envelope_seq, stamp}, state) do
    spawn_convergence(child_id, envelope, envelope_seq, stamp)
    {:noreply, state}
  end

  # An organ's founding envelope finally persisted after
  # a persistence debt: re-verify promptly so the ledger
  # debt it created can be discharged by identity.
  def handle_cast({:contraction_persisted, _child_id}, state) do
    {:noreply, schedule_reconcile(state, 100)}
  end

  def handle_cast({:reconciled, child_id, widening_id, recovery_id, {_child_id, result}}, state) do
    success? = match?({:ok, _}, result)
    current_id = get_in(state.recoveries, [child_id, "id"])
    inflight_id = Map.get(state.reconcile_inflight, child_id)

    # Completion is bound to the identity of the attempt
    # that originated it, strictly. Every dispatched
    # attempt carries an identity — the debt's id, or a
    # minted attempt id for a record-only target — so an
    # identity-less (nil) completion is never legitimate
    # and acts on nothing: nil matching an absent debt
    # must not recreate retired debt. A completion acts
    # only while its identity is still the child's
    # current debt, or the live registered attempt with
    # no debt standing. A stale completion — delayed
    # past a resume, another widening, and a failed new
    # kill — neither deletes nor overwrites the newer
    # debt. A RETIRED completion — its debt discharged
    # or its attempt retired by an owner resume — acts
    # on nothing either: a delayed failure must not
    # recreate the debt, re-fence the child, or schedule
    # founding restoration over a legitimate post-resume
    # widening.
    live? =
      is_binary(recovery_id) and
        (current_id == recovery_id or (current_id == nil and inflight_id == recovery_id))

    if not live? do
      # Retire the attempt registration if this was it;
      # a debt that still stands under a different
      # identity is re-collected by a fresh attempt.
      state =
        if inflight_id == recovery_id and recovery_id != nil do
          %{state | reconcile_inflight: Map.delete(state.reconcile_inflight, child_id)}
        else
          state
        end

      state =
        if Map.has_key?(state.recoveries, child_id) and
             not Map.has_key?(state.reconcile_inflight, child_id) do
          schedule_reconcile(state, 1_000)
        else
          state
        end

      {:noreply, state}
    else
      state = %{state | reconcile_inflight: Map.delete(state.reconcile_inflight, child_id)}
      status = if success?, do: "rolled_back", else: "rollback_failed"

      state =
        case widening_id && Map.fetch(state.widenings, widening_id) do
          {:ok, record} ->
            %{
              state
              | widenings:
                  Map.put(state.widenings, widening_id, Map.put(record, "status", status))
            }

          _other ->
            state
        end

      state =
        if success? do
          %{state | recoveries: Map.delete(state.recoveries, child_id)}
        else
          put_recovery(state, child_id, widening_id, :reconcile_failed, recovery_id)
        end

      state = assert_fence(state)

      persist(state)

      state =
        if success? do
          state
        else
          delay = min(60_000, 5_000 * (state.reconcile_attempts + 1))
          schedule_reconcile(state, delay)
        end

      {:noreply, state}
    end
  end

  defp apply_kill(state, scope, version \\ nil) do
    already? =
      case scope do
        :all -> state.kill_all
        child_id -> MapSet.member?(state.killed_children, child_id)
      end

    state =
      case scope do
        :all -> %{state | kill_all: true}
        child_id -> %{state | killed_children: MapSet.put(state.killed_children, child_id)}
      end

    # The caller already bumped the ETS generation; sync
    # to it rather than adding a second increment or, worse,
    # overwriting a higher concurrent counter. A kill that
    # reaches the ledger without a caller bump still moves
    # the generation by one. The applied version for THIS
    # scope is recorded separately: it, not the global
    # counter, is what a later resume may delete against.
    generation =
      max(state.generation + if(already?, do: 0, else: 1), current_generation() || 0)

    applied = max(Map.get(state.applied_kills, scope_name(scope), 0), version || generation)

    state = %{
      state
      | generation: generation,
        applied_kills: Map.put(state.applied_kills, scope_name(scope), applied)
    }

    # Contraction debt is established here, when the kill
    # is applied and before it is acknowledged — for every
    # affected record and every live child in scope (a
    # direct-seam widening leaves no record). Restoration
    # in the kill caller discharges it by identity after
    # two-organ verification; caller death hands it to
    # reconciliation. A child enumerated by the caller
    # after this point is fenced and starts at founding.
    {record_children, widening_ids} = affected(state, scope)

    targets =
      case scope do
        :all -> Enum.uniq(record_children ++ Recursive.live_child_ids())
        child_id -> Enum.uniq([child_id | record_children])
      end

    state =
      Enum.reduce(targets, state, fn child_id, acc ->
        put_recovery(
          acc,
          child_id,
          Map.get(widening_ids, child_id),
          :kill_contraction,
          kill_debt_id(applied, child_id)
        )
      end)

    assert_fence(state)
  end

  defp adopt_standing_fences(state) do
    if :ets.info(@fence_table) == :undefined do
      state
    else
      kill_all_version =
        case :ets.lookup(@fence_table, :kill_all) do
          [{:kill_all, version}] when is_integer(version) -> version
          [{:kill_all, true}] -> state.generation
          [] -> nil
        end

      child_versions =
        @fence_table
        |> :ets.match({{:kill, :"$1"}, :"$2"})
        |> Map.new(fn [child_id, version] ->
          {child_id, if(is_integer(version), do: version, else: state.generation)}
        end)

      epochs =
        @fence_table
        |> :ets.match({{:epoch, :"$1"}, :"$2"})
        |> Enum.reduce(state.epochs, fn [child_id, epoch], acc ->
          Map.update(acc, child_id, epoch, &max(&1, epoch))
        end)

      applied_kills =
        state.applied_kills
        |> then(fn applied ->
          if kill_all_version,
            do: Map.update(applied, "all", kill_all_version, &max(&1, kill_all_version)),
            else: applied
        end)
        |> then(fn applied ->
          Enum.reduce(child_versions, applied, fn {child_id, version}, acc ->
            Map.update(acc, child_id, version, &max(&1, version))
          end)
        end)

      # Acceptance rows standing in ETS are resumes a
      # previous worker applied but may not have
      # persisted: adopt them so the evidence survives
      # the worker restart that left the rows behind.
      accepted_generations =
        @fence_table
        |> :ets.match({{:accepted_generation, :"$1"}, :"$2"})
        |> Enum.reduce(state.accepted_generations, fn
          [child_id, version], acc when is_integer(version) ->
            Map.update(acc, child_id, version, &max(&1, version))

          _other, acc ->
            acc
        end)

      accepted_all =
        case ets_generation(:accepted_generation_all) do
          nil -> state.accepted_all
          version -> max(state.accepted_all || 0, version)
        end

      %{
        state
        | kill_all: state.kill_all or kill_all_version != nil,
          killed_children:
            MapSet.union(state.killed_children, MapSet.new(Map.keys(child_versions))),
          generation: max(state.generation, current_generation() || 0),
          epochs: epochs,
          applied_kills: applied_kills,
          accepted_generations: accepted_generations,
          accepted_all: accepted_all
      }
    end
  end

  # Remove only fences at or below the generation applied
  # for their exact scope, atomically by version (see
  # delete_fence_if_applied/2). A pending concurrent kill
  # — fence version above its scope's applied generation —
  # survives resume untouched.
  defp remove_applied_fences(state, scope) do
    case scope do
      :all ->
        delete_fence_if_applied(:kill_all, Map.get(state.applied_kills, "all", 0))

        Enum.each(state.killed_children, fn child_id ->
          delete_fence_if_applied(
            {:kill, child_id},
            Map.get(state.applied_kills, child_id, 0)
          )
        end)

      child_id ->
        delete_fence_if_applied(
          {:kill, child_id},
          Map.get(state.applied_kills, child_id, 0)
        )
    end

    :ok
  end

  # Resume removes the standing contraction markers for
  # its scope; assert_fence/1 then re-publishes markers
  # for any recovery debt that still stands, so a
  # persistence debt keeps forcing founding at organ
  # start even after the kill itself is resumed.
  defp remove_contraction_markers(scope) do
    if :ets.info(@fence_table) != :undefined do
      case scope do
        :all ->
          :ets.delete(@fence_table, :contracted_all)

          @fence_table
          |> :ets.match({{:contracted, :"$1"}, :_})
          |> Enum.each(fn [child_id] -> clear_contraction(child_id) end)

        child_id ->
          clear_contraction(child_id)
      end
    end

    :ok
  end

  defp affected(state, scope) do
    records =
      Enum.filter(state.widenings, fn {_id, record} ->
        record["status"] in @active_statuses and
          (scope == :all or record["child_id"] == scope)
      end)

    children = records |> Enum.map(fn {_id, r} -> r["child_id"] end) |> Enum.uniq()

    widening_ids =
      Map.new(children, fn child_id ->
        {id, _record} =
          records
          |> Enum.filter(fn {_id, r} -> r["child_id"] == child_id end)
          |> Enum.max_by(fn {_id, r} -> r["seq"] || 0 end)

        {child_id, id}
      end)

    {children, widening_ids}
  end

  defp killed?(state, child_id) do
    state.kill_all or MapSet.member?(state.killed_children, child_id)
  end

  defp authenticated?(%{owner_token_hash: nil}, _token), do: false
  defp authenticated?(_state, token) when not is_binary(token), do: false

  defp authenticated?(state, token) do
    :crypto.hash_equals(state.owner_token_hash, :crypto.hash(:sha256, token))
  end

  defp mint_id do
    "widening-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  end

  # Assert the durable kill state into the fence table.
  # Publication is atomic and monotonic (publish_max/2):
  # this function NEVER deletes a fence row and never
  # writes back a generation, fence version, or epoch
  # lower than one a concurrent caller already published,
  # so a pending kill cannot be erased or downgraded by
  # another kill's ledger application. Rows are removed
  # only by an authenticated resume, conditionally by
  # version against the applied generation for that scope.
  # Returns the state with its generation synced.
  defp assert_fence(state) do
    if :ets.info(@fence_table) != :undefined do
      generation = max(state.generation, current_generation() || 0)

      # Fence rows publish at the generation applied for
      # their scope — never at the global generation, which
      # a reconcile/resume bump may have moved past the
      # applied kill. Upgrading a fence row past its
      # applied version would make it undeletable by the
      # resume that should remove it.
      state =
        if state.kill_all do
          version = Map.get(state.applied_kills, "all", generation)
          publish_max(:kill_all, version)
          put_applied(state, "all", version)
        else
          state
        end

      state =
        Enum.reduce(state.killed_children, state, fn child_id, acc ->
          version = Map.get(acc.applied_kills, child_id, generation)
          publish_max({:kill, child_id}, version)
          put_applied(acc, child_id, version)
        end)

      Enum.each(state.epochs, fn {child_id, epoch} ->
        publish_max({:epoch, child_id}, epoch)
      end)

      # Scope and acceptance evidence, re-asserted from
      # durable state so a recreated fence table keeps
      # retirement scope-specific: applied kill
      # generations and owner-resume acceptance
      # generations publish at their own versions, never
      # at the global counter. Publication is monotonic,
      # so a pending kill's higher scope row published by
      # its caller is never downgraded here.
      Enum.each(state.applied_kills, fn
        {"all", version} -> publish_max(:scope_generation_all, version)
        {child_id, version} -> publish_max({:scope_generation, child_id}, version)
      end)

      Enum.each(state.accepted_generations, fn {child_id, version} ->
        publish_max({:accepted_generation, child_id}, version)
        publish_max({:scope_generation, child_id}, version)
      end)

      if state.accepted_all do
        publish_max(:accepted_generation_all, state.accepted_all)
        publish_max(:scope_generation_all, state.accepted_all)
      end

      # Standing contraction markers, re-asserted from
      # durable state so an organ starting after a table
      # recreation still installs founding only: every
      # killed child, every child with an outstanding
      # recovery debt, and the global marker under a
      # global kill. Recovery markers fence self-widening
      # until the debt verifies; stale ones are removed
      # here, the one place that knows the full debt set.
      if state.kill_all do
        :ets.insert(@fence_table, {:contracted_all, generation})
      end

      Enum.each(state.killed_children, fn child_id ->
        note_contraction(child_id, {generation, child_epoch(child_id)})
      end)

      Enum.each(state.recoveries, fn {child_id, recovery} ->
        note_contraction(child_id, {recovery["generation"], recovery["epoch"] || 0})
        :ets.insert(@fence_table, {{:recovery, child_id}, recovery["id"]})
      end)

      @fence_table
      |> :ets.match({{:recovery, :"$1"}, :_})
      |> Enum.each(fn [child_id] ->
        unless Map.has_key?(state.recoveries, child_id) do
          :ets.delete(@fence_table, {:recovery, child_id})
        end
      end)

      publish_max(:generation, generation)
      :ets.insert(@fence_table, {:loaded, true})
      %{state | generation: generation}
    else
      state
    end
  end

  defp put_applied(state, scope, version) do
    %{
      state
      | applied_kills: Map.update(state.applied_kills, scope, version, &max(&1, version))
    }
  end

  # ----------------------------------------------------------------
  # Durable state file (atomic rename; the audit log remains
  # the canonical record, this file is the kill/ledger state
  # a restart must not lose)
  # ----------------------------------------------------------------

  defp load_state(path) do
    case File.read(path) do
      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, decoded} when is_map(decoded) ->
            if valid_state?(decoded) do
              load_valid_state(decoded)
            else
              corrupt_state(path)
            end

          _other ->
            corrupt_state(path)
        end

      {:error, :enoent} ->
        load_state_missing()

      {:error, _reason} ->
        corrupt_state(path)
    end
  end

  defp load_valid_state(decoded) do
    widenings =
      decoded
      |> Map.get("widenings", %{})
      |> Map.new(fn {id, record} ->
        # A reservation that never completed may or
        # may not have landed; it is not operative
        # authority, and rollback stays available.
        record =
          if record["status"] == "reserved" do
            Map.put(record, "status", "interrupted")
          else
            record
          end

        {id, record}
      end)

    %{
      ok: true,
      kill_all: Map.get(decoded, "kill_all", false) == true,
      killed_children: MapSet.new(Map.get(decoded, "killed_children", [])),
      widenings: widenings,
      counter: Map.get(decoded, "counter", 0),
      generation: Map.get(decoded, "generation", 0),
      epochs: Map.get(decoded, "epochs", %{}),
      pending_kills:
        Enum.map(Map.get(decoded, "pending_kills", []), fn
          "all" -> :all
          child_id -> child_id
        end),
      audit_outbox: Map.get(decoded, "audit_outbox", []),
      applied_kills: Map.get(decoded, "applied_kills", %{}),
      accepted_generations: Map.get(decoded, "accepted_generations", %{}),
      accepted_all: Map.get(decoded, "accepted_all"),
      recoveries: Map.get(decoded, "recoveries", %{}),
      last_widening_id: Map.get(decoded, "last_widening_id")
    }
  end

  # Structural validation (Astra integration review): a
  # decoded JSON object that is not a state this ledger wrote
  # (e.g. `{}`) is unknown kill state and must fail closed,
  # never load as ok/unfenced. Required keys with exact types;
  # extra keys tolerated for forward compatibility.
  defp valid_state?(decoded) do
    is_boolean(decoded["kill_all"]) and
      binary_list?(decoded["killed_children"]) and
      is_map(decoded["widenings"]) and
      nonneg_int?(decoded["counter"]) and
      nonneg_int?(decoded["generation"]) and
      is_map(decoded["epochs"]) and
      binary_list?(decoded["pending_kills"]) and
      is_list(decoded["audit_outbox"]) and
      is_map(decoded["applied_kills"]) and
      is_map(decoded["accepted_generations"]) and
      is_map(decoded["recoveries"]) and
      (is_nil(decoded["accepted_all"]) or nonneg_int?(decoded["accepted_all"])) and
      (is_nil(decoded["last_widening_id"]) or is_binary(decoded["last_widening_id"]))
  end

  defp binary_list?(value),
    do: is_list(value) and Enum.all?(value, &is_binary/1)

  defp nonneg_int?(value), do: is_integer(value) and value >= 0

  defp load_state_missing do
    %{
      ok: true,
      kill_all: false,
      killed_children: MapSet.new(),
      widenings: %{},
      counter: 0,
      generation: 0,
      epochs: %{},
      pending_kills: [],
      audit_outbox: [],
      applied_kills: %{},
      accepted_generations: %{},
      accepted_all: nil,
      recoveries: %{},
      last_widening_id: nil
    }
  end

  # Unknown kill state fails closed: everything is fenced
  # until the owner resumes with the token.
  defp corrupt_state(path) do
    Logger.error("GoldRush widening state file unreadable at #{path}; fencing all widening")

    %{
      ok: false,
      kill_all: true,
      killed_children: MapSet.new(),
      widenings: %{},
      counter: 0,
      generation: 0,
      epochs: %{},
      pending_kills: [],
      audit_outbox: [],
      applied_kills: %{},
      accepted_generations: %{},
      accepted_all: nil,
      recoveries: %{},
      last_widening_id: nil
    }
  end

  defp persist(state) do
    payload =
      Jason.encode!(%{
        kill_all: state.kill_all,
        killed_children: MapSet.to_list(state.killed_children),
        widenings: state.widenings,
        counter: state.counter,
        generation: state.generation,
        epochs: state.epochs,
        pending_kills: Enum.map(state.pending_kills, &scope_name/1),
        audit_outbox: state.audit_outbox,
        applied_kills: state.applied_kills,
        accepted_generations: state.accepted_generations,
        accepted_all: state.accepted_all,
        recoveries: state.recoveries,
        last_widening_id: state.last_widening_id
      })

    tmp = state.state_path <> ".tmp." <> Integer.to_string(:erlang.unique_integer([:positive]))

    # State file is 0600 regardless of umask (integration
    # rider: the Z690 host proof landed 0664 under the process
    # umask, protected only by its 0700 directory). The tmp
    # file is chmodded before the rename so the state path
    # never exists with looser bits; the containing directory
    # remains the operator's to keep 0700 (RUN.md).
    with :ok <- File.mkdir_p(Path.dirname(state.state_path)),
         :ok <- File.write(tmp, payload),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- sync_file(tmp),
         :ok <- File.rename(tmp, state.state_path),
         :ok <- sync_dir(Path.dirname(state.state_path)) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end

  # Rename durability (Astra integration review, High): a
  # synced tmp file renamed without syncing the containing
  # directory can lose the rename in a host crash, restoring
  # older unfenced state after a kill was acknowledged.
  defp sync_dir(dir) do
    case File.open(dir, [:read, :directory]) do
      {:ok, io} ->
        result = :file.sync(io)
        File.close(io)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp sync_file(path) do
    case File.open(path, [:append]) do
      {:ok, io} ->
        result = :file.sync(io)
        File.close(io)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp json_safe(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {to_string(key), json_safe(value)} end)
  end

  defp json_safe(term) when is_list(term), do: Enum.map(term, &json_safe/1)

  defp json_safe(term) when is_atom(term) and not is_nil(term) and not is_boolean(term),
    do: Atom.to_string(term)

  defp json_safe(term), do: term
end
