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

  - `write_snapshot/1` — dump the store to a snapshot file
    inside the audit directory, written at the end of
    every fleet pass. The audit directory is the one
    artifact both hosts already persist: the uploaded run
    artifact on Stage 1 (carried across runs by the
    workflow's cache step) and a plain directory on disk
    under the Stage 2 daemon.
  - `restore_snapshot/1` — at boot, restore the snapshot
    into the store the database loaded. A restore that
    changes something is recorded
    (`:belief_state_restored`), a refusal is recorded
    (`:belief_state_restore_failed`), and a missing file
    is a cold start that records nothing. A boot the file
    cannot change writes no stamps and no record, so
    repeated boots against a current database are stable.

  ## Format 2 (written) and format 1 (read)

  The writer writes format 2: the store's complete
  persisted state, exactly the shape its database
  snapshot carries — every belief entry including
  tombstones, write stamps, and timestamps, the version
  clock, the delta index — plus the node id, the write
  version and index sequence the snapshot row holds beside
  it, and a wall-clock `written_at`. Nothing is invented
  beyond that: session state the database never persisted
  (consumed peer positions, statistics, configuration)
  is not in the file either. A file-only restore is
  therefore as complete as the database row was.

  Restore is the store's own semantics, in
  `BeliefSet.restore_state/2`, applied atomically (the
  whole candidate computed and written through before any
  of it becomes the store; a refusal changes nothing):

  - A pristine store — the wiped or never-migrated
    database shape — under the snapshot's own node id
    adopts it verbatim: tombstones, stamps, index, and
    counters alike.
  - Every other case merges by last-writer-wins under the
    entries' decisive stamps, the rule the CRDT already
    resolves every conflict by. A tombstone in the file
    kills an active database copy only when its remove
    stamp is the greater; a newer active copy survives an
    older tombstone; a stale file never clobbers a newer
    database write (the format-1 re-assertion could, and
    that bound is gone for format 2). Ids the file does
    not carry are never deleted — the file is a carry,
    not a deletion list — learned entries are appended to
    this node's delta index, the version clock merges by
    maximum, and the local write version is raised past
    every stamp it could otherwise reuse. Equal decisive
    stamps carrying different entries are the same write
    claimed two ways: the whole restore is refused,
    recorded, never partially applied.
  - A restore that would change nothing — the current
    database, extra database state beyond the file
    included — is a no-op with no audit record.

  Validation is exact-or-refused, with no disable flag: a
  corrupt, truncated, or trailing-bytes file, an unknown
  format, or any malformed format-2 field (key sets,
  entry shapes, stamp and tombstone consistency, index
  entries pointing outside the beliefs or past the index
  sequence) is refused plainly and recorded, and the
  store starts from whatever it already holds — never a
  fabricated or partial state.

  Format-1 files (active beliefs plus a wall clock, the
  only form older kits wrote) still restore once anchored
  (in practice, adopted — see below), with exactly
  their old semantics, stated: no tombstones, stamps, or
  counters return; exact active coverage (every entry
  active, strictly equal value and confidence) is a
  no-op; anything short of it re-asserts every entry
  under fresh stamps through `BeliefSet.add/3`, which can
  resurrect a belief tombstoned after the file was
  written and can clobber a newer database value. That
  bound was accepted for format 1 and ends the first pass
  that rewrites the file as format 2. The coverage
  comparison reads the store's read view, so a store
  configured with confidence decay (the shipped tree is
  not) will generally re-assert, as it always did;
  format 2 carries stored confidences and has no such
  skew. Beliefs are working memory, never the record (§8
  requirement 3 — the audit log stays canonical). A crash
  mid-pass loses at most that pass's snapshot, the same
  bound the store's own database snapshots carry.

  ## Audit anchoring (the file is authenticated, not just shaped)

  Shape validation alone would merge a hand-forged
  well-shaped file with high stamps. So the writer anchors
  every snapshot it writes in the hash-chained audit record
  — a `:belief_state_snapshot` entry holding only the
  file's SHA-256, format, entry count, byte count, and
  origin (`"writer"`), never belief content — and restore
  hashes the file *before* decoding a byte of it. Bytes
  whose hash no anchor record carries are refused
  undecoded and recorded: `:snapshot_unanchored` when the
  chain holds no snapshot anchor at all, and
  `:snapshot_anchor_mismatch` otherwise (forged, corrupt,
  truncated, and another instance's file alike — the
  diagnosis is the mismatch, deliberately, because
  unauthenticated bytes are never parsed to learn more).
  The daemon still boots from whatever the database holds;
  beliefs are working memory, and a refused carry is not a
  boot refusal. Shape validation above stays as the second
  gate for anchored bytes. In production the chain these
  anchors are read from was verified whole, checkpoint
  included, by the boot gate before the tree started; the
  restore does not re-hash it.

  Order is intent-first, chosen for the crash windows: the
  new snapshot is written to a temp file and fsynced, the
  anchor record is appended synchronously (audit line and
  head checkpoint fsynced), and only then is the temp file
  renamed over the snapshot. A crash before the anchor
  leaves the old anchored file; a crash between anchor and
  rename leaves the old anchored file beside a newer anchor
  for bytes that never landed — which is why restore
  accepts *any* anchored hash, not only the latest (repeat
  crashes can leave the file several anchors back). No
  legitimate crash produces an unanchored file, and none
  bricks: at most the crashed pass's snapshot is lost, the
  bound the store always carried. The stated price is
  rollback: a same-host writer can put back an older
  anchored snapshot, and that is indistinguishable from
  the crash window. Against a current database a stale
  format-2 file merges to nothing (above); against a wiped
  database it restores the older legitimate state, where
  the same writer could as easily have deleted the file.
  A writer that cannot anchor — no audit log running —
  writes nothing and says so, rather than leaving bytes no
  boot may read. An unchanged store is a no-op: if the
  file in place is anchored and already carries exactly
  this state, no rewrite and no record, so the audit grows
  by one anchor per *changed* pass, not per pass.

  Upgrade: a pre-anchoring snapshot (format 1 or 2) has no
  anchor, and boot refuses it rather than silently blessing
  whatever file it finds — the checkpoint's rule. With the
  database current this self-heals: the daemon boots from
  Postgres and the first pass rewrites and anchors the
  file. When the file is the only copy (wiped database),
  the operator path is `bin/fleet-control
  adopt-continuity-snapshot`, daemon down: it verifies the
  chain and checkpoint first, validates the file's shape,
  and appends the anchor with origin `"adopted"`. It
  refuses when any snapshot anchor already exists, so it is
  never a way past a mismatch. No disable flag anywhere.

  Threat model, honestly: this detects a snapshot forged,
  edited, corrupted, or swapped on its own. A same-host
  attacker who can write the audit directory, the head
  checkpoint, *and* the snapshot can rewrite all three
  consistently — local boot cannot catch that, exactly as
  with the checkpoint; the operator-held off-host anchor
  (`bin/fleet-control anchor`, verified with
  `verify-chain --anchor`) vouches for the chain, snapshot
  anchors included, up to its sequence, and is the third
  side. It does not catch snapshot rollback (above), and
  an anchor taken over an already-rewritten chain proves
  nothing.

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
  @format 2
  @state_keys [:beliefs, :index, :index_seq, :node_id, :version_clock, :write_version]
  @entry_keys [
    :added_at,
    :added_by,
    :added_timestamp,
    :confidence,
    :id,
    :removed_at,
    :removed_timestamp,
    :tombstone,
    :updated_at_ms,
    :value
  ]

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
  Write the belief store's complete persisted state
  (format 2; see the moduledoc) to the snapshot file in
  `audit_dir`, audit-anchored and atomic, intent-first:
  temp file fsynced, the `:belief_state_snapshot` anchor
  record appended synchronously, then the temp file renamed
  over the previous snapshot. A file in place that is
  anchored and already carries exactly this state is a
  no-op — no rewrite, no record. No audit log running means
  `{:error, :audit_log_unavailable}` and nothing written:
  bytes no boot may read are worse than the old snapshot.
  Returns `:ok` or `{:error, reason}` — a failed snapshot
  never fails the caller's pass; the fleet records the
  outcome on its `:fleet_pass` record instead.

  Options: `:server` — the BeliefSet server to read
  (default the store's registered name).
  """
  @spec write_snapshot(Path.t() | nil, keyword()) :: :ok | {:error, term()}
  def write_snapshot(audit_dir \\ nil, opts \\ []) do
    server = Keyword.get(opts, :server, BeliefSet)
    path = snapshot_path(audit_dir)

    with {:ok, state} <- read_state(server),
         :ok <- File.mkdir_p(Path.dirname(path)) do
      if current_snapshot?(path, state) do
        :ok
      else
        payload =
          :erlang.term_to_binary(
            Map.merge(%{format: @format, written_at: DateTime.utc_now()}, state)
          )

        tmp = path <> ".tmp"

        case write_synced(tmp, payload) do
          :ok ->
            case anchor(payload, @format, map_size(state.beliefs), "writer") do
              :ok ->
                File.rename(tmp, path)

              {:error, _reason} = error ->
                File.rm(tmp)
                error
            end

          {:error, _reason} = error ->
            error
        end
      end
    end
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc """
  Restore the snapshot in `audit_dir` into the belief
  store. A missing snapshot is a cold start: `:cold`, no
  record. A snapshot that would change nothing is `:ok`
  with no writes and no record, so repeated boots against
  a current database are stable. A restore that changes
  the store records `:belief_state_restored`; anything
  unanchored, anchor-mismatched (refused undecoded),
  malformed, of an unknown format, or in stamp conflict
  records `:belief_state_restore_failed` and changes
  nothing. Format 2, format 1, and anchoring semantics are
  in the moduledoc.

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
        # Authenticate before parsing: only bytes an anchor
        # record carries are ever decoded.
        case anchored?(binary, anchored_hashes()) do
          :ok ->
            case decode(binary) do
              {:ok, {:format1, entries}} -> reassert(server, entries)
              {:ok, {:format2, snapshot}} -> restore_state(server, snapshot)
              {:error, reason} -> restore_failed(reason)
            end

          {:error, reason} ->
            restore_failed(reason)
        end
    end
  catch
    :exit, _ -> restore_failed(:belief_store_unavailable)
  end

  @doc """
  Adopt a pre-anchoring snapshot: the one-time upgrade path
  when the file is the only copy, run daemon-down through
  `bin/fleet-control adopt-continuity-snapshot` (which
  refuses while the control socket answers). The whole
  chain and its checkpoint are verified first, with the
  boot gate's single unanchored-newest exemption; the
  file's shape is validated exactly as restore validates
  anchored bytes; then the anchor is appended with origin
  `"adopted"` through a log process started for the one
  append, so sequence, chain, and checkpoint advance by
  the ordinary code. Any snapshot anchor already in the
  chain refuses (`:snapshot_anchor_present`) — this is
  never a way past a mismatch — as do a missing file, a
  corrupt chain, and a log already running in this VM.
  Returns `{:ok, %{format, entries, seq}}` or
  `{:error, reason}`; the snapshot file is never touched.
  """
  @spec adopt_snapshot(Path.t()) :: {:ok, map()} | {:error, term()}
  def adopt_snapshot(audit_dir) do
    with :ok <- log_not_running(),
         {:ok, _info} <-
           Log.verify_with_checkpoint(audit_dir, allow_unanchored_newest: true),
         [] <- anchored_hashes(Log.entries_in_dir(audit_dir)),
         {:ok, binary} <- read_for_adoption(audit_dir),
         {:ok, {format, entries}} <- adoptable(binary) do
      {:ok, log} = Log.start_link(dir: audit_dir)

      try do
        case anchor(binary, format, entries, "adopted") do
          :ok -> {:ok, %{format: format, entries: entries, seq: elem(Log.head(), 0)}}
          {:error, _reason} = error -> error
        end
      after
        GenServer.stop(log)
      end
    else
      [_hash | _rest] -> {:error, :snapshot_anchor_present}
      {:error, %{reason: reason}} -> {:error, reason}
      {:error, _reason} = error -> error
    end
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

  @doc """
  Whether this VM's boot restore worker has finished its
  restore — restored, failed recorded, cold, or already
  current alike. The fleet's boot op polls this because a
  cold or already-current boot writes no audit record to
  wait for; the flag is set only after the synchronous
  restore returns, never at worker registration.
  """
  @spec restore_done?() :: boolean()
  def restore_done? do
    :persistent_term.get({__MODULE__, :restore_done}, false)
  end

  @doc false
  @spec init(keyword()) :: {:ok, :restored}
  def init(opts) do
    :persistent_term.put({__MODULE__, :restore_done}, false)
    _ = restore_snapshot(Keyword.get(opts, :audit_dir), opts)
    :persistent_term.put({__MODULE__, :restore_done}, true)
    {:ok, :restored}
  end

  # -- internals ---------------------------------------------

  defp configured_audit_dir do
    Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")
  end

  # -- audit anchoring (see the moduledoc) -------------------

  defp sha256(binary) do
    :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
  end

  # The anchor record: hash, format, counts, origin — never
  # belief content. Synchronous, so the rename that follows
  # a writer anchor happens only after the audit line and
  # head checkpoint are fsynced.
  defp anchor(binary, format, entries, origin) do
    payload = %{
      sha256: sha256(binary),
      format: format,
      entries: entries,
      bytes: byte_size(binary),
      origin: origin
    }

    case Log.record_sync(:belief_state_snapshot, payload) do
      {:ok, _seq} ->
        :ok

      {:error, :not_running} ->
        {:error, :audit_log_unavailable}

      {:error, :timeout_may_have_landed} ->
        # The anchor may still land; the temp file is removed and
        # the old snapshot stays either way, so a landed anchor
        # names bytes never renamed in -- the same shape as a
        # crash between anchor and rename, which restore already
        # bounds. Never reported as "not recorded".
        {:error, :audit_log_timeout_may_have_landed}
    end
  catch
    :exit, _ -> {:error, :audit_log_unavailable}
  end

  # Well-shaped anchor hashes only: a record of this type
  # that is not exactly the writer's or adoption's shape
  # anchors nothing.
  # The running log's anchor hashes, folded incrementally
  # over its proven tail (Log.replay_cached/3): the snapshot
  # path runs each pass, and only the first replay of an
  # incarnation — or a cursor the barrier cannot prove —
  # reads the whole chain. Adoption, daemon-down, keeps the
  # direct-disk read below. Order carries nothing here;
  # anchoring is membership.
  defp anchored_hashes do
    case Log.replay_cached(:belief_state_snapshot_anchors, [], fn entry, hashes ->
           anchored_hashes([entry]) ++ hashes
         end) do
      {:ok, hashes} -> hashes
      :not_running -> []
    end
  end

  defp anchored_hashes(entries) do
    for %{"type" => "belief_state_snapshot", "payload" => payload} <- entries,
        %{"sha256" => hash, "format" => format, "origin" => origin} = payload,
        is_binary(hash),
        Regex.match?(~r/\A[0-9a-f]{64}\z/, hash),
        format in [1, @format],
        origin in ["writer", "adopted"],
        do: hash
  end

  # Any anchored hash, not only the latest: a crash between
  # the anchor and the rename leaves the old file beside a
  # newer anchor (the moduledoc's rollback bound).
  defp anchored?(_binary, []), do: {:error, :snapshot_unanchored}

  defp anchored?(binary, hashes) do
    if sha256(binary) in hashes,
      do: :ok,
      else: {:error, :snapshot_anchor_mismatch}
  end

  # The file in place is anchored and already carries
  # exactly this state: the unchanged pass writes and
  # records nothing. Unanchored bytes are not decoded even
  # here; they are simply overwritten from the store.
  defp current_snapshot?(path, state) do
    with {:ok, binary} <- File.read(path),
         :ok <- anchored?(binary, anchored_hashes()),
         {:ok, {:format2, snapshot}} <- decode(binary) do
      snapshot === state
    else
      _other -> false
    end
  end

  defp write_synced(path, binary) do
    case File.open(path, [:write, :raw]) do
      {:ok, io} ->
        result =
          with :ok <- :file.write(io, binary), do: :file.sync(io)

        File.close(io)
        result

      {:error, _reason} = error ->
        error
    end
  end

  defp log_not_running do
    if Process.whereis(Log), do: {:error, :audit_log_running}, else: :ok
  end

  defp read_for_adoption(audit_dir) do
    case File.read(snapshot_path(audit_dir)) do
      {:error, :enoent} -> {:error, :nothing_to_adopt}
      other -> other
    end
  end

  # Adoption validates shape exactly as restore does; the
  # operator's explicit command is the one place unanchored
  # bytes are decoded.
  defp adoptable(binary) do
    case decode(binary) do
      {:ok, {:format1, entries}} -> {:ok, {1, length(entries)}}
      {:ok, {:format2, snapshot}} -> {:ok, {@format, map_size(snapshot.beliefs)}}
      {:error, _reason} = error -> error
    end
  end

  defp read_state(server) do
    case BeliefSet.export_state(server: server) do
      state when is_map(state) ->
        if Enum.sort(Map.keys(state)) == @state_keys,
          do: {:ok, state},
          else: {:error, {:unexpected_store_read, :state_keys}}

      other ->
        {:error, {:unexpected_store_read, other}}
    end
  end

  defp read_store(server) do
    case BeliefSet.get_all(server: server) do
      beliefs when is_map(beliefs) -> {:ok, beliefs}
      other -> {:error, {:unexpected_store_read, other}}
    end
  end

  defp decode(binary) do
    # Only anchored bytes reach here (adoption's explicit
    # operator command aside) — the app's own artifact, the
    # same trust the store's database snapshots already
    # place in term_to_binary payloads.
    # `:used` makes trailing bytes a refusal, not a shrug;
    # truncation raises.
    {term, used} = :erlang.binary_to_term(binary, [:used])

    if used != byte_size(binary) do
      {:error, :corrupt_snapshot}
    else
      decode_term(term)
    end
  rescue
    ArgumentError -> {:error, :corrupt_snapshot}
  end

  defp decode_term(%{format: 1, entries: entries}) when is_list(entries) do
    if Enum.all?(entries, &valid_format1_entry?/1),
      do: {:ok, {:format1, entries}},
      else: {:error, :bad_entry}
  end

  defp decode_term(%{format: @format} = payload) do
    case validate_format2(payload) do
      {:ok, snapshot} -> {:ok, {:format2, snapshot}}
      {:error, _reason} = error -> error
    end
  end

  defp decode_term(%{format: format}) when is_integer(format) do
    {:error, {:unsupported_format, format}}
  end

  defp decode_term(_other), do: {:error, :unexpected_snapshot_shape}

  defp valid_format1_entry?(%{id: id, value: _value, confidence: confidence})
       when is_binary(id) and is_number(confidence),
       do: true

  defp valid_format1_entry?(_other), do: false

  # Exact-or-refused: the payload the writer produces, or
  # nothing. Key sets are exact, every entry is the store's
  # own entry shape under its own id, tombstone fields
  # agree with the tombstone flag, and the delta index
  # points only at carried beliefs, never past its
  # sequence. Relations the store itself does not guarantee
  # (a clock already covering every stamp, an index entry
  # for every belief) are not demanded here; the restore
  # raises the clock from the stamps it carries.
  defp validate_format2(payload) do
    valid? =
      Enum.sort(Map.keys(payload)) == Enum.sort([:format, :written_at | @state_keys]) and
        match?(%DateTime{}, payload.written_at) and
        is_binary(payload.node_id) and payload.node_id != "" and
        non_negative_integer?(payload.write_version) and
        non_negative_integer?(payload.index_seq) and
        is_map(payload.beliefs) and is_map(payload.version_clock) and is_map(payload.index) and
        Enum.all?(payload.beliefs, fn {id, entry} -> valid_entry?(id, entry) end) and
        Enum.all?(payload.version_clock, fn {node, counter} ->
          is_binary(node) and non_negative_integer?(counter)
        end) and
        Enum.all?(payload.index, fn {seq, id} ->
          is_integer(seq) and seq >= 1 and seq <= payload.index_seq and
            Map.has_key?(payload.beliefs, id)
        end)

    if valid?,
      do: {:ok, Map.take(payload, @state_keys)},
      else: {:error, :malformed_snapshot}
  end

  defp valid_entry?(id, entry) when is_binary(id) and is_map(entry) do
    Enum.sort(Map.keys(entry)) == @entry_keys and entry.id === id and
      is_binary(entry.added_by) and valid_stamp?(entry.added_at) and
      non_negative_integer?(entry.added_timestamp) and
      is_number(entry.confidence) and entry.confidence >= 0 and entry.confidence <= 1 and
      non_negative_integer?(entry.updated_at_ms) and
      ((entry.tombstone == true and valid_stamp?(entry.removed_at) and
          non_negative_integer?(entry.removed_timestamp)) or
         (entry.tombstone == false and entry.removed_at == nil and
            entry.removed_timestamp == nil))
  end

  defp valid_entry?(_id, _entry), do: false

  defp valid_stamp?({counter, node}),
    do: non_negative_integer?(counter) and is_binary(node) and node != ""

  defp valid_stamp?(_other), do: false

  defp non_negative_integer?(term), do: is_integer(term) and term >= 0

  defp restore_state(server, snapshot) do
    case BeliefSet.restore_state(snapshot, server: server) do
      :noop ->
        :ok

      :ok ->
        Log.record(:belief_state_restored, %{entries: map_size(snapshot.beliefs), format: @format})

        :ok

      {:error, reason} ->
        restore_failed(reason)
    end
  end

  # Format 1, exactly as it always restored (see the
  # moduledoc): exact active coverage is a no-op, anything
  # short of it re-asserts every entry in file order.
  defp reassert(server, entries) do
    case read_store(server) do
      {:ok, current} ->
        if covered?(current, entries) do
          :ok
        else
          Enum.each(entries, fn entry ->
            BeliefSet.add(entry.id, entry.value, server: server, confidence: entry.confidence)
          end)

          Log.record(:belief_state_restored, %{entries: length(entries)})
          :ok
        end

      {:error, reason} ->
        restore_failed(reason)
    end
  end

  # Exact coverage: every snapshot entry is active in the
  # store (a tombstone never appears in the read view) with
  # a strictly equal value and confidence — `===`, so an
  # integer in the file never passes for a stored float.
  # Conflicting duplicate ids in a hand-made file cannot
  # all match, so they re-assert in file order as before.
  defp covered?(current, entries) do
    Enum.all?(entries, fn entry ->
      Map.get(current, entry.id) === %{value: entry.value, confidence: entry.confidence}
    end)
  end

  defp restore_failed(reason) do
    Log.record(:belief_state_restore_failed, %{reason: reason})
    {:error, reason}
  end
end
