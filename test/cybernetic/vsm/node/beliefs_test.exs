defmodule Cybernetic.VSM.Node.BeliefsTest do
  @moduledoc """
  Producing-S1 build, step 2.5: the per-node belief seam.
  A node's beliefs live in the shared BeliefSet store
  under its namespace prefix — `"<namespace>:<key>"` —
  and the namespace is the node's `belief_namespace`
  when configured, else its node_id. The store itself is
  untouched; the seam is the only new surface.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config

  @server :node_beliefs_test

  setup do
    start_supervised!({BeliefSet, [name: @server, node_id: "beliefs-test"]})
    :ok
  end

  defp opts, do: [server: @server]

  defp config(overrides \\ %{}) do
    struct!(
      Config,
      Map.merge(
        %{
          node_id: "sdlc/alpha",
          parent_id: "root",
          workload: Cybernetic.Workloads.SDLC,
          purpose: "sdlc:alpha"
        },
        overrides
      )
    )
  end

  test "the namespace derives from node_id when belief_namespace is unset" do
    assert Beliefs.namespace(config()) == "sdlc/alpha"
    assert Beliefs.namespace(config(%{belief_namespace: "custom-ns"})) == "custom-ns"
    assert Beliefs.namespace(config(%{belief_namespace: ""})) == "sdlc/alpha"
  end

  test "put/read round-trips through the store under the prefixed key" do
    cfg = config()

    assert :ok = Beliefs.put(cfg, "review:pr-1", %{verdict: :approve}, opts())
    assert {:ok, %{verdict: :approve}} = Beliefs.read(cfg, "review:pr-1", opts())

    # The store itself holds the prefixed id — the seam is
    # a prefix discipline, not a private store.
    assert {:ok, %{value: %{verdict: :approve}}} =
             BeliefSet.get("sdlc/alpha:review:pr-1", server: @server)
  end

  test "an explicit belief_namespace replaces the node_id prefix" do
    cfg = config(%{belief_namespace: "shared-ns"})

    assert :ok = Beliefs.put(cfg, :finding, "x", opts())
    assert {:ok, %{value: "x"}} = BeliefSet.get("shared-ns:finding", server: @server)
    assert {:error, :not_found} = BeliefSet.get("sdlc/alpha:finding", server: @server)
  end

  test "read of a missing key is a not_found, and read_all strips the prefix" do
    cfg = config()

    assert {:error, :not_found} = Beliefs.read(cfg, "nope", opts())
    assert :ok = Beliefs.put(cfg, "a", 1, opts())
    assert :ok = Beliefs.put(cfg, "b", 2, opts())

    assert {:ok, all} = Beliefs.read_all(cfg, opts())
    assert all == %{"a" => 1, "b" => 2}
  end

  test "delta returns only this namespace's entries" do
    cfg = config()
    other = config(%{node_id: "sdlc/beta", purpose: "sdlc:beta"})

    assert :ok = Beliefs.put(cfg, "mine", 1, opts())
    assert :ok = Beliefs.put(other, "theirs", 2, opts())

    assert {:ok, delta} = Beliefs.delta(cfg, 0, opts())
    ids = Enum.map(delta.entries, & &1.id)
    assert ids == ["sdlc/alpha:mine"]
  end

  test "isolation: one node's beliefs are invisible to another node" do
    alpha = config()
    beta = config(%{node_id: "sdlc/beta", purpose: "sdlc:beta"})

    assert :ok = Beliefs.put(alpha, "triage:issue-1", %{priority: :high}, opts())

    assert {:error, :not_found} = Beliefs.read(beta, "triage:issue-1", opts())
    assert {:ok, %{}} = Beliefs.read_all(beta, opts())
    assert {:ok, %{"triage:issue-1" => %{priority: :high}}} = Beliefs.read_all(alpha, opts())
  end

  test "with no store running, the seam answers unavailable instead of crashing" do
    # A dedicated name nothing starts: the call exits in
    # GenServer and the seam converts it to an error tuple.
    missing = [server: :no_such_belief_store]

    assert {:error, :belief_store_unavailable} = Beliefs.put(config(), "k", "v", missing)
    assert {:error, :belief_store_unavailable} = Beliefs.read(config(), "k", missing)
    assert {:error, :belief_store_unavailable} = Beliefs.read_all(config(), missing)
  end
end
