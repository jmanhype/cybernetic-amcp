defmodule Cybernetic.Audit.KeyringStore do
  @moduledoc """
  Host keyring store for audit-anchor HMAC keys (UNI-wgkq).

  `Cybernetic.Audit.AnchorHmac` is pure: it never loads or
  stores key material, and its revocation guarantee holds only
  within one keyring value — a caller handed a stale
  pre-revocation keyring would verify again. This module is
  the host persistence leg that closes that gap as far as one
  host can: a mode-0600 JSON file the operator provisions,
  plus a monotonic epoch floor persisted beside it, so a
  rolled-back (older-epoch) keyring file is refused instead
  of silently restoring a revoked key.

  ## File format (operator-provisioned; nothing here generates keys)

      {
        "version": 1,
        "epoch": 1,
        "keys": [
          {"key_id": "anchor-2026-12", "key_hex": "<64+ hex chars>",
           "status": "active"},
          {"key_id": "anchor-2026-11", "key_hex": "<64+ hex chars>",
           "status": "retired", "not_after": 1798761600}
        ]
      }

  `epoch` is a positive integer the operator raises on every
  keyring change (rotation, revocation, window change). Keys
  are hex so arbitrary key bytes survive JSON; at least
  32 bytes (64 hex chars), matching `AnchorHmac`. Unknown
  fields, unknown statuses, duplicate ids, more than one
  active key, and malformed windows all fail closed. A
  verify-only ring (no active key) is valid here; signing
  then refuses in `AnchorHmac`, as it should.

  ## Epoch floor (anti-rollback)

  On every successful load the store epoch is checked against
  a floor file (default: `<keyring>.epoch`, mode 0600) holding
  the highest epoch ever accepted on this host:

    * store epoch below the floor — refused (`:stale_epoch`);
      this is the rolled-back keyring case.
    * store epoch above the floor — accepted, and the floor
      advances (atomic rename of a 0600 temp file).
    * no floor file yet — refused (`:epoch_floor_absent`)
      unless the caller passes `init_epoch_floor: true`
      (explicit first provisioning; read/verify paths never
      create a floor, so redirecting the floor path cannot
      silently reset rollback protection).
    * floor file present but malformed, a symlink, or not
      mode 0600 — refused; a floor that cannot be trusted
      must not quietly reset to zero.

  Honest boundary: whoever can write both files can roll
  both back. The floor stops accidental restores, stale
  backups, and single-file tampering; keeping an epoch copy
  off-host (with the anchors) is the operator's leg, exactly
  like anchor custody itself. Check-and-advance is
  serialized across processes by an exclusive lock file
  (`<floor>.lock`, bounded wait, fail-closed on timeout; a
  crashed holder leaves the lock and loads refuse until the
  operator removes it). This is a CLI surface, not a daemon
  path — the fleet daemon never loads this store, so a
  compromised daemon holds no signing key.

  Errors are reason atoms only. Key bytes and file contents
  never appear in a return value or message.
  """

  import Bitwise

  alias Cybernetic.Audit.AnchorHmac

  @version 1
  @max_file_bytes 65_536
  @max_keys 64
  @max_epoch 9_007_199_254_740_991
  @statuses %{"active" => :active, "retired" => :retired, "revoked" => :revoked}
  @top_keys ~w(version epoch keys)
  @entry_required ~w(key_id key_hex status)
  @entry_optional ~w(not_before not_after)

  @type loaded :: %{epoch: pos_integer(), keyring: AnchorHmac.keyring()}

  @doc """
  Load and validate the keyring store at `path`, enforcing
  the epoch floor. Options: `:epoch_file` overrides the
  floor-file path (default `path <> ".epoch"`).

  Returns `{:ok, %{epoch, keyring}}` with key bytes decoded,
  or `{:error, reason}` — fail-closed on every defect:
  relative path, symlink, non-regular file, mode other than
  exactly 0600, oversized or malformed JSON, unknown fields,
  invalid entries (per `AnchorHmac.validate_keyring/1`), and
  a store epoch below the persisted floor.
  """
  @spec load(term(), keyword()) :: {:ok, loaded()} | {:error, atom()}
  def load(path, opts \\ []) do
    epoch_file = Keyword.get(opts, :epoch_file) || default_epoch_file(path)
    init? = Keyword.get(opts, :init_epoch_floor, false) == true

    with :ok <- validate_path(path),
         {:ok, raw} <- read_store_file(path, opts),
         {:ok, decoded} <- decode(raw),
         {:ok, epoch, keyring} <- validate_store(decoded),
         :ok <- check_and_advance_epoch(epoch_file, epoch, init?, opts) do
      {:ok, %{epoch: epoch, keyring: keyring}}
    end
  end

  defp default_epoch_file(path) when is_binary(path), do: path <> ".epoch"
  defp default_epoch_file(_path), do: nil

  defp validate_path(path) do
    if is_binary(path) and Path.type(path) == :absolute do
      :ok
    else
      {:error, :keyring_path_not_absolute}
    end
  end

  # Exactly 0600 (no setuid/setgid/sticky), regular file,
  # symlink refused. Bytes are read through the opened
  # descriptor and the descriptor's fstat must match the
  # lstat (device/inode/mode/owner), so a replacement race
  # between check and read is detected, not followed.
  # Reads are bounded at max+1 bytes regardless of stat size.
  defp read_store_file(path, opts) do
    read_bounded(path, @max_file_bytes, opts, %{
      mode: :keyring_mode_not_600,
      not_regular: :keyring_not_regular_file,
      too_large: :keyring_too_large,
      unreadable: :keyring_unreadable
    })
  end

  defp read_bounded(path, max_bytes, opts, errors) do
    with {:ok, lst} <- lstat_regular_600(path, errors) do
      # Test seam only (never set by CLI): deterministic
      # post-lstat replacement-race injection.
      if hook = Keyword.get(opts, :after_lstat_hook), do: hook.(path)
      bounded_open_read(path, lst, max_bytes, errors)
    end
  end

  defp lstat_regular_600(path, errors) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode} = stat} ->
        if (mode &&& 0o7777) != 0o600,
          do: {:error, errors.mode},
          else: {:ok, stat}

      {:ok, _stat} ->
        {:error, errors.not_regular}

      {:error, :enoent} ->
        {:error, Map.get(errors, :absent, errors.unreadable)}

      {:error, _reason} ->
        {:error, errors.unreadable}
    end
  end

  # Bounded open+read in a monitored helper: a FIFO swapped
  # in after lstat would block a plain open forever (Erlang
  # has no O_NONBLOCK here), so the whole descriptor leg
  # runs under a hard timeout; on expiry the helper is
  # killed and the load refuses. Descriptor fstat must match
  # the lstat before any bytes are trusted.
  defp bounded_open_read(path, lst, max_bytes, errors) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        send(parent, {:anchor_read, self(), open_read_fd(path, lst, max_bytes, errors)})
      end)

    receive do
      {:anchor_read, ^pid, result} ->
        Process.demonitor(ref, [:flush])
        result

      {:DOWN, ^ref, :process, ^pid, _reason} ->
        {:error, errors.unreadable}
    after
      2_000 ->
        Process.exit(pid, :kill)
        Process.demonitor(ref, [:flush])
        {:error, errors.unreadable}
    end
  end

  defp open_read_fd(path, lst, max_bytes, errors) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        result =
          with {:ok, info} <- :file.read_file_info(io),
               true <- fd_matches?(info, lst),
               {:ok, raw} <- read_exact_bounded(io, max_bytes + 1),
               true <- byte_size(raw) <= max_bytes do
            {:ok, raw}
          else
            {:error, :too_large} -> {:error, errors.too_large}
            _other -> {:error, errors.unreadable}
          end

        :file.close(io)
        result

      {:error, _reason} ->
        {:error, errors.unreadable}
    end
  end

  # file_info tuple: {:file_info, size, type, access, atime,
  # mtime, ctime, mode, links, major_device, minor_device,
  # inode, uid, gid}
  defp fd_matches?(
         {:file_info, _size, :regular, _access, _atime, _mtime, _ctime, mode, _links, major,
          minor, inode, uid, _gid},
         %File.Stat{} = lst
       ) do
    (mode &&& 0o7777) == 0o600 and inode == lst.inode and uid == lst.uid and
      major == lst.major_device and minor == lst.minor_device
  end

  defp fd_matches?(_info, _lst), do: false

  defp read_exact_bounded(io, limit), do: read_exact_bounded(io, limit, [])

  defp read_exact_bounded(_io, 0, _acc), do: {:error, :too_large}

  defp read_exact_bounded(io, remaining, acc) do
    case :file.read(io, remaining) do
      {:ok, chunk} ->
        read_exact_bounded(io, remaining - byte_size(chunk), [chunk | acc])

      :eof ->
        {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}

      {:error, _reason} ->
        {:error, :unreadable}
    end
  end

  # Ordered-object decode so duplicate JSON members are
  # seen and rejected instead of silently collapsed
  # (contradictory duplicate "status"/"epoch" must not pass).
  defp decode(raw) do
    with {:ok, %Jason.OrderedObject{} = ordered} <-
           Jason.decode(raw, objects: :ordered_objects),
         {:ok, decoded} <- unordered(ordered) do
      {:ok, decoded}
    else
      _other -> {:error, :keyring_malformed}
    end
  end

  defp unordered(%Jason.OrderedObject{values: pairs}) do
    keys = Enum.map(pairs, &elem(&1, 0))

    if length(keys) != length(Enum.uniq(keys)) do
      {:error, :duplicate_json_member}
    else
      Enum.reduce_while(pairs, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        case unordered(value) do
          {:ok, converted} -> {:cont, {:ok, Map.put(acc, key, converted)}}
          {:error, _reason} = err -> {:halt, err}
        end
      end)
    end
  end

  defp unordered(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn value, {:ok, acc} ->
      case unordered(value) do
        {:ok, converted} -> {:cont, {:ok, acc ++ [converted]}}
        {:error, _reason} = err -> {:halt, err}
      end
    end)
  end

  defp unordered(value), do: {:ok, value}

  defp validate_store(decoded) do
    cond do
      Map.keys(decoded) |> Enum.sort() != Enum.sort(@top_keys) ->
        {:error, :keyring_malformed}

      decoded["version"] !== @version ->
        {:error, :keyring_version_unsupported}

      not (is_integer(decoded["epoch"]) and decoded["epoch"] >= 1 and
               decoded["epoch"] <= @max_epoch) ->
        {:error, :keyring_epoch_invalid}

      not (is_list(decoded["keys"]) and decoded["keys"] != [] and
               length(decoded["keys"]) <= @max_keys) ->
        {:error, :keyring_malformed}

      true ->
        with {:ok, keyring} <- decode_entries(decoded["keys"]),
             :ok <- AnchorHmac.validate_keyring(keyring) do
          {:ok, decoded["epoch"], keyring}
        end
    end
  end

  defp decode_entries(entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      case decode_entry(entry) do
        {:ok, decoded} -> {:cont, {:ok, acc ++ [decoded]}}
        {:error, _reason} = err -> {:halt, err}
      end
    end)
  end

  defp decode_entry(%{} = entry) do
    keys = Map.keys(entry)

    cond do
      not Enum.all?(@entry_required, &(&1 in keys)) ->
        {:error, :invalid_key_entry}

      not Enum.all?(keys, &(&1 in @entry_required or &1 in @entry_optional)) ->
        {:error, :invalid_key_entry}

      not (is_binary(entry["key_id"]) and
               Regex.match?(~r/\A[A-Za-z0-9._-]{1,128}\z/, entry["key_id"])) ->
        {:error, :invalid_key_entry}

      not Map.has_key?(@statuses, entry["status"]) ->
        {:error, :invalid_key_entry}

      true ->
        with {:ok, key} <- decode_key(entry["key_hex"]),
             :ok <- validate_window_value(entry["not_before"]),
             :ok <- validate_window_value(entry["not_after"]) do
          {:ok,
           %AnchorHmac.KeyEntry{
             key_id: entry["key_id"],
             key: key,
             status: @statuses[entry["status"]],
             not_before: entry["not_before"],
             not_after: entry["not_after"]
           }}
        end
    end
  end

  defp decode_entry(_other), do: {:error, :invalid_key_entry}

  defp decode_key(hex) when is_binary(hex) do
    if Regex.match?(~r/\A[0-9a-fA-F]+\z/, hex) and rem(byte_size(hex), 2) == 0 do
      case Base.decode16(hex, case: :mixed) do
        {:ok, key} -> {:ok, key}
        :error -> {:error, :invalid_key_entry}
      end
    else
      {:error, :invalid_key_entry}
    end
  end

  defp decode_key(_other), do: {:error, :invalid_key_entry}

  defp validate_window_value(nil), do: :ok
  defp validate_window_value(value) when is_integer(value), do: :ok
  defp validate_window_value(_other), do: {:error, :invalid_key_window}

  # ------------------------------------------------------------------
  # Epoch floor
  # ------------------------------------------------------------------

  defp check_and_advance_epoch(epoch_file, epoch, init?, opts)
       when is_binary(epoch_file) and is_integer(epoch) do
    if Path.type(epoch_file) != :absolute do
      {:error, :epoch_file_not_absolute}
    else
      with_epoch_lock(epoch_file, fn ->
        case read_epoch_floor(epoch_file, opts) do
          {:ok, floor} when epoch < floor -> {:error, :stale_epoch}
          {:ok, floor} when epoch == floor -> :ok
          {:ok, _floor} -> write_epoch_floor(epoch_file, epoch, opts)
          :absent when init? -> write_epoch_floor(epoch_file, epoch, opts)
          :absent -> {:error, :epoch_floor_absent}
          {:error, _reason} = err -> err
        end
      end)
    end
  end

  defp check_and_advance_epoch(_epoch_file, _epoch, _init?, _opts),
    do: {:error, :epoch_file_not_absolute}

  # Cross-process serialization: exclusive-create lock file,
  # bounded wait (~2s), fail-closed. A crashed holder leaves
  # the lock; loads refuse (:epoch_lock_held) until removed.
  # The bound is a monotonic deadline, not an attempt count:
  # under scheduler load each sleep+open attempt can take far
  # longer than its nominal 10ms, and an attempt-count bound
  # inflated to 6.7s in the 2026-12-15 full-suite run.
  @lock_wait_ms 2_000

  defp with_epoch_lock(epoch_file, fun) do
    lock = epoch_file <> ".lock"
    deadline = System.monotonic_time(:millisecond) + @lock_wait_ms

    case acquire_lock(lock, deadline) do
      :ok ->
        try do
          fun.()
        after
          File.rm(lock)
        end

      :error ->
        {:error, :epoch_lock_held}
    end
  end

  defp acquire_lock(lock, deadline) do
    case File.open(lock, [:write, :exclusive]) do
      {:ok, io} ->
        File.chmod(lock, 0o600)
        File.close(io)
        :ok

      {:error, :eexist} ->
        remaining = deadline - System.monotonic_time(:millisecond)

        if remaining > 0 do
          Process.sleep(min(10, remaining))
          acquire_lock(lock, deadline)
        else
          :error
        end

      {:error, _reason} ->
        :error
    end
  end

  defp read_epoch_floor(path, opts) do
    errors = %{
      mode: :epoch_file_mode_not_600,
      not_regular: :epoch_file_not_regular_file,
      too_large: :epoch_file_malformed,
      unreadable: :epoch_file_unreadable,
      absent: :epoch_floor_absent_marker
    }

    case read_bounded(path, 64, opts, errors) do
      {:error, :epoch_floor_absent_marker} ->
        :absent

      {:ok, raw} ->
        with {floor, rest} <- Integer.parse(String.trim(raw)),
             true <- rest == "" and floor >= 1 and floor <= @max_epoch do
          {:ok, floor}
        else
          _other -> {:error, :epoch_file_malformed}
        end

      {:error, _reason} = err ->
        err
    end
  end

  # Atomic advance: temp file in the same directory, chmod
  # 0600 before any content, write, fsync, close, rename,
  # fsync the containing directory. A crash before the
  # rename leaves the OLD floor — that is a rollback window
  # until the next successful load re-advances it, not a
  # fail-closed state; the off-host epoch copy covers it.
  defp write_epoch_floor(path, epoch, opts) do
    tmp = path <> ".tmp." <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    result =
      case File.open(tmp, [:write, :exclusive]) do
        {:ok, io} ->
          written =
            with :ok <- File.chmod(tmp, 0o600),
                 :ok <- IO.binwrite(io, Integer.to_string(epoch) <> "\n"),
                 :ok <- :file.sync(io),
                 :ok <- fault_hook(opts, :after_tmp_sync) do
              :ok
            else
              _other -> {:error, :epoch_file_unwritable}
            end

          File.close(io)

          with :ok <- written,
               :ok <- fault_hook(opts, :before_rename),
               :ok <- File.rename(tmp, path),
               :ok <- fault_hook(opts, :after_rename),
               :ok <- sync_dir(Path.dirname(path)) do
            :ok
          else
            _other -> {:error, :epoch_file_unwritable}
          end

        {:error, _reason} ->
          {:error, :epoch_file_unwritable}
      end

    if result != :ok, do: File.rm(tmp)
    result
  end

  # Test seam only (never set by CLI): persistence fault
  # injection at named points in the floor-advance path.
  defp fault_hook(opts, point) do
    case Keyword.get(opts, :epoch_fault_hook) do
      nil -> :ok
      hook -> if hook.(point) == :ok, do: :ok, else: {:error, :injected_fault}
    end
  end

  defp sync_dir(dir) do
    case File.open(dir, [:read, :directory]) do
      {:ok, io} ->
        result = :file.sync(io)
        File.close(io)
        result

      {:error, _reason} ->
        {:error, :epoch_file_unwritable}
    end
  end
end
