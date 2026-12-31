defmodule Cybernetic.VSM.Node.Accounting do
  @moduledoc """
  A node's budget authority: budgets as first-class
  records and a reserve -> meter -> settle state machine
  that fails closed (VAOS Fleet product build, Stream A;
  pattern borrowed from GRRR's accounting assessment, no
  GRRR code imported).

  The rules that matter, all enforced here rather than
  left to callers:

  - **Unknown is unspendable.** A missing, corrupted, or
    incomplete persisted ledger restores as
    `{:unknown, reason}` — never as a silently zeroed
    ledger — and every transition and gate refuses it.
    `new/0` is the only way to start a known ledger, and
    it is an explicit initialization act, not a restore
    fallback.
  - **One gate, both paths.** `gate/2` (and
    `category_gate/2` over it) checks the daily
    coder-task cap and the daily token ceiling together,
    path-blind: `:event` and `:backstop` admissions draw
    on the same count (PROACTIVITY-SPEC §7.3). The coder
    count is derived from the kind inside this module —
    a caller cannot ask for coder work at zero coder
    tasks, and a token request must be a positive
    integer, so an exhausted ceiling cannot be passed
    with a zero request.
  - **Ceilings survive restarts.** The ledger persists
    through `Cybernetic.VSM.Node.Beliefs` under
    `"accounting:ledger"`, riding the Step 5 continuity
    snapshot like the SeenSet and the ladder episodes.
    Restore is exact-or-refused: exact key sets, spent
    amounts that must equal the settled reservations,
    open reservations that must fit the ceilings, and an
    audit trail that must account for every budget and
    reservation. Anything else is unknown.
  - **Ceiling/coder-cap refusals are audited auto-stops**
    (UNI-tx6s, B1 gap fix 2026-12-16). A `reserve/2`
    refused by `:token_ceiling_reached` or
    `:coder_cap_reached` appends a `:token_ceiling_refused`
    / `:coder_cap_refused` audit record (requested tokens
    and coder tasks, no reservation, no budget consumed)
    and returns it with the updated ledger so the caller
    persists and fleet-audits it. `gate/2` itself stays a
    pure check — admission paths that stop work on a gate
    refusal call `record_refusal/3` to append the same
    record. Refusal records are deduplicated: an identical
    refusal (same budget, type, requested amounts) with no
    intervening audit record for that budget appends
    nothing and reports `:duplicate`, so a polling caller
    refused every cycle cannot spam the ledger; any
    intervening transition (raise, reserve, settle, ...)
    re-arms the audit. A refusal record can only be
    appended when the ceiling/cap genuinely refuses the
    request — it cannot be fabricated for fitting work.
  - **Duplicates are refused.** A budget id, a
    node-and-day pair, and a reservation id may each be
    installed once; a second install never widens a cap.
  - **Ceiling raises are audited transitions, never
    edits.** `raise_token_ceiling/2` widens tokens: a
    positive delta on the budget's own UTC day, recorded
    as a `:ceiling_raised` audit record. Restore derives
    the ceiling as installed ceiling plus the sum of
    audited raises, so a hand-edited ceiling (or a raise
    record without the widening, or vice versa) restores
    as unknown. `raise_coder_cap/2` is the coder twin
    (coder-cap amendment draft 2026-12-17, Jay build-then-
    sign): it widens only on a genuine coder-cap refusal,
    never past a caller-named hard max of at most 50, and
    records `:coder_cap_raised`; restore derives the cap
    as installed cap plus audited coder deltas exactly.
    Nothing here widens on its own — admission calls it
    only under a configured auto-coder envelope, which is
    absent under the signed never-auto-widens envelope, so
    that behavior is unchanged.
  - **Conservative settlement.** Metering past a
    reservation is refused (the caller stops the work);
    settling unmetered work charges the full
    reservation, because unmeasured spend is unknown
    spend. There is no refund for accepted or performed
    work: an accepted coder task consumes its daily
    count. `void_unadmitted/3` is narrower -- only an
    unmetered reservation whose task was never started
    (a valve denial after reserve) may void.

  Default posture: 10 coder tasks per node per UTC day
  and a 10,000,000-token daily ceiling, matching the
  program posture named in PROACTIVITY-SPEC §7.3. Both
  are explicit fields on the budget record, set at
  install time; the token ceiling widens only through
  the audited `raise_token_ceiling/2` transition.

  This module is pure state plus the beliefs seam.
  `Cybernetic.Workloads.SDLC.Admission` wires it into
  admission default-off (observe window protected).
  Its call sites:

  1. `Cybernetic.Workloads.SDLC.Intake` gate (§4.1
     case 5): after the SeenSet gate and before
     assessment admits coder work, call `category_gate/2`
     with `path: :event`; `{:error, _, gate_state}`
     becomes a `deferred_to_backstop` disposition
     carrying `gate_state`.
  2. `Cybernetic.Workloads.SDLC` dispatch (the backstop
     path, beside `SeenSet.at_cap?/2`): call `reserve/2`
     with `path: :backstop` before `ChildS3.admit/3`;
     a refusal is a denial record, never an admission.
  3. Worker completion: `meter/3` with measured tokens
     when the executor reports them, then `settle/3`;
     persist after each transition and record the
     returned audit record in the audit log.

  Callers supply `at:` (an ISO 8601 timestamp) so the
  machine stays deterministic and testable; the budget's
  UTC day must match the timestamp's UTC day at gate and
  reserve time, so yesterday's remaining balance cannot
  fund today's work.
  """

  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config

  @belief_key "accounting:ledger"
  @version 1
  @default_coder_task_cap 10
  @default_token_ceiling 10_000_000
  @kinds [:coder, :triage, :reviewer, :tester, :tool]
  @paths [:event, :backstop]
  @statuses [:reserved, :metered, :settled, :voided]
  @audit_types [
    :budget_installed,
    :ceiling_raised,
    :coder_cap_raised,
    :reserved,
    :metered,
    :settled,
    :voided,
    :token_ceiling_refused,
    :coder_cap_refused
  ]
  @refusal_reasons [:token_ceiling_reached, :coder_cap_reached]

  @ledger_keys [:audit, :budgets, :reservations, :version]
  @budget_keys [
    :coder_task_cap,
    :coder_tasks_spent,
    :day,
    :id,
    :node_id,
    :token_ceiling,
    :tokens_spent
  ]
  @reservation_keys [
    :budget_id,
    :coder_tasks,
    :id,
    :kind,
    :metered_tokens,
    :path,
    :status,
    :tokens
  ]
  @audit_keys [:at, :budget_id, :coder_tasks, :reservation_id, :seq, :tokens, :type]

  @type budget :: %{
          id: String.t(),
          node_id: String.t(),
          day: String.t(),
          coder_task_cap: pos_integer(),
          token_ceiling: pos_integer(),
          coder_tasks_spent: non_neg_integer(),
          tokens_spent: non_neg_integer()
        }

  @type reservation :: %{
          id: String.t(),
          budget_id: String.t(),
          kind: atom(),
          path: :event | :backstop,
          coder_tasks: 0 | 1,
          tokens: pos_integer(),
          metered_tokens: non_neg_integer() | nil,
          status: :reserved | :metered | :settled | :voided
        }

  @type audit_record :: %{
          seq: pos_integer(),
          type: atom(),
          at: String.t(),
          budget_id: String.t(),
          reservation_id: String.t() | nil,
          coder_tasks: non_neg_integer(),
          tokens: non_neg_integer()
        }

  @type ledger :: %{
          version: pos_integer(),
          budgets: %{String.t() => budget()},
          reservations: %{String.t() => reservation()},
          audit: [audit_record()]
        }

  @typedoc "A known ledger, or the unspendable unknown state."
  @type t :: ledger() | {:unknown, term()}

  @doc "The belief key the ledger is stored under (inside the node's namespace)."
  @spec belief_key() :: String.t()
  def belief_key, do: @belief_key

  @doc "The default daily coder-task cap per node (PROACTIVITY-SPEC §7.3 posture)."
  @spec default_coder_task_cap() :: pos_integer()
  def default_coder_task_cap, do: @default_coder_task_cap

  @doc "The default daily token ceiling per node."
  @spec default_token_ceiling() :: pos_integer()
  def default_token_ceiling, do: @default_token_ceiling

  @doc """
  A known, empty ledger. This is an explicit
  initialization act only — restore never falls back to
  it, so a lost ledger can never masquerade as a fresh
  one with full ceilings.
  """
  @spec new() :: ledger()
  def new, do: %{version: @version, budgets: %{}, reservations: %{}, audit: []}

  @doc "The conventional budget id for a node and UTC day (`\"<node_id>:<day>\"`)."
  @spec budget_id(String.t(), String.t()) :: String.t()
  def budget_id(node_id, day), do: "#{node_id}:#{day}"

  # ------------------------------------------------------------------
  # Transitions
  # ------------------------------------------------------------------

  @doc """
  Install a budget record. Required attrs: `:node_id`,
  `:day` (UTC, `YYYY-MM-DD`), `:at`. Optional: `:id`
  (default `budget_id/2`), `:coder_task_cap`,
  `:token_ceiling` (default posture). A duplicate id or
  a second budget for the same node and day is refused.
  """
  @spec install_budget(t(), map()) :: {:ok, ledger(), audit_record()} | {:error, atom()}
  def install_budget(state, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         {:ok, budget} <- build_budget(attrs),
         :ok <- refuse_duplicate_budget(ledger, budget) do
      record = audit_record(ledger, :budget_installed, attrs.at, budget, nil)

      ledger =
        ledger
        |> put_in([:budgets, budget.id], budget)
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def install_budget(_state, _attrs), do: {:error, :invalid_request}

  @doc """
  Raise an installed budget's token ceiling by a positive
  `:delta` — the only widening transition. Required attrs:
  `:budget_id`, `:delta` (positive integer), `:at` on the
  budget's own UTC day (a raise cannot fund another day).
  The `:ceiling_raised` audit record carries the delta in
  `:tokens`; restore requires ceiling == installed ceiling
  + sum of audited deltas. Coder cap, spent, and
  reservations are untouched. Authorization (whose word
  raised it) is the caller's audit record, beside this one.
  """
  @spec raise_token_ceiling(t(), map()) :: {:ok, ledger(), audit_record()} | {:error, atom()}
  def raise_token_ceiling(state, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         :ok <- valid_raise_attrs(attrs),
         {:ok, budget} <- fetch_budget(ledger, attrs.budget_id),
         :ok <- raise_same_day(budget, attrs.at) do
      budget = %{budget | token_ceiling: budget.token_ceiling + attrs.delta}
      record = audit_record(ledger, :ceiling_raised, attrs.at, budget, nil, tokens: attrs.delta)

      ledger =
        ledger
        |> put_in([:budgets, budget.id], budget)
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def raise_token_ceiling(_state, _attrs), do: {:error, :invalid_request}

  defp valid_raise_attrs(attrs) do
    if non_empty_string?(attrs[:budget_id]) and positive_integer?(attrs[:delta]) and
         valid_at?(attrs[:at]) do
      :ok
    else
      {:error, :invalid_request}
    end
  end

  defp raise_same_day(budget, at) do
    if utc_day(at) == budget.day, do: :ok, else: {:error, :budget_day_mismatch}
  end

  @doc """
  Raise an installed budget's coder-task cap by a positive
  `:delta` — the coder twin of `raise_token_ceiling/2`,
  bounded harder. Required attrs: `:budget_id`, `:delta`
  (positive integer), `:max` (hard max, 1..50 — the T4
  amendment bound, enforced here so no caller can widen
  past it), `:coder_tasks` (the refused request's coder
  count, 1), `:at` on the budget's own UTC day. The raise
  must be genuine: spent plus open reservations plus the
  refused request must exceed the current cap, exactly as
  a refusal record must be genuine — a raise for fitting
  work is `{:error, :not_refused}` and appends nothing.
  `cap + delta` past `:max` is refused, never clamped
  here (the caller computes `min(step, max - cap)`).
  The `:coder_cap_raised` audit record carries the delta
  in `:coder_tasks` and zero tokens; restore requires
  cap == installed cap + sum of audited coder deltas.
  Authorization (whose word raised it) is the caller's
  audit record, beside this one.
  """
  @spec raise_coder_cap(t(), map()) :: {:ok, ledger(), audit_record()} | {:error, atom()}
  def raise_coder_cap(state, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         :ok <- valid_coder_raise_attrs(attrs),
         {:ok, budget} <- fetch_budget(ledger, attrs.budget_id),
         :ok <- raise_same_day(budget, attrs.at),
         :ok <- coder_raise_within_max(budget, attrs),
         :ok <- coder_raise_genuine(ledger, budget, attrs) do
      budget = %{budget | coder_task_cap: budget.coder_task_cap + attrs.delta}

      record =
        audit_record(ledger, :coder_cap_raised, attrs.at, budget, nil,
          coder_tasks: attrs.delta,
          tokens: 0
        )

      ledger =
        ledger
        |> put_in([:budgets, budget.id], budget)
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def raise_coder_cap(_state, _attrs), do: {:error, :invalid_request}

  defp valid_coder_raise_attrs(attrs) do
    if non_empty_string?(attrs[:budget_id]) and positive_integer?(attrs[:delta]) and
         is_integer(attrs[:max]) and attrs.max in 1..50 and attrs[:coder_tasks] == 1 and
         valid_at?(attrs[:at]) do
      :ok
    else
      {:error, :invalid_request}
    end
  end

  defp coder_raise_within_max(budget, attrs) do
    if budget.coder_task_cap + attrs.delta <= attrs.max do
      :ok
    else
      {:error, :coder_cap_max_reached}
    end
  end

  defp coder_raise_genuine(ledger, budget, attrs) do
    open = open_reservations(ledger, budget.id)
    coder_used = budget.coder_tasks_spent + sum(open, :coder_tasks)

    if coder_used + attrs.coder_tasks > budget.coder_task_cap do
      :ok
    else
      {:error, :not_refused}
    end
  end

  @doc """
  Reserve against a budget: the admission transition.
  Required attrs: `:id`, `:budget_id`, `:kind`, `:path`
  (`:event` or `:backstop`), `:tokens` (positive),
  `:at`. The coder-task count is derived from `:kind`
  (coder is always 1, anything else 0). The same check
  `gate/2` runs decides here, so a reservation can
  never admit what the gate would refuse. A duplicate
  reservation id is refused, settled or not.

  A reserve refused by the token ceiling or the coder cap
  returns `{:error, reason, ledger, record, :appended |
  :duplicate}`: the refusal audit record (UNI-tx6s) is in
  `ledger` for the caller to persist and fleet-audit, and
  no budget was consumed. Other refusals stay
  `{:error, atom()}` and append nothing.
  """
  @spec reserve(t(), map()) ::
          {:ok, ledger(), audit_record()}
          | {:error, atom()}
          | {:error, atom(), ledger(), audit_record(), :appended | :duplicate}
  def reserve(state, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         {:ok, request} <- build_request(attrs),
         :ok <- refuse_duplicate_reservation(ledger, attrs),
         {:ok, budget} <- fetch_budget(ledger, request.budget_id),
         :ok <- check_gate_or_audit_refusal(ledger, budget, request) do
      reservation = %{
        id: attrs.id,
        budget_id: budget.id,
        kind: request.kind,
        path: request.path,
        coder_tasks: request.coder_tasks,
        tokens: request.tokens,
        metered_tokens: nil,
        status: :reserved
      }

      record =
        audit_record(ledger, :reserved, request.at, budget, reservation.id,
          coder_tasks: reservation.coder_tasks,
          tokens: reservation.tokens
        )

      ledger =
        ledger
        |> put_in([:reservations, reservation.id], reservation)
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _ledger, _record, _flag} = refusal -> refusal
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def reserve(_state, _attrs), do: {:error, :invalid_request}

  defp check_gate_or_audit_refusal(ledger, budget, request) do
    case check_gate(ledger, budget, request) do
      :ok ->
        :ok

      {:error, reason} when reason in @refusal_reasons ->
        {:ok, ledger, record, flag} = append_refusal(ledger, budget, request, reason)
        {:error, reason, ledger, record, flag}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Append the audited auto-stop record for a ceiling/coder-cap
  gate refusal (UNI-tx6s) — the admission-side companion to
  `reserve/2`'s internal refusal audit, for paths where the
  pure `gate/2` check is what stops the work. `attrs` is a
  gate request (`:budget_id`, `:kind`, `:path`, `:tokens`,
  `:at`); `reason` is `:token_ceiling_reached` or
  `:coder_cap_reached`. The refusal must be genuine: if the
  named ceiling/cap does not actually refuse this request,
  `{:error, :not_refused}` and nothing appends. An identical
  refusal with no intervening audit record for the budget
  returns the existing record with `:duplicate` and appends
  nothing (poll-spam guard). No budget is consumed either way.
  """
  @spec record_refusal(t(), map(), atom()) ::
          {:ok, ledger(), audit_record(), :appended | :duplicate} | {:error, atom()}
  def record_refusal(state, attrs, reason)
      when is_map(attrs) and reason in @refusal_reasons do
    with {:ok, ledger} <- known(state),
         {:ok, request} <- build_request(attrs),
         {:ok, budget} <- fetch_budget(ledger, request.budget_id),
         :ok <- refusal_applies(ledger, budget, request, reason) do
      append_refusal(ledger, budget, request, reason)
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def record_refusal(_state, _attrs, _reason), do: {:error, :invalid_request}

  defp refusal_applies(ledger, budget, request, reason) do
    open = open_reservations(ledger, budget.id)
    coder_used = budget.coder_tasks_spent + sum(open, :coder_tasks)
    tokens_used = budget.tokens_spent + sum(open, :tokens)

    applies =
      utc_day(request.at) == budget.day and
        case reason do
          :token_ceiling_reached -> tokens_used + request.tokens > budget.token_ceiling
          :coder_cap_reached -> coder_used + request.coder_tasks > budget.coder_task_cap
        end

    if applies, do: :ok, else: {:error, :not_refused}
  end

  defp append_refusal(ledger, budget, request, reason) do
    type =
      case reason do
        :token_ceiling_reached -> :token_ceiling_refused
        :coder_cap_reached -> :coder_cap_refused
      end

    last_for_budget =
      ledger.audit |> Enum.filter(&(&1.budget_id == budget.id)) |> List.last()

    if match?(
         %{type: ^type, tokens: tokens, coder_tasks: coder_tasks}
         when tokens == request.tokens and coder_tasks == request.coder_tasks,
         last_for_budget
       ) do
      {:ok, ledger, last_for_budget, :duplicate}
    else
      record =
        audit_record(ledger, type, request.at, budget, nil,
          coder_tasks: request.coder_tasks,
          tokens: request.tokens
        )

      {:ok, append_audit(ledger, record), record, :appended}
    end
  end

  @doc """
  Meter measured tokens against an open reservation
  (`:tokens` is a positive delta, `:at` required).
  Metering past the reserved tokens is refused — the
  reservation is the bound, and the caller stops the
  work rather than the ledger absorbing the overrun.
  """
  @spec meter(t(), String.t(), map()) :: {:ok, ledger(), audit_record()} | {:error, atom()}
  def meter(state, reservation_id, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         {:ok, reservation} <- fetch_open(ledger, reservation_id),
         {:ok, delta, at} <- meter_attrs(attrs),
         :ok <- within_reservation(reservation, delta) do
      budget = ledger.budgets[reservation.budget_id]
      metered = (reservation.metered_tokens || 0) + delta
      reservation = %{reservation | metered_tokens: metered, status: :metered}
      record = audit_record(ledger, :metered, at, budget, reservation.id, tokens: delta)

      ledger =
        ledger
        |> put_in([:reservations, reservation.id], reservation)
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def meter(_state, _reservation_id, _attrs), do: {:error, :invalid_request}

  @doc """
  Settle an open reservation (`:at` required). The coder
  count is charged in full — an accepted task consumed
  it — and tokens are charged as metered, or as the
  full reservation when nothing was metered: unmeasured
  spend is unknown spend, and unknown never settles at
  a discount.
  """
  @spec settle(t(), String.t(), map()) :: {:ok, ledger(), audit_record()} | {:error, atom()}
  def settle(state, reservation_id, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         {:ok, reservation} <- fetch_open(ledger, reservation_id),
         {:ok, at} <- fetch_at(attrs) do
      budget = ledger.budgets[reservation.budget_id]
      charged = reservation.metered_tokens || reservation.tokens

      budget = %{
        budget
        | coder_tasks_spent: budget.coder_tasks_spent + reservation.coder_tasks,
          tokens_spent: budget.tokens_spent + charged
      }

      record =
        audit_record(ledger, :settled, at, budget, reservation.id,
          coder_tasks: reservation.coder_tasks,
          tokens: charged
        )

      ledger =
        ledger
        |> put_in([:budgets, budget.id], budget)
        |> put_in([:reservations, reservation.id], %{reservation | status: :settled})
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def settle(_state, _reservation_id, _attrs), do: {:error, :invalid_request}

  @doc """
  Void a reservation whose task was never admitted
  (`:at` required; optional atom `:reason` is validated
  but the fleet audit, not this exact ledger shape,
  carries it). Only `:reserved` with no metering may
  void. Metered, settled, or already-voided work is
  refused: this never refunds accepted/performed work.
  The id remains used forever.
  """
  @spec void_unadmitted(t(), String.t(), map()) ::
          {:ok, ledger(), audit_record()} | {:error, atom()}
  def void_unadmitted(state, reservation_id, attrs) when is_map(attrs) do
    with {:ok, ledger} <- known(state),
         {:ok, reservation} <- fetch_unadmitted(ledger, reservation_id),
         {:ok, at} <- void_attrs(attrs) do
      budget = ledger.budgets[reservation.budget_id]

      record =
        audit_record(ledger, :voided, at, budget, reservation.id,
          coder_tasks: reservation.coder_tasks,
          tokens: reservation.tokens
        )

      ledger =
        ledger
        |> put_in([:reservations, reservation.id], %{reservation | status: :voided})
        |> append_audit(record)

      {:ok, ledger, record}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  def void_unadmitted(_state, _reservation_id, _attrs), do: {:error, :invalid_request}

  @doc "One reservation by id, or nil (unknown ledgers answer nil, never a fabricated record)."
  @spec reservation(t(), String.t()) :: reservation() | nil
  def reservation(state, reservation_id) do
    case known(state) do
      {:ok, ledger} -> ledger.reservations[reservation_id]
      {:error, _reason, _detail} -> nil
    end
  end

  # ------------------------------------------------------------------
  # The gate
  # ------------------------------------------------------------------

  @doc """
  The one budget gate, shared by the event and backstop
  paths. Request: `:budget_id`, `:kind`, `:path`,
  `:tokens` (positive), `:at`. Returns `{:ok, gate_state}`
  or `{:error, reason, gate_state}`, where `gate_state`
  carries the count, cap, and UTC reset boundary a
  disposition must record (§7.3) — or `known: false`
  when the balance is unknown, which never passes.
  """
  @spec gate(t(), map()) :: {:ok, map()} | {:error, atom(), map()}
  def gate(state, request) when is_map(request) do
    case known(state) do
      {:ok, ledger} -> gate_known(ledger, request, &build_request/1)
      {:error, reason, detail} -> {:error, reason, unknown_state(request, detail)}
    end
  end

  def gate(_state, _request), do: {:error, :invalid_request, %{known: false}}

  @doc """
  The Phase 2 category gate: may a category containing
  `kinds` admit work now? Request: `:budget_id`,
  `:kinds` (non-empty), `:path`, `:tokens` (positive),
  `:at`. A category containing `:coder` is gated as one
  coder task plus the tokens, derived here — no caller
  field can zero the coder count — so it cannot pass on
  an unknown balance, at the daily coder cap, or past
  the token ceiling.
  """
  @spec category_gate(t(), map()) :: {:ok, map()} | {:error, atom(), map()}
  def category_gate(state, request) when is_map(request) do
    case known(state) do
      {:ok, ledger} -> gate_known(ledger, request, &build_category_request/1)
      {:error, reason, detail} -> {:error, reason, unknown_state(request, detail)}
    end
  end

  def category_gate(_state, _request), do: {:error, :invalid_request, %{known: false}}

  @doc "Whether the gate passes the request. Unknown and invalid states are never spendable."
  @spec spendable?(t(), map()) :: boolean()
  def spendable?(state, request), do: match?({:ok, _gate_state}, gate(state, request))

  @doc """
  The balance of one budget: caps, spent, reserved by
  open reservations, and remaining. `{:error, _}` for an
  unknown ledger or an unknown budget — never zeros.
  """
  @spec balance(t(), String.t()) :: {:ok, map()} | {:error, atom()}
  def balance(state, budget_id) do
    with {:ok, ledger} <- known(state),
         {:ok, budget} <- fetch_budget(ledger, budget_id) do
      {:ok, gate_state(ledger, budget, nil)}
    else
      {:error, reason, _detail} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp gate_known(ledger, request, build) do
    with {:ok, built} <- build.(request),
         {:ok, budget} <- fetch_budget(ledger, built.budget_id) do
      case check_gate(ledger, budget, built) do
        :ok -> {:ok, gate_state(ledger, budget, built.path)}
        {:error, reason} -> {:error, reason, gate_state(ledger, budget, built.path)}
      end
    else
      {:error, reason} -> {:error, reason, %{known: true, budget_id: request[:budget_id]}}
    end
  end

  # The shared check: same UTC day, coder cap, token
  # ceiling — spent plus open reservations plus this
  # request, both paths combined because reservations
  # carry their path but the sums ignore it.
  defp check_gate(ledger, budget, request) do
    open = open_reservations(ledger, budget.id)
    coder_used = budget.coder_tasks_spent + sum(open, :coder_tasks)
    tokens_used = budget.tokens_spent + sum(open, :tokens)

    cond do
      utc_day(request.at) != budget.day -> {:error, :budget_day_mismatch}
      coder_used + request.coder_tasks > budget.coder_task_cap -> {:error, :coder_cap_reached}
      tokens_used + request.tokens > budget.token_ceiling -> {:error, :token_ceiling_reached}
      true -> :ok
    end
  end

  defp gate_state(ledger, budget, path) do
    open = open_reservations(ledger, budget.id)
    coder_reserved = sum(open, :coder_tasks)
    tokens_reserved = sum(open, :tokens)

    %{
      known: true,
      budget_id: budget.id,
      node_id: budget.node_id,
      day: budget.day,
      path: path,
      coder_task_cap: budget.coder_task_cap,
      coder_tasks_spent: budget.coder_tasks_spent,
      coder_tasks_reserved: coder_reserved,
      coder_tasks_remaining: budget.coder_task_cap - budget.coder_tasks_spent - coder_reserved,
      token_ceiling: budget.token_ceiling,
      tokens_spent: budget.tokens_spent,
      tokens_reserved: tokens_reserved,
      tokens_remaining: budget.token_ceiling - budget.tokens_spent - tokens_reserved
    }
  end

  defp unknown_state(request, detail) do
    %{known: false, budget_id: request[:budget_id], detail: detail}
  end

  # ------------------------------------------------------------------
  # Persistence (the beliefs seam, exact-or-refused)
  # ------------------------------------------------------------------

  @doc """
  Restore the node's ledger from its `"accounting:ledger"`
  belief. A missing belief, a dark store, or a value that
  fails `validate/1` restores as `{:unknown, reason}` —
  unspendable, never a zeroed ledger. Options pass
  through to the beliefs seam (`:server`).
  """
  @spec restore(Config.t(), keyword()) :: t()
  def restore(%Config{} = config, opts \\ []) do
    case Beliefs.read(config, @belief_key, opts) do
      {:ok, value} ->
        case validate(value) do
          {:ok, ledger} -> ledger
          :error -> {:unknown, :corrupted_ledger}
        end

      {:error, reason} ->
        {:unknown, reason}
    end
  end

  @doc """
  Persist a known ledger as the node's belief. An unknown
  or invalid state is refused outright, so a corrupted
  store can never be overwritten with a fabricated one
  through this seam.
  """
  @spec persist(Config.t(), t(), keyword()) :: :ok | {:error, term()}
  def persist(%Config{} = config, state, opts \\ []) do
    case known(state) do
      {:ok, ledger} -> Beliefs.put(config, @belief_key, ledger, opts)
      {:error, reason, _detail} -> {:error, reason}
    end
  end

  @doc """
  The restore discipline, pure: `{:ok, ledger}` only for
  the exact shape — exact key sets everywhere, budgets
  unique per node and day, reservations referencing real
  budgets with kind-derived coder counts, spent amounts
  equal to the settled reservations, open reservations
  inside the ceilings, and a contiguous audit trail
  accounting for every budget and reservation. `:error`
  for anything else.
  """
  @spec validate(term()) :: {:ok, ledger()} | :error
  def validate(value) when is_map(value) do
    if valid_ledger?(value), do: {:ok, value}, else: :error
  end

  def validate(_value), do: :error

  defp valid_ledger?(ledger) do
    exact_keys?(ledger, @ledger_keys) and ledger.version == @version and
      is_map(ledger.budgets) and is_map(ledger.reservations) and is_list(ledger.audit) and
      valid_contents?(ledger)
  end

  defp valid_contents?(ledger) do
    Enum.all?(ledger.budgets, &valid_budget?/1) and unique_node_days?(ledger) and
      Enum.all?(ledger.reservations, &valid_reservation?(&1, ledger)) and
      valid_audit?(ledger) and
      Enum.all?(ledger.budgets, fn {_id, budget} -> budget_consistent?(ledger, budget) end) and
      audit_consistent?(ledger)
  end

  defp valid_budget?({id, budget}) when is_binary(id) and is_map(budget) do
    exact_keys?(budget, @budget_keys) and valid_budget_fields?(id, budget)
  end

  defp valid_budget?(_other), do: false

  defp valid_budget_fields?(id, budget) do
    Enum.all?([
      budget.id == id,
      non_empty_string?(budget.node_id),
      valid_day?(budget.day),
      positive_integer?(budget.coder_task_cap),
      positive_integer?(budget.token_ceiling),
      non_negative_integer?(budget.coder_tasks_spent),
      non_negative_integer?(budget.tokens_spent),
      budget.coder_tasks_spent <= budget.coder_task_cap,
      budget.tokens_spent <= budget.token_ceiling
    ])
  end

  defp unique_node_days?(ledger) do
    pairs = Enum.map(ledger.budgets, fn {_id, b} -> {b.node_id, b.day} end)
    length(Enum.uniq(pairs)) == length(pairs)
  end

  defp valid_reservation?({id, reservation}, ledger) when is_binary(id) and is_map(reservation) do
    exact_keys?(reservation, @reservation_keys) and
      valid_reservation_fields?(id, reservation, ledger)
  end

  defp valid_reservation?(_other, _ledger), do: false

  defp valid_reservation_fields?(id, reservation, ledger) do
    Enum.all?([
      reservation.id == id,
      Map.has_key?(ledger.budgets, reservation.budget_id),
      reservation.kind in @kinds,
      reservation.path in @paths,
      reservation.status in @statuses,
      reservation.coder_tasks == coder_tasks(reservation.kind),
      positive_integer?(reservation.tokens),
      valid_metering?(reservation)
    ])
  end

  defp valid_metering?(%{status: :reserved, metered_tokens: nil}), do: true

  defp valid_metering?(%{status: :metered} = reservation) do
    positive_integer?(reservation.metered_tokens) and
      reservation.metered_tokens <= reservation.tokens
  end

  defp valid_metering?(%{status: :settled, metered_tokens: nil}), do: true
  defp valid_metering?(%{status: :voided, metered_tokens: nil}), do: true

  defp valid_metering?(%{status: :settled} = reservation) do
    positive_integer?(reservation.metered_tokens) and
      reservation.metered_tokens <= reservation.tokens
  end

  defp valid_metering?(_other), do: false

  defp valid_audit?(ledger) do
    ledger.audit
    |> Enum.with_index(1)
    |> Enum.all?(fn {record, seq} -> valid_audit_record?(record, seq, ledger) end)
  end

  defp valid_audit_record?(record, seq, ledger) when is_map(record) do
    exact_keys?(record, @audit_keys) and valid_audit_fields?(record, seq, ledger)
  end

  defp valid_audit_record?(_record, _seq, _ledger), do: false

  defp valid_audit_fields?(record, seq, ledger) do
    Enum.all?([
      record.seq == seq,
      record.type in @audit_types,
      valid_at?(record.at),
      Map.has_key?(ledger.budgets, record.budget_id),
      valid_audit_reference?(record, ledger),
      non_negative_integer?(record.coder_tasks),
      non_negative_integer?(record.tokens),
      valid_refusal_amounts?(record)
    ])
  end

  # A refusal record carries the refused request's amounts:
  # positive tokens, at most one coder task. Anything else
  # is a fabricated record and the ledger is unknown.
  defp valid_refusal_amounts?(%{type: type} = record)
       when type in [:token_ceiling_refused, :coder_cap_refused] do
    positive_integer?(record.tokens) and record.coder_tasks in [0, 1]
  end

  defp valid_refusal_amounts?(_record), do: true

  defp valid_audit_reference?(%{type: type, reservation_id: nil}, _ledger)
       when type in [
              :budget_installed,
              :ceiling_raised,
              :coder_cap_raised,
              :token_ceiling_refused,
              :coder_cap_refused
            ],
       do: true

  defp valid_audit_reference?(%{type: type}, _ledger)
       when type in [
              :budget_installed,
              :ceiling_raised,
              :coder_cap_raised,
              :token_ceiling_refused,
              :coder_cap_refused
            ],
       do: false

  defp valid_audit_reference?(record, ledger) do
    case ledger.reservations[record.reservation_id] do
      %{budget_id: budget_id} -> budget_id == record.budget_id
      _other -> false
    end
  end

  # Spent is not a counter to trust: it must equal the
  # settled reservations exactly, and open reservations
  # must still fit inside both ceilings.
  defp budget_consistent?(ledger, budget) do
    settled = reservations_for(ledger, budget.id, &(&1.status == :settled))
    open = open_reservations(ledger, budget.id)

    Enum.all?([
      budget.coder_tasks_spent == sum(settled, :coder_tasks),
      budget.tokens_spent == Enum.sum(Enum.map(settled, &charged_tokens/1)),
      budget.coder_tasks_spent + sum(open, :coder_tasks) <= budget.coder_task_cap,
      budget.tokens_spent + sum(open, :tokens) <= budget.token_ceiling
    ])
  end

  defp audit_consistent?(ledger) do
    Enum.all?(ledger.budgets, fn {_id, b} -> installed_once?(ledger, b) end) and
      Enum.all?(ledger.reservations, fn {_id, r} -> reservation_audited?(ledger, r) end)
  end

  # Ceiling and coder cap are derived, never trusted:
  # installed value plus every audited raise delta must
  # equal it exactly. A token raise carries a positive
  # token delta and no coder tasks; a coder raise carries
  # a positive coder delta and no tokens, and the derived
  # cap may never exceed the T4 hard max of 50 when any
  # coder raise exists (an installed cap above 50 with no
  # raises is the pre-amendment shape and restores as
  # before — widening, not installing, is what is bounded).
  defp installed_once?(ledger, budget) do
    raises =
      Enum.filter(ledger.audit, &(&1.type == :ceiling_raised and &1.budget_id == budget.id))

    coder_raises =
      Enum.filter(ledger.audit, &(&1.type == :coder_cap_raised and &1.budget_id == budget.id))

    case Enum.filter(ledger.audit, &(&1.type == :budget_installed and &1.budget_id == budget.id)) do
      [record] ->
        Enum.all?(raises, &(&1.coder_tasks == 0 and positive_integer?(&1.tokens))) and
          record.tokens + sum(raises, :tokens) == budget.token_ceiling and
          Enum.all?(coder_raises, &(&1.tokens == 0 and positive_integer?(&1.coder_tasks))) and
          record.coder_tasks + sum(coder_raises, :coder_tasks) == budget.coder_task_cap and
          (coder_raises == [] or budget.coder_task_cap <= 50)

      _other ->
        false
    end
  end

  defp reservation_audited?(ledger, reservation) do
    records = Enum.filter(ledger.audit, &(&1.reservation_id == reservation.id))

    reserved_once?(records, reservation) and metered_exactly?(records, reservation) and
      settled_exactly?(records, reservation) and voided_exactly?(records, reservation)
  end

  defp reserved_once?(records, reservation) do
    case Enum.filter(records, &(&1.type == :reserved)) do
      [record] ->
        record.coder_tasks == reservation.coder_tasks and record.tokens == reservation.tokens

      _other ->
        false
    end
  end

  defp metered_exactly?(records, reservation) do
    meters = Enum.filter(records, &(&1.type == :metered))

    case reservation.metered_tokens do
      nil -> meters == []
      metered -> meters != [] and sum(meters, :tokens) == metered
    end
  end

  defp settled_exactly?(records, reservation) do
    case {reservation.status, Enum.filter(records, &(&1.type == :settled))} do
      {:settled, [record]} ->
        record.coder_tasks == reservation.coder_tasks and
          record.tokens == charged_tokens(reservation)

      {status, []} when status != :settled ->
        true

      _other ->
        false
    end
  end

  defp voided_exactly?(records, reservation) do
    case {reservation.status, Enum.filter(records, &(&1.type == :voided))} do
      {:voided, [record]} ->
        record.coder_tasks == reservation.coder_tasks and record.tokens == reservation.tokens

      {status, []} when status != :voided ->
        true

      _other ->
        false
    end
  end

  # ------------------------------------------------------------------
  # Request building and internals
  # ------------------------------------------------------------------

  defp known({:unknown, reason}), do: {:error, :unknown_balance, reason}

  defp known(state) do
    case validate(state) do
      {:ok, ledger} -> {:ok, ledger}
      :error -> {:error, :unknown_balance, :invalid_ledger}
    end
  end

  defp build_budget(attrs) do
    budget = %{
      id: attrs[:id] || budget_id(to_string(attrs[:node_id]), to_string(attrs[:day])),
      node_id: attrs[:node_id],
      day: attrs[:day],
      coder_task_cap: Map.get(attrs, :coder_task_cap, @default_coder_task_cap),
      token_ceiling: Map.get(attrs, :token_ceiling, @default_token_ceiling),
      coder_tasks_spent: 0,
      tokens_spent: 0
    }

    if valid_at?(attrs[:at]) and valid_budget?({budget.id, budget}) do
      {:ok, budget}
    else
      {:error, :invalid_request}
    end
  end

  defp refuse_duplicate_budget(ledger, budget) do
    cond do
      Map.has_key?(ledger.budgets, budget.id) ->
        {:error, :duplicate_budget}

      Enum.any?(ledger.budgets, fn {_id, b} ->
        b.node_id == budget.node_id and b.day == budget.day
      end) ->
        {:error, :duplicate_budget}

      true ->
        :ok
    end
  end

  defp refuse_duplicate_reservation(ledger, attrs) do
    cond do
      not non_empty_string?(attrs[:id]) -> {:error, :invalid_request}
      Map.has_key?(ledger.reservations, attrs.id) -> {:error, :duplicate_reservation}
      true -> :ok
    end
  end

  defp build_request(attrs) do
    request = %{
      budget_id: attrs[:budget_id],
      kind: attrs[:kind],
      path: attrs[:path],
      tokens: attrs[:tokens],
      at: attrs[:at],
      coder_tasks: coder_tasks(attrs[:kind])
    }

    if valid_request?(request) and request.kind in @kinds do
      {:ok, request}
    else
      {:error, :invalid_request}
    end
  end

  defp build_category_request(attrs) do
    kinds = attrs[:kinds]

    if is_list(kinds) and kinds != [] and Enum.all?(kinds, &(&1 in @kinds)) do
      kind = if :coder in kinds, do: :coder, else: hd(kinds)
      build_request(Map.put(attrs, :kind, kind))
    else
      {:error, :invalid_request}
    end
  end

  defp valid_request?(request) do
    Enum.all?([
      non_empty_string?(request.budget_id),
      request.path in @paths,
      positive_integer?(request.tokens),
      valid_at?(request.at)
    ])
  end

  # The coder count lives here and nowhere else: no
  # caller field can present coder work as zero tasks.
  defp coder_tasks(:coder), do: 1
  defp coder_tasks(_kind), do: 0

  defp fetch_budget(ledger, budget_id) do
    case ledger.budgets[budget_id] do
      nil -> {:error, :unknown_budget}
      budget -> {:ok, budget}
    end
  end

  defp fetch_open(ledger, reservation_id) do
    case ledger.reservations[reservation_id] do
      nil -> {:error, :unknown_reservation}
      %{status: :settled} -> {:error, :already_settled}
      %{status: :voided} -> {:error, :voided_reservation}
      reservation -> {:ok, reservation}
    end
  end

  defp fetch_unadmitted(ledger, reservation_id) do
    case ledger.reservations[reservation_id] do
      nil -> {:error, :unknown_reservation}
      %{status: :reserved, metered_tokens: nil} = reservation -> {:ok, reservation}
      _other -> {:error, :not_unadmitted}
    end
  end

  defp void_attrs(attrs) do
    if valid_at?(attrs[:at]) and (is_nil(attrs[:reason]) or is_atom(attrs[:reason])) do
      {:ok, attrs.at}
    else
      {:error, :invalid_request}
    end
  end

  defp meter_attrs(attrs) do
    if positive_integer?(attrs[:tokens]) and valid_at?(attrs[:at]) do
      {:ok, attrs.tokens, attrs.at}
    else
      {:error, :invalid_request}
    end
  end

  defp fetch_at(attrs) do
    if valid_at?(attrs[:at]), do: {:ok, attrs.at}, else: {:error, :invalid_request}
  end

  defp within_reservation(reservation, delta) do
    if (reservation.metered_tokens || 0) + delta <= reservation.tokens do
      :ok
    else
      {:error, :exceeds_reservation}
    end
  end

  defp audit_record(ledger, type, at, budget, reservation_id, amounts \\ []) do
    %{
      seq: length(ledger.audit) + 1,
      type: type,
      at: at,
      budget_id: budget.id,
      reservation_id: reservation_id,
      coder_tasks: Keyword.get(amounts, :coder_tasks, default_coder(type, budget)),
      tokens: Keyword.get(amounts, :tokens, default_tokens(type, budget))
    }
  end

  defp default_coder(:budget_installed, budget), do: budget.coder_task_cap
  defp default_coder(_type, _budget), do: 0

  defp default_tokens(:budget_installed, budget), do: budget.token_ceiling
  defp default_tokens(_type, _budget), do: 0

  defp append_audit(ledger, record), do: %{ledger | audit: ledger.audit ++ [record]}

  defp reservations_for(ledger, budget_id, filter) do
    ledger.reservations
    |> Map.values()
    |> Enum.filter(&(&1.budget_id == budget_id and filter.(&1)))
  end

  defp open_reservations(ledger, budget_id) do
    reservations_for(ledger, budget_id, &(&1.status in [:reserved, :metered]))
  end

  defp charged_tokens(reservation), do: reservation.metered_tokens || reservation.tokens

  defp sum(records, field), do: Enum.sum(Enum.map(records, &Map.fetch!(&1, field)))

  defp exact_keys?(map, keys), do: map |> Map.keys() |> Enum.sort() == keys

  defp non_empty_string?(value), do: is_binary(value) and value != ""

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp non_negative_integer?(value), do: is_integer(value) and value >= 0

  defp valid_day?(day) when is_binary(day), do: match?({:ok, _date}, Date.from_iso8601(day))
  defp valid_day?(_day), do: false

  defp valid_at?(at) when is_binary(at) do
    match?({:ok, _datetime, _offset}, DateTime.from_iso8601(at))
  end

  defp valid_at?(_at), do: false

  defp utc_day(at) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(at)
    datetime |> DateTime.to_date() |> Date.to_iso8601()
  end
end
