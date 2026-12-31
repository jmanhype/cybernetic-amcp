defmodule Cybernetic.Workloads.SDLC.Gates do
  @moduledoc """
  The 5-gate stack for coder output (producing-S1 build,
  step 3; RESEARCH-PRODUCING-S1.md §3.3).

  A coder worker *proposes* a patch; whether the patch
  counts is decided here, by the workload, outside the
  worker's control — the worker cannot skip, weaken, or
  grade these checks. The gates re-derive the patched
  tree themselves: the candidate patch is applied to a
  fresh copy of the base repo, and every command runs in
  a throwaway copy, never the source tree.

  1. **Reproduction** — when the item carries a
     reproduction command, it must fail on the base and
     pass on the patched tree. Anything else is a fail;
     no command means `:not_applicable`, never a
     fabricated pass.
  2. **Regression** — each of the mandate's test commands
     runs on base and patched, labeled with the four-state
     reading (`:pass_to_pass`, `:fail_to_pass`,
     `:pass_to_fail`, `:fail_to_fail`). Any `:pass_to_fail`
     is a regression and fails the gate. A `:fail_to_fail`
     also fails the gate (fail-closed, 2026-12-19): the
     mandate's tests are the item's acceptance contract,
     so a patched tree that still fails one has not
     satisfied the mandate — reading it as a pass let an
     unrepaired item record `:verified` (fleet defect,
     audit seq 11685).
  3. **Repo CI** — the mandate's acceptance commands (the
     repo's own declared checks) must all pass on the
     patched tree.
  4. **Diff hygiene** — an empty patch fails; a changed
     file outside the mandate's scope paths fails (the
     worker exceeded its mandate); a patch touching a
     test or CI file goes to the machine hygiene check
     (UNI-dwaz, `Cybernetic.Workloads.SDLC.MachineHygiene`):
     a machine `:pass` — zero assertion lines removed,
     no tests disabled, the whole patch seen — discharges
     the flag (Jay's ruling, 2026-12-28: machine hygiene
     is proven, on the dwaz accrual record and the
     pytest blind-spot cure); a machine `:human_required`
     holds the patch for a human, with the machine's
     reasons as the evidence; a machine `:fail` fails
     the gate. The machine result rides the gate
     evidence as `:machine_hygiene`. Before that ruling
     this gate blanket-flagged every test/CI touch
     `:human_required`; the blanket flag is what the
     machine check replaced.
  5. **Security** — the patch text is scanned for
     secret-shaped literals (private keys, credential
     assignments, known token shapes). A hit fails.

  6. **Ratchet** — the counterexample ratchet
     (`Cybernetic.Workloads.SDLC.Ratchet`): permanent
     named checks learned from reviewed failures. A
     patch-structural `:fail` hit (an assertion rewrite)
     preempts gates 1–3 — they are recorded
     `:ratchet_preempted` and never run. An evidence
     hit (a vacuous reproduction) rejects after the
     run gates execute. A `:flag` hit caps the status
     at `:human_required`.

  The overall status: any gate failing is `:rejected`;
  an `:incomplete` executor result stays `:incomplete`
  (its preserved diff is still gated); a hygiene flag is
  `:human_required`; otherwise `:verified` — the only
  status a human should promote to a draft PR, and the
  system itself never opens one.

  Before gates 1–3 run, each copy is prepared by
  `Cybernetic.Workloads.SDLC.Gates.RepoSetup`: a Python
  target's copy is set up with its own `.venv` and
  installed deps so its commands execute the way its
  docs prescribe. A copy that cannot be prepared fails
  the three command gates with reason `:setup_failed`
  and the setup record in the evidence — preparation
  failure is never read as a test verdict. Every gate
  command's output tail is recorded with its result:
  a verdict without the command's own words is how an
  interpreter-startup death once read as a test failure.

  ## How gate commands execute (Slice 9)

  Gate commands are target-repo code execution. With no
  `ctx.runner` injected, they run **only** through
  `Cybernetic.Workloads.SDLC.SandboxRunner`: the mandate
  command string is looked up, by exact match, in the
  operator allowlist
  (`config :cybernetic, :sandbox_command_checks`) and the
  mapped check name runs in `Cybernetic.Sandbox`. There
  is no host shell path. Runner results are tri-state
  (`:ran` | `:not_executed` | `:infra_error`; see
  `SandboxRunner`): a command that is not in the
  allowlist or a sandbox that is unavailable (the
  default adapter is the fail-closed Noop) is
  `:not_executed`, and a sandbox infrastructure fault
  or an unproven receipt is `:infra_error`. The gates
  fail closed on either — never `:verified`, never a
  gate `:pass`, and never a `:fail_to_pass` /
  `:reproduced_and_fixed` credit: a base run that did
  not provably execute cannot establish that the bug
  was present, and a patched run that did not provably
  execute cannot establish that it is fixed. (Reading
  refusals as plain exit-1 failures laundered them
  through `:fail_to_fail`, which passes; that is the
  defect the tri-state closes.) The refusal/infra text
  is in each output tail, and each command record
  carries its `base_outcome` / `patched_outcome` /
  `outcome`. An injected `ctx.runner` returning the
  legacy `{output, exit_code}` pair is read as `:ran`.

  A sandbox receipt carries an output hash, not output
  text, so under the default runner the recorded output
  tails state the check name, exit status, and output
  hash — not the command's own words. That blinds the
  ratchet's startup-signature matching under this
  runner; the ratchet instead also fires when both
  sides fail with the identical `output_hash` (see
  `Ratchet`), and a startup death whose hashes differ
  remains indistinguishable from a genuine failure in
  hash-only evidence.

  **Python targets under the default runner.**
  `RepoSetup` runs its setup steps (venv, pip installs,
  probes) and its `export …; `-prefixed gate commands
  through the same runner. Those strings are not in any
  allowlist by default, so the first setup step is
  refused and the three command gates fail as
  `:setup_failed` — the deliberate fail-closed default.
  An operator can configure the sandbox path (poll 6,
  2026-12-13): map each fixed setup-step string and the
  mandate's test command exactly in
  `:sandbox_command_checks`, with adapter checks whose
  argv performs the equivalent step inside a pinned
  image (each check is a fresh container on a read-only
  snapshot, so setup state does not carry between
  checks — the image must already carry the toolchain
  and dependencies, and installs must resolve offline).
  The `export …; ` prefix is stripped by `SandboxRunner`
  in its exact RepoSetup shape only, exports discarded,
  remainder exact-matched.

  The injected `ctx.runner` seam is unchanged: a caller
  that supplies a runner owns how its commands execute.
  The one host process this module still starts itself
  is `git apply`, an operator tool applied to the
  throwaway copy, not a mandate command.
  """

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Gates.RepoSetup
  alias Cybernetic.Workloads.SDLC.HostGit
  alias Cybernetic.Workloads.SDLC.MachineHygiene
  alias Cybernetic.Workloads.SDLC.Ratchet
  alias Cybernetic.Workloads.SDLC.SandboxRunner

  @test_file_patterns [
    ~r{(^|/)test/},
    ~r{(^|/)tests/},
    ~r{_test\.[a-z]+$},
    ~r{(^|/)test_[^/]+\.[a-z]+$},
    ~r{\.test\.[a-z]+$},
    ~r{\.spec\.[a-z]+$}
  ]

  @ci_file_patterns [
    ~r{^\.github/},
    ~r{^\.gitlab-ci\.yml$},
    ~r{^\.circleci/},
    ~r{(^|/)Jenkinsfile$},
    ~r{^\.travis\.yml$},
    ~r{(^|/)azure-pipelines\.yml$}
  ]

  @doc """
  The test-file patterns gate 4 flags by, shared with
  `Cybernetic.Workloads.SDLC.MachineHygiene` (UNI-dwaz) so
  the gate stack and the machine hygiene check can never
  disagree about what a test file is.
  """
  @spec test_file_patterns() :: [Regex.t()]
  def test_file_patterns, do: @test_file_patterns

  @doc """
  The CI-file patterns gate 4 flags by, shared with
  `Cybernetic.Workloads.SDLC.MachineHygiene` (UNI-dwaz).
  """
  @spec ci_file_patterns() :: [Regex.t()]
  def ci_file_patterns, do: @ci_file_patterns

  @secret_patterns [
    ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----/,
    ~r/(?i)(api[_-]?key|secret|token|password|passwd)\s*[:=]\s*["'][^"'\s]{8,}["']/,
    ~r/AKIA[0-9A-Z]{16}/,
    ~r/gh[pousr]_[A-Za-z0-9]{20,}/,
    ~r/sk-[A-Za-z0-9]{20,}/
  ]

  @doc """
  Evaluate a candidate patch artifact against the
  5-gate stack. `ctx` carries `:repo_path` (the pristine
  base), `:item` (the queue item; its `:reproduction`
  field feeds gate 1), and an injectable `:runner`
  (`fun.(command, cwd) :: {output, exit_code}` — read as
  `:ran` — or the tri-state
  `{output, exit_code, :ran | :not_executed | :infra_error}`,
  the same seam as the tester kind).
  """
  @spec evaluate(Mandate.t(), map(), map()) :: map()
  def evaluate(%Mandate{} = mandate, artifact, ctx) do
    runner = ctx[:runner] || (&default_runner/2)
    files = patch_files(artifact.patch)

    hygiene = gate_hygiene(mandate, artifact.patch, files)
    security = gate_security(artifact.patch)

    # The ratchet's patch-structural checks run before
    # the command gates: a known failure class fails
    # here, by name, and gates 1–3 are recorded as
    # preempted rather than spent on it.
    patch_hits = Ratchet.check_patch(artifact.patch, files)

    run_gates =
      if Ratchet.fail?(patch_hits) do
        preempted = %{
          verdict: :fail,
          reason: :ratchet_preempted,
          ratchet_hits: Enum.map(patch_hits, & &1.id)
        }

        %{reproduction: preempted, regression: preempted, ci: preempted}
      else
        evaluate_run_gates(mandate, artifact, ctx, runner)
      end

    evidence_hits =
      if Ratchet.fail?(patch_hits),
        do: [],
        else: Ratchet.check_evidence(run_gates)

    hits = patch_hits ++ evidence_hits

    ratchet = %{
      verdict: Ratchet.verdict(hits),
      hits: hits,
      registry_version: Ratchet.registry_version()
    }

    gates = %{
      reproduction: run_gates.reproduction,
      regression: run_gates.regression,
      ci: run_gates.ci,
      hygiene: hygiene,
      security: security,
      ratchet: ratchet
    }

    evidence = %{status: overall_status(artifact, gates), gates: gates, files_changed: files}

    # The copies' setup records (RepoSetup) ride the
    # evidence when a copy was actually prepared — a
    # Python target's venv/install/browser record, or a
    # setup failure. Non-Python targets prepare nothing
    # and their evidence is exactly what it was.
    case run_gates do
      %{setup: setup} when is_map(setup) -> Map.put(evidence, :setup, setup)
      _no_setup -> evidence
    end
  end

  # The command-running gates share one setup: a base copy
  # and a patched copy (the artifact patch applied to a
  # fresh copy of the base — never the worker's workdir).
  # Each copy is then prepared by RepoSetup: a Python
  # target's copy gets its own `.venv` and installed
  # deps, and the gates' commands run through the
  # prepared runner so `python` resolves to that venv.
  # A copy that cannot be prepared fails all three
  # command gates as `:setup_failed` — a preparation
  # failure is recorded as itself, never as a test
  # verdict (the failure mode this replaces compared two
  # identical interpreter-startup deaths as a
  # reproduction reading).
  defp evaluate_run_gates(mandate, artifact, ctx, runner) do
    with {:ok, base_copy} <- isolated_copy(ctx.repo_path),
         {:ok, patched_copy} <- isolated_copy(ctx.repo_path),
         :ok <- apply_patch(patched_copy, artifact.patch) do
      try do
        case prepare_copies(base_copy, patched_copy, runner) do
          {:ok, prepared_runner, setup} ->
            %{
              reproduction: gate_reproduction(ctx.item, base_copy, patched_copy, prepared_runner),
              regression: gate_regression(mandate, base_copy, patched_copy, prepared_runner),
              ci: gate_ci(mandate, patched_copy, prepared_runner),
              setup: setup
            }

          {:error, setup} ->
            failure = %{verdict: :fail, reason: :setup_failed}

            %{
              reproduction: failure,
              regression: failure,
              ci: failure,
              setup: setup
            }
        end
      after
        File.rm_rf(base_copy)
        File.rm_rf(patched_copy)
      end
    else
      {:error, reason} ->
        failure = %{verdict: :fail, reason: inspect(reason)}

        %{
          reproduction: failure,
          regression: failure,
          ci: failure
        }
    end
  end

  # Prepare both copies, threading the runner: each
  # preparation wraps the runner for its own copy only,
  # so the composed runner dispatches by working
  # directory. When neither copy is a prepared target
  # the setup is nil and the evidence carries no setup
  # record at all.
  defp prepare_copies(base_copy, patched_copy, runner) do
    case RepoSetup.prepare(base_copy, runner) do
      {:error, record} ->
        {:error, %{base: record, patched: :not_attempted}}

      {:ok, base_runner, base_record} ->
        case RepoSetup.prepare(patched_copy, base_runner) do
          {:error, record} ->
            {:error, %{base: base_record, patched: record}}

          {:ok, prepared_runner, patched_record} ->
            {:ok, prepared_runner, setup_record(base_record, patched_record)}
        end
    end
  end

  defp setup_record(%{status: :not_applicable}, %{status: :not_applicable}), do: nil

  defp setup_record(base_record, patched_record),
    do: %{base: base_record, patched: patched_record}

  # One gate command through the runner seam, normalized
  # to the tri-state. The legacy injected pair is `:ran`;
  # a malformed runner result is `:infra_error`.
  defp run_command(runner, command, cwd) do
    runner.(command, cwd) |> SandboxRunner.normalize_result()
  end

  # The outcome a pair of runs is read as when either
  # side did not provably execute: `:infra_error` (an
  # attempted-but-unproven run) outranks
  # `:not_executed`, and `nil` means both sides ran and
  # the exit codes may be compared.
  defp unproven_outcome(:ran, :ran), do: nil
  defp unproven_outcome(:infra_error, _patched), do: :infra_error
  defp unproven_outcome(_base, :infra_error), do: :infra_error
  defp unproven_outcome(_base, _patched), do: :not_executed

  # Credo waiver: Reproduction gate enumerates base/patched outcome combinations; each branch is a distinct
  # proven/unproven verdict.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp gate_reproduction(item, base_copy, patched_copy, runner) do
    case item[:reproduction] do
      command when is_binary(command) ->
        {base_output, base_exit, base_outcome} = run_command(runner, command, base_copy)

        {patched_output, patched_exit, patched_outcome} =
          run_command(runner, command, patched_copy)

        unproven = unproven_outcome(base_outcome, patched_outcome)

        # A fix is credited only when both sides provably
        # ran: a refused/infra base run is not "fails on
        # base", and a refused/infra patched run is not
        # "passes on patched".
        verdict =
          if unproven == nil and base_exit != 0 and patched_exit == 0,
            do: :pass,
            else: :fail

        %{
          verdict: verdict,
          command: command,
          base_exit: base_exit,
          patched_exit: patched_exit,
          base_outcome: base_outcome,
          patched_outcome: patched_outcome,
          base_output_tail: tail(base_output),
          patched_output_tail: tail(patched_output),
          reading:
            cond do
              unproven != nil -> unproven
              base_exit != 0 and patched_exit == 0 -> :reproduced_and_fixed
              base_exit == 0 -> :not_reproduced_on_base
              true -> :still_failing_on_patched
            end
        }

      _ ->
        %{verdict: :not_applicable}
    end
  end

  defp gate_regression(mandate, base_copy, patched_copy, runner) do
    commands = mandate.acceptance.tests

    if commands == [] do
      %{verdict: :not_applicable, commands: []}
    else
      results =
        Enum.map(commands, fn command ->
          {base_output, base_exit, base_outcome} = run_command(runner, command, base_copy)

          {patched_output, patched_exit, patched_outcome} =
            run_command(runner, command, patched_copy)

          %{
            command: command,
            base_exit: base_exit,
            patched_exit: patched_exit,
            base_outcome: base_outcome,
            patched_outcome: patched_outcome,
            base_output_tail: tail(base_output),
            patched_output_tail: tail(patched_output),
            # A side that did not provably execute gets no
            # four-state label: `:fail_to_fail` would fail
            # the gate on a failure nobody observed and
            # `:fail_to_pass` would credit a fix nobody
            # observed.
            label:
              unproven_outcome(base_outcome, patched_outcome) ||
                four_state(base_exit, patched_exit)
          }
        end)

      verdict =
        if Enum.any?(
             results,
             &(&1.label in [:pass_to_fail, :fail_to_fail, :not_executed, :infra_error])
           ) do
          :fail
        else
          :pass
        end

      %{verdict: verdict, commands: results}
    end
  end

  defp gate_ci(mandate, patched_copy, runner) do
    commands = mandate.acceptance.commands

    if commands == [] do
      %{verdict: :not_applicable, commands: []}
    else
      results =
        Enum.map(commands, fn command ->
          {output, exit_code, outcome} = run_command(runner, command, patched_copy)
          %{command: command, exit: exit_code, outcome: outcome, output_tail: tail(output)}
        end)

      verdict =
        if Enum.all?(results, &(&1.outcome == :ran and &1.exit == 0)),
          do: :pass,
          else: :fail

      %{verdict: verdict, commands: results}
    end
  end

  # The last 500 characters of a command's output, the
  # same tail the tester kind records: a gate verdict
  # without the command's own words is how a startup
  # death once read as a test failure.
  defp tail(output) when is_binary(output) do
    output
    |> String.slice(-500, 500)
    |> String.trim()
  end

  defp tail(_other), do: nil

  defp gate_hygiene(mandate, patch, files) do
    cond do
      String.trim(patch) == "" ->
        %{verdict: :fail, reason: :empty_patch, files: files, flagged: []}

      out_of_scope(mandate, files) != [] ->
        %{
          verdict: :fail,
          reason: :outside_mandate_scope,
          files: files,
          flagged: [],
          out_of_scope: out_of_scope(mandate, files)
        }

      flagged_files(files) != [] ->
        # B4 wiring (2026-12-28, Jay's ruling that
        # machine hygiene is proven): the blanket human
        # flag is discharged or held by the machine
        # hygiene check, over the same patch text and
        # file list. A machine :pass certifies the
        # flagged files clean; a machine
        # :human_required holds the patch for a human
        # with the machine's reasons; the machine's
        # verdict atoms are gate 4's verdict atoms, so
        # the mapping is the identity — what changes is
        # who decides, and the machine result rides the
        # evidence either way.
        machine = MachineHygiene.check(patch, files)

        %{
          verdict: machine.verdict,
          files: files,
          flagged: flagged_files(files),
          machine_hygiene: machine
        }

      true ->
        %{verdict: :pass, files: files, flagged: []}
    end
  end

  defp gate_security(patch) do
    added_lines =
      patch
      |> String.split("\n")
      |> Enum.filter(&(String.starts_with?(&1, "+") and not String.starts_with?(&1, "+++")))
      |> Enum.join("\n")

    findings =
      for pattern <- @secret_patterns,
          Regex.match?(pattern, added_lines),
          do: inspect(pattern)

    if findings == [] do
      %{verdict: :pass, findings: []}
    else
      %{verdict: :fail, findings: findings}
    end
  end

  defp overall_status(artifact, gates) do
    verdicts = Map.values(gates) |> Enum.map(& &1.verdict)

    cond do
      :fail in verdicts -> :rejected
      artifact[:executor_status] == :incomplete -> :incomplete
      :human_required in verdicts -> :human_required
      true -> :verified
    end
  end

  defp four_state(0, 0), do: :pass_to_pass
  defp four_state(_base, 0), do: :fail_to_pass
  defp four_state(0, _patched), do: :pass_to_fail
  defp four_state(_base, _patched), do: :fail_to_fail

  defp out_of_scope(%Mandate{scope: %{paths: []}}, _files), do: []

  defp out_of_scope(%Mandate{scope: %{paths: paths}}, files) do
    Enum.reject(files, fn file ->
      Enum.any?(paths, &String.starts_with?(file, &1))
    end)
  end

  defp flagged_files(files) do
    Enum.filter(files, fn file ->
      Enum.any?(@test_file_patterns ++ @ci_file_patterns, &Regex.match?(&1, file))
    end)
  end

  defp patch_files(patch) do
    ~r/^diff --git a\/\S+ b\/(\S+)$/m
    |> Regex.scan(patch)
    |> Enum.map(fn [_, path] -> path end)
    |> Enum.uniq()
  end

  defp apply_patch(copy, patch) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    patch_file = Path.join(System.tmp_dir!(), "s1_candidate_#{suffix}.patch")
    File.write!(patch_file, patch)

    try do
      case HostGit.run(["apply", patch_file], copy) do
        {_, 0} -> :ok
        {output, _} -> {:error, {:patch_does_not_apply, String.slice(output, 0, 200)}}
      end
    after
      File.rm(patch_file)
    end
  end

  defp isolated_copy(repo_path) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    workdir = Path.join(System.tmp_dir!(), "s1_gates_#{suffix}")

    with {:ok, _files} <- File.cp_r(repo_path, workdir),
         # The copy's .git is target-controlled: sanitize
         # it before `git apply` (and before any runner
         # command) so filter/diff/fsmonitor drivers in
         # its config cannot execute on the host
         # (HostGit). A plain tree without .git is fine:
         # apply needs no repository.
         :ok <- HostGit.sanitize_copy(workdir) do
      {:ok, workdir}
    else
      {:error, reason, _file} ->
        File.rm_rf(workdir)
        {:error, {:copy_failed, reason}}

      {:error, reason} ->
        File.rm_rf(workdir)
        {:error, {:unsafe_git_dir, reason}}
    end
  end

  # The default runner is the sandbox bridge (Slice 9):
  # mandate commands are target-repo code, so they run
  # only as allowlisted sandbox checks. Unmapped
  # commands and an unavailable sandbox come back
  # `:not_executed`, sandbox faults `:infra_error`, and
  # the gates fail closed on both; nothing here can
  # reach a host shell.
  defp default_runner(command, cwd), do: SandboxRunner.run(command, cwd)
end
