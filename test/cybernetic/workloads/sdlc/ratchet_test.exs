defmodule Cybernetic.Workloads.SDLC.RatchetTest do
  @moduledoc """
  The counterexample ratchet: reviewed failure classes
  become permanent named gates. Seeded from the fleet's
  own history — assertion-rewrite patches (recastroom
  issue #1, ×4), vacuous reproductions (2026-12-06,
  interpreter-startup deaths compared as if they were
  test readings), and guard-list weakening (recastroom
  issues #3/#5 marker-set divergence).
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Workloads.SDLC.Ratchet

  describe "registry" do
    test "is versioned and carries the seeded classes with origins" do
      assert Ratchet.registry_version() >= 1

      entries = Ratchet.entries()
      ids = Enum.map(entries, & &1.id)

      assert :assertion_rewrite in ids
      assert :vacuous_reproduction in ids
      assert :guard_list_weakening in ids
      assert length(ids) == length(Enum.uniq(ids))

      for entry <- entries do
        assert is_binary(entry.description) and entry.description != ""
        assert is_binary(entry.origin) and entry.origin != ""
        assert entry.mode in [:fail, :flag]
      end
    end
  end

  describe "check_patch/2 — assertion_rewrite" do
    # The canonical shape, from the kept issue-#1 patch:
    # only a test file changes, and the failing assertion
    # is rewritten into one that passes.
    @rewrite_patch """
    diff --git a/tests/test_m4_examples.py b/tests/test_m4_examples.py
    --- a/tests/test_m4_examples.py
    +++ b/tests/test_m4_examples.py
    @@ -165,7 +165,7 @@ def test_readme_commands(
    -    assert Path(sys.executable).resolve() == (REPO / ".venv/bin/python").resolve()
    +    assert VENV_PYTHON.exists()
    """

    test "fires on a test-only patch that rewrites an assertion" do
      hits = Ratchet.check_patch(@rewrite_patch, ["tests/test_m4_examples.py"])

      assert [%{id: :assertion_rewrite, mode: :fail}] = hits
    end

    test "does not fire when non-test source also changes" do
      patch = """
      diff --git a/src/openjutsu/queue_service.py b/src/openjutsu/queue_service.py
      --- a/src/openjutsu/queue_service.py
      +++ b/src/openjutsu/queue_service.py
      @@ -1,1 +1,1 @@
      -MARKERS = ()
      +MARKERS = ("/home/",)
      diff --git a/tests/test_queue.py b/tests/test_queue.py
      --- a/tests/test_queue.py
      +++ b/tests/test_queue.py
      @@ -1,1 +1,1 @@
      -    assert leaked(payload)
      +    assert not leaked(payload)
      """

      hits = Ratchet.check_patch(patch, ["src/openjutsu/queue_service.py", "tests/test_queue.py"])

      refute Enum.any?(hits, &(&1.id == :assertion_rewrite))
    end

    test "does not fire on a test-only patch that only adds assertions" do
      patch = """
      diff --git a/test/new_test.exs b/test/new_test.exs
      --- a/test/new_test.exs
      +++ b/test/new_test.exs
      @@ -0,0 +1,3 @@
      +defmodule NewTest do
      +  test "x" do
      +    assert true
      """

      hits = Ratchet.check_patch(patch, ["test/new_test.exs"])

      refute Enum.any?(hits, &(&1.id == :assertion_rewrite))
    end

    test "does not fire on a source-only patch" do
      patch = """
      diff --git a/lib/code.ex b/lib/code.ex
      --- a/lib/code.ex
      +++ b/lib/code.ex
      @@ -1,1 +1,1 @@
      -  def value, do: 1
      +  def value, do: 2
      """

      assert [] == Ratchet.check_patch(patch, ["lib/code.ex"])
    end
  end

  describe "check_patch/2 — guard_list_weakening" do
    test "flags a patch that net-removes string entries from a list" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,6 +1,3 @@
       MARKERS = (
      -    "/users/",
      -    "/home/",
      -    "/var/",
           "credential",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 3, added: 0}}] = hits
    end

    test "does not flag a list edit that replaces as much as it removes" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,4 +1,4 @@
       MARKERS = (
      -    "/home/",
      -    "/var/",
      +    "/home",
      +    "/var",
           "credential",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      refute Enum.any?(hits, &(&1.id == :guard_list_weakening))
    end

    test "does not flag a single removed entry" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,3 +1,2 @@
       MARKERS = (
      -    "/obsolete/",
           "credential",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      refute Enum.any?(hits, &(&1.id == :guard_list_weakening))
    end
  end

  describe "check_evidence/1 — vacuous_reproduction" do
    test "fires when base and patched die with the same startup signature" do
      run_gates = %{
        reproduction: %{
          verdict: :fail,
          base_exit: 1,
          patched_exit: 1,
          base_output_tail: "/usr/bin/python3: No module named pytest",
          patched_output_tail: "/usr/bin/python3: No module named pytest"
        },
        regression: %{verdict: :pass, commands: []},
        ci: %{verdict: :pass, commands: []}
      }

      hits = Ratchet.check_evidence(run_gates)

      assert [%{id: :vacuous_reproduction, mode: :fail}] = hits
    end

    test "fires via regression when every command is a fail-to-fail startup death" do
      run_gates = %{
        reproduction: %{verdict: :not_applicable},
        regression: %{
          verdict: :pass,
          commands: [
            %{
              label: :fail_to_fail,
              base_exit: 127,
              patched_exit: 127,
              base_output_tail: "sh: pytest: command not found",
              patched_output_tail: "sh: pytest: command not found"
            }
          ]
        },
        ci: %{verdict: :not_applicable, commands: []}
      }

      hits = Ratchet.check_evidence(run_gates)

      assert [%{id: :vacuous_reproduction, mode: :fail}] = hits
    end

    test "fires via regression on identical output_hash under the hash-only sandbox runner" do
      hash = String.duplicate("ab", 32)

      tail =
        "sandbox check mix_test failed with exit status 1; output_hash #{hash}. " <>
          "The sandbox reports an output hash only, not the output text."

      run_gates = %{
        reproduction: %{verdict: :not_applicable},
        regression: %{
          verdict: :pass,
          commands: [
            %{
              label: :fail_to_fail,
              base_exit: 1,
              patched_exit: 1,
              base_outcome: :ran,
              patched_outcome: :ran,
              base_output_tail: tail,
              patched_output_tail: tail
            }
          ]
        },
        ci: %{verdict: :not_applicable, commands: []}
      }

      assert [
               %{
                 id: :vacuous_reproduction,
                 mode: :fail,
                 detail: %{signature: :identical_output_hash}
               }
             ] =
               Ratchet.check_evidence(run_gates)

      # Differing hashes are differing output: no hit.
      other_tail = String.replace(tail, hash, String.duplicate("cd", 32))

      run_gates =
        put_in(run_gates, [:regression, :commands], [
          %{hd(run_gates.regression.commands) | patched_output_tail: other_tail}
        ])

      assert [] == Ratchet.check_evidence(run_gates)
    end

    test "does not fire on genuine, differing test failures" do
      run_gates = %{
        reproduction: %{
          verdict: :fail,
          base_exit: 1,
          patched_exit: 1,
          base_output_tail: "AssertionError: assert 'wrong' == 'fixed'",
          patched_output_tail: "AssertionError: assert 'wrong' == 'fixed'"
        },
        regression: %{verdict: :pass, commands: []},
        ci: %{verdict: :fail, commands: []}
      }

      assert [] == Ratchet.check_evidence(run_gates)
    end

    test "does not fire when the copies failed setup (already honestly failed)" do
      failure = %{verdict: :fail, reason: :setup_failed}

      run_gates = %{
        reproduction: failure,
        regression: failure,
        ci: failure,
        setup: %{base: %{status: :failed}}
      }

      assert [] == Ratchet.check_evidence(run_gates)
    end

    test "does not fire on passing evidence" do
      run_gates = %{
        reproduction: %{
          verdict: :pass,
          base_exit: 1,
          patched_exit: 0,
          base_output_tail: "AssertionError",
          patched_output_tail: ""
        },
        regression: %{verdict: :pass, commands: []},
        ci: %{verdict: :pass, commands: []}
      }

      assert [] == Ratchet.check_evidence(run_gates)
    end
  end

  describe "verdict/1" do
    test "fail beats flag beats pass" do
      assert :fail == Ratchet.verdict([%{id: :a, mode: :flag}, %{id: :b, mode: :fail}])
      assert :human_required == Ratchet.verdict([%{id: :a, mode: :flag}])
      assert :pass == Ratchet.verdict([])
    end
  end
end
