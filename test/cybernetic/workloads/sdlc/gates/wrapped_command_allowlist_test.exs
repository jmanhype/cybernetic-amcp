defmodule Cybernetic.Workloads.SDLC.Gates.WrappedCommandAllowlistTest do
  @moduledoc """
  Decision 36 (2027-01-01): the gate command gates'
  wrapped commands must be exactly mappable.

  The runner seam's production bridge is
  `SandboxRunner`: a command string is an exact-match
  key into the operator allowlist
  (`:sandbox_command_checks`), and the sandbox adapter
  resolves the executed argv and environment from the
  check name. `RepoSetup`'s wrapped runner once
  prepended an `export` prefix embedding the isolated
  copy's random path, so the emitted string was a
  different, unmappable key for every copy and every
  command gate was refused `:not_executed` (fleet
  era 7, issue-20). The wrapper now emits the mandate's
  own string.

  These tests hold that contract against the operator
  allowlist the armed fleet workflow actually runs —
  the `command_checks` object of the as-run sandbox
  config (sandbox-config-as-run.json, sha256
  `7e4b2204…f173ed`, 25 mappings, copied verbatim
  below) — driven through the real seam:
  `RepoSetup.prepare/2` over `SandboxRunner.run/2`,
  with a fake sandbox adapter that proves any check it
  is asked to run, so a refusal can only come from the
  mapping itself.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.Gates.RepoSetup
  alias Cybernetic.Workloads.SDLC.SandboxRunner

  defmodule FakeAdapter do
    @moduledoc """
    Test sandbox adapter: reports every call to the
    pid in `:wrapped_allowlist_test_pid` and answers a
    proven exit-0 receipt naming the requested check.
    """
    @behaviour Cybernetic.Sandbox

    @impl Cybernetic.Sandbox
    def run_check(check_name, snapshot_ref, limits) do
      if pid = Application.get_env(:cybernetic, :wrapped_allowlist_test_pid) do
        send(pid, {:sandbox_called, check_name, snapshot_ref, limits})
      end

      now = DateTime.utc_now()

      {:ok,
       %{
         check_name: check_name,
         exit_status: 0,
         output_hash: String.duplicate("ab", 32),
         limits_applied: limits,
         snapshot_hash: String.duplicate("cd", 32),
         host_proof: :proven_test_host,
         image_digest: nil,
         started_at: now,
         finished_at: now
       }}
    end
  end

  # The operator allowlist as run by the armed fleet
  # workflow: command string => check name, verbatim
  # from the as-run sandbox config's `command_checks`
  # object (see the moduledoc for its identity).
  @as_run_command_checks %{
    ".venv/bin/python -c \"import playwright\"" => "recastroom_probe_playwright",
    ".venv/bin/python -c \"import pytest\"" => "recastroom_probe_pytest",
    ".venv/bin/python -m pip install --no-cache-dir -e \".[dev]\"" => "recastroom_dev_extras",
    ".venv/bin/python -m pip install --no-cache-dir -e ." => "recastroom_project",
    ".venv/bin/python -m pip install --no-cache-dir -r requirements.txt" =>
      "recastroom_requirements",
    "python -m pytest tests/test_app.py -q" => "recastroom_app_pytest",
    "python -m pytest tests/test_backend_readiness.py -q" =>
      "recastroom_backend_readiness_pytest",
    "python -m pytest tests/test_comfy_sdk_runner.py -q" =>
      "recastroom_comfy_sdk_runner_pytest",
    "python -m pytest tests/test_guard_convergence.py -q" =>
      "recastroom_guard_convergence_pytest",
    "python -m pytest tests/test_m1_attempt_protocol.py -q" =>
      "recastroom_m1_attempt_protocol_pytest",
    "python -m pytest tests/test_m1_challenger_ui.py tests/test_m4_examples.py -q" =>
      "recastroom_m1_m4_pytest",
    "python -m pytest tests/test_m2_joint_graph.py -q" => "recastroom_m2_joint_graph_pytest",
    "python -m pytest tests/test_m2_joint_runner.py -q" => "recastroom_m2_joint_runner_pytest",
    "python -m pytest tests/test_m3_completion_gate.py -q" => "recastroom_m3_gate_pytest",
    "python -m pytest tests/test_m3_completion_gate.py tests/test_m3_studio_e2e.py -q" =>
      "recastroom_m3_pytest",
    "python -m pytest tests/test_m3_gallery.py -q" => "recastroom_m3_gallery_pytest",
    "python -m pytest tests/test_m3_queue.py -q" => "recastroom_m3_queue_pytest",
    "python -m pytest tests/test_m3_queue.py tests/test_m3_gallery.py tests/test_m4_api_contracts.py -q" =>
      "recastroom_guard_union_pytest",
    "python -m pytest tests/test_m3_recipe_manifest.py -q" =>
      "recastroom_m3_recipe_manifest_pytest",
    "python -m pytest tests/test_m3_recipe_packages.py -q" =>
      "recastroom_m3_recipe_packages_pytest",
    "python -m pytest tests/test_m4_api_contracts.py -q" => "recastroom_m4_api_contracts_pytest",
    "python -m pytest tests/test_m4_cli.py -q" => "recastroom_m4_cli_pytest",
    "python -m pytest tests/test_m4_webhooks.py -q" => "recastroom_m4_webhooks_pytest",
    "python -m pytest tests/test_sa_m3_effect_recipe_import.py -q" =>
      "recastroom_sa_m3_effect_recipe_import_pytest",
    "python3 -m venv .venv" => "recastroom_venv"
  }

  @gate_command "python -m pytest tests/test_m3_completion_gate.py -q"
  @gate_check "recastroom_m3_gate_pytest"

  @env_keys [
    :sandbox_adapter,
    :sandbox_command_checks,
    :sandbox_command_limits,
    :wrapped_allowlist_test_pid
  ]

  @pyproject """
  [project]
  name = "fixture"
  version = "0.1.0"
  dependencies = ["fastapi>=0.115"]

  [project.optional-dependencies]
  dev = ["pytest>=8", "playwright>=1.50"]

  [build-system]
  requires = ["setuptools>=68"]
  """

  setup do
    saved = Map.new(@env_keys, &{&1, Application.fetch_env(:cybernetic, &1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:cybernetic, key, value)
        {key, :error} -> Application.delete_env(:cybernetic, key)
      end)
    end)

    Application.put_env(:cybernetic, :sandbox_adapter, FakeAdapter)
    Application.put_env(:cybernetic, :sandbox_command_checks, @as_run_command_checks)
    Application.delete_env(:cybernetic, :sandbox_command_limits)
    Application.put_env(:cybernetic, :wrapped_allowlist_test_pid, self())

    copies =
      for _ <- 1..2 do
        suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
        copy = Path.join(System.tmp_dir!(), "s1_gates_#{suffix}")
        File.mkdir_p!(copy)
        File.write!(Path.join(copy, "pyproject.toml"), @pyproject)
        File.write!(Path.join(copy, "requirements.txt"), "fastapi>=0.115\n")
        copy
      end

    on_exit(fn -> Enum.each(copies, &File.rm_rf/1) end)
    %{copies: copies}
  end

  # Prepare a copy through the production seam itself:
  # RepoSetup's setup steps run as allowlisted sandbox
  # checks, and the returned wrapped runner is the one
  # the gates would use.
  defp prepare(copy) do
    {:ok, wrapped, %{status: :ok}} = RepoSetup.prepare(copy, &SandboxRunner.run/2)
    wrapped
  end

  # The pre-Decision-36 construction, verbatim in shape:
  # the env-export prefix the old wrap_runner/3 built
  # for a copy (no Playwright node export — the browser
  # record for these copies finds no system node).
  defp old_wrapped(copy, command) do
    venv = Path.join(copy, ".venv")

    prefix =
      Enum.join(
        [
          "export PATH=\"#{venv}/bin:$PATH\"",
          "export VIRTUAL_ENV=\"#{venv}\"",
          "export PLAYWRIGHT_BROWSERS_PATH=\"#{Path.join(copy, ".playwright-browsers")}\"",
          "export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1"
        ],
        "; "
      ) <> "; "

    prefix <> command
  end

  defp drain_adapter_calls(acc \\ []) do
    receive do
      {:sandbox_called, check_name, _ref, _limits} -> drain_adapter_calls([check_name | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "the as-run allowlist fixture carries all 25 mappings" do
    assert map_size(@as_run_command_checks) == 25
  end

  test "the wrapped runner emits one byte-identical, exactly-mapped string for every copy",
       ctx do
    [copy_a, copy_b] = ctx.copies
    wrapped_a = prepare(copy_a)
    wrapped_b = prepare(copy_b)
    _ = drain_adapter_calls()

    # What the wrapped runner hands the seam is the
    # string the underlying runner receives; with
    # SandboxRunner behind it, a mapped command reports
    # :ran and the adapter is called with the check
    # name the as-run allowlist assigns to that exact
    # string.
    assert {_output, 0, :ran} = wrapped_a.(@gate_command, copy_a)
    assert_received {:sandbox_called, @gate_check, ^copy_a, _limits}

    assert {_output, 0, :ran} = wrapped_b.(@gate_command, copy_b)
    assert_received {:sandbox_called, @gate_check, ^copy_b, _limits}

    # The emitted string itself, read back through a
    # recording runner over two freshly prepared
    # copies, is byte-identical across copies and
    # exactly an as-run allowlist key.
    recorder = fn command, _cwd -> {command, 0} end

    {:ok, rec_a, _} = RepoSetup.prepare(copy_a, recorder)
    {:ok, rec_b, _} = RepoSetup.prepare(copy_b, recorder)

    assert {emitted_a, 0} = rec_a.(@gate_command, copy_a)
    assert {emitted_b, 0} = rec_b.(@gate_command, copy_b)
    assert emitted_a == emitted_b
    assert emitted_a == @gate_command
    assert Map.fetch!(@as_run_command_checks, emitted_a) == @gate_check
  end

  test "the old prefixed construction is refused for every copy; the new one maps for both",
       ctx do
    [copy_a, copy_b] = ctx.copies

    old_a = old_wrapped(copy_a, @gate_command)
    old_b = old_wrapped(copy_b, @gate_command)

    # Per-copy by construction: the two old strings
    # differ from each other and from every allowlist
    # key, and the seam refuses both without ever
    # reaching the adapter.
    assert old_a != old_b
    refute Map.has_key?(@as_run_command_checks, old_a)
    refute Map.has_key?(@as_run_command_checks, old_b)

    for {old, copy} <- [{old_a, copy_a}, {old_b, copy_b}] do
      assert {output, 1, :not_executed} = SandboxRunner.run(old, copy)
      assert output =~ "is not in the operator sandbox allowlist"
    end

    assert drain_adapter_calls() == []

    # The new construction: the same bare string for
    # both copies, mapped, executed (by the fake
    # adapter) under the same check name.
    wrapped_a = prepare(copy_a)
    wrapped_b = prepare(copy_b)
    _ = drain_adapter_calls()

    assert {_output, 0, :ran} = wrapped_a.(@gate_command, copy_a)
    assert {_output, 0, :ran} = wrapped_b.(@gate_command, copy_b)
    assert drain_adapter_calls() == [@gate_check, @gate_check]
  end
end
