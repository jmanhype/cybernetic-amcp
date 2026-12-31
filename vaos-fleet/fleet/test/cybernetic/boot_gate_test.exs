defmodule Cybernetic.BootGateTest do
  use ExUnit.Case, async: false

  alias Cybernetic.BootGate

  setup do
    saved = System.get_env("CYBERNETIC_HMAC_SECRET")
    saved_jwt = System.get_env("JWT_SECRET")
    System.delete_env("CYBERNETIC_HMAC_SECRET")
    System.delete_env("JWT_SECRET")

    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    control = Path.join(System.tmp_dir!(), "bg-#{suffix}")
    File.mkdir_p!(control)
    File.chmod!(control, 0o700)
    secret_file = Path.join(control, "control.secret")
    File.write!(secret_file, :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower))
    File.chmod!(secret_file, 0o600)

    on_exit(fn ->
      restore("CYBERNETIC_HMAC_SECRET", saved)
      restore("JWT_SECRET", saved_jwt)
      File.rm_rf(control)
    end)

    prod = [
      environment: :prod,
      audit_log_dir: "/var/lib/vaos/audit",
      widening_state_path: "/var/lib/vaos/goldrush_widening_state.json",
      bloom_file: nil,
      amqp_enabled: false,
      security: nil,
      fleet_env: %{},
      fleet_control: [
        socket_path: Path.join(control, "fleet.sock"),
        secret_file: secret_file
      ]
    ]

    {:ok, prod: prod, control: control, secret_file: secret_file}
  end

  defp restore(name, nil), do: System.delete_env(name)
  defp restore(name, value), do: System.put_env(name, value)

  test "prod default-off boot needs the audit dir and control socket/secret", %{prod: prod} do
    assert BootGate.ensure!(prod) == :ok
  end

  test "prod refuses missing and CWD-relative audit dirs", %{prod: prod} do
    for dir <- [nil, "priv/audit", ""] do
      assert_raise RuntimeError, ~r/VAOS_FLEET_AUDIT_LOG_DIR/, fn ->
        BootGate.ensure!(Keyword.put(prod, :audit_log_dir, dir))
      end
    end
  end

  test "prod refuses missing and CWD-relative widening state paths", %{prod: prod} do
    for path <- [nil, "priv/goldrush_widening_state.json", ""] do
      assert_raise RuntimeError, ~r/VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH/, fn ->
        BootGate.ensure!(Keyword.put(prod, :widening_state_path, path))
      end
    end
  end

  test "prod refuses a relative bloom path but does not require one", %{prod: prod} do
    assert_raise RuntimeError, ~r/CYB_BLOOM_FILE/, fn ->
      BootGate.ensure!(Keyword.put(prod, :bloom_file, "cyb.bloom"))
    end

    assert BootGate.ensure!(Keyword.put(prod, :bloom_file, "/var/lib/vaos/cyb.bloom")) == :ok
  end

  test "AMQP signing live: missing or short HMAC fails boot, secret-free", %{prod: prod} do
    opts = Keyword.put(prod, :amqp_enabled, true)

    error = assert_raise RuntimeError, fn -> BootGate.ensure!(opts) end
    assert error.message =~ "CYBERNETIC_HMAC_SECRET"

    System.put_env("CYBERNETIC_HMAC_SECRET", "short-secret-value")
    error = assert_raise RuntimeError, fn -> BootGate.ensure!(opts) end
    refute error.message =~ "short-secret-value"

    System.put_env("CYBERNETIC_HMAC_SECRET", String.duplicate("x", 32))
    assert BootGate.ensure!(opts) == :ok
  end

  test "configured signing key satisfies the gate and is length-checked", %{prod: prod} do
    opts = Keyword.put(prod, :amqp_enabled, true)
    good = [signing_keys: %{active: %{id: "k1", secret: String.duplicate("y", 32)}}]
    assert BootGate.ensure!(Keyword.put(opts, :security, good)) == :ok

    bad = [signing_keys: %{active: %{id: "k1", secret: "tiny"}}]

    assert_raise RuntimeError, ~r/at least 32/, fn ->
      BootGate.ensure!(Keyword.put(opts, :security, bad))
    end
  end

  test "dev and test keep existing defaults" do
    for env <- [:dev, :test] do
      assert BootGate.ensure!(
               environment: env,
               audit_log_dir: "priv/audit",
               bloom_file: nil,
               amqp_enabled: true,
               security: nil
             ) == :ok
    end
  end

  test "prod refuses missing or invalid fleet control, secret-free", ctx do
    for config <- [
          [],
          [socket_path: "relative.sock", secret_file: ctx.secret_file],
          [socket_path: Path.join(ctx.control, "fleet.sock"), secret_file: nil],
          [
            socket_path: Path.join(ctx.control, "fleet.sock"),
            secret_file: Path.join(ctx.control, "absent")
          ]
        ] do
      error =
        assert_raise RuntimeError, fn ->
          BootGate.ensure!(Keyword.put(ctx.prod, :fleet_control, config))
        end

      assert error.message =~ "VAOS_FLEET_CONTROL"
    end

    File.chmod!(ctx.secret_file, 0o644)
    assert_raise RuntimeError, ~r/chmod 600/, fn -> BootGate.ensure!(ctx.prod) end
  end

  test "prod refuses shipped placeholders hand-set in env, empty and real pass", %{prod: prod} do
    placeholder_envs = [
      %{"SDLC_FLEET_OWNER" => "example-owner"},
      %{"SDLC_FLEET_OWNER" => "Your-Login"},
      %{"VAOS_FLEET_OWNER" => "owner-login"},
      %{"SDLC_FLEET_REPOS" => "example-owner/example-repo"},
      %{"SDLC_FLEET_REPOS" => "acme-ops/widgets, example-owner/other"},
      %{"SDLC_FLEET_PRODUCING_REPOS" => "example-owner/example-repo"},
      %{"SDLC_FLEET_TOOL_ACQUISITION_REPOS" => "your-login/repo-a"},
      %{"SDLC_FLEET_ACCEPT_MODES" => "example-owner/example-repo#triage=observe"},
      %{"SDLC_FLEET_ACCEPT_MODES" => "example-owner/example-repo#bogus"},
      %{"SDLC_FLEET_WORKFLOW_REPO" => "example-owner/example-repo"}
    ]

    for env <- placeholder_envs do
      error =
        assert_raise RuntimeError, fn ->
          BootGate.ensure!(Keyword.put(prod, :fleet_env, env))
        end

      assert error.message =~ "shipped placeholder"
      refute error.message =~ "example-owner"
    end

    # Empty fleet, and a real owner whose repo is literally
    # named example-repo, are legitimate.
    assert BootGate.ensure!(Keyword.put(prod, :fleet_env, %{})) == :ok

    assert BootGate.ensure!(
             prod
             |> Keyword.put(:fleet_env, %{
               "SDLC_FLEET_OWNER" => "acme-ops",
               "SDLC_FLEET_REPOS" => "acme-ops/example-repo,acme-ops/widgets",
               "SDLC_FLEET_ACCEPT_MODES" => "acme-ops/example-repo#triage=observe"
             })
             # The owner-consistency check (B4 opening) would
             # otherwise read the test config's own surfaces;
             # this test's subject is placeholders, so pin
             # the surfaces to the env's owner.
             |> Keyword.put(:owner_surfaces, sdlc_intake: "acme-ops")
           ) == :ok
  end

  # ----------------------------------------------------------------
  # Audit chain: production boot refuses a corrupt chain
  # ----------------------------------------------------------------

  alias Cybernetic.Audit.Log

  defp marker, do: "audit-content-marker-zz"

  defp fresh_audit(ctx, create \\ true) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(ctx.control, "audit-#{suffix}")
    if create, do: File.mkdir_p!(dir)
    dir
  end

  defp entry(seq, prev_hash, opts \\ []) do
    type = Keyword.get(opts, :type, "test_event")
    payload = Keyword.get(opts, :payload, %{"n" => seq, "note" => marker()})
    ts = "2026-12-10T00:00:00Z"

    %{
      "seq" => seq,
      "ts" => ts,
      "type" => type,
      "payload" => payload,
      "prev_hash" => prev_hash,
      "hash" => Log.entry_hash(seq, ts, type, payload, prev_hash)
    }
  end

  defp chain(seqs, prev_hash \\ "GENESIS") do
    {entries, _last} =
      Enum.map_reduce(seqs, prev_hash, fn seq, prev ->
        built = entry(seq, prev)
        {built, built["hash"]}
      end)

    entries
  end

  defp anchored(entries, date, payload_overrides \\ %{}) do
    last = List.last(entries)

    payload =
      Map.merge(
        %{
          "date" => Date.to_string(date),
          "entries" => length(entries),
          "merkle_root" => Log.merkle_root(Enum.map(entries, & &1["hash"]))
        },
        payload_overrides
      )

    entries ++ [entry(last["seq"] + 1, last["hash"], type: "daily_anchor", payload: payload)]
  end

  defp write_raw(dir, date, content) do
    File.write!(Path.join(dir, Log.file_name(date)), content)
    dir
  end

  defp write_entries(dir, date, entries) do
    write_raw(dir, date, Enum.map_join(entries, "", &(Jason.encode!(&1) <> "\n")))
  end

  defp gate(ctx, dir), do: BootGate.ensure!(Keyword.put(ctx.prod, :audit_log_dir, dir))

  defp checkpoint(dir, entry) do
    Log.write_head_checkpoint!(dir, entry["seq"], entry["hash"])
    dir
  end

  defp refusal(ctx, dir) do
    error = assert_raise RuntimeError, fn -> gate(ctx, dir) end
    # Reason/seq/file only, whatever the defect: audit content is
    # never echoed into a boot error.
    refute error.message =~ marker()
    error.message
  end

  test "audit chain: missing, empty, and valid boot; a file path refuses", ctx do
    today = Date.utc_today()
    yesterday = Date.add(today, -1)

    assert gate(ctx, fresh_audit(ctx, false)) == :ok
    assert gate(ctx, fresh_audit(ctx)) == :ok
    assert gate(ctx, write_raw(fresh_audit(ctx), today, "")) == :ok
    entries = chain([1, 2, 3])

    assert gate(
             ctx,
             checkpoint(write_entries(fresh_audit(ctx), today, entries), List.last(entries))
           ) == :ok

    # Valid across a file boundary, past day anchored.
    dir = fresh_audit(ctx)
    past = anchored(chain([1, 2]), yesterday)
    write_entries(dir, yesterday, past)
    today_entries = chain([4], List.last(past)["hash"])
    write_entries(dir, today, today_entries)
    assert gate(ctx, checkpoint(dir, List.last(today_entries))) == :ok

    not_dir = Path.join(ctx.control, "audit-is-a-file")
    File.write!(not_dir, "not a directory")
    assert refusal(ctx, not_dir) =~ "not a directory"
  end

  test "audit chain: hash mismatch refuses plainly, verify-chain still diagnoses", ctx do
    dir = fresh_audit(ctx)
    [first, second, third] = chain([1, 2, 3])
    edited = put_in(second, ["payload", "n"], 9)
    write_entries(dir, Date.utc_today(), [first, edited, third])

    message = refusal(ctx, dir)
    assert message =~ "reason=:hash_mismatch"
    assert message =~ "seq=2"
    assert message =~ "production boot refused"
    assert message =~ "verify-chain"
    assert message =~ "no disable flag"

    # The diagnosis path is not the daemon: it reports the same
    # defect with no tree running.
    assert [{"audit_chain", :fail, detail}] =
             Cybernetic.OperatorChecks.verify_chain(audit_dir: dir)

    assert detail =~ "hash_mismatch"
    refute detail =~ marker()

    # Tamper detection leaves a durable incident record
    # beside the audit dir (UNI-7477/ro5k): reason/seq/file
    # only, never audit content.
    assert message =~ "Incident record: audit-incident-"

    incidents =
      ctx.control
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "audit-incident-"))

    assert incidents != []

    record =
      ctx.control
      |> Path.join(hd(incidents))
      |> File.read!()
      |> Jason.decode!()

    assert record["type"] == "audit_chain_verification_failed"
    assert record["boot_refused"] == true
    assert record["reason"] == "hash_mismatch"
    assert record["seq"] == 2
    refute Jason.encode!(record) =~ marker()
  end

  test "audit chain: truncated, non-JSON, and malformed lines refuse", ctx do
    today = Date.utc_today()
    [first, second] = chain([1, 2])
    line = Jason.encode!(second)

    truncated =
      write_raw(
        fresh_audit(ctx),
        today,
        Jason.encode!(first) <> "\n" <> binary_part(line, 0, byte_size(line) - 10)
      )

    assert refusal(ctx, truncated) =~ "reason=:invalid_json"

    corrupt = write_raw(fresh_audit(ctx), today, "not json " <> marker() <> "\n")
    assert refusal(ctx, corrupt) =~ "reason=:invalid_json"

    for content <- ["123\n", Jason.encode!(%{"seq" => 7, "note" => marker()}) <> "\n"] do
      assert refusal(ctx, write_raw(fresh_audit(ctx), today, content)) =~
               "reason=:invalid_entry"
    end
  end

  test "audit chain: sequence and prev-hash breaks refuse, within and across files", ctx do
    today = Date.utc_today()
    yesterday = Date.add(today, -1)
    [first] = chain([1])

    gap = write_entries(fresh_audit(ctx), today, [first, entry(3, first["hash"])])
    assert refusal(ctx, gap) =~ "reason=:seq_gap"

    broken = write_entries(fresh_audit(ctx), today, [first, entry(2, "not-the-prev-hash")])
    assert refusal(ctx, broken) =~ "reason=:prev_hash_mismatch"

    past = anchored(chain([1, 2]), yesterday)

    cross_gap = fresh_audit(ctx)
    write_entries(cross_gap, yesterday, past)
    write_entries(cross_gap, today, chain([5], List.last(past)["hash"]))
    assert refusal(ctx, cross_gap) =~ "reason=:seq_gap_across_files"

    cross_broken = fresh_audit(ctx)
    write_entries(cross_broken, yesterday, past)
    write_entries(cross_broken, today, chain([4], "not-the-anchor-hash"))
    assert refusal(ctx, cross_broken) =~ "reason=:prev_hash_mismatch_across_files"
  end

  test "audit chain: anchor root and count mismatches refuse", ctx do
    yesterday = Date.add(Date.utc_today(), -1)

    bad_root =
      write_entries(
        fresh_audit(ctx),
        yesterday,
        anchored(chain([1, 2]), yesterday, %{"merkle_root" => "wrong-root"})
      )

    assert refusal(ctx, bad_root) =~ "reason=:anchor_root_mismatch"

    bad_count =
      write_entries(
        fresh_audit(ctx),
        yesterday,
        anchored(chain([1, 2]), yesterday, %{"entries" => 99})
      )

    assert refusal(ctx, bad_count) =~ "reason=:anchor_count_mismatch"
  end

  test "audit chain: only the recoverable unanchored newest day boots", ctx do
    today = Date.utc_today()
    yesterday = Date.add(today, -1)

    # Down across midnight: newest non-empty past day unanchored.
    # Boot recovery anchors exactly this day, so the gate passes
    # it; strict verify-chain still reports it daemon-down.
    recoverable_entries = chain([1, 2])
    recoverable = write_entries(fresh_audit(ctx), yesterday, recoverable_entries)
    assert gate(ctx, checkpoint(recoverable, List.last(recoverable_entries))) == :ok
    assert {:error, %{reason: :missing_daily_anchor}} = Log.verify_dir(recoverable)

    # An older unanchored day is not what recovery fixes.
    older = fresh_audit(ctx)
    past = chain([1, 2])
    write_entries(older, yesterday, past)
    write_entries(older, today, chain([3], List.last(past)["hash"]))
    assert refusal(ctx, older) =~ "reason=:missing_daily_anchor"

    # An empty past-day file has nothing to anchor.
    empty_past = write_raw(fresh_audit(ctx), yesterday, "")
    assert refusal(ctx, empty_past) =~ "reason=:missing_daily_anchor"
  end

  test "audit chain gate is production daemon boot only", ctx do
    dir = write_raw(fresh_audit(ctx), Date.utc_today(), "not json\n")

    for env <- [:dev, :test] do
      assert BootGate.ensure!(
               ctx.prod
               |> Keyword.put(:environment, env)
               |> Keyword.put(:audit_log_dir, dir)
             ) == :ok
    end
  end

  # ----------------------------------------------------------------
  # Head checkpoint: truncation and rewrite refuse, prefixes recover
  # ----------------------------------------------------------------

  test "checkpoint: clean truncation, rewrite, same-seq hash, deleted start refuse", ctx do
    today = Date.utc_today()
    entries = chain([1, 2, 3])

    truncated =
      checkpoint(
        write_entries(fresh_audit(ctx), today, Enum.take(entries, 2)),
        List.last(entries)
      )

    assert refusal(ctx, truncated) =~ "reason=:audit_behind_checkpoint"

    assert [{"audit_chain", :fail, detail}] =
             Cybernetic.OperatorChecks.verify_chain(audit_dir: truncated)

    assert detail =~ "audit_behind_checkpoint"
    refute detail =~ marker()

    # Wholesale rewrite: a different, internally consistent chain.
    rewritten_entries =
      Enum.map_reduce([1, 2, 3], "GENESIS", fn seq, prev ->
        built = entry(seq, prev, payload: %{"n" => seq + 100})
        {built, built["hash"]}
      end)
      |> elem(0)

    rewritten =
      checkpoint(write_entries(fresh_audit(ctx), today, rewritten_entries), List.last(entries))

    assert refusal(ctx, rewritten) =~ "reason=:checkpoint_mismatch"

    # Same sequence, different hash (checkpoint of another seq-3).
    same_seq =
      checkpoint(write_entries(fresh_audit(ctx), today, entries), List.last(rewritten_entries))

    assert refusal(ctx, same_seq) =~ "reason=:checkpoint_mismatch"

    # Deleted start, head still matching the checkpoint.
    headless =
      checkpoint(
        write_entries(fresh_audit(ctx), today, Enum.drop(entries, 1)),
        List.last(entries)
      )

    assert refusal(ctx, headless) =~ "reason=:chain_start_missing"
  end

  test "checkpoint: audit ahead by one or many recovers and advances; torn temp ignored", ctx do
    today = Date.utc_today()
    yesterday = Date.add(today, -1)
    entries = chain([1, 2, 3, 4])

    for cp <- [Enum.at(entries, 2), hd(entries)] do
      dir = checkpoint(write_entries(fresh_audit(ctx), today, entries), cp)
      File.write!(Log.checkpoint_path(dir) <> ".tmp.torn", "torn " <> marker())
      assert gate(ctx, dir) == :ok
      adopted = dir |> Log.checkpoint_path() |> File.read!() |> Jason.decode!()
      assert adopted == %{"version" => 1, "seq" => 4, "head_hash" => List.last(entries)["hash"]}
    end

    # Overnight unanchored newest day, checkpoint behind: boots
    # (recovery anchors it later) and the checkpoint advances.
    overnight =
      checkpoint(write_entries(fresh_audit(ctx), yesterday, Enum.take(entries, 2)), hd(entries))

    assert gate(ctx, overnight) == :ok
    assert %{"seq" => 2} = overnight |> Log.checkpoint_path() |> File.read!() |> Jason.decode!()
  end

  test "checkpoint: fresh boots; missing, corrupt, non-regular, writable, orphan refuse", ctx do
    today = Date.utc_today()
    entries = chain([1, 2])

    assert gate(ctx, fresh_audit(ctx, false)) == :ok
    assert gate(ctx, fresh_audit(ctx)) == :ok

    missing = write_entries(fresh_audit(ctx), today, entries)
    message = refusal(ctx, missing)
    assert message =~ "reason=:checkpoint_missing"
    assert message =~ "adopt-audit-checkpoint"

    for content <- [
          "not json " <> marker(),
          Jason.encode!(%{"version" => 1, "seq" => 2}),
          Jason.encode!(%{"version" => 1, "seq" => 2, "head_hash" => marker()})
        ] do
      dir = write_entries(fresh_audit(ctx), today, entries)
      File.write!(Log.checkpoint_path(dir), content)
      File.chmod!(Log.checkpoint_path(dir), 0o600)
      assert refusal(ctx, dir) =~ "reason=:checkpoint_corrupt"
    end

    dir = write_entries(fresh_audit(ctx), today, entries)
    File.mkdir_p!(Log.checkpoint_path(dir))
    assert refusal(ctx, dir) =~ "reason=:checkpoint_not_regular"

    writable = checkpoint(write_entries(fresh_audit(ctx), today, entries), List.last(entries))
    File.chmod!(Log.checkpoint_path(writable), 0o666)
    assert refusal(ctx, writable) =~ "reason=:checkpoint_writable"

    # Checkpoint remembering a chain that is empty or gone.
    assert refusal(ctx, checkpoint(fresh_audit(ctx), List.last(entries))) =~
             "reason=:audit_behind_checkpoint"

    gone = fresh_audit(ctx, false)
    Log.write_head_checkpoint!(gone, 2, List.last(entries)["hash"])
    assert refusal(ctx, gone) =~ "reason=:audit_behind_checkpoint"
  end

  test "checkpoint: adoption is the one-time upgrade path, never a bypass", ctx do
    today = Date.utc_today()
    entries = chain([1, 2, 3])
    dir = write_entries(fresh_audit(ctx), today, entries)

    assert refusal(ctx, dir) =~ "checkpoint_missing"
    assert {:ok, %{head_seq: 3}} = Log.adopt_checkpoint(dir)
    assert gate(ctx, dir) == :ok
    assert {:error, %{reason: :checkpoint_present}} = Log.adopt_checkpoint(dir)

    # A corrupt chain is not adoptable, and neither is a fresh one.
    corrupt = write_raw(fresh_audit(ctx), today, "not json\n")
    assert {:error, %{reason: :invalid_json}} = Log.adopt_checkpoint(corrupt)
    assert {:error, %{reason: :nothing_to_adopt}} = Log.adopt_checkpoint(fresh_audit(ctx))
  end

  test "checkpoint: every append writes it 0600, content-free, in test too", ctx do
    dir = fresh_audit(ctx)
    {:ok, pid} = Log.start_link(dir: dir)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    assert {:ok, 1} = Log.record_sync(:test_event, %{"note" => marker()})
    assert {:ok, 2} = Log.record_sync(:test_event, %{"n" => 2})
    GenServer.stop(pid)

    path = Log.checkpoint_path(dir)
    assert Path.dirname(path) == Path.dirname(dir)
    assert %File.Stat{mode: mode} = File.stat!(path)
    assert Bitwise.band(mode, 0o777) == 0o600
    body = File.read!(path)
    refute body =~ marker()
    assert %{"version" => 1, "seq" => 2, "head_hash" => hash} = Jason.decode!(body)

    assert {:ok, %{checkpoint_state: :current, head_hash: ^hash}} =
             Log.verify_with_checkpoint(dir)

    assert gate(ctx, dir) == :ok
  end

  test "checkpoint gate is production only", ctx do
    entries = chain([1, 2, 3])

    dir =
      checkpoint(
        write_entries(fresh_audit(ctx), Date.utc_today(), Enum.take(entries, 1)),
        List.last(entries)
      )

    for env <- [:dev, :test] do
      assert BootGate.ensure!(
               ctx.prod
               |> Keyword.put(:environment, env)
               |> Keyword.put(:audit_log_dir, dir)
             ) == :ok
    end
  end

  # ----------------------------------------------------------------
  # Off-host anchor: the operator's copy is the third side
  # ----------------------------------------------------------------

  defp anchor_line(entry),
    do: "vaos-fleet-audit-anchor:v1:#{entry["seq"]}:#{entry["hash"]}"

  test "anchor: verified head only, deterministic; prefix and exact semantics", ctx do
    today = Date.utc_today()
    entries = chain([1, 2, 3])
    # Checkpoint behind (crash window): the anchor is still the
    # verified head, and capturing it writes nothing.
    dir = checkpoint(write_entries(fresh_audit(ctx), today, entries), Enum.at(entries, 1))
    before = File.read!(Log.checkpoint_path(dir))

    assert {:ok, %{anchor: anchor, anchor_seq: 3, checkpoint_state: :behind}} =
             Log.current_anchor(dir)

    assert anchor == anchor_line(List.last(entries))
    assert {:ok, %{anchor: ^anchor}} = Log.current_anchor(dir)
    assert File.read!(Log.checkpoint_path(dir)) == before
    refute anchor =~ marker()

    earlier = anchor_line(Enum.at(entries, 1))

    assert {:ok, %{anchor_state: :prefix, anchor_seq: 2, head_seq: 3}} =
             Log.verify_with_anchor(dir, earlier)

    assert {:error, %{reason: :audit_ahead_of_anchor, seq: 3}} =
             Log.verify_with_anchor(dir, earlier, :exact)

    assert {:ok, %{anchor_state: :current}} = Log.verify_with_anchor(dir, anchor, :exact)

    zeros = String.duplicate("0", 64)

    assert {:error, %{reason: :audit_behind_anchor, seq: 4}} =
             Log.verify_with_anchor(dir, "vaos-fleet-audit-anchor:v1:4:#{zeros}")

    assert {:error, %{reason: :anchor_mismatch, seq: 2}} =
             Log.verify_with_anchor(dir, "vaos-fleet-audit-anchor:v1:2:#{zeros}")

    # Empty has nothing to anchor and is behind any anchor; a
    # deleted chain start keeps its ordinary refusal.
    assert {:error, %{reason: :nothing_to_anchor}} = Log.current_anchor(fresh_audit(ctx))

    assert {:error, %{reason: :audit_behind_anchor}} =
             Log.verify_with_anchor(fresh_audit(ctx), anchor)

    headless =
      checkpoint(
        write_entries(fresh_audit(ctx), today, Enum.drop(entries, 1)),
        List.last(entries)
      )

    assert {:error, %{reason: :chain_start_missing}} = Log.verify_with_anchor(headless, anchor)
    assert {:error, %{reason: :chain_start_missing}} = Log.current_anchor(headless)
  end

  test "anchor: both local sides rewritten or truncated consistently is caught", ctx do
    today = Date.utc_today()
    entries = chain([1, 2, 3])
    dir = checkpoint(write_entries(fresh_audit(ctx), today, entries), List.last(entries))
    assert {:ok, %{anchor: anchor}} = Log.current_anchor(dir)

    rewritten_entries =
      Enum.map_reduce([1, 2, 3, 4], "GENESIS", fn seq, prev ->
        built = entry(seq, prev, payload: %{"n" => seq + 100})
        {built, built["hash"]}
      end)
      |> elem(0)

    # Attacker writes audit AND checkpoint consistently: local
    # verification alone passes, the held anchor does not.
    write_entries(dir, today, rewritten_entries)
    checkpoint(dir, List.last(rewritten_entries))
    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(dir)
    assert {:error, %{reason: :anchor_mismatch, seq: 3}} = Log.verify_with_anchor(dir, anchor)

    # Consistent truncation likewise: local pair agrees at seq 2.
    write_entries(dir, today, Enum.take(entries, 2))
    checkpoint(dir, Enum.at(entries, 1))
    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(dir)

    assert {:error, %{reason: :audit_behind_anchor, seq: 3}} =
             Log.verify_with_anchor(dir, anchor)

    # Additional, never substitute: a checkpoint mismatch still
    # fails even when the anchor matches the chain itself.
    write_entries(dir, today, entries)
    checkpoint(dir, Enum.at(rewritten_entries, 2))
    assert {:error, %{reason: :checkpoint_mismatch}} = Log.verify_with_anchor(dir, anchor)
    assert {:error, %{reason: :checkpoint_mismatch}} = Log.current_anchor(dir)
  end

  test "anchor: malformed lines refuse plainly and are never echoed", ctx do
    entries = chain([1])
    dir = checkpoint(write_entries(fresh_audit(ctx), Date.utc_today(), entries), hd(entries))
    valid = anchor_line(hd(entries))
    hash = hd(entries)["hash"]
    pre = "vaos-fleet-audit-anchor:v1:"

    malformed = [
      "",
      marker(),
      pre <> "0:" <> hash,
      pre <> "-1:" <> hash,
      pre <> "01:" <> hash,
      pre <> "1.0:" <> hash,
      pre <> "one:" <> hash,
      pre <> "1:" <> String.slice(hash, 0, 63),
      pre <> "1:" <> hash <> "0",
      pre <> "1:" <> String.upcase(hash),
      pre <> "1:" <> String.duplicate("g", 64),
      "vaos-fleet-audit-anchor:v2:1:" <> hash,
      valid <> ":extra",
      valid <> " ",
      " " <> valid,
      valid <> "\n"
    ]

    for text <- malformed do
      assert {:error, %{reason: :malformed_anchor, seq: nil} = detail} =
               Log.verify_with_anchor(dir, text)

      refute inspect(detail) =~ marker()
    end

    assert {:error, %{reason: :malformed_anchor}} = Log.parse_anchor(nil)
    assert {:error, %{reason: :malformed_anchor}} = Log.verify_with_anchor(dir, valid, :bogus)
    assert {:ok, %{seq: 1, hash: ^hash}} = Log.parse_anchor(valid)
  end

  describe "fleet owner consistency (B4 opening, 2026-12-26)" do
    test "both owner names unset passes", %{prod: prod} do
      assert BootGate.ensure!(
               prod
               |> Keyword.put(:fleet_env, %{})
               |> Keyword.put(:owner_surfaces, [])
             ) == :ok
    end

    test "both owner names set to the same value passes", %{prod: prod} do
      env = %{"SDLC_FLEET_OWNER" => "real-owner", "VAOS_FLEET_OWNER" => "real-owner"}

      assert BootGate.ensure!(
               prod
               |> Keyword.put(:fleet_env, env)
               |> Keyword.put(:owner_surfaces, sdlc_intake: "real-owner")
             ) == :ok
    end

    test "the two owner names set to different values refuses boot", %{prod: prod} do
      env = %{"SDLC_FLEET_OWNER" => "owner-one", "VAOS_FLEET_OWNER" => "owner-two"}

      assert_raise RuntimeError, ~r/fleet owner diverges/, fn ->
        BootGate.ensure!(
          prod
          |> Keyword.put(:fleet_env, env)
          |> Keyword.put(:owner_surfaces, [])
        )
      end
    end

    test "an empty second name is unset, not a divergence", %{prod: prod} do
      env = %{"SDLC_FLEET_OWNER" => "real-owner", "VAOS_FLEET_OWNER" => ""}

      assert BootGate.ensure!(
               prod
               |> Keyword.put(:fleet_env, env)
               |> Keyword.put(:owner_surfaces, [])
             ) == :ok
    end

    test "resolved surfaces in agreement pass, absent surfaces bind nothing", %{
      prod: prod
    } do
      surfaces = [sdlc_intake: "real-owner", doorbell_feed: nil, goldrush_caller: "real-owner"]

      assert BootGate.ensure!(
               prod
               |> Keyword.put(:fleet_env, %{})
               |> Keyword.put(:owner_surfaces, surfaces)
             ) == :ok
    end

    test "resolved surfaces diverging refuses boot and names the surfaces", %{prod: prod} do
      surfaces = [sdlc_intake: "owner-one", doorbell_feed: "owner-two"]

      error =
        assert_raise RuntimeError, ~r/fleet owner diverges/, fn ->
          BootGate.ensure!(
            prod
            |> Keyword.put(:fleet_env, %{})
            |> Keyword.put(:owner_surfaces, surfaces)
          )
        end

      assert error.message =~ "sdlc_intake"
      assert error.message =~ "doorbell_feed"
      refute error.message =~ "owner-one"
      refute error.message =~ "owner-two"
    end

    test "a malformed resolved owner refuses boot", %{prod: prod} do
      for bad <- ["", "owner/with-slash", :not_a_binary] do
        assert_raise RuntimeError, ~r/not a valid owner/, fn ->
          BootGate.ensure!(
            prod
            |> Keyword.put(:fleet_env, %{})
            |> Keyword.put(:owner_surfaces, goldrush_caller: bad)
          )
        end
      end
    end

    test "the check is prod-only: dev boots with divergent owners", %{prod: prod} do
      env = %{"SDLC_FLEET_OWNER" => "owner-one", "VAOS_FLEET_OWNER" => "owner-two"}

      assert BootGate.ensure!(
               prod
               |> Keyword.put(:environment, :dev)
               |> Keyword.put(:fleet_env, env)
               |> Keyword.put(:owner_surfaces, sdlc_intake: "owner-one", doorbell_feed: "owner-two")
             ) == :ok
    end

    test "names agreeing with each other but not with the surfaces refuses (one identity set)",
         %{prod: prod} do
      env = %{"SDLC_FLEET_OWNER" => "owner-one", "VAOS_FLEET_OWNER" => "owner-one"}

      surfaces = [
        sdlc_intake: "owner-two",
        doorbell_feed: "owner-two",
        goldrush_caller: "owner-two"
      ]

      assert_raise RuntimeError, ~r/fleet owner diverges/, fn ->
        BootGate.ensure!(
          prod
          |> Keyword.put(:fleet_env, env)
          |> Keyword.put(:owner_surfaces, surfaces)
        )
      end
    end

    test "the production path reads the real application config (no :owner_surfaces opt)",
         %{prod: prod} do
      intake = Cybernetic.Workloads.SDLC.Intake
      keys = [intake, :doorbell, :goldrush_caller]
      prior = for key <- keys, do: {key, Application.get_env(:cybernetic, key)}

      prod = Keyword.put(prod, :fleet_env, %{"SDLC_FLEET_OWNER" => "owner-one"})

      try do
        # The env name says owner-one; the real config
        # surfaces resolve owner-two — the unified set
        # must refuse.
        Application.put_env(:cybernetic, intake, owner: "owner-two")
        Application.put_env(:cybernetic, :doorbell, fleet_owner: "owner-two")
        Application.put_env(:cybernetic, :goldrush_caller, fleet_owner: "owner-two")

        assert_raise RuntimeError, ~r/fleet owner diverges/, fn ->
          BootGate.ensure!(prod)
        end

        Application.put_env(:cybernetic, intake, owner: "owner-one")
        Application.put_env(:cybernetic, :doorbell, fleet_owner: "owner-one")
        Application.put_env(:cybernetic, :goldrush_caller, fleet_owner: "owner-one")

        assert BootGate.ensure!(prod) == :ok
      after
        for {key, value} <- prior do
          if value == nil,
            do: Application.delete_env(:cybernetic, key),
            else: Application.put_env(:cybernetic, key, value)
        end
      end
    end
  end
end
