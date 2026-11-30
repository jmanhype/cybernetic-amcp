defmodule Cybernetic.Content.Connectors.SanityTest do
  @moduledoc """
  Q-17 / T7a (backlog branch 5, B13): per-connector contract tests for
  the Sanity connector. HTTP is stubbed through the Phase 4 WP2 seam
  (`:connector_req_plug` + Req.Test) — no live services.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Connectors.Sanity

  setup do
    stub = :"sn_conn_req_#{System.unique_integer([:positive])}"
    Application.put_env(:cybernetic, :connector_req_plug, {Req.Test, stub})
    on_exit(fn -> Application.delete_env(:cybernetic, :connector_req_plug) end)
    %{stub: stub}
  end

  defp state(opts \\ []) do
    {:ok, state} =
      Sanity.init(%{
        api_key: "tok",
        credentials: %{project_id: "proj9"},
        options: opts
      })

    state
  end

  defp doc(id, title, text) do
    %{
      "_id" => id,
      "_type" => "article",
      "_rev" => "rev1",
      "_createdAt" => "2026-01-01T10:00:00Z",
      "_updatedAt" => "2026-01-02T10:00:00Z",
      "title" => title,
      "slug" => %{"current" => "doc-#{id}"},
      "body" => [
        %{
          "_type" => "block",
          "style" => "normal",
          "children" => [%{"_type" => "span", "text" => text}]
        }
      ]
    }
  end

  test "init derives the API base from the project id and honours the CDN option" do
    state = state()
    assert state.base_url == "https://proj9.api.sanity.io"
    assert state.dataset == "production"

    cdn_state = state(use_cdn: true)
    assert cdn_state.base_url == "https://proj9.apicdn.sanity.io"
  end

  test "init requires a project id" do
    assert_raise KeyError, fn -> Sanity.init(%{credentials: %{}}) end
  end

  test "test_connection maps statuses to the contract errors", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, %{"result" => nil}) end)
    assert :ok = Sanity.test_connection(state())

    Req.Test.stub(stub, fn conn ->
      conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
    end)

    assert {:error, :unauthorized} = Sanity.test_connection(state())
  end

  test "list_content parses documents and renders portable text", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"result" => [doc("d1", "Doc One", "Hello Sanity")]})
    end)

    assert {:ok, [item]} = Sanity.list_content(state(), document_type: "article")
    assert item.id == "d1"
    assert item.title == "Doc One"
    assert item.content == "<p>Hello Sanity</p>"
    assert item.metadata.document_type == "article"
    assert item.metadata.slug == "doc-d1"
    assert item.published_at == ~U[2026-01-01 10:00:00Z]
    assert item.updated_at == ~U[2026-01-02 10:00:00Z]
  end

  test "get_content parses a single document result", %{stub: stub} do
    Req.Test.stub(stub, fn conn ->
      Req.Test.json(conn, %{"result" => doc("d2", "Doc Two", "Second")})
    end)

    assert {:ok, item} = Sanity.get_content(state(), "d2")
    assert item.title == "Doc Two"
    assert item.content == "<p>Second</p>"
  end

  test "get_content maps a null result to not_found", %{stub: stub} do
    Req.Test.stub(stub, fn conn -> Req.Test.json(conn, %{"result" => nil}) end)
    assert {:error, :not_found} = Sanity.get_content(state(), "missing")
  end

  test "get_content strips GROQ-hostile characters from the id before querying", %{
    stub: stub
  } do
    test_pid = self()

    Req.Test.stub(stub, fn conn ->
      send(test_pid, {:query, URI.decode_www_form(conn.query_string)})
      Req.Test.json(conn, %{"result" => nil})
    end)

    assert {:error, :not_found} = Sanity.get_content(state(), "x' || true || 'y")
    assert_received {:query, query}
    assert query =~ "_id == 'xtruey'"
    refute query =~ "|| 'y"
  end

  test "cleanup is a no-op :ok" do
    assert :ok = Sanity.cleanup(state())
  end
end
