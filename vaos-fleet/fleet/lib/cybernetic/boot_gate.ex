defmodule Cybernetic.BootGate do
  @moduledoc """
  Production boot gate for the deployment contract the full tree
  actually uses: durable paths and the signing secret.

  Run by `Cybernetic.Application` before any child starts, in
  `:prod` only (the environment is the compile-time
  `config :cybernetic, :environment` from `config/prod.exs` —
  `Mix` does not exist in a release, and runtime config no longer
  overwrites it). Dev and test keep their existing defaults.

  What it refuses, plainly and secret-free, instead of failing
  later inside a running tree:

    * **Audit directory.** `VAOS_FLEET_AUDIT_LOG_DIR` (runtime
      config) must name an absolute directory. The dev default
      `"priv/audit"` is CWD-relative: in a release it would land
      wherever the daemon was launched, and the hash-chained audit
      log plus the belief continuity snapshot would not be on a
      durable volume. Missing or relative fails boot.
    * **Widening state path.** `VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH`
      (runtime config) must name an absolute file. The widening
      ledger's kill fence and rollback state are durable safety
      state; the code default `priv/goldrush_widening_state.json`
      is CWD-relative and dev/test only. Missing or relative
      fails boot. (The owner resume token is not required:
      unset, resume stays refused fail-closed.)
    * **Bloom path, if named.** `CYB_BLOOM_FILE` must be absolute
      when set. Honesty note: `Cybernetic.Core.Security.NonceBloom`
      is in-memory only today — its `persist_path` config has zero
      readers — so this gate does not require the variable or
      pretend the filter is durable; it removes the old
      `/tmp/cyb.bloom` default and refuses a relative path so a
      future persistence build cannot inherit an ephemeral one.
      Replay state does not survive a restart (bounded by the
      90 s clock-skew and 5 minute nonce windows).
    * **Authenticated control.** `VAOS_FLEET_CONTROL_SOCKET`
      (absolute Unix socket path, parent not
      group/other-writable) and
      `VAOS_FLEET_CONTROL_SECRET_FILE` (absolute regular
      file, no group/other permission bits, at least 32
      bytes) must both be valid — see
      `Cybernetic.FleetControl`. Production has no
      distribution RPC to fall back on (the release defaults
      to `RELEASE_DISTRIBUTION=none`), so a daemon that
      cannot be stopped or verified over the authenticated
      socket must not boot at all.
    * **Signing secret, when signing is live.** HMAC signing is
      reached only through the AMQP publisher
      (`NonceBloom.enrich_message/2`), so with AMQP enabled
      `CYBERNETIC_HMAC_SECRET` (or a configured signing key) must
      be present and at least 32 bytes, checked at boot instead of
      crashing the first publish. With AMQP off nothing signs, and
      no secret is required. `JWT_SECRET` / `SECRET_KEY_BASE` have
      no callers in this kit and are deliberately not required —
      the old `Secrets.ensure_valid!/0` demanded both and was
      therefore never called.

    * **Shipped placeholders.** The exact placeholder logins
      (`Cybernetic.Placeholders`: `example-owner`, `your-login`,
      `owner-login`, case-insensitive, including as a repo's
      owner segment) hand-set in `SDLC_FLEET_OWNER`,
      `VAOS_FLEET_OWNER`, `SDLC_FLEET_REPOS`,
      `SDLC_FLEET_PRODUCING_REPOS`,
      `SDLC_FLEET_TOOL_ACQUISITION_REPOS`,
      `SDLC_FLEET_ACCEPT_MODES`, or `SDLC_FLEET_WORKFLOW_REPO`
      refuse boot, so an unedited example can never poll even
      when the JSON validator was skipped. The raw environment
      is checked, not only what runtime config kept (a malformed
      accept-mode entry is dropped there; a placeholder in one
      is still a misconfiguration to fix, not ignore). An empty
      fleet is legitimate and passes; so is a real owner's repo
      literally named `example-repo`.
    * **Fleet owner consistency.** The fleet owner is one
      identity read through two environment names
      (`VAOS_FLEET_OWNER`, `SDLC_FLEET_OWNER`) and resolved
      into config by surfaces that do not read them the same
      way: the SDLC intake sender lock trusts
      `SDLC_FLEET_OWNER` alone, while the doorbell receipt
      feed and the GoldRush creation caller prefer
      `VAOS_FLEET_OWNER`. Both names set to different values,
      or the owners resolved for the configured surfaces
      (intake, doorbell feed, GoldRush caller) not all
      byte-identical or not valid owner shapes (a non-empty
      login, no path separator), refuse boot: the doorbell
      would canonicalize repos under one owner while the
      intake lock trusts another, silently. This automates
      the manual three-way check Leg CR ran once at the
      canonicalization deploy (2026-12-24); it is a
      consistency check, not a new configuration — an owner
      no surface carries binds nothing.
    * **Corrupt audit chain.** Last in this gate (the cheap config
      checks first), still before any child — no Repo, fleet,
      audit log, or control socket ever starts on a bad chain.
      The check is the operator's own verification, not a fork:
      `Cybernetic.Audit.Log.verify_dir/2`, the code behind
      `bin/fleet-control verify-chain` and the daemon's status.
      A missing directory, an empty directory, and an empty
      current-day file boot (a fresh instance); a valid chain
      boots; every defect verification detects refuses — hash
      mismatch, truncated or non-JSON lines, malformed entries,
      sequence gaps, `prev_hash` breaks within or across files,
      anchor root/count mismatches, unreadable files, and an
      unanchored past day. The single exemption is the state the
      log is designed to recover: the newest non-empty past-day
      file left unanchored by downtime across midnight, which
      boot recovery closes with its anchor (strict
      `verify-chain` still reports it daemon-down). There is no
      disable flag: recovery is restoring audit state from
      backup (RUN.md section 8) or moving the corrupt state
      aside and starting fresh, never editing entries to pass.
      A chain-verification refusal also writes a durable
      incident record (`audit-incident-*.json` beside the
      audit directory: type/reason/seq/file/detected_at,
      never audit content) — the corrupt chain itself cannot
      accept an audit append, so the incident record is how
      the tamper/break detection survives the refused boot
      (UNI-7477/ro5k, B1 gap fix 2026-12-16). The file is
      fsynced and the parent directory entry is synced
      through a port (python3 os.fsync on the directory,
      else `sync <dir>`; Erlang cannot open a directory).
      Best-effort: a failed incident write never masks the
      refusal, and the refusal message names the failure.
      Daemon boot only — `verify-chain` (the diagnosis path),
      `bin/migrate` (database only), and `bin/digest` (a
      read-only projection that never re-verifies) are eval
      clients that start no application tree and stay usable on
      a corrupt chain. Cost, plainly: boot re-reads and
      re-hashes the whole chain, so boot time grows with audit
      history. Bounds: verification detects what the chain
      detects — omitted records, a wholesale rewritten chain,
      and defects in files not named `audit-YYYY-MM-DD.jsonl`
      are invisible to it.

  Errors name the variable and the defect only, never a value
  (a placeholder is not a secret, but the rule stays uniform).
  The chain error carries reason, sequence, and file name only —
  never audit content.
  """

  @min_secret_length 32

  @doc """
  Check the production contract, raising on the first defect.

  Options override the application config for hermetic tests:
  `:environment`, `:audit_log_dir`, `:widening_state_path`,
  `:bloom_file`, `:amqp_enabled`,
  `:security`, `:fleet_control`, `:fleet_env` (a map of raw
  environment names to values; default: the process environment),
  `:owner_surfaces` (a keyword list of surface atoms to the
  owner each resolved, or nil; default: the owners resolved
  into application config for the SDLC intake, the doorbell
  feed, and the GoldRush caller).
  """
  @spec ensure!(keyword()) :: :ok
  def ensure!(opts \\ []) do
    environment =
      Keyword.get(opts, :environment, Application.get_env(:cybernetic, :environment, :prod))

    if environment == :prod do
      ensure_audit_dir!(opts)
      ensure_widening_state_path!(opts)
      ensure_bloom_file!(opts)
      ensure_signing_secret!(opts)
      ensure_fleet_control!(opts)
      ensure_no_placeholders!(opts)
      ensure_owner_consistency!(opts)
      ensure_audit_chain!(opts)
    end

    :ok
  end

  defp audit_dir(opts) do
    Keyword.get(opts, :audit_log_dir, Application.get_env(:cybernetic, :audit_log_dir))
  end

  defp ensure_audit_dir!(opts) do
    dir = audit_dir(opts)

    unless is_binary(dir) and Path.type(dir) == :absolute do
      raise "VAOS_FLEET_AUDIT_LOG_DIR must name an absolute durable directory in production"
    end
  end

  # Fail closed on a corrupt chain before any child starts (see
  # the moduledoc). A missing directory is a fresh instance — the
  # audit log creates it — but a path that exists and is not a
  # readable directory is a defect, not an empty chain:
  # verification alone would list no files and pass it.
  defp ensure_audit_chain!(opts) do
    dir = audit_dir(opts)

    case File.stat(dir) do
      {:error, :enoent} ->
        # Fresh only if no checkpoint remembers a chain: a
        # deleted audit directory beside a checkpoint refuses.
        check_chain_and_checkpoint!(dir)

      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(dir) do
          {:ok, _names} ->
            check_chain_and_checkpoint!(dir)

          {:error, reason} ->
            raise "VAOS_FLEET_AUDIT_LOG_DIR cannot be listed (#{inspect(reason)}); " <>
                    "production boot refused. Fix the directory's ownership and " <>
                    "permissions, then diagnose with bin/fleet-control verify-chain " <>
                    "(works with the daemon down)."
        end

      {:ok, _stat} ->
        raise "VAOS_FLEET_AUDIT_LOG_DIR exists but is not a directory; " <>
                "production boot refused. Point it at the durable audit directory " <>
                "or move the file aside."

      {:error, reason} ->
        raise "VAOS_FLEET_AUDIT_LOG_DIR cannot be inspected (#{inspect(reason)}); " <>
                "production boot refused. Fix the path's ownership and permissions, " <>
                "then diagnose with bin/fleet-control verify-chain " <>
                "(works with the daemon down)."
    end
  end

  defp check_chain_and_checkpoint!(dir) do
    case Cybernetic.Audit.Log.verify_with_checkpoint(dir, allow_unanchored_newest: true) do
      {:ok, %{checkpoint_state: :behind} = info} ->
        # Crash window between the audit fsync and the checkpoint
        # rename: the checkpoint is a verified prefix, so advance
        # it to the verified head before any child starts.
        Cybernetic.Audit.Log.write_head_checkpoint!(dir, info.head_seq, info.head_hash)

      {:ok, _info} ->
        :ok

      {:error, detail} ->
        incident = write_incident_record(dir, detail)

        raise chain_refusal(detail) <>
                if(incident,
                  do: " Incident record: #{Path.basename(incident)} beside the audit directory.",
                  else:
                    " Incident record write FAILED — the refusal stands, " <>
                      "but no durable incident record was written."
                )
    end
  end

  # The incident record for a refused boot on a corrupt
  # chain (UNI-7477/ro5k), shared with runtime detection:
  # Cybernetic.Audit.Log.write_incident_record/3.
  defp write_incident_record(dir, detail) do
    Cybernetic.Audit.Log.write_incident_record(dir, detail, true)
  end

  # Reason, sequence, and file name only: verification details can
  # carry raw line content, which is never echoed.
  defp chain_refusal(detail) do
    file = if is_binary(detail[:file]), do: Path.basename(detail[:file]), else: "unknown"

    "audit chain verification failed (reason=#{inspect(detail[:reason])} " <>
      "seq=#{inspect(detail[:seq])} file=#{file}); production boot refused. " <>
      "Diagnose with bin/fleet-control verify-chain (works with the daemon down), " <>
      "then restore the audit state from backup (RUN.md section 8) or move the " <>
      "corrupt state aside and start fresh (history and any standing global stop " <>
      "are lost that way). There is no disable flag; do not edit audit entries " <>
      "or the head checkpoint to make them pass." <> adoption_hint(detail)
  end

  defp adoption_hint(%{reason: :checkpoint_missing}) do
    " If this instance predates the head checkpoint, the one-time upgrade path " <>
      "is bin/fleet-control adopt-audit-checkpoint with the daemon down " <>
      "(RUN.md section 5); it verifies the whole chain first."
  end

  defp adoption_hint(_detail), do: ""

  defp ensure_widening_state_path!(opts) do
    path =
      Keyword.get_lazy(opts, :widening_state_path, fn ->
        Application.get_env(:cybernetic, :goldrush_widening_state_path)
      end)

    unless is_binary(path) and Path.type(path) == :absolute do
      raise "VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH must name an absolute durable file in production"
    end
  end

  defp ensure_bloom_file!(opts) do
    file =
      Keyword.get_lazy(opts, :bloom_file, fn ->
        :cybernetic
        |> Application.get_env(Cybernetic.Core.Security.NonceBloom, [])
        |> Keyword.get(:persist_path)
      end)

    if file != nil and not (is_binary(file) and Path.type(file) == :absolute) do
      raise "CYB_BLOOM_FILE must be an absolute path in production"
    end
  end

  defp ensure_signing_secret!(opts) do
    amqp_enabled? =
      Keyword.get_lazy(opts, :amqp_enabled, fn ->
        :cybernetic |> Application.get_env(:amqp, []) |> Keyword.get(:enabled, false)
      end)

    if amqp_enabled? do
      security = Keyword.get(opts, :security, Application.get_env(:cybernetic, :security))

      configured =
        if is_list(security) do
          case security[:signing_keys] do
            %{active: %{secret: secret}} -> secret
            _other -> security[:hmac_secret]
          end
        end

      cond do
        is_binary(configured) and configured != "" ->
          if byte_size(configured) < @min_secret_length do
            raise "configured HMAC signing secret must be at least #{@min_secret_length} bytes in production"
          end

        true ->
          case System.get_env("CYBERNETIC_HMAC_SECRET") do
            secret when is_binary(secret) and byte_size(secret) >= @min_secret_length ->
              :ok

            secret when is_binary(secret) and secret != "" ->
              raise "CYBERNETIC_HMAC_SECRET must be at least #{@min_secret_length} bytes in production"

            _missing_or_empty ->
              raise "CYBERNETIC_HMAC_SECRET environment variable is required in production when AMQP signing is enabled"
          end
      end
    end
  end

  defp ensure_fleet_control!(opts) do
    config =
      Keyword.get_lazy(opts, :fleet_control, fn ->
        Application.get_env(:cybernetic, :fleet_control, [])
      end)

    config = if is_list(config), do: config, else: []

    case Cybernetic.FleetControl.validate_config(config[:socket_path], config[:secret_file]) do
      {:ok, _secret} -> :ok
      {:error, message} -> raise message
    end
  end

  @owner_vars ~w(SDLC_FLEET_OWNER VAOS_FLEET_OWNER)
  @repo_list_vars ~w(SDLC_FLEET_REPOS SDLC_FLEET_PRODUCING_REPOS
                     SDLC_FLEET_TOOL_ACQUISITION_REPOS)

  defp fleet_env(opts) do
    Keyword.get_lazy(opts, :fleet_env, fn ->
      Map.new(
        @owner_vars ++
          @repo_list_vars ++ ~w(SDLC_FLEET_ACCEPT_MODES SDLC_FLEET_WORKFLOW_REPO),
        &{&1, System.get_env(&1)}
      )
    end)
  end

  defp ensure_no_placeholders!(opts) do
    env = fleet_env(opts)

    for name <- @owner_vars, Cybernetic.Placeholders.login?(env[name]) do
      raise "#{name} is a shipped placeholder login; set your real GitHub login"
    end

    for name <- @repo_list_vars,
        repo <- split_list(env[name]),
        Cybernetic.Placeholders.repo?(repo) do
      raise "#{name} contains a shipped placeholder repo; set real owner/repo values"
    end

    # Accept-mode entries are "owner/repo#kind=mode"; check the
    # repo part of every entry, well-formed or not.
    for entry <- split_list(env["SDLC_FLEET_ACCEPT_MODES"]),
        Cybernetic.Placeholders.repo?(entry |> String.split("#", parts: 2) |> hd()) do
      raise "SDLC_FLEET_ACCEPT_MODES contains a shipped placeholder repo; " <>
              "set real owner/repo values"
    end

    if Cybernetic.Placeholders.repo?(env["SDLC_FLEET_WORKFLOW_REPO"]) do
      raise "SDLC_FLEET_WORKFLOW_REPO is a shipped placeholder repo; set a real owner/repo"
    end

    :ok
  end

  # Fleet owner consistency (see the moduledoc). The raw
  # environment names and the owners the configured
  # surfaces resolved form ONE identity set: if any two
  # members differ, the fleet's identity is split — the
  # raw check alone cannot see a surface configured
  # out-of-band, the resolved check alone cannot see a
  # second name no configured surface happened to read,
  # and comparing each layer only within itself would let
  # the names agree on one owner while every surface runs
  # another (GLM cure, Leg TF delta). One set, one value.
  defp ensure_owner_consistency!(opts) do
    env = fleet_env(opts)

    raw =
      for name <- @owner_vars,
          value = env[name],
          is_binary(value) and value != "",
          do: {name, value}

    surfaces =
      Keyword.get_lazy(opts, :owner_surfaces, fn -> resolved_owner_surfaces() end)

    present = for {surface, owner} <- surfaces, owner != nil, do: {surface, owner}

    for {surface, owner} <- present, not valid_owner_shape?(owner) do
      raise "the fleet owner resolved for #{surface} is not a valid owner " <>
              "(a login of letters, digits, and hyphens); production boot refused"
    end

    identities = raw ++ present

    if identities |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length() > 1 do
      sources = identities |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.join(", ")

      raise "the fleet owner diverges across #{sources}; " <>
              "the fleet owner is one identity — align the owner configuration; " <>
              "production boot refused"
    end

    :ok
  end

  defp valid_owner_shape?(owner) do
    is_binary(owner) and Regex.match?(~r/\A[A-Za-z0-9-]+\z/, owner)
  end

  defp resolved_owner_surfaces do
    [
      sdlc_intake: config_owner(Cybernetic.Workloads.SDLC.Intake, :owner),
      doorbell_feed: config_owner(:doorbell, :fleet_owner),
      goldrush_caller: config_owner(:goldrush_caller, :fleet_owner)
    ]
  end

  defp config_owner(app_key, field) do
    case Application.get_env(:cybernetic, app_key, []) do
      config when is_list(config) -> Keyword.get(config, field)
      _other -> nil
    end
  end

  defp split_list(value) when is_binary(value) do
    value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
  end

  defp split_list(_other), do: []
end
