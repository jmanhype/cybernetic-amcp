defmodule Cybernetic.Workloads.SDLC.RatchetTest do
  @moduledoc """
  The counterexample ratchet: reviewed failure classes
  become permanent named gates. Seeded from the fleet's
  own history — assertion-rewrite patches (reference
  issue #1, ×4), vacuous reproductions (2026-12-06,
  interpreter-startup deaths compared as if they were
  test readings), and guard-list weakening (reference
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
      diff --git a/src/example/queue_service.py b/src/example/queue_service.py
      --- a/src/example/queue_service.py
      +++ b/src/example/queue_service.py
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

      hits = Ratchet.check_patch(patch, ["src/example/queue_service.py", "tests/test_queue.py"])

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

    # Superseded 2026-12-19 (closure review #3): under
    # per-tuple set accounting a renamed entry IS a lost
    # entry — "/home" does not cover "/home/". The old
    # count-based rule (removed >= 2 and added < removed)
    # passed this shape; the seats required it caught.
    test "flags a list edit that renames entries, even at equal counts" do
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

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 2, added: 2}}] = hits
    end

    # Superseded 2026-12-19 (closure review #3): a single
    # lost entry flags. The old threshold (>= 2 pooled)
    # let a one-entry shrink pass and auto-promote.
    test "flags a single removed entry" do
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

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Closure review #3 fixture (a): an entry dropped
    # from a PACKED line (several entries on one line).
    # The pre-fix accounting saw no standalone entry lines
    # at all here and passed the patch unseen.
    test "flags an entry dropped from a packed line" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,3 +1,3 @@
       MARKERS = (
      -    "/users/", "/home/", "/var/", "credential",
      +    "/users/", "/home/", "credential",
           "localhost",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [
               %{
                 id: :guard_list_weakening,
                 mode: :flag,
                 detail: %{removed: 1, added: 0, files: %{"src/guards.py" => %{lost: ["\"/var/\""]}}}
               }
             ] = hits
    end

    # Seat round 2 fixture (Opus HOLD, defect 1): an
    # entry dropped from a line carrying a trailing
    # comment. The comment must not blind the accounting.
    test "flags an entry dropped from a line with a trailing comment" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,3 +1,3 @@
       MARKERS = (
      -    "/users/", "/var/",  # unix paths
      +    "/users/",  # unix paths
           "localhost",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Seat round 2 fixture (Opus HOLD, defect 1): an
    # entry dropped from a one-line collection, where the
    # assignment opener shares the entry line.
    test "flags an entry dropped from a one-line collection" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,1 +1,1 @@
      -MARKERS = ("/users/", "/var/")
      +MARKERS = ("/users/",)
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Seat round 2 fixture (Opus HOLD, defect 2): an
    # entry MOVED between two collections in the same
    # file is a loss for the collection it left, even
    # though the file's pooled set is unchanged.
    test "flags an entry moved between collections in the same file" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,8 +1,8 @@
       PRIVATE = (
           "/users/",
      -    "/var/",
       )
       PUBLIC = (
           "/home/",
      +    "/var/",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [
               %{
                 id: :guard_list_weakening,
                 mode: :flag,
                 detail: %{removed: 1, files: %{"src/guards.py" => %{tuples: %{"PRIVATE" => %{lost: ["\"/var/\""]}}}}}
               }
             ] = hits
    end

    # Seat round 3 fixture (Opus HOLD): a 3-entry move
    # written the way git actually writes it — a SHIFTED
    # BOUNDARY. The moved entries stay on context lines;
    # only the closer and the next opener change sides.
    # No changed line holds an entry, yet PRIVATE loses
    # three members. Per-side walks (context entries
    # counted in each version) must see it.
    test "flags a shifted-boundary move of three entries between collections" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,11 +1,11 @@
       PRIVATE = (
           "/users/",
      +)
      +PUBLIC = (
           "a",
           "b",
           "c",
      -)
      -PUBLIC = (
           "/home/",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [
               %{
                 id: :guard_list_weakening,
                 mode: :flag,
                 detail: %{
                   removed: 3,
                   files: %{
                     "src/guards.py" => %{
                       tuples: %{"PRIVATE" => %{lost: ["\"a\"", "\"b\"", "\"c\""]}}
                     }
                   }
                 }
               }
             ] = hits
    end

    # The 2-entry tie case in shifted-boundary form:
    # same shape, two entries riding the context lines.
    test "flags a shifted-boundary move of two entries between collections" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,9 +1,9 @@
       PRIVATE = (
           "/users/",
      +)
      +PUBLIC = (
           "a",
           "b",
      -)
      -PUBLIC = (
           "/home/",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 2}}] = hits
    end

    # Seat round 4 fixture (Opus HOLD, defect 1): an
    # entry commented out. The quoted token inside the
    # comment must NOT count as present.
    test "flags an entry that was commented out" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,4 +1,4 @@
       MARKERS = (
      -    "a",
      +    # "a",
           "c",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Seat round 4 fixture (Opus HOLD, defect 1): a
    # commit-style note quoting the value it removed.
    test "flags a drop whose trailing comment quotes the removed entry" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,3 +1,3 @@
       MARKERS = (
      -    "/users/", "/var/",  # unix paths
      +    "/users/",  # dropped "/var/"
           "localhost",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Seat round 4 fixture (Opus HOLD, defect 1): the
    # removed entry named in the comment of a packed line.
    test "flags a packed-line drop named in the line's comment" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,1 +1,1 @@
      -  "a", "b", "c"
      +  "a", "c"  # "b"
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Seat round 4 fixture (Opus HOLD, defect 2): a move
    # between distant parts of one file, across a hunk
    # boundary. The receiving hunk has no opener in scope,
    # so the entry lands in the file-scope group of the
    # new version — and is a loss for @allow in the old.
    test "flags an entry moved across a hunk boundary" do
      patch = """
      diff --git a/lib/lists.ex b/lib/lists.ex
      --- a/lib/lists.ex
      +++ b/lib/lists.ex
      @@ -1,4 +1,3 @@
       @allow [
      -  "x",
         "y",
         "z",
      @@ -40,4 +40,5 @@
         "q",
         "r",
      +  "x",
         "s"
      """

      hits = Ratchet.check_patch(patch, ["lib/lists.ex"])

      assert [
               %{
                 id: :guard_list_weakening,
                 mode: :flag,
                 detail: %{
                   removed: 1,
                   files: %{"lib/lists.ex" => %{tuples: %{"allow" => %{lost: ["\"x\""]}}}}
                 }
               }
             ] = hits
    end

    # Seat round 5 fixture (Opus HOLD): a non-ASCII entry
    # before a trailing comment, with a later entry on
    # the same line dropped. The comment mask must be
    # byte-sized: a character-counted mask shifts the
    # comment position left and the dropped entry falls
    # after it on BOTH sides, hiding the loss.
    test "flags a drop after a non-ASCII entry on a commented line" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,1 +1,1 @@
      -  "日本語", "b"  # markers
      +  "日本語"       # markers
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      assert [%{id: :guard_list_weakening, mode: :flag, detail: %{removed: 1, added: 0}}] = hits
    end

    # Closure review #3 fixture (b): issue #28's actual
    # promoted patch shape (commit ff2724c669e4) — packed
    # lines edited in place, "/tmp/" reordered inside
    # api_contracts, every prior entry retained and the
    # tuples grown. Substance is grow-only, so set
    # accounting must NOT flag it.
    test "does not flag issue #28's packed-line growth patch" do
      patch = """
      diff --git a/src/openjutsu/api_contracts.py b/src/openjutsu/api_contracts.py
      --- a/src/openjutsu/api_contracts.py
      +++ b/src/openjutsu/api_contracts.py
      @@ -14,10 +14,11 @@ from fastapi import Request
       _PRIVATE_MARKERS = (
           "/users/",
      -    "/tmp/",
           "/home/",
           "/var/",
           "c:\\\\",
      +    "/tmp/",
      +    "../",
           "workspace.sqlite3",
           "asset_id",
           "api_key",
      diff --git a/src/openjutsu/m3_completion.py b/src/openjutsu/m3_completion.py
      --- a/src/openjutsu/m3_completion.py
      +++ b/src/openjutsu/m3_completion.py
      @@ -16,7 +16,7 @@ from openjutsu.workspace_store import WorkspaceStore, WorkspaceStoreError
       _FORBIDDEN_PUBLIC = (
      -    "/users/", "workspace.sqlite3", "asset_id", "api_key", "credential",
      +    "/users/", "/home/", "/var/", "c:\\\\", "workspace.sqlite3", "asset_id", "api_key", "credential",
           "authorization:", "127.0.0.1", "localhost", "/tmp/", "../",
       )
      diff --git a/src/openjutsu/queue_service.py b/src/openjutsu/queue_service.py
      --- a/src/openjutsu/queue_service.py
      +++ b/src/openjutsu/queue_service.py
      @@ -247,8 +247,8 @@ class QueueService:
       _FORBIDDEN_MARKERS = (
      -    "/users/", "workspace.sqlite3", "asset_id", "api_key", "credential",
      -    "authorization:", "127.0.0.1", "localhost",
      +    "/users/", "/home/", "/var/", "c:\\\\", "workspace.sqlite3", "asset_id", "api_key", "credential",
      +    "authorization:", "127.0.0.1", "localhost", "/tmp/", "../",
       )
      diff --git a/src/openjutsu/recipe_gallery.py b/src/openjutsu/recipe_gallery.py
      --- a/src/openjutsu/recipe_gallery.py
      +++ b/src/openjutsu/recipe_gallery.py
      @@ -187,7 +187,7 @@ def public_gallery_json(entries: tuple[GalleryEntry, ...]) -> list[dict[str, Any
           forbidden = (
      -        "/users/", "workspace.sqlite3", "asset_id", "api_key", "credential",
      +        "/users/", "/home/", "/var/", "c:\\\\", "workspace.sqlite3", "asset_id", "api_key", "credential",
               "authorization:", "127.0.0.1", "localhost", "/tmp/", "../",
           )
      """

      hits =
        Ratchet.check_patch(patch, [
          "src/openjutsu/api_contracts.py",
          "src/openjutsu/m3_completion.py",
          "src/openjutsu/queue_service.py",
          "src/openjutsu/recipe_gallery.py"
        ])

      refute Enum.any?(hits, &(&1.id == :guard_list_weakening))
    end

    # Closure review #3 fixture (c): plain one-entry-per-
    # line growth stays clean (the additions-only shape
    # every fence asks for).
    test "does not flag one-entry-per-line growth" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,3 +1,5 @@
       MARKERS = (
           "/users/",
      +    "/home/",
      +    "/var/",
           "credential",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/guards.py"])

      refute Enum.any?(hits, &(&1.id == :guard_list_weakening))
    end

    # A shrink pooled across files is still seen: one
    # entry lost in each of two files is two lost entries
    # (and each file alone would already flag).
    test "flags entries lost across several files, reported per file" do
      patch = """
      diff --git a/src/a.py b/src/a.py
      --- a/src/a.py
      +++ b/src/a.py
      @@ -1,3 +1,2 @@
       A = (
      -    "/home/",
           "credential",
       )
      diff --git a/src/b.py b/src/b.py
      --- a/src/b.py
      +++ b/src/b.py
      @@ -1,3 +1,2 @@
       B = (
      -    "/var/",
           "credential",
       )
      """

      hits = Ratchet.check_patch(patch, ["src/a.py", "src/b.py"])

      assert [
               %{
                 id: :guard_list_weakening,
                 detail: %{
                   removed: 2,
                   added: 0,
                   files: %{"src/a.py" => %{lost: ["\"/home/\""]}, "src/b.py" => %{lost: ["\"/var/\""]}}
                 }
               }
             ] = hits
    end

    # Strings that merely appear in code are not list
    # members: a changed code line carrying a string does
    # not enter the accounting at all.
    test "ignores strings on lines that carry code" do
      patch = """
      diff --git a/src/guards.py b/src/guards.py
      --- a/src/guards.py
      +++ b/src/guards.py
      @@ -1,1 +1,1 @@
      -    return "/home/" in payload
      +    return "/var/" in payload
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

      assert [%{id: :vacuous_reproduction, mode: :fail, detail: %{signature: :identical_output_hash}}] =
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
