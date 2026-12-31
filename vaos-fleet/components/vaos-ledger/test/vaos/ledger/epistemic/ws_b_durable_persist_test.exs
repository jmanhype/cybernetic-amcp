defmodule Vaos.Ledger.Epistemic.WsBDurablePersistTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  @server :ws_b_durable_ledger

  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "ws_b_durable_#{:rand.uniform(999_999_999)}.json"
      )

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      File.rm(path)
      File.rm(path <> ".tmp")
    end)

    %{path: path}
  end

  test "persist round-trips through a restart and leaves no tmp file", %{path: path} do
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    claim = Ledger.add_claim([title: "Durable", statement: "Survives restart"], @server)
    Ledger.add_evidence([claim_id: claim.id, summary: "proof", direction: :support], @server)
    assert File.exists?(path)
    refute File.exists?(path <> ".tmp")
    Ledger.stop(@server)

    {:ok, _} = Ledger.start_link(path: path, name: @server)
    assert {:ok, found} = Ledger.get_claim(claim.id, @server)
    assert found.title == "Durable"
    assert length(Ledger.evidence_for_claim(claim.id, @server)) == 1
    Ledger.stop(@server)
  end
end
