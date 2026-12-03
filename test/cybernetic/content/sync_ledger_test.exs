defmodule Cybernetic.Content.SyncLedgerTest do
  @moduledoc """
  Phase 4 branch 1 bars (c), (d), (e): the SyncLedger (§3.1, D1, G9).
  """
  use ExUnit.Case, async: false
  @moduletag :db_required

  alias Cybernetic.Content.SyncLedger
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.SyncState

  @connector Cybernetic.Content.Connectors.WordPress

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok
  end

  test "bar (c): commit -> fetch round-trips a token and a watermark" do
    assert :none = SyncLedger.fetch(@connector, "tenant-a", "inst-1")

    assert :ok =
             SyncLedger.commit(@connector, "tenant-a", "inst-1", %{"sync_token" => "tok-1"}, %{
               created: 3
             })

    assert {:ok, %{"sync_token" => "tok-1"}} = SyncLedger.fetch(@connector, "tenant-a", "inst-1")

    assert :ok =
             SyncLedger.commit(
               @connector,
               "tenant-a",
               "inst-1",
               %{"watermark" => "2026-01-01T00:00:00Z"},
               %{created: 0}
             )

    assert {:ok, %{"watermark" => "2026-01-01T00:00:00Z"}} =
             SyncLedger.fetch(@connector, "tenant-a", "inst-1")
  end

  test "bar (c): two instances of one connector under one tenant do not collide" do
    state_a = %{base_url: "https://site-a.example.com"}
    state_b = %{base_url: "https://site-b.example.com"}

    refute SyncLedger.instance(state_a, []) == SyncLedger.instance(state_b, [])

    assert :ok =
             SyncLedger.commit_for(
               @connector,
               state_a,
               [tenant_id: "tenant-a"],
               %{
                 "watermark" => "a"
               },
               %{}
             )

    assert :ok =
             SyncLedger.commit_for(
               @connector,
               state_b,
               [tenant_id: "tenant-a"],
               %{
                 "watermark" => "b"
               },
               %{}
             )

    assert {:ok, %{"watermark" => "a"}} =
             SyncLedger.fetch_for(@connector, state_a, tenant_id: "tenant-a")

    assert {:ok, %{"watermark" => "b"}} =
             SyncLedger.fetch_for(@connector, state_b, tenant_id: "tenant-a")

    # An explicit :instance opt overrides derivation and is stable.
    assert "named" = SyncLedger.instance(state_a, instance: "named")
  end

  test "bar (d): a failed-sync commit writes no continuation" do
    assert :ok =
             SyncLedger.commit(@connector, "tenant-a", "inst-1", %{"sync_token" => "good"}, %{
               created: 1
             })

    assert :ok =
             SyncLedger.commit(
               @connector,
               "tenant-a",
               "inst-1",
               %{"sync_token" => "must-not-stick"},
               %{status: :failed, error: "http 500"}
             )

    assert {:ok, %{"sync_token" => "good"}} = SyncLedger.fetch(@connector, "tenant-a", "inst-1")

    # The failed attempt is still recorded.
    row =
      Repo.get_by(SyncState,
        connector: Atom.to_string(@connector),
        tenant_id: "tenant-a",
        instance: "inst-1"
      )

    assert row.last_result["status"] == "failed"
    assert row.last_sync_at != nil
  end

  test "bar (e): nil tenant is refused and writes nothing" do
    assert {:error, :no_tenant_id} = SyncLedger.fetch(@connector, nil, "inst-1")
    assert {:error, :no_tenant_id} = SyncLedger.commit(@connector, nil, "inst-1", %{}, %{})

    assert Repo.aggregate(SyncState, :count) == 0
  end
end
