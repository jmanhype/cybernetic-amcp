defmodule Cybernetic.Sandbox.MicroVM do
  @moduledoc """
  MicroVM sandbox adapter (slice 3, fix round 2026-12-12) behind the
  canonical `Cybernetic.Sandbox` behaviour ratified at kit integration.
  This is the **customer-code boundary**: hostile code runs only inside
  a microVM (self-host Firecracker) or a proven hosted microVM vendor.
  There is no fallback to Podman, the host, or any other backend;
  every unavailable or unverifiable condition fails closed with
  `{:error, :sandbox_unavailable}` (or `:denied` / `:timeout`).

  ## Backends

  Selected by `config :cybernetic, Cybernetic.Sandbox.MicroVM, backend:`
  (`:self_host` default, or `:hosted`). Unknown backend fails closed.

  ### `:self_host` — Firecracker on a KVM host

  Requires, all host-configured and verified before launch:

    * `:kvm_path` (default `"/dev/kvm"`) — must be the canonical path,
      a **character** device whose device number is 10:232 (compared
      against both the node's own `st_rdev` and sysfs), openable
      read/write by this process (`kvm_available?/1`).
    * `:firecracker_path` + `:firecracker_sha256`,
      `:kernel_path` + `:kernel_sha256`,
      `:rootfs_path` + `:rootfs_sha256` — absolute paths to regular
      files and their pinned lowercase-hex SHA-256 digests. **All
      three digests are required**; a missing or malformed digest
      fails closed. Each file is copied into the per-run 0700 dir,
      hashed in the same pass, and only the verified copy is used:
      the staged Firecracker copy (mode 0500) is what gets executed
      and the staged kernel/rootfs copies are what get attached, so
      replacing a file at its configured path after the check cannot
      change the bytes that run. The Firecracker path must also be a
      non-symlink regular file owned by root or this process's uid,
      not group/world-writable, with every ancestor directory owned
      by root or this uid and not group/world-writable unless sticky
      (defence in depth; the digest is the binding).
    * `:max_rootfs_bytes`, `:max_snapshot_bytes` (default 2 GiB each),
      `:max_kernel_bytes` (default 128 MiB), `:max_firecracker_bytes`
      (default 64 MiB) — positive integers, hard ceiling 4 GiB. An
      image larger than its cap is refused (at stat time and again
      while copying), bounding per-run disk and copy time.
    * `:checks` — `%{name => %{argv: [binary, ...]}}`, host-configured
      argv only; the caller supplies a name, never a command.
    * `:tenant_id` — required; recorded in the run and receipt path.
    * `:work_dir` — absolute base for disposable per-run dirs (0700).
    * `:kill_path` — absolute path to a `kill` executable used for the
      explicit SIGKILL (default `"/bin/kill"`). Executed by path; it
      is host-trusted and not digest-pinned.

  #### Guest contract and the authentication boundary

  The rootfs boots `init=/opt/fleet/guest-init` (see
  `guest/guest-init.sh`). The adapter passes the canonical-JSON argv
  base64-encoded on the kernel command line, plus tenant, nonce,
  snapshot digest and limits. Guest init (root, PID 1):

    * mounts the snapshot drive read-only **nosuid,nodev**;
    * restricts `/dev/ttyS0`, `/dev/console` and the other console
      and kmsg nodes to root 0600 and lowers the console loglevel;
    * runs the check argv as **uid/gid 65534** with no supplementary
      groups, `no_new_privs` where available, and
      `RLIMIT_CPU/NPROC/FSIZE/NOFILE`, in its own session with no
      controlling tty and stdin `/dev/null`;
    * captures the check's stdout/stderr through pipes (bounded
      storage, full-stream SHA-256 and byte count);
    * is the only writer of the single `FLEET_RESULT <json>` line.

  **The nonce is not a secret** — it is on the kernel command line,
  which customer code can read from `/proc/cmdline`. A result is
  trusted because customer code (uid 65534) cannot write to the
  serial console, not because it cannot learn the nonce. That
  privilege separation is the authentication boundary, and it holds
  only as far as the pinned kernel and pinned rootfs (which contains
  guest-init and python3) enforce it; both digests are verified on
  every run and reported in the receipt (`kernel_digest`,
  `image_digest`). A guest kernel privilege escalation defeats it.
  The launcher accepts exactly one `FLEET_RESULT` marker in the whole
  serial stream; zero, or more than one, fails closed.

  `argv_hash` is SHA-256 over the canonical JSON encoding of argv
  (`canonical_argv_json/1`: a JSON array of strings, no whitespace,
  RFC 8785 string escaping). The guest hashes the exact argv JSON
  bytes it decoded and ran, so the reported hash is recomputed in
  the guest rather than echoed.

  #### Deadline

  `limits.timeout_ms` is one end-to-end wall-clock budget measured on
  the monotonic clock from entry to the self-host path. It covers
  path validation, staging (chunked copy+hash, checked per chunk),
  and guest execution. After the deadline the launcher may spend a
  bounded kill grace confirming SIGKILL and removing the run dir;
  that grace is reported (`kill_grace_ms`, `deadline_overrun_ms`)
  in the cleanup details, never hidden. Worst case the call returns
  about `timeout_ms + 2 * kill_grace_ms + 1.5 s` after entry.

  #### Cleanup

  The launcher runs in a process that is **not linked** to the
  caller and monitors it. If the caller is killed, that process
  kills the VMM and removes the disposable dir. Cleanup outcomes are
  measured and reported, not assumed. What this does not cover: the
  BEAM itself dying (SIGKILL, node crash) leaves the VMM and the run
  dir behind, because nothing outside the BEAM supervises them.

  #### Limit labels

    * `limits_verified` — enforced by this host process itself:
      the wall-clock deadline only.
    * `limits_config_applied` — written into the generated VMM
      config and not read back from the VMM: guest memory size and
      the absence of any network interface. Memory must be a whole
      number of MiB (and at least 128 MiB); other values are refused
      rather than rounded.
    * `limits_unverified` — applied inside the guest by guest-init
      (CPU time, pids); not checked by the host.

  #### Residual: no jailer

  Firecracker is started directly, without the jailer: no chroot, no
  uid drop, no cgroup, no seccomp beyond Firecracker's own default
  filter. **The VMM runs with the BEAM's uid**, its memory and pids
  are not bounded by the host, and a VMM escape yields the control
  plane's privileges. Running under the jailer is required before
  this backend is production-ready and is not implemented here.

  Host proof status: **unproven** until the Z690 KVM leg runs (see
  RECEIPT.md). Self-host refuses to run unless `self_host_proven:
  true` is configured, and `host_proof` in receipts says unproven.

  ### `:hosted` — vendor microVM over HTTPS via egress broker

  Gated: requires `vendor_proven: true` in config, set only after a
  real vendor proof (account, spend, and shipping customer code to a
  third party are Jay/counsel decisions). Without it, every call
  fails closed. Credentials never enter the BEAM: requests go through
  a configured `:egress_broker` module implementing
  `post(url, body, opts)` / `delete(url, opts)`, which injects the
  credential at the outbound proxy. There is no token handling in
  this module at all.

  The request carries: client-generated `request_id` nonce,
  `network: "none"`, `tenant_id`, content-addressed
  `snapshot_digest`, `argv` + `argv_hash`, pinned `image_digest`,
  `ephemeral: true`, `destroy_after: true`, and all limits (canonical
  four plus `pids`). The response must echo the nonce, argv hash,
  snapshot digest, tenant, `network: "none"`, `ephemeral: true`,
  the pinned image digest, confirmed limits equal to those
  requested, and `destroy_acknowledged: true`; any mismatch fails
  closed. On timeout (client deadline or HTTP 408/504) the adapter
  issues a broker `DELETE /v1/runs/<request_id>` cancel and logs an
  alert if the destroy is not acknowledged.

  Hosted receipts separate what this host enforced from what the
  vendor merely said: `limits_verified` holds only the client-side
  wall-clock deadline and the output bound applied here;
  memory, CPU, pids and `network: :none` are echoed by the vendor
  and reported under `limits_vendor_asserted`.

  `base_url` must be `https`, carry no userinfo/query/fragment, and
  its host must be on the configured `:allowed_hosts` list.

  ## Snapshot reference

  `snapshot_ref` must be `%{digest: "sha256:<64 lowercase hex>"}`
  (hosted) and additionally `%{path: absolute_image_file}` for
  self-host: a filesystem image whose bytes must hash to the digest;
  a verified copy is attached read-only as the snapshot drive. The
  digest is the receipt `snapshot_hash`. Anything else is refused;
  no `inspect/1` of caller terms is ever sent or logged.

  ## Limits

  Canonical limits are validated by `Cybernetic.Sandbox.validate_limits/1`
  (host defaults + ceilings, refuse never clamp). `pids` is
  adapter-level: config `:default_pids` (256) and `:max_pids` (4096);
  a caller cannot widen it.
  """

  @behaviour Cybernetic.Sandbox

  require Logger

  alias Cybernetic.Sandbox

  @result_marker "FLEET_RESULT "
  @digest_re ~r/\Asha256:[0-9a-f]{64}\z/
  @tenant_re ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/
  @hex64_re ~r/\A[0-9a-f]{64}\z/

  @mib 1024 * 1024
  @hard_image_ceiling 4 * 1024 * 1024 * 1024
  @size_caps [
    max_rootfs_bytes: 2 * 1024 * 1024 * 1024,
    max_snapshot_bytes: 2 * 1024 * 1024 * 1024,
    max_kernel_bytes: 128 * 1024 * 1024,
    max_firecracker_bytes: 64 * 1024 * 1024
  ]
  @guest_uid 65_534

  # ------------------------------------------------------------------
  # Behaviour entry point
  # ------------------------------------------------------------------

  @impl Sandbox
  def run_check(check_name, snapshot_ref, limits) do
    with :ok <- Sandbox.validate_check_name(check_name),
         {:ok, limits} <- Sandbox.validate_limits(limits),
         {:ok, cfg} <- config(),
         {:ok, check} <- lookup_check(cfg, check_name),
         {:ok, snapshot} <- validate_snapshot(snapshot_ref),
         {:ok, tenant} <- tenant_id(cfg) do
      started = DateTime.utc_now()

      result =
        case Keyword.get(cfg, :backend, :self_host) do
          :self_host -> run_self_host(cfg, check_name, check, snapshot, tenant, limits)
          :hosted -> run_hosted(cfg, check_name, check, snapshot, tenant, limits)
          _other -> {:error, :sandbox_unavailable}
        end

      case result do
        {:ok, receipt} ->
          {:ok,
           Map.merge(receipt, %{
             check_name: check_name,
             limits_applied: limits,
             limits_requested: limits,
             snapshot_hash: snapshot.digest,
             started_at: started,
             finished_at: DateTime.utc_now(),
             mode: :customer
           })}

        other ->
          other
      end
    else
      {:error, :invalid_check_name} -> {:error, :denied}
      {:error, :invalid_limits} -> {:error, :denied}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :sandbox_unavailable}
    end
  rescue
    _ -> {:error, :sandbox_unavailable}
  catch
    _, _ -> {:error, :sandbox_unavailable}
  end

  # Catch-all: non-binary/atom names, non-map limits, any malformed
  # caller input returns an error tuple, never raises (Opus F6).
  # (validate_* above already total-functions these; this clause is
  # unreachable defense if the behaviour contract changes.)

  # ------------------------------------------------------------------
  # Config / check / snapshot / tenant validation
  # ------------------------------------------------------------------

  defp config do
    case Application.get_env(:cybernetic, __MODULE__, []) do
      cfg when is_list(cfg) ->
        if Keyword.keyword?(cfg), do: {:ok, cfg}, else: {:error, :sandbox_unavailable}

      _ ->
        {:error, :sandbox_unavailable}
    end
  end

  defp lookup_check(cfg, check_name) do
    checks = Keyword.get(cfg, :checks, %{})

    check =
      cond do
        is_map(checks) and is_atom(check_name) -> Map.get(checks, check_name)
        is_map(checks) and is_binary(check_name) -> Map.get(checks, check_name)
        true -> nil
      end

    case check do
      %{argv: argv} = check when is_list(argv) and argv != [] ->
        if Enum.all?(argv, &(is_binary(&1) and &1 != "" and String.valid?(&1))) do
          {:ok, check}
        else
          {:error, :denied}
        end

      _ ->
        {:error, :denied}
    end
  end

  defp validate_snapshot(%{digest: digest} = snapshot) when is_binary(digest) do
    path = Map.get(snapshot, :path)

    cond do
      not Regex.match?(@digest_re, digest) ->
        {:error, :denied}

      path != nil and not (is_binary(path) and Path.type(path) == :absolute) ->
        {:error, :denied}

      true ->
        {:ok, %{digest: digest, path: path}}
    end
  end

  defp validate_snapshot(_), do: {:error, :denied}

  defp tenant_id(cfg) do
    case Keyword.get(cfg, :tenant_id) do
      tenant when is_binary(tenant) ->
        if Regex.match?(@tenant_re, tenant),
          do: {:ok, tenant},
          else: {:error, :sandbox_unavailable}

      _ ->
        {:error, :sandbox_unavailable}
    end
  end

  defp pids_limit(cfg) do
    default = Keyword.get(cfg, :default_pids, 256)
    max = Keyword.get(cfg, :max_pids, 4096)

    if is_integer(default) and is_integer(max) and default > 0 and max >= default and
         max <= 65_536 do
      {:ok, default}
    else
      {:error, :sandbox_unavailable}
    end
  end

  @doc """
  True only if `path` is the canonical `/dev/kvm`, is a **character**
  device (file-type bits, not just "a device": block devices are
  refused), carries device number 10:232 in its own `st_rdev`, agrees
  with sysfs, and can be opened read/write by this process.
  Existence alone proves nothing: a regular file, a directory, a
  node made with `mknod` pointing at another driver, or a device
  owned by a group we are not in all return false.
  """
  @spec kvm_available?(term()) :: boolean()
  def kvm_available?(path) when is_binary(path) and path != "" do
    # Tests inject a checker via config instead of weakening this.
    with true <- path == "/dev/kvm",
         {:ok, %File.Stat{type: :device, mode: mode, minor_device: rdev}} <- File.lstat(path),
         true <- char_device_mode?(mode),
         true <- kvm_device_number?(rdev),
         {:ok, "10:232" <> rest} <- File.read("/sys/class/misc/kvm/dev"),
         true <- String.trim(rest) == "",
         {:ok, io} <- File.open(path, [:read, :write]) do
      File.close(io)
      true
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  def kvm_available?(_), do: false

  @doc false
  # S_IFMT mask 0o170000, S_IFCHR 0o020000.
  def char_device_mode?(mode) when is_integer(mode),
    do: Bitwise.band(mode, 0o170000) == 0o020000

  def char_device_mode?(_), do: false

  @doc false
  # Erlang reports the raw st_rdev of a device node in `minor_device`.
  # Decode with the Linux/glibc dev_t layout and require misc major 10,
  # KVM minor 232.
  def kvm_device_number?(rdev) when is_integer(rdev) and rdev >= 0 do
    import Bitwise
    major = bor(band(rdev >>> 8, 0xFFF), band(rdev >>> 32, bnot(0xFFF)))
    minor = bor(band(rdev, 0xFF), band(rdev >>> 12, bnot(0xFF)))
    major == 10 and minor == 232
  end

  def kvm_device_number?(_), do: false

  # ------------------------------------------------------------------
  # Self-host (Firecracker)
  # ------------------------------------------------------------------

  defp run_self_host(cfg, _name, check, snapshot, tenant, limits) do
    # One end-to-end deadline, taken before anything touches the
    # filesystem. Validation, staging and guest execution all draw
    # from this single budget.
    deadline = System.monotonic_time(:millisecond) + limits.timeout_ms

    cond do
      # Proof gate, mirroring hosted vendor_proven: unproven self-host
      # execution is refused, not merely labeled. Set only after the
      # Z690 KVM proof leg passes on the target host class.
      Keyword.get(cfg, :self_host_proven) != true ->
        {:error, :sandbox_unavailable}

      # No rounding: Firecracker takes whole MiB, so anything else is
      # refused instead of silently running with less than was asked.
      limits.max_memory_bytes < 128 * @mib or rem(limits.max_memory_bytes, @mib) != 0 ->
        {:error, :denied}

      true ->
        case validate_self_host(cfg, snapshot, deadline) do
          {:ok, pids, paths, caps, snapshot_path} ->
            launcher = Keyword.get(cfg, :launcher, __MODULE__.FirecrackerLauncher)

            run = %{
              nonce: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower),
              argv_hash: argv_hash(check.argv),
              argv_json: canonical_argv_json(check.argv),
              argv: check.argv,
              tenant_id: tenant,
              snapshot_digest: snapshot.digest,
              snapshot_path: snapshot_path,
              snapshot_sha256: String.trim_leading(snapshot.digest, "sha256:"),
              limits: Map.put(limits, :pids, pids),
              paths: paths,
              caps: caps,
              deadline_mono_ms: deadline,
              work_dir: Keyword.get(cfg, :work_dir),
              kill_path: Keyword.get(cfg, :kill_path, "/bin/kill")
            }

            case safe_launch(launcher, run) do
              {:ok, guest} ->
                guest_receipt(guest, run, paths, limits, pids)

              # Pre-VMM caller refusal (e.g. snapshot digest mismatch)
              # stays {:error, atom} per canonical contract when
              # cleanup is confirmed; unconfirmed cleanup keeps details.
              {:error, :denied, cleanup} when is_map(cleanup) ->
                if cleanup[:disposable_dir_removed] == false or
                     cleanup[:cleanup_confirmed] == false do
                  {:error, {:denied, %{cleanup: cleanup}}}
                else
                  {:error, :denied}
                end

              {:error, reason, cleanup} when is_atom(reason) and is_map(cleanup) ->
                {:error, {reason, %{cleanup: cleanup}}}

              {:error, reason} when is_atom(reason) ->
                {:error, reason}

              _ ->
                {:error, :sandbox_unavailable}
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  # Path validation only stats files, but a stat on a stalled mount
  # can block forever, so it runs under the same deadline. Nothing has
  # been created yet at this point, so killing the task leaks nothing.
  # Content hashing is NOT done here: the launcher hashes each file in
  # the same pass that copies it, under the same deadline.
  defp validate_self_host(cfg, snapshot, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    result =
      if remaining <= 0 do
        :deadline_exceeded
      else
        deadline_call(
          fn ->
            with {:ok, pids} <- pids_limit(cfg),
                 :ok <- require_kvm(cfg),
                 {:ok, caps} <- size_caps(cfg),
                 {:ok, paths} <- self_host_paths(cfg, caps),
                 {:ok, path} <- require_snapshot_path(snapshot, caps) do
              {:ok, pids, paths, caps, path}
            end
          end,
          remaining
        )
      end

    case result do
      {:ok, _pids, _paths, _caps, _path} = ok -> ok
      :deadline_exceeded -> {:error, :timeout}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :sandbox_unavailable}
    end
  end

  defp require_kvm(cfg) do
    checker = Keyword.get(cfg, :kvm_checker, &__MODULE__.kvm_available?/1)

    if is_function(checker, 1) and checker.(Keyword.get(cfg, :kvm_path, "/dev/kvm")) == true,
      do: :ok,
      else: {:error, :sandbox_unavailable}
  rescue
    _ -> {:error, :sandbox_unavailable}
  end

  defp size_caps(cfg) do
    Enum.reduce_while(@size_caps, {:ok, %{}}, fn {key, default}, {:ok, acc} ->
      case Keyword.get(cfg, key, default) do
        cap when is_integer(cap) and cap > 0 and cap <= @hard_image_ceiling ->
          {:cont, {:ok, Map.put(acc, key, cap)}}

        _ ->
          {:halt, {:error, :sandbox_unavailable}}
      end
    end)
  end

  # Snapshot path is a block-drive image file (Firecracker cannot
  # attach a directory). Shape and size are checked here; its bytes
  # are hashed against the claimed digest by the launcher while it
  # copies them, so the receipt snapshot_hash is verified over the
  # exact bytes attached, never caller-copied.
  defp require_snapshot_path(%{path: path}, caps) when is_binary(path) do
    case sized_regular_file(path, caps.max_snapshot_bytes) do
      {:ok, path} -> {:ok, path}
      _ -> {:error, :denied}
    end
  end

  defp require_snapshot_path(_, _), do: {:error, :denied}

  defp self_host_paths(cfg, caps) do
    with {:ok, fc} <-
           sized_regular_file(Keyword.get(cfg, :firecracker_path), caps.max_firecracker_bytes),
         :ok <- trusted_executable_path(fc),
         {:ok, fc_digest} <- pinned_hex(cfg, :firecracker_sha256),
         {:ok, kernel} <- sized_regular_file(Keyword.get(cfg, :kernel_path), caps.max_kernel_bytes),
         {:ok, kernel_digest} <- pinned_hex(cfg, :kernel_sha256),
         {:ok, rootfs} <- sized_regular_file(Keyword.get(cfg, :rootfs_path), caps.max_rootfs_bytes),
         {:ok, rootfs_digest} <- pinned_hex(cfg, :rootfs_sha256) do
      {:ok,
       %{
         firecracker: fc,
         firecracker_sha256: fc_digest,
         kernel: kernel,
         kernel_sha256: kernel_digest,
         rootfs: rootfs,
         rootfs_sha256: rootfs_digest
       }}
    else
      _ -> {:error, :sandbox_unavailable}
    end
  end

  defp pinned_hex(cfg, key) do
    case Keyword.get(cfg, key) do
      digest when is_binary(digest) ->
        if Regex.match?(@hex64_re, digest), do: {:ok, digest}, else: :error

      _ ->
        :error
    end
  end

  defp sized_regular_file(path, cap) when is_binary(path) do
    if Path.type(path) == :absolute do
      case File.stat(path) do
        {:ok, %File.Stat{type: :regular, size: size}} when size > 0 and size <= cap ->
          {:ok, path}

        _ ->
          :error
      end
    else
      :error
    end
  end

  defp sized_regular_file(_, _), do: :error

  @doc false
  # Defence in depth for the VMM binary (the pinned digest of the
  # staged copy is the binding). The path itself must be a regular
  # file, not a symlink, owned by root or this process's uid and not
  # group/world-writable. Every ancestor directory must be a real
  # directory owned by root or this uid, and not group/world-writable
  # unless it is sticky (in a sticky directory only an entry's owner
  # can rename or unlink it, and the next component's owner is
  # checked too).
  def trusted_executable_path(path) when is_binary(path) do
    owners = [0 | own_uid()]

    with :absolute <- Path.type(path),
         true <- Path.expand(path) == path,
         {:ok, %File.Stat{type: :regular, mode: mode, uid: uid}} <- File.lstat(path),
         true <- uid in owners,
         true <- Bitwise.band(mode, 0o022) == 0,
         true <- trusted_ancestors?(Path.dirname(path), owners) do
      :ok
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def trusted_executable_path(_), do: :error

  defp trusted_ancestors?(dir, owners) do
    case File.lstat(dir) do
      {:ok, %File.Stat{type: :directory, mode: mode, uid: uid}} ->
        writable_by_others = Bitwise.band(mode, 0o022) != 0
        sticky = Bitwise.band(mode, 0o1000) != 0

        cond do
          uid not in owners -> false
          writable_by_others and not sticky -> false
          dir == "/" -> true
          true -> trusted_ancestors?(Path.dirname(dir), owners)
        end

      _ ->
        false
    end
  end

  # uid of this OS process; if it cannot be determined only root-owned
  # paths are accepted.
  defp own_uid do
    case File.stat("/proc/self") do
      {:ok, %File.Stat{uid: uid}} when is_integer(uid) -> [uid]
      _ -> []
    end
  end

  defp safe_launch(launcher, run) when is_atom(launcher) do
    if Code.ensure_loaded?(launcher) and function_exported?(launcher, :launch, 1) do
      launcher.launch(run)
    else
      {:error, :sandbox_unavailable}
    end
  rescue
    _ -> {:error, :sandbox_unavailable}
  catch
    _, _ -> {:error, :sandbox_unavailable}
  end

  defp safe_launch(_, _), do: {:error, :sandbox_unavailable}

  # The guest map comes from the launcher, which has already required
  # exactly one result line. Here the result is bound to this run and
  # to the privilege-separated guest contract.
  defp guest_receipt(guest, run, paths, limits, pids) do
    with %{
           exit_status: exit_status,
           stdout: stdout,
           stderr: stderr,
           stdout_sha256: out_hash,
           stderr_sha256: err_hash,
           stdout_bytes: out_bytes,
           stderr_bytes: err_bytes,
           privsep: %{uid: @guest_uid, console_locked: true, no_new_privs: true},
           snapshot_mounted: true,
           cleanup: cleanup
         } <- guest,
         true <- is_integer(exit_status),
         true <- is_binary(stdout) and is_binary(stderr),
         true <- is_binary(out_hash) and Regex.match?(@hex64_re, out_hash),
         true <- is_binary(err_hash) and Regex.match?(@hex64_re, err_hash),
         true <- is_integer(out_bytes) and out_bytes >= byte_size(stdout),
         true <- is_integer(err_bytes) and err_bytes >= byte_size(stderr),
         # A stream received whole must hash to the reported digest.
         true <- out_bytes > byte_size(stdout) or sha256_hex(stdout) == out_hash,
         true <- err_bytes > byte_size(stderr) or sha256_hex(stderr) == err_hash,
         true <- guest[:nonce] == run.nonce,
         true <- guest[:argv_hash] == run.argv_hash,
         true <- guest[:tenant_id] == run.tenant_id,
         true <- guest[:snapshot_digest] == run.snapshot_digest,
         true <- is_map(cleanup) do
      guest_truncated = out_bytes > byte_size(stdout) or err_bytes > byte_size(stderr)

      {:ok,
       %{
         exit_status: exit_status,
         image_digest: "sha256:" <> paths.rootfs_sha256,
         kernel_digest: "sha256:" <> paths.kernel_sha256,
         vmm_digest: "sha256:" <> paths.firecracker_sha256,
         argv_hash: run.argv_hash,
         output_hash: out_hash,
         # The digest is computed by root guest-init over the full
         # stream. When the whole stream reached the host it is
         # re-verified here; when the guest kept only a bounded
         # prefix it rests on the guest's word.
         hash_provenance:
           if(guest_truncated,
             do: :guest_root_reported_full_stream_prefix_received,
             else: :guest_reported_verified_against_received_bytes
           ),
         # Result authenticity rests on in-guest privilege separation
         # (see moduledoc), as reported by root guest-init.
         result_authentication: :guest_privilege_separation_pinned_kernel_rootfs,
         guest_privsep: %{
           uid: @guest_uid,
           console_locked: true,
           no_new_privs: true,
           snapshot_mounted: true
         },
         # Enforced by this host process itself.
         limits_verified: %{timeout_ms: limits.timeout_ms},
         # Written into the generated VMM config; not read back.
         limits_config_applied: %{
           max_memory_bytes: limits.max_memory_bytes,
           network: :none
         },
         # Applied inside the guest by guest-init; not host-checked.
         limits_unverified: %{max_cpu_ms: limits.max_cpu_ms, pids: pids},
         cleanup: cleanup,
         host_proof: :unproven_microvm_self_host,
         stdout: bound(stdout, limits.max_output_bytes),
         stderr: bound(stderr, limits.max_output_bytes),
         stdout_truncated: out_bytes > min(byte_size(stdout), limits.max_output_bytes),
         stderr_truncated: err_bytes > min(byte_size(stderr), limits.max_output_bytes),
         stdout_bytes: out_bytes,
         stderr_bytes: err_bytes
       }}
    else
      _ -> {:error, :sandbox_unavailable}
    end
  end

  # ------------------------------------------------------------------
  # Hosted (egress broker)
  # ------------------------------------------------------------------

  defp run_hosted(cfg, _name, check, snapshot, tenant, limits) do
    with :ok <- require_vendor_proven(cfg),
         {:ok, pids} <- pids_limit(cfg),
         {:ok, base_url} <- hosted_base_url(cfg),
         {:ok, broker} <- egress_broker(cfg),
         {:ok, image_digest} <- pinned_image_digest(check) do
      nonce = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
      argv_hash = argv_hash(check.argv)

      body =
        json_encode!(%{
          "request_id" => nonce,
          "network" => "none",
          "tenant_id" => tenant,
          "snapshot_digest" => snapshot.digest,
          "argv" => check.argv,
          "argv_hash" => argv_hash,
          "image_digest" => image_digest,
          "ephemeral" => true,
          "destroy_after" => true,
          "limits" => %{
            "timeout_ms" => limits.timeout_ms,
            "max_memory_bytes" => limits.max_memory_bytes,
            "max_cpu_ms" => limits.max_cpu_ms,
            "max_output_bytes" => limits.max_output_bytes,
            "pids" => pids
          }
        })

      case body do
        {:ok, body} ->
          deadline_call(
            fn -> broker.post(base_url <> "/v1/run", body, timeout_ms: limits.timeout_ms) end,
            limits.timeout_ms
          )
          |> handle_hosted_response(%{
            cfg: cfg,
            broker: broker,
            base_url: base_url,
            nonce: nonce,
            argv_hash: argv_hash,
            snapshot: snapshot,
            tenant: tenant,
            image_digest: image_digest,
            limits: limits,
            pids: pids
          })

        :error ->
          {:error, :sandbox_unavailable}
      end
    end
  end

  defp require_vendor_proven(cfg) do
    if Keyword.get(cfg, :vendor_proven) == true,
      do: :ok,
      else: {:error, :sandbox_unavailable}
  end

  defp pinned_image_digest(%{image_digest: digest}) when is_binary(digest) do
    if Regex.match?(@digest_re, digest), do: {:ok, digest}, else: {:error, :denied}
  end

  defp pinned_image_digest(_), do: {:error, :denied}

  defp hosted_base_url(cfg) do
    allowed = Keyword.get(cfg, :allowed_hosts, [])

    with url when is_binary(url) <- Keyword.get(cfg, :base_url),
         %URI{
           scheme: "https",
           host: host,
           userinfo: nil,
           query: nil,
           fragment: nil
         } <- URI.parse(url),
         true <- is_binary(host) and host != "",
         true <- is_list(allowed) and host in allowed do
      {:ok, String.trim_trailing(url, "/")}
    else
      _ -> {:error, :sandbox_unavailable}
    end
  end

  defp egress_broker(cfg) do
    case Keyword.get(cfg, :egress_broker) do
      broker when is_atom(broker) and not is_nil(broker) ->
        if Code.ensure_loaded?(broker) and function_exported?(broker, :post, 3) and
             function_exported?(broker, :delete, 2) do
          {:ok, broker}
        else
          {:error, :sandbox_unavailable}
        end

      _ ->
        {:error, :sandbox_unavailable}
    end
  end

  # Hard wall-clock deadline around a call that owns no resources
  # needing cleanup (broker HTTP calls, self-host path stats): the
  # task is brutally killed on expiry. Never used around the VMM
  # launch, whose cleanup must not be bypassed.
  defp deadline_call(fun, timeout_ms) do
    task = Task.async(fn -> safe_call(fun) end)

    case Task.yield(task, timeout_ms) do
      {:ok, result} ->
        result

      {:exit, _} ->
        {:error, :sandbox_unavailable}

      nil ->
        Task.shutdown(task, :brutal_kill)
        :deadline_exceeded
    end
  end

  defp safe_call(fun) do
    fun.()
  rescue
    e ->
      # Log only the exception module; never arguments (Opus F7).
      Logger.warning("microvm broker call failed: #{inspect(e.__struct__)}")
      {:error, :sandbox_unavailable}
  catch
    _, _ -> {:error, :sandbox_unavailable}
  end

  defp handle_hosted_response(:deadline_exceeded, ctx) do
    cancel_hosted(ctx)
    {:error, :timeout}
  end

  defp handle_hosted_response({:ok, %{status: 200, body: body}}, ctx)
       when is_binary(body) do
    # Size cap before decode (Opus F13): stdout+stderr bounded by
    # max_output_bytes each in the contract; allow 2x + envelope.
    if byte_size(body) > ctx.limits.max_output_bytes * 2 + 65_536 do
      cancel_hosted(ctx)
      {:error, :sandbox_unavailable}
    else
      hosted_receipt(body, ctx)
    end
  end

  defp handle_hosted_response({:ok, %{status: status}}, ctx)
       when status in [408, 504] do
    cancel_hosted(ctx)
    {:error, :timeout}
  end

  defp handle_hosted_response({:ok, %{status: 401}}, _ctx),
    do: {:error, :sandbox_unavailable}

  defp handle_hosted_response({:ok, %{status: 403}}, _ctx), do: {:error, :denied}

  defp handle_hosted_response({:ok, %{status: _}}, ctx) do
    cancel_hosted(ctx)
    {:error, :sandbox_unavailable}
  end

  defp handle_hosted_response({:error, :timeout}, ctx) do
    cancel_hosted(ctx)
    {:error, :timeout}
  end

  defp handle_hosted_response(_, ctx) do
    cancel_hosted(ctx)
    {:error, :sandbox_unavailable}
  end

  # Cancel/destroy on every timeout path (Opus F3). Best-effort with
  # its own short deadline; unacknowledged destroy is alerted, never
  # silently forgotten.
  defp cancel_hosted(ctx) do
    url = ctx.base_url <> "/v1/runs/" <> ctx.nonce

    case deadline_call(fn -> ctx.broker.delete(url, timeout_ms: 5_000) end, 5_000) do
      {:ok, %{status: status}} when status in [200, 202, 204, 404] ->
        :ok

      other ->
        Logger.error(
          "microvm hosted destroy NOT acknowledged request_id=#{ctx.nonce} " <>
            "result=#{inspect(safe_summary(other))}"
        )

        :error
    end
  end

  defp safe_summary({:ok, %{status: status}}), do: {:status, status}
  defp safe_summary({:error, reason}) when is_atom(reason), do: {:error, reason}
  defp safe_summary(:deadline_exceeded), do: :deadline_exceeded
  defp safe_summary(_), do: :unknown

  defp hosted_receipt(body, ctx) do
    with {:ok, decoded} <- json_decode(body),
         true <- is_map(decoded),
         :ok <- require_echo(decoded, ctx),
         {:ok, exit_status} <- strict_integer(decoded, "exit_status"),
         {:ok, stdout} <- strict_binary(decoded, "stdout"),
         {:ok, stderr} <- strict_binary(decoded, "stderr"),
         :ok <- require_confirmed_limits(decoded, ctx),
         true <- decoded["destroy_acknowledged"] == true do
      limits = ctx.limits

      {:ok,
       %{
         exit_status: exit_status,
         image_digest: ctx.image_digest,
         output_hash: sha256_hex(stdout),
         hash_provenance: :host_computed_over_full_vendor_output,
         argv_hash: ctx.argv_hash,
         # Only what this host enforced itself: the client-side
         # wall-clock deadline, and the output bound applied below.
         limits_verified: %{
           timeout_ms: limits.timeout_ms,
           max_output_bytes: limits.max_output_bytes
         },
         # Echoed back by the vendor and matched against the request.
         # Nothing here was checked by this host.
         limits_vendor_asserted: %{
           max_memory_bytes: limits.max_memory_bytes,
           max_cpu_ms: limits.max_cpu_ms,
           pids: ctx.pids,
           network: :none
         },
         cleanup: %{destroy_acknowledged: true},
         host_proof: :unproven_microvm_hosted,
         stdout: bound(stdout, limits.max_output_bytes),
         stderr: bound(stderr, limits.max_output_bytes),
         stdout_truncated: byte_size(stdout) > limits.max_output_bytes,
         stderr_truncated: byte_size(stderr) > limits.max_output_bytes,
         stdout_bytes: byte_size(stdout),
         stderr_bytes: byte_size(stderr)
       }}
    else
      _ ->
        cancel_hosted(ctx)
        {:error, :sandbox_unavailable}
    end
  end

  # Response must be bound to this exact request (Opus F4/F8).
  defp require_echo(decoded, ctx) do
    cond do
      decoded["request_id"] != ctx.nonce -> :error
      decoded["argv_hash"] != ctx.argv_hash -> :error
      decoded["snapshot_digest"] != ctx.snapshot.digest -> :error
      decoded["tenant_id"] != ctx.tenant -> :error
      decoded["network"] != "none" -> :error
      decoded["ephemeral"] != true -> :error
      decoded["image_digest"] != ctx.image_digest -> :error
      true -> :ok
    end
  end

  defp require_confirmed_limits(decoded, ctx) do
    expected = %{
      "timeout_ms" => ctx.limits.timeout_ms,
      "max_memory_bytes" => ctx.limits.max_memory_bytes,
      "max_cpu_ms" => ctx.limits.max_cpu_ms,
      "max_output_bytes" => ctx.limits.max_output_bytes,
      "pids" => ctx.pids
    }

    if decoded["limits_confirmed"] == expected, do: :ok, else: :error
  end

  defp strict_integer(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_integer(value) -> {:ok, value}
      _ -> :error
    end
  end

  defp strict_binary(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} when is_binary(value) -> {:ok, value}
      _ -> :error
    end
  end

  # ------------------------------------------------------------------
  # Helpers
  # ------------------------------------------------------------------

  @doc false
  def sha256_hex(binary) when is_binary(binary) do
    :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)
  end

  @doc ~S"""
  Canonical JSON encoding of a check argv: a JSON array of strings
  with no whitespace, each string escaped per RFC 8785 (JCS) — `\"`
  and `\\`, the short forms `\b \t \n \f \r`, other control
  characters below U+0020 as lowercase `\u00xx`, everything else as
  raw UTF-8. Deterministic, so a guest or a vendor can recompute
  `argv_hash/1` from the argv it actually ran.
  """
  @spec canonical_argv_json([String.t()]) :: binary()
  def canonical_argv_json(argv) when is_list(argv) do
    "[" <> Enum.map_join(argv, ",", &canonical_json_string/1) <> "]"
  end

  @doc "Lowercase-hex SHA-256 of `canonical_argv_json/1`."
  @spec argv_hash([String.t()]) :: String.t()
  def argv_hash(argv) when is_list(argv), do: sha256_hex(canonical_argv_json(argv))

  defp canonical_json_string(string) when is_binary(string) do
    true = String.valid?(string)
    IO.iodata_to_binary([?", escape_json(string, []), ?"])
  end

  defp escape_json(<<>>, acc), do: Enum.reverse(acc)
  defp escape_json(<<?", rest::binary>>, acc), do: escape_json(rest, [~S(\") | acc])
  defp escape_json(<<?\\, rest::binary>>, acc), do: escape_json(rest, [~S(\\) | acc])
  defp escape_json(<<8, rest::binary>>, acc), do: escape_json(rest, [~S(\b) | acc])
  defp escape_json(<<9, rest::binary>>, acc), do: escape_json(rest, [~S(\t) | acc])
  defp escape_json(<<10, rest::binary>>, acc), do: escape_json(rest, [~S(\n) | acc])
  defp escape_json(<<12, rest::binary>>, acc), do: escape_json(rest, [~S(\f) | acc])
  defp escape_json(<<13, rest::binary>>, acc), do: escape_json(rest, [~S(\r) | acc])

  defp escape_json(<<c, rest::binary>>, acc) when c < 0x20 do
    hex = c |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(4, "0")
    escape_json(rest, ["\\u" <> hex | acc])
  end

  defp escape_json(<<c, rest::binary>>, acc), do: escape_json(rest, [<<c>> | acc])

  @doc """
  Bounds output to `max_bytes` on a UTF-8 boundary (never splits a
  character; negative caps yield empty). Full-output hashing happens
  before bounding at call sites.
  """
  @spec bound(binary(), integer()) :: binary()
  def bound(binary, max_bytes)
      when is_binary(binary) and is_integer(max_bytes) and max_bytes >= 0 do
    if byte_size(binary) <= max_bytes do
      binary
    else
      binary
      |> binary_part(0, max_bytes)
      |> trim_partial_utf8()
    end
  end

  def bound(_, _), do: ""

  # A cut can split at most one UTF-8 character, i.e. leave up to 3
  # stray bytes. Output that is still invalid after dropping those is
  # binary data and is returned as cut (guest output is raw bytes).
  defp trim_partial_utf8(binary) do
    Enum.find_value(0..min(3, byte_size(binary)), binary, fn drop ->
      candidate = binary_part(binary, 0, byte_size(binary) - drop)
      if String.valid?(candidate), do: candidate
    end)
  end

  # OTP 27 :json — zero new deps. Encode returns iodata; decode is
  # strict and raises on trailing data, hence the rescue.
  defp json_encode!(term) do
    {:ok, IO.iodata_to_binary(:json.encode(term))}
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp json_decode(body) do
    case :json.decode(body) do
      decoded when is_map(decoded) -> {:ok, decoded}
      _ -> :error
    end
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  @doc false
  def result_marker, do: @result_marker
end
