defmodule Vaos.Ledger.Epistemic.IntegrationFixesTest do
  @moduledoc """
  Integration fixes applied by the coordinator after merging the
  parallel workstreams:

  - WS-A item 35: `attack_kind` must round-trip through persistence
    (deserialize_attack wiring) and be settable via add_attack.
  - WS-C note: `add_claim` dropped `:status`, making archived claims
    impossible to create through the public API.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    if pid = GenServer.whereis(Ledger) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end

    path = Path.join(System.tmp_dir!(), "ledger_integration_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      if pid = GenServer.whereis(Ledger) do
        try do
          GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end
      end

      File.rm(path)
      Enum.each(Path.wildcard(path <> ".gen*"), &File.rm/1)
    end)

    %{path: path}
  end

  test "attack_kind is settable via add_attack and survives reload", %{path: path} do
    claim = Ledger.add_claim(title: "T", statement: "S")

    attack =
      Ledger.add_attack(
        claim_id: claim.id,
        description: "attacks the premise",
        attack_kind: :undermine,
        severity: 0.7
      )

    assert attack.attack_kind == :undermine

    GenServer.stop(Ledger)
    {:ok, _} = Ledger.start_link(path: path)

    [reloaded] = Ledger.attacks_for_claim(claim.id)
    assert reloaded.attack_kind == :undermine
  end

  test "add_claim honours an explicit :status (archived claims via the API)" do
    claim = Ledger.add_claim(title: "Old", statement: "S", status: :archived)
    assert claim.status == :archived

    {:ok, fetched} = Ledger.get_claim(claim.id)
    assert fetched.status == :archived
  end
end
