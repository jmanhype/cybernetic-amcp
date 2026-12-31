defmodule Cybernetic.VSM.Node.MandateTest do
  @moduledoc """
  Producing-S1 build, step 1: the per-task mandate — the
  DSH-shaped task spec a worker kind runs under. A mandate
  names the node, the item, the worker kind, the scope, the
  acceptance checks, the strength (explicit vs inferred),
  and a budget bounded by the program caps (RESEARCH-SIX-
  QUESTIONS Q5: 40 turns / 2M tokens / 30 min / $1.00
  metered-equivalent per task).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.VSM.Node.Mandate

  defp valid_attrs(overrides \\ %{}) do
    Map.merge(
      %{node_id: "sdlc/sandbox", item_id: "issue-1", kind: :triage},
      overrides
    )
  end

  test "new/1 builds a mandate with the program caps as the default budget" do
    assert {:ok, mandate} = Mandate.new(valid_attrs())
    assert mandate.node_id == "sdlc/sandbox"
    assert mandate.item_id == "issue-1"
    assert mandate.kind == :triage
    assert mandate.strength == :inferred
    assert mandate.budget == Mandate.caps()

    assert Mandate.caps() == %{
             max_turns: 40,
             max_tokens: 2_000_000,
             max_wall_ms: 1_800_000,
             max_cost_cents: 100
           }
  end

  test "every worker kind is a valid mandate kind" do
    for kind <- [:triage, :reviewer, :tester, :coder] do
      assert {:ok, %{kind: ^kind}} = Mandate.new(valid_attrs(%{kind: kind}))
    end
  end

  test "an unknown kind is refused" do
    assert {:error, {:invalid_mandate, :invalid_kind}} =
             Mandate.new(valid_attrs(%{kind: :deployer}))
  end

  test "node_id and item_id are required" do
    assert {:error, {:invalid_mandate, :node_id_required}} =
             Mandate.new(valid_attrs(%{node_id: ""}))

    assert {:error, {:invalid_mandate, :item_id_required}} =
             Mandate.new(valid_attrs(%{item_id: nil}))
  end

  test "strength must be explicit or inferred" do
    assert {:ok, %{strength: :explicit}} =
             Mandate.new(valid_attrs(%{strength: :explicit}))

    assert {:error, {:invalid_mandate, :invalid_strength}} =
             Mandate.new(valid_attrs(%{strength: :assumed}))
  end

  test "a budget above any cap is refused — caps are ceilings, not defaults to exceed" do
    for field <- [:max_turns, :max_tokens, :max_wall_ms, :max_cost_cents] do
      budget = Map.put(Mandate.caps(), field, Map.fetch!(Mandate.caps(), field) + 1)

      assert {:error, {:invalid_mandate, :budget_exceeds_caps}} =
               Mandate.new(valid_attrs(%{budget: budget})),
             "expected budget field #{field} above the cap to be refused"
    end
  end

  test "a budget below the caps is accepted, as is a partial budget merged over the caps" do
    assert {:ok, mandate} = Mandate.new(valid_attrs(%{budget: %{max_turns: 5}}))
    assert mandate.budget.max_turns == 5
    assert mandate.budget.max_tokens == 2_000_000
  end

  test "scope and acceptance ride along, defaulting to empty" do
    assert {:ok, mandate} =
             Mandate.new(
               valid_attrs(%{
                 repo: "test/sandbox",
                 base_ref: "main",
                 scope: %{paths: ["lib/"], max_files: 3},
                 acceptance: %{tests: ["mix test"], commands: ["mix format --check-formatted"]}
               })
             )

    assert mandate.repo == "test/sandbox"
    assert mandate.base_ref == "main"
    assert mandate.scope == %{paths: ["lib/"], max_files: 3}
    assert mandate.acceptance.tests == ["mix test"]

    assert {:ok, bare} = Mandate.new(valid_attrs())
    assert bare.scope == %{paths: [], max_files: nil}
    assert bare.acceptance == %{tests: [], commands: []}
  end

  test "to_audit/1 renders a JSON-safe map with the mandate's identity and budget" do
    {:ok, mandate} = Mandate.new(valid_attrs(%{kind: :coder, strength: :explicit}))
    audit = Mandate.to_audit(mandate)

    assert audit.node_id == "sdlc/sandbox"
    assert audit.item_id == "issue-1"
    assert audit.kind == :coder
    assert audit.strength == :explicit
    assert audit.budget.max_turns == 40
    assert {:ok, _json} = Jason.encode(audit)
  end

  test "validate/1 refuses a hand-built struct that bypassed new/1" do
    mandate = %Mandate{node_id: "n", item_id: "i", kind: :nope}
    assert {:error, {:invalid_mandate, :invalid_kind}} = Mandate.validate(mandate)
  end

  test "the executor defaults to :glm — every pre-seam mandate is unchanged" do
    assert {:ok, mandate} = Mandate.new(valid_attrs(%{kind: :coder}))
    assert mandate.executor == :glm
    assert Mandate.to_audit(mandate).executor == :glm
  end

  test "a mandate may name the opencode executor (track C)" do
    assert {:ok, mandate} = Mandate.new(valid_attrs(%{kind: :coder, executor: :opencode}))
    assert mandate.executor == :opencode
    assert Mandate.to_audit(mandate).executor == :opencode
  end

  test "an unknown executor name is refused, never defaulted" do
    assert {:error, {:invalid_mandate, :invalid_executor}} =
             Mandate.new(valid_attrs(%{kind: :coder, executor: :destroyer}))
  end
end
