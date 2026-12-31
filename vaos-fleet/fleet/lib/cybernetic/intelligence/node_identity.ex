defmodule Cybernetic.Intelligence.NodeIdentity do
  @moduledoc """
  The stable, config-derived node identity for this node.

  Phase 5 (Cluster 3, G3): BeliefSet's entry stamps, its
  `version_clock` keys, and its snapshot row are all addressed by
  node identity, so the identity must be deterministic across
  restarts of the same named node. It is:

  - `:cybernetic, :node_id` from config when set, else
  - `"node_\#{Node.self()}"`.

  `Cybernetic.Intelligence.Utils.generate_node_id/0` is NOT used
  here: it appends 4 random bytes per call, re-minting the node's
  identity on every boot — a snapshot keyed by it could never be
  found again, and dead incarnations would accumulate as clock
  keys and stamp tie-breakers (WC review H8 / advisory A4).
  """

  @doc "This node's stable identity string."
  @spec id() :: String.t()
  def id do
    Application.get_env(:cybernetic, :node_id) || "node_#{Node.self()}"
  end
end
