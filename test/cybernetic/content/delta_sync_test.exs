defmodule Cybernetic.Content.DeltaSyncTest do
  @moduledoc """
  Phase 4 branch 2 special bars (§7): two consecutive mocked syncs
  carry the derived token (a); deletion fixtures purge, including
  the storage-failure and shared-blob cases (b); a mid-walk failure
  commits no token, for a timestamp connector too (c); watermark
  rules — applied max, empty delta to run start, the WordPress
  boundary second (d); edit supersedes (e); and the nil-server
  fail-fast with its audit entry (f).

  Connector HTTP is stubbed through the WP2 seam
  (`:connector_req_plug` + Req.Test).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Content.Connectors.{Contentful, GoogleDrive, WordPress}
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Content.SyncLedger
  alias Cybernetic.Repo
  alias Cybernetic.Storage
  alias Cybernetic.Storage.Adapters.Memory

  @tenant "tenant-delta"

  defmodule FailingDeleteStorage do
    @moduledoc "Storage adapter whose delete always fails (bar b)."
    alias Cybernetic.Storage.Adapters.Memory

    def put(tenant_id, path, content), do: Memory.put(tenant_id, path, content)
    def get(tenant_id, path), do: Memory.get(tenant_id, path)
    def delete(_tenant_id, _path), do: {:error, :disk_on_fire}
  end

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)

    if Process.whereis(Memory) == nil do
      start_supervised!(Memory)
    end

    Memory.clear()

    previous = Application.get_env(:cybernetic, :storage, [])
    Application.put_env(:cybernetic, :storage, Keyword.put(previous, :adapter, Memory))
    on_exit(fn -> Application.put_env(:cybernetic, :storage, previous) end)

    stub = :"delta_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)

    server = :"delta_sc_#{System.unique_integer([:positive])}"
    start_supervised!({SemanticContainer, [name: server]})

    %{server: server, stub: stub}
  end

  # ----------------------------------------------------------------
  # Fixtures
  # ----------------------------------------------------------------

  defp wp_state do
    {:ok, state} =
      WordPress.init(%{base_url: "https://wp.test", options: [post_types: ["posts"]]})

    state
  end

  defp wp_post(id, content, modified_gmt) do
    post = %{
      "id" => id,
      "title" => %{"rendered" => "Post #{id}"},
      "content" => %{"rendered" => content},
      "date_gmt" => "2026-01-01T00:00:00",
      "link" => "https://wp.test/post-#{id}",
      "slug" => "post-#{id}",
      "status" => "publish",
      "type" => "post"
    }

    if modified_gmt, do: Map.put(post, "modified_gmt", modified_gmt), else: post
  end

  defp cf_state do
    {:ok, state} = Contentful.init(%{api_key: "tok", credentials: %{space_id: "sp1"}})
    state
  end

  defp cf_entry(id, title, updated_at) do
    %{
      "sys" => %{
        "id" => id,
        "type" => "Entry",
        "createdAt" => "2026-01-01T00:00:00.000Z",
        "updatedAt" => updated_at,
        "contentType" => %{"sys" => %{"id" => "article"}}
      },
      "fields" => %{
        "title" => %{"en-US" => title},
        "body" => %{"en-US" => "Body of #{title}"}
      }
    }
  end

  defp drive_state do
    %{
      client_id: "cid",
      client_secret: "secret",
      refresh_token: "rtok",
      access_token: "tok",
      token_expires_at: DateTime.add(DateTime.utc_now(), 3600, :second),
      folder_id: "root",
      include_shared_drives: false,
      page_size: 100,
      start_page_token: "spt1"
    }
  end

  defp drive_file(id, trashed \\ false) do
    %{
      "id" => id,
      "name" => "Doc #{id}",
      "mimeType" => "text/plain",
      "size" => "10",
      "modifiedTime" => "2026-01-02T00:00:00.000Z",
      "createdTime" => "2026-01-01T00:00:00.000Z",
      "webViewLink" => "https://drive.test/#{id}",
      "trashed" => trashed,
      "parents" => []
    }
  end

  defp collect_queries(acc \\ []) do
    receive do
      {:http_req, query} -> collect_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp wp_json(conn, body, total_pages) do
    conn
    |> Plug.Conn.put_resp_header("x-wp-totalpages", Integer.to_string(total_pages))
    |> Req.Test.json(body)
  end

  # ----------------------------------------------------------------
  # Bar (a) — token carry-over
  # ----------------------------------------------------------------

  @tag :db_required
  test "bar (a): second Contentful sync sends the first run's derived token", %{
    server: server,
    stub: stub
  } do
    state = cf_state()

    Req.Test.stub(stub, fn conn ->
      send(self(), {:http_req, conn.query_string})

      cond do
        conn.query_string =~ "initial=true" ->
          Req.Test.json(conn, %{
            "items" => [cf_entry("e1", "One", "2026-01-02T00:00:00.000Z")],
            "nextSyncUrl" =>
              "https://cdn.contentful.com/spaces/sp1/environments/master/sync?sync_token=tok2"
          })

        conn.query_string =~ "sync_token=tok2" ->
          Req.Test.json(conn, %{
            "items" => [],
            "nextSyncUrl" =>
              "https://cdn.contentful.com/spaces/sp1/environments/master/sync?sync_token=tok3"
          })
      end
    end)

    assert {:ok, %{created: 1}} =
             Contentful.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"sync_token" => "tok2"}} =
             SyncLedger.fetch_for(Contentful, state, tenant_id: @tenant)

    assert {:ok, %{created: 0}} =
             Contentful.sync(state, container_server: server, tenant_id: @tenant)

    assert [first, second] = collect_queries()
    assert first =~ "initial=true"
    assert second =~ "sync_token=tok2"
    refute second =~ "initial"
  end

  @tag :db_required
  test "bar (a): second Drive sync starts from the first run's committed token", %{
    server: server,
    stub: stub
  } do
    state = drive_state()

    Req.Test.stub(stub, fn conn ->
      send(self(), {:http_req, conn.query_string})

      cond do
        conn.request_path =~ "/changes" and conn.query_string =~ "pageToken=spt1" ->
          Req.Test.json(conn, %{
            "changes" => [%{"fileId" => "f1", "file" => drive_file("f1")}],
            "newStartPageToken" => "spt2"
          })

        conn.request_path =~ "/changes" and conn.query_string =~ "pageToken=spt2" ->
          Req.Test.json(conn, %{"changes" => [], "newStartPageToken" => "spt3"})

        true ->
          conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
      end
    end)

    # The f1 upsert errors :no_content (download_binary is outside
    # the WP2 seam) — the walk still succeeded, so the token commits.
    assert {:ok, %{errors: [_]}} =
             GoogleDrive.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"start_page_token" => "spt2"}} =
             SyncLedger.fetch_for(GoogleDrive, state, tenant_id: @tenant)

    assert {:ok, _} = GoogleDrive.sync(state, container_server: server, tenant_id: @tenant)

    queries = collect_queries()
    assert Enum.any?(queries, &(&1 =~ "pageToken=spt1"))
    assert List.last(queries) =~ "pageToken=spt2"
  end

  # ----------------------------------------------------------------
  # Bar (b) — deletions purge
  # ----------------------------------------------------------------

  @tag :db_required
  test "bar (b): Contentful DeletedEntry purges container, blob, and source index", %{
    server: server,
    stub: stub
  } do
    state = cf_state()

    Req.Test.stub(stub, fn conn ->
      cond do
        conn.query_string =~ "initial=true" ->
          Req.Test.json(conn, %{
            "items" => [cf_entry("e1", "One", "2026-01-02T00:00:00.000Z")],
            "nextSyncUrl" =>
              "https://cdn.contentful.com/spaces/sp1/environments/master/sync?sync_token=tok2"
          })

        conn.query_string =~ "sync_token=tok2" ->
          Req.Test.json(conn, %{
            "items" => [%{"sys" => %{"id" => "e1", "type" => "DeletedEntry"}}],
            "nextSyncUrl" =>
              "https://cdn.contentful.com/spaces/sp1/environments/master/sync?sync_token=tok3"
          })
      end
    end)

    assert {:ok, %{created: 1}} =
             Contentful.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, [id]} = SemanticContainer.find_by_source(server, @tenant, "contentful", "e1")
    assert {:ok, container} = SemanticContainer.get(server, id)
    blob_path = "containers/#{container.content_hash}"
    assert {:ok, _} = Storage.get(@tenant, blob_path)

    assert {:ok, %{deleted: 1}} =
             Contentful.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, []} = SemanticContainer.find_by_source(server, @tenant, "contentful", "e1")
    assert {:error, :not_found} = SemanticContainer.get(server, id)
    assert {:error, _} = Storage.get(@tenant, blob_path)
  end

  @tag :db_required
  test "bar (b): Drive removed change and trashed file purge their containers", %{
    server: server,
    stub: stub
  } do
    state = drive_state()

    assert {:ok, _} =
             SemanticContainer.create(server, "drive doc one", @tenant,
               metadata: %{source: "google_drive", source_id: "f1"}
             )

    assert {:ok, _} =
             SemanticContainer.create(server, "drive doc two", @tenant,
               metadata: %{source: "google_drive", source_id: "f2"}
             )

    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{
        "changes" => [
          %{"fileId" => "f1", "removed" => true},
          %{"fileId" => "f2", "file" => drive_file("f2", true)}
        ],
        "newStartPageToken" => "spt2"
      })
    end)

    assert {:ok, %{deleted: 2}} =
             GoogleDrive.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, []} = SemanticContainer.find_by_source(server, @tenant, "google_drive", "f1")
    assert {:ok, []} = SemanticContainer.find_by_source(server, @tenant, "google_drive", "f2")
  end

  test "bar (b): a failing storage delete fails the purge and keeps the container", %{
    stub: _stub
  } do
    failing_server = :"delta_sc_fail_#{System.unique_integer([:positive])}"

    start_supervised!(
      Supervisor.child_spec(
        {SemanticContainer, [name: failing_server, storage_adapter: FailingDeleteStorage]},
        id: :delta_failing_sc
      )
    )

    assert {:ok, container} = SemanticContainer.create(failing_server, "fragile", @tenant)

    assert {:error, :disk_on_fire} = SemanticContainer.delete(failing_server, container.id)
    assert {:ok, _} = SemanticContainer.get(failing_server, container.id)
  end

  test "bar (b): shared-blob aliasing is unreachable — container ids are content-addressed",
       %{server: server} do
    # The design's shared-blob fixture presumes two container ids
    # sharing one content_hash in a tenant. Through the public API
    # that state cannot be constructed: the id is derived from
    # tenant + content hash, so identical content under one tenant
    # IS the same container. The refcount-by-lookup guard in
    # delete/1 therefore stands as defence for a state the API
    # cannot produce; what is proven here is the invariant itself
    # plus the single-container blob lifecycle.
    assert {:ok, c1} =
             SemanticContainer.create(server, "shared content", @tenant,
               metadata: %{source: "wordpress", source_id: "s1"}
             )

    assert {:ok, c2} =
             SemanticContainer.create(server, "shared content", @tenant,
               metadata: %{source: "wordpress", source_id: "s2"}
             )

    assert c1.id == c2.id
    blob_path = "containers/#{c1.content_hash}"
    assert {:ok, "shared content"} = Storage.get(@tenant, blob_path)

    assert :ok = SemanticContainer.delete(server, c1.id)
    assert {:error, _} = Storage.get(@tenant, blob_path)
  end

  # ----------------------------------------------------------------
  # Bar (c) — mid-walk failure commits nothing
  # ----------------------------------------------------------------

  @tag :db_required
  test "bar (c): WordPress page-2 failure commits no watermark; next run re-walks", %{
    server: server,
    stub: stub
  } do
    state = wp_state()
    post1 = wp_post(1, "page one", "2026-01-02T03:04:05")
    post2 = wp_post(2, "page two", "2026-01-03T03:04:05")

    Req.Test.stub(stub, fn conn ->
      if conn.query_string =~ "page=2" do
        conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
      else
        wp_json(conn, [post1], 2)
      end
    end)

    assert {:error, {:http_error, 500}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    # No token committed: no ledger row exists for this key at all.
    assert :none = SyncLedger.fetch_for(WordPress, state, tenant_id: @tenant)

    import Ecto.Query

    assert nil ==
             Repo.one(
               from(s in Cybernetic.Schemas.Content.SyncState,
                 where: s.tenant_id == @tenant
               )
             )

    Req.Test.stub(stub, fn conn ->
      if conn.query_string =~ "page=2" do
        wp_json(conn, [post2], 2)
      else
        wp_json(conn, [post1], 2)
      end
    end)

    assert {:ok, %{created: 2}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"watermark" => _}} =
             SyncLedger.fetch_for(WordPress, state, tenant_id: @tenant)
  end

  # ----------------------------------------------------------------
  # Bar (d) — watermark rules
  # ----------------------------------------------------------------

  @tag :db_required
  test "bar (d): watermark is the applied max minus one second (WordPress boundary)", %{
    server: server,
    stub: stub
  } do
    state = wp_state()

    Req.Test.stub(stub, fn conn ->
      wp_json(conn, [wp_post(1, "boundary", "2026-01-02T03:04:05")], 1)
    end)

    assert {:ok, %{created: 1}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"watermark" => watermark}} =
             SyncLedger.fetch_for(WordPress, state, tenant_id: @tenant)

    {:ok, max, _} = DateTime.from_iso8601("2026-01-02T03:04:05Z")
    assert watermark == max |> DateTime.add(-1, :second) |> DateTime.to_iso8601()

    # The boundary item (updated exactly at the max) is strictly
    # after the committed watermark, so it is re-fetched under either
    # reading of modified_after's inclusivity — not lost.
    {:ok, committed, _} = DateTime.from_iso8601(watermark)
    assert DateTime.compare(max, committed) == :gt
  end

  @tag :db_required
  test "bar (d): empty delta and all-nil-updated_at delta commit the run start", %{
    server: server,
    stub: stub
  } do
    state = wp_state()
    before = DateTime.utc_now()

    Req.Test.stub(stub, fn conn -> wp_json(conn, [], 1) end)

    assert {:ok, %{created: 0}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"watermark" => watermark}} =
             SyncLedger.fetch_for(WordPress, state, tenant_id: @tenant)

    {:ok, committed, _} = DateTime.from_iso8601(watermark)
    assert DateTime.compare(committed, before) != :lt
    assert DateTime.compare(committed, DateTime.utc_now()) != :gt

    # All-nil updated_at: applied, excluded from the max, run start commits.
    Req.Test.stub(stub, fn conn -> wp_json(conn, [wp_post(9, "no date", nil)], 1) end)

    assert {:ok, %{created: 1}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, %{"watermark" => watermark2}} =
             SyncLedger.fetch_for(WordPress, state, tenant_id: @tenant)

    {:ok, committed2, _} = DateTime.from_iso8601(watermark2)
    assert DateTime.compare(committed2, committed) == :gt
  end

  # ----------------------------------------------------------------
  # Bar (e) — supersede on edit
  # ----------------------------------------------------------------

  @tag :db_required
  test "bar (e): an edited item supersedes — old id purged, exactly the new id remains", %{
    server: server,
    stub: stub
  } do
    state = wp_state()

    Req.Test.stub(stub, fn conn ->
      wp_json(conn, [wp_post(7, "version one", "2026-01-02T00:00:00")], 1)
    end)

    assert {:ok, %{created: 1}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, [old_id]} = SemanticContainer.find_by_source(server, @tenant, "wordpress", "7")

    Req.Test.stub(stub, fn conn ->
      wp_json(conn, [wp_post(7, "version two", "2026-01-03T00:00:00")], 1)
    end)

    assert {:ok, %{created: 1}} =
             WordPress.sync(state, container_server: server, tenant_id: @tenant)

    assert {:ok, [new_id]} = SemanticContainer.find_by_source(server, @tenant, "wordpress", "7")
    assert new_id != old_id
    assert {:error, :not_found} = SemanticContainer.get(server, old_id)
  end

  # ----------------------------------------------------------------
  # Bar (f) — nil container server
  # ----------------------------------------------------------------

  test "bar (f): no container server — honest error and a zero-count audit entry" do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "delta-audit-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
    end)

    state = wp_state()

    assert {:error, :no_container_server} = WordPress.sync(state, tenant_id: @tenant)

    entries =
      Log.entries_between()
      |> Enum.filter(&(&1["type"] == "content_sync"))

    assert [entry] = entries
    payload = entry["payload"]
    assert payload["connector"] == "wordpress"
    assert payload["created"] == 0
    assert payload["updated"] == 0
    assert payload["deleted"] == 0
    assert payload["token_committed"] == false
    assert payload["error"] == "no_container_server"
  end
end
