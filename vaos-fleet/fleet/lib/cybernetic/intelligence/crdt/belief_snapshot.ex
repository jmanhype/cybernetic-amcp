defmodule Cybernetic.Intelligence.CRDT.BeliefSnapshot do
  @moduledoc """
  The persistence row for a BeliefSet node (Phase 5 §4.4):
  one snapshot per stable node id. The `snapshot` column is
  the node's own `:erlang.term_to_binary` payload (beliefs,
  version clock, delta index) — written and read only by
  `Cybernetic.Intelligence.CRDT.BeliefSet` itself.
  """
  use Ecto.Schema

  @primary_key {:node_id, :string, autogenerate: false}
  schema "belief_snapshots" do
    field(:snapshot, :binary)
    field(:write_version, :integer)
    field(:index_seq, :integer)

    timestamps(type: :utc_datetime_usec)
  end
end
