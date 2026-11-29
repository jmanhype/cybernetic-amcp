defmodule Cybernetic.Repo.Migrations.CreateIngestResults do
  @moduledoc """
  Phase 4 §4 (gate G5): the `ingest_results` table.

  Oban discards perform's return value, so queued ingest results
  persist here — one row per Oban job, keyed by the job id as a
  string. Written by Cybernetic.Workers.IngestWorker inside
  perform; read by Ingest.get_job/2, which merges this durable
  record with the Pruner-bounded Oban overlay.
  """
  use Ecto.Migration

  def change do
    create table(:ingest_results, primary_key: false) do
      add :id, :string, primary_key: true
      add :tenant_id, :string, null: false
      add :status, :string, null: false
      add :container_id, :string
      add :bytes_ingested, :integer, null: false, default: 0
      add :error, :text
      add :duration_ms, :integer, null: false, default: 0

      timestamps(type: :utc_datetime_usec)
    end

    create index(:ingest_results, [:tenant_id])
  end
end
