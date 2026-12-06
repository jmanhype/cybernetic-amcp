defmodule Cybernetic.Workloads.SDLC.CommandEnvTest do
  @moduledoc """
  The release-env scrub for repo commands: under a
  release, the child env loses the release's PATH entries
  and runtime identity (a child `mix` on the inherited
  PATH boots the release's Erlang and dies on its boot
  file); outside a release, the child inherits untouched.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.CommandEnv

  @vars ~w(RELEASE_ROOT RELEASE_VSN ROOTDIR BINDIR PATH)

  setup do
    saved = Map.new(@vars, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    :ok
  end

  test "outside a release the child inherits untouched" do
    System.delete_env("RELEASE_ROOT")
    assert CommandEnv.child_env() == []
  end

  test "under a release the PATH is scrubbed and the runtime identity cleared" do
    System.put_env("RELEASE_ROOT", "/app")
    System.put_env("RELEASE_VSN", "0.1.0")
    System.put_env("ROOTDIR", "/app")
    System.put_env("BINDIR", "/app/erts-14.2.5.9/bin")
    System.put_env("PATH", "/app/erts-14.2.5.9/bin:/app/bin:/usr/bin:/bin")

    env = Map.new(CommandEnv.child_env())

    assert env["PATH"] == "/usr/bin:/bin"
    assert Map.has_key?(env, "RELEASE_ROOT")
    assert env["RELEASE_ROOT"] == nil
    assert env["RELEASE_VSN"] == nil
    assert env["ROOTDIR"] == nil
    assert env["BINDIR"] == nil
    # Unrelated variables are not the scrub's business.
    refute Map.has_key?(env, "HOME")
  end

  test "a child command spawned with the scrubbed env never sees the boot env" do
    System.put_env("RELEASE_ROOT", "/app")
    System.put_env("ROOTDIR", "/app")
    System.put_env("BINDIR", "/app/erts-14.2.5.9/bin")
    System.put_env("PATH", "/app/erts-14.2.5.9/bin:/app/bin:/usr/bin:/bin")

    {out, 0} =
      System.cmd(
        "sh",
        [
          "-c",
          "echo ROOTDIR=${ROOTDIR-unset}; echo RELEASE_ROOT=${RELEASE_ROOT-unset}; echo PATH=$PATH"
        ],
        env: CommandEnv.child_env(),
        stderr_to_stdout: true
      )

    assert out =~ "ROOTDIR=unset"
    assert out =~ "RELEASE_ROOT=unset"
    assert out =~ "PATH=/usr/bin:/bin"
  end
end
