defmodule Cybernetic.Content.ConnectorRegistryTest do
  @moduledoc """
  Phase 4 branch 1 bars (a) and (b): the connector registry tells the
  truth (§2, IP-33).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Content.Connectors.Connector
  alias Cybernetic.Content.Supervisor, as: ContentSupervisor

  @expected [
    Cybernetic.Content.Connectors.Contentful,
    Cybernetic.Content.Connectors.Drupal,
    Cybernetic.Content.Connectors.Ghost,
    Cybernetic.Content.Connectors.GoogleDrive,
    Cybernetic.Content.Connectors.Sanity,
    Cybernetic.Content.Connectors.Strapi,
    Cybernetic.Content.Connectors.WordPress
  ]

  test "bar (a): list_connectors/0 returns all 7 connector modules" do
    connectors = ContentSupervisor.list_connectors()

    assert length(connectors) == 7
    assert Enum.sort(connectors) == Enum.sort(@expected)
    assert Enum.sort(Connector.connectors()) == Enum.sort(@expected)
  end

  test "bar (b): every @behaviour Connector module on disk is in the registry" do
    registered = Connector.connectors()

    on_disk =
      "lib/cybernetic/content/connectors/*.ex"
      |> Path.wildcard()
      |> Enum.filter(fn path ->
        path
        |> File.read!()
        |> String.contains?("@behaviour Cybernetic.Content.Connectors.Connector")
      end)
      |> Enum.map(fn path ->
        [_, name] = Regex.run(~r/defmodule\s+([\w.]+)\s+do/, File.read!(path))
        Module.concat([name])
      end)

    assert on_disk != []
    assert Enum.sort(on_disk) == Enum.sort(registered)
  end
end
