defmodule Vaos.Ledger.Epistemic.WsBGenerationsTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  @server :ws_b_generations_ledger

  setup do
    path = Path.join(System.tmp_dir!(), "ws_b_gen_#{:rand.uniform(999_999_999)}.json")

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      for suffix <- ["", ".tmp", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    %{path: path}
  end

  test "persists rotate up to 3 generations and restore_generation/2 rolls back", %{
    path: path
  } do
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    c1 = Ledger.add_claim([title: "One", statement: "1"], @server)
    Ledger.add_claim([title: "Two", statement: "2"], @server)
    Ledger.add_claim([title: "Three", statement: "3"], @server)
    Ledger.add_claim([title: "Four", statement: "4"], @server)

    assert File.exists?(path <> ".gen1")
    assert File.exists?(path <> ".gen2")
    assert File.exists?(path <> ".gen3")
    assert length(Ledger.list_claims(@server)) == 4
    Ledger.stop(@server)

    # gen1 is the state before the last persist: 3 claims.
    assert :ok = Ledger.restore_generation(path, 1)
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    titles = Ledger.list_claims(@server) |> Enum.map(& &1.title) |> Enum.sort()
    assert titles == ["One", "Three", "Two"]
    assert {:ok, _} = Ledger.get_claim(c1.id, @server)
    Ledger.stop(@server)
  end

  test "restore_generation/2 errors cleanly for a missing generation", %{path: path} do
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    Ledger.add_claim([title: "One", statement: "1"], @server)
    Ledger.stop(@server)
    assert {:error, _} = Ledger.restore_generation(path, 3)
    assert {:error, _} = Ledger.restore_generation(path, 9)
  end
end
