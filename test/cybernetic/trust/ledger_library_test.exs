defmodule Cybernetic.Trust.Ledger.LibraryTest do
  @moduledoc """
  The in-process ledger adapter against a stub speaking
  vaos-ledger's proper-and-whole shapes (592ab45, merged
  to master as d49adf2c). The library is
  not a fleet dependency in this build; shape-tested only.
  """

  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{Attack, ControllerStub, Evidence, LedgerLibraryStub}
  alias Cybernetic.Trust.Ledger.Library

  @now ~U[2026-12-09 21:30:00Z]

  setup do
    {:ok, server} = LedgerLibraryStub.start_link()

    {:ok, client} =
      Library.new(%{
        server: server,
        ledger_module: LedgerLibraryStub,
        controller_module: ControllerStub
      })

    %{client: client}
  end

  test "an unbundled ledger is a plain refusal, not a crash" do
    assert {:error, :vaos_ledger_not_bundled} =
             Library.new(%{ledger_module: Cybernetic.Trust.NoSuchLedger})
  end

  test "claim, evidence, attack, gate, and digest map at the boundary", %{client: client} do
    assert {:ok, claim} =
             Library.register_claim(client, %{
               title: "Guard leaks home paths",
               statement: "The marker set lacks /home/.",
               metadata: %{"trigger_identity" => "fleet:v1:owner/repo:issues:7:v1"}
             })

    assert claim.status == :supported

    assert {:ok, evidence} =
             Library.register_evidence(client, claim.id, %Evidence{
               summary: "Probe leaked all three shapes",
               direction: :support,
               strength: 0.95,
               source_type: "code_execution"
             })

    assert evidence.claim_id == claim.id
    assert :ok = Library.consistency_gate(client, claim.id)

    assert {:ok, attack} =
             Library.register_attack(client, claim.id, %Attack{
               description: "Ingress validation blocks the machine-generated flow",
               attack_kind: :undermine
             })

    assert {:blocked, [{:open_attack, attack_id}]} = Library.consistency_gate(client, claim.id)
    assert attack_id == attack.id
    assert {:error, :not_found} = Library.consistency_gate(client, "missing")

    assert {:ok, digest} = Library.digest(client, [], @now)
    assert digest.did == []
    assert digest.proposes == []
    assert [entry] = digest.needs_you
    assert entry.claim_id == claim.id
    assert entry.consistency_gate == :blocked
    assert entry.block_reasons == [%{kind: :open_attack, attack_id: attack.id}]
    assert entry.trigger_identity == "fleet:v1:owner/repo:issues:7:v1"
    assert entry.next_move.action_type == :triage_attack
    assert entry.next_move.expected_information_gain == 0.75
  end
end
