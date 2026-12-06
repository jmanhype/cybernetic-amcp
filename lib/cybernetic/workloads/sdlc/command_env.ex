defmodule Cybernetic.Workloads.SDLC.CommandEnv do
  @moduledoc """
  The environment a repo command — the tester's test run,
  the gates' checks — may inherit when this app itself
  runs as an OTP release.

  A release's launcher puts the release's own ERTS `bin`
  and `bin` first on PATH and exports the release's
  runtime identity (RELEASE_*, ROOTDIR, BINDIR, ...). A
  child command that boots its own Erlang runtime from
  that PATH — `mix test` is the producing kinds' whole
  toolbox — resolves `erl` to the release's launcher,
  which hunts the release's boot file under the release
  root and dies before the command ever runs ("cannot
  get bootfile '/app/bin/start.boot'": proven live in
  the first producing fleet run, 2026-12-06, and
  reproduced against the shipped image — with the
  release PATH the error is exact; with it scrubbed the
  same tree's suite runs).

  `child_env/0` returns the `env:` option for
  `System.cmd/3` that strips exactly that inheritance:
  PATH entries under the release root are removed, and
  the release-runtime variables are unset in the child.
  Outside a release (dev, tests) RELEASE_ROOT is unset
  and the child simply inherits, as before.
  """

  # The OTP launcher's own exports, which erlexec leaves
  # in the VM's OS environment: naming the release's tree
  # to any child that goes looking.
  @launcher_vars ~w(ROOTDIR BINDIR EMU PROGNAME ERL_ROOTDIR)

  @doc """
  The `System.cmd/3` env option for a repo command:
  `[{"PATH", scrubbed} | cleared]` under a release, `[]`
  (plain inheritance) outside one.
  """
  @spec child_env() :: [{String.t(), String.t() | nil}]
  def child_env do
    case System.get_env("RELEASE_ROOT") do
      nil -> []
      root -> scrub(root)
    end
  end

  defp scrub(root) do
    cleared =
      System.get_env()
      |> Map.keys()
      |> Enum.filter(&release_var?/1)
      |> Enum.map(&{&1, nil})

    [{"PATH", scrubbed_path(root)} | cleared]
  end

  defp release_var?("RELEASE_" <> _rest), do: true
  defp release_var?(key) when key in @launcher_vars, do: true
  defp release_var?(_key), do: false

  defp scrubbed_path(root) do
    (System.get_env("PATH") || "")
    |> String.split(":")
    |> Enum.reject(&String.starts_with?(&1, root))
    |> Enum.join(":")
  end
end
