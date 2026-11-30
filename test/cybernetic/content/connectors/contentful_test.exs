defmodule Cybernetic.Content.Connectors.ContentfulTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Contentful connector. HTTP is stubbed through the Phase 4 WP2
  seam (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.Contentful

  setup do
    stub = :"cf_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state do
    {:ok, state} = Contentful.init(%{api_key: "tok", credentials: %{space_id: "sp1"}})
    state
  end

  defp entry(id, title, body, updated_at) do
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
        "body" => body
      }
    }
  end

  test "init requires api_key and space_id, and scopes the base URL" do
    assert_raise KeyError, fn -> Contentful.init(%{credentials: %{space_id: "sp1"}}) end
    assert_raise KeyError, fn -> Contentful.init(%{api_key: "tok", credentials: %{}}) end

    state = state()
    assert state.base_url =~ "/spaces/sp1/environments/master"
    assert state.space_id == "sp1"
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, %{"items" => []}) end)
    assert :ok = Contentful.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = Contentful.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :space_not_found} = Contentful.test_connection(state())
  end

  test "list_content parses entries with localized fields", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{
        "items" => [entry("e1", "First Post", "Body one", "2026-01-03T00:00:00.000Z")],
        "includes" => %{}
      })
    end)

    assert {:ok, [item]} = Contentful.list_content(state())
    assert item.id == "e1"
    assert item.title == "First Post"
    assert item.content == "Body one"
    assert item.metadata.content_type_id == "article"
    assert item.updated_at == ~U[2026-01-03 00:00:00.000Z]
  end

  test "get_content parses a single entry and maps 404", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, entry("e9", "Nine", "Body nine", "2026-01-04T00:00:00.000Z"))
    end)

    assert {:ok, item} = Contentful.get_content(state(), "e9")
    assert item.title == "Nine"
    assert item.content == "Body nine"

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = Contentful.get_content(state(), "missing")
  end

  test "get_changes on the initial walk filters client-side by since", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{
        "items" => [
          entry("old", "Old", "stale", "2026-01-01T00:00:00.000Z"),
          entry("new", "New", "fresh", "2026-01-05T00:00:00.000Z")
        ],
        "nextSyncUrl" =>
          "https://cdn.contentful.com/spaces/sp1/environments/master/sync?sync_token=tok2"
      })
    end)

    since = ~U[2026-01-03 00:00:00Z]
    assert {:ok, items} = Contentful.get_changes(state(), since)
    assert Enum.map(items, & &1.id) == ["new"]
  end

  test "cleanup is a no-op :ok" do
    assert :ok = Contentful.cleanup(state())
  end
end
