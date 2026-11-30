# T8 scan (backlog phase, branch 5 — B13): find test blocks whose
# assertions are EXCLUSIVELY type/shape checks, i.e. tests that cannot
# fail when the behaviour's values break.
#
# Method (stated in BACKLOG-PHASE-DESIGN-V2 §4/B13, executed here):
#   * Parse every test/**/*_test.exs file with Code.string_to_quoted!/1.
#   * For each `test "..."` block, collect its top-level assertion
#     expressions: `assert`, `refute`, `assert_receive`,
#     `assert_received`, `assert_raise`, `flunk`.
#   * Classify each `assert`/`refute` argument:
#       SHAPE-ONLY when it is
#         - a type guard call: is_map/is_list/is_binary/is_integer/
#           is_float/is_number/is_atom/is_boolean/is_tuple/is_pid/
#           is_reference/is_function/is_struct on any argument, or
#         - a nil comparison: `x != nil`, `x !== nil`, `not is_nil(x)`,
#           `is_nil(x)` under refute, or
#         - a match (`pattern = expr`, possibly under assert) whose
#           pattern carries no literal value: only variables,
#           wildcards, and tag atoms in the head position of tuples
#           (e.g. `{:ok, _} = ...`, `{:ok, result} = ...` where the
#           bound variable is never value-checked in the block), or
#         - `assert true` (the degenerate shape assertion).
#       VALUE when it is anything else (equality/inequality against a
#       literal or computed value, `in`, String.contains?, a match
#       whose pattern contains a string/number/literal-atom value in
#       a non-tag position, assert_raise, assert_receive with a
#       literal-bearing pattern, a bare function call used as a
#       boolean check, ...).
#   * A block is FLAGGED when it has at least one assertion and every
#     assertion is shape-only. Blocks with zero assertions are listed
#     separately (NO-ASSERTIONS) — a different class, reported for
#     completeness of adjudication.
#
# Usage:  mix run scripts/scan_type_only_assertions.exs [test_dir]
# Exit code is always 0: this is a findings tool, not a gate.

test_dir = List.first(System.argv()) || "test"

