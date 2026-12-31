defmodule Cybernetic.Audit.LogTest do
  @moduledoc """
  IP-27 special-bar tests: the audit log must prove tamper evidence
  end to end (write entries, flip a byte, verification reports the
  break at the right entry), rotation must anchor each day with a
  Merkle root that recomputes, and the log must survive the
  writer's restart (the record-keeper is not inside the VSM tree).
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Cybernetic.Audit.Log
  alias Cybernetic.TestSupport.AuditWait

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "audit-log-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp start_log(dir, opts \\ []) do
    {:ok, pid} = Log.start_link([dir: dir] ++ opts)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    pid
  end

  defp record_n(n, type \\ :test_event) do
    for i <- 1..n, do: Log.record(type, %{n: i})
    # entries_between is a call: it is ordered after our casts.
    Log.entries_between()
  end

  test "appended entries form a verifiable chain", %{dir: dir} do
    start_log(dir)
    entries = record_n(5)

    assert length(entries) == 5
    assert Enum.map(entries, & &1["seq"]) == [1, 2, 3, 4, 5]
    assert hd(entries)["prev_hash"] == "GENESIS"

    for {entry, prev} <- Enum.zip(Enum.drop(entries, 1), entries) do
      assert entry["prev_hash"] == prev["hash"]
    end

    assert Log.head() == {5, List.last(entries)["hash"]}

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    assert {:ok, %{entries: 5, anchors: 0}} = Log.verify_file(file)
    assert {:ok, %{files: 1, entries: 5}} = Log.verify_dir(dir)
  end

  test "tamper evidence: a flipped byte fails verification at the edited entry", %{dir: dir} do
    start_log(dir)
    record_n(3)

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    lines = File.read!(file) |> String.split("\n", trim: true)
    assert length(lines) == 3

    # Flip one payload character in the second entry ("n":2 -> "n":9)
    tampered =
      lines
      |> List.update_at(1, &String.replace(&1, ~s("n":2), ~s("n":9)))
      |> Enum.join("\n")

    File.write!(file, tampered <> "\n")

    assert {:error, %{seq: 2, reason: :hash_mismatch}} = Log.verify_file(file)
    assert {:error, %{seq: 2, reason: :hash_mismatch}} = Log.verify_dir(dir)
  end

  test "tamper evidence: a deleted entry fails verification", %{dir: dir} do
    start_log(dir)
    record_n(3)

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    lines = File.read!(file) |> String.split("\n", trim: true)

    File.write!(file, (List.delete_at(lines, 1) |> Enum.join("\n")) <> "\n")

    assert {:error, %{seq: 3, reason: reason}} = Log.verify_file(file)
    assert reason in [:seq_gap, :prev_hash_mismatch]
  end

  test "tamper evidence: reordered entries fail verification", %{dir: dir} do
    start_log(dir)
    record_n(3)

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    [first, second, third] = File.read!(file) |> String.split("\n", trim: true)

    File.write!(file, Enum.join([second, first, third], "\n") <> "\n")

    assert {:error, %{reason: reason}} = Log.verify_file(file)
    assert reason in [:seq_gap, :prev_hash_mismatch]
  end

  test "day rotation closes the previous day with a verifiable Merkle anchor", %{dir: dir} do
    # Dates are relative to the real today: verify_dir exempts only
    # the current day's file from the anchor requirement.
    today = Date.utc_today()
    yesterday = Date.add(today, -1)
    day1_start = DateTime.new!(yesterday, ~T[23:59:00], "Etc/UTC")
    day2_start = DateTime.new!(today, ~T[00:01:00], "Etc/UTC")

    {:ok, clock_pid} = Agent.start_link(fn -> day1_start end)
    clock = fn -> Agent.get(clock_pid, & &1) end
    start_log(dir, clock: clock)

    day1_entries = record_n(3)
    day1_hashes = Enum.map(day1_entries, & &1["hash"])

    Agent.update(clock_pid, fn _ -> day2_start end)
    record_n(1)

    day1_file = Path.join(dir, Log.file_name(yesterday))
    day1_lines = File.read!(day1_file) |> String.split("\n", trim: true)
    assert length(day1_lines) == 4

    anchor = day1_lines |> List.last() |> Jason.decode!()
    assert anchor["type"] == "daily_anchor"
    assert anchor["payload"]["date"] == Date.to_string(yesterday)
    assert anchor["payload"]["entries"] == 3
    assert anchor["payload"]["merkle_root"] == Log.merkle_root(day1_hashes)

    # Yesterday is past and anchored; the chain links across the
    # file boundary through the anchor.
    assert {:ok, %{entries: 5, anchors: 1}} = Log.verify_dir(dir)
  end

  test "restart recovery: a fresh log process resumes the chain from disk", %{dir: dir} do
    pid = start_log(dir)
    record_n(2)
    GenServer.stop(pid)

    start_log(dir)
    entries = record_n(1)

    assert Enum.map(entries, & &1["seq"]) == [1, 2, 3]
    assert {:ok, %{entries: 3}} = Log.verify_dir(dir)
  end

  test "writer isolation: the log's chain survives a ControlSupervisor restart", %{dir: dir} do
    start_log(dir)

    cs_pid =
      case Cybernetic.VSM.System3.ControlSupervisor.start_link() do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    Cybernetic.VSM.System3.ControlSupervisor.report_algedonic(:pain, 0.5, "test")
    assert [%{"type" => "algedonic_signal"}] = wait_for_entries(1)

    GenServer.stop(cs_pid)
    {:ok, _new_pid} = Cybernetic.VSM.System3.ControlSupervisor.start_link()

    Cybernetic.VSM.System3.ControlSupervisor.report_algedonic(:pleasure, 0.4, "test")
    entries = wait_for_entries(2)

    assert Enum.map(entries, & &1["seq"]) == [1, 2]
    assert {:ok, %{entries: 2}} = Log.verify_dir(dir)
  end

  # report_algedonic is a cast to the ControlSupervisor, which then
  # casts to the log: cross-process casts are not ordered against
  # this test's calls, so poll briefly.
  defp wait_for_entries(expected, attempts \\ 50) do
    entries = Log.entries_between()

    cond do
      length(entries) >= expected ->
        entries

      attempts <= 0 ->
        flunk("expected #{expected} audit entries, got #{length(entries)}")

      true ->
        Process.sleep(20)
        wait_for_entries(expected, attempts - 1)
    end
  end

  test "AuditWait polls a delayed cross-process cast and times out payload-free", %{dir: dir} do
    start_log(dir)
    # A cast that lands well past any fixed settle the suites used.
    spawn(fn ->
      Process.sleep(400)
      Log.record(:late_event, %{note: "fixture-secret-shaped-value"})
    end)

    assert [%{"type" => "late_event"}] = AuditWait.await_counts!(%{"late_event" => 1})

    error =
      assert_raise ExUnit.AssertionError, fn ->
        AuditWait.await_counts!(%{"never_event" => 1}, timeout_ms: 100, interval_ms: 10)
      end

    assert error.message =~ "expected 1 x never_event"
    assert error.message =~ "1:late_event"
    refute error.message =~ "fixture-secret-shaped-value"
  end

  test "record/2 is a safe no-op when the log is not running" do
    assert Process.whereis(Log) == nil
    assert :ok = Log.record(:anything, %{x: 1})
    assert Log.entries_between() == []
    assert Log.head() == nil
    assert Log.verify_chain() == {:error, :not_running}
  end

  test "mix cyb.audit_verify passes a clean directory and fails a tampered one", %{dir: dir} do
    start_log(dir)
    record_n(2)

    output =
      capture_io(fn ->
        assert :ok = Mix.Tasks.Cyb.AuditVerify.run(["--dir", dir])
      end)

    assert output =~ "OK"

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    lines = File.read!(file) |> String.split("\n", trim: true)

    tampered =
      lines
      |> List.update_at(0, &String.replace(&1, ~s("n":1), ~s("n":7)))
      |> Enum.join("\n")

    File.write!(file, tampered <> "\n")

    assert_raise Mix.Error, fn ->
      capture_io(fn -> Mix.Tasks.Cyb.AuditVerify.run(["--dir", dir]) end)
    end
  end

  describe "struct payloads (mop-up M4, Q-03)" do
    test "temporal, Decimal, and other struct values record instead of crashing the log",
         %{dir: dir} do
      pid = start_log(dir)

      # The closing audit's crash payload, plus one of each named type,
      # nested inside a list and a nested map for depth.
      Log.record(:struct_probe, %{
        "at" => ~U[2026-01-02 03:04:05Z],
        "day" => ~D[2026-01-02],
        "tod" => ~T[03:04:05],
        "naive" => ~N[2026-01-02 03:04:05],
        "amount" => Decimal.new("1.50"),
        "uri" => %URI{host: "example.com", path: "/x"},
        "nested" => %{"when" => [~D[2025-12-31]]}
      })

      # entries_between is a call: ordered after the cast, and proof the
      # process survived the payload that used to kill it.
      assert Process.alive?(pid)
      [entry] = Log.entries_between()
      payload = entry["payload"]

      assert payload["at"] == "2026-01-02T03:04:05Z"
      assert payload["day"] == "2026-01-02"
      assert payload["tod"] == "03:04:05"
      assert payload["naive"] == "2026-01-02T03:04:05"
      assert payload["amount"] == "1.50"
      assert payload["uri"] =~ "%URI{"
      assert payload["nested"] == %{"when" => ["2025-12-31"]}

      # The stored line round-trips: JSON-decoding it reproduces the
      # sanitized entry exactly (the hash invariant in §0.3 of the
      # design).
      file = Path.join(dir, Log.file_name(Date.utc_today()))
      [line] = File.read!(file) |> String.split("\n", trim: true)
      assert Jason.decode!(line) == entry

      assert {:ok, %{entries: 1}} = Log.verify_file(file)
    end

    test "hash chain verifies over a mixed pre/post-fix file", %{dir: dir} do
      # Lines a pre-fix writer could produce (plain payloads), then a
      # restart and post-fix struct payloads in the same file (bar (f),
      # advisory A5).
      pid = start_log(dir)
      Log.record(:plain_event, %{n: 1})
      Log.record(:plain_event, %{n: 2})
      Log.entries_between()
      GenServer.stop(pid)

      start_log(dir)
      Log.record(:struct_event, %{"at" => ~U[2026-01-02 03:04:05Z]})
      entries = Log.entries_between()

      assert length(entries) == 3
      assert Enum.map(entries, & &1["seq"]) == [1, 2, 3]

      file = Path.join(dir, Log.file_name(Date.utc_today()))
      assert {:ok, %{entries: 3}} = Log.verify_file(file)
      assert {:ok, %{files: 1, entries: 3}} = Log.verify_dir(dir)
    end
  end

  # Recovery shapes the 2026-12-11 scale/midnight/disk-full drills
  # measured corrupting the chain: a reboot after a boot-anchored
  # day wrote a second mismatched anchor, and an empty newest file
  # (a disk-full first append of a new day) recovered sequence 0
  # over valid history.
  defp drill_clock(date, hour) do
    {:ok, pid} = Agent.start_link(fn -> DateTime.new!(date, Time.new!(hour, 0, 0), "Etc/UTC") end)
    {pid, fn -> Agent.get(pid, & &1) end}
  end

  defp drill_set(pid, date, hour) do
    Agent.update(pid, fn _ -> DateTime.new!(date, Time.new!(hour, 0, 0), "Etc/UTC") end)
  end

  test "reboot after a boot-anchored day appends without a second anchor", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(Date.add(today, -1), 22)

    pid = start_log(dir, clock: clock)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    GenServer.stop(pid)

    # Boot across midnight anchors yesterday; stop with no append.
    drill_set(clock_pid, today, 1)
    pid = start_log(dir, clock: clock)
    assert {3, _hash} = Log.head()
    GenServer.stop(pid)

    pid = start_log(dir, clock: clock)
    assert {:ok, 4} = Log.record_sync(:drill_event, %{n: 3})
    GenServer.stop(pid)

    assert {:ok, %{entries: 4, anchors: 1, checkpoint_state: :current}} =
             Log.verify_with_checkpoint(dir)
  end

  test "verify_with_checkpoint_entries returns the verification pass's own entries", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(today, 1)
    _ = clock_pid

    pid = start_log(dir, clock: clock)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:merge_exception_claimed, %{envelope_hash: "sha256:x"})
    GenServer.stop(pid)

    assert {:ok, info, entries} = Log.verify_with_checkpoint_entries(dir)
    assert info.entries == 2
    assert Enum.map(entries, & &1["seq"]) == [1, 2]
    assert Enum.map(entries, & &1["type"]) == ["drill_event", "merge_exception_claimed"]
    assert List.last(entries)["hash"] == info.head_hash

    # A tampered line fails the whole verification — the
    # entries are the verification's, so there is no
    # separate read for a substitution to slip into.
    path = Path.join(dir, Log.file_name(today))
    lines = File.read!(path) |> String.split("\n", trim: true)
    tampered = String.replace(List.first(lines), "\"n\":1", "\"n\":9")
    File.write!(path, Enum.join([tampered | tl(lines)], "\n") <> "\n")
    assert {:error, _detail} = Log.verify_with_checkpoint_entries(dir)
  end

  test "an empty current-day file recovers the history behind it", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(Date.add(today, -1), 22)

    pid = start_log(dir, clock: clock)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    GenServer.stop(pid)

    drill_set(clock_pid, today, 1)
    pid = start_log(dir, clock: clock)
    assert {2, _hash} = Log.head()
    GenServer.stop(pid)

    # The disk-full first append's leavings: today's file, 0 bytes.
    File.write!(Path.join(dir, Log.file_name(today)), "")

    pid = start_log(dir, clock: clock)
    assert {2, _hash} = Log.head()
    assert {:ok, 3} = Log.record_sync(:drill_event, %{n: 2})
    GenServer.stop(pid)

    assert {:ok, %{entries: 3, anchors: 1, checkpoint_state: :current}} =
             Log.verify_with_checkpoint(dir)
  end

  test "entries after a same-file anchor anchor over only themselves", %{dir: root} do
    dir = Path.join(root, "audit")
    File.mkdir_p!(dir)
    today = Date.utc_today()
    yesterday = Date.add(today, -1)

    mk = fn seq, prev, type, payload ->
      ts = "2026-01-01T00:00:00Z"

      %{
        "seq" => seq,
        "ts" => ts,
        "type" => type,
        "payload" => payload,
        "prev_hash" => prev,
        "hash" => Log.entry_hash(seq, ts, type, payload, prev)
      }
    end

    e1 = mk.(1, "GENESIS", "drill_event", %{"n" => 1})

    anchor =
      mk.(2, e1["hash"], "daily_anchor", %{
        "date" => Date.to_string(yesterday),
        "entries" => 1,
        "merkle_root" => Log.merkle_root([e1["hash"]])
      })

    e3 = mk.(3, anchor["hash"], "drill_event", %{"n" => 3})

    File.write!(
      Path.join(dir, Log.file_name(yesterday)),
      Enum.map_join([e1, anchor, e3], "", &(Jason.encode!(&1) <> "\n"))
    )

    Log.write_head_checkpoint!(dir, 3, e3["hash"])

    {_clock_pid, clock} = drill_clock(today, 1)
    pid = start_log(dir, clock: clock)
    assert {4, _hash} = Log.head()
    assert {:ok, 5} = Log.record_sync(:drill_event, %{n: 4})
    GenServer.stop(pid)

    assert {:ok, %{entries: 5, anchors: 2, checkpoint_state: :current}} =
             Log.verify_with_checkpoint(dir)
  end

  test "created audit directory is exactly 0700 under a setgid parent; existing is left as-is",
       %{dir: dir} do
    import Bitwise
    File.chmod!(dir, 0o2770)
    fresh = Path.join(dir, "audit")
    pid = start_log(fresh)
    assert (File.stat!(fresh).mode &&& 0o7777) == 0o700
    GenServer.stop(pid)

    existing = Path.join(dir, "operator-audit")
    File.mkdir_p!(existing)
    File.chmod!(existing, 0o2770)
    start_log(existing)
    assert (File.stat!(existing).mode &&& 0o7777) == 0o2770
  end

  # Whole-chain reads off the log process (2026-12-11): the
  # barrier/consumer seam lets these append between the snapshot
  # and the read deterministically, which is the race a caller-side
  # read has to survive; scale latency is drilled outside the suite.
  test "a snapshot read excludes appends and rotation after its barrier", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(today, 22)
    start_log(dir, clock: clock)

    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    snapshot = Log.read_snapshot()

    # Rotation after the barrier: an anchor grows today's file and
    # a new day's file appears. Neither is in the snapshot, and
    # neither can tear it.
    drill_set(clock_pid, Date.add(today, 1), 1)
    assert {:ok, 4} = Log.record_sync(:drill_event, %{n: 3})

    assert {:ok, %{entries: 2, anchors: 0, head_seq: 2}} = Log.verify_snapshot(snapshot)
    assert Enum.map(Log.entries_snapshot(snapshot, nil, nil), & &1["seq"]) == [1, 2]

    # The live reads see the whole chain, in the caller.
    assert {:ok, %{entries: 4, anchors: 1}} = Log.verify_chain()
    assert Enum.map(Log.entries_between(), & &1["seq"]) == [1, 2, 3, 4]
  end

  test "a file truncated below its snapshot size fails verification plainly", %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    snapshot = Log.read_snapshot()

    file = Path.join(dir, Log.file_name(Date.utc_today()))
    [first | _rest] = file |> File.read!() |> String.split("\n", trim: true)
    File.write!(file, first <> "\n")

    assert {:error, %{reason: :unreadable, detail: :truncated_during_read}} =
             Log.verify_snapshot(snapshot)
  end

  test "verify_snapshot_entries returns the verification pass's own entries", %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    snapshot = Log.read_snapshot()

    assert {:ok, %{entries: 2, head_seq: 2}, entries} = Log.verify_snapshot_entries(snapshot)
    assert Enum.map(entries, & &1["seq"]) == [1, 2]
    assert Enum.map(entries, & &1["payload"]["n"]) == [1, 2]

    # Content tampered after the barrier: verification
    # fails — there is no second, lossy read to fall
    # back to (Leg AK seat round-2 finding 3).
    file = Path.join(dir, Log.file_name(Date.utc_today()))
    tampered = file |> File.read!() |> String.replace("\"n\":1", "\"n\":9")
    File.write!(file, tampered)
    assert {:error, _detail} = Log.verify_snapshot_entries(snapshot)
  end

  test "cross-file linkage is judged on the first pass's verified entries (Leg AO)",
       %{dir: root} do
    dir = Path.join(root, "audit")
    File.mkdir_p!(dir)
    today = Date.utc_today()
    yesterday = Date.add(today, -1)

    mk = fn seq, prev, type, payload ->
      ts = "2026-01-01T00:00:00Z"

      %{
        "seq" => seq,
        "ts" => ts,
        "type" => type,
        "payload" => payload,
        "prev_hash" => prev,
        "hash" => Log.entry_hash(seq, ts, type, payload, prev)
      }
    end

    e1 = mk.(1, "GENESIS", "drill_event", %{"n" => 1})

    anchor =
      mk.(2, e1["hash"], "daily_anchor", %{
        "date" => Date.to_string(yesterday),
        "entries" => 1,
        "merkle_root" => Log.merkle_root([e1["hash"]])
      })

    File.write!(
      Path.join(dir, Log.file_name(yesterday)),
      Enum.map_join([e1, anchor], "", &(Jason.encode!(&1) <> "\n"))
    )

    # Today's file is internally consistent — every
    # hash recomputes — but its first entry links to
    # the WRONG predecessor: a swapped-in file. The
    # cross-file check must catch it from the verified
    # first pass, not from a second read.
    e3 = mk.(3, "0" |> String.duplicate(8), "drill_event", %{"n" => 3})

    File.write!(
      Path.join(dir, Log.file_name(today)),
      Jason.encode!(e3) <> "\n"
    )

    assert {:error, %{reason: :prev_hash_mismatch_across_files, seq: 3}} =
             Log.verify_dir(dir)

    # Correctly linked, the same two files verify.
    e3 = mk.(3, anchor["hash"], "drill_event", %{"n" => 3})

    File.write!(
      Path.join(dir, Log.file_name(today)),
      Jason.encode!(e3) <> "\n"
    )

    assert {:ok, %{entries: 3, anchors: 1}} = Log.verify_dir(dir)
  end

  test "verify_snapshot_entries binds head and genesis to the barrier (Leg AO)",
       %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    snapshot = Log.read_snapshot()

    assert {:ok, %{entries: 2, head_seq: 2}, _entries} =
             Log.verify_snapshot_entries(snapshot)

    # A barrier whose recorded head disagrees with the
    # verified chain refuses — the scan must never run
    # over a chain other than the snapshotted one.
    assert {:error, %{reason: :snapshot_head_mismatch}} =
             Log.verify_snapshot_entries(%{snapshot | head_seq: 99})

    assert {:error, %{reason: :snapshot_head_mismatch}} =
             Log.verify_snapshot_entries(%{snapshot | head_hash: String.duplicate("0", 64)})
  end

  test "verify_snapshot_entries refuses an internally consistent suffix (Leg AO)",
       %{dir: root} do
    dir = Path.join(root, "audit")
    File.mkdir_p!(dir)
    today = Date.utc_today()

    mk = fn seq, prev ->
      ts = "2026-01-01T00:00:00Z"
      payload = %{"n" => seq}

      %{
        "seq" => seq,
        "ts" => ts,
        "type" => "drill_event",
        "payload" => payload,
        "prev_hash" => prev,
        "hash" => Log.entry_hash(seq, ts, "drill_event", payload, prev)
      }
    end

    # A suffix chain: valid hashes, contiguous seqs,
    # but genesis (seqs 1-2) is gone. File-by-file
    # verification passes it; the snapshot consumer
    # must not scan it as if it were the whole chain.
    e3 = mk.(3, String.duplicate("a", 64))
    e4 = mk.(4, e3["hash"])
    name = Log.file_name(today)
    path = Path.join(dir, name)

    File.write!(path, Enum.map_join([e3, e4], "", &(Jason.encode!(&1) <> "\n")))
    {:ok, %File.Stat{size: size}} = File.stat(path)

    snapshot = %{
      dir: dir,
      files: [{name, {:ok, size}}],
      today: today,
      head_seq: 4,
      head_hash: e4["hash"]
    }

    assert {:ok, %{entries: 2, first_seq: 3}} = Log.verify_snapshot(snapshot)

    assert {:error, %{reason: :chain_not_from_genesis, seq: 3}} =
             Log.verify_snapshot_entries(snapshot)
  end

  test "a record_sync timeout says may-have-landed, and the entry lands", %{dir: root} do
    dir = Path.join(root, "audit")
    pid = start_log(dir)
    assert Log.queue_timeout_ms() == 60_000

    :sys.suspend(pid)

    assert {:error, :timeout_may_have_landed} =
             Log.record_sync(:drill_event, %{n: 1}, timeout_ms: 50)

    :sys.resume(pid)

    # Queued behind the timed-out request, so this also proves the
    # entry landed rather than being dropped with the timeout.
    assert {1, _hash} = Log.head()
    assert {:ok, %{entries: 1}} = Log.verify_chain()
  end

  test "a synchronous record behind a queued cast burst lands in order", %{dir: root} do
    dir = Path.join(root, "audit")
    pid = start_log(dir)

    :sys.suspend(pid)
    for i <- 1..50, do: Log.record(:drill_event, %{n: i})
    task = Task.async(fn -> Log.record_sync(:drill_event, %{n: 51}) end)
    :sys.resume(pid)

    assert {:ok, 51} = Task.await(task, 30_000)
    assert {:ok, %{entries: 51}} = Log.verify_chain()
  end

  test "a busy day's anchor covers its hashes in entry order", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(Date.add(today, -1), 12)
    start_log(dir, clock: clock)

    entries = record_n(33)
    drill_set(clock_pid, today, 1)
    assert {:ok, 35} = Log.record_sync(:drill_event, %{n: 34})

    anchor = Enum.find(Log.entries_between(), &(&1["type"] == "daily_anchor"))
    assert anchor["payload"]["entries"] == 33

    assert anchor["payload"]["merkle_root"] ==
             Log.merkle_root(Enum.map(entries, & &1["hash"]))

    assert {:ok, %{entries: 35, anchors: 1}} = Log.verify_chain()
  end

  # Seq-bounded incremental replays (2026-12-11): a cursor tail
  # must equal the full read it replaces, and anything the
  # barrier cannot prove must fall back to that full read.

  test "a proven tail equals the full read, across rotation and empty tails", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(Date.add(today, -1), 22)
    start_log(dir, clock: clock)

    # Empty chain: full, with a cursor the first append extends.
    assert {:full, [], cursor} = Log.entries_since(nil)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:tail, [%{"seq" => 1}], cursor} = Log.entries_since(cursor)
    assert {:tail, [], ^cursor} = Log.entries_since(cursor)

    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    drill_set(clock_pid, today, 1)
    assert {:ok, 4} = Log.record_sync(:drill_event, %{n: 3})

    # The tail carries the old day's growth (entry and anchor)
    # and the new day's file, and full-plus-tail is the whole
    # chain the ordinary read returns.
    assert {:tail, tail, cursor} = Log.entries_since(cursor)
    assert Enum.map(tail, & &1["seq"]) == [2, 3, 4]
    assert Enum.at(tail, 1)["type"] == "daily_anchor"
    assert {:full, full, ^cursor} = Log.entries_since(nil)
    assert full == Log.entries_between()
    assert Enum.take(full, 1) ++ tail == full
  end

  test "a tail read excludes appends after its barrier", %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    assert {:full, [_one], cursor} = Log.entries_since(nil)
    assert {:ok, 2} = Log.record_sync(:drill_event, %{n: 2})
    snapshot = Log.read_snapshot()
    assert {:ok, 3} = Log.record_sync(:drill_event, %{n: 3})

    assert {:tail, [%{"seq" => 2}], _cursor} = Log.entries_since_snapshot(snapshot, cursor)
  end

  test "cached replays fold the tail only, and a restart folds full again", %{dir: root} do
    dir = Path.join(root, "audit")
    pid = start_log(dir)
    {:ok, folded} = Agent.start_link(fn -> 0 end)

    count = fn _entry, acc ->
      Agent.update(folded, &(&1 + 1))
      acc + 1
    end

    for i <- 1..3, do: Log.record(:drill_event, %{n: i})
    assert {:ok, 3} = Log.replay_cached(:drill_count, 0, count)
    assert Agent.get(folded, & &1) == 3

    # A stop and a lift land in the tail; only they are folded.
    assert {:ok, 4} = Log.record_sync(:fleet_global_stop, %{})
    assert {:ok, 5} = Log.record_sync(:fleet_global_stop_lifted, %{})
    assert {:ok, 5} = Log.replay_cached(:drill_count, 0, count)
    assert Agent.get(folded, & &1) == 5
    assert {:ok, 5} = Log.replay_cached(:drill_count, 0, count)
    assert Agent.get(folded, & &1) == 5

    # Concurrent callers each answer correctly as of a barrier.
    assert {:ok, 6} = Log.record_sync(:drill_event, %{n: 6})

    results =
      1..4
      |> Enum.map(fn _ -> Task.async(fn -> Log.replay_cached(:drill_count, 0, count) end) end)
      |> Enum.map(&Task.await/1)

    assert results == List.duplicate({:ok, 6}, 4)

    # The cache is this incarnation's: a restart drops it and
    # the next replay is full, with the same value.
    GenServer.stop(pid)
    start_log(dir)
    before = Agent.get(folded, & &1)
    assert {:ok, 6} = Log.replay_cached(:drill_count, 0, count)
    assert Agent.get(folded, & &1) == before + 6
  end

  test "truncation, a missing closed file, and foreign bytes invalidate to full", %{dir: root} do
    dir = Path.join(root, "audit")
    today = Date.utc_today()
    {clock_pid, clock} = drill_clock(Date.add(today, -1), 22)
    start_log(dir, clock: clock)
    assert {:ok, 1} = Log.record_sync(:drill_event, %{n: 1})
    drill_set(clock_pid, today, 1)
    assert {:ok, 3} = Log.record_sync(:drill_event, %{n: 2})
    assert {:full, entries, cursor} = Log.entries_since(nil)
    assert length(entries) == 3

    # Foreign bytes this process did not append: never stepped
    # over by a cursor, and the chain earns no new one.
    file = Path.join(dir, Log.file_name(today))
    original = File.read!(file)
    File.write!(file, original <> "not an entry\n")
    assert {:full, ^entries, nil} = Log.entries_since(cursor)
    File.write!(file, original)
    assert {:tail, [], ^cursor} = Log.entries_since(cursor)

    # A missing closed day is not a prefix of anything.
    File.rm!(Path.join(dir, Log.file_name(Date.add(today, -1))))
    assert {:full, [%{"seq" => 3}], nil} = Log.entries_since(cursor)
  end

  test "a cursor past a truncated, recovered head reads full", %{dir: root} do
    dir = Path.join(root, "audit")
    pid = start_log(dir)
    for i <- 1..3, do: Log.record(:drill_event, %{n: i})
    assert {:full, entries, cursor} = Log.entries_since(nil)
    assert length(entries) == 3

    # Truncated under the running log: the head no longer
    # matches the bytes, so full and no cursor.
    file = Path.join(dir, Log.file_name(Date.utc_today()))
    [first | _rest] = file |> File.read!() |> String.split("\n", trim: true)
    File.write!(file, first <> "\n")
    assert {:full, [%{"seq" => 1}], nil} = Log.entries_since(cursor)

    # Recovered at sequence 1, the old cursor is past the head.
    GenServer.stop(pid)
    start_log(dir)
    assert {:full, [%{"seq" => 1}], recovered} = Log.entries_since(cursor)
    assert {:tail, [], ^recovered} = Log.entries_since(recovered)
  end

  test "runtime truncation latches corrupt: append refused, incident written (UNI-ro5k)", %{
    dir: root
  } do
    dir = Path.join(root, "audit")
    start_log(dir)
    record_n(3)
    file = Path.join(dir, Log.file_name(Date.utc_today()))
    [first | _rest] = file |> File.read!() |> String.split("\n", trim: true)
    File.write!(file, first <> "\n")

    assert {:error, :audit_corrupt} = Log.record_sync(:after_truncation, %{})
    assert Log.corrupt_detail().reason == :audit_files_changed_at_runtime
    # Latched: still refused, head unchanged.
    assert {:error, :audit_corrupt} = Log.record_sync(:again, %{})
    assert {3, _hash} = Log.head()

    incidents =
      root |> File.ls!() |> Enum.filter(&String.starts_with?(&1, "audit-incident-"))

    assert length(incidents) == 1
    record = root |> Path.join(hd(incidents)) |> File.read!() |> Jason.decode!()
    assert record["boot_refused"] == false
    assert record["reason"] == "audit_files_changed_at_runtime"
  end

  test "runtime checkpoint tamper latches corrupt at next append (UNI-ro5k)", %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    record_n(2)
    checkpoint = Log.checkpoint_path(dir)
    body = checkpoint |> File.read!() |> Jason.decode!()
    File.write!(checkpoint, Jason.encode!(%{body | "seq" => 99}) <> "\n")

    assert {:error, :audit_corrupt} = Log.record_sync(:after_checkpoint_tamper, %{})
    assert Log.corrupt_detail().reason == :checkpoint_mismatch_at_runtime
  end

  test "runtime forged append latches corrupt at next append (UNI-ro5k)", %{dir: root} do
    dir = Path.join(root, "audit")
    start_log(dir)
    record_n(2)
    file = Path.join(dir, Log.file_name(Date.utc_today()))
    File.write!(file, ~s({"seq":3,"hash":"forged"}) <> "\n", [:append])

    assert {:error, :audit_corrupt} = Log.record_sync(:after_forged_append, %{})
    assert Log.corrupt_detail() != nil
  end
end
