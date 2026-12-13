defmodule Cybernetic.Sandbox.RuntimeConfigTest do
  @moduledoc """
  Boot-time sandbox JSON reader (`config/runtime.exs`,
  `VAOS_FLEET_SANDBOX_CONFIG_FILE`). Port addition
  2026-12-13 (Opus review H1): sections that disagree
  must refuse at boot, not fail every gate check at run
  time and burn coder attempts into the dead-letter set.
  """
  use ExUnit.Case, async: false

  @runtime Path.expand("../../../config/runtime.exs", __DIR__)

  @valid %{
    "adapter" => "podman",
    "command_checks" => %{"mix test" => "mix_test"},
    "command_limits" => %{"timeout_ms" => 120_000},
    "podman" => %{
      "mode" => "owner_beta",
      "image" => "example.invalid/checker@sha256:" <> String.duplicate("0", 64),
      "seccomp_profile" => "/opt/cybernetic/priv/sandbox/seccomp.json",
      "allowed_base" => "/srv/cybernetic/repos",
      "checks" => %{"mix_test" => ["/usr/local/bin/mix", "test"]}
    }
  }

  defp read_config(json_map) do
    path =
      Path.join(
        System.tmp_dir!(),
        "sandbox-runtime-test-#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, Jason.encode!(json_map))
    System.put_env("VAOS_FLEET_SANDBOX_CONFIG_FILE", path)

    try do
      Config.Reader.read!(@runtime, env: :test)
    after
      System.delete_env("VAOS_FLEET_SANDBOX_CONFIG_FILE")
      File.rm(path)
    end
  end

  test "valid config configures adapter, allowlist, and podman" do
    config = read_config(@valid)
    cybernetic = config[:cybernetic]

    assert cybernetic[:sandbox_adapter] == Cybernetic.Sandbox.Podman
    assert cybernetic[:sandbox_command_checks] == %{"mix test" => "mix_test"}
    assert cybernetic[:sandbox_command_limits] == %{timeout_ms: 120_000}
    assert cybernetic[:sandbox_podman][:mode] == :owner_beta
  end

  test "empty object leaves the fail-closed Noop unconfigured" do
    config = read_config(%{})
    cybernetic = config[:cybernetic] || []

    refute Keyword.has_key?(cybernetic, :sandbox_adapter)
    refute Keyword.has_key?(cybernetic, :sandbox_podman)
  end

  test "adapter without podman object refuses at boot" do
    assert_raise RuntimeError, ~r/requires a podman object/, fn ->
      read_config(%{"adapter" => "podman"})
    end
  end

  test "podman object without adapter refuses instead of silently staying Noop" do
    assert_raise RuntimeError, ~r/would silently stay/, fn ->
      read_config(%{"podman" => @valid["podman"]})
    end
  end

  test "allowlist without adapter refuses instead of silently staying Noop" do
    assert_raise RuntimeError, ~r/would silently stay/, fn ->
      read_config(%{"command_checks" => @valid["command_checks"]})
    end
  end

  test "missing required podman keys refuse at boot" do
    podman = Map.delete(@valid["podman"], "seccomp_profile")

    assert_raise RuntimeError, ~r/missing required keys: seccomp_profile/, fn ->
      read_config(%{@valid | "podman" => podman})
    end
  end

  test "allowlist naming a check absent from podman checks refuses at boot" do
    config = %{@valid | "command_checks" => %{"mix test" => "nope"}}

    assert_raise RuntimeError, ~r/missing from podman checks: nope/, fn ->
      read_config(config)
    end
  end

  test "partial dispatch refuses at boot" do
    podman =
      Map.put(@valid["podman"], "dispatch", %{
        "host" => "sandbox-host.example",
        "ssh_config" => "/home/operator/.ssh/config"
      })

    assert_raise RuntimeError, ~r/dispatch is missing required keys/, fn ->
      read_config(%{@valid | "podman" => podman})
    end
  end

  test "zero limit refuses at boot instead of per check" do
    podman = Map.put(@valid["podman"], "pids_limit", 0)

    assert_raise RuntimeError, ~r/pids_limit must be an integer >= 1/, fn ->
      read_config(%{@valid | "podman" => podman})
    end
  end
end
