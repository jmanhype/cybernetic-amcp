defmodule Cybernetic.Sandbox.Podman.DispatchTransport do
  @moduledoc """
  Injectable transport for Podman dispatch (see
  `Cybernetic.Sandbox.Podman.Dispatch`). The production
  implementation is `Cybernetic.Sandbox.Podman.Dispatch.SshTransport`;
  tests inject a fake so no real host is needed. `argv` is a list —
  element 0 is the remote executable path, the rest are arguments.
  There is no local shell; the SSH transport shell-quotes every
  element for the remote shell.
  """

  @type result :: %{exit_status: integer(), output: binary()}

  @callback run_remote(dispatch :: map(), argv :: [String.t(), ...], opts :: keyword()) ::
              {:ok, result()} | {:error, atom()}

  @callback transfer(
              dispatch :: map(),
              local_paths :: [Path.t()],
              remote_dir :: Path.t(),
              opts :: keyword()
            ) :: {:ok, result()} | {:error, atom()}
end

defmodule Cybernetic.Sandbox.Podman.Dispatch do
  @moduledoc """
  Live-gate dispatch to a capable remote host (Z690 route,
  Jay-approved 2026-12-13): the Podman adapter's fence is
  unchanged, but the container runs on a remote rootless-Podman
  host instead of the control-plane host, for deployments whose
  local host cannot start adapter-shaped containers at all
  (measured on the Muse VM: `--network=none` SIOCSIFFLAGS EPERM,
  `--userns=auto` clone-namespace EPERM, undelegated cgroup
  controllers — poll 6/7, 2026-12-13).

  Dispatch is **default off**: absent `:dispatch` config the
  adapter is exactly the local adapter. When configured, every
  check additionally:

  1. binds image identity on the dispatch host (remote
     anchor, Decision 31, 2027-01-01). The pinned image
     (`name@sha256:<digest>`) is inspected on the dispatch
     host — the host that will run the container, whose
     copy of the image is the original build, so its
     manifest digest is the pinned one. The inspect must
     carry the pinned digest exactly; the config `Id` is
     taken from it, and the receipt records the binding as
     `image_binding: :remote_anchor` beside pinned image,
     remote image, and image Id. The same `Id` is then
     re-inspected on the remote host and must carry the
     same repository name; the create uses
     `name@<remote digest>` derived from that inspect, and
     pre-start inspect verification binds `Config.Image`,
     `ImageDigest`, and the container's image `Id`.
     Earlier revisions bound the pinned digest in the
     control plane's local Podman storage (the operator's
     pre-stage anchor); that independent anchor is given
     up, because a control plane that cannot hold the
     image (the GitHub workflow container's store is empty
     by construction) could never satisfy it — while the
     digest itself is still verified, against a real
     inspect of the very image the host will run. The
     save/load caution behind the old binding stands as a
     staging rule: `podman save | load` recomputes the
     manifest digest (proven 2026-12-13, including for a
     single-manifest locally built image: digest changed,
     config `Id` preserved; all-gates-final saw the same,
     `d709607e…` → `5554a7a1…`), so a dispatch host whose
     copy arrived by save/load does not carry the pinned
     digest and the anchor inspect refuses it fail-closed
     (`:dispatch_image_unverified`) — the host's copy must
     be the original build or a digest-preserving
     transfer. The image itself is operator-pre-staged on
     the remote host; dispatch never pulls, never
     transfers an image per check, and a missing remote
     image refuses fail-closed (`:dispatch_image_missing`)
     before anything is created.
     Residual: config-Id equality binds the image config
     (including rootfs diff_ids); a remote host operator who
     tampers with extracted layers under a genuine config is
     inside the host-operator trust the `host_proof` label
     already assumes.
  2. creates a disposable remote wrapper directory (0700,
     random name) under the configured `:remote_base` (itself
     0700, remote-euid-owned, verified remotely; created if
     absent under a verified parent), transfers the locally
     staged snapshot copy and staged seccomp profile into it,
     and re-verifies
     remotely, before create and again before start: wrapper
     identity (dev/ino recorded at creation), snapshot tree
     hash in the snapshot helper's exact format (regular
     single-link files only, no symlinks/special files, entry
     and byte caps, staged modes) equal to the locally
     adapter-computed `snapshot_hash`, and seccomp SHA-256
     equal to the validated profile hash at mode 0600. Any
     mismatch refuses (`:dispatch_staging_mismatch`) and
     nothing starts.
  3. runs every Podman client call (create, inspect, start,
     kill, rm) on the remote host over SSH with the exact
     adapter-built argv — same fence flags, remote staging
     paths — so create/inspect-verify/start classification,
     the ran/not_executed/infra_error tri-state, and cleanup
     semantics are the adapter's own, unchanged.
  4. removes the remote wrapper descriptor-checked by pinned
     identity after the container is removed; the outcome
     rides in `cleanup.dispatch_staging` next to the local
     container/staging outcomes. A wrapper whose identity no
     longer matches is left untouched and reported
     `:remove_failed`, never deleted by pathname.

  Directory transfers move as one tar archive file, not
  `scp -r`: measured on the Z690 route 2026-12-13, a
  341 MB / ~900-file tree via `scp -r` ran ~0.55 MB/s
  (per-file round trips; it timed out at the 600 s config
  maximum during the cache proof), the same tree as a
  single archive file ran ~1.07 MB/s (326 MB in 306 s),
  and four parallel streams gained nothing (route-capped).
  The archive is built locally by the trust-verified tar
  executable from the staged copy, scp'd as one file, and
  extracted remotely by a fixed python script that refuses
  absolute/`..` names, non-regular/non-directory members
  (links included), any mode outside the normalized staged
  set (directories 0o755, files 0o644/0o755, top-level
  `seccomp.json` 0o600; setuid/setgid/sticky refused, not
  masked), and entry/byte overruns, creates files
  `O_EXCL|O_NOFOLLOW`, applies directory modes by verified
  descriptor, and unlinks the archive; the tree hash
  verification after transfer is unchanged and is what binds
  the extracted tree. Single
  regular files (the per-check seccomp) still move by
  plain `scp -p`.

  Optional remote snapshot cache (`snapshot_cache: true`,
  default off; poll 8, 2026-12-13: a full gate snapshot is
  ~341 MB and the dispatch route moves ~1.9 MB/s, so
  transferring it for each of 16 gate checks cannot fit the
  drain): the snapshot tree is cached on the remote host
  under `<remote_base>/vaos-cache/<snapshot_hash>/snapshot`,
  keyed by the locally adapter-computed snapshot hash (which
  binds relative paths, file contents, and executability —
  staged modes are normalized, so source permission bits are
  not bound and are not a confidentiality control inside the
  fence; see `Cybernetic.Sandbox.Podman`), and
  transferred once per unique snapshot. The seccomp profile
  is never cached — it is transferred into the disposable
  wrapper on every check exactly as without the cache. A
  cache hit mounts the cached tree read-only at the same
  fence argv; the tree hash is re-verified remotely after
  acquire/publish, again before start, and again after a
  completed run before any receipt, exactly as the
  transferred tree is verified today. Any hash mismatch
  refuses fail-closed (`:dispatch_staging_mismatch`, nothing
  starts) and the corrupt entry is evicted when no other
  check leases it, so the next check re-transfers instead of
  re-hitting corruption. Population is atomic: transfer into
  a unique `.tmp-*` directory, hash-verify there, then
  rename into place under an flock; a concurrent populate of
  the same hash wins or loses the rename and the loser
  discards its copy and leases the winner, re-verifying it
  before create. Each use holds a lease file (created and
  eviction-checked under the same flock) from acquire until
  cleanup, so bounded eviction — sliding TTL on last use,
  LRU over `:snapshot_cache_max_entries` /
  `:snapshot_cache_max_bytes` — never deletes a tree a check
  is mounting or about to mount; expired/excess entries that
  are leased are skipped and evicted by a later acquire.
  A snapshot larger than the configured cache byte bound
  bypasses the cache deterministically (wrapper transfer,
  reported as such) rather than evicting everything or
  refusing. The entry/byte bounds are targets under
  concurrency: leased entries are never evicted, in-flight
  populate tmp trees and unknown non-hash files under
  `vaos-cache/` are not counted (the free-space check on
  populate still refuses when the disk itself is tight),
  so occupancy can exceed the bound while leases stand. Cleanup accounting stays honest: the wrapper is
  still removed per check (`cleanup.dispatch_staging`), and
  `cleanup.dispatch_cache` separately reports `:retained`
  (lease released, entry kept for reuse), `:not_present`
  (no entry/lease remains, e.g. corrupt-evicted),
  `:bypassed`, or `:remove_failed` (state unresolved).
  The receipt's `dispatch.cache` records hit/miss/bypass,
  evictions during acquire, and cache occupancy. Residuals:
  cached snapshot contents persist on the remote host until
  TTL/LRU eviction (operator opt-in retention under the
  0700 remote base), a control-plane death can strand a
  lease or populate tmp (both reaped as stale by later
  acquires: leases after 2 h, tmp after 1 h — both far past
  the maximum check/transfer timeouts), and the shared
  remote-operator-uid pathname residual below applies to
  the cached tree exactly as to the wrapper tree, mitigated
  by the same before-create/before-start/after-run hash
  re-verification.

  ## Transport and trust

  Local `ssh`/`scp` executables pass the same
  `ExecutableTrust` chain as podman/python before spawn, and
  the canonical path is spawned. The operator SSH config file
  (and the optional pinned `known_hosts`) must be regular,
  non-symlink, root/euid-owned, and not group/other-writable;
  their ancestors are not chain-verified (the operator config
  legitimately lives under a group-writable home tree — a
  same-euid/root writer is the accepted residual, as with
  executable pathname verification). When `:known_hosts` is
  configured, host-key checking is forced strict against that
  file only, overriding an operator config that disables it;
  without it, host authentication is whatever the operator
  config says (stated plainly: the current Z690 config sets
  `StrictHostKeyChecking no` + `UserKnownHostsFile /dev/null`,
  so the instance configuration pins `known_hosts`).

  SSH options neutralize forwarding/agent/local-command,
  multiplexing (`ControlMaster=no`, `ControlPath=none` — a
  persisted master would skip host-key verification),
  tty/tunnel/remote-command, host-key updating, and
  environment sending (`SendEnv=-*` clears config `SendEnv`
  accumulation; verified against the live config 2026-12-13,
  Opus M1). An operator config containing `SetEnv` refuses
  outright (`:dispatch_config_untrusted`) — it cannot be
  overridden from the command line. The child environment
  is allowlisted like `PortRunner`'s, plus the proxy
  variables (`http_proxy`/`https_proxy`/`all_proxy`/
  `no_proxy`, both cases): the operator config's
  `ProxyCommand` needs them to reach the host at all
  (measured 2026-12-13 — clean-env ssh to Z690 fails in the
  proxy command). They are passed only to the local ssh/scp
  client process, never forwarded to the remote host or the
  container, never logged, and exact proxy values are
  redacted from any transport output before it leaves the
  transport (Opus M3; ssh also runs quiet).

  Residuals, stated plainly (Opus M2/M4/M5): a dispatched
  container carries a remote `--timeout` bound
  (check timeout + 60 s, inspect-verified), so losing the
  control plane mid-check cannot leave it running
  indefinitely; the remote wrapper can still leak if
  cleanup cannot reach the host, and no janitor ships in
  the kit — an observe-mode janitor for `vaos-sbx-*`
  containers/wrappers is the recommended next addition.
  The remote mount source is bound by pathname under a
  0700 wrapper (hash-re-verified before create, before
  start, and after the run before any receipt); another
  process running as the remote operator uid could swap
  the tree between checks — the remote account is shared,
  not dispatch-dedicated. There is no remote concurrency
  semaphore; the wrapper-create script refuses below
  2 GiB free on the remote filesystem, and parallel checks
  are bounded only by the caller's own dispatch rate.
  Killing a timed-out local ssh may orphan its
  `ProxyCommand` child locally.

  The remote command is one shell-quoted string: every argv
  element is single-quoted with embedded quotes escaped, so
  check argv, paths, and image references cannot break out
  into the remote shell. The host alias is validated to a
  strict pattern (no leading dash, no option smuggling).
  Remote helper scripts are fixed strings in this module,
  run as `python3 -I -c <script> <args...>`; no snapshot
  content is ever executed on the remote host outside the
  container fence — the scripts only create/hash/remove the
  disposable wrapper tree, no-follow, identity-checked.

  ## Configuration

  `dispatch:` map (or keyword list) in the Podman adapter
  config, or the `podman.dispatch` object in the operator
  JSON sandbox config. Required: `:host`, `:ssh_config`,
  `:remote_base`, `:remote_operator_uid`,
  `:remote_operator_gid` (the remote host identity the box
  user must never map onto; inspect IDMappings are verified
  against these instead of the local BEAM identity).
  Optional: `:known_hosts`, `:ssh_path` / `:scp_path` / `:tar_path`
  (default `/usr/bin/ssh`, `/usr/bin/scp`, `/usr/bin/tar`),
  `:remote_podman_path` / `:remote_python_path` (default
  `/usr/bin/podman`, `/usr/bin/python3`),
  `:connect_timeout_ms` (default 15_000), the snapshot
  cache keys `:snapshot_cache` (boolean, default `false`),
  `:snapshot_cache_max_entries` (default 4, 1..64),
  `:snapshot_cache_max_bytes` (default 4 GiB), and
  `:snapshot_cache_ttl_seconds` (default 86_400, sliding on
  last use), and `:transport` (test injection only; the
  JSON config cannot set it).
  Unknown keys, malformed values, and partial configuration
  refuse fail-closed (`:invalid_dispatch_config`) — there is
  no partial-dispatch fallback to local execution.
  """

  import Bitwise

  alias Cybernetic.Sandbox.Podman.ExecutableTrust
  alias Cybernetic.Sandbox.Podman.PortRunner

  @config_keys [
    :host,
    :ssh_config,
    :known_hosts,
    :remote_base,
    :remote_operator_uid,
    :remote_operator_gid,
    :ssh_path,
    :scp_path,
    :remote_podman_path,
    :remote_python_path,
    :connect_timeout_ms,
    :snapshot_cache,
    :snapshot_cache_max_entries,
    :snapshot_cache_max_bytes,
    :snapshot_cache_ttl_seconds,
    :tar_path,
    :transport
  ]

  @host_pattern ~r/\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z/
  @remote_path_pattern ~r/\A\/[a-zA-Z0-9._\/-]+\z/
  @image_id_pattern ~r/\A[0-9a-f]{64}\z/
  @digest_pattern ~r/\Asha256:[0-9a-f]{64}\z/

  # ------------------------------------------------------------------
  # Config validation
  # ------------------------------------------------------------------

  @doc """
  Validates a `:dispatch` config value. `nil` is dispatch off.
  Returns `{:ok, nil}`, `{:ok, dispatch_map}`, or
  `{:error, :invalid_dispatch_config}`.
  """
  @spec validate_config(term()) :: {:ok, map() | nil} | {:error, :invalid_dispatch_config}
  def validate_config(nil), do: {:ok, nil}

  def validate_config(config) when is_map(config) and not is_struct(config) do
    validate_config(Map.to_list(config))
  end

  # Credo waiver: Dispatch config validation is a flat fail-closed checklist; every branch is one named
  # refusal, readable as a single list.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def validate_config(config) when is_list(config) do
    keys = Keyword.keys(config)

    dispatch = %{
      host: Keyword.get(config, :host),
      ssh_config: Keyword.get(config, :ssh_config),
      known_hosts: Keyword.get(config, :known_hosts),
      remote_base: Keyword.get(config, :remote_base),
      remote_operator_uid: Keyword.get(config, :remote_operator_uid),
      remote_operator_gid: Keyword.get(config, :remote_operator_gid),
      ssh_path: Keyword.get(config, :ssh_path, "/usr/bin/ssh"),
      scp_path: Keyword.get(config, :scp_path, "/usr/bin/scp"),
      remote_podman_path: Keyword.get(config, :remote_podman_path, "/usr/bin/podman"),
      remote_python_path: Keyword.get(config, :remote_python_path, "/usr/bin/python3"),
      connect_timeout_ms: Keyword.get(config, :connect_timeout_ms, 15_000),
      snapshot_cache: Keyword.get(config, :snapshot_cache, false),
      snapshot_cache_max_entries: Keyword.get(config, :snapshot_cache_max_entries, 4),
      snapshot_cache_max_bytes:
        Keyword.get(config, :snapshot_cache_max_bytes, 4 * 1024 * 1024 * 1024),
      snapshot_cache_ttl_seconds: Keyword.get(config, :snapshot_cache_ttl_seconds, 86_400),
      tar_path: Keyword.get(config, :tar_path, "/usr/bin/tar"),
      transport: Keyword.get(config, :transport, __MODULE__.SshTransport)
    }

    cond do
      not Keyword.keyword?(config) ->
        {:error, :invalid_dispatch_config}

      length(keys) != length(Enum.uniq(keys)) ->
        {:error, :invalid_dispatch_config}

      not Enum.all?(keys, &(&1 in @config_keys)) ->
        {:error, :invalid_dispatch_config}

      not valid_host?(dispatch.host) ->
        {:error, :invalid_dispatch_config}

      not valid_config_path?(dispatch.ssh_config) ->
        {:error, :invalid_dispatch_config}

      not (is_nil(dispatch.known_hosts) or valid_config_path?(dispatch.known_hosts)) ->
        {:error, :invalid_dispatch_config}

      not valid_remote_base?(dispatch.remote_base) ->
        {:error, :invalid_dispatch_config}

      not valid_id?(dispatch.remote_operator_uid) ->
        {:error, :invalid_dispatch_config}

      not valid_id?(dispatch.remote_operator_gid) ->
        {:error, :invalid_dispatch_config}

      not valid_local_path?(dispatch.ssh_path) ->
        {:error, :invalid_dispatch_config}

      not valid_local_path?(dispatch.scp_path) ->
        {:error, :invalid_dispatch_config}

      not valid_remote_path?(dispatch.remote_podman_path) ->
        {:error, :invalid_dispatch_config}

      not valid_remote_path?(dispatch.remote_python_path) ->
        {:error, :invalid_dispatch_config}

      not valid_timeout?(dispatch.connect_timeout_ms) ->
        {:error, :invalid_dispatch_config}

      not is_boolean(dispatch.snapshot_cache) ->
        {:error, :invalid_dispatch_config}

      not valid_cache_entries?(dispatch.snapshot_cache_max_entries) ->
        {:error, :invalid_dispatch_config}

      not valid_cache_bytes?(dispatch.snapshot_cache_max_bytes) ->
        {:error, :invalid_dispatch_config}

      not valid_cache_ttl?(dispatch.snapshot_cache_ttl_seconds) ->
        {:error, :invalid_dispatch_config}

      not valid_local_path?(dispatch.tar_path) ->
        {:error, :invalid_dispatch_config}

      not valid_transport?(dispatch.transport) ->
        {:error, :invalid_dispatch_config}

      true ->
        {:ok, dispatch}
    end
  end

  def validate_config(_other), do: {:error, :invalid_dispatch_config}

  defp valid_host?(host),
    do: is_binary(host) and Regex.match?(@host_pattern, host)

  # Local paths handed to ssh/scp as argv elements: absolute,
  # lexically normalized, no NUL. Spaces are safe (argv, and the
  # trust check below binds the file itself).
  defp valid_local_path?(path) do
    is_binary(path) and Path.type(path) == :absolute and
      not String.contains?(path, <<0>>) and Path.expand(path) == path
  end

  # SSH config / known_hosts paths are spliced into `-o`
  # option values, where ssh splits on spaces and expands
  # `%` tokens and `~` (Opus L1): restrict them to the plain
  # path alphabet, like remote paths.
  defp valid_config_path?(path), do: valid_remote_path?(path)

  # Remote paths end up in the shell-quoted remote command and in
  # the scp destination; restrict them to a plain path alphabet
  # with no `..` component so quoting is belt-and-braces, never
  # load-bearing.
  defp valid_remote_path?(path) do
    is_binary(path) and Regex.match?(@remote_path_pattern, path) and
      Path.expand(path) == path
  end

  defp valid_remote_base?(path) do
    valid_remote_path?(path) and path != "/"
  end

  defp valid_id?(id), do: is_integer(id) and id >= 0 and id <= 4_294_967_295

  defp valid_timeout?(ms), do: is_integer(ms) and ms >= 1_000 and ms <= 60_000

  defp valid_cache_entries?(n), do: is_integer(n) and n >= 1 and n <= 64

  defp valid_cache_bytes?(n),
    do: is_integer(n) and n >= 1 and n <= 64 * 1024 * 1024 * 1024

  defp valid_cache_ttl?(s), do: is_integer(s) and s >= 60 and s <= 30 * 86_400

  defp valid_transport?(transport) do
    is_atom(transport) and transport not in [nil, true, false] and
      Code.ensure_loaded?(transport) and
      function_exported?(transport, :run_remote, 3) and
      function_exported?(transport, :transfer, 4)
  end

  # ------------------------------------------------------------------
  # Local trust (ssh/scp executables, config files)
  # ------------------------------------------------------------------

  @doc """
  Verifies the local dispatch trust chain before any dispatch
  execution: ssh/scp executable chains, plus the SSH config
  and pinned known_hosts files (regular, non-symlink,
  root/euid-owned, not group/other-writable).
  """
  @spec verify_local_trust(map()) :: :ok | {:error, atom()}
  def verify_local_trust(dispatch) do
    with {:ok, _ssh} <- verify_executable(dispatch.ssh_path),
         {:ok, _scp} <- verify_executable(dispatch.scp_path),
         {:ok, _tar} <- verify_executable(dispatch.tar_path),
         :ok <- verify_config_file(dispatch.ssh_config),
         :ok <- verify_no_set_env(dispatch.ssh_config) do
      verify_optional_config_file(dispatch.known_hosts)
    end
  end

  # `SetEnv` in the operator config cannot be overridden
  # from the command line and would inject environment into
  # the remote session (Opus M1): refuse any config carrying
  # it, for any host stanza.
  defp verify_no_set_env(path) do
    case File.read(path) do
      {:ok, content} ->
        if Regex.match?(~r/^\s*setenv\b/im, content) do
          {:error, :dispatch_config_untrusted}
        else
          :ok
        end

      {:error, _} ->
        {:error, :dispatch_config_unavailable}
    end
  end

  defp verify_executable(path) do
    case ExecutableTrust.verify_canonical(path) do
      {:ok, canonical} -> {:ok, canonical}
      {:error, :not_found} -> {:error, :executable_not_found}
      {:error, :untrusted} -> {:error, :executable_untrusted}
    end
  end

  defp verify_optional_config_file(nil), do: :ok
  defp verify_optional_config_file(path), do: verify_config_file(path)

  defp verify_config_file(path) do
    with {:ok, euid} <- effective_uid(),
         {:ok, %File.Stat{type: :regular, uid: uid, mode: mode}} <- File.lstat(path),
         true <- uid in [0, euid],
         true <- band(mode, 0o022) == 0 do
      :ok
    else
      {:error, :enoent} -> {:error, :dispatch_config_unavailable}
      _ -> {:error, :dispatch_config_untrusted}
    end
  end

  defp effective_uid do
    with {:ok, status} <- File.read("/proc/self/status"),
         [_, _real, effective] <- Regex.run(~r/^Uid:\s+(\d+)\s+(\d+)\s/m, status),
         {euid, ""} <- Integer.parse(effective) do
      {:ok, euid}
    else
      _ -> {:error, :dispatch_config_untrusted}
    end
  end

  # ------------------------------------------------------------------
  # SSH/SCP argv construction (public for audit tests)
  # ------------------------------------------------------------------

  @doc "Single-quotes one argv element for the remote shell."
  @spec shell_quote(String.t()) :: String.t()
  def shell_quote(value) when is_binary(value) do
    "'" <> String.replace(value, "'", "'\\''") <> "'"
  end

  @doc "The remote command string for an argv list: every element quoted."
  @spec remote_command([String.t(), ...]) :: String.t()
  def remote_command(argv), do: Enum.map_join(argv, " ", &shell_quote/1)

  defp ssh_options(dispatch) do
    connect_seconds = div(dispatch.connect_timeout_ms + 999, 1000)

    base = [
      "-F",
      dispatch.ssh_config,
      "-o",
      "BatchMode=yes",
      "-o",
      "ConnectTimeout=#{connect_seconds}",
      "-o",
      "ForwardAgent=no",
      "-o",
      "ForwardX11=no",
      "-o",
      "ClearAllForwardings=yes",
      "-o",
      "PermitLocalCommand=no",
      # SendEnv=-* clears accumulated config SendEnv patterns
      # (SendEnv=none would only add a pattern named "none").
      "-o",
      "SendEnv=-*",
      "-o",
      "ControlMaster=no",
      "-o",
      "ControlPath=none",
      "-o",
      "KnownHostsCommand=none",
      "-o",
      "UpdateHostKeys=no",
      "-o",
      "RequestTTY=no",
      "-o",
      "Tunnel=no",
      "-o",
      "RemoteCommand=none",
      "-o",
      "CheckHostIP=no",
      "-o",
      "LogLevel=QUIET",
      "-o",
      "ServerAliveInterval=15",
      "-o",
      "ServerAliveCountMax=4"
    ]

    host_key =
      if dispatch.known_hosts do
        [
          "-o",
          "StrictHostKeyChecking=yes",
          "-o",
          "UserKnownHostsFile=#{dispatch.known_hosts}",
          "-o",
          "GlobalKnownHostsFile=/dev/null"
        ]
      else
        []
      end

    base ++ host_key
  end

  @doc "Full local ssh argv running `remote_argv` on the dispatch host."
  @spec ssh_argv(map(), [String.t(), ...]) :: [String.t(), ...]
  def ssh_argv(dispatch, remote_argv) do
    [dispatch.ssh_path, "-q", "-T"] ++
      ssh_options(dispatch) ++ [dispatch.host, remote_command(remote_argv)]
  end

  @doc """
  Full local scp argv copying `local_paths` into `remote_dir`
  on the dispatch host, recursively with modes preserved.
  `remote_dir` must already match the restricted remote-path
  alphabet (it is the adapter-validated wrapper path).

  When the dispatch config names a non-default `:ssh_path`
  (the staged wrapper in the fleet image), scp is told via
  `-S` to spawn that program as its ssh transport: scp
  otherwise spawns ssh from its compiled-in default
  (`/usr/bin/ssh`), which the fleet image deliberately does
  not ship (Decision 34). With the default `:ssh_path` the
  argv is byte-identical to the pre-`-S` form — scp's own
  default already names the same program.
  """
  @spec scp_argv(map(), [Path.t()], Path.t()) :: [String.t(), ...]
  def scp_argv(dispatch, local_paths, remote_dir) do
    # "/usr/bin/ssh" is validate_config/1's :ssh_path default;
    # only a configured (staged) program needs naming via -S.
    ssh_program =
      if dispatch.ssh_path == "/usr/bin/ssh" do
        []
      else
        ["-S", dispatch.ssh_path]
      end

    [dispatch.scp_path] ++
      ssh_program ++
      ["-r", "-p", "-q"] ++
      ssh_options(dispatch) ++
      local_paths ++ ["#{dispatch.host}:#{remote_dir}/"]
  end

  @doc """
  Local tar argv archiving `basenames` under `parent` into
  `archive` (directory transfers move as one archive file;
  see the moduledoc). No compression: the route is
  bandwidth-capped and gate snapshots are mostly
  already-compressed content.
  """
  @spec tar_argv(map(), Path.t(), Path.t(), [String.t(), ...]) :: [String.t(), ...]
  def tar_argv(dispatch, archive, parent, basenames) do
    [dispatch.tar_path, "-cf", archive, "-C", parent, "--"] ++ basenames
  end

  @proxy_env_names ~w(http_proxy https_proxy all_proxy no_proxy
                      HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY)
  @env_allowlist ["PATH", "HOME", "XDG_RUNTIME_DIR"] ++ @proxy_env_names

  @doc """
  Port env for the local ssh/scp client: allowlisted values
  (including proxy variables the operator `ProxyCommand`
  needs) plus an explicit unset for every other inherited
  variable. Proxy values reach only the local client process.
  """
  @spec client_env() :: [{String.t(), String.t() | false}]
  def client_env do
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

    passthrough ++ [{"LANG", "C"}, {"LC_ALL", "C"}, {"LANGUAGE", false}] ++ unset
  end

  @doc """
  Removes exact proxy-variable values from transport output
  before it leaves the transport (Opus M3): ssh/ProxyCommand
  diagnostics merged into client output must never carry the
  credential-bearing proxy URL into receipts or errors.
  """
  @spec redact_output(binary()) :: binary()
  def redact_output(output) when is_binary(output) do
    Enum.reduce(@proxy_env_names, output, fn name, acc ->
      case System.get_env(name) do
        value when is_binary(value) and byte_size(value) >= 8 ->
          String.replace(acc, value, "[redacted-proxy]")

        _ ->
          acc
      end
    end)
  end

  # ------------------------------------------------------------------
  # Prepare: image binding + remote staging
  # ------------------------------------------------------------------

  @doc """
  Prepares dispatch for one staged check: binds the image
  identity across hosts, creates the remote disposable
  wrapper, transfers snapshot + seccomp (or, with the
  snapshot cache enabled, leases the hash-keyed cached
  snapshot and transfers only the seccomp — populating the
  cache by transfer on a miss), and re-verifies the remote
  tree against the locally computed hashes.

  On success the staging map's `path`/`seccomp_path` point at
  the remote copies (local paths preserved under
  `local_path`/`local_seccomp_path`) and `staging.dispatch`
  carries host, wrapper, wrapper identity, pinned/remote
  image, image Id, and cache state. On failure returns
  `{:error, reason, staging}` with whatever dispatch state
  cleanup must account for (`wrapper_state: :none | :unknown`
  when no wrapper path is known).
  """
  @spec prepare(map(), map()) :: {:ok, map()} | {:error, atom(), map()}
  def prepare(cfg, staging) do
    dispatch = cfg.dispatch

    with {:ok, image_id} <- remote_anchor_image_id(cfg),
         {:ok, remote_image} <- remote_image(cfg, image_id),
         {:ok, wrapper, wrapper_identity} <- create_wrapper(cfg) do
      staging =
        Map.merge(staging, %{
          local_path: staging.path,
          local_seccomp_path: staging.seccomp_path,
          path: Path.join(wrapper, "snapshot"),
          seccomp_path: Path.join(wrapper, "seccomp.json"),
          dispatch: %{
            host: dispatch.host,
            wrapper: wrapper,
            wrapper_identity: wrapper_identity,
            wrapper_state: :created,
            pinned_image: cfg.image,
            remote_image: remote_image,
            image_id: image_id,
            image_binding: :remote_anchor,
            cache: initial_cache_state(dispatch)
          }
        })

      prepare_staging(cfg, staging)
    else
      {:error, reason, wrapper_state} ->
        {:error, reason,
         Map.put(staging, :dispatch, %{
           host: dispatch.host,
           wrapper: nil,
           wrapper_identity: nil,
           wrapper_state: wrapper_state,
           pinned_image: cfg.image,
           remote_image: nil,
           image_id: nil,
           image_binding: nil,
           cache: initial_cache_state(dispatch)
         })}
    end
  end

  defp initial_cache_state(%{snapshot_cache: true}) do
    %{
      status: :not_attempted,
      outcome: nil,
      lease_token: nil,
      entry: nil,
      entry_identity: nil,
      tmp: nil,
      tmp_identity: nil,
      evicted: 0,
      cache_entries: nil,
      cache_bytes: nil,
      retried: false,
      corrupt_evicted: false
    }
  end

  defp initial_cache_state(_dispatch), do: nil

  defp put_cache(staging, updates) do
    cache = Map.merge(staging.dispatch.cache, updates)
    put_in(staging.dispatch.cache, cache)
  end

  # Without the cache (or bypassing it for an oversize
  # snapshot) staging is exactly the pre-cache route:
  # snapshot + seccomp into the disposable wrapper, verified.
  defp prepare_staging(cfg, staging) do
    dispatch = cfg.dispatch

    cond do
      not dispatch.snapshot_cache ->
        transfer_and_verify(cfg, staging)

      not is_integer(Map.get(staging, :snapshot_bytes)) ->
        {:error, :dispatch_staging_failed, staging}

      staging.snapshot_bytes > dispatch.snapshot_cache_max_bytes ->
        staging =
          put_cache(staging, %{status: :bypass_too_large, outcome: :bypass_too_large})

        transfer_and_verify(cfg, staging)

      true ->
        prepare_cached(cfg, staging)
    end
  end

  defp transfer_and_verify(cfg, staging) do
    with :ok <-
           transfer_paths(
             cfg,
             [staging.local_path, staging.local_seccomp_path],
             staging.dispatch.wrapper
           ),
         :ok <- verify_remote(cfg, staging) do
      {:ok, staging}
    else
      {:error, reason} -> {:error, reason, staging}
    end
  end

  defp prepare_cached(cfg, staging) do
    dispatch = cfg.dispatch

    if Regex.match?(@image_id_pattern, staging.hash) do
      token = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
      entry = dispatch.remote_base <> "/vaos-cache/" <> staging.hash

      staging =
        put_cache(staging, %{status: :acquiring, lease_token: token, entry: entry})

      case cache_acquire(cfg, staging) do
        {:ok, %{"status" => "hit"} = reply} ->
          prepare_cache_hit(cfg, staging, entry, reply)

        {:ok, %{"status" => "miss", "tmp" => tmp} = reply} ->
          with {:ok, tmp_identity} <- reply_identity(reply),
               {:ok, occupancy} <- reply_occupancy(reply),
               true <- valid_cache_tmp_path?(dispatch.remote_base, tmp) do
            staging =
              put_cache(
                staging,
                Map.merge(occupancy, %{
                  status: :populating,
                  tmp: tmp,
                  tmp_identity: tmp_identity,
                  corrupt_evicted:
                    staging.dispatch.cache.corrupt_evicted or
                      reply["corrupt_evicted"] == true
                })
              )

            populate_cache(cfg, staging)
          else
            _ -> {:error, :dispatch_staging_failed, staging}
          end

        {:ok, %{"status" => "corrupt_retained"} = reply} ->
          {:error, :dispatch_staging_mismatch,
           put_cache(staging, %{
             status: :corrupt_retained,
             evicted: reply_evicted(reply)
           })}

        {:ok, %{"status" => "no_space"} = reply} ->
          {:error, :dispatch_staging_failed,
           put_cache(staging, %{status: :no_space, evicted: reply_evicted(reply)})}

        _other ->
          {:error, :dispatch_staging_failed, staging}
      end
    else
      {:error, :dispatch_staging_mismatch, staging}
    end
  end

  defp prepare_cache_hit(cfg, staging, entry, reply) do
    with {:ok, identity} <- reply_identity(reply),
         {:ok, occupancy} <- reply_occupancy(reply) do
      staging =
        staging
        |> put_cache(
          Map.merge(occupancy, %{
            status: :hit,
            outcome: :hit,
            entry_identity: identity
          })
        )
        |> Map.put(:path, entry <> "/snapshot")

      case transfer_paths(cfg, [staging.local_seccomp_path], staging.dispatch.wrapper) do
        :ok -> verify_prepared(cfg, staging)
        {:error, reason} -> {:error, reason, staging}
      end
    else
      _ -> {:error, :dispatch_staging_failed, staging}
    end
  end

  # Cache miss: transfer the snapshot into the populate tmp
  # directory and the seccomp into the wrapper, hash-verify
  # the tmp tree before publishing, publish atomically under
  # the cache flock, then verify the published entry again
  # (the same before-create verify a hit gets).
  defp populate_cache(cfg, staging) do
    cache = staging.dispatch.cache

    with :ok <- transfer_paths(cfg, [staging.local_path], cache.tmp),
         :ok <- transfer_paths(cfg, [staging.local_seccomp_path], staging.dispatch.wrapper),
         :ok <-
           verify_detailed(cfg, staging, cache.tmp, cache.tmp_identity, cache.tmp <> "/snapshot")
           |> detailed_result() do
      staging = put_cache(staging, %{status: :publishing})

      case cache_publish(cfg, staging) do
        {:ok, %{"status" => status} = reply}
        when status in ["stored", "existed"] ->
          with {:ok, identity} <- reply_identity(reply),
               {:ok, occupancy} <- reply_occupancy(reply) do
            outcome =
              cond do
                cache.corrupt_evicted -> :miss_stored_after_corrupt_eviction
                status == "stored" -> :miss_stored
                true -> :miss_existed
              end

            staging =
              staging
              |> put_cache(
                Map.merge(occupancy, %{
                  status: :stored,
                  outcome: outcome,
                  entry_identity: identity,
                  tmp: nil,
                  tmp_identity: nil,
                  evicted: cache.evicted + occupancy.evicted
                })
              )
              |> Map.put(:path, cache.entry <> "/snapshot")

            verify_prepared(cfg, staging)
          else
            _ -> {:error, :dispatch_staging_failed, staging}
          end

        {:ok, %{"status" => "corrupt_retained"}} ->
          {:error, :dispatch_staging_mismatch, put_cache(staging, %{status: :populating})}

        _other ->
          {:error, :dispatch_staging_failed, staging}
      end
    else
      {:error, reason} -> {:error, reason, staging}
    end
  end

  defp detailed_result(:ok), do: :ok
  defp detailed_result({:error, reason, _detail}), do: {:error, reason}

  defp reply_identity(%{"dev" => dev, "ino" => ino})
       when is_integer(dev) and dev >= 0 and is_integer(ino) and ino > 0,
       do: {:ok, {dev, ino}}

  defp reply_identity(_reply), do: :error

  defp reply_occupancy(reply) do
    case reply do
      %{"evicted" => evicted, "cache_entries" => entries, "cache_bytes" => bytes}
      when is_integer(evicted) and evicted >= 0 and is_integer(entries) and
             entries >= 0 and is_integer(bytes) and bytes >= 0 ->
        {:ok, %{evicted: evicted, cache_entries: entries, cache_bytes: bytes}}

      _ ->
        :error
    end
  end

  defp reply_evicted(%{"evicted" => evicted}) when is_integer(evicted) and evicted >= 0,
    do: evicted

  defp reply_evicted(_reply), do: 0

  defp valid_cache_tmp_path?(remote_base, tmp) when is_binary(tmp) do
    prefix = remote_base <> "/vaos-cache/.tmp-"

    String.starts_with?(tmp, prefix) and
      Regex.match?(
        ~r/\A[a-zA-Z0-9_-]+\z/,
        binary_part(tmp, byte_size(prefix), byte_size(tmp) - byte_size(prefix))
      )
  end

  defp valid_cache_tmp_path?(_remote_base, _tmp), do: false

  defp cache_acquire(cfg, staging) do
    dispatch = cfg.dispatch
    cache = staging.dispatch.cache

    run_cache_script(
      cfg,
      [
        "acquire",
        dispatch.remote_base,
        staging.hash,
        cache.lease_token,
        Integer.to_string(staging.snapshot_bytes),
        Integer.to_string(cfg.max_snapshot_entries),
        Integer.to_string(dispatch.snapshot_cache_ttl_seconds),
        Integer.to_string(dispatch.snapshot_cache_max_entries),
        Integer.to_string(dispatch.snapshot_cache_max_bytes)
      ],
      cfg.snapshot_prepare_timeout_ms
    )
  end

  defp cache_publish(cfg, staging) do
    dispatch = cfg.dispatch
    cache = staging.dispatch.cache
    {tmp_dev, tmp_ino} = cache.tmp_identity

    run_cache_script(
      cfg,
      [
        "publish",
        dispatch.remote_base,
        staging.hash,
        cache.lease_token,
        cache.tmp,
        Integer.to_string(tmp_dev),
        Integer.to_string(tmp_ino),
        Integer.to_string(staging.snapshot_bytes),
        Integer.to_string(cfg.max_snapshot_entries),
        Integer.to_string(dispatch.snapshot_cache_ttl_seconds),
        Integer.to_string(dispatch.snapshot_cache_max_entries),
        Integer.to_string(dispatch.snapshot_cache_max_bytes)
      ],
      cfg.snapshot_prepare_timeout_ms
    )
  end

  defp run_cache_script(cfg, args, timeout_ms) do
    dispatch = cfg.dispatch
    argv = [dispatch.remote_python_path, "-I", "-c", cache_script()] ++ args

    case dispatch.transport.run_remote(dispatch, argv,
           timeout_ms: timeout_ms,
           max_output_bytes: 65_536
         ) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_json_object(output) do
          {:ok, %{"ok" => true} = reply} -> {:ok, reply}
          _ -> {:error, :dispatch_staging_failed}
        end

      _other ->
        {:error, :dispatch_staging_failed}
    end
  end

  # Pinned image -> config Id, resolved on the dispatch host
  # (remote anchor, Decision 31): the pinned reference is
  # inspected over the dispatch transport and must carry the
  # pinned digest exactly — the host's copy is the original
  # build, so its manifest digest is the pinned one. A
  # missing image, a mismatched digest, or an unreachable
  # host is a dispatch refusal, never a pull, with the same
  # refusal classes the local pre-stage binding used.
  defp remote_anchor_image_id(cfg) do
    dispatch = cfg.dispatch
    argv = [dispatch.remote_podman_path, "image", "inspect", cfg.image]

    case dispatch.transport.run_remote(dispatch, argv,
           timeout_ms: cfg.client_timeout_ms,
           max_output_bytes: 1_048_576
         ) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_image_inspect(output) do
          {:ok, %{"Id" => id, "Digest" => digest}}
          when is_binary(id) and is_binary(digest) ->
            # Credo waiver: Image-id/digest binding check is nested inside the inspect-decode case that
            # produces both values.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if Regex.match?(@image_id_pattern, id) and
                 digest == digest_part(cfg.image) do
              {:ok, id}
            else
              {:error, :dispatch_image_unverified, :none}
            end

          _ ->
            {:error, :dispatch_image_unverified, :none}
        end

      {:ok, %{exit_status: _}} ->
        {:error, :dispatch_image_missing, :none}

      {:error, _} ->
        {:error, :dispatch_image_unverified, :none}
    end
  end

  # Same config Id on the remote host -> remote digest
  # reference. Repository name must match the pinned image's;
  # the digest may (and after save/load, will) differ.
  defp remote_image(cfg, image_id) do
    dispatch = cfg.dispatch
    argv = [dispatch.remote_podman_path, "image", "inspect", image_id]

    case dispatch.transport.run_remote(dispatch, argv,
           timeout_ms: cfg.client_timeout_ms,
           max_output_bytes: 1_048_576
         ) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_image_inspect(output) do
          {:ok, %{"Id" => ^image_id, "Digest" => digest} = inspect}
          when is_binary(digest) ->
            repository = repository_part(cfg.image)

            # Credo waiver: Remote-image binding check is nested inside the inspect-decode case that
            # produces the digest.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if Regex.match?(@digest_pattern, digest) and
                 repository_bound?(inspect, repository, digest) do
              {:ok, repository <> "@" <> digest}
            else
              {:error, :dispatch_image_unverified, :none}
            end

          _ ->
            {:error, :dispatch_image_unverified, :none}
        end

      {:ok, %{exit_status: _}} ->
        {:error, :dispatch_image_missing, :none}

      {:error, _} ->
        {:error, :dispatch_image_unverified, :none}
    end
  end

  defp repository_bound?(inspect, repository, digest) do
    tags = List.wrap(inspect["RepoTags"])
    digests = List.wrap(inspect["RepoDigests"])

    Enum.any?(tags, fn
      tag when is_binary(tag) ->
        case String.split(tag, ":") do
          parts when length(parts) >= 2 ->
            parts |> Enum.drop(-1) |> Enum.join(":") == repository

          _ ->
            false
        end

      _ ->
        false
    end) or (repository <> "@" <> digest) in digests
  end

  defp repository_part(image) do
    image |> String.split("@", parts: 2) |> hd()
  end

  defp digest_part(image) do
    case String.split(image, "@", parts: 2) do
      [_, digest] -> digest
      _ -> image
    end
  end

  defp decode_image_inspect(output) when is_binary(output) do
    case :json.decode(output) do
      [inspect] when is_map(inspect) -> {:ok, inspect}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp decode_image_inspect(_), do: :error

  # Credo waiver: Wrapper creation validates transport reply shapes and identity; branches are distinct
  # dispatch-staging refusals.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp create_wrapper(cfg) do
    dispatch = cfg.dispatch
    argv = [dispatch.remote_python_path, "-I", "-c", create_script(), dispatch.remote_base]

    case dispatch.transport.run_remote(dispatch, argv,
           timeout_ms: cfg.client_timeout_ms,
           max_output_bytes: 65_536
         ) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_json_object(output) do
          {:ok, %{"ok" => true, "wrapper" => wrapper, "dev" => dev, "ino" => ino}}
          when is_binary(wrapper) and is_integer(dev) and dev >= 0 and
                 is_integer(ino) and ino > 0 ->
            # Credo waiver: Wrapper-path validation is nested inside the reply-shape case that yields the
            # wrapper path.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if valid_wrapper_path?(dispatch.remote_base, wrapper) do
              {:ok, wrapper, {dev, ino}}
            else
              {:error, :dispatch_staging_failed, :unknown}
            end

          _ ->
            {:error, :dispatch_staging_failed, :unknown}
        end

      {:ok, %{exit_status: _}} ->
        # The script refused before creating (base/parent
        # validation) or failed midway; creation is not proven
        # either way, so cleanup accounts it as unknown rather
        # than claiming nothing exists remotely.
        {:error, :dispatch_staging_failed, :unknown}

      {:error, _} ->
        {:error, :dispatch_staging_failed, :unknown}
    end
  end

  # The wrapper path comes back from the remote host; never
  # trust it beyond the exact expected shape under the
  # configured base before using it in scp destinations or
  # remote argv.
  defp valid_wrapper_path?(remote_base, wrapper) do
    prefix = remote_base <> "/vaos-sbx-"

    String.starts_with?(wrapper, prefix) and
      Regex.match?(
        ~r/\A[a-zA-Z0-9_-]+\z/,
        binary_part(wrapper, byte_size(prefix), byte_size(wrapper) - byte_size(prefix))
      )
  end

  defp transfer_paths(cfg, local_paths, remote_dir) do
    dispatch = cfg.dispatch

    case dispatch.transport.transfer(
           dispatch,
           local_paths,
           remote_dir,
           timeout_ms: cfg.snapshot_prepare_timeout_ms,
           max_output_bytes: 65_536,
           max_snapshot_entries: cfg.max_snapshot_entries,
           max_snapshot_bytes: cfg.max_snapshot_bytes
         ) do
      {:ok, %{exit_status: 0}} -> :ok
      _ -> {:error, :dispatch_transfer_failed}
    end
  end

  @doc """
  Re-verifies the remote staging tree against the locally
  computed snapshot hash and seccomp SHA-256. Run after
  transfer/acquire (in `prepare/2`), again before start, and
  again after a completed run before any receipt. With the
  snapshot cache enabled, a snapshot-hash mismatch on a
  leased cache entry additionally evicts that entry (when
  no other check leases it) so corruption is not re-hit;
  the verify still refuses either way.
  """
  @spec verify_remote(map(), map()) :: :ok | {:error, :dispatch_staging_mismatch}
  def verify_remote(cfg, staging) do
    {parent, parent_identity} = snapshot_parent(staging)

    case verify_detailed(cfg, staging, parent, parent_identity, staging.path) do
      :ok ->
        :ok

      {:error, reason, detail} ->
        if snapshot_side?(detail), do: evict_corrupt_cache(cfg, staging)
        {:error, reason}
    end
  end

  # Prepare-time verify of a leased cache entry: a
  # snapshot-side failure evicts the entry and retries the
  # whole acquire once as a miss (fresh transfer, fresh
  # verify) when eviction succeeded; anything else refuses.
  # The corrupt tree never reaches create either way.
  defp verify_prepared(cfg, staging) do
    {parent, parent_identity} = snapshot_parent(staging)

    case verify_detailed(cfg, staging, parent, parent_identity, staging.path) do
      :ok ->
        touch_cache(cfg, staging)
        {:ok, staging}

      {:error, reason, detail} ->
        cache = staging.dispatch.cache

        cond do
          snapshot_side?(detail) and not cache.retried ->
            # Credo waiver: Corrupt-cache eviction retry is nested inside the snapshot-mismatch cond branch
            # that triggers it.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            case evict_corrupt_cache(cfg, staging) do
              evicted when evicted in [:evicted, :not_present] ->
                staging =
                  staging
                  |> put_cache(%{
                    status: :not_attempted,
                    outcome: nil,
                    lease_token: nil,
                    entry_identity: nil,
                    retried: true,
                    corrupt_evicted: true,
                    evicted: cache.evicted + 1
                  })
                  |> Map.put(:path, staging.dispatch.wrapper <> "/snapshot")

                prepare_cached(cfg, staging)

              _retained_or_error ->
                {:error, reason, staging}
            end

          snapshot_side?(detail) ->
            _ = evict_corrupt_cache(cfg, staging)
            {:error, reason, staging}

          true ->
            {:error, reason, staging}
        end
    end
  end

  defp snapshot_side?(detail),
    do:
      detail in [
        :hash_mismatch,
        :entries_mismatch,
        :bytes_mismatch,
        :over_cap,
        :snapshot_refused
      ]

  # Sliding-TTL + lease refresh, once per check after the
  # prepare verify succeeds (Opus H2/M3) — not on every
  # re-verify, to keep ssh round trips off the hit path.
  # Best-effort: a failed touch only risks earlier expiry,
  # never a wrong tree.
  defp touch_cache(cfg, staging) do
    case staging.dispatch.cache do
      %{status: status, lease_token: token}
      when status in [:hit, :stored] and is_binary(token) ->
        _ =
          run_cache_script(
            cfg,
            ["touch", cfg.dispatch.remote_base, staging.hash, token],
            cfg.client_timeout_ms
          )

        :ok

      _other ->
        :ok
    end
  end

  # The snapshot tree's parent directory: the disposable
  # wrapper without the cache (or on bypass), the leased
  # cache entry with it.
  defp snapshot_parent(staging) do
    info = staging.dispatch

    case info.cache do
      %{status: status, entry: entry, entry_identity: identity}
      when status in [:hit, :stored] and is_binary(entry) and is_tuple(identity) ->
        {entry, identity}

      _other ->
        {info.wrapper, info.wrapper_identity}
    end
  end

  # Credo waiver: Remote verify enumerates hash/identity/occupancy mismatch classes; each branch is a
  # distinct fail-closed mismatch reason.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp verify_detailed(cfg, staging, parent, {parent_dev, parent_ino}, snapshot_path) do
    dispatch = cfg.dispatch
    {dev, ino} = staging.dispatch.wrapper_identity

    argv = [
      dispatch.remote_python_path,
      "-I",
      "-c",
      verify_script(),
      staging.dispatch.wrapper,
      Integer.to_string(dev),
      Integer.to_string(ino),
      parent,
      Integer.to_string(parent_dev),
      Integer.to_string(parent_ino),
      snapshot_path,
      Integer.to_string(staging.snapshot_mode),
      Integer.to_string(cfg.max_snapshot_entries),
      Integer.to_string(cfg.max_snapshot_bytes)
    ]

    case dispatch.transport.run_remote(dispatch, argv,
           timeout_ms: cfg.snapshot_prepare_timeout_ms,
           max_output_bytes: 65_536
         ) do
      {:ok, %{exit_status: 0, output: output}} ->
        case decode_json_object(output) do
          {:ok,
           %{
             "ok" => true,
             "hash" => hash,
             "seccomp_sha256" => seccomp_sha256,
             "entries" => entries,
             "bytes" => bytes
           }}
          when is_integer(entries) and is_integer(bytes) ->
            # Credo waiver: Mismatch classification cond is nested inside the reply-shape case that yields
            # the compared fields.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            cond do
              hash != staging.hash ->
                {:error, :dispatch_staging_mismatch, :hash_mismatch}

              seccomp_sha256 != staging.seccomp_sha256 ->
                {:error, :dispatch_staging_mismatch, :seccomp_mismatch}

              entries > cfg.max_snapshot_entries or bytes > cfg.max_snapshot_bytes ->
                {:error, :dispatch_staging_mismatch, :over_cap}

              is_integer(Map.get(staging, :snapshot_entries)) and
                  entries != staging.snapshot_entries ->
                {:error, :dispatch_staging_mismatch, :entries_mismatch}

              is_integer(Map.get(staging, :snapshot_bytes)) and
                  bytes != staging.snapshot_bytes ->
                {:error, :dispatch_staging_mismatch, :bytes_mismatch}

              true ->
                :ok
            end

          _ ->
            {:error, :dispatch_staging_mismatch, :unknown}
        end

      {:ok, %{output: output}} ->
        # The verify script reports which side refused
        # (snapshot tree vs seccomp vs wrapper identity) as
        # JSON before exiting non-zero, so cache eviction
        # can distinguish a corrupt entry from a transport
        # failure (no JSON at all) and from a seccomp fault.
        case decode_json_object(output) do
          {:ok, %{"ok" => false, "reason" => reason}}
          when reason in ["snapshot", "parent"] ->
            {:error, :dispatch_staging_mismatch, :snapshot_refused}

          {:ok, %{"ok" => false, "reason" => "seccomp"}} ->
            {:error, :dispatch_staging_mismatch, :seccomp_mismatch}

          {:ok, %{"ok" => false, "reason" => "wrapper"}} ->
            {:error, :dispatch_staging_mismatch, :staging_refused}

          _other ->
            {:error, :dispatch_staging_mismatch, :unknown}
        end

      _ ->
        {:error, :dispatch_staging_mismatch, :unknown}
    end
  end

  # Best-effort eviction of a hash-mismatched cache entry.
  # The refusal stands regardless of the outcome; a retained
  # entry (other leases, identity mismatch, transport
  # failure) is re-verified and re-refused on the next hit.
  defp evict_corrupt_cache(cfg, staging) do
    info = staging.dispatch

    case info.cache do
      %{status: status, lease_token: token, entry_identity: {dev, ino}}
      when status in [:hit, :stored] and is_binary(token) ->
        case run_cache_script(
               cfg,
               [
                 "evict",
                 cfg.dispatch.remote_base,
                 staging.hash,
                 token,
                 Integer.to_string(dev),
                 Integer.to_string(ino),
                 Integer.to_string(cfg.max_snapshot_entries)
               ],
               cfg.snapshot_prepare_timeout_ms
             ) do
          {:ok, %{"status" => "evicted"}} -> :evicted
          {:ok, %{"status" => "not_present"}} -> :not_present
          {:ok, %{"status" => "retained"}} -> :retained
          _other -> :error
        end

      _other ->
        :error
    end
  end

  @doc """
  Removes the remote wrapper by pinned identity and settles
  this check's snapshot-cache state. Returns
  `%{dispatch_staging: outcome, dispatch_cache: outcome | nil}`:
  `dispatch_staging` is `:removed`, `:not_present` (prepare
  proved no wrapper was created), or `:remove_failed`
  (identity mismatch, unknown creation state, or transport
  failure — the tree, if any, is left untouched rather than
  deleted by pathname). `dispatch_cache` is `nil` when the
  cache is disabled; otherwise `:retained` (lease released,
  entry kept for reuse — presence only, validity is
  re-verified on every hit), `:not_present` (no entry/lease
  remains for this check), `:bypassed` (oversize snapshot
  used the wrapper route), or `:remove_failed` (cache state
  unresolved).
  """
  @spec remove_remote(map(), map()) :: %{
          dispatch_staging: :removed | :not_present | :remove_failed,
          dispatch_cache:
            :retained
            | :not_present
            | :bypassed
            | :corrupt_retained
            | :remove_failed
            | nil
        }
  def remove_remote(cfg, staging) do
    %{
      dispatch_staging: remove_wrapper(cfg, staging),
      dispatch_cache: settle_cache(cfg, staging)
    }
  end

  # Credo waiver: Wrapper removal enumerates transport/reply/absence outcomes; branches are distinct
  # removed/failed results.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp remove_wrapper(cfg, staging) do
    dispatch = cfg.dispatch
    info = Map.get(staging, :dispatch)

    cond do
      is_nil(info) ->
        :remove_failed

      info.wrapper_state == :none ->
        :not_present

      info.wrapper_state != :created or is_nil(info.wrapper) ->
        :remove_failed

      true ->
        {dev, ino} = info.wrapper_identity

        argv = [
          dispatch.remote_python_path,
          "-I",
          "-c",
          remove_script(),
          info.wrapper,
          Integer.to_string(dev),
          Integer.to_string(ino),
          Integer.to_string(cfg.max_snapshot_entries + 16)
        ]

        case dispatch.transport.run_remote(dispatch, argv,
               timeout_ms: cfg.snapshot_prepare_timeout_ms + 5_000,
               max_output_bytes: 65_536
             ) do
          {:ok, %{exit_status: 0, output: output}} ->
            # Credo waiver: Removal reply decode is nested inside the exit-status-0 clause where the reply
            # is admissible evidence.
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            case decode_json_object(output) do
              {:ok, %{"ok" => true}} -> :removed
              _ -> :remove_failed
            end

          _ ->
            :remove_failed
        end
    end
  end

  defp settle_cache(cfg, staging) do
    info = Map.get(staging, :dispatch)

    cond do
      not cfg.dispatch.snapshot_cache ->
        nil

      is_nil(info) or is_nil(info.cache) ->
        :remove_failed

      true ->
        settle_cache_state(cfg, staging, info.cache)
    end
  end

  defp settle_cache_state(_cfg, _staging, %{status: :not_attempted}), do: :not_present
  defp settle_cache_state(_cfg, _staging, %{status: :bypass_too_large}), do: :bypassed
  defp settle_cache_state(_cfg, _staging, %{status: :no_space}), do: :not_present

  defp settle_cache_state(_cfg, _staging, %{status: :corrupt_retained}),
    do: :corrupt_retained

  defp settle_cache_state(cfg, staging, %{status: :acquiring} = cache) do
    # Acquire outcome unknown: a lease and/or populate tmp
    # may exist under names we never learned. Release the
    # lease by token, but report unresolved — the tmp, if
    # any, is reaped as stale by a later acquire.
    _ = release_lease(cfg, staging, cache)
    :remove_failed
  end

  defp settle_cache_state(cfg, _staging, %{status: :populating} = cache) do
    case remove_cache_tmp(cfg, cache) do
      :ok -> :not_present
      :error -> :remove_failed
    end
  end

  defp settle_cache_state(cfg, staging, %{status: :publishing} = cache) do
    tmp_result = remove_cache_tmp(cfg, cache)
    lease_result = release_lease(cfg, staging, cache)

    cond do
      tmp_result != :ok -> :remove_failed
      lease_result == :error -> :remove_failed
      lease_result == :entry_present -> :retained
      true -> :not_present
    end
  end

  defp settle_cache_state(cfg, staging, %{status: status} = cache)
       when status in [:hit, :stored] do
    case release_lease(cfg, staging, cache) do
      :entry_present -> :retained
      :entry_absent -> :not_present
      :error -> :remove_failed
    end
  end

  defp settle_cache_state(_cfg, _staging, _cache), do: :remove_failed

  # Returns :entry_present | :entry_absent | :error.
  defp release_lease(cfg, staging, cache) do
    case run_cache_script(
           cfg,
           ["release", cfg.dispatch.remote_base, staging.hash, cache.lease_token],
           cfg.client_timeout_ms
         ) do
      {:ok, %{"entry_present" => true}} -> :entry_present
      {:ok, %{"entry_present" => false}} -> :entry_absent
      _other -> :error
    end
  end

  defp remove_cache_tmp(cfg, cache) do
    {dev, ino} = cache.tmp_identity

    case run_cache_script(
           cfg,
           [
             "remove_tmp",
             cfg.dispatch.remote_base,
             cache.tmp,
             Integer.to_string(dev),
             Integer.to_string(ino),
             Integer.to_string(cfg.max_snapshot_entries)
           ],
           cfg.snapshot_prepare_timeout_ms
         ) do
      {:ok, %{"status" => status}} when status in ["removed", "not_present"] -> :ok
      _other -> :error
    end
  end

  @doc """
  Runs one Podman client argv on the remote host: the local
  podman path (argv element 0) is replaced with the remote
  podman path; every other element is the adapter's own.
  """
  @spec client(map(), [String.t(), ...], keyword()) ::
          {:ok, DispatchTransport.result()} | {:error, atom()}
  def client(cfg, [_local_podman | args], opts) do
    dispatch = cfg.dispatch
    dispatch.transport.run_remote(dispatch, [dispatch.remote_podman_path | args], opts)
  end

  defp decode_json_object(output) when is_binary(output) do
    case :json.decode(output) do
      %{} = object -> {:ok, object}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp decode_json_object(_), do: :error

  # ------------------------------------------------------------------
  # Remote helper scripts (fixed strings; args are data)
  # ------------------------------------------------------------------

  defp create_script do
    """
    import json,os,shutil,stat,sys,tempfile
    base=sys.argv[1]
    if shutil.disk_usage(os.path.dirname(base)).free<2147483648:
        raise SystemExit(3)
    try:
        st=os.lstat(base)
    except FileNotFoundError:
        parent=os.path.dirname(base)
        pst=os.lstat(parent)
        if not stat.S_ISDIR(pst.st_mode) or pst.st_uid!=os.geteuid() or stat.S_IMODE(pst.st_mode)&0o022:
            raise SystemExit(3)
        os.mkdir(base,0o700)
        st=os.lstat(base)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.geteuid() or stat.S_IMODE(st.st_mode)&0o077:
        raise SystemExit(3)
    w=tempfile.mkdtemp(prefix="vaos-sbx-",dir=base)
    os.chmod(w,0o700)
    wst=os.lstat(w)
    print(json.dumps({"ok":True,"wrapper":w,"dev":wst.st_dev,"ino":wst.st_ino}))
    """
  end

  # Tree hash in the snapshot helper's exact format:
  # entries (rel, "dir:%o"|"file:%o" % mode, file_sha256|"")
  # sorted, each rel + NUL + kind_mode + NUL + hash + LF.
  defp verify_script do
    """
    import hashlib,json,os,stat,sys
    wrapper,dev,ino,parent,pdev,pino,snap,root_mode,max_entries,max_bytes=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),sys.argv[4],int(sys.argv[5]),int(sys.argv[6]),sys.argv[7],int(sys.argv[8]),int(sys.argv[9]),int(sys.argv[10])
    def refuse(reason="snapshot"):
        print(json.dumps({"ok":False,"reason":reason}))
        raise SystemExit(3)
    wst=os.lstat(wrapper)
    if not stat.S_ISDIR(wst.st_mode) or wst.st_uid!=os.geteuid() or stat.S_IMODE(wst.st_mode)&0o077:
        refuse("wrapper")
    if (wst.st_dev,wst.st_ino)!=(dev,ino):
        refuse("wrapper")
    if snap!=os.path.join(parent,"snapshot"):
        refuse("parent")
    pst=os.lstat(parent)
    if not stat.S_ISDIR(pst.st_mode) or pst.st_uid!=os.geteuid() or stat.S_IMODE(pst.st_mode)&0o077:
        refuse("parent")
    if (pst.st_dev,pst.st_ino)!=(pdev,pino):
        refuse("parent")
    entries=[]
    total=[0,0]
    def hash_file(path,lst):
        fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|getattr(os,"O_NONBLOCK",0))
        try:
            st=os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_nlink!=1:
                refuse()
            if (st.st_dev,st.st_ino)!=(lst.st_dev,lst.st_ino):
                refuse()
            digest=hashlib.sha256()
            while True:
                chunk=os.read(fd,262144)
                if not chunk:
                    break
                total[1]+=len(chunk)
                if total[1]>max_bytes:
                    refuse()
                digest.update(chunk)
            return digest.hexdigest()
        finally:
            os.close(fd)
    def walk(path,prefix,depth):
        if depth>32:
            refuse()
        with os.scandir(path) as it:
            names=sorted(e.name for e in it)
        for name in names:
            total[0]+=1
            if total[0]>max_entries:
                refuse()
            rel=name if not prefix else prefix+"/"+name
            child=os.path.join(path,name)
            lst=os.lstat(child)
            # Full mode, allowlisted (Opus modes review L4):
            # masking &0o777 made setuid/setgid/sticky bits
            # invisible to the hash, so a 04755 file hashed as
            # file:755. The declared policy is dirs 0o755,
            # files 0o644/0o755, nothing else; the hash format
            # is unchanged for conforming trees.
            mode=stat.S_IMODE(lst.st_mode)
            if stat.S_ISDIR(lst.st_mode):
                if mode!=0o755:
                    refuse()
                entries.append((rel,"dir:%o"%mode,""))
                walk(child,rel,depth+1)
            elif stat.S_ISREG(lst.st_mode):
                if lst.st_nlink!=1:
                    refuse()
                if mode not in (0o644,0o755):
                    refuse()
                entries.append((rel,"file:%o"%mode,hash_file(child,lst)))
            else:
                refuse()
    sst=os.lstat(snap)
    if not stat.S_ISDIR(sst.st_mode):
        refuse()
    if root_mode!=0o755 or stat.S_IMODE(sst.st_mode)!=root_mode:
        refuse()
    walk(snap,"",0)
    entries.append((".","dir:%o"%root_mode,""))
    digest=hashlib.sha256()
    for rel,kind_mode,file_hash in sorted(entries):
        digest.update(rel.encode()+b"\\0"+kind_mode.encode()+b"\\0"+file_hash.encode()+b"\\n")
    sec=os.path.join(wrapper,"seccomp.json")
    lst=os.lstat(sec)
    if not stat.S_ISREG(lst.st_mode) or lst.st_nlink!=1 or stat.S_IMODE(lst.st_mode)!=0o600:
        refuse("seccomp")
    fd=os.open(sec,os.O_RDONLY|os.O_NOFOLLOW|getattr(os,"O_NONBLOCK",0))
    try:
        st=os.fstat(fd)
        if (st.st_dev,st.st_ino)!=(lst.st_dev,lst.st_ino):
            refuse("seccomp")
        sdigest=hashlib.sha256()
        size=0
        while True:
            chunk=os.read(fd,262144)
            if not chunk:
                break
            size+=len(chunk)
            if size>1048576:
                refuse("seccomp")
            sdigest.update(chunk)
    finally:
        os.close(fd)
    print(json.dumps({"ok":True,"hash":digest.hexdigest(),"seccomp_sha256":sdigest.hexdigest(),"entries":total[0],"bytes":total[1]}))
    """
  end

  defp remove_script do
    """
    import json,os,stat,sys
    wrapper,dev,ino,max_entries=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),int(sys.argv[4])
    wst=os.lstat(wrapper)
    if not stat.S_ISDIR(wst.st_mode) or wst.st_uid!=os.geteuid() or (wst.st_dev,wst.st_ino)!=(dev,ino):
        raise SystemExit(3)
    count=[0]
    def remove(path):
        count[0]+=1
        if count[0]>max_entries:
            raise SystemExit(3)
        lst=os.lstat(path)
        if stat.S_ISDIR(lst.st_mode):
            os.chmod(path,0o700)
            with os.scandir(path) as it:
                names=[e.name for e in it]
            for name in names:
                remove(os.path.join(path,name))
            os.rmdir(path)
        else:
            os.unlink(path)
    remove(wrapper)
    print(json.dumps({"ok":True}))
    """
  end

  # Snapshot cache operations (acquire/publish/release/
  # evict/remove_tmp), one fixed script, mode + args are
  # data. All mutations run under an flock on
  # vaos-cache/.lock so lease creation, eviction, and
  # publish rename cannot interleave between checks.
  # Entries are directories named by snapshot hash holding
  # exactly snapshot/; anything else under a hash name is
  # corrupt and is evicted (never mounted) when unleased.
  # Byte accounting walks the trees (stat only, capped) —
  # no on-disk metadata is trusted for bounds.
  defp cache_script do
    """
    # vaos_snapshot_cache
    import fcntl,json,os,shutil,stat,sys,tempfile,time
    mode=sys.argv[1]
    base=sys.argv[2]
    def refuse():
        raise SystemExit(3)
    def is_hash(s):
        return len(s)==64 and all(c in "0123456789abcdef" for c in s)
    def is_token(s):
        return len(s)==32 and all(c in "0123456789abcdef" for c in s)
    def private_dir(st):
        return stat.S_ISDIR(st.st_mode) and st.st_uid==os.geteuid() and not (stat.S_IMODE(st.st_mode)&0o077)
    def ensure_base():
        try:
            st=os.lstat(base)
        except FileNotFoundError:
            parent=os.path.dirname(base)
            pst=os.lstat(parent)
            if not stat.S_ISDIR(pst.st_mode) or pst.st_uid!=os.geteuid() or stat.S_IMODE(pst.st_mode)&0o022:
                refuse()
            os.mkdir(base,0o700)
            st=os.lstat(base)
        if not private_dir(st):
            refuse()
    cache=os.path.join(base,"vaos-cache")
    leases_dir=os.path.join(cache,".leases")
    def ensure_cache():
        ensure_base()
        for path in (cache,leases_dir):
            try:
                st=os.lstat(path)
            except FileNotFoundError:
                os.mkdir(path,0o700)
                st=os.lstat(path)
            if not private_dir(st):
                refuse()
        fd=os.open(os.path.join(cache,".lock"),os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
        st=os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.geteuid() or stat.S_IMODE(st.st_mode)&0o077:
            os.close(fd)
            refuse()
        deadline=time.time()+120
        while True:
            try:
                fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time()>deadline:
                    refuse()
                time.sleep(0.05)
        # A same-uid actor could have unlinked and replaced
        # .lock while we waited, leaving two holders: the
        # locked inode must still be the path's inode.
        try:
            pst=os.lstat(os.path.join(cache,".lock"))
        except OSError:
            refuse()
        if (pst.st_dev,pst.st_ino)!=(st.st_dev,st.st_ino):
            refuse()
        return fd
    def remove_tree(path,cap):
        # Iterative post-order, depth-capped (snapshot depth
        # is at most 32; entry/tmp wrappers add 2). Pathname
        # based like the wrapper removal: a same-uid swap
        # mid-walk is the shared-operator residual, and
        # symlinks are unlinked, never followed.
        count=0
        stack=[(path,0,False)]
        while stack:
            p,depth,expanded=stack.pop()
            if depth>64:
                refuse()
            lst=os.lstat(p)
            if not stat.S_ISDIR(lst.st_mode):
                count+=1
                if count>cap:
                    refuse()
                os.unlink(p)
            elif expanded:
                count+=1
                if count>cap:
                    refuse()
                os.rmdir(p)
            else:
                os.chmod(p,0o700)
                with os.scandir(p) as it:
                    names=[e.name for e in it]
                stack.append((p,depth,True))
                for n in names:
                    stack.append((os.path.join(p,n),depth+1,False))
    def tree_stats(snap,cap_entries):
        total=[0,0]
        ok=[True]
        def walk(p,depth):
            if depth>32:
                ok[0]=False
                return
            with os.scandir(p) as it:
                names=sorted(e.name for e in it)
            for n in names:
                total[0]+=1
                if total[0]>cap_entries:
                    ok[0]=False
                    return
                child=os.path.join(p,n)
                lst=os.lstat(child)
                if stat.S_ISDIR(lst.st_mode):
                    walk(child,depth+1)
                elif stat.S_ISREG(lst.st_mode) and lst.st_nlink==1:
                    total[1]+=lst.st_size
                else:
                    ok[0]=False
                    return
                if not ok[0]:
                    return
        try:
            sst=os.lstat(snap)
            if not stat.S_ISDIR(sst.st_mode):
                return None
            walk(snap,0)
        except OSError:
            return None
        if not ok[0]:
            return None
        return total
    def scan(cap_entries):
        entries={}
        with os.scandir(cache) as it:
            names=[e.name for e in it]
        for name in names:
            if not is_hash(name):
                continue
            path=os.path.join(cache,name)
            try:
                st=os.lstat(path)
            except OSError:
                continue
            info={"path":path,"dev":st.st_dev,"ino":st.st_ino,"mtime":st.st_mtime,"bytes":0,"corrupt":True}
            if private_dir(st):
                try:
                    with os.scandir(path) as it:
                        children=[e.name for e in it]
                except OSError:
                    children=[]
                if children==["snapshot"]:
                    stats=tree_stats(os.path.join(path,"snapshot"),cap_entries)
                    if stats is not None:
                        info["bytes"]=stats[1]
                        info["corrupt"]=False
            entries[name]=info
        return entries
    def lease_map(now):
        result={}
        with os.scandir(leases_dir) as it:
            names=[e.name for e in it]
        for name in names:
            parts=name.split(".")
            if len(parts)!=2 or not is_hash(parts[0]) or not is_token(parts[1]):
                continue
            path=os.path.join(leases_dir,name)
            try:
                st=os.lstat(path)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.geteuid():
                continue
            if now-st.st_mtime>7200:
                try:
                    os.unlink(path)
                    continue
                except OSError:
                    pass
            result.setdefault(parts[0],[]).append(parts[1])
        return result
    def reap_tmp(now,cap_entries):
        with os.scandir(cache) as it:
            names=[e.name for e in it]
        for name in names:
            if not name.startswith(".tmp-"):
                continue
            path=os.path.join(cache,name)
            try:
                st=os.lstat(path)
            except OSError:
                continue
            if private_dir(st) and now-st.st_mtime>3600:
                try:
                    remove_tree(path,cap_entries+16)
                except (OSError,SystemExit):
                    pass
    def evict_entry(entries,h,cap_entries):
        info=entries.get(h)
        if info is None:
            return False
        try:
            st=os.lstat(info["path"])
            if (st.st_dev,st.st_ino)!=(info["dev"],info["ino"]):
                return False
            remove_tree(info["path"],cap_entries+16)
        except (OSError,SystemExit):
            return False
        del entries[h]
        return True
    def housekeeping(entries,leases,target,incoming,ttl,max_entries,max_bytes,cap_entries,now):
        evicted=0
        for h in sorted(list(entries),key=lambda x: entries[x]["mtime"]):
            if h==target or leases.get(h):
                continue
            info=entries[h]
            if info["corrupt"] or now-info["mtime"]>ttl:
                if evict_entry(entries,h,cap_entries):
                    evicted+=1
        while True:
            count=len(entries)+(0 if target in entries else 1)
            total=sum(i["bytes"] for i in entries.values())+(0 if target in entries else incoming)
            if count<=max_entries and total<=max_bytes:
                break
            candidates=[h for h in entries if h!=target and not leases.get(h)]
            if not candidates:
                break
            victim=min(candidates,key=lambda x: entries[x]["mtime"])
            if evict_entry(entries,victim,cap_entries):
                evicted+=1
            else:
                break
        return evicted
    def occupancy(entries):
        return len(entries),sum(i["bytes"] for i in entries.values())
    def make_lease(h,token):
        fd=os.open(os.path.join(leases_dir,h+"."+token),os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600)
        os.close(fd)
    def drop_lease(h,token):
        try:
            os.unlink(os.path.join(leases_dir,h+"."+token))
            return True
        except FileNotFoundError:
            return False
    def out(obj):
        print(json.dumps(obj))
    if mode=="acquire":
        h,token=sys.argv[3],sys.argv[4]
        incoming,cap_entries,ttl,max_entries,max_bytes=[int(x) for x in sys.argv[5:10]]
        if not is_hash(h) or not is_token(token):
            refuse()
        if incoming<0 or cap_entries<1 or ttl<60 or max_entries<1 or max_bytes<1:
            refuse()
        lock=ensure_cache()
        now=time.time()
        reap_tmp(now,cap_entries)
        entries=scan(cap_entries)
        leases=lease_map(now)
        target=entries.get(h)
        evicted=0
        corrupt_evicted=False
        if target is not None and (target["corrupt"] or now-target["mtime"]>ttl) and not leases.get(h):
            was_corrupt=target["corrupt"]
            if evict_entry(entries,h,cap_entries):
                evicted+=1
                target=None
                corrupt_evicted=was_corrupt
        if target is not None and target["corrupt"]:
            evicted+=housekeeping(entries,leases,h,incoming,ttl,max_entries,max_bytes,cap_entries,now)
            count,total=occupancy(entries)
            out({"ok":True,"status":"corrupt_retained","evicted":evicted,"cache_entries":count,"cache_bytes":total})
            raise SystemExit(0)
        evicted+=housekeeping(entries,leases,h,incoming,ttl,max_entries,max_bytes,cap_entries,now)
        if target is not None:
            make_lease(h,token)
            count,total=occupancy(entries)
            out({"ok":True,"status":"hit","dev":target["dev"],"ino":target["ino"],"evicted":evicted,"cache_entries":count,"cache_bytes":total})
        else:
            if shutil.disk_usage(base).free<incoming+1073741824:
                count,total=occupancy(entries)
                out({"ok":True,"status":"no_space","evicted":evicted,"cache_entries":count,"cache_bytes":total,"corrupt_evicted":corrupt_evicted})
                raise SystemExit(0)
            tmp=tempfile.mkdtemp(prefix=".tmp-",dir=cache)
            os.chmod(tmp,0o700)
            tst=os.lstat(tmp)
            count,total=occupancy(entries)
            out({"ok":True,"status":"miss","tmp":tmp,"dev":tst.st_dev,"ino":tst.st_ino,"evicted":evicted,"cache_entries":count,"cache_bytes":total,"corrupt_evicted":corrupt_evicted})
    elif mode=="publish":
        h,token,tmp=sys.argv[3],sys.argv[4],sys.argv[5]
        tmp_dev,tmp_ino,incoming,cap_entries,ttl,max_entries,max_bytes=[int(x) for x in sys.argv[6:13]]
        if not is_hash(h) or not is_token(token):
            refuse()
        if os.path.dirname(tmp)!=cache or not os.path.basename(tmp).startswith(".tmp-"):
            refuse()
        lock=ensure_cache()
        now=time.time()
        entries=scan(cap_entries)
        leases=lease_map(now)
        tst=os.lstat(tmp)
        if not private_dir(tst) or (tst.st_dev,tst.st_ino)!=(tmp_dev,tmp_ino):
            refuse()
        with os.scandir(tmp) as it:
            children=[e.name for e in it]
        if children!=["snapshot"]:
            refuse()
        target=entries.get(h)
        if target is not None and target["corrupt"]:
            if leases.get(h) or not evict_entry(entries,h,cap_entries):
                out({"ok":True,"status":"corrupt_retained"})
                raise SystemExit(0)
            target=None
        if target is not None:
            remove_tree(tmp,cap_entries+16)
            make_lease(h,token)
            evicted=housekeeping(entries,leases,h,incoming,ttl,max_entries,max_bytes,cap_entries,now)
            count,total=occupancy(entries)
            out({"ok":True,"status":"existed","dev":target["dev"],"ino":target["ino"],"evicted":evicted,"cache_entries":count,"cache_bytes":total})
        else:
            entry=os.path.join(cache,h)
            os.rename(tmp,entry)
            make_lease(h,token)
            entries[h]={"path":entry,"dev":tmp_dev,"ino":tmp_ino,"mtime":now,"bytes":incoming,"corrupt":False}
            evicted=housekeeping(entries,leases,h,incoming,ttl,max_entries,max_bytes,cap_entries,now)
            count,total=occupancy(entries)
            out({"ok":True,"status":"stored","dev":tmp_dev,"ino":tmp_ino,"evicted":evicted,"cache_entries":count,"cache_bytes":total})
    elif mode=="touch":
        h,token=sys.argv[3],sys.argv[4]
        if not is_hash(h) or not is_token(token):
            refuse()
        lock=ensure_cache()
        now=time.time()
        entry=os.path.join(cache,h)
        if os.path.lexists(entry):
            os.utime(entry,(now,now))
        lease=os.path.join(leases_dir,h+"."+token)
        if os.path.lexists(lease):
            os.utime(lease,(now,now))
        out({"ok":True,"status":"touched"})
    elif mode=="release":
        h,token=sys.argv[3],sys.argv[4]
        if not is_hash(h) or not is_token(token):
            refuse()
        lock=ensure_cache()
        dropped=drop_lease(h,token)
        out({"ok":True,"status":"released" if dropped else "not_present","entry_present":os.path.lexists(os.path.join(cache,h))})
    elif mode=="evict":
        h,token=sys.argv[3],sys.argv[4]
        dev,ino,cap_entries=[int(x) for x in sys.argv[5:8]]
        if not is_hash(h) or not is_token(token):
            refuse()
        lock=ensure_cache()
        now=time.time()
        leases=lease_map(now)
        if [t for t in leases.get(h,[]) if t!=token]:
            out({"ok":True,"status":"retained"})
            raise SystemExit(0)
        entry=os.path.join(cache,h)
        if not os.path.lexists(entry):
            drop_lease(h,token)
            out({"ok":True,"status":"not_present"})
            raise SystemExit(0)
        st=os.lstat(entry)
        if (st.st_dev,st.st_ino)!=(dev,ino):
            out({"ok":True,"status":"retained"})
            raise SystemExit(0)
        remove_tree(entry,cap_entries+16)
        drop_lease(h,token)
        out({"ok":True,"status":"evicted"})
    elif mode=="remove_tmp":
        tmp=sys.argv[3]
        dev,ino,cap_entries=[int(x) for x in sys.argv[4:7]]
        if os.path.dirname(tmp)!=cache or not os.path.basename(tmp).startswith(".tmp-"):
            refuse()
        lock=ensure_cache()
        if not os.path.lexists(tmp):
            out({"ok":True,"status":"not_present"})
            raise SystemExit(0)
        st=os.lstat(tmp)
        if (st.st_dev,st.st_ino)!=(dev,ino):
            refuse()
        remove_tree(tmp,cap_entries+16)
        out({"ok":True,"status":"removed"})
    else:
        refuse()
    """
  end

  @doc false
  def cache_script_for_test, do: cache_script()

  @doc false
  def verify_script_for_test, do: verify_script()

  # Remote archive extraction for directory transfers. The
  # archive was built locally from the staged copy, but it
  # is treated as untrusted on arrival (a same-uid actor
  # could swap it between scp and extract): member names
  # must be relative with no `..`, only directories and
  # regular files, modes restricted to the normalized staged
  # set (dirs 0o755, files 0o644/0o755, top-level
  # seccomp.json 0o600; special bits refused — Opus modes
  # review L2), entry/byte caps, files created
  # O_EXCL|O_NOFOLLOW, parent components re-checked as
  # non-symlink directories, directory modes applied by
  # identity-verified descriptor (L3), archive unlinked on
  # success. The tree-hash verify after transfer binds the
  # result regardless.
  @doc false
  def extract_script do
    """
    import json,os,stat,sys,tarfile
    dest,name,max_entries,max_bytes=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4])
    def refuse():
        raise SystemExit(3)
    dst=os.lstat(dest)
    if not stat.S_ISDIR(dst.st_mode) or dst.st_uid!=os.geteuid() or stat.S_IMODE(dst.st_mode)&0o077:
        refuse()
    if name!=os.path.basename(name) or not name.startswith(".vaos-transfer-"):
        refuse()
    archive=os.path.join(dest,name)
    ast=os.lstat(archive)
    if not stat.S_ISREG(ast.st_mode) or ast.st_nlink!=1 or ast.st_uid!=os.geteuid():
        refuse()
    dir_modes=[]
    total=[0,0]
    def check_parents(parts):
        cur=dest
        for part in parts[:-1]:
            cur=os.path.join(cur,part)
            st=os.lstat(cur)
            if not stat.S_ISDIR(st.st_mode):
                refuse()
    tf=tarfile.open(archive,"r:")
    while True:
        member=tf.next()
        if member is None:
            break
        total[0]+=1
        if total[0]>max_entries:
            refuse()
        parts=[p for p in member.name.split("/") if p not in ("",".")]
        if not parts or len(parts)>34 or any(p==".." for p in parts):
            refuse()
        if member.name.startswith("/"):
            refuse()
        # Normalized staged modes only (L2): a swapped
        # archive must not create 0o777/0o666 entries or carry
        # special bits, even though hash verify would refuse
        # them before publish/mount. Top-level seccomp.json
        # is the one 0o600 exception (non-cache route carries
        # it in the same archive).
        mode=member.mode
        target=os.path.join(dest,*parts)
        if member.isdir():
            if mode!=0o755:
                refuse()
            check_parents(parts)
            try:
                os.mkdir(target,0o700)
            except FileExistsError:
                pass
            st=os.lstat(target)
            if not stat.S_ISDIR(st.st_mode) or st.st_uid!=os.geteuid():
                refuse()
            dir_modes.append((len(parts),target,mode,st.st_dev,st.st_ino))
        elif member.isfile():
            if parts==["seccomp.json"]:
                if mode!=0o600:
                    refuse()
            elif mode not in (0o644,0o755):
                refuse()
            if member.size<0:
                refuse()
            total[1]+=member.size
            if total[1]>max_bytes:
                refuse()
            check_parents(parts)
            src=tf.extractfile(member)
            if src is None:
                refuse()
            fd=os.open(target,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600)
            try:
                written=0
                while True:
                    chunk=src.read(262144)
                    if not chunk:
                        break
                    written+=len(chunk)
                    if written>member.size:
                        refuse()
                    view=memoryview(chunk)
                    while view:
                        n=os.write(fd,view)
                        view=view[n:]
                if written!=member.size:
                    refuse()
                os.fchmod(fd,mode)
                if stat.S_IMODE(os.fstat(fd).st_mode)!=mode:
                    refuse()
            finally:
                os.close(fd)
        else:
            refuse()
    tf.close()
    # Directory modes by verified descriptor (L3): pathname
    # chmod follows symlinks, so a same-uid swap of a staged
    # dir for a symlink would chmod the target 0o755.
    for _depth,path,mode,dev,ino in sorted(dir_modes,reverse=True):
        fd=os.open(path,os.O_RDONLY|getattr(os,"O_DIRECTORY",0)|os.O_NOFOLLOW)
        try:
            st=os.fstat(fd)
            if not stat.S_ISDIR(st.st_mode) or (st.st_dev,st.st_ino)!=(dev,ino):
                refuse()
            os.fchmod(fd,mode)
            if stat.S_IMODE(os.fstat(fd).st_mode)!=mode:
                refuse()
        finally:
            os.close(fd)
    os.unlink(archive)
    print(json.dumps({"ok":True,"entries":total[0],"bytes":total[1]}))
    """
  end

  # ------------------------------------------------------------------
  # SSH transport
  # ------------------------------------------------------------------

  defmodule SshTransport do
    @moduledoc """
    Production dispatch transport: local `ssh`/`scp` via
    `Port.open({:spawn_executable, ...})`, trust-verified
    canonical executable, allowlisted environment (proxy
    variables for the operator `ProxyCommand` included, local
    client only), bounded output, monotonic deadline — the
    same discipline as `PortRunner`, whose collector and
    kill path are reused.
    """

    @behaviour Cybernetic.Sandbox.Podman.DispatchTransport

    alias Cybernetic.Sandbox.Podman.Dispatch
    alias Cybernetic.Sandbox.Podman.ExecutableTrust
    alias Cybernetic.Sandbox.Podman.PortRunner

    @impl true
    def run_remote(dispatch, argv, opts) do
      run_local(Dispatch.ssh_argv(dispatch, argv), opts)
    end

    @impl true
    def transfer(dispatch, local_paths, remote_dir, opts) do
      cond do
        not Cybernetic.Sandbox.Podman.Dispatch.valid_remote_dir?(remote_dir) ->
          {:error, :dispatch_transfer_failed}

        Enum.any?(local_paths, &directory?/1) ->
          archive_transfer(dispatch, local_paths, remote_dir, opts)

        true ->
          run_local(Dispatch.scp_argv(dispatch, local_paths, remote_dir), opts)
      end
    end

    defp directory?(path) do
      match?({:ok, %File.Stat{type: :directory}}, File.lstat(path))
    end

    # Directory transfers move as one tar archive file (see
    # the Dispatch moduledoc for the measured rates): build
    # the archive in the staged parent directory with the
    # trust-verified tar, scp the single file, extract
    # remotely with the fixed validating script, and remove
    # the local archive. The whole route shares the
    # caller's transfer deadline.
    defp archive_transfer(dispatch, local_paths, remote_dir, opts) do
      timeout_ms = Keyword.fetch!(opts, :timeout_ms)
      deadline = System.monotonic_time(:millisecond) + timeout_ms
      parent = Path.dirname(hd(local_paths))
      basenames = Enum.map(local_paths, &Path.basename/1)

      archive_name =
        ".vaos-transfer-" <>
          Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> ".tar"

      archive = Path.join(parent, archive_name)

      result =
        with true <- Enum.all?(local_paths, &(Path.dirname(&1) == parent)),
             true <- Enum.all?(basenames, &(&1 not in [".", "..", ""])),
             {:ok, identity} <- create_archive_file(archive),
             :ok <- build_archive(dispatch, archive, parent, basenames, deadline),
             :ok <- check_archive(archive, identity),
             {:ok, %{exit_status: 0}} <-
               run_local(
                 Dispatch.scp_argv(dispatch, [archive], remote_dir),
                 Keyword.put(opts, :timeout_ms, remaining(deadline))
               ),
             {:ok, %{exit_status: 0, output: output}} <-
               run_local(
                 Dispatch.ssh_argv(dispatch, [
                   dispatch.remote_python_path,
                   "-I",
                   "-c",
                   Dispatch.extract_script(),
                   remote_dir,
                   archive_name,
                   Integer.to_string(Keyword.get(opts, :max_snapshot_entries, 10_000) + 16),
                   Integer.to_string(
                     Keyword.get(opts, :max_snapshot_bytes, 256 * 1024 * 1024) + 1_048_576
                   )
                 ]),
                 Keyword.put(opts, :timeout_ms, remaining(deadline))
               ),
             {:ok, %{"ok" => true}} <- decode_ok(output) do
          {:ok, %{exit_status: 0, output: ""}}
        else
          _other -> {:error, :dispatch_transfer_failed}
        end

      _ = File.rm(archive)
      result
    end

    defp remaining(deadline) do
      max(deadline - System.monotonic_time(:millisecond), 1)
    end

    defp create_archive_file(archive) do
      with {:ok, io} <- File.open(archive, [:write, :exclusive, :binary]),
           :ok <- File.close(io),
           :ok <- File.chmod(archive, 0o600),
           {:ok, %File.Stat{type: :regular} = stat} <- File.lstat(archive) do
        {:ok, {stat.major_device, stat.inode}}
      else
        _other -> {:error, :dispatch_transfer_failed}
      end
    end

    defp build_archive(dispatch, archive, parent, basenames, deadline) do
      timeout_ms = min(remaining(deadline), 120_000)

      case PortRunner.run(Dispatch.tar_argv(dispatch, archive, parent, basenames),
             timeout_ms: timeout_ms,
             max_output_bytes: 65_536
           ) do
        {:ok, %{exit_status: 0}} -> :ok
        _other -> {:error, :dispatch_transfer_failed}
      end
    end

    defp check_archive(archive, identity) do
      case File.lstat(archive) do
        {:ok, %File.Stat{type: :regular, size: size} = stat}
        when size > 0 and {stat.major_device, stat.inode} == identity ->
          :ok

        _other ->
          {:error, :dispatch_transfer_failed}
      end
    end

    defp decode_ok(output) do
      case :json.decode(output) do
        %{} = object -> {:ok, object}
        _other -> :error
      end
    rescue
      _ -> :error
    end

    defp run_local([exe | args], opts) do
      timeout_ms = Keyword.fetch!(opts, :timeout_ms)
      max_output = Keyword.fetch!(opts, :max_output_bytes)

      case ExecutableTrust.verify_canonical(exe) do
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

          result =
            try do
              PortRunner.collect(port, deadline, max_output, [], 0, fn ->
                PortRunner.kill_port(port)
              end)
            after
              if Port.info(port), do: PortRunner.kill_port(port)
            end

          case result do
            {:ok, %{output: output} = ok} ->
              {:ok, %{ok | output: Dispatch.redact_output(output)}}

            other ->
              other
          end

        {:error, :not_found} ->
          {:error, :executable_not_found}

        {:error, :untrusted} ->
          {:error, :executable_untrusted}
      end
    rescue
      _ -> {:error, :spawn_failed}
    end

    defp port_env do
      Enum.map(Dispatch.client_env(), fn
        {k, false} -> {String.to_charlist(k), false}
        {k, v} -> {String.to_charlist(k), String.to_charlist(v)}
      end)
    end
  end

  @doc false
  @spec valid_remote_dir?(term()) :: boolean()
  def valid_remote_dir?(path), do: valid_remote_path?(path)
end
