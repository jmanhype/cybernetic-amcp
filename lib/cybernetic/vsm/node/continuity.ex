defmodule Cybernetic.VSM.Node.Continuity do
  @moduledoc """
  Cross-restart continuity for the node fleet (Pedram-route
  step 5, spec §8; FLEET-DEPLOYMENT-SPEC Stage 1.5/2).

  The per-node governing state already persists through the
  seams steps 1–4 built — the operative envelope and the
  improvement organ's bookkeeping in the node's belief
  namespace, holds and ladder episodes in the audit record.
  What a Stage 1 fleet run boundary still wiped was the
  belief STORE itself: each Actions run booted a fresh
  container against an empty database. This module is the
  carry for that store:

  - `write_snapshot/1` — dump the store's active beliefs
    (id, value, confidence) to a snapshot file inside the
    audit directory, written at the end of every fleet
    pass. The audit directory is the one artifact both
    hosts already persist: the uploaded run artifact on
    Stage 1 (carried across runs by the workflow's cache
    step) and a plain directory on disk under the Stage 2
    daemon.
  - `restore_snapshot/1` — at boot, re-assert the
    snapshot's beliefs into the store through its own
    `BeliefSet.add/3` seam. The outcome is recorded
    (`:belief_state_restored` /
    `:belief_state_restore_failed`); a missing file is a
    cold start and records nothing.

  Re-assertion is the store's own recovery semantics: the
  restoring node re-asserts what it believed, under fresh
  write stamps, so a recovered belief wins last-writer-wins
  against a stale peer copy — and a belief the store had
  tombstoned after the snapshot was written can be
  resurrected by it. That bound is accepted deliberately:
  snapshots are written every pass from the live store, so
  the skew is at most one pass, and beliefs are working
  memory, never the record (§8 requirement 3 — the audit
  log stays canonical). A crash mid-pass loses at most
  that pass's belief writes, the same bound the store's
  own database snapshots carry on the daemon.

  Boot wiring: the application tree starts this module's
  restore worker (see `child_spec/1`) LAST — after the
  belief store and after the audit log, whose boot ends
  the assembly — gated by the `:continuity_restore` app
  config, which `config/runtime.exs` sets exactly when a
  fleet is configured. The late placement is load-bearing:
  the restore's outcome is itself an audit record, and a
  worker placed beside the store records into a log that
  is not running yet. Nodes spawn only after boot, so
  every node's restore reads still find the recovered
  store. Outside that shape (tests, one-off shells)
  nothing restores and nothing is recorded.
  """

  use GenServer

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet

  @snapshot_file "belief-state.bin"
  @format 1

  @doc "The snapshot file's name inside the audit directory."
  @spec snapshot_file() :: String.t()
  def snapshot_file, do: @snapshot_file

  @doc """
  The snapshot path for an audit directory (default: the
  configured `:audit_log_dir`, the same directory the
  audit Log writes).
  """
  @spec snapshot_path(Path.t() | nil) :: Path.t()
  def snapshot_path(audit_dir \\ nil) do
    Path.join(audit_dir || configured_audit_dir(), @snapshot_file)
  end

  @doc """
  Write the belief store's active beliefs to the snapshot
  file in `audit_dir` (atomically: a temp file renamed
  over the previous snapshot). Returns `:ok` or
  `{:error, reason}` — a failed snapshot never fails the
  caller's pass; the fleet records the outcome on its
  `:fleet_pass` record instead.

  Options: `:server` — the BeliefSet server to read
  (default the store's registered name).
  """
  @spec write_snapshot(Path.t() | nil, keyword()) :: :ok | {:error, term()}
  def write_snapshot(audit_dir \\ nil, opts \\ []) do
    server = Keyword.get(opts, :server, BeliefSet)
    path = snapshot_path(audit_dir)

    with {:ok, beliefs} <- read_store(server),
         :ok <- File.mkdir_p(Path.dirname(path)) do
      entries =
        Enum.map(beliefs, fn {id, %{value: value, confidence: confidence}} ->
          %{id: id, value: value, confidence: confidence}
        end)

      payload =
        :erlang.term_to_binary(%{
          format: @format,
          written_at: DateTime.utc_now(),
          entries: entries
        })

      tmp = path <> ".tmp"

      case File.write(tmp, payload) do
        :ok -> File.rename(tmp, path)
        {:error, _reason} = error -> error
      end
    end
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc """
  Restore the snapshot in `audit_dir` into the belief
  store. A missing snapshot is a cold start: `:cold`, no
  record. A present snapshot re-asserts each belief and
  records `:belief_state_restored`; anything unreadable
  or malformed records `:belief_state_restore_failed`
  and the store starts from whatever it already holds —
  never a fabricated state.

  Options: `:server` — the BeliefSet server to restore
  into (default the store's registered name).
  """
  @spec restore_snapshot(Path.t() | nil, keyword()) ::
          :ok | :cold | {:error, term()}
  def restore_snapshot(audit_dir \\ nil, opts \\ []) do
    server = Keyword.get(opts, :server, BeliefSet)
    path = snapshot_path(audit_dir)

    case File.read(path) do
      {:error, :enoent} ->
        :cold

      {:error, reason} ->
        restore_failed(reason)

      {:ok, binary} ->
        case decode(binary) do
          {:ok, entries} -> reassert(server, entries)
          {:error, reason} -> restore_failed(reason)
        end
    end
  catch
    :exit, _ -> restore_failed(:belief_store_unavailable)
  end

  @doc """
  The boot-time restore worker. Started by the application
  tree only when `:continuity_restore` is set, last in the
  tree; its `init` runs the restore synchronously, and
  nodes — spawned through the fleet after boot — start
  against the already-recovered store. The process then
  idles — it holds no state and answers no calls.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: __MODULE__.RestoreWorker,
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  @doc false
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__.RestoreWorker)
  end

  @doc false
  @spec init(keyword()) :: {:ok, :restored}
  def init(opts) do
    _ = restore_snapshot(Keyword.get(opts, :audit_dir), opts)
    {:ok, :restored}
  end

  # -- internals ---------------------------------------------

  defp configured_audit_dir do
    Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")
  end

  defp read_store(server) do
    case BeliefSet.get_all(server: server) do
      beliefs when is_map(beliefs) -> {:ok, beliefs}
      other -> {:error, {:unexpected_store_read, other}}
    end
  end

  defp decode(binary) do
    # The file is the app's own artifact in its own audit
    # directory — the same trust the store's database
    # snapshots already place in term_to_binary payloads.
    case :erlang.binary_to_term(binary) do
      %{format: @format, entries: entries} when is_list(entries) ->
        if Enum.all?(entries, &valid_entry?/1), do: {:ok, entries}, else: {:error, :bad_entry}

      _other ->
        {:error, :unexpected_snapshot_shape}
    end
  rescue
    ArgumentError -> {:error, :corrupt_snapshot}
  end

  defp valid_entry?(%{id: id, value: _value, confidence: confidence})
       when is_binary(id) and is_number(confidence),
       do: true

  defp valid_entry?(_other), do: false

  defp reassert(server, entries) do
    Enum.each(entries, fn entry ->
      BeliefSet.add(entry.id, entry.value, server: server, confidence: entry.confidence)
    end)

    Log.record(:belief_state_restored, %{entries: length(entries)})
    :ok
  end

  defp restore_failed(reason) do
    Log.record(:belief_state_restore_failed, %{reason: reason})
    {:error, reason}
  end
end
