# WC probe P2b — simulate the design's D5 fix ({counter, node_id} pair stamps)
# against the same fixture, plus a remove-vs-concurrent-add case.
# Replicates merge_entries/2 logic with pair stamps.

defmodule PairMerge do
  # entry: %{tombstone: bool, added: {counter, node}, removed: {counter, node} | nil, value: term}
  def merge(local, remote) do
    cond do
      local.tombstone and remote.tombstone ->
        if remote.removed > local.removed, do: remote, else: local

      remote.tombstone and not local.tombstone ->
        if remote.removed > local.added, do: remote, else: local

      local.tombstone and not remote.tombstone ->
        if remote.added > local.removed, do: remote, else: local

      remote.added > local.added ->
        remote

      true ->
        local
    end
  end
end

# Fixture from wc_p2: A added x at counter 2 (nodeA); B added x at 1, removed at 2 (nodeB)
a_entry = %{tombstone: false, added: {2, "nodeA"}, removed: nil, value: :from_a}
b_entry = %{tombstone: true, added: {1, "nodeB"}, removed: {2, "nodeB"}, value: :from_b}

on_a = PairMerge.merge(a_entry, b_entry)
on_b = PairMerge.merge(b_entry, a_entry)
IO.puts("pair-fix fixture — on A: #{inspect(on_a.tombstone)}, on B: #{inspect(on_b.tombstone)}")
IO.puts(if on_a == on_b, do: "FIXTURE: CONVERGES under pair stamps", else: "FIXTURE: STILL DIVERGES")

# Remove-vs-concurrent-add: B removes x at its counter 5 WITHOUT having seen
# A's concurrent add at A's counter 3. Pair stamps: removed {5,"nodeB"} vs added {3,"nodeA"}.
add_entry = %{tombstone: false, added: {3, "nodeA"}, removed: nil, value: :concurrent_add}
rem_entry = %{tombstone: true, added: {1, "nodeB"}, removed: {5, "nodeB"}, value: :old}
r1 = PairMerge.merge(add_entry, rem_entry)
r2 = PairMerge.merge(rem_entry, add_entry)
IO.puts("concurrent add {3,A} vs remove {5,B}: winner tombstone? #{r1.tombstone} / #{r2.tombstone}")
IO.puts("(add-wins OR-Set semantics would keep the concurrent add; LWW-by-stamp kills it)")
