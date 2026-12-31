defmodule Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor do
  @moduledoc """
  The second `Cybernetic.VSM.Node.Executor`: the
  oh-my-opencode harness, driven as an external process
  (track C).

  ## Audit verdict this module is built on

  The pre-existing oh-my-opencode integration (the four
  modules under `lib/cybernetic/integrations/oh_my_opencode/`)
  never gave the factory a way to *dispatch work* to
  opencode:

  - `MCPProvider` is a real Anubis MCP server in the
    application tree (mounted at `/mcp` by the edge
    gateway router) exposing Cybernetic's tools *to* an
    external opencode client. The direction is
    opencode → Cybernetic tools; nothing in it submits a
    task. And as shipped it was dormant even in that
    direction: a live boot (verified 2026-12-06, dev tree
    against real Postgres/RabbitMQ/Redis) answered every
    `/mcp` request with a 500 (`ArgumentError`: no
    persistent term stored for the server's session
    config), because the Anubis supervisor only stores
    that config when `PHX_SERVER` / `ANUBIS_MCP_SERVER` is
    set — and nothing in the shipped image sets either.
    With `PHX_SERVER=true` the same tree answered MCP
    `initialize` and listed all 15 tools. This PR fixes
    the child spec (`transport: {:streamable_http,
    start: true}`) so the surface is live in the shipped
    boot configuration; the fix was re-verified live
    without the env var.
  - `VSMBridge`, `EventBridge`, and the integration's
    `ContextGraph` are local-only state machines. Their
    remote sides are placeholders — `push_system_state/3`
    computes a delta and sends it nowhere,
    `get_remote_state/2` returns `%{}`, the event relay is
    a no-op — and nothing in the application tree ever
    starts them. There is no endpoint, no HTTP client, and
    no opencode configuration anywhere in `config/`.

  So the honest hookup is at the process boundary, using
  the one integration surface that is real: this executor
  runs `opencode run` in an isolated working copy and,
  when a Cybernetic MCP URL is configured
  (`config :cybernetic, :opencode, mcp_url: ...`), writes
  an `opencode.json` into the copy registering that MCP
  server — the `MCPProvider` above — as the agent's tool
  surface while it works. The state-sync bridges are *not*
  wired in: they sync with nothing, and pretending
  otherwise would be a silent fake.

  ## Contract (identical to the GLM executor's)

  The copy starts reset to the committed base (`HEAD`,
  untracked files cleaned) — a candidate is the agent's
  edits against the base ref, never source-tree dirt. The
  source repo is never written; the copy is deleted once
  the diff is captured. The candidate patch is
  `git diff` of the copy, returned for the same 5-gate
  stack every coder candidate passes through; this
  executor never judges it. One `opencode run` invocation
  is one turn.

  Differences from the GLM loop, stated plainly:

  - An external agent writes freely inside the copy; the
    executor does not pre-validate each write. Scope is
    enforced where it is enforced for every candidate:
    the gate stack's hygiene gate fails a patch with
    files outside the mandate's scope paths.
  - The wall-clock budget is the run's timeout. A timeout
    preserves the partial diff labeled `:incomplete`
    (GLM parity); a timeout with no work done is an
    error, not an empty success.
  - There is **no fallback**. A missing binary, a failed
    run, or a runner error returns `{:error, _}` naming
    the opencode path; the GLM executor is never invoked
    in its place. On hosts without opencode installed
    (this VM and GitHub Actions today) every
    opencode-mandated task fails as
    `{:opencode_unavailable, _}` until the binary and the
    `:opencode` config land there.

  ## Configuration and seams

  `config :cybernetic, :opencode` keys: `:command` (the
  binary, default `"opencode"`) and `:mcp_url` (the
  Cybernetic MCP endpoint to register for the run, e.g.
  `"http://localhost:4000/mcp"`; unset means no config is
  written). The process invocation itself sits behind the
  `job.opencode_runner` seam — a fun taking the run spec
  (`%{command, args, cd, env, timeout_ms, prompt}`) and
  returning `{:ok, %{exit_status, output}}` or
  `{:error, term}` — the same injection shape as the
  tester kind's runner and the EOS adapter's, so tests
  double the process, never the filesystem contract.
  """
  @behaviour Cybernetic.VSM.Node.Executor

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.CommandEnv
  alias Cybernetic.Workloads.SDLC.HostGit

  @default_command "opencode"

  @impl true
  @spec execute(Mandate.t(), Cybernetic.VSM.Node.Executor.job()) ::
          {:ok, Cybernetic.VSM.Node.Executor.result()} | {:error, term()}
  def execute(%Mandate{} = mandate, job) do
    if File.dir?(Path.join(job.repo_path, ".git")) do
      run(mandate, job)
    else
      {:error, :not_a_git_repo}
    end
  end

  defp run(mandate, job) do
    with {:ok, workdir} <- isolated_copy(job.repo_path) do
      try do
        with {:ok, restore} <- prepare_config(workdir) do
          outcome = invoke(mandate, job, workdir)
          restore.()
          settle(mandate, workdir, outcome)
        end
      after
        File.rm_rf(workdir)
      end
    end
  end

  # -- the run ------------------------------------------

  defp invoke(mandate, job, workdir) do
    runner = job[:opencode_runner] || (&default_runner/1)
    runner.(build_spec(mandate, job, workdir))
  end

  defp build_spec(mandate, job, workdir) do
    prompt = build_prompt(mandate, job.item, workdir)

    %{
      command: config(:command, @default_command),
      args: ["run", prompt],
      cd: workdir,
      env: CommandEnv.child_env(),
      timeout_ms: mandate.budget.max_wall_ms,
      prompt: prompt
    }
  end

  defp settle(_mandate, workdir, {:ok, %{exit_status: 0}}) do
    finish(workdir, :complete)
  end

  defp settle(_mandate, _workdir, {:ok, %{exit_status: status, output: output}}) do
    {:error, {:opencode_failed, status, tail(output)}}
  end

  defp settle(mandate, workdir, {:error, :timeout}) do
    # Budget exhausted mid-work: the partial diff is
    # preserved and labeled, never presented as done
    # (GLM parity). No diff at all is an honest timeout.
    case capture_diff(workdir) do
      {:ok, ""} -> {:error, {:opencode_timeout, mandate.budget.max_wall_ms}}
      {:ok, patch} -> {:ok, result(workdir, patch, :incomplete)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp settle(_mandate, _workdir, {:error, :command_not_found}) do
    {:error, {:opencode_unavailable, :command_not_found}}
  end

  defp settle(_mandate, _workdir, {:error, reason}) do
    {:error, {:opencode_runner_error, reason}}
  end

  defp finish(workdir, status) do
    case capture_diff(workdir) do
      {:ok, ""} -> {:error, :no_changes}
      {:ok, patch} -> {:ok, result(workdir, patch, status)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp result(workdir, patch, status) do
    %{patch: patch, files_changed: changed_files(workdir), turns: 1, status: status}
  end

  defp tail(output) when is_binary(output), do: String.slice(output, -500, 500)
  defp tail(_output), do: ""

  # The default runner: the real process, bounded by the
  # mandate's wall budget. It runs in a monitored (not
  # linked) process so a crashed or hung command can
  # never take the caller with it; a missing binary
  # surfaces as `:command_not_found`, never as a raised
  # exception in the caller.
  defp default_runner(spec) do
    parent = self()
    ref = make_ref()

    {pid, monitor} =
      spawn_monitor(fn ->
        outcome =
          try do
            {:ok,
             System.cmd(spec.command, spec.args,
               cd: spec.cd,
               env: spec.env,
               stderr_to_stdout: true
             )}
          rescue
            e in ErlangError -> {:error, e.original}
          end

        send(parent, {ref, outcome})
      end)

    receive do
      {^ref, {:ok, {output, status}}} ->
        Process.demonitor(monitor, [:flush])
        {:ok, %{exit_status: status, output: output}}

      {^ref, {:error, :enoent}} ->
        Process.demonitor(monitor, [:flush])
        {:error, :command_not_found}

      {^ref, {:error, other}} ->
        Process.demonitor(monitor, [:flush])
        {:error, {:runner_exit, inspect(other)}}

      {:DOWN, ^monitor, :process, ^pid, reason} ->
        {:error, {:runner_exit, reason |> inspect() |> String.slice(0, 200)}}
    after
      spec.timeout_ms ->
        Process.exit(pid, :kill)
        Process.demonitor(monitor, [:flush])
        {:error, :timeout}
    end
  end

  # -- the MCP config (the integration surface) ----------

  # When a Cybernetic MCP URL is configured, register it
  # in the copy's opencode.json so the agent works with
  # the MCPProvider's tools. The file is snapshotted
  # first and restored before the diff is captured: the
  # injected config is the executor's own setup, never
  # part of the candidate patch. A repo-carried
  # opencode.json keeps its own keys (the mcp entry is
  # merged in); an unparseable one aborts the run before
  # any work happens — silently overwriting the repo's
  # config would be worse.
  defp prepare_config(workdir) do
    case config(:mcp_url, nil) do
      url when is_binary(url) ->
        path = Path.join(workdir, "opencode.json")
        snapshot = if File.exists?(path), do: {:ok, File.read!(path)}, else: :absent

        with {:ok, merged} <- merged_config(snapshot, url),
             :ok <- File.write(path, merged) do
          {:ok, fn -> restore_config(path, snapshot) end}
        end

      _other ->
        {:ok, fn -> :ok end}
    end
  end

  defp merged_config(:absent, url) do
    {:ok,
     Jason.encode!(%{
       "$schema" => "https://opencode.ai/config.json",
       "mcp" => %{"cybernetic" => mcp_entry(url)}
     })}
  end

  defp merged_config({:ok, bytes}, url) do
    case Jason.decode(bytes) do
      {:ok, existing} when is_map(existing) ->
        merged =
          Map.put(existing, "mcp", Map.put(existing["mcp"] || %{}, "cybernetic", mcp_entry(url)))

        {:ok, Jason.encode!(merged)}

      _other ->
        {:error, {:opencode_config_invalid, "opencode.json"}}
    end
  end

  defp mcp_entry(url), do: %{"type" => "remote", "url" => url, "enabled" => true}

  defp restore_config(path, :absent), do: File.rm(path)
  defp restore_config(path, {:ok, bytes}), do: File.write(path, bytes)

  defp config(key, default) do
    :cybernetic
    |> Application.get_env(:opencode, [])
    |> Keyword.get(key, default)
  end

  # -- git (the GLM executor's isolation discipline) -----

  defp capture_diff(workdir) do
    # Re-sanitize: the agent process wrote freely in
    # this copy since isolated_copy sanitized it, and
    # host git must not honor a re-planted .git/config
    # (filter drivers) the agent left behind (Opus H1,
    # 2026-12-13).
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {_, 0} <- HostGit.run(["add", "-A"], workdir),
         :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {patch, 0} <-
           HostGit.run(["diff", "--cached", "--no-ext-diff", "--no-textconv"], workdir) do
      {:ok, patch}
    else
      {:error, reason} -> {:error, {:unsafe_git_dir, reason}}
      {output, _code} -> {:error, {:git_failed, String.slice(output, 0, 200)}}
    end
  end

  defp changed_files(workdir) do
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {output, 0} <-
           HostGit.run(
             ["diff", "--cached", "--name-only", "--no-ext-diff", "--no-textconv"],
             workdir
           ) do
      String.split(output, "\n", trim: true)
    else
      _ -> []
    end
  end

  defp file_list(workdir) do
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {output, 0} <- HostGit.run(["ls-files"], workdir) do
      output |> String.split("\n", trim: true) |> Enum.take(200)
    else
      _ -> []
    end
  end

  # The isolated copy starts at the committed base:
  # tracked modifications are reset and untracked
  # (non-ignored) files are cleaned, so the captured
  # diff is the agent's work and nothing else. A copy
  # that cannot be reset to base produces no candidate.
  defp isolated_copy(repo_path) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    workdir = Path.join(System.tmp_dir!(), "s1_opencode_#{suffix}")

    with {:ok, _files} <- File.cp_r(repo_path, workdir),
         # The copy's .git is target-controlled: sanitize
         # it before the first host git call so filter /
         # diff / fsmonitor drivers in its config cannot
         # execute on the host (HostGit). Note the agent
         # process itself runs in this copy by design;
         # this fence is for the host git calls around it.
         :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {_, 0} <- HostGit.run(["reset", "--hard", "HEAD"], workdir),
         {_, 0} <- HostGit.run(["clean", "-fd"], workdir) do
      {:ok, workdir}
    else
      {:error, reason, _file} ->
        File.rm_rf(workdir)
        {:error, {:copy_failed, reason}}

      {:error, reason} ->
        File.rm_rf(workdir)
        {:error, {:unsafe_git_dir, reason}}

      {output, _code} ->
        File.rm_rf(workdir)
        {:error, {:base_reset_failed, String.slice(output, 0, 200)}}
    end
  end

  # -- prompt ---------------------------------------------

  defp build_prompt(mandate, item, workdir) do
    """
    You are the coder worker of an SDLC node, working a
    single mandated task in this repository. Make the
    change the task asks for, editing files in place.
    Stay inside the mandate scope paths; changes outside
    them are rejected by the node's gate stack. When the
    task is complete, stop.

    Task item: #{item[:title] || item[:id] || "queue item"}
    Kind: #{inspect(item[:kind])}

    Body:
    #{item[:body] || "(no body supplied)"}

    Mandate scope paths: #{inspect(mandate.scope.paths)}
    Mandate acceptance tests: #{inspect(mandate.acceptance.tests)}
    Mandate acceptance commands: #{inspect(mandate.acceptance.commands)}

    Repository files:
    #{Enum.join(file_list(workdir), "\n")}
    """
  end
end
