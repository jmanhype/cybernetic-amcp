defmodule Cybernetic.Content.Connectors.WordPressTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the WordPress connector. HTTP is stubbed through the Phase 4 WP2 seam
  (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.WordPress

  setup do
    stub = :"wp_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state(opts \\ []) do
    {:ok, state} =
      WordPress.init(%{
        base_url: "https://wp.test/",
        options: Keyword.merge([post_types: ["posts", "pages"]], opts)
      })

    state
  end

  defp post(id, title, content) do
    %{
      "id" => id,
      "title" => %{"rendered" => title},
      "content" => %{"rendered" => content},
      "excerpt" => %{"rendered" => "excerpt #{id}"},
      "date_gmt" => "2026-01-01T10:00:00",
      "modified_gmt" => "2026-01-02T10:00:00",
      "link" => "https://wp.test/post-#{id}",
      "slug" => "post-#{id}",
      "status" => "publish",
      "type" => "post"
    }
  end

  test "init trims the trailing slash and builds the WP REST base" do
    state = state()
    assert state.base_url == "https://wp.test"
    assert state.api_base == "https://wp.test/wp-json/wp/v2"
    assert state.post_types == ["posts", "pages"]
  end

  test "init caps per_page at the WP maximum" do
    assert state(per_page: 500).per_page == 100
    assert state(per_page: 25).per_page == 25
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, []) end)
    assert :ok = WordPress.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = WordPress.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    assert {:error, {:http_error, 500}} = WordPress.test_connection(state())
  end

  test "list_content parses posts into content items", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, [post(7, "Hello", "<p>World</p>")])
    end)

    assert {:ok, [item]} = WordPress.list_content(state(), post_type: "posts")
    assert item.id == "7"
    assert item.title == "Hello"
    assert item.content == "<p>World</p>"
    assert item.content_type == "text/html"
    assert item.url == "https://wp.test/post-7"
    assert item.metadata.slug == "post-7"
    assert item.metadata.status == "publish"
    assert item.published_at == ~U[2026-01-01 10:00:00Z]
    assert item.updated_at == ~U[2026-01-02 10:00:00Z]
  end

  test "list_content surfaces HTTP errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{})
    end)

    assert {:error, {:http_error, 503}} = WordPress.list_content(state(), post_type: "posts")
  end

  test "get_content falls back from posts to pages, then reports not_found", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      cond do
        conn.request_path =~ "/posts/9" ->
          conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})

        conn.request_path =~ "/pages/9" ->
          Req.Test.json(conn, post(9, "Page Nine", "<p>nine</p>"))
      end
    end)

    assert {:ok, item} = WordPress.get_content(state(), "9")
    assert item.title == "Page Nine"

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = WordPress.get_content(state(), "9")
  end

  test "cleanup is a no-op :ok" do
    assert :ok = WordPress.cleanup(state())
  end
end
