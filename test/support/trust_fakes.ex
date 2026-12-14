defmodule Cybernetic.Trust.FakeKernel do
  @moduledoc """
  Hermetic `Cybernetic.Trust.Kernel` for tests: real
  declarations and fingerprints, obviously fake ephemeral
  tokens, and a verifier with the kernel's refusal shapes.
  Issuance, verification, and confirmation each carry a
  distinct audit reference, as the kernel's do. Modes:
  `:ok`, `:expired`, `:wrong_fingerprint`,
  `:confirmation_failure` (whose reason deliberately embeds
  the fake token, so tests prove the loop scrubs it), and
  `:unaudited_issuance` (a transport that issued without a
  reference — the HTTP transport refuses one).
  """

  @behaviour Cybernetic.Trust.Kernel

  alias Cybernetic.Trust.{AuditRef, Credential, Kernel}

  def start_link(opts \\ []) do
    Agent.start_link(fn ->
      %{mode: Keyword.get(opts, :mode, :ok), now: Keyword.fetch!(opts, :now), calls: []}
    end)
  end

  def calls(pid), do: Agent.get(pid, &Enum.reverse(&1.calls))

  @impl Kernel
  def declare_intent(pid, intent) do
    record(pid, :declare_intent)
    Kernel.declare(intent)
  end

  @impl Kernel
  def obtain_credential(pid, %{intent: intent, fingerprint: fingerprint}) do
    record(pid, :obtain_credential)
    state = Agent.get(pid, & &1)

    issued_at =
      if state.mode == :expired, do: DateTime.add(state.now, -120, :second), else: state.now

    fingerprint =
      if state.mode == :wrong_fingerprint, do: String.duplicate("0", 64), else: fingerprint

    {:ok,
     %Credential{
       token: "fake-ephemeral-test-token-#{System.unique_integer([:positive])}",
       token_id: "fake-token-#{System.unique_integer([:positive])}",
       agent_id: intent.agent_id,
       fingerprint: fingerprint,
       issued_at: issued_at,
       expires_at: DateTime.add(issued_at, Credential.ttl_seconds(), :second),
       audit_ref: if(state.mode == :unaudited_issuance, do: nil, else: audit_ref("issuance"))
     }}
  end

  @impl Kernel
  def verify_credential(pid, credential, fingerprint, now) do
    record(pid, :verify_credential)

    case Credential.check_claims(credential, fingerprint, now) do
      :ok -> {:ok, audit_ref("verification")}
      {:error, _reason} = error -> error
    end
  end

  @impl Kernel
  def record_audit(pid, credential, _attrs) do
    record(pid, :record_audit)

    if Agent.get(pid, & &1.mode) == :confirmation_failure do
      {:error, {:kernel_unreachable, "confirmation failed for " <> credential.token}}
    else
      {:ok, audit_ref("confirmation")}
    end
  end

  defp audit_ref(entry) do
    %AuditRef{
      audit_id: "fake-#{entry}-audit-#{System.unique_integer([:positive])}",
      attestation: String.duplicate(String.first(entry), 64),
      signature: "fake-#{entry}-signature"
    }
  end

  defp record(pid, call), do: Agent.update(pid, &%{&1 | calls: [call | &1.calls]})
end

