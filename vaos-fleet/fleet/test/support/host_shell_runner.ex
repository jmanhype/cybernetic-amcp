defmodule Cybernetic.TestSupport.HostShellRunner do
  @moduledoc """
  Test-only runner for the gate/tester seam
  (`fun.(command, cwd) :: {output, exit_code}`).

  Since Slice 9 the production default runner is the
  sandbox bridge (`Cybernetic.Workloads.SDLC.SandboxRunner`)
  and refuses every command that is not an allowlisted
  sandbox check. Tests of the gate and tester *logic* —
  four-state readings, isolation of the copy, verdict
  recording — still need commands that really run against
  their fixture repos. Those commands are the tests' own
  fixtures (`true`, `grep -q fixed answer.txt`), so the
  tests inject this runner explicitly through the same
  `ctx.runner` / `target.runner` seam an operator would
  use. It lives under `test/support` and is compiled only
  in the test environment: it is not a production
  fallback and nothing in `lib/` refers to it.
  """

  @doc "Run a test-authored fixture command with the host shell in `cwd`."
  @spec run(String.t(), Path.t()) :: {String.t(), non_neg_integer()}
  def run(command, cwd) do
    System.cmd("sh", ["-c", command], cd: cwd, stderr_to_stdout: true)
  end
end
