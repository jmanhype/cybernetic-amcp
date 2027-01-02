defmodule Cybernetic.Workloads.SDLC.GatesPythonSetupTest do
  @moduledoc """
  Container-capability build (2026-12-06): the gate
  stack against a Python target. The copies are
  prepared (venv + installs through the runner seam)
  before the gate commands run, the evidence carries
  the setup records and the commands' output tails,
  and a setup failure fails the command gates as
  `:setup_failed` — never as a test verdict. A
  non-Python target's evidence is unchanged in shape.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Gates

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "gates_py_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")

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
    copy = Path.join(System.tmp_dir!(), "gates_py_patch_#{suffix}")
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
        node_id: "sdlc/gates-python-test",
        item_id: "issue-1",
        kind: :coder,
        acceptance: %{tests: ["grep -q fixed answer.txt"], commands: ["grep fixed answer.txt"]}
      })

    mandate
  end

  # A runner that simulates the Python toolchain for
  # setup commands (creating a working .venv marker in
  # the copy) and executes everything else — including
  # the gate commands, which arrive as their own
  # strings — under a real shell.
  defp sim_runner(opts \\ []) do
    fn command, cwd ->
      send(self(), {:ran, command, cwd})
      simulate(command, cwd, opts)
    end
  end

  defp simulate(command, cwd, opts) do
    cond do
      String.contains?(command, "python3 -m venv") ->
        make_venv(command, cwd, opts)

      String.contains?(command, "pip install") ->
        {"Successfully installed", 0}

      String.contains?(command, "import pytest") ->
        {"", 0}

      String.contains?(command, "import playwright") ->
        {"ModuleNotFoundError", 1}

      String.contains?(command, "command -v") ->
        {"", 1}

      true ->
        System.cmd("sh", ["-c", command], cd: cwd, stderr_to_stdout: true)
    end
  end

  defp make_venv(_command, cwd, opts) do
    if opts[:fail_venv] do
      {"venv: error: cannot create", 1}
    else
      bin = Path.join(cwd, ".venv/bin")
      File.mkdir_p!(bin)
      File.write!(Path.join(bin, "python"), "#!/bin/sh\nexit 0\n")
      {"", 0}
    end
  end

  defp ran_commands do
    receive do
      {:ran, command, _cwd} -> [command | ran_commands()]
    after
      0 -> []
    end
  end

  defp evaluate(repo, patch, runner) do
    artifact = %{patch: patch, executor_status: :complete, files_changed: []}
    item = %{reproduction: "grep -q fixed answer.txt"}

    Gates.evaluate(mandate(), artifact, %{repo_path: repo, item: item, runner: runner})
  end

  test "a Python target is prepared, and its evidence carries setup and output tails", ctx do
    File.write!(Path.join(ctx.repo, "pyproject.toml"), "[project]\nname = \"fixture\"\n")
    git!(ctx.repo, ["add", "-A"])
    git!(ctx.repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "python"])

    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    evidence = evaluate(ctx.repo, patch, sim_runner())

    assert evidence.status == :verified
    assert evidence.setup.base.status == :ok
    assert evidence.setup.patched.status == :ok
    assert Enum.map(evidence.setup.base.steps, & &1.step) == [:venv, :project]

    # The gate verdicts rest on captured output, not
    # bare exit codes.
    assert evidence.gates.ci.commands |> hd() |> Map.get(:output_tail) == "fixed"
    assert Map.has_key?(evidence.gates.reproduction, :base_output_tail)
    assert Map.has_key?(evidence.gates.reproduction, :patched_output_tail)
    assert evidence.gates.reproduction.reading == :reproduced_and_fixed

    commands = ran_commands()
    assert Enum.any?(commands, &String.contains?(&1, "python3 -m venv"))
    # Gate commands reach the runner as the mandate's
    # own strings — no env prefix is prepended (the
    # prefix made every wrapped command unmappable
    # under the sandbox allowlist; see RepoSetup).
    refute Enum.any?(commands, &String.contains?(&1, "export PATH="))
    assert "grep -q fixed answer.txt" in commands
  end

  test "a setup failure fails the command gates as setup_failed, never as a test verdict", ctx do
    File.write!(Path.join(ctx.repo, "pyproject.toml"), "[project]\nname = \"fixture\"\n")
    git!(ctx.repo, ["add", "-A"])
    git!(ctx.repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "python"])

    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    evidence = evaluate(ctx.repo, patch, sim_runner(fail_venv: true))

    assert evidence.status == :rejected
    assert evidence.gates.reproduction == %{verdict: :fail, reason: :setup_failed}
    assert evidence.gates.regression == %{verdict: :fail, reason: :setup_failed}
    assert evidence.gates.ci == %{verdict: :fail, reason: :setup_failed}
    refute Map.has_key?(evidence.gates.reproduction, :reading)

    assert evidence.setup.base.status == :failed
    assert evidence.setup.base.failed_step == :venv
    assert evidence.setup.patched == :not_attempted

    # The non-command gates still ran on the patch itself.
    assert evidence.gates.hygiene.verdict == :pass
    assert evidence.gates.security.verdict == :pass
  end

  test "a non-Python target's evidence carries no setup record", ctx do
    patch = make_patch(ctx.repo, [{"answer.txt", "fixed\n"}])
    evidence = evaluate(ctx.repo, patch, sim_runner())

    assert evidence.status == :verified
    refute Map.has_key?(evidence, :setup)
    # Output tails are recorded for every target.
    assert evidence.gates.ci.commands |> hd() |> Map.get(:output_tail) == "fixed"
  end
end
