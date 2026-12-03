defmodule Cybernetic.Content.PgvectorStoreTest.FailingProvider do
  @moduledoc "Embedding provider that always fails (Phase 4 bar (e))."
  def embed(_text, _opts), do: {:error, :provider_down}
end

defmodule Cybernetic.Content.PgvectorStoreTest do
  @moduledoc """
  Phase 4 §7 branch-4 bars: pgvector is the primary store.

  P4 (extended): durability bars need Repo access from a
  long-lived GenServer. test_helper starts the Repo under SQL
  Sandbox :manual mode; these tests switch it to shared mode so
  the container server's own queries run on the test's
  connection. Sandbox rollback keeps tests isolated.
  """
  use ExUnit.Case, async: false
  @moduletag :db_required

  import Ecto.Query

  alias Cybernetic.Content.PgvectorStoreTest.FailingProvider
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Intelligence.Embeddings
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.SemanticContainer, as: ContainerRow
  alias Cybernetic.Storage

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    tenant = "p4-#{System.unique_integer([:positive])}"
    name = :"p4_container_#{System.unique_integer([:positive])}"
    {:ok, pid} = SemanticContainer.start_link(name: name)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    %{tenant: tenant, server: name, pid: pid}
  end

  test "bar (a): create survives a server restart — get and search still find it", %{
    tenant: tenant,
    server: name,
    pid: pid
  } do
    {:ok, container} =
      SemanticContainer.create(name, "durable content survives restarts", tenant, [])

    GenServer.stop(pid)
    {:ok, pid2} = SemanticContainer.start_link(name: name)
    on_exit(fn -> if Process.alive?(pid2), do: GenServer.stop(pid2) end)

    assert {:ok, found} = SemanticContainer.get(name, container.id)
    assert found.content_hash == container.content_hash

    assert {:ok, results} =
             SemanticContainer.search_similar(name, "durable content survives", tenant_id: tenant)

    assert Enum.any?(results, fn {id, _} -> id == container.id end)
  end

  test "bar (b): pgvector probe — Repo query order equals API order", %{
    tenant: tenant,
    server: name
  } do
    {:ok, _} = SemanticContainer.create(name, "alpha beta gamma delta", tenant, [])
    {:ok, _} = SemanticContainer.create(name, "omega sigma theta kappa", tenant, [])
    {:ok, _} = SemanticContainer.create(name, "alpha beta", tenant, [])

    {:ok, query_embedding} = Embeddings.embed("alpha beta gamma")
    vector = Pgvector.new(query_embedding)

    repo_ids =
      Repo.all(
        from(c in ContainerRow,
          where: c.tenant_id == ^tenant and c.status == "indexed",
          order_by: fragment("embedding <=> ?", ^vector),
          select: c.id
        )
      )

    assert {:ok, results} =
             SemanticContainer.search_similar(name, "alpha beta gamma", tenant_id: tenant)

    assert Enum.map(results, &elem(&1, 0)) == repo_ids
  end

  test "bar (c) + bar-drift 2(b): delete removes the Repo row, the ETS entry and the blob", %{
    tenant: tenant,
    server: name
  } do
    {:ok, container} =
      SemanticContainer.create(name, "purge me everywhere", tenant,
        metadata: %{source: "pgvector-test", source_id: "c-1"}
      )

    path = "#{tenant}/#{container.content_hash}.blob"
    assert {:ok, _} = Storage.exists?(tenant, path)
    assert Repo.get(ContainerRow, container.id)

    assert :ok = SemanticContainer.delete(name, container.id)

    assert Repo.get(ContainerRow, container.id) == nil
    assert {:error, :not_found} = SemanticContainer.get(name, container.id)
    assert {:ok, false} = Storage.exists?(tenant, path)
    assert {:ok, []} = SemanticContainer.find_by_source(name, tenant, "pgvector-test", "c-1")
  end

  test "bar (d): HNSW.Index is not booted in the application tree" do
    assert Process.whereis(Cybernetic.Intelligence.HNSW.Index) == nil
  end

  test "bar (e): provider failure — NULL-embedding failed row, gettable, unsearchable", %{
    tenant: tenant,
    server: name
  } do
    original = Application.get_env(:cybernetic, :embeddings)

    Application.put_env(
      :cybernetic,
      :embeddings,
      Keyword.put(original, :provider, FailingProvider)
    )

    on_exit(fn -> Application.put_env(:cybernetic, :embeddings, original) end)

    assert {:ok, container} = SemanticContainer.create(name, "no embedding today", tenant, [])
    assert container.embedding == nil

    # Restore the working provider: the bar is about the stored
    # row's exclusion from search, and the query itself needs an
    # embedding to run.
    Application.put_env(:cybernetic, :embeddings, original)

    row = Repo.get(ContainerRow, container.id)
    assert row.status == "failed"
    assert row.embedding == nil
    assert row.indexed_at == nil

    assert {:ok, _} = SemanticContainer.get(name, container.id)

    assert {:ok, results} =
             SemanticContainer.search_similar(name, "no embedding today", tenant_id: tenant)

    refute Enum.any?(results, fn {id, _} -> id == container.id end)
  end

  test "bar (f): dimension mismatch is refused before any Repo write", %{
    tenant: tenant,
    server: name
  } do
    original = Application.get_env(:cybernetic, :embeddings)
    Application.put_env(:cybernetic, :embeddings, Keyword.put(original, :dimensions, 32))
    on_exit(fn -> Application.put_env(:cybernetic, :embeddings, original) end)

    assert {:error, :dimension_mismatch} =
             SemanticContainer.create(name, "sixty four dims into thirty two", tenant, [])

    count =
      Repo.one(from(c in ContainerRow, where: c.tenant_id == ^tenant, select: count(c.id)))

    assert count == 0
  end

  test "bar (g): two tenants hold identical content under one content_cid each", %{
    server: name
  } do
    tenant_a = "p4a-#{System.unique_integer([:positive])}"
    tenant_b = "p4b-#{System.unique_integer([:positive])}"

    assert {:ok, a} = SemanticContainer.create(name, "identical content", tenant_a, [])
    assert {:ok, b} = SemanticContainer.create(name, "identical content", tenant_b, [])
    assert a.content_hash == b.content_hash
    assert a.id != b.id

    rows =
      Repo.all(
        from(c in ContainerRow,
          where: c.content_cid == ^a.content_hash,
          select: c.tenant_id
        )
      )

    assert Enum.sort(rows) == Enum.sort([tenant_a, tenant_b])
  end

  test "P4 cost: boot-load rehydration over 1,000 rows stays interactive" do
    tenant = "p4bulk-#{System.unique_integer([:positive])}"
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    vector = List.duplicate(0.01, 64)

    rows =
      for i <- 1..1_000 do
        %{
          id: "#{tenant}:bulk#{i}",
          tenant_id: tenant,
          content_cid: "bulkcid#{i}-#{tenant}",
          content_type: "text/plain",
          embedding: vector,
          status: "indexed",
          indexed_at: now,
          content_size: 10,
          metadata: %{},
          inserted_at: now,
          updated_at: now
        }
      end

    {1_000, _} = Repo.insert_all(ContainerRow, rows)

    name = :"p4_bulk_#{System.unique_integer([:positive])}"
    {elapsed_us, {:ok, pid}} = :timer.tc(fn -> SemanticContainer.start_link(name: name) end)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert elapsed_us < 5_000_000
    assert {:ok, _} = SemanticContainer.get(name, "#{tenant}:bulk500")
  end
end
