defmodule Cybernetic.Audit.ArchiveTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.{Archive, Log}

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "audit-archive-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root, dir: Path.join(root, "audit"), archive: Path.join(root, "cold")}
  end

  defp chain(dir, today) do
    {:ok, clock_pid} = Agent.start_link(fn -> nil end)
    clock = fn -> Agent.get(clock_pid, & &1) end

    for offset <- [-100, -91, -90, 0] do
      date = Date.add(today, offset)
      Agent.update(clock_pid, fn _ -> DateTime.new!(date, ~T[12:00:00], "Etc/UTC") end)
      {:ok, pid} = Log.start_link(dir: dir, clock: clock)
      assert {:ok, _} = Log.record_sync(:archive_drill, %{offset: offset})
      GenServer.stop(pid)
    end
  end

  test "files older than 90 days are copied and anchored, nothing deleted", ctx do
    today = Date.utc_today()
    chain(ctx.dir, today)
    live_before = ctx.dir |> File.ls!() |> Enum.sort()
    assert {:ok, verified} = Log.verify_with_checkpoint(ctx.dir)

    assert {:ok, info} = Archive.archive(ctx.dir, ctx.archive, today: today)
    assert info.retention_days == 90
    assert length(info.archived) == 2
    assert info.head_seq == verified.head_seq
    assert info.anchor == "vaos-fleet-audit-anchor:v1:#{verified.head_seq}:#{verified.head_hash}"
    refute Log.file_name(Date.add(today, -90)) in info.archived
    assert Log.file_name(Date.add(today, -91)) in info.archived

    # Live chain byte-for-byte still there and still verifying.
    assert ctx.dir |> File.ls!() |> Enum.sort() == live_before
    assert {:ok, %{head_seq: head}} = Log.verify_with_checkpoint(ctx.dir)
    assert head == verified.head_seq
    assert {:ok, _} = Log.verify_with_checkpoint(ctx.dir)
    assert {:ok, %{files: 2, anchor: anchor}} = Archive.verify_archive(ctx.archive)
    assert anchor == info.anchor

    # Idempotent re-run; a huge horizon archives nothing.
    assert {:ok, %{archived: archived}} = Archive.archive(ctx.dir, ctx.archive, today: today)
    assert archived == info.archived

    assert {:ok, %{archived: [], manifest: nil}} =
             Archive.archive(ctx.dir, Path.join(ctx.root, "empty"),
               today: today,
               retention_days: 1_000
             )
  end

  test "conflicting archive bytes and inside-the-audit-dir archives refuse", ctx do
    today = Date.utc_today()
    chain(ctx.dir, today)
    assert {:ok, info} = Archive.archive(ctx.dir, ctx.archive, today: today)

    assert {:error, :archive_inside_audit_dir} =
             Archive.archive(ctx.dir, Path.join(ctx.dir, "cold"), today: today)

    victim = Path.join(ctx.archive, hd(info.archived))
    File.write!(victim, File.read!(victim) <> "\n")
    assert {:error, {:archive_mismatch, _}} = Archive.verify_archive(ctx.archive)
    assert {:error, {:archive_conflict, _}} = Archive.archive(ctx.dir, ctx.archive, today: today)
  end
end
