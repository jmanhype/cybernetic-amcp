defmodule Cybernetic.Trust.LoopTest do
  @moduledoc """
  The trust loop end to end, hermetically: event → claim →
  consistency gate → credential → bounded action record →
  digest, plus every governance refusal. Fakes speak the
  kernel's and ledger's shapes; fingerprints are real.
  """

  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{Attack, Config, Event, Evidence, FakeKernel, FakeLedger, Intent, Loop}
  alias Cybernetic.VSM.Node.Mandate

  @now ~U[2026-12-09 21:30:00Z]
  @identity "fleet:v1:owner/repo:issues:7:v1"

  defp event(overrides \\ []) do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "owner/repo:reviewer",
        item_id: 7,
        kind: :reviewer,
        repo: "owner/repo",
        strength: :explicit
      })

    {:ok, intent} =
      Intent.new(%{
        agent_id: "vaos-fleet",
        action: "github.issue.comment",
        resource: "owner/repo",
        parameters: %{"issue" => "7"},
        description: "Post the bounded review finding"
      })

    struct(
      %Event{
        identity: @identity,
        repo: "owner/repo",
        sender: "owner",
        title: "Guard leaks home paths",
        statement: "The marker set lacks /home/, /var/, and drive paths.",
        intent: intent,
        mandate: mandate,
        evidence: [
          %Evidence{
            summary: "Probe leaked all three shapes; fixed guard blocked all",
            direction: :support,
            strength: 0.95,
            source_type: "code_execution"
          }
        ]
      },
      overrides
    )
  end

  defp opts(kernel, ledger, overrides \\ []) do
    Keyword.merge(
      [
        enabled: true,
        kernel: {FakeKernel, kernel},
        ledger: {FakeLedger, ledger},
        owner: "owner",
        global_stop: false,
        now: @now
      ],
      overrides
    )
  end

  setup do
    {:ok, kernel} = FakeKernel.start_link(now: @now)
    {:ok, ledger} = FakeLedger.start_link()
    %{kernel: kernel, ledger: ledger}
  end

  test "the flag is off by default, and a disabled run touches nothing", %{
    kernel: kernel,
    ledger: ledger
  } do
    assert Config.enabled?() == false

    assert {:error, :trust_loop_disabled} =
             Loop.run(event(), opts(kernel, ledger, enabled: false))

    assert FakeKernel.calls(kernel) == []
    assert FakeLedger.calls(ledger) == []
  end

  test "happy path: claim, gate, credential, bounded action, audit, digest", %{
    kernel: kernel,
    ledger: ledger
  } do
    test_pid = self()

    perform = fn credential, context ->
      send(test_pid, {:performed, credential.token_id, context.claim.id})
      {:ok, "comment-1"}
    end

    assert {:ok, result} = Loop.run(event(), opts(kernel, ledger, perform: perform))
    assert_received {:performed, _token_id, claim_id}
    assert claim_id == result.claim.id

    record = result.action_record
    assert record.status == :performed
    assert record.result_ref == "comment-1"
    assert record.trigger_identity == @identity
    assert record.promotion == :human_only
    assert record.auto_merge == false
    assert record.credential.ttl_seconds == 60

    # The full chain in one artifact: three distinct entries,
    # and the credential's own reference stays issuance — the
    # confirmation never overwrites it.
    chain = record.audit_chain
    assert %{status: :recorded, audit_ref: issuance} = chain.issuance
    assert %{status: :recorded, audit_ref: verification} = chain.verification
    assert %{status: :recorded, audit_ref: confirmation} = chain.confirmation
    assert issuance.audit_id =~ "fake-issuance-audit-"
    assert verification.audit_id =~ "fake-verification-audit-"
    assert confirmation.audit_id =~ "fake-confirmation-audit-"

    assert [issuance, verification, confirmation]
           |> Enum.map(& &1.audit_id)
           |> Enum.uniq()
           |> length() == 3

    assert record.credential.audit_ref == issuance
    assert record.intent.parameters["trigger_identity"] == @identity
    assert record.intent.parameters["claim_id"] == result.claim.id
    assert record.intent.parameters["mandate_kind"] == "reviewer"
    assert record.intent.fingerprint == record.credential.intent_fingerprint
    assert record.mandate.kind == :reviewer

    assert result.digest.did == [record]
    assert [proposed] = result.digest.proposes
    assert proposed.claim_id == result.claim.id
    assert proposed.consistency_gate == :pass
    assert result.digest.needs_you == []

    # No token anywhere in what the loop returns.
    refute inspect(result) =~ "fake-ephemeral-test-token"

    assert FakeKernel.calls(kernel) == [
             :declare_intent,
             :obtain_credential,
             :verify_credential,
             :record_audit
           ]
  end

  test "without perform, the loop ends at an authorized unperformed record", %{
    kernel: kernel,
    ledger: ledger
  } do
    assert {:ok, result} = Loop.run(event(), opts(kernel, ledger))
    record = result.action_record
    assert record.status == :authorized_unperformed

    # Issuance and verification stand recorded; the missing
    # confirmation is a typed absence, not a gap or a nil.
    assert %{status: :recorded, audit_ref: issuance} = record.audit_chain.issuance
    assert %{status: :recorded, audit_ref: verification} = record.audit_chain.verification
    assert record.audit_chain.confirmation == %{status: :not_performed}
    assert issuance.audit_id =~ "fake-issuance-audit-"
    assert verification.audit_id =~ "fake-verification-audit-"
    assert issuance.audit_id != verification.audit_id
    assert record.credential.audit_ref == issuance
    refute inspect(result) =~ "fake-ephemeral-test-token"
    refute :record_audit in FakeKernel.calls(kernel)
  end

  test "a confirmation failure after perform keeps the chain, typed and token-free", %{
    ledger: ledger
  } do
    {:ok, kernel} = FakeKernel.start_link(now: @now, mode: :confirmation_failure)
    perform = fn _credential, _context -> {:ok, "comment-1"} end

    assert {:error, {:audit_record_failed, reason, record}} =
             error = Loop.run(event(), opts(kernel, ledger, perform: perform))

    # The action happened and the record says so, with
    # issuance and verification intact beside the failure.
    assert record.status == :performed
    assert record.result_ref == "comment-1"
    assert %{status: :recorded, audit_ref: issuance} = record.audit_chain.issuance
    assert %{status: :recorded, audit_ref: verification} = record.audit_chain.verification
    assert record.audit_chain.confirmation == %{status: :failed, reason: reason}
    assert issuance.audit_id =~ "fake-issuance-audit-"
    assert verification.audit_id =~ "fake-verification-audit-"
    assert record.credential.audit_ref == issuance
    assert record.promotion == :human_only
    assert record.auto_merge == false

    # The fake's reason deliberately embeds the token; neither
    # the error nor the record may carry it out.
    assert {:kernel_unreachable, message} = reason
    assert message =~ "[redacted]"
    refute inspect(error) =~ "fake-ephemeral-test-token"
  end

  test "a token handed back by the executor never enters the record", %{
    kernel: kernel,
    ledger: ledger
  } do
    perform = fn credential, _context -> {:ok, "comment-" <> credential.token} end

    assert {:ok, result} = Loop.run(event(), opts(kernel, ledger, perform: perform))
    assert result.action_record.result_ref == "comment-[redacted]"
    refute inspect(result) =~ "fake-ephemeral-test-token"
  end

  test "an issuance without a reference is typed, never silently absent", %{ledger: ledger} do
    {:ok, kernel} = FakeKernel.start_link(now: @now, mode: :unaudited_issuance)

    assert {:ok, result} = Loop.run(event(), opts(kernel, ledger))
    assert result.action_record.audit_chain.issuance == %{status: :not_provided}
    assert %{status: :recorded} = result.action_record.audit_chain.verification
    assert result.action_record.credential.audit_ref == nil
  end

  test "a contested claim is blocked at the gate; the kernel is never asked", %{
    kernel: kernel,
    ledger: ledger
  } do
    contested =
      event(
        attacks: [
          %Attack{
            description: "Ingress validation blocks the machine-generated flow",
            attack_kind: :undermine,
            severity: 0.5
          }
        ]
      )

    test_pid = self()
    perform = fn _credential, _context -> send(test_pid, :performed) && {:ok, "never"} end

    assert {:blocked, block} = Loop.run(contested, opts(kernel, ledger, perform: perform))
    assert {:consistency_gate, [{:open_attack, _attack_id}]} = block.reason
    assert block.claim.id
    assert [entry] = block.digest.needs_you
    assert entry.status == :contested
    assert entry.consistency_gate == :blocked
    assert block.digest.did == []
    assert FakeKernel.calls(kernel) == []
    refute_received :performed
  end

  test "contradicting evidence blocks as an unresolved contradiction", %{
    kernel: kernel,
    ledger: ledger
  } do
    event =
      event(
        evidence: [
          %Evidence{summary: "Probe supported it", direction: :support, strength: 0.9},
          %Evidence{
            summary: "Caller analysis weakened it",
            direction: :contradict,
            strength: 0.65
          }
        ]
      )

    assert {:blocked, block} = Loop.run(event, opts(kernel, ledger))
    assert block.reason == {:consistency_gate, [:unresolved_contradiction]}
    assert FakeKernel.calls(kernel) == []
  end

  test "an expired credential refuses the action", %{ledger: ledger} do
    {:ok, kernel} = FakeKernel.start_link(now: @now, mode: :expired)
    test_pid = self()
    perform = fn _credential, _context -> send(test_pid, :performed) && {:ok, "never"} end

    assert {:blocked, block} = Loop.run(event(), opts(kernel, ledger, perform: perform))
    assert block.reason == {:credential_refused, :credential_expired}
    assert block.digest.did == []
    refute_received :performed
  end

  test "a wrong-fingerprint credential refuses the action", %{ledger: ledger} do
    {:ok, kernel} = FakeKernel.start_link(now: @now, mode: :wrong_fingerprint)
    test_pid = self()
    perform = fn _credential, _context -> send(test_pid, :performed) && {:ok, "never"} end

    assert {:blocked, block} = Loop.run(event(), opts(kernel, ledger, perform: perform))
    assert block.reason == {:credential_refused, :fingerprint_mismatch}
    refute_received :performed
  end

  test "global stop and a non-owner originator block before assessment", %{
    kernel: kernel,
    ledger: ledger
  } do
    assert {:blocked, %{reason: :global_stop, claim: nil}} =
             Loop.run(event(), opts(kernel, ledger, global_stop: true))

    assert {:blocked, %{reason: :not_owner_originated, claim: nil}} =
             Loop.run(event(sender: "some-bot[bot]"), opts(kernel, ledger))

    assert FakeLedger.calls(ledger) == []
    assert FakeKernel.calls(kernel) == []
  end

  test "the mandate is revalidated every run, and its repo must match", %{
    kernel: kernel,
    ledger: ledger
  } do
    base = event()
    widened = %{base.mandate | budget: Map.put(base.mandate.budget, :max_turns, 999)}

    assert {:error, {:invalid_mandate, :budget_exceeds_caps}} =
             Loop.run(%{base | mandate: widened}, opts(kernel, ledger))

    assert {:error, :mandate_repo_mismatch} =
             Loop.run(
               %{base | mandate: %{base.mandate | repo: "other/repo"}},
               opts(kernel, ledger)
             )

    assert FakeLedger.calls(ledger) == []
  end

  test "the budget gate may refuse before any credential", %{kernel: kernel, ledger: ledger} do
    budget_gate = fn _mandate -> {:error, :daily_cap_reached} end

    assert {:blocked, block} = Loop.run(event(), opts(kernel, ledger, budget_gate: budget_gate))
    assert block.reason == {:budget_gate, :daily_cap_reached}
    assert block.claim.id
    assert FakeKernel.calls(kernel) == []
  end

  test "required options are named, not defaulted into danger", %{kernel: kernel, ledger: ledger} do
    options = opts(kernel, ledger) |> Keyword.delete(:global_stop)
    assert {:error, {:missing_option, :global_stop}} = Loop.run(event(), options)
  end
end
