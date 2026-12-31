defmodule Cybernetic.Security.EventGateTest do
  @moduledoc """
  B3 UNI-c52l staged integration tests (swarm leg I,
  2026-12-16). Slice cases ported + default-off gate,
  nonce-injection, and concurrent-claim cases. Fixture
  secret only; no real key, no daemon contact.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Security.EventGate

  @secret "test-secret-not-a-real-key"
  @now 1_800_000_000

  setup do
    path =
      Path.join(
        System.tmp_dir!(),
        "b3-kit-nonces-#{System.unique_integer([:positive])}.log"
      )

    prior = Application.get_env(:cybernetic, :event_gate)

    on_exit(fn ->
      File.rm(path)

      if prior,
        do: Application.put_env(:cybernetic, :event_gate, prior),
        else: Application.delete_env(:cybernetic, :event_gate)
    end)

    {:ok, path: path}
  end

  defp event(nonce, ts \\ @now, payload \\ "issue-opened:13") do
    %{"nonce" => nonce, "timestamp" => ts, "payload" => payload}
  end

  defp signed(nonce, ts \\ @now, payload \\ "issue-opened:13") do
    EventGate.sign(nonce, ts, payload, @secret)
  end

  test "shipped default is disabled and admit refuses valid events", %{path: path} do
    # config.exs ships enabled: false; admit must refuse even a
    # perfectly signed event while disabled.
    refute EventGate.enabled?()

    assert {:error, :event_gate_disabled} =
             EventGate.admit(event("d1"), signed("d1"),
               secret: @secret,
               nonce_path: path,
               now: @now
             )

    refute File.exists?(path)
  end

  test "enabled but unconfigured refuses (no secret / no nonce path)" do
    Application.put_env(:cybernetic, :event_gate, enabled: true)
    assert EventGate.enabled?()
    assert {:error, :event_gate_unconfigured} = EventGate.admit(event("d2"), signed("d2"))
  end

  test "enabled + configured admits valid signed event", %{path: path} do
    Application.put_env(:cybernetic, :event_gate, enabled: true)

    assert {:ok, decision} =
             EventGate.admit(event("d3"), signed("d3"),
               secret: @secret,
               nonce_path: path,
               now: @now
             )

    assert decision.disposition == :dispatch_candidate
    assert decision.nonce == "d3"
    assert String.length(decision.payload_sha256) == 64
  end

  test "valid signed event dispatches with auditable decision", %{path: path} do
    assert {:ok, decision} = EventGate.verify(event("n1"), signed("n1"), @secret, path, @now)
    assert decision.disposition == :dispatch_candidate
    assert decision.nonce == "n1"
  end

  test "replay of same nonce refused, including from disk after restart", %{path: path} do
    assert {:ok, _} = EventGate.verify(event("n2"), signed("n2"), @secret, path, @now)
    assert File.read!(path) =~ "n2"

    assert {:error, :replay_refused} =
             EventGate.verify(event("n2"), signed("n2"), @secret, path, @now)
  end

  test "bad signature refused and nonce not consumed", %{path: path} do
    assert {:error, :bad_signature} =
             EventGate.verify(event("n4"), signed("n4", @now, "tampered"), @secret, path, @now)

    assert {:ok, _} = EventGate.verify(event("n4"), signed("n4"), @secret, path, @now)
  end

  test "stale timestamp refused even with valid signature", %{path: path} do
    old = @now - 901

    assert {:error, :stale_timestamp} =
             EventGate.verify(event("n5", old), signed("n5", old), @secret, path, @now)
  end

  test "malformed events fail closed", %{path: path} do
    assert {:error, :malformed_event} = EventGate.verify(%{}, "x", @secret, path, @now)

    assert {:error, :malformed_event} =
             EventGate.verify(event(""), signed(""), @secret, path, @now)

    assert {:error, :malformed_event} =
             EventGate.verify(event("n6"), signed("n6"), "", path, @now)
  end

  test "nonce newline injection and oversize nonce refused", %{path: path} do
    evil = "n7\ninjected"

    assert {:error, :malformed_event} =
             EventGate.verify(event(evil), signed(evil), @secret, path, @now)

    big = String.duplicate("a", 129)

    assert {:error, :malformed_event} =
             EventGate.verify(event(big), signed(big), @secret, path, @now)

    refute File.exists?(path)
  end

  test "unwritable nonce store refuses dispatch (fail-closed)" do
    bad = "/nonexistent-dir-xyz/nonces.log"

    assert {:error, {:nonce_store_unwritable, _}} =
             EventGate.verify(event("n8"), signed("n8"), @secret, bad, @now)
  end

  test "distinct nonces both dispatch", %{path: path} do
    assert {:ok, _} = EventGate.verify(event("n9"), signed("n9"), @secret, path, @now)
    assert {:ok, _} = EventGate.verify(event("n10"), signed("n10"), @secret, path, @now)
  end

  # --- Audit append (Leg BE, 2026-12-20) ---
  # Every decision lands in the fleet audit chain via
  # Audit.Log.record_sync/3 before the result returns, so
  # these reads need no waiting: the entries are already in.

  alias Cybernetic.Audit.Log

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "b3-kit-audit-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  defp gate_decisions do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "event_gate_decision"))
    |> Enum.map(& &1["payload"])
  end

  test "admission is appended to the audit chain", %{path: path} do
    dir = start_audit_log!()

    assert {:ok, decision} = EventGate.verify(event("a1"), signed("a1"), @secret, path, @now)

    assert [record] = gate_decisions()
    assert record["decision"] == "admitted"
    assert record["reason"] == nil
    assert record["nonce"] == "a1"
    assert record["payload_sha256"] == decision.payload_sha256

    assert {:ok, info} = Log.verify_dir(dir)
    assert info.entries >= 1
  end

  test "replay refusal is appended to the audit chain and verify-chain covers it", %{
    path: path
  } do
    dir = start_audit_log!()

    assert {:ok, decision} = EventGate.verify(event("a2"), signed("a2"), @secret, path, @now)

    assert {:error, :replay_refused} =
             EventGate.verify(event("a2"), signed("a2"), @secret, path, @now)

    assert [admitted, refused] = gate_decisions()
    assert admitted["decision"] == "admitted"
    assert refused["decision"] == "refused"
    assert refused["reason"] == "replay_refused"
    assert refused["nonce"] == "a2"
    assert refused["payload_sha256"] == decision.payload_sha256

    # The refusal is inside the hash chain, not beside it:
    # whole-chain verification (with the head checkpoint)
    # passes over a chain that contains it.
    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 2
    assert info.checkpoint_state == :current
  end

  test "bad-signature refusal is appended to the audit chain", %{path: path} do
    start_audit_log!()

    assert {:error, :bad_signature} =
             EventGate.verify(event("a3"), signed("a3", @now, "tampered"), @secret, path, @now)

    assert [record] = gate_decisions()
    assert record["decision"] == "refused"
    assert record["reason"] == "bad_signature"
    assert record["nonce"] == "a3"
    assert String.length(record["payload_sha256"]) == 64
  end

  test "disabled refusal at admit is appended to the audit chain", %{path: path} do
    start_audit_log!()

    assert {:error, :event_gate_disabled} =
             EventGate.admit(event("a4"), signed("a4"),
               secret: @secret,
               nonce_path: path,
               now: @now
             )

    assert [record] = gate_decisions()
    assert record["decision"] == "refused"
    assert record["reason"] == "event_gate_disabled"
    assert record["nonce"] == "a4"
  end

  test "nonce failing validation is recorded only as its SHA-256", %{path: path} do
    start_audit_log!()
    big = String.duplicate("a", 129)

    assert {:error, :malformed_event} =
             EventGate.verify(event(big), signed(big), @secret, path, @now)

    assert [record] = gate_decisions()
    assert record["decision"] == "refused"
    assert record["reason"] == "malformed_event"

    assert record["nonce"] ==
             "sha256:" <> Base.encode16(:crypto.hash(:sha256, big), case: :lower)
  end

  test "non-integer timestamp is recorded only as its SHA-256", %{path: path} do
    start_audit_log!()
    big = String.duplicate("b", 4096)
    malformed = %{"nonce" => "a6", "timestamp" => big, "payload" => "x"}

    assert {:error, :malformed_event} =
             EventGate.verify(malformed, "sig", @secret, path, @now)

    assert [record] = gate_decisions()
    assert record["decision"] == "refused"
    assert record["reason"] == "malformed_event"

    assert record["event_timestamp"] ==
             "sha256:" <> Base.encode16(:crypto.hash(:sha256, big), case: :lower)
  end

  test "decisions stand unchanged when no audit log is running", %{path: path} do
    # Minimal test mode: no log process. The gate's return
    # contract is exactly the pre-audit one.
    assert Process.whereis(Log) == nil
    assert {:ok, _} = EventGate.verify(event("a5"), signed("a5"), @secret, path, @now)

    assert {:error, :replay_refused} =
             EventGate.verify(event("a5"), signed("a5"), @secret, path, @now)
  end

  test "concurrent identical events: exactly one dispatch candidate", %{path: path} do
    results =
      1..20
      |> Task.async_stream(
        fn _ -> EventGate.verify(event("race1"), signed("race1"), @secret, path, @now) end,
        max_concurrency: 20
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :replay_refused})) == 19
  end
end
