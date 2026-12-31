defmodule Cybernetic.OperatorChecks do
  @moduledoc """
  Documented operator verification for a running observe
  instance (`bin/fleet-control verify --log PATH`, plus the
  standalone `verify-chain`), so the security assertions in
  `RUN.md` are checks an operator runs, not claims they trust.

  No Erlang distribution and no RPC anywhere: status goes over
  the authenticated Unix socket (`Cybernetic.FleetControl`), the
  audit chain is re-verified from the JSONL files on disk
  (`Cybernetic.Audit.Log.verify_with_checkpoint/2` — chain
  plus the durable head checkpoint outside the audit directory,
  the same comparison the production boot gate runs, and the same code
  `verify_chain/0` runs in the daemon), listeners are read from
  `/proc`, and modes/secret-absence from the filesystem. Every
  check reports `PASS` or `FAIL` with a plain reason; nothing is
  skipped silently (a missing log path, digest dir, or `/proc`
  is a failure, not a pass), and the command exits non-zero if
  any check fails. The control secret is read only to search for
  its bytes; it is never printed, and a hit names the file only.

  `verify` is the observe/default-off verification: admission,
  trust, MCP, or AMQP on, a producing repo, or an `auto`
  category fails it by design. A deliberately enabled instance
  is a different ruling and needs its own checks; this command
  will say so plainly rather than bless it.

  Honest bounds: the TCP check proves the daemon pid owns no
  listening TCP socket at check time; the epmd check fails if
  any epmd process or TCP 4369 listener exists on the host
  (another Erlang system on the same host will trip it -- that
  is reported, not hidden, and the daemon-pid TCP check is the
  one that attributes sockets). Secret-absence covers the
  audit dir, the digest dir, and the log files named with
  `--log`; it cannot cover logs the operator does not name.
  Linux only (`/proc`), like the rest of the kit.
  """

  import Bitwise

  alias Cybernetic.Audit.Log
  alias Cybernetic.FleetControl

  @epmd_port 4369

  @type check :: {String.t(), :pass | :fail, String.t()}

  @doc """
  Run every check. Options (hermetic-test seams; defaults come
  from the environment/application config): `:socket_path`,
  `:secret_file`, `:audit_dir`, `:digest_dir`, `:logs` (paths),
  `:proc_root`, `:status_fun` (zero-arity, returning
  `{:ok, status_map} | {:error, message}`).
  """
  @spec verify(keyword()) :: [check()]
  def verify(opts \\ []) do
    socket_path = opt(opts, :socket_path, "VAOS_FLEET_CONTROL_SOCKET", :socket_path)
    secret_file = opt(opts, :secret_file, "VAOS_FLEET_CONTROL_SECRET_FILE", :secret_file)

    audit_dir =
      Keyword.get(opts, :audit_dir) || System.get_env("VAOS_FLEET_AUDIT_LOG_DIR") ||
        Application.get_env(:cybernetic, :audit_log_dir)

    digest_dir =
      Keyword.get(opts, :digest_dir) || System.get_env("VAOS_FLEET_DIGEST_DIR") ||
        Application.get_env(:cybernetic, :digest_dir)

    proc_root = Keyword.get(opts, :proc_root, "/proc")
    logs = Keyword.get(opts, :logs, [])

    status_fun =
      Keyword.get(opts, :status_fun, fn ->
        FleetControl.request("status", socket_path: socket_path, secret_file: secret_file)
      end)

    status =
      case status_fun.() do
        {:ok, %{"ok" => true} = map} -> {:ok, map}
        {:ok, _other} -> {:error, "daemon refused or answered malformed status"}
        {:error, message} when is_binary(message) -> {:error, message}
        _other -> {:error, "status unavailable"}
      end

    [
      status_check(status),
      default_off_check(status),
      chain_check(audit_dir),
      tcp_check(status, proc_root),
      epmd_check(proc_root),
      socket_mode_check(socket_path),
      secret_mode_check(secret_file),
      secret_absence_check(secret_file, audit_dir, digest_dir, logs)
    ]
  end

  @doc """
  The audit-chain check alone (`verify-chain`). With `:anchor`
  (the operator-held line) and `:anchor_mode` (`:prefix`
  default, or `:exact`), the anchor is required in addition to,
  never instead of, chain and checkpoint.
  """
  @spec verify_chain(keyword()) :: [check()]
  def verify_chain(opts \\ []) do
    audit_dir =
      Keyword.get(opts, :audit_dir) || System.get_env("VAOS_FLEET_AUDIT_LOG_DIR") ||
        Application.get_env(:cybernetic, :audit_log_dir)

    [chain_check(audit_dir, opts)]
  end

  @doc "Print checks plainly; `:ok` only when every check passed."
  @spec report([check()]) :: :ok | :error
  def report(checks) do
    Enum.each(checks, fn {name, result, detail} ->
      IO.puts("#{if result == :pass, do: "PASS", else: "FAIL"} #{name}: #{detail}")
    end)

    if Enum.all?(checks, fn {_n, result, _d} -> result == :pass end) do
      IO.puts("VERIFY: PASS (#{length(checks)} checks)")
      :ok
    else
      failed = for {name, :fail, _d} <- checks, do: name
      IO.puts("VERIFY: FAIL (#{Enum.join(failed, ", ")})")
      :error
    end
  end

  defp opt(opts, key, env_name, config_key) do
    Keyword.get(opts, key) || System.get_env(env_name) ||
      Application.get_env(:cybernetic, :fleet_control, [])[config_key]
  end

  # ----------------------------------------------------------------
  # Status and its interpretation
  # ----------------------------------------------------------------

  defp status_check({:ok, status}),
    do: {"status", :pass, "authenticated socket answered, daemon pid #{inspect(status["pid"])}"}

  defp status_check({:error, message}), do: {"status", :fail, message}

  defp default_off_check({:error, _message}),
    do: {"default_off_observe", :fail, "no status to interpret"}

  defp default_off_check({:ok, status}) do
    intake = status["intake"] || %{}
    modes = intake["accept_modes"] || []

    problems =
      []
      |> problem(status["distribution_alive"] != false, "distribution_alive is not false")
      |> problem(status["repo_running"] != true, "repo_running is not true")
      |> problem(
        get_in(status, ["fleet", "state"]) not in ["running", "busy_or_unavailable"],
        "fleet is not running"
      )
      |> flag_problems(status)
      |> problem((intake["producing_repos"] || []) != [], "producing_repos is not []")
      |> problem(
        Enum.any?(modes, &(&1["mode"] not in ["observe", "off"])),
        "a category is not observe/off"
      )

    if problems == [] do
      detail =
        "distribution off, admission/trust/MCP/AMQP off, producing [], " <>
          "#{length(modes)} categor#{if length(modes) == 1, do: "y", else: "ies"} observe/off" <>
          "#{if modes == [], do: " (empty fleet: nothing configured, nothing observed)", else: ""}" <>
          ", stopped=#{inspect(status["stopped"])}"

      {"default_off_observe", :pass, detail}
    else
      {"default_off_observe", :fail, Enum.join(problems, "; ")}
    end
  end

  defp flag_problems(problems, status) do
    Enum.reduce(
      ~w(admission_enabled trust_loop_enabled github_mcp_enabled amqp_enabled),
      problems,
      fn flag, acc -> problem(acc, status[flag] != false, "#{flag} is not false") end
    )
  end

  defp problem(problems, true, text), do: problems ++ [text]
  defp problem(problems, false, _text), do: problems

  # ----------------------------------------------------------------
  # Audit chain (files on disk; no daemon cooperation needed)
  # ----------------------------------------------------------------

  defp chain_check(dir, opts \\ []) do
    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute) ->
        {"audit_chain", :fail, "VAOS_FLEET_AUDIT_LOG_DIR must name an absolute directory"}

      not File.dir?(dir) ->
        {"audit_chain", :fail, "audit directory does not exist: #{dir}"}

      true ->
        result =
          case Keyword.get(opts, :anchor) do
            nil ->
              Log.verify_with_checkpoint(dir)

            anchor ->
              Log.verify_with_anchor(dir, anchor, Keyword.get(opts, :anchor_mode, :prefix))
          end

        case result do
          {:ok, info} ->
            {"audit_chain", :pass,
             "files=#{info.files} entries=#{info.entries} anchors=#{info.anchors} " <>
               "checkpoint=#{info.checkpoint_state} " <>
               "checkpoint_seq=#{inspect(info.checkpoint_seq)} " <>
               "head_seq=#{inspect(info.head_seq)}" <> anchor_detail(info)}

          {:error, detail} ->
            # Reason, seq, and file name only: verify details can
            # carry raw line content, which is never echoed.
            {"audit_chain", :fail,
             "reason=#{inspect(detail[:reason])} seq=#{inspect(detail[:seq])} " <>
               "file=#{detail[:file] && Path.basename(detail[:file])}"}
        end
    end
  end

  defp anchor_detail(%{anchor_state: state, anchor_seq: seq, anchor_mode: mode}),
    do: " anchor=#{state} anchor_seq=#{seq} anchor_mode=#{mode}"

  defp anchor_detail(_info), do: ""

  # ----------------------------------------------------------------
  # Listeners via /proc (attributed to the daemon pid)
  # ----------------------------------------------------------------

  defp tcp_check({:error, _message}, _proc_root),
    do: {"tcp_listeners", :fail, "no daemon pid (status failed)"}

  defp tcp_check({:ok, %{"pid" => pid}}, proc_root) when is_integer(pid) do
    with {:ok, listeners} <- listening_tcp(proc_root),
         {:ok, inodes} <- process_socket_inodes(proc_root, pid) do
      owned = Enum.filter(listeners, &(&1.inode in inodes))

      if owned == [] do
        {"tcp_listeners", :pass, "daemon pid #{pid} owns no listening TCP socket"}
      else
        ports = owned |> Enum.map(& &1.port) |> Enum.sort() |> Enum.join(",")
        {"tcp_listeners", :fail, "daemon pid #{pid} listens on TCP port(s) #{ports}"}
      end
    else
      {:error, message} -> {"tcp_listeners", :fail, message}
    end
  end

  defp tcp_check({:ok, _status}, _proc_root),
    do: {"tcp_listeners", :fail, "status carried no numeric daemon pid"}

  defp epmd_check(proc_root) do
    with {:ok, listeners} <- listening_tcp(proc_root),
         {:ok, pids} <- epmd_pids(proc_root) do
      port? = Enum.any?(listeners, &(&1.port == @epmd_port))

      cond do
        pids != [] ->
          {"epmd", :fail,
           "epmd process(es) present: #{Enum.join(pids, ",")} " <>
             "(this daemon starts none; another Erlang system trips this too)"}

        port? ->
          {"epmd", :fail, "TCP #{@epmd_port} (epmd) has a listener"}

        true ->
          {"epmd", :pass, "no epmd process, no TCP #{@epmd_port} listener"}
      end
    else
      {:error, message} -> {"epmd", :fail, message}
    end
  end

  # Listening (state 0A) rows of /proc/net/tcp{,6}: local port and
  # socket inode. A missing tcp6 is fine (IPv6 off); a missing
  # tcp means /proc is not what this check needs.
  defp listening_tcp(proc_root) do
    case File.read(Path.join(proc_root, "net/tcp")) do
      {:error, _reason} ->
        {:error, "cannot read #{proc_root}/net/tcp (Linux /proc required)"}

      {:ok, tcp} ->
        tcp6 =
          case File.read(Path.join(proc_root, "net/tcp6")) do
            {:ok, content} -> content
            {:error, _reason} -> ""
          end

        rows =
          for line <- String.split(tcp <> tcp6, "\n", trim: true),
              fields = String.split(line),
              length(fields) >= 10,
              Enum.at(fields, 3) == "0A",
              [_addr, port_hex] <- [String.split(Enum.at(fields, 1), ":")],
              {port, ""} <- [Integer.parse(port_hex, 16)] do
            %{port: port, inode: Enum.at(fields, 9)}
          end

        {:ok, rows}
    end
  end

  defp process_socket_inodes(proc_root, pid) do
    fd_dir = Path.join([proc_root, Integer.to_string(pid), "fd"])

    case File.ls(fd_dir) do
      {:error, _reason} ->
        {:error, "cannot read #{fd_dir} (run as the fleet user or root)"}

      {:ok, names} ->
        inodes =
          for name <- names,
              {:ok, "socket:[" <> rest} <- [File.read_link(Path.join(fd_dir, name))] do
            String.trim_trailing(rest, "]")
          end

        {:ok, inodes}
    end
  end

  defp epmd_pids(proc_root) do
    case File.ls(proc_root) do
      {:error, _reason} ->
        {:error, "cannot list #{proc_root} (Linux /proc required)"}

      {:ok, names} ->
        pids =
          for name <- names,
              Regex.match?(~r/^\d+$/, name),
              {:ok, comm} <- [File.read(Path.join([proc_root, name, "comm"]))],
              String.trim(comm) == "epmd" do
            name
          end

        {:ok, Enum.sort(pids)}
    end
  end

  # ----------------------------------------------------------------
  # Socket / secret modes, secret absence
  # ----------------------------------------------------------------

  defp socket_mode_check(path) when is_binary(path) do
    parent = Path.dirname(path)

    with {:ok, %File.Stat{type: :other, mode: mode}} <- File.lstat(path),
         {:ok, %File.Stat{type: :directory, mode: parent_mode}} <- File.lstat(parent) do
      cond do
        (mode &&& 0o777) != 0o600 ->
          {"control_socket_mode", :fail, "socket mode is #{octal(mode)}, not 0600"}

        (parent_mode &&& 0o022) != 0 ->
          {"control_socket_mode", :fail,
           "socket parent mode #{octal(parent_mode)} is group/other-writable"}

        true ->
          {"control_socket_mode", :pass,
           "socket 0600, parent #{octal(parent_mode)} not group/other-writable"}
      end
    else
      _other ->
        {"control_socket_mode", :fail,
         "VAOS_FLEET_CONTROL_SOCKET is not a Unix socket in an existing directory"}
    end
  end

  defp socket_mode_check(_path),
    do: {"control_socket_mode", :fail, "VAOS_FLEET_CONTROL_SOCKET is not set"}

  defp secret_mode_check(path) do
    case FleetControl.read_secret(path) do
      {:ok, _secret} ->
        {:ok, stat} = File.lstat(path)

        {"control_secret_mode", :pass,
         "regular file, mode #{octal(stat.mode)}, no group/other bits (value not shown)"}

      {:error, message} ->
        {"control_secret_mode", :fail, message}
    end
  end

  defp secret_absence_check(secret_file, audit_dir, digest_dir, logs) do
    with {:ok, secret} <- FleetControl.read_secret(secret_file),
         {:ok, audit} <- dir_files(audit_dir, "VAOS_FLEET_AUDIT_LOG_DIR"),
         {:ok, digest} <- dir_files(digest_dir, "VAOS_FLEET_DIGEST_DIR"),
         {:ok, log_files} <- log_files(logs) do
      files = audit ++ digest ++ log_files

      {hits, unreadable} =
        Enum.reduce(files, {[], []}, fn path, {hits, unreadable} ->
          case File.read(path) do
            {:ok, content} ->
              if :binary.match(content, secret) == :nomatch,
                do: {hits, unreadable},
                else: {hits ++ [path], unreadable}

            {:error, _reason} ->
              {hits, unreadable ++ [path]}
          end
        end)

      cond do
        hits != [] ->
          {"secret_absence", :fail,
           "control secret bytes FOUND in: #{Enum.join(hits, ", ")} (rotate it; RUN.md)"}

        unreadable != [] ->
          {"secret_absence", :fail, "could not read: #{Enum.join(unreadable, ", ")}"}

        true ->
          {"secret_absence", :pass,
           "control secret bytes absent from #{length(audit)} audit, " <>
             "#{length(digest)} digest, #{length(log_files)} log file(s)"}
      end
    else
      {:error, message} -> {"secret_absence", :fail, message}
    end
  end

  defp dir_files(dir, name) do
    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute) ->
        {:error, "#{name} must name an absolute directory for verify"}

      not File.dir?(dir) ->
        {:error, "#{name} directory does not exist: #{dir}"}

      true ->
        {:ok,
         dir
         |> Path.join("**/*")
         |> Path.wildcard()
         |> Enum.filter(fn path ->
           match?({:ok, %File.Stat{type: :regular}}, File.lstat(path))
         end)
         |> Enum.sort()}
    end
  end

  defp log_files([]),
    do:
      {:error,
       "no --log PATH given; name the daemon log (manual: $REL/tmp/log/erlang.log.1; " <>
         "systemd: export the journal to a file first, RUN.md)"}

  defp log_files(logs) do
    case Enum.reject(logs, &match?({:ok, %File.Stat{type: :regular}}, File.lstat(&1))) do
      [] -> {:ok, logs}
      missing -> {:error, "log file(s) missing or not regular: #{Enum.join(missing, ", ")}"}
    end
  end

  defp octal(mode), do: "0" <> Integer.to_string(mode &&& 0o777, 8)
end
