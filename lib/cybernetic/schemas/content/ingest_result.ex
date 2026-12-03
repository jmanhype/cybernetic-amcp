defmodule Cybernetic.Schemas.Content.IngestResult do
  @moduledoc """
  Ecto schema for `ingest_results` (Phase 4 §4, gate G5).

  Oban discards `perform`'s return value and its job row cannot
  supply `container_id`, `bytes_ingested`, `duration_ms`, or a
  `:skipped` status (verified against the pinned Oban 2.20.2
  `Oban.Job` field set — probe P5). This table is where queued
  ingest results live: one row per Oban job, keyed by the job id
  as a string, written by `Cybernetic.Workers.IngestWorker` inside
  `perform`. It is the durable half of `Ingest.get_job/2`; the
  Oban row is the live overlay and is Pruner-bounded.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :string, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_id: String.t(),
          status: String.t(),
          container_id: String.t() | nil,
          bytes_ingested: integer(),
          error: String.t() | nil,
          duration_ms: integer()
        }

  schema "ingest_results" do
    field(:tenant_id, :string)
    field(:status, :string)
    field(:container_id, :string)
    field(:bytes_ingested, :integer, default: 0)
    field(:error, :string)
    field(:duration_ms, :integer, default: 0)

    timestamps()
  end

  @doc "Changeset for writing a result row."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(result, attrs) do
    result
    |> cast(attrs, [
      :id,
      :tenant_id,
      :status,
      :container_id,
      :bytes_ingested,
      :error,
      :duration_ms
    ])
    |> validate_required([:id, :tenant_id, :status])
    |> validate_inclusion(:status, ["success", "failed", "skipped"])
  end
end
