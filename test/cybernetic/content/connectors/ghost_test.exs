defmodule Cybernetic.Content.Connectors.GhostTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Ghost connector. HTTP is stubbed through the Phase 4 WP2 seam
  (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.Ghost

  setup do
    stub = :"gh_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state do
    {:ok, state} = Ghost.init(%{base_url: "https://gh.test/", api_key: "key123"})
    state
  end

  defp post(id, title, html) do
    %{
      "id" => id,
      "uuid" => "uuid-#{id}",
      "title" => title,
      "html" => html,
      "url" => "https://gh.test/post-#{id}/",
      "slug" => "post-#{id}",
      "published_at" => "2026-01-01T10:00:00.000Z",
      "updated_at" => "2026-01-02T10:00:00.000Z",
      "visibility" => "public",
      "featured" => false
    }
  end

  test "init builds the Content API base and defaults" do
    state = state()
    assert state.api_base == "https://gh.test/ghost/api/content"
    assert state.content_types == ["posts", "pages"]
  end

  test "requests carry the content API key as a query parameter", %{stub: stub} do
    test_pid = self()

    Req.Test.stub(stub, fn conn ->
      send(test_pid, {:query, conn.query_string})
      Req.Test.json(conn, %{"posts" => []})
    end)

    assert :ok = Ghost.test_connection(state())
    assert_received {:query, query}
    assert query =~ "key=key123"
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = Ghost.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = Ghost.test_connection(state())
  end

  test "list_content parses posts into content items", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"posts" => [post("p1", "Ghost Post", "<p>boo</p>")]})
    end)

    assert {:ok, [item]} = Ghost.list_content(state(), content_type: "posts")
    assert item.id == "p1"
    assert item.title == "Ghost Post"
    assert item.content == "<p>boo</p>"
    assert item.url == "https://gh.test/post-p1/"
    assert item.metadata.slug == "post-p1"
    assert item.metadata.content_type == "posts"
    assert item.published_at == ~U[2026-01-01 10:00:00.000Z]
  end

  test "list_content degrades a failed page fetch to an empty list", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    assert {:ok, []} = Ghost.list_content(state(), content_type: "posts")
  end

  test "get_content falls back from posts to pages, then reports not_found", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      cond do
        conn.request_path =~ "/posts/p9/" ->
          Req.Test.json(conn, %{"posts" => []})

        conn.request_path =~ "/pages/p9/" ->
          Req.Test.json(conn, %{"pages" => [post("p9", "Page Nine", "<p>9</p>")]})
      end
    end)

    assert {:ok, item} = Ghost.get_content(state(), "p9")
    assert item.title == "Page Nine"
    assert item.metadata.content_type == "pages"

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = Ghost.get_content(state(), "missing")
  end

  test "cleanup is a no-op :ok" do
    assert :ok = Ghost.cleanup(state())
  end
end
