# Verification probe P4 — closing-audit charge 4: SemanticContainer
# post-create mutations were ETS-only at 07d0c17 (update_metadata /
# attach_capabilities / set_policy wrote :ets.insert, no Repo write —
# mutations lost on restart). After-state: create -> mutate x3 ->
# process restart -> rehydrated container carries all three mutations;
# the row's derived fields (indexed_at / embedding_model / status) are
# byte-identical before and after the mutations (partial-column update).
# Harness mirrors the branch's own mutations test (SQL Sandbox shared
# mode; Repo-up precondition stated in design §4/G4).
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @2c1610b)
alias Cybernetic.Content.SemanticContainer
alias Cybernetic.Repo
alias Cybernetic.Schemas.Content.SemanticContainer, as: ContainerRow

{:ok, _} = Application.ensure_all_started(:cybernetic)
{:ok, _} = Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

checks = Agent.start_link(fn -> [] end) |> elem(1)

check = fn name, cond, detail ->
  Agent.update(checks, &[{name, cond} | &1])
  IO.puts("CHECK #{name}: #{if cond, do: "PASS", else: "FAIL"} — #{detail}")
end

tenant = "verify-#{System.unique_integer([:positive])}"
name = :"verify_container_#{System.unique_integer([:positive])}"
{:ok, pid} = SemanticContainer.start_link(name: name)

{:ok, container} = SemanticContainer.create(name, "verification durability content", tenant, [])
IO.inspect(container.id, label: "created container id")

row_before = Repo.get(ContainerRow, container.id)
check.("create wrote the pgvector row", row_before != nil, "row present")

{:ok, _} = SemanticContainer.update_metadata(name, container.id, %{"origin" => "verify-pass"})
{:ok, _} = SemanticContainer.attach_capabilities(name, container.id, ["cap:verify"])
{:ok, _} = SemanticContainer.set_policy(name, container.id, "policy:verify")

row_after = Repo.get(ContainerRow, container.id)

check.(
  "mutations reached the durable row",
  row_after.metadata["origin"] == "verify-pass" and "cap:verify" in row_after.capabilities and
    row_after.policy == "policy:verify",
  "metadata=#{inspect(row_after.metadata)} capabilities=#{inspect(row_after.capabilities)} policy=#{inspect(row_after.policy)}"
)

check.(
  "derived fields byte-identical after mutations",
  row_after.indexed_at == row_before.indexed_at and
    row_after.embedding_model == row_before.embedding_model and
    row_after.status == row_before.status,
  "indexed_at #{inspect(row_before.indexed_at)} -> #{inspect(row_after.indexed_at)}; model #{inspect(row_before.embedding_model)} -> #{inspect(row_after.embedding_model)}; status #{row_before.status} -> #{row_after.status}"
)

# Restart the container process: state must rehydrate from the row.
GenServer.stop(pid)
{:ok, pid2} = SemanticContainer.start_link(name: name)

case SemanticContainer.get(name, container.id) do
  {:ok, found} ->
    check.(
      "mutations SURVIVE restart (rehydrated)",
      found.metadata["origin"] == "verify-pass" and "cap:verify" in found.capabilities and
        found.policy == "policy:verify",
      "metadata=#{inspect(found.metadata)} capabilities=#{inspect(found.capabilities)} policy=#{inspect(found.policy)}"
    )

  other ->
    check.("mutations SURVIVE restart (rehydrated)", false, inspect(other))
end

GenServer.stop(pid2)

results = Agent.get(checks, & &1) |> Enum.reverse()
failed = Enum.filter(results, fn {_, ok} -> not ok end)
IO.puts("\nPROBE_RESULT: #{length(results) - length(failed)}/#{length(results)} checks pass")
if failed != [], do: IO.puts("FAILURES: #{inspect(Enum.map(failed, &elem(&1, 0)))}")
IO.puts("DONE")
