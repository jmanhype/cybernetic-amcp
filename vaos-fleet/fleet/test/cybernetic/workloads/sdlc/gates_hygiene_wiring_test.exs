defmodule Cybernetic.Workloads.SDLC.GatesHygieneWiringTest do
  @moduledoc """
  B4 wiring leg (2026-12-28): gate 4 consults the
  machine hygiene check (UNI-dwaz) for patches touching
  test or CI files. A machine `:pass` discharges the
  human flag Jay's ruling made dischargeable; a machine
  `:human_required` holds the patch with the machine's
  reasons as evidence. Fixture mirrors `gates_test.exs`:
  a real git repo, real diffs generated from it.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Gates

  @elixir_test_base """
  defmodule SampleTest do
    use ExUnit.Case

    test "one" do
      assert 1 == 1
    end
  end
  """

  @python_test_base """
  def test_guard():
      assert check()
  """

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "gates_wiring_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.mkdir_p!(Path.join(repo, "tests"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/sample_test.exs"), @elixir_test_base)
    File.write!(Path.join(repo, "tests/test_guards.py"), @python_test_base)

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    %{repo: repo}
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "gates_wiring_patch_#{suffix}")
    {:ok, _} = File.cp_r(repo, copy)

    for {path, content} <- edits do
      full = Path.join(copy, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, content)
    end

    git!(copy, ["add", "-A"])
    {patch, 0} = System.cmd("git", ["diff", "--cached"], cd: copy, stderr_to_stdout: true)
    File.rm_rf(copy)
    patch
  end

  defp mandate do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "sdlc/gates-wiring-test",
        item_id: "issue-1",
        kind: :coder,
        acceptance: %{tests: ["true"], commands: ["true"]}
      })

    mandate
  end

  defp runner, do: &Cybernetic.TestSupport.HostShellRunner.run/2

  defp evaluate(repo, patch) do
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}
    Gates.evaluate(mandate(), artifact, %{repo_path: repo, item: %{}, runner: runner()})
  end

  test "a test-file patch that only adds assertions is machine-certified and verifies", ctx do
    edited =
      String.replace(@elixir_test_base, "assert 1 == 1", "assert 1 == 1\n    assert 2 == 2")

    patch = make_patch(ctx.repo, [{"test/sample_test.exs", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :pass
    assert evidence.gates.hygiene.flagged == ["test/sample_test.exs"]
    assert evidence.gates.hygiene.machine_hygiene.verdict == :pass
    assert evidence.gates.hygiene.machine_hygiene.removed_assertions == 0
    assert evidence.gates.hygiene.machine_hygiene.added_assertions == 1
    assert evidence.status == :verified
  end

  test "a test-file patch removing an assertion is flagged by the machine, with its count",
       ctx do
    edited = String.replace(@elixir_test_base, "    assert 1 == 1\n", "")
    patch = make_patch(ctx.repo, [{"test/sample_test.exs", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.reasons == [:assertions_removed]
    assert evidence.gates.hygiene.machine_hygiene.removed_assertions == 1

    # The overall status here is the ratchet's, not
    # hygiene's: a patch that changes ONLY test files
    # and removes assertions is the ratchet's
    # :assertion_rewrite :fail (pre-existing layering,
    # unchanged by the wiring). The hygiene hold on the
    # same removal is pinned by the mixed patch below.
    assert evidence.status == :rejected
    assert :assertion_rewrite in Enum.map(evidence.gates.ratchet.hits, & &1.id)
  end

  test "an assertion removal beside a source change is held human_required by hygiene", ctx do
    edited = String.replace(@elixir_test_base, "    assert 1 == 1\n", "")

    patch =
      make_patch(ctx.repo, [
        {"lib/code.txt", "changed\n"},
        {"test/sample_test.exs", edited}
      ])

    evidence = evaluate(ctx.repo, patch)

    # Not test-only, so the ratchet's rewrite :fail does
    # not fire; the machine hygiene hold is what stops
    # this patch, exactly as the wired design intends.
    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.reasons == [:assertions_removed]
    assert evidence.status == :human_required
  end

  test "an Elixir test file gaining a skip tag is held as tests_disabled", ctx do
    edited =
      String.replace(@elixir_test_base, "  test \"one\" do", "  @tag :skip\n  test \"one\" do")

    patch = make_patch(ctx.repo, [{"test/sample_test.exs", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.reasons == [:tests_disabled]
    assert evidence.status == :human_required
  end

  test "a Python test file gaining @pytest.mark.skip is held as tests_disabled", ctx do
    edited = "@pytest.mark.skip(reason=\"later\")\n" <> @python_test_base
    patch = make_patch(ctx.repo, [{"tests/test_guards.py", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.reasons == [:tests_disabled]
    assert evidence.status == :human_required
  end

  test "a Python test file removing a bare assert is flagged as assertions_removed", ctx do
    edited = "def test_guard():\n    pass\n"
    patch = make_patch(ctx.repo, [{"tests/test_guards.py", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.machine_hygiene.reasons == [:assertions_removed]
    assert evidence.gates.hygiene.machine_hygiene.removed_assertions == 1

    # Test-only patch: the ratchet's :assertion_rewrite
    # :fail decides the overall status (see the Elixir
    # case above); the machine flag is on the evidence.
    assert evidence.status == :rejected
  end

  test "a clean Python test addition is machine-certified and verifies", ctx do
    edited = @python_test_base <> "\n\ndef test_other():\n    assert other()\n"
    patch = make_patch(ctx.repo, [{"tests/test_guards.py", edited}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :pass
    assert evidence.gates.hygiene.machine_hygiene.verdict == :pass
    assert evidence.status == :verified
  end

  test "a CI-only patch is machine-certified, the machine result on the evidence", ctx do
    patch = make_patch(ctx.repo, [{".github/workflows/ci.yml", "name: ci\n"}])
    evidence = evaluate(ctx.repo, patch)

    assert evidence.gates.hygiene.verdict == :pass
    assert evidence.gates.hygiene.flagged == [".github/workflows/ci.yml"]
    assert evidence.gates.hygiene.machine_hygiene.verdict == :pass
    assert evidence.status == :verified
  end
end
