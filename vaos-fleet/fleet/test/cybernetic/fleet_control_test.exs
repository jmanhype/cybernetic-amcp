defmodule Cybernetic.FleetControlTest do
  @moduledoc """
  Authenticated Unix-socket control: HMAC, timestamp window,
  replay cache, stop/lift through the daemon's own audit
  log, whitelisted status, and secret absence everywhere.
  Secrets here are generated per test and never printed.
  """
  use ExUnit.Case, async: false

  import Bitwise
  import ExUnit.CaptureIO

  alias Cybernetic.Audit.Log
  alias Cybernetic.FleetControl
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.Workloads.SDLC.{Admission, Intake}

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "fc-#{suffix}")
    audit = Path.join(root, "audit")
    control = Path.join(root, "control")
    File.mkdir_p!(control)
    File.chmod!(control, 0o700)

    secret = :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
    secret_file = Path.join(control, "control.secret")
    File.write!(secret_file, secret <> "\n")
    File.chmod!(secret_file, 0o600)
    socket_path = Path.join(control, "fleet.sock")

    start_supervised!({Log, dir: audit, name: Log})
    start_supervised!({Fleet, nodes: [], interval_ms: :manual})
    on_exit(fn -> File.rm_rf(root) end)

    {:ok,
     root: root, audit: audit, secret: secret, secret_file: secret_file, socket_path: socket_path}
  end

  defp start_control(ctx, opts \\ []) do
    start_supervised!(
      {FleetControl,
       Keyword.merge([socket_path: ctx.socket_path, secret_file: ctx.secret_file], opts)}
    )
  end

  defp client(ctx, action, opts \\ []) do
    FleetControl.request(
      action,
      Keyword.merge([socket_path: ctx.socket_path, secret_file: ctx.secret_file], opts)
    )
  end

  defp raw(ctx, line) do
    {:ok, socket} =
      :gen_tcp.connect({:local, String.to_charlist(ctx.socket_path)}, 0, [
        :binary,
        packet: :line,
        packet_size: 1_048_576,
        active: false
      ])

    :ok = :gen_tcp.send(socket, line <> "\n")
    {:ok, reply} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)
    Jason.decode!(reply)
  end

  defp signed(ctx, attrs, secret \\ nil) do
    FleetControl.build_request(secret || ctx.secret, attrs) |> Jason.encode!()
  end

  test "authorized status replaces the RPC verification, whitelisted", ctx do
    start_control(ctx)
    assert (File.stat!(ctx.socket_path).mode &&& 0o777) == 0o600

    assert {:ok, status} = client(ctx, "status")
    assert status["ok"] == true
    assert is_integer(status["pid"])
    assert is_boolean(status["distribution_alive"])
    assert status["fleet"]["state"] == "running"
    assert status["fleet"]["nodes"] == []
    assert status["fleet"]["interval_ms"] == "manual"
    assert status["stopped"] == false
    assert status["admission_enabled"] == false
    assert status["trust_loop_enabled"] == false
    assert status["github_mcp_enabled"] == false
    assert status["amqp_enabled"] == false
    assert status["intake"]["owner"] == "example-owner"
    assert status["intake"]["producing_repos"] == []
    assert status["audit_chain"]["ok"] == true
    refute Jason.encode!(status) =~ ctx.secret
  end

  test "stop and lift land synchronously in the audit log and block passes", ctx do
    start_control(ctx)

    assert {:ok, stop} =
             client(ctx, "stop", instruction_ref: "drill-1", reason: "mid-window drill")

    assert stop["stopped"] == true
    assert stop["children"] == []
    assert stop["children_halted"] == true
    assert stop["in_flight_pass_cancelled"] == false
    assert is_integer(stop["audit_seq"])
    assert Intake.stopped?()
    assert Admission.stopped?(%{stop_fun: &Intake.stopped?/0})

    assert {:ok, pass} = client(ctx, "run_once")
    assert pass["global_stop"] == true
    assert pass["cycles"] == %{}

    assert [%{"payload" => payload}] =
             Log.entries_between() |> Enum.filter(&(&1["type"] == "fleet_global_stop"))

    assert payload["instruction_ref"] == "drill-1"
    assert payload["scope"] == "fleet"
    assert payload["reason"] == "mid-window drill"
    assert payload["source"] == "unix_socket"
    assert payload["method"] == "hmac_sha256"
    assert payload["actor"] == "local_operator"

    assert {:ok, %{"stopped" => false, "children" => [], "children_live" => true}} =
             client(ctx, "lift", instruction_ref: "drill-1")
    refute Intake.stopped?()

    assert [%{"payload" => %{"scope" => "fleet"}}] =
             Log.entries_between()
             |> Enum.filter(&(&1["type"] == "fleet_global_stop_lifted"))

    # The secret is in no record: audit bytes or digest bytes.
    audit_bytes =
      ctx.audit
      |> File.ls!()
      |> Enum.map_join("", &File.read!(Path.join(ctx.audit, &1)))

    refute audit_bytes =~ ctx.secret

    assert {:ok, digest} =
             Cybernetic.FleetDigest.generate(
               audit_dir: ctx.audit,
               digest_dir: Path.join(ctx.root, "digest")
             )

    refute File.read!(digest.markdown) =~ ctx.secret
    refute File.read!(digest.json) =~ ctx.secret
    assert {:ok, _info} = Log.verify_chain()
  end

  test "wrong secret, tampering, replay, stale, and malformed are refused", ctx do
    start_control(ctx)
    other = :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)

    assert %{"ok" => false, "error" => "unauthorized"} =
             raw(ctx, signed(ctx, %{"action" => "status"}, other))

    tampered =
      ctx.secret
      |> FleetControl.build_request(%{"action" => "stop", "instruction_ref" => "a"})
      |> Map.put("instruction_ref", "b")
      |> Jason.encode!()

    assert %{"error" => "unauthorized"} = raw(ctx, tampered)
    refute Intake.stopped?()

    line = signed(ctx, %{"action" => "status"})
    assert %{"ok" => true} = raw(ctx, line)
    assert %{"error" => "replay"} = raw(ctx, line)

    stale = signed(ctx, %{"action" => "status", "ts" => System.os_time(:second) - 3_600})
    assert %{"error" => "stale_timestamp"} = raw(ctx, stale)

    assert %{"error" => "malformed"} = raw(ctx, "not json")
    assert %{"error" => "malformed"} = raw(ctx, String.duplicate("a", 9_000))

    extra =
      ctx.secret
      |> FleetControl.build_request(%{"action" => "status"})
      |> Map.put("extra", true)
      |> Jason.encode!()

    assert %{"error" => "malformed"} = raw(ctx, extra)

    control_char =
      signed(ctx, %{"action" => "stop", "instruction_ref" => "x", "reason" => "a\nb"})

    assert %{"error" => "malformed"} = raw(ctx, control_char)

    long_ref = signed(ctx, %{"action" => "stop", "instruction_ref" => String.duplicate("r", 129)})
    assert %{"error" => "malformed"} = raw(ctx, long_ref)
    refute Intake.stopped?()
  end

  test "a long run_once blocks neither the accept loop nor a stop", ctx do
    test_pid = self()

    run_once = fn ->
      send(test_pid, {:pass_started, self()})

      # No timed fallback: the test releases explicitly, in an
      # after block, so a loaded host cannot outlive the latch.
      receive do
        :release -> :ok
      end

      %{spawned: [], already_live: [], spawn_errors: %{}, cycles: %{}, interventions: 0}
    end

    start_control(ctx, run_once_fun: run_once)
    task = Task.async(fn -> client(ctx, "run_once") end)
    assert_receive {:pass_started, pass_pid}, 5_000

    try do
      assert {:ok, %{"stopped" => true}} = client(ctx, "stop", instruction_ref: "during-pass")
    after
      send(pass_pid, :release)
    end

    assert {:ok, %{"ok" => true, "action" => "run_once"}} = Task.await(task, 5_000)
    assert Intake.stopped?()
  end

  test "shutdown replies first, then runs the shutdown fun", ctx do
    test_pid = self()
    start_control(ctx, shutdown_fun: fn -> send(test_pid, :shutdown_called) end)
    assert {:ok, %{"ok" => true, "action" => "shutdown"}} = client(ctx, "shutdown")
    assert_receive :shutdown_called, 5_000
  end

  test "release client prints JSON and refuses plainly, secret-free", ctx do
    start_control(ctx)
    opts = [socket_path: ctx.socket_path, secret_file: ctx.secret_file]

    output = capture_io(fn -> assert Cybernetic.Release.control(["status"], opts) == :ok end)
    assert Jason.decode!(output)["ok"] == true

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["stop", "ref-2", "because", "drill"], opts) == :ok
      end)

    assert Jason.decode!(output)["stopped"] == true

    wrong_file = Path.join(ctx.root, "wrong.secret")
    File.write!(wrong_file, :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower))
    File.chmod!(wrong_file, 0o600)

    # Plain error line + non-zero exit, no stack trace.
    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["status"],
                 socket_path: ctx.socket_path,
                 secret_file: wrong_file,
                 exit_fun: fn code -> {:exit, code} end
               ) == {:exit, 1}
      end)

    assert stderr =~ "unauthorized"
    refute stderr =~ ctx.secret
    refute stderr =~ "RuntimeError"

    capture_io(:stderr, fn ->
      assert Cybernetic.Release.control(
               ["bogus"],
               Keyword.put(opts, :exit_fun, fn code -> {:exit, code} end)
             ) == {:exit, 2}
    end)
  end

  test "secret file validation: missing, short, permissions, relative, link", ctx do
    assert {:error, message} = FleetControl.read_secret(Path.join(ctx.root, "absent"))
    assert message =~ "VAOS_FLEET_CONTROL_SECRET_FILE"
    assert {:error, _} = FleetControl.read_secret("relative.secret")
    assert {:error, _} = FleetControl.read_secret(nil)

    short = Path.join(ctx.root, "short.secret")
    File.write!(short, "tiny\n")
    File.chmod!(short, 0o600)
    assert {:error, message} = FleetControl.read_secret(short)
    assert message =~ "at least 32"
    refute message =~ "tiny"

    open = Path.join(ctx.root, "open.secret")
    File.write!(open, ctx.secret)
    File.chmod!(open, 0o644)
    assert {:error, message} = FleetControl.read_secret(open)
    assert message =~ "chmod 600"
    refute message =~ ctx.secret

    link = Path.join(ctx.root, "link.secret")
    File.ln_s!(ctx.secret_file, link)
    assert {:error, _} = FleetControl.read_secret(link)

    assert {:error, _} = FleetControl.validate_config("relative.sock", ctx.secret_file)

    assert {:error, _} =
             FleetControl.validate_config("/" <> String.duplicate("x", 120), ctx.secret_file)
  end

  test "a regular file or live socket at the path is never removed", ctx do
    # init {:stop, message} is a linked exit outside a supervisor.
    Process.flag(:trap_exit, true)
    File.write!(ctx.socket_path, "operator file")

    assert {:error, message} =
             FleetControl.start_link(
               name: :fleet_control_regular_test,
               socket_path: ctx.socket_path,
               secret_file: ctx.secret_file
             )

    assert message =~ "not a socket"
    assert File.read!(ctx.socket_path) == "operator file"
    File.rm!(ctx.socket_path)

    start_control(ctx)

    assert {:error, message} =
             FleetControl.start_link(
               name: :fleet_control_live_test,
               socket_path: ctx.socket_path,
               secret_file: ctx.secret_file
             )

    assert message =~ "already held"
    assert {:ok, %{"ok" => true}} = client(ctx, "status")
  end

  test "a stale socket file is cleared and rebound", ctx do
    {:ok, dead} =
      :gen_tcp.listen(0, [:binary, ifaddr: {:local, String.to_charlist(ctx.socket_path)}])

    :gen_tcp.close(dead)
    assert File.exists?(ctx.socket_path)
    start_control(ctx)
    assert {:ok, %{"ok" => true}} = client(ctx, "status")
  end

  test "a clean supervised shutdown removes the bound socket file", ctx do
    start_control(ctx)
    assert {:ok, %{"ok" => true}} = client(ctx, "status")
    assert File.exists?(ctx.socket_path)
    # Supervisor shutdown, the application-stop mechanism:
    # without exit trapping terminate/2 never runs here.
    assert :ok = stop_supervised!(FleetControl)
    refute File.exists?(ctx.socket_path)
  end

  test "shutdown never deletes a replacement socket at the path", ctx do
    start_control(ctx)
    # Bind the replacement while the original still exists, so
    # the two inodes are distinct, then swap it into place.
    replacement = Path.join(Path.dirname(ctx.socket_path), "replacement.sock")

    {:ok, other} =
      :gen_tcp.listen(0, [:binary, ifaddr: {:local, String.to_charlist(replacement)}])

    File.rm!(ctx.socket_path)
    File.rename!(replacement, ctx.socket_path)
    assert :ok = stop_supervised!(FleetControl)
    assert File.exists?(ctx.socket_path)
    :gen_tcp.close(other)
  end

  test "missing secret file fails the client plainly", ctx do
    assert {:error, message} =
             FleetControl.request("status",
               socket_path: ctx.socket_path,
               secret_file: Path.join(ctx.root, "absent")
             )

    assert message =~ "VAOS_FLEET_CONTROL_SECRET_FILE"
  end

  test "raise_ceiling carries a signed amount and ref; amount smuggling is malformed", ctx do
    parent = self()

    start_control(ctx,
      raise_ceiling_fun: fn delta, ref ->
        send(parent, {:raise, delta, ref})

        {:ok,
         %{
           budget_id: "sdlc/alpha:2026-12-14",
           day: "2026-12-14",
           token_ceiling: 14_000_000,
           tokens_spent: 12_000_000,
           tokens_remaining: 2_000_000,
           coder_tasks_spent: 6,
           coder_task_cap: 10
         }}
      end
    )

    assert {:ok, raised} =
             client(ctx, "raise_ceiling", amount: 2_000_000, instruction_ref: "jay-tap-1")

    assert raised["ok"] == true
    assert raised["delta"] == 2_000_000
    assert raised["token_ceiling"] == 14_000_000
    assert raised["tokens_remaining"] == 2_000_000
    assert_received {:raise, 2_000_000, "jay-tap-1"}

    # No ref, no raise.
    assert {:error, _} = client(ctx, "raise_ceiling", amount: 2_000_000)

    # Amount on any other action is malformed, even signed.
    smuggled =
      signed(ctx, %{"action" => "status", "amount" => 2_000_000})

    assert %{"ok" => false, "error" => "malformed"} = raw(ctx, smuggled)

    # Tampered amount breaks the HMAC.
    tampered =
      ctx
      |> signed(%{
        "action" => "raise_ceiling",
        "amount" => 2_000_000,
        "instruction_ref" => "jay-tap-2"
      })
      |> Jason.decode!()
      |> Map.put("amount", 99_000_000)
      |> Jason.encode!()

    assert %{"ok" => false, "error" => "unauthorized"} = raw(ctx, tampered)
    refute_received {:raise, _, "jay-tap-2"}
  end

  test "check_budget carries signed tokens-to-check, no ref; smuggling malformed", ctx do
    parent = self()

    start_control(ctx,
      check_budget_fun: fn tokens ->
        send(parent, {:check_budget, tokens})

        {:ok,
         %{
           budget_id: "sdlc/alpha:2026-12-15",
           day: "2026-12-15",
           tokens_checked: tokens,
           sufficient: true,
           auto_raised_delta: 10_000_000,
           auto_ceiling_max_tokens: 100_000_000,
           token_ceiling: 20_000_000,
           tokens_spent: 0,
           tokens_reserved: 0,
           tokens_remaining: 20_000_000,
           coder_tasks_spent: 0,
           coder_tasks_remaining: 10,
           coder_task_cap: 10
         }}
      end
    )

    assert {:ok, checked} = client(ctx, "check_budget", amount: 12_000_000)
    assert checked["ok"] == true
    assert checked["action"] == "check_budget"
    assert checked["auto_raised_delta"] == 10_000_000
    assert checked["sufficient"] == true
    assert_received {:check_budget, 12_000_000}

    # Caller ref/reason is malformed: standing envelope authorizes, not caller.
    assert {:error, _} =
             client(ctx, "check_budget", amount: 2_000_000, instruction_ref: "jay-tap")

    # Zero/oversized amount malformed even signed.
    for amount <- [0, 100_000_001] do
      bad = signed(ctx, %{"action" => "check_budget", "amount" => amount})
      assert %{"ok" => false, "error" => "malformed"} = raw(ctx, bad)
    end

    # Tampered amount breaks HMAC.
    tampered =
      ctx
      |> signed(%{"action" => "check_budget", "amount" => 2_000_000})
      |> Jason.decode!()
      |> Map.put("amount", 99_000_000)
      |> Jason.encode!()

    assert %{"ok" => false, "error" => "unauthorized"} = raw(ctx, tampered)
    refute_received {:check_budget, 99_000_000}
  end

  defp wire_record(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "ruling-fixture-1",
        "ruling_date" => "2026-12-15",
        "ruling_voice" => "jay",
        "ruling_text_sha256" => String.duplicate("2", 64),
        "envelope_id" => "UNI-s6uv",
        "envelope_full_coverage_hash" => "sha256:" <> String.duplicate("1", 64),
        "envelope_signature_alg" => "hmac-sha256",
        "envelope_signature_sha256" => String.duplicate("4", 64),
        "envelope_signer" => "Jay Guthrie",
        "envelope_signed_at" => "2026-12-15T20:10:50Z",
        "bounded_phase_ref" => "UNI-s6uv/bounded-28",
        "autonomy_epics_blocked_until" => "transition_gate_passed",
        "constitution_clauses" => ~w(kill audited_budget audit_evidence sandbox_isolation
             secret_hygiene fail_closed rollback),
        "recorded_by" => "host under Jay authorization",
        "recorded_at" => "2026-12-15T20:10:50Z"
      },
      overrides
    )
  end

  test "audit_append lands ruling in daemon chain once; duplicate refused", ctx do
    start_control(ctx)

    assert {:ok, reply} =
             client(ctx, "audit_append",
               instruction_ref: "ruling-fixture-1",
               record: wire_record()
             )

    assert reply["ok"] == true
    assert reply["action"] == "audit_append"
    assert reply["ruling_id"] == "ruling-fixture-1"
    assert is_integer(reply["audit_seq"])

    entries = Log.entries_between()
    ruling = Enum.find(entries, &(&1["type"] == "jay_ruling_recorded"))
    assert ruling["seq"] == reply["audit_seq"]
    assert ruling["payload"]["id"] == "ruling-fixture-1"
    assert ruling["payload"]["envelope_verification"] == "fleet_control_cli_local"
    assert ruling["payload"]["source"] == "unix_socket"
    assert {:ok, _info} = Log.verify_chain()

    # Same ruling id again: refused, no second entry.
    assert {:ok, dup} =
             client(ctx, "audit_append",
               instruction_ref: "ruling-fixture-1",
               record: wire_record()
             )

    assert dup == %{"ok" => false, "error" => "duplicate_ruling_id"}

    assert Enum.count(Log.entries_between(), &(&1["type"] == "jay_ruling_recorded")) ==
             1
  end

  test "audit_append tamper, smuggled record, and bad record refuse", ctx do
    start_control(ctx)

    # Tampered record breaks the HMAC (record is bound).
    tampered =
      ctx
      |> signed(%{
        "action" => "audit_append",
        "instruction_ref" => "ruling-fixture-1",
        "record" => wire_record()
      })
      |> Jason.decode!()
      |> put_in(["record", "recorded_by"], "mallory")
      |> Jason.encode!()

    assert %{"ok" => false, "error" => "unauthorized"} = raw(ctx, tampered)

    # A record on any other action is malformed, never ignored.
    smuggled =
      signed(ctx, %{"action" => "status", "record" => wire_record()})

    assert %{"ok" => false, "error" => "malformed"} = raw(ctx, smuggled)

    # Invalid schema / id mismatch / missing record: malformed.
    for attrs <- [
          %{
            "action" => "audit_append",
            "instruction_ref" => "ruling-fixture-1",
            "record" => wire_record(%{"ruling_voice" => "agent"})
          },
          %{
            "action" => "audit_append",
            "instruction_ref" => "other-id",
            "record" => wire_record()
          },
          %{"action" => "audit_append", "instruction_ref" => "ruling-fixture-1"}
        ] do
      assert %{"ok" => false, "error" => "malformed"} = raw(ctx, signed(ctx, attrs))
    end

    assert Enum.count(Log.entries_between(), &(&1["type"] == "jay_ruling_recorded")) ==
             0

    # Old-shape requests (no record key) still work byte-for-byte.
    assert {:ok, status} = client(ctx, "status")
    assert status["ok"] == true
  end

  defp policy_receipt do
    body = %{
      "action" => "push",
      "repo" => "cybernetic-amcp",
      "spend_usd" => 0,
      "external_domain" => "",
      "envelope_hash" => "sha256:" <> String.duplicate("9", 64),
      "verdict" => "refused",
      "reasons" => ["denied_action:push"],
      "decided_at" => "2026-12-15T22:00:00Z",
      "policy" => "envelope_policy_b1_slice2"
    }

    hash = Cybernetic.Trust.EnvelopePolicy.receipt_hash(body)

    Map.merge(body, %{
      "decision_id" => "policy-" <> String.slice(hash, 7, 24),
      "receipt_hash" => hash
    })
  end

  test "policy_decision lands refused receipt in daemon chain once; duplicate refused",
       ctx do
    start_control(ctx)
    receipt = policy_receipt()

    assert {:ok, reply} =
             client(ctx, "policy_decision",
               instruction_ref: receipt["decision_id"],
               record: receipt
             )

    assert reply["ok"] == true
    assert reply["verdict"] == "refused"
    assert is_integer(reply["audit_seq"])

    entry =
      Enum.find(Log.entries_between(), &(&1["type"] == "envelope_policy_decision"))

    assert entry["seq"] == reply["audit_seq"]
    assert entry["payload"]["decision_id"] == receipt["decision_id"]
    assert entry["payload"]["reasons"] == ["denied_action:push"]
    assert entry["payload"]["envelope_verification"] == "fleet_control_cli_local"
    assert {:ok, _info} = Log.verify_chain()

    assert {:ok, dup} =
             client(ctx, "policy_decision",
               instruction_ref: receipt["decision_id"],
               record: receipt
             )

    assert dup == %{"ok" => false, "error" => "duplicate_decision_id"}

    # Forged verdict (hash no longer recomputes): malformed.
    forged = Map.put(receipt, "verdict", "approved")

    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "policy_decision",
                 "instruction_ref" => receipt["decision_id"],
                 "record" => forged
               })
             )
  end

  defp merge_record(kind, overrides \\ %{}) do
    Map.merge(
      %{
        "kind" => kind,
        "envelope_hash" => Cybernetic.Trust.MergeException.signed_envelope_hash(),
        "parent_sha" => String.duplicate("a", 40),
        "file_content_sha256" => Cybernetic.Trust.MergeException.content_hash(),
        "path" => Cybernetic.Trust.MergeException.path()
      },
      overrides
    )
  end

  test "merge_exception_record: claim lands once, finalize lands once, nothing re-arms", ctx do
    start_control(ctx)
    hash = Cybernetic.Trust.MergeException.signed_envelope_hash()

    # Finalize before any claim: refused.
    assert {:ok, early} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: merge_record("claim_orphaned")
             )

    assert early == %{"ok" => false, "error" => "merge_exception_transition_refused"}

    assert {:ok, claim} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: merge_record("claimed")
             )

    assert claim["ok"] == true
    assert claim["kind"] == "claimed"
    assert is_integer(claim["audit_seq"])

    # A second claim (the single-flight race loser): refused.
    assert {:ok, dup} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: merge_record("claimed")
             )

    assert dup == %{"ok" => false, "error" => "merge_exception_transition_refused"}

    consumed =
      merge_record("consumed", %{
        "candidate_sha" => String.duplicate("b", 40),
        "merge_commit_sha" => String.duplicate("b", 40)
      })

    assert {:ok, fin} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: consumed
             )

    assert fin["ok"] == true

    # After the terminal record, no transition lands —
    # not a re-claim, not an orphan.
    assert {:ok, rearm} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: merge_record("claimed")
             )

    assert rearm == %{"ok" => false, "error" => "merge_exception_transition_refused"}

    assert {:ok, orphan} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: merge_record("claim_orphaned")
             )

    assert orphan == %{"ok" => false, "error" => "merge_exception_transition_refused"}

    types =
      Log.entries_between()
      |> Enum.map(& &1["type"])
      |> Enum.filter(&String.starts_with?(&1, "merge_exception_"))

    assert types == ["merge_exception_claimed", "merge_exception_consumed"]
    assert {:ok, _info} = Log.verify_chain()
  end

  test "merge_exception_record: the executor's own claim shape lands; finalize is parent-bound",
       ctx do
    alias Cybernetic.Trust.MergeException
    start_control(ctx)
    hash = MergeException.signed_envelope_hash()
    parent = String.duplicate("c", 40)

    # The exact producer path the executor uses:
    # claim_payload/3 (carries claimed_at) through
    # wire_record/2 (drops it). Round-1 finding 1 was
    # this shape being refused by the validator.
    {:ok, payload} = MergeException.claim_payload(hash, parent, 1_766_102_400)
    assert Map.has_key?(payload, "claimed_at")
    record = MergeException.wire_record(payload, "claimed")
    assert MergeException.validate_record(record) == :ok

    assert {:ok, claim} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: record
             )

    assert claim["ok"] == true

    # Finalize naming a DIFFERENT parent than the
    # outstanding claim: refused at the daemon.
    forged =
      merge_record("consumed", %{
        "parent_sha" => String.duplicate("d", 40),
        "candidate_sha" => String.duplicate("b", 40),
        "merge_commit_sha" => String.duplicate("b", 40)
      })

    assert {:ok, mismatch} =
             client(ctx, "merge_exception_record",
               instruction_ref: hash,
               record: forged
             )

    assert mismatch == %{"ok" => false, "error" => "merge_exception_parent_mismatch"}

    # Finalize naming the claim's parent: lands.
    bound =
      merge_record("consumed", %{
        "parent_sha" => parent,
        "candidate_sha" => String.duplicate("b", 40),
        "merge_commit_sha" => String.duplicate("b", 40)
      })

    assert {:ok, fin} =
             client(ctx, "merge_exception_record", instruction_ref: hash, record: bound)

    assert fin["ok"] == true
    assert {:ok, _info} = Log.verify_chain()
  end

  test "merge_exception_record: unpinned record shapes are malformed", ctx do
    start_control(ctx)
    hash = Cybernetic.Trust.MergeException.signed_envelope_hash()

    # Wrong content hash pin.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "merge_exception_record",
                 "instruction_ref" => hash,
                 "record" =>
                   merge_record("claimed", %{
                     "file_content_sha256" => "sha256:" <> String.duplicate("0", 64)
                   })
               })
             )

    # Extra smuggled key.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "merge_exception_record",
                 "instruction_ref" => hash,
                 "record" => Map.put(merge_record("claimed"), "shell", "rm -rf")
               })
             )

    # Ref not the envelope hash.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "merge_exception_record",
                 "instruction_ref" => "something-else",
                 "record" => merge_record("claimed")
               })
             )
  end

  # ---------------------------------------------------------------
  # GoldRush kill control (UNI-asy3 term T5, wiring
  # leg 2026-12-24): the kill/resume operator surface
  # over this socket. The rig mirrors the KillControl
  # suite's: fence table owned by the test, an empty
  # VSM Registry, a real widening ledger on a
  # throwaway state file with a fixture owner token.
  # ---------------------------------------------------------------

  @goldrush_token "fleet-control-test-owner-token"

  defp start_goldrush!(ctx) do
    alias Cybernetic.Goldrush.Widening

    fence = :goldrush_widening_kill
    table_existed = :ets.info(fence) != :undefined
    unless table_existed, do: :ets.new(fence, [:set, :public, :named_table])

    {registry_pid, registry_started_here} =
      case Registry.start_link(keys: :unique, name: Cybernetic.VSM.Registry) do
        {:ok, pid} -> {pid, true}
        {:error, {:already_started, pid}} -> {pid, false}
      end

    state_path = Path.join(ctx.root, "widening_state.json")
    {:ok, ledger_pid} = Widening.start_link(state_path: state_path, owner_token: @goldrush_token)

    on_exit(fn ->
      if Process.alive?(ledger_pid), do: GenServer.stop(ledger_pid)
      if registry_started_here and Process.alive?(registry_pid), do: GenServer.stop(registry_pid)

      if :ets.info(fence) != :undefined do
        :ets.delete(fence, {:kill, "goldrush:origination"})
        :ets.delete(fence, :kill_all)
        unless table_existed, do: :ets.delete(fence)
      end
    end)

    :ok
  end

  test "goldrush kill and resume ride the socket: record first, fence read back, token checked",
       ctx do
    alias Cybernetic.Goldrush.KillControl

    start_goldrush!(ctx)
    start_control(ctx)

    refute KillControl.killed?()

    assert {:ok, reply} = client(ctx, "goldrush_kill", instruction_ref: "asy3-wiring-test")
    assert reply["ok"] == true
    assert reply["action"] == "goldrush_kill"
    assert reply["scope"] == "goldrush:origination"
    assert reply["killed"] == true
    assert is_integer(reply["kill_record_seq"])

    # The control record landed BEFORE the fence
    # moved, carrying the operator's ref; the kill's
    # own record sits after it at the reported seq.
    entries = Log.entries_between()
    control = Enum.find(entries, &(&1["type"] == "goldrush_kill_control"))
    assert control["payload"]["instruction_ref"] == "asy3-wiring-test"
    assert control["payload"]["action"] == "kill"

    killed_entry =
      Enum.find(entries, &(&1["seq"] == reply["kill_record_seq"]))

    assert killed_entry["type"] == "widening_killed"
    assert killed_entry["seq"] > control["seq"]
    assert KillControl.killed?()

    # A wrong token is the ledger's refusal; the
    # fence stands and the reply names nothing else.
    # Both resume calls run under a log capture: the
    # token is never logged either.
    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        assert {:ok, %{"ok" => false, "error" => "unauthenticated"}} =
                 client(ctx, "goldrush_resume",
                   instruction_ref: "asy3-wiring-test",
                   record: %{"owner_token" => "not-the-token"}
                 )

        assert KillControl.killed?()

        assert {:ok, reply} =
                 client(ctx, "goldrush_resume",
                   instruction_ref: "asy3-wiring-test",
                   record: %{"owner_token" => @goldrush_token}
                 )

        assert reply["ok"] == true
        assert reply["killed"] == false
      end)

    refute String.contains?(log, @goldrush_token)
    refute String.contains?(log, "not-the-token")
    refute KillControl.killed?()

    # Re-read the chain AFTER the resumes: the resume
    # control record stands with the ref and BEFORE
    # the resume's own record, and neither token —
    # the real one nor the wrong one — appears
    # anywhere on the chain.
    entries = Log.entries_between()

    # BOTH resume attempts wrote their control record
    # first (the wrong-token one included); the proof
    # binds the LAST one — the successful resume's —
    # to the resume record after it.
    resume_controls =
      Enum.filter(
        entries,
        &(&1["type"] == "goldrush_kill_control" and &1["payload"]["action"] == "resume")
      )

    assert length(resume_controls) == 2
    resume_control = List.last(resume_controls)
    assert resume_control["payload"]["instruction_ref"] == "asy3-wiring-test"

    resumed_entry = Enum.find(entries, &(&1["type"] == "widening_resumed"))
    assert resumed_entry["seq"] > resume_control["seq"]

    chain_text = entries |> Enum.map(&inspect/1) |> Enum.join(" ")
    refute String.contains?(chain_text, @goldrush_token)
    refute String.contains?(chain_text, "not-the-token")
  end

  test "goldrush request discipline: resume needs its record, kill takes none, refs are required",
       ctx do
    start_goldrush!(ctx)
    start_control(ctx)

    # Resume without the token record: the client
    # refuses its own malformed request before sending.
    assert {:error, message} = client(ctx, "goldrush_resume", instruction_ref: "asy3-wiring-test")
    assert message =~ "invalid fleet control request"

    # A record riding goldrush_kill: malformed, never
    # ignored — refused by the client the same way.
    assert {:error, message} =
             client(ctx, "goldrush_kill",
               instruction_ref: "asy3-wiring-test",
               record: %{"owner_token" => @goldrush_token}
             )

    assert message =~ "invalid fleet control request"

    # A token record with a smuggled second field,
    # sent raw past the client: the server refuses it
    # as malformed.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "goldrush_resume",
                 "instruction_ref" => "asy3-wiring-test",
                 "record" => %{"owner_token" => @goldrush_token, "shell" => "rm -rf"}
               })
             )

    # A reason riding goldrush_kill, sent raw: a kill
    # takes no reason, and an ignored field would be
    # a small lie — malformed, and the fence never
    # moves.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "goldrush_kill",
                 "instruction_ref" => "asy3-wiring-test",
                 "reason" => "rotating keys, back at 3"
               })
             )

    refute Cybernetic.Goldrush.KillControl.killed?()

    # No ref: malformed at the server.
    assert %{"ok" => false, "error" => "malformed"} =
             raw(
               ctx,
               signed(ctx, %{
                 "action" => "goldrush_kill",
                 "instruction_ref" => ""
               })
             )

    # A ref past the control's bound (128 bytes) is
    # refused by the client itself, before anything
    # is sent — the surface validates first, and
    # KillControl's own refusal waits behind it for
    # any caller that bypasses this client. The
    # action does not proceed unattributed.
    long_ref = String.duplicate("x", 129)

    assert {:error, message} = client(ctx, "goldrush_kill", instruction_ref: long_ref)
    assert message =~ "invalid fleet control request"

    refute Cybernetic.Goldrush.KillControl.killed?()
  end

  test "a malformed widening ledger cannot fail the status reply", ctx do
    # The fence-health readout folds whatever the ledger
    # answers; a malformed answer must degrade that one key
    # to "unavailable" and leave every other status key —
    # and the reply's success — exactly as it was.
    start_supervised!(Cybernetic.FleetControlTest.MalformedLedger)
    start_control(ctx)

    assert {:ok, status} = client(ctx, "status")
    assert status["ok"] == true
    assert is_integer(status["pid"])
    assert status["fleet"]["state"] == "running"
    assert status["stopped"] == false
    assert status["admission_enabled"] == false
    assert status["audit_chain"]["ok"] == true
    assert status["goldrush_fence_health"] == %{"state" => "unavailable"}
  end
end

defmodule Cybernetic.FleetControlTest.MalformedLedger do
  @moduledoc """
  Stands in for the widening ledger under its real name and
  answers `:status` with a malformed map — the fence-health
  wiring's failure fixture (asy3 fence-health leg).
  """
  use GenServer

  def start_link(_arg),
    do: GenServer.start_link(__MODULE__, :ok, name: Cybernetic.Goldrush.Widening)

  @impl true
  def init(:ok), do: {:ok, :ok}

  @impl true
  def handle_call(:status, _from, state), do: {:reply, %{recoveries: "not-a-map"}, state}
  def handle_call(_other, _from, state), do: {:reply, {:error, :unknown_call}, state}
end
