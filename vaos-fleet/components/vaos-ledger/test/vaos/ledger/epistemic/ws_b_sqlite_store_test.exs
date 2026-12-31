defmodule Vaos.Ledger.Epistemic.WsBSqliteStoreTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger
  alias Vaos.Ledger.Epistemic.SqliteStore

  @server :ws_b_sqlite_ledger

  setup do
    path = Path.join(System.tmp_dir!(), "ws_b_sqlite_#{:rand.uniform(999_999_999)}.db")

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      for suffix <- ["", "-wal", "-shm"], do: File.rm(path <> suffix)
    end)

    %{path: path}
  end

  test "full round-trip through the SQLite store", %{path: path} do
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    claim = Ledger.add_claim([title: "SQLite claim", statement: "stored in sqlite"], @server)

    Ledger.add_evidence(
      [claim_id: claim.id, summary: "db proof", direction: :support, strength: 0.8],
      @server
    )

    assert File.exists?(path)
    Ledger.stop(@server)

    {:ok, _} = Ledger.start_link(path: path, name: @server)
    assert {:ok, found} = Ledger.get_claim(claim.id, @server)
    assert found.title == "SQLite claim"
    assert found.confidence > 0.5
    assert [%{summary: "db proof"}] = Ledger.evidence_for_claim(claim.id, @server)
    Ledger.stop(@server)
  end

  test "mutations append belief_events rows in the SQLite store", %{path: path} do
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    claim = Ledger.add_claim([title: "Events", statement: "e"], @server)
    Ledger.add_evidence([claim_id: claim.id, summary: "ev", direction: :support], @server)
    Ledger.stop(@server)

    events = SqliteStore.belief_events(path)
    assert length(events) >= 2
    assert Enum.all?(events, &(&1.event_type == "state_saved"))
    assert Enum.all?(events, &is_binary(&1.saved_at))
  end

  test "a .sqlite path also selects the SQLite store" do
    path = Path.join(System.tmp_dir!(), "ws_b_sqlite_#{:rand.uniform(999_999_999)}.sqlite")
    server = :ws_b_sqlite_ledger_2
    {:ok, _} = Ledger.start_link(path: path, name: server)
    Ledger.add_claim([title: "Alt ext", statement: "s"], server)
    Ledger.stop(server)
    assert SqliteStore.belief_events(path) != []

    if pid = GenServer.whereis(server), do: GenServer.stop(pid)
    for suffix <- ["", "-wal", "-shm"], do: File.rm(path <> suffix)
  end
end
