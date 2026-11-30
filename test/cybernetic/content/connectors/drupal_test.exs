defmodule Cybernetic.Content.Connectors.DrupalTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Drupal (JSON:API) connector. HTTP is stubbed through the Phase 4
  WP2 seam (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.Drupal

  setup do
    stub = :"dr_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state(opts \\ []) do
    {:ok, state} =
      Drupal.init(%{
        base_url: "https://dr.test/",
        options: Keyword.merge([content_types: ["node--article"]], opts)
      })

    state
  end

  defp entity(uuid, title, body) do
    %{
      "id" => uuid,
      "type" => "node--article",
      "attributes" => %{
        "title" => title,
        "body" => %{"value" => body, "format" => "basic_html"},
        "created" => "2026-01-01T10:00:00+00:00",
        "changed" => "2026-01-02T10:00:00+00:00",
        "status" => true,
        "langcode" => "en",
        "drupal_internal__nid" => 42
      },
      "relationships" => %{}
    }
  end

  test "init builds the JSON:API base and defaults content types" do
    state = state()
    assert state.api_base == "https://dr.test/jsonapi"
    assert state.content_types == ["node--article"]

    {:ok, defaulted} = Drupal.init(%{base_url: "https://dr.test"})
    assert defaulted.content_types == ["node--article", "node--page"]
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, %{"links" => %{}}) end)
    assert :ok = Drupal.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{})
    end)

    assert {:error, :forbidden} = Drupal.test_connection(state())
  end

  test "list_content parses JSON:API entities with typed ids", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"data" => [entity("uuid-1", "Article One", "<p>Body</p>")]})
    end)

    assert {:ok, [item]} = Drupal.list_content(state())
    assert item.id == "node--article:uuid-1"
    assert item.title == "Article One"
    assert item.content == "<p>Body</p>"
    assert item.metadata.drupal_internal_id == 42
    assert item.metadata.langcode == "en"
    assert item.published_at == ~U[2026-01-01 10:00:00Z]
    assert item.updated_at == ~U[2026-01-02 10:00:00Z]
  end

  test "get_content resolves a bare uuid against the first content type", %{stub: stub} do
    test_pid = self()

    Req.Test.stub(stub, fn conn ->
      send(test_pid, {:req_path, conn.request_path})
      Req.Test.json(conn, %{"data" => entity("uuid-2", "Two", "B2"), "included" => []})
    end)

    assert {:ok, item} = Drupal.get_content(state(), "uuid-2")
    assert item.id == "node--article:uuid-2"
    assert_received {:req_path, path}
    assert path =~ "/jsonapi/node--article/uuid-2"
  end

  test "get_content honours an explicit type prefix and maps 404", %{stub: stub} do
    test_pid = self()

    Req.Test.stub(stub, fn conn ->
      send(test_pid, {:req_path, conn.request_path})
      Req.Test.json(conn, %{"data" => entity("uuid-3", "Three", "B3"), "included" => []})
    end)

    assert {:ok, _item} = Drupal.get_content(state(), "node--page:uuid-3")
    assert_received {:req_path, path}
    assert path =~ "/jsonapi/node--page/uuid-3"

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})
    end)

    assert {:error, :not_found} = Drupal.get_content(state(), "node--page:missing")
  end

  test "cleanup is a no-op :ok" do
    assert :ok = Drupal.cleanup(state())
  end
end
