defmodule Cybernetic.Trust.BundledLedgerTest do
  @moduledoc """
  Stream F: the real bundled vaos-ledger (d49adf2c, local
  path dependency) behind the library adapter, with a temp
  store path -- no stub, no fake ledger. Plus the
  default-off supervision decision.
  """

  use ExUnit.Case, async: false

  alias Cybernetic.Trust.{Attack, Evidence}
  alias Cybernetic.Trust.Ledger.{Library, Supervision}

  @now ~U[2026-12-10 14:00:00Z]

  setup do
    name = :"bundled_ledger_#{System.unique_integer([:positive])}"

    path =
      Path.join(
        System.tmp_dir!(),
        "vaos_fleet_ledger_#{System.unique_integer([:positive])}.json"
      )

    start_supervised!({Vaos.Ledger.Epistemic.Ledger, path: path, name: name})

    on_exit(fn ->
      for suffix <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    {:ok, client} = Library.new(%{server: name})
    %{client: client, name: name, path: path}
  end

  defp supported_claim(client, title) do
    {:ok, claim} =
      Library.register_claim(client, %{
        title: title,
        statement: "The probe result holds.",
        metadata: %{"trigger_identity" => "fleet:v1:owner/repo:issues:7:v1"}
      })

    {:ok, _evidence} =
      Library.register_evidence(client, claim.id, %Evidence{
        summary: "Probe supported it cleanly",
        direction: :support,
        strength: 1.0
      })

    claim
  end

  test "the bundled ledger is present, not refused as unbundled", %{client: client} do
    assert client.ledger_module == Vaos.Ledger.Epistemic.Ledger
    assert {:ok, _client} = Library.new(%{server: client.server})
  end

  test "supported claim passes the real consistency gate", %{client: client} do
    claim = supported_claim(client, "Cleanly supported")
    assert :ok = Library.consistency_gate(client, claim.id)

    assert {:ok, digest} = Library.digest(client, [], @now)
    assert [entry] = digest.proposes
    assert entry.claim_id == claim.id
    assert entry.status == :supported
    assert entry.consistency_gate == :pass
    assert digest.needs_you == []
  end

  test "open attack blocks the real gate", %{client: client} do
    claim = supported_claim(client, "Attacked")

    assert {:ok, attack} =
             Library.register_attack(client, claim.id, %Attack{
               description: "Ingress validation may block the flow",
               attack_kind: :undermine,
               severity: 0.1
             })

    assert {:blocked, reasons} = Library.consistency_gate(client, claim.id)
    assert {:open_attack, attack.id} in reasons
  end

  test "contradicting evidence blocks as unresolved contradiction", %{client: client} do
    claim = supported_claim(client, "Contested")

    assert {:ok, _} =
             Library.register_evidence(client, claim.id, %Evidence{
               summary: "Counter-probe contradicted it",
               direction: :contradict,
               strength: 0.6
             })

    assert {:blocked, reasons} = Library.consistency_gate(client, claim.id)
    assert :unresolved_contradiction in reasons
  end

  test "unknown claim is a plain not_found", %{client: client} do
    assert {:error, :not_found} = Library.consistency_gate(client, "missing")
  end

  test "supervision is empty by default and refuses an enabled config without a path" do
    assert Supervision.children() == []
    assert Supervision.children(enabled: false, ledger_path: "/tmp/x.json") == []
    assert_raise ArgumentError, fn -> Supervision.children(enabled: true) end

    assert [spec] = Supervision.children(enabled: true, ledger_path: "/tmp/x.json")
    assert spec.restart == :permanent

    assert {Vaos.Ledger.Epistemic.Ledger, :start_link, [[path: "/tmp/x.json", name: _]]} =
             spec.start

    # The ledger OTP application is not auto-started.
    refute :vaos_ledger in Enum.map(Application.started_applications(), &elem(&1, 0))
  end
end
