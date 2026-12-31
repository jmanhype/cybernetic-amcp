defmodule Cybernetic.ReleaseTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  test "migrate applies through the seam and reports versions only" do
    output =
      capture_io(fn ->
        assert Cybernetic.Release.migrate(
                 repos: [Cybernetic.Repo],
                 migrator_fun: fn Cybernetic.Repo -> [20_251_217_000_015] end
               ) == :ok
      end)

    assert output =~ "20251217000015"
  end

  test "migration failure is plain and carries no error term" do
    error =
      assert_raise RuntimeError, fn ->
        Cybernetic.Release.migrate(
          repos: [Cybernetic.Repo],
          migrator_fun: fn _repo -> raise "host=db.internal user=secret-user" end
        )
      end

    assert error.message =~ "database migration failed"
    refute error.message =~ "secret-user"
    refute error.message =~ "db.internal"
  end

  test "migration is bounded" do
    assert_raise RuntimeError, ~r/timed out after 100 ms/, fn ->
      Cybernetic.Release.migrate(
        repos: [Cybernetic.Repo],
        timeout_ms: 100,
        migrator_fun: fn _repo -> Process.sleep(5_000) end
      )
    end
  end

  test "malformed migrate timeout env raises" do
    saved = System.get_env("VAOS_FLEET_MIGRATE_TIMEOUT_MS")
    System.put_env("VAOS_FLEET_MIGRATE_TIMEOUT_MS", "soon")

    on_exit(fn ->
      if saved,
        do: System.put_env("VAOS_FLEET_MIGRATE_TIMEOUT_MS", saved),
        else: System.delete_env("VAOS_FLEET_MIGRATE_TIMEOUT_MS")
    end)

    assert_raise RuntimeError, ~r/VAOS_FLEET_MIGRATE_TIMEOUT_MS/, fn ->
      Cybernetic.Release.migrate(repos: [], migrator_fun: fn _ -> [] end)
    end
  end

  # UNI-wgkq: anchor-sign / anchor-verify CLI over the host
  # keyring store. Fixture keys only.
  describe "anchor-sign / anchor-verify" do
    @anchor "vaos-fleet-audit-anchor:v1:42:" <>
              "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    @now 1_800_000_000

    setup do
      dir =
        Path.join(
          System.tmp_dir!(),
          "anchor-cli-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
        )

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir, keyring: Path.join(dir, "anchor-keyring.json")}
    end

    defp write_keyring(path, epoch, keys) do
      File.write!(
        path,
        Jason.encode!(%{"version" => 1, "epoch" => epoch, "keys" => keys})
      )

      File.chmod!(path, 0o600)
    end

    defp fixture_key(status),
      do: %{
        "key_id" => "fixture-a",
        "key_hex" => String.duplicate("61", 32),
        "status" => status
      }

    defp cli_opts(ctx),
      do: [
        anchor_keyring_file: ctx.keyring,
        now: @now,
        exit_fun: fn code -> send(self(), {:exit, code}) end
      ]

    test "sign then verify round-trips; tamper and revoked refuse", ctx do
      write_keyring(ctx.keyring, 1, [fixture_key("active")])

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["anchor-sign", "--init-epoch-floor", "--unverified-anchor", @anchor],
                     cli_opts(ctx)
                   )
        end)

      signed = Jason.decode!(output)
      assert signed["ok"] == true
      assert signed["anchor"] == @anchor
      assert signed["seq"] == 42
      assert signed["key_id"] == "fixture-a"
      assert signed["keyring_epoch_unauthenticated"] == 1
      assert signed["anchor_source"] == "unverified_arg"
      assert signed["mac"] =~ ~r/\A[0-9a-f]{64}\z/

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["anchor-verify", @anchor, "fixture-a", signed["mac"]],
                     cli_opts(ctx)
                   )
        end)

      assert Jason.decode!(output)["ok"] == true

      # Tampered anchor and tampered MAC both refuse, exit 1.
      for {anchor, mac} <- [
            {String.replace(@anchor, ":42:", ":43:"), signed["mac"]},
            {@anchor, String.duplicate("0", 64)}
          ] do
        stderr =
          capture_io(:stderr, fn ->
            Cybernetic.Release.control(
              ["anchor-verify", anchor, "fixture-a", mac],
              cli_opts(ctx)
            )
          end)

        assert stderr =~ "mac_mismatch"
        assert_received {:exit, 1}
      end

      # Revocation provisioning (epoch raised) kills the proof.
      write_keyring(ctx.keyring, 2, [fixture_key("revoked")])

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["anchor-verify", @anchor, "fixture-a", signed["mac"]],
            cli_opts(ctx)
          )
        end)

      assert stderr =~ "key_revoked"
      assert_received {:exit, 1}

      # Rolling the keyring file back to epoch 1 is stale.
      write_keyring(ctx.keyring, 1, [fixture_key("active")])

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["anchor-verify", @anchor, "fixture-a", signed["mac"]],
            cli_opts(ctx)
          )
        end)

      assert stderr =~ "stale_epoch"
      assert_received {:exit, 1}
    end

    test "anchor --sign / --verify aliases work", ctx do
      write_keyring(ctx.keyring, 1, [fixture_key("active")])

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["anchor", "--sign", "--init-epoch-floor", "--unverified-anchor", @anchor],
                     cli_opts(ctx)
                   )
        end)

      mac = Jason.decode!(output)["mac"]

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["anchor", "--verify", @anchor, "fixture-a", mac],
                     cli_opts(ctx)
                   )
        end)

      assert Jason.decode!(output)["ok"] == true
    end

    test "unconfigured keyring and malformed anchor refuse plainly", ctx do
      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["anchor-sign", "--unverified-anchor", @anchor],
            now: @now,
            anchor_keyring_file: Path.join(ctx.dir, "absent.json"),
            exit_fun: fn code -> send(self(), {:exit, code}) end
          )
        end)

      assert stderr =~ "anchor-sign refused"
      assert_received {:exit, 1}

      write_keyring(ctx.keyring, 1, [fixture_key("active")])

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["anchor-sign", "--init-epoch-floor", "--unverified-anchor", "not-an-anchor"],
            cli_opts(ctx)
          )
        end)

      assert stderr =~ "malformed_anchor"
      assert_received {:exit, 1}
    end
  end

  # UNI-f2i3: envelope-hash / envelope-verify CLI over
  # Cybernetic.Trust.EnvelopeVerify. Fixture keys only; no
  # real envelope is signed or accepted here.
  describe "envelope-hash / envelope-verify" do
    @env_now DateTime.to_unix(~U[2027-01-15 12:00:00Z])
    @hmac_key String.duplicate("a", 32)

    setup do
      dir =
        Path.join(
          System.tmp_dir!(),
          "envelope-cli-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
        )

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      %{
        dir: dir,
        keyring: Path.join(dir, "anchor-keyring.json"),
        envelope: Path.join(dir, "envelope.json"),
        pubkeys: Path.join(dir, "ed25519-public-keys.json")
      }
    end

    defp write_json(path, term, mode \\ 0o644) do
      File.write!(path, Jason.encode!(term))
      File.chmod!(path, mode)
      path
    end

    defp write_env_keyring(path, status) do
      write_json(
        path,
        %{
          "version" => 1,
          "epoch" => 1,
          "keys" => [
            %{
              "key_id" => "fixture-a",
              "key_hex" => Base.encode16(@hmac_key, case: :lower),
              "status" => status
            }
          ]
        },
        0o600
      )
    end

    defp base_envelope(overrides \\ %{}) do
      Map.merge(
        %{
          "status" => "DRAFT-UNSIGNED",
          "item_id" => "UNI-yrzo",
          "denied_actions" => ["push", "merge", "external", "spend", "autonomy_enable"],
          "spend" => %{"total_cap" => 0},
          "signer" => "fixture-signer",
          "signed_at" => "2027-01-01T12:00:00Z",
          "expiry_review_date" => "2027-02-01",
          "signature_alg" => "hmac-sha256",
          "key_id" => "fixture-a",
          "signature" => nil
        },
        overrides
      )
    end

    defp hashed(env) do
      {:ok, hash} = Cybernetic.Trust.EnvelopeVerify.full_coverage_hash(env)
      Map.put(env, "full_coverage_hash", hash)
    end

    defp hmac_signed(env) do
      env = hashed(env)

      mac =
        :crypto.mac(:hmac, :sha256, @hmac_key, env["full_coverage_hash"])
        |> Base.encode16(case: :lower)

      Map.put(env, "signature", mac)
    end

    defp env_cli_opts(ctx),
      do: [
        anchor_keyring_file: ctx.keyring,
        now: @env_now,
        exit_fun: fn code -> send(self(), {:exit, code}) end
      ]

    test "envelope-hash recomputes without verifying; unsigned verify refuses", ctx do
      env = hashed(base_envelope(%{"signature" => nil, "signer" => nil}))
      write_json(ctx.envelope, env)

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(["envelope-hash", ctx.envelope], env_cli_opts(ctx))
        end)

      decoded = Jason.decode!(output)
      assert decoded["ok"] == true
      assert decoded["verified"] == false
      assert decoded["full_coverage_hash"] == env["full_coverage_hash"]

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-verify", ctx.envelope], env_cli_opts(ctx))
        end)

      assert stderr =~ "unsigned_or_placeholder"
      assert_received {:exit, 1}
    end

    test "hmac-signed envelope verifies; tamper and revoked key refuse", ctx do
      # First provisioning of the epoch floor is the anchor
      # path's explicit act; envelope-verify never creates it.
      write_env_keyring(ctx.keyring, "active")
      anchor = "vaos-fleet-audit-anchor:v1:42:" <> String.duplicate("0", 64)

      capture_io(fn ->
        assert :ok =
                 Cybernetic.Release.control(
                   ["anchor-sign", "--init-epoch-floor", "--unverified-anchor", anchor],
                   env_cli_opts(ctx)
                 )
      end)

      env = hmac_signed(base_envelope())
      write_json(ctx.envelope, env)

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["envelope-verify", ctx.envelope],
                     env_cli_opts(ctx)
                   )
        end)

      decoded = Jason.decode!(output)
      assert decoded["ok"] == true
      assert decoded["full_coverage_hash"] == env["full_coverage_hash"]
      assert decoded["keyring_epoch_unauthenticated"] == 1
      refute Map.has_key?(decoded, "signature")

      # Attestation writer: only a crypto-verified envelope earns one.
      attestation = Path.join(ctx.dir, "attestation.json")

      capture_io(fn ->
        assert :ok =
                 Cybernetic.Release.control(
                   ["envelope-verify", ctx.envelope, "--attestation-out", attestation],
                   env_cli_opts(ctx)
                 )
      end)

      attested = Jason.decode!(File.read!(attestation))
      assert attested["envelope_hash"] == env["full_coverage_hash"]
      assert attested["verified"] == true
      assert attested["verifier"] == "fleet-control envelope-verify"
      assert {:ok, _dt, _} = DateTime.from_iso8601(attested["verified_at"])
      assert File.stat!(attestation).mode |> Bitwise.band(0o777) == 0o600

      write_json(ctx.envelope, put_in(env, ["spend", "total_cap"], 100))
      File.rm!(Path.join(ctx.dir, "attestation.json"))

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            [
              "envelope-verify",
              ctx.envelope,
              "--attestation-out",
              Path.join(ctx.dir, "attestation.json")
            ],
            env_cli_opts(ctx)
          )
        end)

      assert stderr =~ "full_coverage_hash_mismatch"
      refute File.exists?(Path.join(ctx.dir, "attestation.json"))
      assert_received {:exit, 1}

      write_json(ctx.envelope, env)
      write_env_keyring(ctx.keyring, "revoked")
      # Revocation is a new epoch; rewrite at epoch 2.
      keyring = Jason.decode!(File.read!(ctx.keyring))
      write_json(ctx.keyring, Map.put(keyring, "epoch", 2), 0o600)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-verify", ctx.envelope], env_cli_opts(ctx))
        end)

      assert stderr =~ "key_revoked"
      assert_received {:exit, 1}
    end

    test "ed25519 envelope verifies via public-keys file; wrong key refuses", ctx do
      {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
      {other_pub, _} = :crypto.generate_key(:eddsa, :ed25519)

      env =
        base_envelope(%{"signature_alg" => "ed25519", "key_id" => "fixture-ed"})
        |> hashed()

      sig = :crypto.sign(:eddsa, :none, env["full_coverage_hash"], [priv, :ed25519])
      env = Map.put(env, "signature", Base.encode64(sig))
      write_json(ctx.envelope, env)
      write_json(ctx.pubkeys, %{"fixture-ed" => Base.encode64(pub)})

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["envelope-verify", ctx.envelope, "--ed25519-public-keys-file", ctx.pubkeys],
                     env_cli_opts(ctx)
                   )
        end)

      assert Jason.decode!(output)["ok"] == true

      write_json(ctx.pubkeys, %{"fixture-ed" => Base.encode64(other_pub)})

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["envelope-verify", ctx.envelope, "--ed25519-public-keys-file", ctx.pubkeys],
            env_cli_opts(ctx)
          )
        end)

      assert stderr =~ "signature_mismatch"
      assert_received {:exit, 1}

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-verify", ctx.envelope], env_cli_opts(ctx))
        end)

      assert stderr =~ "ed25519_public_keys_not_configured"
      assert_received {:exit, 1}
    end

    test "symlink, group-writable, and duplicate-member envelopes refuse", ctx do
      env = hmac_signed(base_envelope())
      write_json(ctx.envelope, env)
      link = Path.join(ctx.dir, "envelope-link.json")
      File.ln_s!(ctx.envelope, link)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-hash", link], env_cli_opts(ctx))
        end)

      assert stderr =~ "envelope_not_regular_file"
      assert_received {:exit, 1}

      File.chmod!(ctx.envelope, 0o664)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-hash", ctx.envelope], env_cli_opts(ctx))
        end)

      assert stderr =~ "envelope_writable_by_others"
      assert_received {:exit, 1}

      File.write!(ctx.envelope, ~s|{"item_id":"UNI-yrzo","item_id":"UNI-other"}|)
      File.chmod!(ctx.envelope, 0o644)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["envelope-hash", ctx.envelope], env_cli_opts(ctx))
        end)

      assert stderr =~ "envelope_malformed"
      assert_received {:exit, 1}
    end

    test "audit-append verifies envelope, appends ruling once, refuses mismatch", ctx do
      write_env_keyring(ctx.keyring, "active")
      anchor = "vaos-fleet-audit-anchor:v1:42:" <> String.duplicate("0", 64)

      capture_io(fn ->
        assert :ok =
                 Cybernetic.Release.control(
                   ["anchor-sign", "--init-epoch-floor", "--unverified-anchor", anchor],
                   env_cli_opts(ctx)
                 )
      end)

      clauses =
        ~w(kill audited_budget audit_evidence sandbox_isolation
           secret_hygiene fail_closed rollback)

      env =
        hmac_signed(
          base_envelope(%{
            "constitution_clauses" => clauses,
            "signer" => "Jay Guthrie",
            "signed_at" => "2027-01-01T12:00:00Z"
          })
        )

      write_json(ctx.envelope, env)

      record = %{
        "id" => "ruling-fixture-1",
        "ruling_date" => "2027-01-01",
        "ruling_voice" => "jay",
        "ruling_text_sha256" => String.duplicate("2", 64),
        "envelope_id" => "UNI-s6uv",
        "envelope_signature_alg" => "hmac-sha256",
        "envelope_signature_b64" => env["signature"],
        "envelope_signer" => "Jay Guthrie",
        "envelope_signed_at" => "2027-01-01T12:00:00Z",
        "bounded_phase_ref" => "UNI-s6uv/bounded-28",
        "autonomy_epics_blocked_until" => "transition_gate_passed",
        "constitution_clauses" => clauses,
        "recorded_by" => "host under Jay authorization",
        "recorded_at" => "2027-01-01T12:00:00Z",
        "prev_audit_hash" => String.duplicate("3", 64)
      }

      record_path = Path.join(ctx.dir, "ruling-record.json")
      write_json(record_path, record, 0o600)

      # Daemon side: real audit log + control socket.
      audit_dir = Path.join(ctx.dir, "audit")
      control_dir = Path.join(ctx.dir, "control")
      File.mkdir_p!(control_dir)
      File.chmod!(control_dir, 0o700)
      secret_file = Path.join(control_dir, "control.secret")
      File.write!(secret_file, String.duplicate("s", 48) <> "\n")
      File.chmod!(secret_file, 0o600)
      socket_path = Path.join(control_dir, "fleet.sock")

      start_supervised!({Cybernetic.Audit.Log, dir: audit_dir, name: Cybernetic.Audit.Log})

      start_supervised!(
        {Cybernetic.FleetControl, socket_path: socket_path, secret_file: secret_file}
      )

      opts =
        Keyword.merge(env_cli_opts(ctx),
          socket_path: socket_path,
          secret_file: secret_file
        )

      output =
        capture_io(fn ->
          assert :ok =
                   Cybernetic.Release.control(
                     ["audit-append", record_path, "--envelope", ctx.envelope],
                     opts
                   )
        end)

      decoded = Jason.decode!(output)
      assert decoded["ok"] == true
      assert decoded["action"] == "audit_append"
      assert decoded["ruling_id"] == "ruling-fixture-1"
      refute output =~ env["signature"]

      entries = Cybernetic.Audit.Log.entries_between()
      ruling = Enum.find(entries, &(&1["type"] == "jay_ruling_recorded"))
      assert ruling["seq"] == decoded["audit_seq"]
      refute inspect(ruling) =~ env["signature"]

      # Second append of the same ruling id refuses.
      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["audit-append", record_path, "--envelope", ctx.envelope],
            opts
          )
        end)

      assert stderr =~ "duplicate_ruling_id"
      assert_received {:exit, 1}

      # Record naming a different signer than the verified
      # envelope refuses before anything is sent.
      write_json(record_path, Map.put(record, "envelope_signer", "mallory"), 0o600)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(
            ["audit-append", record_path, "--envelope", ctx.envelope],
            opts
          )
        end)

      assert stderr =~ "ruling_record_envelope_mismatch"
      assert_received {:exit, 1}

      assert Enum.count(
               Cybernetic.Audit.Log.entries_between(),
               &(&1["type"] == "jay_ruling_recorded")
             ) == 1
    end
  end

  describe "goldrush-resume token file contract (UNI-asy3 T5)" do
    setup do
      dir =
        Path.join(
          System.tmp_dir!(),
          "asy3-release-cli-#{System.unique_integer([:positive])}"
        )

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir, opts: [exit_fun: fn code -> send(self(), {:exit, code}) end]}
    end

    test "a token file with a control character is refused in the CLI, before anything is sent",
         ctx do
      token_path = Path.join(ctx.dir, "owner-token")
      File.write!(token_path, "abc" <> <<7>> <> "def")
      File.chmod!(token_path, 0o600)

      System.put_env("VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE", token_path)
      on_exit(fn -> System.delete_env("VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE") end)

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["goldrush-resume", "asy3-wiring-test"], ctx.opts)
        end)

      assert stderr =~ "cannot be read to contract"
      assert stderr =~ "nothing was sent"
      assert_received {:exit, 1}
    end

    test "an unset token file env is refused in the CLI with its own message", ctx do
      System.delete_env("VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE")

      stderr =
        capture_io(:stderr, fn ->
          Cybernetic.Release.control(["goldrush-resume", "asy3-wiring-test"], ctx.opts)
        end)

      assert stderr =~ "is not configured"
      assert_received {:exit, 1}
    end
  end
end
