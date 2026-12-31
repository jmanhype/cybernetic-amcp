defmodule Cybernetic.Workloads.SDLC.SandboxRunnerTest do
  @moduledoc """
  Slice 9: the default command runner for the gates and
  the tester is the sandbox bridge. These tests hold it
  to its one job — a mandate command either maps, by
  exact string, to an operator-allowlisted sandbox check
  and reports that check's tri-state outcome
  (`:ran` / `:not_executed` / `:infra_error`), or it is
  refused as `:not_executed` with a non-zero exit. Nothing is ever executed on the
  host, and no adapter fault crashes the caller.

  The sandbox adapter is a fake defined here, driven
  through application env; app env is global, so the
  module is `async: false` and every key is restored.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.SandboxRunner

  defmodule FakeAdapter do
    @moduledoc """
    Test sandbox adapter. Reports every call to the pid
    in `:sandbox_runner_test_pid` and answers with the
    term in `:sandbox_runner_test_result` — or raises,
    throws, or exits when told to.
    """
    @behaviour Cybernetic.Sandbox

    @impl Cybernetic.Sandbox
    def run_check(check_name, snapshot_ref, limits) do
      if pid = Application.get_env(:cybernetic, :sandbox_runner_test_pid) do
        send(pid, {:sandbox_called, check_name, snapshot_ref, limits})
      end

      case Application.get_env(:cybernetic, :sandbox_runner_test_result) do
        :raise -> raise "adapter blew up"
        :throw -> throw(:adapter_threw)
        :exit -> exit(:adapter_exited)
        result -> result
      end
    end
  end

  @env_keys [
    :sandbox_adapter,
    :sandbox_command_checks,
    :sandbox_command_limits,
    :sandbox_runner_test_pid,
    :sandbox_runner_test_result
  ]

  @hash String.duplicate("ab", 32)

  setup do
    saved = Map.new(@env_keys, &{&1, Application.fetch_env(:cybernetic, &1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:cybernetic, key, value)
        {key, :error} -> Application.delete_env(:cybernetic, key)
      end)
    end)

    # The baseline every test starts from: the fake
    # adapter would PASS anything it is asked to run, so
    # a refusal can only come from the runner itself.
    Application.put_env(:cybernetic, :sandbox_adapter, FakeAdapter)
    Application.put_env(:cybernetic, :sandbox_command_checks, %{"mix test" => :mix_test})
    Application.delete_env(:cybernetic, :sandbox_command_limits)
    Application.put_env(:cybernetic, :sandbox_runner_test_pid, self())
    Application.put_env(:cybernetic, :sandbox_runner_test_result, {:ok, receipt()})

    cwd = Path.join(System.tmp_dir!(), "sandbox_runner_test_copy")
    %{cwd: cwd}
  end

  defp receipt(overrides \\ %{}) do
    now = DateTime.utc_now()

    Map.merge(
      %{
        check_name: :mix_test,
        exit_status: 0,
        output_hash: @hash,
        limits_applied: Cybernetic.Sandbox.default_limits(),
        snapshot_hash: String.duplicate("cd", 32),
        host_proof: :proven_test_host,
        image_digest: nil,
        started_at: now,
        finished_at: now
      },
      overrides
    )
  end

  defp result(term), do: Application.put_env(:cybernetic, :sandbox_runner_test_result, term)

  # --- mapped commands --------------------------------

  test "a mapped command that passes reports exit 0 and the output hash", ctx do
    assert {output, 0, :ran} = SandboxRunner.run("mix test", ctx.cwd)

    assert output =~ "mix_test"
    assert output =~ @hash
    # The receipt has no output text; the string says so.
    assert output =~ "output hash only"

    # The check name (never the command) reaches the
    # sandbox, with the working copy as the snapshot ref
    # and the sandbox's default limits.
    cwd = ctx.cwd
    assert_received {:sandbox_called, :mix_test, ^cwd, limits}
    assert limits == Cybernetic.Sandbox.default_limits()
  end

  test "a RepoSetup export prefix is stripped and the remainder exact-matched", ctx do
    prefix =
      "export PATH=\"#{ctx.cwd}/.venv/bin:$PATH\"; " <>
        "export VIRTUAL_ENV=\"#{ctx.cwd}/.venv\"; " <>
        "export PLAYWRIGHT_BROWSERS_PATH=\"#{ctx.cwd}/.playwright-browsers\"; " <>
        "export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1; " <>
        "export PLAYWRIGHT_NODEJS_PATH=\"/usr/bin/node\"; "

    assert {_output, 0, :ran} = SandboxRunner.run(prefix <> "mix test", ctx.cwd)
    assert_received {:sandbox_called, :mix_test, _cwd, _limits}
  end

  test "a forged or extended prefix never widens the match", ctx do
    # Unknown export name: not stripped, whole string unmapped.
    assert {_output, exit, :not_executed} =
             SandboxRunner.run("export LD_PRELOAD=\"/tmp/x.so\"; mix test", ctx.cwd)

    assert exit != 0

    # Valid prefix, extended remainder: still exact-matched.
    assert {_output, _exit, :not_executed} =
             SandboxRunner.run(
               "export PATH=\"/tmp/bin:$PATH\"; mix test && rm -rf /",
               ctx.cwd
             )

    # Semicolon inside the quoted value breaks the shape.
    assert {_output, _exit, :not_executed} =
             SandboxRunner.run("export PATH=\"/tmp; mix test\"; mix test", ctx.cwd)

    refute_received {:sandbox_called, _, _, _}
  end

  test "a string check name in the allowlist is accepted", ctx do
    Application.put_env(:cybernetic, :sandbox_command_checks, %{"mix test" => "mix_test"})

    assert {_output, 0, :ran} = SandboxRunner.run("mix test", ctx.cwd)
    assert_received {:sandbox_called, "mix_test", _cwd, _limits}
  end

  test "a passing receipt without an output hash is still a pass, stated honestly", ctx do
    result({:ok, Map.delete(receipt(), :output_hash)})

    assert {output, 0, :ran} = SandboxRunner.run("mix test", ctx.cwd)
    assert output =~ "no output_hash reported"
  end

  test "operator limits are passed to the sandbox", ctx do
    Application.put_env(:cybernetic, :sandbox_command_limits, %{timeout_ms: 5_000})

    assert {_output, 0, :ran} = SandboxRunner.run("mix test", ctx.cwd)
    assert_received {:sandbox_called, :mix_test, _cwd, %{timeout_ms: 5_000}}
  end

  test "invalid operator limits fail closed before the adapter is consulted", ctx do
    Application.put_env(:cybernetic, :sandbox_command_limits, %{timeout_ms: -1})

    assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
    assert outcome == :not_executed
    assert output =~ "invalid_limits"
    refute_received {:sandbox_called, _, _, _}
  end

  test "a check that ran and failed reports its own exit status", ctx do
    result(
      {:error, {:check_failed, %{exit_status: 3, output_hash: @hash, check_name: :mix_test}}}
    )

    assert {output, 3, :ran} = SandboxRunner.run("mix test", ctx.cwd)
    assert output =~ "mix_test"
    assert output =~ "exit status 3"
    assert output =~ @hash
  end

  test "check_failed with exit status 0 is never reported as exit 0", ctx do
    result(
      {:error, {:check_failed, %{exit_status: 0, output_hash: @hash, check_name: :mix_test}}}
    )

    assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
    assert outcome == :infra_error
  end

  test "check_failed with a missing or non-integer exit status fails closed", ctx do
    for details <- [%{}, %{exit_status: nil}, %{exit_status: "3"}, :not_a_map] do
      result({:error, {:check_failed, details}})

      assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert is_integer(exit_code) and exit_code != 0, "details #{inspect(details)}"
      assert outcome == :infra_error
    end
  end

  test "a receipt carrying a non-zero exit status is not a pass", ctx do
    result({:ok, receipt(%{exit_status: 2})})
    assert {_output, 2, :ran} = SandboxRunner.run("mix test", ctx.cwd)

    result({:ok, Map.delete(receipt(), :exit_status)})
    assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
    assert outcome == :infra_error
  end

  # --- receipt identity and proof ---------------------

  test "an exit-0 receipt for a different check is infra_error, never a pass", ctx do
    for reported <- [:other_check, "other_check", nil, 42] do
      result({:ok, receipt(%{check_name: reported})})

      assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert exit_code != 0, "check_name #{inspect(reported)}"
      assert outcome == :infra_error
    end

    result({:ok, Map.delete(receipt(), :check_name)})
    assert {_output, exit_code, :infra_error} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
  end

  test "an exit-0 receipt without proven host_proof is infra_error, never a pass", ctx do
    for proof <- [
          :unproven_microvm_self_host,
          :unproven_microvm_hosted,
          "unproven_anything",
          :unproven,
          nil,
          true,
          ""
        ] do
      result({:ok, receipt(%{host_proof: proof})})

      assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert exit_code != 0, "host_proof #{inspect(proof)}"
      assert outcome == :infra_error
    end

    result({:ok, Map.delete(receipt(), :host_proof)})
    assert {_output, exit_code, :infra_error} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
  end

  test "check_failed for a different or unnamed check is infra_error, not ran", ctx do
    for details <- [
          %{exit_status: 3, output_hash: @hash, check_name: :other_check},
          %{exit_status: 3, output_hash: @hash}
        ] do
      result({:error, {:check_failed, details}})

      assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert exit_code != 0, "details #{inspect(details)}"
      assert outcome == :infra_error
    end
  end

  test "normalize_result: legacy pair is ran, tri-state passes, malformed is infra" do
    assert {"out", 0, :ran} = SandboxRunner.normalize_result({"out", 0})
    assert {"out", 3, :ran} = SandboxRunner.normalize_result({"out", 3})
    assert {"out", 1, :not_executed} = SandboxRunner.normalize_result({"out", 1, :not_executed})
    # A contradictory exit 0 on a non-ran outcome is corrected.
    assert {"out", 1, :infra_error} = SandboxRunner.normalize_result({"out", 0, :infra_error})

    for malformed <- [:ok, {"out"}, {"out", "0"}, {"out", 0, :passed}, nil, %{}] do
      assert {_output, 1, :infra_error} = SandboxRunner.normalize_result(malformed)
    end
  end

  # --- sandbox errors ---------------------------------

  test "the default Noop adapter (sandbox unavailable) fails closed", ctx do
    Application.delete_env(:cybernetic, :sandbox_adapter)

    assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
    assert outcome == :not_executed
    assert output =~ "sandbox_unavailable"
    # The fake was not the adapter: the default really is Noop.
    refute_received {:sandbox_called, _, _, _}
  end

  test "other sandbox errors fail closed and name the reason", ctx do
    for {error, named} <- [
          {{:container_start_failed, %{cleanup: %{}, exit_status: 125}},
           "container_start_failed"},
          {{:container_run_unverified, %{}}, "container_run_unverified"},
          {:snapshot_unreadable, "snapshot_unreadable"}
        ] do
      result({:error, error})

      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert exit_code != 0, "error #{inspect(error)}"
      assert outcome == :infra_error
      assert output =~ named
    end
  end

  test "an unrecognized adapter result fails closed", ctx do
    for garbage <- [:ok, {:ok, :not_a_receipt}, nil, {:error, "text reason"}] do
      result(garbage)

      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert is_binary(output)
      assert exit_code != 0, "result #{inspect(garbage)}"
      assert outcome == :infra_error
    end
  end

  test "an adapter that raises, throws, or exits fails closed without crashing", ctx do
    for mode <- [:raise, :throw, :exit] do
      result(mode)

      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert is_binary(output)
      assert exit_code != 0, "mode #{mode}"
      assert outcome == :infra_error
    end
  end

  test "a misconfigured adapter module fails closed without crashing", ctx do
    Application.put_env(:cybernetic, :sandbox_adapter, This.Module.Does.Not.Exist)

    assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert is_binary(output)
    assert exit_code != 0
    assert outcome == :infra_error
  end

  # --- unmapped commands ------------------------------

  test "an unmapped command is refused and the sandbox is never called", ctx do
    # The fake would pass it: the refusal is the runner's.
    assert {output, exit_code, outcome} = SandboxRunner.run("rm -rf /", ctx.cwd)

    assert exit_code != 0
    assert outcome == :not_executed
    assert output =~ "not in the operator sandbox allowlist"
    assert output =~ "refused"
    refute_received {:sandbox_called, _, _, _}
  end

  test "near-miss commands are unmapped: the match is exact", ctx do
    for command <- [
          "mix test ",
          " mix test",
          "mix  test",
          "MIX TEST",
          "mix test\n",
          "mix test && evil",
          "mix test; evil",
          "mix",
          "mix test test/some_test.exs",
          ""
        ] do
      assert {output, exit_code, outcome} = SandboxRunner.run(command, ctx.cwd)
      assert exit_code != 0, "command #{inspect(command)}"
      assert outcome == :not_executed
      assert output =~ "not in the operator sandbox allowlist"
    end

    refute_received {:sandbox_called, _, _, _}
  end

  test "with no allowlist configured every command is refused", ctx do
    Application.delete_env(:cybernetic, :sandbox_command_checks)

    assert {_output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
    assert exit_code != 0
    assert outcome == :not_executed
    refute_received {:sandbox_called, _, _, _}
  end

  test "the echoed command in a refusal is bounded", ctx do
    huge = String.duplicate("x", 50_000)

    assert {output, exit_code, outcome} = SandboxRunner.run(huge, ctx.cwd)
    assert exit_code != 0
    assert outcome == :not_executed
    assert String.length(output) < 1_000
  end

  # --- invalid configuration and input ----------------

  test "an invalid allowlist value fails closed and the sandbox is never called", ctx do
    for bad <- ["mix test", "sh -c evil", "../escape", :"Not-A-Check", 42, nil, ["mix_test"]] do
      Application.put_env(:cybernetic, :sandbox_command_checks, %{"mix test" => bad})

      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert exit_code != 0, "value #{inspect(bad)}"
      assert outcome == :not_executed
      assert output =~ "invalid check name"
    end

    refute_received {:sandbox_called, _, _, _}
  end

  test "a non-map allowlist config fails closed", ctx do
    for bad <- [[{"mix test", :mix_test}], "mix test", :mix_test, nil] do
      Application.put_env(:cybernetic, :sandbox_command_checks, bad)

      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", ctx.cwd)
      assert is_binary(output)
      assert exit_code != 0, "config #{inspect(bad)}"
      assert outcome == :not_executed
    end

    refute_received {:sandbox_called, _, _, _}
  end

  test "a non-string command or working directory fails closed without crashing", ctx do
    for command <- [nil, :mix_test, ~c"mix test", ["mix", "test"], 42, %{}] do
      assert {output, exit_code, outcome} = SandboxRunner.run(command, ctx.cwd)
      assert is_binary(output)
      assert exit_code != 0, "command #{inspect(command)}"
      assert outcome == :not_executed
    end

    for cwd <- [nil, :cwd, ~c"/tmp", %{path: ctx.cwd}] do
      assert {output, exit_code, outcome} = SandboxRunner.run("mix test", cwd)
      assert is_binary(output)
      assert exit_code != 0, "cwd #{inspect(cwd)}"
      assert outcome == :not_executed
    end

    refute_received {:sandbox_called, _, _, _}
  end

  # --- no host shell in the default paths -------------

  test "gates, tester, and the runner contain no host shell execution" do
    root = Path.expand(Path.join([__DIR__, "..", "..", "..", "..", "lib", "cybernetic"]))
    sdlc = Path.join([root, "workloads", "sdlc"])

    gates = File.read!(Path.join(sdlc, "gates.ex"))
    tester = File.read!(Path.join([sdlc, "workers", "tester.ex"]))
    runner = File.read!(Path.join(sdlc, "sandbox_runner.ex"))

    # Needles are assembled so this file never contains
    # them itself (the podman_test convention).
    shell_forms = [
      "sh" <> " -c",
      "System" <> ".shell",
      ":os" <> ".cmd",
      "Port" <> ".open",
      "\"sh\"",
      "\"bash\"",
      "\"-c\""
    ]

    for {file, source} <- [
          {"gates.ex", gates},
          {"tester.ex", tester},
          {"sandbox_runner.ex", runner}
        ],
        forbidden <- shell_forms do
      refute String.contains?(source, forbidden),
             "#{file} must not contain #{inspect(forbidden)}"
    end

    # The tester and the runner start no host process at
    # all; the gates keep exactly one, the operator's
    # `git apply` onto the throwaway copy — through
    # HostGit (2026-12-13 filter-driver hardening), with
    # the copy sanitized first. The full host-git
    # contract lives in host_git_test.exs.
    system_cmd = "System" <> ".cmd"
    refute String.contains?(tester, system_cmd)
    refute String.contains?(runner, system_cmd)
    refute String.contains?(gates, system_cmd)
    assert gates =~ ~s|HostGit.run(["apply", patch_file], copy)|
    assert gates =~ "HostGit.sanitize_copy(workdir)"

    # Both default runners are the sandbox bridge.
    for source <- [gates, tester] do
      assert source =~ "defp default_runner(command, cwd), do: SandboxRunner.run(command, cwd)"
    end
  end
end
