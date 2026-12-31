defmodule Cybernetic.Workloads.SDLC.MachineHygiene do
  @moduledoc """
  UNI-dwaz (B4, opened 2026-12-26): the machine hygiene
  check the signed B4 amendment's promotion clause names —
  "hygiene machine-check pass with 0 assertions removed" —
  as a pure, separately testable component.

  Why this exists beside gate 4 (`Gates.gate_hygiene/3`):
  gate 4 blanket-flags any patch touching a test or CI
  file `:human_required`, and `PromotionGate` keeps that
  flag human "until B4 machine hygiene is proven and Jay
  rules". A blanket flag is not a machine check: it cannot
  distinguish a test edit that adds coverage from one that
  deletes the failing assertion. This module makes the
  distinction mechanically, over the same patch text and
  file list the gate stack already computes:

    * **`:pass`** — the patch is non-empty, every file
      header parsed, and the patch removes **zero**
      assertion lines from test files and disables no
      tests in test files (CI-level disabling is outside
      this check's sight — see the note at the disable
      patterns). Flagged (test/CI) files are recorded in
      the result, not held: certifying exactly this clean
      case is the check's whole job.
    * **`:human_required`** — the machine refuses to
      certify, with the reason as evidence:
      `:assertions_removed` (one or more assertion lines
      removed from test files; a rewrite counts — a
      removed line paired with an added one is still a
      removal, and whether it was legitimate is a
      judgment, so the verdict stays human);
      `:tests_disabled` (an added line in a test file
      tags tests `:skip`, configures an `exclude:`, or
      carries a Python test-suppression idiom — a
      pytest/unittest skip or xfail form; see the
      pattern lists at the disable check — tests
      switched off, or their failures silenced, without
      removing an assertion);
      `:unparsed_header` (a `diff --git` header that does
      not parse, a headerless diff, or a flagged file in
      the file list with no parsed header — the check
      cannot see the whole patch, so it certifies
      nothing).
    * **`:fail`** — the patch is empty (gate 4's standing
      failure, kept identical).

  Definitions are shared, never copied: assertion lines
  are `Cybernetic.Workloads.SDLC.Ratchet.assertion_line/0`
  (the fleet's one definition, widened 2026-12-26 to the
  full ExUnit/cross-language families), and test/CI file
  classification reads `Gates.test_file_patterns/0` /
  `Gates.ci_file_patterns/0`. A file counts as a test
  file when **either** its `a/` or its `b/` path matches
  (renaming a test into a source path does not launder
  its removals). The Python suppression patterns
  additionally require the section's destination
  (b/) path to end in `.py`, so they can never fire
  in a section whose content lands in an Elixir test
  file — renames included. Quoted `diff --git` paths (spaces,
  non-ASCII) parse. `---`/`+++` lines are file headers
  only in the header area before a section's first `@@`;
  a content line beginning `--` after that counts like
  any other line.

  **Wired (B4 wiring leg, 2026-12-28).** This module was
  built unwired (Leg TF), its >=10 admitted cycles /
  0 escapes precondition accrued against admitted-cycle
  evidence (12 promotions checked, 12 `:pass`, 0 escapes,
  2026-12-27), and its Python blind spot cured the same
  day. On that record Jay ruled machine hygiene PROVEN
  (2026-12-28): gate 4 (`Gates.gate_hygiene/3`) now
  consults this check for every patch touching a test
  or CI file — a machine `:pass` discharges the human
  hygiene flag, a machine `:human_required` holds the
  patch for a human with the reasons above as evidence,
  and the result rides the gate evidence as
  `:machine_hygiene`. `PromotionGate`'s treatment of a
  `:human_required` status is unchanged: a machine-held
  flag stays human.
  """

  alias Cybernetic.Workloads.SDLC.Gates
  alias Cybernetic.Workloads.SDLC.Ratchet

  # Added lines in a test file that switch tests off
  # without removing an assertion (Leg TF cure, Opus):
  # `@tag` / `@moduletag` / `@describetag` in `:skip` or
  # `skip:` form, or an `exclude:` configuration entry.
  # Scope limit, recorded: this sees test files only —
  # disabling tests from CI configuration (dropping the
  # test step, adding a CI-level --exclude) is outside
  # this check's sight.
  @disable_patterns [
    ~r/@(tag|moduletag|describetag)\s+(:skip\b|skip:)/,
    ~r/\bexclude\s*:/
  ]

  # The Python test-suppression family (pytest-cure leg,
  # 2026-12-27). The Elixir patterns above cannot see
  # these: a promoted diff for the Python tree
  # (recastroom-studio) could silence a test with any of
  # them and the check passed it — proven on a control in
  # the dwaz accrual run (2026-12-27), where an added
  # `@pytest.mark.skip` in a Python test file returned
  # `:pass`. Each pattern below is one named suppression
  # idiom; a match carries exactly the Elixir forms'
  # consequence — `:tests_disabled`, `:human_required`:
  # the machine flags, a human judges.
  #
  # These patterns fire only in Python test files: a
  # section whose destination (b/) path ends in `.py`
  # and which classifies as a test file on either
  # path (the same anti-laundering rule the Elixir
  # forms use — a rename `tests/test_foo.py` →
  # `src/foo.py` therefore flags, like its Elixir
  # counterpart). Added lines are
  # b-side content — they land at the destination —
  # so the destination path alone decides; a rename
  # `tests/foo.py` → `test/foo_test.exs` cannot make
  # them fire in what is now an Elixir test file, and
  # a rename into `.py` puts them in sight. An Elixir
  # test file that merely quotes a Python idiom — in
  # a string, a heredoc, a fixture — is suppressing
  # nothing, and the Elixir forms' behavior is
  # unchanged. Like the
  # Elixir forms, the patterns are line-shaped: a
  # mention inside a comment or a string in a Python
  # test file flags too. That imprecision is accepted —
  # the verdict is only `:human_required`, and the
  # human sorts the mention from the mechanism.
  # Symmetrically, the Elixir patterns apply in Python
  # test files too: a Python slice like `x[exclude:]`
  # matches the Elixir `exclude:` pattern — the same
  # accepted imprecision class, the same bounded
  # consequence (raised as a delta-round review
  # observation, 2026-12-27).
  #
  #   * `pytest.mark.skip` / `pytest.mark.skipif` /
  #     `pytest.mark.xfail` — one pattern for the
  #     marker in every position it can occupy: the
  #     decorator (`@pytest.mark.skip`), the
  #     module-level assignment (`pytestmark =
  #     pytest.mark.skip`, and its list form
  #     `pytestmark = [pytest.mark.skip]` — every test
  #     in the file), and the parametrize argument
  #     (`pytest.param(..., marks=pytest.mark.skip)`).
  #     Anchoring on the marker rather than the `@` is
  #     what covers the non-decorator positions; an
  #     earlier draft of this cure anchored on `@` and
  #     missed the list and `marks=` forms (seat
  #     finding, cure round). `skipif` is the
  #     conditional form — its condition is a runtime
  #     expression the machine cannot evaluate, so it
  #     flags like the unconditional form. The
  #     alternation's `\b` keeps lookalikes out:
  #     `pytest.mark.parametrize` matches nothing here.
  #   * `pytest.skip(` — the imperative skip, at
  #     module, fixture, or test level; the whole file
  #     or the one test stops running.
  #   * `pytest.xfail(` — the imperative xfail; see
  #     the xfail disposition below.
  #   * `@unittest.skip` / `@unittest.skipIf` /
  #     `@unittest.skipUnless` — unittest's decorator
  #     family (pytest runs unittest classes too, so
  #     these silence tests in the same tree). The
  #     `\b` after `skip` keeps the bare form from
  #     matching the If/Unless forms.
  #   * `self.skipTest(` — unittest's imperative skip
  #     inside a test method.
  #   * `raise unittest.SkipTest` — the exception
  #     form of the same: raising it marks the test
  #     skipped.
  #   * xfail — FLAGGED, by this leg's stated
  #     disposition: xfail suppresses failure
  #     visibility rather than execution. In its
  #     default (non-strict) form a failing test
  #     reports "xfailed" and the suite stays green,
  #     so adding xfail to a failing test silences
  #     exactly the signal this check guards, the same
  #     way adding skip silences the test. The verdict
  #     is only `:human_required`, so a legitimate
  #     xfail (a known bug under active repair) is
  #     approved by the human the flag summons — the
  #     machine does not decide the test may stay red.
  #     A strict xfail does fail the suite on an
  #     unexpected pass, but the pattern cannot
  #     reliably see `strict=True` across xfail's
  #     argument forms and non-strict is the default;
  #     the flag covers both, in every marker position
  #     above, and the human sorts it.
  #
  # Residual limitations, disclosed (cure round,
  # 2026-12-27): suppression spellings a line-shaped
  # check still cannot see. Aliased imports —
  # `from pytest import mark` giving `@mark.skip`,
  # `from unittest import skip` giving `@skip(...)`,
  # `from unittest import SkipTest` giving
  # `raise SkipTest`, `import pytest as pt`.
  # `pytest.importorskip(...)`, which skips the whole
  # module when an import fails. `__test__ = False`,
  # which removes a module or class from collection
  # entirely. And everything in a `conftest.py`
  # outside any `test/` or `tests/` directory —
  # root-level, or in a package directory such as
  # `pkg/conftest.py` — or in a pytest config file
  # (`collect_ignore`, collection hooks, `addopts`
  # deselection in `pytest.ini` / `pyproject.toml` /
  # `setup.cfg`): under the shared
  # `Gates.test_file_patterns/0` those paths do not
  # classify as test files, so nothing added there is
  # in this check's sight — the Python counterpart of
  # the CI-level disabling recorded at the Elixir
  # patterns above. Note the boundary precisely: a
  # `conftest.py` inside a test directory
  # (`tests/conftest.py`) DOES classify, through the
  # `tests/` pattern, and is in sight like any other
  # test file there.
  @python_disable_patterns [
    ~r/\bpytest\.mark\.(skip|skipif|xfail)\b/,
    ~r/\bpytest\.skip\s*\(/,
    ~r/\bpytest\.xfail\s*\(/,
    ~r/@unittest\.skip\b/,
    ~r/@unittest\.skipIf\b/,
    ~r/@unittest\.skipUnless\b/,
    ~r/\bself\.skipTest\s*\(/,
    ~r/\braise\s+unittest\.SkipTest\b/
  ]

  # A diff --git header, with either path optionally
  # quoted (git quotes paths carrying spaces or
  # non-ASCII bytes). Groups: 1/2 = a/ quoted/bare,
  # 3/4 = b/ quoted/bare.
  @header_regex ~r/^diff --git (?:"a\/(.+?)"|a\/(\S+)) (?:"b\/(.+?)"|b\/(\S+))$/

  @type result :: %{
          verdict: :pass | :human_required | :fail,
          removed_assertions: non_neg_integer(),
          added_assertions: non_neg_integer(),
          flagged_files: [String.t()],
          reasons: [atom()]
        }

  @doc """
  Check one patch's hygiene mechanically.

  `patch` is the unified diff text; `files` is the list
  of paths the patch touches (the gate stack's
  `patch_files/1` output). Returns the result map
  described in the moduledoc; the counts are evidence,
  the verdict is the certification.
  """
  @spec check(String.t(), [String.t()]) :: result()
  def check(patch, files) when is_binary(patch) and is_list(files) do
    flagged = flagged_files(files)

    if String.trim(patch) == "" do
      %{
        verdict: :fail,
        removed_assertions: 0,
        added_assertions: 0,
        flagged_files: flagged,
        reasons: [:empty_patch]
      }
    else
      parsed = parse(patch)

      unparsed? =
        parsed.unparsed or not parsed.saw_header or
          Enum.any?(flagged, fn file -> file not in parsed.paths end)

      reasons =
        []
        |> add_if(unparsed?, :unparsed_header)
        |> add_if(parsed.removed > 0, :assertions_removed)
        |> add_if(parsed.disabled, :tests_disabled)

      %{
        verdict: if(reasons == [], do: :pass, else: :human_required),
        removed_assertions: parsed.removed,
        added_assertions: parsed.added,
        flagged_files: flagged,
        reasons: reasons
      }
    end
  end

  defp add_if(reasons, true, reason), do: reasons ++ [reason]
  defp add_if(reasons, false, _reason), do: reasons

  # One pass over the diff. State: the current section's
  # test-file status (either path may make it one), the
  # header-area flag (--- / +++ are headers only before
  # the section's first @@), every path seen, and the
  # counts. A header that does not parse poisons the
  # whole check: its hunks are credited to no file.
  defp parse(patch) do
    initial = %{
      test: false,
      py: false,
      in_header: false,
      saw_header: false,
      unparsed: false,
      paths: MapSet.new(),
      removed: 0,
      added: 0,
      disabled: false
    }

    patch
    |> String.split("\n")
    |> Enum.reduce(initial, &parse_line/2)
  end

  defp parse_line("diff --git " <> _ = line, state) do
    # Regex.run drops TRAILING non-participating groups and
    # reports inner ones as "" (truthy), so pad to four
    # captures and pick by emptiness, not by ||.
    groups =
      case Regex.run(@header_regex, line) do
        nil -> nil
        [_full | captures] -> Enum.take(captures ++ ["", "", "", ""], 4)
      end

    case groups do
      [a_quoted, a_bare, b_quoted, b_bare] ->
        a_path = if a_quoted in [nil, ""], do: a_bare, else: a_quoted
        b_path = if b_quoted in [nil, ""], do: b_bare, else: b_quoted

        %{
          state
          | test: test_file?(a_path) or test_file?(b_path),
            py: python_file?(b_path),
            in_header: true,
            saw_header: true,
            paths: state.paths |> MapSet.put(a_path) |> MapSet.put(b_path)
        }

      _unparseable ->
        %{state | test: false, py: false, in_header: false, unparsed: true}
    end
  end

  defp parse_line("@@ " <> _ = _line, state), do: %{state | in_header: false}
  defp parse_line("@@-" <> _ = _line, state), do: %{state | in_header: false}

  defp parse_line(line, %{in_header: true} = state) do
    if String.starts_with?(line, "--- ") or String.starts_with?(line, "+++ ") or
         line in ["---", "+++"] do
      state
    else
      count_line(line, state)
    end
  end

  defp parse_line(line, state), do: count_line(line, state)

  defp count_line("-" <> _ = line, %{test: true} = state) do
    if assertion?(line), do: %{state | removed: state.removed + 1}, else: state
  end

  defp count_line("+" <> _ = line, %{test: true} = state) do
    state
    |> count_added(line)
    |> check_disabled(line)
  end

  defp count_line(_line, state), do: state

  defp count_added(state, line) do
    if assertion?(line), do: %{state | added: state.added + 1}, else: state
  end

  # The Elixir forms apply in any test file. The Python
  # forms apply only in a Python section (state.py): the
  # same line in an .exs test file is a quotation, not a
  # suppression, and Elixir behavior is unchanged.
  defp check_disabled(state, line) do
    elixir_hit = Enum.any?(@disable_patterns, &Regex.match?(&1, line))

    python_hit =
      state.py and Enum.any?(@python_disable_patterns, &Regex.match?(&1, line))

    if elixir_hit or python_hit,
      do: %{state | disabled: true},
      else: state
  end

  defp assertion?(line), do: Regex.match?(Ratchet.assertion_line(), line)

  defp flagged_files(files) do
    patterns = Gates.test_file_patterns() ++ Gates.ci_file_patterns()
    Enum.filter(files, fn file -> Enum.any?(patterns, &Regex.match?(&1, file)) end)
  end

  defp test_file?(path) when is_binary(path) do
    Enum.any?(Gates.test_file_patterns(), &Regex.match?(&1, path))
  end

  defp test_file?(_other), do: false

  defp python_file?(path) when is_binary(path), do: String.ends_with?(path, ".py")
  defp python_file?(_other), do: false
end
