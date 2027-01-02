defmodule Cybernetic.Workloads.SDLC.Gates.RepoSetupTest do
  @moduledoc """
  Container-capability build (2026-12-06): the gate
  stack's per-copy Python preparation. A Python copy
  gets a `.venv` and its documented installs through
  the runner seam, commands against it reach the
  runner as their own strings (the seam's allowlist
  keys — the runner resolves the venv at execution),
  a failed step is a setup failure (never a test
  verdict), and a non-Python copy is returned
  byte-for-byte untouched.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.Gates.RepoSetup

  @pyproject """
  [project]
  name = "fixture"
  version = "0.1.0"
  dependencies = ["fastapi>=0.115"]

  [project.optional-dependencies]
  dev = ["pytest>=8", "playwright>=1.50"]
  docs = ["mkdocs"]

  [build-system]
  requires = ["setuptools>=68"]
  """

  @browsers_json """
  {"browsers": [
    {"name": "chromium", "revision": "1148"},
    {"name": "chromium-headless-shell", "revision": "1148"},
    {"name": "ffmpeg", "revision": "1011"}
  ]}
  """

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "repo_setup_#{suffix}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    %{dir: dir}
  end

  # A runner that records every command it is handed
  # and simulates the Python toolchain's answers.
  # Options: :fail_venv, :fail_install, :pytest
  # (:present | :install), :playwright (bool), :chrome,
  # :node, :ffmpeg (paths the `command -v` probes find).
  defp sim_runner(opts \\ []) do
    fn command, cwd ->
      send(self(), {:ran, command, cwd})
      respond(classify(command), command, cwd, opts)
    end
  end

  @probes [
    {"python3 -m venv", :venv},
    {"command -v google-chrome", :chrome},
    {"command -v node", :node},
    {"command -v ffmpeg", :ffmpeg},
    {"pip install", :pip},
    {"import pytest", :pytest},
    {"import playwright", :playwright}
  ]

  defp classify(command) do
    case Enum.find(@probes, fn {needle, _kind} -> String.contains?(command, needle) end) do
      {_needle, kind} -> kind
      nil -> :other
    end
  end

  defp respond(:venv, _command, cwd, opts) do
    if opts[:fail_venv] do
      {"venv: error: cannot create", 1}
    else
      make_venv(cwd, opts)
      {"", 0}
    end
  end

  defp respond(:chrome, _command, _cwd, opts), do: found(opts[:chrome])
  defp respond(:node, _command, _cwd, opts), do: found(opts[:node])
  defp respond(:ffmpeg, _command, _cwd, opts), do: found(opts[:ffmpeg])

  defp respond(:pip, _command, _cwd, opts) do
    if opts[:fail_install], do: {"ERROR: no network", 1}, else: {"Successfully installed", 0}
  end

  defp respond(:pytest, _command, _cwd, opts) do
    if opts[:pytest] == :present, do: {"", 0}, else: {"ModuleNotFoundError", 1}
  end

  defp respond(:playwright, _command, _cwd, opts) do
    if opts[:playwright], do: {"", 0}, else: {"ModuleNotFoundError", 1}
  end

  defp respond(:other, command, _cwd, _opts), do: {command, 0}

  defp found(nil), do: {"", 1}
  defp found(path), do: {path <> "\n", 0}

  defp make_venv(cwd, opts) do
    bin = Path.join(cwd, ".venv/bin")
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "python"), "#!/bin/sh\nexit 0\n")

    if opts[:playwright] do
      driver = Path.join(cwd, ".venv/lib/python3.12/site-packages/playwright/driver")
      File.mkdir_p!(Path.join(driver, "package"))
      # The sdist layout ships the driver without a bundled node binary.
      unless opts[:sdist], do: File.write!(Path.join(driver, "node"), "bundled-node")
      File.write!(Path.join(driver, "package/browsers.json"), @browsers_json)
    end
  end

  defp ran_commands do
    receive do
      {:ran, command, _cwd} -> [command | ran_commands()]
    after
      0 -> []
    end
  end

  test "a non-Python copy is returned untouched and runs nothing", ctx do
    runner = sim_runner()

    assert RepoSetup.python_project?(ctx.dir) == false
    assert {:ok, returned, %{status: :not_applicable}} = RepoSetup.prepare(ctx.dir, runner)
    assert returned == runner
    assert ran_commands() == []
  end

  test "a Python copy is set up per its own conventions, in order", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    File.write!(Path.join(ctx.dir, "requirements.txt"), "fastapi>=0.115\n")
    runner = sim_runner(pytest: :present)

    assert RepoSetup.python_project?(ctx.dir)
    assert {:ok, _wrapped, record} = RepoSetup.prepare(ctx.dir, runner)

    assert record.status == :ok
    assert record.kind == :python
    assert Enum.map(record.steps, & &1.step) == [:venv, :requirements, :project, :extras]
    assert Enum.all?(record.steps, &(&1.exit == 0))
    assert record.browser == %{playwright: :not_installed}

    commands = ran_commands()
    extras = Enum.find(commands, &String.contains?(&1, "pip install"))
    assert extras =~ "-r requirements.txt"
    assert Enum.any?(commands, &(&1 =~ ~s(-e ".[dev]")))
    # The docs extra is not a dev/test extra: never installed.
    refute Enum.any?(commands, &String.contains?(&1, "docs"))
  end

  test "commands against the prepared copy reach the runner as their own strings", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    runner = sim_runner(pytest: :present)

    assert {:ok, wrapped, _record} = RepoSetup.prepare(ctx.dir, runner)
    _ = ran_commands()

    # The wrapped runner emits the mandate's own string,
    # byte for byte: no env prefix, no copy path. Behind
    # the seam the string is an exact-match allowlist
    # key, so any per-copy text in it would make the
    # command unmappable (see wrap_runner/3).
    assert {raw, 0} = wrapped.("python -m pytest tests/ -q", ctx.dir)
    assert raw == "python -m pytest tests/ -q"
    refute raw =~ "export"
    refute String.contains?(raw, ctx.dir)

    other = Path.join(ctx.dir, "elsewhere")
    assert {raw_other, 0} = wrapped.("python -m pytest tests/ -q", other)
    assert raw_other == "python -m pytest tests/ -q"
  end

  test "a failed setup step is a setup failure naming the step", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    runner = sim_runner(fail_venv: true)

    assert {:error, record} = RepoSetup.prepare(ctx.dir, runner)
    assert record.status == :failed
    assert record.failed_step == :venv
    assert [%{step: :venv, exit: 1, output_tail: tail}] = record.steps
    assert tail =~ "cannot create"
  end

  test "a failed install step is a setup failure at that step", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    runner = sim_runner(fail_install: true)

    assert {:error, record} = RepoSetup.prepare(ctx.dir, runner)
    assert record.status == :failed
    assert record.failed_step == :project
    assert Enum.map(record.steps, & &1.step) == [:venv, :project]
  end

  test "pytest is installed when the project did not bring it", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    runner = sim_runner(pytest: :install)

    assert {:ok, _wrapped, record} = RepoSetup.prepare(ctx.dir, runner)
    assert record.status == :ok
    assert List.last(record.steps).step == :pytest
    assert Enum.any?(ran_commands(), &String.contains?(&1, "pip install --no-cache-dir pytest"))
  end

  test "playwright present: the system chromium and node are registered", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    node = Path.join(ctx.dir, "fake-node")
    File.write!(node, "node")
    ffmpeg = Path.join(ctx.dir, "fake-ffmpeg")
    File.write!(ffmpeg, "ffmpeg")

    runner =
      sim_runner(
        pytest: :present,
        playwright: true,
        chrome: "/usr/bin/chromium",
        node: node,
        ffmpeg: ffmpeg
      )

    assert {:ok, wrapped, record} = RepoSetup.prepare(ctx.dir, runner)

    assert record.browser.playwright == :installed
    assert record.browser.chrome == "/usr/bin/chromium"
    assert record.browser.node == node
    assert record.browser.driver_node == :linked
    assert "chromium-1148" in record.browser.registered
    assert "chromium_headless_shell-1148" in record.browser.registered
    assert "ffmpeg-1011" in record.browser.registered

    driver_node = Path.join(ctx.dir, ".venv/lib/python3.12/site-packages/playwright/driver/node")
    assert File.read_link(driver_node) == {:ok, node}

    chrome_link = Path.join(ctx.dir, ".playwright-browsers/chromium-1148/chrome-linux/chrome")
    assert File.read_link(chrome_link) == {:ok, "/usr/bin/chromium"}

    # The wrapped runner emits the mandate's own string:
    # the browser registration rides the copy itself
    # (the symlinks asserted above), not the command
    # string.
    assert {raw, 0} = wrapped.("python -m pytest -q", ctx.dir)
    assert raw == "python -m pytest -q"
  end

  test "sdist layout (no bundled driver node): the node path is created", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    node = Path.join(ctx.dir, "fake-node")
    File.write!(node, "node")

    runner =
      sim_runner(
        pytest: :present,
        playwright: true,
        sdist: true,
        chrome: "/usr/bin/chromium",
        node: node
      )

    assert {:ok, _wrapped, record} = RepoSetup.prepare(ctx.dir, runner)
    assert record.browser.driver_node == :linked

    driver_node = Path.join(ctx.dir, ".venv/lib/python3.12/site-packages/playwright/driver/node")
    assert File.read_link(driver_node) == {:ok, node}
  end

  test "playwright present but no system browser: recorded, setup still succeeds", ctx do
    File.write!(Path.join(ctx.dir, "pyproject.toml"), @pyproject)
    runner = sim_runner(pytest: :present, playwright: true)

    assert {:ok, _wrapped, record} = RepoSetup.prepare(ctx.dir, runner)
    assert record.status == :ok
    assert record.browser.playwright == :installed
    assert record.browser.chrome == :unavailable
    assert record.browser.registered == []
  end
end
