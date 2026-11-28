defmodule Mix.Tasks.Cyb.PolicyPromote do
  @moduledoc """
  Promote a policy artifact to `:active` through the §6.3 gate.

      mix cyb.policy_promote --policy <id> [--version N] \
          [--operator NAME] [--override-reason "reason"]

  This task is a *caller*, not the enforcement point: the floors
  (recorded shadow verdicts for the version, a 24-hour shadow
  period, and the PolicyIntelligence detector pass) are enforced
  inside `Cybernetic.Intelligence.Policy.Pipeline.set_status/3`,
  and a refusal is printed with each failed floor named. An
  `--override-reason` is passed through and recorded verbatim in
  the `:policy_mode_changed` entry when it is what lets a
  detector-conflicted promotion proceed.

  Like the other `cyb.*` tasks, this runs against standalone
  instances of the processes it needs (audit log, Pipeline,
  PolicyIntelligence) when the application is not running them —
  run it while the application is stopped, so the audit chain has
  exactly one writer.
  """

  use Mix.Task

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.System5.PolicyIntelligence

  @shortdoc "Promote a policy artifact through the §6.3 gate"

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run(args) do
    {opts, _remaining, _invalid} =
      OptionParser.parse(args,
        switches: [
          dir: :string,
          policy: :string,
          version: :integer,
          operator: :string,
          override_reason: :string
        ]
      )

    policy = Keyword.get(opts, :policy) || Mix.raise("--policy is required")
    operator = Keyword.get(opts, :operator, "operator")

    dir =
      Keyword.get(opts, :dir) ||
        Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")

    with_processes(dir, fn ->
      set_opts =
        [operator: operator]
        |> maybe_put(:version, Keyword.get(opts, :version))
        |> maybe_put(:override_reason, Keyword.get(opts, :override_reason))

      case Pipeline.set_status(policy, :active, set_opts) do
        :ok ->
          {:ok, artifact} = Pipeline.get_artifact(policy)
          IO.puts("Promoted #{policy} v#{artifact.version} to active (operator: #{operator}).")

        {:error, reasons} ->
          Mix.raise("Promotion refused for #{policy}: #{inspect(reasons)}")
      end
    end)
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  # Start the processes the gate needs when the application is not
  # running them; leave running ones alone.
  defp with_processes(dir, fun) do
    started =
      []
      |> start_if_needed(Log, fn -> Log.start_link(dir: dir) end)
      |> start_if_needed(Pipeline, fn -> Pipeline.start_link([]) end)
      |> start_if_needed(PolicyIntelligence, fn -> PolicyIntelligence.start_link([]) end)

    try do
      fun.()
    after
      Enum.each(started, fn pid ->
        if Process.alive?(pid), do: GenServer.stop(pid)
      end)
    end
  end

  defp start_if_needed(started, module, start_fun) do
    if Process.whereis(module) == nil do
      {:ok, pid} = start_fun.()
      [pid | started]
    else
      started
    end
  end
end
