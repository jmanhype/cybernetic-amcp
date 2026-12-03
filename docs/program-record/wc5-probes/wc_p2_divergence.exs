# WC probe P2 — BeliefSet divergence by execution (against code at 06d9f3e)
# Two instances with colliding local counters; deltas exchanged; compare get_all.
alias Cybernetic.Intelligence.CRDT.BeliefSet

{:ok, _} = BeliefSet.start_link(name: :wc_a, node_id: "nodeA")
{:ok, _} = BeliefSet.start_link(name: :wc_b, node_id: "nodeB")

# A: filler add (v1), then add "x" (v2 -> added_at = 2)
:ok = BeliefSet.add("filler", 0, server: :wc_a)
:ok = BeliefSet.add("x", :from_a, server: :wc_a)

# B: add "x" (v1 -> added_at = 1), then remove "x" (v2 -> removed_at = 2)
:ok = BeliefSet.add("x", :from_b, server: :wc_b)
:ok = BeliefSet.remove("x", server: :wc_b)

{:ok, delta_a} = BeliefSet.get_delta(0, server: :wc_a)
{:ok, delta_b} = BeliefSet.get_delta(0, server: :wc_b)

IO.puts("A delta entries: #{inspect(Enum.map(delta_a.entries, &{&1.id, &1.added_at, &1.tombstone, &1.removed_at}))}")
IO.puts("B delta entries: #{inspect(Enum.map(delta_b.entries, &{&1.id, &1.added_at, &1.tombstone, &1.removed_at}))}")

# Exchange both ways (full sync, both directions)
:ok = BeliefSet.merge_delta(delta_b, server: :wc_a)
:ok = BeliefSet.merge_delta(delta_a, server: :wc_b)

a_all = BeliefSet.get_all(server: :wc_a)
b_all = BeliefSet.get_all(server: :wc_b)

IO.puts("A get_all: #{inspect(a_all)}")
IO.puts("B get_all: #{inspect(b_all)}")
IO.puts(if a_all == b_all, do: "RESULT: CONVERGED", else: "RESULT: DIVERGED")

# Second exchange round (idempotence / does a second sync heal it?)
{:ok, delta_a2} = BeliefSet.get_delta(0, server: :wc_a)
{:ok, delta_b2} = BeliefSet.get_delta(0, server: :wc_b)
:ok = BeliefSet.merge_delta(delta_b2, server: :wc_a)
:ok = BeliefSet.merge_delta(delta_a2, server: :wc_b)
a2 = BeliefSet.get_all(server: :wc_a)
b2 = BeliefSet.get_all(server: :wc_b)
IO.puts("After 2nd exchange — A: #{inspect(a2)}  B: #{inspect(b2)}")
IO.puts(if a2 == b2, do: "RESULT2: CONVERGED", else: "RESULT2: STILL DIVERGED")

# Transitivity check (D7): can B serve A's entries via get_delta after merging them?
{:ok, b_delta_after} = BeliefSet.get_delta(0, server: :wc_b)
ids_served_by_b = Enum.map(b_delta_after.entries, & &1.id) |> Enum.sort()
IO.puts("B get_delta(0) entry ids after merging A's delta: #{inspect(ids_served_by_b)}")
IO.puts("B beliefs keys: #{inspect(BeliefSet.get_all(server: :wc_b) |> Map.keys())}")
