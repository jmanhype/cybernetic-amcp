defmodule Cybernetic.Repo.Migrations.CreateBeliefSnapshots do
  @moduledoc """
  Phase 5 §4.4 (WC gate G3): the `belief_snapshots` table —
  one row per stable BeliefSet node id, holding the node's
  snapshot payload (beliefs, version clock, delta index) plus
  its two counters. Written write-through on local mutation,
  on a 60 s timer for merge-learned state, and at terminate;
  read best-effort at init.
  """
  use Ecto.Migration

  def change do
    create table(:belief_snapshots, primary_key: false) do
      add(:node_id, :string, primary_key: true)
      add(:snapshot, :binary, null: false)
      add(:write_version, :integer, null: false)
      add(:index_seq, :integer, null: false)

      timestamps(type: :utc_datetime_usec)
    end
  end
end
