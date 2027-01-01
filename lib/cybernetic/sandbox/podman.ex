defmodule Cybernetic.Sandbox.Podman.ExecutableTrust do
  @moduledoc """
  Pre-execution trust verification for every host executable this
  adapter runs: the snapshot helper script, its python interpreter,
  and the podman binary (Astra/Neon R4 High). The helper cannot
  authenticate itself, so this check runs in Elixir, before any of
  those paths is executed.

  A path is trusted only when, walking every component from `/`:

  - each ancestor directory and the final regular file is owned by
    root or the BEAM euid (the owner controls rename/replacement
    regardless of mode bits);
  - no ancestor or final file is group- or other-writable. There
    is **no sticky-bit exception** for executable directories
    (Neon R4): a sticky group/other-writable directory still lets
    another principal plant sibling files, so `/tmp`-style layouts
    refuse for executables even though the data/staging chain
    accepts them;
  - symlinks are resolved with **kernel component semantics**
    (Astra/Neon R5 High): the walk processes one component at a
    time against the already-resolved canonical prefix, prepends a
    symlink target's raw components to the remaining queue
    (resetting the prefix to `/` for absolute targets), and
    applies `.`/`..` only to that resolved prefix — never by
    lexically collapsing the target string first. Lexical
    collapse (`Path.expand("jump/../tool", "/safe")` →
    `/safe/tool`) diverges from the kernel when `jump` is itself
    a symlink out of the trusted tree: the verifier would check
    `/safe/tool` while the kernel executes the attacker's file.
    The symlink itself must be root/euid-owned, every directory
    entered (including through targets) is verified as it is
    entered, and loops refuse at a global depth cap. Callers
    execute the **canonical path** returned by
    `verify_canonical/2` — no symlink components remain in it —
    so the path verified is the path executed. This admits the
    normal `/usr/bin/python3 -> python3.12` shape while refusing
    a trusted-directory symlink into a writable tree;
  - the final file is a regular file, not setuid/setgid, and
    carries the applicable read bit (`:script`, read by the
    interpreter) or execute bit (`:executable`) for the euid;
  - the path is absolute and already lexically normalized
    (`Path.expand(path) == path`), so `..` components cannot hide
    behind a symlink component.

  This forces an install layout outside group-writable checkouts:
  helper, interpreter, and podman must live under root/euid-owned,
  non-group/other-writable ancestors (e.g. `/usr/lib/...`,
  `/usr/local/lib/...`, or an euid-owned `0700`/`0755` tree whose
  own ancestors also qualify). A dev checkout under a `2770`
  ancestor refuses fail-closed.

  Residuals, stated plainly: verification is pathname-based, so a
  same-euid or root writer who swaps a component between verify
  and exec is outside the proven guarantee (the invariant's point
  is that no *other* principal can), and POSIX ACL write grants
  beyond the mode bits are not inspected.
  """

  import Bitwise

  @max_symlink_depth 16
  # Bound on total components processed across symlink expansions,
  # so a chain of long targets cannot make verification unbounded.
  @max_components 1024

  @doc """
  Verifies `path` for execution (`kind: :executable`, the default)
  or interpreter reading (`kind: :script`). Returns `:ok`,
  `{:error, :not_found}`, or `{:error, :untrusted}`.
  """
  @spec verify(term(), :executable | :script) :: :ok | {:error, :not_found | :untrusted}
  def verify(path, kind \\ :executable) do
    case verify_canonical(path, kind) do
      {:ok, _canonical} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  As `verify/2`, but returns the canonical path the kernel would
  resolve `path` to: every symlink followed with component
  semantics, `.`/`..` applied only against the already-resolved
  prefix, and every directory entered verified. The canonical
  path contains no symlink components; callers execute it (not
  the original path) so the verified path is the executed path
  (Astra/Neon R5 High).
  """
  @spec verify_canonical(term(), :executable | :script) ::
          {:ok, String.t()} | {:error, :not_found | :untrusted}
  def verify_canonical(path, kind \\ :executable)

  def verify_canonical(path, kind) when is_binary(path) and kind in [:executable, :script] do
    cond do
      Path.type(path) != :absolute -> {:error, :untrusted}
      String.contains?(path, <<0>>) -> {:error, :untrusted}
      # Caller-supplied paths must already be lexically normalized:
      # `.`/`..` in the input itself refuse rather than resolve.
      # (Symlink *targets* may contain them; those are walked with
      # kernel semantics below.)
      Path.expand(path) != path -> {:error, :untrusted}
      true -> walk(path, kind)
    end
  end

  def verify_canonical(_, _), do: {:error, :untrusted}

  defp walk(path, kind) do
    with {:ok, euid} <- effective_uid(),
         :ok <- verify_dir("/", euid) do
      queue = path |> Path.split() |> tl()
      resolve([], queue, kind, euid, 0, 0)
    end
  end

  # Kernel component resolution. `stack` is the resolved canonical
  # prefix as a component list (root = []); every directory in it
  # was verified when entered. `queue` is the raw components still
  # to process, including unexpanded symlink-target components.
  # `.` is a no-op and `..` pops the resolved stack — exactly what
  # the kernel does, and the opposite of lexically collapsing a
  # target string before its intervening symlinks resolve.
  defp resolve(_stack, [], _kind, _euid, _depth, _steps) do
    # Resolved to a directory (or `/` itself): not a regular file.
    {:error, :untrusted}
  end

  defp resolve(_stack, _queue, _kind, _euid, _depth, steps)
       when steps > @max_components do
    {:error, :untrusted}
  end

  defp resolve(stack, ["." | rest], kind, euid, depth, steps) do
    resolve(stack, rest, kind, euid, depth, steps + 1)
  end

  defp resolve(stack, [".." | rest], kind, euid, depth, steps) do
    resolve(Enum.drop(stack, -1), rest, kind, euid, depth, steps + 1)
  end

  # Credo waiver: Kernel-semantics symlink walk: each component kind (dir, file, link, loop, escape) is a
  # distinct fail-closed branch; splitting would scatter the single-pass trust proof.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp resolve(stack, [component | rest], kind, euid, depth, steps) do
    current = "/" <> Enum.join(stack ++ [component], "/")

    case File.lstat(current) do
      {:ok, %File.Stat{type: :symlink, uid: uid}} ->
        cond do
          uid not in [0, euid] ->
            {:error, :untrusted}

          depth >= @max_symlink_depth ->
            {:error, :untrusted}

          true ->
            case File.read_link(current) do
              {:ok, target} ->
                # Credo waiver: Symlink-target validation sits inside the lstat/read_link case chain; the
                # nesting mirrors the kernel resolution order and must stay in one auditable pass.
                # credo:disable-for-next-line Credo.Check.Refactor.Nesting
                cond do
                  target == "" or String.contains?(target, <<0>>) ->
                    {:error, :untrusted}

                  Path.type(target) == :absolute ->
                    resolve([], split_target(target) ++ rest, kind, euid, depth + 1, steps + 1)

                  true ->
                    resolve(stack, split_target(target) ++ rest, kind, euid, depth + 1, steps + 1)
                end

              _ ->
                {:error, :untrusted}
            end
        end

      {:ok, %File.Stat{type: :directory, uid: uid, mode: mode}} ->
        cond do
          uid not in [0, euid] or band(mode, 0o022) != 0 ->
            {:error, :untrusted}

          rest == [] ->
            # Final component is a directory, not a regular file.
            {:error, :untrusted}

          true ->
            resolve(stack ++ [component], rest, kind, euid, depth, steps + 1)
        end

      {:ok, %File.Stat{type: :regular} = stat} ->
        if rest == [] do
          case verify_file(stat, kind, euid) do
            :ok -> {:ok, current}
            {:error, reason} -> {:error, reason}
          end
        else
          # A regular file with components below it: ENOTDIR.
          {:error, :untrusted}
        end

      {:ok, _} ->
        {:error, :untrusted}

      {:error, :enoent} ->
        {:error, :not_found}

      {:error, _} ->
        {:error, :untrusted}
    end
  end

  # Raw target components, preserving `.`/`..` for the walk.
  # Empty components (repeated slashes) are dropped, as the kernel
  # ignores them — except a trailing slash, which the kernel does
  # NOT ignore (Astra R6 Low): `file/` is ENOTDIR and `dir/` must
  # resolve to a directory. A trailing slash therefore appends a
  # `.` component, so a target ending in `/` can only verify when
  # it resolves to a directory (and a directory final component
  # then refuses as not-a-regular-file, exactly as the kernel
  # would refuse to exec it).
  defp split_target(target) do
    components = target |> String.split("/") |> Enum.reject(&(&1 == ""))
    if String.ends_with?(target, "/"), do: components ++ ["."], else: components
  end

  defp verify_dir(path, euid) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory, uid: uid, mode: mode}} ->
        if uid in [0, euid] and band(mode, 0o022) == 0 do
          :ok
        else
          {:error, :untrusted}
        end

      {:error, :enoent} ->
        {:error, :not_found}

      _ ->
        {:error, :untrusted}
    end
  end

  # Credo waiver: File trust predicate enumerates owner, mode, setuid/setgid and applicable-bit cases; each
  # branch is a distinct refusal reason kept together for audit.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp verify_file(%File.Stat{uid: uid, mode: mode}, kind, euid) do
    applicable_bit =
      cond do
        euid == 0 -> if kind == :executable, do: 0o111, else: 0o444
        uid == euid -> if kind == :executable, do: 0o100, else: 0o400
        true -> if kind == :executable, do: 0o001, else: 0o004
      end

    cond do
      uid not in [0, euid] -> {:error, :untrusted}
      band(mode, 0o022) != 0 -> {:error, :untrusted}
      band(mode, 0o6000) != 0 -> {:error, :untrusted}
      band(mode, applicable_bit) == 0 -> {:error, :untrusted}
      true -> :ok
    end
  end

  # The BEAM euid, from /proc/self/status (Linux-only adapter).
  # Fail-closed: an unreadable/unparseable status refuses.
  defp effective_uid do
    with {:ok, status} <- File.read("/proc/self/status"),
         [_, fields] <- Regex.run(~r/^Uid:\s+(\d+)\s+(\d+)\s/m, status) |> wrap_uid(),
         {euid, ""} <- Integer.parse(fields) do
      {:ok, euid}
    else
      _ -> {:error, :untrusted}
    end
  end

  defp wrap_uid([_, _real, effective]), do: [:uid, effective]
  defp wrap_uid(_), do: :error
end

defmodule Cybernetic.Sandbox.Podman.Runner do
  @moduledoc """
  Injectable process-runner behaviour. The production implementation
  is `Cybernetic.Sandbox.Podman.PortRunner`; tests inject a fake so
  no real container is needed. `argv` is a list — element 0 is the
  executable path, the rest are arguments. There is no shell.
  """

  @type result :: %{exit_status: integer(), output: binary()}

  @callback run(argv :: [String.t(), ...], opts :: keyword()) ::
              {:ok, result()} | {:error, atom()}
end

defmodule Cybernetic.Sandbox.Podman.PortRunner do
  @moduledoc """
  Runs one executable via `Port.open({:spawn_executable, path}, ...)`
  with an allowlisted environment, bounded output, and a wall-clock
  deadline.

  Deadline discipline (Astra High 1): the deadline is a monotonic
  timestamp computed once. Every loop iteration re-derives the
  remaining time from that deadline and refuses to wait past it, so
  a mailbox backlog of port data messages cannot extend the run —
  processing queued messages consumes the same wall clock.

  Environment discipline: the child environment is built from an
  allowlist, never inherited wholesale. Only `PATH`, `HOME`,
  `XDG_RUNTIME_DIR` (needed by rootless podman) may pass through
  from the host, plus fixed `LANG=C`/`LC_ALL=C` and an explicit
  `LANGUAGE` unset (stable, parseable client diagnostics —
  Neon R3/R4). Secrets in the control-plane environment do not
  reach the podman client, let alone the guest.

  Executable discipline (Astra/Neon R4 High): the executable's
  full path chain must pass
  `Cybernetic.Sandbox.Podman.ExecutableTrust.verify_canonical/1`
  before spawn — root/euid-owned, not group/other-writable, no
  sticky exception — and the **canonical path** it returns is
  what is spawned (argv[0] keeps the caller's path, so multicall
  binaries still see their invoked name), so the verified path
  is the executed path even through symlink targets containing
  `..` (Astra/Neon R5 High). An untrusted executable refuses
  `:executable_untrusted` and never runs. The timeout-cleanup
  `kill` subprocess gets the same canonical-path and
  environment-allowlist treatment as a normal launch (Astra R5
  Medium) — no host executable this module spawns inherits the
  unsanitized environment.
  """

  @behaviour Cybernetic.Sandbox.Podman.Runner

  @env_allowlist ["PATH", "HOME", "XDG_RUNTIME_DIR"]

  @doc """
  Port env option: allowlisted values plus an explicit unset entry
  (`{name, false}`) for every other inherited variable. Erlang port
  env merges into the inherited environment, so omitting a variable
  would leak it; unsetting is load-bearing (Neon review, fix round).
  """
  @spec child_env() :: [{String.t(), String.t() | false}]
  def child_env do
    passthrough =
      for name <- @env_allowlist,
          value = System.get_env(name),
          is_binary(value) and value != "" do
        {name, value}
      end

    unset =
      for {name, _} <- System.get_env(),
          name not in @env_allowlist and name not in ["LANG", "LC_ALL", "LANGUAGE"] do
        {name, false}
      end

    # LANGUAGE is unset unconditionally (Neon R4): some client code
    # paths consult it directly, ahead of LC_ALL.
    passthrough ++ [{"LANG", "C"}, {"LC_ALL", "C"}, {"LANGUAGE", false}] ++ unset
  end

  # child_env/0 in Port.open charlist form. Every spawn in this
  # module — normal launch and timeout-cleanup kill alike — uses
  # exactly this (Astra R5 Medium).
  defp port_env do
    Enum.map(child_env(), fn
      {k, false} -> {String.to_charlist(k), false}
      {k, v} -> {String.to_charlist(k), String.to_charlist(v)}
    end)
  end

  @impl Cybernetic.Sandbox.Podman.Runner
  def run([exe | args], opts) do
    timeout_ms = Keyword.fetch!(opts, :timeout_ms)
    max_output = Keyword.fetch!(opts, :max_output_bytes)

    case Cybernetic.Sandbox.Podman.ExecutableTrust.verify_canonical(exe) do
      {:ok, canonical} ->
        port =
          Port.open({:spawn_executable, canonical}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            arg0: exe,
            args: args,
            env: port_env()
          ])

        deadline = System.monotonic_time(:millisecond) + timeout_ms

        try do
          collect(port, deadline, max_output, [], 0, fn -> kill_port(port) end)
        after
          # Never leak a live port/process on an unexpected exception.
          if Port.info(port), do: kill_port(port)
        end

      {:error, :not_found} ->
        {:error, :executable_not_found}

      {:error, :untrusted} ->
        {:error, :executable_untrusted}
    end
  rescue
    _ -> {:error, :spawn_failed}
  end

  @doc """
  Collects `{source, {:data, bin}}` / `{source, {:exit_status, n}}`
  messages until exit, output cap, or the monotonic `deadline_ms`.
  Public for direct deadline tests with a synthetic source.
  """
  @spec collect(term(), integer(), pos_integer(), [binary()], non_neg_integer(), (-> any())) ::
          {:ok, %{exit_status: integer(), output: binary()}}
          | {:error, :timeout | :output_too_large}
  def collect(source, deadline_ms, max_output, acc \\ [], size \\ 0, kill_fun \\ fn -> :ok end) do
    remaining = deadline_ms - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      kill_fun.()
      drain(source)
      {:error, :timeout}
    else
      receive do
        {^source, {:data, data}} ->
          new_size = size + byte_size(data)

          if new_size > max_output do
            kill_fun.()
            drain(source)
            {:error, :output_too_large}
          else
            collect(source, deadline_ms, max_output, [data | acc], new_size, kill_fun)
          end

        {^source, {:exit_status, status}} ->
          {:ok, %{exit_status: status, output: acc |> Enum.reverse() |> IO.iodata_to_binary()}}
      after
        remaining ->
          kill_fun.()
          drain(source)
          {:error, :timeout}
      end
    end
  end

  # Drop already-queued port messages so a flood cannot leak into
  # the caller's mailbox after timeout / output-cap.
  defp drain(source) do
    receive do
      {^source, _} -> drain(source)
    after
      0 -> :ok
    end
  end

  @doc false
  def kill_port(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        # SIGKILL the client process via an exec'd kill binary; no
        # shell, and no PATH lookup (Neon R4): fixed candidate paths
        # only, each trust-verified before spawn, and the canonical
        # path is spawned. The kill subprocess gets the same
        # environment allowlist as a normal launch (Astra R5
        # Medium): verifying /usr/bin/kill does not authenticate
        # code loaded through an inherited LD_PRELOAD. If no
        # candidate verifies, the port close below is the
        # remaining cleanup.
        kill =
          Enum.find_value(["/usr/bin/kill", "/bin/kill"], fn candidate ->
            case Cybernetic.Sandbox.Podman.ExecutableTrust.verify_canonical(candidate) do
              {:ok, canonical} -> {candidate, canonical}
              {:error, _} -> nil
            end
          end)

        if kill do
          {kill_candidate, kill_exe} = kill

          kill =
            Port.open({:spawn_executable, kill_exe}, [
              :exit_status,
              # Spawn the verified canonical path, but arg0 is the
              # candidate name (Astra R6/R7 Low): multicall
              # binaries (busybox/toybox) dispatch on argv[0], so
              # /bin/kill -> busybox must be invoked as "kill",
              # not as the canonical busybox path. On standalone
              # ELF hosts (Z690 proof) arg0 is inert.
              arg0: kill_candidate,
              args: ["-9", Integer.to_string(pid)],
              env: port_env()
            ])

          receive do
            {^kill, {:exit_status, _}} -> :ok
          after
            1_000 ->
              # Credo waiver: Port kill timeout path: the close/drain guard is inherently inside the
              # receive-after timeout clause.
              # credo:disable-for-next-line Credo.Check.Refactor.Nesting
              if Port.info(kill), do: Port.close(kill)
              drain(kill)
              :ok
          end
        end

      _ ->
        :ok
    end

    if Port.info(port), do: Port.close(port)
    :ok
  rescue
    _ -> :ok
  end
end

defmodule Cybernetic.Sandbox.Podman do
  @moduledoc """
  Podman adapter for the `Cybernetic.Sandbox` behaviour (slice 2).

  Owner-beta fence only. Hardened rootless Podman shares the host
  kernel and is **not** the customer boundary: `:customer` mode is
  refused fail-closed (`:customer_mode_requires_microvm`), and a
  missing `:mode` is refused (`:mode_required`) — there is no
  default mode (Astra High 4).

  ## Configuration

  `config :cybernetic, :sandbox_podman, [...]` or per-call opts to
  `run_check/4` (opts win). Required, no defaults that weaken:
  `:mode` (`:owner_beta` only), `:image` (digest-pinned
  `name@sha256:<64 hex>`), `:checks` (`%{name => argv_list}`,
  host-configured), `:seccomp_profile` (path to a validated profile
  file), `:allowed_base` (snapshot must live under it). Optional:
  `:podman_path` (default `/usr/bin/podman`), `:runner`,
  `:pids_limit` (default 256), `:tmpfs_bytes` (default 64 MiB),
  `:max_snapshot_bytes` (default 256 MiB), `:max_snapshot_entries`
  (default 10_000, files + directories), `:staging_base`
  (default: sibling `<allowed_base>-vaos-staging`),
  `:client_timeout_ms` (default 30_000) for create/inspect/rm
  client calls, `:snapshot_prepare_timeout_ms` (default 30_000),
  `:python_path` (default `/usr/bin/python3`),
  `:snapshot_helper_path` for the descriptor-copy helper below,
  and `:operator_uid` / `:operator_gid` (the host identity the
  box must never map onto; default: the BEAM process effective
  uid/gid from `/proc/self/status`, refusing fail-closed when
  neither configured nor derivable).
  Unknown config keys refuse. Per-call opts are a trusted-operator
  surface only — never forward tenant/user input as opts.

  Optional `:dispatch` (default off) runs the same fence on a
  remote rootless-Podman host over SSH instead of locally —
  see `Cybernetic.Sandbox.Podman.Dispatch` for the full
  contract: cross-host image-Id binding (save/load recomputes
  manifest digests), disposable remote staging hash-re-verified
  against the locally computed snapshot/seccomp hashes,
  identical create/inspect/start/cleanup semantics, and a
  distinct receipt label. Partial or malformed dispatch
  config refuses (`:invalid_dispatch_config`); there is no
  fallback to local execution when dispatch is configured
  but unavailable.

  ## Required install layout (Astra/Neon R4 High)

  Before **any** host execution — helper, interpreter, or podman —
  the adapter verifies the full executable trust chain in Elixir
  (`ExecutableTrust`): the helper script, `:python_path`, and
  `:podman_path`, plus every ancestor directory of each, must be
  owned by root or the BEAM euid and not group/other-writable,
  with no sticky-bit exception for executable directories;
  symlinks resolve with kernel component semantics (targets
  containing `..` are walked, never lexically collapsed — R5
  High) and the canonical path is what executes. Anything
  else refuses fail-closed (`:executable_untrusted`, or
  `:snapshot_helper_unavailable` / `:executable_not_found` when
  absent) and nothing runs. Concretely, operators must install
  the helper (and run the release) outside group-writable
  checkouts — e.g. helper under `/usr/local/lib/vaos-sandbox/`
  (0755 root-owned ancestors, helper 0644) with
  `:snapshot_helper_path` pointing there, python/podman at their
  system paths. A checkout under a `2770` ancestor, a `0770`
  helper, or a helper under sticky `/tmp` all refuse. An explicit
  `:snapshot_helper_path` is used as-is with no fallback; without
  one, the first existing candidate (app priv, then the dev-tree
  relative path) is selected and then trust-verified — an
  untrusted candidate refuses rather than falling through to a
  different script.

  The helper is **never executed directly**: every invocation is
  `python3 -I <helper>` via the trust-verified `:python_path`
  (canonical path spawned), with the helper verified as a
  `:script` (readable regular file) before the interpreter reads
  it. The helper's `#!/usr/bin/env python3` shebang is therefore
  inert — no kernel `#!` interpreter resolution, and no
  PATH-resolved interpreter, is ever in the execution path
  (host-proof shebang check, 2026-12-12). There is no
  direct-exec fallback; if python3 or the helper fails trust
  verification the run refuses before executing anything.

  ## Seccomp profile requirement (host proof F8)

  `:seccomp_profile` is operator-supplied and validated as
  documented at `validate_seccomp/2`. The stock distro profile
  (e.g. `/usr/share/containers/seccomp.json` on Ubuntu/Podman
  4.9.3) is **refused fail-closed**: it carries a top-level
  `defaultErrno` key outside the allowed set, arch/cap/kernel
  conditioned `includes`/`excludes` entries (a conditioned entry
  is not the entry that was validated), and dangerous names in
  ALLOW entries. The kit ships a pre-transformed profile at
  `fleet/priv/sandbox/seccomp.json` (integration, 2026-12-12);
  operators may point `:seccomp_profile` at an installed copy of
  it (subject to the ancestor-trust layout below) or supply their
  own transformed profile. The specified transformation, proven
  to validate and enforce on the Z690 proof host (2026-12-12):
  (1) prune top-level keys to `defaultAction`, `defaultErrnoRet`,
  `archMap`, `syscalls`, keeping a restrictive `defaultAction`
  (ERRNO/KILL family), and **omit `architectures` entirely**
  (an empty list refuses; the archMap carries the arch
  evidence); (2) **strip the `includes`/`excludes` condition
  keys from every entry, keeping the entries** — do NOT drop
  conditioned entries: dropping them leaves a 2-entry profile
  from the distro profile (35 entries, 28 conditioned) that
  kills `/bin/sh` at start (exit 139 on the proof host);
  stripping the conditions keeps the validated entry set the
  container actually runs under; (3) **strip the `errno` /
  `errnoRet` entry keys** (the validator's entry-key allowlist
  refuses them) and normalize a null `args` to `[]`; (4) strip
  every dangerous name (the `@dangerous_syscalls` blacklist in
  `validate_seccomp/2`) from executing-action entries
  (ALLOW/LOG/NOTIFY), dropping entries left empty; (5) keep
  the archMap 64-bit only, without `subArchitectures`. From
  the Ubuntu/Podman 4.9.3 distro profile this yields
  **24 entries / 427 names**, which validates and enforces
  (`Seccomp 2`, container runs; host proof round 3,
  2026-12-12 — an earlier moduledoc figure of 19 entries /
  402 names was not reproduced and is corrected here). The
  shipped profile was exactly this transform of that distro
  profile until 2026-12-12, when Jay adopted our own pinned
  approved-syscall allowlist as the shipped
  `fleet/priv/sandbox/seccomp.json` (then SHA-256
  `caef23a6…`: 3 entries / 212 names, no `socket` at all).
  On 2026-12-13 the allowlist gained bounded socket creation
  (recastroom e2e needs AF_INET loopback; Chrome needs
  AF_UNIX): current SHA-256 `e8c56bab…`, **7 entries / 221
  names**, default `SCMP_ACT_ERRNO` (ENOSYS), archMap
  x86_64 + aarch64. 215 names are plain ALLOW, now including
  the fd operations `connect`/`bind`/`listen`/`accept`/
  `accept4`; `clone` is ALLOW only under a MASKED_EQ arg
  filter (`(flags & 0x7e020080) == 0` — every `CLONE_NEW*`
  namespace flag refused, host-proven ENOSYS for
  NEWUSER/NEWNET on Z690) and `mknodat` only for FIFO mode.
  `socket` and `socketpair` are each ALLOW only as two
  single-name entries with exactly one arg filter,
  `arg0 SCMP_CMP_EQ 1` (AF_UNIX) or `EQ 2` (AF_INET) — no
  AF_INET6, AF_NETLINK, or AF_PACKET creation; every other
  domain is denied by the default. `capset` joined the plain
  list 2026-12-13: Chrome's multi-process renderer drops
  capabilities via capset even under `--no-sandbox`, and
  without it the renderer crashed in-fence (`Target crashed`;
  bisected on the VM, capset alone sufficient, identity-group
  neighbours setuid/setgid/setgroups not needed). This does
  not widen privilege inside the adapter fence: create argv
  drops ALL capabilities and sets no-new-privileges, so the
  bounding set is empty and permitted/effective/inheritable
  start empty. Kernel rules bound capset by existing sets
  (permitted' subset of permitted, effective' subset of
  permitted', inheritable' subset of inheritable union
  permitted absent CAP_SETPCAP, bounding untouched, ambient
  cleared outside permitted-and-inheritable), so with all
  five sets empty every successful capset is a no-op — only
  the return value changes (ENOSYS to success). In-box probe
  2026-12-13: capset raise-all and ambient raise both EPERM,
  CapInh/Prm/Eff/Bnd/Amb all zero.
  Setuid/chown/mknod, SysV IPC, mq, aio, clock-set, syslog
  and the legacy 32-bit surface remain absent — denied by
  default, not blacklisted.

  Why plain fd operations do not widen egress: a socket's
  address family is fixed at creation, and creation is the
  bounded step above, so `connect`/`bind`/`listen`/`accept`
  (and the already-plain `sendto`/`recvmsg`/`setsockopt`)
  can only operate on AF_UNIX/AF_INET descriptors the box
  created itself — the create argv passes no socket
  descriptor in (no `--preserve-fds`/`LISTEN_FDS`; stdio is
  conmon pipes), and none can be minted via `openat`
  (`ENXIO` on socket inodes, including `/proc/*/fd`). The
  adapter enforces `--network=none` and inspect-verifies
  `NetworkMode: none` before start, so the private netns
  has no egress route: AF_INET reaches at most loopback
  inside that netns, filesystem AF_UNIX paths resolve only
  inside the mount namespace (read-only rootfs, private
  tmpfs, and the snapshot — which is a staged copy built by
  the helper from regular files only, so no live host socket
  inode is carried in; read-only alone would not block
  `connect()` to one), and abstract AF_UNIX sockets are
  scoped to the netns. `SOCK_RAW`/`IPPROTO_RAW` additionally
  need `CAP_NET_RAW`, dropped with all capabilities. Socket
  type/protocol (arg1/arg2) are unfiltered, so other AF_INET
  protocol paths (SCTP, MPTCP, UDPLite, ICMP ping sockets)
  remain reachable kernel surface with no egress; the
  validator's exact-one-arg rule deliberately refuses even
  tighter type/protocol filters until that is revisited.
  `socketpair(AF_INET)` is inert (`EOPNOTSUPP`); its EQ 2
  entry exists for symmetry with `socket`, not capability. Host
  evidence for the pre-socket profile (Z690 / Podman 4.9.3,
  2026-12-12): adapter completed run exit 0 with output
  hash identical to the prior shipped profile, escape rows
  11/0; the bounded-socket profile itself still owes a Z690
  host proof, including whether Podman's `network=none`
  brings loopback up (if `lo` is down, AF_INET bind to
  127.0.0.1 can fail `EADDRNOTAVAIL` and the fence change
  alone does not make loopback e2e pass — AF_UNIX is
  unaffected either way).

  The validator checks structure, the dangerous-name list,
  MASKED_EQ encoding semantics (zero mask, valueTwo bits
  outside the mask, or missing valueTwo refuse — the
  swapped-encoding defect), and the socket-domain bound:
  an executing-action (ALLOW/LOG/NOTIFY) entry naming
  `socket` or `socketpair` must name it alone and carry
  exactly one arg, `{index: 0, op: SCMP_CMP_EQ, value: 1|2}`
  with no `valueTwo` — unfiltered creation, other domains,
  other ops, extra args, and bundling other names into the
  filtered entry all refuse, in operator-supplied profiles
  too, not just the shipped one. It does NOT pin
  operator-supplied profiles to this allowlist or its SHA —
  an operator profile with unfiltered `clone` still
  validates. Residuals: busybox `mkfifo` returned ENOSYS
  in-adapter under the pre-socket profile vs C-probe
  success (probable cause: musl `mknod()` uses `SYS_mknod`,
  absent here; fail-closed); BEAM-in-box and aarch64
  enforcement unproven; `ioctl`/`prctl`/`memfd_create`/
  `execveat` allowed unfiltered; per-entry errno choice is
  not expressible in the validator.

  ## Snapshot handling (Astra High 5; R1 Highs 1, 4, Medium 6)

  `snapshot_ref` is `%{path: dir}` (or a bare path string). The path
  must resolve under `:allowed_base` with no symlink component from
  the base down. The adapter then **copies** the tree into a private
  staging directory (mode 0700) via
  `priv/sandbox/snapshot_helper.py`, exec'd with argv only
  (`spawn_executable`, no shell) as `python3 -I` (isolated mode).

  Ancestor resolution is descriptor-relative (Astra R2 High): the
  helper opens every absolute path component-by-component starting
  from a descriptor for `/`, each component relative to its parent
  dir_fd with `O_NOFOLLOW|O_DIRECTORY`, so a symlink ancestor
  refuses instead of redirecting resolution. The snapshot is
  resolved relative to the opened allowed-base descriptor, and the
  adapter pins (st_dev, inode) identity for the allowed base,
  snapshot root, staging base, and wrapper — the helper
  fstat-verifies each opened descriptor against its pin, so
  replacing an ancestor with a different real directory between
  validation and helper open also refuses. Inside the tree the
  helper fstat-validates every opened file (regular, single link,
  inode matching its lstat), streams bytes with actual-byte
  accounting, counts every entry (empty directories included)
  against `:max_snapshot_entries`, enforces a preparation deadline,
  normalizes staged modes exactly (directories 0o755, files
  0o644, or 0o755 when the source carries any execute bit;
  setuid/setgid/sticky stripped) via fchmod, fstat-verifies the
  full mode, and hashes the staged modes and copied bytes
  actually on disk — so `snapshot_hash` binds relative paths,
  file contents, and executability, not source permission bits
  (0o600 vs 0o644 sources hash identically). The container user
  (uid 10000 under `--userns=auto`, neither staged owner nor
  group) reads the workspace through the other bits; source
  modes are therefore NOT a confidentiality control inside the
  fence (Opus modes review M1, 2026-12-13): snapshot producers
  must not include secrets protected only by owner-only modes
  (`.env*`, `*.pem`, credentialed `.git/config`, tokens in
  0o700 scripts). Host exposure does not widen: the staged
  tree lives inside verified 0o700 ancestors, and the helper
  refuses a non-private destination parent. A concurrent swap to a
  symlink/hardlink therefore refuses instead of importing outside
  content. If the helper or python3 is absent the run refuses
  fail-closed (`:snapshot_helper_unavailable`); if any executable
  path chain is untrusted it refuses `:executable_untrusted`
  before executing anything. Only the copy is
  bind-mounted read-only. `snapshot_hash` is adapter-computed
  (`hash_provenance: :adapter_computed`), never caller-asserted.
  The staging base itself must be (or be created as) a non-symlink
  directory owned by the BEAM euid with no group/other permission
  bits; a symlink alias at any component — including into
  `allowed_base` — refuses.

  Staging identity handoff and ancestor trust (Astra/Neon R3 High):
  the helper returns the staged snapshot root, wrapper, and staged
  seccomp file identities from fstat on their own destination
  descriptors; the adapter never reacquires staging identity from
  a pathname. `verify-staging` re-resolves those pathnames
  descriptor-wise and proves they still name exactly the pinned
  identities (seccomp content re-hashed) at handoff, immediately
  before `podman create`, and again before `podman start`. Every
  ancestor on the staging chain (and the allowed-base, seccomp,
  and destination-parent chains) must be owned by root or the euid
  and not group/other-writable unless sticky (`:ancestor_untrusted`
  otherwise), and the seccomp profile file itself must be owned by
  root/euid and not group/other-writable — symlink-freedom alone
  does not stop a writer who controls a renameable ancestor from
  swapping the tree after the copy. Operators must lay out those
  paths accordingly (a group-writable umask layout refuses).
  Cleanup deletes the wrapper descriptor-relative through
  the helper only while its pinned identity still matches; a
  replacement tree is reported `:remove_failed`, never deleted.

  Residual pathname gaps, stated plainly: executable trust is
  verified by pathname immediately before exec (see Required
  install layout), and Podman resolves the staging bind-mount
  source and seccomp path by pathname at create time — no
  descriptor can be handed to Podman. Those pathnames live
  under the 0700 owner-only staging base with a 128-bit random
  wrapper name and a trusted ancestor chain, and identity is
  re-verified immediately before create and before start, but a
  same-euid or root writer who can rename inside the staging base
  (or swap an executable component) between the final verify and
  the exec/Podman's own open is outside the proven guarantee, as
  are POSIX ACLs granting write beyond the mode bits (not
  inspected).

  ## CPU-limit translation (Astra High 3, semantic decision)

  Slice-1 `max_cpu_ms` is a total CPU-time budget; Podman/cgroups
  enforce a CPU *rate*, not a total. Translation: `--cpus =
  max_cpu_ms / timeout_ms`, so over the wall-clock timeout the
  container can consume at most approximately `max_cpu_ms` of CPU.
  Ratios above 4.0 CPUs are refused (`:cpu_limit_too_high`) rather
  than clamped. The verified rate is reported in
  `limits_verified.cpus`; `limits_requested` keeps the original
  slice-1 limits. This is an approximation bounded by the wall
  clock, documented here and in RECEIPT.md.

  ## Pre-start verification (Astra Highs 2 and 6)

  After `podman create`, the adapter runs `podman inspect` and
  verifies — before `podman start` — network mode, cap drop/add,
  no-new-privileges, seccomp, read-only rootfs, memory/no-swap,
  pids, CPU rate, bounded tmpfs, exactly one read-only bind mount
  (the staging copy, `rprivate` propagation requested and exactly
  `rprivate` propagation evidence required — `private` is a
  downgrade without a no-submount proof, Neon R4 Medium), user
  `10000:10000`, non-host
  userns, pinned
  image, entrypoint/cmd, non-privileged, no devices, non-host
  pid/ipc modes, and **no image-defined volumes**. Any missing or
  mismatched field refuses with `:limits_unverified` and the
  container is removed; the check never starts.

  ## Start outcome (Opus High H2, 2026-12-12)

  `{:ok, receipt}` is emitted **only** for a check that provably
  ran and exited 0. After `podman start --attach` returns, and
  before cleanup removes the container, the adapter inspects it
  again and binds the client exit status to inspect `State`
  evidence (name match, `Status: "exited"`, `Running: false`,
  strict-integer `ExitCode` equal to the client status, real
  non-zero `StartedAt`/`FinishedAt`, no state error). Every
  other outcome is an error tuple carrying `cleanup`,
  `container`, `check_name`, `exit_status`, and `output_hash` —
  never a receipt, never `host_proof`, never `limits_verified`:

  - workload ran and exited non-zero:
    `{:error, {:check_failed, details}}` (including a workload
    exit 125, which inspect state distinguishes from a Podman
    client-error 125);
  - container never started (inspect state still
    configured/created/stopped with a zero `StartedAt`, whatever
    the client status — including a spurious client 0), or a
    non-zero client status with Podman's anchored
    `Error: unable to start container <id>:` diagnostic when
    inspect evidence is unavailable:
    `{:error, {:container_start_failed, details}}`;
  - run cannot be proven either way (post-start inspect
    failed/malformed, exit-code mismatch, still running,
    contradictory timestamps):
    `{:error, {:container_run_unverified, details}}`.

  Exit status alone never settles the outcome: 125 is both the
  Podman client-error convention and a legal workload exit, and
  output text alone is workload-forgeable, so the diagnostic
  text is only a fallback when inspect evidence is unavailable
  and the status is already non-zero — the error direction
  never depends on it. This supersedes the earlier
  non-zero-exit-is-a-receipt semantics, under which a Podman
  start failure (exit 125, attach socket missing, container
  never started) returned `{:ok, receipt}` with the proven
  `host_proof` label (host proofs, 2026-12-12 evening, H2).
  The post-start `State` shape is fake-modeled in tests; a host
  whose inspect shape differs fails closed
  (`:container_run_unverified`) until re-proven, never open.

  ## Receipt

  Slice-1 keys plus `limits_requested`, `limits_verified`
  (values read back from inspect), `hash_provenance`, `cleanup`
  (`%{container: ..., staging: ...}`, plus `dispatch_staging`
  when dispatch is configured), `mode`, and `host_proof`.
  A dispatch receipt additionally carries `dispatch`
  (`host`, `pinned_image`, `remote_image`, `image_id`,
  `image_binding`) and
  the distinct label
  `:owner_beta_fence_proven_z690_podman_4_9_3_dispatch` —
  same fence and host class, remote route, proven end to end
  on Z690 / Podman 4.9.3 (2026-12-13, dispatch proof with a
  digest-shifted save/load image; the recastroom check image
  itself was still rebuilding in a parallel stream, so that
  image's live-gate run remains the parent's coordinated
  poll, not a claim made here).
  The local emitted value is
  `:owner_beta_fence_proven_z690_podman_4_9_3`, precisely scoped:
  a completed create → inspect-verify → named-check → receipt →
  cleanup run, plus refusal of the SYS_ADMIN enlarged-defaults,
  omitted-`--userns=auto`, `--cgroupns=host`, and keep-id real
  inspect shapes, was proven on Z690 / Podman 4.9.3 rootless
  (2026-12-12, host proof round 3). It does **not** claim the
  microVM/customer leg (customer mode refuses by design), other
  hosts, or other Podman versions.

  Residual (F1, inode bound): Podman 4.9.3 rejects `--tmpfs
  nr_inodes` at create, so no exact tmpfs inode ceiling is
  requested. The substitute bound is the tmpfs `size=` cap plus
  the verified memory cgroup (`Memory == MemorySwap == limit`)
  charging inode/dentry slab, plus the pids limit. That assumes
  cgroup v2 kernel-memory accounting is active on the host; it
  is not an exact inode ceiling and an inode-flood host row
  remains unproven.
  """

  @behaviour Cybernetic.Sandbox

  alias Cybernetic.Sandbox
  alias Cybernetic.Sandbox.Podman.Dispatch
  alias Cybernetic.Sandbox.Podman.ExecutableTrust
  alias Cybernetic.Sandbox.Podman.PortRunner

  @user "10000:10000"
  @workdir "/workspace"
  @max_cpus 4.0
  @client_output_cap 4 * 1024 * 1024

  # Exit statuses that may carry absence evidence from
  # `podman inspect` (Neon R5 Low): 1 (generic failure) and 125
  # (the podman/docker client-error convention). Any other status
  # — 126/127 (not executable / not found), signal deaths
  # (128+signo), arbitrary codes — never settles absence, however
  # exact the diagnostic text. Real-host wording/codes are
  # host-unproven; if a real podman reports absence under another
  # code, cleanup reports unresolved `:remove_failed`, never a
  # false `:not_present` (fail-closed direction).
  @absence_exit_statuses [1, 125]

  # ------------------------------------------------------------------
  # Behaviour entry points
  # ------------------------------------------------------------------

  @impl Sandbox
  def run_check(check_name, snapshot_ref, limits) do
    run_check(check_name, snapshot_ref, limits, [])
  end

  @doc "Like `run_check/3` with per-call config opts (tests, operators)."
  def run_check(check_name, snapshot_ref, limits, opts) do
    config = Keyword.merge(Application.get_env(:cybernetic, :sandbox_podman, []), opts)
    started_at = DateTime.utc_now()

    with :ok <- Sandbox.validate_check_name(check_name),
         {:ok, limits} <- Sandbox.validate_limits(limits),
         {:ok, cfg} <- validate_config(config),
         {:ok, argv} <- fetch_check_argv(cfg, check_name),
         {:ok, cpus} <- cpu_rate(limits),
         :ok <- verify_executable_chain(cfg),
         {:ok, seccomp} <- validate_seccomp(cfg.seccomp_profile, cfg),
         {:ok, staging} <- stage_snapshot(cfg, snapshot_ref, seccomp) do
      run_staged(cfg, check_name, argv, limits, cpus, seccomp, staging, started_at)
    end
  end

  # ------------------------------------------------------------------
  # Config / mode / check / cpu validation
  # ------------------------------------------------------------------

  @config_keys [
    :mode,
    :image,
    :checks,
    :seccomp_profile,
    :allowed_base,
    :podman_path,
    :runner,
    :pids_limit,
    :tmpfs_bytes,
    :max_snapshot_bytes,
    :max_snapshot_entries,
    :staging_base,
    :client_timeout_ms,
    :snapshot_prepare_timeout_ms,
    :python_path,
    :snapshot_helper_path,
    :operator_uid,
    :operator_gid,
    :dispatch
  ]

  # Credo waiver: Sandbox config validation is a flat fail-closed checklist; every cond branch is one named
  # refusal, deliberately readable as a single list.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_config(config) do
    mode = Keyword.get(config, :mode)

    cond do
      is_nil(mode) ->
        {:error, :mode_required}

      mode == :customer ->
        {:error, :customer_mode_requires_microvm}

      mode != :owner_beta ->
        {:error, :invalid_mode}

      true ->
        image = Keyword.get(config, :image)
        checks = Keyword.get(config, :checks)
        seccomp = Keyword.get(config, :seccomp_profile)
        allowed_base = Keyword.get(config, :allowed_base)
        podman = Keyword.get(config, :podman_path, "/usr/bin/podman")

        python = Keyword.get(config, :python_path, "/usr/bin/python3")
        helper = Keyword.get(config, :snapshot_helper_path)
        # Resolved once (Astra/Neon rider review): a second read
        # could fail or differ after validation passed.
        operator = operator_ids(config)

        dispatch =
          Dispatch.validate_config(Keyword.get(config, :dispatch))

        cond do
          not Enum.all?(Keyword.keys(config), &(&1 in @config_keys)) ->
            {:error, :invalid_sandbox_config}

          not digest_pinned?(image) ->
            {:error, :image_not_digest_pinned}

          not (is_map(checks) and map_size(checks) > 0) ->
            {:error, :checks_not_configured}

          not (is_binary(seccomp) and Path.type(seccomp) == :absolute) ->
            {:error, :seccomp_profile_required}

          not (is_binary(allowed_base) and Path.type(allowed_base) == :absolute) ->
            {:error, :allowed_base_required}

          not (is_binary(podman) and Path.type(podman) == :absolute) ->
            {:error, :invalid_podman_path}

          not (is_binary(python) and Path.type(python) == :absolute) ->
            {:error, :invalid_sandbox_config}

          not (is_nil(helper) or (is_binary(helper) and Path.type(helper) == :absolute)) ->
            {:error, :invalid_sandbox_config}

          not valid_config_numbers?(config) ->
            {:error, :invalid_sandbox_config}

          not match?({:ok, _, _}, operator) ->
            {:error, :operator_identity_unavailable}

          not match?({:ok, _}, dispatch) ->
            {:error, :invalid_dispatch_config}

          true ->
            {:ok, operator_uid, operator_gid} = operator
            {:ok, dispatch} = dispatch

            {:ok,
             %{
               mode: mode,
               image: image,
               checks: checks,
               seccomp_profile: seccomp,
               allowed_base: allowed_base,
               podman_path: podman,
               runner: Keyword.get(config, :runner, PortRunner),
               pids_limit: Keyword.get(config, :pids_limit, 256),
               tmpfs_bytes: Keyword.get(config, :tmpfs_bytes, 64 * 1024 * 1024),
               max_snapshot_bytes: Keyword.get(config, :max_snapshot_bytes, 256 * 1024 * 1024),
               staging_base:
                 Keyword.get(
                   config,
                   :staging_base,
                   Path.join(
                     Path.dirname(allowed_base),
                     Path.basename(allowed_base) <> "-vaos-staging"
                   )
                 ),
               client_timeout_ms: Keyword.get(config, :client_timeout_ms, 30_000),
               max_snapshot_entries: Keyword.get(config, :max_snapshot_entries, 10_000),
               snapshot_prepare_timeout_ms:
                 Keyword.get(config, :snapshot_prepare_timeout_ms, 30_000),
               python_path: python,
               snapshot_helper_path: helper,
               operator_uid: operator_uid,
               operator_gid: operator_gid,
               dispatch: dispatch
             }}
        end
    end
  end

  defp valid_config_numbers?(config) do
    checks = [
      {:pids_limit, 256, 1, 65_536},
      {:tmpfs_bytes, 64 * 1024 * 1024, 1, 1024 * 1024 * 1024},
      {:max_snapshot_bytes, 256 * 1024 * 1024, 1, 4 * 1024 * 1024 * 1024},
      {:client_timeout_ms, 30_000, 1, 600_000},
      {:max_snapshot_entries, 10_000, 1, 1_000_000},
      {:snapshot_prepare_timeout_ms, 30_000, 1, 600_000}
    ]

    Enum.all?(checks, fn {key, default, min, max} ->
      value = Keyword.get(config, key, default)
      is_integer(value) and value >= min and value <= max
    end)
  end

  # Operator identity (IDMappings operator-UID rider, Z690
  # re-proof 2026-12-12): the host uid/gid the box user must
  # never map onto. Configured `:operator_uid`/`:operator_gid`
  # win (trusted-operator surface, like all opts); otherwise
  # derive the BEAM effective uid/gid from /proc/self/status
  # (Uid/Gid lines: real, effective, saved, fs). Neither
  # configured nor derivable refuses fail-closed
  # (:operator_identity_unavailable) — an unknown operator
  # identity is never treated as "no overlap possible".
  defp operator_ids(config) do
    uid = Keyword.fetch(config, :operator_uid)
    gid = Keyword.fetch(config, :operator_gid)

    valid? = fn
      {:ok, value} -> is_integer(value) and value >= 0
      :error -> true
    end

    cond do
      not (valid?.(uid) and valid?.(gid)) ->
        :error

      match?({:ok, _}, uid) and match?({:ok, _}, gid) ->
        {:ok, elem(uid, 1), elem(gid, 1)}

      true ->
        # Derivation needed for at least one ID: one status
        # snapshot for both (Astra R2 Low — no mixed pair).
        case File.read("/proc/self/status") do
          {:ok, status} ->
            with {:ok, derived_uid} <- derived_id(uid, status, "Uid:"),
                 {:ok, derived_gid} <- derived_id(gid, status, "Gid:") do
              {:ok, derived_uid, derived_gid}
            end

          _ ->
            :error
        end
    end
  end

  defp derived_id({:ok, value}, _status, _field), do: {:ok, value}
  defp derived_id(:error, status, field), do: proc_effective_id(status, field)

  # Strict identity record (Astra/Neon rider review): anchored
  # line, exactly one field label, exactly four non-negative
  # integer fields (real, effective, saved, fs), all four
  # equal. Repeated labels ("Uid:Uid: ...") refuse — label
  # stripping is never repeated. A BEAM running with split
  # identities (setuid/privilege-drop) has no single operator
  # identity to protect, so derivation refuses — configure
  # :operator_uid/:operator_gid explicitly for that deployment.
  defp proc_effective_id(status, field) do
    lines = Enum.filter(String.split(status, "\n"), &String.starts_with?(&1, field))

    with [line] <- lines,
         rest = binary_part(line, byte_size(field), byte_size(line) - byte_size(field)),
         tokens = String.split(rest),
         true <- length(tokens) == 4,
         ids when is_list(ids) <- parse_id_tokens(tokens),
         [id, id, id, id] <- ids do
      {:ok, id}
    else
      _ -> :error
    end
  end

  defp parse_id_tokens(tokens) do
    Enum.reduce_while(tokens, [], fn token, acc ->
      case Integer.parse(token) do
        {id, ""} when id >= 0 -> {:cont, acc ++ [id]}
        _ -> {:halt, :error}
      end
    end)
  end

  defp digest_pinned?(image) when is_binary(image) do
    # Strict OCI-ish reference: no leading dash (flag injection), no
    # transport prefixes (dir:/oci-archive:), no control chars.
    Regex.match?(
      ~r/\A[a-z0-9][a-z0-9._\-]*(:[0-9]+)?(\/[a-z0-9][a-z0-9._\-]*)+@sha256:[0-9a-f]{64}\z/,
      image
    )
  end

  defp digest_pinned?(_), do: false

  # Credo waiver: Check-argv lookup validates name, argv shape and every element type; branches are distinct
  # refusal reasons in one gate.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp fetch_check_argv(cfg, check_name) do
    key = if is_atom(check_name), do: check_name, else: nil
    argv = (key && Map.get(cfg.checks, key)) || Map.get(cfg.checks, to_string(check_name))

    cond do
      not (is_list(argv) and argv != []) ->
        {:error, :unknown_check}

      not Enum.all?(argv, &(is_binary(&1) and &1 != "" and not String.contains?(&1, <<0>>))) ->
        {:error, :invalid_check_argv}

      not String.starts_with?(hd(argv), "/") ->
        # Entrypoint must be an absolute path inside the pinned image:
        # no PATH lookup ambiguity.
        {:error, :invalid_check_argv}

      true ->
        {:ok, argv}
    end
  end

  @doc "CPU rate translation; see moduledoc. Public for tests."
  @spec cpu_rate(Sandbox.limits()) :: {:ok, float()} | {:error, :cpu_limit_too_high}
  def cpu_rate(%{max_cpu_ms: cpu_ms, timeout_ms: timeout_ms})
      when is_integer(cpu_ms) and cpu_ms > 0 and is_integer(timeout_ms) and timeout_ms > 0 do
    rate = cpu_ms / timeout_ms

    cond do
      rate > @max_cpus -> {:error, :cpu_limit_too_high}
      # Below cgroup quota granularity a rate may round to 0/unlimited.
      rate < 0.01 -> {:error, :cpu_limit_too_low}
      true -> {:ok, rate}
    end
  end

  def cpu_rate(_), do: {:error, :invalid_limits}

  # ------------------------------------------------------------------
  # Seccomp profile validation (Medium: reject allow-all)
  # ------------------------------------------------------------------

  @seccomp_max_bytes 1024 * 1024
  # 64-bit architectures only: a 32-bit/compat ABI (SCMP_ARCH_X86,
  # SCMP_ARCH_X32, SCMP_ARCH_ARM, ...) changes syscall numbering and
  # can smuggle a dangerous syscall past a name blacklist written
  # for the native ABI (Neon R2).
  @seccomp_architectures ["SCMP_ARCH_X86_64", "SCMP_ARCH_AARCH64"]
  @seccomp_top_keys ["defaultAction", "defaultErrnoRet", "archMap", "architectures", "syscalls"]

  @doc """
  Validates a seccomp profile file: must exist, parse as JSON, have
  a restrictive `defaultAction` (ERRNO/KILL family — never ALLOW,
  LOG, NOTIFY, or TRACE), 64-bit-only architectures, and a non-empty
  syscalls list. Returns its SHA-256 hex and the validated bytes.

  The file is read by the descriptor helper, never `File.read/1` on
  a pathname (Astra/Neon R2): ancestors and the final component are
  opened `O_NOFOLLOW` relative to directory descriptors, the final
  open is `O_NONBLOCK` so a FIFO cannot hang it, the descriptor is
  fstat-validated (regular file, identity pinned to the caller's
  lstat) before reading, and at most 1 MiB is
  read from that descriptor — no check-then-read race and no
  unbounded read.
  """
  @spec validate_seccomp(Path.t(), map()) ::
          {:ok, %{path: Path.t(), sha256: String.t()}} | {:error, atom()}
  @dangerous_syscalls ~w(ptrace bpf mount umount umount2 unshare setns pivot_root
    io_uring_setup io_uring_enter io_uring_register open_by_handle_at
    name_to_handle_at init_module finit_module delete_module kexec_load
    kexec_file_load reboot swapon swapoff acct quotactl nfsservctl
    create_module get_kernel_syms keyctl add_key request_key
    perf_event_open userfaultfd move_mount open_tree fsopen fsconfig
    fsmount mount_setattr clone3 seccomp process_vm_readv
    process_vm_writev landlock_create_ruleset landlock_add_rule
    landlock_restrict_self fanotify_init chroot sethostname
    setdomainname ioperm iopl modify_ldt personality sysfs _sysctl
    lookup_dcookie vm86 vm86old quotactl_fd)

  def validate_seccomp(path, cfg \\ %{}) do
    cfg =
      helper_cfg_defaults()
      |> Map.merge(Map.take(cfg, [:python_path, :snapshot_helper_path]))

    with {:ok, identity} <- seccomp_identity(path),
         {:ok, content} <- read_seccomp_bounded(cfg, path, identity),
         {:ok, profile} <- decode_seccomp_json(content),
         :ok <- check_seccomp_profile(profile) do
      {:ok, %{path: path, sha256: sha256_hex(content), content: content, identity: identity}}
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :seccomp_profile_invalid}
    end
  end

  # Pin the identity the helper must open: lstat (never follows the
  # final component) must already show a regular file within the
  # size bound. The helper re-proves type + identity on the opened
  # descriptor, so a swap between this lstat and the helper open
  # refuses instead of validating different bytes.
  defp seccomp_identity(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size} = stat} when size <= @seccomp_max_bytes ->
        {:ok, stat_identity(stat)}

      {:ok, %File.Stat{type: :regular}} ->
        {:error, :seccomp_profile_invalid}

      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :symlink_in_path}

      {:error, :enoent} ->
        {:error, :seccomp_profile_missing}

      _ ->
        {:error, :seccomp_profile_invalid}
    end
  end

  defp read_seccomp_bounded(cfg, path, identity) do
    args =
      ["read-regular", Path.expand(path), Integer.to_string(@seccomp_max_bytes)] ++
        identity_args(identity)

    # Base64 of a 1 MiB profile plus JSON framing stays under 2 MiB.
    case run_helper(cfg, args, 10_000, 2 * 1024 * 1024) do
      {:ok, %{"content_b64" => b64, "sha256" => sha}} ->
        case Base.decode64(b64) do
          {:ok, content} ->
            # Credo waiver: Seccomp read verifies hash and size bound inside the decode case; nesting
            # follows the decode-then-verify order.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if sha256_hex(content) == sha and byte_size(content) <= @seccomp_max_bytes do
              {:ok, content}
            else
              {:error, :seccomp_profile_invalid}
            end

          :error ->
            {:error, :seccomp_profile_invalid}
        end

      {:error, :snapshot_helper_unavailable} ->
        {:error, :snapshot_helper_unavailable}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp check_seccomp_profile(%{"defaultAction" => action, "syscalls" => syscalls} = profile)
       when is_list(syscalls) and syscalls != [] do
    cond do
      not Enum.all?(Map.keys(profile), &(&1 in @seccomp_top_keys)) ->
        {:error, :seccomp_profile_invalid}

      action not in ["SCMP_ACT_ERRNO", "SCMP_ACT_KILL", "SCMP_ACT_KILL_PROCESS", "SCMP_ACT_TRAP"] ->
        {:error, :seccomp_profile_allow_all}

      not valid_seccomp_architectures?(profile) ->
        {:error, :seccomp_profile_invalid}

      not Enum.all?(syscalls, &valid_syscall_entry?/1) ->
        {:error, :seccomp_profile_invalid}

      Enum.sum(Enum.map(syscalls, fn e -> length(e["names"]) end)) > 4096 ->
        {:error, :seccomp_profile_invalid}

      true ->
        :ok
    end
  end

  defp check_seccomp_profile(_), do: {:error, :seccomp_profile_invalid}

  # Credo waiver: Seccomp architecture validation enumerates the allowed arch/archMap shapes; each branch
  # refuses a distinct malformed profile form.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp valid_seccomp_architectures?(profile) do
    architectures_ok =
      case Map.fetch(profile, "architectures") do
        :error ->
          true

        {:ok, archs} ->
          is_list(archs) and archs != [] and Enum.all?(archs, &(&1 in @seccomp_architectures))
      end

    arch_map_ok =
      case Map.fetch(profile, "archMap") do
        :error ->
          true

        {:ok, entries} when is_list(entries) ->
          Enum.all?(entries, fn
            %{"architecture" => arch} = entry ->
              arch in @seccomp_architectures and
                Enum.all?(Map.keys(entry), &(&1 in ["architecture", "subArchitectures"])) and
                valid_sub_architectures?(Map.get(entry, "subArchitectures", []))

            _ ->
              false
          end)

        _ ->
          false
      end

    architectures_ok and arch_map_ok
  end

  defp valid_sub_architectures?(subs) when is_list(subs) do
    Enum.all?(subs, &(&1 in @seccomp_architectures))
  end

  defp valid_sub_architectures?(_), do: false

  # Every entry must be well-formed. Executing actions — ALLOW, and
  # LOG/NOTIFY which run the syscall after logging/notifying (Astra
  # R1 High 3) — may not name a dangerous syscall. This rejects
  # allow-all-by-enumeration profiles hiding behind a restrictive
  # defaultAction. The shipped profile is our pinned allowlist
  # (adopted 2026-12-12, bounded sockets 2026-12-13);
  # operator-supplied profiles are not allowlist-pinned here, but
  # socket creation is domain-bounded in every profile (below).
  @executing_actions ["SCMP_ACT_ALLOW", "SCMP_ACT_LOG", "SCMP_ACT_NOTIFY"]
  @seccomp_entry_keys ["names", "action", "args", "comment", "includes", "excludes"]
  # Socket creation is the one place an address family is chosen;
  # fd operations (connect/bind/listen/accept/...) cannot change
  # it, and the adapter's network=none leaves AF_INET loopback-only
  # and AF_UNIX inside the mount/net namespaces (see moduledoc).
  # So creation is bounded to AF_UNIX (1) / AF_INET (2) — never
  # AF_INET6, AF_NETLINK, AF_PACKET, or unfiltered.
  @socket_creation_syscalls ["socket", "socketpair"]
  @socket_domains [1, 2]

  # Credo waiver: Seccomp syscall-entry validation is a fail-closed allowlist predicate; branches enumerate
  # entry-shape refusals that must be audited together.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp valid_syscall_entry?(%{"names" => names, "action" => action} = entry)
       when is_list(names) and names != [] and is_binary(action) do
    # includes/excludes condition an entry on arch/caps/kernel;
    # a conditioned entry is not the entry that was validated, so
    # only absent/empty conditions verify (fail-closed).
    Enum.all?(Map.keys(entry), &(&1 in @seccomp_entry_keys)) and
      valid_seccomp_args?(Map.get(entry, "args", [])) and
      Map.get(entry, "includes", %{}) == %{} and
      Map.get(entry, "excludes", %{}) == %{} and
      Enum.all?(names, &(is_binary(&1) and Regex.match?(~r/\A[a-z0-9_]+\z/, &1))) and
      action in (@executing_actions ++
                   [
                     "SCMP_ACT_ERRNO",
                     "SCMP_ACT_KILL",
                     "SCMP_ACT_KILL_PROCESS",
                     "SCMP_ACT_TRAP"
                   ]) and
      not (action in @executing_actions and
             Enum.any?(names, &(&1 in @dangerous_syscalls))) and
      valid_socket_domain_entry?(names, action, Map.get(entry, "args", []))
  end

  defp valid_syscall_entry?(_), do: false

  # Fail-closed socket-creation bound. An executing-action entry
  # naming socket/socketpair must name it ALONE (bundling other
  # names into the filtered entry refuses — the filter's meaning
  # for the bundled names is not what was reviewed) and carry
  # exactly one arg, {index: 0, op: SCMP_CMP_EQ, value: 1|2},
  # with no valueTwo or other keys. Unfiltered creation, other
  # domains, MASKED_EQ/other ops, a filter on another index, and
  # extra args all refuse. Non-executing entries (ERRNO/KILL/...)
  # naming socket are restrictive and pass.
  defp valid_socket_domain_entry?(names, action, args) do
    # TRACE included: a seccomp-tracing parent could let the
    # syscall run (ptrace itself is dangerous-listed, but the
    # bound does not rely on that).
    if action in (@executing_actions ++ ["SCMP_ACT_TRACE"]) and
         Enum.any?(names, &(&1 in @socket_creation_syscalls)) do
      case {names, args} do
        {[name], [%{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => value} = arg]} ->
          name in @socket_creation_syscalls and value in @socket_domains and
            map_size(arg) == 3

        _ ->
          false
      end
    else
      true
    end
  end

  @seccomp_arg_ops ~w(SCMP_CMP_NE SCMP_CMP_LT SCMP_CMP_LE SCMP_CMP_EQ
                      SCMP_CMP_GE SCMP_CMP_GT SCMP_CMP_MASKED_EQ)

  # Credo waiver: Seccomp arg-filter validation enumerates index/op/value shapes per arg; one predicate
  # keeps the exact-one-arg rule auditable.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp valid_seccomp_args?(args) when is_list(args) do
    Enum.all?(args, fn
      %{"index" => index, "value" => value, "op" => op} = arg ->
        Enum.all?(Map.keys(arg), &(&1 in ["index", "value", "valueTwo", "op"])) and
          is_integer(index) and index >= 0 and index <= 5 and
          is_integer(value) and value >= 0 and
          (not Map.has_key?(arg, "valueTwo") or
             (is_integer(arg["valueTwo"]) and arg["valueTwo"] >= 0)) and
          op in @seccomp_arg_ops and
          valid_masked_eq?(op, value, Map.get(arg, "valueTwo"))

      _ ->
        false
    end)
  end

  defp valid_seccomp_args?(_), do: false

  # MASKED_EQ semantics (OCI/Podman): (arg & value) == valueTwo, so
  # `value` is the mask. A zero mask matches every argument (the
  # swapped-encoding defect host-proven 2026-12-12: mask and
  # expected result transposed, filter did nothing), and a
  # valueTwo with bits outside the mask can never match — both
  # refuse. valueTwo is required for MASKED_EQ.
  defp valid_masked_eq?("SCMP_CMP_MASKED_EQ", mask, value_two)
       when is_integer(mask) and is_integer(value_two) do
    mask != 0 and mask <= 0xFFFF_FFFF_FFFF_FFFF and
      value_two <= 0xFFFF_FFFF_FFFF_FFFF and
      Bitwise.band(value_two, Bitwise.bnot(mask)) == 0
  end

  defp valid_masked_eq?("SCMP_CMP_MASKED_EQ", _mask, _value_two), do: false
  defp valid_masked_eq?(_op, _mask, _value_two), do: true

  defp decode_json(content) do
    {:ok, :json.decode(content)}
  rescue
    _ -> {:error, :seccomp_profile_invalid}
  end

  # Seccomp profiles are decoded with duplicate keys refused
  # (Opus review 2026-12-13): OTP :json keeps the FIRST duplicate
  # key, Go encoding/json (Podman) keeps the LAST, so
  # {"names":["read"],"names":["socket"]} would validate as read
  # and execute as unfiltered socket. Case-variant keys are
  # already refused by the entry/top key allowlists.
  defp decode_seccomp_json(content) do
    decoders = %{
      object_start: fn _old -> %{} end,
      object_push: fn key, value, acc ->
        if Map.has_key?(acc, key) do
          throw(:duplicate_json_key)
        else
          Map.put(acc, key, value)
        end
      end,
      object_finish: fn acc, old -> {acc, old} end
    }

    case :json.decode(content, :null, decoders) do
      {profile, _acc, rest} when is_map(profile) ->
        if String.trim(rest) == "" do
          {:ok, profile}
        else
          {:error, :seccomp_profile_invalid}
        end

      _ ->
        {:error, :seccomp_profile_invalid}
    end
  rescue
    _ -> {:error, :seccomp_profile_invalid}
  catch
    :throw, :duplicate_json_key -> {:error, :seccomp_profile_invalid}
  end

  # ------------------------------------------------------------------
  # Snapshot staging (High 5)
  # ------------------------------------------------------------------

  defp stage_snapshot(cfg, snapshot_ref, seccomp) do
    path =
      case snapshot_ref do
        %{path: p} when is_binary(p) -> p
        p when is_binary(p) -> p
        _ -> nil
      end

    if is_nil(path) or Path.type(path) != :absolute do
      {:error, :invalid_snapshot_ref}
    else
      with {:ok, base, base_identity} <- canonical_dir(cfg.allowed_base),
           {:ok, source, source_identity} <- canonical_under(base, path),
           :ok <- check_staging_separation(base, cfg.staging_base),
           {:ok, staging_base, staging_identity} <-
             ensure_staging_base(cfg, cfg.staging_base) do
        copy_to_staging(
          cfg,
          %{path: source, identity: source_identity, base: base, base_identity: base_identity},
          %{path: staging_base, identity: staging_identity},
          seccomp
        )
      end
    end
  end

  # Directory/file identity pinned across the helper boundary:
  # {major_device, inode} from File.Stat, where Erlang's
  # major_device is the raw st_dev, matches the helper's
  # (st_dev, st_ino) fstat identity.
  defp stat_identity(%File.Stat{} = stat) do
    {stat.major_device, stat.inode}
  end

  defp identity_args({dev, ino}) do
    [Integer.to_string(dev), Integer.to_string(ino)]
  end

  # Helper-returned identity, taken from fstat on the destination
  # descriptor itself (Astra R3 High). A missing/malformed identity
  # refuses: staging identity is never reacquired from a pathname.
  defp result_identity(%{"dev" => dev, "ino" => ino})
       when is_integer(dev) and dev >= 0 and is_integer(ino) and ino > 0 do
    {:ok, {dev, ino}}
  end

  defp result_identity(_), do: {:error, :snapshot_copy_failed}

  # Staged root mode is normalized to exactly 0o755 by the
  # helper; anything else is a helper that did not apply the
  # declared mode policy (Opus modes review L4).
  defp result_mode(%{"mode" => 0o755}), do: {:ok, 0o755}

  defp result_mode(_), do: {:error, :snapshot_copy_failed}

  # Helper-reported staged size, bound-checked against the
  # configured caps. Dispatch cache accounting and the
  # remote verify's exact entries/bytes comparison ride on
  # these; a helper that omits or inflates them refuses.
  defp result_size(%{"bytes" => bytes, "entries" => entries}, cfg)
       when is_integer(bytes) and is_integer(entries) and bytes >= 0 and entries >= 0 do
    if bytes <= cfg.max_snapshot_bytes and entries <= cfg.max_snapshot_entries do
      {:ok, bytes, entries}
    else
      {:error, :snapshot_copy_failed}
    end
  end

  defp result_size(_, _cfg), do: {:error, :snapshot_copy_failed}

  # Staging must not live inside (or contain) allowed_base, or a
  # caller could stage another job's staging copy.
  defp check_staging_separation(base, staging_base) do
    staging = Path.expand(staging_base)

    if staging == base or String.starts_with?(staging, base <> "/") or
         String.starts_with?(base, staging <> "/") do
      {:error, :staging_base_not_separate}
    else
      :ok
    end
  end

  # The helper validates-or-creates the staging base descriptor-side:
  # every ancestor and the final component are opened component-wise
  # relative to directory descriptors with O_NOFOLLOW (Astra R2
  # High), must be a directory owned by the BEAM euid with no
  # group/other bits; creation is mkdir 0700 + fchmod. The returned
  # identity pins the base for the wrapper creation that follows.
  # The Elixir symlink walk remains as a first refusal, but the
  # descriptor walk is the mechanism that cannot be redirected.
  defp ensure_staging_base(cfg, path) do
    expanded = Path.expand(path)

    if symlink_component?(Path.dirname(expanded)) do
      {:error, :symlink_in_path}
    else
      with {:ok, result} <- run_helper(cfg, ["ensure-private-dir", expanded], 10_000),
           {:ok, identity} <- result_identity(result) do
        {:ok, expanded, identity}
      end
    end
  end

  # Canonicalize an existing directory, refusing symlink components.
  # Returns the identity the helper must re-prove on its descriptor.
  defp canonical_dir(path) do
    expanded = Path.expand(path)

    if symlink_component?(expanded) do
      {:error, :symlink_in_path}
    else
      case File.lstat(expanded) do
        {:ok, %File.Stat{type: :directory} = stat} ->
          {:ok, expanded, stat_identity(stat)}

        _ ->
          {:error, :allowed_base_invalid}
      end
    end
  end

  defp canonical_under(base, path) do
    expanded = Path.expand(path)

    cond do
      expanded == base ->
        {:error, :snapshot_not_under_allowed_base}

      not String.starts_with?(expanded, base <> "/") ->
        {:error, :snapshot_not_under_allowed_base}

      symlink_component?(Path.dirname(expanded)) ->
        {:error, :symlink_in_path}

      true ->
        case File.lstat(expanded) do
          {:ok, %File.Stat{type: :symlink}} -> {:error, :symlink_in_path}
          {:ok, %File.Stat{type: :directory} = stat} -> {:ok, expanded, stat_identity(stat)}
          _ -> {:error, :snapshot_not_found}
        end
    end
  end

  defp symlink_component?(path) do
    parts = Path.split(path)

    {_acc, found} =
      Enum.reduce(parts, {"", false}, fn part, {acc, found} ->
        current = if acc == "", do: part, else: Path.join(acc, part)

        # Fail closed: only a successful lstat of a non-symlink
        # clears a component; the root "/" is the sole exception.
        is_link =
          case File.lstat(current) do
            {:ok, %File.Stat{type: :symlink}} -> true
            {:ok, _} -> false
            {:error, _} -> current != "/"
          end

        {current, found or is_link}
      end)

    found
  end

  # Wrapper dir (0700, 128-bit random name, created by the helper
  # relative to the pinned staging-base descriptor) holds snapshot/
  # (the only mounted tree) and seccomp.json. The seccomp profile is
  # staged by the helper's descriptor copy (bounded, O_NOFOLLOW,
  # identity-pinned source; O_EXCL 0600 in the pinned wrapper) and
  # its staged SHA-256 must equal the validated hash — a path swap
  # after validation therefore refuses instead of changing the
  # loaded profile. No Elixir pathname write remains in staging.
  #
  # Identity handoff (Astra R3 High): wrapper, staged snapshot root,
  # and staged seccomp identities all come from the helper's fstat
  # on the destination descriptors. The adapter then runs
  # verify-staging, which re-resolves the pathnames descriptor-wise
  # under a trusted ancestor chain and proves they still name those
  # exact objects before the staging map is handed on. On any
  # failure after wrapper creation, the wrapper is removed
  # descriptor-relative by pinned identity — never by pathname
  # recursive delete, which would delete a replacement tree.
  defp copy_to_staging(cfg, source, staging_base, seccomp) do
    name = "vaos-sbx-stage-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    wrapper = Path.join(staging_base.path, name)
    staging = Path.join(wrapper, "snapshot")
    seccomp_path = Path.join(wrapper, "seccomp.json")

    with {:ok, wrapper_result} <-
           run_helper(
             cfg,
             ["make-private-dir", staging_base.path, name] ++
               identity_args(staging_base.identity),
             10_000
           ),
         {:ok, wrapper_identity} <- result_identity(wrapper_result) do
      staging_info = %{
        path: staging,
        wrapper: wrapper,
        wrapper_name: name,
        wrapper_identity: wrapper_identity,
        staging_base_path: staging_base.path,
        staging_base_identity: staging_base.identity,
        seccomp_path: seccomp_path,
        seccomp_sha256: seccomp.sha256
      }

      result =
        with {:ok, seccomp_identity} <-
               stage_seccomp(cfg, seccomp, wrapper, wrapper_identity),
             {:ok, %{"hash" => hash} = copy_result} <-
               helper_copy(cfg, source.path, staging,
                 source_identity: source.identity,
                 dest_parent_identity: wrapper_identity,
                 base: source.base,
                 base_identity: source.base_identity
               ),
             {:ok, snapshot_identity} <- result_identity(copy_result),
             {:ok, snapshot_mode} <- result_mode(copy_result),
             {:ok, snapshot_bytes, snapshot_entries} <-
               result_size(copy_result, cfg) do
          info =
            Map.merge(staging_info, %{
              hash: hash,
              snapshot_identity: snapshot_identity,
              snapshot_mode: snapshot_mode,
              snapshot_bytes: snapshot_bytes,
              snapshot_entries: snapshot_entries,
              seccomp_identity: seccomp_identity
            })

          case verify_staging(cfg, info) do
            :ok -> {:ok, info}
            {:error, reason} -> {:error, reason}
          end
        end

      case result do
        {:ok, _} = ok ->
          ok

        {:error, reason} ->
          _ = remove_staging(cfg, staging_info)
          {:error, reason}
      end
    end
  end

  defp stage_seccomp(cfg, seccomp, wrapper, wrapper_identity) do
    args =
      [
        "copy-regular",
        Path.expand(seccomp.path),
        wrapper,
        "seccomp.json",
        Integer.to_string(@seccomp_max_bytes)
      ] ++ identity_args(seccomp.identity) ++ identity_args(wrapper_identity)

    case run_helper(cfg, args, 10_000) do
      {:ok, %{"sha256" => sha, "mode" => 0o600} = result} when sha == seccomp.sha256 ->
        result_identity(result)

      {:ok, _} ->
        {:error, :seccomp_profile_invalid}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Re-prove the staging handoff against the helper-returned
  # identities (Astra R3 High): trusted ancestors, pinned base /
  # wrapper / snapshot / seccomp identities, snapshot staged mode,
  # seccomp 0600 single-link content re-hashed from its descriptor.
  # Run at handoff, immediately before create, and before start.
  defp verify_staging(cfg, staging) do
    args =
      ["verify-staging", staging.staging_base_path, staging.wrapper_name] ++
        identity_args(staging.staging_base_identity) ++
        identity_args(staging.wrapper_identity) ++
        identity_args(staging.snapshot_identity) ++
        [Integer.to_string(staging.snapshot_mode)] ++
        identity_args(staging.seccomp_identity) ++
        [staging.seccomp_sha256]

    case run_helper(cfg, args, 10_000) do
      {:ok, %{"ok" => true}} -> :ok
      {:error, reason} -> {:error, reason}
      _ -> {:error, :staging_identity_mismatch}
    end
  end

  # Descriptor-relative wrapper removal by pinned identity (Astra
  # R3 High). A wrapper whose identity no longer matches is left
  # untouched and reported :remove_failed — cleanup never deletes
  # whatever replacement tree now sits at the pathname.
  defp remove_staging(cfg, staging) do
    args =
      ["remove-private-tree", staging.staging_base_path, staging.wrapper_name] ++
        identity_args(staging.staging_base_identity) ++
        identity_args(staging.wrapper_identity) ++
        [Integer.to_string(cfg.max_snapshot_entries + 16)]

    case run_helper(cfg, args, cfg.snapshot_prepare_timeout_ms + 5_000) do
      {:ok, %{"ok" => true}} -> :removed
      _ -> :remove_failed
    end
  end

  @max_snapshot_depth 32

  @doc """
  Descriptor-based snapshot copy via the priv helper. Public for
  race/regression tests. `opts`: `:max_bytes`, `:max_entries`,
  `:prepare_timeout_ms`, `:python_path`, `:snapshot_helper_path`.
  The returned `identity`/`mode` are the staged root's, from fstat
  on the helper's destination descriptor (Astra R3 High) — the
  identity the returned hash belongs to.
  """
  @spec copy_snapshot(Path.t(), Path.t(), keyword()) ::
          {:ok,
           %{
             hash: String.t(),
             bytes: non_neg_integer(),
             entries: non_neg_integer(),
             identity: {non_neg_integer(), pos_integer()},
             mode: non_neg_integer()
           }}
          | {:error, atom()}
  def copy_snapshot(source, dest, opts \\ []) do
    cfg = %{
      max_snapshot_bytes: Keyword.get(opts, :max_bytes, 256 * 1024 * 1024),
      max_snapshot_entries: Keyword.get(opts, :max_entries, 10_000),
      snapshot_prepare_timeout_ms: Keyword.get(opts, :prepare_timeout_ms, 30_000),
      python_path: Keyword.get(opts, :python_path, helper_cfg_defaults().python_path),
      snapshot_helper_path:
        Keyword.get(opts, :snapshot_helper_path, helper_cfg_defaults().snapshot_helper_path)
    }

    with {:ok, source_identity} <- dir_identity(source),
         {:ok, dest_parent_identity} <- dir_identity(Path.dirname(Path.expand(dest))),
         {:ok, %{"hash" => hash, "bytes" => bytes, "entries" => entries} = result} <-
           helper_copy(cfg, Path.expand(source), Path.expand(dest),
             source_identity: source_identity,
             dest_parent_identity: dest_parent_identity
           ),
         {:ok, identity} <- result_identity(result),
         {:ok, mode} <- result_mode(result) do
      {:ok, %{hash: hash, bytes: bytes, entries: entries, identity: identity, mode: mode}}
    end
  end

  defp dir_identity(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory} = stat} -> {:ok, stat_identity(stat)}
      {:ok, %File.Stat{type: :symlink}} -> {:error, :symlink_in_path}
      _ -> {:error, :snapshot_not_found}
    end
  end

  # The helper resolves src (via the pinned allowed-base descriptor
  # when given) and the destination parent component-by-component
  # from "/" with O_NOFOLLOW, and fstat-verifies both pinned
  # identities before copying (Astra R2 High).
  defp helper_copy(cfg, source, dest, pins) do
    args =
      [
        "copy",
        source,
        dest,
        Integer.to_string(cfg.max_snapshot_bytes),
        Integer.to_string(cfg.max_snapshot_entries),
        Integer.to_string(@max_snapshot_depth),
        Integer.to_string(cfg.snapshot_prepare_timeout_ms)
      ] ++
        identity_args(Keyword.fetch!(pins, :source_identity)) ++
        identity_args(Keyword.fetch!(pins, :dest_parent_identity)) ++
        case Keyword.get(pins, :base) do
          nil -> []
          base -> [base] ++ identity_args(Keyword.fetch!(pins, :base_identity))
        end

    run_helper(cfg, args, cfg.snapshot_prepare_timeout_ms + 5_000)
  end

  # Executable trust chain (Astra/Neon R4 High), verified in
  # Elixir before ANY host execution in a run: podman binary,
  # python interpreter, and the selected helper script, each with
  # every ancestor root/euid-owned and not group/other-writable
  # (no sticky exception). The helper cannot authenticate itself,
  # so this gate precedes the first helper invocation (seccomp
  # read) as well as podman create.
  defp verify_executable_chain(cfg) do
    with {:ok, _podman} <- verify_executable(cfg.podman_path),
         {:ok, _python} <- verify_executable(cfg.python_path),
         {:ok, _helper} <- trusted_helper_path(cfg) do
      verify_dispatch_trust(cfg)
    end
  end

  # Dispatch (default off): ssh/scp executable chains and the
  # operator SSH config / pinned known_hosts files join the
  # pre-execution trust gate, before any staging or transfer.
  defp verify_dispatch_trust(cfg) do
    case Map.get(cfg, :dispatch) do
      nil -> :ok
      dispatch -> Dispatch.verify_local_trust(dispatch)
    end
  end

  # Operator-configured helper/interpreter locations apply to the
  # public validate_seccomp/copy_snapshot entry points too, not
  # only run_check: the trusted install layout is configured once
  # in `config :cybernetic, :sandbox_podman`.
  defp helper_cfg_defaults do
    app = Application.get_env(:cybernetic, :sandbox_podman, [])

    %{
      python_path: Keyword.get(app, :python_path, "/usr/bin/python3"),
      snapshot_helper_path: Keyword.get(app, :snapshot_helper_path)
    }
  end

  # Returns the canonical path to execute (Astra/Neon R5 High):
  # symlink components are resolved with kernel semantics during
  # verification, and callers spawn/read the canonical path, not
  # the configured one.
  defp verify_executable(path) do
    case ExecutableTrust.verify_canonical(path) do
      {:ok, canonical} -> {:ok, canonical}
      {:error, :not_found} -> {:error, :executable_not_found}
      {:error, :untrusted} -> {:error, :executable_untrusted}
    end
  end

  # Helper selection + trust. An explicit :snapshot_helper_path is
  # used as-is, never falling back to another script; otherwise
  # the first existing candidate (app priv, then dev-tree relative)
  # is selected. Either way the selected script's full chain must
  # verify before it is executed — an untrusted candidate refuses
  # instead of falling through to a different script.
  defp trusted_helper_path(cfg) do
    case helper_path(cfg) do
      {:ok, helper} ->
        case ExecutableTrust.verify_canonical(helper, :script) do
          {:ok, canonical} -> {:ok, canonical}
          {:error, :not_found} -> {:error, :snapshot_helper_unavailable}
          {:error, :untrusted} -> {:error, :executable_untrusted}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Runs the priv helper with argv only through PortRunner
  # (spawn_executable; never the injectable podman runner, so a fake
  # runner in tests cannot fake the copy). The interpreter runs in
  # isolated mode (`-I`: no PYTHONPATH, user site-packages, or cwd
  # on sys.path — Neon R2). Interpreter and helper chains are
  # trust-verified before spawn (Astra/Neon R4 High; PortRunner
  # re-verifies the interpreter). Fail-closed if python3 or the
  # helper script is absent or untrusted. Helper stdout is
  # byte-capped by PortRunner.
  defp run_helper(cfg, args, timeout_ms, max_output_bytes \\ 65_536) do
    with {:ok, python} <- verify_executable(cfg.python_path),
         {:ok, helper} <- trusted_helper_path(cfg) do
      case PortRunner.run([python, "-I", helper] ++ args,
             timeout_ms: timeout_ms,
             max_output_bytes: max_output_bytes
           ) do
        {:ok, %{exit_status: 0, output: output}} -> decode_helper_ok(output)
        {:ok, %{output: output}} -> decode_helper_error(output)
        {:error, :executable_not_found} -> {:error, :snapshot_helper_unavailable}
        {:error, :executable_untrusted} -> {:error, :executable_untrusted}
        {:error, :timeout} -> {:error, :snapshot_prepare_timeout}
        {:error, _} -> {:error, :snapshot_copy_failed}
      end
    end
  end

  defp helper_path(cfg) do
    if cfg.snapshot_helper_path do
      # Explicit operator path: no fallback (see moduledoc).
      if File.regular?(cfg.snapshot_helper_path) do
        {:ok, cfg.snapshot_helper_path}
      else
        {:error, :snapshot_helper_unavailable}
      end
    else
      app_priv =
        try do
          Application.app_dir(:cybernetic, ["priv", "sandbox", "snapshot_helper.py"])
        rescue
          _ -> nil
        end

      candidates =
        [
          app_priv,
          Path.expand("../../../priv/sandbox/snapshot_helper.py", __DIR__)
        ]
        |> Enum.reject(&is_nil/1)

      case Enum.find(candidates, &File.regular?/1) do
        nil -> {:error, :snapshot_helper_unavailable}
        path -> {:ok, path}
      end
    end
  rescue
    _ -> {:error, :snapshot_helper_unavailable}
  end

  @helper_errors %{
    "snapshot_not_found" => :snapshot_not_found,
    "snapshot_contains_symlink" => :snapshot_contains_symlink,
    "snapshot_contains_hardlink" => :snapshot_contains_hardlink,
    "snapshot_contains_special_file" => :snapshot_contains_special_file,
    "snapshot_too_large" => :snapshot_too_large,
    "snapshot_too_many_entries" => :snapshot_too_many_entries,
    "snapshot_too_deep" => :snapshot_too_deep,
    "snapshot_prepare_timeout" => :snapshot_prepare_timeout,
    "snapshot_changed_during_copy" => :snapshot_changed_during_copy,
    "snapshot_copy_failed" => :snapshot_copy_failed,
    "staging_base_invalid" => :staging_base_invalid,
    "ancestor_untrusted" => :ancestor_untrusted,
    "staging_identity_mismatch" => :staging_identity_mismatch,
    "staging_remove_failed" => :staging_remove_failed,
    "symlink_in_path" => :symlink_in_path,
    "seccomp_profile_invalid" => :seccomp_profile_invalid,
    "seccomp_profile_missing" => :seccomp_profile_missing
  }

  defp decode_helper_ok(output) do
    case decode_json(output) do
      {:ok, %{"ok" => true} = result} -> {:ok, result}
      _ -> {:error, :snapshot_copy_failed}
    end
  end

  defp decode_helper_error(output) do
    case decode_json(output) do
      {:ok, %{"error" => error}} ->
        {:error, Map.get(@helper_errors, error, :snapshot_copy_failed)}

      _ ->
        {:error, :snapshot_copy_failed}
    end
  end

  # ------------------------------------------------------------------
  # Create → inspect/verify → start → cleanup
  # ------------------------------------------------------------------

  defp run_staged(cfg, check_name, argv, limits, cpus, seccomp, staging, started_at) do
    # 128-bit random name with a dedicated prefix: accidental name
    # collision with an unrelated container is negligible (not
    # impossible — Astra R3), and cleanup only ever removes this
    # preallocated name.
    container = "vaos-sbx-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    # Dispatch (default off): bind the image identity across
    # hosts and stage the snapshot + seccomp into a disposable
    # remote wrapper, hash-re-verified remotely, before any
    # create is submitted. A prepare failure creates nothing:
    # container absence is settled locally, remote wrapper
    # cleanup accounts for whatever prepare proved.
    case prepare_dispatch(cfg, staging) do
      {:ok, cfg, staging} ->
        run_staged_prepared(
          cfg,
          container,
          check_name,
          argv,
          limits,
          {cpus, seccomp},
          staging,
          started_at
        )

      {:error, reason, staging} ->
        cleanup = cleanup_all(cfg, container, staging, container_not_created: true)
        {:error, {reason, %{cleanup: cleanup, container: container}}}
    end
  end

  defp prepare_dispatch(cfg, staging) do
    case Map.get(cfg, :dispatch) do
      nil ->
        {:ok, cfg, staging}

      _dispatch ->
        case Dispatch.prepare(cfg, staging) do
          {:ok, staging} ->
            # Create/inspect bind the remote digest reference
            # derived from the same image config Id; the pinned
            # reference rides in staging.dispatch for the receipt.
            {:ok, %{cfg | image: staging.dispatch.remote_image}, staging}

          {:error, reason, staging} ->
            {:error, reason, staging}
        end
    end
  end

  defp run_staged_prepared(
         cfg,
         container,
         check_name,
         argv,
         limits,
         {cpus, seccomp},
         staging,
         started_at
       ) do
    seccomp = %{seccomp | path: staging.seccomp_path}
    create_argv = build_create_args(cfg, container, staging.path, argv, limits, cpus, seccomp)

    # Podman ingestion point (Astra R3 High): re-prove the staging
    # identities under a trusted ancestor chain immediately before
    # handing the pathnames to Podman. Create has not been
    # submitted yet, so container absence here is settled.
    case verify_staging(cfg, staging) do
      {:error, reason} ->
        cleanup = cleanup_all(cfg, container, staging)
        {:error, {reason, %{cleanup: cleanup, container: container}}}

      :ok ->
        case client(cfg, create_argv) do
          {:ok, %{exit_status: 0}} ->
            verify_and_run(
              cfg,
              container,
              check_name,
              argv,
              limits,
              {cpus, seccomp},
              staging,
              started_at
            )

          {:ok, %{exit_status: _}} ->
            # Create completed with failure: completion is settled,
            # so exact absence evidence may be believed.
            cleanup = cleanup_all(cfg, container, staging)
            {:error, {:container_create_failed, %{cleanup: cleanup}}}

          {:error, :executable_not_found} ->
            # Create never ran: completion is settled. (Every other
            # runner error, including :spawn_failed, may mask a
            # process that did run, so it stays unsettled below.)
            cleanup = cleanup_all(cfg, container, staging)
            {:error, {:executable_not_found, %{cleanup: cleanup}}}

          {:error, reason} ->
            # Client killed/unknown completion (timeout, output cap,
            # or any other runner error): the create may still
            # commit server-side after cleanup polls (Astra/Neon R3
            # Medium). Cleanup retries removal so a late-appearing
            # container is removed, but exhausted absence polls are
            # unresolved — reported :remove_failed, never settled
            # :not_present.
            cleanup = cleanup_all(cfg, container, staging, create_unsettled: true)
            {:error, {reason, %{cleanup: cleanup}}}
        end
    end
  end

  defp verify_and_run(
         cfg,
         container,
         check_name,
         argv,
         limits,
         {cpus, seccomp},
         staging,
         started_at
       ) do
    expected = %{
      container: container,
      image: cfg.image,
      argv: argv,
      staging_path: staging.path,
      seccomp_path: seccomp.path,
      memory_bytes: limits.max_memory_bytes,
      pids_limit: cfg.pids_limit,
      tmpfs_bytes: cfg.tmpfs_bytes,
      cpus: cpus,
      # Dispatch: IDMappings are verified against the remote
      # operator identity and the container's image Id against
      # the cross-host bound config Id. Local runs keep the
      # BEAM-derived operator identity and no image-Id check
      # (the pinned digest reference is the local binding).
      operator_uid:
        if(cfg.dispatch, do: cfg.dispatch.remote_operator_uid, else: cfg.operator_uid),
      operator_gid:
        if(cfg.dispatch, do: cfg.dispatch.remote_operator_gid, else: cfg.operator_gid),
      image_id: if(cfg.dispatch, do: staging.dispatch.image_id),
      timeout_seconds: if(cfg.dispatch, do: dispatch_timeout_seconds(limits))
    }

    with {:ok, inspect} <- inspect_container(cfg, container),
         {:ok, verified} <- verify_inspect(inspect, expected),
         :ok <- recheck_staging(cfg, staging) do
      start_and_collect(cfg, container, check_name, limits, staging, started_at, verified)
    else
      {:error, reason} ->
        cleanup = cleanup_all(cfg, container, staging)
        {:error, {reason, %{cleanup: cleanup, container: container}}}
    end
  end

  # Before start, re-prove the full staging handoff (wrapper,
  # snapshot root, seccomp identity + content, trusted ancestors)
  # against the helper-returned identities — never a pathname
  # reacquisition (Astra R3 High).
  defp recheck_staging(cfg, staging) do
    case verify_staging(cfg, staging) do
      :ok ->
        # Dispatch reason passes through distinctly (Opus
        # L3): a transport failure is infra, not a changed
        # snapshot, and the evidence should say so.
        recheck_dispatch_staging(cfg, staging)

      {:error, _reason} ->
        {:error, :snapshot_changed_before_start}
    end
  end

  # Dispatch: the remote tree hash + seccomp hash are
  # re-proven immediately before start, exactly as the local
  # staging identity is.
  defp recheck_dispatch_staging(cfg, staging) do
    case Map.get(cfg, :dispatch) do
      nil -> :ok
      _dispatch -> Dispatch.verify_remote(cfg, staging)
    end
  end

  # Credo waiver: Start/collect orchestrates run, outcome classification, re-verify and cleanup; branches
  # are the distinct settled/unsettled outcomes.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp start_and_collect(cfg, container, check_name, limits, staging, started_at, verified) do
    start_argv = [cfg.podman_path, "start", "--attach", container]

    result =
      run_client(cfg, start_argv,
        timeout_ms: limits.timeout_ms,
        max_output_bytes: limits.max_output_bytes
      )

    case result do
      {:ok, %{exit_status: status, output: output}}
      when is_integer(status) and is_binary(output) ->
        # Opus High H2: the client exit status alone settles
        # nothing — 125 is both Podman's client-error convention
        # and a legal workload exit, and a start failure must
        # never surface as an {:ok, receipt} with the proven
        # host_proof label. Classify against post-start inspect
        # State BEFORE cleanup removes the evidence; only a
        # provably-ran exit 0 earns a receipt. Every other
        # outcome is an error whose details carry no host_proof
        # and no limits_verified.
        outcome = classify_start_outcome(cfg, container, status, output)

        # Dispatch (Opus M4): the remote tree is hash-re-verified
        # after the run, before cleanup and before any receipt —
        # a tree swapped mid-run by another process as the
        # remote operator downgrades the run to unverified
        # instead of receipting it.
        outcome =
          if outcome == :completed and Map.get(cfg, :dispatch) do
            # Credo waiver: Post-run remote re-verify is nested inside the completed-and-dispatch guard by
            # construction.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            case Dispatch.verify_remote(cfg, staging) do
              :ok -> :completed
              {:error, _} -> {:error, :container_run_unverified}
            end
          else
            outcome
          end

        cleanup = cleanup_all(cfg, container, staging)

        case outcome do
          :completed ->
            receipt = %{
              check_name: check_name,
              exit_status: status,
              output_hash: sha256_hex(output),
              limits_applied: limits,
              limits_requested: limits,
              limits_verified: verified,
              snapshot_hash: staging.hash,
              hash_provenance: :adapter_computed,
              image_digest: verified.image_digest,
              mode: cfg.mode,
              host_proof: host_proof_label(cfg),
              cleanup: cleanup,
              started_at: started_at,
              finished_at: DateTime.utc_now()
            }

            {:ok, put_dispatch_receipt(receipt, cfg, staging)}

          {:error, reason} ->
            {:error,
             {reason,
              %{
                cleanup: cleanup,
                container: container,
                check_name: check_name,
                exit_status: status,
                output_hash: sha256_hex(output)
              }}}
        end

      {:ok, _malformed} ->
        # Runner contract violation (no integer status / binary
        # output): nothing about the run is proven. Fail closed
        # instead of raising or receipting.
        cleanup = cleanup_all(cfg, container, staging)

        {:error,
         {:container_run_unverified,
          %{cleanup: cleanup, container: container, check_name: check_name}}}

      {:error, reason} when reason in [:timeout, :output_too_large] ->
        # Kill the container itself, not just the attach client, then
        # remove it. Cleanup outcome travels with the error (High 7).
        _ = client(cfg, [cfg.podman_path, "kill", container])
        cleanup = cleanup_all(cfg, container, staging)
        {:error, {reason, %{cleanup: cleanup, container: container}}}

      {:error, reason} ->
        cleanup = cleanup_all(cfg, container, staging)
        {:error, {reason, %{cleanup: cleanup, container: container}}}
    end
  end

  # The dispatch receipt label is distinct from the local one:
  # same fence, same proven host class, different route — the
  # receipt must not claim a local run that never happened.
  defp host_proof_label(cfg) do
    if Map.get(cfg, :dispatch) do
      :owner_beta_fence_proven_z690_podman_4_9_3_dispatch
    else
      :owner_beta_fence_proven_z690_podman_4_9_3
    end
  end

  defp put_dispatch_receipt(receipt, cfg, staging) do
    if Map.get(cfg, :dispatch) do
      dispatch = %{
        host: staging.dispatch.host,
        pinned_image: staging.dispatch.pinned_image,
        remote_image: staging.dispatch.remote_image,
        image_id: staging.dispatch.image_id,
        image_binding: staging.dispatch.image_binding
      }

      dispatch =
        case staging.dispatch.cache do
          %{outcome: outcome} = cache when not is_nil(outcome) ->
            Map.put(dispatch, :cache, %{
              status: outcome,
              snapshot_hash: staging.hash,
              evicted: cache.evicted,
              cache_entries: cache.cache_entries,
              cache_bytes: cache.cache_bytes
            })

          _other ->
            dispatch
        end

      Map.put(receipt, :dispatch, dispatch)
    else
      receipt
    end
  end

  # Start-outcome classification (Opus High H2). Evidence order:
  # post-start inspect State first (it distinguishes a workload
  # exit 125 from a Podman client-error 125, and a never-started
  # container from both); Podman's anchored start diagnostic
  # only as a fallback when inspect evidence is unavailable or
  # inconclusive AND the client status is already non-zero, so
  # workload-forged output text can never flip an outcome from
  # error to ok — at worst it mislabels one error reason as
  # another. Anything unproven is :container_run_unverified,
  # never a receipt.
  # Credo waiver: Start-outcome classification enumerates inspect evidence combinations; each branch maps
  # one evidence shape to one fail-closed outcome.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp classify_start_outcome(cfg, container, status, output) do
    case inspect_container(cfg, container) do
      {:ok, inspect} ->
        cond do
          ran_and_exited?(inspect, container, status) ->
            # Credo waiver: Exit-status split sits inside the ran-and-exited cond branch; nesting mirrors
            # the evidence decision tree.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if status == 0, do: :completed, else: {:error, :check_failed}

          never_started?(inspect, container) ->
            {:error, :container_start_failed}

          status != 0 and start_error_output?(output) ->
            {:error, :container_start_failed}

          true ->
            {:error, :container_run_unverified}
        end

      {:error, _inspect_unavailable} ->
        if status != 0 and start_error_output?(output) do
          {:error, :container_start_failed}
        else
          {:error, :container_run_unverified}
        end
    end
  end

  # Positive ran-and-exited evidence: this exact container,
  # terminal exited state, not running, strict-integer ExitCode
  # bound to the client status, real StartedAt/FinishedAt in
  # order, and no state error. Missing/malformed/contradictory
  # fields are not evidence (same strict rule as verify_inspect).
  defp ran_and_exited?(inspect, container, status) do
    with true <- name_verified?(inspect, container),
         %{} = state <- Map.get(inspect, "State"),
         true <- state["Status"] == "exited",
         true <- state["Running"] == false,
         true <- strict_int?(state["ExitCode"], status),
         true <- Map.get(state, "Error", "") in ["", nil, :null],
         %DateTime{} = started <- parse_state_time(state["StartedAt"]),
         %DateTime{} = finished <- parse_state_time(state["FinishedAt"]),
         true <- started.year > 1 and finished.year > 1,
         true <- DateTime.compare(finished, started) != :lt do
      true
    else
      _ -> false
    end
  end

  # Positive never-started evidence: this exact container still
  # in a pre-run status with a zero/absent StartedAt (Podman's
  # zero time is 0001-01-01T00:00:00Z). An exited/running status
  # or a real StartedAt contradicts it and falls through to
  # unverified, never to a guessed start failure.
  defp never_started?(inspect, container) do
    with true <- name_verified?(inspect, container),
         %{} = state <- Map.get(inspect, "State"),
         true <- state["Status"] in ["configured", "created", "stopped"] do
      case parse_state_time(state["StartedAt"]) do
        nil -> true
        %DateTime{year: 1} -> true
        %DateTime{} -> false
      end
    else
      _ -> false
    end
  end

  defp parse_state_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp parse_state_time(_value), do: nil

  # Podman's start-failure diagnostic, anchored to a whole line
  # in the real 4.9.3 shape (`Error: unable to start container
  # <64-hex id>: failed to connect to container's attach socket:
  # ...`). Substring co-occurrence is not evidence. Only ever a
  # fallback classifier between two error reasons (see
  # classify_start_outcome/4); it cannot produce an ok.
  defp start_error_output?(output) when is_binary(output) do
    output
    |> String.split(~r/\r?\n/)
    |> Enum.any?(&Regex.match?(~r/\AError: unable to start container [0-9a-f]{64}: /, &1))
  end

  defp start_error_output?(_output), do: false

  # Cleanup always attempts removal by the preallocated name, even
  # after a failed/timed-out create: a create that timed out on the
  # client may still have created the container server-side (Astra
  # R1 Medium 7). Outcomes are distinguished honestly: :removed
  # (rm succeeded), :not_present (rm failed AND inspect positively
  # identifies this exact container as absent AND create completion
  # is settled), :remove_failed (container still inspectable, the
  # evidence is ambiguous, or create completion is unsettled — an
  # operational inspect failure is never absence evidence).
  #
  # Create-completion settlement (Astra/Neon R3 Medium): bounded
  # absence polls do not settle an in-flight create. After a
  # killed/unknown-completion create, removal is retried (bounded)
  # so a late-appearing container is removed, but if every poll
  # reports absence the outcome is unresolved :remove_failed,
  # because creation may still commit after the final poll. Only a
  # successful rm settles an unsettled create. Staging removal is
  # descriptor-relative by pinned wrapper identity (Astra R3 High).
  defp cleanup_all(cfg, container, staging, opts \\ []) do
    unsettled = Keyword.get(opts, :create_unsettled, false)
    attempts = if unsettled, do: 3, else: 1

    # Dispatch prepare failure: create was never submitted, so
    # container absence is settled without a client call whose
    # own failure would mask the prepare outcome.
    container_result =
      if Keyword.get(opts, :container_not_created, false) do
        :not_present
      else
        cleanup_container(cfg, container, attempts, unsettled)
      end

    # Dispatch: the remote wrapper is removed (identity-checked)
    # after the container, before local staging, and this
    # check's snapshot-cache lease is settled. Outcomes are
    # reported separately; local cleanup shape is unchanged,
    # and `dispatch_cache` rides only when the cache is
    # enabled (a retained cache entry is never reported as
    # removed staging).
    dispatch_result =
      if Map.get(cfg, :dispatch) do
        Dispatch.remove_remote(cfg, staging)
      end

    staging_result = remove_staging(cfg, staging)

    cleanup = %{container: container_result, staging: staging_result}

    cond do
      is_nil(dispatch_result) ->
        cleanup

      is_nil(dispatch_result.dispatch_cache) ->
        Map.put(cleanup, :dispatch_staging, dispatch_result.dispatch_staging)

      true ->
        cleanup
        |> Map.put(:dispatch_staging, dispatch_result.dispatch_staging)
        |> Map.put(:dispatch_cache, dispatch_result.dispatch_cache)
    end
  end

  # Credo waiver: Container cleanup enumerates rm exit-status/absence-evidence combinations with retry;
  # branches are distinct settled/unsettled results.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp cleanup_container(cfg, container, attempts_left, unsettled) do
    result =
      case client(cfg, [cfg.podman_path, "rm", "--force", container]) do
        {:ok, %{exit_status: 0}} ->
          :removed

        _ ->
          case client(cfg, [cfg.podman_path, "inspect", container]) do
            {:ok, %{exit_status: 0}} ->
              :remove_failed

            {:ok, %{exit_status: status, output: output}}
            when status in @absence_exit_statuses ->
              # Credo waiver: Absence-evidence check is nested in the absence-exit-status clause where that
              # evidence is admissible.
              # credo:disable-for-next-line Credo.Check.Refactor.Nesting
              if absence_evidence?(output, container),
                do: :not_present,
                else: :remove_failed

            {:ok, %{exit_status: _status}} ->
              # Absence-shaped text under an unbound exit status
              # (Neon R5 Low) is not absence evidence.
              :remove_failed

            {:error, _} ->
              :remove_failed
          end
      end

    cond do
      result == :removed ->
        :removed

      attempts_left > 1 ->
        Process.sleep(250)
        cleanup_container(cfg, container, attempts_left - 1, unsettled)

      result == :not_present and unsettled ->
        # Exhausted polls, create may still commit: unresolved.
        :remove_failed

      true ->
        result
    end
  end

  @doc """
  Positive absence evidence only (Astra R3 Medium): the entire
  inspect output must be exactly one supported diagnostic line
  (or the real Podman 4.9.3 two-line `[]` + quoted-name shape,
  host proof F9)
  binding this exact container identifier to its absence, under
  `LC_ALL=C`. Substring co-occurrence is not evidence: operational
  errors mentioning the container, another object's absence, a
  `<name>-other` prefix match, extra/conflicting lines, or empty
  output all refuse. Public for regression tests.
  """
  @spec absence_evidence?(term(), String.t()) :: boolean()
  def absence_evidence?(output, container)
      when is_binary(output) and is_binary(container) do
    lines =
      output
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    name = Regex.escape(container)

    case lines do
      [line] ->
        Regex.match?(
          ~r/\AError: (?:no such (?:container|object):? #{name}|inspecting object: no such container:? #{name}|container #{name} does not exist)\z/,
          line
        )

      # Real Podman 4.9.3 absence shape (host proof F9, Z690
      # 2026-12-12): stdout is exactly `[]` and the diagnostic is
      # `Error: no such object: "<name>"` with the name quoted.
      # Only this exact anchored two-line shape verifies — `[]`
      # alone, an unquoted name under `[]`, a quoted different
      # name, or any extra line refuses.
      ["[]", line] ->
        Regex.match?(~r/\AError: no such object: "#{name}"\z/, line)

      _ ->
        false
    end
  end

  def absence_evidence?(_, _), do: false

  defp inspect_container(cfg, container) do
    case client(cfg, [cfg.podman_path, "inspect", container]) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_json(output) do
          {:ok, [inspect]} when is_map(inspect) -> {:ok, inspect}
          _ -> {:error, :limits_unverified}
        end

      _ ->
        {:error, :limits_unverified}
    end
  end

  defp client(cfg, argv) do
    run_client(cfg, argv,
      timeout_ms: cfg.client_timeout_ms,
      max_output_bytes: @client_output_cap
    )
  end

  # Every Podman client call routes through here: local runner
  # by default, dispatch transport when configured. The argv
  # is identical either way (dispatch swaps only the podman
  # executable path for the remote one).
  defp run_client(cfg, argv, opts) do
    if Map.get(cfg, :dispatch) do
      Dispatch.client(cfg, argv, opts)
    else
      cfg.runner.run(argv, opts)
    end
  end

  # ------------------------------------------------------------------
  # Create argv (public for tests / audit)
  # ------------------------------------------------------------------

  @doc "Builds the full `podman create` argv. Public for audit tests."
  @spec build_create_args(
          map(),
          String.t(),
          Path.t(),
          [String.t()],
          Sandbox.limits(),
          float(),
          map()
        ) ::
          [String.t()]
  def build_create_args(cfg, container, staging_path, [entrypoint | cmd], limits, cpus, seccomp) do
    # Dispatch only: a remote-side deadline (check timeout +
    # 60 s margin, inspect-verified as Config.Timeout) so
    # losing the control plane mid-check cannot leave the
    # container running indefinitely on the remote host
    # (Opus M2). Local creates are unchanged.
    timeout_args =
      if Map.get(cfg, :dispatch) do
        ["--timeout=#{dispatch_timeout_seconds(limits)}"]
      else
        []
      end

    [
      cfg.podman_path,
      "create",
      "--name=#{container}"
    ] ++
      timeout_args ++
      [
        "--network=none",
        "--cap-drop=ALL",
        "--security-opt=no-new-privileges",
        "--security-opt=seccomp=#{seccomp.path}",
        "--read-only",
        "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=#{cfg.tmpfs_bytes}",
        "--volume=#{staging_path}:#{@workdir}:ro,rprivate",
        "--userns=auto",
        "--user=#{@user}",
        "--memory=#{limits.max_memory_bytes}",
        "--memory-swap=#{limits.max_memory_bytes}",
        "--cpus=#{format_cpus(cpus)}",
        "--pids-limit=#{cfg.pids_limit}",
        "--ipc=private",
        "--pid=private",
        "--cgroupns=private",
        "--pull=never",
        "--log-driver=none",
        "--hostname=sandbox",
        "--workdir=#{@workdir}",
        "--env=HOME=/tmp",
        "--env=LANG=C.UTF-8",
        "--entrypoint=#{entrypoint}",
        cfg.image
      ] ++ cmd
  end

  defp format_cpus(cpus), do: :erlang.float_to_binary(cpus * 1.0, decimals: 4)

  @doc false
  def dispatch_timeout_seconds(limits) do
    div(limits.timeout_ms + 999, 1000) + 60
  end

  # ------------------------------------------------------------------
  # Inspect verification (Highs 2, 6; Medium: verified limits)
  # ------------------------------------------------------------------

  @doc """
  Verifies a decoded `podman inspect` object against expectations.
  Returns `{:ok, verified_limits}` or `{:error, :limits_unverified}`.

  Strict evidence rule (Astra R1 High 2): every security-relevant
  field must be present with the exact expected typed value.
  Missing, malformed, or contradictory evidence refuses — observed
  identity is never synthesized from expectations (no image-digest
  fallback), and malformed types refuse instead of raising.
  """
  @spec verify_inspect(map(), map()) :: {:ok, map()} | {:error, :limits_unverified}
  def verify_inspect(inspect, expected) when is_map(inspect) and is_map(expected) do
    host = Map.get(inspect, "HostConfig")
    config = Map.get(inspect, "Config")
    mounts = Map.get(inspect, "Mounts")

    if is_map(host) and is_map(config) and is_list(mounts) do
      checks = [
        name_verified?(inspect, expected.container),
        host["NetworkMode"] == "none",
        cap_drop_verified?(host["CapDrop"]),
        host["CapAdd"] == [],
        actual_caps_verified?(inspect),
        security_opts_verified?(host["SecurityOpt"], expected.seccomp_path),
        host["ReadonlyRootfs"] == true,
        # Strict integer evidence (Astra R2 Low): JSON numbers that
        # decode as floats (1024.0) must not pass via == coercion.
        strict_int?(host["Memory"], expected.memory_bytes),
        strict_int?(host["MemorySwap"], expected.memory_bytes),
        strict_int?(host["PidsLimit"], expected.pids_limit),
        cpu_verified?(host, expected.cpus),
        tmpfs_verified?(host["Tmpfs"], expected.tmpfs_bytes),
        single_ro_mount?(mounts, expected.staging_path),
        config["User"] == @user,
        userns_verified?(host, inspect),
        id_mappings_verified?(host, expected),
        cgroup_mode_verified?(host),
        image_verified?(inspect, config, expected.image),
        image_id_verified?(inspect, expected),
        timeout_verified?(config, expected),
        entrypoint_verified?(config, expected.argv),
        host["Privileged"] == false,
        host["Devices"] == [],
        optional_empty?(host, "DeviceRequests"),
        optional_empty?(host, "GroupAdd"),
        host["PidMode"] == "private",
        host["IpcMode"] == "private",
        # High 6: image-defined volumes refused; field must be
        # present and exactly empty (missing evidence refuses).
        volumes_verified?(config),
        config["WorkingDir"] == @workdir
      ]

      if Enum.all?(checks) do
        {:ok,
         %{
           network_mode: "none",
           cap_drop: ["ALL"],
           no_new_privileges: true,
           seccomp: expected.seccomp_path,
           readonly_rootfs: true,
           memory_bytes: host["Memory"],
           memory_swap_bytes: host["MemorySwap"],
           pids_limit: host["PidsLimit"],
           cpus: expected.cpus,
           tmpfs_bytes: expected.tmpfs_bytes,
           user: config["User"],
           userns: host["UsernsMode"],
           id_mappings: host["IDMappings"],
           cgroupns: host["CgroupMode"],
           bounding_caps: [],
           effective_caps: [],
           image: config["Image"],
           image_digest: inspect["ImageDigest"],
           mounts: [
             %{
               source: expected.staging_path,
               destination: @workdir,
               read_only: true,
               propagation: hd(mounts)["Propagation"]
             }
           ]
         }}
      else
        {:error, :limits_unverified}
      end
    else
      {:error, :limits_unverified}
    end
  rescue
    _ -> {:error, :limits_unverified}
  end

  def verify_inspect(_, _), do: {:error, :limits_unverified}

  defp name_verified?(inspect, container) do
    inspect["Name"] in [container, "/" <> container]
  end

  defp strict_int?(value, expected), do: is_integer(value) and value === expected

  # JSON null decodes via :json as the :null atom, not Elixir nil
  # (host-proof fix round): every inspect-null check must accept
  # :null or real Podman output refuses. nil is also accepted so
  # hand-built maps verify identically; the two are equivalent
  # evidence here and nowhere else.
  defp json_null?(value), do: value in [nil, :null]

  defp optional_empty?(host, key) do
    case Map.fetch(host, key) do
      :error -> true
      {:ok, []} -> true
      {:ok, value} -> json_null?(value)
      _ -> false
    end
  end

  # Exact security-option set: no-new-privileges (bare or =true,
  # never =false) plus exactly one seccomp=<staged path>. Any other
  # option (label=disable, apparmor=unconfined, seccomp=unconfined,
  # duplicates, contradictions) refuses.
  defp security_opts_verified?(opts, seccomp_path) when is_list(opts) do
    if Enum.all?(opts, &is_binary/1) do
      nnp = Enum.filter(opts, &String.starts_with?(&1, "no-new-privileges"))
      seccomp = Enum.filter(opts, &String.starts_with?(&1, "seccomp"))
      other = (opts -- nnp) -- seccomp

      other == [] and
        nnp != [] and
        Enum.all?(nnp, &(&1 in ["no-new-privileges", "no-new-privileges=true"])) and
        seccomp == ["seccomp=#{seccomp_path}"]
    else
      false
    end
  end

  defp security_opts_verified?(_, _), do: false

  # Both CPU evidences, when present, must agree; at least one must
  # be present and match. A contradictory zero/mismatch refuses even
  # if the other field matches.
  # Credo waiver: CPU verification cross-checks NanoCpus and quota/period evidence; branches enumerate
  # agreement/mismatch/absent combinations.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp cpu_verified?(host, cpus) do
    nano = Map.get(host, "NanoCpus")
    quota = Map.get(host, "CpuQuota")
    period = Map.get(host, "CpuPeriod")

    nano_ok =
      cond do
        json_null?(nano) -> :absent
        is_integer(nano) and nano > 0 and abs(nano / 1_000_000_000 - cpus) < 0.001 -> :ok
        true -> :bad
      end

    quota_ok =
      cond do
        json_null?(quota) and json_null?(period) ->
          :absent

        is_integer(quota) and quota > 0 and is_integer(period) and period > 0 and
            abs(quota / period - cpus) < 0.001 ->
          :ok

        true ->
          :bad
      end

    nano_ok != :bad and quota_ok != :bad and (nano_ok == :ok or quota_ok == :ok)
  end

  # Tmpfs inode/flood bound (Neon R2 Low; host proof F1): the
  # original bound requested `nr_inodes=` at create, but real
  # Podman 4.9.3 rejects it (`unknown mount option`, exit 125) —
  # the bound is not expressible via `--tmpfs` on that version.
  # It is NOT silently dropped: the substitute enforced bound is
  # the container memory cgroup. `size=` caps tmpfs data pages,
  # and inode/dentry slab for 0-byte-file floods is charged to
  # the same cgroup v2 memory accounting; Memory and MemorySwap
  # are both verified strictly equal to the limit (no swap
  # escape), so total tmpfs data + metadata consumption is
  # capped by the verified memory limit, with the pids limit
  # bounding concurrent flooders. A host where slab is not
  # memcg-charged would weaken this to the size cap alone; that
  # residual is stated in RECEIPT.md, and re-proof on Z690 must
  # exercise an inode flood against the memory limit.
  #
  # Exact tmpfs set (Astra R1 Medium 5; host proof F3): only
  # /tmp, flags exactly rw,noexec,nosuid,nodev plus optionally
  # the exact pair Podman 4.9.3 appends, rprivate,tmpcopyup —
  # parsed, duplicate- and prefix-proof; size suffixes
  # normalised. Security argument for the appended pair:
  # rprivate is the same non-propagating propagation required
  # of the bind mount, and tmpcopyup only copies the pinned
  # image's own /tmp content into the size-bounded,
  # noexec/nosuid/nodev tmpfs — no host content enters, and
  # copyup consumption counts against size=. Any other flag
  # (exec, suid, dev, shared, an nr_inodes claim we did not
  # request, duplicates) refuses.
  defp tmpfs_verified?(tmpfs, bytes) when is_map(tmpfs) and map_size(tmpfs) == 1 do
    case Map.get(tmpfs, "/tmp") do
      opts when is_binary(opts) ->
        parts = String.split(opts, ",", trim: true)
        sizes = Enum.filter(parts, &String.starts_with?(&1, "size="))
        flags = parts -- sizes

        Enum.sort(flags) in [
          ["nodev", "noexec", "nosuid", "rw"],
          ["nodev", "noexec", "nosuid", "rprivate", "rw", "tmpcopyup"]
        ] and
          length(parts) == length(Enum.uniq(parts)) and
          match?([_], sizes) and
          parse_size(hd(sizes)) == bytes

      _ ->
        false
    end
  end

  defp tmpfs_verified?(_, _), do: false

  defp parse_size("size=" <> value) do
    case Regex.run(~r/\A([0-9]+)([kmgKMG]?)\z/, value) do
      [_, digits, suffix] ->
        multiplier =
          case String.downcase(suffix) do
            "" -> 1
            "k" -> 1024
            "m" -> 1024 * 1024
            "g" -> 1024 * 1024 * 1024
          end

        String.to_integer(digits) * multiplier

      _ ->
        nil
    end
  end

  # Exactly one bind mount, read-only, with rprivate propagation
  # evidence (Astra R3 Medium; Neon R4 Medium): we request
  # rprivate at create, and only exactly "rprivate" inspect
  # evidence verifies. "private" (MS_PRIVATE without MS_REC) does
  # not recurse into submounts, and the adapter has no
  # no-submount proof for the staging tree, so accepting it would
  # be a silent downgrade. Missing, private, shared/rshared,
  # slave/rslave, or malformed propagation refuses — mount
  # propagation is never left to host/Podman defaults. If real
  # Podman reports "private" for an rprivate request, that is a
  # host-proof finding to resolve explicitly, not by relaxing
  # this check.
  defp single_ro_mount?(mounts, staging_path) when is_list(mounts) do
    case mounts do
      [mount] when is_map(mount) ->
        mount["Source"] == staging_path and
          mount["Destination"] == @workdir and
          mount["RW"] == false and
          mount["Type"] == "bind" and
          mount["Propagation"] == "rprivate"

      _ ->
        false
    end
  end

  defp single_ro_mount?(_, _), do: false

  # We request --userns=auto; "auto" or "auto:size=<positive
  # int>" verifies (Neon R2: no sub-option smuggling —
  # uidmapping/gidmapping forms, keep-id, container:<other>,
  # host, or a contradictory top-level value all refuse).
  # Host proof F4: real Podman 4.9.3 does not echo the request —
  # HostConfig.UsernsMode inspects as "" with top-level null,
  # while the auto mapping itself worked (uid 10000 inside,
  # snapshot readable). Exactly that shape also verifies:
  # key present, value "", top-level absent/null. Security
  # argument: the create argv is adapter-built and always
  # carries --userns=auto, Config.User is verified 10000:10000,
  # and "" is Podman's no-override echo, not a host-userns
  # grant — a host/keep-id/container value would inspect as
  # itself and refuses here. Missing key refuses (absent
  # evidence is not the F4 shape). "" alone does not establish
  # the mapping (Astra R7 Medium 2): id_mappings_verified?/1
  # separately requires the IDMappings evidence auto produces
  # and omitted-auto lacks (Z690 proof round 2).
  defp userns_verified?(host, inspect) do
    top = Map.get(inspect, "UsernsMode")

    case Map.fetch(host, "UsernsMode") do
      {:ok, ""} ->
        json_null?(top)

      {:ok, value} when is_binary(value) ->
        Regex.match?(~r/\Aauto(:size=[1-9][0-9]*)?\z/, value) and
          (json_null?(top) or top == value)

      _ ->
        false
    end
  end

  # CapDrop evidence (host proof F2): we request --cap-drop=ALL.
  # Podman 4.9.3 expands ALL in inspect to exactly the 11-cap
  # default set it would otherwise grant (CapEff inside was 0 on
  # the proof host). Exactly ["ALL"] or exactly that expanded
  # set (any order, no duplicates, nothing extra or missing)
  # verifies, together with CapAdd == [] checked separately.
  # Security argument: dropping exactly the full default grant
  # set with no adds leaves no capability granted; a subset
  # (a cap retained) or superset (unexplained evidence) refuses.
  # This alone does not prove zero caps against enlarged host
  # defaults (Astra R7 Medium 3, proven live round 2):
  # actual_caps_verified?/1 separately requires top-level
  # BoundingCaps/EffectiveCaps present and null-or-empty.
  @podman_expanded_cap_drop ~w(CAP_CHOWN CAP_DAC_OVERRIDE CAP_FOWNER
    CAP_FSETID CAP_KILL CAP_NET_BIND_SERVICE CAP_SETFCAP CAP_SETGID
    CAP_SETPCAP CAP_SETUID CAP_SYS_CHROOT)

  defp cap_drop_verified?(["ALL"]), do: true

  defp cap_drop_verified?(caps) when is_list(caps) do
    Enum.all?(caps, &is_binary/1) and
      length(caps) == length(Enum.uniq(caps)) and
      Enum.sort(caps) == Enum.sort(@podman_expanded_cap_drop)
  end

  defp cap_drop_verified?(_), do: false

  # Cgroup namespace evidence (Astra R7 Medium 1; Z690 proof
  # round 2): we request --cgroupns=private. Podman 4.9.3 emits
  # NO CgroupnsMode key at all — the field is
  # HostConfig.CgroupMode, "private" for the adapter-shaped
  # create and "host" under --cgroupns=host (both proven live).
  # Exactly CgroupMode == "private" verifies; missing, null, or
  # "host" refuses. A CgroupnsMode key, if a future Podman
  # emits one, must not contradict: absent, null, or "private"
  # only — contradictory evidence refuses rather than being
  # ignored.
  defp cgroup_mode_verified?(host) do
    host["CgroupMode"] == "private" and
      case Map.fetch(host, "CgroupnsMode") do
        :error -> true
        {:ok, "private"} -> true
        {:ok, value} -> json_null?(value)
      end
  end

  # IDMappings evidence (Astra R7 Medium 2; Z690 proof round 2):
  # UsernsMode "" alone does not establish the --userns=auto
  # mapping — omitted --userns=auto inspects identically ("")
  # but with IDMappings ABSENT, while auto carries
  # {"UidMap": ["0:1:10001"], "GidMap": ["0:1:10001"]}. Require
  # IDMappings present with UidMap and GidMap entries covering
  # the container user (uid/gid 10000, @user): each entry is
  # "container_start:host_start:count" and some entry must span
  # 10000. Absent, empty, malformed, or non-covering refuses.
  # Integration rider (Neon host_id guard, settled by Z690 round-3
  # shapes): any entry with host_start == 0 also refuses. The
  # proven auto shape maps container 0 to host 1 ("0:1:10001",
  # offset varies with allocation), so the guard cannot break it;
  # host_start 0 entries are the keep-id shape (the kept host
  # user), which already refuses via UsernsMode "private" on
  # Podman 4.9.3 — the guard keeps that refusal if a future
  # Podman echoes keep-id under an accepted UsernsMode.
  #
  # Operator-UID rider (Z690 re-proof 2026-12-12): inspect
  # IDMappings host IDs are in the rootless pause-namespace
  # coordinates, where the operator is host ID 0 — proven live:
  # operator uid 1001, subuid base 165536, auto shape
  # "0:1:10001" puts container 10000 on real uid 175536
  # (165536 + 10000), while keep-id:uid=10000
  # ("0:1:10000","10000:0:1",...) puts container 10000 on real
  # uid 1001, the operator. So host_start > 0 on every entry
  # already excludes the operator in rootless coordinates (any
  # entry covering host 0 starts at 0). The verifier cannot see
  # rootless-vs-rootful from inspect alone, so it additionally
  # requires the host ID container 10000 maps to differ from
  # the operator uid/gid (expected.operator_uid/gid, configured
  # or BEAM-derived, fail-closed when unknown): in rootful
  # coordinates that is exactly "box user is not the operator".
  # In rootless coordinates the numeric comparison is NOT an
  # independent keep-id refusal (mapped pause-ns 0 differs from
  # operator 1001; host_start > 0 supplies that refusal) and it
  # can false-refuse: any legitimate pause-ns result numerically
  # equal to the operator uid/gid refuses — a coordinate
  # collision, accepted fail-closed (proven auto shape maps
  # container 10000 to host 10001 at operator 1001; shifted auto
  # offsets under concurrency move the collision point, never
  # onto the operator, whose pause-ns ID is 0).
  @container_id 10_000

  defp id_mappings_verified?(host, expected) do
    case Map.fetch(host, "IDMappings") do
      {:ok, %{"UidMap" => uid_map, "GidMap" => gid_map}} ->
        id_map_ok?(uid_map, Map.get(expected, :operator_uid)) and
          id_map_ok?(gid_map, Map.get(expected, :operator_gid))

      _ ->
        false
    end
  end

  defp id_map_ok?(entries, operator_id)
       when is_list(entries) and entries != [] and is_integer(operator_id) and
              operator_id >= 0 do
    parsed = Enum.map(entries, &parse_id_map_entry/1)

    Enum.all?(entries, &valid_id_map_entry?/1) and
      Enum.all?(parsed, &is_list/1) and
      non_overlapping?(parsed) and
      mapped_host_id(parsed) not in [nil, operator_id]
  end

  defp id_map_ok?(_, _), do: false

  # Contradictory evidence refuses (Astra/Neon rider review,
  # High): overlapping or duplicate container ranges — e.g.
  # ["0:1:10001", "10000:1001:1"], where a first-match read
  # would see host 10001 and miss the operator mapping — are
  # malformed evidence, never first-match-wins. Ranges sorted
  # by container_start must be strictly disjoint.
  defp non_overlapping?(parsed) do
    disjoint?(parsed, 0) and disjoint?(parsed, 1)
  end

  # Ranges at tuple index (0 container, 1 host) strictly
  # disjoint — host-range overlap is contradictory evidence
  # too (Astra R3 Low).
  defp disjoint?(parsed, index) do
    parsed
    |> Enum.sort_by(&Enum.at(&1, index))
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.all?(fn [a, b] ->
      Enum.at(a, index) + Enum.at(a, 2) <= Enum.at(b, index)
    end)
  end

  # Host ID the container user (10000) maps to, or nil when no
  # entry covers it (non-covering refuses via the nil check).
  # Non-overlap above guarantees at most one covering entry.
  defp mapped_host_id(parsed) do
    Enum.find_value(parsed, fn
      [container_start, host_start, count]
      when container_start <= @container_id and
             @container_id < container_start + count ->
        host_start + (@container_id - container_start)

      _ ->
        nil
    end)
  end

  defp valid_id_map_entry?(entry) when is_binary(entry) do
    case parse_id_map_entry(entry) do
      [container_start, host_start, count] ->
        # Unsigned 32-bit ID domain (Astra R3 Low): ranges must
        # fit entirely, no wraparound arithmetic downstream.
        container_start >= 0 and host_start > 0 and count > 0 and
          container_start + count <= 4_294_967_296 and
          host_start + count <= 4_294_967_296

      _ ->
        false
    end
  end

  defp valid_id_map_entry?(_), do: false

  defp parse_id_map_entry(entry) when is_binary(entry) do
    with [a, b, c] <- String.split(entry, ":"),
         {container_start, ""} <- Integer.parse(a),
         {host_start, ""} <- Integer.parse(b),
         {count, ""} <- Integer.parse(c) do
      [container_start, host_start, count]
    else
      _ -> nil
    end
  end

  defp parse_id_map_entry(_non_binary), do: nil

  # Actual capability evidence (Astra R7 Medium 3; Z690 proof
  # round 2, proven live attack shape): CapDrop/CapAdd are
  # computed relative to the host's configured default cap set.
  # With enlarged defaults (11 + SYS_ADMIN) and
  # --cap-add=SYS_ADMIN, inspect shows CapDrop exactly the
  # accepted 11 and CapAdd [] while CAP_SYS_ADMIN is retained —
  # only top-level BoundingCaps/EffectiveCaps expose it
  # (["CAP_SYS_ADMIN"] both). Require both keys present and
  # null-or-empty. BoundingCaps is the reliable pre-start
  # field (EffectiveCaps is null pre-start even with default
  # caps retained); both are required anyway — presence is
  # evidence, absence refuses.
  defp actual_caps_verified?(inspect) do
    Enum.all?(["BoundingCaps", "EffectiveCaps"], fn key ->
      case Map.fetch(inspect, key) do
        {:ok, []} -> true
        {:ok, value} -> json_null?(value)
        :error -> false
      end
    end)
  end

  # Volumes evidence (host proof F7): image-defined volumes are
  # refused (High 6). Podman 4.9.3 inspects an image with no
  # volumes as null, not %{}; exactly key-present nil or %{}
  # verifies — both mean no volume destinations. Any non-empty
  # map, or a missing key (absent evidence), refuses.
  defp volumes_verified?(config) do
    case Map.fetch(config, "Volumes") do
      {:ok, value} when value in [nil, :null] -> true
      {:ok, volumes} when is_map(volumes) -> volumes == %{}
      _ -> false
    end
  end

  # Both image evidences required and exact: Config.Image is the
  # requested digest-pinned reference AND ImageDigest is its digest.
  # No fallback to the requested digest; a contradictory ImageName
  # refuses.
  defp image_verified?(inspect, config, image) do
    config["Image"] == image and
      inspect["ImageDigest"] == digest_part(image) and
      (json_null?(inspect["ImageName"]) or inspect["ImageName"] == image)
  end

  defp digest_part(image) do
    case String.split(image, "@", parts: 2) do
      [_, digest] -> digest
      _ -> image
    end
  end

  # Dispatch only: the container's image config Id must equal
  # the Id bound across hosts in Dispatch.prepare/2. Local
  # runs carry no expected image_id and skip this check (the
  # pinned digest reference verified above is the binding).
  defp image_id_verified?(inspect, expected) do
    case Map.get(expected, :image_id) do
      nil -> true
      image_id -> inspect["Image"] == image_id
    end
  end

  # Dispatch only: the remote deadline must inspect back
  # exactly (Podman 4.9.3: Config.Timeout, seconds — proven
  # live on Z690 2026-12-13). Local runs skip it.
  defp timeout_verified?(config, expected) do
    case Map.get(expected, :timeout_seconds) do
      nil -> true
      seconds -> strict_int?(config["Timeout"], seconds)
    end
  end

  # Entrypoint evidence (host proof F6): Podman 4.9.3 inspects
  # Config.Entrypoint as the bare string, not a one-element list.
  # Exactly the requested entrypoint, as string or [string],
  # verifies; anything else (extra elements, different path,
  # missing) refuses.
  defp entrypoint_verified?(config, [entrypoint | cmd]) do
    config["Entrypoint"] in [entrypoint, [entrypoint]] and
      (config["Cmd"] == cmd or (cmd == [] and config["Cmd"] in [nil, :null, []]))
  end

  defp sha256_hex(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
end
