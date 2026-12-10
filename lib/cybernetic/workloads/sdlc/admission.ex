defmodule Cybernetic.Workloads.SDLC.Admission do
  @moduledoc """
  Default-off admission wiring (seam map 2026-12-10): the
  one seam between intake/SDLC call sites, daily accounting,
  and the trust loop.

  Nothing here runs unless `:admission` is explicitly
  enabled (code and config default `false`). Event admission
  needs three locks: admission enabled, the final Category
  configured `auto`, and the trust loop enabled with kernel
  and ledger clients supplied. Missing any lock keeps
  today's clamped `would_accept`. No boot auto-registration:
  a real HTTP kernel agent is registered idempotently only
  inside an explicitly enabled trust run. Clients are
  config/DI-supplied (`:admission` app env merged with
  `config.target[:admission]`); production clients are
  constructed only by `Cybernetic.Trust.ProductionConfig`
  from explicitly enabled deployment environment, and are
  absent by default.

  Accounting is coder-only in v1. The default LLM path drops
  provider usage (`DefaultLLM` returns text only), so a coder
  reservation is the mandate cap (2,000,000 tokens) and an
  unmetered settlement charges it in full, stamped
  `token_basis: "mandate_cap_unmetered"`, `actual_tokens: nil`.
  Plainly: 10,000,000 / 2,000,000 = an effective 5 unmetered
  coder tasks per node per UTC day, the 10-task cap cannot
  bind first, and the 10M ceiling is enforced on worst-case
  reservations, not actuals. The mandate cap is itself a
  construction bound the executor does not enforce
  cumulatively. Complete measured usage
  (`usage: %{tokens: pos_integer, complete: true}` on an
  artifact; nothing live produces it today) meters first;
  partial usage never meters.

  Order on the event coder path: consistency gate, budget
  check, credential, kernel verify, then -- inside the
  60-second credential's `perform`, which is admission only,
  never worker execution -- stop recheck, reserve (re-checking
  budget under the per-node lock), ChildS3 valve, kernel
  audit. A valve denial voids the never-started reservation;
  accepted work is never refunded. A kernel-audit (or digest)
  failure after perform is `accepted`, never a retryable
  `unavailable`.

  Daily budgets: first initialization is an explicit act
  (`initialize/2`, or a node named in `:initialize_nodes` at
  Fleet boot -- remove the name after that boot); restore
  never fabricates. On a known ledger the first check/reserve
  of a UTC day installs that day (configured caps apply at
  install only). Unknown/corrupt is unspendable. Every
  transition restores fresh under a per-node lock and
  persists before returning; the lock is never held across
  trust HTTP, ChildS3, or worker execution. Orphaned open
  reservations (run death) stay open and block their day;
  there is no auto-settlement.

  Limits, stated: the backstop gets accounting only, no trust
  loop, preserving its existing autonomy -- a consistency-
  blocked event item can still be offered there. Each trust
  run registers a fresh claim (the ledger seam has no
  find-by-trigger), so consistency proves the claim as
  presented, not the item's history. Promotion stays
  human-only; nothing auto-merges or opens a PR.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Trust.{Config, Event, Evidence, Intent, Loop}
  alias Cybernetic.Trust.Kernel.HTTP, as: KernelHTTP
  alias Cybernetic.VSM.Node.{Accounting, Mandate}
  alias Cybernetic.VSM.Node.Config, as: NodeConfig
  alias Cybernetic.Workloads.SDLC.{Intake, SeenSet}

  @type settings :: map()
  @type outcome :: {:admitted, map()} | {:not_admitted, map()}

  @doc """
  Resolve settings for a node: `:disabled` unless `enabled`
  is exactly true in `:admission` app env merged with
  `config.target[:admission]` overrides.
  """
  @spec settings(NodeConfig.t()) :: :disabled | {:ok, settings()}
  def settings(%NodeConfig{} = config) do
    merged =
      Keyword.merge(
        Application.get_env(:cybernetic, :admission, []),
        overrides(config)
      )

    if Keyword.get(merged, :enabled) == true do
      {:ok, build_settings(config, merged)}
    else
      :disabled
    end
  end

  defp overrides(config) do
    case Map.get(config.target, :admission) do
      nil -> []
      %{} = map -> Map.to_list(map)
      list when is_list(list) -> list
    end
  end

  defp build_settings(config, merged) do
    %{
      clock: Keyword.get(merged, :clock, &DateTime.utc_now/0),
      coder_task_cap: Keyword.get(merged, :coder_task_cap),
      token_ceiling: Keyword.get(merged, :token_ceiling),
      belief_opts: Keyword.get(merged, :belief_opts, Map.get(config.target, :belief_opts, [])),
      owner: Keyword.get(merged, :owner, "jmanhype"),
      agent_id: Keyword.get(merged, :agent_id, "vaos-fleet"),
      kernel: Keyword.get(merged, :kernel),
      ledger: Keyword.get(merged, :ledger),
      initialize_nodes: Keyword.get(merged, :initialize_nodes, []),
      attacks_for: Keyword.get(merged, :attacks_for),
      stop_fun: Keyword.get(merged, :stop_fun, &Intake.stopped?/0)
    }
  end

  @doc "One clock read for an admission decision."
  @spec now(settings()) :: DateTime.t()
  def now(settings), do: settings.clock.()

  @doc "Whether a standing global stop is recorded (fresh read)."
  @spec stopped?(settings()) :: boolean()
  def stopped?(settings), do: settings.stop_fun.()

  @doc """
  The event road's trust locks: trust loop enabled and both
  clients supplied as `{module, client}` tuples.
  """
  @spec event_ready?(settings()) :: boolean()
  def event_ready?(settings) do
    Config.enabled?() and transport?(settings.kernel) and transport?(settings.ledger)
  end

  defp transport?({module, _client}) when is_atom(module), do: true
  defp transport?(_other), do: false

  @doc """
  Explicit first initialization for a node: installs today's
  budget on a new ledger and persists. A known ledger is a
  recorded no-op; a corrupt/dark store is refused, never
  overwritten. Only a missing belief may initialize.
  """
  @spec initialize(NodeConfig.t(), settings()) :: :ok | {:ok, :already_known} | {:error, term()}
  def initialize(config, settings) do
    locked(config, fn -> initialize_locked(config, settings, now(settings)) end)
  end

  defp initialize_locked(config, settings, now) do
    case Accounting.restore(config, settings.belief_opts) do
      {:unknown, :not_found} -> install_first(config, settings, now)
      {:unknown, reason} -> {:error, {:unknown_balance, reason}}
      _ledger -> {:ok, :already_known}
    end
  end

  defp install_first(config, settings, now) do
    with {:ok, ledger, record} <-
           Accounting.install_budget(Accounting.new(), budget_attrs(config, settings, now)),
         :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
      Log.record(:s1_accounting_initialized, %{
        node_id: config.node_id,
        accounting: record
      })

      :ok
    end
  end

  @doc """
  Check-only coder budget gate (consumes nothing; may install
  a new UTC day's budget on a known ledger). This is the
  trust loop's `budget_gate`, so exhaustion blocks before a
  credential is requested.
  """
  @spec check_coder(NodeConfig.t(), Mandate.t(), atom(), settings(), DateTime.t()) ::
          {:ok, map()} | {:error, atom(), map()}
  def check_coder(config, mandate, path, settings, now) do
    case tokens(mandate) do
      {:ok, tokens} ->
        locked(config, fn -> check_locked(config, path, tokens, settings, now) end)

      :error ->
        {:error, :invalid_mandate_budget, unknown_gate(config, now)}
    end
  end

  defp check_locked(config, path, tokens, settings, now) do
    case ledger_for_today(config, settings, now) do
      {:ok, ledger} -> Accounting.gate(ledger, request(config, path, tokens, now))
      {:error, reason, gate_state} -> {:error, reason, gate_state}
    end
  end

  @doc """
  Reserve the mandate cap for a coder task. Re-runs the gate
  under the lock; persistence must succeed or the reservation
  does not exist. A voided backstop id is suffixed; a live or
  settled duplicate stays a refusal.
  """
  @spec reserve_coder(
          NodeConfig.t(),
          Mandate.t(),
          atom(),
          String.t(),
          settings(),
          DateTime.t()
        ) :: {:ok, map()} | {:error, atom(), map()}
  def reserve_coder(config, mandate, path, reservation_id, settings, now) do
    case tokens(mandate) do
      {:ok, tokens} ->
        locked(config, fn ->
          reserve_locked(config, path, reservation_id, tokens, settings, now)
        end)

      :error ->
        {:error, :invalid_mandate_budget, unknown_gate(config, now)}
    end
  end

  defp reserve_locked(config, path, base_id, tokens, settings, now) do
    case ledger_for_today(config, settings, now) do
      {:ok, ledger} ->
        case usable_id(ledger, base_id, path) do
          {:ok, id} -> do_reserve(config, ledger, path, id, tokens, settings, now)
          {:error, reason} -> {:error, reason, gate_or_unknown(ledger, config, path, tokens, now)}
        end

      {:error, reason, gate_state} ->
        {:error, reason, gate_state}
    end
  end

  defp do_reserve(config, ledger, path, id, tokens, settings, now) do
    attrs = Map.put(request(config, path, tokens, now), :id, id)

    case Accounting.reserve(ledger, attrs) do
      {:ok, ledger, record} -> persist_reservation(config, ledger, record, path, settings, now)
      {:error, reason} -> {:error, reason, gate_or_unknown(ledger, config, path, tokens, now)}
    end
  end

  defp persist_reservation(config, ledger, record, path, settings, now) do
    case Accounting.persist(config, ledger, settings.belief_opts) do
      :ok ->
        Log.record(:s1_accounting_reserved, %{
          node_id: config.node_id,
          reservation_id: record.reservation_id,
          path: path,
          reserved_tokens: record.tokens,
          actual_tokens: nil,
          token_basis: "mandate_cap_unmetered",
          ceiling_basis: "worst_case_reservations_not_actuals",
          accounting: record
        })

        {:ok, balance} = Accounting.balance(ledger, record.budget_id)

        {:ok,
         %{
           reservation_id: record.reservation_id,
           reserved_tokens: record.tokens,
           gate_state: %{balance | path: path},
           accounting: record
         }}

      {:error, reason} ->
        {:error, :accounting_persist_failed,
         Map.put(unknown_gate(config, now), :detail, inspect(reason))}
    end
  end

  defp usable_id(ledger, id, :backstop), do: usable_id(ledger, id, id, 1)
  defp usable_id(_ledger, id, _path), do: {:ok, id}

  defp usable_id(ledger, base, candidate, n) do
    case Accounting.reservation(ledger, candidate) do
      nil -> {:ok, candidate}
      %{status: :voided} -> usable_id(ledger, base, "#{base}-#{n + 1}", n + 1)
      _live_or_settled -> {:error, :duplicate_reservation}
    end
  end

  @doc "Void a never-started reservation after a valve denial; recorded either way."
  @spec void_unadmitted(NodeConfig.t(), String.t(), term(), settings(), DateTime.t()) ::
          :ok | {:error, term()}
  def void_unadmitted(config, reservation_id, reason, settings, now) do
    locked(config, fn ->
      ledger = Accounting.restore(config, settings.belief_opts)
      attrs = %{at: DateTime.to_iso8601(now), reason: :valve_denied}

      with {:ok, ledger, record} <- Accounting.void_unadmitted(ledger, reservation_id, attrs),
           :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
        Log.record(:s1_accounting_voided, %{
          node_id: config.node_id,
          reservation_id: reservation_id,
          denial: inspect(reason),
          accounting: record
        })

        :ok
      else
        {:error, error} ->
          Log.record(:s1_accounting_void_failed, %{
            node_id: config.node_id,
            reservation_id: reservation_id,
            denial: inspect(reason),
            error: inspect(error)
          })

          {:error, error}
      end
    end)
  end

  @doc """
  Settle at worker completion. Complete measured usage meters
  first (a meter refusal is recorded and falls back to the
  full unmetered charge); anything else settles unmetered.
  Never raises into a dying worker.
  """
  @spec settle_completion(NodeConfig.t(), String.t(), term(), settings()) ::
          :ok | {:error, term()}
  def settle_completion(config, reservation_id, result, settings) do
    locked(config, fn -> settle_locked(config, reservation_id, result, settings) end)
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp settle_locked(config, reservation_id, result, settings) do
    now = now(settings)
    ledger = Accounting.restore(config, settings.belief_opts)
    reservation = Accounting.reservation(ledger, reservation_id)
    {ledger, basis, actual, partial} = maybe_meter(config, ledger, reservation_id, result, now)

    with %{} <- reservation || {:error, :unknown_reservation},
         {:ok, ledger, record} <-
           Accounting.settle(ledger, reservation_id, %{at: DateTime.to_iso8601(now)}),
         :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
      Log.record(:s1_accounting_settled, %{
        node_id: config.node_id,
        reservation_id: reservation_id,
        path: reservation.path,
        kind: reservation.kind,
        token_basis: basis,
        reserved_tokens: reservation.tokens,
        charged_tokens: record.tokens,
        actual_tokens: actual,
        partial_tokens: partial,
        ceiling_basis: "worst_case_reservations_not_actuals",
        accounting: record
      })

      :ok
    else
      {:error, error} -> settle_failed(config, reservation_id, error)
    end
  end

  defp settle_failed(config, reservation_id, error) do
    Log.record(:s1_accounting_settle_failed, %{
      node_id: config.node_id,
      reservation_id: reservation_id,
      error: inspect(error)
    })

    {:error, error}
  end

  defp maybe_meter(config, ledger, reservation_id, result, now) do
    case usage(result) do
      {:complete, tokens} -> meter_complete(config, ledger, reservation_id, tokens, now)
      {:partial, tokens} -> {ledger, "mandate_cap_unmetered", nil, tokens}
      :unmetered -> {ledger, "mandate_cap_unmetered", nil, nil}
    end
  end

  defp meter_complete(config, ledger, reservation_id, tokens, now) do
    attrs = %{tokens: tokens, at: DateTime.to_iso8601(now)}

    case Accounting.meter(ledger, reservation_id, attrs) do
      {:ok, ledger, _record} ->
        {ledger, "complete_metered", tokens, nil}

      {:error, reason} ->
        Log.record(:s1_accounting_meter_refused, %{
          node_id: config.node_id,
          reservation_id: reservation_id,
          reported_tokens: tokens,
          error: inspect(reason)
        })

        {ledger, "mandate_cap_unmetered", nil, tokens}
    end
  end

  defp usage({:ok, %{usage: %{tokens: tokens, complete: true}}})
       when is_integer(tokens) and tokens > 0,
       do: {:complete, tokens}

  defp usage({:ok, %{usage: %{tokens: tokens}}}) when is_integer(tokens) and tokens > 0,
    do: {:partial, tokens}

  defp usage(_result), do: :unmetered

  # ------------------------------------------------------------------
  # The trust event

  @doc """
  Run one assessed event through the trust loop with the
  caller's admission-only `perform`. Total: transport raises
  and exits return as data, and a perform that admitted is
  `{:admitted, _}` whatever the loop said afterwards.
  """
  @spec run_trust_event(map(), settings(), function()) :: outcome()
  def run_trust_event(request, settings, perform) do
    {:ok, cell} = Agent.start_link(fn -> nil end)

    outcome =
      with :ok <- register_agent(settings),
           {:ok, event} <- build_event(request, settings) do
        request
        |> run_loop(settings, event, tracked(perform, cell))
        |> map_outcome(Agent.get(cell, & &1))
      else
        {:error, reason} -> not_admitted("unavailable", inspect(reason))
      end

    Agent.stop(cell)
    outcome
  end

  defp tracked(perform, cell) do
    fn credential, context -> track(perform.(credential, context), cell) end
  end

  defp track({:ok, ref} = ok, cell) do
    Agent.update(cell, fn _ -> ref end)
    ok
  end

  defp track(other, _cell), do: other

  defp register_agent(%{kernel: {KernelHTTP, client}} = settings) do
    case KernelHTTP.register_agent(client, %{agent_id: settings.agent_id, name: settings.agent_id}) do
      {:ok, _registration} -> :ok
      {:error, reason} -> {:error, {:agent_registration_failed, reason}}
    end
  rescue
    error -> {:error, Exception.message(error)}
  catch
    :exit, reason -> {:error, reason}
  end

  defp register_agent(_settings), do: :ok

  defp run_loop(request, settings, event, perform) do
    opts = [
      kernel: settings.kernel,
      ledger: settings.ledger,
      owner: settings.owner,
      global_stop: stopped?(settings),
      now: request.now,
      perform: perform
    ]

    opts =
      if request.mandate.kind == :coder do
        Keyword.put(opts, :budget_gate, fn mandate ->
          check_coder(request.config, mandate, :event, settings, request.now)
        end)
      else
        opts
      end

    Loop.run(event, opts)
  rescue
    error -> {:error, {:transport_raised, Exception.message(error)}}
  catch
    :exit, reason -> {:error, {:transport_exit, reason}}
    :throw, reason -> {:error, {:transport_throw, reason}}
  end

  defp map_outcome({:ok, result}, perform_ref) do
    {:admitted,
     %{
       perform: perform_ref,
       record: result.action_record,
       gate_state: result.budget_gate_state,
       trust_audit_failed: false
     }}
  end

  defp map_outcome({:error, {:audit_record_failed, reason, record}}, perform_ref) do
    {:admitted,
     %{
       perform: perform_ref,
       record: record,
       gate_state: record.budget_gate_state,
       trust_audit_failed: true,
       loop_error: inspect(reason)
     }}
  end

  defp map_outcome({:blocked, block}, _perform_ref), do: blocked(block)

  defp map_outcome({:error, reason}, nil), do: perform_error(reason)

  defp map_outcome({:error, reason}, perform_ref) do
    # Perform admitted; a later digest/transport failure must
    # never invite a retry of admitted work.
    {:admitted,
     %{
       perform: perform_ref,
       record: nil,
       gate_state: nil,
       trust_audit_failed: true,
       loop_error: inspect(reason)
     }}
  end

  defp blocked(%{reason: :global_stop}), do: not_admitted("ignored_filtered", "global_stop")

  defp blocked(%{reason: :not_owner_originated}),
    do: not_admitted("ignored_filtered", "not_owner_originated")

  defp blocked(%{reason: {:consistency_gate, reasons}} = block) do
    not_admitted("ignored_filtered", "consistency_gate", %{
      detail: inspect(reasons),
      claim_id: block.claim && block.claim.id
    })
  end

  defp blocked(%{reason: {:budget_gate, reason}} = block) do
    not_admitted("deferred_to_backstop", "budget_gate:#{reason}", %{
      gate_state: block.budget_gate_state
    })
  end

  defp blocked(%{reason: {:credential_refused, reason}}) do
    not_admitted("ignored_filtered", "credential_refused:#{refusal_code(reason)}", %{
      detail: inspect(reason)
    })
  end

  defp blocked(%{reason: reason}), do: not_admitted("unavailable", inspect(reason))

  defp refusal_code(reason) when is_atom(reason), do: reason
  defp refusal_code({:kernel_refusal, code, _status}), do: code
  defp refusal_code(_reason), do: :refused

  defp perform_error(:global_stop), do: not_admitted("ignored_filtered", "global_stop")

  defp perform_error({:budget_refused, reason, gate_state}) do
    not_admitted("deferred_to_backstop", "budget_gate:#{reason}", %{gate_state: gate_state})
  end

  defp perform_error({:valve_denied, {:deny, _kind, _detail}}) do
    not_admitted("ignored_filtered", "revalidation_failed:envelope")
  end

  defp perform_error({:valve_denied, {:deny, _kind}}) do
    not_admitted("ignored_filtered", "revalidation_failed:envelope")
  end

  defp perform_error({:valve_denied, {:error, reason}}) do
    not_admitted("deferred_to_backstop", "valve:#{reason}")
  end

  defp perform_error({:revalidation_failed, leg}) do
    not_admitted("ignored_filtered", "revalidation_failed:#{leg}")
  end

  defp perform_error(reason), do: not_admitted("unavailable", inspect(reason))

  defp not_admitted(disposition, reason, extra \\ %{}) do
    {:not_admitted, Map.merge(%{disposition: disposition, filter_reason: reason}, extra)}
  end

  # The honest v1 claim: authority/scope as deterministically
  # assessed, never a fabricated belief about the code.
  defp build_event(request, settings) do
    trigger = request.trigger
    assessment = request.assessment
    mandate = request.mandate
    basis = assessment.rule_id || "hint"

    with {:ok, intent} <- Intent.new(intent_attrs(request, settings, basis)) do
      {:ok,
       %Event{
         identity: trigger.identity,
         repo: trigger.repo,
         sender: trigger.sender,
         title: "Fleet admission authority: #{trigger.identity}",
         statement:
           "This item version is in scope for #{mandate.kind} on #{trigger.repo} " <>
             "under #{basis}, as deterministically assessed by intake.",
         intent: intent,
         mandate: mandate,
         evidence: evidence(request, basis),
         attacks: attacks(request, settings),
         tags: [Atom.to_string(mandate.kind), "event"]
       }}
    end
  end

  defp intent_attrs(request, settings, basis) do
    trigger = request.trigger
    mandate = request.mandate

    parameters =
      %{
        "trigger_identity" => trigger.identity,
        "item_key" => SeenSet.key(trigger.item),
        "item_version" => SeenSet.version(trigger.item),
        "kind" => Atom.to_string(mandate.kind),
        "basis" => basis,
        "rule_version" => to_string(request.assessment.rule_version || "")
      }
      |> maybe_put("reservation_id", request[:reservation_id])

    %{
      agent_id: settings.agent_id,
      action: "fleet.admit.#{mandate.kind}",
      resource: trigger.repo,
      parameters: parameters,
      description: "Admission only under a 60-second credential; execution is not confirmed."
    }
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp evidence(request, basis) do
    [
      %Evidence{
        summary: "Intake assessment matched #{basis} for #{request.mandate.kind}",
        direction: :support,
        strength: 0.5,
        source_type: "fleet_intake",
        source_ref: request.trigger.identity
      },
      %Evidence{
        summary: "Sender is the fleet owner and repo is in the fleet",
        direction: :support,
        strength: 0.5,
        source_type: "fleet_intake",
        source_ref: request.trigger.identity
      }
    ]
  end

  defp attacks(request, %{attacks_for: fun}) when is_function(fun, 1), do: fun.(request)
  defp attacks(_request, _settings), do: []

  # ------------------------------------------------------------------
  # Ledger plumbing

  defp ledger_for_today(config, settings, now) do
    case Accounting.restore(config, settings.belief_opts) do
      {:unknown, reason} ->
        {:error, :unknown_balance, Map.put(unknown_gate(config, now), :detail, reason)}

      ledger ->
        ensure_budget(config, ledger, settings, now)
    end
  end

  defp ensure_budget(config, ledger, settings, now) do
    if Map.has_key?(ledger.budgets, budget_id(config, now)) do
      {:ok, ledger}
    else
      with {:ok, ledger, _record} <-
             Accounting.install_budget(ledger, budget_attrs(config, settings, now)),
           :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
        {:ok, ledger}
      else
        {:error, reason} ->
          {:error, :unknown_balance, Map.put(unknown_gate(config, now), :detail, inspect(reason))}
      end
    end
  end

  defp budget_attrs(config, settings, now) do
    %{node_id: config.node_id, day: day(now), at: DateTime.to_iso8601(now)}
    |> maybe_put(:coder_task_cap, settings.coder_task_cap)
    |> maybe_put(:token_ceiling, settings.token_ceiling)
  end

  defp request(config, path, tokens, now) do
    %{
      budget_id: budget_id(config, now),
      kind: :coder,
      path: path,
      tokens: tokens,
      at: DateTime.to_iso8601(now)
    }
  end

  defp gate_or_unknown(ledger, config, path, tokens, now) do
    case Accounting.gate(ledger, request(config, path, tokens, now)) do
      {:ok, gate_state} -> gate_state
      {:error, _reason, gate_state} -> gate_state
    end
  end

  defp tokens(%Mandate{budget: %{max_tokens: tokens}})
       when is_integer(tokens) and tokens > 0,
       do: {:ok, tokens}

  defp tokens(_mandate), do: :error

  defp unknown_gate(config, now), do: %{known: false, budget_id: budget_id(config, now)}
  defp budget_id(config, now), do: Accounting.budget_id(config.node_id, day(now))
  defp day(now), do: now |> DateTime.to_date() |> Date.to_iso8601()

  defp locked(config, fun) do
    :global.trans({{__MODULE__, config.node_id}, self()}, fun)
  end
end
