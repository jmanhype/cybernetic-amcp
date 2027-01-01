defmodule Cybernetic.Sandbox.PodmanDispatchTest.FakeTransport do
  @moduledoc false
  @behaviour Cybernetic.Sandbox.Podman.DispatchTransport

  @impl true
  def run_remote(dispatch, argv, _opts) do
    handler = Application.fetch_env!(:cybernetic, :dispatch_fake_handler)
    agent = Application.fetch_env!(:cybernetic, :dispatch_fake_calls)
    Agent.update(agent, &[{:remote, argv} | &1])
    handler.({:remote, dispatch, argv})
  end

  @impl true
  def transfer(dispatch, local_paths, remote_dir, _opts) do
    handler = Application.fetch_env!(:cybernetic, :dispatch_fake_handler)
    agent = Application.fetch_env!(:cybernetic, :dispatch_fake_calls)
    Agent.update(agent, &[{:transfer, local_paths, remote_dir} | &1])
    handler.({:transfer, dispatch, local_paths, remote_dir})
  end
end

defmodule Cybernetic.Sandbox.PodmanDispatchTest.FakeLocalRunner do
  @moduledoc false
  @behaviour Cybernetic.Sandbox.Podman.Runner

  @impl true
  def run(argv, _opts) do
    handler = Application.fetch_env!(:cybernetic, :dispatch_fake_local_handler)
    agent = Application.fetch_env!(:cybernetic, :dispatch_fake_local_calls)
    Agent.update(agent, &[argv | &1])
    handler.(argv)
  end
end