defmodule Scan do
  @moduledoc false

  @type_guards [
    :is_map,
    :is_list,
    :is_binary,
    :is_integer,
    :is_float,
    :is_number,
    :is_atom,
    :is_boolean,
    :is_tuple,
    :is_pid,
    :is_reference,
    :is_function,
    :is_struct,
    :is_bitstring,
    :is_port
  ]

  # Does this AST pattern contain a literal value anywhere except a
  # tag atom in the head position of a tuple?
  def pattern_has_value?(pattern), do: pattern_has_value?(pattern, true)

  defp pattern_has_value?(value, _head?) when is_binary(value) or is_number(value), do: true

  defp pattern_has_value?(value, head?) when is_atom(value),
    do: not head? and value not in [nil, true, false]

  defp pattern_has_value?({:_, _, _}, _head?), do: false

  defp pattern_has_value?({name, _, context}, _head?) when is_atom(name) and is_atom(context),
    do: false

  # pinned variable ^var — a value comparison against an existing binding
  defp pattern_has_value?({:^, _, _}, _head?), do: true

  defp pattern_has_value?({:{}, _, elements}, _head?),
    do: Enum.any?(elements, &pattern_has_value?(&1, false))

  defp pattern_has_value?({:%{}, _, pairs}, _head?),
    do: Enum.any?(pairs, fn {_k, v} -> pattern_has_value?(v, false) end)

  defp pattern_has_value?({:%, _, [_struct, {:%{}, _, pairs}]}, _head?),
    do: Enum.any?(pairs, fn {_k, v} -> pattern_has_value?(v, false) end)

  defp pattern_has_value?({a, b}, _head?),
    do: pattern_has_value?(a, false) or pattern_has_value?(b, false)

  defp pattern_has_value?(list, _head?) when is_list(list),
    do: Enum.any?(list, &pattern_has_value?(&1, false))

  defp pattern_has_value?(%{}, _head?), do: true
  defp pattern_has_value?(_, _head?), do: false

  # Map literal in a pattern: %{} struct/map patterns arrive as
  # {:%{}, _, pairs} or {:%, _, [struct, {:%{}, _, pairs}]}.
  def classify(expr, bound_vars) do
    case expr do
      true ->
        :shape

      {guard, _, _} when guard in @type_guards ->
        :shape

      {:!=, _, [_, nil]} ->
        :shape

      {:!==, _, [_, nil]} ->
        :shape

      {:not, _, [{:is_nil, _, _}]} ->
        :shape

      {:=, _, [pattern, _rhs]} ->
        if pattern_has_value?(pattern) or pattern_binds_checked_var?(pattern, bound_vars),
          do: :value,
          else: :shape

      _ ->
        :value
    end
  end

  # A match like {:ok, result} = ... counts as a value assertion only
  # if a later assertion in the same block value-checks the bound var;
  # the caller passes the set of vars value-checked elsewhere.
  defp pattern_binds_checked_var?(pattern, checked) do
    vars =
      Macro.prewalk(pattern, [], fn
        {name, _, context} = node, acc when is_atom(name) and is_atom(context) ->
          {node, [name | acc]}

        node, acc ->
          {node, acc}
      end)
      |> elem(1)

    Enum.any?(vars, &(&1 in checked))
  end

  def collect_assertions(body) do
    {_ast, acc} =
      Macro.prewalk(body, [], fn
        {:assert, _, [expr]} = node, acc ->
          {node, [{:assert, expr} | acc]}

        {:assert, _, [expr, _msg]} = node, acc ->
          {node, [{:assert, expr} | acc]}

        {:refute, _, [expr]} = node, acc ->
          {node, [{:refute, expr} | acc]}

        {:assert_raise, _, _} = node, acc ->
          {node, [{:assert_raise, :value} | acc]}

        {:assert_receive, _, [pattern | _]} = node, acc ->
          kind = if pattern_has_value?(pattern), do: :value, else: :shape
          {node, [{:assert_receive, kind} | acc]}

        {:assert_received, _, [pattern | _]} = node, acc ->
          kind = if pattern_has_value?(pattern), do: :value, else: :shape
          {node, [{:assert_received, kind} | acc]}

        {:flunk, _, _} = node, acc ->
          {node, [{:flunk, :value} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(acc)
  end

  # Vars that appear inside a VALUE-classified comparison anywhere in
  # the block (==, !=, in, function-call arguments of an assert, ...).
  def checked_vars(body, assertions) do
    value_exprs =
      assertions
      |> Enum.filter(fn
        {:assert, {:=, _, _}} -> false
        {:assert, _} -> true
        {:refute, _} -> true
        _ -> false
      end)
      |> Enum.map(fn {_, expr} -> expr end)

    {_ast, vars} =
      Macro.prewalk(value_exprs, MapSet.new(), fn
        {name, _, context} = node, acc when is_atom(name) and is_atom(context) ->
          {node, MapSet.put(acc, name)}

        node, acc ->
          {node, acc}
      end)

    vars
  end

  def test_blocks(ast) do
    {_ast, blocks} =
      Macro.prewalk(ast, [], fn
        {:test, meta, [name, [do: body]]} = node, acc when is_binary(name) ->
          {node, [{name, Keyword.get(meta, :line), body} | acc]}

        {:test, meta, [name, _context, [do: body]]} = node, acc when is_binary(name) ->
          {node, [{name, Keyword.get(meta, :line), body} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(blocks)
  end
end

files =
  Path.wildcard(Path.join(test_dir, "**/*_test.exs"))
  |> Enum.sort()

results =
  Enum.flat_map(files, fn file ->
    ast = Code.string_to_quoted!(File.read!(file))

    Enum.map(Scan.test_blocks(ast), fn {name, line, body} ->
      assertions = Scan.collect_assertions(body)
      checked = Scan.checked_vars(body, assertions)

      kinds =
        Enum.map(assertions, fn
          {:assert, expr} -> Scan.classify(expr, checked)
          {:refute, expr} -> Scan.classify(expr, checked)
          {_kind, fixed} -> fixed
        end)

      verdict =
        cond do
          kinds == [] -> :no_assertions
          Enum.all?(kinds, &(&1 == :shape)) -> :type_only
          true -> :has_value
        end

      {file, line, name, length(kinds), verdict}
    end)
  end)

type_only = Enum.filter(results, &(&1 |> elem(4) == :type_only))
no_assert = Enum.filter(results, &(&1 |> elem(4) == :no_assertions))

IO.puts("== T8 SCAN: #{length(files)} test files, #{length(results)} test blocks ==")
IO.puts("\n-- TYPE-ONLY (#{length(type_only)}) --")

Enum.each(type_only, fn {file, line, name, n, _} ->
  IO.puts("#{file}:#{line} (#{n} assertions) #{inspect(name)}")
end)

IO.puts("\n-- NO-ASSERTIONS (#{length(no_assert)}) --")

Enum.each(no_assert, fn {file, line, name, _n, _} ->
  IO.puts("#{file}:#{line} #{inspect(name)}")
end)

IO.puts(
  "\nTOTAL: #{length(results)} blocks · #{length(type_only)} type-only · #{length(no_assert)} no-assertions · #{length(results) - length(type_only) - length(no_assert)} with value assertions"
)
