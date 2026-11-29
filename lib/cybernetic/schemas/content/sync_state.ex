defmodule Cybernetic.Schemas.Content.SyncState do
  @moduledoc """
  Ecto schema for the `sync_states` table (Phase 4 §3.1, decision D1).

  One row per {connector, tenant, instance} holds the durable continuation
  state for incremental sync: a sync token (Contentful), a start page
  token (Google Drive), or a timestamp watermark (the timestamp
  connectors). Written and read only through `Cybernetic.Content.SyncLedger`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "sync_states" do
    field(:connector, :string)
    field(:tenant_id, :string)
    field(:instance, :string)
    field(:continuation, :map, default: %{})
    field(:last_result, :map)
    field(:last_sync_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  @required_fields ~w(connector tenant_id instance)a
  @optional_fields ~w(continuation last_result last_sync_at)a

  @doc """
  Creates a changeset for a sync state row.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(state, attrs) do
    state
    |> cast(attrs, @required_fields ++ @optional_fields)
    |> validate_required(@required_fields)
    |> unique_constraint([:connector, :tenant_id, :instance],
      name: :sync_states_connector_tenant_instance_index
    )
  end
end