defmodule Cybernetic.Sandbox.PodmanDispatchTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Sandbox.Podman
  alias Cybernetic.Sandbox.Podman.Dispatch
  alias Cybernetic.Sandbox.PodmanDispatchTest.FakeLocalRunner
  alias Cybernetic.Sandbox.PodmanDispatchTest.FakeTransport

  @pinned "localhost/vaos-check@sha256:" <> String.duplicate("a", 64)
  @remote_image "localhost/vaos-check@sha256:" <> String.duplicate("b", 64)
  @image_id String.duplicate("c", 64)
  @remote_base "/home/muse_agent/.vaos-sandbox-dispatch"
  @wrapper @remote_base <> "/vaos-sbx-AbC_123"
  @limits %{
    timeout_ms: 10_000,
    max_memory_bytes: 268_435_456,
    max_cpu_ms: 10_000,
    max_output_bytes: 65_536
  }

  setup do
    root =
      Path.join(System.tmp_dir!(), "vaos-dispatch-test-#{System.unique_integer([:positive])}")

    base = Path.join(root, "base")
    snap = Path.join(base, "snap")
    File.mkdir_p!(Path.join(snap, "sub"))
    File.chmod!(root, 0o755)
    File.chmod!(base, 0o755)
    File.write!(Path.join(snap, "hello.txt"), "hello\n")
    File.write!(Path.join(snap, "sub/world.txt"), "world\n")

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

    trusted_root = System.get_env("VAOS_SBX_TRUSTED_TEST_ROOT") || "/usr/local/lib"

    trusted_dir =
      Path.join(trusted_root, "vaos-dispatch-test-#{System.unique_integer([:positive])}")

    File.mkdir!(trusted_dir)
    File.chmod!(trusted_dir, 0o755)
    helper = Path.join(trusted_dir, "snapshot_helper.py")
    File.cp!(Path.expand("../../../priv/sandbox/snapshot_helper.py", __DIR__), helper)
    File.chmod!(helper, 0o644)

    ssh_config = Path.join(root, "ssh_config")
    File.write!(ssh_config, "Host z690\n")
    File.chmod!(ssh_config, 0o600)
    known_hosts = Path.join(root, "known_hosts")
    File.write!(known_hosts, "192.168.1.67 ssh-ed25519 AAAA\n")
    File.chmod!(known_hosts, 0o644)

    {:ok, agent} = Agent.start_link(fn -> [] end)
    {:ok, local_agent} = Agent.start_link(fn -> [] end)
    Application.put_env(:cybernetic, :dispatch_fake_calls, agent)
    Application.put_env(:cybernetic, :dispatch_fake_local_calls, local_agent)
    Application.put_env(:cybernetic, :dispatch_fake_handler, &default_remote_handler/1)
    Application.put_env(:cybernetic, :dispatch_fake_local_handler, &default_local_handler/1)
    Application.delete_env(:cybernetic, :dispatch_fake_started)
    Application.delete_env(:cybernetic, :dispatch_fake_create_argv)
    Application.put_env(:cybernetic, :dispatch_fake_cache, %{})
    Application.delete_env(:cybernetic, :dispatch_fake_snapshot_path)
    Application.delete_env(:cybernetic, :dispatch_fake_seccomp_path)
    Application.delete_env(:cybernetic, :dispatch_fake_mismatch_used)
    Application.put_env(:cybernetic, :sandbox_podman, snapshot_helper_path: helper)

    on_exit(fn ->
      File.rm_rf(root)
      File.rm_rf(trusted_dir)

      for key <- [
            :dispatch_fake_calls,
            :dispatch_fake_local_calls,
            :dispatch_fake_handler,
            :dispatch_fake_local_handler,
            :dispatch_fake_started,
            :dispatch_fake_create_argv,
            :dispatch_fake_cache,
            :dispatch_fake_snapshot_path,
            :dispatch_fake_seccomp_path,
            :dispatch_fake_snapshot_hash,
            :dispatch_fake_seccomp_sha,
            :dispatch_fake_mismatch_used,
            :dispatch_fake_transfer_paths,
            :sandbox_podman
          ] do
        Application.delete_env(:cybernetic, key)
      end
    end)

    dispatch = %{
      host: "z690",
      ssh_config: ssh_config,
      known_hosts: known_hosts,
      remote_base: @remote_base,
      remote_operator_uid: 1001,
      remote_operator_gid: 1001,
      transport: FakeTransport
    }

    opts = [
      mode: :owner_beta,
      image: @pinned,
      checks: %{mix_test: ["/usr/local/bin/mix", "test"]},
      seccomp_profile: seccomp,
      allowed_base: base,
      podman_path: "/usr/bin/podman",
      snapshot_helper_path: helper,
      runner: FakeLocalRunner,
      dispatch: dispatch
    ]

    {:ok, root: root, base: base, snap: snap, opts: opts, agent: agent, local_agent: local_agent}
  end

  # --- fakes ---------------------------------------------------------

  defp default_local_handler(argv) do
    if Enum.take(argv, 3) == ["/usr/bin/podman", "image", "inspect"] do
      {:ok,
       %{
         exit_status: 0,
         output:
           :json.encode([
             %{
               "Id" => @image_id,
               "Digest" => "sha256:" <> String.duplicate("a", 64),
               "RepoTags" => ["localhost/vaos-check:1"]
             }
           ])
           |> IO.iodata_to_binary()
       }}
    else
      {:ok, %{exit_status: 1, output: "unexpected local podman call"}}
    end
  end

  defp default_remote_handler(call), do: remote_handler(call, [])

  defp remote_handler({:transfer, _dispatch, local_paths, _remote_dir}, _opts) do
    Application.put_env(:cybernetic, :dispatch_fake_transfer_paths, local_paths)

    for path <- local_paths do
      case Path.basename(path) do
        "snapshot" ->
          Application.put_env(:cybernetic, :dispatch_fake_snapshot_path, path)
          # The local staging copy is deleted after each run;
          # a cache hit verifies against the tree as
          # transferred, so capture its hash now.
          Application.put_env(:cybernetic, :dispatch_fake_snapshot_hash, tree_hash(path))

        "seccomp.json" ->
          Application.put_env(:cybernetic, :dispatch_fake_seccomp_path, path)

          Application.put_env(
            :cybernetic,
            :dispatch_fake_seccomp_sha,
            :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)
          )

        _other ->
          :ok
      end
    end

    {:ok, %{exit_status: 0, output: ""}}
  end

  # Credo waiver: Fake remote handler routes by argv shape to each dispatch script reply; branches enumerate
  # the fake transport surface.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp remote_handler({:remote, _dispatch, argv}, opts) do
    cond do
      String.contains?(Enum.at(argv, 3, ""), "vaos_snapshot_cache") ->
        cache_reply(argv)

      Enum.take(argv, 3) == ["/usr/bin/podman", "image", "inspect"] ->
        image_inspect_reply(argv, opts)

      String.contains?(Enum.at(argv, 3, ""), "mkdtemp") ->
        {:ok,
         %{
           exit_status: 0,
           output:
             :json.encode(%{"ok" => true, "wrapper" => @wrapper, "dev" => 42, "ino" => 4242})
             |> IO.iodata_to_binary()
         }}

      String.contains?(Enum.at(argv, 3, ""), "seccomp_sha256") ->
        verify_reply(opts)

      String.contains?(Enum.at(argv, 3, ""), "os.unlink") ->
        {:ok, %{exit_status: 0, output: ~s({"ok":true})}}

      "create" in argv ->
        Application.put_env(:cybernetic, :dispatch_fake_create_argv, argv)
        Application.delete_env(:cybernetic, :dispatch_fake_started)
        {:ok, %{exit_status: 0, output: "container-id\n"}}

      "inspect" in argv ->
        inspect_reply(opts)

      "start" in argv ->
        Application.put_env(:cybernetic, :dispatch_fake_started, true)
        Keyword.get(opts, :start_result, {:ok, %{exit_status: 0, output: "ok\n"}})

      true ->
        {:ok, %{exit_status: 0, output: ""}}
    end
  end

  # Fake remote snapshot cache: presence keyed by hash, in
  # Application env. Acquire/publish/release/evict mirror
  # the real script's reply shapes; the script itself is
  # exercised directly in the script tests below.
  defp cache_reply(argv) do
    mode = Enum.at(argv, 4)
    hash = Enum.at(argv, 5)
    state = Application.get_env(:cybernetic, :dispatch_fake_cache, %{})

    reply =
      case mode do
        "acquire" ->
          if Map.has_key?(state, hash) do
            %{
              "ok" => true,
              "status" => "hit",
              "dev" => 42,
              "ino" => 4243,
              "evicted" => 0,
              "cache_entries" => map_size(state),
              "cache_bytes" => 123
            }
          else
            %{
              "ok" => true,
              "status" => "miss",
              "tmp" => @remote_base <> "/vaos-cache/.tmp-AbC_123",
              "dev" => 42,
              "ino" => 4244,
              "evicted" => 0,
              "cache_entries" => map_size(state),
              "cache_bytes" => 123
            }
          end

        "publish" ->
          Application.put_env(:cybernetic, :dispatch_fake_cache, Map.put(state, hash, true))

          %{
            "ok" => true,
            "status" => "stored",
            "dev" => 42,
            "ino" => 4244,
            "evicted" => 0,
            "cache_entries" => map_size(state) + 1,
            "cache_bytes" => 123
          }

        "release" ->
          %{"ok" => true, "status" => "released", "entry_present" => Map.has_key?(state, hash)}

        "evict" ->
          Application.put_env(:cybernetic, :dispatch_fake_cache, Map.delete(state, hash))
          %{"ok" => true, "status" => "evicted"}

        "remove_tmp" ->
          %{"ok" => true, "status" => "removed"}

        "touch" ->
          %{"ok" => true, "status" => "touched"}
      end

    {:ok, %{exit_status: 0, output: reply |> :json.encode() |> IO.iodata_to_binary()}}
  end

  # The fake remote verifier computes the tree hash from the
  # transferred local staging copy in the snapshot helper's
  # format, so the adapter's comparison runs against a real
  # hash (or a deliberately wrong one with :hash_mismatch).
  defp verify_reply(opts) do
    {hash, entries, bytes} =
      Application.fetch_env!(:cybernetic, :dispatch_fake_snapshot_hash)

    hash =
      cond do
        Keyword.get(opts, :hash_mismatch) ->
          String.duplicate("0", 64)

        Keyword.get(opts, :hash_mismatch_once) == true and
            not Application.get_env(:cybernetic, :dispatch_fake_mismatch_used, false) ->
          Application.put_env(:cybernetic, :dispatch_fake_mismatch_used, true)
          String.duplicate("0", 64)

        true ->
          hash
      end

    seccomp_sha = Application.fetch_env!(:cybernetic, :dispatch_fake_seccomp_sha)

    {:ok,
     %{
       exit_status: 0,
       output:
         :json.encode(%{
           "ok" => true,
           "hash" => hash,
           "seccomp_sha256" => seccomp_sha,
           "entries" => entries,
           "bytes" => bytes
         })
         |> IO.iodata_to_binary()
     }}
  end

  defp tree_hash(root) do
    root_mode = Bitwise.band(File.stat!(root).mode, 0o777)

    {entries, count, bytes} =
      walk(root, "", {[{".", "dir:#{Integer.to_string(root_mode, 8)}", ""}], 0, 0})

    digest =
      entries
      |> Enum.sort()
      |> Enum.reduce(:crypto.hash_init(:sha256), fn {rel, kind_mode, file_hash}, acc ->
        :crypto.hash_update(acc, rel <> <<0>> <> kind_mode <> <<0>> <> file_hash <> "\n")
      end)
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {digest, count, bytes}
  end

  defp walk(dir, prefix, acc) do
    dir
    |> File.ls!()
    |> Enum.sort()
    |> Enum.reduce(acc, fn name, {entries, count, bytes} ->
      path = Path.join(dir, name)
      rel = if prefix == "", do: name, else: prefix <> "/" <> name
      stat = File.lstat!(path)
      mode = Bitwise.band(stat.mode, 0o777)

      cond do
        stat.type == :directory ->
          walk(
            path,
            rel,
            {[{rel, "dir:#{Integer.to_string(mode, 8)}", ""} | entries], count + 1, bytes}
          )

        stat.type == :regular ->
          content = File.read!(path)

          hash = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

          {[{rel, "file:#{Integer.to_string(mode, 8)}", hash} | entries], count + 1,
           bytes + byte_size(content)}

        true ->
          {entries, count + 1, bytes}
      end
    end)
  end

  # The dispatch host's image inspect. Inspecting the pinned
  # reference is the remote-anchor binding (Decision 31): a
  # conforming host carries the original build, so the
  # reference resolves with the pinned digest itself.
  # Inspecting the config Id (the binding's second step)
  # returns the same record. The :anchor_* options model a
  # host whose copy is missing or is a save/load copy whose
  # manifest digest shifted (the @remote_image digest).
  defp image_inspect_reply(argv, opts) do
    case Enum.at(argv, 3) do
      @pinned ->
        cond do
          Keyword.get(opts, :anchor_image_missing) ->
            {:ok, %{exit_status: 1, output: "Error: image not known"}}

          Keyword.get(opts, :anchor_digest_mismatch) ->
            {:ok,
             %{
               exit_status: 0,
               output:
                 :json.encode([
                   %{
                     "Id" => @image_id,
                     "Digest" => digest_part(@remote_image),
                     "RepoTags" => ["localhost/vaos-check:1"],
                     "RepoDigests" => [@remote_image]
                   }
                 ])
                 |> IO.iodata_to_binary()
             }}

          true ->
            {:ok, %{exit_status: 0, output: pinned_inspect_json()}}
        end

      @image_id ->
        if Keyword.get(opts, :remote_image_missing) do
          {:ok, %{exit_status: 1, output: "Error: image not known"}}
        else
          {:ok, %{exit_status: 0, output: pinned_inspect_json()}}
        end

      _other ->
        {:ok, %{exit_status: 1, output: "Error: image not known"}}
    end
  end

  defp pinned_inspect_json do
    :json.encode([
      %{
        "Id" => @image_id,
        "Digest" => "sha256:" <> String.duplicate("a", 64),
        "RepoTags" => ["localhost/vaos-check:1"],
        "RepoDigests" => [@pinned]
      }
    ])
    |> IO.iodata_to_binary()
  end

  defp digest_part(ref), do: ref |> String.split("@", parts: 2) |> List.last()

  defp inspect_reply(opts) do
    if Keyword.get(opts, :inspect_fails_after_start) == true and
         Application.get_env(:cybernetic, :dispatch_fake_started) == true do
      {:ok, %{exit_status: 255, output: "ssh: connect failed"}}
    else
      inspect_reply_ok(opts)
    end
  end

  defp inspect_reply_ok(opts) do
    create = Application.fetch_env!(:cybernetic, :dispatch_fake_create_argv)
    [inspect] = valid_inspect(create)

    inspect =
      if Application.get_env(:cybernetic, :dispatch_fake_started) do
        start_result = Keyword.get(opts, :start_result, {:ok, %{exit_status: 0, output: "ok\n"}})

        exit_code =
          case start_result do
            {:ok, %{exit_status: status}} -> status
            _ -> 0
          end

        Map.put(inspect, "State", %{
          "Status" => "exited",
          "Running" => false,
          "ExitCode" => exit_code,
          "Error" => "",
          "StartedAt" => "2026-12-13T17:49:33.000000000Z",
          "FinishedAt" => "2026-12-13T17:49:34.000000000Z"
        })
      else
        inspect
      end

    {:ok, %{exit_status: 0, output: [inspect] |> :json.encode() |> IO.iodata_to_binary()}}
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
        "Image" => @image_id,
        "ImageDigest" => "sha256:" <> String.duplicate("a", 64),
        "BoundingCaps" => :null,
        "EffectiveCaps" => :null,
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
          "Image" => @pinned,
          "Entrypoint" => "/usr/local/bin/mix",
          "Cmd" => ["test"],
          "Volumes" => :null,
          "Timeout" => 70,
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

  defp set_remote_opts(opts) do
    Application.put_env(:cybernetic, :dispatch_fake_handler, fn call ->
      remote_handler(call, opts)
    end)
  end

  defp remote_calls(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
  defp local_calls(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()

  # --- happy path ------------------------------------------------------

  test "dispatch happy path: receipt binds pinned/remote image and dispatch cleanup", ctx do
    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert receipt.host_proof == :owner_beta_fence_proven_z690_podman_4_9_3_dispatch

    assert receipt.cleanup == %{
             container: :removed,
             staging: :removed,
             dispatch_staging: :removed
           }

    assert receipt.image_digest == "sha256:" <> String.duplicate("a", 64)
    assert receipt.limits_verified.image == @pinned

    assert receipt.dispatch == %{
             host: "z690",
             pinned_image: @pinned,
             remote_image: @pinned,
             image_id: @image_id,
             image_binding: :remote_anchor
           }

    # Local podman saw nothing: in dispatch mode the image
    # binds on the remote host (remote anchor, Decision 31)
    # and every container operation goes remote.
    assert local_calls(ctx.local_agent) == []

    create =
      ctx.agent
      |> remote_calls()
      |> Enum.find_value(fn
        {:remote, argv} -> if "create" in argv, do: argv
        _ -> nil
      end)

    assert @pinned in create
    assert "--timeout=70" in create
    assert "--network=none" in create
    assert "--cap-drop=ALL" in create
    assert "--userns=auto" in create
    assert "--user=10000:10000" in create
    assert "--volume=#{@wrapper}/snapshot:/workspace:ro,rprivate" in create
    assert "--security-opt=seccomp=#{@wrapper}/seccomp.json" in create
  end

  test "dispatch check failure is check_failed (ran), cleanup complete, no host_proof", ctx do
    set_remote_opts(start_result: {:ok, %{exit_status: 3, output: "fail\n"}})

    assert {:error, {:check_failed, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 3
    assert details.check_name == :mix_test

    assert details.cleanup == %{
             container: :removed,
             staging: :removed,
             dispatch_staging: :removed
           }

    refute Map.has_key?(details, :host_proof)
  end

  test "remote image missing refuses before create, nothing staged remotely", ctx do
    set_remote_opts(remote_image_missing: true)

    assert {:error, {:dispatch_image_missing, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.cleanup == %{
             container: :not_present,
             staging: :removed,
             dispatch_staging: :not_present
           }

    refute Enum.any?(remote_calls(ctx.agent), fn
             {:remote, argv} -> "create" in argv
             _ -> false
           end)
  end

  test "remote anchor binds with an empty local store (the workflow container's shape)", ctx do
    # Every local podman call fails, exactly as in a control
    # plane whose store holds nothing: the binding must not
    # consult the local store at all.
    Application.put_env(:cybernetic, :dispatch_fake_local_handler, fn _argv ->
      {:ok, %{exit_status: 125, output: "Error: image not known"}}
    end)

    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)
    assert receipt.dispatch.image_binding == :remote_anchor
    assert receipt.dispatch.image_id == @image_id
    assert local_calls(ctx.local_agent) == []

    # The first remote call is the anchor inspect of the
    # pinned reference itself.
    assert [{:remote, ["/usr/bin/podman", "image", "inspect", @pinned]} | _] =
             remote_calls(ctx.agent)
  end

  test "anchor digest mismatch on the dispatch host refuses before create", ctx do
    # The host's copy is a save/load copy: its manifest
    # digest shifted off the pin, so the anchor refuses.
    set_remote_opts(anchor_digest_mismatch: true)

    assert {:error, {:dispatch_image_unverified, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.cleanup == %{
             container: :not_present,
             staging: :removed,
             dispatch_staging: :not_present
           }

    refute Enum.any?(remote_calls(ctx.agent), fn
             {:remote, argv} -> "create" in argv
             _ -> false
           end)
  end

  test "anchor image missing on the dispatch host refuses before create", ctx do
    set_remote_opts(anchor_image_missing: true)

    assert {:error, {:dispatch_image_missing, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.cleanup == %{
             container: :not_present,
             staging: :removed,
             dispatch_staging: :not_present
           }

    refute Enum.any?(remote_calls(ctx.agent), fn
             {:remote, argv} -> "create" in argv
             _ -> false
           end)
  end

  test "remote tree hash mismatch refuses before create and removes wrapper", ctx do
    set_remote_opts(hash_mismatch: true)

    assert {:error, {:dispatch_staging_mismatch, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.cleanup.container == :not_present
    assert details.cleanup.dispatch_staging == :removed
    assert details.cleanup.staging == :removed

    refute Enum.any?(remote_calls(ctx.agent), fn
             {:remote, argv} -> "create" in argv
             _ -> false
           end)
  end

  # --- config refusals ---------------------------------------------------

  test "malformed dispatch config refuses fail-closed, never local fallback", ctx do
    good = Keyword.fetch!(ctx.opts, :dispatch)

    bad_configs = [
      Map.put(good, :bogus, true),
      Map.put(good, :host, "-oProxyCommand=evil"),
      Map.put(good, :host, "z690; rm -rf /"),
      Map.delete(good, :remote_operator_uid),
      Map.put(good, :remote_base, "relative/base"),
      Map.put(good, :remote_base, "/home/muse_agent/../etc"),
      Map.put(good, :remote_base, "/"),
      Map.put(good, :known_hosts, "relative/known_hosts"),
      Map.put(good, :known_hosts, "/home/hatch/my known_hosts"),
      Map.put(good, :known_hosts, "/home/hatch/%h_known_hosts"),
      Map.put(good, :ssh_config, "/home/hatch/.ssh/my config"),
      Map.put(good, :connect_timeout_ms, 10),
      "z690",
      false
    ]

    for bad <- bad_configs do
      opts = Keyword.put(ctx.opts, :dispatch, bad)

      assert {:error, :invalid_dispatch_config} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts),
             "expected refusal for #{inspect(bad)}"
    end

    assert local_calls(ctx.local_agent) == []
    assert remote_calls(ctx.agent) == []
  end

  test "dispatch off by default validates as nil" do
    assert {:ok, nil} = Dispatch.validate_config(nil)
  end

  # --- transport construction --------------------------------------------

  test "shell quoting neutralizes remote-shell metacharacters" do
    assert Dispatch.shell_quote("plain") == "'plain'"
    assert Dispatch.shell_quote("a b") == "'a b'"
    assert Dispatch.shell_quote("a'b") == "'a'\\''b'"
    assert Dispatch.shell_quote("$(rm -rf /)") == "'$(rm -rf /)'"
    assert Dispatch.shell_quote("`id`") == "'`id`'"
    assert Dispatch.shell_quote("a\nb") == "'a\nb'"

    assert Dispatch.remote_command(["/usr/bin/podman", "create", "--name=x y"]) ==
             "'/usr/bin/podman' 'create' '--name=x y'"
  end

  test "ssh argv forces strict pinned host keys and no forwarding/env sending", ctx do
    dispatch = Keyword.fetch!(ctx.opts, :dispatch)
    {:ok, validated} = Dispatch.validate_config(dispatch)
    argv = Dispatch.ssh_argv(validated, ["/usr/bin/podman", "inspect", "vaos-sbx-x"])

    assert hd(argv) == "/usr/bin/ssh"
    assert "StrictHostKeyChecking=yes" in argv
    assert Enum.any?(argv, &String.starts_with?(&1, "UserKnownHostsFile="))
    assert "GlobalKnownHostsFile=/dev/null" in argv
    assert "ForwardAgent=no" in argv
    assert "ClearAllForwardings=yes" in argv
    assert "SendEnv=-*" in argv
    assert "ControlMaster=no" in argv
    assert "ControlPath=none" in argv
    assert "KnownHostsCommand=none" in argv
    assert "UpdateHostKeys=no" in argv
    assert "LogLevel=QUIET" in argv
    assert "BatchMode=yes" in argv
    assert "-q" in argv
    assert "-T" in argv
    assert List.last(argv) == "'/usr/bin/podman' 'inspect' 'vaos-sbx-x'"
    assert Enum.at(argv, -2) == "z690"
  end

  test "scp argv preserves modes recursively into the wrapper", ctx do
    dispatch = Keyword.fetch!(ctx.opts, :dispatch)
    {:ok, validated} = Dispatch.validate_config(dispatch)
    argv = Dispatch.scp_argv(validated, ["/local/snapshot", "/local/seccomp.json"], @wrapper)

    assert hd(argv) == "/usr/bin/scp"
    assert "-r" in argv
    assert "-p" in argv
    assert List.last(argv) == "z690:#{@wrapper}/"
    # The ctx dispatch leaves :ssh_path at its default, so no
    # -S is emitted: the argv is byte-identical to the
    # pre-Decision-34 form (scp's compiled-in default already
    # names /usr/bin/ssh as its transport program).
    refute "-S" in argv
    assert Enum.take(argv, 4) == ["/usr/bin/scp", "-r", "-p", "-q"]
  end

  test "scp argv names a configured ssh_path via -S", ctx do
    dispatch =
      ctx.opts
      |> Keyword.fetch!(:dispatch)
      |> Map.put(:ssh_path, "/opt/sshbin/ssh")

    {:ok, validated} = Dispatch.validate_config(dispatch)
    argv = Dispatch.scp_argv(validated, ["/local/snapshot"], @wrapper)

    assert Enum.take(argv, 5) == ["/usr/bin/scp", "-S", "/opt/sshbin/ssh", "-r", "-p"]
    assert List.last(argv) == "z690:#{@wrapper}/"

    # The -S pair is the only delta: removing it reproduces
    # the default-ssh_path argv exactly.
    {:ok, default} = Dispatch.validate_config(Keyword.fetch!(ctx.opts, :dispatch))
    default_argv = Dispatch.scp_argv(default, ["/local/snapshot"], @wrapper)
    assert argv == List.insert_at(List.insert_at(default_argv, 1, "-S"), 2, "/opt/sshbin/ssh")
  end

  test "ssh failure exit 255 with inspect unavailable is unverified, never ran", ctx do
    set_remote_opts(
      start_result: {:ok, %{exit_status: 255, output: "ssh: connection closed"}},
      inspect_fails_after_start: true
    )

    assert {:error, {:container_run_unverified, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, ctx.opts)

    assert details.exit_status == 255
    refute Map.has_key?(details, :host_proof)
  end

  test "redact_output removes exact proxy values from transport output" do
    System.put_env("https_proxy", "http://user:secret@proxy.invalid:3128")
    on_exit(fn -> System.delete_env("https_proxy") end)

    output = "failed via http://user:secret@proxy.invalid:3128 end"
    assert Dispatch.redact_output(output) == "failed via [redacted-proxy] end"
  end

  test "client env passes proxy vars to the local client only, unsets secrets" do
    System.put_env("VAOS_DISPATCH_TEST_SECRET", "should-not-pass")
    System.put_env("https_proxy", "http://proxy.invalid:3128")

    on_exit(fn ->
      System.delete_env("VAOS_DISPATCH_TEST_SECRET")
      System.delete_env("https_proxy")
    end)

    env = Dispatch.client_env()
    assert {"https_proxy", "http://proxy.invalid:3128"} in env
    assert {"VAOS_DISPATCH_TEST_SECRET", false} in env
    assert {"LANG", "C"} in env
    assert {"LANGUAGE", false} in env
  end

  # --- snapshot cache (fake transport) --------------------------------

  defp cache_opts(ctx, overrides \\ %{}) do
    dispatch =
      ctx.opts
      |> Keyword.fetch!(:dispatch)
      |> Map.merge(%{
        snapshot_cache: true,
        snapshot_cache_max_entries: 4,
        snapshot_cache_max_bytes: 1_000_000,
        snapshot_cache_ttl_seconds: 3600
      })
      |> Map.merge(overrides)

    Keyword.put(ctx.opts, :dispatch, dispatch)
  end

  defp snapshot_transfers(agent) do
    agent
    |> remote_calls()
    |> Enum.count(fn
      {:transfer, local_paths, _dir} ->
        Enum.any?(local_paths, &(Path.basename(&1) == "snapshot"))

      _other ->
        false
    end)
  end

  defp create_argvs(agent) do
    agent
    |> remote_calls()
    |> Enum.filter(fn
      {:remote, argv} -> "create" in argv
      _other -> false
    end)
  end

  test "cache miss stores, hit reuses: snapshot transferred once per unique hash", ctx do
    opts = cache_opts(ctx)

    assert {:ok, receipt1} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert receipt1.dispatch.cache.status == :miss_stored
    assert receipt1.dispatch.cache.snapshot_hash == receipt1.snapshot_hash
    assert receipt1.cleanup.dispatch_staging == :removed
    assert receipt1.cleanup.dispatch_cache == :retained
    assert snapshot_transfers(ctx.agent) == 1

    cache_volume =
      "--volume=#{@remote_base}/vaos-cache/#{receipt1.snapshot_hash}/snapshot:/workspace:ro,rprivate"

    assert [{:remote, create1}] = create_argvs(ctx.agent)
    assert cache_volume in create1
    assert "--network=none" in create1
    assert "--security-opt=seccomp=#{@wrapper}/seccomp.json" in create1

    # The verify argv binds parent entry identity + snapshot
    # path (the anti-poisoning property): stored entry
    # 42/4244 on the miss, hit entry 42/4243 on the hit.
    verify_argvs =
      ctx.agent
      |> remote_calls()
      |> Enum.filter(fn
        {:remote, argv} -> String.contains?(Enum.at(argv, 3, ""), "seccomp_sha256")
        _other -> false
      end)
      |> Enum.map(fn {:remote, argv} -> argv end)

    entry = "#{@remote_base}/vaos-cache/#{receipt1.snapshot_hash}"

    assert Enum.any?(verify_argvs, fn argv ->
             Enum.at(argv, 7) == entry and Enum.at(argv, 8) == "42" and
               Enum.at(argv, 9) == "4244" and Enum.at(argv, 10) == entry <> "/snapshot"
           end)

    assert {:ok, receipt2} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert receipt2.dispatch.cache.status == :hit

    verify_argvs2 =
      ctx.agent
      |> remote_calls()
      |> Enum.filter(fn
        {:remote, argv} -> String.contains?(Enum.at(argv, 3, ""), "seccomp_sha256")
        _other -> false
      end)
      |> Enum.map(fn {:remote, argv} -> argv end)

    assert Enum.any?(verify_argvs2, fn argv ->
             Enum.at(argv, 7) == entry and Enum.at(argv, 9) == "4243" and
               Enum.at(argv, 10) == entry <> "/snapshot"
           end)

    assert receipt2.cleanup.dispatch_cache == :retained
    assert receipt2.snapshot_hash == receipt1.snapshot_hash
    # Still exactly one snapshot transfer across both checks.
    assert snapshot_transfers(ctx.agent) == 1
  end

  test "corrupt cache hit evicts and self-heals as a miss within the check", ctx do
    opts = cache_opts(ctx)
    assert {:ok, _receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    creates_before = length(create_argvs(ctx.agent))

    # First verify of the next check sees a corrupt tree:
    # it must never reach create; the entry is evicted and
    # the check re-transfers and verifies fresh.
    set_remote_opts(hash_mismatch_once: true)
    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert receipt.dispatch.cache.status == :miss_stored_after_corrupt_eviction
    assert receipt.cleanup.dispatch_cache == :retained
    assert length(create_argvs(ctx.agent)) == creates_before + 1
    assert snapshot_transfers(ctx.agent) == 2
  end

  test "persistently corrupt cache refuses after one retry, nothing starts", ctx do
    opts = cache_opts(ctx)
    assert {:ok, _receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    creates_before = length(create_argvs(ctx.agent))

    set_remote_opts(hash_mismatch: true)

    assert {:error, {:dispatch_staging_mismatch, details}} =
             Podman.run_check(:mix_test, ctx.snap, @limits, opts)

    assert length(create_argvs(ctx.agent)) == creates_before
    refute Map.has_key?(details, :host_proof)
  end

  test "oversize snapshot bypasses the cache deterministically via the wrapper", ctx do
    opts = cache_opts(ctx, %{snapshot_cache_max_bytes: 1})

    assert {:ok, receipt} = Podman.run_check(:mix_test, ctx.snap, @limits, opts)
    assert receipt.dispatch.cache.status == :bypass_too_large
    assert receipt.cleanup.dispatch_cache == :bypassed
    assert snapshot_transfers(ctx.agent) == 1

    assert [{:remote, create}] = create_argvs(ctx.agent)
    assert "--volume=#{@wrapper}/snapshot:/workspace:ro,rprivate" in create
  end

  test "malformed cache config refuses fail-closed", ctx do
    for overrides <- [
          %{snapshot_cache: "yes"},
          %{snapshot_cache_max_entries: 0},
          %{snapshot_cache_max_entries: 65},
          %{snapshot_cache_max_bytes: 0},
          %{snapshot_cache_ttl_seconds: 10},
          %{snapshot_cache_ttl_seconds: 999_999_999}
        ] do
      opts = cache_opts(ctx, overrides)

      assert {:error, :invalid_dispatch_config} =
               Podman.run_check(:mix_test, ctx.snap, @limits, opts),
             "expected refusal for #{inspect(overrides)}"
    end

    assert remote_calls(ctx.agent) == []
  end

  # --- snapshot cache script (real python, local dirs) -----------------

  defp write_script!(root, name, content) do
    path = Path.join(root, name)
    File.write!(path, content)
    path
  end

  defp run_cache_script!(script, args) do
    {output, 0} = System.cmd("python3", ["-I", script] ++ args)
    :json.decode(output)
  end

  defp cache_script_setup(ctx) do
    # Under home, not System.tmp_dir: the script refuses a
    # populate without 1 GiB free headroom, which a small
    # tmpfs cannot offer.
    base =
      Path.join(
        System.user_home!(),
        ".vaos-cache-script-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir!(base)
    File.chmod!(base, 0o700)
    on_exit(fn -> File.rm_rf(base) end)
    script = write_script!(ctx.root, "cache_script.py", Dispatch.cache_script_for_test())
    {base, script}
  end

  defp populate_entry!(script, base, hash, token, content) do
    reply =
      run_cache_script!(script, [
        "acquire",
        base,
        hash,
        token,
        Integer.to_string(byte_size(content)),
        "100",
        "86400",
        "4",
        "1000000"
      ])

    assert reply["status"] == "miss"
    File.mkdir!(Path.join(reply["tmp"], "snapshot"))
    File.write!(Path.join([reply["tmp"], "snapshot", "file.txt"]), content)

    published =
      run_cache_script!(script, [
        "publish",
        base,
        hash,
        token,
        reply["tmp"],
        Integer.to_string(reply["dev"]),
        Integer.to_string(reply["ino"]),
        Integer.to_string(byte_size(content)),
        "100",
        "86400",
        "4",
        "1000000"
      ])

    assert published["status"] == "stored"
    # Real cleanup releases the lease after the check.
    run_cache_script!(script, ["release", base, hash, token])
    published
  end

  test "cache script: miss/publish/hit/release round trip", ctx do
    {base, script} = cache_script_setup(ctx)
    hash = String.duplicate("a", 64)
    token1 = String.duplicate("1", 32)
    token2 = String.duplicate("2", 32)

    populate_entry!(script, base, hash, token1, "hello cache\n")

    assert File.read!(Path.join([base, "vaos-cache", hash, "snapshot", "file.txt"])) ==
             "hello cache\n"

    hit =
      run_cache_script!(script, [
        "acquire",
        base,
        hash,
        token2,
        "12",
        "100",
        "86400",
        "4",
        "1000000"
      ])

    assert hit["status"] == "hit"
    assert hit["cache_entries"] == 1
    assert hit["cache_bytes"] == 12

    released = run_cache_script!(script, ["release", base, hash, token2])
    assert released["entry_present"] == true
    assert File.dir?(Path.join([base, "vaos-cache", hash]))
  end

  test "cache script: TTL expiry and LRU bound evict, leased entries are skipped", ctx do
    {base, script} = cache_script_setup(ctx)
    hash_a = String.duplicate("a", 64)
    hash_b = String.duplicate("b", 64)
    hash_c = String.duplicate("c", 64)
    hash_d = String.duplicate("d", 64)
    now = System.os_time(:second)

    populate_entry!(script, base, hash_a, String.duplicate("1", 32), "aaaa")
    populate_entry!(script, base, hash_b, String.duplicate("2", 32), "bbbb")
    # A is LRU-oldest, B newer; both inside TTL.
    File.touch!(Path.join([base, "vaos-cache", hash_a]), now - 1000)
    File.touch!(Path.join([base, "vaos-cache", hash_b]), now - 500)

    # Acquiring C with max 2 entries evicts LRU A only.
    reply =
      run_cache_script!(script, [
        "acquire",
        base,
        hash_c,
        String.duplicate("3", 32),
        "4",
        "100",
        "86400",
        "2",
        "1000000"
      ])

    assert reply["status"] == "miss"
    assert reply["evicted"] >= 1
    refute File.exists?(Path.join([base, "vaos-cache", hash_a]))
    assert File.dir?(Path.join([base, "vaos-cache", hash_b]))

    # Lease B, then acquire D with max 1: leased B survives.
    hit =
      run_cache_script!(script, [
        "acquire",
        base,
        hash_b,
        String.duplicate("4", 32),
        "4",
        "100",
        "86400",
        "4",
        "1000000"
      ])

    assert hit["status"] == "hit"

    run_cache_script!(script, [
      "acquire",
      base,
      hash_d,
      String.duplicate("5", 32),
      "4",
      "100",
      "86400",
      "1",
      "1000000"
    ])

    assert File.dir?(Path.join([base, "vaos-cache", hash_b]))

    # Release B and age it past TTL: next acquire of B is a
    # miss (expired entry evicted), never a stale hit.
    run_cache_script!(script, ["release", base, hash_b, String.duplicate("4", 32)])
    File.touch!(Path.join([base, "vaos-cache", hash_b]), now - 7200)

    reply =
      run_cache_script!(script, [
        "acquire",
        base,
        hash_b,
        String.duplicate("6", 32),
        "4",
        "100",
        "3600",
        "4",
        "1000000"
      ])

    assert reply["status"] == "miss"
    refute File.exists?(Path.join([base, "vaos-cache", hash_b]))
  end

  test "cache script: structurally corrupt entry is evicted and acquire falls through to miss",
       ctx do
    {base, script} = cache_script_setup(ctx)
    hash = String.duplicate("e", 64)
    populate_entry!(script, base, hash, String.duplicate("1", 32), "data")

    # Plant an extra file in the entry and a symlink in the tree.
    File.write!(Path.join([base, "vaos-cache", hash, "extra"]), "x")

    reply =
      run_cache_script!(script, [
        "acquire",
        base,
        hash,
        String.duplicate("2", 32),
        "4",
        "100",
        "86400",
        "4",
        "1000000"
      ])

    assert reply["status"] == "miss"
    assert reply["corrupt_evicted"] == true
    refute File.exists?(Path.join([base, "vaos-cache", hash]))
    assert File.dir?(reply["tmp"])
  end

  test "verify script: cache-layout tree hash binds content", ctx do
    wrapper = Path.join(ctx.root, "wrapper")
    entry = Path.join(ctx.root, "entry")
    snap = Path.join(entry, "snapshot")
    File.mkdir_p!(snap)
    File.mkdir!(wrapper)
    File.chmod!(wrapper, 0o700)
    File.chmod!(entry, 0o700)
    File.chmod!(snap, 0o755)
    File.write!(Path.join(snap, "file.txt"), "content\n")
    File.chmod!(Path.join(snap, "file.txt"), 0o644)
    seccomp = Path.join(wrapper, "seccomp.json")
    File.write!(seccomp, "{}")
    File.chmod!(seccomp, 0o600)

    script = write_script!(ctx.root, "verify_script.py", Dispatch.verify_script_for_test())
    wstat = File.stat!(wrapper)
    estat = File.stat!(entry)
    {expected_hash, _entries, _bytes} = tree_hash(snap)

    args = [
      wrapper,
      Integer.to_string(wstat.major_device),
      Integer.to_string(wstat.inode),
      entry,
      Integer.to_string(estat.major_device),
      Integer.to_string(estat.inode),
      snap,
      Integer.to_string(0o755),
      "100",
      "1000000"
    ]

    {output, 0} = System.cmd("python3", ["-I", script] ++ args)
    assert :json.decode(output)["hash"] == expected_hash

    File.write!(Path.join(snap, "file.txt"), "tampered\n")
    {output, 0} = System.cmd("python3", ["-I", script] ++ args)
    refute :json.decode(output)["hash"] == expected_hash

    # Mode policy is verified, not just hashed (Opus modes
    # review L4): a setuid file or a non-normalized mode
    # refuses instead of hashing as file:755 / file:640.
    File.chmod!(Path.join(snap, "file.txt"), 0o4755)
    {_output, status} = System.cmd("python3", ["-I", script] ++ args)
    assert status != 0
    File.chmod!(Path.join(snap, "file.txt"), 0o640)
    {_output, status} = System.cmd("python3", ["-I", script] ++ args)
    assert status != 0
    File.chmod!(Path.join(snap, "file.txt"), 0o644)
  end

  test "cache script: concurrent populate loses publish race to existed, evict respects other leases",
       ctx do
    {base, script} = cache_script_setup(ctx)
    hash = String.duplicate("f", 64)
    token1 = String.duplicate("1", 32)
    token2 = String.duplicate("2", 32)

    acquire = fn token ->
      run_cache_script!(script, [
        "acquire",
        base,
        hash,
        token,
        "4",
        "100",
        "86400",
        "4",
        "1000000"
      ])
    end

    miss1 = acquire.(token1)
    miss2 = acquire.(token2)
    assert miss1["status"] == "miss"
    assert miss2["status"] == "miss"

    for miss <- [miss1, miss2] do
      File.mkdir!(Path.join(miss["tmp"], "snapshot"))
      File.write!(Path.join([miss["tmp"], "snapshot", "file.txt"]), "data")
    end

    publish = fn miss, token ->
      run_cache_script!(script, [
        "publish",
        base,
        hash,
        token,
        miss["tmp"],
        Integer.to_string(miss["dev"]),
        Integer.to_string(miss["ino"]),
        "4",
        "100",
        "86400",
        "4",
        "1000000"
      ])
    end

    assert publish.(miss1, token1)["status"] == "stored"
    assert publish.(miss2, token2)["status"] == "existed"
    refute File.exists?(miss2["tmp"])

    # Both tokens lease the entry: evict by token1 is
    # retained while token2's lease stands.
    entry = Path.join([base, "vaos-cache", hash])
    estat = File.stat!(entry)

    evict =
      run_cache_script!(script, [
        "evict",
        base,
        hash,
        token1,
        Integer.to_string(estat.major_device),
        Integer.to_string(estat.inode),
        "100"
      ])

    assert evict["status"] == "retained"
    assert File.dir?(entry)

    run_cache_script!(script, ["release", base, hash, token2])

    evict =
      run_cache_script!(script, [
        "evict",
        base,
        hash,
        token1,
        Integer.to_string(estat.major_device),
        Integer.to_string(estat.inode),
        "100"
      ])

    assert evict["status"] == "evicted"
    refute File.exists?(entry)
  end

  test "tar argv archives basenames under the staged parent", ctx do
    dispatch = Keyword.fetch!(ctx.opts, :dispatch)
    {:ok, validated} = Dispatch.validate_config(dispatch)

    assert Dispatch.tar_argv(validated, "/stage/.vaos-transfer-x.tar", "/stage", [
             "snapshot",
             "seccomp.json"
           ]) ==
             [
               "/usr/bin/tar",
               "-cf",
               "/stage/.vaos-transfer-x.tar",
               "-C",
               "/stage",
               "--",
               "snapshot",
               "seccomp.json"
             ]
  end

  test "extract script: extracts modes, refuses link and traversal members", ctx do
    dest = Path.join(ctx.root, "extract-dest")
    File.mkdir!(dest)
    File.chmod!(dest, 0o700)
    script = write_script!(ctx.root, "extract_script.py", Dispatch.extract_script())

    make_tar = fn name, members ->
      archive = Path.join(dest, name)

      {_, 0} =
        System.cmd("python3", [
          "-c",
          """
          import io,json,sys,tarfile
          tf=tarfile.open(sys.argv[1],"w")
          for kind,arcname,data,mode in json.loads(sys.argv[2]):
              info=tarfile.TarInfo(arcname)
              info.mode=mode
              if kind=="dir":
                  info.type=tarfile.DIRTYPE
                  tf.addfile(info)
              elif kind=="symlink":
                  info.type=tarfile.SYMTYPE
                  info.linkname=data
                  tf.addfile(info)
              else:
                  raw=data.encode()
                  info.size=len(raw)
                  tf.addfile(info,io.BytesIO(raw))
          tf.close()
          """,
          archive,
          members
          |> Enum.map(&Tuple.to_list/1)
          |> :json.encode()
          |> IO.iodata_to_binary()
        ])

      archive
    end

    run_extract = fn archive ->
      System.cmd(
        "python3",
        ["-I", script, dest, Path.basename(archive), "100", "1000000"],
        stderr_to_stdout: true
      )
    end

    good =
      make_tar.(".vaos-transfer-good.tar", [
        {"dir", "snapshot", "", 0o755},
        {"file", "snapshot/file.txt", "hello\n", 0o644},
        {"file", "seccomp.json", "{}", 0o600}
      ])

    {output, 0} = run_extract.(good)
    assert :json.decode(output)["ok"] == true
    assert File.read!(Path.join(dest, "snapshot/file.txt")) == "hello\n"
    assert Bitwise.band(File.stat!(Path.join(dest, "snapshot/file.txt")).mode, 0o777) == 0o644
    assert Bitwise.band(File.stat!(Path.join(dest, "snapshot")).mode, 0o777) == 0o755
    assert Bitwise.band(File.stat!(Path.join(dest, "seccomp.json")).mode, 0o7777) == 0o600
    refute File.exists?(good)

    for {name, members} <- [
          {".vaos-transfer-link.tar",
           [{"dir", "snapshot", "", 0o755}, {"symlink", "snapshot/link", "/etc/passwd", 0o777}]},
          {".vaos-transfer-escape.tar", [{"file", "../escape.txt", "x", 0o644}]},
          {".vaos-transfer-abs.tar", [{"file", "/abs.txt", "x", 0o644}]},
          # Mode allowlist (Opus modes review L2): only the
          # normalized staged set extracts; seccomp.json is
          # the sole 0o600 exception and only at top level.
          {".vaos-transfer-wdir.tar", [{"dir", "wdir", "", 0o777}]},
          {".vaos-transfer-wfile.tar", [{"file", "wfile.txt", "x", 0o666}]},
          {".vaos-transfer-suid.tar", [{"file", "suid.sh", "x", 0o4755}]},
          {".vaos-transfer-seccomp644.tar", [{"file", "seccomp.json", "{}", 0o644}]},
          {".vaos-transfer-nested600.tar",
           [{"dir", "nested", "", 0o755}, {"file", "nested/secret", "x", 0o600}]}
        ] do
      archive = make_tar.(name, members)
      {_output, status} = run_extract.(archive)
      assert status != 0, "expected refusal for #{name}"
      File.rm(archive)
    end

    refute File.exists?(Path.join(ctx.root, "escape.txt"))
  end
end
