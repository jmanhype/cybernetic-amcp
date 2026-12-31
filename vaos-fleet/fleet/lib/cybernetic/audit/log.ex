defmodule Cybernetic.Audit.Log do
  @moduledoc """
  The audit log: an append-only, hash-chained record of what the
  system actually did (Phase 1, IP-27; design mechanism (b) — the
  roadmap narrowing of Issue #5).

  ## Shape

  One JSONL file per day under the configured directory
  (`config :cybernetic, :audit_log_dir`), named
  `audit-YYYY-MM-DD.jsonl`. Each line is one entry:

      %{
        "seq" => global sequence number,
        "ts" => ISO8601 timestamp,
        "type" => event type (e.g. "algedonic_signal"),
        "payload" => event payload (JSON-safe map),
        "prev_hash" => hash of the previous entry,
        "hash" => sha256(prev_hash <> canonical(entry))
      }

  The final entry of each completed day is a `daily_anchor` whose
  payload carries the Merkle root of that day's entry hashes — the
  one element imported from Issue #5's full spec. Named non-goals
  (deferred, addable without redesign): an external timestamp
  authority, a verification API, per-entry Merkle proofs, and
  continuous (<100 ms) tamper detection.

  ## Independence

  This process sits outside the VSM supervision subtree: it is a
  root child of `Cybernetic.Application`, so no VSM system
  supervises, restarts, or configures it. Writers call
  `record/2`; readers query through `entries_between/2` or verify
  the files directly from disk (`verify_file/1`, `verify_dir/1`,
  `mix cyb.audit_verify`) without the running system's cooperation.

  What the chain proves: modification, deletion, or reordering of
  recorded entries is detectable. What it does not prove: that
  everything was recorded (omission is invisible to any chain), or
  that a payload was true when written.

  `record/2` is a cast and never blocks or crashes the writer: if
  the log is not running (e.g. minimal test mode), recording is a
  no-op. Recording seams therefore stay safe in every environment.

  Whole-chain reads through the running log (`entries_between/2`,
  `verify_chain/0`) do not run in this process (2026-12-11: they
  measured ~2 s and ~3.4 s at 100,099 synthetic entries, blocking
  every append behind them, and the 5 s call default timed status
  out by 250,249). The log answers one short barrier call — queued
  in mailbox order, so the caller's earlier casts have landed —
  naming the audit files and each file's byte size at that moment;
  the caller then reads exactly those prefixes itself. Appends
  only grow a file or add a new day's, so the result is the chain
  as of the barrier, byte for byte: a concurrent append (mid-line,
  mid-rotation, or complete) is simply not in it, never a torn
  line or a false mismatch, and appends never wait on a read. A
  file deleted or truncated below its snapshot size during the
  read fails verification plainly as unreadable. The daemon-down
  paths (`verify_dir/2`, `verify_with_checkpoint/2`, the boot
  gate, `entries_in_dir/1`) read the disk directly as before, one
  directory listing per verification.

  Hot replays need not re-decode that whole snapshot each pass
  (2026-12-11). `entries_since/1` takes the same barrier — now
  also carrying the log's own head sequence and hash — and a
  caller-held cursor (directory, head sequence and hash, each
  file's byte size at the last barrier); `replay_cached/3` keeps
  a small derived value beside such a cursor in this process,
  for stateless callers. No file format change and no seq-range
  index: the cursor's sizes say exactly which bytes are new
  (the last remembered file from its remembered offset, plus
  any later days), read with `:file.pread/3` in the caller, so
  a tail read touches new bytes, not history. A tail is used
  only when it proves itself the chain's continuation: same
  directory, remembered files still a prefix of the listing
  with closed files byte-size-exact and the last not shrunk,
  new files only after it, sequences consecutive from the
  cursor, `prev_hash` linked from the cursor's hash, and the
  last entry exactly this process's head. Anything else —
  truncation, a missing or resized closed file, an earlier or
  unreadable file, an unparseable line, a sequence or link
  mismatch, entries this process did not append, a cursor
  past the head — falls back to the full snapshot read, and a
  chain that is not consecutive, linked, and head-exact earns
  no cursor at all, so it is read in full every time. Cursors
  and cached replays are process-local: a log restart drops
  the cache and a caller-held cursor simply fails or passes
  the same checks against the recovered head; the first replay
  of an incarnation is full. Correctness boundary, honestly:
  a hot replay is a read, not a verification, exactly as
  `entries_between/2` always was — entry hashes are not
  recomputed, and an in-place same-size edit of already-read
  bytes (or a payload edit that keeps the hash fields) is not
  seen incrementally. That detection stays where it was: the
  full verification at production boot, status, and the
  operator paths, none of which use a cursor.

  ## Durable head checkpoint

  A chain alone cannot see a cleanly deleted tail or a wholesale
  internally-consistent rewrite. So every append (anchors
  included), after the audit line itself is fsynced, atomically
  replaces a checkpoint file *outside* the audit directory —
  `<audit_dir>.head-checkpoint.json`, a sibling, so the shipped
  `state/audit` layout puts it at `state/audit.head-checkpoint.json`
  inside the same backup set — holding only
  `{"version": 1, "seq": n, "head_hash": "..."}` at mode 0600.
  No audit content, no secret. `verify_with_checkpoint/2` is the
  one comparison (production boot gate and operator
  `verify-chain`/`verify` share it): the checkpoint must be a
  verified prefix of the chain. Audit ahead of the checkpoint is
  the crash window between the two fsyncs and recovers; audit
  behind it, a same-sequence different hash, a checkpoint that is
  not a prefix, a missing start of chain, and a missing, corrupt,
  or group/other-writable checkpoint beside a non-empty chain all
  fail plainly. Threat model, honestly: this detects truncation,
  rewrite, accident, and restore mismatch when only one side was
  touched; a same-host attacker who can write both the audit
  directory and the checkpoint can rewrite both. It is not
  tamper-proof against full host compromise, and omitted records
  stay invisible. Cost, plainly: two fsyncs per append (audit
  line, then checkpoint temp file before its rename) — audit
  volume here is operator/fleet events, not a hot path, and the
  cadence is what makes the crash window at most the entries
  after the last completed checkpoint. Directory fsync is not
  available from Erlang's stdlib (`:file.open` on a directory is
  `:eisdir`), so a power loss can lose a rename or a new day
  file's directory entry; that leaves the previous checkpoint (a
  recoverable prefix), or, on the very first append, a chain with
  no checkpoint, which takes the explicit adoption path below.

  A pre-checkpoint instance has a chain and no checkpoint.
  Production boot refuses that state rather than silently
  blessing whatever chain it finds; the documented operator path
  is `bin/fleet-control adopt-audit-checkpoint` (daemon down,
  `adopt_checkpoint/1`), which verifies the whole chain first and
  refuses if a checkpoint already exists. Dev and test write the
  checkpoint on the same code path; only the boot gate is
  production-only.

  ## Off-host checkpoint anchor

  The same-host limit above has one local mitigation, and it is
  manual by design: `current_anchor/1` (`bin/fleet-control
  anchor`) verifies chain plus checkpoint, then prints one
  deterministic line, `vaos-fleet-audit-anchor:v1:<seq>:<hash>`,
  for the operator to keep somewhere this host cannot write.
  No sender, schedule, or network ships. The hash is not a
  secret; its integrity off-host is the whole value. Later,
  `verify_with_anchor/3` runs the full checkpoint verification
  first and additionally requires that anchor: by default as a
  verified prefix (the chain may have grown), or exactly at the
  head with `:exact`. It catches a consistent rewrite of both
  local sides at or before the anchored sequence, and a chain
  that ends before it. It says nothing about entries after a
  prefix anchor beyond the ordinary chain/checkpoint checks,
  omitted records, or an anchor the attacker could also alter.
  The digest deliberately carries no anchor: it never
  re-verifies, may be windowed or forensic over a corrupt
  chain, and is written on this same host.
  """

  use GenServer
  require Logger

  import Bitwise

  @genesis_hash "GENESIS"
  @anchor_type "daily_anchor"

  # How long a call may wait in this process's mailbox behind
  # queued appends. Measured 2026-12-11 on one loaded VM's btrfs:
  # ~27.9 ms per append (two fsyncs), individual syncs 17-45 ms,
  # so the old 5 s default timed a synchronous record out behind
  # 300 casts (~8.4 s of fsync) although its entry landed later.
  # 60 s covers roughly 2,100 appends at the measured mean, 1,300
  # at the worst sync seen. It is a queue bound, not a promise
  # about any host's disk: a slower disk or a longer burst can
  # still exceed it, which is why a `record_sync/3` timeout says
  # the entry may have landed, never that it did not.
  @queue_timeout_ms 60_000

  @doc false
  def queue_timeout_ms, do: @queue_timeout_ms

  # ========== CLIENT API ==========

  @doc """
  Child specification (root child of `Cybernetic.Application`).
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc """
  Starts the audit log.

  Options:
    * `:dir` - directory holding the JSONL files (default: the
      `:audit_log_dir` application config, itself defaulting to
      `"priv/audit"`)
    * `:name` - registration name (default: `Cybernetic.Audit.Log`)
    * `:clock` - zero-arity function returning the current
      `DateTime` (default: `DateTime.utc_now/0`); tests inject a
      controllable clock to exercise day rotation
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Records an event. Fire-and-forget: returns `:ok` immediately and
  is a no-op when the log process is not running, so writers at the
  seam never crash on the audit path.

  The log assigns the sequence number, timestamp, and chain hashes;
  the payload is sanitized to JSON-safe data before hashing, so
  atoms become strings and tuples become lists.
  """
  @spec record(atom() | String.t(), map()) :: :ok
  def record(type, payload) when is_map(payload) do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      pid -> GenServer.cast(pid, {:record, type, payload})
    end

    :ok
  end

  @doc """
  Records an event synchronously, returning `{:ok, seq}`
  once the entry is appended and chained, or
  `{:error, :not_running}`. For the authenticated control
  road (`Cybernetic.FleetControl`), where the operator's
  confirmation must mean the record landed — and where an
  external append would break the chain, because chain
  state lives in this process.

  The call waits up to the queue timeout (60 s, sized from
  measured fsync bursts; `:timeout_ms` overrides it, for
  tests and callers with their own deadline) behind appends
  already queued. A timeout returns
  `{:error, :timeout_may_have_landed}`: the request stays in
  the log's mailbox and the entry ordinarily lands when its
  turn comes, so a timeout is unknown, never "did not
  record" — callers must not report it as a refused stop or
  a missing anchor, and a retry may record a second entry.
  """
  @spec record_sync(atom() | String.t(), map(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, :not_running | :timeout_may_have_landed | :audit_corrupt}
  def record_sync(type, payload, opts \\ []) when is_map(payload) do
    case Process.whereis(__MODULE__) do
      nil ->
        {:error, :not_running}

      pid ->
        GenServer.call(
          pid,
          {:record_sync, type, payload},
          Keyword.get(opts, :timeout_ms, @queue_timeout_ms)
        )
    end
  catch
    :exit, {:timeout, _} -> {:error, :timeout_may_have_landed}
  end

  @doc """
  Returns decoded entries whose timestamps fall in `[from, to]`
  (either bound may be `nil` for unbounded), in sequence order.
  Returns `[]` when the log is not running. Read in the caller
  from a byte-size snapshot taken at a mailbox barrier (see the
  moduledoc), so the caller's earlier casts are in and appends
  during the read are out; unparseable lines are skipped, as
  before. Only the barrier can wait, up to the queue timeout
  behind queued appends; the read itself has no call timeout.
  """
  @spec entries_between(DateTime.t() | nil, DateTime.t() | nil) :: [map()]
  def entries_between(from \\ nil, to \\ nil) do
    case read_snapshot() do
      nil -> []
      snapshot -> entries_snapshot(snapshot, from, to)
    end
  end

  @typedoc """
  An opaque replay cursor from `entries_since/1`: the chain
  state one barrier proved. Callers hold and hand it back;
  they never build or inspect one.
  """
  @opaque cursor :: map()

  @doc """
  The entries a replay has not seen, over the same mailbox
  barrier as `entries_between/2` (see the moduledoc).

  `nil` (or any cursor the barrier cannot prove current)
  returns `{:full, entries, cursor}` — the whole snapshot, in
  sequence order, exactly as `entries_between/0` reads it. A
  proven cursor returns `{:tail, entries, cursor}` — only the
  entries after it, possibly none. The returned cursor is
  `nil` when the chain earns none (not consecutive, linked,
  and head-exact), so the next read is full again. A caller
  folding derived state must reset that state on `:full` and
  extend it on `:tail`. `:not_running` when the log is down.
  The read runs in the caller; only the barrier can wait.
  """
  @spec entries_since(cursor() | nil) ::
          {:full | :tail, [map()], cursor() | nil} | :not_running
  def entries_since(cursor) do
    case read_snapshot() do
      nil -> :not_running
      snapshot -> entries_since_snapshot(snapshot, cursor)
    end
  end

  @doc """
  A derived value folded over the chain, cached beside its
  cursor in the log process for stateless callers (the global
  stop, the snapshot anchors, the trigger registry).

  The first call of an incarnation — and any call whose cursor
  the barrier cannot prove — folds `fun.(entry, acc)` over the
  full snapshot from `initial`, in the caller; later calls
  fold only the tail onto the cached value. The log stores
  the result only if the cache still holds what this call
  started from, so concurrent callers each return a value
  correct as of their own barrier and the first store wins;
  a log restart drops the cache whole. Keep the derived value
  small: it crosses to the caller on every call. Keys are the
  caller's own — one key, one fold, for the life of the log.
  Returns `{:ok, value}` or `:not_running`.
  """
  @spec replay_cached(term(), acc, (map(), acc -> acc)) :: {:ok, acc} | :not_running
        when acc: term()
  def replay_cached(key, initial, fun) when is_function(fun, 2) do
    case Process.whereis(__MODULE__) do
      nil ->
        :not_running

      pid ->
        {snapshot, cached} =
          GenServer.call(pid, {:replay_snapshot, key}, @queue_timeout_ms)

        {cursor, base} =
          case cached do
            {cursor, value} -> {cursor, value}
            nil -> {nil, initial}
          end

        {kind, entries, new_cursor} = entries_since_snapshot(snapshot, cursor)
        base = if kind == :full, do: initial, else: base
        value = Enum.reduce(entries, base, fun)

        if not is_nil(new_cursor) and new_cursor != cursor do
          GenServer.cast(pid, {:store_replay, key, cursor, new_cursor, value})
        end

        {:ok, value}
    end
  catch
    :exit, {:noproc, _} -> :not_running
  end

  # One barrier snapshot, read full or as a proven tail (the
  # moduledoc's checks). Exported without docs, like the
  # snapshot consumers below, so tests can append between the
  # barrier and the read deterministically.
  @doc false
  def entries_since_snapshot(snapshot, cursor) do
    case tail_entries(snapshot, cursor) do
      {:ok, entries} -> {:tail, entries, snapshot_cursor(snapshot)}
      :invalid -> full_entries(snapshot)
    end
  end

  defp snapshot_cursor(snapshot) do
    %{
      dir: snapshot.dir,
      seq: snapshot.head_seq,
      hash: snapshot.head_hash,
      files: Enum.map(snapshot.files, fn {name, {:ok, size}} -> {name, size} end)
    }
  end

  # The full snapshot, with a cursor only for a chain that
  # proves itself: every file readable at its snapshot size,
  # every line a decoded entry, sequences consecutive from 1
  # in file order, `prev_hash` linked from genesis, and the
  # last entry exactly the barrier's head (or an empty chain
  # at sequence 0). Anything else returns the ordinary full
  # read — unparseable lines skipped, unreadable files empty,
  # sorted by sequence — and no cursor.
  defp full_entries(snapshot) do
    decoded =
      Enum.map(snapshot.files, fn {name, sized} ->
        case snapshot_read(Path.join(snapshot.dir, name), sized) do
          {:ok, content} -> decode_entries(content)
          {:error, _reason} -> :invalid
        end
      end)

    with false <- :invalid in decoded,
         entries = Enum.concat(decoded),
         true <- chain_shape?(entries, 0, @genesis_hash),
         true <- head_exact?(entries, snapshot) do
      {:full, entries, snapshot_cursor(snapshot)}
    else
      _other -> {:full, entries_snapshot(snapshot, nil, nil), nil}
    end
  end

  # A proven tail, or `:invalid` for the full read. The
  # remembered files must still be a prefix of the listing,
  # closed files byte-size-exact, the last not shrunk; the new
  # bytes are that file past its remembered offset plus any
  # later files, and they must decode to exactly the chain's
  # continuation up to the barrier's head. No new bytes at the
  # same head is the empty tail.
  defp tail_entries(_snapshot, nil), do: :invalid

  defp tail_entries(snapshot, cursor) do
    sizes =
      Enum.map(snapshot.files, fn
        {name, {:ok, size}} -> {name, size}
        {_name, {:error, _reason}} -> :invalid
      end)

    with true <- cursor.dir == snapshot.dir and cursor.seq <= snapshot.head_seq,
         false <- :invalid in sizes,
         {:ok, segments} <- tail_segments(cursor.files, sizes),
         {:ok, entries} <- read_segments(snapshot.dir, segments),
         true <- tail_shape?(entries, segments, cursor, snapshot) do
      {:ok, entries}
    else
      _other -> :invalid
    end
  end

  defp tail_segments(remembered, sizes) do
    {known, later} = Enum.split(sizes, length(remembered))

    cond do
      Enum.map(known, &elem(&1, 0)) != Enum.map(remembered, &elem(&1, 0)) ->
        :invalid

      remembered == [] ->
        {:ok, Enum.map(sizes, fn {name, size} -> {name, 0, size} end)}

      true ->
        {closed_known, [{last_name, last_size}]} = Enum.split(known, -1)
        {closed_remembered, [{^last_name, remembered_size}]} = Enum.split(remembered, -1)

        if closed_known == closed_remembered and last_size >= remembered_size do
          {:ok,
           [{last_name, remembered_size, last_size - remembered_size}] ++
             Enum.map(later, fn {name, size} -> {name, 0, size} end)}
        else
          :invalid
        end
    end
  end

  defp read_segments(dir, segments) do
    segments
    |> Enum.reject(fn {_name, _offset, length} -> length == 0 end)
    |> Enum.reduce_while({:ok, []}, fn {name, offset, length}, {:ok, acc} ->
      case pread(Path.join(dir, name), offset, length) do
        {:ok, content} ->
          case decode_entries(content) do
            :invalid -> {:halt, :invalid}
            entries -> {:cont, {:ok, acc ++ entries}}
          end

        :invalid ->
          {:halt, :invalid}
      end
    end)
  end

  # Exactly the new bytes, never the file around them: a busy
  # day's tail does not re-read the day. Short or failed is
  # invalid, never a shorter tail.
  defp pread(path, offset, length) do
    case File.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        result =
          case :file.pread(io, offset, length) do
            {:ok, content} when byte_size(content) == length -> {:ok, content}
            _other -> :invalid
          end

        File.close(io)
        result

      {:error, _reason} ->
        :invalid
    end
  end

  # Every line a decoded entry map, or `:invalid` — the
  # cursor paths never skip a line the way the ordinary read
  # does; a skipped line is exactly what a cursor must not
  # step over.
  defp decode_entries(content) do
    content
    |> String.split("\n", trim: true)
    |> Enum.reduce_while([], fn line, acc ->
      case Jason.decode(line) do
        {:ok, %{"seq" => seq, "hash" => hash, "prev_hash" => prev} = entry}
        when is_integer(seq) and is_binary(hash) and is_binary(prev) ->
          {:cont, [entry | acc]}

        _other ->
          {:halt, :invalid}
      end
    end)
    |> case do
      :invalid -> :invalid
      entries -> Enum.reverse(entries)
    end
  end

  defp tail_shape?([], segments, cursor, snapshot) do
    cursor.seq == snapshot.head_seq and
      Enum.all?(segments, fn {_name, _offset, length} -> length == 0 end)
  end

  defp tail_shape?(entries, _segments, cursor, snapshot) do
    chain_shape?(entries, cursor.seq, cursor.hash) and head_exact?(entries, snapshot)
  end

  defp chain_shape?(entries, seq, hash) do
    Enum.reduce_while(entries, {seq, hash}, fn entry, {seq, hash} ->
      if entry["seq"] == seq + 1 and entry["prev_hash"] == hash do
        {:cont, {entry["seq"], entry["hash"]}}
      else
        {:halt, :invalid}
      end
    end) != :invalid
  end

  defp head_exact?([], snapshot), do: snapshot.head_seq == 0

  defp head_exact?(entries, snapshot) do
    last = List.last(entries)
    last["seq"] == snapshot.head_seq and last["hash"] == snapshot.head_hash
  end

  @doc """
  Returns `{seq, hash}` of the most recent entry, or `nil` when the
  log is empty or not running.
  """
  @spec head() :: {non_neg_integer(), String.t()} | nil
  def head do
    GenServer.call(__MODULE__, :head, @queue_timeout_ms)
  catch
    :exit, {:noproc, _} -> nil
  end

  @doc """
  The audit directory this log appends to, or nil when not
  running. For the fleet pass's runtime verification.
  """
  @spec dir() :: Path.t() | nil
  def dir do
    GenServer.call(__MODULE__, :dir, @queue_timeout_ms)
  catch
    :exit, {:noproc, _} -> nil
  end

  @doc """
  Latch the runtime-corruption state (UNI-ro5k): a caller
  that detected chain/checkpoint corruption at runtime
  (the fleet pass's full verification) marks the log, an
  incident record is written beside the audit directory
  exactly once, and every later append is refused
  (`record_sync` -> `{:error, :audit_corrupt}`, `record`
  dropped) instead of silently extending a corrupt chain.
  Recovery is operator restore + restart, never editing
  entries. Returns `{:ok, incident_path | nil}` for the
  first latch, `:already` after.
  """
  @spec mark_corrupt(map()) :: {:ok, Path.t() | nil} | :already | :not_running
  def mark_corrupt(detail) when is_map(detail) do
    GenServer.call(__MODULE__, {:mark_corrupt, detail}, @queue_timeout_ms)
  catch
    :exit, {:noproc, _} -> :not_running
  end

  @doc "The latched runtime-corruption detail, or nil."
  @spec corrupt_detail() :: map() | nil
  def corrupt_detail do
    GenServer.call(__MODULE__, :corrupt_detail, @queue_timeout_ms)
  catch
    :exit, {:noproc, _} -> nil
  end

  @doc """
  Write the durable incident record beside the audit
  directory (never inside it: the corrupt chain must not
  gain entries). Reason/seq/file basename only, no audit
  content. Shared by the boot gate (`boot_refused: true`)
  and runtime detection (`boot_refused: false`).
  Best-effort: nil on failure, never masks the refusal.
  """
  @spec write_incident_record(Path.t(), map(), boolean()) :: Path.t() | nil
  def write_incident_record(dir, detail, boot_refused) do
    suffix =
      "#{System.os_time(:second)}-" <>
        Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

    path = Path.join(Path.dirname(dir), "audit-incident-#{suffix}.json")

    record = %{
      "type" => "audit_chain_verification_failed",
      "boot_refused" => boot_refused,
      "reason" => to_string(detail[:reason] || detail["reason"] || "unknown"),
      "seq" => if(is_integer(detail[:seq]), do: detail[:seq], else: nil),
      "file" =>
        if(is_binary(detail[:file]), do: Path.basename(detail[:file]), else: nil),
      "detected_at" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    with {:ok, io} <- File.open(path, [:write]),
         :ok <- IO.binwrite(io, Jason.encode!(record) <> "\n"),
         :ok <- :file.sync(io),
         :ok <- File.close(io) do
      sync_parent_dir(Path.dirname(path))
      path
    else
      _error -> nil
    end
  rescue
    _error -> nil
  end

  # Erlang cannot open a directory; sync the parent entry
  # through python3 os.fsync, else `sync <dir>`.
  defp sync_parent_dir(dir) do
    cond do
      python3 = System.find_executable("python3") ->
        script =
          "import os,sys; fd=os.open(sys.argv[1], os.O_RDONLY); " <>
            "os.fsync(fd); os.close(fd)"

        case System.cmd(python3, ["-c", script, dir], stderr_to_stdout: true) do
          {_out, 0} -> :ok
          _failed -> sync_via_sync_cmd(dir)
        end

      true ->
        sync_via_sync_cmd(dir)
    end
  rescue
    _error -> :unavailable
  end

  defp sync_via_sync_cmd(dir) do
    case System.find_executable("sync") do
      nil ->
        :unavailable

      sync ->
        case System.cmd(sync, [dir], stderr_to_stdout: true) do
          {_out, 0} -> :ok
          _failed -> :unavailable
        end
    end
  rescue
    _error -> :unavailable
  end

  @doc """
  Verifies the whole chain in this log's directory (see
  `verify_dir/1`). Returns `{:error, :not_running}` when the log is
  not running. Verified in the caller from a byte-size snapshot
  taken at a mailbox barrier (see the moduledoc): the chain as
  of the barrier, with no call timeout on the verification
  itself and appends unblocked throughout. Like `verify_dir/1`
  this is the chain alone; the head checkpoint is
  `verify_with_checkpoint/2`'s comparison.
  """
  @spec verify_chain() :: {:ok, map()} | {:error, map() | :not_running}
  def verify_chain do
    case read_snapshot() do
      nil -> {:error, :not_running}
      snapshot -> verify_snapshot(snapshot)
    end
  end

  # The barrier and its two consumers, exported without docs so
  # tests can append between the barrier and the read
  # deterministically instead of racing a large chain. A snapshot
  # is the directory, each audit file's name and byte size (or the
  # stat error) at the barrier, and that moment's UTC date, so
  # the past-day anchor rule judges the same instant the sizes
  # were taken.
  @doc false
  def read_snapshot do
    GenServer.call(__MODULE__, :read_snapshot, @queue_timeout_ms)
  catch
    :exit, {:noproc, _} -> nil
  end

  @doc false
  def entries_snapshot(snapshot, from, to) do
    snapshot
    |> snapshot_source()
    |> Enum.flat_map(fn file -> entries_from(file.read) end)
    |> Enum.sort_by(& &1["seq"])
    |> Enum.filter(&entry_in_range?(&1, from, to))
  end

  @doc false
  def verify_snapshot(snapshot) do
    verify_source(snapshot.dir, snapshot_source(snapshot), [], snapshot.today)
  end

  # Verify a snapshot AND return the entries the
  # verification pass itself decoded and hash-verified
  # over the snapshot's byte barrier — never a second
  # read. A truncation or replacement after the
  # barrier fails the verification instead of
  # yielding a shorter chain to scan (Leg AK seat
  # round-2 finding 3).
  @doc false
  def verify_snapshot_entries(snapshot) do
    case verify_snapshot(snapshot) do
      # Fail closed if the verified-entries key is
      # ever absent — an empty scan must mean an
      # empty chain, not a missing byproduct (GLM
      # round-3 hardening nit).
      {:ok, info} ->
        with :ok <- snapshot_binding(snapshot, info),
             {:ok, entries} <- Map.fetch(info, :verified_entries) do
          {:ok, info, entries}
        else
          :error -> {:error, %{reason: :verified_entries_missing}}
          {:error, detail} -> {:error, detail}
        end

      {:error, detail} ->
        {:error, detail}
    end
  end

  # The snapshot consumer's binding to the barrier
  # itself (Opus 5.5 seat finding 3, Leg AO): the
  # verified chain must be the chain the barrier
  # snapshotted — same head seq and head hash — and
  # it must start at genesis (first_seq == 1). An
  # internally consistent SUFFIX (a chain whose head
  # was deleted and re-based) verifies file-by-file
  # yet is not the snapshotted chain; the daemon's
  # transition read refuses it here instead of
  # scanning a truncated history as if complete.
  defp snapshot_binding(snapshot, info) do
    snap_seq = Map.get(snapshot, :head_seq)
    snap_hash = Map.get(snapshot, :head_hash)

    cond do
      info.entries == 0 ->
        if snap_seq == 0,
          do: :ok,
          else: {:error, %{reason: :snapshot_head_mismatch}}

      info.first_seq != 1 ->
        {:error, %{reason: :chain_not_from_genesis, seq: info.first_seq}}

      info.head_seq != snap_seq or info.head_hash != snap_hash ->
        {:error, %{reason: :snapshot_head_mismatch}}

      true ->
        :ok
    end
  end

  defp snapshot_source(snapshot) do
    Enum.map(snapshot.files, fn {name, sized} ->
      path = Path.join(snapshot.dir, name)
      %{name: name, path: path, read: fn -> snapshot_read(path, sized) end}
    end)
  end

  # Exactly the snapshot prefix: growth since the barrier is not
  # read, and a file now shorter than it was (truncated or
  # replaced mid-read) is an error, never a shorter chain that
  # verifies.
  defp snapshot_read(_path, {:error, reason}), do: {:error, reason}

  defp snapshot_read(path, {:ok, size}) do
    case File.read(path) do
      {:ok, content} when byte_size(content) >= size ->
        {:ok, binary_part(content, 0, size)}

      {:ok, _shorter} ->
        {:error, :truncated_during_read}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Decoded entries in `dir`, in sequence order, read from the
  files directly — no log process needed (the daemon-down
  operator paths). Unparseable lines are skipped, exactly as
  the running log's own read skips them; this is a read, not a
  verification, and callers that need integrity run
  `verify_with_checkpoint/2` first.
  """
  @spec entries_in_dir(Path.t()) :: [map()]
  def entries_in_dir(dir) do
    dir
    |> audit_files()
    |> Enum.flat_map(fn name -> read_entries(Path.join(dir, name)) end)
    |> Enum.sort_by(& &1["seq"])
  end

  # ========== VERIFICATION (pure; reads files directly) ==========

  @doc """
  Computes an entry's chain hash:
  `sha256(prev_hash <> term_to_binary({seq, ts, type, payload}))`,
  hex-encoded. `payload` must already be JSON-safe (see
  `record/2`); verification recomputes from the decoded payload,
  which round-trips exactly.
  """
  @spec entry_hash(non_neg_integer(), String.t(), String.t(), map(), String.t()) ::
          String.t()
  def entry_hash(seq, ts, type, payload, prev_hash) do
    canonical = :erlang.term_to_binary({seq, ts, type, payload})
    :crypto.hash(:sha256, prev_hash <> canonical) |> Base.encode16(case: :lower)
  end

  @doc """
  Merkle root of a list of entry hashes (hex strings). Pairs are
  hashed as `sha256(left <> right)`; an odd trailing hash is
  duplicated (Bitcoin-style). The root of a single hash is the hash
  itself; the root of no hashes is the sha256 of the empty string.
  """
  @spec merkle_root([String.t()]) :: String.t()
  def merkle_root([]), do: :crypto.hash(:sha256, "") |> Base.encode16(case: :lower)
  def merkle_root([single]), do: single

  def merkle_root(hashes) do
    hashes
    |> Enum.chunk_every(2)
    |> Enum.map(fn
      [left, right] -> :crypto.hash(:sha256, left <> right) |> Base.encode16(case: :lower)
      [left] -> :crypto.hash(:sha256, left <> left) |> Base.encode16(case: :lower)
    end)
    |> merkle_root()
  end

  @doc """
  Verifies one JSONL audit file: every line parses, sequence
  numbers are consecutive within the file, each `prev_hash` matches
  the previous entry's hash, each `hash` recomputes, and any
  `daily_anchor` entry's Merkle root and entry count match the
  entries preceding it in the file.

  Returns `{:ok, info}` or `{:error, detail}` where detail names
  the first bad entry's `seq` and the `reason`.
  """
  @spec verify_file(Path.t()) :: {:ok, map()} | {:error, map()}
  def verify_file(path), do: verify_file(path, [], fn -> File.read(path) end)

  # `wanted_seqs` captures the verified hashes at those sequences
  # during the same pass, so checkpoint and off-host-anchor
  # comparisons reuse this verification instead of re-reading.
  defp verify_file(path, wanted_seqs, read) do
    case read.() do
      {:ok, content} ->
        lines = content |> String.split("\n", trim: true)

        case verify_lines(lines, wanted_seqs) do
          {:ok, acc} ->
            {:ok,
             %{
               file: path,
               entries: acc.count,
               anchors: acc.anchors,
               first_seq: acc.first_seq,
               last_seq: acc.last_seq,
               last_hash: acc.last_hash,
               wanted_hashes: acc.wanted_hashes,
               verified_entries: Enum.reverse(acc.entries_rev)
             }}

          {:error, detail} ->
            {:error, Map.put(detail, :file, path)}
        end

      {:error, reason} ->
        {:error, %{file: path, seq: nil, reason: :unreadable, detail: reason}}
    end
  end

  @doc """
  Verifies every audit file in `dir`: each file verifies (see
  `verify_file/1`), the chain is continuous across files (sequence
  and `prev_hash` link file boundaries), and every file for a past
  day ends with its `daily_anchor` entry (today's file is exempt —
  its anchor is written when the day closes).

  The one option, `:allow_unanchored_newest` (default `false`),
  exists for the production boot gate (`Cybernetic.BootGate`):
  a daemon that was down across midnight leaves its newest,
  non-empty past-day file unanchored, and `recover_state/1`
  closes exactly that day with its anchor on boot, so that
  single state is legitimate pre-boot rather than corruption.
  Everything else stays strict with the option on: an older
  unanchored past day, an empty past-day file, and every chain
  defect still fail. Operator `verify-chain` never sets it.
  """
  @spec verify_dir(Path.t(), keyword()) :: {:ok, map()} | {:error, map()}
  def verify_dir(dir, opts \\ []) do
    source =
      Enum.map(audit_files(dir), fn name ->
        path = Path.join(dir, name)
        %{name: name, path: path, read: fn -> File.read(path) end}
      end)

    verify_source(dir, source, opts, Date.utc_today())
  end

  # One verification over one listing: the disk paths list the
  # directory once here, the running log's snapshot carries its
  # barrier listing and sizes, and every check below reads
  # through the same source, so no check can see a file another
  # did not.
  defp verify_source(dir, source, opts, today) do
    wanted =
      ([Keyword.get(opts, :hash_at_seq)] ++ Keyword.get(opts, :hash_at_seqs, []))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    with {:ok, infos} <- verify_all_files(source, wanted),
         :ok <- check_cross_file_chain(infos),
         :ok <- check_past_days_anchored(dir, source, infos, today, opts) do
      non_empty = Enum.reject(infos, &(&1.entries == 0))
      hashes = Enum.reduce(infos, %{}, &Map.merge(&2, &1.wanted_hashes))

      {:ok,
       %{
         files: length(infos),
         entries: infos |> Enum.map(& &1.entries) |> Enum.sum(),
         anchors: infos |> Enum.map(& &1.anchors) |> Enum.sum(),
         first_seq: non_empty |> List.first(%{}) |> Map.get(:first_seq),
         head_seq: non_empty |> List.last(%{}) |> Map.get(:last_seq),
         head_hash: non_empty |> List.last(%{}) |> Map.get(:last_hash),
         hash_at_seq: Map.get(hashes, Keyword.get(opts, :hash_at_seq)),
         hashes_at_seq: hashes,
         verified_entries: Enum.flat_map(infos, & &1.verified_entries)
       }}
    end
  end

  @doc """
  The durable head checkpoint for `dir`: a sibling file, outside
  the audit directory (see the moduledoc). Derived, not
  configured, so boot, the log, and operator checks can never
  disagree about where it is, and the shipped `state/` backup
  carries it.
  """
  @spec checkpoint_path(Path.t()) :: Path.t()
  def checkpoint_path(dir) do
    case String.trim_trailing(dir, "/") do
      "" -> "/audit.head-checkpoint.json"
      trimmed -> trimmed <> ".head-checkpoint.json"
    end
  end

  @doc """
  Verify the chain and its head checkpoint together: the one
  comparison behind the production boot gate and operator
  `verify-chain`/`verify`. Options are `verify_dir/2`'s.

  The checkpoint is read *before* the chain, so a running daemon
  appending between the two reads can only leave the audit ahead
  of the checkpoint (a verified prefix, recoverable), never a
  false mismatch. Returns `{:ok, info}` with `:checkpoint_state`
  of `:none` (fresh: no entries, no checkpoint), `:current`, or
  `:behind` (audit ahead; boot advances the checkpoint), or
  `{:error, detail}` naming a reason and sequence only — never
  audit content or hashes. This function never writes.
  """
  @spec verify_with_checkpoint(Path.t(), keyword()) :: {:ok, map()} | {:error, map()}
  def verify_with_checkpoint(dir, opts \\ []), do: verify_checkpoint_and(dir, opts, nil, :prefix)

  @doc """
  Like `verify_with_checkpoint/2`, but also returns the
  entries **as produced by the verification pass itself**
  (`{:ok, info, entries}`): every returned entry was
  decoded and hash-verified in that same pass, so a
  caller scanning them (the merge-exception claim scan)
  scans the verified chain — never a separate lossy
  re-read that a mid-read file substitution could slip
  past (Leg AK hardening of the Leg AJ round-3 raw-model
  residual). The entries are exactly the verified
  prefix the checkpoint comparison accepted: count,
  contiguity, and head hash are the verification's own.
  """
  @spec verify_with_checkpoint_entries(Path.t(), keyword()) ::
          {:ok, map(), [map()]} | {:error, map()}
  def verify_with_checkpoint_entries(dir, opts \\ []) do
    case verify_checkpoint_and(dir, opts, nil, :prefix) do
      {:ok, info} ->
        case Map.fetch(info, :verified_entries) do
          {:ok, entries} -> {:ok, info, entries}
          :error -> {:error, %{reason: :verified_entries_missing}}
        end

      {:error, detail} ->
        {:error, detail}
    end
  end

  @anchor_pattern ~r/\Avaos-fleet-audit-anchor:v1:([1-9][0-9]*):([0-9a-f]{64})\z/

  @doc """
  Parse one off-host anchor line exactly as `anchor` prints it:
  `vaos-fleet-audit-anchor:v1:<seq>:<64 lowercase hex>`. No
  whitespace, leading zeros, zero/negative/non-integer sequence,
  short/long/uppercase hash, other version, or extra junk is
  accepted; anything else is `:malformed_anchor`, and the input
  is never echoed back.
  """
  @spec parse_anchor(term()) :: {:ok, map()} | {:error, map()}
  def parse_anchor(text) when is_binary(text) do
    case Regex.run(@anchor_pattern, text) do
      [_whole, seq, hash] -> {:ok, %{seq: String.to_integer(seq), hash: hash}}
      _other -> {:error, %{file: nil, seq: nil, reason: :malformed_anchor}}
    end
  end

  def parse_anchor(_other), do: {:error, %{file: nil, seq: nil, reason: :malformed_anchor}}

  @doc """
  The current off-host anchor, only from a chain and checkpoint
  that verify together right now. An empty chain has nothing to
  anchor and refuses; a corrupt or mismatched one refuses with
  the ordinary reason. Reads only: nothing is written or sent,
  and a checkpoint behind the verified head is left for boot to
  advance. The anchor is the verified head, so it is
  deterministic for a given chain state and carries no host,
  path, timestamp, audit content, or secret.
  """
  @spec current_anchor(Path.t()) :: {:ok, map()} | {:error, map()}
  def current_anchor(dir) do
    case verify_with_checkpoint(dir) do
      {:ok, %{entries: 0}} ->
        {:error, %{file: nil, seq: nil, reason: :nothing_to_anchor}}

      {:ok, info} ->
        {:ok,
         Map.merge(info, %{
           anchor: "vaos-fleet-audit-anchor:v1:#{info.head_seq}:#{info.head_hash}",
           anchor_seq: info.head_seq
         })}

      {:error, detail} ->
        {:error, detail}
    end
  end

  @doc """
  Full chain-plus-checkpoint verification, plus an operator-held
  anchor as an additional, never substitute, requirement.

  `:prefix` (the default) requires the verified hash at the
  anchored sequence to match; the chain may since have grown.
  `:exact` also requires the anchor to still be the head, for a
  restore or a daemon-down check where growth itself should
  fail. A chain ending before the anchor, a different hash at
  its sequence, and every ordinary defect (deleted chain start
  included) fail closed. Details name reason and sequence only.
  This function never writes.
  """
  @spec verify_with_anchor(Path.t(), String.t(), :prefix | :exact) ::
          {:ok, map()} | {:error, map()}
  def verify_with_anchor(dir, text, mode \\ :prefix)

  def verify_with_anchor(dir, text, mode) when mode in [:prefix, :exact] do
    case parse_anchor(text) do
      {:ok, anchor} -> verify_checkpoint_and(dir, [], anchor, mode)
      {:error, detail} -> {:error, detail}
    end
  end

  def verify_with_anchor(_dir, _text, _mode),
    do: {:error, %{file: nil, seq: nil, reason: :malformed_anchor}}

  defp verify_checkpoint_and(dir, opts, anchor, mode) do
    case read_checkpoint(dir) do
      {:error, detail} ->
        {:error, detail}

      checkpoint ->
        wanted = if match?({:ok, _}, checkpoint), do: elem(checkpoint, 1).seq

        opts =
          opts
          |> Keyword.put(:hash_at_seq, wanted)
          |> Keyword.put(:hash_at_seqs, if(anchor, do: [anchor.seq], else: []))

        with {:ok, info} <- verify_dir(dir, opts),
             {:ok, info} <- compare_checkpoint(dir, checkpoint, info) do
          compare_anchor(info, anchor, mode)
        end
    end
  end

  defp compare_anchor(info, nil, _mode), do: {:ok, info}

  defp compare_anchor(info, anchor, mode) do
    cond do
      info.entries == 0 or anchor.seq > info.head_seq ->
        {:error, %{file: nil, seq: anchor.seq, reason: :audit_behind_anchor}}

      Map.get(info.hashes_at_seq, anchor.seq) != anchor.hash ->
        {:error, %{file: nil, seq: anchor.seq, reason: :anchor_mismatch}}

      mode == :exact and info.head_seq != anchor.seq ->
        {:error, %{file: nil, seq: info.head_seq, reason: :audit_ahead_of_anchor}}

      true ->
        state = if info.head_seq == anchor.seq, do: :current, else: :prefix

        {:ok, Map.merge(info, %{anchor_state: state, anchor_seq: anchor.seq, anchor_mode: mode})}
    end
  end

  defp compare_checkpoint(dir, checkpoint, info) do
    file = checkpoint_path(dir)

    cond do
      info.entries == 0 and checkpoint == :missing ->
        {:ok, Map.merge(info, %{checkpoint_state: :none, checkpoint_seq: nil})}

      info.entries == 0 ->
        {:error, %{file: file, seq: elem(checkpoint, 1).seq, reason: :audit_behind_checkpoint}}

      info.first_seq != 1 ->
        # A cleanly deleted start of chain: the remaining entries
        # verify, and the head can even match the checkpoint.
        {:error, %{file: file, seq: info.first_seq, reason: :chain_start_missing}}

      checkpoint == :missing ->
        {:error, %{file: file, seq: info.head_seq, reason: :checkpoint_missing}}

      true ->
        {:ok, cp} = checkpoint

        cond do
          cp.seq > info.head_seq ->
            {:error, %{file: file, seq: cp.seq, reason: :audit_behind_checkpoint}}

          info.hash_at_seq != cp.hash ->
            {:error, %{file: file, seq: cp.seq, reason: :checkpoint_mismatch}}

          true ->
            state = if cp.seq == info.head_seq, do: :current, else: :behind
            {:ok, Map.merge(info, %{checkpoint_state: state, checkpoint_seq: cp.seq})}
        end
    end
  end

  @doc """
  Adopt an existing chain that has no checkpoint: the one-time
  upgrade path for a pre-checkpoint instance (and the
  first-append power-loss case), run daemon-down through
  `bin/fleet-control adopt-audit-checkpoint`. The whole chain is
  verified first, with the boot gate's single unanchored-newest
  exemption; a checkpoint that already exists, corrupt or not,
  refuses — this is never a way past a mismatch.
  """
  @spec adopt_checkpoint(Path.t()) :: {:ok, map()} | {:error, map()}
  def adopt_checkpoint(dir) do
    case read_checkpoint(dir) do
      :missing ->
        case verify_dir(dir, allow_unanchored_newest: true) do
          {:ok, %{entries: 0}} ->
            {:error, %{file: checkpoint_path(dir), seq: nil, reason: :nothing_to_adopt}}

          {:ok, %{first_seq: first} = info} when first != 1 ->
            {:error,
             %{file: checkpoint_path(dir), seq: info.first_seq, reason: :chain_start_missing}}

          {:ok, info} ->
            write_head_checkpoint!(dir, info.head_seq, info.head_hash)
            {:ok, Map.merge(info, %{checkpoint_state: :current, checkpoint_seq: info.head_seq})}

          {:error, detail} ->
            {:error, detail}
        end

      {:ok, cp} ->
        {:error, %{file: checkpoint_path(dir), seq: cp.seq, reason: :checkpoint_present}}

      {:error, detail} ->
        {:error, detail}
    end
  end

  defp read_checkpoint(dir) do
    path = checkpoint_path(dir)

    case File.lstat(path) do
      {:error, :enoent} ->
        :missing

      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        cond do
          (mode &&& 0o022) != 0 ->
            {:error, %{file: path, seq: nil, reason: :checkpoint_writable}}

          true ->
            case File.read(path) do
              {:ok, content} ->
                parse_checkpoint(path, content)

              {:error, _reason} ->
                {:error, %{file: path, seq: nil, reason: :checkpoint_unreadable}}
            end
        end

      {:ok, _stat} ->
        {:error, %{file: path, seq: nil, reason: :checkpoint_not_regular}}

      {:error, _reason} ->
        {:error, %{file: path, seq: nil, reason: :checkpoint_unreadable}}
    end
  end

  defp parse_checkpoint(path, content) do
    case Jason.decode(content) do
      {:ok, %{"version" => 1, "seq" => seq, "head_hash" => hash} = decoded}
      when is_integer(seq) and seq > 0 and is_binary(hash) and map_size(decoded) == 3 ->
        if Regex.match?(~r/\A[0-9a-f]{64}\z/, hash) do
          {:ok, %{seq: seq, hash: hash}}
        else
          {:error, %{file: path, seq: nil, reason: :checkpoint_corrupt}}
        end

      _other ->
        {:error, %{file: path, seq: nil, reason: :checkpoint_corrupt}}
    end
  end

  @doc """
  Atomically replace the head checkpoint: a uniquely named temp
  file beside it (0600 before any byte is written), fsynced, then
  renamed over the checkpoint, so a crash leaves the old
  checkpoint or the new one, never a torn one; a leftover temp
  file is ignored by every reader. Raises plainly on failure —
  an append whose checkpoint cannot land must not pretend it did.
  """
  @spec write_head_checkpoint!(Path.t(), pos_integer(), String.t()) :: :ok
  def write_head_checkpoint!(dir, seq, hash) do
    path = checkpoint_path(dir)

    tmp =
      path <>
        ".tmp.#{System.pid()}.#{:erlang.unique_integer([:positive, :monotonic])}"

    body = Jason.encode!(%{"version" => 1, "seq" => seq, "head_hash" => hash}) <> "\n"

    try do
      {:ok, io} = File.open(tmp, [:write, :exclusive, :raw])
      :ok = File.chmod(tmp, 0o600)
      :ok = :file.write(io, body)
      :ok = :file.sync(io)
      :ok = File.close(io)
      :ok = File.rename(tmp, path)
      :ok
    rescue
      _error ->
        File.rm(tmp)

        raise "audit head checkpoint could not be written beside the audit " <>
                "directory; check that directory's ownership, permissions, and disk"
    end
  end

  @doc """
  The file name for a day's audit file.
  """
  @spec file_name(Date.t()) :: String.t()
  def file_name(date), do: "audit-#{Date.to_string(date)}.jsonl"

  # A directory this code creates ends exactly 0700: mkdir
  # under a setgid parent inherits setgid (2700 even under
  # umask 077, measured 2026-12-11), and File.chmod/2 is the
  # chmod(2) syscall, so it clears the special bits. A
  # directory that already exists is the operator's -- the
  # installer sets kit state directories 0700, and a
  # deliberately arranged existing directory is not
  # re-moded or refused here.
  defp ensure_dir!(dir) do
    existed? = match?({:ok, _stat}, File.stat(dir))
    File.mkdir_p!(dir)
    unless existed?, do: File.chmod!(dir, 0o700)
  end

  # ========== GENSERVER CALLBACKS ==========

  @impl true
  def init(opts) do
    dir =
      Keyword.get(opts, :dir) ||
        Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")

    clock = Keyword.get(opts, :clock, &DateTime.utc_now/0)

    ensure_dir!(dir)

    state = %{
      dir: dir,
      clock: clock,
      # Date of the day currently being appended to (nil until the
      # first entry or a recovered file establishes it)
      date: nil,
      seq: 0,
      prev_hash: @genesis_hash,
      # Hashes of the current day's non-anchor entries, newest
      # first (reversed once at close; appending to the tail made
      # a busy day quadratic, measured 2026-12-11), for the
      # anchor's Merkle root
      day_hashes_rev: [],
      # Cached hot replays (replay_cached/3): key to {cursor,
      # derived value}, this incarnation only — a restart
      # drops them and the next replay of each is full
      replays: %{},
      corrupt: nil,
      incident_path: nil,
      file_sizes: %{}
    }

    {:ok, recover_state(state)}
  end

  @impl true
  def handle_cast({:record, type, payload}, state) do
    case append_entry(state, type, payload) do
      {:ok, state} -> {:noreply, state}
      {:error, _reason, state} -> {:noreply, state}
    end
  end

  # A cached replay lands only over what its caller started
  # from: a concurrent caller's store, or a restart's empty
  # cache, is never overwritten by a value folded from older
  # state. A cast, so storing never waits behind appends; the
  # caller's next barrier is ordered after it.
  def handle_cast({:store_replay, key, started_from, cursor, value}, state) do
    current =
      case Map.get(state.replays, key) do
        {cursor, _value} -> cursor
        nil -> nil
      end

    if current == started_from and cursor.dir == state.dir do
      {:noreply, put_in(state.replays[key], {cursor, value})}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_call({:record_sync, type, payload}, _from, state) do
    case append_entry(state, type, payload) do
      {:ok, state} -> {:reply, {:ok, state.seq}, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:dir, _from, state), do: {:reply, state.dir, state}
  def handle_call(:corrupt_detail, _from, state), do: {:reply, state.corrupt, state}

  def handle_call({:mark_corrupt, _detail}, _from, %{corrupt: corrupt} = state)
      when not is_nil(corrupt) do
    {:reply, :already, state}
  end

  def handle_call({:mark_corrupt, detail}, _from, state) do
    {state, incident} = latch_corrupt(state, detail)
    {:reply, {:ok, incident}, state}
  end

  # The whole-chain read barrier (see the moduledoc): names,
  # sizes, and this process's head, in mailbox order. Listing
  # and statting the audit directory is the only read work
  # left in this process.
  def handle_call(:read_snapshot, _from, state) do
    {:reply, snapshot(state), state}
  end

  # The barrier and one cached replay together, so the value
  # a caller extends is the one the barrier judges.
  def handle_call({:replay_snapshot, key}, _from, state) do
    {:reply, {snapshot(state), Map.get(state.replays, key)}, state}
  end

  defp snapshot(state) do
    files =
      Enum.map(audit_files(state.dir), fn name ->
        sized =
          case File.stat(Path.join(state.dir, name)) do
            {:ok, %File.Stat{size: size}} -> {:ok, size}
            {:error, reason} -> {:error, reason}
          end

        {name, sized}
      end)

    %{
      dir: state.dir,
      files: files,
      today: Date.utc_today(),
      head_seq: state.seq,
      head_hash: state.prev_hash
    }
  end

  def handle_call(:head, _from, state) do
    reply = if state.seq == 0, do: nil, else: {state.seq, state.prev_hash}
    {:reply, reply, state}
  end

  # ========== APPEND / ROTATION ==========

  # Runtime-corruption guard (UNI-ro5k): a latched corrupt
  # state refuses every append; before each append the
  # on-disk tail must still be exactly this process's head
  # (file sizes for every audit file, last entry seq/hash,
  # head checkpoint seq/hash). Truncation, a forged append,
  # or checkpoint tamper at runtime therefore latches
  # corrupt + incident + refusal at the next append instead
  # of silently extending a broken chain. Same-size edits
  # to earlier lines are caught by the fleet pass's full
  # verification (and verify-chain), which latches through
  # mark_corrupt/1.
  defp append_entry(%{corrupt: corrupt} = state, _type, _payload)
       when not is_nil(corrupt) do
    {:error, :audit_corrupt, state}
  end

  defp append_entry(state, type, payload) do
    case check_disk_tail(state) do
      :ok ->
        now = state.clock.()
        today = DateTime.to_date(now)
        state = maybe_rotate(state, today)
        entry = build_entry(state, now, to_string(type), json_safe(payload))
        bytes = write_line(state.dir, file_name(state.date), entry)

        {:ok,
         %{
           state
           | seq: entry["seq"],
             prev_hash: entry["hash"],
             day_hashes_rev: [entry["hash"] | state.day_hashes_rev],
             file_sizes:
               Map.update(state.file_sizes, file_name(state.date), bytes, &(&1 + bytes))
         }}

      {:error, detail} ->
        {state, _incident} = latch_corrupt(state, detail)
        {:error, :audit_corrupt, state}
    end
  end

  defp latch_corrupt(state, detail) do
    incident = write_incident_record(state.dir, detail, false)

    Logger.error(
      "audit chain corruption detected at runtime " <>
        "(reason=#{inspect(detail[:reason])} seq=#{inspect(detail[:seq])}); " <>
        "appends refused until operator restore + restart" <>
        if(incident, do: "; incident record #{Path.basename(incident)}", else: "")
    )

    {%{state | corrupt: detail, incident_path: incident}, incident}
  end

  defp check_disk_tail(state) do
    with :ok <- check_file_sizes(state),
         :ok <- check_last_entry(state),
         :ok <- check_checkpoint(state) do
      :ok
    end
  end

  defp check_file_sizes(state) do
    on_disk =
      Map.new(audit_files(state.dir), fn name ->
        case File.stat(Path.join(state.dir, name)) do
          {:ok, %File.Stat{size: size}} -> {name, size}
          {:error, _reason} -> {name, :unreadable}
        end
      end)

    on_disk = Map.reject(on_disk, fn {_name, size} -> size == 0 end)
    expected = Map.reject(state.file_sizes, fn {_name, size} -> size == 0 end)

    if on_disk == expected do
      :ok
    else
      {:error, %{reason: :audit_files_changed_at_runtime, seq: state.seq, file: nil}}
    end
  end

  defp check_last_entry(%{seq: 0}), do: :ok

  defp check_last_entry(state) do
    # Newest non-empty audit file: after a boot anchor the
    # head lives in yesterday's file while state.date is
    # already today.
    name =
      state.file_sizes
      |> Enum.reject(fn {_name, size} -> size == 0 end)
      |> Enum.map(fn {name, _size} -> name end)
      |> Enum.sort()
      |> List.last()

    path = Path.join(state.dir, name || file_name(state.date))

    case read_last_line(path) do
      {:ok, line} ->
        case Jason.decode(line) do
          {:ok, %{"seq" => seq, "hash" => hash}}
          when seq == state.seq and hash == state.prev_hash ->
            :ok

          _other ->
            {:error, %{reason: :audit_tail_mismatch, seq: state.seq, file: path}}
        end

      :error ->
        {:error, %{reason: :audit_tail_unreadable, seq: state.seq, file: path}}
    end
  end

  defp read_last_line(path) do
    with {:ok, %File.Stat{size: size}} when size > 0 <- File.stat(path),
         {:ok, io} <- File.open(path, [:read, :raw, :binary]) do
      chunk = min(size, 262_144)
      result = :file.pread(io, size - chunk, chunk)
      File.close(io)

      case result do
        {:ok, content} ->
          lines = String.split(content, "\n", trim: true)

          cond do
            lines == [] -> :error
            chunk == size -> {:ok, List.last(lines)}
            length(lines) >= 2 -> {:ok, List.last(lines)}
            true -> read_last_line_full(path)
          end

        _other ->
          :error
      end
    else
      _other -> :error
    end
  end

  defp read_last_line_full(path) do
    case File.read(path) do
      {:ok, content} ->
        case String.split(content, "\n", trim: true) do
          [] -> :error
          lines -> {:ok, List.last(lines)}
        end

      _other ->
        :error
    end
  end

  defp check_checkpoint(%{seq: 0} = state) do
    if File.exists?(checkpoint_path(state.dir)) do
      {:error, %{reason: :checkpoint_without_chain, seq: 0, file: checkpoint_path(state.dir)}}
    else
      :ok
    end
  end

  defp check_checkpoint(state) do
    path = checkpoint_path(state.dir)

    with {:ok, body} <- File.read(path),
         {:ok, %{"seq" => seq, "head_hash" => hash}} <- Jason.decode(body),
         true <- seq == state.seq and hash == state.prev_hash do
      :ok
    else
      _other ->
        {:error, %{reason: :checkpoint_mismatch_at_runtime, seq: state.seq, file: path}}
    end
  end

  # On the first append, adopt today. When the day has advanced,
  # close the previous day with its anchor before opening the new
  # day. A clock moving backwards keeps appending to the open day.
  defp maybe_rotate(%{date: nil} = state, today), do: %{state | date: today}

  defp maybe_rotate(state, today) do
    if Date.compare(today, state.date) == :gt do
      state = close_day(state)
      %{state | date: today, day_hashes_rev: []}
    else
      state
    end
  end

  # Appends the daily anchor for the state's current day and returns
  # state advanced past it. The anchor chains like any entry but is
  # not part of its own Merkle root.
  defp close_day(state) do
    if state.day_hashes_rev == [] do
      state
    else
      now = state.clock.()

      hashes = Enum.reverse(state.day_hashes_rev)

      payload = %{
        "date" => Date.to_string(state.date),
        "entries" => length(hashes),
        "merkle_root" => merkle_root(hashes)
      }

      entry = build_entry(state, now, @anchor_type, payload)
      bytes = write_line(state.dir, file_name(state.date), entry)

      %{
        state
        | seq: entry["seq"],
          prev_hash: entry["hash"],
          file_sizes:
            Map.update(state.file_sizes, file_name(state.date), bytes, &(&1 + bytes))
      }
    end
  end

  defp build_entry(state, now, type, payload) do
    seq = state.seq + 1
    ts = DateTime.to_iso8601(now)
    hash = entry_hash(seq, ts, type, payload, state.prev_hash)

    %{
      "seq" => seq,
      "ts" => ts,
      "type" => type,
      "payload" => payload,
      "prev_hash" => state.prev_hash,
      "hash" => hash
    }
  end

  # Audit line first, fsynced, then the head checkpoint: a crash
  # between them leaves the audit ahead of a checkpoint that is
  # still a verified prefix, which boot recovers. The reverse
  # order could checkpoint an entry the disk never kept.
  defp write_line(dir, name, entry) do
    line = Jason.encode!(entry) <> "\n"
    {:ok, io} = File.open(Path.join(dir, name), [:append, :raw])
    :ok = :file.write(io, line)
    :ok = :file.sync(io)
    :ok = File.close(io)
    write_head_checkpoint!(dir, entry["seq"], entry["hash"])
    byte_size(line)
  end

  # ========== RECOVERY ==========

  # Rebuilds chain state from the newest non-empty file on disk.
  # If that file belongs to a past day and has no anchor yet (the
  # process was down across midnight), the day is closed first, so
  # the invariant "past days end with an anchor" holds from boot.
  #
  # Two shapes a drill measured corrupting the chain before
  # 2026-12-11, both fixed here. An empty newest file is skipped,
  # not treated as a fresh log: a disk-full first append of a new
  # day creates exactly that empty file, and recovering sequence 0
  # from it made the next append restart at seq 1 and overwrite
  # the head checkpoint over valid history. And the carried hashes are
  # only the entries after the file's last anchor, matching what
  # verification expects the next anchor to cover: carrying every
  # non-anchor hash made a reboot after a boot-anchored day write
  # a second, mismatched anchor on its first append.
  defp recover_state(state) do
    state = %{
      state
      | file_sizes:
          Map.new(audit_files(state.dir), fn name ->
            case File.stat(Path.join(state.dir, name)) do
              {:ok, %File.Stat{size: size}} -> {name, size}
              {:error, _reason} -> {name, 0}
            end
          end)
    }

    today = DateTime.to_date(state.clock.())

    newest =
      state.dir
      |> audit_files()
      |> Enum.reverse()
      |> Enum.find_value(fn name ->
        case read_entries(Path.join(state.dir, name)) do
          [] -> nil
          entries -> {name, entries}
        end
      end)

    case newest do
      nil ->
        state

      {name, entries} ->
        last = List.last(entries)
        file_date = file_date(name)

        recovered = %{
          state
          | date: file_date,
            seq: last["seq"],
            prev_hash: last["hash"],
            day_hashes_rev:
              entries
              |> Enum.reverse()
              |> Enum.take_while(&(&1["type"] != @anchor_type))
              |> Enum.map(& &1["hash"])
        }

        cond do
          file_date == today ->
            recovered

          Date.compare(file_date, today) == :lt and last["type"] != @anchor_type ->
            recovered = close_day(recovered)
            %{recovered | date: today, day_hashes_rev: []}

          true ->
            recovered
        end
    end
  end

  # ========== FILE READING / VERIFICATION HELPERS ==========

  defp audit_files(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(&Regex.match?(~r/\Aaudit-\d{4}-\d{2}-\d{2}\.jsonl\z/, &1))
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  defp file_date("audit-" <> rest) do
    rest |> String.trim_trailing(".jsonl") |> Date.from_iso8601!()
  end

  defp read_entries(path), do: entries_from(fn -> File.read(path) end)

  defp entries_from(read) do
    case read.() do
      {:ok, content} ->
        content
        |> String.split("\n", trim: true)
        |> Enum.map(fn line ->
          case Jason.decode(line) do
            {:ok, entry} -> entry
            {:error, _} -> nil
          end
        end)
        |> Enum.reject(&is_nil/1)

      {:error, _} ->
        []
    end
  end

  # The one timestamp parse the range reads and the cursor
  # folds share, so an incremental window admits exactly the
  # entries `entries_between/2` would: a missing or unparseable
  # `ts` is in no range, bounded or not.
  @doc false
  def entry_timestamp(entry) do
    with ts when is_binary(ts) <- entry["ts"],
         {:ok, parsed, _offset} <- DateTime.from_iso8601(ts) do
      parsed
    else
      _other -> nil
    end
  end

  defp entry_in_range?(entry, from, to) do
    case entry_timestamp(entry) do
      nil ->
        false

      ts ->
        (is_nil(from) or DateTime.compare(ts, from) != :lt) and
          (is_nil(to) or DateTime.compare(ts, to) != :gt)
    end
  end

  defp verify_all_files(source, wanted_seqs) do
    source
    |> Enum.reduce_while({:ok, []}, fn file, {:ok, infos} ->
      case verify_file(file.path, wanted_seqs, file.read) do
        {:ok, info} -> {:cont, {:ok, [info | infos]}}
        {:error, detail} -> {:halt, {:error, detail}}
      end
    end)
    |> case do
      {:ok, infos} -> {:ok, Enum.reverse(infos)}
      {:error, detail} -> {:error, detail}
    end
  end

  # Cross-file linkage is judged on the FIRST PASS's
  # own verified entries (Opus 5.5 seat finding 3,
  # Leg AO): the next file's first entry is the one
  # verify_file/3 already decoded and hash-verified in
  # this pass. The earlier form re-read the next file
  # through a second, unverified read — a swap between
  # the two reads put the linkage check on data the
  # verifier never saw.
  defp check_cross_file_chain(infos) do
    infos
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.reduce_while(:ok, fn [prev, next], :ok ->
      cond do
        not is_nil(next.first_seq) and not is_nil(prev.last_seq) and
            next.first_seq != prev.last_seq + 1 ->
          {:halt,
           {:error,
            %{
              file: next.file,
              seq: next.first_seq,
              reason: :seq_gap_across_files,
              detail: %{expected_seq: prev.last_seq + 1}
            }}}

        true ->
          case next.verified_entries do
            [%{"prev_hash" => prev_hash} | _] ->
              if prev_hash == prev.last_hash or is_nil(prev.last_hash) do
                {:cont, :ok}
              else
                {:halt,
                 {:error,
                  %{
                    file: next.file,
                    seq: next.first_seq,
                    reason: :prev_hash_mismatch_across_files,
                    detail: %{expected_prev_hash: prev.last_hash}
                  }}}
              end

            _empty ->
              {:cont, :ok}
          end
      end
    end)
  end

  # The past-day anchor rule likewise reads only the
  # first pass's verified entries (same finding): the
  # day's last entry is the verified one, never a
  # re-read.
  defp check_past_days_anchored(dir, source, infos, today, opts) do
    newest = source |> List.last(%{}) |> Map.get(:name)
    allow_unanchored_newest? = Keyword.get(opts, :allow_unanchored_newest, false)

    source
    |> Enum.zip(infos)
    |> Enum.filter(fn {file, _info} -> Date.compare(file_date(file.name), today) == :lt end)
    |> Enum.reduce_while(:ok, fn {%{name: name}, info}, :ok ->
      entries = info.verified_entries

      case List.last(entries) do
        %{"type" => @anchor_type} ->
          {:cont, :ok}

        # Boot gate only (see verify_dir/2): the newest non-empty
        # past-day file is the one recover_state/1 anchors on boot.
        entry when allow_unanchored_newest? and name == newest and not is_nil(entry) ->
          {:cont, :ok}

        _other ->
          {:halt,
           {:error,
            %{
              file: Path.join(dir, name),
              seq: nil,
              reason: :missing_daily_anchor,
              detail: %{date: file_date(name)}
            }}}
      end
    end)
  end

  defp verify_lines(lines, wanted_seqs) do
    initial = %{
      count: 0,
      anchors: 0,
      first_seq: nil,
      last_seq: nil,
      last_hash: nil,
      # Hashes since the last anchor, newest first (reversed
      # once at the anchor; the anchor's root covers the whole
      # file in practice: one anchor, at the end)
      root_hashes_rev: [],
      wanted_seqs: wanted_seqs,
      wanted_hashes: %{},
      # Entries exactly as decoded and hash-verified by
      # this pass, newest first. Verification-produced
      # entries let a caller scan the chain the verifier
      # itself saw, instead of re-reading the files with
      # a separate lossy read (the merge-exception
      # binding read; Leg AK hardening).
      entries_rev: []
    }

    Enum.reduce_while(lines, {:ok, initial}, fn line, {:ok, acc} ->
      case verify_line(line, acc) do
        {:ok, acc} -> {:cont, {:ok, acc}}
        {:error, detail} -> {:halt, {:error, detail}}
      end
    end)
  end

  defp verify_line(line, acc) do
    case Jason.decode(line) do
      {:error, _} ->
        {:error, %{seq: nil, reason: :invalid_json, detail: %{line: line}}}

      {:ok,
       %{
         "seq" => seq,
         "ts" => ts,
         "type" => type,
         "payload" => payload,
         "prev_hash" => prev_hash,
         "hash" => hash
       } = entry}
      when is_integer(seq) and seq > 0 and is_binary(ts) and is_binary(type) and
             is_map(payload) and is_binary(prev_hash) and is_binary(hash) ->
        cond do
          not is_nil(acc.last_seq) and seq != acc.last_seq + 1 ->
            {:error, %{seq: seq, reason: :seq_gap, detail: %{expected_seq: acc.last_seq + 1}}}

          not is_nil(acc.last_hash) and entry["prev_hash"] != acc.last_hash ->
            {:error,
             %{
               seq: seq,
               reason: :prev_hash_mismatch,
               detail: %{expected_prev_hash: acc.last_hash}
             }}

          entry["hash"] !=
              entry_hash(seq, entry["ts"], entry["type"], entry["payload"], entry["prev_hash"]) ->
            {:error, %{seq: seq, reason: :hash_mismatch, detail: %{}}}

          entry["type"] == @anchor_type ->
            verify_anchor(entry, acc)

          true ->
            {:ok,
             %{
               acc
               | count: acc.count + 1,
                 first_seq: acc.first_seq || seq,
                 last_seq: seq,
                 last_hash: entry["hash"],
                 wanted_hashes: wanted(acc, seq, entry["hash"]),
                 root_hashes_rev: [entry["hash"] | acc.root_hashes_rev],
                 entries_rev: [entry | acc.entries_rev]
             }}
        end

      # Valid JSON that is not a well-formed entry (a bare value,
      # missing or mistyped fields): a plain defect, never a crash
      # and never the raw line.
      {:ok, other} ->
        {:error, %{seq: safe_seq(other), reason: :invalid_entry, detail: %{}}}
    end
  end

  defp wanted(acc, seq, hash) do
    if seq in acc.wanted_seqs, do: Map.put(acc.wanted_hashes, seq, hash), else: acc.wanted_hashes
  end

  defp safe_seq(%{"seq" => seq}) when is_integer(seq), do: seq
  defp safe_seq(_other), do: nil

  defp verify_anchor(entry, acc) do
    payload = entry["payload"]
    expected_root = acc.root_hashes_rev |> Enum.reverse() |> merkle_root()

    cond do
      payload["merkle_root"] != expected_root ->
        {:error,
         %{
           seq: entry["seq"],
           reason: :anchor_root_mismatch,
           detail: %{expected_root: expected_root}
         }}

      payload["entries"] != length(acc.root_hashes_rev) ->
        {:error,
         %{
           seq: entry["seq"],
           reason: :anchor_count_mismatch,
           detail: %{expected_entries: length(acc.root_hashes_rev)}
         }}

      true ->
        {:ok,
         %{
           acc
           | count: acc.count + 1,
             anchors: acc.anchors + 1,
             first_seq: acc.first_seq || entry["seq"],
             last_seq: entry["seq"],
             last_hash: entry["hash"],
             wanted_hashes: wanted(acc, entry["seq"], entry["hash"]),
             root_hashes_rev: [],
             entries_rev: [entry | acc.entries_rev]
         }}
    end
  end

  # ========== PAYLOAD SANITIZATION ==========

  # Converts a writer's payload to JSON-safe data deterministically:
  # map keys become strings, atoms become strings (nil/booleans are
  # preserved), tuples become lists, and opaque terms (pids, refs)
  # become their inspect strings. The hash is computed over this
  # form, and JSON decoding a stored line reproduces it exactly.
  #
  # Struct clauses come first (mop-up M4): every struct is a map, so
  # without them a struct value enters the map clause and raises
  # (structs do not implement Enumerable) inside this process.
  # Temporal and Decimal values take the same string forms Jason
  # emits, so the sanitized form is decode-stable; any other struct
  # becomes its inspect string, like other opaque terms. This covers
  # struct VALUES; a struct in map-key position still flows into
  # to_string(key) in the map clause (design §3, advisory A2).
  defp json_safe(%DateTime{} = term), do: DateTime.to_iso8601(term)
  defp json_safe(%Date{} = term), do: Date.to_iso8601(term)
  defp json_safe(%Time{} = term), do: Time.to_iso8601(term)
  defp json_safe(%NaiveDateTime{} = term), do: NaiveDateTime.to_iso8601(term)
  defp json_safe(%Decimal{} = term), do: Decimal.to_string(term)
  defp json_safe(%_struct{} = term), do: inspect(term)

  defp json_safe(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {to_string(key), json_safe(value)} end)
  end

  defp json_safe(term) when is_list(term), do: Enum.map(term, &json_safe/1)
  defp json_safe(term) when is_tuple(term), do: term |> Tuple.to_list() |> json_safe()

  defp json_safe(term) when is_atom(term) and term not in [nil, true, false],
    do: Atom.to_string(term)

  defp json_safe(term)
       when is_pid(term) or is_reference(term) or is_function(term) or is_port(term),
       do: inspect(term)

  defp json_safe(term), do: term
end
