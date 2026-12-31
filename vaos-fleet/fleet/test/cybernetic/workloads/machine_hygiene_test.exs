defmodule Cybernetic.Workloads.MachineHygieneTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.MachineHygiene

  defp test_patch(removed, added, path \\ "test/foo_test.exs") do
    """
    diff --git a/#{path} b/#{path}
    --- a/#{path}
    +++ b/#{path}
    @@ -1,#{length(removed)} +1,#{length(added)} @@
    #{Enum.map_join(removed, "\n", &("-" <> &1))}
    #{Enum.map_join(added, "\n", &("+" <> &1))}
    """
    |> String.trim()
    |> Kernel.<>("\n")
  end

  test "a source-only patch passes with nothing flagged" do
    patch = test_patch(["  x = 1"], ["  x = 2"], "lib/foo.ex")
    result = MachineHygiene.check(patch, ["lib/foo.ex"])

    assert result.verdict == :pass
    assert result.removed_assertions == 0
    assert result.flagged_files == []
    assert result.reasons == []
  end

  test "test changes that only add assertions pass; the file is flagged, not held" do
    patch = test_patch(["  # a comment, not an assertion"], ["  assert x == 1"])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :pass
    assert result.added_assertions == 1
    assert result.removed_assertions == 0
    assert result.flagged_files == ["test/foo_test.exs"]
  end

  test "one removed assertion in a test file is human_required, count exact" do
    patch = test_patch(["  assert x == 1"], ["  assert x == 2"])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
    assert result.added_assertions == 1
    assert result.reasons == [:assertions_removed]
  end

  test "a pure deletion of assertions counts every removed line" do
    patch = test_patch(["  assert a", "  refute b"], [])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 2
    assert result.reasons == [:assertions_removed]
  end

  test "the widened definition counts the full assertion families" do
    removed = [
      "  assert_raise RuntimeError, fn -> boom() end",
      "  assert_in_delta total, 10, 0.1",
      "  flunk(\"unreachable\")",
      "  catch_error raise \"boom\""
    ]

    result = MachineHygiene.check(test_patch(removed, []), ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 4
  end

  test "assert_receive removal is counted (the canonical word-boundary hole)" do
    patch = test_patch(["  assert_receive :msg, 5_000"], [])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
  end

  test "camelCase assertions from other languages count too" do
    patch = test_patch(["  assertEqual(a, b);"], [], "test/foo.test.js")
    result = MachineHygiene.check(patch, ["test/foo.test.js"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
  end

  test "non-assertion removals from a test file pass" do
    patch = test_patch(["  x = compute()", "  # TODO: revisit"], ["  x = compute_fast()"])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :pass
    assert result.removed_assertions == 0
  end

  test "assertion-shaped lines removed from source files are not counted" do
    patch = test_patch(["  assert x == 1"], [], "lib/foo.ex")
    result = MachineHygiene.check(patch, ["lib/foo.ex"])

    assert result.verdict == :pass
    assert result.removed_assertions == 0
  end

  test "counts accumulate per file across a multi-file patch" do
    patch =
      test_patch(["  assert a"], [], "test/one_test.exs") <>
        test_patch(["  assert b", "  x = 1"], ["  assert c"], "test/two_test.exs")

    result = MachineHygiene.check(patch, ["test/one_test.exs", "test/two_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 2
    assert result.added_assertions == 1
    assert result.flagged_files == ["test/one_test.exs", "test/two_test.exs"]
  end

  test "a CI file in the patch is flagged but does not block a clean check" do
    patch = test_patch(["  runs-on: ubuntu-22.04"], ["  runs-on: ubuntu-24.04"], ".github/workflows/ci.yml")
    result = MachineHygiene.check(patch, [".github/workflows/ci.yml"])

    assert result.verdict == :pass
    assert result.flagged_files == [".github/workflows/ci.yml"]
  end

  test "an empty patch fails, like gate 4" do
    assert MachineHygiene.check("", []).verdict == :fail
    assert MachineHygiene.check("  \n", ["test/foo_test.exs"]).reasons == [:empty_patch]
  end

  test "file headers are never counted — with a path that carries an assertion token" do
    # Falsifiable (GLM cure): if the --- exclusion regressed,
    # the header line itself matches the assertion definition
    # (assert_raise) and the count flips to 1.
    patch = test_patch(["  # just a comment"], ["  # a different comment"], "test/assert_raise_test.exs")
    result = MachineHygiene.check(patch, ["test/assert_raise_test.exs"])

    assert result.verdict == :pass
    assert result.removed_assertions == 0
  end

  test "a removed content line beginning with -- counts like any other line" do
    # The content starts with "-- ", so the diff line is
    # "--- assert the total" — indistinguishable from a
    # file header by prefix alone. Only the header-area
    # rule (headers live before the first @@) keeps it
    # counted; a prefix-anywhere exclusion would skip it
    # and this test would fail.
    patch = test_patch(["-- assert the total"], [])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
  end

  test "disabling via describetag or the skip: form is human_required" do
    for added <- [
          "  @describetag :skip",
          "  @moduletag skip: \"flaky\"",
          "  @describetag skip: \"flaky\""
        ] do
      result = MachineHygiene.check(test_patch([], [added]), ["test/foo_test.exs"])

      assert result.verdict == :human_required
      assert result.reasons == [:tests_disabled]
    end
  end

  test "renaming a test file into a source path does not launder its removals" do
    patch = """
    diff --git a/test/foo_test.exs b/lib/foo.ex
    --- a/test/foo_test.exs
    +++ b/lib/foo.ex
    @@ -1,1 +1,0 @@
    -  assert x == 1
    """

    result = MachineHygiene.check(patch, ["lib/foo.ex"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
    assert result.reasons == [:assertions_removed]
  end

  test "a quoted path with spaces parses and its removals count" do
    patch = """
    diff --git "a/test/my test_test.exs" "b/test/my test_test.exs"
    --- "a/test/my test_test.exs"
    +++ "b/test/my test_test.exs"
    @@ -1,1 +1,0 @@
    -  assert x == 1
    """

    result = MachineHygiene.check(patch, ["test/my test_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 1
  end

  test "a headerless diff certifies nothing" do
    patch = "@@ -1,1 +1,1 @@\n-  assert old\n+  assert new\n"
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert :unparsed_header in result.reasons
  end

  test "a flagged file with no parsed header certifies nothing" do
    patch = test_patch(["  x = 1"], ["  x = 2"], "lib/foo.ex")
    result = MachineHygiene.check(patch, ["lib/foo.ex", "test/bar_test.exs"])

    assert result.verdict == :human_required
    assert result.reasons == [:unparsed_header]
  end

  test "tagging a test :skip is human_required — tests disabled, none removed" do
    patch = test_patch([], ["  @tag :skip"])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 0
    assert result.reasons == [:tests_disabled]
  end

  test "an ExUnit exclude in test_helper disables tests the same way" do
    patch = test_patch([], ["ExUnit.configure(exclude: [:slow])"], "test/test_helper.exs")
    result = MachineHygiene.check(patch, ["test/test_helper.exs"])

    assert result.verdict == :human_required
    assert result.reasons == [:tests_disabled]
  end

  # --- Python test-suppression family (pytest-cure leg, 2026-12-27) ---
  # The accrual run's volunteered limitation, as an executed
  # control: before this cure, an added `@pytest.mark.skip`
  # in a Python test file returned :pass — the disable
  # patterns were Elixir-shaped only.

  test "the accrual blind spot: @pytest.mark.skip in a python test file is flagged" do
    patch = test_patch([], ["@pytest.mark.skip(reason=\"flaky\")"], "tests/test_guards.py")
    result = MachineHygiene.check(patch, ["tests/test_guards.py"])

    assert result.verdict == :human_required
    assert result.removed_assertions == 0
    assert result.reasons == [:tests_disabled]
  end

  test "each named python suppression idiom is flagged, none removes an assertion" do
    for added <- [
          "@pytest.mark.skip(reason=\"broken\")",
          "@pytest.mark.skipif(sys.version_info < (3, 9), reason=\"old python\")",
          "    pytest.skip(\"not on this platform\")",
          "pytestmark = pytest.mark.skip(reason=\"whole file\")",
          "pytestmark = pytest.mark.skipif(sys.platform == \"win32\", reason=\"windows\")",
          "@unittest.skip(\"work in progress\")",
          "@unittest.skipIf(sys.platform == \"win32\", \"windows only\")",
          "@unittest.skipUnless(HAVE_FEATURE, \"needs the feature\")",
          "        self.skipTest(\"not ready\")",
          "        raise unittest.SkipTest(\"no database\")"
        ] do
      result =
        MachineHygiene.check(test_patch([], [added], "tests/test_guards.py"), [
          "tests/test_guards.py"
        ])

      assert result.verdict == :human_required,
             "expected #{inspect(added)} to be flagged :tests_disabled"

      assert result.reasons == [:tests_disabled]
      assert result.removed_assertions == 0
    end
  end

  test "xfail forms are flagged too — failure visibility suppressed, the human judges" do
    for added <- [
          "@pytest.mark.xfail(reason=\"known bug, ticket 123\")",
          "    pytest.xfail(\"known bug\")",
          "pytestmark = pytest.mark.xfail(reason=\"known bug\")",
          "    pytest.param(1, marks=pytest.mark.xfail(reason=\"known bug\"))"
        ] do
      result =
        MachineHygiene.check(test_patch([], [added], "tests/test_guards.py"), [
          "tests/test_guards.py"
        ])

      assert result.verdict == :human_required,
             "expected #{inspect(added)} to be flagged :tests_disabled"

      assert result.reasons == [:tests_disabled]
    end
  end

  test "the marker flags in every position — list form and marks= included (cure round)" do
    for added <- [
          "pytestmark = [pytest.mark.skip(reason=\"whole file\")]",
          "pytestmark = [pytest.mark.skipif(sys.platform == \"win32\", reason=\"windows\")]",
          "    pytest.param(1, marks=pytest.mark.skip(reason=\"broken\"))",
          "    pytest.param(2, marks=[pytest.mark.skipif(True, reason=\"always\")])"
        ] do
      result =
        MachineHygiene.check(test_patch([], [added], "tests/test_guards.py"), [
          "tests/test_guards.py"
        ])

      assert result.verdict == :human_required,
             "expected #{inspect(added)} to be flagged :tests_disabled"

      assert result.reasons == [:tests_disabled]
      assert result.removed_assertions == 0
    end
  end

  test "a python idiom quoted in an elixir test file is not a suppression (cure round)" do
    # The Python patterns fire only in .py sections: an
    # .exs test file whose added line carries the idiom
    # as string content suppresses nothing, and the
    # Elixir forms' behavior is unchanged.
    patch = test_patch([], ["  @example \"@pytest.mark.skip(reason='flaky')\""])
    result = MachineHygiene.check(patch, ["test/foo_test.exs"])

    assert result.verdict == :pass
    assert result.reasons == []
  end

  test "python test-path shapes: the shared patterns decide, pinned (cure round)" do
    # Gates.test_file_patterns/0 shapes that classify a
    # Python file as a test file — the idiom flags in
    # each: a tests/ dir, a test_ prefix anywhere, a
    # _test.py suffix, a .test.py infix.
    for path <- ["tests/test_guards.py", "test_api.py", "src/api_test.py", "src/foo.test.py"] do
      result =
        MachineHygiene.check(test_patch([], ["@pytest.mark.skip(reason=\"x\")"], path), [path])

      assert result.verdict == :human_required,
             "expected the idiom to flag in #{path}"

      assert result.reasons == [:tests_disabled]
    end
  end

  test "path shapes isolated: tests/ dir alone, test_ off-root, tests/conftest in sight, config files out (micro round)" do
    idiom = "@pytest.mark.skip(reason = \"flaky\")"

    for path <- ["tests/guards.py", "pkg/test_x.py", "tests/conftest.py"] do
      result = MachineHygiene.check(test_patch([], [idiom], path), [path])

      assert result.verdict == :human_required,
             "expected #{path} to classify and flag, got #{inspect(result)}"

      assert :tests_disabled in result.reasons
    end

    for {path, line} <- [
          {"pytest.ini", "addopts = --deselect tests/test_x.py::test_y"},
          {"pyproject.toml", "addopts = \"--deselect tests/test_x.py::test_y\""},
          {"pkg/conftest.py", idiom}
        ] do
      result = MachineHygiene.check(test_patch([], [line], path), [path])
      assert result.verdict == :pass, "expected #{path} to stay out of sight, got #{inspect(result)}"
      assert result.reasons == []
    end
  end

  test "renames: the destination path decides the python gate (micro round)" do
    into_elixir = """
    diff --git a/tests/foo.py b/test/foo_test.exs
    --- a/tests/foo.py
    +++ b/test/foo_test.exs
    @@ -1,0 +1,1 @@
    +  @example "@pytest.mark.skip(reason='flaky')"
    """

    result = MachineHygiene.check(into_elixir, ["test/foo_test.exs"])
    assert result.verdict == :pass
    assert result.reasons == []

    into_python = """
    diff --git a/test/foo_test.exs b/tests/test_foo.py
    --- a/test/foo_test.exs
    +++ b/tests/test_foo.py
    @@ -1,0 +1,1 @@
    +@pytest.mark.skip(reason="flaky")
    """

    result = MachineHygiene.check(into_python, ["tests/test_foo.py"])
    assert result.verdict == :human_required
    assert :tests_disabled in result.reasons

    # Recorded behaviour, not an oversight: a rename OUT of a test
    # file into a .py source path still flags — the section
    # classifies through its a/ path (the anti-laundering rule the
    # Elixir forms use) and its destination ends in .py.
    out_of_test = """
    diff --git a/tests/test_foo.py b/src/foo.py
    --- a/tests/test_foo.py
    +++ b/src/foo.py
    @@ -1,0 +1,1 @@
    +@pytest.mark.skip(reason="flaky")
    """

    result = MachineHygiene.check(out_of_test, ["src/foo.py"])
    assert result.verdict == :human_required
    assert :tests_disabled in result.reasons
  end

  test "conftest.py does not classify as a test file — the disclosed residual, pinned (cure round)" do
    # Under the shared Gates patterns, conftest.py is
    # not a test file, so nothing added there is in the
    # check's sight. This pins the residual limitation
    # disclosed in the module: it is the recorded
    # behavior, not a silent gap.
    patch = test_patch([], ["@pytest.mark.skip(reason=\"x\")"], "conftest.py")
    result = MachineHygiene.check(patch, ["conftest.py"])

    assert result.verdict == :pass
    assert result.reasons == []
  end

  test "a clean python test change passes — adds assertions, disables nothing" do
    patch =
      test_patch(
        ["    # TODO: tighten this"],
        ["    assert compute() == 3", "    assert render() == \"ok\""],
        "tests/test_guards.py"
      )

    result = MachineHygiene.check(patch, ["tests/test_guards.py"])

    assert result.verdict == :pass
    assert result.added_assertions == 2
    assert result.removed_assertions == 0
    assert result.flagged_files == ["tests/test_guards.py"]
    assert result.reasons == []
  end

  test "innocent skip-shaped lines in a python test file do not flag" do
    for added <- [
          "    # skip the header row when parsing",
          "    skipped_rows = 0",
          "    assert skip_count == 2",
          "    parser.skip_token()"
        ] do
      result =
        MachineHygiene.check(test_patch([], [added], "tests/test_guards.py"), [
          "tests/test_guards.py"
        ])

      assert result.verdict == :pass,
             "expected #{inspect(added)} to pass, got #{inspect(result.reasons)}"
    end
  end

  test "python suppression idioms in a source file are outside the disable check, as the Elixir forms are" do
    patch = test_patch([], ["@pytest.mark.skip(reason=\"n/a\")"], "src/openjutsu/guards.py")
    result = MachineHygiene.check(patch, ["src/openjutsu/guards.py"])

    assert result.verdict == :pass
    assert result.reasons == []
  end
end
