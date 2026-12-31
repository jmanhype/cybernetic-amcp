defmodule Cybernetic.Release do
  @moduledoc """
  Release tasks, usable from the assembled artifact without Mix.

      bin/cybernetic eval "Cybernetic.Release.migrate()"
      bin/migrate
      bin/digest [--from YYYY-MM-DD] [--to YYYY-MM-DD] [--batch-review]
      bin/fleet-control status | stop <ref> [reason...] |
                        lift <ref> [reason...] | run-once | shutdown |
                        goldrush-kill <ref> | goldrush-resume <ref> |
                        verify --log PATH [--log PATH...] |
                        verify-chain [--anchor ANCHOR [--exact]] | anchor |
                        anchor-sign [--init-epoch-floor] [--unverified-anchor ANCHOR] |
                        anchor-verify ANCHOR KEY_ID MAC |
                        envelope-hash ENVELOPE_JSON |
                        envelope-verify ENVELOPE_JSON [--ed25519-public-keys-file PATH] [--attestation-out PATH] |
                        audit-append RULING_RECORD_JSON --envelope SIGNED_ENVELOPE_JSON
                                     [--ed25519-public-keys-file PATH] |
                        envelope-decide SIGNED_ENVELOPE_JSON REQUEST_JSON
                                     [--ed25519-public-keys-file PATH] |
                        adopt-audit-checkpoint | adopt-continuity-snapshot |
                        rehearse-fixture <variant>

  (the second is the `rel/overlays/bin/migrate` wrapper shipped in
  the release). The release boot loads `config/runtime.exs` before
  `eval` runs, so `DATABASE_URL` / `PG*` configure the Repo exactly
  as they will for the daemon. The database itself must already
  exist (creating databases and roles is the host's provisioning,
  not the artifact's); this applies the packaged migrations only.

  `migrate/1` starts no application tree and no readiness gate:
  `Ecto.Migrator.with_repo/3` starts Ecto and the Repo pool for the
  migration and stops what it started. The whole run is bounded
  (`:timeout_ms` option, else `VAOS_FLEET_MIGRATE_TIMEOUT_MS`,
  else 120 s; malformed values raise, so a hung connection fails
  plainly instead of hanging a deploy), and failures raise
  with the failure class only: database error terms can name hosts,
  users, and databases, and are never carried into the message.
  """

  @default_timeout_ms 120_000

  @doc """
  Apply all packaged migrations to every configured repo.

  Options: `:timeout_ms` (overall bound), `:repos`, and
  `:migrator_fun`, a `fun(repo) -> [version]` seam for hermetic
  tests. Returns `:ok`; raises plainly on failure or timeout.
  """
  @spec migrate(keyword()) :: :ok
  def migrate(opts \\ []) do
    load_app()
    timeout_ms = Keyword.get(opts, :timeout_ms) || env_timeout_ms()
    repos = Keyword.get(opts, :repos, Application.fetch_env!(:cybernetic, :ecto_repos))
    migrator_fun = Keyword.get(opts, :migrator_fun, &migrate_repo/1)

    task =
      Task.async(fn ->
        try do
          {:ok, Enum.map(repos, fn repo -> {repo, migrator_fun.(repo)} end)}
        rescue
          exception -> {:error, exception.__struct__}
        catch
          :exit, reason -> {:error, exit_class(reason)}
          kind, _reason -> {:error, kind}
        end
      end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, results}} ->
        Enum.each(results, fn {repo, versions} ->
          IO.puts("migrated #{inspect(repo)}: #{inspect(versions)}")
        end)

        :ok

      {:ok, {:error, class}} ->
        raise "database migration failed (#{inspect(class)}); check DATABASE_URL/PG* and that the database exists"

      _timeout_or_exit ->
        raise "database migration timed out after #{timeout_ms} ms"
    end
  end

  @doc """
  Write the local fleet digest (`Cybernetic.FleetDigest`): a
  deterministic projection of the audit JSONL into
  `VAOS_FLEET_DIGEST_DIR`, manual only, no sender and no network.
  Starts no application tree and touches no database; runtime
  config has already captured the audit/digest directories.
  `argv` is the `bin/digest` argument list.
  """
  @spec digest([String.t()]) :: :ok
  def digest(argv \\ []) do
    load_app()
    Cybernetic.FleetDigest.main(argv)
  end

  @control_usage """
  usage: bin/fleet-control status
         bin/fleet-control stop <instruction-ref> [reason...]
         bin/fleet-control lift <instruction-ref> [reason...]
         bin/fleet-control goldrush-kill <instruction-ref>
         bin/fleet-control goldrush-resume <instruction-ref>
         bin/fleet-control run-once
       bin/fleet-control raise-ceiling <delta-tokens> <instruction-ref> [reason...]
         bin/fleet-control check-budget [tokens-to-check]
         bin/fleet-control shutdown
         bin/fleet-control verify --log PATH [--log PATH...]
         bin/fleet-control verify-chain [--anchor ANCHOR [--exact]]
         bin/fleet-control anchor
         bin/fleet-control anchor-sign [--init-epoch-floor] [--unverified-anchor ANCHOR]
         bin/fleet-control anchor-verify ANCHOR KEY_ID MAC
         bin/fleet-control envelope-hash ENVELOPE_JSON
         bin/fleet-control envelope-verify ENVELOPE_JSON [--ed25519-public-keys-file PATH] [--attestation-out PATH]
         bin/fleet-control audit-append RULING_RECORD_JSON --envelope SIGNED_ENVELOPE_JSON [--ed25519-public-keys-file PATH]
         bin/fleet-control envelope-decide SIGNED_ENVELOPE_JSON REQUEST_JSON [--ed25519-public-keys-file PATH]
         bin/fleet-control merge-exception-execute SIGNED_ENVELOPE_JSON CONVERGENCE_ISSUE_DRAFT_MD [--work-dir DIR]
         bin/fleet-control archive-audit ARCHIVE_DIR
         bin/fleet-control adopt-audit-checkpoint
         bin/fleet-control adopt-continuity-snapshot
         bin/fleet-control rehearse-fixture <anchored|pre-checkpoint|unanchored-snapshot|unanchored-format1>
  verify runs the operator checks (Cybernetic.OperatorChecks:
  status/default-off, audit chain, daemon TCP listeners, epmd,
  socket/secret modes, secret absence from audit/digest/logs),
  one PASS/FAIL line each, non-zero if any fails. verify-chain
  re-verifies the audit JSONL and its head checkpoint on disk
  alone (daemon up or down); --anchor additionally requires an
  operator-held anchor as a verified prefix (the chain may have
  grown), and --exact requires it to still be the head. anchor
  verifies chain plus checkpoint and prints one deterministic
  line to keep off-host; it writes and sends nothing.
  anchor-sign signs the current verified anchor with the
  active key from the
  operator-provisioned keyring store named by
  VAOS_FLEET_ANCHOR_KEYRING_FILE (mode-0600 JSON, monotonic
  epoch floor; Cybernetic.Audit.KeyringStore) and prints one
  JSON line {anchor, seq, key_id, alg, mac,
  keyring_epoch_unauthenticated} to keep
  off-host with the anchor. anchor-verify checks a MAC
  against that store; a revoked key, a tampered anchor/MAC,
  or a rolled-back (stale-epoch) keyring refuses. Both run
  locally in this CLI only — the daemon never loads the
  keyring, so no socket action can mint or check a proof.
  Signing a supplied line instead of the verified head
  requires --unverified-anchor and attests those supplied
  bytes only, not chain membership; the epoch in the output
  is unauthenticated store metadata, not MAC-bound.
  --init-epoch-floor is the explicit first-provisioning act
  that creates the epoch floor; without it a missing floor
  refuses, and anchor-verify never creates one.
  Provisioning the key itself is the operator's act; with no
  keyring file configured both refuse plainly.
  envelope-hash recomputes the transition envelope's
  full-coverage hash (Cybernetic.Trust.EnvelopeVerify) so the
  operator can fill alg/key/expiry, re-hash, and sign once;
  it verifies nothing and prints verified:false.
  envelope-verify checks a signed envelope locally: hmac-sha256
  against the same anchor keyring store (epoch floor enforced,
  never initialized here), ed25519 against a JSON public-keys
  file {key_id: base64-32-byte-key} named by
  --ed25519-public-keys-file or
  VAOS_FLEET_ENVELOPE_ED25519_PUBLIC_KEYS_FILE. Unsigned,
  placeholder, expired, tampered, revoked-key, or
  weakened-denied-actions envelopes refuse; the daemon never
  loads either key file and nothing is signed. With
  --attestation-out PATH, a successful cryptographic verify
  also writes the attestation JSON (envelope_hash, verified,
  verifier, verified_at, key_id, alg; atomic, mode 0600)
  that runtime widening gates require; a refused verify
  writes nothing.
  audit-append records a Jay ruling in the daemon's own
  hash-chained audit log (UNI-f2i3): it first verifies the
  signed envelope locally exactly as envelope-verify does,
  cross-checks the ruling record against that envelope
  (signer/signed_at/alg/clauses/signature), then sends the
  record — signature replaced by its SHA-256, never the
  value — over the authenticated control socket, where the
  daemon re-validates the schema, refuses a duplicate
  ruling id, and appends synchronously. The audit payload
  states envelope_verification=fleet_control_cli_local:
  the daemon holds no key material and verifies no
  signature itself.
  envelope-decide is the B1 envelope policy gate
  (UNI-073v/9vdp): it verifies the signed envelope
  locally exactly as envelope-verify does, decides the
  request JSON ({action, repo, spend_usd,
  external_domain}) against it
  (Cybernetic.Trust.EnvelopePolicy — denied actions,
  envelope mutation, ungranted repo actions, spend above
  cap, and external while disabled all refuse), sends
  the decision receipt — no key or signature material —
  over the authenticated control socket, where the
  daemon appends it to its hash-chained audit log
  (duplicate decision_id refused), and prints the
  receipt with its audit_seq. Approved exits 0; refused
  exits non-zero with the receipt still printed and
  audited. A decision that cannot be audited is never
  reported approved.
  merge-exception-execute is the audited executor for
  the one signed merge exception (union-test amendment
  df8d24ae, Leg AK): it verifies the signed envelope
  locally, scans the audit chain using the
  verification pass's own entries (never a separate
  lossy re-read), requires an audited EnvelopePolicy
  approval, appends the atomic merge_exception_claimed
  record through the daemon (the single-flight claim),
  builds the candidate commit from the claim-pinned
  main parent adding exactly the pinned test file,
  validates the actual candidate tree, makes the one
  lease-bound push (no retry on lease failure),
  verifies the read-back, and appends
  merge_exception_consumed. A claimed-but-unfinished
  exception reconciles (consumed if the merge is
  proven on main with claim-parent ancestry, orphaned
  if main is reachable and the merge is absent) and
  never re-arms. Any other envelope, push form, or
  repo refuses.
  adopt-audit-checkpoint is the
  one-time, daemon-down upgrade path for a pre-checkpoint
  instance: it refuses while the control socket answers,
  verifies the whole chain and writes the head
  checkpoint, and refuses if one already exists.
  adopt-continuity-snapshot is the one-time, daemon-down
  upgrade path for a pre-anchoring belief snapshot that is
  the only copy: it refuses while the control socket
  answers, verifies chain and checkpoint, validates the
  file's shape, and appends its audit anchor (origin
  adopted); it refuses when any snapshot anchor already
  exists, so it is never a way past a mismatch.
  rehearse-fixture creates one fixed, invented drill state
  (anchored, pre-checkpoint, unanchored-snapshot, or
  unanchored-format1) in a provably empty disposable
  instance only: it requires
  VAOS_FLEET_REHEARSAL_FIXTURE=explicit-disposable-only, a
  vaos-rehearsal-* repository, observe/off categories, a
  24-hour-or-longer interval, no token or key, the daemon
  down, an empty audit directory with no checkpoint, and
  an empty belief database, and refuses anything else
  (RUN.md section 8). It deletes and adopts nothing.
  VAOS_FLEET_CONTROL_SOCKET and VAOS_FLEET_CONTROL_SECRET_FILE
  name the daemon's Unix socket and the 0600 secret file; the
  secret is read from that file, never passed as an argument.
  """

  @doc """
  Authenticated local control client (`bin/fleet-control`,
  `Cybernetic.FleetControl`): one HMAC-signed request over
  the daemon's Unix socket, distribution none. Prints the
  daemon's JSON response; a refusal or an unanswering socket
  prints one plain error line and exits non-zero (no stack
  trace). `verify` / `verify-chain` run
  `Cybernetic.OperatorChecks` the same way. Starts no
  application tree. Options `:socket_path` / `:secret_file`
  (and the OperatorChecks seams) override the environment for
  hermetic tests; `:exit_fun` replaces `System.halt/1` there.
  """
  @spec control([String.t()], keyword()) :: :ok | term()
  def control(argv, opts \\ [])

  def control(argv, _opts) when argv in [["--help"], ["-h"], ["help"]] do
    IO.puts(@control_usage)
    :ok
  end

  def control(argv, opts) do
    load_app()

    case argv do
      ["verify-chain" | rest] ->
        case parse_verify_chain(rest) do
          {:ok, anchor_opts} ->
            finish(
              Cybernetic.OperatorChecks.report(
                Cybernetic.OperatorChecks.verify_chain(Keyword.merge(opts, anchor_opts))
              ),
              opts
            )

          :error ->
            plain_error(@control_usage, 2, opts)
        end

      ["anchor"] ->
        print_anchor(opts)

      ["anchor-sign" | rest] ->
        case parse_anchor_sign(rest) do
          {:ok, sign_opts} -> anchor_sign(sign_opts, opts)
          :error -> plain_error(@control_usage, 2, opts)
        end

      ["anchor", "--sign" | rest] ->
        case parse_anchor_sign(rest) do
          {:ok, sign_opts} -> anchor_sign(sign_opts, opts)
          :error -> plain_error(@control_usage, 2, opts)
        end

      ["anchor-verify", anchor, key_id, mac] ->
        anchor_verify(anchor, key_id, mac, opts)

      ["anchor", "--verify", anchor, key_id, mac] ->
        anchor_verify(anchor, key_id, mac, opts)

      ["envelope-hash", path] ->
        envelope_hash(path, opts)

      ["envelope-verify", path | rest] ->
        case parse_envelope_verify(rest) do
          {:ok, verify_opts} -> envelope_verify(path, verify_opts, opts)
          :error -> plain_error(@control_usage, 2, opts)
        end

      ["audit-append", path | rest] ->
        case parse_audit_append(rest) do
          {:ok, append_opts} -> audit_append(path, append_opts, opts)
          :error -> plain_error(@control_usage, 2, opts)
        end

      ["envelope-decide", envelope_path, request_path | rest] ->
        case parse_envelope_verify(rest) do
          {:ok, verify_opts} ->
            envelope_decide(envelope_path, request_path, verify_opts, opts)

          :error ->
            plain_error(@control_usage, 2, opts)
        end

      ["merge-exception-execute", envelope_path, draft_path | rest] ->
        case parse_merge_exception_execute(rest) do
          {:ok, exec_opts} ->
            merge_exception_execute(envelope_path, draft_path, exec_opts, opts)

          :error ->
            plain_error(@control_usage, 2, opts)
        end

      ["archive-audit", archive_dir] ->
        archive_audit(archive_dir, opts)

      ["adopt-audit-checkpoint"] ->
        adopt_checkpoint(opts)

      ["adopt-continuity-snapshot"] ->
        adopt_continuity_snapshot(opts)

      ["rehearse-fixture", variant] ->
        rehearse_fixture(variant, opts)

      ["verify" | rest] ->
        case parse_logs(rest, invocation_cwd(opts)) do
          {:ok, logs} ->
            checks = Cybernetic.OperatorChecks.verify(Keyword.put(opts, :logs, logs))
            finish(Cybernetic.OperatorChecks.report(checks), opts)

          :error ->
            plain_error(@control_usage, 2, opts)
        end

      _other ->
        control_request(argv, opts)
    end
  end

  defp parse_anchor_sign(args), do: parse_anchor_sign(args, [])

  defp parse_anchor_sign([], acc), do: {:ok, acc}

  defp parse_anchor_sign(["--init-epoch-floor" | rest], acc),
    do: parse_anchor_sign(rest, Keyword.put(acc, :init_epoch_floor, true))

  defp parse_anchor_sign(["--unverified-anchor", anchor | rest], acc),
    do: parse_anchor_sign(rest, Keyword.put(acc, :unverified_anchor, anchor))

  defp parse_anchor_sign(_other, _acc), do: :error

  defp parse_verify_chain([]), do: {:ok, []}
  defp parse_verify_chain(["--anchor", anchor]), do: {:ok, [anchor: anchor]}

  defp parse_verify_chain(["--anchor", anchor, "--exact"]),
    do: {:ok, [anchor: anchor, anchor_mode: :exact]}

  defp parse_verify_chain(_other), do: :error

  defp audit_dir(opts) do
    Keyword.get(opts, :audit_dir) || System.get_env("VAOS_FLEET_AUDIT_LOG_DIR") ||
      Application.get_env(:cybernetic, :audit_log_dir)
  end

  defp print_anchor(opts) do
    dir = audit_dir(opts)

    if is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir) do
      case Cybernetic.Audit.Log.current_anchor(dir) do
        {:ok, info} ->
          IO.puts(info.anchor)
          :ok

        {:error, detail} ->
          plain_error(
            "anchor refused (reason=#{inspect(detail[:reason])} " <>
              "seq=#{inspect(detail[:seq])}); nothing was printed or written",
            1,
            opts
          )
      end
    else
      plain_error("VAOS_FLEET_AUDIT_LOG_DIR must name an existing absolute directory", 1, opts)
    end
  end

  # Anchor HMAC sign/verify (UNI-wgkq): operator-local, like
  # `anchor` itself. The keyring store is loaded here, in the
  # CLI process, never by the daemon; errors carry a reason
  # atom only, never key material or file contents.
  # The epoch-floor path is deliberately NOT env/config
  # overridable in production: redirecting it to a fresh
  # path would reset rollback protection. Only the test
  # seam (:anchor_epoch_file opt) may name another floor.
  defp anchor_keyring(opts, init? \\ false) do
    config = Application.get_env(:cybernetic, :anchor_keyring, [])

    path =
      Keyword.get(opts, :anchor_keyring_file) ||
        System.get_env("VAOS_FLEET_ANCHOR_KEYRING_FILE") || config[:keyring_file]

    if is_binary(path) and path != "" do
      store_opts =
        [init_epoch_floor: init?]
        |> then(fn o ->
          case Keyword.get(opts, :anchor_epoch_file) do
            nil -> o
            epoch_file -> Keyword.put(o, :epoch_file, epoch_file)
          end
        end)

      Cybernetic.Audit.KeyringStore.load(path, store_opts)
    else
      {:error, :anchor_keyring_not_configured}
    end
  end

  defp anchor_now(opts), do: Keyword.get(opts, :now) || System.os_time(:second)

  defp anchor_sign(sign_opts, opts) do
    with {:ok, store} <-
           anchor_keyring(opts, Keyword.get(sign_opts, :init_epoch_floor, false)),
         {:ok, anchor} <-
           anchor_to_sign(Keyword.get(sign_opts, :unverified_anchor), opts),
         {:ok, proof} <-
           Cybernetic.Audit.AnchorHmac.sign(store.keyring, anchor, anchor_now(opts)),
         {:ok, parsed} <- Cybernetic.Audit.Log.parse_anchor(anchor) do
      IO.puts(
        Jason.encode!(%{
          "ok" => true,
          "action" => "anchor_sign",
          "anchor" => anchor,
          "seq" => parsed.seq,
          "key_id" => proof.key_id,
          "alg" => proof.alg,
          "mac" => proof.mac,
          "keyring_epoch_unauthenticated" => store.epoch,
          "anchor_source" =>
            if(Keyword.has_key?(sign_opts, :unverified_anchor),
              do: "unverified_arg",
              else: "audit_log"
            )
        })
      )

      :ok
    else
      {:error, reason} when is_atom(reason) ->
        plain_error(
          "anchor-sign refused (reason=#{inspect(reason)}); nothing was signed",
          1,
          opts
        )

      {:error, detail} ->
        plain_error(
          "anchor-sign refused (reason=#{inspect(detail[:reason])} " <>
            "seq=#{inspect(detail[:seq])}); nothing was signed",
          1,
          opts
        )
    end
  end

  defp anchor_to_sign(anchor, _opts) when is_binary(anchor), do: {:ok, anchor}

  defp anchor_to_sign(nil, opts) do
    dir = audit_dir(opts)

    if is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir) do
      case Cybernetic.Audit.Log.current_anchor(dir) do
        {:ok, info} -> {:ok, info.anchor}
        {:error, detail} -> {:error, detail}
      end
    else
      {:error, :audit_dir_not_configured}
    end
  end

  defp anchor_verify(anchor, key_id, mac, opts) do
    proof = %{key_id: key_id, mac: mac, alg: "hmac-sha256"}

    with {:ok, store} <- anchor_keyring(opts),
         :ok <-
           Cybernetic.Audit.AnchorHmac.verify(
             store.keyring,
             anchor,
             proof,
             anchor_now(opts)
           ),
         {:ok, parsed} <- Cybernetic.Audit.Log.parse_anchor(anchor) do
      IO.puts(
        Jason.encode!(%{
          "ok" => true,
          "action" => "anchor_verify",
          "anchor" => anchor,
          "seq" => parsed.seq,
          "key_id" => key_id,
          "alg" => "hmac-sha256",
          "keyring_epoch_unauthenticated" => store.epoch
        })
      )

      :ok
    else
      {:error, reason} when is_atom(reason) ->
        plain_error(
          "anchor-verify refused (reason=#{inspect(reason)}); proof not accepted",
          1,
          opts
        )

      {:error, detail} ->
        plain_error(
          "anchor-verify refused (reason=#{inspect(detail[:reason])}); proof not accepted",
          1,
          opts
        )
    end
  end

  # Transition-envelope hash/verify (UNI-f2i3 sign-once leg):
  # CLI-local like anchor-sign/verify. The daemon never loads
  # the keyring or the ed25519 public-keys file, and these
  # commands sign and write nothing — an unsigned or
  # placeholder envelope can be hashed for signing, but
  # envelope-verify refuses it, never passes it.
  @max_envelope_bytes 262_144
  @max_public_keys_bytes 65_536
  @max_public_keys 64

  defp parse_envelope_verify(args), do: parse_envelope_verify(args, [])

  defp parse_envelope_verify([], acc), do: {:ok, acc}

  defp parse_envelope_verify(["--ed25519-public-keys-file", path | rest], acc),
    do: parse_envelope_verify(rest, Keyword.put(acc, :ed25519_public_keys_file, path))

  defp parse_envelope_verify(["--attestation-out", path | rest], acc),
    do: parse_envelope_verify(rest, Keyword.put(acc, :attestation_out, path))

  defp parse_envelope_verify(_other, _acc), do: :error

  defp envelope_hash(path, opts) do
    with {:ok, envelope} <- read_envelope(path, opts),
         {:ok, hash} <- Cybernetic.Trust.EnvelopeVerify.full_coverage_hash(envelope) do
      IO.puts(
        Jason.encode!(%{
          "ok" => true,
          "action" => "envelope_hash",
          "full_coverage_hash" => hash,
          "verified" => false
        })
      )

      :ok
    else
      {:error, reason} ->
        plain_error(
          "envelope-hash refused (reason=#{inspect(reason)}); nothing was verified",
          1,
          opts
        )
    end
  end

  defp envelope_verify(path, verify_opts, opts) do
    with {:ok, envelope} <- read_envelope(path, opts),
         :ok <- envelope_signed_fields(envelope),
         {:ok, keys, epoch} <- envelope_keys(envelope, verify_opts, opts),
         :ok <-
           Cybernetic.Trust.EnvelopeVerify.verify(envelope, keys, anchor_now(opts)),
         :ok <- write_attestation(verify_opts, envelope, opts) do
      output = %{
        "ok" => true,
        "action" => "envelope_verify",
        "full_coverage_hash" => envelope["full_coverage_hash"],
        "key_id" => envelope["key_id"],
        "alg" => envelope["signature_alg"],
        "signer" => envelope["signer"],
        "signed_at" => envelope["signed_at"],
        "expiry_review_date" => envelope["expiry_review_date"]
      }

      output =
        if epoch,
          do: Map.put(output, "keyring_epoch_unauthenticated", epoch),
          else: output

      IO.puts(Jason.encode!(output))
      :ok
    else
      {:error, reason} ->
        plain_error(
          "envelope-verify refused (reason=#{inspect(reason)}); envelope not accepted",
          1,
          opts
        )
    end
  end

  # Attestation writer (coder-cap widening gate): only a
  # cryptographically verified envelope earns one. Atomic
  # tmp+rename in the target directory, mode 0600; parent
  # must exist. Refused verify writes nothing (the with
  # chain above never reaches here).
  defp write_attestation(verify_opts, envelope, opts) do
    case Keyword.get(verify_opts, :attestation_out) do
      nil ->
        :ok

      path ->
        attestation = %{
          "envelope_hash" => envelope["full_coverage_hash"],
          "verified" => true,
          "verifier" => "fleet-control envelope-verify",
          "verified_at" => DateTime.from_unix!(anchor_now(opts)) |> DateTime.to_iso8601(),
          "key_id" => envelope["key_id"],
          "alg" => envelope["signature_alg"]
        }

        tmp = path <> ".tmp." <> Integer.to_string(System.unique_integer([:positive]))

        with :ok <- File.write(tmp, Jason.encode!(attestation)),
             :ok <- File.chmod(tmp, 0o600),
             :ok <- File.rename(tmp, path) do
          :ok
        else
          {:error, reason} ->
            File.rm(tmp)
            {:error, {:attestation_write_failed, reason}}
        end
    end
  end

  defp parse_audit_append(args), do: parse_audit_append(args, [])

  defp parse_audit_append([], acc) do
    if Keyword.has_key?(acc, :envelope), do: {:ok, acc}, else: :error
  end

  defp parse_audit_append(["--envelope", path | rest], acc),
    do: parse_audit_append(rest, Keyword.put(acc, :envelope, path))

  defp parse_audit_append(["--ed25519-public-keys-file", path | rest], acc),
    do: parse_audit_append(rest, Keyword.put(acc, :ed25519_public_keys_file, path))

  defp parse_audit_append(_other, _acc), do: :error

  # Ruling-record audit append (UNI-f2i3): verify the real
  # signed envelope locally first (same path as
  # envelope-verify), cross-check + convert the record
  # (raw signature dropped, SHA-256 kept), then one
  # authenticated socket request; the daemon appends.
  # Nothing is sent on any refusal, and no signature or
  # key value is printed.
  defp audit_append(record_path, append_opts, opts) do
    envelope_path = Keyword.fetch!(append_opts, :envelope)

    with {:ok, record} <- read_ruling_record(record_path, opts),
         {:ok, envelope} <- read_envelope(envelope_path, opts),
         :ok <- envelope_signed_fields(envelope),
         {:ok, keys, _epoch} <- envelope_keys(envelope, append_opts, opts),
         :ok <-
           Cybernetic.Trust.EnvelopeVerify.verify(envelope, keys, anchor_now(opts)),
         {:ok, wire} <- Cybernetic.Audit.RulingRecord.wire_record(record, envelope) do
      config = Application.get_env(:cybernetic, :fleet_control, [])

      request_opts = [
        instruction_ref: wire["id"],
        record: wire,
        socket_path: control_socket(opts),
        secret_file:
          Keyword.get(opts, :secret_file) ||
            System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE") || config[:secret_file]
      ]

      case Cybernetic.FleetControl.request("audit_append", request_opts) do
        {:ok, %{"ok" => true} = response} ->
          IO.puts(Jason.encode!(response))
          :ok

        {:ok, %{"error" => code}} when is_binary(code) ->
          plain_error("audit-append refused: #{code}", 1, opts)

        {:ok, _other} ->
          plain_error("audit-append refused: malformed response", 1, opts)

        {:error, message} ->
          plain_error(message, 1, opts)
      end
    else
      {:error, reason} ->
        plain_error(
          "audit-append refused (reason=#{inspect(reason)}); nothing was appended",
          1,
          opts
        )
    end
  end

  # Envelope policy gate (B1 slice 2): verify locally,
  # decide, audit the receipt through the daemon, print
  # it. Refused decisions are audited exactly like
  # approved ones; only the exit code differs.
  defp envelope_decide(envelope_path, request_path, verify_opts, opts) do
    if Keyword.has_key?(verify_opts, :attestation_out) do
      plain_error(@control_usage, 2, opts)
    else
      envelope_decide_verified(envelope_path, request_path, verify_opts, opts)
    end
  end

  defp envelope_decide_verified(envelope_path, request_path, verify_opts, opts) do
    with {:ok, envelope} <- read_envelope(envelope_path, opts),
         {:ok, request} <- read_policy_request(request_path, opts),
         :ok <- envelope_signed_fields(envelope),
         {:ok, keys, _epoch} <- envelope_keys(envelope, verify_opts, opts) do
      {verdict, receipt} =
        Cybernetic.Trust.EnvelopePolicy.decide(
          envelope,
          request,
          keys,
          anchor_now(opts),
          audit_state: policy_audit_state(request, opts)
        )

      config = Application.get_env(:cybernetic, :fleet_control, [])

      request_opts = [
        instruction_ref: receipt["decision_id"],
        record: receipt,
        socket_path: control_socket(opts),
        secret_file:
          Keyword.get(opts, :secret_file) ||
            System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE") || config[:secret_file]
      ]

      case Cybernetic.FleetControl.request("policy_decision", request_opts) do
        {:ok, %{"ok" => true, "audit_seq" => seq}} ->
          IO.puts(
            Jason.encode!(Map.merge(receipt, %{"ok" => verdict == :approved, "audit_seq" => seq}))
          )

          if verdict == :approved,
            do: :ok,
            else: plain_error("envelope-decide refused; receipt audited above", 1, opts)

        {:ok, %{"error" => code}} when is_binary(code) ->
          plain_error("envelope-decide not audited: #{code}; decision not in force", 1, opts)

        {:ok, _other} ->
          plain_error("envelope-decide not audited: malformed response", 1, opts)

        {:error, message} ->
          plain_error(message, 1, opts)
      end
    else
      {:error, reason} ->
        plain_error(
          "envelope-decide refused (reason=#{inspect(reason)}); nothing was decided",
          1,
          opts
        )
    end
  end

  # Merge-exception claim state: only a `merge`
  # request consults the audit chain. The entries
  # supplied to the policy must be a *verified*
  # prefix of the chain, bound to the durable head
  # checkpoint — plain verify_dir accepts a
  # tail-truncated chain, and entries_in_dir alone
  # is a read, not a verification. So: verify with
  # checkpoint (head seq H), read the entries,
  # re-verify, and bind the read to the verifications
  # with MergeException.audit_binding/3: entry count,
  # head hash, and exact sequence contiguity 1..H
  # must all agree (entries_in_dir is a lossy read —
  # a file unreadable only during the middle read
  # must refuse, not silently omit a claim). Any
  # mismatch or failure is :uncertain,
  # which the policy refuses — fail closed. The
  # executor's atomic claim append under the
  # single-flight lock remains the second,
  # independent guard. Non-merge requests keep
  # :missing, which no other branch consults.
  defp policy_audit_state(%{"action" => "merge"}, opts) do
    case verified_audit_scan(opts) do
      {:ok, entries, _info} -> {:ok, entries}
      :uncertain -> :uncertain
    end
  end

  defp policy_audit_state(_request, _opts), do: :missing

  # The hardened binding read (Leg AK, closing the
  # Leg AJ round-3 raw-model residual): the scanned
  # entries are produced by the audit verification
  # pass itself (verify_with_checkpoint_entries), and
  # a second verification must agree on count, head
  # sequence, and head hash, with the entries' own
  # last hash equal to that head. There is no separate
  # lossy middle read (the old entries_in_dir step) a
  # swap-and-restore substitution could slip into:
  # what is scanned is exactly what was verified.
  defp verified_audit_scan(opts) do
    dir = audit_dir(opts)

    if is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir) do
      alias Cybernetic.Audit.Log

      with {:ok, info, entries} <- Log.verify_with_checkpoint_entries(dir),
           {:ok, info2} <- Log.verify_with_checkpoint(dir),
           :ok <- Cybernetic.Trust.MergeException.verified_binding(entries, info, info2) do
        {:ok, entries, info}
      else
        _other -> :uncertain
      end
    else
      :uncertain
    end
  end

  defp parse_merge_exception_execute([]), do: {:ok, []}
  defp parse_merge_exception_execute(["--work-dir", dir]), do: {:ok, [work_dir: dir]}
  defp parse_merge_exception_execute(_other), do: :error

  # Merge-exception executor (Leg AK). Every step
  # fails closed and nothing before the atomic claim
  # mutates anything outside this process; after the
  # claim, failures reconcile per the claim protocol
  # and never re-arm. See the usage text.
  defp merge_exception_execute(envelope_path, draft_path, exec_opts, opts) do
    alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify, MergeException}

    with {:ok, envelope} <- read_envelope(envelope_path, opts),
         :ok <- envelope_signed_fields(envelope),
         {:ok, keys, _epoch} <- envelope_keys(envelope, [], opts),
         :ok <- EnvelopeVerify.verify(envelope, keys, anchor_now(opts)),
         {:ok, hash} <- EnvelopeVerify.full_coverage_hash(envelope),
         :ok <- executor_envelope_pinned(hash),
         {:ok, entries, _info} <- executor_scan(opts) do
      case MergeException.scan(entries, hash) do
        :consumed ->
          plain_error(
            "merge-exception-execute refused (reason=merge_exception_consumed); the exception is spent",
            1,
            opts
          )

        :orphaned ->
          plain_error(
            "merge-exception-execute refused (reason=merge_exception_claim_orphaned); the exception never re-arms",
            1,
            opts
          )

        :claimed ->
          merge_exception_reconcile(envelope, hash, entries, exec_opts, opts)

        :unclaimed ->
          merge_exception_run(envelope, hash, keys, entries, draft_path, exec_opts, opts)

        _other ->
          plain_error(
            "merge-exception-execute refused (reason=merge_exception_audit_uncertain); nothing was claimed",
            1,
            opts
          )
      end
    else
      {:error, reason} ->
        plain_error(
          "merge-exception-execute refused (reason=#{inspect(reason)}); nothing was claimed or merged",
          1,
          opts
        )
    end
  end

  defp executor_envelope_pinned(hash) do
    if hash == Cybernetic.Trust.MergeException.signed_envelope_hash(),
      do: :ok,
      else: {:error, :executor_envelope_not_pinned}
  end

  defp executor_scan(opts) do
    case verified_audit_scan(opts) do
      {:ok, entries, info} -> {:ok, entries, info}
      :uncertain -> {:error, :merge_exception_audit_uncertain}
    end
  end

  defp merge_exception_run(envelope, hash, keys, entries, draft_path, exec_opts, opts) do
    alias Cybernetic.Trust.{EnvelopePolicy, MergeException}

    request = %{
      "action" => "merge",
      "repo" => "recastroom-studio",
      "target_branch" => "main",
      "path" => MergeException.path(),
      "file_content_sha256" => MergeException.content_hash()
    }

    {verdict, receipt} =
      EnvelopePolicy.decide(envelope, request, keys, anchor_now(opts),
        audit_state: {:ok, entries}
      )

    with :approved <- verdict,
         {:ok, _seq} <- executor_socket("policy_decision", receipt["decision_id"], receipt, opts),
         {:ok, work} <- executor_work_repo(exec_opts, opts),
         {:ok, parent} <- executor_main_parent(work),
         {:ok, entries2, _info} <- executor_scan(opts),
         :unclaimed <- MergeException.scan(entries2, hash),
         {:ok, claim} <- MergeException.claim_payload(hash, parent, anchor_now(opts)),
         {:ok, claim_seq} <-
           executor_socket(
             "merge_exception_record",
             hash,
             MergeException.wire_record(claim, "claimed"),
             opts
           ) do
      merge_exception_push_phase(work, parent, claim, claim_seq, draft_path, opts)
    else
      :refused ->
        plain_error(
          "merge-exception-execute refused by policy (receipt audited); nothing was claimed",
          1,
          opts
        )

      {:error, reason} ->
        plain_error(
          "merge-exception-execute refused (reason=#{inspect(reason)}); no claim was appended",
          1,
          opts
        )

      _other ->
        plain_error(
          "merge-exception-execute refused (reason=merge_exception_state_changed); no claim was appended",
          1,
          opts
        )
    end
  end

  defp merge_exception_push_phase(work, parent, claim, claim_seq, draft_path, opts) do
    alias Cybernetic.Trust.MergeException

    outcome =
      with :ok <- executor_repo_fence(work),
           {:ok, bytes} <- executor_file_bytes(draft_path),
           {:ok, candidate} <- executor_build_candidate(work, parent, bytes),
           :ok <- executor_validate_candidate(work, parent, candidate, bytes),
           {:ok, push_argv} <- MergeException.push_command(candidate, parent),
           :ok <- executor_push(work, push_argv),
           :ok <- executor_verify_readback(work, parent, candidate, bytes) do
        {:merged, candidate}
      else
        {:error, reason} -> {:failed, reason}
      end

    case outcome do
      {:merged, candidate} ->
        record =
          MergeException.wire_record(claim, "consumed", %{
            "candidate_sha" => candidate,
            "merge_commit_sha" => candidate
          })

        case executor_socket("merge_exception_record", claim["envelope_hash"], record, opts) do
          {:ok, consumed_seq} ->
            IO.puts(
              Jason.encode!(%{
                "ok" => true,
                "action" => "merge_exception_execute",
                "envelope_hash" => claim["envelope_hash"],
                "parent_sha" => parent,
                "merge_commit_sha" => candidate,
                "claim_audit_seq" => claim_seq,
                "consumed_audit_seq" => consumed_seq
              })
            )

            :ok

          {:error, reason} ->
            plain_error(
              "merge-exception-execute: merge landed but consumed record refused (reason=#{inspect(reason)}); reconcile will finalize it",
              1,
              opts
            )
        end

      {:failed, reason} ->
        merge_exception_finalize_failure(claim, work, reason, opts)
    end
  end

  # A failure after the claim: if the merge is proven
  # absent on a reachable main, finalize the claim as
  # orphaned (terminal, never re-arms); if the merge
  # actually landed, finalize consumed; if main cannot
  # be read, leave the claim outstanding and report —
  # a later run reconciles.
  defp merge_exception_finalize_failure(claim, work, reason, opts) do
    alias Cybernetic.Trust.MergeException

    case executor_main_state(work, claim) do
      {:landed, head} ->
        record =
          MergeException.wire_record(claim, "consumed", %{
            "candidate_sha" => head,
            "merge_commit_sha" => head
          })

        case executor_socket("merge_exception_record", claim["envelope_hash"], record, opts) do
          {:ok, _seq} ->
            plain_error(
              "merge-exception-execute: merge landed despite failure (reason=#{inspect(reason)}); consumed record appended",
              1,
              opts
            )

          {:error, _reason} ->
            plain_error(
              "merge-exception-execute failed (reason=#{inspect(reason)}); merge landed, consumed record refused — reconcile will finalize",
              1,
              opts
            )
        end

      :absent ->
        record =
          MergeException.wire_record(claim, "claim_orphaned")

        case executor_socket("merge_exception_record", claim["envelope_hash"], record, opts) do
          {:ok, _seq} ->
            plain_error(
              "merge-exception-execute failed (reason=#{inspect(reason)}); claim finalized orphaned, exception spent, no merge made",
              1,
              opts
            )

          {:error, _reason} ->
            plain_error(
              "merge-exception-execute failed (reason=#{inspect(reason)}); orphan finalize refused — claim stays outstanding for reconcile",
              1,
              opts
            )
        end

      :uncertain ->
        plain_error(
          "merge-exception-execute failed (reason=#{inspect(reason)}); main unreadable, claim stays outstanding for reconcile, nothing re-armed",
          1,
          opts
        )
    end
  end

  # Reconcile an outstanding claim from a previous
  # run: finalize consumed only when the merge is
  # proven on main (pinned file present, introduced
  # by a commit whose parent is the claim's pinned
  # parent); orphaned when main is reachable and the
  # proof is absent; otherwise refuse and report.
  defp merge_exception_reconcile(_envelope, hash, entries, exec_opts, opts) do
    alias Cybernetic.Trust.MergeException
    claim_entry = MergeException.claim_record(entries, hash)
    claim = claim_entry["payload"]

    with {:ok, work} <- executor_work_repo(exec_opts, opts) do
      case executor_main_state(work, claim) do
        {:landed, head} ->
          record =
            MergeException.wire_record(claim, "consumed", %{
              "candidate_sha" => head,
              "merge_commit_sha" => head
            })

          case executor_socket("merge_exception_record", hash, record, opts) do
            {:ok, seq} ->
              IO.puts(
                Jason.encode!(%{
                  "ok" => true,
                  "action" => "merge_exception_reconcile",
                  "merge_commit_sha" => head,
                  "consumed_audit_seq" => seq
                })
              )

              :ok

            {:error, reason} ->
              plain_error(
                "merge-exception reconcile refused (reason=#{inspect(reason)})",
                1,
                opts
              )
          end

        :absent ->
          record =
            MergeException.wire_record(claim, "claim_orphaned")

          case executor_socket("merge_exception_record", hash, record, opts) do
            {:ok, seq} ->
              IO.puts(
                Jason.encode!(%{
                  "ok" => true,
                  "action" => "merge_exception_reconcile",
                  "orphaned_audit_seq" => seq
                })
              )

              :ok

            {:error, reason} ->
              plain_error(
                "merge-exception reconcile refused (reason=#{inspect(reason)})",
                1,
                opts
              )
          end

        :uncertain ->
          plain_error(
            "merge-exception reconcile refused (reason=main_unreadable); claim stays outstanding",
            1,
            opts
          )
      end
    else
      {:error, reason} ->
        plain_error(
          "merge-exception reconcile refused (reason=#{inspect(reason)})",
          1,
          opts
        )
    end
  end

  defp executor_socket(action, ref, record, opts) do
    config = Application.get_env(:cybernetic, :fleet_control, [])

    request_opts = [
      instruction_ref: ref,
      record: record,
      socket_path: control_socket(opts),
      secret_file:
        Keyword.get(opts, :secret_file) ||
          System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE") || config[:secret_file]
    ]

    case Cybernetic.FleetControl.request(action, request_opts) do
      {:ok, %{"ok" => true, "audit_seq" => seq}} -> {:ok, seq}
      {:ok, %{"error" => code}} -> {:error, code}
      {:ok, _other} -> {:error, :malformed_response}
      {:error, message} -> {:error, message}
    end
  end

  defp executor_work_dir(exec_opts, opts) do
    Keyword.get(exec_opts, :work_dir) || Keyword.get(opts, :work_dir) ||
      System.get_env("VAOS_MERGE_EXCEPTION_WORK_DIR") ||
      Path.join([System.user_home!(), "workspace", "vaos-fleet-jay-test", "state", "merge-exception", "work"])
  end

  defp executor_work_repo(exec_opts, opts) do
    alias Cybernetic.Trust.MergeException
    dir = executor_work_dir(exec_opts, opts)

    # The work repo must be the executor's own clone:
    # a provenance marker written at clone time, the
    # fetch URL pinned, and the effective PUSH URL
    # pinned too — a separate pushurl or a pre-planted
    # .git is refused, never adopted (Leg AK seat
    # round-1 finding 5).
    with :ok <- executor_ensure_clone(dir, opts),
         :ok <- executor_clone_marker_ok(dir, opts),
         :ok <- executor_repo_fence(dir),
         {:ok, url} <- executor_git(dir, ["remote", "get-url", "origin"]),
         :ok <- executor_origin_ok(String.trim(url)),
         {:ok, push_url} <-
           executor_git(dir, ["remote", "get-url", "--push", "--all", "origin"]),
         :ok <- Cybernetic.Trust.MergeException.validate_push_url_output(push_url) do
      {:ok, dir}
    end
  end

  # Object-substitution fence over the executor's
  # clone (Opus 5.5 seat finding 5, Leg AO): replace
  # refs, grafts, a shallow boundary, or an alternate
  # object store anywhere in the clone refuses the
  # whole run — HostGit neutralizes replace refs per
  # call, but a clone carrying these surfaces is not
  # the clean clone the marker vouches for. Replace
  # refs are gathered three ways (loose refs,
  # packed-refs, for-each-ref) so a packed or listed
  # plant cannot hide from the filesystem walk.
  defp executor_repo_fence(dir) do
    git_dir = Path.join(dir, ".git")

    loose =
      git_dir
      |> Path.join("refs/replace")
      |> list_files_recursive()
      |> Enum.map(&Path.relative_to(&1, Path.join(git_dir, "refs")))

    packed =
      case File.read(Path.join(git_dir, "packed-refs")) do
        {:ok, text} ->
          text
          |> String.split("\n")
          |> Enum.filter(&String.contains?(&1, " refs/replace/"))
          |> Enum.map(fn line ->
            line |> String.split(" ", parts: 2) |> List.last() |> String.trim()
          end)

        _other ->
          []
      end

    case executor_git(dir, ["for-each-ref", "--format=%(refname)", "refs/replace"]) do
      {:ok, listed} ->
        listed_refs =
          listed
          |> String.split("\n", trim: true)
          |> Enum.map(&String.trim_prefix(&1, "refs/"))

        Cybernetic.Trust.MergeException.validate_work_repo_surfaces(%{
          replace_refs: loose ++ packed ++ listed_refs,
          grafts: File.exists?(Path.join(git_dir, "info/grafts")),
          shallow: File.exists?(Path.join(git_dir, "shallow")),
          alternates: File.exists?(Path.join(git_dir, "objects/info/alternates"))
        })

      {:error, _reason} ->
        {:error, :executor_repo_fence_unverifiable}
    end
  end

  defp list_files_recursive(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.flat_map(entries, fn entry ->
          path = Path.join(dir, entry)

          case File.lstat(path) do
            {:ok, %File.Stat{type: :directory}} -> list_files_recursive(path)
            {:ok, %File.Stat{type: :regular}} -> [path]
            _other -> []
          end
        end)

      _other ->
        []
    end
  end

  defp executor_origin_ok(url) do
    if url == Cybernetic.Trust.MergeException.repo_url(),
      do: :ok,
      else: {:error, :executor_origin_mismatch}
  end

  defp executor_clone_marker(dir),
    do: Path.join(Path.dirname(dir), "merge-exception-clone.json")

  # The provenance marker is HMAC-bound to the
  # fleet-control secret and to the clone's .git/config
  # bytes: a planted repo plus a hand-written marker
  # cannot verify (no secret), and any later config
  # edit invalidates it (Leg AK seat round-2
  # finding 5). No secret available = untrusted,
  # fail closed.
  defp executor_marker_hmac(secret, dir, url, config_sha256) do
    :crypto.mac(:hmac, :sha256, secret, dir <> "\n" <> url <> "\n" <> config_sha256)
    |> Base.encode16(case: :lower)
  end

  defp executor_control_secret(opts) do
    config = Application.get_env(:cybernetic, :fleet_control, [])

    secret_file =
      Keyword.get(opts, :secret_file) ||
        System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE") || config[:secret_file]

    case secret_file && File.read(secret_file) do
      {:ok, secret} ->
        case String.trim(secret) do
          "" -> :error
          trimmed -> {:ok, trimmed}
        end

      _other ->
        :error
    end
  end

  defp executor_config_sha256(dir) do
    case File.read(Path.join([dir, ".git", "config"])) do
      {:ok, bytes} -> {:ok, :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)}
      {:error, _reason} -> :error
    end
  end

  defp executor_clone_marker_ok(dir, opts) do
    url = Cybernetic.Trust.MergeException.repo_url()

    with {:ok, secret} <- executor_control_secret(opts),
         {:ok, text} <- File.read(executor_clone_marker(dir)),
         {:ok, marker} <- Jason.decode(text),
         %{
           "work_dir" => ^dir,
           "repo_url" => ^url,
           "config_sha256" => config_sha256,
           "marker_hmac" => hmac
         } <- marker,
         {:ok, ^config_sha256} <- executor_config_sha256(dir),
         true <- hmac == executor_marker_hmac(secret, dir, url, config_sha256) do
      :ok
    else
      _other -> {:error, :executor_clone_untrusted}
    end
  end

  defp executor_ensure_clone(dir, opts) do
    if File.dir?(Path.join(dir, ".git")) do
      :ok
    else
      File.mkdir_p!(Path.dirname(dir))

      case Cybernetic.Workloads.SDLC.HostGit.run(
             ["clone", "--quiet", Cybernetic.Trust.MergeException.repo_url(), dir],
             Path.dirname(dir),
             operator_repo: true
           ) do
        {_out, 0} ->
          url = Cybernetic.Trust.MergeException.repo_url()

          with {:ok, secret} <- executor_control_secret(opts),
               {:ok, config_sha256} <- executor_config_sha256(dir) do
            File.write!(
              executor_clone_marker(dir),
              Jason.encode!(%{
                "work_dir" => dir,
                "repo_url" => url,
                "config_sha256" => config_sha256,
                "marker_hmac" => executor_marker_hmac(secret, dir, url, config_sha256),
                "cloned_at" => DateTime.utc_now() |> DateTime.to_iso8601()
              })
            )

            :ok
          else
            _other -> {:error, :executor_clone_untrusted}
          end

        {out, _code} ->
          {:error, {:clone_failed, String.slice(out, 0, 200)}}
      end
    end
  end

  defp executor_main_parent(work) do
    with {:ok, _} <- executor_git(work, ["fetch", "--quiet", "origin", "main"]),
         {:ok, sha} <- executor_git(work, ["rev-parse", "origin/main"]) do
      sha = String.trim(sha)

      if Regex.match?(~r/\A[0-9a-f]{40}\z/, sha),
        do: {:ok, sha},
        else: {:error, :main_parent_malformed}
    end
  end

  # Main state against an outstanding claim:
  # {:landed, introducing_commit} when the pinned
  # file is on main with the pinned bytes, introduced
  # by a commit whose SOLE parent is the claim's
  # pinned parent; :absent ONLY when main is
  # reachable and the file is provably not in its
  # tree; :uncertain for every other inspection
  # outcome — a failed or ambiguous inspection never
  # finalizes a claim (Leg AK seat round-1 findings
  # 4 and Q4).
  defp executor_main_state(work, claim) do
    alias Cybernetic.Trust.MergeException
    parent = claim["parent_sha"]
    path = MergeException.path()

    with {:ok, _} <- executor_git(work, ["fetch", "--quiet", "origin", "main"]),
         {:ok, head} <- executor_git(work, ["rev-parse", "origin/main"]),
         head = String.trim(head) do
      case executor_git(work, ["cat-file", "-e", "#{head}:#{path}"]) do
        {:error, {:git_failed, _code, out}} ->
          # Absence is proven ONLY by git's own
          # does-not-exist answer for the path; every
          # other inspection error is uncertainty and
          # never finalizes the claim (round-2
          # finding 4).
          if String.contains?(out, "does not exist"), do: :absent, else: :uncertain

        {:error, _reason} ->
          :uncertain

        {:ok, _} ->
          with {:ok, bytes} <- executor_git(work, ["show", "#{head}:#{path}"]),
               :ok <- MergeException.validate_file_bytes(bytes),
               {:ok, intro} <-
                 executor_git(work, [
                   "log",
                   "--diff-filter=A",
                   "--format=%H",
                   "-1",
                   head,
                   "--",
                   path
                 ]),
               intro = String.trim(intro),
               {:ok, parents} <-
                 executor_git(work, ["rev-list", "--parents", "-n", "1", intro]),
               parents = String.split(String.trim(parents)) do
            # rev-list --parents prints the commit then
            # ALL its parents: sole parenthood is the
            # two-element shape [intro, pinned_parent].
            if parents == [intro, parent] and intro != parent,
              do: {:landed, intro},
              else: :uncertain
          else
            _other -> :uncertain
          end
      end
    else
      _other -> :uncertain
    end
  end

  defp executor_file_bytes(draft_path) do
    alias Cybernetic.Trust.MergeException

    with {:ok, text} <- File.read(draft_path),
         {:ok, bytes} <- MergeException.file_bytes_from_issue_draft(text),
         :ok <- MergeException.validate_file_bytes(bytes) do
      {:ok, bytes}
    end
  end

  defp executor_build_candidate(work, parent, bytes) do
    uniq = :erlang.unique_integer([:positive])
    index = Path.join(System.tmp_dir!(), "vaos-merge-exception-#{uniq}.index")
    blob_file = Path.join(System.tmp_dir!(), "vaos-merge-exception-#{uniq}.blob")
    env = [{"GIT_INDEX_FILE", index}]

    try do
      File.write!(blob_file, bytes)

      with {:ok, _} <- executor_git(work, ["read-tree", parent], env),
           {:ok, blob} <- executor_git(work, ["hash-object", "-w", blob_file], env),
           blob = String.trim(blob),
           {:ok, _} <-
             executor_git(
               work,
               [
                 "update-index",
                 "--add",
                 "--cacheinfo",
                 "100644,#{blob},#{Cybernetic.Trust.MergeException.path()}"
               ],
               env
             ),
           {:ok, tree} <- executor_git(work, ["write-tree"], env),
           tree = String.trim(tree),
           {:ok, candidate} <-
             executor_git(
               work,
               ["commit-tree", tree, "-p", parent, "-m",
                "test: add guard-convergence test (VAOS merge exception df8d24ae)"],
               [
                 {"GIT_AUTHOR_NAME", "VAOS Fleet Executor"},
                 {"GIT_AUTHOR_EMAIL", "fleet@vaos.local"},
                 {"GIT_COMMITTER_NAME", "VAOS Fleet Executor"},
                 {"GIT_COMMITTER_EMAIL", "fleet@vaos.local"}
               ]
             ) do
        {:ok, String.trim(candidate)}
      end
    after
      File.rm(index)
      File.rm(blob_file)
    end
  end

  defp executor_validate_candidate(work, parent, candidate, bytes) do
    alias Cybernetic.Trust.MergeException
    path = MergeException.path()

    with {:ok, diff} <-
           executor_git(work, ["diff", "--name-status", parent, candidate]),
         # Belt-and-braces re-validation with replace
         # objects explicitly off at the git level too
         # (Opus 5.5 seat finding 5, Leg AO): the two
         # diffs must agree, so a substitution honored
         # by one read cannot slip the other.
         {:ok, diff_no_replace} <-
           executor_git(work, [
             "--no-replace-objects",
             "diff",
             "--name-status",
             parent,
             candidate
           ]),
         {:ok, tree_line} <- executor_git(work, ["ls-tree", candidate, "--", path]),
         {:ok, actual} <- executor_git(work, ["show", "#{candidate}:#{path}"]) do
      [mode, type, _blob] =
        tree_line |> String.trim() |> String.split(~r/\s+/, parts: 3)

      added = [%{"path" => path, "mode" => mode, "type" => type, "bytes" => actual}]

      cond do
        String.trim(diff) != "A\t#{path}" -> {:error, :candidate_diff}
        String.trim(diff_no_replace) != "A\t#{path}" -> {:error, :candidate_diff}
        actual != bytes -> {:error, :candidate_bytes_mismatch}
        true -> MergeException.validate_candidate_diff(added, [], [])
      end
    end
  end

  defp executor_push(work, push_argv) do
    # Exactly one attempt, of exactly the argv
    # MergeException.push_command/2 constructed. A
    # lease failure is final: no retry, ever.
    case executor_git(work, push_argv) do
      {:ok, _out} -> :ok
      {:error, {:git_failed, _code, out}} -> {:error, {:push_failed, out}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp executor_verify_readback(work, parent, candidate, bytes) do
    alias Cybernetic.Trust.MergeException

    with {:ok, remote} <- executor_git(work, ["ls-remote", "origin", "refs/heads/main"]),
         :ok <- executor_remote_is(remote, candidate),
         {:ok, _} <- executor_git(work, ["fetch", "--quiet", "origin", "main"]),
         {:ok, actual} <-
           executor_git(work, ["show", "#{candidate}:#{MergeException.path()}"]),
         :ok <- MergeException.validate_file_bytes(actual),
         true <- actual == bytes do
      :ok
    else
      false -> {:error, :readback_bytes_mismatch}
      {:error, reason} -> {:error, reason}
      _other -> {:error, :readback_failed}
    end
  end

  defp executor_remote_is(remote, candidate) do
    case String.split(String.trim(remote)) do
      [^candidate, "refs/heads/main"] -> :ok
      _other -> {:error, :readback_head_mismatch}
    end
  end

  # Every executor git call goes through the one
  # host git boundary (HostGit) in operator-repo mode:
  # the work repo is the fleet's own dedicated clone of
  # the pinned repo, and the operator credential helper
  # must survive for the one authorized push.
  defp executor_git(dir, args, env \\ []) do
    case Cybernetic.Workloads.SDLC.HostGit.run(args, dir, env: env, operator_repo: true) do
      {out, 0} -> {:ok, out}
      {out, code} -> {:error, {:git_failed, code, String.slice(out, 0, 200)}}
    end
  end

  defp read_policy_request(path, opts) do
    case read_bounded_json(path, @max_envelope_bytes, opts, %{
           unreadable: :request_unreadable,
           not_regular: :request_not_regular_file,
           too_large: :request_too_large,
           writable: :request_writable_by_others,
           malformed: :request_malformed
         }) do
      {:ok, request} when is_map(request) -> {:ok, request}
      {:ok, _other} -> {:error, :request_not_a_map}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_ruling_record(path, opts) do
    case read_bounded_json(path, @max_envelope_bytes, opts, %{
           unreadable: :ruling_record_unreadable,
           not_regular: :ruling_record_not_regular_file,
           too_large: :ruling_record_too_large,
           writable: :ruling_record_writable_by_others,
           malformed: :ruling_record_malformed
         }) do
      {:ok, record} when is_map(record) -> {:ok, record}
      {:ok, _other} -> {:error, :ruling_record_not_a_map}
      {:error, reason} -> {:error, reason}
    end
  end

  # Unsigned/placeholder envelopes refuse as unsigned before
  # any key file is loaded, so a missing keyring can never
  # mask the real reason (EnvelopeVerify re-checks all of
  # this; this is ordering, not a second authority).
  defp envelope_signed_fields(envelope) do
    fields = ~w(signature signer signed_at signature_alg key_id expiry_review_date)

    if Enum.all?(fields, fn field ->
         value = Map.get(envelope, field)
         is_binary(value) and value != "" and not String.starts_with?(value, "JAY_FILL")
       end) do
      :ok
    else
      {:error, :unsigned_or_placeholder}
    end
  end

  defp envelope_keys(%{"signature_alg" => "hmac-sha256"}, _verify_opts, opts) do
    case anchor_keyring(opts) do
      {:ok, store} -> {:ok, %{hmac_keyring: store.keyring}, store.epoch}
      {:error, reason} -> {:error, reason}
    end
  end

  defp envelope_keys(%{"signature_alg" => "ed25519"}, verify_opts, opts) do
    path =
      Keyword.get(verify_opts, :ed25519_public_keys_file) ||
        Keyword.get(opts, :ed25519_public_keys_file) ||
        System.get_env("VAOS_FLEET_ENVELOPE_ED25519_PUBLIC_KEYS_FILE")

    if is_binary(path) and path != "" do
      case read_public_keys(path, opts) do
        {:ok, keys} -> {:ok, %{ed25519_public_keys: keys}, nil}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :ed25519_public_keys_not_configured}
    end
  end

  # Unknown/placeholder alg: no keys loaded; EnvelopeVerify
  # refuses it as unsigned/unknown, never passes.
  defp envelope_keys(_envelope, _verify_opts, _opts), do: {:ok, %{}, nil}

  defp read_envelope(path, opts) do
    case read_bounded_json(path, @max_envelope_bytes, opts, %{
           unreadable: :envelope_unreadable,
           not_regular: :envelope_not_regular_file,
           too_large: :envelope_too_large,
           writable: :envelope_writable_by_others,
           malformed: :envelope_malformed
         }) do
      {:ok, envelope} when is_map(envelope) -> {:ok, envelope}
      {:ok, _other} -> {:error, :envelope_not_a_map}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_public_keys(path, opts) do
    with {:ok, decoded} <-
           read_bounded_json(path, @max_public_keys_bytes, opts, %{
             unreadable: :public_keys_unreadable,
             not_regular: :public_keys_not_regular_file,
             too_large: :public_keys_too_large,
             writable: :public_keys_writable_by_others,
             malformed: :public_keys_malformed
           }),
         true <- is_map(decoded) and map_size(decoded) in 1..@max_public_keys do
      Enum.reduce_while(decoded, {:ok, %{}}, fn {key_id, encoded}, {:ok, acc} ->
        with true <- is_binary(key_id) and key_id != "" and is_binary(encoded),
             {:ok, key} <- Base.decode64(encoded),
             true <- byte_size(key) == 32 do
          {:cont, {:ok, Map.put(acc, key_id, key)}}
        else
          _other -> {:halt, {:error, :public_keys_malformed}}
        end
      end)
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, :public_keys_malformed}
    end
  end

  # Bounded, symlink-refusing JSON read for operator files:
  # regular file only (a FIFO/symlink refuses at lstat, so
  # nothing blocks), size capped before and after read, not
  # group/world-writable, duplicate JSON members rejected
  # instead of silently collapsed. Contents never appear in
  # an error — reason atoms only.
  defp read_bounded_json(path, max_bytes, opts, errors) do
    expanded = Path.expand(path, invocation_cwd(opts))

    with {:ok, stat} <- lstat_bounded(expanded, max_bytes, errors),
         {:ok, raw} <- read_bounded_file(expanded, stat, max_bytes, errors),
         {:ok, decoded} <- decode_no_duplicates(raw, errors) do
      {:ok, decoded}
    else
      {:error, reason} -> {:error, reason}
      _other -> {:error, errors.malformed}
    end
  end

  defp lstat_bounded(path, max_bytes, errors) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size, mode: mode} = stat} ->
        cond do
          size > max_bytes -> {:error, errors.too_large}
          :erlang.band(mode, 0o022) != 0 -> {:error, errors.writable}
          true -> {:ok, stat}
        end

      {:ok, _stat} ->
        {:error, errors.not_regular}

      {:error, _reason} ->
        {:error, errors.unreadable}
    end
  end

  # Descriptor-bound read (same pattern as KeyringStore): a
  # FIFO swapped in after lstat would block a plain open
  # forever, so the descriptor leg runs under a hard timeout
  # in a monitored helper, and the descriptor's fstat must
  # match the lstat (device/inode/owner/mode) before any
  # bytes are trusted. Reads are capped at max+1 regardless
  # of stat size.
  defp read_bounded_file(path, lst, max_bytes, errors) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        send(parent, {:envelope_read, self(), open_read_fd(path, lst, max_bytes, errors)})
      end)

    receive do
      {:envelope_read, ^pid, result} ->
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
               true <- fd_matches_bounded?(info, lst),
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
  defp fd_matches_bounded?(
         {:file_info, _size, :regular, _access, _atime, _mtime, _ctime, mode, _links, major,
          minor, inode, uid, _gid},
         %File.Stat{} = lst
       ) do
    :erlang.band(mode, 0o022) == 0 and inode == lst.inode and uid == lst.uid and
      major == lst.major_device and minor == lst.minor_device
  end

  defp fd_matches_bounded?(_info, _lst), do: false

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

  defp decode_no_duplicates(raw, errors) do
    with {:ok, %Jason.OrderedObject{} = ordered} <-
           Jason.decode(raw, objects: :ordered_objects),
         {:ok, decoded} <- unordered_no_duplicates(ordered) do
      {:ok, decoded}
    else
      _other -> {:error, errors.malformed}
    end
  end

  defp unordered_no_duplicates(%Jason.OrderedObject{values: pairs}) do
    keys = Enum.map(pairs, &elem(&1, 0))

    if length(keys) != length(Enum.uniq(keys)) do
      {:error, :duplicate_json_member}
    else
      Enum.reduce_while(pairs, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        case unordered_no_duplicates(value) do
          {:ok, converted} -> {:cont, {:ok, Map.put(acc, key, converted)}}
          {:error, _reason} = err -> {:halt, err}
        end
      end)
    end
  end

  defp unordered_no_duplicates(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn value, {:ok, acc} ->
      case unordered_no_duplicates(value) do
        {:ok, converted} -> {:cont, {:ok, acc ++ [converted]}}
        {:error, _reason} = err -> {:halt, err}
      end
    end)
  end

  defp unordered_no_duplicates(value), do: {:ok, value}

  defp archive_audit(archive_dir, opts) do
    dir = audit_dir(opts)
    archive_dir = Path.expand(archive_dir, invocation_cwd(opts))

    if is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir) do
      case Cybernetic.Audit.Archive.archive(dir, archive_dir) do
        {:ok, info} ->
          IO.puts(
            "audit archive: files=#{length(info.archived)} entries=#{info.entries} " <>
              "head_seq=#{info.head_seq} retention_days=#{info.retention_days} " <>
              "anchor=#{info.anchor} (nothing deleted)"
          )

          :ok

        {:error, reason} ->
          plain_error(
            "archive-audit refused (reason=#{inspect(reason)}); nothing was deleted",
            1,
            opts
          )
      end
    else
      plain_error("VAOS_FLEET_AUDIT_LOG_DIR must name an existing absolute directory", 1, opts)
    end
  end

  defp adopt_checkpoint(opts) do
    dir = audit_dir(opts)
    socket = control_socket(opts)

    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir)) ->
        plain_error(
          "VAOS_FLEET_AUDIT_LOG_DIR must name an existing absolute directory",
          1,
          opts
        )

      not is_binary(socket) ->
        plain_error(
          "VAOS_FLEET_CONTROL_SOCKET must be set, so a running daemon can be ruled out",
          1,
          opts
        )

      socket_answering?(socket) ->
        plain_error(
          "adopt-audit-checkpoint refused (reason=:daemon_running); " <>
            "stop the daemon first, nothing was written",
          1,
          opts
        )

      true ->
        case Cybernetic.Audit.Log.adopt_checkpoint(dir) do
          {:ok, info} ->
            IO.puts(
              "audit head checkpoint adopted: entries=#{info.entries} " <>
                "head_seq=#{info.head_seq} (chain verified first)"
            )

            :ok

          {:error, detail} ->
            plain_error(
              "adopt-audit-checkpoint refused (reason=#{inspect(detail[:reason])} " <>
                "seq=#{inspect(detail[:seq])}); nothing was written",
              1,
              opts
            )
        end
    end
  end

  defp rehearse_fixture(variant, opts) do
    if variant in Cybernetic.RehearsalFixture.variants() do
      fixture_opts =
        opts
        |> Keyword.take([:env, :repo_fun, :belief_row_count_fun, :persistence])
        |> Keyword.merge(audit_dir: audit_dir(opts), socket_path: control_socket(opts))

      case Cybernetic.RehearsalFixture.run(variant, fixture_opts) do
        {:ok, info} ->
          IO.puts(
            "rehearsal fixture created: variant=#{info.variant} " <>
              "audit_entries=#{info.audit_entries} " <>
              "belief_entries=#{info.belief_entries} database=#{info.database} " <>
              "(disposable drill state; RUN.md section 8)"
          )

          :ok

        {:error, reason} ->
          plain_error(
            "rehearse-fixture refused (reason=#{inspect(reason)}); " <>
              "no real state was touched",
            1,
            opts
          )
      end
    else
      plain_error(@control_usage, 2, opts)
    end
  end

  defp adopt_continuity_snapshot(opts) do
    dir = audit_dir(opts)
    socket = control_socket(opts)

    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute and File.dir?(dir)) ->
        plain_error(
          "VAOS_FLEET_AUDIT_LOG_DIR must name an existing absolute directory",
          1,
          opts
        )

      not is_binary(socket) ->
        plain_error(
          "VAOS_FLEET_CONTROL_SOCKET must be set, so a running daemon can be ruled out",
          1,
          opts
        )

      socket_answering?(socket) ->
        plain_error(
          "adopt-continuity-snapshot refused (reason=:daemon_running); " <>
            "stop the daemon first, nothing was written",
          1,
          opts
        )

      true ->
        case Cybernetic.VSM.Node.Continuity.adopt_snapshot(dir) do
          {:ok, info} ->
            IO.puts(
              "continuity snapshot adopted: format=#{info.format} " <>
                "entries=#{info.entries} audit_seq=#{info.seq} (chain verified first)"
            )

            :ok

          {:error, reason} ->
            plain_error(
              "adopt-continuity-snapshot refused (reason=#{inspect(reason)}); " <>
                "nothing was written",
              1,
              opts
            )
        end
    end
  end

  defp control_socket(opts) do
    config = Application.get_env(:cybernetic, :fleet_control, [])

    Keyword.get(opts, :socket_path) || System.get_env("VAOS_FLEET_CONTROL_SOCKET") ||
      config[:socket_path]
  end

  # A connect that lands means a daemon holds the socket; a
  # stale socket file or no file at all refuses the connect.
  # Best-effort by nature (a daemon on another socket is the
  # operator's to rule out), and the safe direction.
  defp socket_answering?(path) do
    case :gen_tcp.connect({:local, String.to_charlist(path)}, 0, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _reason} ->
        false
    end
  end

  # The fleet-control wrapper changes into the release bin
  # directory before eval, so it preserves the operator's
  # invocation directory in the environment; relative --log
  # paths resolve there (absolute paths are unchanged). Without
  # the wrapper (direct eval, tests) the current directory is
  # the invocation directory.
  defp invocation_cwd(opts) do
    cwd =
      Keyword.get(opts, :invocation_cwd) ||
        System.get_env("VAOS_FLEET_CONTROL_INVOCATION_CWD")

    if is_binary(cwd) and Path.type(cwd) == :absolute, do: cwd, else: File.cwd!()
  end

  defp parse_logs(argv, cwd), do: parse_logs(argv, cwd, [])
  defp parse_logs([], _cwd, logs), do: {:ok, Enum.reverse(logs)}

  defp parse_logs(["--log", path | rest], cwd, logs),
    do: parse_logs(rest, cwd, [Path.expand(path, cwd) | logs])

  defp parse_logs(_other, _cwd, _logs), do: :error

  defp finish(:ok, _opts), do: :ok
  defp finish(:error, opts), do: exit_with(1, opts)

  defp plain_error(message, code, opts) do
    IO.puts(:stderr, "ERROR: " <> String.trim_trailing(message))
    exit_with(code, opts)
  end

  defp exit_with(code, opts), do: Keyword.get(opts, :exit_fun, &System.halt/1).(code)

  defp control_request(argv, opts) do
    parsed =
      case argv do
        ["status"] -> {"status", []}
        ["run-once"] -> {"run_once", []}
        ["shutdown"] -> {"shutdown", []}
        ["stop", ref | reason] -> {"stop", ref_opts(ref, reason)}
        ["lift", ref | reason] -> {"lift", ref_opts(ref, reason)}
        ["raise-ceiling", amount, ref | reason] -> raise_opts(amount, ref, reason)
        ["check-budget"] -> {"check_budget", [amount: 2_000_000]}
        ["check-budget", amount] -> check_budget_opts(amount)
        ["goldrush-kill", ref] -> {"goldrush_kill", [instruction_ref: ref]}
        ["goldrush-resume", ref] -> goldrush_resume_opts(ref)
        _other -> nil
      end

    case parsed do
      nil ->
        plain_error(@control_usage, 2, opts)

      {:error, message} ->
        plain_error(message, 1, opts)

      {action, request_opts} ->
        config = Application.get_env(:cybernetic, :fleet_control, [])

        request_opts =
          Keyword.merge(request_opts,
            socket_path: control_socket(opts),
            secret_file:
              Keyword.get(opts, :secret_file) ||
                System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE") || config[:secret_file]
          )

        case Cybernetic.FleetControl.request(action, request_opts) do
          {:ok, %{"ok" => true} = response} ->
            IO.puts(Jason.encode!(response))
            :ok

          {:ok, %{"error" => code}} when is_binary(code) ->
            plain_error(control_refusal_message(action, code), 1, opts)

          {:ok, _other} ->
            plain_error("fleet control refused: malformed response", 1, opts)

          {:error, message} ->
            plain_error(message, 1, opts)
        end
    end
  end

  # A goldrush kill/resume that failed server-side may
  # have moved the fence before it failed (the failure
  # can sit in the reply's shaping, after the action
  # landed): the operator reads the fence state back
  # before believing either way.
  defp control_refusal_message("goldrush_kill", code) when code in ["kill_failed"] do
    "fleet control refused: #{code}; the kill may have partially applied — " <>
      "read the fence state back with `status` before retrying"
  end

  defp control_refusal_message("goldrush_resume", code) when code in ["resume_failed"] do
    "fleet control refused: #{code}; the resume may have partially applied — " <>
      "read the fence state back with `status` before retrying"
  end

  defp control_refusal_message(_action, code), do: "fleet control refused: #{code}"

  defp raise_opts(amount, ref, reason_parts) do
    case Integer.parse(amount) do
      {delta, ""} when delta > 0 ->
        {"raise_ceiling", Keyword.put(ref_opts(ref, reason_parts), :amount, delta)}

      _other ->
        nil
    end
  end

  defp check_budget_opts(amount) do
    case Integer.parse(amount) do
      {tokens, ""} when tokens > 0 and tokens <= 100_000_000 ->
        {"check_budget", [amount: tokens]}

      _other ->
        nil
    end
  end

  defp ref_opts(ref, reason_parts) do
    [instruction_ref: ref, reason: Enum.join(reason_parts, " ")]
  end

  # GoldRush resume (UNI-asy3 term T5): the owner
  # token is read HERE, in the CLI process, from the
  # operator's token file — the same file contract
  # runtime config enforces for the daemon (absolute
  # path, regular file, no group/other bits) — and
  # presented in the request's record. It is never an
  # argument, never printed, and never written
  # anywhere by this command; a file that cannot be
  # read to contract refuses the command before
  # anything is sent.
  defp goldrush_resume_opts(ref) do
    case System.get_env("VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE") do
      nil ->
        {:error,
         "goldrush-resume refused: VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE " <>
           "is not configured; there is no token to present and nothing was sent"}

      file ->
        with true <- Path.type(file) == :absolute,
             {:ok, %File.Stat{type: :regular, mode: mode}} <- File.lstat(file),
             true <- Bitwise.band(mode, 0o077) == 0,
             {:ok, content} <- File.read(file),
             token = String.trim(content),
             true <- token != "" and byte_size(token) <= 512 and String.valid?(token) and
               not Enum.any?(:binary.bin_to_list(token), fn byte -> byte < 0x20 or byte == 0x7F end) do
          {"goldrush_resume", [instruction_ref: ref, record: %{"owner_token" => token}]}
        else
          _other ->
            {:error,
             "goldrush-resume refused: the owner token file cannot be read to " <>
               "contract (absolute, regular, 0600-class, non-empty, valid text " <>
               "without control characters); nothing was sent"}
        end
    end
  end

  defp env_timeout_ms do
    case System.get_env("VAOS_FLEET_MIGRATE_TIMEOUT_MS") do
      nil ->
        @default_timeout_ms

      raw ->
        case Integer.parse(raw) do
          {ms, ""} when ms >= 100 and ms <= 600_000 -> ms
          _other -> raise "VAOS_FLEET_MIGRATE_TIMEOUT_MS must be an integer in 100..600000"
        end
    end
  end

  defp migrate_repo(repo) do
    {:ok, versions, _started} =
      Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))

    versions
  end

  defp exit_class(reason) when is_atom(reason), do: reason
  defp exit_class({reason, _detail}) when is_atom(reason), do: reason
  defp exit_class(_reason), do: :exit

  defp load_app do
    case Application.load(:cybernetic) do
      :ok -> :ok
      {:error, {:already_loaded, :cybernetic}} -> :ok
    end
  end
end
