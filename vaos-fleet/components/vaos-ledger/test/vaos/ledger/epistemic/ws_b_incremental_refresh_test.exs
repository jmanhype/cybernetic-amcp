defmodule Vaos.Ledger.Epistemic.WsBIncrementalRefreshTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  @server :ws_b_incremental_ledger

  setup do
    path =
      Path.join(System.tmp_dir!(), "ws_b_incr_#{:rand.uniform(999_999_999)}.json")

    {:ok, _} = Ledger.start_link(path: path, name: @server)

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      File.rm(path)
    end)

    %{path: path}
  end

  test "adding evidence to claim A does not touch claim B" do
    a = Ledger.add_claim([title: "A", statement: "a"], @server)
    b = Ledger.add_claim([title: "B", statement: "b"], @server)

    {:ok, b_before} = Ledger.get_claim(b.id, @server)

    Ledger.add_evidence(
      [claim_id: a.id, summary: "for A only", direction: :support, strength: 0.9],
      @server
    )

    {:ok, b_after} = Ledger.get_claim(b.id, @server)
    assert b_after.updated_at == b_before.updated_at
    assert b_after.confidence == b_before.confidence
    assert b_after.status == b_before.status

    # And claim A itself was refreshed by its own mutation.
    {:ok, a_after} = Ledger.get_claim(a.id, @server)
    assert a_after.confidence > 0.5
  end

  test "adding a claim does not touch an existing claim" do
    b = Ledger.add_claim([title: "B", statement: "b"], @server)
    {:ok, b_before} = Ledger.get_claim(b.id, @server)
    Ledger.add_claim([title: "Other", statement: "o"], @server)
    {:ok, b_after} = Ledger.get_claim(b.id, @server)
    assert b_after.updated_at == b_before.updated_at
    assert b_after.confidence == b_before.confidence
  end

  test "explicit save does not refresh unrelated claims" do
    b = Ledger.add_claim([title: "B", statement: "b"], @server)
    {:ok, b_before} = Ledger.get_claim(b.id, @server)
    assert :ok = Ledger.save(@server)
    {:ok, b_after} = Ledger.get_claim(b.id, @server)
    assert b_after.updated_at == b_before.updated_at
    assert b_after.confidence == b_before.confidence
  end
end
