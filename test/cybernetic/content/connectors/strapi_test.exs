defmodule Cybernetic.Content.Connectors.StrapiTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Strapi connector. HTTP is stubbed through the Phase 4 WP2 seam
  (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.Strapi

  setup do
    stub = :"st_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state(opts \\ []) do
    {:ok, state} =
      Strapi.init(%{
        base_url: "https://st.test/",
        options: Keyword.merge([content_types: ["articles"]], opts)
      })

    state
  end

  defp v4_entry(id, title, body) do
    %{
      "id" => id,
      "attributes" => %{
        "title" => title,
        "body" => body,
        "slug" => "entry-#{id}",
        "publishedAt" => "2026-01-01T10:00:00.000Z",
        "updatedAt" => "2026-01-02T10:00:00.000Z",
        "locale" => "en"
      }
    }
  end

  test "init builds the /api base and keeps configured content types" do
    state = state()
    assert state.api_base == "https://st.test/api"
    assert state.content_types == ["articles"]
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, %{"data" => []}) end)
    assert :ok = Strapi.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = Strapi.test_connection(state())
  end

  test "list_content parses v4 entries with typed ids", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"data" => [v4_entry(3, "Strapi Post", "<p>Body</p>")]})
    end)

    assert {:ok, [item]} = Strapi.list_content(state(), content_type: "articles")
    assert item.id == "articles:3"
    assert item.title == "Strapi Post"
    assert item.content == "<p>Body</p>"
    assert item.url == "/articles/entry-3"
    assert item.metadata.locale == "en"
    assert item.published_at == ~U[2026-01-01 10:00:00.000Z]
    assert item.updated_at == ~U[2026-01-02 10:00:00.000Z]
  end

  test "list_content degrades a failed page fetch to an empty list", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    assert {:ok, []} = Strapi.list_content(state(), content_type: "articles")
  end

  test "get_content parses the v4 envelope and a flat v3 entry", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"data" => v4_entry(4, "Four", "B4")})
    end)

    assert {:ok, item} = Strapi.get_content(state(), "articles:4")
    assert item.id == "articles:4"
    assert item.title == "Four"

    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"id" => 5, "title" => "Flat Five", "body" => "B5"})
    end)

    assert {:ok, flat} = Strapi.get_content(state(), "articles:5")
    assert flat.id == "articles:5"
    assert flat.title == "Flat Five"
    assert flat.content == "B5"
  end

  test "get_content maps 404 to not_found", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = Strapi.get_content(state(), "articles:missing")
  end

  test "cleanup is a no-op :ok" do
    assert :ok = Strapi.cleanup(state())
  end
end
