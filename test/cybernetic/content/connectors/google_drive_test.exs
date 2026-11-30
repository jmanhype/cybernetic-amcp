defmodule Cybernetic.Content.Connectors.GoogleDriveTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Google Drive connector. HTTP is stubbed through the Phase 4 WP2
  seam (`:connector_req_plug` + Req.Test) — no live services.

  Two seams are deliberately NOT exercised here, per the WP2 design
  recorded in `Connector.req_plug_opts/0`: Drive's OAuth token refresh
  (so `init/1` cannot run against the stub — state is built directly,
  the same shape the Phase 4 delta-sync tests use) and `download_binary`
  (so `get_content/2`'s content download is out of this file's reach).
  What is covered is the connector's own contract over the stubbed
  transport: connection check, listing/parsing, and the changes walk.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.GoogleDrive

  setup do
    stub = :"gd_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  # A post-OAuth state: access token present and unexpired, so
  # ensure_valid_token/1 never reaches for the (unstubbed) refresh.
  defp state do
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

  defp file(id, name, mime, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => name,
        "mimeType" => mime,
        "size" => "10",
        "modifiedTime" => "2026-01-02T00:00:00.000Z",
        "createdTime" => "2026-01-01T00:00:00.000Z",
        "webViewLink" => "https://drive.test/#{id}",
        "trashed" => false,
        "parents" => ["root"]
      },
      extra
    )
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"user" => %{"displayName" => "Test"}})
    end)

    assert :ok = GoogleDrive.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = GoogleDrive.test_connection(state())
  end

  test "list_content parses files and maps Google mime types to export types", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{
        "files" => [
          file("f1", "Notes.txt", "text/plain"),
          file("f2", "Spec", "application/vnd.google-apps.document")
        ]
      })
    end)

    assert {:ok, [text, doc]} = GoogleDrive.list_content(state())
    assert text.id == "f1"
    assert text.title == "Notes.txt"
    assert text.content_type == "text/plain"
    assert text.url == "https://drive.test/f1"
    assert text.metadata.mime_type == "text/plain"
    assert text.metadata.size == "10"
    assert text.metadata.trashed == false
    assert text.published_at == ~U[2026-01-01 00:00:00.000Z]
    assert text.updated_at == ~U[2026-01-02 00:00:00.000Z]

    assert doc.id == "f2"
    assert doc.content_type == "text/html"
    assert doc.metadata.mime_type == "application/vnd.google-apps.document"
  end

  test "list_content surfaces HTTP errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    assert {:error, {:http_error, 500}} = GoogleDrive.list_content(state())
  end

  test "get_changes returns parsed upserts from the changes walk", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{
        "changes" => [
          %{"fileId" => "f1", "file" => file("f1", "Changed.txt", "text/plain")},
          %{"fileId" => "f9", "removed" => true}
        ],
        "newStartPageToken" => "spt2"
      })
    end)

    assert {:ok, [item]} = GoogleDrive.get_changes(state(), DateTime.utc_now())
    assert item.id == "f1"
    assert item.title == "Changed.txt"
  end

  test "cleanup is a no-op :ok" do
    assert :ok = GoogleDrive.cleanup(state())
  end
end
