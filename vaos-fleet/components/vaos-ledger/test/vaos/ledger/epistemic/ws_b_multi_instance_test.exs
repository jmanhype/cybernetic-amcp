defmodule Vaos.Ledger.Epistemic.WsBMultiInstanceTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  @a :ws_b_instance_a
  @b :ws_b_instance_b

  setup do
    dir = System.tmp_dir!()
    path_a = Path.join(dir, "ws_b_a_#{:rand.uniform(999_999_999)}.json")
    path_b = Path.join(dir, "ws_b_b_#{:rand.uniform(999_999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path_a, name: @a)
    {:ok, _} = Ledger.start_link(path: path_b, name: @b)

    on_exit(fn ->
      for s <- [@a, @b], pid = GenServer.whereis(s), do: GenServer.stop(pid)
      File.rm(path_a)
      File.rm(path_b)
    end)

    %{path_a: path_a, path_b: path_b}
  end

  test "two named instances run concurrently without interference" do
    ca = Ledger.add_claim([title: "Only A", statement: "a"], @a)
    cb = Ledger.add_claim([title: "Only B", statement: "b"], @b)

    Ledger.add_evidence([claim_id: ca.id, summary: "ea", direction: :support], @a)

    assert [only_a] = Ledger.list_claims(@a)
    assert only_a.id == ca.id
    assert [only_b] = Ledger.list_claims(@b)
    assert only_b.id == cb.id
    assert Ledger.evidence_for_claim(cb.id, @b) == []
    assert {:error, :not_found} = Ledger.get_claim(ca.id, @b)
    assert {:error, :not_found} = Ledger.get_claim(cb.id, @a)
  end

  test "stopping one instance leaves the other fully functional" do
    Ledger.add_claim([title: "B claim", statement: "b"], @b)
    Ledger.stop(@a)
    assert GenServer.whereis(@a) == nil
    assert [%{title: "B claim"}] = Ledger.list_claims(@b)
    Ledger.add_claim([title: "B2", statement: "b2"], @b)
    assert length(Ledger.list_claims(@b)) == 2
  end

  test "an instance restarted from its path reloads only its own state", %{path_a: path_a} do
    ca = Ledger.add_claim([title: "A persisted", statement: "a"], @a)
    Ledger.add_claim([title: "B persisted", statement: "b"], @b)
    Ledger.stop(@a)
    {:ok, _} = Ledger.start_link(path: path_a, name: @a)
    assert [%{id: id}] = Ledger.list_claims(@a)
    assert id == ca.id
  end
end
