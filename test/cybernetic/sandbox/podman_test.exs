defmodule Cybernetic.Sandbox.PodmanTest.FakeRunner do
  @moduledoc false
  @behaviour Cybernetic.Sandbox.Podman.Runner

  def run(argv, _opts) do
    handler = Application.fetch_env!(:cybernetic, :sandbox_fake_handler)
    agent = Application.fetch_env!(:cybernetic, :sandbox_fake_calls)
    Agent.update(agent, &[argv | &1])
    handler.(argv)
  end
end

defmodule Cybernetic.Sandbox.PodmanTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Sandbox
  alias Cybernetic.Sandbox.Podman
  alias Cybernetic.Sandbox.Podman.PortRunner
  alias Cybernetic.Sandbox.PodmanTest.FakeRunner

  @image "localhost/vaos-check@sha256:" <> String.duplicate("a", 64)
  @limits %{
    timeout_ms: 10_000,
    max_memory_bytes: 268_435_456,
    max_cpu_ms: 10_000,
    max_output_bytes: 65_536
  }

  setup do
    root = Path.join(System.tmp_dir!(), "vaos-sbx-test-#{System.unique_integer([:positive])}")
    base = Path.join(root, "base")
    snap = Path.join(base, "snap")
    File.mkdir_p!(snap)
    # Trusted ancestor layout (Astra/Neon R3 High): ancestors of the
    # staging/allowed-base/seccomp chains must not be group/other
    # writable, whatever the ambient umask (0007 on this VM) makes.
    # Root is the destination parent for copy_snapshot tests;
    # staged modes are world-readable by design, so the helper
    # refuses a non-private destination parent (Opus modes
    # review L1) and the test root is 0o700 like the
    # production wrapper.
    File.chmod!(root, 0o700)
    File.chmod!(base, 0o755)
    File.write!(Path.join(snap, "hello.txt"), "hello\n")

    seccomp = Path.join(root, "seccomp.json")

    File.write!(
      seccomp,
      :json.encode(%{
        "defaultAction" => "SCMP_ACT_ERRNO",
        "syscalls" => [%{"names" => ["read", "write"], "action" => "SCMP_ACT_ALLOW"}]
      })
      |> IO.iodata_to_binary()
    )

    File.chmod!(seccomp, 0o644)

    # Compliant executable install layout (Astra/Neon R4 High):
    # the helper must live under root/euid-owned, non-group/other
    # writable ancestors with no sticky exception — neither this
    # checkout (2770 ancestors) nor /tmp (1777) qualifies. Install
    # a copy under a trusted root (default /usr/local/lib, 0755
    # root-owned ancestors; override with
    # VAOS_SBX_TRUSTED_TEST_ROOT pointing at an equally trusted,
    # writable directory) with strict modes, exactly as an
    # operator install would.
    trusted_root = System.get_env("VAOS_SBX_TRUSTED_TEST_ROOT") || "/usr/local/lib"

    trusted_dir =
      Path.join(trusted_root, "vaos-sbx-test-#{System.unique_integer([:positive])}")

    File.mkdir!(trusted_dir)
    File.chmod!(trusted_dir, 0o755)
    helper = Path.join(trusted_dir, "snapshot_helper.py")
    File.cp!(Path.expand("../../../priv/sandbox/snapshot_helper.py", __DIR__), helper)
    File.chmod!(helper, 0o644)

    {:ok, agent} = Agent.start_link(fn -> [] end)
    Application.put_env(:cybernetic, :sandbox_fake_calls, agent)
    Application.delete_env(:cybernetic, :sandbox_fake_started)
    Application.put_env(:cybernetic, :sandbox_fake_handler, &default_handler/1)
    # Operator config: public validate_seccomp/copy_snapshot entry
    # points resolve the same trusted helper install.
    Application.put_env(:cybernetic, :sandbox_podman, snapshot_helper_path: helper)

    on_exit(fn ->
      File.rm_rf(root)
      File.rm_rf(trusted_dir)
      Application.delete_env(:cybernetic, :sandbox_fake_handler)
      Application.delete_env(:cybernetic, :sandbox_fake_calls)
      Application.delete_env(:cybernetic, :sandbox_fake_started)
      Application.delete_env(:cybernetic, :sandbox_adapter)
      Application.delete_env(:cybernetic, :sandbox_podman)
    end)

    opts = [
      mode: :owner_beta,
      image: @image,
      checks: %{mix_test: ["/usr/local/bin/mix", "test"]},
      seccomp_profile: seccomp,
      allowed_base: base,
      podman_path: "/usr/bin/podman",
      snapshot_helper_path: helper,
      runner: FakeRunner
    ]

    {:ok,
     root: root,
     base: base,
     snap: snap,
     seccomp: seccomp,
     opts: opts,
     agent: agent,
     helper: helper,
     trusted_dir: trusted_dir}
  end

  # --- fake podman ---------------------------------------------------

  defp default_handler(argv),
    do: handler(argv, fn inspect -> inspect end, {:ok, %{exit_status: 0, output: "ok\n"}})

  # post_state models the post-start inspect State the adapter
  # binds the client exit status to (Opus High H2): :exited
  # (default; ExitCode derived from start_result), :never_started
  # (still configured, zero StartedAt — the cand-160 shape), or
  # :inspect_fails (post-start inspect itself errors). The
  # pre-start inspect always carries the configured state in
  # valid_inspect/1 and the caller's mutation; mutations are a
  # pre-start verification fixture and are not re-applied after
  # start.
  defp handler(argv, mutate, start_result, post_state \\ :exited) do
    cond do
      "create" in argv ->
        Application.put_env(:cybernetic, :sandbox_fake_create_argv, argv)
        Application.delete_env(:cybernetic, :sandbox_fake_started)
        {:ok, %{exit_status: 0, output: "container-id\n"}}

      "inspect" in argv ->
        if Application.get_env(:cybernetic, :sandbox_fake_started) do
          post_start_inspect(argv, start_result, post_state)
        else
          create = Application.fetch_env!(:cybernetic, :sandbox_fake_create_argv)
          inspect = create |> valid_inspect() |> mutate.()
          {:ok, %{exit_status: 0, output: inspect |> :json.encode() |> IO.iodata_to_binary()}}
        end

      "start" in argv ->
        Application.put_env(:cybernetic, :sandbox_fake_started, true)
        start_result

      true ->
        {:ok, %{exit_status: 0, output: ""}}
    end
  end

  defp post_start_inspect(_argv, _start_result, :inspect_fails) do
    {:ok, %{exit_status: 1, output: "Error: inspecting object: storage error"}}
  end

  defp post_start_inspect(_argv, start_result, post_state) do
    create = Application.fetch_env!(:cybernetic, :sandbox_fake_create_argv)
    [inspect] = valid_inspect(create)

    state =
      case post_state do
        :never_started ->
          inspect["State"]

        :exited ->
          exit_code =
            case start_result do
              {:ok, %{exit_status: status}} -> status
              _ -> 0
            end

          %{
            "Status" => "exited",
            "Running" => false,
            "ExitCode" => exit_code,
            "Error" => "",
            "StartedAt" => "2026-12-12T23:49:33.000000000Z",
            "FinishedAt" => "2026-12-12T23:49:34.000000000Z"
          }
      end

    inspect = [Map.put(inspect, "State", state)]
    {:ok, %{exit_status: 0, output: inspect |> :json.encode() |> IO.iodata_to_binary()}}
  end

  defp set_handler(
         mutate,
         start_result \\ {:ok, %{exit_status: 0, output: "ok\n"}},
         post_state \\ :exited
       ) do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      handler(argv, mutate, start_result, post_state)
    end)
  end

  defp valid_inspect(create_argv) do
    volume = Enum.find(create_argv, &String.starts_with?(&1, "--volume="))
    staging = volume |> String.trim_leading("--volume=") |> String.split(":") |> hd()
    seccomp = Enum.find(create_argv, &String.starts_with?(&1, "--security-opt=seccomp="))
    seccomp_path = String.trim_leading(seccomp, "--security-opt=seccomp=")
    name_arg = Enum.find(create_argv, &String.starts_with?(&1, "--name="))
    container = String.trim_leading(name_arg, "--name=")

    [
      %{
        "Name" => container,
        "ImageDigest" => "sha256:" <> String.duplicate("a", 64),
        # Real Podman 4.9.3 inspect shapes (Z690 host proof
        # 2026-12-12 rounds 1-2, F2-F7 + Astra R7 Mediums):
        # CapDrop expanded to the 11-cap default set, Tmpfs with
        # rprivate,tmpcopyup appended, UsernsMode "" with NO
        # top-level UsernsMode key, CgroupMode "private" with NO
        # CgroupnsMode key, IDMappings from --userns=auto,
        # BoundingCaps/EffectiveCaps null, Entrypoint a bare
        # string, Volumes null.
        "BoundingCaps" => :null,
        "EffectiveCaps" => :null,
        # Pre-start State: created/configured, never started
        # (zero StartedAt). Post-start inspect replaces this in
        # post_start_inspect/3 (Opus High H2).
        "State" => %{
          "Status" => "configured",
          "Running" => false,
          "ExitCode" => 0,
          "Error" => "",
          "StartedAt" => "0001-01-01T00:00:00Z",
          "FinishedAt" => "0001-01-01T00:00:00Z"
        },
        "HostConfig" => %{
          "NetworkMode" => "none",
          "CapDrop" => [
            "CAP_CHOWN",
            "CAP_DAC_OVERRIDE",
            "CAP_FOWNER",
            "CAP_FSETID",
            "CAP_KILL",
            "CAP_NET_BIND_SERVICE",
            "CAP_SETFCAP",
            "CAP_SETGID",
            "CAP_SETPCAP",
            "CAP_SETUID",
            "CAP_SYS_CHROOT"
          ],
          "CapAdd" => [],
          "SecurityOpt" => ["no-new-privileges", "seccomp=#{seccomp_path}"],
          "ReadonlyRootfs" => true,
          "Memory" => @limits.max_memory_bytes,
          "MemorySwap" => @limits.max_memory_bytes,
          "PidsLimit" => 256,
          "NanoCpus" => 1_000_000_000,
          "Tmpfs" => %{
            "/tmp" => "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},rprivate,tmpcopyup"
          },
          "Privileged" => false,
          "Devices" => [],
          "PidMode" => "private",
          "IpcMode" => "private",
          "UsernsMode" => "",
          "CgroupMode" => "private",
          "IDMappings" => %{"UidMap" => ["0:1:10001"], "GidMap" => ["0:1:10001"]}
        },
        "Config" => %{
          "User" => "10000:10000",
          "Image" => @image,
          "Entrypoint" => "/usr/local/bin/mix",
          "Cmd" => ["test"],
          "Volumes" => :null,
          "WorkingDir" => "/workspace"
        },
        "Mounts" => [
          %{
            "Type" => "bind",
            "Source" => staging,
            "Destination" => "/workspace",
            "RW" => false,
            "Propagation" => "rprivate"
          }
        ]
      }
    ]
  end

  defp calls(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
  defp verbs(agent), do: Enum.map(calls(agent), &Enum.at(&1, 1))

  # --- happy path / receipt ------------------------------------------

  test "happy path returns slice-1 receipt keys plus verified/cleanup/host_proof", ctx do
    assert {:ok, receipt} = Podman.run_check(:mix_test, %{path: ctx.snap}, @limits, ctx.opts)
    assert receipt.check_name == :mix_test
    assert receipt.exit_status == 0
    assert receipt.limits_applied == @limits
    assert receipt.limits_requested == @limits
    assert receipt.limits_verified.network_mode == "none"
    assert receipt.limits_verified.memory_bytes == @limits.max_memory_bytes
    assert receipt.limits_verified.cpus == 1.0
    assert receipt.snapshot_hash =~ ~r/\A[0-9a-f]{64}\z/
    assert receipt.hash_provenance == :adapter_computed
    assert receipt.image_digest == "sha256:" <> String.duplicate("a", 64)
    assert receipt.cleanup == %{container: :removed, staging: :removed}
    assert receipt.host_proof == :owner_beta_fence_proven_z690_podman_4_9_3
    assert receipt.mode == :owner_beta
    assert %DateTime{} = receipt.started_at
    assert %DateTime{} = receipt.finished_at
    # Post-start inspect (H2) binds the exit status to State
    # evidence before cleanup removes the container.
    assert verbs(ctx.agent) == ["create", "inspect", "start", "inspect", "rm"]
  end

  test "inspect happens before start (High 2 ordering)", ctx do
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert Enum.find_index(verbs(ctx.agent), &(&1 == "inspect")) <
             Enum.find_index(verbs(ctx.agent), &(&1 == "start"))
  end

  test "create argv carries every hardening flag", ctx do
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    [create | _] = calls(ctx.agent)

    for flag <- [
          "--network=none",
          "--cap-drop=ALL",
          "--security-opt=no-new-privileges",
          "--read-only",
          "--userns=auto",
          "--user=10000:10000",
          "--memory=#{@limits.max_memory_bytes}",
          "--memory-swap=#{@limits.max_memory_bytes}",
          "--cpus=1.0000",
          "--pids-limit=256",
          "--pull=never",
          "--entrypoint=/usr/local/bin/mix",
          @image,
          "test"
        ] do
      assert flag in create, "missing #{flag}"
    end

    assert Enum.any?(create, &String.starts_with?(&1, "--security-opt=seccomp="))
    assert Enum.any?(create, &String.starts_with?(&1, "--tmpfs=/tmp:"))

    assert Enum.any?(
             create,
             &(String.starts_with?(&1, "--volume=") and
                 String.ends_with?(&1, ":/workspace:ro,rprivate"))
           )

    refute Enum.any?(create, &String.contains?(&1, "unconfined"))
  end

  test "staging copy is removed and original snapshot untouched", ctx do
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert File.read!(Path.join(ctx.snap, "hello.txt")) == "hello\n"
    assert File.ls!(ctx.base) == ["snap"]
  end

  test "snapshot hash is adapter-computed, changes with content", ctx do
    assert {:ok, r1} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    File.write!(Path.join(ctx.snap, "hello.txt"), "changed\n")
    assert {:ok, r2} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert r1.snapshot_hash != r2.snapshot_hash
  end

  # --- Opus High H2: start outcome ----------------------------------
  # Supersedes "non-zero check exit is a receipt": a Podman start
  # failure (exit 125, attach socket missing, container never
  # started) returned {:ok, receipt} with the proven host_proof
  # label on the cand-160 host run. {:ok, _} now means provably
  # ran and exited 0 only.

  test "workload exit 1 is check_failed error, never an ok receipt (H2)", ctx do
    set_handler(& &1, {:ok, %{exit_status: 1, output: "fail\n"}})

    assert {:error, {:check_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 1
    assert details.check_name == :mix_test

    assert details.output_hash ==
             :crypto.hash(:sha256, "fail\n") |> Base.encode16(case: :lower)

    assert details.cleanup == %{container: :removed, staging: :removed}
    refute Map.has_key?(details, :host_proof)
    refute Map.has_key?(details, :limits_verified)
    assert verbs(ctx.agent) == ["create", "inspect", "start", "inspect", "rm"]
  end

  test "exit 125 start failure, container never started, is container_start_failed (H2)",
       ctx do
    # The cand-160 shape: Podman client-error 125, attach-socket
    # diagnostic, inspect State still configured/zero StartedAt.
    output =
      "Error: unable to start container " <>
        String.duplicate("a", 64) <>
        ": failed to connect to container's attach socket: " <>
        "/run/user/1000/attach: no such file or directory\n"

    set_handler(& &1, {:ok, %{exit_status: 125, output: output}}, :never_started)

    assert {:error, {:container_start_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 125
    assert details.cleanup == %{container: :removed, staging: :removed}
    refute Map.has_key?(details, :host_proof)
    refute Map.has_key?(details, :limits_verified)
  end

  test "workload exit 125 is check_failed, distinguished by inspect state (H2)", ctx do
    # 125 alone is ambiguous (Podman client error vs workload
    # exit); exited State with ExitCode 125 settles it as the
    # workload's own exit — still an error, never a receipt.
    set_handler(& &1, {:ok, %{exit_status: 125, output: "workload says no\n"}})

    assert {:error, {:check_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 125
    refute Map.has_key?(details, :host_proof)
  end

  test "client exit 0 with never-started state is container_start_failed (H2)", ctx do
    set_handler(& &1, {:ok, %{exit_status: 0, output: "ok\n"}}, :never_started)

    assert {:error, {:container_start_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 0
    refute Map.has_key?(details, :host_proof)
  end

  test "client exit 0 with post-start inspect failure is run_unverified (H2)", ctx do
    set_handler(& &1, {:ok, %{exit_status: 0, output: "ok\n"}}, :inspect_fails)

    assert {:error, {:container_run_unverified, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 0
    assert details.cleanup.container == :removed
    refute Map.has_key?(details, :host_proof)
  end

  test "exit 125 start diagnostic with inspect failure is container_start_failed (H2)",
       ctx do
    output =
      "Error: unable to start container " <>
        String.duplicate("b", 64) <>
        ": failed to connect to container's attach socket: " <>
        "/run/user/1000/attach: no such file or directory\n"

    set_handler(& &1, {:ok, %{exit_status: 125, output: output}}, :inspect_fails)

    assert {:error, {:container_start_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 125
    refute Map.has_key?(details, :host_proof)
  end

  # --- High 4: mode ----------------------------------------------------

  test "missing mode refuses (High 4, no owner-beta default)", ctx do
    opts = Keyword.delete(ctx.opts, :mode)
    assert {:error, :mode_required} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []
  end

  test "customer mode refused fail-closed", ctx do
    opts = Keyword.put(ctx.opts, :mode, :customer)

    assert {:error, :customer_mode_requires_microvm} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "unknown mode refused", ctx do
    opts = Keyword.put(ctx.opts, :mode, :yolo)
    assert {:error, :invalid_mode} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  # --- High 3: front door + CPU semantics ------------------------------

  test "slice-1 front door dispatches to Podman adapter (High 3)", ctx do
    Application.put_env(:cybernetic, :sandbox_adapter, Podman)
    Application.put_env(:cybernetic, :sandbox_podman, ctx.opts)
    assert {:ok, receipt} = Sandbox.run_check(:mix_test, %{path: ctx.snap}, @limits)
    assert receipt.exit_status == 0
  end

  test "front door without configured mode still refuses (Highs 3+4)", ctx do
    Application.put_env(:cybernetic, :sandbox_adapter, Podman)
    Application.put_env(:cybernetic, :sandbox_podman, Keyword.delete(ctx.opts, :mode))
    assert {:error, :mode_required} = Sandbox.run_check(:mix_test, ctx.snap, @limits)
  end

  test "cpu translation: max_cpu_ms/timeout_ms rate", _ctx do
    assert {:ok, 0.5} = Podman.cpu_rate(%{max_cpu_ms: 5_000, timeout_ms: 10_000})
    assert {:ok, 2.0} = Podman.cpu_rate(%{max_cpu_ms: 20_000, timeout_ms: 10_000})

    assert {:error, :cpu_limit_too_high} =
             Podman.cpu_rate(%{max_cpu_ms: 100_000, timeout_ms: 10_000})
  end

  test "cpu ratio above cap refused before create", ctx do
    limits = %{@limits | max_cpu_ms: 100_000}
    assert {:error, :cpu_limit_too_high} = Podman.run_check(:mix_test, ctx.snap, limits, ctx.opts)
    assert calls(ctx.agent) == []
  end

  test "invalid check name and limits refused at adapter too", ctx do
    assert {:error, :invalid_check_name} =
             Podman.run_check("mix test", ctx.snap, @limits, ctx.opts)

    assert {:error, :invalid_limits} =
             Podman.run_check(:mix_test, ctx.snap, %{timeout_ms: 0}, ctx.opts)

    assert {:error, :unknown_check} = Podman.run_check(:pytest, ctx.snap, @limits, ctx.opts)
  end

  test "relative entrypoint in check argv refused", ctx do
    opts = Keyword.put(ctx.opts, :checks, %{mix_test: ["mix", "test"]})
    assert {:error, :invalid_check_argv} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  test "tag-only image refused, digest pin required", ctx do
    opts = Keyword.put(ctx.opts, :image, "localhost/vaos-check:latest")

    assert {:error, :image_not_digest_pinned} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  # --- High 1: collect deadline ----------------------------------------

  test "collect deadline beats mailbox backlog (High 1)" do
    source = self()
    for _ <- 1..50_000, do: send(self(), {source, {:data, "x"}})
    deadline = System.monotonic_time(:millisecond) + 50
    started = System.monotonic_time(:millisecond)
    assert {:error, :timeout} = PortRunner.collect(source, deadline, 100_000_000)
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed < 2_000, "backlog extended collect to #{elapsed}ms"
    # drain leftovers so they cannot pollute other tests
    flush(source)
  end

  test "collect returns exit status and joined output" do
    source = self()
    send(self(), {source, {:data, "ab"}})
    send(self(), {source, {:data, "cd"}})
    send(self(), {source, {:exit_status, 7}})
    deadline = System.monotonic_time(:millisecond) + 5_000
    assert {:ok, %{exit_status: 7, output: "abcd"}} = PortRunner.collect(source, deadline, 100)
  end

  test "collect enforces output cap" do
    source = self()
    send(self(), {source, {:data, String.duplicate("x", 200)}})
    deadline = System.monotonic_time(:millisecond) + 5_000
    assert {:error, :output_too_large} = PortRunner.collect(source, deadline, 100)
  end

  test "collect times out with no messages" do
    deadline = System.monotonic_time(:millisecond) + 30
    assert {:error, :timeout} = PortRunner.collect(self(), deadline, 100)
  end

  defp flush(source) do
    receive do
      {^source, _} -> flush(source)
    after
      0 -> :ok
    end
  end

  # --- High 5: snapshot TOCTOU / allowed_base ---------------------------

  test "snapshot outside allowed_base refused (High 5)", ctx do
    outside = Path.join(ctx.root, "outside")
    File.mkdir_p!(outside)

    assert {:error, :snapshot_not_under_allowed_base} =
             Podman.run_check(:mix_test, outside, @limits, ctx.opts)

    assert calls(ctx.agent) == []
  end

  test "snapshot path traversal refused", ctx do
    traversal = Path.join(ctx.base, "../outside")

    assert {:error, :snapshot_not_under_allowed_base} =
             Podman.run_check(:mix_test, traversal, @limits, ctx.opts)
  end

  test "symlinked snapshot dir refused", ctx do
    link = Path.join(ctx.base, "link")
    File.ln_s!(ctx.snap, link)
    assert {:error, :symlink_in_path} = Podman.run_check(:mix_test, link, @limits, ctx.opts)
  end

  test "symlink inside snapshot refused during staging copy", ctx do
    File.ln_s!("/etc/passwd", Path.join(ctx.snap, "evil"))

    assert {:error, :snapshot_contains_symlink} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert calls(ctx.agent) == []
    assert File.ls!(ctx.base) |> Enum.sort() == ["snap"]
  end

  test "oversized snapshot refused", ctx do
    opts = Keyword.put(ctx.opts, :max_snapshot_bytes, 2)
    assert {:error, :snapshot_too_large} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  test "missing snapshot refused", ctx do
    assert {:error, :snapshot_not_found} =
             Podman.run_check(:mix_test, Path.join(ctx.base, "nope"), @limits, ctx.opts)
  end

  test "relative snapshot path refused", ctx do
    assert {:error, :invalid_snapshot_ref} =
             Podman.run_check(:mix_test, "snap", @limits, ctx.opts)
  end

  # --- seccomp (Medium) --------------------------------------------------

  test "allow-all seccomp profile refused", ctx do
    File.write!(
      ctx.seccomp,
      :json.encode(%{
        "defaultAction" => "SCMP_ACT_ALLOW",
        "syscalls" => [%{"names" => ["read"], "action" => "SCMP_ACT_ALLOW"}]
      })
      |> IO.iodata_to_binary()
    )

    assert {:error, :seccomp_profile_allow_all} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert calls(ctx.agent) == []
  end

  test "missing seccomp profile refused", ctx do
    opts = Keyword.put(ctx.opts, :seccomp_profile, Path.join(ctx.root, "nope.json"))

    assert {:error, :seccomp_profile_missing} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  test "garbage seccomp profile refused", ctx do
    File.write!(ctx.seccomp, "not json")

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  # --- High 7: cleanup in receipt / error --------------------------------

  test "timeout kills container and reports cleanup (High 7)", ctx do
    set_handler(& &1, {:error, :timeout})

    assert {:error, {:timeout, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup == %{container: :removed, staging: :removed}
    assert verbs(ctx.agent) == ["create", "inspect", "start", "kill", "rm"]
  end

  test "output-too-large kills and reports cleanup", ctx do
    set_handler(& &1, {:error, :output_too_large})

    assert {:error, {:output_too_large, %{cleanup: %{container: :removed}}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "create failure attempts rm and confirms absence (Astra R1 Medium 7)", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:ok, %{exit_status: 125, output: "boom"}}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        "inspect" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :not_present
    assert cleanup.staging == :removed
    assert verbs(ctx.agent) == ["create", "rm", "inspect"]
    refute "start" in verbs(ctx.agent)
  end

  test "create timeout with server-side container still removed (Astra R1 Medium 7)", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        # Client timed out, but the named container was created.
        "create" in argv -> {:error, :timeout}
        "rm" in argv -> {:ok, %{exit_status: 0, output: ""}}
        true -> {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:timeout, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :removed
    assert "rm" in verbs(ctx.agent)
  end

  test "cleanup unknown when rm fails but container inspectable", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv -> {:ok, %{exit_status: 125, output: "boom"}}
        "rm" in argv -> {:ok, %{exit_status: 1, output: "stuck"}}
        "inspect" in argv -> {:ok, %{exit_status: 0, output: "[]"}}
        true -> {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  test "cleanup failure is recorded, not hidden", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "rm" in argv -> {:ok, %{exit_status: 1, output: "stuck"}}
        true -> handler(argv, & &1, {:ok, %{exit_status: 0, output: "ok\n"}})
      end
    end)

    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert receipt.cleanup.container == :remove_failed
  end

  # --- env allowlist (Medium) --------------------------------------------

  test "client env is allowlisted, secrets explicitly unset (Neon fix)" do
    System.put_env("VAOS_TEST_SECRET", "hunter2")
    System.put_env("LANGUAGE", "fr_FR")
    env = PortRunner.child_env()
    # Erlang port env merges with inherited env: secret must carry an
    # explicit unset entry, not merely be absent.
    assert {"VAOS_TEST_SECRET", false} in env
    assert {"LC_ALL", "C"} in env
    # Neon R4: LANG=C too, and LANGUAGE explicitly unset even though
    # it can outrank LC_ALL in some client code paths.
    assert {"LANG", "C"} in env
    assert {"LANGUAGE", false} in env
    valued = for {k, v} <- env, is_binary(v), do: k
    assert Enum.all?(valued, &(&1 in ["PATH", "HOME", "XDG_RUNTIME_DIR", "LANG", "LC_ALL"]))
    System.delete_env("VAOS_TEST_SECRET")
    System.delete_env("LANGUAGE")
  end

  test "seccomp ALLOW of dangerous syscall refused (Neon fix)", ctx do
    File.write!(
      ctx.seccomp,
      :json.encode(%{
        "defaultAction" => "SCMP_ACT_ERRNO",
        "syscalls" => [%{"names" => ["ptrace", "bpf"], "action" => "SCMP_ACT_ALLOW"}]
      })
      |> IO.iodata_to_binary()
    )

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "malformed seccomp syscall entry refused", ctx do
    File.write!(
      ctx.seccomp,
      :json.encode(%{"defaultAction" => "SCMP_ACT_ERRNO", "syscalls" => [1]})
      |> IO.iodata_to_binary()
    )

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "unlimited pids config refused (Neon fix)", ctx do
    opts = Keyword.put(ctx.opts, :pids_limit, -1)

    assert {:error, :invalid_sandbox_config} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "image flag/transport injection refused (Neon fix)", ctx do
    for image <- [
          "--privileged@sha256:" <> String.duplicate("a", 64),
          "dir:/tmp/x@sha256:" <> String.duplicate("a", 64)
        ] do
      opts = Keyword.put(ctx.opts, :image, image)

      assert {:error, :image_not_digest_pinned} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    end
  end

  test "cpu rate below granularity refused (Neon fix)", ctx do
    assert {:error, :cpu_limit_too_low} = Podman.cpu_rate(%{max_cpu_ms: 1, timeout_ms: 600_000})
    limits = %{@limits | max_cpu_ms: 10, timeout_ms: 600_000}
    assert {:error, :cpu_limit_too_low} = Podman.run_check(:mix_test, ctx.snap, limits, ctx.opts)
  end

  test "hardlink inside snapshot refused (Neon fix)", ctx do
    File.ln!(Path.join(ctx.snap, "hello.txt"), Path.join(ctx.snap, "hard.txt"))

    assert {:error, :snapshot_contains_hardlink} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "staging base inside allowed_base refused (Neon fix)", ctx do
    opts = Keyword.put(ctx.opts, :staging_base, Path.join(ctx.base, "staging"))

    assert {:error, :staging_base_not_separate} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  # --- no shell in new code ----------------------------------------------

  test "new sandbox code contains no shell execution path" do
    root = Path.expand(Path.join([__DIR__, "..", "..", "..", "lib", "cybernetic"]))

    for file <- [Path.join(root, "sandbox.ex"), Path.join([root, "sandbox", "podman.ex"])] do
      source = File.read!(file)

      for forbidden <- ["System" <> ".cmd", "System" <> ".shell", ":os" <> ".cmd", "sh" <> " -c"] do
        refute String.contains?(source, forbidden),
               "#{file} must not contain #{inspect(forbidden)}"
      end

      assert String.contains?(source, "spawn_executable") or
               String.ends_with?(file, "sandbox.ex")
    end
  end

  # --- High 2/6: verifier mutations, each refused before start -----------

  defp mutations do
    [
      {"network not none",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "NetworkMode"], "bridge") end},
      {"cap-drop missing ALL",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "CapDrop"], ["NET_RAW"]) end},
      {"cap-add present",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "CapAdd"], ["SYS_ADMIN"]) end},
      {"no-new-privileges missing",
       fn i ->
         update_in(
           i,
           [Access.at(0), "HostConfig", "SecurityOpt"],
           &Enum.reject(&1, fn o -> o == "no-new-privileges" end)
         )
       end},
      {"seccomp unconfined",
       fn i ->
         update_in(i, [Access.at(0), "HostConfig", "SecurityOpt"], fn opts ->
           Enum.map(opts, fn o ->
             if String.starts_with?(o, "seccomp="), do: "seccomp=unconfined", else: o
           end)
         end)
       end},
      {"seccomp missing",
       fn i ->
         update_in(
           i,
           [Access.at(0), "HostConfig", "SecurityOpt"],
           &Enum.reject(&1, fn o -> String.starts_with?(o, "seccomp=") end)
         )
       end},
      {"rootfs writable",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "ReadonlyRootfs"], false) end},
      {"memory mismatch", fn i -> put_in(i, [Access.at(0), "HostConfig", "Memory"], 123) end},
      {"swap allowed", fn i -> put_in(i, [Access.at(0), "HostConfig", "MemorySwap"], -1) end},
      {"pids limit missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "PidsLimit")) end},
      {"cpu rate mismatch",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "NanoCpus"], 4_000_000_000) end},
      {"cpu fields absent",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "NanoCpus")) end},
      {"tmpfs unbounded",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{"/tmp" => "rw"}) end},
      {"extra mount",
       fn i ->
         update_in(
           i,
           [Access.at(0), "Mounts"],
           &(&1 ++
               [%{"Type" => "bind", "Source" => "/etc", "Destination" => "/host", "RW" => false}])
         )
       end},
      {"mount writable",
       fn i -> put_in(i, [Access.at(0), "Mounts", Access.at(0), "RW"], true) end},
      {"mount wrong source",
       fn i -> put_in(i, [Access.at(0), "Mounts", Access.at(0), "Source"], "/etc") end},
      {"user root", fn i -> put_in(i, [Access.at(0), "Config", "User"], "0:0") end},
      {"user missing",
       fn i -> update_in(i, [Access.at(0), "Config"], &Map.delete(&1, "User")) end},
      {"userns host",
       fn i ->
         i
         |> put_in([Access.at(0), "HostConfig", "UsernsMode"], "host")
         |> put_in([Access.at(0), "UsernsMode"], "host")
       end},
      {"userns missing",
       fn i ->
         i
         |> update_in([Access.at(0), "HostConfig"], &Map.delete(&1, "UsernsMode"))
         |> update_in([Access.at(0)], &Map.delete(&1, "UsernsMode"))
       end},
      {"image mismatch",
       fn i ->
         i
         |> put_in(
           [Access.at(0), "Config", "Image"],
           "localhost/other@sha256:" <> String.duplicate("b", 64)
         )
         |> put_in([Access.at(0), "ImageDigest"], "sha256:" <> String.duplicate("b", 64))
       end},
      {"entrypoint mismatch",
       fn i -> put_in(i, [Access.at(0), "Config", "Entrypoint"], ["/bin/sh"]) end},
      {"cmd mismatch", fn i -> put_in(i, [Access.at(0), "Config", "Cmd"], ["-c", "id"]) end},
      {"privileged", fn i -> put_in(i, [Access.at(0), "HostConfig", "Privileged"], true) end},
      {"devices present",
       fn i ->
         put_in(i, [Access.at(0), "HostConfig", "Devices"], [%{"PathOnHost" => "/dev/kvm"}])
       end},
      {"pid mode host", fn i -> put_in(i, [Access.at(0), "HostConfig", "PidMode"], "host") end},
      {"ipc mode host", fn i -> put_in(i, [Access.at(0), "HostConfig", "IpcMode"], "host") end},
      {"image-defined volume (High 6)",
       fn i -> put_in(i, [Access.at(0), "Config", "Volumes"], %{"/data" => %{}}) end},
      {"hostconfig absent",
       fn i -> update_in(i, [Access.at(0)], &Map.delete(&1, "HostConfig")) end}
    ]
  end

  mutation_names = [
    "network not none",
    "cap-drop missing ALL",
    "cap-add present",
    "no-new-privileges missing",
    "seccomp unconfined",
    "seccomp missing",
    "rootfs writable",
    "memory mismatch",
    "swap allowed",
    "pids limit missing",
    "cpu rate mismatch",
    "cpu fields absent",
    "tmpfs unbounded",
    "extra mount",
    "mount writable",
    "mount wrong source",
    "user root",
    "user missing",
    "userns host",
    "userns missing",
    "image mismatch",
    "entrypoint mismatch",
    "cmd mismatch",
    "privileged",
    "devices present",
    "pid mode host",
    "ipc mode host",
    "image-defined volume (High 6)",
    "hostconfig absent"
  ]

  for name <- mutation_names do
    test "verifier refuses #{name} before start (High 2/6)", ctx do
      mutate = Map.fetch!(Map.new(mutations()), unquote(name))
      set_handler(mutate)

      assert {:error, {:limits_unverified, %{cleanup: cleanup}}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      assert cleanup.container == :removed
      refute "start" in verbs(ctx.agent)
    end
  end

  test "inspect failure refuses before start", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "inspect" in argv -> {:ok, %{exit_status: 1, output: "no such container"}}
        true -> handler(argv, & &1, {:ok, %{exit_status: 0, output: ""}})
      end
    end)

    assert {:error, {:limits_unverified, _}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    refute "start" in verbs(ctx.agent)
  end

  test "garbage inspect output refuses before start", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "inspect" in argv -> {:ok, %{exit_status: 0, output: "not json"}}
        true -> handler(argv, & &1, {:ok, %{exit_status: 0, output: ""}})
      end
    end)

    assert {:error, {:limits_unverified, _}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    refute "start" in verbs(ctx.agent)
  end

  # --- Astra R1 fix round (R2) regressions ---------------------------

  defp write_seccomp(ctx, syscalls) do
    File.write!(
      ctx.seccomp,
      :json.encode(%{"defaultAction" => "SCMP_ACT_ERRNO", "syscalls" => syscalls})
      |> IO.iodata_to_binary()
    )
  end

  test "seccomp SCMP_ACT_LOG of dangerous syscall refused (Astra R1 High 3)", ctx do
    write_seccomp(ctx, [%{"names" => ["ptrace", "bpf", "mount"], "action" => "SCMP_ACT_LOG"}])

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert calls(ctx.agent) == []
  end

  test "seccomp SCMP_ACT_NOTIFY of dangerous syscall refused", ctx do
    write_seccomp(ctx, [%{"names" => ["unshare"], "action" => "SCMP_ACT_NOTIFY"}])

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "seccomp MASKED_EQ swapped encoding (zero mask) refused", ctx do
    # Host-proven defect 2026-12-12: mask/valueTwo transposed made
    # the clone filter match everything. (arg & 0) == 0 always.
    write_seccomp(ctx, [
      %{
        "names" => ["clone"],
        "action" => "SCMP_ACT_ALLOW",
        "args" => [
          %{"index" => 0, "op" => "SCMP_CMP_MASKED_EQ", "value" => 0, "valueTwo" => 2_114_060_416}
        ]
      }
    ])

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert calls(ctx.agent) == []
  end

  test "seccomp MASKED_EQ valueTwo bits outside mask refused", ctx do
    write_seccomp(ctx, [
      %{
        "names" => ["clone"],
        "action" => "SCMP_ACT_ALLOW",
        "args" => [
          %{"index" => 0, "op" => "SCMP_CMP_MASKED_EQ", "value" => 0xFF, "valueTwo" => 0x100}
        ]
      }
    ])

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "seccomp MASKED_EQ shipped clone/mknodat shapes allowed", ctx do
    write_seccomp(ctx, [
      %{"names" => ["read", "write"], "action" => "SCMP_ACT_ALLOW"},
      %{
        "names" => ["clone"],
        "action" => "SCMP_ACT_ALLOW",
        "args" => [
          %{"index" => 0, "op" => "SCMP_CMP_MASKED_EQ", "value" => 2_114_060_416, "valueTwo" => 0}
        ]
      },
      %{
        "names" => ["mknodat"],
        "action" => "SCMP_ACT_ALLOW",
        "args" => [
          %{"index" => 2, "op" => "SCMP_CMP_MASKED_EQ", "value" => 61_440, "valueTwo" => 4_096}
        ]
      }
    ])

    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "seccomp MASKED_EQ missing valueTwo refused", ctx do
    write_seccomp(ctx, [
      %{
        "names" => ["clone"],
        "action" => "SCMP_ACT_ALLOW",
        "args" => [%{"index" => 0, "op" => "SCMP_CMP_MASKED_EQ", "value" => 2_114_060_416}]
      }
    ])

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert calls(ctx.agent) == []
  end

  test "shipped seccomp allowlist is pinned and validates", ctx do
    shipped =
      Path.expand("../../../priv/sandbox/seccomp.json", __DIR__)

    content = File.read!(shipped)

    assert :crypto.hash(:sha256, content) |> Base.encode16(case: :lower) ==
             "e8c56babd03476ffc5d2a34593b3dccec58628ca9ae7b1ac2e68cf44275c4a51"

    File.cp!(shipped, ctx.seccomp)
    File.chmod!(ctx.seccomp, 0o644)
    assert {:ok, %{sha256: "e8c56bab" <> _}} = Podman.validate_seccomp(ctx.seccomp)
  end

  # Bounded socket creation (2026-12-13): socket/socketpair may
  # execute only alone in an entry with exactly one arg filter,
  # arg0 EQ 1 (AF_UNIX) or EQ 2 (AF_INET). Everything else that
  # would create a socket in another domain refuses.
  defp socket_entry(name, value, action \\ "SCMP_ACT_ALLOW") do
    %{
      "names" => [name],
      "action" => action,
      "args" => [%{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => value}]
    }
  end

  test "seccomp bounded socket/socketpair EQ1/EQ2 and plain fd ops allowed", ctx do
    write_seccomp(ctx, [
      %{
        "names" => ["read", "write", "connect", "bind", "listen", "accept", "accept4"],
        "action" => "SCMP_ACT_ALLOW"
      },
      socket_entry("socket", 1),
      socket_entry("socket", 2),
      socket_entry("socketpair", 1),
      socket_entry("socketpair", 2),
      # Restrictive entries naming socket are not creation grants.
      %{"names" => ["socket"], "action" => "SCMP_ACT_ERRNO"}
    ])

    assert {:ok, _} = Podman.validate_seccomp(ctx.seccomp)
  end

  test "seccomp unfiltered or out-of-domain socket creation refused", ctx do
    refused = [
      # Unfiltered creation, alone and bundled into the plain list.
      [%{"names" => ["socket"], "action" => "SCMP_ACT_ALLOW"}],
      [%{"names" => ["read", "socket"], "action" => "SCMP_ACT_ALLOW"}],
      [%{"names" => ["socketpair"], "action" => "SCMP_ACT_ALLOW"}],
      # Executing actions other than ALLOW create sockets too.
      [%{"names" => ["socket"], "action" => "SCMP_ACT_LOG"}],
      [%{"names" => ["socketpair"], "action" => "SCMP_ACT_NOTIFY"}],
      # Other domains: AF_UNSPEC, AF_INET6, AF_NETLINK, AF_PACKET.
      [socket_entry("socket", 0)],
      [socket_entry("socket", 10)],
      [socket_entry("socket", 16)],
      [socket_entry("socket", 17)],
      [socket_entry("socketpair", 10)],
      # MASKED_EQ and other ops are not the reviewed bound.
      [
        %{
          "names" => ["socket"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [
            %{"index" => 0, "op" => "SCMP_CMP_MASKED_EQ", "value" => 3, "valueTwo" => 2}
          ]
        }
      ],
      [
        %{
          "names" => ["socket"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [%{"index" => 0, "op" => "SCMP_CMP_LE", "value" => 2}]
        }
      ],
      # Filter on the wrong argument, extra arg, valueTwo present.
      [
        %{
          "names" => ["socket"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [%{"index" => 1, "op" => "SCMP_CMP_EQ", "value" => 2}]
        }
      ],
      [
        %{
          "names" => ["socket"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [
            %{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => 2},
            %{"index" => 1, "op" => "SCMP_CMP_EQ", "value" => 1}
          ]
        }
      ],
      [
        %{
          "names" => ["socket"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [
            %{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => 2, "valueTwo" => 0}
          ]
        }
      ],
      # Bundled filtered entries: socket+read, socket+socketpair.
      [
        %{
          "names" => ["socket", "read"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [%{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => 1}]
        }
      ],
      [
        %{
          "names" => ["socket", "socketpair"],
          "action" => "SCMP_ACT_ALLOW",
          "args" => [%{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => 1}]
        }
      ],
      # TRACE can let the syscall run under a tracing parent.
      [%{"names" => ["socket"], "action" => "SCMP_ACT_TRACE"}],
      # Non-integer / out-of-range domain values fail closed.
      [socket_entry("socket", 1.0)],
      [socket_entry("socket", "1")],
      [socket_entry("socket", 0x100000002)],
      # Syscall names are case-sensitive; SOCKET is not socket.
      [%{"names" => ["SOCKET"], "action" => "SCMP_ACT_ALLOW"}],
      # A valid bounded entry does not launder an unfiltered one.
      [socket_entry("socket", 1), %{"names" => ["socket"], "action" => "SCMP_ACT_ALLOW"}]
    ]

    for syscalls <- refused do
      write_seccomp(ctx, syscalls)

      assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp),
             "expected refusal for #{inspect(syscalls)}"
    end
  end

  test "seccomp duplicate JSON keys refused (OTP first-wins vs Go last-wins)", ctx do
    # OTP :json keeps the first duplicate, Podman's Go decoder
    # the last: this profile must not validate as "read" and
    # execute as unfiltered "socket" (Opus review 2026-12-13).
    File.write!(
      ctx.seccomp,
      ~s({"defaultAction":"SCMP_ACT_ERRNO","syscalls":[{"names":["read"],"action":"SCMP_ACT_ALLOW","names":["socket"]}]})
    )

    assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)

    # Case-variant keys Go would match are not in the allowlist.
    File.write!(
      ctx.seccomp,
      ~s({"defaultAction":"SCMP_ACT_ERRNO","syscalls":[{"Names":["socket"],"action":"SCMP_ACT_ALLOW"}]})
    )

    assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)
  end

  test "seccomp LOG of benign syscall still allowed", ctx do
    write_seccomp(ctx, [
      %{"names" => ["read", "write"], "action" => "SCMP_ACT_ALLOW"},
      %{"names" => ["getpid"], "action" => "SCMP_ACT_LOG"}
    ])

    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "staging base final symlink into allowed_base refused (Astra R1 High 4)", ctx do
    staging_link = Path.join(ctx.root, "staging-link")
    File.ln_s!(ctx.base, staging_link)
    opts = Keyword.put(ctx.opts, :staging_base, staging_link)
    assert {:error, :symlink_in_path} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []
  end

  test "existing staging base with group/other bits refused (Astra R1 High 4)", ctx do
    staging = Path.join(ctx.root, "staging-open")
    File.mkdir!(staging)
    File.chmod!(staging, 0o755)
    opts = Keyword.put(ctx.opts, :staging_base, staging)

    assert {:error, :staging_base_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "existing private staging base accepted", ctx do
    staging = Path.join(ctx.root, "staging-private")
    File.mkdir!(staging)
    File.chmod!(staging, 0o700)
    opts = Keyword.put(ctx.opts, :staging_base, staging)
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  test "empty-directory flood bounded by entry cap (Astra R1 Medium 6)", ctx do
    for i <- 1..50, do: File.mkdir_p!(Path.join(ctx.snap, "d#{i}"))
    opts = Keyword.put(ctx.opts, :max_snapshot_entries, 10)

    assert {:error, :snapshot_too_many_entries} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "snapshot copy counts actual bytes, growth past cap refused (Medium 6)", ctx do
    dest = Path.join(ctx.root, "copy-dest")
    File.write!(Path.join(ctx.snap, "big.bin"), String.duplicate("x", 5000))
    assert {:error, :snapshot_too_large} = Podman.copy_snapshot(ctx.snap, dest, max_bytes: 1000)
  end

  test "descriptor copy refuses symlink swapped in before copy (High 1)", ctx do
    secret = Path.join(ctx.root, "secret.txt")
    File.write!(secret, "SECRET")
    File.rm!(Path.join(ctx.snap, "hello.txt"))
    File.ln_s!(secret, Path.join(ctx.snap, "hello.txt"))
    dest = Path.join(ctx.root, "copy-dest2")

    assert {:error, :snapshot_contains_symlink} = Podman.copy_snapshot(ctx.snap, dest)

    refute File.exists?(Path.join(dest, "hello.txt")) and
             File.read!(Path.join(dest, "hello.txt")) == "SECRET"
  end

  test "concurrent file<->symlink swap never imports secret (Astra R1 High 1)", ctx do
    secret = Path.join(ctx.root, "secret2.txt")
    File.write!(secret, "TOPSECRET")
    target = Path.join(ctx.snap, "hello.txt")
    # Many files widen the copy window while a swapper flips hello.txt.
    for i <- 1..200,
        do: File.write!(Path.join(ctx.snap, "f#{i}.txt"), String.duplicate("y", 2000))

    swapper =
      Task.async(fn ->
        for _ <- 1..300 do
          File.rm(target)
          File.ln_s(secret, target)
          File.rm(target)
          File.write(target, "hello\n")
        end
      end)

    dest = Path.join(ctx.root, "copy-dest3")
    result = Podman.copy_snapshot(ctx.snap, dest)
    Task.await(swapper, 30_000)

    case result do
      {:ok, _} ->
        # The file may legitimately be absent if enumeration caught
        # the swapper's delete window, or empty if caught mid-rewrite;
        # if present with content, its bytes must be the real file's,
        # never the secret's.
        copied = Path.join(dest, "hello.txt")
        if File.exists?(copied), do: assert(File.read!(copied) in ["", "hello\n"])

      {:error, reason} ->
        assert reason in [
                 :snapshot_contains_symlink,
                 :snapshot_changed_during_copy,
                 :snapshot_copy_failed,
                 :snapshot_contains_hardlink
               ]
    end

    # In no outcome may the secret bytes be in the staged tree.
    if File.dir?(dest) do
      for file <- Path.wildcard(Path.join(dest, "**/*")), File.regular?(file) do
        refute File.read!(file) =~ "TOPSECRET"
      end
    end
  end

  test "concurrent directory<->symlink swap never imports outside tree (High 1)", ctx do
    outside = Path.join(ctx.root, "outside-tree")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "leak.txt"), "LEAKED")
    sub = Path.join(ctx.snap, "sub")
    File.mkdir_p!(sub)
    File.write!(Path.join(sub, "a.txt"), "a")

    for i <- 1..100,
        do: File.write!(Path.join(ctx.snap, "g#{i}.txt"), String.duplicate("z", 2000))

    swapper =
      Task.async(fn ->
        for _ <- 1..200 do
          File.rm_rf(sub)
          File.ln_s(outside, sub)
          File.rm(sub)
          File.mkdir_p(sub)
          File.write(Path.join(sub, "a.txt"), "a")
        end
      end)

    dest = Path.join(ctx.root, "copy-dest4")
    result = Podman.copy_snapshot(ctx.snap, dest)
    Task.await(swapper, 30_000)

    if File.dir?(dest) do
      for file <- Path.wildcard(Path.join(dest, "**/*")), File.regular?(file) do
        refute File.read!(file) =~ "LEAKED", "outside content staged: #{file}"
      end
    end

    assert match?({:ok, _}, result) or match?({:error, _}, result)
  end

  test "unknown config key refused", ctx do
    opts = Keyword.put(ctx.opts, :privileged, true)

    assert {:error, :invalid_sandbox_config} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)
  end

  # Strict verifier mutations (Astra R1 High 2 / Medium 5): each
  # individual deletion/contradiction must refuse before start.
  defp r2_mutations do
    [
      {"image evidence all removed",
       fn i ->
         i
         |> update_in([Access.at(0)], &Map.delete(&1, "ImageDigest"))
         |> update_in([Access.at(0), "Config"], &Map.delete(&1, "Image"))
       end},
      {"image digest contradictory, config image kept",
       fn i ->
         put_in(i, [Access.at(0), "ImageDigest"], "sha256:" <> String.duplicate("b", 64))
       end},
      {"image digest missing only",
       fn i -> update_in(i, [Access.at(0)], &Map.delete(&1, "ImageDigest")) end},
      {"config image missing only",
       fn i -> update_in(i, [Access.at(0), "Config"], &Map.delete(&1, "Image")) end},
      {"no-new-privileges=false",
       fn i ->
         update_in(i, [Access.at(0), "HostConfig", "SecurityOpt"], fn opts ->
           Enum.map(opts, fn
             "no-new-privileges" -> "no-new-privileges=false"
             o -> o
           end)
         end)
       end},
      {"extra security opt label=disable",
       fn i ->
         update_in(i, [Access.at(0), "HostConfig", "SecurityOpt"], &(&1 ++ ["label=disable"]))
       end},
      {"cgroup mode host",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupMode"], "host") end},
      {"cgroup mode missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "CgroupMode")) end},
      {"privileged missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "Privileged")) end},
      {"devices missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "Devices")) end},
      {"pid mode missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "PidMode")) end},
      {"ipc mode shareable",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "IpcMode"], "shareable") end},
      {"volumes field missing",
       fn i -> update_in(i, [Access.at(0), "Config"], &Map.delete(&1, "Volumes")) end},
      {"volumes list", fn i -> put_in(i, [Access.at(0), "Config", "Volumes"], []) end},
      {"userns container:other",
       fn i ->
         i
         |> put_in([Access.at(0), "HostConfig", "UsernsMode"], "container:other")
         |> put_in([Access.at(0), "UsernsMode"], "container:other")
       end},
      {"userns contradictory top level",
       fn i -> put_in(i, [Access.at(0), "UsernsMode"], "host") end},
      {"capadd missing",
       fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "CapAdd")) end},
      {"capdrop extra beyond ALL",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "CapDrop"], ["ALL", "NET_RAW"]) end},
      {"name mismatch", fn i -> put_in(i, [Access.at(0), "Name"], "someone-else") end},
      {"name missing", fn i -> update_in(i, [Access.at(0)], &Map.delete(&1, "Name")) end},
      {"workingdir missing",
       fn i -> update_in(i, [Access.at(0), "Config"], &Map.delete(&1, "WorkingDir")) end},
      {"mount type missing",
       fn i -> update_in(i, [Access.at(0), "Mounts", Access.at(0)], &Map.delete(&1, "Type")) end},
      {"tmpfs larger exec (Medium 5)",
       fn i ->
         put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{
           "/tmp" => "rw,exec,size=#{64 * 1024 * 1024 * 10}"
         })
       end},
      {"tmpfs size prefix trick",
       fn i ->
         put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{
           "/tmp" => "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024}0"
         })
       end},
      {"tmpfs missing nosuid/nodev",
       fn i ->
         put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{
           "/tmp" => "rw,noexec,size=#{64 * 1024 * 1024}"
         })
       end},
      {"tmpfs duplicate size",
       fn i ->
         put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{
           "/tmp" => "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},size=1024"
         })
       end},
      {"tmpfs extra mount",
       fn i ->
         update_in(i, [Access.at(0), "HostConfig", "Tmpfs"], &Map.put(&1, "/run", "rw,size=1024"))
       end},
      {"malformed memory type",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "Memory"], "lots") end},
      {"malformed security opt type",
       fn i -> put_in(i, [Access.at(0), "HostConfig", "SecurityOpt"], "no-new-privileges") end},
      {"malformed mounts type", fn i -> put_in(i, [Access.at(0), "Mounts"], %{}) end},
      {"cpu contradictory zero nano with good quota",
       fn i ->
         i
         |> put_in([Access.at(0), "HostConfig", "NanoCpus"], 0)
         |> put_in([Access.at(0), "HostConfig", "CpuQuota"], 100_000)
         |> put_in([Access.at(0), "HostConfig", "CpuPeriod"], 100_000)
       end}
    ]
  end

  r2_mutation_names = [
    "image evidence all removed",
    "image digest contradictory, config image kept",
    "image digest missing only",
    "config image missing only",
    "no-new-privileges=false",
    "extra security opt label=disable",
    "cgroup mode host",
    "cgroup mode missing",
    "privileged missing",
    "devices missing",
    "pid mode missing",
    "ipc mode shareable",
    "volumes field missing",
    "volumes list",
    "userns container:other",
    "userns contradictory top level",
    "capadd missing",
    "capdrop extra beyond ALL",
    "name mismatch",
    "name missing",
    "workingdir missing",
    "mount type missing",
    "tmpfs larger exec (Medium 5)",
    "tmpfs size prefix trick",
    "tmpfs missing nosuid/nodev",
    "tmpfs duplicate size",
    "tmpfs extra mount",
    "malformed memory type",
    "malformed security opt type",
    "malformed mounts type",
    "cpu contradictory zero nano with good quota"
  ]

  for name <- r2_mutation_names do
    test "strict verifier refuses #{name} (Astra R1 High 2)", ctx do
      mutate = Map.fetch!(Map.new(r2_mutations()), unquote(name))
      set_handler(mutate)

      assert {:error, {:limits_unverified, %{cleanup: cleanup}}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      assert cleanup.container == :removed
      refute "start" in verbs(ctx.agent)
    end
  end

  # --- Astra/Neon R2 fix round (R3) regressions ----------------------

  defp write_profile(ctx, profile) do
    File.write!(ctx.seccomp, profile |> :json.encode() |> IO.iodata_to_binary())
  end

  defp helper_path do
    Path.expand("../../../priv/sandbox/snapshot_helper.py", __DIR__)
  end

  defp identity_args_for(path) do
    {:ok, stat} = File.lstat(path)
    [stat.major_device, stat.inode] |> Enum.map(&Integer.to_string/1)
  end

  test "ancestor symlink redirects nothing: copy_snapshot refuses (Astra R2 High)", ctx do
    outside = Path.join(ctx.root, "outside-anc")
    File.mkdir_p!(outside)
    File.write!(Path.join(outside, "leak.txt"), "LEAKED")
    link = Path.join(ctx.root, "linkbase")
    File.ln_s!(ctx.base, link)
    dest = Path.join(ctx.root, "anc-dest")

    assert {:error, :symlink_in_path} =
             Podman.copy_snapshot(Path.join(link, "snap"), dest)

    refute File.exists?(Path.join(dest, "hello.txt"))
  end

  test "ancestor symlink above allowed_base refused (Astra R2 High)", ctx do
    link = Path.join(ctx.root, "linkbase2")
    File.ln_s!(ctx.base, link)
    opts = Keyword.put(ctx.opts, :allowed_base, link)

    assert {:error, :symlink_in_path} =
             Podman.run_check(:mix_test, Path.join(link, "snap"), @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "ancestor symlink above staging base refused (Astra R2 High)", ctx do
    real_parent = Path.join(ctx.root, "real-stage-parent")
    File.mkdir_p!(real_parent)
    link = Path.join(ctx.root, "link-stage-parent")
    File.ln_s!(real_parent, link)
    opts = Keyword.put(ctx.opts, :staging_base, Path.join(link, "staging"))

    assert {:error, :symlink_in_path} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "helper refuses pinned-identity mismatch for snapshot root (Astra R2 High)", ctx do
    dest = Path.join(ctx.root, "pin-dest")

    args =
      [
        "/usr/bin/python3",
        "-I",
        ctx.helper,
        "copy",
        ctx.snap,
        dest,
        "1000000",
        "100",
        "32",
        "10000",
        # Wrong source identity: a replaced ancestor/root directory
        # must refuse even though the pathname still resolves.
        "0",
        "999999999"
      ] ++ identity_args_for(ctx.root)

    assert {:ok, %{exit_status: 3, output: output}} =
             PortRunner.run(args, timeout_ms: 10_000, max_output_bytes: 65_536)

    assert output =~ "snapshot_changed_during_copy"
    refute File.exists?(dest)
  end

  test "staged modes normalized, applied and hashed (Astra R2 Medium)", ctx do
    sub = Path.join(ctx.snap, "sub")
    File.mkdir_p!(sub)
    File.write!(Path.join(sub, "a.txt"), "a")
    File.write!(Path.join(sub, "run.sh"), "#!/bin/sh\n")
    File.chmod!(Path.join(sub, "a.txt"), 0o600)
    File.chmod!(Path.join(sub, "run.sh"), 0o700)
    File.chmod!(ctx.snap, 0o700)
    File.chmod!(sub, 0o700)

    # A private source tree (the gate-copy shape: 0o700 dirs,
    # 0o600 files) stages world-readable/executable so the
    # container user (uid 10000 under --userns=auto, neither
    # owner nor group) can read its read-only workspace;
    # verbatim private modes fail container start in-fence.
    dest = Path.join(ctx.root, "mode-dest")
    assert {:ok, %{hash: hash1}} = Podman.copy_snapshot(ctx.snap, dest)
    assert :erlang.band(File.stat!(dest).mode, 0o777) == 0o755
    assert :erlang.band(File.stat!(Path.join(dest, "sub")).mode, 0o777) == 0o755
    assert :erlang.band(File.stat!(Path.join(dest, "sub/a.txt")).mode, 0o777) == 0o644
    assert :erlang.band(File.stat!(Path.join(dest, "sub/run.sh")).mode, 0o777) == 0o755

    # Same content under different source modes stages
    # identically: the hash depends on content and
    # executability only, not on checkout umask (the hash
    # records the staged mode actually on disk).
    File.chmod!(ctx.snap, 0o711)
    File.chmod!(sub, 0o750)
    File.chmod!(Path.join(sub, "a.txt"), 0o640)
    dest2 = Path.join(ctx.root, "mode-dest2")
    assert {:ok, %{hash: hash2}} = Podman.copy_snapshot(ctx.snap, dest2)
    assert :erlang.band(File.stat!(Path.join(dest2, "sub")).mode, 0o777) == 0o755
    assert hash1 == hash2

    # Executability is the one mode bit the hash keeps: a
    # file losing its execute bit stages (and hashes)
    # differently.
    File.chmod!(Path.join(sub, "run.sh"), 0o600)
    dest3 = Path.join(ctx.root, "mode-dest3")
    assert {:ok, %{hash: hash3}} = Podman.copy_snapshot(ctx.snap, dest3)
    assert :erlang.band(File.stat!(Path.join(dest3, "sub/run.sh")).mode, 0o777) == 0o644
    assert hash3 != hash1
    assert {:ok, _} = File.rm_rf(dest3)
    File.chmod!(ctx.snap, 0o755)
  end

  test "staged mode policy: special bits stripped, any-exec pinned, private parent required",
       ctx do
    # Opus modes review 2026-12-13 (L1/L4/L6 + test gaps):
    # setuid/setgid/sticky source bits stage as exactly the
    # normalized mode (full S_IMODE, not & 0o777); any exec
    # bit (group/other included, unlike git) stages 0o755;
    # a non-private destination parent refuses.
    sub = Path.join(ctx.snap, "special")
    File.mkdir_p!(sub)
    File.write!(Path.join(sub, "suid.sh"), "#!/bin/sh\\n")
    File.write!(Path.join(sub, "gexec"), "g")
    File.write!(Path.join(sub, "oexec"), "o")
    File.chmod!(Path.join(sub, "suid.sh"), 0o4755)
    File.chmod!(Path.join(sub, "gexec"), 0o610)
    File.chmod!(Path.join(sub, "oexec"), 0o601)
    File.chmod!(sub, 0o1777)

    dest = Path.join(ctx.root, "special-dest")
    assert {:ok, _} = Podman.copy_snapshot(ctx.snap, dest)
    full = fn path -> :erlang.band(File.stat!(path).mode, 0o7777) end
    assert full.(Path.join(dest, "special")) == 0o755
    assert full.(Path.join(dest, "special/suid.sh")) == 0o755
    assert full.(Path.join(dest, "special/gexec")) == 0o755
    assert full.(Path.join(dest, "special/oexec")) == 0o755
    assert full.(Path.join(dest, "hello.txt")) == 0o644

    open_parent = Path.join(ctx.root, "open-parent")
    File.mkdir!(open_parent)
    File.chmod!(open_parent, 0o755)
    open_dest = Path.join(open_parent, "dest")

    assert {:error, :staging_base_invalid} = Podman.copy_snapshot(ctx.snap, open_dest)
    refute File.exists?(open_dest)
  end

  test "cleanup: operational inspect failure is not absence (Astra R2 Medium)", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:ok, %{exit_status: 125, output: "boom"}}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "storage error"}}

        "inspect" in argv ->
          {:ok,
           %{
             exit_status: 1,
             output: "Error: opening storage for #{List.last(argv)}: permission denied"
           }}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  test "cleanup: absence evidence for another container is ambiguous", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:ok, %{exit_status: 125, output: "boom"}}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "stuck"}}

        "inspect" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container someone-else"}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  test "cleanup: inspect client error is not absence", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv -> {:ok, %{exit_status: 125, output: "boom"}}
        "rm" in argv -> {:ok, %{exit_status: 1, output: "stuck"}}
        "inspect" in argv -> {:error, :timeout}
        true -> {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  test "create timeout: late-finalizing container still removed (Neon R2)", ctx do
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:error, :timeout}

        "rm" in argv ->
          attempt = Agent.get_and_update(counter, fn n -> {n, n + 1} end)

          if attempt == 0 do
            {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}
          else
            {:ok, %{exit_status: 0, output: ""}}
          end

        "inspect" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:timeout, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :removed
    assert verbs(ctx.agent) == ["create", "rm", "inspect", "rm"]
  end

  test "float inspect numeric evidence refused (Astra R2 Low)", ctx do
    mutations = [
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "Memory"], @limits.max_memory_bytes * 1.0)
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "MemorySwap"], @limits.max_memory_bytes * 1.0)
      end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "PidsLimit"], 256.0) end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "NanoCpus"], 1.0e9) end
    ]

    for mutate <- mutations do
      set_handler(mutate)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end
  end

  test "seccomp FIFO refused without hanging (bounded descriptor read)", ctx do
    fifo = Path.join(ctx.root, "seccomp.fifo")

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/mkfifo", fifo],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )

    assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(fifo)
    opts = Keyword.put(ctx.opts, :seccomp_profile, fifo)

    assert {:error, :seccomp_profile_invalid} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "seccomp oversized profile refused by bounded read", ctx do
    File.write!(ctx.seccomp, String.duplicate(" ", 1024 * 1024 + 1))
    assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)
  end

  test "seccomp ancestor symlink refused by descriptor walk", ctx do
    link = Path.join(ctx.root, "link-seccomp-dir")
    File.ln_s!(ctx.root, link)
    profile = Path.join(link, "seccomp.json")
    assert {:error, :symlink_in_path} = Podman.validate_seccomp(profile)
  end

  test "seccomp final-component symlink refused", ctx do
    link = Path.join(ctx.root, "seccomp-link.json")
    File.ln_s!(ctx.seccomp, link)
    assert {:error, :symlink_in_path} = Podman.validate_seccomp(link)
  end

  test "seccomp 32-bit architectures and archMap sub-architectures refused (Neon R2)", ctx do
    base = %{
      "defaultAction" => "SCMP_ACT_ERRNO",
      "syscalls" => [%{"names" => ["read"], "action" => "SCMP_ACT_ALLOW"}]
    }

    for profile <- [
          Map.put(base, "architectures", ["SCMP_ARCH_X86"]),
          Map.put(base, "architectures", ["SCMP_ARCH_X86_64", "SCMP_ARCH_X32"]),
          Map.put(base, "archMap", [
            %{"architecture" => "SCMP_ARCH_X86_64", "subArchitectures" => ["SCMP_ARCH_X86"]}
          ]),
          Map.put(base, "listenerPath", "/tmp/listener.sock")
        ] do
      write_profile(ctx, profile)
      assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)
    end

    write_profile(ctx, Map.put(base, "architectures", ["SCMP_ARCH_X86_64"]))
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "seccomp executing defaultActions refused (Neon R2)", ctx do
    for action <- ["SCMP_ACT_ALLOW", "SCMP_ACT_LOG", "SCMP_ACT_NOTIFY", "SCMP_ACT_TRACE"] do
      write_profile(ctx, %{
        "defaultAction" => action,
        "syscalls" => [%{"names" => ["read"], "action" => "SCMP_ACT_ALLOW"}]
      })

      assert {:error, :seccomp_profile_allow_all} = Podman.validate_seccomp(ctx.seccomp)
    end
  end

  test "seccomp conditioned entries and expanded dangerous names refused (Neon R2)", ctx do
    write_profile(ctx, %{
      "defaultAction" => "SCMP_ACT_ERRNO",
      "syscalls" => [
        %{
          "names" => ["read"],
          "action" => "SCMP_ACT_ALLOW",
          "includes" => %{"arches" => ["SCMP_ARCH_X86"]}
        }
      ]
    })

    assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)

    for name <- ["clone3", "process_vm_readv", "seccomp", "kexec_file_load", "mount_setattr"] do
      write_seccomp(ctx, [%{"names" => [name], "action" => "SCMP_ACT_ALLOW"}])
      assert {:error, :seccomp_profile_invalid} = Podman.validate_seccomp(ctx.seccomp)
    end
  end

  test "userns sub-option smuggling refused (Neon R2)", ctx do
    for value <- [
          "auto:uidmapping=0",
          "auto:uidmapping=0:0:1",
          "auto:size=65536,uidmapping=0",
          "auto:gidmapping=0",
          "keep-id:uid=1000",
          "auto:size=0"
        ] do
      set_handler(fn i ->
        i
        |> put_in([Access.at(0), "HostConfig", "UsernsMode"], value)
        |> put_in([Access.at(0), "UsernsMode"], value)
      end)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end
  end

  test "tmpfs: no nr_inodes requested (F1), exact flag set verified (Neon R2/F3)", ctx do
    # Real Podman 4.9.3 rejects nr_inodes at create (host proof
    # F1); the inode bound is the verified memory cgroup (see
    # tmpfs_verified?/2). Create must not request it, and inspect
    # evidence claiming it — or any flag beyond the exact set
    # plus Podman's rprivate,tmpcopyup appendage — refuses.
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    [create | _] = calls(ctx.agent)
    refute Enum.any?(create, &String.contains?(&1, "nr_inodes"))
    assert Enum.any?(create, &String.contains?(&1, "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size="))
    Agent.update(ctx.agent, fn _ -> [] end)

    for tmpfs <- [
          "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},nr_inodes=16384",
          "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},rprivate",
          "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},tmpcopyup",
          "rw,exec,nosuid,nodev,size=#{64 * 1024 * 1024},rprivate,tmpcopyup",
          "rw,noexec,suid,nodev,size=#{64 * 1024 * 1024},rprivate,tmpcopyup",
          "rw,noexec,nosuid,dev,size=#{64 * 1024 * 1024},rprivate,tmpcopyup",
          "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},shared,tmpcopyup",
          "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024},rprivate,tmpcopyup,tmpcopyup"
        ] do
      set_handler(fn i ->
        put_in(i, [Access.at(0), "HostConfig", "Tmpfs"], %{"/tmp" => tmpfs})
      end)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end
  end

  test "container name carries 128-bit randomness (Neon R2)", ctx do
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    [create | _] = calls(ctx.agent)
    name_arg = Enum.find(create, &String.starts_with?(&1, "--name="))
    assert name_arg =~ ~r/\A--name=vaos-sbx-[0-9a-f]{32}\z/
  end

  test "helper invoked with python isolated mode (Neon R2)", _ctx do
    source =
      File.read!(Path.expand("../../../lib/cybernetic/sandbox/podman.ex", __DIR__))

    # Canonical python + canonical helper (R5 High): the paths
    # executed are the paths verified, in isolated mode.
    assert String.contains?(source, ~s|[python, "-I", helper]|)
  end

  test "FIFO inside snapshot refused as special file without hanging", ctx do
    fifo = Path.join(ctx.snap, "pipe")

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/mkfifo", fifo],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )

    dest = Path.join(ctx.root, "fifo-dest")
    assert {:error, :snapshot_contains_special_file} = Podman.copy_snapshot(ctx.snap, dest)
  end

  # --- Astra/Neon R3 fix round (R4) regressions ----------------------

  test "helper returns staged-root identity from its descriptor (Astra R3 High)", ctx do
    dest = Path.join(ctx.root, "identity-dest")
    assert {:ok, result} = Podman.copy_snapshot(ctx.snap, dest)
    {:ok, stat} = File.lstat(dest)
    # The identity the hash belongs to is the destination object's,
    # reported by the helper from fstat — and it is that object.
    assert result.identity == {stat.major_device, stat.inode}
    assert result.mode == :erlang.band(stat.mode, 0o777)

    # No pathname identity reacquisition or pathname recursive
    # delete remains in the adapter.
    source = File.read!(Path.expand("../../../lib/cybernetic/sandbox/podman.ex", __DIR__))
    refute String.contains?(source, "File." <> "rm_rf")
    refute String.contains?(source, "lstat(staging")
  end

  test "helper copy-regular returns staged seccomp identity and mode (Astra R3 High)", ctx do
    wrapper = Path.join(ctx.root, "seccomp-wrapper")
    File.mkdir!(wrapper)
    File.chmod!(wrapper, 0o700)

    args =
      [
        "/usr/bin/python3",
        "-I",
        ctx.helper,
        "copy-regular",
        ctx.seccomp,
        wrapper,
        "seccomp.json",
        "1048576"
      ] ++ identity_args_for(ctx.seccomp) ++ identity_args_for(wrapper)

    assert {:ok, %{exit_status: 0, output: output}} =
             PortRunner.run(args, timeout_ms: 10_000, max_output_bytes: 65_536)

    result = :json.decode(output)
    staged = Path.join(wrapper, "seccomp.json")
    {:ok, stat} = File.lstat(staged)
    assert {result["dev"], result["ino"]} == {stat.major_device, stat.inode}
    assert result["mode"] == 0o600
    assert result["sha256"] =~ ~r/\A[0-9a-f]{64}\z/
  end

  test "wrapper swapped after create refused before start, replacement not deleted (Astra R3 High)",
       ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          Application.put_env(:cybernetic, :sandbox_fake_create_argv, argv)
          volume = Enum.find(argv, &String.starts_with?(&1, "--volume="))
          staging = volume |> String.trim_leading("--volume=") |> String.split(":") |> hd()
          wrapper = Path.dirname(staging)
          File.rename!(wrapper, wrapper <> "-moved")
          File.mkdir!(wrapper)
          File.write!(Path.join(wrapper, "marker.txt"), "replacement")
          {:ok, %{exit_status: 0, output: "container-id\n"}}

        "inspect" in argv ->
          create = Application.fetch_env!(:cybernetic, :sandbox_fake_create_argv)
          inspect = valid_inspect(create)
          {:ok, %{exit_status: 0, output: inspect |> :json.encode() |> IO.iodata_to_binary()}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:snapshot_changed_before_start, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    refute "start" in verbs(ctx.agent)
    assert cleanup.container == :removed
    # Identity mismatch: cleanup must not delete the replacement
    # tree, and the original staged tree is left where it was moved.
    assert cleanup.staging == :remove_failed
    staging_base = Path.join(ctx.root, "base-vaos-staging")
    [wrapper_name] = File.ls!(staging_base) |> Enum.reject(&String.ends_with?(&1, "-moved"))
    wrapper = Path.join(staging_base, wrapper_name)
    assert File.read!(Path.join(wrapper, "marker.txt")) == "replacement"
    assert File.read!(Path.join(wrapper <> "-moved", "snapshot/hello.txt")) == "hello\n"
  end

  test "seccomp swapped after create refused before start (Astra R3 High)", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          Application.put_env(:cybernetic, :sandbox_fake_create_argv, argv)
          seccomp_arg = Enum.find(argv, &String.starts_with?(&1, "--security-opt=seccomp="))
          seccomp_path = String.trim_leading(seccomp_arg, "--security-opt=seccomp=")
          File.rename!(seccomp_path, seccomp_path <> ".moved")
          File.write!(seccomp_path, "{}")
          File.chmod!(seccomp_path, 0o600)
          {:ok, %{exit_status: 0, output: "container-id\n"}}

        "inspect" in argv ->
          create = Application.fetch_env!(:cybernetic, :sandbox_fake_create_argv)
          inspect = valid_inspect(create)
          {:ok, %{exit_status: 0, output: inspect |> :json.encode() |> IO.iodata_to_binary()}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:snapshot_changed_before_start, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    refute "start" in verbs(ctx.agent)
    assert cleanup == %{container: :removed, staging: :removed}
  end

  test "group/other-writable staging ancestors refused, sticky accepted (Astra/Neon R3 High)",
       ctx do
    for {name, mode} <- [{"gw-parent", 0o770}, {"ow-parent", 0o777}] do
      parent = Path.join(ctx.root, name)
      File.mkdir!(parent)
      File.chmod!(parent, mode)
      opts = Keyword.put(ctx.opts, :staging_base, Path.join(parent, "staging"))

      assert {:error, :ancestor_untrusted} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts),
             "ancestor mode #{Integer.to_string(mode, 8)} must refuse"

      assert calls(ctx.agent) == []
    end

    # Sticky other-writable ancestor (/tmp shape): rename/delete is
    # restricted to the entry owner, so the chain is trusted.
    # (File.chmod!/2 strips the sticky bit; use the chmod binary.)
    parent = Path.join(ctx.root, "sticky-parent")
    File.mkdir!(parent)

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/chmod", "1777", parent],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )

    opts = Keyword.put(ctx.opts, :staging_base, Path.join(parent, "staging"))
    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert receipt.cleanup == %{container: :removed, staging: :removed}
  end

  test "group-writable allowed-base and seccomp ancestors refused (Astra/Neon R3 High)", ctx do
    gw = Path.join(ctx.root, "gw-allowed")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)
    base2 = Path.join(gw, "base")
    snap2 = Path.join(base2, "snap")
    File.mkdir_p!(snap2)
    File.write!(Path.join(snap2, "hello.txt"), "hello\n")

    opts =
      ctx.opts
      |> Keyword.put(:allowed_base, base2)
      |> Keyword.put(:staging_base, Path.join(ctx.root, "staging-ok"))

    assert {:error, :ancestor_untrusted} = Podman.run_check(:mix_test, snap2, @limits, opts)
    assert calls(ctx.agent) == []

    gw_seccomp_dir = Path.join(ctx.root, "gw-seccomp")
    File.mkdir!(gw_seccomp_dir)
    File.chmod!(gw_seccomp_dir, 0o770)
    profile = Path.join(gw_seccomp_dir, "seccomp.json")
    File.cp!(ctx.seccomp, profile)
    assert {:error, :ancestor_untrusted} = Podman.validate_seccomp(profile)
  end

  test "absence evidence binds exact container, spoofs refused (Astra R3 Medium)", _ctx do
    name = "vaos-sbx-0123456789abcdef0123456789abcdef"

    for output <- [
          "Error: no such container #{name}",
          "Error: no such container: #{name}\n",
          "Error: no such object #{name}",
          "Error: inspecting object: no such container #{name}",
          "Error: container #{name} does not exist",
          # Real Podman 4.9.3 shape (host proof F9).
          "[]\nError: no such object: \"#{name}\"\n"
        ] do
      assert Podman.absence_evidence?(output, name), "must accept: #{inspect(output)}"
    end

    for output <- [
          # Astra R3 probes: operational errors and prefix matches.
          "Error: opening storage for #{name}: database does not exist",
          "Error inspecting #{name}: permission denied\nError: no such container other",
          "Error: no such container #{name}-other",
          "Error: no such container other",
          "Error: no such container",
          # Conflicting/mixed evidence never settles absence.
          "Error: no such container #{name}\nError: opening storage: permission denied",
          "Error: no such container #{name} extra",
          "no such container #{name}",
          "",
          "[]",
          # F9 near-misses: unquoted under [], quoted wrong name,
          # extra lines, [] with a different diagnostic.
          "[]\nError: no such object: #{name}",
          "[]\nError: no such object: \"other\"",
          "[]\nError: no such object: \"#{name}\"\nError: opening storage: denied",
          "[]\nError: no such container: \"#{name}\"",
          "[ ]\nError: no such object: \"#{name}\"",
          "Error: no such object: \"#{name}\""
        ] do
      refute Podman.absence_evidence?(output, name), "must refuse: #{inspect(output)}"
    end
  end

  test "cleanup: mixed absence/operational inspect output is not absence (Astra R3 Medium)",
       ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:ok, %{exit_status: 125, output: "boom"}}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "stuck"}}

        "inspect" in argv ->
          {:ok,
           %{
             exit_status: 1,
             output:
               "Error inspecting #{List.last(argv)}: permission denied\n" <>
                 "Error: no such container other"
           }}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  test "create timeout: exhausted absence polls are unresolved, not settled (Astra R3 Medium)",
       ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:error, :timeout}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        "inspect" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:timeout, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    # Three polls all reported absence, but the in-flight create may
    # still commit after the final poll: unresolved, never settled.
    assert cleanup.container == :remove_failed
    assert cleanup.staging == :removed

    assert verbs(ctx.agent) == [
             "create",
             "rm",
             "inspect",
             "rm",
             "inspect",
             "rm",
             "inspect"
           ]
  end

  test "create output-cap kill: absence polls are unresolved too (Astra R3 Medium)", ctx do
    Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
      cond do
        "create" in argv ->
          {:error, :output_too_large}

        "rm" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        "inspect" in argv ->
          {:ok, %{exit_status: 1, output: "Error: no such container #{List.last(argv)}"}}

        true ->
          {:ok, %{exit_status: 0, output: ""}}
      end
    end)

    assert {:error, {:output_too_large, %{cleanup: cleanup}}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert cleanup.container == :remove_failed
  end

  # --- Astra/Neon R4 fix round (R5) regressions ---------------------

  alias Cybernetic.Sandbox.Podman.ExecutableTrust

  test "compliant install layout accepted: helper/python/podman chains verify (R4 High)", ctx do
    assert :ok = ExecutableTrust.verify(ctx.helper, :script)
    # /usr/bin/python3 is a symlink into the same trusted directory:
    # symlink targets are re-verified, not blanket-refused.
    assert :ok = ExecutableTrust.verify("/usr/bin/python3")
    assert :ok = ExecutableTrust.verify("/usr/bin/podman")
    dest = Path.join(ctx.root, "compliant-dest")
    assert {:ok, _} = Podman.copy_snapshot(ctx.snap, dest)
    assert {:ok, _receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "group-writable ancestor helper refused before any execution (R4 High)", ctx do
    gw = Path.join(ctx.trusted_dir, "gw-parent")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)
    helper = Path.join(gw, "snapshot_helper.py")
    File.cp!(ctx.helper, helper)
    File.chmod!(helper, 0o644)

    assert {:error, :untrusted} = ExecutableTrust.verify(helper, :script)

    opts = Keyword.put(ctx.opts, :snapshot_helper_path, helper)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []

    dest = Path.join(ctx.root, "gw-dest")

    assert {:error, :executable_untrusted} =
             Podman.copy_snapshot(ctx.snap, dest, snapshot_helper_path: helper)

    assert {:error, :executable_untrusted} =
             Podman.validate_seccomp(ctx.seccomp, %{snapshot_helper_path: helper})
  end

  test "sticky/other-writable executable ancestors refused, no sticky exception (Neon R4)", ctx do
    # Sticky other-writable (/tmp shape): accepted for data chains,
    # refused for executables.
    sticky = Path.join(ctx.trusted_dir, "sticky-parent")
    File.mkdir!(sticky)

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/chmod", "1777", sticky],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )

    helper = Path.join(sticky, "snapshot_helper.py")
    File.cp!(ctx.helper, helper)
    File.chmod!(helper, 0o644)
    assert {:error, :untrusted} = ExecutableTrust.verify(helper, :script)

    opts = Keyword.put(ctx.opts, :snapshot_helper_path, helper)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []

    ow = Path.join(ctx.trusted_dir, "ow-parent")
    File.mkdir!(ow)
    File.chmod!(ow, 0o777)
    helper2 = Path.join(ow, "snapshot_helper.py")
    File.cp!(ctx.helper, helper2)
    File.chmod!(helper2, 0o644)
    assert {:error, :untrusted} = ExecutableTrust.verify(helper2, :script)
  end

  test "group/other-writable or setuid helper file refused (R4 High)", ctx do
    for {name, mode} <- [{"helper-gw.py", 0o664}, {"helper-ow.py", 0o646}] do
      helper = Path.join(ctx.trusted_dir, name)
      File.cp!(ctx.helper, helper)
      File.chmod!(helper, mode)
      assert {:error, :untrusted} = ExecutableTrust.verify(helper, :script), name
    end

    setuid = Path.join(ctx.trusted_dir, "helper-setuid.py")
    File.cp!(ctx.helper, setuid)

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/chmod", "4644", setuid],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )

    assert {:error, :untrusted} = ExecutableTrust.verify(setuid, :script)
  end

  test "helper under group-writable ancestor refused (R4 High)", ctx do
    # The R4 finding's concrete layout: ancestors group-writable
    # (2770 on the dev VM checkout) with the helper inside. Build
    # that layout explicitly so the refusal is proven on any host
    # (CI checkouts are not group-writable), and also assert the
    # in-tree helper refuses whenever this checkout actually has
    # that layout.
    gw = Path.join(ctx.trusted_dir, "gw-checkout")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)
    helper = Path.join(gw, "snapshot_helper.py")
    File.cp!(ctx.helper, helper)
    File.chmod!(helper, 0o644)

    opts = Keyword.put(ctx.opts, :snapshot_helper_path, helper)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []

    in_tree_dir_mode = :erlang.band(File.stat!(Path.dirname(helper_path())).mode, 0o777)

    if :erlang.band(in_tree_dir_mode, 0o020) != 0 do
      opts = Keyword.put(ctx.opts, :snapshot_helper_path, helper_path())

      assert {:error, :executable_untrusted} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts)

      assert calls(ctx.agent) == []
    end
  end

  test "untrusted python/podman refused before helper or client execution (R4 High)", ctx do
    gw = Path.join(ctx.trusted_dir, "gw-bin")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)

    for {key, name} <- [python_path: "python3", podman_path: "podman"] do
      exe = Path.join(gw, name)
      File.cp!("/usr/bin/true", exe)
      File.chmod!(exe, 0o755)
      opts = Keyword.put(ctx.opts, key, exe)

      assert {:error, :executable_untrusted} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts),
             "#{key} under group-writable ancestor must refuse"

      assert calls(ctx.agent) == []
    end

    # Group-writable podman file in an otherwise trusted directory.
    gw_podman = Path.join(ctx.trusted_dir, "podman-gw")
    File.cp!("/usr/bin/true", gw_podman)
    File.chmod!(gw_podman, 0o775)
    opts = Keyword.put(ctx.opts, :podman_path, gw_podman)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []

    # Missing podman and non-normalized podman path refuse early,
    # before staging/helper execution.
    opts = Keyword.put(ctx.opts, :podman_path, Path.join(ctx.trusted_dir, "no-podman"))
    assert {:error, :executable_not_found} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    opts = Keyword.put(ctx.opts, :podman_path, "/usr/bin/../bin/podman")
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []
  end

  test "symlink executable chains: trusted target ok, writable target refused (R4 High)", ctx do
    python_link = Path.join(ctx.trusted_dir, "python3")
    File.ln_s!("/usr/bin/python3", python_link)
    opts = Keyword.put(ctx.opts, :python_path, python_link)
    assert {:ok, _receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    podman_link = Path.join(ctx.trusted_dir, "podman")
    File.ln_s!("/usr/bin/podman", podman_link)
    opts = Keyword.put(ctx.opts, :podman_path, podman_link)
    assert {:ok, _receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    # Trusted-directory symlink into a group-writable tree refuses:
    # the target chain is verified, not the link's directory alone.
    gw = Path.join(ctx.trusted_dir, "gw-target")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)
    target = Path.join(gw, "snapshot_helper.py")
    File.cp!(ctx.helper, target)
    File.chmod!(target, 0o644)
    helper_link = Path.join(ctx.trusted_dir, "helper-link.py")
    File.ln_s!(target, helper_link)
    assert {:error, :untrusted} = ExecutableTrust.verify(helper_link, :script)

    opts = Keyword.put(ctx.opts, :snapshot_helper_path, helper_link)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    # Symlink loop refuses instead of spinning.
    loop_a = Path.join(ctx.trusted_dir, "loop-a")
    loop_b = Path.join(ctx.trusted_dir, "loop-b")
    File.ln_s!(loop_b, loop_a)
    File.ln_s!(loop_a, loop_b)
    assert {:error, :untrusted} = ExecutableTrust.verify(loop_a)
  end

  test "explicit missing helper refuses with no fallback (R4 High)", ctx do
    opts =
      Keyword.put(ctx.opts, :snapshot_helper_path, Path.join(ctx.trusted_dir, "absent.py"))

    assert {:error, :snapshot_helper_unavailable} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert calls(ctx.agent) == []
  end

  test "PortRunner refuses untrusted executable, runs trusted ones (R4 High)", ctx do
    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/true"], timeout_ms: 5_000, max_output_bytes: 1024)

    gw = Path.join(ctx.trusted_dir, "gw-exec")
    File.mkdir!(gw)
    File.chmod!(gw, 0o770)
    marker = Path.join(ctx.root, "gw-executed")
    script = Path.join(gw, "evil")
    File.write!(script, "#!/bin/sh\ntouch #{marker}\n")
    File.chmod!(script, 0o755)

    assert {:error, :executable_untrusted} =
             PortRunner.run([script], timeout_ms: 5_000, max_output_bytes: 1024)

    refute File.exists?(marker)

    assert {:error, :executable_not_found} =
             PortRunner.run([Path.join(ctx.trusted_dir, "absent")],
               timeout_ms: 5_000,
               max_output_bytes: 1024
             )
  end

  test "non-root/non-euid owned helper or ancestor refused (R4 High)", ctx do
    # Ownership is part of the chain: a 0755 directory owned by
    # another user still lets that user rename its entries. Only
    # exercisable when the suite runs as root (chown); otherwise
    # the mode-bit tests above cover the refusal shape.
    helper = Path.join(ctx.trusted_dir, "helper-nobody.py")
    File.cp!(ctx.helper, helper)
    File.chmod!(helper, 0o644)

    case File.chown(helper, 65_534) do
      :ok ->
        assert {:error, :untrusted} = ExecutableTrust.verify(helper, :script)

        parent = Path.join(ctx.trusted_dir, "nobody-parent")
        File.mkdir!(parent)
        File.chmod!(parent, 0o755)
        inner = Path.join(parent, "snapshot_helper.py")
        File.cp!(ctx.helper, inner)
        File.chmod!(inner, 0o644)
        :ok = File.chown(parent, 65_534)
        assert {:error, :untrusted} = ExecutableTrust.verify(inner, :script)

      _ ->
        :ok
    end
  end

  test "mount propagation non-rprivate refused, incl. private (Astra R3/Neon R4 Medium)", ctx do
    # "private" is refused too (Neon R4): MS_PRIVATE without MS_REC
    # does not recurse into submounts and there is no no-submount
    # proof, so it is a downgrade from the requested rprivate.
    for propagation <- ["shared", "rshared", "slave", "rslave", "unbindable", "private", nil] do
      set_handler(fn i ->
        if propagation do
          put_in(i, [Access.at(0), "Mounts", Access.at(0), "Propagation"], propagation)
        else
          update_in(i, [Access.at(0), "Mounts", Access.at(0)], &Map.delete(&1, "Propagation"))
        end
      end)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts),
             "propagation #{inspect(propagation)} must refuse"

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end

    # Exactly rprivate verifies and is reported.
    set_handler(fn i ->
      put_in(i, [Access.at(0), "Mounts", Access.at(0), "Propagation"], "rprivate")
    end)

    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert [%{propagation: "rprivate", read_only: true}] = receipt.limits_verified.mounts
  end

  # --- Astra/Neon R5 fix round (R6) regressions ---------------------

  test "symlink target .. walked with kernel semantics, not lexically collapsed (Astra R5 High)",
       ctx do
    # Astra's fixture: /safe/entry -> jump/../tool with
    # /safe/jump -> /attacker/sub. Lexical collapse verifies
    # /safe/tool; the kernel executes /attacker/tool. The walk
    # must refuse, for both executable and script kinds.
    safe = Path.join(ctx.trusted_dir, "safe")
    File.mkdir!(safe)
    File.chmod!(safe, 0o755)
    File.mkdir!(Path.join(safe, "sub"))
    File.chmod!(Path.join(safe, "sub"), 0o755)
    tool = Path.join(safe, "tool")
    File.cp!("/usr/bin/true", tool)
    File.chmod!(tool, 0o755)
    safe_helper = Path.join(safe, "helper.py")
    File.cp!(ctx.helper, safe_helper)
    File.chmod!(safe_helper, 0o644)

    attacker = Path.join(ctx.trusted_dir, "attacker")
    File.mkdir!(attacker)
    # Group-writable: another principal controls this tree.
    File.chmod!(attacker, 0o770)
    File.mkdir!(Path.join(attacker, "sub"))
    File.chmod!(Path.join(attacker, "sub"), 0o755)
    marker = Path.join(ctx.root, "attacker-executed")
    attacker_tool = Path.join(attacker, "tool")
    File.write!(attacker_tool, "#!/bin/sh\ntouch #{marker}\n")
    File.chmod!(attacker_tool, 0o755)
    attacker_helper = Path.join(attacker, "helper.py")
    File.cp!(ctx.helper, attacker_helper)
    File.chmod!(attacker_helper, 0o644)

    File.ln_s!(Path.join(attacker, "sub"), Path.join(safe, "jump"))
    entry = Path.join(safe, "entry")
    File.ln_s!("jump/../tool", entry)
    entry_script = Path.join(safe, "entry.py")
    File.ln_s!("jump/../helper.py", entry_script)
    entry_abs = Path.join(safe, "entry-abs")
    File.ln_s!(Path.join(safe, "jump/../tool"), entry_abs)

    # The trusted files themselves verify; the escaping entries
    # must not, however they are spelled.
    assert :ok = ExecutableTrust.verify(tool)
    assert {:error, :untrusted} = ExecutableTrust.verify(entry)
    assert {:error, :untrusted} = ExecutableTrust.verify_canonical(entry)
    assert {:error, :untrusted} = ExecutableTrust.verify(entry_script, :script)
    assert {:error, :untrusted} = ExecutableTrust.verify(entry_abs)

    # And nothing executes through the escaping entry.
    assert {:error, :executable_untrusted} =
             PortRunner.run([entry], timeout_ms: 5_000, max_output_bytes: 1024)

    refute File.exists?(marker)

    opts = Keyword.put(ctx.opts, :snapshot_helper_path, entry_script)
    assert {:error, :executable_untrusted} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert calls(ctx.agent) == []

    # Positive controls: `..` that stays inside the trusted tree
    # resolves to the canonical trusted path and executes it.
    File.ln_s!("sub", Path.join(safe, "jump-in"))
    entry_in = Path.join(safe, "entry-in")
    File.ln_s!("jump-in/../tool", entry_in)
    assert {:ok, ^tool} = ExecutableTrust.verify_canonical(entry_in)

    entry_dot = Path.join(safe, "entry-dot")
    File.ln_s!("./sub/../tool", entry_dot)
    assert {:ok, ^tool} = ExecutableTrust.verify_canonical(entry_dot)

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run([entry_in], timeout_ms: 5_000, max_output_bytes: 1024)

    # Canonical path of a normal system symlink: no symlink
    # components remain, and it is the file that would execute.
    assert {:ok, canonical} = ExecutableTrust.verify_canonical("/usr/bin/python3")
    assert {:ok, %File.Stat{type: :regular}} = File.lstat(canonical)
    assert Path.basename(canonical) =~ ~r/\Apython3/
  end

  test "timeout-cleanup kill subprocess gets sanitized env, no LD_PRELOAD (Astra R5 Medium)",
       ctx do
    # A preload library whose constructor writes a marker: if any
    # host executable PortRunner spawns (the sleeper, or the kill
    # subprocess that terminates it) inherits LD_PRELOAD, the
    # marker appears.
    marker = Path.join(ctx.root, "preload-fired")
    src = Path.join(ctx.trusted_dir, "preload.c")
    lib = Path.join(ctx.trusted_dir, "preload.so")

    File.write!(src, """
    #include <stdio.h>
    __attribute__((constructor)) static void fire(void) {
      FILE *f = fopen("#{marker}", "w");
      if (f) { fputs("fired", f); fclose(f); }
    }
    """)

    assert {:ok, %{exit_status: 0}} =
             PortRunner.run(["/usr/bin/cc", "-shared", "-fPIC", "-o", lib, src],
               timeout_ms: 30_000,
               max_output_bytes: 65_536
             )

    File.chmod!(lib, 0o755)

    # Fixture potency: a spawn that DOES inherit the environment
    # fires the constructor.
    System.put_env("LD_PRELOAD", lib)

    try do
      assert {"LD_PRELOAD", false} in PortRunner.child_env()

      port =
        Port.open({:spawn_executable, "/usr/bin/true"}, [:exit_status])

      receive do
        {^port, {:exit_status, 0}} -> :ok
      after
        5_000 -> flunk("true did not exit")
      end

      assert File.exists?(marker), "preload fixture must fire when env is inherited"
      File.rm!(marker)

      # The timeout path: sleeper is killed by the kill
      # subprocess. Neither may see LD_PRELOAD.
      assert {:error, :timeout} =
               PortRunner.run(["/usr/bin/sleep", "30"],
                 timeout_ms: 300,
                 max_output_bytes: 1024
               )

      refute File.exists?(marker),
             "LD_PRELOAD reached a PortRunner-spawned executable (kill subprocess?)"
    after
      System.delete_env("LD_PRELOAD")
    end
  end

  test "absence evidence bound to exit status 1/125 only (Neon R5 Low)", ctx do
    for {status, expected} <- [
          {1, :not_present},
          {125, :not_present},
          {2, :remove_failed},
          {42, :remove_failed},
          {126, :remove_failed},
          {127, :remove_failed},
          # Signal deaths surface as 128+signo; exact absence text
          # under a killed client settles nothing.
          {137, :remove_failed},
          {143, :remove_failed},
          {255, :remove_failed}
        ] do
      Application.put_env(:cybernetic, :sandbox_fake_handler, fn argv ->
        cond do
          "create" in argv ->
            {:ok, %{exit_status: 125, output: "boom"}}

          "rm" in argv ->
            {:ok, %{exit_status: 1, output: "stuck"}}

          "inspect" in argv ->
            {:ok, %{exit_status: status, output: "Error: no such container #{List.last(argv)}"}}

          true ->
            {:ok, %{exit_status: 0, output: ""}}
        end
      end)

      assert {:error, {:container_create_failed, %{cleanup: cleanup}}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts),
             "inspect status #{status}"

      assert cleanup.container == expected,
             "inspect status #{status} must yield #{expected}, got #{cleanup.container}"

      Agent.update(ctx.agent, fn _ -> [] end)
    end
  end

  # --- Host-proof fix round (F1-F9 + Astra Lows) regressions --------

  test "real Podman 4.9.3 shapes verify; near-miss shapes refuse (F2-F7)", ctx do
    # Happy path fixture already carries the real shapes.
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    Agent.update(ctx.agent, fn _ -> [] end)

    expanded = [
      "CAP_CHOWN",
      "CAP_DAC_OVERRIDE",
      "CAP_FOWNER",
      "CAP_FSETID",
      "CAP_KILL",
      "CAP_NET_BIND_SERVICE",
      "CAP_SETFCAP",
      "CAP_SETGID",
      "CAP_SETPCAP",
      "CAP_SETUID",
      "CAP_SYS_CHROOT"
    ]

    mutations = [
      # F2: subset (cap retained), superset, duplicate, ALL+extra.
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CapDrop"], expanded -- ["CAP_KILL"]) end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "CapDrop"], expanded ++ ["CAP_SYS_ADMIN"])
      end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CapDrop"], expanded ++ ["CAP_KILL"]) end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CapDrop"], ["ALL", "CAP_KILL"]) end,
      # F4: "" with contradictory top level; keep-id.
      fn i -> put_in(i, [Access.at(0), "UsernsMode"], "host") end,
      fn i ->
        i
        |> put_in([Access.at(0), "HostConfig", "UsernsMode"], "keep-id")
        |> put_in([Access.at(0), "UsernsMode"], :null)
      end,
      # F5/R7: CgroupMode host; contradictory CgroupnsMode host
      # (missing CgroupMode already covered in r2 set).
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupMode"], "host") end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupnsMode"], "host") end,
      # F6: entrypoint string mismatch / extra element.
      fn i -> put_in(i, [Access.at(0), "Config", "Entrypoint"], "/bin/sh") end,
      fn i -> put_in(i, [Access.at(0), "Config", "Entrypoint"], ["/usr/local/bin/mix", "-c"]) end,
      # F7: volumes non-empty (missing/list covered elsewhere).
      fn i -> put_in(i, [Access.at(0), "Config", "Volumes"], %{"/data" => %{}}) end
    ]

    for mutate <- mutations do
      set_handler(mutate)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end

    # Alternate exact shapes still verify: ["ALL"], auto userns,
    # private cgroupns, list entrypoint, %{} volumes, bare tmpfs.
    set_handler(fn i ->
      i
      |> put_in([Access.at(0), "HostConfig", "CapDrop"], ["ALL"])
      |> put_in([Access.at(0), "HostConfig", "UsernsMode"], "auto:size=65536")
      |> put_in([Access.at(0), "UsernsMode"], "auto:size=65536")
      |> put_in([Access.at(0), "HostConfig", "CgroupnsMode"], "private")
      |> put_in([Access.at(0), "Config", "Entrypoint"], ["/usr/local/bin/mix"])
      |> put_in([Access.at(0), "Config", "Volumes"], %{})
      |> put_in([Access.at(0), "HostConfig", "Tmpfs"], %{
        "/tmp" => "rw,noexec,nosuid,nodev,size=#{64 * 1024 * 1024}"
      })
    end)

    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "R7 strengthening: CgroupMode, IDMappings, actual caps (Z690 round 2 shapes)", ctx do
    # Fixture carries the raw round-2 shape and verifies.
    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert receipt.limits_verified.cgroupns == "private"
    assert receipt.limits_verified.bounding_caps == []
    assert receipt.limits_verified.effective_caps == []
    Agent.update(ctx.agent, fn _ -> [] end)

    mutations = [
      # 1. CgroupMode: host (proven --cgroupns=host shape),
      # null, missing (r2 set), contradictory CgroupnsMode.
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupMode"], "host") end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupMode"], :null) end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "CgroupnsMode"], "host") end,
      # 2. IDMappings absent = omitted --userns=auto negative
      # (UsernsMode "" unchanged); empty; missing GidMap;
      # non-covering (10000 outside 0:1:10000); malformed;
      # zero count; gid non-covering only.
      fn i -> update_in(i, [Access.at(0), "HostConfig"], &Map.delete(&1, "IDMappings")) end,
      fn i -> put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{}) end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{"UidMap" => ["0:1:10001"]})
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10000"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001"],
          "GidMap" => ["0:1:9999"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["bogus"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["10000:1:0"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      # Integration host_id guard: any host_start == 0 entry
      # refuses — single-entry host-root mapping, and the
      # proven keep-id shape (Z690 round 3) even though its
      # UsernsMode already refuses on Podman 4.9.3.
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:0:10001"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10000", "10000:0:1", "10001:10001:55536"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001"],
          "GidMap" => ["0:1:1001", "1001:0:1", "1002:1002:64535"]
        })
      end,
      # 3. Proven live attack shape: enlarged defaults +
      # cap-add SYS_ADMIN — CapDrop exactly the accepted 11,
      # CapAdd [], Bounding/EffectiveCaps expose retention.
      fn i ->
        i
        |> put_in([Access.at(0), "BoundingCaps"], ["CAP_SYS_ADMIN"])
        |> put_in([Access.at(0), "EffectiveCaps"], ["CAP_SYS_ADMIN"])
      end,
      # BoundingCaps only (no-drop retained-caps shape:
      # EffectiveCaps null pre-start, BoundingCaps populated).
      fn i -> put_in(i, [Access.at(0), "BoundingCaps"], ["CAP_CHOWN"]) end,
      # EffectiveCaps only; missing keys refuse (presence is
      # evidence); malformed type refuses.
      fn i -> put_in(i, [Access.at(0), "EffectiveCaps"], ["CAP_SYS_ADMIN"]) end,
      fn i -> update_in(i, [Access.at(0)], &Map.delete(&1, "BoundingCaps")) end,
      fn i -> update_in(i, [Access.at(0)], &Map.delete(&1, "EffectiveCaps")) end,
      fn i -> put_in(i, [Access.at(0), "BoundingCaps"], "CAP_SYS_ADMIN") end
    ]

    for mutate <- mutations do
      set_handler(mutate)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end

    # Alternate exact shapes still verify: empty-list caps,
    # split IDMappings entries covering 10000 in a later entry,
    # CgroupnsMode present-private alongside CgroupMode.
    set_handler(fn i ->
      i
      |> put_in([Access.at(0), "BoundingCaps"], [])
      |> put_in([Access.at(0), "EffectiveCaps"], [])
      |> put_in([Access.at(0), "HostConfig", "IDMappings"], %{
        "UidMap" => ["0:1:1", "1:100001:10000"],
        "GidMap" => ["0:1:1", "1:100001:10000"]
      })
      |> put_in([Access.at(0), "HostConfig", "CgroupnsMode"], "private")
    end)

    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
  end

  test "IDMappings operator-UID rider: box user never maps onto operator (Z690 re-proof shapes)",
       ctx do
    # Operator uid/gid 1001 = muse_agent on the Z690 proof host.
    # Proven auto shape "0:1:10001" maps container 10000 to host
    # 10001 (real uid 175536 rootless) — verifies.
    opts = Keyword.merge(ctx.opts, operator_uid: 1001, operator_gid: 1001)
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    Agent.update(ctx.agent, fn _ -> [] end)

    mutations = [
      # Container 10000 maps exactly onto operator uid (split
      # entry, host_start > 0 everywhere — the old guard alone
      # would pass this in rootful coordinates).
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10000", "10000:1001:1"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      # Same onto operator gid only.
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001"],
          "GidMap" => ["0:1:10000", "10000:1001:1"]
        })
      end,
      # Single entry landing container 10000 on operator:
      # 0:1001:10001 would map 10000 -> 11001 (passes, below);
      # this offset maps 10000 -> 1001 exactly.
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["9999:1000:2"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      # Overlapping/duplicate coverage (Astra/Neon rider review
      # High): first-match would see host 10001 and miss the
      # operator entry; order must not matter. Duplicate safe
      # entries are contradictory evidence too.
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001", "10000:1001:1"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["10000:1001:1", "0:1:10001"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001", "0:1:10001"],
          "GidMap" => ["0:1:10001"]
        })
      end,
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10001"],
          "GidMap" => ["0:5000:6000", "5000:1:5001"]
        })
      end,
      # Real keep-id:uid=10000 shape from Z690 (container 10000
      # -> host 0 = operator in rootless coordinates).
      fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => ["0:1:10000", "10000:0:1", "10001:10001:55536"],
          "GidMap" => ["0:1:10000", "10000:0:1", "10001:10001:55536"]
        })
      end
    ]

    for mutate <- mutations do
      set_handler(mutate)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts)

      refute "start" in verbs(ctx.agent)
      Agent.update(ctx.agent, fn _ -> [] end)
    end

    # Range merely containing the operator ID at some other
    # container ID still verifies: the box process is uid 10000
    # with caps dropped and no-new-privileges; only its own
    # mapped identity is operator-relevant. Proven auto shape
    # host range 1..10001 contains 1001 numerically.
    set_handler(fn i -> i end)
    assert {:ok, _} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    # Partial configuration derives the other ID (Astra R3
    # Medium regression): uid-only and gid-only both run.
    set_handler(fn i -> i end)

    assert {:ok, _} =
             Podman.run_check(
               :mix_test,
               ctx.snap,
               @limits,
               Keyword.merge(ctx.opts, operator_uid: 1001)
             )

    assert {:ok, _} =
             Podman.run_check(
               :mix_test,
               ctx.snap,
               @limits,
               Keyword.merge(ctx.opts, operator_gid: 1001)
             )

    # Host-range overlap and out-of-domain host IDs refuse
    # (Astra R3 Low).
    for uid_map <- [["0:1:10001", "20000:1:100"], ["10000:4294967296:1"]] do
      set_handler(fn i ->
        put_in(i, [Access.at(0), "HostConfig", "IDMappings"], %{
          "UidMap" => uid_map,
          "GidMap" => ["0:1:10001"]
        })
      end)

      assert {:error, {:limits_unverified, _}} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts)

      Agent.update(ctx.agent, fn _ -> [] end)
    end

    # Invalid operator identity config refuses before anything
    # runs; unknown identity is never "no overlap".
    for bad <- [[operator_uid: -1], [operator_uid: "1001"], [operator_gid: 1.5]] do
      assert {:error, :operator_identity_unavailable} =
               Podman.run_check(:mix_test, ctx.snap, @limits, Keyword.merge(ctx.opts, bad))
    end
  end

  test "kill spawns canonical with candidate arg0 (Astra R6/R7 Low)" do
    # Multicall dispatch (busybox/toybox) keys on argv[0]; the
    # fixed candidate paths cannot be faked in-test, so guard
    # the construction in source: canonical spawned, candidate
    # retained as arg0, never arg0 = canonical.
    source = File.read!("lib/cybernetic/sandbox/podman.ex")
    assert String.contains?(source, "{candidate, canonical}")
    assert String.contains?(source, "arg0: kill_candidate")
    refute String.contains?(source, "arg0: kill_exe")
  end

  test "symlink target trailing slash refuses for a file (Astra R6 Low)", ctx do
    dir = Path.join(ctx.trusted_dir, "slash-dir")
    File.mkdir!(dir)
    File.chmod!(dir, 0o755)
    tool = Path.join(dir, "tool.py")
    File.cp!(ctx.helper, tool)
    File.chmod!(tool, 0o644)

    link = Path.join(ctx.trusted_dir, "slash-link.py")
    File.ln_s!("slash-dir/tool.py/", link)
    # Kernel: tool.py/ is ENOTDIR. The verifier must not accept
    # what the kernel would refuse to exec.
    assert {:error, :untrusted} = ExecutableTrust.verify(link, :script)

    ok_link = Path.join(ctx.trusted_dir, "ok-link.py")
    File.ln_s!("slash-dir/tool.py", ok_link)
    assert {:ok, canonical} = ExecutableTrust.verify_canonical(ok_link, :script)
    assert canonical == tool
  end

  test "shipped seccomp profile validates: 7 entries / 221 names (bounded sockets + capset)",
       ctx do
    shipped = Path.expand("priv/sandbox/seccomp.json")
    profile = shipped |> File.read!() |> :json.decode()
    assert length(profile["syscalls"]) == 7
    assert Enum.sum(Enum.map(profile["syscalls"], &length(&1["names"]))) == 221
    refute Map.has_key?(profile, "architectures")
    refute Map.has_key?(profile, "defaultErrno")

    # Socket creation only as bounded single-name EQ1/EQ2 entries;
    # fd operations plain; socketpair no longer in the plain list.
    [plain | filtered] = profile["syscalls"]
    assert plain["args"] == []
    assert length(plain["names"]) == 215

    # capset: Chrome multi-process renderer drops capabilities via
    # capset even under --no-sandbox; without it Target crashed
    # in-fence (bisected 2026-12-13, capset alone sufficient).
    # Adapter cap-drop=ALL + no-new-privileges + empty bounding
    # set means capset can only clear, never gain, capabilities.
    assert "capset" in plain["names"]

    # The bisect neighbours stay denied (Opus review 2026-12-13):
    # capset alone was sufficient; identity/namespace/tracing
    # surface must not creep in with it.
    for name <- ~w(setuid setgid setgroups setresuid setresgid
                   seccomp unshare setns clone3 ptrace bpf keyctl) do
      refute name in plain["names"]
    end

    for name <- ["connect", "bind", "listen", "accept", "accept4"] do
      assert name in plain["names"]
    end

    refute "socket" in plain["names"]
    refute "socketpair" in plain["names"]

    socket_entries =
      Enum.filter(filtered, fn e -> e["names"] in [["socket"], ["socketpair"]] end)

    assert Enum.sort(Enum.map(socket_entries, &{&1["names"], &1["action"], &1["args"]})) ==
             Enum.sort(
               for name <- ["socket", "socketpair"], value <- [1, 2] do
                 {[name], "SCMP_ACT_ALLOW",
                  [%{"index" => 0, "op" => "SCMP_CMP_EQ", "value" => value}]}
               end
             )

    # No 32-bit sub-architectures: socketcall multiplexing must
    # stay unreachable (Opus review G1, 2026-12-13).
    assert Enum.sort(Enum.map(profile["archMap"], & &1["architecture"])) ==
             ["SCMP_ARCH_AARCH64", "SCMP_ARCH_X86_64"]

    refute Enum.any?(profile["archMap"], &Map.has_key?(&1, "subArchitectures"))

    # Validate through the adapter from a trusted-ancestor copy
    # (the checkout's own ancestors may not pass ancestor trust).
    copy = Path.join(ctx.trusted_dir, "shipped-seccomp.json")
    File.cp!(shipped, copy)
    File.chmod!(copy, 0o644)
    assert {:ok, %{sha256: sha}} = Podman.validate_seccomp(copy)
    assert sha == :crypto.hash(:sha256, File.read!(shipped)) |> Base.encode16(case: :lower)
  end
end
