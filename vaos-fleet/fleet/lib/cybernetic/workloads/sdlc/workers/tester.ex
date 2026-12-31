defmodule Cybernetic.Workloads.SDLC.Workers.Tester do
  @moduledoc """
  The `:tester` worker kind: run a mandate's acceptance
  test command against an isolated working copy of the
  target repo and record the verdict (producing-S1 build,
  step 2).

  Isolation is the point: the repo at `ctx.repo_path` is
  copied to a fresh temporary directory, the command runs
  inside the copy, and the copy is deleted afterwards —
  the source tree is never written to, whatever the
  command does. The command itself is mandate data
  (`mandate.acceptance.tests`, first entry): an
  operator-authored acceptance check, executed only
  inside the throwaway copy. `ctx.runner` is the
  injectable execution seam,
  `fun.(command, cwd) :: {output, exit_code}` (read as
  `:ran`) or the tri-state
  `{output, exit_code, :ran | :not_executed | :infra_error}`.

  The default runner (Slice 9) no longer hands the
  command to a host shell. It is
  `Cybernetic.Workloads.SDLC.SandboxRunner`: the command
  string is looked up, by exact match, in the operator
  allowlist (`config :cybernetic, :sandbox_command_checks`)
  and the mapped check name runs in `Cybernetic.Sandbox`
  against the copy. A command that is not in the
  allowlist or an unavailable sandbox (the default
  adapter is the fail-closed Noop) is `:not_executed`;
  a sandbox infrastructure fault or unproven receipt is
  `:infra_error`. Either is exit code 1, verdict
  `:fail`, recorded with its `outcome`, and never
  executed on the host. A sandbox receipt carries
  an output hash, not output text, so under the default
  runner `output_tail` states the check name, exit
  status, and output hash (or the refusal reason), not
  the command's own output.

  Verdicts: a `:ran` exit 0 is `:pass`; a `:ran`
  non-zero exit, `:not_executed`, and `:infra_error`
  are `:fail` — all return `{:ok, artifact}` with the
  tri-state `outcome` recorded.
  A run that could not happen at all (no command in the
  mandate, no repo path, a failed copy) returns
  `{:error, reason}`. Every outcome is recorded as
  `:s1_test_run` with the command, the exit code, the
  duration, and an output tail.

  **Database checks (Track F, part 1).** A mandate's
  acceptance may also name `db_checks` — tables whose
  live state the verdict is reached against. Before the
  command runs, the worker reads each named table's
  exact row count and size through the database tool
  (`Cybernetic.Workloads.SDLC.DatabaseState`, the
  registry-backed read) and records the result with
  the run: the `:s1_test_run` record then states the
  database state behind the verdict, so a failure can
  be read against an empty or swollen table instead of
  guessed at. The read is best-effort by design: an
  unavailable database degrades the record
  (`db_checks.status: :unavailable`), never the run —
  the command executes and its verdict stands exactly
  as it does for a mandate that names no checks.
  `ctx.db_lookup` is the injectable seam,
  `fun.(tables, config) :: {:ok, checks} | {:error, _}`;
  the default is `DatabaseState.analyze_tables/2`.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.DatabaseState
  alias Cybernetic.Workloads.SDLC.SandboxRunner

  @impl true
  def kind, do: :tester

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()} | {:error, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config} = ctx) do
    with {:ok, command} <- test_command(mandate),
         {:ok, repo_path} <- repo_path(ctx),
         {:ok, workdir} <- isolated_copy(repo_path) do
      db_checks = db_checks(mandate, config, ctx)
      runner = ctx[:runner] || (&default_runner/2)
      started = System.monotonic_time(:millisecond)

      try do
        {output, exit_code, outcome} =
          runner.(command, workdir) |> SandboxRunner.normalize_result()

        duration_ms = System.monotonic_time(:millisecond) - started
        # Only a provably-ran exit 0 passes: a refused or
        # infra-failed command is `:fail`, never a pass
        # laundered through its exit code.
        verdict = if outcome == :ran and exit_code == 0, do: :pass, else: :fail

        artifact = %{
          item_id: mandate.item_id,
          kind: :test_run,
          verdict: verdict,
          outcome: outcome,
          command: command,
          exit_code: exit_code,
          duration_ms: duration_ms,
          output_tail: tail(output),
          db_checks: db_checks
        }

        record(config, mandate, artifact, ctx)
        contribute(ctx, mandate, verdict)
        {:ok, artifact}
      after
        File.rm_rf(workdir)
      end
    else
      {:error, reason} ->
        record(
          config,
          mandate,
          %{
            verdict: :error,
            outcome: :not_executed,
            command: List.first(mandate.acceptance.tests),
            exit_code: nil,
            duration_ms: 0,
            output_tail: nil
          },
          ctx
        )

        {:error, reason}
    end
  end

  # The mandate's named database checks, read before
  # the command runs (the state the verdict is reached
  # against). No named tables → nil: the run and its
  # record are exactly what they were before this seam.
  # A failed read is a recorded degradation, never a
  # failed run.
  defp db_checks(mandate, config, ctx) do
    case mandate.acceptance[:db_checks] do
      tables when is_list(tables) and tables != [] ->
        lookup = ctx[:db_lookup] || (&DatabaseState.analyze_tables/2)

        case lookup.(tables, config) do
          {:ok, checks} -> %{status: :ok, tables: checks}
          {:error, reason} -> %{status: :unavailable, reason: json_safe(reason)}
        end

      _other ->
        nil
    end
  end

  defp test_command(%Mandate{acceptance: %{tests: [command | _]}}) when is_binary(command),
    do: {:ok, command}

  defp test_command(_mandate), do: {:error, :no_test_command}

  defp repo_path(ctx) do
    case ctx[:repo_path] do
      path when is_binary(path) -> {:ok, path}
      _ -> {:error, :no_repo_path}
    end
  end

  defp isolated_copy(repo_path) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    workdir = Path.join(System.tmp_dir!(), "s1_tester_#{suffix}")

    case File.cp_r(repo_path, workdir) do
      {:ok, _files} -> {:ok, workdir}
      {:error, reason, _file} -> {:error, {:copy_failed, reason}}
    end
  end

  # The default runner is the sandbox bridge (Slice 9):
  # the mandate's command is target-repo code, so it
  # runs only as an allowlisted sandbox check. A refusal
  # comes back `:not_executed` and a sandbox fault
  # `:infra_error` (both a `:fail` verdict); nothing
  # here can reach a host shell.
  defp default_runner(command, cwd), do: SandboxRunner.run(command, cwd)

  defp tail(output) when is_binary(output) do
    output
    |> String.slice(-500, 500)
    |> String.trim()
  end

  defp tail(_other), do: nil

  # Audit payloads must be JSON-safe (the log
  # Jason-encodes them); a failed read's reason is an
  # arbitrary term, so anything that is not already a
  # JSON scalar is recorded inspected (the workload's
  # own convention).
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)

  defp record(config, mandate, artifact, ctx) do
    Log.record(
      :s1_test_run,
      Map.merge(
        %{
          node_id: config.node_id,
          repo: Map.get(config.target, :repo),
          item_id: mandate.item_id,
          verdict: artifact.verdict,
          outcome: Map.get(artifact, :outcome),
          command: artifact.command,
          exit_code: artifact.exit_code,
          duration_ms: artifact.duration_ms,
          output_tail: artifact.output_tail,
          db_checks: Map.get(artifact, :db_checks)
        },
        Coordinates.from_ctx(ctx)
      )
    )

    # The run's outcome is also the node's belief about
    # the item (step 2.5) — exit status and duration, the
    # facts a later cycle reasons over. Best-effort.
    _ =
      Beliefs.put(
        config,
        "test:#{mandate.item_id}",
        %{
          verdict: artifact.verdict,
          outcome: Map.get(artifact, :outcome),
          exit_code: artifact.exit_code,
          duration_ms: artifact.duration_ms,
          command: artifact.command
        },
        ctx[:belief_opts] || []
      )

    :ok
  end

  defp contribute(ctx, mandate, verdict) do
    if plan_id = ctx[:plan_id] do
      PlanBoard.submit_contribution(plan_id, %{
        system: :sdlc,
        steps: [
          %{
            id: "test-#{mandate.item_id}",
            action: "test",
            system: :sdlc,
            inputs: %{item_id: mandate.item_id, node_id: ctx.config.node_id},
            outputs: [:test_record],
            dependencies: []
          }
        ],
        resources: [],
        priority: if(verdict == :fail, do: 3, else: 2)
      })
    end

    :ok
  end
end
