defmodule Cybernetic.ReleaseEnvTest do
  @moduledoc """
  `rel/env.sh.eex` logic, exercised by sourcing the template
  in `sh` (it contains no EEx tags) and printing only the
  distribution mode and cookie length — never a cookie.
  """
  use ExUnit.Case, async: false

  @env_sh Path.expand("../../rel/env.sh.eex", __DIR__)

  defp source_env(overrides) do
    env =
      Map.merge(
        %{
          "RELEASE_DISTRIBUTION" => "",
          "RELEASE_COOKIE" => "",
          "VAOS_FLEET_REMOTE_DISTRIBUTION" => ""
        },
        overrides
      )

    System.cmd(
      "sh",
      [
        "-c",
        ~s(. "$1" && printf '%s %s' "$RELEASE_DISTRIBUTION" "${#RELEASE_COOKIE}"),
        "sh",
        @env_sh
      ],
      env: env,
      stderr_to_stdout: true
    )
  end

  test "default is distribution none with an ephemeral 64-char cookie" do
    assert {"none 64", 0} = source_env(%{})
    # Ephemeral: two invocations differ (compared by hash,
    # never printed).
    hashes =
      for _ <- 1..2 do
        {hash, 0} =
          System.cmd(
            "sh",
            ["-c", ~s(. "$1" && printf %s "$RELEASE_COOKIE" | sha256sum), "sh", @env_sh],
            env: %{"RELEASE_DISTRIBUTION" => "", "RELEASE_COOKIE" => ""}
          )

        hash
      end

    assert length(Enum.uniq(hashes)) == 2
  end

  test "non-none distribution is refused without the dangerous opt-in" do
    for mode <- ["sname", "name"] do
      assert {output, 1} = source_env(%{"RELEASE_DISTRIBUTION" => mode})
      assert output =~ "refused"
      assert output =~ "explicit-dangerous-opt-in"
    end

    assert {_output, 1} = source_env(%{"RELEASE_DISTRIBUTION" => "bogus"})
  end

  test "the opt-in still requires an operator cookie of 32+ characters" do
    base = %{
      "RELEASE_DISTRIBUTION" => "sname",
      "VAOS_FLEET_REMOTE_DISTRIBUTION" => "explicit-dangerous-opt-in"
    }

    assert {output, 1} = source_env(base)
    assert output =~ "operator-supplied"
    assert {_output, 1} = source_env(Map.put(base, "RELEASE_COOKIE", "short"))

    cookie = :crypto.strong_rand_bytes(24) |> Base.encode16(case: :lower)
    assert {"sname 48", 0} = source_env(Map.put(base, "RELEASE_COOKIE", cookie))
  end

  test "daemon starts owner-only and tightens earlier logs; start does not" do
    import Bitwise

    root =
      Path.join(
        System.tmp_dir!(),
        "rel-env-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    log = Path.join([root, "tmp", "log"])
    File.mkdir_p!(log)
    # Setgid as inherited from a setgid parent (rehearsal 6:
    # numeric "chmod 700" left this 2700, not 0700).
    File.chmod!(log, 0o2775)

    for name <- ["run_erl.log", "erlang.log.1"] do
      File.write!(Path.join(log, name), "earlier\n")
      File.chmod!(Path.join(log, name), 0o644)
    end

    on_exit(fn -> File.rm_rf(root) end)

    source = fn command ->
      System.cmd(
        "sh",
        ["-c", ~s(umask 022; . "$1" && umask), "sh", @env_sh],
        env: %{
          "RELEASE_DISTRIBUTION" => "",
          "RELEASE_COOKIE" => "",
          "VAOS_FLEET_REMOTE_DISTRIBUTION" => "",
          "RELEASE_COMMAND" => command,
          "RELEASE_ROOT" => root,
          "RELEASE_TMP" => ""
        },
        stderr_to_stdout: true
      )
    end

    assert {umask, 0} = source.("daemon")
    assert String.trim(umask) == "0077"
    assert (File.stat!(log).mode &&& 0o7777) == 0o700

    for name <- ["run_erl.log", "erlang.log.1"] do
      assert (File.stat!(Path.join(log, name)).mode &&& 0o7777) == 0o600
    end

    # Fresh log directory created under a setgid tmp/ also ends
    # exactly 0700, not 2700.
    File.rm_rf!(log)
    File.chmod!(Path.join(root, "tmp"), 0o2770)
    assert {umask, 0} = source.("daemon")
    assert String.trim(umask) == "0077"
    assert (File.stat!(log).mode &&& 0o7777) == 0o700

    # Foreground keeps the operator's umask.
    assert {umask, 0} = source.("start")
    assert String.trim(umask) == "0022"
  end
end
