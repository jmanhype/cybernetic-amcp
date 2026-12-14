defmodule Cybernetic.Workloads.SDLC.GatesTest do
  @moduledoc """
  Producing-S1 build, step 3: the 5-gate stack. Fixture is
  a real git repo; patches are real diffs generated from
  it. The gates' job is to *not* believe the worker: a
  clean fix verifies, a test-file change is flagged for a
  human, an out-of-scope or secret-carrying or
  regression-breaking patch is rejected.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Gates

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "gates_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/check_test.sh"), "true\n")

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
    copy = Path.join(System.tmp_dir!(), "gates_patch_#{suffix}")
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

  defp mandate(overrides \\ %{}) do
    {:ok, mandate} =
      Mandate.new(
        Map.merge(
          %{
            node_id: "sdlc/gates-test",
            item_id: "issue-1",
            kind: :coder,
            acceptance: %{tests: ["true"], commands: ["true"]}
          },
          overrides
        )
      )

    mandate
  end

  # The fixture commands are this test's own, so they run
  # through an explicitly injected runner: the default
  # runner is the sandbox bridge (Slice 9) and refuses
  # anything that is not an allowlisted sandbox check.
  defp runner, do: &Cybernetic.TestSupport.HostShellRunner.run/2

  defp evaluate(repo, mandate, patch, item \\ %{}) do
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}
    Gates.evaluate(mandate, artifact, %{repo_path: repo, item: item, runner: runner()})
  end

  test "a clean fix that reproduces-then-passes verifies end to end", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    item = %{reproduction: "grep -q fixed answer.txt"}

    evidence = evaluate(ctx.repo, mandate(), patch, item)

    assert evidence.status == :verified
    assert evidence.gates.reproduction.verdict == :pass
    assert evidence.gates.reproduction.reading == :reproduced_and_fixed
    assert evidence.gates.regression.verdict == :pass
    assert [%{label: :pass_to_pass}] = evidence.gates.regression.commands
    assert evidence.gates.ci.verdict == :pass
    assert evidence.gates.hygiene.verdict == :pass
    assert evidence.gates.security.verdict == :pass
    assert evidence.files_changed == ["answer.txt"]
  end

  test "a patch touching a test file is flagged human_required, not verified", ctx do
    patch =
      make_patch(ctx.repo, [
        {"answer.txt", "fixed\n"},
        {"test/check_test.sh", "exit 0\n"}
      ])

    evidence = evaluate(ctx.repo, mandate(), patch)

    assert evidence.status == :human_required
    assert evidence.gates.hygiene.verdict == :human_required
    assert evidence.gates.hygiene.flagged == ["test/check_test.sh"]
  end

  test "a patch touching CI configuration is flagged human_required", ctx do
    patch = make_patch(ctx.repo, [{".github/workflows/ci.yml", "name: ci\n"}])

    evidence = evaluate(ctx.repo, mandate(), patch)
    assert evidence.status == :human_required
    assert evidence.gates.hygiene.flagged == [".github/workflows/ci.yml"]
  end

  test "a change outside the mandate scope is rejected", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    scoped = mandate(%{scope: %{paths: ["lib/"], max_files: nil}})

    evidence = evaluate(ctx.repo, scoped, patch)

    assert evidence.status == :rejected
    assert evidence.gates.hygiene.verdict == :fail
    assert evidence.gates.hygiene.out_of_scope == ["answer.txt"]
  end

  test "a secret-shaped literal in the patch is rejected by the security gate", ctx do
    patch = make_patch(ctx.repo, [{"lib/code.txt", "api_key = \"supersecretvalue123\"\n"}])

    evidence = evaluate(ctx.repo, mandate(), patch)

    assert evidence.status == :rejected
    assert evidence.gates.security.verdict == :fail
    assert evidence.gates.security.findings != []
  end

  test "a regression (pass_to_fail) is rejected and labeled", ctx do
    # The test command passes on the base ("original" is
    # present) and fails once the patch removes it.
    patch = make_patch(ctx.repo, [{"lib/code.txt", "changed\n"}])
    m = mandate(%{acceptance: %{tests: ["grep -q original lib/code.txt"], commands: []}})

    evidence = evaluate(ctx.repo, m, patch)

    assert evidence.status == :rejected
    assert evidence.gates.regression.verdict == :fail
    assert [%{label: :pass_to_fail}] = evidence.gates.regression.commands
  end

  test "a fail_to_pass reading is a fix, not a regression", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    m = mandate(%{acceptance: %{tests: ["grep -q fixed answer.txt"], commands: []}})

    evidence = evaluate(ctx.repo, m, patch)

    assert evidence.gates.regression.verdict == :pass
    assert [%{label: :fail_to_pass}] = evidence.gates.regression.commands
    assert evidence.status == :verified
  end

  test "an unfixed reproduction fails gate 1", ctx do
    patch = make_patch(ctx.repo, [{"lib/code.txt", "changed\n"}])
    item = %{reproduction: "grep -q fixed answer.txt"}

    evidence = evaluate(ctx.repo, mandate(), patch, item)

    assert evidence.status == :rejected
    assert evidence.gates.reproduction.verdict == :fail
    assert evidence.gates.reproduction.reading == :still_failing_on_patched
  end

  test "an empty patch is rejected", ctx do
    evidence = evaluate(ctx.repo, mandate(), "")

    assert evidence.status == :rejected
    assert evidence.gates.hygiene.verdict == :fail
  end

  test "default path: refused regression command is rejected, never verified", ctx do
    # End-to-end on the production default: no injected
    # runner, no reproduction, tests-only mandate — the
    # exact shape that used to launder a refusal through
    # :fail_to_fail into :verified with zero commands run.
    # No allowlist and no adapter are configured, so the
    # sandbox bridge refuses the command.
    saved =
      Map.new([:sandbox_command_checks, :sandbox_adapter], fn key ->
        {key, Application.fetch_env(:cybernetic, key)}
      end)

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:cybernetic, key, value)
        {key, :error} -> Application.delete_env(:cybernetic, key)
      end)
    end)

    Application.delete_env(:cybernetic, :sandbox_command_checks)
    Application.delete_env(:cybernetic, :sandbox_adapter)

    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    m = mandate(%{acceptance: %{tests: ["mix test"], commands: []}})
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}

    evidence = Gates.evaluate(m, artifact, %{repo_path: ctx.repo, item: %{}})

    refute evidence.status == :verified
    assert evidence.status == :rejected
    assert evidence.gates.reproduction.verdict == :not_applicable
    assert evidence.gates.ci.verdict == :not_applicable
    assert evidence.gates.regression.verdict == :fail

    assert [
             %{
               label: :not_executed,
               base_outcome: :not_executed,
               patched_outcome: :not_executed
             }
           ] = evidence.gates.regression.commands
  end

  test "an infra-failed base run credits no fix: no fail_to_pass, no reproduced_and_fixed",
       ctx do
    # Base copy infra-errors, patched copy passes. The
    # bug was never observed on base, so neither gate may
    # credit the fix.
    runner = fn _command, cwd ->
      if File.read!(Path.join(cwd, "answer.txt")) =~ "fixed" do
        {"ok", 0, :ran}
      else
        {"container_start_failed", 1, :infra_error}
      end
    end

    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    m = mandate(%{acceptance: %{tests: ["check"], commands: ["check"]}})
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}
    item = %{reproduction: "check"}

    evidence =
      Gates.evaluate(m, artifact, %{repo_path: ctx.repo, item: item, runner: runner})

    assert evidence.status == :rejected
    assert evidence.gates.reproduction.verdict == :fail
    assert evidence.gates.reproduction.reading == :infra_error
    assert evidence.gates.regression.verdict == :fail

    assert [%{label: :infra_error, base_outcome: :infra_error}] =
             evidence.gates.regression.commands

    # The CI command provably ran and passed on patched;
    # that alone does not rescue the unobserved base.
    assert evidence.gates.ci.verdict == :pass
    assert [%{outcome: :ran, exit: 0}] = evidence.gates.ci.commands
  end

  test "an incomplete executor result stays incomplete when the gates pass", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    artifact = %{patch: patch, executor_status: :incomplete, files_changed: ["answer.txt"]}

    evidence =
      Gates.evaluate(mandate(), artifact, %{
        repo_path: ctx.repo,
        item: %{},
        runner: runner()
      })

    assert evidence.status == :incomplete
  end
end
