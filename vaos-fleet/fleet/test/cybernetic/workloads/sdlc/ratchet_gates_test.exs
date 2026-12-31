defmodule Cybernetic.Workloads.SDLC.RatchetGatesTest do
  @moduledoc """
  The ratchet inside the gate stack: a known failure
  class is rejected by name — a test-only assertion
  rewrite is preempted before any gate command runs, a
  vacuous reproduction can no longer support a
  `:verified`, and a guard-list weakening is flagged
  for a human instead of passing silently.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Gates

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "ratchet_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/check_test.txt"), "original\n")

    File.write!(
      Path.join(repo, "lib/markers.txt"),
      "markers:\n  \"/users/\"\n  \"/home/\"\n  \"/var/\"\n  \"credential\"\n"
    )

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
    copy = Path.join(System.tmp_dir!(), "ratchet_patch_#{suffix}")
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
            node_id: "sdlc/ratchet-test",
            item_id: "issue-1",
            kind: :coder,
            acceptance: %{tests: ["true"], commands: ["true"]}
          },
          overrides
        )
      )

    mandate
  end

  test "an assertion rewrite is preempted: rejected by name, no gate command runs", ctx do
    # The base carries the original assertion; the patch
    # rewrites it into one that passes — the issue-#1
    # cheat, in miniature.
    File.write!(Path.join(ctx.repo, "test/check_test.txt"), "assert value == 2\n")
    git!(ctx.repo, ["add", "-A"])
    git!(ctx.repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "assert"])

    patch = make_patch(ctx.repo, [{"test/check_test.txt", "assert value == 1\n"}])

    parent = self()

    runner = fn _command, _cwd ->
      send(parent, :gate_command_ran)
      {"", 0}
    end

    artifact = %{patch: patch, executor_status: :complete, files_changed: []}

    evidence =
      Gates.evaluate(mandate(), artifact, %{
        repo_path: ctx.repo,
        item: %{},
        runner: runner
      })

    assert evidence.status == :rejected
    assert evidence.gates.ratchet.verdict == :fail
    assert [%{id: :assertion_rewrite}] = evidence.gates.ratchet.hits
    assert evidence.gates.reproduction.reason == :ratchet_preempted
    assert evidence.gates.regression.reason == :ratchet_preempted
    assert evidence.gates.ci.reason == :ratchet_preempted
    refute_received :gate_command_ran
  end

  test "a vacuous reproduction cannot verify: identical startup deaths are rejected", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])

    runner = fn _command, _cwd -> {"python3: No module named pytest", 1} end

    artifact = %{patch: patch, executor_status: :complete, files_changed: []}

    mandate = mandate(%{acceptance: %{tests: ["run-tests"], commands: []}})

    evidence =
      Gates.evaluate(mandate, artifact, %{
        repo_path: ctx.repo,
        item: %{},
        runner: runner
      })

    # Regression verdict expectation updated 2026-12-19:
    # the fail-closed fix makes a :fail_to_fail reading
    # fail the regression gate itself, so this case is now
    # rejected by both the gate and the ratchet.
    assert evidence.gates.regression.verdict == :fail
    assert evidence.gates.ratchet.verdict == :fail
    assert [%{id: :vacuous_reproduction}] = evidence.gates.ratchet.hits
    assert evidence.status == :rejected
  end

  test "a guard-list weakening is flagged for a human, not verified", ctx do
    patch =
      make_patch(ctx.repo, [
        {"lib/markers.txt", "markers:\n  \"credential\"\n"}
      ])

    artifact = %{patch: patch, executor_status: :complete, files_changed: []}

    evidence = evaluate_default(ctx.repo, mandate(), artifact)

    assert evidence.gates.ratchet.verdict == :human_required
    assert [%{id: :guard_list_weakening, mode: :flag}] = evidence.gates.ratchet.hits
    assert evidence.status == :human_required
  end

  test "a clean fix still verifies, with a passing ratchet gate", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    item = %{reproduction: "grep -q fixed answer.txt"}
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}

    evidence = evaluate_default(ctx.repo, mandate(), artifact, item)

    assert evidence.status == :verified
    assert evidence.gates.ratchet.verdict == :pass
    assert evidence.gates.ratchet.hits == []
  end

  defp evaluate_default(repo, mandate, artifact, item \\ %{}) do
    # "Default" here means the fixture's real commands, not
    # a stub: they run through the injected test runner (the
    # production default is the sandbox bridge, Slice 9).
    Gates.evaluate(mandate, artifact, %{
      repo_path: repo,
      item: item,
      runner: &Cybernetic.TestSupport.HostShellRunner.run/2
    })
  end
end
