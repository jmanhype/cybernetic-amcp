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
  `fun.(command, cwd) :: {output, exit_code}`; the
  default runs the command under `sh -c` in the copy.

  Verdicts: exit 0 is `:pass`, a non-zero exit is `:fail`
  — both are completed runs and return `{:ok, artifact}`.
  A run that could not happen at all (no command in the
  mandate, no repo path, a failed copy) returns
  `{:error, reason}`. Every outcome is recorded as
  `:s1_test_run` with the command, the exit code, the
  duration, and an output tail.
  """
  @behaviour Cybernetic.VSM.Node.Worker

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.CommandEnv

  @impl true
  def kind, do: :tester

  @impl true
  @spec run(Mandate.t(), map()) :: {:ok, map()} | {:error, term()}
  def run(%Mandate{} = mandate, %{config: %Config{} = config} = ctx) do
    with {:ok, command} <- test_command(mandate),
         {:ok, repo_path} <- repo_path(ctx),
         {:ok, workdir} <- isolated_copy(repo_path) do
      runner = ctx[:runner] || (&default_runner/2)
      started = System.monotonic_time(:millisecond)

      try do
        {output, exit_code} = runner.(command, workdir)
        duration_ms = System.monotonic_time(:millisecond) - started
        verdict = if exit_code == 0, do: :pass, else: :fail

        artifact = %{
          item_id: mandate.item_id,
          kind: :test_run,
          verdict: verdict,
          command: command,
          exit_code: exit_code,
          duration_ms: duration_ms,
          output_tail: tail(output)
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

  defp default_runner(command, cwd) do
    # The command runs with the release's runtime identity
    # scrubbed (CommandEnv): inherited as-is, the release
    # PATH makes a child `mix` boot the release's Erlang
    # instead of the system one, and the run dies before
    # the command starts.
    System.cmd("sh", ["-c", command],
      cd: cwd,
      stderr_to_stdout: true,
      env: CommandEnv.child_env()
    )
  end

  defp tail(output) when is_binary(output) do
    output
    |> String.slice(-500, 500)
    |> String.trim()
  end

  defp tail(_other), do: nil

  defp record(config, mandate, artifact, ctx) do
    Log.record(:s1_test_run, %{
      node_id: config.node_id,
      repo: Map.get(config.target, :repo),
      item_id: mandate.item_id,
      verdict: artifact.verdict,
      command: artifact.command,
      exit_code: artifact.exit_code,
      duration_ms: artifact.duration_ms,
      output_tail: artifact.output_tail
    })

    # The run's outcome is also the node's belief about
    # the item (step 2.5) — exit status and duration, the
    # facts a later cycle reasons over. Best-effort.
    _ =
      Beliefs.put(
        config,
        "test:#{mandate.item_id}",
        %{
          verdict: artifact.verdict,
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
