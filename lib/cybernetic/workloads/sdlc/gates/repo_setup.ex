defmodule Cybernetic.Workloads.SDLC.Gates.RepoSetup do
  @moduledoc """
  Per-copy toolchain preparation for the gate stack
  (container-capability build, 2026-12-06).

  The gates judge a candidate patch by running the
  target repo's own commands — reproduction, regression,
  acceptance — inside throwaway copies of the checkout.
  Those commands only mean something when the copy is
  set up the way the repo's own docs prescribe. For an
  Elixir target the fleet image already carries the
  toolchain (`mix` is on PATH). For a Python target it
  did not: the image's stock `python3` has no pytest, a
  bare checkout has no `.venv` and no installed deps, so
  `python -m pytest …` died at interpreter startup on
  base and patched trees alike, and the reproduction
  gate compared two identical startup failures as if
  they were test results (fleet run 47723068349: base
  exit 1, patched exit 1, the target test never ran).

  `prepare/2` closes that gap for Python targets,
  inside the gate's own copy, through the same runner
  seam the gates use (`fun.(command, cwd) ::
  {output, exit_code}` — read as `:ran` — or the
  tri-state `{output, exit_code, outcome}`):

  1. **Detection** — a copy carrying a Python project
     marker (`pyproject.toml`, `setup.py`, `setup.cfg`,
     or a requirements file) is a Python target. Any
     other copy is returned untouched: the runner is
     handed back unwrapped and the record is
     `:not_applicable`, so non-Python gate behavior —
     the sandbox Elixir node above all — is unchanged.
  2. **Setup** — a `.venv` is created in the copy, the
     requirements files present are installed, the
     project itself is installed editable, the declared
     dev/test extras (the pyproject
     `[project.optional-dependencies]` entries named
     like `dev`/`test`) are installed, and pytest is
     installed if the project did not bring it. Every
     step runs through the runner and is recorded with
     its exit code and an output tail.
  3. **Resolution** — the returned runner wraps the
     given one for this copy only, and hands the
     mandate's commands to it as their own strings,
     unchanged. Behind this seam the production bridge
     (`SandboxRunner`) treats a command string as an
     exact-match allowlist key, never as an executed
     line: the sandbox resolves the executed argv and
     environment — the prepared copy's `.venv` first
     among them — from the check name the key maps to,
     so the venv resolution this step exists to
     provide is carried by the runner's check
     definitions, and the mandate's `python …`
     commands resolve to the venv interpreter — the
     repo's documented flow, which is what the target's
     own tests assert against. (Embedding the copy's
     path in the string, the earlier `export`-prefix
     construction, made every wrapped command a
     different key for every copy and therefore
     unmappable by construction; see `wrap_runner/3`.)
  4. **Browser** — when the venv carries Playwright,
     the system Chromium and Node the fleet image
     provides are registered with it (the Playwright
     driver node is musl-incompatible as shipped, and
     its bundled browsers are glibc builds; the image's
     Chromium is the musl one). What was found — and
     what was not — is recorded, never assumed.

  **Honesty.** A setup step that fails is a setup
  failure, returned as `{:error, record}` with the
  failed step named: the gates surface it as
  `:setup_failed`, never as a test verdict, so a copy
  that could not be prepared can no longer masquerade
  as a failing (or passing) test run.
  """

  @markers ["pyproject.toml", "setup.py", "setup.cfg"]

  @requirements_files [
    "requirements.txt",
    "requirements-dev.txt",
    "requirements_dev.txt",
    "requirements-test.txt",
    "requirements_test.txt",
    "dev-requirements.txt",
    "test-requirements.txt"
  ]

  @dev_extras ~w(dev test tests testing develop development)

  @venv_python ".venv/bin/python"

  @type runner ::
          (String.t(), Path.t() ->
             {String.t(), integer()}
             | {String.t(), integer(), Cybernetic.Workloads.SDLC.SandboxRunner.outcome()})

  @type record :: %{
          required(:status) => :not_applicable | :ok | :failed,
          optional(atom()) => term()
        }

  @doc """
  Whether the checkout at `copy` is a Python target:
  it carries a Python project marker or a requirements
  file at its root.
  """
  @spec python_project?(Path.t()) :: boolean()
  def python_project?(copy) do
    Enum.any?(@markers ++ @requirements_files, &File.exists?(Path.join(copy, &1)))
  end

  @doc """
  Prepare the gate copy at `copy` for the gate
  commands, running every external step through
  `runner`.

  Returns `{:ok, runner, record}` — for a non-Python
  copy the runner is the one given, unwrapped, and the
  record is `%{status: :not_applicable}`; for a Python
  copy the runner is wrapped for this copy — it hands
  commands on as their own strings, so they stay the
  exact keys the runner's allowlist maps (see
  `wrap_runner/3`). Returns
  `{:error, record}` when a setup step fails: the
  record names the failed step and carries every
  step's exit code and output tail.
  """
  @spec prepare(Path.t(), runner()) :: {:ok, runner(), record()} | {:error, record()}
  def prepare(copy, runner) do
    if python_project?(copy) do
      setup_python(copy, runner)
    else
      {:ok, runner, %{status: :not_applicable}}
    end
  end

  # --- Python setup -----------------------------------

  defp setup_python(copy, runner) do
    steps = [
      {:venv, "python3 -m venv .venv"}
      | install_steps(copy)
    ]

    case run_steps(steps, copy, runner, []) do
      {:ok, done} ->
        done = ensure_pytest(copy, runner, done)

        case done do
          {:ok, all_steps} ->
            browser = browser_record(copy, runner)
            record = %{status: :ok, kind: :python, steps: all_steps, browser: browser}
            {:ok, wrap_runner(runner, copy, browser), record}

          {:error, all_steps, failed} ->
            {:error, %{status: :failed, kind: :python, steps: all_steps, failed_step: failed}}
        end

      {:error, done, failed} ->
        {:error, %{status: :failed, kind: :python, steps: done, failed_step: failed}}
    end
  end

  defp install_steps(copy) do
    requirements =
      for file <- @requirements_files,
          File.exists?(Path.join(copy, file)),
          do: {:requirements, "#{@venv_python} -m pip install --no-cache-dir -r #{file}"}

    project =
      if Enum.any?(@markers, &File.exists?(Path.join(copy, &1))) do
        [{:project, "#{@venv_python} -m pip install --no-cache-dir -e ."}]
      else
        []
      end

    extras =
      case declared_dev_extras(copy) do
        [] ->
          []

        names ->
          [
            {:extras,
             "#{@venv_python} -m pip install --no-cache-dir -e \".[#{Enum.join(names, ",")}]\""}
          ]
      end

    requirements ++ project ++ extras
  end

  # The dev/test extras the project itself declares in
  # pyproject.toml's [project.optional-dependencies],
  # restricted to the conventional names — the same
  # extras the repo's own setup script installs
  # (recastroom-studio's setup.sh installs ".[dev]").
  defp declared_dev_extras(copy) do
    with {:ok, content} <- File.read(Path.join(copy, "pyproject.toml")),
         [_, section | _] <- String.split(content, "[project.optional-dependencies]") do
      section
      |> String.split(~r/\n\[/, parts: 2)
      |> hd()
      |> then(&Regex.scan(~r/^\s*([A-Za-z0-9._-]+)\s*=/m, &1))
      |> Enum.map(fn [_, name] -> name end)
      |> Enum.filter(&(&1 in @dev_extras))
      |> Enum.uniq()
    else
      _ -> []
    end
  end

  # pytest is the acceptance vehicle: if the project's
  # own installs did not bring it, install it outright.
  # The import probe is a trigger, not a step — its
  # failure is expected and recorded nowhere as a
  # failure; only a failed *install* fails the setup.
  defp ensure_pytest(copy, runner, steps) do
    case run_probe("#{@venv_python} -c \"import pytest\"", copy, runner) do
      0 ->
        {:ok, steps}

      _not_importable ->
        step = {:pytest, "#{@venv_python} -m pip install --no-cache-dir pytest"}

        case run_steps([step], copy, runner, steps) do
          {:ok, done} -> {:ok, done}
          {:error, done, failed} -> {:error, done, failed}
        end
    end
  end

  defp run_steps([], _copy, _runner, done), do: {:ok, Enum.reverse(done)}

  defp run_steps([{name, command} | rest], copy, runner, done) do
    {output, exit, outcome} = run_command(runner, command, copy)

    entry = %{
      step: name,
      command: command,
      exit: exit,
      outcome: outcome,
      output_tail: tail(output)
    }

    # A setup step that was refused or infra-failed did
    # not prepare anything: it is a setup failure, never
    # a step that silently counts as done.
    if outcome == :ran and exit == 0 do
      run_steps(rest, copy, runner, [entry | done])
    else
      {:error, Enum.reverse([entry | done]), name}
    end
  end

  defp run_probe(command, copy, runner) do
    {_output, exit, outcome} = run_command(runner, command, copy)
    if outcome == :ran, do: exit, else: 1
  end

  defp run_command(runner, command, copy) do
    runner.(command, copy)
    |> Cybernetic.Workloads.SDLC.SandboxRunner.normalize_result()
  end

  # --- Browser registration ---------------------------
  #
  # Playwright on this image cannot use its own
  # downloads: the driver node binary and the bundled
  # Chromium are glibc builds and the fleet image is
  # musl. The image therefore carries a musl Chromium
  # (also linked as google-chrome, the name Playwright's
  # channel="chrome" lookup expects) and a system Node.
  # Registration points the venv's Playwright at both:
  # the driver node file in the venv copy is linked to
  # the system Node, and the system Chromium is
  # registered under the browser revisions the installed
  # Playwright expects, in a browsers dir inside the
  # copy, which rides the snapshot the checks run
  # against. Everything found or missing is
  # recorded; a missing browser degrades the record,
  # never the setup — pytest still runs, and a fixture
  # that needs the browser fails in the open, in the
  # gate commands' captured output.

  defp browser_record(copy, runner) do
    case run_probe("#{@venv_python} -c \"import playwright\"", copy, runner) do
      0 ->
        chrome = find_executable(runner, copy, ~w(google-chrome chromium chromium-browser))
        node = find_executable(runner, copy, ~w(node))
        ffmpeg = find_executable(runner, copy, ~w(ffmpeg))

        %{
          playwright: :installed,
          chrome: chrome || :unavailable,
          node: node || :unavailable,
          driver_node: link_driver_node(copy, node),
          registered: register_browsers(copy, chrome, ffmpeg)
        }

      _not_installed ->
        %{playwright: :not_installed}
    end
  end

  defp find_executable(runner, copy, names) do
    command = Enum.map_join(names, " || ", &"command -v #{&1}")
    {output, exit, outcome} = run_command(runner, command, copy)

    # Only a provably-ran exit-0 probe names a path: a
    # refusal's text is not an executable, and must never
    # be recorded, linked, or interpolated into exports.
    if outcome == :ran and exit == 0 do
      output
      |> String.split("\n", trim: true)
      |> List.first()
      |> case do
        nil -> nil
        path -> String.trim(path)
      end
    end
  end

  defp link_driver_node(_copy, nil), do: :no_system_node

  # Playwright resolves its driver node from PLAYWRIGHT_NODEJS_PATH, else
  # the bundled driver/node file next to the installed package — and the
  # source distribution ships WITHOUT that file (on musl, where no wheel
  # matches, pip installs the sdist). Gate grandchildren may run under a
  # scrubbed environment, so the env var alone is not enough: make the
  # bundled path itself resolve to the system node — replacing the wheel's
  # glibc binary (which cannot exec on musl) or creating the file the
  # sdist never shipped.
  defp link_driver_node(copy, node) do
    driver_glob = Path.join(copy, ".venv/lib/python*/site-packages/playwright/driver")

    case Path.wildcard(driver_glob) do
      [driver_dir] -> relink_driver_node(Path.join(driver_dir, "node"), node)
      _other -> :not_found
    end
  end

  defp relink_driver_node(bundled, node) do
    if File.read_link(bundled) == {:ok, node} do
      :linked
    else
      _ = File.rm(bundled)

      case File.ln_s(node, bundled) do
        :ok -> :linked
        {:error, _reason} -> :link_failed
      end
    end
  end

  defp register_browsers(_copy, nil, _ffmpeg), do: []

  defp register_browsers(copy, chrome, ffmpeg) do
    case browsers_json(copy) do
      {:ok, entries} ->
        root = Path.join(copy, ".playwright-browsers")

        Enum.flat_map(entries, fn entry ->
          register_browser(root, entry, chrome, ffmpeg)
        end)

      :error ->
        []
    end
  end

  defp browsers_json(copy) do
    case Path.wildcard(
           Path.join(
             copy,
             ".venv/lib/python*/site-packages/playwright/driver/package/browsers.json"
           )
         ) do
      [path] ->
        with {:ok, content} <- File.read(path),
             {:ok, %{"browsers" => entries}} <- Jason.decode(content) do
          {:ok, entries}
        else
          _ -> :error
        end

      _other ->
        :error
    end
  end

  defp register_browser(root, %{"name" => "chromium", "revision" => revision}, chrome, _ffmpeg) do
    register_executable(root, "chromium-#{revision}", "chrome-linux/chrome", chrome)
  end

  defp register_browser(
         root,
         %{"name" => "chromium-headless-shell", "revision" => revision},
         chrome,
         _ffmpeg
       ) do
    register_executable(
      root,
      "chromium_headless_shell-#{revision}",
      "chrome-linux/headless_shell",
      chrome
    )
  end

  defp register_browser(_root, %{"name" => "ffmpeg"}, _chrome, nil), do: []

  defp register_browser(root, %{"name" => "ffmpeg", "revision" => revision}, _chrome, ffmpeg) do
    register_executable(root, "ffmpeg-#{revision}", "ffmpeg-linux", ffmpeg)
  end

  defp register_browser(_root, _entry, _chrome, _ffmpeg), do: []

  defp register_executable(root, dir_name, executable, target) do
    dir = Path.join(root, dir_name)
    path = Path.join(dir, executable)

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(Path.join(dir, "INSTALLATION_COMPLETE"), ""),
         :ok <- File.ln_s(target, path) do
      [dir_name]
    else
      _ -> []
    end
  end

  # --- The wrapped runner -----------------------------
  #
  # The wrapped runner hands the given runner the
  # mandate's own command strings, unchanged — for this
  # copy and for any other working directory alike.
  #
  # It once rewrote them: an `export` prefix naming the
  # copy's `.venv`, its browsers dir, and the Playwright
  # host-requirements skip, prepended so a shell would
  # run the command under the copy's environment. That
  # construction predates the sandbox bridge. Behind
  # this seam the production runner is `SandboxRunner`,
  # for which a command string is never executed — it
  # is an exact-match key into the operator allowlist
  # (`:sandbox_command_checks`), and the sandbox
  # adapter resolves the executed argv and environment
  # from the check name the key maps to. A prefix
  # embedding the copy's path made the key a different
  # string for every copy (`s1_gates_<random>`), so no
  # wrapped command could ever match an allowlist entry
  # and every command gate was refused `not_executed`
  # while the bare setup commands ran (fleet era 7:
  # issue-20's deciding regression gate). No prefixed
  # form can match — the allowlist's keys are the bare
  # strings — so the environment lives on the runner's
  # side of the seam, in the check definition that
  # carries the venv the command runs under, and the
  # string emitted here stays the mandate's own:
  # byte-identical for every copy, and exactly the key
  # the allowlist was written for. The preparation
  # still rides along: the setup steps above ran
  # against this copy, and the browser registration is
  # written into the copy itself, inside the snapshot
  # the checks run against.

  defp wrap_runner(runner, _copy, _browser), do: runner

  defp tail(output) when is_binary(output) do
    output
    |> String.slice(-500, 500)
    |> String.trim()
  end

  defp tail(_other), do: nil
end