defmodule Cybernetic.Trust.FakeLedger do
  @moduledoc """
  Hermetic `Cybernetic.Trust.Ledger` for tests, speaking the
  ledger's gate shapes: a contradicting item or an open
  attack blocks, and a claim carrying either beside support
  stands contested.
  """

  @behaviour Cybernetic.Trust.Ledger

  alias Cybernetic.Trust.{Claim, Digest}

  def start_link do
    Agent.start_link(fn -> %{claims: %{}, evidence: [], attacks: [], seq: 0, calls: []} end)
  end

  def calls(pid), do: Agent.get(pid, &Enum.reverse(&1.calls))

  @impl Cybernetic.Trust.Ledger
  def register_claim(pid, attrs) do
    Agent.get_and_update(pid, fn state ->
      seq = state.seq + 1

      claim = %Claim{
        id: "claim_fake_#{seq}",
        title: attrs.title,
        statement: attrs.statement,
        tags: Map.get(attrs, :tags, []),
        metadata: Map.get(attrs, :metadata, %{})
      }

      state = %{state | seq: seq, claims: Map.put(state.claims, claim.id, claim)}
      {{:ok, claim}, record(state, :register_claim)}
    end)
  end

  @impl Cybernetic.Trust.Ledger
  def register_evidence(pid, claim_id, evidence) do
    evidence = %{
      evidence
      | id: "evid_fake_#{System.unique_integer([:positive])}",
        claim_id: claim_id
    }

    Agent.update(pid, fn state ->
      record(%{state | evidence: [evidence | state.evidence]}, :register_evidence)
    end)

    {:ok, evidence}
  end

  @impl Cybernetic.Trust.Ledger
  def register_attack(pid, claim_id, attack) do
    attack = %{attack | id: "atk_fake_#{System.unique_integer([:positive])}", claim_id: claim_id}

    Agent.update(pid, fn state ->
      record(%{state | attacks: [attack | state.attacks]}, :register_attack)
    end)

    {:ok, attack}
  end

  @impl Cybernetic.Trust.Ledger
  def consistency_gate(pid, claim_id) do
    Agent.update(pid, &record(&1, :consistency_gate))
    gate(Agent.get(pid, & &1), claim_id)
  end

  @impl Cybernetic.Trust.Ledger
  def digest(pid, action_records, now) do
    state = Agent.get(pid, & &1)

    rows =
      Enum.map(state.claims, fn {_id, claim} ->
        claim = %{claim | status: status(state, claim.id)}

        %{
          claim: claim,
          gate: gate(state, claim.id),
          next_move: %{
            action_type: :collect_counterevidence,
            expected_information_gain: 0.64,
            priority: "next",
            reason: "fake EIG move"
          }
        }
      end)

    {:ok, Digest.project(rows, action_records, now)}
  end

  defp gate(state, claim_id) do
    contradiction =
      if Enum.any?(state.evidence, &(&1.claim_id == claim_id and &1.direction == :contradict)) do
        [:unresolved_contradiction]
      else
        []
      end

    attacks =
      for attack <- state.attacks, attack.claim_id == claim_id, attack.status == :open do
        {:open_attack, attack.id}
      end

    case contradiction ++ attacks do
      [] -> :ok
      reasons -> {:blocked, reasons}
    end
  end

  defp status(state, claim_id) do
    support? = Enum.any?(state.evidence, &(&1.claim_id == claim_id and &1.direction == :support))

    cond do
      gate(state, claim_id) != :ok and support? -> :contested
      support? -> :supported
      true -> :proposed
    end
  end

  defp record(state, call), do: %{state | calls: [call | state.calls]}
end

defmodule Cybernetic.Trust.LedgerLibraryStub do
  @moduledoc """
  A stub speaking vaos-ledger's own shapes (keyword attrs
  in, struct-like maps out, `consistency_pass/2` verdicts),
  so the library adapter's mapping is tested without the
  library. State lives in an Agent passed as the server.
  """

  def start_link do
    Agent.start_link(fn -> %{claims: [], attacks: []} end)
  end

  def add_claim(attrs, server) do
    claim = %{
      id: "claim_stub_1",
      title: Keyword.fetch!(attrs, :title),
      statement: Keyword.fetch!(attrs, :statement),
      status: :supported,
      confidence: 0.9,
      tags: Keyword.get(attrs, :tags, []),
      metadata: Keyword.get(attrs, :metadata, %{})
    }

    Agent.update(server, &%{&1 | claims: [claim | &1.claims]})
    claim
  end

  def add_evidence(attrs, _server) do
    %{
      id: "evid_stub_1",
      claim_id: Keyword.fetch!(attrs, :claim_id),
      summary: Keyword.fetch!(attrs, :summary),
      direction: Keyword.get(attrs, :direction),
      strength: Keyword.get(attrs, :strength),
      source_type: Keyword.get(attrs, :source_type),
      source_ref: Keyword.get(attrs, :source_ref),
      metadata: %{}
    }
  end

  def add_attack(attrs, server) do
    attack = %{
      id: "atk_stub_1",
      claim_id: Keyword.fetch!(attrs, :claim_id),
      description: Keyword.fetch!(attrs, :description),
      attack_kind: Keyword.get(attrs, :attack_kind),
      target_kind: Keyword.get(attrs, :target_kind),
      target_id: Keyword.get(attrs, :target_id),
      severity: Keyword.get(attrs, :severity),
      status: :open,
      metadata: %{}
    }

    Agent.update(server, &%{&1 | attacks: [attack | &1.attacks]})
    attack
  end

  def consistency_pass(claim_id, server) do
    case Agent.get(server, & &1.attacks) do
      [] -> :ok
      attacks -> {:blocked, Enum.map(attacks, &{:open_attack, &1.id})}
    end
    |> then(fn verdict -> if claim_id == "missing", do: {:error, :not_found}, else: verdict end)
  end

  def list_claims(server), do: Agent.get(server, & &1.claims)
end

defmodule Cybernetic.Trust.ControllerStub do
  @moduledoc "The ledger Controller's decision shape, for the digest's EIG fold."

  def decide(_server) do
    %{
      primary_action: %{
        claim_id: "claim_stub_1",
        action_type: :triage_attack,
        expected_information_gain: 0.75,
        priority: "now",
        reason: "Open attacks are unresolved falsifiers."
      },
      backlog: []
    }
  end
end
