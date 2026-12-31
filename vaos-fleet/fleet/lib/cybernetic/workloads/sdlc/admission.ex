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
  install only) and records `:s1_accounting_daily_reset` --
  the standing daily reset needs no operator tap. Unknown/
  corrupt is unspendable. Every transition restores fresh
  under a per-node lock and persists before returning; the
  lock is never held across trust HTTP, ChildS3, or worker
  execution. Orphaned open reservations (run death) stay open
  and block their day; there is no auto-settlement.

  Standing auto-raise envelope (Jay order 2026-12-14, default
  off): when `:auto_ceiling_max_tokens`, `:auto_ceiling_step_tokens`
  (default 2,000,000), and `:auto_ceiling_ref` are configured,
  a check/reserve refused only by `:token_ceiling_reached`
  raises today's ceiling once per attempt by
  `min(step, max - ceiling)` through the same audited
  `raise_token_ceiling` transition (fleet audit carries
  `auto: true` and the standing instruction ref), then
  re-gates. The envelope max is a hard cap: at or above it,
  on an invalid envelope, or on an unknown ledger,
  nothing widens and the refusal stands (fail-closed).
  The operator `raise_token_ceiling/4` road is unchanged.

  Standing auto-coder envelope (coder-cap amendment draft
  2026-12-17, Jay build-then-sign; default off): when
  `:auto_coder_max` (1..50), `:auto_coder_step` (default
  10), and `:auto_coder_ref` are configured, a check/reserve
  refused only by `:coder_cap_reached` — not stopped, token
  headroom present — raises today's coder cap once per
  attempt by `min(step, max - cap)` through the audited
  `raise_coder_cap` transition (fleet audit
  `:s1_accounting_coder_cap_raised`, `auto: true`, standing
  ref), then retries once. Never on token refusal, stop,
  invalid envelope, or unknown ledger. Unconfigured — the
  posture under the signed never-auto-widens envelope
  968a66ea — coder refusals stand exactly as before; the
  widening activates only when a newly signed envelope's
  deploy sets the auto-coder environment.
  Ceiling/coder-cap refusals are audited auto-stops
  (UNI-tx6s, B1 gap fix 2026-12-16): when a check, reserve,
  or check_budget stops work on `:token_ceiling_reached` or
  `:coder_cap_reached` (after any bounded auto-raise attempt
  fails or is exhausted), the refusal fleet-audits
  `:s1_accounting_ceiling_refused` /
  `:s1_accounting_coder_cap_refused` with the accounting
  record inside, then persists the refusal record — fleet
  first, so no failure ordering (append, persist, or both)
  can leave a durable refusal the fleet log never saw for
  a retry to dedupe against; a persist failure after the
  fleet append is named by an
  `:s1_accounting_refusal_persist_failed` record and the
  retry re-audits as a visible duplicate. Identical
  repeated refusals with no
  intervening accounting transition dedupe to the first
  record (see `Accounting.record_refusal/3`), so polling at
  the ceiling cannot spam either log. No budget is consumed
  by a refusal, and nothing raises past its standing
  auto-raise envelope.
  `check_budget/3` is the on-demand trigger for that same
  road: it consumes/reserves nothing, installs a new UTC
  day if needed, and auto-raises once iff the checked
  token amount does not fit the remaining ceiling.

  Limits, stated: the gated polling backstop gets accounting
  only, no trust loop -- but it admits only a positive
  disposition in an `auto` Category with admission enabled
  and no stop (see SDLC's cycle gate); a consistency-blocked
  event item whose version was recorded non-positive is not
  revived there. Each trust
  run registers a fresh claim (the ledger seam has no
  find-by-trigger), so consistency proves the claim as
  presented, not the item's history. Promotion stays
  human-only; nothing auto-merges or opens a PR.
  """

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Trust.{Config, EnvelopeVerify, Event, Evidence, Intent, Loop}
  alias Cybernetic.Trust.Kernel.HTTP, as: KernelHTTP
  alias Cybernetic.VSM.Node.{Accounting, Mandate}
  alias Cybernetic.VSM.Node.Config, as: NodeConfig
  alias Cybernetic.Workloads.SDLC.{Intake, SeenSet}

  # The auto-coder envelope is bound to the exact coder-cap
  # amendment Jay signs (unsigned hash 485ec425...): a generic
  # or legacy-era ref never widens, even if env is set early.
  @auto_coder_ref "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696"

  @type settings :: map()
  @type outcome :: {:admitted, map()} | {:not_admitted, map()}

  # Audit coordinates for coder accounting transitions: they
  # exist only under explicitly enabled admission, so the
  # effective mode is the configured coder mode with that
  # enablement — a stop placed mid-flight does not rewrite
  # work already admitted, and the stop rechecks themselves
  # stay in the admission paths.
  defp coder_coordinates(config) do
    Coordinates.work(
      config.node_id,
      Intake.accept_mode(Map.get(config.target, :repo), :coder),
      true,
      false
    )
  end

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
      owner: Keyword.get(merged, :owner),
      agent_id: Keyword.get(merged, :agent_id, "vaos-fleet"),
      kernel: Keyword.get(merged, :kernel),
      ledger: Keyword.get(merged, :ledger),
      initialize_nodes: Keyword.get(merged, :initialize_nodes, []),
      auto_ceiling_max_tokens: Keyword.get(merged, :auto_ceiling_max_tokens),
      auto_ceiling_step_tokens: Keyword.get(merged, :auto_ceiling_step_tokens, 2_000_000),
      auto_ceiling_ref: Keyword.get(merged, :auto_ceiling_ref),
      auto_coder_max: Keyword.get(merged, :auto_coder_max),
      auto_coder_step: Keyword.get(merged, :auto_coder_step, 10),
      auto_coder_ref: Keyword.get(merged, :auto_coder_ref),
      auto_coder_envelope_file: Keyword.get(merged, :auto_coder_envelope_file),
      auto_coder_attestation_file: Keyword.get(merged, :auto_coder_attestation_file),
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
  Operator ceiling raise: widen today's installed budget
  by `delta` tokens through the audited accounting
  transition, under the per-node lock, persisted before
  the fleet audit record lands. `instruction_ref` names
  whose word raised it (required, non-empty). Refuses an
  unknown/corrupt ledger, a missing budget for today
  (nothing installed to raise), and a non-positive delta.
  Returns the new balance. This is the only widening
  road; there is no config or code-default override of an
  installed budget.
  """
  @spec raise_token_ceiling(NodeConfig.t(), settings(), term(), term()) ::
          {:ok, map()} | {:error, atom()}
  def raise_token_ceiling(config, settings, delta, instruction_ref) do
    if is_integer(delta) and delta > 0 and is_binary(instruction_ref) and
         instruction_ref != "" do
      locked(config, fn ->
        raise_locked(config, settings, delta, instruction_ref, now(settings))
      end)
    else
      {:error, :invalid_request}
    end
  end

  defp raise_locked(config, settings, delta, instruction_ref, now) do
    attrs = %{budget_id: budget_id(config, now), delta: delta, at: DateTime.to_iso8601(now)}

    with ledger when not is_tuple(ledger) <- Accounting.restore(config, settings.belief_opts),
         {:ok, ledger, record} <- Accounting.raise_token_ceiling(ledger, attrs),
         :ok <- Accounting.persist(config, ledger, settings.belief_opts),
         {:ok, balance} <- Accounting.balance(ledger, record.budget_id) do
      Log.record(:s1_accounting_ceiling_raised, %{
        node_id: config.node_id,
        instruction_ref: instruction_ref,
        delta: delta,
        token_ceiling: balance.token_ceiling,
        tokens_spent: balance.tokens_spent,
        accounting: record
      })

      {:ok, balance}
    else
      {:unknown, _reason} -> {:error, :unknown_balance}
      {:error, reason} -> {:error, reason}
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
      {:ok, ledger} ->
        case Accounting.gate(ledger, request(config, path, tokens, now)) do
          {:error, :token_ceiling_reached, _gate_state} = refused ->
            case maybe_auto_raise(config, ledger, settings, now) do
              {:ok, ledger, _delta} ->
                case Accounting.gate(ledger, request(config, path, tokens, now)) do
                  {:error, reason, _state} = still_refused
                  when reason in [:token_ceiling_reached, :coder_cap_reached] ->
                    audit_gate_refusal(config, ledger, path, tokens, settings, now, reason)
                    still_refused

                  result ->
                    result
                end

              :no ->
                audit_gate_refusal(
                  config,
                  ledger,
                  path,
                  tokens,
                  settings,
                  now,
                  :token_ceiling_reached
                )

                refused
            end

          {:error, :coder_cap_reached, _gate_state} = refused ->
            case maybe_auto_raise_coder(config, ledger, tokens, settings, now) do
              {:ok, ledger, _delta} ->
                case Accounting.gate(ledger, request(config, path, tokens, now)) do
                  {:error, reason, _state} = still_refused
                  when reason in [:token_ceiling_reached, :coder_cap_reached] ->
                    audit_gate_refusal(config, ledger, path, tokens, settings, now, reason)
                    still_refused

                  result ->
                    result
                end

              :no ->
                audit_gate_refusal(
                  config,
                  ledger,
                  path,
                  tokens,
                  settings,
                  now,
                  :coder_cap_reached
                )

                refused
            end

          result ->
            result
        end

      {:error, reason, gate_state} ->
        {:error, reason, gate_state}
    end
  end

  # Audited auto-stop (UNI-tx6s): fleet-audit the accounting
  # refusal record, then persist it, unless it dedupes to
  # the identical refusal already recorded. Any failure
  # leaves the refusal standing rather than admitting work
  # — fail-closed either way.
  defp audit_gate_refusal(config, ledger, path, tokens, settings, now, reason) do
    case Accounting.record_refusal(ledger, request(config, path, tokens, now), reason) do
      {:ok, new_ledger, record, :appended} ->
        persist_refusal(config, ledger, new_ledger, record, path, settings, reason)

      _duplicate_or_error ->
        :ok
    end
  end

  defp persist_refusal(config, prior_ledger, ledger, record, path, settings, reason) do
    # Fleet-audit FIRST, persist second (UNI-tx6s/ro5k dual
    # failure, 2026-12-16): the durable ledger must never
    # hold a refusal the fleet log has not seen, because an
    # identical retry would dedupe against it and the
    # missing fleet record would be a silent gap. With this
    # ordering there is no rollback leg to fail:
    #   * fleet append fails -> nothing is persisted; the
    #     identical retry re-appends and re-audits exactly
    #     once (a timeout that actually landed makes the
    #     retry a second fleet record for the same
    #     accounting record — a visible duplicate).
    #   * fleet append lands, ledger persist fails -> the
    #     auto-stop is fleet-audited, a named
    #     :s1_accounting_refusal_persist_failed record
    #     follows, the ledger holds no refusal, and the
    #     identical retry re-audits (visible duplicate)
    #     before persisting exactly one ledger record.
    #   * both fail -> the persist is never attempted, so
    #     nothing durable exists to dedupe against.
    # A crash between the two legs is the persist-failed
    # case. The refusal stands regardless; no budget is
    # consumed on any leg.
    type =
      case reason do
        :token_ceiling_reached -> :s1_accounting_ceiling_refused
        :coder_cap_reached -> :s1_accounting_coder_cap_refused
      end

    fleet_result =
      Log.record_sync(
        type,
        Map.merge(
          %{
            node_id: config.node_id,
            reason: reason,
            path: path,
            requested_tokens: record.tokens,
            requested_coder_tasks: record.coder_tasks,
            accounting: record,
            accounting_persist: "deferred_after_fleet"
          },
          coder_coordinates(config)
        ),
        timeout_ms: 10_000
      )

    case fleet_result do
      {:ok, fleet_seq} ->
        case Accounting.persist(config, ledger, settings.belief_opts) do
          :ok ->
            {:ok, ledger}

          {:error, persist_reason} ->
            _ =
              Log.record_sync(
                :s1_accounting_refusal_persist_failed,
                Map.merge(
                  %{
                    node_id: config.node_id,
                    reason: reason,
                    path: path,
                    fleet_seq: fleet_seq,
                    accounting: record,
                    persist_error: inspect(persist_reason)
                  },
                  coder_coordinates(config)
                ),
                timeout_ms: 10_000
              )

            # Hand the prior ledger back so no downstream
            # persist (auto-raise, reservation) lands the
            # refusal record without its retry re-audit.
            {:persist_failed, prior_ledger}
        end

      {:error, _fleet_reason} ->
        {:fleet_failed, prior_ledger}
    end
  end

  # One bounded auto-raise per attempt, inside the standing
  # envelope only. Anything invalid, exhausted, or unknown
  # returns :no and the original refusal stands.
  defp maybe_auto_raise(config, ledger, settings, now) do
    max = Map.get(settings, :auto_ceiling_max_tokens)
    step = Map.get(settings, :auto_ceiling_step_tokens)
    ref = Map.get(settings, :auto_ceiling_ref)
    budget_id = budget_id(config, now)

    with true <- is_integer(max) and max > 0,
         true <- is_integer(step) and step > 0,
         true <- is_binary(ref) and ref != "",
         {:ok, balance} <- Accounting.balance(ledger, budget_id),
         delta when delta > 0 <- min(step, max - balance.token_ceiling),
         attrs = %{budget_id: budget_id, delta: delta, at: DateTime.to_iso8601(now)},
         {:ok, ledger, record} <- Accounting.raise_token_ceiling(ledger, attrs),
         :ok <- Accounting.persist(config, ledger, settings.belief_opts),
         {:ok, balance} <- Accounting.balance(ledger, budget_id) do
      Log.record(:s1_accounting_ceiling_raised, %{
        node_id: config.node_id,
        instruction_ref: ref,
        auto: true,
        delta: delta,
        auto_ceiling_max_tokens: max,
        token_ceiling: balance.token_ceiling,
        tokens_spent: balance.tokens_spent,
        accounting: record
      })

      {:ok, ledger, delta}
    else
      _refused -> :no
    end
  end

  # One bounded auto-coder raise per attempt, inside the
  # standing auto-coder envelope only: configured max/step/
  # ref, not stopped, token headroom for this request, cap
  # below max. Anything else returns :no and the coder
  # refusal stands — under the signed never-auto-widens
  # envelope the environment is unset, so this never fires.
  defp maybe_auto_raise_coder(config, ledger, tokens, settings, now) do
    max = Map.get(settings, :auto_coder_max)
    step = Map.get(settings, :auto_coder_step)
    ref = Map.get(settings, :auto_coder_ref)
    budget_id = budget_id(config, now)

    with true <- is_integer(max) and max in 1..50,
         true <- is_integer(step) and step > 0 and step <= max,
         true <- ref == @auto_coder_ref,
         :ok <- verify_signed_coder_envelope(config, settings, max, step, now),
         false <- stopped?(settings),
         {:ok, balance} <- Accounting.balance(ledger, budget_id),
         true <- balance.tokens_remaining >= tokens,
         delta when delta > 0 <- min(step, max - balance.coder_task_cap),
         attrs = %{
           budget_id: budget_id,
           delta: delta,
           max: max,
           coder_tasks: 1,
           at: DateTime.to_iso8601(now)
         },
         {:ok, ledger, record} <- Accounting.raise_coder_cap(ledger, attrs),
         {:ok, balance} <- Accounting.balance(ledger, budget_id),
         {:ok, _fleet_seq} <-
           Log.record_sync(
             :s1_accounting_coder_cap_raised,
             Map.merge(
               %{
                 node_id: config.node_id,
                 instruction_ref: ref,
                 auto: true,
                 delta: delta,
                 auto_coder_max: max,
                 coder_task_cap: balance.coder_task_cap,
                 coder_tasks_spent: balance.coder_tasks_spent,
                 accounting: record,
                 accounting_persist: "deferred_after_fleet"
               },
               coder_coordinates(config)
             ),
             timeout_ms: 10_000
           ),
         false <- stopped?(settings),
         :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
      # Fleet-audit first, persist second (refusal ordering):
      # a crash/failure between legs leaves a visible fleet
      # record and an unraised ledger; the retry re-raises
      # as a visible duplicate, never a silent widening.
      {:ok, ledger, delta}
    else
      _refused -> :no
    end
  end

  # Widening binds to the ACTIVE signed envelope, not env
  # alone: the configured envelope file must recompute to
  # the exact amendment hash, carry filled signature fields
  # (unsigned draft refuses), deny push/merge/external/
  # spend, be unexpired, and its signed T4 triple must match
  # the configured step/max. The daemon is keyless by
  # design, so signature cryptography stays with the
  # CLI/Jay-custody verify at signing; this binds runtime
  # widening to that signed artifact — setting env while
  # the legacy 968a66ea envelope is active cannot widen:
  # the node's active promotion envelope_hash must itself
  # be the amendment hash, so a signed-but-inactive
  # amendment file beside a legacy-active node refuses.
  defp verify_signed_coder_envelope(config, settings, max, step, now) do
    file = Map.get(settings, :auto_coder_envelope_file)
    expected_hash = "sha256:" <> String.trim_leading(@auto_coder_ref, "jay-coder-cap-sha256-")

    active_hash =
      case Map.get(config.target, :promotion) do
        %{envelope_hash: hash} -> hash
        _other -> nil
      end

    with true <- active_hash == expected_hash,
         true <- is_binary(file) and file != "",
         {:ok, raw} <- File.read(file),
         {:ok, envelope} <- Jason.decode(raw),
         true <- is_map(envelope),
         {:ok, ^expected_hash} <- EnvelopeVerify.full_coverage_hash(envelope),
         true <- envelope["full_coverage_hash"] == expected_hash,
         true <- signed_fields?(envelope),
         true <-
           Enum.all?(~w(push merge external spend), &(&1 in (envelope["denied_actions"] || []))),
         {:ok, expiry} <- Date.from_iso8601(to_string(envelope["expiry_review_date"])),
         true <- Date.compare(DateTime.to_date(now), expiry) != :gt,
         %{} = values <- envelope["threshold_values"],
         true <- is_integer(values["T4_coder_admissions_per_day_start"]),
         true <- values["T4_coder_admissions_per_day_start"] >= 1,
         true <- values["T4_coder_auto_raise_step"] == step,
         true <- values["T4_coder_admissions_per_day_hard_max"] == max,
         :ok <- verify_coder_attestation(settings, expected_hash) do
      :ok
    else
      _refused -> :error
    end
  end

  # Trusted attestation: at signing, the CLI verifies the
  # HMAC signature with Jay-custody key anchor-2026-12
  # (daemon never holds it) and writes an attestation
  # naming the verified envelope hash. Runtime widening
  # requires that attestation beside the signed envelope —
  # a fabricated signature field alone never widens, and
  # the unsigned draft has no attestation to present.
  defp verify_coder_attestation(settings, expected_hash) do
    file = Map.get(settings, :auto_coder_attestation_file)

    with true <- is_binary(file) and file != "",
         {:ok, raw} <- File.read(file),
         {:ok, attestation} <- Jason.decode(raw),
         true <- is_map(attestation),
         true <- attestation["envelope_hash"] == expected_hash,
         true <- attestation["verified"] == true,
         true <-
           is_binary(attestation["verifier"]) and attestation["verifier"] != "",
         {:ok, _dt, _offset} <- DateTime.from_iso8601(to_string(attestation["verified_at"])) do
      :ok
    else
      _refused -> :error
    end
  end

  defp signed_fields?(envelope) do
    Enum.all?(~w(signature signer signed_at signature_alg key_id), fn field ->
      value = envelope[field]
      is_binary(value) and value != "" and not String.starts_with?(value, "JAY_FILL")
    end)
  end

  @doc """
  On-demand budget check / auto-raise trigger (Jay order
  2026-12-14). Consumes and reserves nothing. Installs a
  new UTC day on a known ledger (audited daily reset),
  then: if `tokens` fits the remaining ceiling, returns
  the balance with `auto_raised_delta: 0`; if it does not
  fit, attempts exactly one bounded standing-envelope
  auto-raise (same audited transition as check/reserve)
  and re-checks. Fail-closed: invalid amount, unknown
  ledger, no/invalid envelope, or envelope cap reached
  widen nothing. The coder-task cap is reported and does
  not block this token-only check; check_budget never
  raises it (no eligible coder work is presented here).
  """
  @spec check_budget(NodeConfig.t(), settings(), term()) ::
          {:ok, map()} | {:error, atom(), map()}
  def check_budget(config, settings, tokens)
      when is_integer(tokens) and tokens > 0 and tokens <= 100_000_000 do
    locked(config, fn ->
      now = now(settings)

      case ledger_for_today(config, settings, now) do
        {:ok, ledger} -> check_budget_locked(config, ledger, settings, tokens, now, 0)
        {:error, reason, gate_state} -> {:error, reason, gate_state}
      end
    end)
  end

  def check_budget(_config, _settings, _tokens),
    do: {:error, :invalid_request, %{known: false}}

  defp check_budget_locked(config, ledger, settings, tokens, now, auto_delta) do
    {:ok, balance} = Accounting.balance(ledger, budget_id(config, now))

    cond do
      tokens <= balance.tokens_remaining ->
        {:ok,
         Map.merge(balance, %{
           tokens_checked: tokens,
           sufficient: true,
           auto_raised_delta: auto_delta,
           auto_ceiling_max_tokens: Map.get(settings, :auto_ceiling_max_tokens),
           auto_coder_max: Map.get(settings, :auto_coder_max)
         })}

      auto_delta == 0 ->
        case maybe_auto_raise(config, ledger, settings, now) do
          {:ok, ledger, delta} ->
            check_budget_locked(config, ledger, settings, tokens, now, delta)

          :no ->
            audit_gate_refusal(
              config,
              ledger,
              :event,
              tokens,
              settings,
              now,
              :token_ceiling_reached
            )

            {:error, :token_ceiling_reached,
             Map.merge(balance, %{
               tokens_checked: tokens,
               sufficient: false,
               auto_raised_delta: 0,
               auto_ceiling_max_tokens: Map.get(settings, :auto_ceiling_max_tokens),
               auto_coder_max: Map.get(settings, :auto_coder_max)
             })}
        end

      true ->
        audit_gate_refusal(config, ledger, :event, tokens, settings, now, :token_ceiling_reached)

        {:error, :token_ceiling_reached,
         Map.merge(balance, %{
           tokens_checked: tokens,
           sufficient: false,
           auto_raised_delta: auto_delta,
           auto_ceiling_max_tokens: Map.get(settings, :auto_ceiling_max_tokens),
           auto_coder_max: Map.get(settings, :auto_coder_max)
         })}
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

  defp do_reserve(config, prior_ledger, path, id, tokens, settings, now) do
    attrs = Map.put(request(config, path, tokens, now), :id, id)

    case Accounting.reserve(prior_ledger, attrs) do
      {:ok, ledger, record} ->
        persist_reservation(config, ledger, record, path, settings, now)

      {:error, :token_ceiling_reached, ledger, record, flag} ->
        {fleet, ledger} =
          if flag == :appended do
            persist_refusal(
              config,
              prior_ledger,
              ledger,
              record,
              path,
              settings,
              :token_ceiling_reached
            )
          else
            {:ok, ledger}
          end

        # Fail closed: a raise never rides a refusal whose
        # durable record could not be written.
        raise_result =
          if fleet == :ok,
            do: maybe_auto_raise(config, ledger, settings, now),
            else: :no

        case raise_result do
          {:ok, raised_ledger, _delta} ->
            # The first refusal record rides the ledger the
            # raise widened; persist it with the outcome.
            # (If its fleet append failed, persist_refusal
            # handed back the prior ledger, so no unaudited
            # refusal record rides along.)
            case Accounting.reserve(raised_ledger, attrs) do
              {:ok, ledger, record} ->
                persist_reservation(config, ledger, record, path, settings, now)

              {:error, reason, ledger, record, flag} ->
                {_fleet, ledger} =
                  if flag == :appended do
                    persist_refusal(config, raised_ledger, ledger, record, path, settings, reason)
                  else
                    {:ok, ledger}
                  end

                {:error, reason, gate_or_unknown(ledger, config, path, tokens, now)}

              {:error, reason} ->
                {:error, reason, gate_or_unknown(raised_ledger, config, path, tokens, now)}
            end

          :no ->
            {:error, :token_ceiling_reached, gate_or_unknown(ledger, config, path, tokens, now)}
        end

      {:error, :coder_cap_reached, ledger, record, flag} ->
        {fleet, ledger} =
          if flag == :appended do
            persist_refusal(
              config,
              prior_ledger,
              ledger,
              record,
              path,
              settings,
              :coder_cap_reached
            )
          else
            {:ok, ledger}
          end

        raise_result =
          if fleet == :ok,
            do: maybe_auto_raise_coder(config, ledger, tokens, settings, now),
            else: :no

        case raise_result do
          {:ok, raised_ledger, _delta} ->
            case Accounting.reserve(raised_ledger, attrs) do
              {:ok, ledger, record} ->
                persist_reservation(config, ledger, record, path, settings, now)

              {:error, reason, ledger, record, flag} ->
                {_fleet, ledger} =
                  if flag == :appended do
                    persist_refusal(config, raised_ledger, ledger, record, path, settings, reason)
                  else
                    {:ok, ledger}
                  end

                {:error, reason, gate_or_unknown(ledger, config, path, tokens, now)}

              {:error, reason} ->
                {:error, reason, gate_or_unknown(raised_ledger, config, path, tokens, now)}
            end

          :no ->
            {:error, :coder_cap_reached, gate_or_unknown(ledger, config, path, tokens, now)}
        end

      {:error, reason} ->
        {:error, reason, gate_or_unknown(prior_ledger, config, path, tokens, now)}
    end
  end

  defp persist_reservation(config, ledger, record, path, settings, now) do
    case Accounting.persist(config, ledger, settings.belief_opts) do
      :ok ->
        Log.record(
          :s1_accounting_reserved,
          Map.merge(
            %{
              node_id: config.node_id,
              reservation_id: record.reservation_id,
              path: path,
              reserved_tokens: record.tokens,
              actual_tokens: nil,
              token_basis: "mandate_cap_unmetered",
              ceiling_basis: "worst_case_reservations_not_actuals",
              accounting: record
            },
            coder_coordinates(config)
          )
        )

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
        Log.record(
          :s1_accounting_voided,
          Map.merge(
            %{
              node_id: config.node_id,
              reservation_id: reservation_id,
              denial: inspect(reason),
              accounting: record
            },
            coder_coordinates(config)
          )
        )

        :ok
      else
        {:error, error} ->
          Log.record(
            :s1_accounting_void_failed,
            Map.merge(
              %{
                node_id: config.node_id,
                reservation_id: reservation_id,
                denial: inspect(reason),
                error: inspect(error)
              },
              coder_coordinates(config)
            )
          )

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
      Log.record(
        :s1_accounting_settled,
        Map.merge(
          %{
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
          },
          coder_coordinates(config)
        )
      )

      :ok
    else
      {:error, error} -> settle_failed(config, reservation_id, error)
    end
  end

  defp settle_failed(config, reservation_id, error) do
    Log.record(
      :s1_accounting_settle_failed,
      Map.merge(
        %{
          node_id: config.node_id,
          reservation_id: reservation_id,
          error: inspect(error)
        },
        coder_coordinates(config)
      )
    )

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
        Log.record(
          :s1_accounting_meter_refused,
          Map.merge(
            %{
              node_id: config.node_id,
              reservation_id: reservation_id,
              reported_tokens: tokens,
              error: inspect(reason)
            },
            coder_coordinates(config)
          )
        )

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
      with {:ok, ledger, record} <-
             Accounting.install_budget(ledger, budget_attrs(config, settings, now)),
           :ok <- Accounting.persist(config, ledger, settings.belief_opts) do
        {:ok, balance} = Accounting.balance(ledger, record.budget_id)

        Log.record(:s1_accounting_daily_reset, %{
          node_id: config.node_id,
          day: balance.day,
          coder_task_cap: balance.coder_task_cap,
          token_ceiling: balance.token_ceiling,
          instruction_ref: "standing-daily-reset-utc",
          accounting: record
        })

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
