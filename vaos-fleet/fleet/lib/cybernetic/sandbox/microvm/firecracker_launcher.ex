defmodule Cybernetic.Sandbox.MicroVM.FirecrackerLauncher do
  @moduledoc """
  Default self-host launcher: stages verified copies of the VMM
  binary, kernel, rootfs and snapshot into a disposable 0700 dir,
  starts the staged Firecracker copy with a generated config (no
  network interface, drives read-only), and enforces the run's
  end-to-end deadline with an explicit SIGKILL.

  ## Process structure and cleanup

  `launch/1` does no work in the caller. It starts a **supervisor**
  process that is not linked to the caller and monitors it; the
  supervisor starts an **executor** that stages files and owns the
  VMM port. The executor tells the supervisor the run dir before
  creating it and the VMM's OS pid as soon as it is spawned.

    * Caller dies (brutal kill, call timeout, supervisor shutdown):
      the supervisor stops the executor, SIGKILLs the VMM, removes
      the run dir.
    * Executor is stuck past the deadline (for example a read on a
      stalled mount): the supervisor kills it, SIGKILLs any VMM,
      removes the run dir and answers the caller with `:timeout`.
    * Executor crashes: same cleanup, `:sandbox_unavailable`.

  The run dir is removed in exactly one place (the supervisor) and
  the outcome is measured (`disposable_dir_removed` is whether the
  dir is gone afterwards), never assumed.

  Not covered: if the BEAM itself dies, nothing outside it reaps the
  VMM or the run dir. The VMM is identified by OS pid for the kill;
  pid reuse between VMM exit and the kill is not excluded. There is
  no jailer (see `Cybernetic.Sandbox.MicroVM` moduledoc).

  ## Deadline

  `run.deadline_mono_ms` is an absolute monotonic deadline set by the
  adapter at entry. Staging checks it before every chunk and aborts;
  guest execution is bounded by it. After the deadline, confirming
  the kill may take up to `kill_grace_ms/0`; the supervisor's
  backstop fires one grace plus a small margin after the deadline and
  may spend one more grace on its own kill. Every error and receipt
  that reaches cleanup records `kill_grace_ms` and
  `deadline_overrun_ms`.

  ## Guest result

  Guest contract in `guest/guest-init.sh`. The serial stream must
  contain the `FLEET_RESULT ` marker **exactly once**, at the start
  of a line. Zero markers, more than one marker anywhere in the
  stream, or a malformed line all fail closed — VMM exit status alone
  is never a check result. See `parse_result/1`.

  Started via `Port.spawn_executable` (argv only, cleared env).
  """

  require Logger

  @max_serial_bytes 8 * 1024 * 1024
  @chunk_bytes 1024 * 1024
  @kill_grace_ms 2_000
  @supervisor_margin_ms 500
  @guest_output_cap 2 * 1024 * 1024
  @max_boot_args_bytes 1_536
  @hex64_re ~r/\A[0-9a-f]{64}\z/

  @doc "Upper bound on the time spent confirming one SIGKILL."
  def kill_grace_ms, do: @kill_grace_ms

  @spec launch(map()) ::
          {:ok, map()} | {:error, atom(), map()} | {:error, atom()}
  def launch(%{deadline_mono_ms: deadline} = run) when is_integer(deadline) do
    caller = self()
    # Reply alias (N7): unaliasing on backstop makes OTP drop any
    # late supervisor reply instead of landing it in the caller's
    # mailbox (where a GenServer would log customer output).
    ref = Process.alias()
    # spawn_monitor: monitored by us, NOT linked, so killing the
    # caller cannot take the cleanup path down with it.
    {sup, mon} = spawn_monitor(fn -> supervise(caller, ref, run) end)

    # The supervisor answers by deadline + margin + two graces at the
    # latest; this is a last-resort bound if it cannot.
    backstop = max(deadline - now(), 0) + 2 * @kill_grace_ms + 3 * @supervisor_margin_ms

    receive do
      {^ref, result} ->
        Process.unalias(ref)
        Process.demonitor(mon, [:flush])
        result

      {:DOWN, ^mon, :process, ^sup, _reason} ->
        Process.unalias(ref)
        Logger.error("microvm launch supervisor died; cleanup NOT confirmed")
        {:error, :sandbox_unavailable, %{cleanup_confirmed: false}}
    after
      backstop ->
        Process.unalias(ref)
        Process.demonitor(mon, [:flush])
        Logger.error("microvm launch supervisor unresponsive; cleanup NOT confirmed")

        {:error, :timeout,
         %{cleanup_confirmed: false, deadline_overrun_ms: max(now() - deadline, 0)}}
    end
  end

  def launch(_), do: {:error, :sandbox_unavailable}

  defp now, do: System.monotonic_time(:millisecond)

  # ------------------------------------------------------------------
  # Supervisor: owns cleanup, survives the caller
  # ------------------------------------------------------------------

  defp supervise(caller, ref, run) do
    caller_mon = Process.monitor(caller)
    sup = self()

    {exec, exec_mon} =
      spawn_monitor(fn -> send(sup, {:exec_result, self(), execute(run, sup)}) end)

    state = %{
      run: run,
      exec: exec,
      exec_mon: exec_mon,
      caller_mon: caller_mon,
      dir: nil,
      vmm_pid: nil,
      hard_deadline: run.deadline_mono_ms + @kill_grace_ms + @supervisor_margin_ms
    }

    case supervise_loop(state) do
      {:reply, result} ->
        # Send to the alias, not the caller pid: if the caller hit
        # the backstop and unaliased, OTP drops this (N7).
        send(ref, {ref, result})

      :caller_gone ->
        :ok
    end
  end

  defp supervise_loop(state) do
    %{exec: exec, exec_mon: exec_mon, caller_mon: caller_mon} = state

    receive do
      {:run_dir, ^exec, dir} ->
        supervise_loop(%{state | dir: dir})

      {:vmm_started, ^exec, os_pid} ->
        supervise_loop(%{state | vmm_pid: os_pid})

      {:vmm_gone, ^exec} ->
        supervise_loop(%{state | vmm_pid: nil})

      {:exec_result, ^exec, result} ->
        Process.demonitor(exec_mon, [:flush])
        {:reply, finish(result, state)}

      {:DOWN, ^exec_mon, :process, ^exec, _reason} ->
        # Executor died without a result. Its port closed with it,
        # which does not by itself kill the VMM.
        killed = kill_known_vmm(state)
        {:reply, {:error, :sandbox_unavailable, cleanup(state, %{vmm_killed: killed})}}

      {:DOWN, ^caller_mon, :process, _pid, _reason} ->
        state = stop_executor(state, :graceful)
        # nil here means the executor had already stopped its VMM
        # (or none was started) when asked to abort.
        killed = kill_known_vmm(state)
        details = cleanup(state, %{})

        Logger.warning(
          "microvm caller died mid-run; cleaned up: " <>
            "vmm_outstanding=#{state.vmm_pid != nil} supervisor_kill=#{inspect(killed)} " <>
            "dir_removed=#{details.disposable_dir_removed}"
        )

        :caller_gone
    after
      max(state.hard_deadline - now(), 0) ->
        # Executor missed its own deadline handling (stuck in I/O).
        state = stop_executor(state, :brutal)
        killed = kill_known_vmm(state)
        {:reply, {:error, :timeout, cleanup(state, %{vmm_killed: killed, executor_killed: true})}}
    end
  end

  defp finish({:ok, guest}, state) do
    details = cleanup(state, Map.get(guest, :cleanup, %{}))
    {:ok, Map.put(guest, :cleanup, details)}
  end

  defp finish({:error, reason, details}, state) when is_atom(reason) and is_map(details) do
    {:error, reason, cleanup(state, details)}
  end

  defp finish(_other, state) do
    {:error, :sandbox_unavailable, cleanup(state, %{})}
  end

  # Ask the executor to abort (it kills its own VMM and reports), and
  # fall back to killing it. Messages it sent before stopping are
  # drained so the VMM pid we act on is current.
  defp stop_executor(state, mode) do
    %{exec: exec, exec_mon: exec_mon} = state

    state =
      if mode == :graceful do
        send(exec, :abort)

        receive do
          {:exec_result, ^exec, _} -> drain(state)
          {:DOWN, ^exec_mon, :process, ^exec, _} -> drain(state)
        after
          @kill_grace_ms + @supervisor_margin_ms -> state
        end
      else
        state
      end

    Process.exit(exec, :kill)
    Process.demonitor(exec_mon, [:flush])
    drain(state)
  end

  defp drain(%{exec: exec} = state) do
    receive do
      {:run_dir, ^exec, dir} -> drain(%{state | dir: dir})
      {:vmm_started, ^exec, os_pid} -> drain(%{state | vmm_pid: os_pid})
      {:vmm_gone, ^exec} -> drain(%{state | vmm_pid: nil})
    after
      0 -> state
    end
  end

  # nil = no VMM was known to be running (nothing to kill).
  defp kill_known_vmm(%{vmm_pid: nil}), do: nil
  defp kill_known_vmm(%{vmm_pid: os_pid, run: run}) do
    killed = kill_os_pid(os_pid, run.kill_path)
    unless killed, do: Logger.error("microvm VMM kill NOT confirmed (supervisor)")
    killed
  end

  defp cleanup(state, details) do
    removed =
      case state.dir do
        nil ->
          true

        dir ->
          File.rm_rf(dir)
          not File.exists?(dir)
      end

    unless removed, do: Logger.error("microvm disposable dir NOT removed")

    Map.merge(details, %{
      disposable_dir_removed: removed,
      kill_grace_ms: @kill_grace_ms,
      deadline_overrun_ms: max(now() - state.run.deadline_mono_ms, 0)
    })
  rescue
    _ -> Map.merge(details, %{disposable_dir_removed: false, kill_grace_ms: @kill_grace_ms})
  end

  # ------------------------------------------------------------------
  # Executor: staging + VMM port
  # ------------------------------------------------------------------

  # Returns {:ok, guest} | {:error, reason, cleanup_details}.
  defp execute(run, sup) do
    with {:ok, dir} <- make_run_dir(run.work_dir, sup),
         {:ok, staged} <- stage_verified_copies(run, dir),
         {:ok, config_json} <- firecracker_config(staged),
         config_path = Path.join(dir, "firecracker.json"),
         :ok <- write_private(config_path, config_json) do
      run_vmm(staged, dir, config_path, sup)
    else
      {:error, reason} when is_atom(reason) -> {:error, reason, %{vmm_started: false}}
      _ -> {:error, :sandbox_unavailable, %{vmm_started: false}}
    end
  rescue
    _ -> {:error, :sandbox_unavailable, %{vmm_started: false}}
  catch
    _, _ -> {:error, :sandbox_unavailable, %{vmm_started: false}}
  end

  defp make_run_dir(work_dir, sup) when is_binary(work_dir) do
    if Path.type(work_dir) == :absolute do
      dir =
        Path.join(
          work_dir,
          "microvm-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
        )

      # Announce before creating, so the supervisor can always remove it.
      send(sup, {:run_dir, self(), dir})

      # File.mkdir (not mkdir_p): the leaf must not already exist.
      with :ok <- File.mkdir_p(work_dir),
           :ok <- File.mkdir(dir),
           :ok <- File.chmod(dir, 0o700),
           {:ok, %File.Stat{type: :directory}} <- File.lstat(dir) do
        {:ok, dir}
      else
        _ -> {:error, :sandbox_unavailable}
      end
    else
      {:error, :sandbox_unavailable}
    end
  end

  defp make_run_dir(_, _), do: {:error, :sandbox_unavailable}

  defp write_private(path, contents) do
    with {:ok, io} <- :file.open(path, [:write, :raw, :binary, :exclusive]),
         :ok <- File.chmod(path, 0o600),
         :ok <- :file.write(io, contents),
         :ok <- :file.close(io) do
      :ok
    else
      _ -> {:error, :sandbox_unavailable}
    end
  end

  # Each source is copied into the 0700 run dir and hashed in the same
  # pass; only a copy whose digest matches is kept. The VMM executes
  # and attaches the copies, so replacing a file at its configured
  # path afterwards cannot change the bytes that run.
  defp stage_verified_copies(run, dir) do
    deadline = run.deadline_mono_ms
    paths = run.paths
    caps = run.caps

    plan = [
      {:firecracker, paths.firecracker, "firecracker", paths.firecracker_sha256,
       caps.max_firecracker_bytes, 0o500, :sandbox_unavailable},
      {:kernel, paths.kernel, "vmlinux", paths.kernel_sha256, caps.max_kernel_bytes, 0o400,
       :sandbox_unavailable},
      {:rootfs, paths.rootfs, "rootfs.img", paths.rootfs_sha256, caps.max_rootfs_bytes, 0o400,
       :sandbox_unavailable},
      # A snapshot that does not match the caller's claimed digest is
      # the caller's error.
      {:snapshot, run.snapshot_path, "snapshot.img", run.snapshot_sha256,
       caps.max_snapshot_bytes, 0o400, :denied}
    ]

    Enum.reduce_while(plan, {:ok, %{}}, fn {key, src, name, sha, cap, mode, on_bad}, {:ok, acc} ->
      dst = Path.join(dir, name)

      case copy_verified(src, dst, sha, cap, deadline, mode) do
        :ok -> {:cont, {:ok, Map.put(acc, key, dst)}}
        {:error, :timeout} -> {:halt, {:error, :timeout}}
        {:error, :aborted} -> {:halt, {:error, :sandbox_unavailable}}
        {:error, _} -> {:halt, {:error, on_bad}}
      end
    end)
    |> case do
      {:ok, staged} -> {:ok, Map.put(run, :staged, staged)}
      error -> error
    end
  end

  @doc false
  # Copy `src` to a new file `dst`, hashing the bytes written, in one
  # pass. The deadline (and a pending :abort) is checked before every
  # chunk. Fails — and removes `dst` — on deadline, on more than
  # `cap` bytes, or on a digest other than `expected_sha256`.
  @spec copy_verified(binary(), binary(), binary(), pos_integer(), integer(), non_neg_integer()) ::
          :ok | {:error, :timeout | :aborted | :oversize | :digest_mismatch | :io}
  def copy_verified(src, dst, expected_sha256, cap, deadline_mono_ms, mode) do
    with true <- is_binary(expected_sha256) and Regex.match?(@hex64_re, expected_sha256),
         {:ok, in_io} <- :file.open(src, [:read, :raw, :binary]) do
      result =
        case :file.open(dst, [:write, :raw, :binary, :exclusive]) do
          {:ok, out_io} ->
            copied =
              with :ok <- File.chmod(dst, 0o600) do
                copy_loop(in_io, out_io, :crypto.hash_init(:sha256), 0, cap, deadline_mono_ms)
              else
                _ -> {:error, :io}
              end

            :file.close(out_io)
            copied

          _ ->
            {:error, :io}
        end

      :file.close(in_io)

      outcome =
        case result do
          {:ok, ^expected_sha256} ->
            if File.chmod(dst, mode) == :ok, do: :ok, else: {:error, :io}

          {:ok, _other} ->
            {:error, :digest_mismatch}

          {:error, _} = error ->
            error
        end

      if outcome != :ok, do: File.rm(dst)
      outcome
    else
      _ -> {:error, :io}
    end
  rescue
    _ ->
      File.rm(dst)
      {:error, :io}
  end

  defp copy_loop(in_io, out_io, hash, copied, cap, deadline) do
    cond do
      now() >= deadline ->
        {:error, :timeout}

      abort_requested?() ->
        {:error, :aborted}

      true ->
        case :file.read(in_io, @chunk_bytes) do
          {:ok, chunk} ->
            copied = copied + byte_size(chunk)

            cond do
              copied > cap ->
                {:error, :oversize}

              :file.write(out_io, chunk) != :ok ->
                {:error, :io}

              true ->
                copy_loop(in_io, out_io, :crypto.hash_update(hash, chunk), copied, cap, deadline)
            end

          :eof ->
            if copied > 0 do
              {:ok, hash |> :crypto.hash_final() |> Base.encode16(case: :lower)}
            else
              {:error, :io}
            end

          _ ->
            {:error, :io}
        end
    end
  end

  defp abort_requested? do
    receive do
      :abort ->
        # Leave it for the next check too: abort is sticky.
        send(self(), :abort)
        true
    after
      0 -> false
    end
  end

  defp firecracker_config(run) do
    argv_b64 = Base.encode64(run.argv_json)
    limits = run.limits
    # The adapter refuses non-MiB-multiple memory, so this is exact.
    0 = rem(limits.max_memory_bytes, 1024 * 1024)
    mem_mib = div(limits.max_memory_bytes, 1024 * 1024)
    out_max = min(limits.max_output_bytes, @guest_output_cap)

    # Nothing here is secret from the guest: customer code can read
    # /proc/cmdline. Result authenticity comes from privilege
    # separation inside the guest, not from the nonce.
    boot_args =
      "console=ttyS0 reboot=k panic=1 pci=off init=/opt/fleet/guest-init " <>
        "fleet_argv_b64=#{argv_b64} fleet_tenant=#{run.tenant_id} " <>
        "fleet_nonce=#{run.nonce} " <>
        "fleet_snapshot_digest=#{run.snapshot_digest} " <>
        "fleet_pids=#{limits.pids} fleet_cpu_ms=#{limits.max_cpu_ms} " <>
        "fleet_out_max=#{out_max}"

    if byte_size(boot_args) > @max_boot_args_bytes do
      {:error, :sandbox_unavailable}
    else
      config = %{
        "boot-source" => %{
          "kernel_image_path" => run.staged.kernel,
          "boot_args" => boot_args
        },
        "drives" => [
          %{
            "drive_id" => "rootfs",
            "path_on_host" => run.staged.rootfs,
            "is_root_device" => true,
            "is_read_only" => true
          },
          %{
            "drive_id" => "snapshot",
            "path_on_host" => run.staged.snapshot,
            "is_root_device" => false,
            "is_read_only" => true
          }
        ],
        "machine-config" => %{
          "vcpu_count" => 1,
          "mem_size_mib" => mem_mib,
          "smt" => false
        },
        # No NIC at all: network=none by construction, not by policy.
        "network-interfaces" => []
      }

      {:ok, IO.iodata_to_binary(:json.encode(config))}
    end
  rescue
    _ -> {:error, :sandbox_unavailable}
  end

  defp run_vmm(run, dir, config_path, sup) do
    if now() >= run.deadline_mono_ms do
      {:error, :timeout, %{vmm_started: false}}
    else
      sock_path = Path.join(dir, "api.sock")

      port =
        Port.open(
          # The staged, digest-verified copy — never the configured path.
          {:spawn_executable, String.to_charlist(run.staged.firecracker)},
          [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            {:args, ["--api-sock", sock_path, "--config-file", config_path]},
            {:env, cleared_env()},
            {:cd, String.to_charlist(dir)}
          ]
        )

      os_pid =
        case Port.info(port, :os_pid) do
          {:os_pid, pid} when is_integer(pid) -> pid
          _ -> nil
        end

      if os_pid, do: send(sup, {:vmm_started, self(), os_pid})
      vmm = %{port: port, os_pid: os_pid, kill_path: run.kill_path, sup: sup}

      try do
        collect(vmm, run.deadline_mono_ms, "")
      rescue
        _ -> {:error, :sandbox_unavailable, stop_vmm(vmm)}
      catch
        _, _ -> {:error, :sandbox_unavailable, stop_vmm(vmm)}
      end
    end
  end

  defp collect(%{port: port} = vmm, deadline, acc) do
    receive do
      {^port, {:data, chunk}} ->
        acc = acc <> chunk

        if byte_size(acc) > @max_serial_bytes do
          {:error, :sandbox_unavailable, Map.put(stop_vmm(vmm), :serial_overflow, true)}
        else
          collect(vmm, deadline, acc)
        end

      {^port, {:exit_status, _status}} ->
        send(vmm.sup, {:vmm_gone, self()})

        case parse_result(acc) do
          {:ok, guest} -> {:ok, Map.put(guest, :cleanup, %{vmm_exited: true})}
          {:error, reason} -> {:error, reason, %{vmm_exited: true}}
        end

      :abort ->
        {:error, :sandbox_unavailable, Map.put(stop_vmm(vmm), :aborted, true)}
    after
      max(deadline - now(), 0) ->
        {:error, :timeout, stop_vmm(vmm)}
    end
  end

  @exit_confirm_ms 500

  # SIGKILL the VMM and report what was measured, never what was
  # hoped: `vmm_killed` is true only when the kill executable exited
  # 0; `vmm_exited` is true only when the port reported the VMM's
  # exit (on its own, or after the kill). A VMM that is neither is
  # reported as such and logged.
  defp stop_vmm(%{port: port, os_pid: os_pid, kill_path: kill_path, sup: sup}) do
    exited_before = port_exited?(port, 0)

    killed =
      if not exited_before and is_integer(os_pid),
        do: kill_os_pid(os_pid, kill_path),
        else: false

    # A failed kill usually means the VMM exited in the meantime;
    # only the port's exit message proves that.
    exited = exited_before or port_exited?(port, @exit_confirm_ms)

    if Port.info(port) != nil do
      try do
        Port.close(port)
      catch
        _, _ -> :ok
      end
    end

    if killed or exited do
      send(sup, {:vmm_gone, self()})
    else
      Logger.error("microvm VMM kill NOT confirmed")
    end

    %{vmm_killed: killed, vmm_exited: exited}
  end

  defp port_exited?(port, wait_ms) do
    receive do
      {^port, {:exit_status, _}} -> true
    after
      wait_ms -> false
    end
  end

  # True only when the kill executable exits 0 within the grace.
  defp kill_os_pid(os_pid, kill_path)
       when is_integer(os_pid) and os_pid > 1 and is_binary(kill_path) do
    port =
      Port.open(
        {:spawn_executable, String.to_charlist(kill_path)},
        [
          :exit_status,
          :stderr_to_stdout,
          {:args, ["-9", Integer.to_string(os_pid)]},
          {:env, cleared_env()}
        ]
      )

    receive do
      {^port, {:exit_status, status}} -> status == 0
    after
      @kill_grace_ms -> false
    end
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp kill_os_pid(_, _), do: false

  # Port {:env, []} inherits; clearing requires unsetting every name.
  defp cleared_env do
    System.get_env() |> Map.keys() |> Enum.map(&{String.to_charlist(&1), false})
  end

  @doc false
  # Exactly one result marker in the entire serial stream, and it must
  # open a line. Customer code cannot write to the console (see guest
  # contract), so a second marker means the contract is broken and the
  # run is refused rather than guessing which line is real.
  @spec parse_result(binary()) :: {:ok, map()} | {:error, :sandbox_unavailable}
  def parse_result(serial) when is_binary(serial) do
    marker = Cybernetic.Sandbox.MicroVM.result_marker()
    occurrences = length(:binary.matches(serial, marker))

    lines =
      serial
      |> String.split("\n")
      |> Enum.map(&String.trim_trailing(&1, "\r"))
      |> Enum.filter(&String.starts_with?(&1, marker))

    case {occurrences, lines} do
      {1, [line]} -> decode_result(binary_part(line, byte_size(marker), byte_size(line) - byte_size(marker)))
      _ -> {:error, :sandbox_unavailable}
    end
  rescue
    _ -> {:error, :sandbox_unavailable}
  end

  def parse_result(_), do: {:error, :sandbox_unavailable}

  defp decode_result(json) do
    with %{
           "exit_status" => exit_status,
           "stdout_b64" => out_b64,
           "stderr_b64" => err_b64,
           "stdout_sha256" => out_hash,
           "stderr_sha256" => err_hash,
           "stdout_bytes" => out_bytes,
           "stderr_bytes" => err_bytes,
           "nonce" => nonce,
           "argv_hash" => argv_hash,
           "tenant_id" => tenant_id,
           "snapshot_digest" => snapshot_digest,
           "snapshot_mounted" => true,
           "sandbox_fault" => false,
           "privsep" => %{"uid" => uid, "console_locked" => console_locked, "no_new_privs" => true}
         } <- decode(json),
         true <- is_integer(exit_status),
         true <- is_binary(out_b64) and is_binary(err_b64),
         {:ok, stdout} <- Base.decode64(out_b64),
         {:ok, stderr} <- Base.decode64(err_b64),
         true <- is_binary(out_hash) and is_binary(err_hash),
         true <- is_integer(out_bytes) and is_integer(err_bytes),
         true <- is_binary(nonce) and is_binary(argv_hash),
         true <- is_binary(tenant_id) and is_binary(snapshot_digest),
         true <- is_integer(uid) and is_boolean(console_locked) do
      {:ok,
       %{
         exit_status: exit_status,
         stdout: stdout,
         stderr: stderr,
         stdout_sha256: out_hash,
         stderr_sha256: err_hash,
         stdout_bytes: out_bytes,
         stderr_bytes: err_bytes,
         nonce: nonce,
         argv_hash: argv_hash,
         tenant_id: tenant_id,
         snapshot_digest: snapshot_digest,
         snapshot_mounted: true,
         sandbox_fault: false,
         privsep: %{
           uid: uid,
           console_locked: console_locked,
           no_new_privs: true
         }
       }}
    else
      _ -> {:error, :sandbox_unavailable}
    end
  end

  defp decode(json) do
    :json.decode(json)
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end
end
