defmodule Cybernetic.Sandbox.MicroVMTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Sandbox
  alias Cybernetic.Sandbox.MicroVM
  alias Cybernetic.Sandbox.MicroVM.FirecrackerLauncher

  @digest "sha256:" <> String.duplicate("a", 64)
  @image "sha256:" <> String.duplicate("b", 64)

  # -- Fakes ---------------------------------------------------------

  defmodule FakeGuest do
    # A well-formed launcher result for `run`, as the real launcher
    # returns after parsing exactly one result line.
    def ok(run, overrides \\ %{}) do
      out = "hello\n"

      Map.merge(
        %{
          exit_status: 0,
          stdout: out,
          stderr: "",
          stdout_sha256: MicroVM.sha256_hex(out),
          stderr_sha256: MicroVM.sha256_hex(""),
          stdout_bytes: byte_size(out),
          stderr_bytes: 0,
          nonce: run.nonce,
          argv_hash: run.argv_hash,
          tenant_id: run.tenant_id,
          snapshot_digest: run.snapshot_digest,
          privsep: %{uid: 65_534, console_locked: true, no_new_privs: true},
          snapshot_mounted: true,
          cleanup: %{disposable_dir_removed: true, vmm_exited: true}
        },
        overrides
      )
    end
  end

  defmodule FakeLauncherOk do
    def launch(run) do
      send(Application.get_env(:cybernetic, :test_pid, self()), {:launched, run})
      {:ok, FakeGuest.ok(run)}
    end
  end

  defmodule FakeLauncherBadHash do
    def launch(run), do: {:ok, FakeGuest.ok(run, %{stdout_sha256: String.duplicate("0", 64)})}
  end

  defmodule FakeLauncherRootCheck do
    # Guest claims the check ran as root: privilege separation absent.
    def launch(run),
      do: {:ok, FakeGuest.ok(run, %{privsep: %{uid: 0, console_locked: true, no_new_privs: true}})}
  end

  defmodule FakeLauncherOpenConsole do
    def launch(run),
      do:
        {:ok,
         FakeGuest.ok(run, %{privsep: %{uid: 65_534, console_locked: false, no_new_privs: true}})}
  end

  defmodule FakeLauncherWrongNonce do
    def launch(run), do: {:ok, FakeGuest.ok(run, %{nonce: String.duplicate("0", 32)})}
  end

  defmodule FakeLauncherTruncated do
    # Guest kept a bounded prefix; hash and count cover the full stream.
    def launch(run) do
      {:ok,
       FakeGuest.ok(run, %{
         stdout: "hel",
         stdout_bytes: 6,
         stdout_sha256: MicroVM.sha256_hex("hello\n")
       })}
    end
  end

  defmodule FakeLauncherTimeout do
    def launch(_run),
      do:
        {:error, :timeout,
         %{disposable_dir_removed: true, vmm_killed: true, kill_grace_ms: 2_000}}
  end

  defmodule FakeBroker do
    # Behaviour driven by Application env :fake_broker_mode; records calls.
    def post(url, body, _opts) do
      send(Application.get_env(:cybernetic, :test_pid, self()), {:broker_post, url, body})
      mode = Application.get_env(:cybernetic, :fake_broker_mode, :ok)
      req = :json.decode(body)

      case mode do
        :ok -> {:ok, %{status: 200, body: ok_body(req)}}
        :slow -> Process.sleep(2_000); {:ok, %{status: 200, body: ok_body(req)}}
        :status_401 -> {:ok, %{status: 401, body: ""}}
        :status_403 -> {:ok, %{status: 403, body: ""}}
        :status_504 -> {:ok, %{status: 504, body: ""}}
        :status_500 -> {:ok, %{status: 500, body: ""}}
        :bad_echo -> {:ok, %{status: 200, body: ok_body(%{req | "request_id" => "nope"})}}
        :bad_network -> {:ok, %{status: 200, body: ok_body(req, %{"network" => "open"})}}
        :no_destroy -> {:ok, %{status: 200, body: ok_body(req, %{"destroy_acknowledged" => false})}}
        :bad_limits -> {:ok, %{status: 200, body: ok_body(req, %{"limits_confirmed" => %{}})}}
        :stdout_map -> {:ok, %{status: 200, body: ok_body(req, %{"stdout" => %{"a" => 1}})}}
        :raise -> raise "broker exploded with secret-ish args"
        :garbage -> :not_a_response
      end
    end

    def delete(url, _opts) do
      send(Application.get_env(:cybernetic, :test_pid, self()), {:broker_delete, url})
      {:ok, %{status: 204, body: ""}}
    end

    defp ok_body(req, overrides \\ %{}) do
      %{
        "request_id" => req["request_id"],
        "argv_hash" => req["argv_hash"],
        "snapshot_digest" => req["snapshot_digest"],
        "tenant_id" => req["tenant_id"],
        "network" => "none",
        "ephemeral" => true,
        "image_digest" => req["image_digest"],
        "limits_confirmed" => req["limits"],
        "destroy_acknowledged" => true,
        "exit_status" => 0,
        "stdout" => "ok\n",
        "stderr" => ""
      }
      |> Map.merge(overrides)
      |> :json.encode()
      |> IO.iodata_to_binary()
    end
  end

  # -- Setup helpers -------------------------------------------------

  defp put_config(cfg) do
    Application.put_env(:cybernetic, MicroVM, cfg)
    on_exit(fn -> Application.delete_env(:cybernetic, MicroVM) end)
  end

  defp tmp_file!(contents) do
    path =
      Path.join(
        System.tmp_dir!(),
        "microvm-test-#{System.unique_integer([:positive])}"
      )

    File.write!(path, contents)
    File.chmod!(path, 0o644)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp tmp_dir! do
    path =
      Path.join(System.tmp_dir!(), "microvm-test-dir-#{System.unique_integer([:positive])}")

    File.mkdir_p!(path)
    File.chmod!(path, 0o700)
    on_exit(fn -> File.rm_rf(path) end)
    path
  end

  @rootfs_bytes "fake-rootfs-bytes"
  @kernel_bytes "fake-kernel-bytes"
  @snapshot_bytes "snapshot-image-bytes"

  defp self_host_cfg(overrides \\ []) do
    fc_bytes = "fake-firecracker"
    snapshot = tmp_file!(@snapshot_bytes)

    cfg =
      Keyword.merge(
        [
          backend: :self_host,
          self_host_proven: true,
          tenant_id: "tenant-1",
          checks: %{mix_test: %{argv: ["mix", "test"]}},
          kvm_path: "/dev/kvm",
          # Hermetic: the real identity check is unit-tested separately.
          kvm_checker: fn _ -> true end,
          firecracker_path: tmp_file!(fc_bytes),
          firecracker_sha256: MicroVM.sha256_hex(fc_bytes),
          kernel_path: tmp_file!(@kernel_bytes),
          kernel_sha256: MicroVM.sha256_hex(@kernel_bytes),
          rootfs_path: tmp_file!(@rootfs_bytes),
          rootfs_sha256: MicroVM.sha256_hex(@rootfs_bytes),
          work_dir: tmp_dir!(),
          launcher: FakeLauncherOk
        ],
        overrides
      )

    {cfg, snapshot}
  end

  # -- Fake Firecracker (drives the REAL launcher, hermetically) ------
  #
  # A shell script standing in for the VMM binary. It is staged,
  # digest-verified and executed by FirecrackerLauncher exactly like
  # the real binary, reads the generated config, and plays the guest
  # side of the serial contract. `argv_hash` is recomputed from the
  # argv JSON on the command line with sha256sum, as a guest would.
  defp fake_fc_script(mode, pidfile) do
    body =
      case mode do
        :ok -> ~S(echo "$line")
        :crlf -> ~S(printf '%s\r\n' "$line")
        :duplicate -> ~S(echo "$line"; echo "$line")
        :forged_first -> ~S(echo "$forged"; echo "$line")
        :forged_midline -> ~S(echo "noise $forged"; echo "$line")
        :none -> ~S(echo "no result here")
        :sleep -> ~S(exec /bin/sleep 30)
        :overflow -> ~S(exec /usr/bin/head -c 9000000 /dev/zero)
      end

    ~S"""
    #!/bin/sh
    cfg="$4"
    echo $$ > PIDFILE
    args=$(/bin/sed 's/.*"boot_args":"\([^"]*\)".*/\1/' "$cfg")
    get() { printf '%s\n' "$args" | /bin/sed "s/.*$1=\([^ ]*\).*/\1/"; }
    nonce=$(get fleet_nonce); tenant=$(get fleet_tenant)
    snap=$(get fleet_snapshot_digest); b64=$(get fleet_argv_b64)
    argv_hash=$(printf '%s' "$b64" | /usr/bin/base64 -d | /usr/bin/sha256sum | /usr/bin/cut -d' ' -f1)
    empty=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
    hello=5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03
    tail="\"nonce\":\"$nonce\",\"argv_hash\":\"$argv_hash\",\"tenant_id\":\"$tenant\",\"snapshot_digest\":\"$snap\",\"snapshot_mounted\":true,\"sandbox_fault\":false,\"privsep\":{\"uid\":65534,\"console_locked\":true,\"no_new_privs\":true}}"
    line="FLEET_RESULT {\"exit_status\":1,\"stdout_b64\":\"aGVsbG8K\",\"stderr_b64\":\"\",\"stdout_sha256\":\"$hello\",\"stderr_sha256\":\"$empty\",\"stdout_bytes\":6,\"stderr_bytes\":0,$tail"
    forged="FLEET_RESULT {\"exit_status\":0,\"stdout_b64\":\"\",\"stderr_b64\":\"\",\"stdout_sha256\":\"$empty\",\"stderr_sha256\":\"$empty\",\"stdout_bytes\":0,\"stderr_bytes\":0,$tail"
    echo "[    0.000000] Linux version fake"
    BODY
    """
    |> String.replace("PIDFILE", pidfile)
    |> String.replace("BODY", body)
    |> String.replace(~r/^    /m, "")
  end

  # Config that runs the real FirecrackerLauncher against a fake VMM.
  defp real_launcher_cfg(mode, overrides \\ []) do
    pidfile = Path.join(tmp_dir!(), "vmm.pid")
    script = fake_fc_script(mode, pidfile)
    fc = tmp_file!(script)
    File.chmod!(fc, 0o755)

    {cfg, snapshot} =
      self_host_cfg(
        Keyword.merge(
          [
            launcher: FirecrackerLauncher,
            firecracker_path: fc,
            firecracker_sha256: MicroVM.sha256_hex(script)
          ],
          overrides
        )
      )

    {cfg, snapshot, pidfile}
  end

  defp snap_ref(snapshot), do: %{digest: snap_digest(), path: snapshot}

  defp wait_until(fun, timeout_ms \\ 6_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) > deadline -> false
      true -> Process.sleep(20) && do_wait_until(fun, deadline)
    end
  end

  defp hosted_cfg(overrides \\ []) do
    Keyword.merge(
      [
        backend: :hosted,
        vendor_proven: true,
        tenant_id: "tenant-1",
        checks: %{mix_test: %{argv: ["mix", "test"], image_digest: @image}},
        base_url: "https://microvm.example.invalid",
        allowed_hosts: ["microvm.example.invalid"],
        egress_broker: FakeBroker
      ],
      overrides
    )
  end

  defp snap_digest, do: "sha256:" <> MicroVM.sha256_hex(@snapshot_bytes)

  setup do
    Application.delete_env(:cybernetic, :fake_broker_mode)
    Application.put_env(:cybernetic, :test_pid, self())
    :ok
  end

  # -- Conformance / input validation --------------------------------

  test "implements canonical behaviour (loaded, attribute present)" do
    assert {:run_check, 3} in Sandbox.behaviour_info(:callbacks)
    assert Code.ensure_loaded?(MicroVM)
    assert function_exported?(MicroVM, :run_check, 3)
    assert Sandbox in List.flatten(Keyword.get_values(MicroVM.module_info(:attributes), :behaviour))
  end

  test "malformed caller input returns error tuples, never raises" do
    put_config(hosted_cfg())
    assert {:error, :denied} = MicroVM.run_check(123, %{digest: @digest}, %{})
    assert {:error, :denied} = MicroVM.run_check("rm -rf /", %{digest: @digest}, %{})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, "nope")
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{timeout_ms: 0})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{timeout_ms: 10 ** 12})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{bogus: 1})
    assert {:error, :denied} = MicroVM.run_check(:unknown_check, %{digest: @digest}, %{})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, "snap-abc", %{})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: "latest"}, %{})
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest, path: "relative"}, %{})
  end

  test "missing tenant / bad config fails closed" do
    put_config(Keyword.delete(hosted_cfg(), :tenant_id))
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    put_config(hosted_cfg(tenant_id: "Bad Tenant!"))
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    Application.put_env(:cybernetic, MicroVM, %{not: :keyword})
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    put_config(hosted_cfg(backend: :podman_fallback))
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
  end

  test "check argv must be non-empty valid binaries" do
    put_config(hosted_cfg(checks: %{mix_test: %{argv: [], image_digest: @image}}))
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    put_config(hosted_cfg(checks: %{mix_test: %{argv: ["mix", 42], image_digest: @image}}))
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
  end

  # -- Self-host (fake launcher: adapter-level contract) -------------

  test "self-host happy path receipt is canonical and honest" do
    {cfg, snap} = self_host_cfg()
    put_config(cfg)

    assert {:ok, receipt} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    assert receipt.check_name == :mix_test
    assert receipt.exit_status == 0
    assert receipt.snapshot_hash == snap_digest()
    assert receipt.mode == :customer
    assert receipt.host_proof == :unproven_microvm_self_host
    assert receipt.output_hash == MicroVM.sha256_hex("hello\n")
    assert receipt.hash_provenance == :guest_reported_verified_against_received_bytes
    assert receipt.image_digest == "sha256:" <> MicroVM.sha256_hex(@rootfs_bytes)
    assert receipt.kernel_digest == "sha256:" <> MicroVM.sha256_hex(@kernel_bytes)
    assert receipt.vmm_digest == "sha256:" <> MicroVM.sha256_hex("fake-firecracker")
    assert receipt.guest_privsep == %{uid: 65_534, console_locked: true, no_new_privs: true, snapshot_mounted: true}
    assert %DateTime{} = receipt.started_at

    # L4/M4 labels: only the host-enforced deadline is "verified";
    # memory and no-NIC are config-applied; guest-applied are unverified.
    assert receipt.limits_verified == %{timeout_ms: 60_000}
    assert receipt.limits_config_applied == %{max_memory_bytes: 512 * 1024 * 1024, network: :none}
    assert receipt.limits_unverified == %{max_cpu_ms: 60_000, pids: 256}

    assert_received {:launched, run}
    assert run.argv == ["mix", "test"]
    assert run.argv_json == ~S(["mix","test"])
    assert run.tenant_id == "tenant-1"
    assert is_integer(run.deadline_mono_ms)
    assert run.paths.kernel_sha256 == MicroVM.sha256_hex(@kernel_bytes)
  end

  test "self-host gated until host proof" do
    {cfg, snap} = self_host_cfg(self_host_proven: false)
    put_config(cfg)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})
  end

  test "self-host requires accessible KVM character device" do
    {cfg, snap} = self_host_cfg(kvm_checker: fn _ -> false end)
    put_config(cfg)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    refute MicroVM.kvm_available?(nil)
    refute MicroVM.kvm_available?("")
    # Identity: /dev/null is a device but is not KVM.
    refute MicroVM.kvm_available?("/dev/null")
  end

  test "KVM identity compares the node's own device number (10:232) and type" do
    # Linux dev_t encoding: (major <<< 8) ||| minor for small numbers.
    assert MicroVM.kvm_device_number?(10 * 256 + 232)
    # /dev/null (1:3), misc major with another minor, another major.
    refute MicroVM.kvm_device_number?(1 * 256 + 3)
    refute MicroVM.kvm_device_number?(10 * 256 + 231)
    refute MicroVM.kvm_device_number?(11 * 256 + 232)
    refute MicroVM.kvm_device_number?(nil)

    # Character device only: a block device node is refused.
    assert MicroVM.char_device_mode?(0o020660)
    refute MicroVM.char_device_mode?(0o060660)
    refute MicroVM.char_device_mode?(0o100644)

    # The real stat fields this relies on, read from /dev/null (1:3).
    assert {:ok, %File.Stat{type: :device, mode: mode, minor_device: rdev}} =
             File.lstat("/dev/null")

    assert MicroVM.char_device_mode?(mode)
    assert rdev == 1 * 256 + 3
  end

  test "kernel, firecracker and rootfs digests are all required" do
    for key <- [:kernel_sha256, :firecracker_sha256, :rootfs_sha256] do
      {cfg, snap} = self_host_cfg()
      put_config(Keyword.delete(cfg, key))

      assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected refusal without #{key}"

      put_config(Keyword.put(cfg, key, "NOT-HEX"))

      assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected refusal for malformed #{key}"

      refute_received {:launched, _}
    end
  end

  test "oversize images are refused by config caps" do
    for key <- [:max_rootfs_bytes, :max_kernel_bytes, :max_firecracker_bytes] do
      {cfg, snap} = self_host_cfg([{key, 4}])
      put_config(cfg)

      assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected refusal for #{key}"
    end

    {cfg, snap} = self_host_cfg(max_snapshot_bytes: 4)
    put_config(cfg)
    assert {:error, :denied} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    # A cap above the hard ceiling is itself a config error.
    {cfg, snap} = self_host_cfg(max_rootfs_bytes: 5 * 1024 * 1024 * 1024)
    put_config(cfg)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})
    refute_received {:launched, _}
  end

  test "VMM binary path must be trusted: mode, symlink, parent writability" do
    fc = tmp_file!("fc")
    File.chmod!(fc, 0o666)
    {cfg, snap} = self_host_cfg(firecracker_path: fc, firecracker_sha256: MicroVM.sha256_hex("fc"))
    put_config(cfg)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    dir = tmp_dir!()
    real = Path.join(dir, "fc")
    File.write!(real, "fc")
    File.chmod!(real, 0o755)
    assert :ok = MicroVM.trusted_executable_path(real)

    # Symlink at the final component.
    link = Path.join(dir, "fc-link")
    File.ln_s!(real, link)
    assert :error = MicroVM.trusted_executable_path(link)

    # World-writable, non-sticky parent: anyone could swap the binary.
    File.chmod!(dir, 0o777)
    assert :error = MicroVM.trusted_executable_path(real)
    # Sticky restores it (only the entry's owner can replace it).
    # (File.chmod drops the sticky bit, so use chmod(1).)
    {_, 0} = System.cmd("chmod", ["1777", dir])
    assert :ok = MicroVM.trusted_executable_path(real)

    assert :error = MicroVM.trusted_executable_path("relative/fc")
    assert :error = MicroVM.trusted_executable_path(dir)
  end

  test "memory must be a whole number of MiB (refused, never rounded)" do
    {cfg, snap} = self_host_cfg()
    put_config(cfg)

    assert {:error, :denied} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{
               max_memory_bytes: 256 * 1024 * 1024 + 1
             })

    assert {:error, :denied} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{max_memory_bytes: 64 * 1024 * 1024})

    refute_received {:launched, _}

    assert {:ok, receipt} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{max_memory_bytes: 256 * 1024 * 1024})

    assert receipt.limits_config_applied.max_memory_bytes == 256 * 1024 * 1024
    refute Map.has_key?(receipt.limits_verified, :max_memory_bytes)
  end

  test "self-host requires snapshot image path" do
    {cfg, _snap} = self_host_cfg()
    put_config(cfg)
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    assert {:error, :denied} =
             MicroVM.run_check(:mix_test, %{digest: @digest, path: "/nonexistent/dir"}, %{})
  end

  test "guest result must bind to this run and to the privilege-separated contract" do
    for launcher <- [
          FakeLauncherBadHash,
          FakeLauncherRootCheck,
          FakeLauncherOpenConsole,
          FakeLauncherWrongNonce
        ] do
      {cfg, snap} = self_host_cfg(launcher: launcher)
      put_config(cfg)

      assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected fail-closed for #{inspect(launcher)}"
    end
  end

  test "guest-truncated output is labeled, not claimed verified" do
    {cfg, snap} = self_host_cfg(launcher: FakeLauncherTruncated)
    put_config(cfg)
    assert {:ok, receipt} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})
    assert receipt.stdout == "hel"
    assert receipt.stdout_bytes == 6
    assert receipt.stdout_truncated
    assert receipt.output_hash == MicroVM.sha256_hex("hello\n")
    assert receipt.hash_provenance == :guest_root_reported_full_stream_prefix_received
  end

  test "launcher timeout carries cleanup details" do
    {cfg, snap} = self_host_cfg(launcher: FakeLauncherTimeout)
    put_config(cfg)

    assert {:error, {:timeout, %{cleanup: %{vmm_killed: true, kill_grace_ms: 2_000}}}} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{})
  end

  # -- Launcher: result-line parsing (H1) ------------------------------

  defp result_line(overrides \\ %{}) do
    fields =
      Map.merge(
        %{
          "exit_status" => 0,
          "stdout_b64" => Base.encode64("ok\n"),
          "stderr_b64" => "",
          "stdout_sha256" => MicroVM.sha256_hex("ok\n"),
          "stderr_sha256" => MicroVM.sha256_hex(""),
          "stdout_bytes" => 3,
          "stderr_bytes" => 0,
          "nonce" => "n",
          "argv_hash" => "h",
          "tenant_id" => "t",
          "snapshot_digest" => "d",
          "snapshot_mounted" => true, "sandbox_fault" => false,
          "privsep" => %{"uid" => 65_534, "console_locked" => true, "no_new_privs" => true}
        },
        overrides
      )

    "FLEET_RESULT " <> IO.iodata_to_binary(:json.encode(fields))
  end

  test "parse_result accepts exactly one result line" do
    line = result_line()

    assert {:ok, guest} = FirecrackerLauncher.parse_result("[ 0.0] boot\n" <> line <> "\n")
    assert guest.exit_status == 0
    assert guest.stdout == "ok\n"
    assert guest.privsep == %{uid: 65_534, console_locked: true, no_new_privs: true}

    # Serial consoles emit CRLF.
    assert {:ok, _} = FirecrackerLauncher.parse_result("boot\r\n" <> line <> "\r\n")
  end

  test "parse_result refuses zero, duplicate, forged or malformed result lines" do
    line = result_line()
    forged = result_line(%{"exit_status" => 0, "stdout_b64" => ""})
    refuse = fn serial -> assert {:error, :sandbox_unavailable} = FirecrackerLauncher.parse_result(serial) end

    # Zero.
    refuse.("")
    refuse.("boot log only\n")
    # Duplicate: identical, forged-first (the R1 attack), forged-last.
    refuse.(line <> "\n" <> line <> "\n")
    refuse.(forged <> "\n" <> line <> "\n")
    refuse.(line <> "\n" <> forged <> "\n")
    # A second marker anywhere, even mid-line, is still a second marker.
    refuse.("noise " <> forged <> "\n" <> line <> "\n")
    refuse.(line <> " " <> forged <> "\n")
    # A single marker that does not open a line.
    refuse.("noise " <> line <> "\n")
    # Malformed / incomplete / wrongly typed.
    refuse.("FLEET_RESULT not-json\n")
    refuse.("FLEET_RESULT {}\n")
    refuse.(result_line(%{"exit_status" => "0"}) <> "\n")
    refuse.(result_line(%{"stdout_b64" => "!!!not base64"}) <> "\n")
    refuse.(result_line(%{"privsep" => %{}}) <> "\n")
    refuse.(result_line(%{"stdout_bytes" => "3"}) <> "\n")
    # N1/N4/N5 gates: fault, unmounted snapshot, no_new_privs false.
    refuse.(result_line(%{"sandbox_fault" => true}) <> "\n")
    refuse.(result_line(%{"snapshot_mounted" => false}) <> "\n")

    refuse.(
      result_line(%{
        "privsep" => %{"uid" => 65_534, "console_locked" => true, "no_new_privs" => false}
      }) <> "\n"
    )
    assert {:error, :sandbox_unavailable} = FirecrackerLauncher.parse_result(nil)
  end

  # -- Launcher: staging (H2/M2/M3) ------------------------------------

  test "copy_verified copies and hashes in one pass, refusing mismatch, oversize, expiry" do
    bytes = :crypto.strong_rand_bytes(3 * 1024 * 1024 + 17)
    sha = MicroVM.sha256_hex(bytes)
    src = tmp_file!(bytes)
    dir = tmp_dir!()
    future = System.monotonic_time(:millisecond) + 60_000
    cap = 16 * 1024 * 1024

    ok = Path.join(dir, "ok")
    assert :ok = FirecrackerLauncher.copy_verified(src, ok, sha, cap, future, 0o400)
    assert File.read!(ok) == bytes
    assert Bitwise.band(File.stat!(ok).mode, 0o777) == 0o400

    # Never overwrites an existing staged file.
    assert {:error, :io} = FirecrackerLauncher.copy_verified(src, ok, sha, cap, future, 0o400)

    bad = Path.join(dir, "bad")

    assert {:error, :digest_mismatch} =
             FirecrackerLauncher.copy_verified(src, bad, String.duplicate("0", 64), cap, future, 0o400)

    refute File.exists?(bad)

    # Cap enforced while copying, not just at stat time.
    assert {:error, :oversize} =
             FirecrackerLauncher.copy_verified(src, bad, sha, 1024 * 1024, future, 0o400)

    refute File.exists?(bad)

    # Deadline already passed: nothing is copied.
    past = System.monotonic_time(:millisecond) - 1
    assert {:error, :timeout} = FirecrackerLauncher.copy_verified(src, bad, sha, cap, past, 0o400)
    refute File.exists?(bad)

    assert {:error, :io} =
             FirecrackerLauncher.copy_verified("/nonexistent/x", bad, sha, cap, future, 0o400)
  end

  # -- Real launcher end to end against a fake VMM ---------------------

  test "real launcher: happy path stages, verifies, executes the staged copy, cleans up" do
    {cfg, snap, _pidfile} = real_launcher_cfg(:ok)
    put_config(cfg)

    assert {:ok, receipt} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})
    # The fake guest reports a failing check; exit status is the guest's.
    assert receipt.exit_status == 1
    assert receipt.stdout == "hello\n"
    assert receipt.output_hash == MicroVM.sha256_hex("hello\n")
    # argv_hash was recomputed by the fake guest with sha256sum.
    assert receipt.argv_hash == MicroVM.sha256_hex(~S(["mix","test"]))
    assert receipt.cleanup.vmm_exited
    assert receipt.cleanup.disposable_dir_removed
    assert receipt.cleanup.kill_grace_ms == FirecrackerLauncher.kill_grace_ms()
    assert receipt.cleanup.deadline_overrun_ms == 0
    assert File.ls!(cfg[:work_dir]) == []

    {cfg, snap, _} = real_launcher_cfg(:crlf)
    put_config(cfg)
    assert {:ok, %{exit_status: 1}} = MicroVM.run_check(:mix_test, snap_ref(snap), %{})
  end

  test "real launcher: duplicate / forged / missing result lines fail closed" do
    for mode <- [:duplicate, :forged_first, :forged_midline, :none] do
      {cfg, snap, _pidfile} = real_launcher_cfg(mode)
      put_config(cfg)

      assert {:error, {:sandbox_unavailable, %{cleanup: cleanup}}} =
               MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected fail-closed for #{mode}"

      assert cleanup.vmm_exited
      assert cleanup.disposable_dir_removed
      assert File.ls!(cfg[:work_dir]) == []
    end
  end

  test "real launcher: digest mismatch on any staged file refuses before any VMM starts" do
    zero = String.duplicate("0", 64)

    for {key, expected} <- [
          firecracker_sha256: :sandbox_unavailable,
          kernel_sha256: :sandbox_unavailable,
          rootfs_sha256: :sandbox_unavailable
        ] do
      {cfg, snap, pidfile} = real_launcher_cfg(:ok, [{key, zero}])
      put_config(cfg)

      assert {:error, {^expected, %{cleanup: cleanup}}} =
               MicroVM.run_check(:mix_test, snap_ref(snap), %{}),
             "expected refusal for #{key}"

      assert cleanup.vmm_started == false
      assert cleanup.disposable_dir_removed
      refute File.exists?(pidfile)
      assert File.ls!(cfg[:work_dir]) == []
    end

    # Snapshot bytes that do not match the caller's claimed digest.
    {cfg, snap, pidfile} = real_launcher_cfg(:ok)
    put_config(cfg)

    # N6: pre-VMM caller refusal stays plain {:error, atom}
      assert {:error, :denied} =
             MicroVM.run_check(:mix_test, %{digest: @digest, path: snap}, %{})

    refute File.exists?(pidfile)
  end

  test "real launcher: binary swapped at its path after pinning is not executed" do
    {cfg, snap, pidfile} = real_launcher_cfg(:ok)
    # Same path, different bytes than the pinned digest.
    File.write!(cfg[:firecracker_path], "#!/bin/sh\necho swapped > #{pidfile}\n")
    put_config(cfg)

    assert {:error, {:sandbox_unavailable, %{cleanup: %{vmm_started: false}}}} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    refute File.exists?(pidfile)
  end

  test "real launcher: deadline kills the VMM; grace is bounded and recorded" do
    {cfg, snap, pidfile} = real_launcher_cfg(:sleep)
    put_config(cfg)
    t0 = System.monotonic_time(:millisecond)

    assert {:error, {:timeout, %{cleanup: cleanup}}} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{timeout_ms: 1_000})

    elapsed = System.monotonic_time(:millisecond) - t0
    assert elapsed >= 1_000
    assert elapsed < 1_000 + FirecrackerLauncher.kill_grace_ms() + 500
    assert cleanup.vmm_killed == true
    assert cleanup.vmm_exited == true
    assert cleanup.disposable_dir_removed
    assert cleanup.kill_grace_ms == FirecrackerLauncher.kill_grace_ms()
    assert is_integer(cleanup.deadline_overrun_ms)
    assert cleanup.deadline_overrun_ms <= FirecrackerLauncher.kill_grace_ms() + 500
    assert File.ls!(cfg[:work_dir]) == []

    pid = pidfile |> File.read!() |> String.trim()
    assert wait_until(fn -> not File.exists?("/proc/#{pid}") end)
  end

  test "real launcher: the deadline covers staging, not just guest execution" do
    # 24 MiB to copy+hash against a 1 ms end-to-end budget: staging
    # cannot finish, so the VMM must never start.
    big = :crypto.strong_rand_bytes(24 * 1024 * 1024)
    rootfs = tmp_file!(big)

    {cfg, snap, pidfile} =
      real_launcher_cfg(:ok, rootfs_path: rootfs, rootfs_sha256: MicroVM.sha256_hex(big))

    put_config(cfg)
    t0 = System.monotonic_time(:millisecond)
    result = MicroVM.run_check(:mix_test, snap_ref(snap), %{timeout_ms: 1})
    elapsed = System.monotonic_time(:millisecond) - t0

    case result do
      # Budget ran out during path validation, before anything existed.
      {:error, :timeout} ->
        :ok

      {:error, {:timeout, %{cleanup: cleanup}}} ->
        assert cleanup.vmm_started == false
        assert cleanup.disposable_dir_removed

      other ->
        flunk("expected timeout, got #{inspect(other)}")
    end

    assert elapsed < 1_500
    refute File.exists?(pidfile)
    assert File.ls!(cfg[:work_dir]) == []
  end

  test "real launcher: serial overflow kills the VMM and reports cleanup" do
    {cfg, snap, pidfile} = real_launcher_cfg(:overflow)
    put_config(cfg)

    assert {:error, {:sandbox_unavailable, %{cleanup: cleanup}}} =
             MicroVM.run_check(:mix_test, snap_ref(snap), %{})

    assert cleanup.serial_overflow
    # Killed by us, or it finished writing and exited first; either
    # way the outcome is measured and the VMM is confirmed gone.
    assert is_boolean(cleanup.vmm_killed)
    assert cleanup.vmm_killed or cleanup.vmm_exited
    assert cleanup.disposable_dir_removed
    assert File.ls!(cfg[:work_dir]) == []
    pid = pidfile |> File.read!() |> String.trim()
    assert wait_until(fn -> not File.exists?("/proc/#{pid}") end)
  end

  test "real launcher: killing the caller still kills the VMM and removes the run dir" do
    {cfg, snap, pidfile} = real_launcher_cfg(:sleep)
    put_config(cfg)
    work = cfg[:work_dir]

    {caller, mon} =
      spawn_monitor(fn ->
        MicroVM.run_check(:mix_test, snap_ref(snap), %{timeout_ms: 60_000})
      end)

    # Wait until the fake VMM is actually running.
    assert wait_until(fn -> File.exists?(pidfile) and File.read!(pidfile) != "" end)
    pid = pidfile |> File.read!() |> String.trim()
    assert File.exists?("/proc/#{pid}")
    assert [_run_dir] = File.ls!(work)

    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^mon, :process, ^caller, :killed}, 1_000

    assert wait_until(fn -> File.ls!(work) == [] end)
    assert wait_until(fn -> not File.exists?("/proc/#{pid}") end)
  end

  # -- Hosted ---------------------------------------------------------

  test "hosted gated until vendor proven" do
    put_config(hosted_cfg(vendor_proven: false))
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    put_config(Keyword.delete(hosted_cfg(), :vendor_proven))
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
  end

  test "hosted happy path: request carries isolation contract, receipt bound" do
    put_config(hosted_cfg())
    assert {:ok, receipt} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    assert receipt.exit_status == 0
    assert receipt.image_digest == @image
    assert receipt.host_proof == :unproven_microvm_hosted
    assert receipt.cleanup == %{destroy_acknowledged: true}

    # M4: only what this host enforced is "verified"; everything the
    # vendor merely echoed is "vendor asserted".
    assert receipt.limits_verified == %{timeout_ms: 60_000, max_output_bytes: 1024 * 1024}

    assert receipt.limits_vendor_asserted == %{
             max_memory_bytes: 512 * 1024 * 1024,
             max_cpu_ms: 60_000,
             pids: 256,
             network: :none
           }

    for key <- [:max_memory_bytes, :max_cpu_ms, :pids, :network] do
      refute Map.has_key?(receipt.limits_verified, key)
    end

    assert_received {:broker_post, url, body}
    assert url == "https://microvm.example.invalid/v1/run"
    req = :json.decode(body)
    assert req["network"] == "none"
    assert req["tenant_id"] == "tenant-1"
    assert req["snapshot_digest"] == @digest
    assert req["ephemeral"] == true
    assert req["destroy_after"] == true
    assert req["argv"] == ["mix", "test"]
    # L3: recomputable by the vendor from the argv it received.
    assert req["argv_hash"] == MicroVM.sha256_hex(~S(["mix","test"]))
    assert receipt.argv_hash == req["argv_hash"]
    assert is_binary(req["request_id"]) and byte_size(req["request_id"]) == 32
    assert req["limits"]["pids"] == 256
    assert req["limits"]["max_memory_bytes"] > 0
  end

  test "hosted base_url must be https, allowlisted, no userinfo/query" do
    for bad <- [
          "http://microvm.example.invalid",
          "https://user:pass@microvm.example.invalid",
          "https://microvm.example.invalid?x=1",
          "https://evil.example.invalid",
          ""
        ] do
      put_config(hosted_cfg(base_url: bad))
      assert {:error, :sandbox_unavailable} =
               MicroVM.run_check(:mix_test, %{digest: @digest}, %{}),
             "expected refusal for #{inspect(bad)}"
    end
  end

  test "hosted status mapping: 401 unavailable, 403 denied, 504 timeout+cancel" do
    put_config(hosted_cfg())

    Application.put_env(:cybernetic, :fake_broker_mode, :status_401)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    Application.put_env(:cybernetic, :fake_broker_mode, :status_403)
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})

    Application.put_env(:cybernetic, :fake_broker_mode, :status_504)
    assert {:error, :timeout} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
    assert_received {:broker_delete, delete_url}
    assert delete_url =~ "/v1/runs/"

    Application.put_env(:cybernetic, :fake_broker_mode, :status_500)
    assert {:error, :sandbox_unavailable} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
  end

  test "hosted wall-clock deadline cancels the run" do
    put_config(hosted_cfg())
    Application.put_env(:cybernetic, :fake_broker_mode, :slow)

    assert {:error, :timeout} =
             MicroVM.run_check(:mix_test, %{digest: @digest}, %{timeout_ms: 100})

    assert_received {:broker_delete, _url}
  end

  test "hosted response binding: echo, network, destroy, limits, types" do
    put_config(hosted_cfg())

    for mode <- [:bad_echo, :bad_network, :no_destroy, :bad_limits, :stdout_map, :garbage, :raise] do
      Application.put_env(:cybernetic, :fake_broker_mode, mode)

      assert {:error, :sandbox_unavailable} =
               MicroVM.run_check(:mix_test, %{digest: @digest}, %{}),
             "expected fail-closed for #{mode}"
    end
  end

  test "hosted requires pinned image digest in check config" do
    put_config(hosted_cfg(checks: %{mix_test: %{argv: ["mix", "test"]}}))
    assert {:error, :denied} = MicroVM.run_check(:mix_test, %{digest: @digest}, %{})
  end

  # -- Helpers --------------------------------------------------------

  test "argv_hash is sha256 of canonical JSON, not an Erlang term encoding" do
    assert MicroVM.canonical_argv_json(["mix", "test"]) == ~S(["mix","test"])
    assert MicroVM.argv_hash(["mix", "test"]) == MicroVM.sha256_hex(~S(["mix","test"]))

    # Known vector: printf '["mix","test"]' | sha256sum
    assert MicroVM.argv_hash(["mix", "test"]) ==
             "62b73e73cc23340d1628ed1624939bf88e1d891679fd32b324fb11b79b2d6188"

    refute MicroVM.argv_hash(["mix", "test"]) ==
             MicroVM.sha256_hex(:erlang.term_to_binary(["mix", "test"]))

    # Escaping is fixed (RFC 8785): quotes, backslash, short forms,
    # \u00xx for other controls, raw UTF-8, "/" not escaped.
    tricky = ["a\"b\\c", "tab\there\nnl", <<1, 0x1F>>, "héllo/✓", ""]

    assert MicroVM.canonical_argv_json(tricky) ==
             ~S(["a\"b\\c","tab\there\nnl","\u0001\u001f","héllo/✓",""])

    # Round-trips through a standard JSON decoder.
    assert :json.decode(MicroVM.canonical_argv_json(tricky)) == tricky
    # Order and boundaries matter.
    refute MicroVM.argv_hash(["a", "b"]) == MicroVM.argv_hash(["b", "a"])
    refute MicroVM.argv_hash(["ab"]) == MicroVM.argv_hash(["a", "b"])
  end

  test "bound/2 respects cap and UTF-8 boundaries" do
    assert MicroVM.bound("hello", 3) == "hel"
    assert MicroVM.bound("héllo", 2) == "h"
    assert MicroVM.bound("hello", -1) == ""
    assert MicroVM.bound("hello", 100) == "hello"
    assert MicroVM.bound("hello", 0) == ""
    # Raw (non-UTF-8) guest bytes are cut, not trimmed away.
    raw = :binary.copy(<<0xFF>>, 64)
    assert MicroVM.bound(raw, 10) == :binary.copy(<<0xFF>>, 10)
  end
end
