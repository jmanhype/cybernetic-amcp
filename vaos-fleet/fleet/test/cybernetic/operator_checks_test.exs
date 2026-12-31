defmodule Cybernetic.OperatorChecksTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Cybernetic.Audit.Log
  alias Cybernetic.OperatorChecks

  @pid 4242

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "oc-#{suffix}")
    audit = Path.join(root, "audit")
    digest = Path.join(root, "digest")
    control = Path.join(root, "control")
    proc = Path.join(root, "proc")
    Enum.each([audit, digest, control], &File.mkdir_p!/1)
    File.chmod!(control, 0o700)
    File.write!(Path.join(digest, "digest.md"), "clean\n")
    log = Path.join(root, "daemon.log")
    File.write!(log, "booted\n")

    secret = :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
    secret_file = Path.join(control, "control.secret")
    File.write!(secret_file, secret <> "\n")
    File.chmod!(secret_file, 0o600)

    socket_path = Path.join(control, "fleet.sock")

    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        active: false,
        ifaddr: {:local, String.to_charlist(socket_path)}
      ])

    File.chmod!(socket_path, 0o600)
    write_chain(audit)
    write_proc(proc, listeners: [{5432, "111"}], daemon_inodes: ["222"], epmd: false)

    on_exit(fn ->
      :gen_tcp.close(listen)
      File.rm_rf(root)
    end)

    opts = [
      socket_path: socket_path,
      secret_file: secret_file,
      audit_dir: audit,
      digest_dir: digest,
      logs: [log],
      proc_root: proc,
      status_fun: fn -> {:ok, good_status()} end
    ]

    {:ok,
     root: root,
     audit: audit,
     digest: digest,
     control: control,
     proc: proc,
     log: log,
     secret: secret,
     secret_file: secret_file,
     socket_path: socket_path,
     opts: opts}
  end

  defp good_status do
    %{
      "ok" => true,
      "pid" => @pid,
      "distribution_alive" => false,
      "repo_running" => true,
      "stopped" => false,
      "admission_enabled" => false,
      "trust_loop_enabled" => false,
      "github_mcp_enabled" => false,
      "amqp_enabled" => false,
      "fleet" => %{"state" => "running", "nodes" => [], "interval_ms" => 3_600_000},
      "intake" => %{
        "owner" => "acme-ops",
        "producing_repos" => [],
        "accept_modes" => [
          %{"repo" => "acme-ops/widgets", "kind" => "triage", "mode" => "observe"}
        ]
      },
      "audit_chain" => %{"ok" => true}
    }
  end

  defp write_chain(dir) do
    ts = DateTime.utc_now() |> DateTime.to_iso8601()
    payload = %{"instruction_ref" => "drill-1"}

    entry = %{
      "seq" => 1,
      "ts" => ts,
      "type" => "fleet_global_stop",
      "payload" => payload,
      "prev_hash" => "GENESIS",
      "hash" => Log.entry_hash(1, ts, "fleet_global_stop", payload, "GENESIS")
    }

    File.write!(
      Path.join(dir, Log.file_name(Date.utc_today())),
      Jason.encode!(entry) <> "\n"
    )

    Log.write_head_checkpoint!(dir, 1, entry["hash"])
  end

  # Fake /proc: net/tcp listening rows, the daemon's fd socket
  # symlinks, optionally an epmd comm.
  defp write_proc(proc, listeners: listeners, daemon_inodes: inodes, epmd: epmd?) do
    File.rm_rf(proc)
    File.mkdir_p!(Path.join(proc, "net"))
    File.mkdir_p!(Path.join([proc, "#{@pid}", "fd"]))

    rows =
      listeners
      |> Enum.with_index()
      |> Enum.map_join("", fn {{port, inode}, i} ->
        port_hex = port |> Integer.to_string(16) |> String.pad_leading(4, "0")

        "  #{i}: 0100007F:#{port_hex} 00000000:0000 0A 00000000:00000000 " <>
          "00:00000000 00000000 1000 0 #{inode} 1 0000000000000000 100 0 0 10 0\n"
      end)

    File.write!(Path.join(proc, "net/tcp"), "  sl  local_address rem_address   st\n" <> rows)
    File.write!(Path.join([proc, "#{@pid}", "comm"]), "beam.smp\n")

    inodes
    |> Enum.with_index()
    |> Enum.each(fn {inode, i} ->
      File.ln_s!("socket:[#{inode}]", Path.join([proc, "#{@pid}", "fd", "#{10 + i}"]))
    end)

    if epmd? do
      File.mkdir_p!(Path.join(proc, "999"))
      File.write!(Path.join([proc, "999", "comm"]), "epmd\n")
    end
  end

  defp result(checks, name) do
    {^name, result, detail} = Enum.find(checks, fn {n, _r, _d} -> n == name end)
    {result, detail}
  end

  test "all checks pass on a clean observe instance", ctx do
    checks = OperatorChecks.verify(ctx.opts)
    assert length(checks) == 8
    assert Enum.all?(checks, fn {_n, r, _d} -> r == :pass end), inspect(checks)
    assert {:pass, detail} = result(checks, "audit_chain")
    assert detail =~ "entries=1"
    output = capture_io(fn -> assert OperatorChecks.report(checks) == :ok end)
    assert output =~ "VERIFY: PASS"
    refute output =~ ctx.secret
  end

  test "corrupt chain fails verify and verify-chain, raw line never echoed", ctx do
    path = Path.join(ctx.audit, Log.file_name(Date.utc_today()))
    File.write!(path, String.replace(File.read!(path), "drill-1", "tampered"))

    assert {:fail, detail} = result(OperatorChecks.verify(ctx.opts), "audit_chain")
    assert detail =~ "hash_mismatch"
    assert [{"audit_chain", :fail, _}] = OperatorChecks.verify_chain(ctx.opts)

    File.write!(path, "not json #{ctx.secret}\n")
    assert [{"audit_chain", :fail, detail}] = OperatorChecks.verify_chain(ctx.opts)
    refute detail =~ ctx.secret
  end

  test "enabled, producing, or auto status fails default-off", ctx do
    for mutate <- [
          &Map.put(&1, "admission_enabled", true),
          &Map.put(&1, "distribution_alive", true),
          &put_in(&1, ["intake", "producing_repos"], ["acme-ops/widgets"]),
          &put_in(&1, ["intake", "accept_modes"], [
            %{"repo" => "acme-ops/widgets", "kind" => "coder", "mode" => "auto"}
          ])
        ] do
      opts = Keyword.put(ctx.opts, :status_fun, fn -> {:ok, mutate.(good_status())} end)
      assert {:fail, _} = result(OperatorChecks.verify(opts), "default_off_observe")
    end
  end

  test "daemon TCP listener and epmd are attributed and fail", ctx do
    write_proc(ctx.proc, listeners: [{4369, "222"}], daemon_inodes: ["222"], epmd: true)
    checks = OperatorChecks.verify(ctx.opts)
    assert {:fail, tcp} = result(checks, "tcp_listeners")
    assert tcp =~ "4369"
    assert {:fail, _} = result(checks, "epmd")
  end

  test "socket, parent, and secret modes enforced", ctx do
    File.chmod!(ctx.socket_path, 0o644)
    assert {:fail, _} = result(OperatorChecks.verify(ctx.opts), "control_socket_mode")
    File.chmod!(ctx.socket_path, 0o600)
    File.chmod!(ctx.control, 0o777)
    assert {:fail, _} = result(OperatorChecks.verify(ctx.opts), "control_socket_mode")
    File.chmod!(ctx.control, 0o700)
    File.chmod!(ctx.secret_file, 0o644)
    checks = OperatorChecks.verify(ctx.opts)
    assert {:fail, detail} = result(checks, "control_secret_mode")
    refute detail =~ ctx.secret
  end

  test "secret in a log fails by file name only; no --log fails plainly", ctx do
    File.write!(ctx.log, "leak #{ctx.secret}\n")
    assert {:fail, detail} = result(OperatorChecks.verify(ctx.opts), "secret_absence")
    assert detail =~ ctx.log
    refute detail =~ ctx.secret

    opts = Keyword.put(ctx.opts, :logs, [])
    assert {:fail, detail} = result(OperatorChecks.verify(opts), "secret_absence")
    assert detail =~ "--log"
  end

  test "relative --log resolves in the invocation directory, not the process cwd", ctx do
    # The wrapper cds into the release bin directory before eval;
    # the operator's relative path must still mean their directory.
    opts = Keyword.put(ctx.opts, :invocation_cwd, ctx.root)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["verify", "--log", "daemon.log"], opts) == :ok
      end)

    assert output =~ "VERIFY: PASS"

    # A relative path that exists only under a different
    # invocation directory fails plainly, never silently passes.
    opts =
      opts
      |> Keyword.put(:invocation_cwd, ctx.audit)
      |> Keyword.put(:exit_fun, fn code -> {:exit, code} end)

    capture_io(fn ->
      assert Cybernetic.Release.control(["verify", "--log", "daemon.log"], opts) ==
               {:exit, 1}
    end)
  end

  test "release verify/verify-chain exit codes and dead socket are plain", ctx do
    exit_fun = fn code -> {:exit, code} end
    opts = Keyword.put(ctx.opts, :exit_fun, exit_fun)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["verify", "--log", ctx.log], opts) == :ok
        assert Cybernetic.Release.control(["verify-chain"], opts) == :ok
      end)

    assert output =~ "VERIFY: PASS"

    File.write!(Path.join(ctx.audit, Log.file_name(Date.utc_today())), "broken\n")

    capture_io(fn ->
      assert Cybernetic.Release.control(["verify-chain"], opts) == {:exit, 1}
    end)

    dead = Path.join(ctx.control, "dead.sock")

    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["status"],
                 socket_path: dead,
                 secret_file: ctx.secret_file,
                 exit_fun: exit_fun
               ) == {:exit, 1}
      end)

    assert stderr =~ "not answering"
    refute stderr =~ "stacktrace"
    refute stderr =~ "RuntimeError"
  end

  test "anchor CLI: one copyable line, prefix/exact verify, junk refuses", ctx do
    opts = Keyword.put(ctx.opts, :exit_fun, fn code -> {:exit, code} end)
    output = capture_io(fn -> assert Cybernetic.Release.control(["anchor"], opts) == :ok end)
    anchor = String.trim(output)
    assert output == anchor <> "\n"
    assert {:ok, %{seq: 1}} = Log.parse_anchor(anchor)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["verify-chain", "--anchor", anchor], opts) == :ok

        assert Cybernetic.Release.control(
                 ["verify-chain", "--anchor", anchor, "--exact"],
                 opts
               ) == :ok
      end)

    assert output =~ "anchor=current anchor_seq=1"
    refute output =~ ctx.secret

    # Malformed anchor is a failed check (1), never echoed; extra
    # or misplaced arguments are usage errors (2).
    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["verify-chain", "--anchor", "junk-zz"], opts) ==
                 {:exit, 1}
      end)

    assert output =~ "malformed_anchor"
    refute output =~ "junk-zz"

    for argv <- [
          ["verify-chain", "--exact"],
          ["verify-chain", "--anchor", anchor, "extra"],
          ["verify-chain", "--anchor"],
          ["anchor", "extra"]
        ] do
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(argv, opts) == {:exit, 2}
      end)
    end
  end

  test "adopt-continuity-snapshot: daemon-down upgrade only, never a bypass", ctx do
    alias Cybernetic.Intelligence.CRDT.BeliefSet
    alias Cybernetic.VSM.Node.Continuity

    opts = Keyword.put(ctx.opts, :exit_fun, fn code -> {:exit, code} end)
    down = Keyword.put(opts, :socket_path, Path.join(ctx.root, "down.sock"))

    # A writer that cannot anchor writes nothing.
    assert Process.whereis(Log) == nil
    start_supervised!({BeliefSet, node_id: "adopt-cli", name: :adopt_cli_store})
    :ok = BeliefSet.add("x/one", 1, server: :adopt_cli_store)

    assert {:error, :audit_log_unavailable} =
             Continuity.write_snapshot(ctx.audit, server: :adopt_cli_store)

    refute File.exists?(Continuity.snapshot_path(ctx.audit))

    # The pre-anchoring file, format 1.
    binary =
      :erlang.term_to_binary(%{
        format: 1,
        written_at: DateTime.utc_now(),
        entries: [
          %{id: "old/a", value: 1, confidence: 0.9},
          %{id: "old/b", value: 2, confidence: 0.75}
        ]
      })

    File.write!(Continuity.snapshot_path(ctx.audit), binary)

    # The control socket answers: refused, nothing written.
    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], opts) == {:exit, 1}
      end)

    assert stderr =~ "daemon_running"
    assert length(Log.entries_in_dir(ctx.audit)) == 1

    # Daemon down: chain verified, shape validated, one
    # adopted anchor appended by the ordinary log code.
    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], down) == :ok
      end)

    assert output =~ "format=1 entries=2 audit_seq=2"
    assert [_stop, anchor] = Log.entries_in_dir(ctx.audit)
    assert anchor["type"] == "belief_state_snapshot"
    assert anchor["payload"]["origin"] == "adopted"

    assert anchor["payload"]["sha256"] ==
             :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower)

    assert {:ok, _info} = Log.verify_with_checkpoint(ctx.audit)
    assert Process.whereis(Log) == nil

    # Never a way past a mismatch: any anchor already in the
    # chain refuses, whatever the file now holds.
    File.write!(Continuity.snapshot_path(ctx.audit), "swapped")

    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], down) == {:exit, 1}
      end)

    assert stderr =~ "snapshot_anchor_present"
    assert length(Log.entries_in_dir(ctx.audit)) == 2

    # Fresh directory: nothing to adopt, then a corrupt file
    # is not adoptable. Extra arguments are a usage error.
    fresh = Path.join(ctx.root, "fresh-audit")
    File.mkdir_p!(fresh)
    fresh_opts = Keyword.put(down, :audit_dir, fresh)

    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], fresh_opts) ==
                 {:exit, 1}
      end)

    assert stderr =~ "nothing_to_adopt"
    File.write!(Continuity.snapshot_path(fresh), "not a snapshot")

    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], fresh_opts) ==
                 {:exit, 1}
      end)

    assert stderr =~ "corrupt_snapshot"

    capture_io(:stderr, fn ->
      assert Cybernetic.Release.control(["adopt-continuity-snapshot", "extra"], down) ==
               {:exit, 2}
    end)
  end
end
