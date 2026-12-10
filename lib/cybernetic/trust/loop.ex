defmodule Cybernetic.Trust.Loop do
  @moduledoc """
  The trust loop: event → claim → consistency gate →
  credential → bounded action record → digest.

  The 2026-12-09 dogfood proved this loop with a human as
  connective tissue; this module is that tissue as code,
  and nothing more. It executes no GitHub action itself:
  the caller may supply one bounded `perform` function,
  which runs only after the gate passes and the kernel
  verifies the credential, and whose result is audit-
  confirmed before the digest is projected. Without
  `perform`, the loop ends at an authorized, unperformed
  record — the observe-shaped outcome.

  ## Invariants, in enforcement order

  1. **Off by default.** `Cybernetic.Trust.Config` (or an
     explicit `enabled:`) gates everything; a disabled run
     touches neither ledger nor kernel.
  2. **Global stop.** The caller must state it (`global_stop:`
     is a required option, sourced from
     `Cybernetic.Workloads.SDLC.Intake.stopped?/0` at the
     call site); a standing stop blocks before assessment.
  3. **Owner sole originator.** A sender who is not the
     configured owner blocks. No bot, no senderless work.
  4. **Mandate revalidation.** Every run revalidates the
     per-task mandate (`Cybernetic.VSM.Node.Mandate.validate/1`)
     and its repo against the event — a resumed loop never
     runs on momentum.
  5. **Consistency gate.** Claim, evidence, and attacks are
     registered first, then the ledger's own pass decides.
     A contested claim blocks, with the digest showing it
     under `needs_you`; the kernel is never asked for a
     credential the belief cannot support.
  6. **Budget precondition.** An optional `budget_gate`
     function (the accounting seam --
     `Cybernetic.Trust.AccountingGate`; reserve before
     credential, settle at the call site) may refuse here.
     It may return `:ok | {:error, reason}`, or carry the
     accounting gate state as `{:ok, gate_state} |
     {:error, reason, gate_state}`; a carried state is
     preserved verbatim in the result, the action record,
     or the block, for the disposition/audit record.
  7. **Intent-bound credential.** The declared intent is
     bound to the trigger identity, the claim, and the
     mandate before fingerprinting, so a credential cannot
     be replayed onto another event, belief, or task. An
     expired, mis-bound, or unverifiable credential refuses
     the action.
  8. **Human-only promotion.** Every action record states
     `promotion: :human_only, auto_merge: false`. These are
     not options.

  ## The audit chain

  Every action record — performed, authorized-unperformed,
  or the record carried by a post-action audit error —
  holds one `audit_chain` with all three kernel entries in
  loop order, each slot typed so absence and failure are
  stated, never implied by a missing key or a bare `nil`:

      audit_chain: %{
        issuance:
          %{status: :recorded, audit_ref: ref}
          | %{status: :not_provided},
        verification: %{status: :recorded, audit_ref: ref},
        confirmation:
          %{status: :recorded, audit_ref: ref}
          | %{status: :not_performed}
          | %{status: :failed, reason: reason}
      }

  where `ref` is `Cybernetic.Trust.AuditRef.plain()`.
  Issuance is the credential's own reference, preserved
  distinctly — the confirmation never overwrites it, and
  `credential.audit_ref` in the record stays issuance.
  `:not_provided` is reachable only through a transport
  that issued without a reference (the HTTP transport
  refuses one). Verification is always `:recorded`: no
  record exists until the kernel's audited verdict stands.
  Confirmation is `:not_performed` exactly when no
  `perform` ran, and `:failed` when the action happened
  but its audit confirmation did not — that record rides
  the `{:audit_record_failed, reason, record}` error, with
  issuance and verification intact. Reasons and the
  executor's result reference are scrubbed of the
  credential token before they enter a record or an error,
  whatever a transport or executor handed back.

  ## Intended call sites (not wired in this build)

  Admission stays exactly as it is. When an owner graduates
  a category, the seam is the point where intake's positive
  disposition would become a task: build a
  `Cybernetic.Trust.Event` from the trigger, the worker
  kind's claim and evidence, and the task mandate; pass
  `global_stop: Intake.stopped?()`, the accounting reserve
  as `budget_gate`, and the executor invocation as
  `perform`; record the outcome in the fleet audit beside
  the disposition. The kernel verify/registration surface
  and the bundled ledger have landed (see
  `Cybernetic.Trust.Kernel.HTTP` and
  `Cybernetic.Trust.Ledger.Library`); the wiring itself
  still waits on an owner ruling to enable the loop and
  wire admission (reserve/meter/settle), which is why it is
  documented rather than done. An explicitly enabled host
  registers the fleet agent idempotently at its startup
  (`Cybernetic.Trust.Kernel.HTTP.register_agent/2`) — the
  kernel registry is in-memory.
  """

  alias Cybernetic.Trust.{AuditRef, Claim, Config, Credential, Digest, Event}
  alias Cybernetic.VSM.Node.Mandate

  @type transport :: {module(), term()}

  @type recorded_audit :: %{status: :recorded, audit_ref: AuditRef.plain()}

  @type audit_chain :: %{
          issuance: recorded_audit() | %{status: :not_provided},
          verification: recorded_audit(),
          confirmation:
            recorded_audit() | %{status: :not_performed} | %{status: :failed, reason: term()}
        }

  @type result :: %{
          claim: Claim.t(),
          action_record: map(),
          digest: Digest.t(),
          budget_gate_state: map() | nil
        }

  @type block :: %{
          reason: term(),
          trigger_identity: String.t(),
          claim: Claim.t() | nil,
          digest: Digest.t() | nil,
          budget_gate_state: map() | nil
        }

  @doc """
  Run one event through the trust loop.

  Required options: `kernel: {module, client}`,
  `ledger: {module, client}`, `owner:`, and `global_stop:`.
  Optional: `enabled:` (default `Cybernetic.Trust.Config`),
  `now:` (default the current time), `budget_gate:`
  (`Mandate.t() -> :ok | {:ok, map()} | {:error, term()} | {:error, term(), map()}`), and `perform:`
  (`(Credential.t(), context -> {:ok, result_ref} | {:error, term()})`).

  Returns `{:ok, result}`, `{:blocked, block}` for every
  governance refusal (stop, originator, gate, budget,
  credential), and `{:error, term}` for a disabled loop,
  missing options, an invalid mandate, or a transport
  failure. An audit failure after a performed action is an
  error carrying the record — the action happened, and the
  caller must not be told it did not; its `audit_chain`
  keeps issuance and verification and states the
  confirmation as `:failed` with the token-free reason.
  """
  @spec run(Event.t(), keyword()) :: {:ok, result()} | {:blocked, block()} | {:error, term()}
  def run(%Event{} = event, opts) do
    if Keyword.get(opts, :enabled, Config.enabled?()) do
      with {:ok, deps} <- deps(opts) do
        preflight(event, deps)
      end
    else
      {:error, :trust_loop_disabled}
    end
  end

  defp deps(opts) do
    required = [:kernel, :ledger, :owner, :global_stop]

    case Enum.find(required, &(not Keyword.has_key?(opts, &1))) do
      nil ->
        {:ok,
         %{
           kernel: Keyword.fetch!(opts, :kernel),
           ledger: Keyword.fetch!(opts, :ledger),
           owner: Keyword.fetch!(opts, :owner),
           global_stop: Keyword.fetch!(opts, :global_stop),
           now: Keyword.get(opts, :now, DateTime.utc_now()),
           budget_gate: Keyword.get(opts, :budget_gate),
           budget_gate_state: nil,
           perform: Keyword.get(opts, :perform)
         }}

      missing ->
        {:error, {:missing_option, missing}}
    end
  end

  defp preflight(event, deps) do
    cond do
      deps.global_stop ->
        {:blocked, block(:global_stop, event, nil, nil)}

      event.sender != deps.owner ->
        {:blocked, block(:not_owner_originated, event, nil, nil)}

      true ->
        with {:ok, _mandate} <- Mandate.validate(event.mandate),
             :ok <- require_repo(event) do
          register_and_gate(event, deps)
        end
    end
  end

  defp require_repo(%Event{mandate: %Mandate{repo: nil}}), do: :ok
  defp require_repo(%Event{repo: repo, mandate: %Mandate{repo: repo}}), do: :ok
  defp require_repo(_event), do: {:error, :mandate_repo_mismatch}

  defp register_and_gate(event, deps) do
    {ledger, client} = deps.ledger

    with {:ok, claim} <- register(event, ledger, client) do
      case ledger.consistency_gate(client, claim.id) do
        :ok ->
          budget_then_credential(event, deps, claim)

        {:blocked, reasons} ->
          blocked_with_digest({:consistency_gate, reasons}, event, deps, claim)

        {:error, _reason} = error ->
          error
      end
    end
  end

  defp register(event, ledger, client) do
    attrs = %{
      title: event.title,
      statement: event.statement,
      tags: ["vaos-fleet", event.repo | event.tags],
      metadata: %{
        "trigger_identity" => event.identity,
        "repo" => event.repo,
        "sender" => event.sender
      }
    }

    with {:ok, claim} <- ledger.register_claim(client, attrs),
         :ok <- register_all(event.evidence, &ledger.register_evidence(client, claim.id, &1)),
         :ok <- register_all(event.attacks, &ledger.register_attack(client, claim.id, &1)) do
      {:ok, claim}
    end
  end

  defp register_all(items, register) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case register.(item) do
        {:ok, _created} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp budget_then_credential(event, deps, claim) do
    case deps.budget_gate && deps.budget_gate.(event.mandate) do
      nil ->
        credential(event, deps, claim)

      :ok ->
        credential(event, deps, claim)

      {:ok, gate_state} ->
        credential(event, %{deps | budget_gate_state: gate_state}, claim)

      {:error, reason} ->
        blocked_with_digest({:budget_gate, reason}, event, deps, claim)

      {:error, reason, gate_state} ->
        deps = %{deps | budget_gate_state: gate_state}
        blocked_with_digest({:budget_gate, reason}, event, deps, claim)
    end
  end

  defp credential(event, deps, claim) do
    {kernel, client} = deps.kernel
    intent = bound_intent(event, claim)

    with {:ok, declaration} <- kernel.declare_intent(client, intent),
         {:ok, credential} <- kernel.obtain_credential(client, declaration) do
      case kernel.verify_credential(client, credential, declaration.fingerprint, deps.now) do
        {:ok, %AuditRef{} = verification} ->
          act(event, deps, claim, declaration, credential, verification)

        {:error, reason} ->
          refused = {:credential_refused, token_free(reason, credential)}
          blocked_with_digest(refused, event, deps, claim)
      end
    end
  end

  # The fingerprint binds the event, the belief, and the task,
  # not just the action: the same words on another trigger
  # are another intent.
  defp bound_intent(event, claim) do
    binding = %{
      "trigger_identity" => event.identity,
      "claim_id" => claim.id,
      "mandate_node" => event.mandate.node_id,
      "mandate_item" => scalar(event.mandate.item_id),
      "mandate_kind" => Atom.to_string(event.mandate.kind)
    }

    %{event.intent | parameters: Map.merge(event.intent.parameters, binding)}
  end

  defp scalar(value) when is_binary(value), do: value
  defp scalar(value) when is_integer(value), do: Integer.to_string(value)
  defp scalar(value), do: inspect(value)

  defp act(event, deps, claim, declaration, credential, verification) do
    case deps.perform do
      nil ->
        chain = audit_chain(credential, verification, %{status: :not_performed})

        record =
          action_record(
            event,
            deps,
            claim,
            declaration,
            credential,
            :authorized_unperformed,
            nil,
            chain
          )

        finish(event, deps, claim, record)

      perform ->
        context = %{
          trigger_identity: event.identity,
          claim: claim,
          intent: declaration.intent,
          fingerprint: declaration.fingerprint,
          mandate: event.mandate
        }

        case perform.(credential, context) do
          {:ok, result_ref} ->
            result_ref = token_free(result_ref, credential)
            audit(event, deps, claim, declaration, credential, verification, result_ref)

          {:error, reason} ->
            {:error, token_free(reason, credential)}
        end
    end
  end

  defp audit(event, deps, claim, declaration, credential, verification, result_ref) do
    {kernel, client} = deps.kernel

    attrs = %{
      action_id: event.identity,
      method: "vaos-fleet trust loop: " <> declaration.intent.action,
      performed_by: credential.agent_id,
      context: %{"claim_id" => claim.id, "repo" => event.repo}
    }

    # The confirmation stands beside issuance and
    # verification in the chain; it never replaces the
    # credential's issuance reference, and its failure is a
    # typed slot in the record the error carries, not a gap.
    case kernel.record_audit(client, credential, attrs) do
      {:ok, %AuditRef{} = confirmation} ->
        chain = audit_chain(credential, verification, recorded(confirmation))

        record =
          action_record(
            event,
            deps,
            claim,
            declaration,
            credential,
            :performed,
            result_ref,
            chain
          )

        finish(event, deps, claim, record)

      {:error, reason} ->
        reason = token_free(reason, credential)
        chain = audit_chain(credential, verification, %{status: :failed, reason: reason})

        record =
          action_record(
            event,
            deps,
            claim,
            declaration,
            credential,
            :performed,
            result_ref,
            chain
          )

        {:error, {:audit_record_failed, reason, record}}
    end
  end

  defp audit_chain(credential, verification, confirmation) do
    %{
      issuance: issuance(credential.audit_ref),
      verification: recorded(verification),
      confirmation: confirmation
    }
  end

  defp issuance(nil), do: %{status: :not_provided}
  defp issuance(%AuditRef{} = ref), do: recorded(ref)

  defp recorded(%AuditRef{} = ref), do: %{status: :recorded, audit_ref: AuditRef.to_map(ref)}

  # Transports owe token-free reasons; this makes the record
  # and error guarantee the loop's own, whatever came back.
  # The exact token is scrubbed wherever it stands in the
  # term, including inside a longer string.
  defp token_free(reason, %Credential{token: token})
       when is_binary(token) and token != "" do
    scrub(reason, token)
  end

  defp token_free(reason, _credential), do: reason

  defp scrub(value, token) when is_binary(value), do: String.replace(value, token, "[redacted]")

  defp scrub(value, token) when is_tuple(value) do
    value |> Tuple.to_list() |> Enum.map(&scrub(&1, token)) |> List.to_tuple()
  end

  defp scrub(value, token) when is_list(value), do: Enum.map(value, &scrub(&1, token))

  defp scrub(%_{} = value, token) do
    struct(value, Map.new(Map.from_struct(value), fn {k, v} -> {k, scrub(v, token)} end))
  end

  defp scrub(value, token) when is_map(value) do
    Map.new(value, fn {k, v} -> {scrub(k, token), scrub(v, token)} end)
  end

  defp scrub(value, _token), do: value

  defp finish(_event, deps, claim, record) do
    {ledger, client} = deps.ledger

    with {:ok, digest} <- ledger.digest(client, [record], deps.now) do
      {:ok,
       %{
         claim: claim,
         action_record: record,
         digest: digest,
         budget_gate_state: deps.budget_gate_state
       }}
    end
  end

  defp action_record(event, deps, claim, declaration, credential, status, result_ref, chain) do
    %{
      trigger_identity: event.identity,
      repo: event.repo,
      claim_id: claim.id,
      claim_title: claim.title,
      status: status,
      result_ref: result_ref,
      intent: %{
        agent_id: declaration.intent.agent_id,
        action: declaration.intent.action,
        resource: declaration.intent.resource,
        parameters: declaration.intent.parameters,
        fingerprint: declaration.fingerprint
      },
      credential: Credential.public_record(credential),
      audit_chain: chain,
      mandate: Mandate.to_audit(event.mandate),
      budget_gate_state: deps.budget_gate_state,
      promotion: :human_only,
      auto_merge: false,
      recorded_at: DateTime.to_iso8601(deps.now)
    }
  end

  defp blocked_with_digest(reason, event, deps, claim) do
    {ledger, client} = deps.ledger

    digest =
      case ledger.digest(client, [], deps.now) do
        {:ok, digest} -> digest
        {:error, _reason} -> nil
      end

    {:blocked, block(reason, event, claim, digest, deps.budget_gate_state)}
  end

  defp block(reason, event, claim, digest, budget_gate_state \\ nil) do
    %{
      reason: reason,
      trigger_identity: event.identity,
      claim: claim,
      digest: digest,
      budget_gate_state: budget_gate_state
    }
  end
end
