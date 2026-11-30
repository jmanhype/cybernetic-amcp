defmodule Cybernetic.Edge.Gateway.ErrorView do
  @moduledoc """
  Renders endpoint errors for the Edge Gateway.

  Configured as the `render_errors` view in config/config.exs
  (`accepts: ~w(json)`): when a request raises, Phoenix's error
  rendering calls `render/2` with the `"STATUS.json"` template.
  This module was configured but missing (Q-12), so an endpoint
  500 raised a second crash inside the error renderer instead
  of rendering. Bodies use the JSON error shape the gateway's
  controllers return: `%{errors: %{detail: message}}`.
  """

  @doc """
  Renders a `"STATUS.json"` error template as a JSON-ready map
  carrying the status's standard message.
  """
  @spec render(String.t(), map()) :: %{errors: %{detail: String.t()}}
  def render(template, _assigns) when is_binary(template) do
    %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
  end
end
