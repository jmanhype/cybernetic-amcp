defmodule Cybernetic.Repo.Migrations.CreateSyncStates do
  @moduledoc """
  Create the sync_states table: durable per-{connector, tenant, instance}
  sync continuation state (Phase 4 §3.1, decision D1).

  A sync run's continuation — a Contentful sync token, a Drive start page
  token, or a timestamp watermark — is owned by this table so it survives
  restarts. The `instance` component distinguishes two instances of the
  same connector under one tenant (Phase 4 v2, gate G9).
  """
  use Ecto.Migration

  def change do
    create table(:sync_states, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:connector, :string, null: false)
      add(:tenant_id, :string, null: false)
      add(:instance, :string, null: false)
      add(:continuation, :map, null: false, default: %{})
      add(:last_result, :map)
      add(:last_sync_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(
      unique_index(:sync_states, [:connector, :tenant_id, :instance],
        name: :sync_states_connector_tenant_instance_index
      )
    )
  end
end
