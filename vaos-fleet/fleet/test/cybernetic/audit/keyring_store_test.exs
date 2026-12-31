defmodule Cybernetic.Audit.KeyringStoreTest do
  @moduledoc """
  UNI-wgkq host leg: mode-0600 keyring store + monotonic
  epoch floor. Fixture keys only — never real credentials.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Audit.{AnchorHmac, KeyringStore}

  @key_a_hex String.duplicate("61", 32)
  @key_b_hex String.duplicate("62", 32)

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "keyring-store-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, path: Path.join(dir, "anchor-keyring.json")}
  end

  defp store(epoch, keys) do
    Jason.encode!(%{"version" => 1, "epoch" => epoch, "keys" => keys})
  end

  defp active(id \\ "fixture-a", hex \\ @key_a_hex),
    do: %{"key_id" => id, "key_hex" => hex, "status" => "active"}

  defp write_store(path, contents, mode \\ 0o600) do
    File.write!(path, contents)
    File.chmod!(path, mode)
    path
  end

  test "loads a provisioned store and creates the epoch floor at 0600", ctx do
    write_store(ctx.path, store(3, [active()]))

    assert {:ok, %{epoch: 3, keyring: [entry]}} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)

    assert entry.key_id == "fixture-a"
    assert entry.status == :active
    assert entry.key == String.duplicate("a", 32)

    floor = ctx.path <> ".epoch"
    assert File.read!(floor) == "3\n"
    assert Bitwise.band(File.stat!(floor).mode, 0o777) == 0o600
  end

  test "loaded keyring signs and verifies through AnchorHmac", ctx do
    write_store(ctx.path, store(1, [active()]))
    {:ok, %{keyring: keyring}} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    anchor =
      "vaos-fleet-audit-anchor:v1:7:" <> String.duplicate("0123456789abcdef", 4)

    {:ok, proof} = AnchorHmac.sign(keyring, anchor, 1_800_000_000)
    assert :ok = AnchorHmac.verify(keyring, anchor, proof, 1_800_000_000)
  end

  test "mode other than exactly 0600 is refused", ctx do
    for mode <- [0o644, 0o640, 0o400, 0o777] do
      write_store(ctx.path, store(1, [active()]), mode)
      assert {:error, :keyring_mode_not_600} = KeyringStore.load(ctx.path, init_epoch_floor: true)
    end
  end

  test "relative path, symlink, and missing file fail closed", ctx do
    assert {:error, :keyring_path_not_absolute} = KeyringStore.load("relative.json")
    assert {:error, :keyring_unreadable} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    write_store(ctx.path, store(1, [active()]))
    link = Path.join(ctx.dir, "link.json")
    File.ln_s!(ctx.path, link)
    assert {:error, :keyring_not_regular_file} = KeyringStore.load(link)
  end

  test "malformed stores fail closed with no key echo", ctx do
    cases = [
      {"not json", :keyring_malformed},
      {store(1, []), :keyring_malformed},
      {Jason.encode!(%{"version" => 2, "epoch" => 1, "keys" => [active()]}),
       :keyring_version_unsupported},
      {store(0, [active()]), :keyring_epoch_invalid},
      {store("1", [active()]), :keyring_epoch_invalid},
      {Jason.encode!(%{
         "version" => 1,
         "epoch" => 1,
         "keys" => [active()],
         "extra" => true
       }), :keyring_malformed},
      {store(1, [Map.put(active(), "surprise", 1)]), :invalid_key_entry},
      {store(1, [%{active() | "status" => "sleeping"}]), :invalid_key_entry},
      {store(1, [%{active() | "key_hex" => "zz"}]), :invalid_key_entry},
      {store(1, [%{active() | "key_hex" => String.duplicate("61", 16)}]), :key_too_short},
      {store(1, [active(), active()]), :duplicate_key_id},
      {store(1, [active(), active("fixture-b", @key_b_hex)]), :multiple_active_keys},
      {store(1, [Map.put(active(), "not_after", "soon")]), :invalid_key_window}
    ]

    for {contents, reason} <- cases do
      write_store(ctx.path, contents)
      assert {:error, ^reason} = KeyringStore.load(ctx.path, init_epoch_floor: true)
      refute inspect(KeyringStore.load(ctx.path, init_epoch_floor: true)) =~ @key_a_hex
    end
  end

  test "verify-only ring (no active key) loads; signing refuses downstream", ctx do
    retired = %{active() | "status" => "retired"}
    write_store(ctx.path, store(1, [retired]))

    assert {:ok, %{keyring: keyring}} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    anchor =
      "vaos-fleet-audit-anchor:v1:7:" <> String.duplicate("0123456789abcdef", 4)

    assert {:error, :no_active_key} = AnchorHmac.sign(keyring, anchor, 1_800_000_000)
  end

  test "epoch floor: advance persists, rollback is refused as stale", ctx do
    write_store(ctx.path, store(2, [active()]))
    assert {:ok, %{epoch: 2}} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    # Rotation/revocation provisioning raises the epoch.
    revoked = %{active() | "status" => "revoked"}
    write_store(ctx.path, store(3, [revoked, active("fixture-b", @key_b_hex)]))
    assert {:ok, %{epoch: 3}} = KeyringStore.load(ctx.path, init_epoch_floor: true)
    assert File.read!(ctx.path <> ".epoch") == "3\n"

    # A restored pre-revocation backup (epoch 2) must not
    # quietly restore the revoked key's verification.
    write_store(ctx.path, store(2, [active()]))
    assert {:error, :stale_epoch} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    # Same epoch as the floor still loads.
    write_store(ctx.path, store(3, [revoked, active("fixture-b", @key_b_hex)]))
    assert {:ok, %{epoch: 3}} = KeyringStore.load(ctx.path, init_epoch_floor: true)
  end

  test "tampered or loose epoch floor refuses instead of resetting", ctx do
    write_store(ctx.path, store(1, [active()]))
    floor = ctx.path <> ".epoch"

    File.write!(floor, "garbage\n")
    File.chmod!(floor, 0o600)
    assert {:error, :epoch_file_malformed} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    File.write!(floor, "1\n")
    File.chmod!(floor, 0o644)

    assert {:error, :epoch_file_mode_not_600} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)

    File.rm!(floor)
    File.ln_s!(ctx.path, floor)

    assert {:error, :epoch_file_not_regular_file} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)
  end

  test "explicit epoch_file option is honored", ctx do
    write_store(ctx.path, store(5, [active()]))
    floor = Path.join(ctx.dir, "elsewhere.epoch")

    assert {:ok, %{epoch: 5}} =
             KeyringStore.load(ctx.path, epoch_file: floor, init_epoch_floor: true)

    assert File.read!(floor) == "5\n"
    refute File.exists?(ctx.path <> ".epoch")

    assert {:error, :epoch_file_not_absolute} =
             KeyringStore.load(ctx.path, epoch_file: "relative.epoch")
  end

  test "absent epoch floor refuses without explicit init", ctx do
    write_store(ctx.path, store(1, [active()]))
    assert {:error, :epoch_floor_absent} = KeyringStore.load(ctx.path)
    refute File.exists?(ctx.path <> ".epoch")
  end

  test "duplicate JSON members are rejected, incl. contradictory status", ctx do
    dup =
      ~s({"version":1,"epoch":1,"epoch":2,"keys":[) <>
        Jason.encode!(active()) <> "]}"

    write_store(ctx.path, dup)

    assert {:error, :keyring_malformed} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)

    entry_dup =
      ~s({"key_id":"fixture-a","key_hex":") <>
        @key_a_hex <>
        ~s(","status":"revoked","status":"active"})

    write_store(ctx.path, ~s({"version":1,"epoch":1,"keys":[) <> entry_dup <> "]}")

    assert {:error, :keyring_malformed} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)
  end

  test "float version and control-char key_id fail closed", ctx do
    write_store(
      ctx.path,
      ~s({"version":1.0,"epoch":1,"keys":[) <> Jason.encode!(active()) <> "]}"
    )

    assert {:error, :keyring_version_unsupported} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)

    write_store(ctx.path, store(1, [active("bad id!")]))

    assert {:error, :invalid_key_entry} =
             KeyringStore.load(ctx.path, init_epoch_floor: true)
  end

  test "loaded entry inspect redacts key bytes", ctx do
    write_store(ctx.path, store(1, [active()]))
    {:ok, %{keyring: [entry]}} = KeyringStore.load(ctx.path, init_epoch_floor: true)
    refute inspect(entry) =~ String.duplicate("a", 32)
  end

  test "FIFO at keyring path refuses bounded, never hangs", ctx do
    {_, 0} = System.cmd("mkfifo", [ctx.path])
    File.chmod!(ctx.path, 0o600)

    {elapsed_us, result} =
      :timer.tc(fn -> KeyringStore.load(ctx.path, init_epoch_floor: true) end)

    assert {:error, :keyring_not_regular_file} = result
    assert elapsed_us < 5_000_000
  end

  test "competing epoch advances never regress the floor", ctx do
    # Separate immutable stores sharing one floor; assert the
    # floor immediately after the race (no repair load).
    floor = Path.join(ctx.dir, "shared.epoch")
    store2 = Path.join(ctx.dir, "store2.json")
    store3 = Path.join(ctx.dir, "store3.json")
    write_store(store2, store(2, [active()]))
    write_store(store3, store(3, [active()]))

    results =
      [store2, store3]
      |> Enum.map(fn path ->
        Task.async(fn -> KeyringStore.load(path, epoch_file: floor, init_epoch_floor: true) end)
      end)
      |> Enum.map(&Task.await/1)

    assert Enum.all?(results, &(match?({:ok, _}, &1) or &1 == {:error, :stale_epoch}))
    assert File.read!(floor) == "3\n"
  end

  test "post-lstat FIFO swap refuses bounded (keyring and floor)", ctx do
    write_store(ctx.path, store(1, [active()]))

    swap_to_fifo = fn path ->
      if String.ends_with?(path, ".json") do
        File.rm!(path)
        {_, 0} = System.cmd("mkfifo", [path])
        File.chmod!(path, 0o600)
      end
    end

    {elapsed_us, result} =
      :timer.tc(fn ->
        KeyringStore.load(ctx.path,
          init_epoch_floor: true,
          after_lstat_hook: swap_to_fifo
        )
      end)

    assert {:error, :keyring_unreadable} = result
    assert elapsed_us < 5_000_000

    # Floor leg: provision normally, then swap floor to FIFO
    # after its lstat on the next load.
    File.rm!(ctx.path)
    write_store(ctx.path, store(1, [active()]))
    assert {:ok, _} = KeyringStore.load(ctx.path, init_epoch_floor: true)

    swap_floor = fn path ->
      if String.ends_with?(path, ".epoch") do
        File.rm!(path)
        {_, 0} = System.cmd("mkfifo", [path])
        File.chmod!(path, 0o600)
      end
    end

    {elapsed_us, result} =
      :timer.tc(fn -> KeyringStore.load(ctx.path, after_lstat_hook: swap_floor) end)

    assert {:error, :epoch_file_unreadable} = result
    assert elapsed_us < 5_000_000
    refute File.exists?(ctx.path <> ".epoch.lock")
  end

  test "injected persistence faults refuse without successful load", ctx do
    write_store(ctx.path, store(1, [active()]))
    assert {:ok, _} = KeyringStore.load(ctx.path, init_epoch_floor: true)
    write_store(ctx.path, store(2, [active()]))

    for point <- [:after_tmp_sync, :before_rename] do
      assert {:error, :epoch_file_unwritable} =
               KeyringStore.load(ctx.path,
                 epoch_fault_hook: fn p -> if p == point, do: :error, else: :ok end
               )

      # Floor unchanged, lock released, no tmp litter.
      assert File.read!(ctx.path <> ".epoch") == "1\n"
      refute File.exists?(ctx.path <> ".epoch.lock")
      assert Path.wildcard(ctx.path <> ".epoch.tmp.*") == []
    end

    # After-rename fault: load refuses; floor already advanced
    # (monotonic, safe direction), next clean load succeeds.
    assert {:error, :epoch_file_unwritable} =
             KeyringStore.load(ctx.path,
               epoch_fault_hook: fn p -> if p == :after_rename, do: :error, else: :ok end
             )

    assert File.read!(ctx.path <> ".epoch") == "2\n"
    assert {:ok, %{epoch: 2}} = KeyringStore.load(ctx.path)
  end

  test "held epoch lock refuses bounded instead of hanging", ctx do
    write_store(ctx.path, store(1, [active()]))
    assert {:ok, _} = KeyringStore.load(ctx.path, init_epoch_floor: true)
    File.write!(ctx.path <> ".epoch.lock", "")
    on_exit(fn -> File.rm(ctx.path <> ".epoch.lock") end)

    {elapsed_us, result} = :timer.tc(fn -> KeyringStore.load(ctx.path) end)
    assert {:error, :epoch_lock_held} = result
    assert elapsed_us < 5_000_000
  end

  test "unwritable floor location fails closed, no successful load", ctx do
    # Floor under a regular file: lock/floor creation cannot
    # succeed (ENOTDIR even for root), load must refuse.
    write_store(ctx.path, store(1, [active()]))
    blocker = Path.join(ctx.dir, "blocker")
    File.write!(blocker, "x")

    assert {:error, _reason} =
             KeyringStore.load(ctx.path,
               epoch_file: Path.join(blocker, "floor.epoch"),
               init_epoch_floor: true
             )
  end
end
