defmodule VaosLedger.DepsTest do
  @moduledoc """
  Item 14 (P0): the `req` dependency is unused — no lib file references
  `Req`; all HTTP goes through host callbacks. It must not be declared.
  """
  use ExUnit.Case, async: true

  test "mix.exs does not declare the unused req dependency" do
    dep_names =
      Mix.Project.config()
      |> Keyword.fetch!(:deps)
      |> Enum.map(fn
        {name, _requirement} -> name
        {name, _requirement, _opts} -> name
      end)

    refute :req in dep_names,
           "req is declared in mix.exs but nothing in lib/ references Req"
  end

  test "no lib source references the Req module" do
    offenders =
      "lib"
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.filter(fn file ->
        # Match actual module references (`Req.`, `alias Req`), not
        # prose like "Required opts".
        file
        |> File.read!()
        |> then(&Regex.match?(~r/\bReq\.|alias\s+Req\b/, &1))
      end)

    assert offenders == []
  end
end
