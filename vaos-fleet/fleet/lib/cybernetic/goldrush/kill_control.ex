defmodule Cybernetic.Goldrush.KillControl do
  @moduledoc """
  The GoldRush kill switch as a standing control
  (B3 UNI-j0h2, Leg BU 2026-12-21): a first-class,
  GoldRush-scoped kill/resume surface over the widening
  ledger's fence, for the origination scope alone.

  ## What Leg BL proved ad hoc, this makes standing

  Until this module, killing GoldRush origination was
  an eval-time improvisation: a stopped-daemon eval
  started a throwaway ledger and called
  `Cybernetic.Goldrush.Widening.kill(Origination.scope())`
  by hand (Leg BL, live chain seqs 14646–14649). The
  capability existed only inside that eval's lifetime.
  This module is the same real path — the widening
  ledger's persisted fence for
  `Cybernetic.Goldrush.Origination.scope()` — behind a
  named, tested control that any operator surface can
  call without rebuilding the rig.

  ## Independence (the j0h2 exit term)

  - **Scope-only.** The only scope this module ever
    passes to the ledger is the origination scope. It
    never calls `kill(:all)`, never fences another
    workload's scope, and never touches the fleet
    global stop (the audit-chain `:fleet_global_stop`
    state Intake replays): no global-stop record is
    written or lifted here, and none is required — the
    GoldRush kill stands on the widening fence alone.
  - **The fence is the ledger's.** Kill applies the
    scope fence in ETS immediately, persists it in the
    widening ledger's durable state, and is audited by
    the ledger's own `:widening_killed` record; resume
    is the ledger's owner-token path, audited as
    `:widening_resumed`. This module adds no second
    fence and no second persistence.

  ## The contraction nuance (read before the code)

  `Widening.kill/1` also contracts widened children
  back to their founding envelopes. The origination
  scope is not a widened child — it has no ChildS5, no
  envelope, nothing to restore. Since the UNI-asy3
  recovery-cure leg (2026-12-24), the LEDGER verifies
  that itself: a restore that fails
  `:child_unavailable` against a target outside the
  widening topology (no organs, not a live child, no
  widening record) is verified complete as
  `{:ok, :not_applicable}`, the kill-contraction debt
  it established is discharged inside the kill, and
  `kill/1` returns `{:ok, ...}` with the scope's
  restored entry carrying the outcome — this module
  reports `contraction: :not_applicable` off that
  entry. (Before the cure, the restore failure became
  a persisted recovery debt whose reason mutated to
  `reconcile_failed`, which no resume could retire:
  the fence read closed forever after a fully-recorded
  kill + resume, live chain 20091–20103.)

  This module still interprets the one legacy return
  shape: should `kill/1` return
  `{:error, {:kill_restore_failed, _}}` where the
  failures are exactly the origination scope's own
  `:child_unavailable` restore, and the fence stands,
  and the ledger's own state shows the scope killed,
  the kill is reported `{:ok, ...}` with
  `contraction: :not_applicable` and the restore
  failures carried in the report — disclosed, never
  hidden. Any other failure shape propagates as the
  error it is. A kill whose ledger never acknowledged
  it stays the ledger's own fail-closed error
  (`{:kill_not_durable, _}`); this module never
  upgrades it.

  ## Audit discipline

  Every control action first writes a
  `:goldrush_kill_control` record (`action`, `scope` —
  never the owner token) through
  `Cybernetic.Audit.Log.record_sync/3`. If that record
  cannot land, the action HALTS with
  `{:error, :audit_unavailable}` and the fence is not
  touched: an unaudited kill is not performed, the
  UNI-c52l lesson applied to the control surface
  itself. The action's outcome evidence is the
  ledger's own `:widening_killed` / `:widening_resumed`
  record plus the fence read-back this module performs
  before returning `:ok` — a kill is claimed only when
  the fence verifiably stands, a resume only when it
  verifiably cleared. If the widening call itself
  fails after the control record landed, the record
  stands as the attempt's evidence and the error
  propagates; nothing is claimed.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Widening

  @doc "The one scope this control governs: GoldRush origination."
  @spec scope() :: String.t()
  def scope, do: Origination.scope()

  @doc """
  Is GoldRush origination killed right now? Reads the
  widening fence directly (the same read Origination
  itself makes before every walk).
  """
  @spec killed?() :: boolean()
  def killed?, do: Widening.fenced?(scope())

  @doc """
  Fence-table-level status: whether origination is
  killed, and whether a `kill(:all)` fence stands
  (which would fence origination among everything
  else — this control never sets one, but reports it
  truthfully when someone else has).
  """
  @spec status() :: %{scope: String.t(), killed: boolean(), kill_all_engaged: boolean()}
  def status do
    table = Widening.fence_table()

    kill_all =
      :ets.info(table) != :undefined and :ets.lookup(table, :kill_all) != []

    %{scope: scope(), killed: killed?(), kill_all_engaged: kill_all}
  end

  @doc """
  Kill GoldRush origination: fence the origination
  scope (persisted, audited `:widening_killed`),
  leaving every other scope and the fleet global stop
  untouched. Returns `{:ok, report}` where the report
  carries the ledger durability and the contraction
  outcome (`:restored` when the ledger's kill restored
  a founding envelope, `:not_applicable` when the
  ledger verified this scope's contraction as not
  applicable — or, on the legacy failure shape, when
  the only failures are this scope's own
  `:child_unavailable` with the failures disclosed —
  see the moduledoc); `{:error, :audit_unavailable}`
  when the control record could not land (fence
  untouched); or the ledger's own error for any other
  failure.
  """
  @spec kill(keyword()) :: {:ok, map()} | {:error, term()}
  def kill(opts \\ []) do
    with :ok <- validate_instruction_ref(opts),
         {:ok, control_seq} <- record_control(:kill, opts),
         {:ok, detail} <- apply_kill(opts, control_seq) do
      {:ok, Map.merge(%{scope: scope(), action: :kill, killed: true}, detail)}
    end
  end

  # A supplied-but-invalid instruction ref refuses
  # the action outright, before any record: the
  # operator surface always supplies the ref (term
  # T5), so an invalid one is a validation failure,
  # not a detail to drop quietly — a kill or resume
  # that proceeded unattributed would leave a control
  # record indistinguishable from an in-process call
  # that never named an operator action. An omitted
  # ref is the pre-surface shape and stays valid.
  defp validate_instruction_ref(opts) do
    case Keyword.fetch(opts, :instruction_ref) do
      :error -> :ok
      {:ok, ref} when is_binary(ref) and ref != "" and byte_size(ref) <= 128 -> :ok
      {:ok, _invalid} -> {:error, :invalid_instruction_ref}
    end
  end

  @doc """
  The seq of the ledger's `:widening_killed` record
  FOR A KILL AT OR AFTER `control_seq` — the first
  such record for this scope with a seq greater than
  the `:goldrush_kill_control` record that opened the
  action, or nil when none is on the chain. Pure over
  decoded entries (the ScoringReadback pattern). The
  binding to the control seq is the point: an EARLIER
  kill's record (the live chain carries Leg BL's, at
  seq 14646) must never be named as this kill's
  evidence, so a kill whose own record was
  outbox-queued reads nil here, never a stale seq.
  """
  @spec kill_record_seq_after([map()], integer()) :: integer() | nil
  def kill_record_seq_after(entries, control_seq)
      when is_list(entries) and is_integer(control_seq) do
    entries
    |> Enum.filter(fn entry ->
      entry["type"] == "widening_killed" and is_map(entry["payload"]) and
        entry["payload"]["scope"] == scope() and is_integer(entry["seq"]) and
        entry["seq"] > control_seq
    end)
    |> List.first()
    |> case do
      nil -> nil
      entry -> entry["seq"]
    end
  end

  @doc """
  Resume GoldRush origination. Requires the widening
  ledger's owner token (the token is passed to the
  ledger and never recorded); a wrong or missing token
  is the ledger's `{:error, :unauthenticated}` and the
  fence stands. Returns `{:ok, report}` only when the
  fence verifiably cleared; if a newer kill landed
  concurrently and the fence still stands, returns
  `{:error, {:still_fenced, :concurrent_kill}}` rather
  than claiming a resume that is not in effect.
  `{:error, :audit_unavailable}` when the control
  record could not land (fence untouched).
  """
  @spec resume(term(), keyword()) :: {:ok, map()} | {:error, term()}
  def resume(token, opts \\ []) do
    with :ok <- validate_instruction_ref(opts),
         {:ok, _control_seq} <- record_control(:resume, opts),
         {:ok, result} <- widening_resume(token, opts) do
      cond do
        not killed?() ->
          {:ok,
           %{
             scope: scope(),
             action: :resume,
             killed: false,
             durability: result.durability,
             widening_id: result.widening_id
           }}

        # The scope's own fence cleared but origination
        # is still fenced — by a standing kill(:all),
        # which a scope resume rightly does not lift.
        status().kill_all_engaged ->
          {:error, {:still_fenced, :kill_all_engaged}}

        true ->
          {:error, {:still_fenced, :concurrent_kill}}
      end
    end
  end

  # ----------------------------------------------------------------
  # Kill application + the contraction interpretation
  # ----------------------------------------------------------------

  defp apply_kill(opts, control_seq) do
    case widening_kill(opts) do
      {:ok, result} ->
        if killed?() do
          {:ok,
           %{
             durability: result.durability,
             contraction: contraction_outcome(result),
             widening_id: result.widening_id,
             kill_record_seq: kill_record_seq_after(Log.entries_between(), control_seq)
           }}
        else
          {:error, :kill_not_applied}
        end

      {:error, {:kill_restore_failed, failures}} ->
        verify_applied_kill(failures, control_seq)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The contraction outcome the ledger's own kill
  # verified, read off its restored list: this scope's
  # restore verified the contraction as not applicable
  # (the scope is not a widening child — see the
  # moduledoc) or it restored a founding envelope.
  # Anything else in the ok report is the restored
  # reading; an unexpected shape never upgrades itself
  # to not-applicable here.
  defp contraction_outcome(result) do
    case List.keyfind(result.restored, scope(), 0) do
      {_child_id, {:ok, :not_applicable}} -> :not_applicable
      _other -> :restored
    end
  end

  # A ledger that is down must surface as an error,
  # not crash the caller (the widening_resume/2
  # posture, applied symmetrically).
  defp widening_kill(opts) do
    Widening.kill(scope(), opts)
  catch
    :exit, _ -> {:error, :widening_unavailable}
  end

  # The Leg BL shape: the kill applied and persisted,
  # and the only thing that failed is the contraction
  # restore of a scope that is not a widened child.
  # Verify all three legs of that reading before
  # reporting ok — fence standing, ledger state showing
  # this scope killed, failures exclusively this
  # scope's :child_unavailable — and disclose the
  # failures in the report.
  defp verify_applied_kill(failures, control_seq) do
    cond do
      not killed?() ->
        {:error, {:kill_not_applied, failures}}

      not only_own_child_unavailable?(failures) ->
        {:error, {:kill_restore_failed, failures}}

      not ledger_shows_killed?() ->
        {:error, {:kill_not_durable, :ledger_state}}

      true ->
        kill_seq = kill_record_seq_after(Log.entries_between(), control_seq)

        {:ok,
         %{
           # :persisted is not read off a return value
           # on this path (the ledger's kill returned
           # the restore error); it is inferred from
           # the ledger's own durable state, checked
           # above — and the report names which
           # evidence carries it.
           durability: :persisted,
           durability_evidence: if(kill_seq != nil, do: :kill_record, else: :ledger_state),
           contraction: :not_applicable,
           restore_failures: failures,
           widening_id: nil,
           kill_record_seq: kill_seq
         }}
    end
  end

  defp only_own_child_unavailable?(failures) do
    failures != [] and
      Enum.all?(failures, fn
        {child_id, {:error, :child_unavailable}} -> child_id == scope()
        _other -> false
      end)
  end

  defp ledger_shows_killed? do
    case safe_status() do
      {:ok, status} -> scope() in status.killed_children or status.kill_all
      :error -> false
    end
  end

  defp safe_status do
    {:ok, Widening.status()}
  catch
    :exit, _ -> :error
  end

  defp widening_resume(token, opts) do
    Widening.resume(scope(), token, opts)
  catch
    :exit, _ -> {:error, :widening_unavailable}
  end

  # ----------------------------------------------------------------
  # Audit preflight (the halt gate)
  # ----------------------------------------------------------------

  # The control record lands BEFORE the fence moves.
  # Its failure is the halt: no record, no action. The
  # payload carries the action and the scope — never
  # the owner token, never any credential — plus, when
  # the caller supplies one, the bounded
  # `:instruction_ref` naming the authorization the
  # action rides on (the operator surface, UNI-asy3
  # term T5, always supplies it; in-process callers
  # may omit it, and the record then carries exactly
  # the pre-surface fields). A supplied ref has
  # already been validated at the entry points
  # (validate_instruction_ref/1 refuses an invalid one
  # before any record); the shape guard here is the
  # second line, keeping this function total over its
  # inputs. The record's seq binds the action's
  # evidence window: only a :widening_killed record
  # AFTER it can be this action's record (see
  # kill_record_seq_after/2).
  defp record_control(action, opts) do
    payload = %{action: action, scope: scope(), control: :goldrush_kill_control}

    payload =
      case Keyword.get(opts, :instruction_ref) do
        ref when is_binary(ref) and ref != "" and byte_size(ref) <= 128 ->
          Map.put(payload, :instruction_ref, ref)

        _other ->
          payload
      end

    case safe_record_sync(payload) do
      {:ok, seq} -> {:ok, seq}
      {:error, _reason} -> {:error, :audit_unavailable}
    end
  end

  defp safe_record_sync(payload) do
    Log.record_sync(:goldrush_kill_control, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end
end
