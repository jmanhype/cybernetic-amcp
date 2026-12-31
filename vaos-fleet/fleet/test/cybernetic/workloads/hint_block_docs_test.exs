defmodule Cybernetic.Workloads.HintBlockDocsTest do
  @moduledoc """
  The customer hint-block examples, proven against the real
  parser: every marked example in the kit's `HINT-BLOCK.md` is
  extracted from the document itself, run through
  `GitHubFeed.snapshot/2`, and must be a complete hint for its
  named kind. A doc example that stops parsing fails here.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.{GitHubFeed, Intake}

  @rate %{"resources" => %{"core" => %{"remaining" => 2_500, "limit" => 5_000}}}
  @kinds [:coder, :tester, :reviewer, :triage, :tool]

  test "every HINT-BLOCK.md example parses complete for its kind" do
    doc = File.read!(Path.expand("../../../../HINT-BLOCK.md", __DIR__))

    examples =
      ~r/<!-- hint-example: (\w+) -->\s*```markdown\n(.*?)```/s
      |> Regex.scan(doc)
      |> Map.new(fn [_, kind, body] -> {String.to_existing_atom(kind), body} end)

    assert examples |> Map.keys() |> Enum.sort() == Enum.sort(@kinds)

    for {kind, body} <- examples do
      issue = %{
        "number" => 1,
        "title" => "Example",
        "body" => body,
        "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "labels" => []
      }

      assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue], @rate)
      assert item.work == kind, "#{kind} example parsed as #{inspect(item[:work])}"
      assert item.strength == :explicit
      assert Intake.complete_hint?(item), "#{kind} example is not a complete hint"
    end

    # The documented optional fields in the examples, exactly.
    assert {:ok, %{items: [coder]}} =
             GitHubFeed.snapshot([issue(examples.coder)], @rate)

    assert coder.scope == %{paths: ["lib/", "test/"], max_files: 3}
    assert coder.acceptance == %{tests: ["mix test"], commands: []}
    assert coder.reproduction == "mix test test/clamp_test.exs"

    assert {:ok, %{items: [tool]}} = GitHubFeed.snapshot([issue(examples.tool)], @rate)
    assert tool.tool == %{name: "magg_proxy", params: %{"action" => "list", "type" => "tool"}}
  end

  test "documented incompleteness: max_files alone, tool alone, unknown work" do
    for body <- [
          "<!-- s1-proof\nwork: coder\nmax_files: 2\nacceptance_tests: mix test\n-->",
          "<!-- s1-proof\ntool: magg_proxy\n-->",
          "<!-- s1-proof\nwork: destroyer\nscope_paths: lib/\nacceptance_tests: mix test\n-->"
        ] do
      assert {:ok, %{items: [item]}} = GitHubFeed.snapshot([issue(body)], @rate)
      refute Intake.complete_hint?(item)
    end
  end

  defp issue(body) do
    %{
      "number" => 1,
      "title" => "Example",
      "body" => body,
      "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "labels" => []
    }
  end
end
