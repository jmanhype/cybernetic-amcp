defmodule Cybernetic.Edge.Gateway.ErrorViewTest do
  @moduledoc """
  Q-12: the endpoint's configured `render_errors` view must
  exist and render, so a request that raises produces an error
  response instead of a second crash inside the error renderer.
  The view is read from the endpoint's own configuration, not
  hard-coded, so the test fails if the configured module goes
  missing again.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Edge.Gateway.Endpoint

  defp render_errors_opts do
    :cybernetic
    |> Application.get_env(Endpoint, [])
    |> Keyword.fetch!(:render_errors)
  end

  defp configured_view do
    render_errors_opts() |> Keyword.fetch!(:view)
  end

  test "the configured view renders a 500 as JSON through Phoenix.Template" do
    view = configured_view()
    assert Code.ensure_loaded?(view)

    body =
      view
      |> Phoenix.Template.render_to_iodata("500", "json", %{})
      |> IO.iodata_to_binary()

    assert Jason.decode!(body) == %{"errors" => %{"detail" => "Internal Server Error"}}
  end

  test "other statuses render their own messages" do
    view = configured_view()

    for {template, detail} <- [
          {"404", "Not Found"},
          {"503", "Service Unavailable"}
        ] do
      body =
        view
        |> Phoenix.Template.render_to_iodata(template, "json", %{})
        |> IO.iodata_to_binary()

      assert Jason.decode!(body) == %{"errors" => %{"detail" => detail}}
    end
  end

  test "the endpoint error path renders the 500 and re-raises the original error" do
    conn =
      :get
      |> Phoenix.ConnTest.build_conn("/boom")
      |> Plug.Conn.put_req_header("accept", "application/json")

    # RenderErrors renders and sends the response through the
    # configured view, then re-raises the original error. Before
    # Q-12 the render itself raised on the missing view, masking
    # the original error with a second crash and sending nothing.
    assert_raise RuntimeError, "boom", fn ->
      Phoenix.Endpoint.RenderErrors.__catch__(
        conn,
        :error,
        %RuntimeError{message: "boom"},
        [],
        render_errors_opts()
      )
    end

    assert_received {:plug_conn, :sent}
  end
end
