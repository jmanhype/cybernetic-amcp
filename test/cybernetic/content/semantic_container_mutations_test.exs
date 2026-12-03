defmodule Cybernetic.Content.SemanticContainerMutationsTest do
  @moduledoc """
  Mop-up M5 (Q-04) bars: SemanticContainer's three mutations
  (update_metadata / attach_capabilities / set_policy) write through to
  the pgvector row as partial-column updates on create's failure policy.

  Repo-up bars run the SQL Sandbox in shared mode (Phase 4 harness
  discipline): the container server's own queries run on the test's
  connection, and the restart bar's Repo-up precondition is that the
  Repo is started and the container's row is present. The degraded-mode
  bar runs without a sandbox checkout, where attempt_repo reports
  :unavailable — the named, lossy-by-design mode.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.SemanticContainer, as: ContainerRow

  setup do
    tenant = "mopup-#{System.unique_integer([:positive])}"
    name = :"mopup_container_#{System.unique_integer([:positive])}"
    {:ok, pid} = SemanticContainer.start_link(name: name)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    %{tenant: tenant, server: name, pid: pid}
  end

  defp checkout! do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
  end

  defp restart!(pid, name) do
    GenServer.stop(pid)
    {:ok, pid2} = SemanticContainer.start_link(name: name)
    on_exit(fn -> if Process.alive?(pid2), do: GenServer.stop(pid2) end)
    pid2
  end

  @tag :db_required
  test "bar (b): mutations survive a server restart (Repo up, row present)", %{
    tenant: tenant,
    server: name,
    pid: pid
  } do
    checkout!()

    {:ok, container} = SemanticContainer.create(name, "mutation durability content", tenant, [])
    assert Repo.get(ContainerRow, container.id)

    assert {:ok, _} =
             SemanticContainer.update_metadata(name, container.id, %{"origin" => "mopup"})

    assert {:ok, _} = SemanticContainer.attach_capabilities(name, container.id, ["cap:read"])
    assert {:ok, _} = SemanticContainer.set_policy(name, container.id, "policy:gold")

    restart!(pid, name)

    assert {:ok, found} = SemanticContainer.get(name, container.id)
    assert found.metadata["origin"] == "mopup"
    assert "cap:read" in found.capabilities
    assert found.policy == "policy:gold"
  end

  @tag :db_required
  test "bar (c): a mutation never re-derives indexed_at / embedding_model / status", %{
    tenant: tenant,
    server: name
  } do
    checkout!()

    {:ok, container} = SemanticContainer.create(name, "derived fields content", tenant, [])
    before = Repo.get(ContainerRow, container.id)
    assert before

    assert {:ok, _} = SemanticContainer.update_metadata(name, container.id, %{"k" => "v"})
    assert {:ok, _} = SemanticContainer.attach_capabilities(name, container.id, ["cap:x"])
    assert {:ok, _} = SemanticContainer.set_policy(name, container.id, "policy:p")

    after_row = Repo.get(ContainerRow, container.id)
    assert after_row.indexed_at == before.indexed_at
    assert after_row.embedding_model == before.embedding_model
    assert after_row.status == before.status
    # And the mutated columns really did change
    assert after_row.metadata["k"] == "v"
    assert "cap:x" in after_row.capabilities
    assert after_row.policy == "policy:p"
  end

  @tag :db_required
  test "bar (d): a forced Repo failure replies {:error, ...} and ETS keeps the old value", %{
    tenant: tenant,
    server: name
  } do
    checkout!()

    {:ok, container} =
      SemanticContainer.create(name, "forced failure content", tenant, [])

    assert {:ok, _} = SemanticContainer.update_metadata(name, container.id, %{"stable" => "yes"})

    # Force every UPDATE on the table to raise, inside the sandbox
    # transaction (rolled back at test end). No further Repo reads in
    # this test: the aborted transaction is the price of the forcing,
    # and the remaining assertions are ETS-only.
    Repo.query!("""
    CREATE OR REPLACE FUNCTION mopup_fail_update() RETURNS trigger AS $$
    BEGIN RAISE EXCEPTION 'mopup forced update failure'; END;
    $$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER mopup_fail_update BEFORE UPDATE ON semantic_containers
    FOR EACH ROW EXECUTE FUNCTION mopup_fail_update()
    """)

    assert {:error, _} =
             SemanticContainer.update_metadata(name, container.id, %{"stable" => "no"})

    assert {:ok, found} = SemanticContainer.get(name, container.id)
    assert found.metadata["stable"] == "yes"
  end

  @tag :db_required
  test "first persist of a degraded-created container is the full-row write", %{
    tenant: tenant,
    server: name
  } do
    # No checkout yet: create runs ETS-only (Repo unavailable to the
    # server), so no row exists.
    {:ok, container} = SemanticContainer.create(name, "degraded create content", tenant, [])

    checkout!()
    assert Repo.get(ContainerRow, container.id) == nil

    # The mutation's persist finds no row and performs the
    # create-equivalent full-row write (design §4's stated exception),
    # carrying the mutation with it.
    assert {:ok, _} = SemanticContainer.update_metadata(name, container.id, %{"late" => "bound"})

    row = Repo.get(ContainerRow, container.id)
    assert row
    assert row.metadata["late"] == "bound"
  end

  test "bar (e): degraded mode — Repo unavailable mutation is ETS-only, warned, and lost on restart",
       %{
         tenant: tenant,
         server: name,
         pid: pid
       } do
    # No sandbox checkout in this test: attempt_repo reports
    # :unavailable for the server's queries.
    {:ok, container} = SemanticContainer.create(name, "degraded mutation content", tenant, [])

    log =
      capture_log(fn ->
        assert {:ok, updated} =
                 SemanticContainer.update_metadata(name, container.id, %{"mode" => "degraded"})

        assert updated.metadata["mode"] == "degraded"
      end)

    assert log =~ "Repo unavailable"
    assert log =~ "will not survive restart"

    # ETS holds the mutation for this instance...
    assert {:ok, found} = SemanticContainer.get(name, container.id)
    assert found.metadata["mode"] == "degraded"

    # ...and a restart loses the container entirely: nothing was ever
    # written through. Named in the design as lossy-by-design in this
    # mode, pinned here so it stays a tested behaviour.
    restart!(pid, name)
    assert {:error, :not_found} = SemanticContainer.get(name, container.id)
  end
end
