defmodule Cybernetic.Trust.Ledger.Supervision do
  @moduledoc """
  Fleet supervision for the bundled vaos-ledger.

  The ledger's host contract says a host embedding the
  library under its own supervision sets
  `:skip_ledger_start` and starts
  `Vaos.Ledger.Epistemic.Ledger` itself. This module is
  that decision, in one place:

  - trust loop disabled (the default) -> no children, so
    fleet boot and behavior are exactly as before the
    ledger was bundled;
  - explicitly enabled with a `:ledger_path` -> one
    `:permanent` ledger worker at that store path;
  - enabled without a usable path -> a loud boot error,
    never a silently absent or default-pathed ledger.

  The dependency is `runtime: false` in `mix.exs`, so the
  ledger OTP application is never auto-started; this
  child (or a test's own temp-path instance) is the only
  way a ledger process exists.

  Materialization (2026-12-13, Jay test instance): the
  bundled ledger loads an absent store as empty state in
  memory and only writes the file on the first mutating
  call. A producing boot whose first poll admits nothing
  therefore left `state/ledger.json` absent indefinitely
  -- indistinguishable from a misconfigured path, and an
  unwritable store would only surface at the first claim.
  So this child starts through `start_link/2`, which
  persists the founding empty state immediately when the
  store file is absent, and fails the start (hence the
  boot) when it cannot. An existing store is never
  rewritten or generation-rotated by a restart.

  Absent is not automatically new (Opus review
  2026-12-13): the ledger's save rotates the live file to
  `.gen1` before renaming `.tmp` into place, so a crash
  mid-save leaves the store absent with the last
  acknowledged state beside it. Materializing then would
  launder a lost store into a durable empty one. So an
  absent store with any residue beside it (`.gen1-3`,
  `.tmp`, `.corrupt.*`, SQLite `-wal`/`-journal`/`-shm`),
  a dangling symlink at the path (unmounted volume), or
  a missing parent directory refuses the start untouched:
  recovery (`restore_generation/2`) or repair is the
  operator's explicit act, never a boot side effect.
  """

  @ledger Vaos.Ledger.Epistemic.Ledger

  @doc """
  Supervision children for the given `:trust_loop` config
  (default: the application environment). `[]` unless
  `enabled: true`; an enabled config must carry a
  non-empty `:ledger_path` and may carry `:ledger_name`.
  """
  @spec children(keyword()) :: [Supervisor.child_spec()]
  def children(config \\ Application.get_env(:cybernetic, :trust_loop, [])) do
    if Keyword.get(config, :enabled, false) do
      [child_spec(config)]
    else
      []
    end
  end

  @doc """
  Start the ledger at `path` under `name`, materializing
  the store file on start when it is absent (see moduledoc).
  A materialization failure stops the ledger and returns
  `{:error, {:ledger_materialization_failed, reason}}` so
  supervision refuses the boot instead of running
  producing against a store that cannot be written.
  """
  @spec start_link(String.t(), GenServer.name()) :: {:ok, pid()} | {:error, term()}
  def start_link(path, name) do
    if File.exists?(path) do
      @ledger.start_link(path: path, name: name)
    else
      with :ok <- refuse_residue(path),
           :ok <- refuse_dangling(path),
           :ok <- require_parent(path),
           {:ok, pid} <- @ledger.start_link(path: path, name: name) do
        materialize(pid, path)
      end
    end
  end

  defp refuse_residue(path) do
    residue =
      Enum.filter(
        [".gen1", ".gen2", ".gen3", ".tmp", "-wal", "-journal", "-shm"],
        &File.exists?(path <> &1)
      ) ++
        Enum.map(Path.wildcard(path <> ".corrupt.*"), &String.replace_prefix(&1, path, ""))

    if residue == [] do
      :ok
    else
      {:error, {:ledger_store_missing_with_residue, residue}}
    end
  end

  # File.exists?/1 follows symlinks: an absent store that
  # still lstats is a dangling symlink (or other non-file),
  # and persisting would replace the link itself with a
  # local empty file, hiding the real store on remount.
  defp refuse_dangling(path) do
    case File.lstat(path) do
      {:ok, _stat} -> {:error, {:ledger_store_dangling_symlink, path}}
      {:error, _reason} -> :ok
    end
  end

  defp require_parent(path) do
    if File.dir?(Path.dirname(path)) do
      :ok
    else
      {:error, {:ledger_materialization_failed, :parent_directory_missing}}
    end
  end

  # Unlink across the save: a persist crash inside the
  # ledger must return as data here, not kill the caller
  # (the supervisor) through the start link before the
  # catch can run. The link is restored on success, so
  # supervision semantics are unchanged afterwards.
  defp materialize(pid, path) do
    Process.unlink(pid)
    :ok = @ledger.save(pid)

    if File.exists?(path) do
      Process.link(pid)
      {:ok, pid}
    else
      stop_quietly(pid)
      {:error, {:ledger_materialization_failed, :store_not_created}}
    end
  catch
    :exit, reason ->
      stop_quietly(pid)
      {:error, {:ledger_materialization_failed, reason}}
  end

  defp stop_quietly(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    :ok
  catch
    :exit, _reason -> :ok
  end

  defp child_spec(config) do
    case Keyword.get(config, :ledger_path) do
      path when is_binary(path) and path != "" ->
        name = Keyword.get(config, :ledger_name, @ledger)

        %{
          id: name,
          start: {__MODULE__, :start_link, [path, name]},
          restart: :permanent,
          type: :worker
        }

      _missing ->
        raise ArgumentError,
              "trust_loop is enabled but :ledger_path is not set; " <>
                "refusing to boot a ledger at a default path"
    end
  end
end
