defmodule Cybernetic.FleetControl do
  @moduledoc """
  Authenticated local control for the running fleet: a
  Unix-domain socket, never Erlang distribution.

  Why not distribution, even on loopback? Loopback
  distribution is possible (long name at 127.0.0.1 plus
  `ERL_EPMD_ADDRESS`/`ERL_EPMD_PORT` and
  `inet_dist_use_interface` were proven locally
  2026-12-10), but the Mix release script passes
  `--cookie` on the BEAM command line, where local
  process listings can show it — and a distribution
  cookie is full RPC authority over the node, not a
  scoped control credential. So the release defaults to
  `RELEASE_DISTRIBUTION=none` (`rel/env.sh.eex`; epmd is
  not started, and the release `rpc`/`remote`/`pid`/
  `stop` commands do not work in that mode) and this
  module is the control road instead.

  ## Protocol

  One line of JSON per connection, one line of JSON back.
  A request carries exactly `version` (1), `action`
  (`status`, `stop`, `lift`, `run_once`, `shutdown`,
  `raise_ceiling`, `check_budget`, `audit_append`,
  `policy_decision`, `goldrush_kill`, `goldrush_resume`),
  `instruction_ref`, `reason`, `nonce`, `ts` (unix
  seconds), and `hmac`: hex HMAC-SHA256, keyed by the
  control secret, over a length-prefixed canonical
  encoding of the other fields. The secret itself never
  crosses the socket, argv, the audit log, or any error
  message. Verification is constant-time
  (`:crypto.hash_equals/2`), the timestamp must be
  within ±60 seconds, and a nonce is accepted once
  (replay cache, pruned as requests expire).
  Malformed, oversized, tampered, stale, or replayed
  requests are refused with a plain error code.
  `audit_append` additionally carries a `record` (a Jay
  ruling record, `Cybernetic.Audit.RulingRecord` wire
  shape; the raw envelope signature never crosses the
  socket, only its SHA-256); `policy_decision` carries a
  `record` too (an envelope policy decision receipt,
  `Cybernetic.Trust.EnvelopePolicy` wire shape, no key or
  signature material). `goldrush_resume` carries a
  `record` holding exactly the widening owner token
  (`%{"owner_token" => token}`): the token is a
  presented credential, checked by the widening ledger
  and never recorded, logged, or echoed — it crosses
  only this socket, inside the HMAC-bound request,
  read by the client from the operator's token file,
  never from argv. The canonical encoding
  binds it into the HMAC. Requests without a record keep
  the original canonical encoding byte-for-byte, so
  existing clients are unaffected; a record on any other
  action is malformed, never ignored.
  Authorization — and the stop/lift/ruling audit append — is
  serialized through this GenServer; a long `run_once`
  executes in its connection process, so it never blocks
  the accept loop or a concurrent stop.

  ## Authority, honestly

  The socket is mode 0600 in a directory that must not be
  group/other-writable, and the secret file must be a
  regular file with no group/other permission bits.
  That scopes control to whoever can read the secret
  file — it does not, and cannot, scope out the host's
  root, the fleet's own OS user, or anyone with write
  access to the state filesystem (they can edit the
  audit log or replace the secret; the hash chain makes
  edits detectable, not impossible). There is no
  backdoor: a lost secret means stopping the process as
  the host operator (systemd or a signal), rotating the
  secret file, and restarting.

  A clean shutdown removes the socket file this process
  bound (matched by device and inode, so a replacement
  file at the path is never deleted); a killed daemon can
  still leave a stale socket, which boot clears and
  rebinds as described below.

  Stop/lift semantics are the fleet's existing ones: both
  records are fleet-wide and say so (`scope: "fleet"`; a
  stop recorded before that field was added to stops is
  still a fleet-wide stop — readers key on the record
  type, never the scope), the
  record lands synchronously in the daemon's own
  hash-chained `Cybernetic.Audit.Log` (an external append
  would break the chain), the stop is re-derived from
  the record before every pass and at admission, and —
  since the B1 gap fix (UNI-67ry, 2026-12-16) — the stop
  then halts every live child node process and the reply
  carries the per-child halted/live read-back; admission
  gating alone was not the kill. Lifting respawns the
  configured nodes and reads them back live. A pass
  already in flight loses its child processes under the
  halt (its cycle errors and is recorded as such);
  nothing new is admitted after the record lands.
  """

  use GenServer

  import Bitwise

  alias Cybernetic.Audit.{Log, RulingRecord}
  alias Cybernetic.Goldrush.KillControl
  alias Cybernetic.Trust.EnvelopePolicy
  alias Cybernetic.VSM.Node.Fleet
  alias Cybernetic.Workloads.SDLC.Intake

  @version 1
  @actions ~w(status stop lift run_once shutdown raise_ceiling check_budget audit_append policy_decision merge_exception_record goldrush_kill goldrush_resume)
  @request_keys ~w(version action instruction_ref reason amount nonce ts hmac)
  @record_request_keys @request_keys ++ ["record"]
  @max_request_bytes 8_192
  @max_ref_bytes 128
  @max_reason_bytes 512
  @timestamp_window_seconds 60
  @max_replay_nonces 10_000
  @min_secret_bytes 32
  @max_secret_bytes 4_096
  # sun_path is 108 bytes on Linux including the NUL; stay
  # well under it so listen cannot fail obscurely.
  @max_socket_path_bytes 100
  @read_timeout_ms 5_000
  # Client wait for a run_once pass: above the Fleet
  # cycle deadline + run_once call margin (1,950 s +
  # 30 s), which sits above the SDLC drain cap
  # (1,800 s; sizing note in `Cybernetic.Workloads.SDLC`).
  # The old 420 s client bound cut off a healthy
  # producing pass (coder + dispatch gates ≈ 910 s
  # expected) while the server kept working, so the
  # operator saw a socket error for a pass that later
  # completed. Stack ordering is pinned by test.
  @run_once_timeout_ms 2_040_000

  @doc false
  @spec run_once_timeout_ms() :: pos_integer()
  def run_once_timeout_ms, do: @run_once_timeout_ms

  # ------------------------------------------------------------------
  # Configuration validation (shared by BootGate, server, client)
  # ------------------------------------------------------------------

  @doc """
  Validate the control socket path and secret file,
  returning `{:ok, secret}` or `{:error, message}`.
  Messages name the variable and the defect only, never a
  value. The socket parent is checked when it exists
  (directory, not group/other-writable); the server
  creates it mode 0700 when absent.
  """
  @spec validate_config(term(), term()) :: {:ok, binary()} | {:error, String.t()}
  def validate_config(socket_path, secret_file) do
    with :ok <- validate_socket_path(socket_path),
         :ok <- validate_parent(Path.dirname(socket_path)) do
      read_secret(secret_file)
    end
  end

  defp validate_socket_path(path) do
    cond do
      not (is_binary(path) and Path.type(path) == :absolute) ->
        {:error, "VAOS_FLEET_CONTROL_SOCKET must name an absolute Unix socket path"}

      byte_size(path) > @max_socket_path_bytes ->
        {:error,
         "VAOS_FLEET_CONTROL_SOCKET must be at most #{@max_socket_path_bytes} bytes (Unix socket path limit)"}

      control_chars?(path) ->
        {:error, "VAOS_FLEET_CONTROL_SOCKET must not contain control characters"}

      true ->
        :ok
    end
  end

  defp validate_parent(dir) do
    case File.lstat(dir) do
      {:error, :enoent} ->
        :ok

      {:ok, %File.Stat{type: :directory, mode: mode}} ->
        if (mode &&& 0o022) == 0 do
          :ok
        else
          {:error, "VAOS_FLEET_CONTROL_SOCKET parent directory must not be group/other-writable"}
        end

      _other ->
        {:error, "VAOS_FLEET_CONTROL_SOCKET parent must be a directory"}
    end
  end

  @doc """
  Read and validate the control secret file: absolute,
  regular file (a symlink is refused), no group/other
  permission bits, at least #{@min_secret_bytes} bytes
  after trimming one trailing newline, no control
  characters. Errors are secret-free.
  """
  @spec read_secret(term()) :: {:ok, binary()} | {:error, String.t()}
  def read_secret(path) do
    cond do
      not (is_binary(path) and Path.type(path) == :absolute) ->
        {:error, "VAOS_FLEET_CONTROL_SECRET_FILE must name an absolute regular file"}

      true ->
        case File.lstat(path) do
          {:ok, %File.Stat{type: :regular, mode: mode}} ->
            cond do
              (mode &&& 0o077) != 0 ->
                {:error,
                 "VAOS_FLEET_CONTROL_SECRET_FILE must have no group/other permission bits (chmod 600)"}

              true ->
                read_secret_file(path)
            end

          {:ok, _stat} ->
            {:error,
             "VAOS_FLEET_CONTROL_SECRET_FILE must be a regular file, not a link or directory"}

          {:error, _reason} ->
            {:error, "VAOS_FLEET_CONTROL_SECRET_FILE does not exist or is not readable"}
        end
    end
  end

  defp read_secret_file(path) do
    case File.read(path) do
      {:ok, raw} ->
        secret = raw |> trim_one_newline()

        cond do
          byte_size(secret) < @min_secret_bytes ->
            {:error,
             "VAOS_FLEET_CONTROL_SECRET_FILE must hold at least #{@min_secret_bytes} bytes"}

          byte_size(secret) > @max_secret_bytes ->
            {:error, "VAOS_FLEET_CONTROL_SECRET_FILE is implausibly large"}

          control_chars?(secret) ->
            {:error, "VAOS_FLEET_CONTROL_SECRET_FILE must not contain control characters"}

          true ->
            {:ok, secret}
        end

      {:error, _reason} ->
        {:error, "VAOS_FLEET_CONTROL_SECRET_FILE does not exist or is not readable"}
    end
  end

  defp trim_one_newline(raw) do
    raw
    |> String.replace_suffix("\n", "")
    |> String.replace_suffix("\r", "")
  end

  defp control_chars?(binary) do
    binary
    |> :binary.bin_to_list()
    |> Enum.any?(fn byte -> byte < 0x20 or byte == 0x7F end)
  end

  # ------------------------------------------------------------------
  # Protocol: canonical encoding, signing, verification
  # ------------------------------------------------------------------

  @doc false
  @spec canonical(map()) :: binary()
  def canonical(request) do
    fields = [
      Integer.to_string(request["version"]),
      request["action"],
      request["instruction_ref"],
      request["reason"],
      Integer.to_string(request["amount"]),
      request["nonce"],
      Integer.to_string(request["ts"])
    ]

    base =
      "vaos-fleet-control\n" <>
        Enum.map_join(fields, "", fn field -> "#{byte_size(field)}:#{field}\n" end)

    case Map.get(request, "record") do
      nil ->
        base

      record ->
        # The record is HMAC-bound as canonical JSON
        # (sorted keys, no floats — the same encoder the
        # envelope hash uses), length-prefixed like every
        # other field. A record that cannot encode
        # canonically encodes as a fixed marker the
        # validator then refuses; it never signs as valid.
        encoded =
          case Cybernetic.Trust.EnvelopeVerify.canonical_json(record) do
            {:ok, json} -> json
            {:error, _reason} -> "uncanonical-record"
          end

        base <> "#{byte_size(encoded)}:#{encoded}\n"
    end
  end

  @doc false
  @spec sign(binary(), map()) :: String.t()
  def sign(secret, request) do
    :crypto.mac(:hmac, :sha256, secret, canonical(request))
    |> Base.encode16(case: :lower)
  end

  @doc false
  @spec build_request(binary(), map()) :: map()
  def build_request(secret, attrs) do
    request = %{
      "version" => @version,
      "action" => Map.fetch!(attrs, "action"),
      "instruction_ref" => Map.get(attrs, "instruction_ref", ""),
      "reason" => Map.get(attrs, "reason", ""),
      "amount" => Map.get(attrs, "amount", 0),
      "nonce" =>
        Map.get_lazy(attrs, "nonce", fn ->
          :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
        end),
      "ts" => Map.get_lazy(attrs, "ts", fn -> System.os_time(:second) end)
    }

    request =
      case Map.fetch(attrs, "record") do
        {:ok, record} -> Map.put(request, "record", record)
        :error -> request
      end

    Map.put(request, "hmac", sign(secret, request))
  end

  # Structural validation only; authentication, timestamp,
  # and replay are checked in the GenServer, in that order.
  defp decode_request(line) when byte_size(line) > @max_request_bytes,
    do: {:error, "malformed"}

  defp decode_request(line) do
    case Jason.decode(line) do
      {:ok, %{} = request} -> validate_request(request)
      _other -> {:error, "malformed"}
    end
  end

  defp validate_request(request) do
    ref = request["instruction_ref"]
    reason = request["reason"]
    action = request["action"]

    cond do
      Enum.sort(Map.keys(request)) not in [
        Enum.sort(@request_keys),
        Enum.sort(@record_request_keys)
      ] ->
        {:error, "malformed"}

      request["version"] != @version ->
        {:error, "malformed"}

      action not in @actions ->
        {:error, "malformed"}

      not text?(ref, @max_ref_bytes) or not text?(reason, @max_reason_bytes) ->
        {:error, "malformed"}

      action in ["stop", "lift", "raise_ceiling", "audit_append", "policy_decision", "merge_exception_record", "goldrush_kill", "goldrush_resume"] and ref == "" ->
        {:error, "malformed"}

      action not in ["stop", "lift", "raise_ceiling", "audit_append", "policy_decision", "merge_exception_record", "goldrush_kill", "goldrush_resume"] and
          (ref != "" or reason != "") ->
        {:error, "malformed"}

      # audit_append, policy_decision, and
      # merge_exception_record are the actions whose
      # record is a document; each must carry a valid
      # record whose id is the instruction_ref, and
      # none carries a free-text reason (the record is
      # the text). goldrush_resume's record is not a
      # document but a presented credential — exactly
      # one owner_token field, and no reason either.
      # goldrush_kill carries no record at all.
      not record_ok?(action, ref, reason, Map.get(request, "record")) ->
        {:error, "malformed"}

      # amount is the ceiling-raise delta for raise_ceiling
      # and the tokens-to-check for check_budget: positive
      # only for those two, exactly 0 for every other
      # action, so no other action can smuggle a widening.
      # check_budget carries no ref/reason (above): the
      # standing envelope ref, not the caller, authorizes
      # any auto-raise it triggers.
      not is_integer(request["amount"]) or
        (action in ["raise_ceiling", "check_budget"] and
           not (request["amount"] > 0 and request["amount"] <= 100_000_000)) or
          (action not in ["raise_ceiling", "check_budget"] and request["amount"] != 0) ->
        {:error, "malformed"}

      not (is_binary(request["nonce"]) and
               Regex.match?(~r/\A[0-9a-f]{32,64}\z/, request["nonce"])) ->
        {:error, "malformed"}

      not is_integer(request["ts"]) ->
        {:error, "malformed"}

      not (is_binary(request["hmac"]) and Regex.match?(~r/\A[0-9a-f]{64}\z/, request["hmac"])) ->
        {:error, "malformed"}

      true ->
        {:ok, request}
    end
  end

  defp record_ok?("audit_append", ref, "", record) when is_map(record) do
    RulingRecord.validate_wire(record) == :ok and record["id"] == ref
  end

  defp record_ok?("policy_decision", ref, "", record) when is_map(record) do
    EnvelopePolicy.validate_receipt(record) == :ok and
      record["decision_id"] == ref
  end

  defp record_ok?("merge_exception_record", ref, "", record) when is_map(record) do
    Cybernetic.Trust.MergeException.validate_record(record) == :ok and
      record["envelope_hash"] == ref
  end

  # The owner token, presented for a GoldRush resume:
  # exactly the one field, a bounded valid text. The
  # token is checked by the widening ledger at the
  # handler; this clause checks only that what crossed
  # is shaped like a presentation and nothing else
  # rode along.
  defp record_ok?("goldrush_resume", _ref, "", record) when is_map(record) do
    case record do
      %{"owner_token" => token} when map_size(record) == 1 ->
        is_binary(token) and byte_size(token) >= 1 and byte_size(token) <= 512 and
          String.valid?(token) and not control_chars?(token)

      _other ->
        false
    end
  end

  # goldrush_kill takes NO record and NO reason: a
  # kill's whole payload is its instruction_ref. A
  # reason riding a kill would be silently dropped by
  # the handler (which passes only the ref on), and an
  # ignored field is a small lie — so it is malformed
  # here, never absorbed by the catch-all below.
  defp record_ok?("goldrush_kill", _ref, "", nil), do: true
  defp record_ok?("goldrush_kill", _ref, _reason, _record), do: false

  defp record_ok?(action, _ref, _reason, nil)
       when action not in [
              "audit_append",
              "policy_decision",
              "merge_exception_record",
              "goldrush_resume",
              "goldrush_kill"
            ],
       do: true

  defp record_ok?(_action, _ref, _reason, _record), do: false

  defp text?(value, max_bytes) do
    is_binary(value) and byte_size(value) <= max_bytes and String.valid?(value) and
      not control_chars?(value)
  end

  # ------------------------------------------------------------------
  # Client
  # ------------------------------------------------------------------

  @doc """
  Send one authenticated request over the Unix socket and
  return the decoded response. Options: `:socket_path`,
  `:secret_file`, `:instruction_ref`, `:reason`,
  `:timeout_ms`. The secret is read from its file here;
  it is never an argument the operator types.
  """
  @spec request(String.t(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def request(action, opts \\ []) do
    socket_path = Keyword.get(opts, :socket_path)
    secret_file = Keyword.get(opts, :secret_file)

    with {:ok, secret} <- validate_config(socket_path, secret_file) do
      attrs = %{
        "action" => action,
        "instruction_ref" => Keyword.get(opts, :instruction_ref, ""),
        "reason" => Keyword.get(opts, :reason, ""),
        "amount" => Keyword.get(opts, :amount, 0)
      }

      attrs =
        case Keyword.fetch(opts, :record) do
          {:ok, record} -> Map.put(attrs, "record", record)
          :error -> attrs
        end

      request = build_request(secret, attrs)

      # Validate our own request before sending, so a bad
      # ref/reason fails plainly here, not as a server code.
      case validate_request(request) do
        {:ok, _request} ->
          exchange(socket_path, request, opts)

        {:error, _code} ->
          {:error, "invalid fleet control request (ref/reason bounds or characters)"}
      end
    end
  end

  defp exchange(socket_path, request, opts) do
    # Explicit per action, matched to what the server may
    # legitimately spend: a stop/lift append can wait the audit
    # log's whole queue timeout behind an fsync burst, and status
    # can wait that barrier plus a whole-chain verification in
    # the connection process (~8.8 s at 250,249 synthetic entries
    # on one loaded VM, 2026-12-11, growing with history; 180 s
    # is a bound, not a scale promise). The old flat 15 s cut
    # both off while the server kept working.
    timeout =
      Keyword.get(opts, :timeout_ms) ||
        case request["action"] do
          "run_once" ->
            @run_once_timeout_ms

          "status" ->
            180_000

          action when action in ["stop", "lift", "audit_append", "policy_decision", "merge_exception_record", "goldrush_kill", "goldrush_resume"] ->
            Log.queue_timeout_ms() + 15_000

          _other ->
            15_000
        end

    connect_opts = [:binary, packet: :line, packet_size: 1_048_576, active: false]

    case :gen_tcp.connect({:local, String.to_charlist(socket_path)}, 0, connect_opts, 5_000) do
      {:ok, socket} ->
        result =
          with :ok <- :gen_tcp.send(socket, Jason.encode!(request) <> "\n"),
               {:ok, line} <- :gen_tcp.recv(socket, 0, timeout),
               {:ok, %{} = response} <- Jason.decode(line) do
            {:ok, response}
          else
            _other -> {:error, "fleet control socket did not answer plainly"}
          end

        :gen_tcp.close(socket)
        result

      {:error, _reason} ->
        {:error,
         "fleet control socket is not answering (daemon down, or wrong VAOS_FLEET_CONTROL_SOCKET)"}
    end
  end

  # ------------------------------------------------------------------
  # Server
  # ------------------------------------------------------------------

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}
  end

  @impl true
  def init(opts) do
    # Without this, a supervisor shutdown kills the process
    # without terminate/2, and the bound socket file is left
    # behind on every clean shutdown.
    Process.flag(:trap_exit, true)
    config = Application.get_env(:cybernetic, :fleet_control, [])
    socket_path = Keyword.get(opts, :socket_path, config[:socket_path])
    secret_file = Keyword.get(opts, :secret_file, config[:secret_file])

    case validate_config(socket_path, secret_file) do
      {:error, message} ->
        {:stop, message}

      {:ok, secret} ->
        case listen(socket_path) do
          {:ok, listen_socket, socket_identity} ->
            server = self()
            acceptor = spawn_link(fn -> accept_loop(listen_socket, server) end)

            {:ok,
             %{
               socket_path: socket_path,
               socket_identity: socket_identity,
               listen_socket: listen_socket,
               acceptor: acceptor,
               secret: secret,
               nonces: %{},
               clock: Keyword.get(opts, :clock, fn -> System.os_time(:second) end),
               run_once_fun: Keyword.get(opts, :run_once_fun, &Fleet.run_once/0),
               raise_ceiling_fun:
                 Keyword.get(opts, :raise_ceiling_fun, &Fleet.raise_token_ceiling/2),
               check_budget_fun: Keyword.get(opts, :check_budget_fun, &Fleet.check_budget/1),
               shutdown_fun: Keyword.get(opts, :shutdown_fun, &default_shutdown/0)
             }}

          {:error, message} ->
            {:stop, message}
        end
    end
  end

  defp listen(socket_path) do
    parent = Path.dirname(socket_path)

    with :ok <- ensure_parent(parent),
         :ok <- clear_stale_socket(socket_path),
         {:ok, socket} <-
           :gen_tcp.listen(0, [
             :binary,
             packet: :line,
             packet_size: @max_request_bytes,
             active: false,
             ifaddr: {:local, String.to_charlist(socket_path)}
           ]),
         :ok <- File.chmod(socket_path, 0o600),
         {:ok, %File.Stat{type: :other} = stat} <- File.lstat(socket_path) do
      {:ok, socket, socket_identity(stat)}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _other -> {:error, "VAOS_FLEET_CONTROL_SOCKET could not be opened"}
    end
  end

  defp socket_identity(%File.Stat{} = stat),
    do: {stat.major_device, stat.minor_device, stat.inode}

  defp ensure_parent(dir) do
    case File.lstat(dir) do
      {:error, :enoent} ->
        with :ok <- File.mkdir_p(dir), do: File.chmod(dir, 0o700)

      {:ok, %File.Stat{type: :directory}} ->
        :ok

      _other ->
        {:error, "VAOS_FLEET_CONTROL_SOCKET parent must be a directory"}
    end
  end

  # Only a dead socket file is removed. A live socket means
  # another daemon holds this control path; a regular file
  # (or anything else) is the operator's, never deleted.
  defp clear_stale_socket(path) do
    case File.lstat(path) do
      {:error, :enoent} ->
        :ok

      {:ok, %File.Stat{type: :other}} ->
        connect_opts = [:binary, active: false]

        case :gen_tcp.connect({:local, String.to_charlist(path)}, 0, connect_opts, 500) do
          {:ok, socket} ->
            :gen_tcp.close(socket)
            {:error, "VAOS_FLEET_CONTROL_SOCKET is already held by a running daemon"}

          {:error, _reason} ->
            File.rm(path)
        end

      {:ok, _stat} ->
        {:error,
         "VAOS_FLEET_CONTROL_SOCKET path exists and is not a socket; refusing to remove it"}

      {:error, _reason} ->
        {:error, "VAOS_FLEET_CONTROL_SOCKET could not be inspected"}
    end
  end

  defp accept_loop(listen_socket, server) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, socket} ->
        handler = spawn(fn -> handle_connection(socket, server) end)
        :gen_tcp.controlling_process(socket, handler)
        accept_loop(listen_socket, server)

      {:error, _reason} ->
        :ok
    end
  end

  defp handle_connection(socket, server) do
    response =
      case :gen_tcp.recv(socket, 0, @read_timeout_ms) do
        {:ok, line} -> dispatch(line, server)
        {:error, _reason} -> error_response("malformed")
      end

    {reply, after_reply} =
      case response do
        {reply, after_reply} -> {reply, after_reply}
        reply -> {reply, nil}
      end

    :gen_tcp.send(socket, Jason.encode!(reply) <> "\n")
    :gen_tcp.close(socket)
    if after_reply, do: after_reply.()
  end

  defp dispatch(line, server) do
    case decode_request(line) do
      {:error, code} ->
        error_response(code)

      {:ok, request} ->
        # Stop/lift append inside authorize, so this call must
        # outlast the audit log's queue timeout; at the 5 s
        # default a queued stop read "unavailable" here while
        # the server finished it.
        case GenServer.call(server, {:authorize, request}, Log.queue_timeout_ms() + 5_000) do
          {:error, code} -> error_response(code)
          {:reply, response} -> response
          {:execute, action, funs} -> execute(action, funs)
        end
    end
  catch
    :exit, _reason -> error_response("unavailable")
  end

  @impl true
  def handle_call({:authorize, request}, _from, state) do
    now = state.clock.()
    state = %{state | nonces: prune_nonces(state.nonces, now)}

    cond do
      not :crypto.hash_equals(sign(state.secret, request), request["hmac"]) ->
        {:reply, {:error, "unauthorized"}, state}

      abs(now - request["ts"]) > @timestamp_window_seconds ->
        {:reply, {:error, "stale_timestamp"}, state}

      Map.has_key?(state.nonces, request["nonce"]) ->
        {:reply, {:error, "replay"}, state}

      map_size(state.nonces) >= @max_replay_nonces ->
        {:reply, {:error, "replay_cache_full"}, state}

      true ->
        state = %{
          state
          | nonces:
              Map.put(state.nonces, request["nonce"], request["ts"] + @timestamp_window_seconds)
        }

        {:reply, authorized(request, state), state}
    end
  end

  # Stop/lift append here, serialized with authorization,
  # synchronously through the daemon's own audit log.
  # Status/run_once/shutdown execute in the connection
  # process so a long pass blocks neither auth nor accept.
  defp authorized(%{"action" => action} = request, _state) when action in ["stop", "lift"] do
    type = if action == "stop", do: :fleet_global_stop, else: :fleet_global_stop_lifted

    # Both records are fleet-wide; the scope was once recorded
    # on lifts only. Readers key on the type, so an older
    # scope-less stop still stands exactly as before.
    payload = %{
      instruction_ref: request["instruction_ref"],
      scope: "fleet",
      source: "unix_socket",
      method: "hmac_sha256",
      actor: "local_operator"
    }

    payload =
      if request["reason"] == "",
        do: payload,
        else: Map.put(payload, :reason, request["reason"])

    case Log.record_sync(type, payload) do
      {:ok, seq} ->
        # Record first (admission closes on the record),
        # then move child process state to match it and
        # read it back per child (UNI-67ry). Stop halts
        # every live child; lift respawns the configured
        # nodes. `ok` is true only when every child reads
        # back in the state the action demands.
        children =
          if action == "stop", do: Fleet.halt_children(), else: Fleet.resume_children()

        children_ok =
          cond do
            children == :unavailable -> false
            action == "stop" -> Enum.all?(children, & &1.halted)
            true -> Enum.all?(children, & &1.live)
          end

        children = if children == :unavailable, do: [], else: children

        reply = %{
          "ok" => children_ok,
          "action" => action,
          "instruction_ref" => request["instruction_ref"],
          "audit_seq" => seq,
          "stopped" => action == "stop",
          "in_flight_pass_cancelled" => false,
          "children" =>
            Enum.map(children, fn child ->
              %{
                "node_id" => child.node_id,
                "halted" => child.halted,
                "live" => child.live
              }
            end),
          "children_halted" => Enum.all?(children, & &1.halted),
          "children_live" => Enum.all?(children, & &1.live)
        }

        reply =
          if children_ok,
            do: reply,
            else: Map.put(reply, "error", "children_state_mismatch")

        {:reply, reply}

      {:error, :timeout_may_have_landed} ->
        # Unknown, never refused: the entry stays queued in the
        # log and ordinarily lands. Status (stopped state and
        # chain) is the check before any retry, and a retry may
        # record a second stop/lift entry.
        {:error, "audit_timeout_may_have_landed"}

      {:error, _reason} ->
        {:error, "audit_unavailable"}
    end
  end

  # Ruling-record append (UNI-f2i3): serialized with
  # authorization like stop/lift, synchronously through
  # the daemon's own audit log. The record was already
  # schema-validated in decode; the duplicate check makes
  # a retry after an ambiguous timeout safe — the same
  # ruling id can never land twice. The payload records
  # honestly that envelope signature verification was
  # CLI-local (the daemon holds no key material).
  defp authorized(%{"action" => "audit_append"} = request, _state) do
    record = request["record"]

    if ruling_recorded?(record["id"]) do
      {:error, "duplicate_ruling_id"}
    else
      payload =
        record
        |> Map.new(fn {key, value} -> {String.to_atom(key), value} end)
        |> Map.merge(%{
          source: "unix_socket",
          method: "hmac_sha256",
          actor: "local_operator",
          envelope_verification: "fleet_control_cli_local"
        })

      case Log.record_sync(:jay_ruling_recorded, payload) do
        {:ok, seq} ->
          {:reply,
           %{
             "ok" => true,
             "action" => "audit_append",
             "ruling_id" => record["id"],
             "audit_seq" => seq
           }}

        {:error, :timeout_may_have_landed} ->
          {:error, "audit_timeout_may_have_landed"}

        {:error, _reason} ->
          {:error, "audit_unavailable"}
      end
    end
  end

  # Policy decision receipt append (B1 slice 2,
  # UNI-073v/9vdp): serialized like audit_append. The
  # receipt was schema/hash-validated in decode; the
  # duplicate check makes an identical decision land
  # once. Envelope verification was CLI-local (daemon
  # holds no key material); the receipt binds the
  # envelope hash it was decided under.
  defp authorized(%{"action" => "policy_decision"} = request, _state) do
    receipt = request["record"]

    if policy_decision_recorded?(receipt["decision_id"]) do
      {:error, "duplicate_decision_id"}
    else
      payload =
        receipt
        |> Map.new(fn {key, value} -> {String.to_atom(key), value} end)
        |> Map.merge(%{
          source: "unix_socket",
          method: "hmac_sha256",
          actor: "local_operator",
          envelope_verification: "fleet_control_cli_local"
        })

      case Log.record_sync(:envelope_policy_decision, payload) do
        {:ok, seq} ->
          {:reply,
           %{
             "ok" => true,
             "action" => "policy_decision",
             "decision_id" => receipt["decision_id"],
             "verdict" => receipt["verdict"],
             "audit_seq" => seq
           }}

        {:error, :timeout_may_have_landed} ->
          {:error, "audit_timeout_may_have_landed"}

        {:error, _reason} ->
          {:error, "audit_unavailable"}
      end
    end
  end

  # Merge-exception claim/finalize append (Leg AK):
  # serialized like audit_append, synchronously through
  # the daemon's own audit log — the daemon's single
  # serialized append path IS the single-flight lock
  # the amendment's claim protocol requires. The state
  # machine is enforced here, at append time, against
  # the daemon's own chain: `claimed` lands only when
  # no merge_exception_* record exists for the pinned
  # envelope hash; `consumed` / `claim_orphaned` land
  # only over an outstanding claim with no terminal
  # record. A retry after an ambiguous timeout is safe:
  # the same transition can never land twice, and no
  # transition ever re-arms the exception.
  defp authorized(%{"action" => "merge_exception_record"} = request, _state) do
    record = request["record"]
    kind = record["kind"]
    hash = record["envelope_hash"]

    # The transition check runs against a snapshot the
    # daemon itself hash-verified — never the lossy
    # reader (Leg AK seat round-1 finding 3). An
    # unverifiable or unavailable chain refuses.
    case merge_exception_records_verified(hash) do
      {:error, reason} ->
        {:error, reason}

      {:ok, existing} ->
        case merge_exception_transition(existing, record) do
          {:error, reason} ->
            {:error, reason}

          :ok ->
            type =
              case kind do
                "claimed" -> :merge_exception_claimed
                "consumed" -> :merge_exception_consumed
                "claim_orphaned" -> :merge_exception_claim_orphaned
              end

            payload =
              record
              |> Map.new(fn {key, value} -> {String.to_atom(key), value} end)
              |> Map.merge(%{
                source: "unix_socket",
                method: "hmac_sha256",
                actor: "local_operator",
                envelope_verification: "fleet_control_cli_local"
              })

            case Log.record_sync(type, payload) do
              {:ok, seq} ->
                {:reply,
                 %{
                   "ok" => true,
                   "action" => "merge_exception_record",
                   "kind" => kind,
                   "audit_seq" => seq
                 }}

              {:error, :timeout_may_have_landed} ->
                {:error, "audit_timeout_may_have_landed"}

              {:error, _reason} ->
                {:error, "audit_unavailable"}
            end
        end
    end
  end

  # Transition machine, evaluated over verified
  # entries: a claim lands only when no record exists
  # for the envelope; a finalization lands only over
  # an outstanding claim with no terminal record AND
  # must name that claim's pinned parent — a terminal
  # record about a different parent is refused at the
  # daemon, not trusted from the wire (round-1
  # finding 4).
  defp merge_exception_transition(existing, record) do
    outstanding = Enum.find(existing, &(&1["kind"] == "claimed"))
    terminal? = Enum.any?(existing, &(&1["kind"] in ["consumed", "claim_orphaned"]))

    cond do
      record["kind"] == "claimed" and existing != [] ->
        {:error, "merge_exception_transition_refused"}

      record["kind"] in ["consumed", "claim_orphaned"] and
          (outstanding == nil or terminal?) ->
        {:error, "merge_exception_transition_refused"}

      record["kind"] in ["consumed", "claim_orphaned"] and
          record["parent_sha"] != outstanding["parent_sha"] ->
        {:error, "merge_exception_parent_mismatch"}

      record["kind"] in ["claimed", "consumed", "claim_orphaned"] ->
        :ok

      true ->
        {:error, "merge_exception_transition_refused"}
    end
  end

  # GoldRush kill control (UNI-asy3 term T5, wiring
  # leg 2026-12-24): the operator surface for the
  # GoldRush origination kill fence, serialized with
  # authorization like stop/lift. The handler adds no
  # audit record of its own — KillControl writes its
  # `:goldrush_kill_control` record via record_sync
  # BEFORE the fence moves (a record that cannot land
  # means the fence never moves and the answer is
  # audit_unavailable), and the reply carries the
  # report's own evidence fields, kill_record_seq
  # included, so the operator reads the kill's proof
  # from the reply and verifies it against the chain.
  # The instruction_ref rides into KillControl's
  # record, naming the authorization on the chain
  # beside the action.
  defp authorized(%{"action" => "goldrush_kill"} = request, _state) do
    case safely(fn -> kill_reply(request["instruction_ref"]) end) do
      :crashed -> {:error, "kill_failed"}
      result -> result
    end
  end

  # The whole reply — the KillControl call AND the
  # report shaping — runs inside safely/1: a report
  # whose shape is not the one matched here (a missing
  # field, a non-atom durability) collapses to the
  # plain failure instead of raising inside the
  # server, where a crash report could carry the
  # request.
  defp kill_reply(ref) do
    case KillControl.kill(instruction_ref: ref) do
      {:ok,
       %{
         scope: scope,
         killed: killed,
         kill_record_seq: seq,
         durability: durability,
         contraction: contraction
       }}
      when is_integer(seq) and is_atom(durability) and is_atom(contraction) ->
        {:reply,
         %{
           "ok" => true,
           "action" => "goldrush_kill",
           "instruction_ref" => ref,
           "scope" => scope,
           "killed" => killed,
           "kill_record_seq" => seq,
           "durability" => Atom.to_string(durability),
           "contraction" => Atom.to_string(contraction)
         }}

      {:ok, _unexpected_report} ->
        {:error, "kill_failed"}

      {:error, :audit_unavailable} ->
        {:error, "audit_unavailable"}

      {:error, :invalid_instruction_ref} ->
        {:error, "invalid_instruction_ref"}

      {:error, _reason} ->
        {:error, "kill_failed"}
    end
  end

  # GoldRush resume: additionally requires the
  # widening owner token, presented in the request's
  # record and passed to the ledger — never recorded,
  # logged, or echoed (the reply carries no part of
  # it). A wrong token is the ledger's refusal and
  # the fence stands; the reply says unauthenticated
  # and nothing else about the token.
  defp authorized(%{"action" => "goldrush_resume"} = request, _state) do
    token = request["record"]["owner_token"]

    case safely(fn -> resume_reply(token, request["instruction_ref"]) end) do
      :crashed -> {:error, "resume_failed"}
      result -> result
    end
  end

  # The resume counterpart of kill_reply/1: call and
  # shaping inside safely/1, the report's keys matched
  # explicitly, an unexpected report shape collapsing
  # to the plain failure. The token is a local of this
  # function and of the authorized clause — it appears
  # in no reply, record, or (via safely/1) crash
  # report.
  defp resume_reply(token, ref) do
    case KillControl.resume(token, instruction_ref: ref) do
      {:ok, %{scope: scope, killed: killed, durability: durability}}
      when is_atom(durability) ->
        {:reply,
         %{
           "ok" => true,
           "action" => "goldrush_resume",
           "instruction_ref" => ref,
           "scope" => scope,
           "killed" => killed,
           "durability" => Atom.to_string(durability)
         }}

      {:ok, _unexpected_report} ->
        {:error, "resume_failed"}

      {:error, :unauthenticated} ->
        {:error, "unauthenticated"}

      {:error, {:still_fenced, _reason}} ->
        {:error, "still_fenced"}

      {:error, :audit_unavailable} ->
        {:error, "audit_unavailable"}

      {:error, :invalid_instruction_ref} ->
        {:error, "invalid_instruction_ref"}

      {:error, _reason} ->
        {:error, "resume_failed"}
    end
  end

  # The goldrush handlers run inside this server,
  # whose crash report would carry the request — and
  # the resume request carries the owner token. The
  # handlers wrap their whole reply construction
  # (control call and report shaping alike) in this:
  # any raise or exit collapses to a plain failure
  # value, so the token can never ride a crash report
  # out of these two actions.
  defp safely(fun) do
    fun.()
  rescue
    _error -> :crashed
  catch
    _kind, _reason -> :crashed
  end

  defp merge_exception_records_verified(hash) do
    case Log.read_snapshot() do
      nil ->
        {:error, "merge_exception_audit_unavailable"}

      snapshot ->
        # Entries come from the verification pass
        # itself (verify_snapshot_entries) — there is
        # no second read for a substitution to slip
        # into, and a post-barrier truncation fails
        # the verification outright.
        case Log.verify_snapshot_entries(snapshot) do
          {:ok, _info, verified_entries} ->
            entries =
              verified_entries
              |> Enum.filter(
                &(&1["type"] in [
                    "merge_exception_claimed",
                    "merge_exception_consumed",
                    "merge_exception_claim_orphaned"
                  ])
              )
              |> Enum.map(fn entry ->
                payload = entry["payload"] || %{}

                if payload["envelope_hash"] == hash do
                  kind =
                    case entry["type"] do
                      "merge_exception_claimed" -> "claimed"
                      "merge_exception_consumed" -> "consumed"
                      "merge_exception_claim_orphaned" -> "claim_orphaned"
                    end

                  %{
                    "kind" => kind,
                    "parent_sha" => payload["parent_sha"],
                    "seq" => entry["seq"]
                  }
                end
              end)
              |> Enum.reject(&is_nil/1)

            {:ok, entries}

          {:error, _reason} ->
            {:error, "merge_exception_audit_unverified"}
        end
    end
  end

  defp policy_decision_recorded?(decision_id) do
    Log.entries_between()
    |> Enum.any?(fn entry ->
      entry["type"] == "envelope_policy_decision" and
        get_in(entry, ["payload", "decision_id"]) == decision_id
    end)
  end

  defp ruling_recorded?(ruling_id) do
    Log.entries_between()
    |> Enum.any?(fn entry ->
      entry["type"] == "jay_ruling_recorded" and
        get_in(entry, ["payload", "id"]) == ruling_id
    end)
  end

  defp authorized(%{"action" => action} = request, state) do
    {:execute, action,
     %{
       run_once: state.run_once_fun,
       shutdown: state.shutdown_fun,
       raise_ceiling: state.raise_ceiling_fun,
       check_budget: state.check_budget_fun,
       request: request
     }}
  end

  defp prune_nonces(nonces, now) do
    Map.reject(nonces, fn {_nonce, expires_at} -> expires_at < now end)
  end

  # Trapping exits (for terminate/2) must not turn a dead
  # acceptor into a deaf server: its exit stops this process
  # so the supervisor restarts the pair. The parent's exit is
  # handled by GenServer itself and never arrives here.
  @impl true
  def handle_info({:EXIT, pid, reason}, %{acceptor: pid} = state) do
    {:stop, if(reason == :normal, do: :acceptor_exited, else: reason), state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    :gen_tcp.close(state.listen_socket)

    # Only the socket this process bound: a replacement file
    # (another daemon's socket, a regular file) at the path is
    # never deleted. The parent directory is not group/other-
    # writable, so the check-then-remove window is the fleet
    # user's own.
    case File.lstat(state.socket_path) do
      {:ok, %File.Stat{type: :other} = stat} ->
        if socket_identity(stat) == state.socket_identity,
          do: File.rm(state.socket_path),
          else: :ok

      _other ->
        :ok
    end

    :ok
  end

  # ------------------------------------------------------------------
  # Actions (connection process; whitelisted fields only)
  # ------------------------------------------------------------------

  defp execute("status", _funs), do: status()

  defp execute("run_once", funs) do
    report = funs.run_once.()

    cycles =
      Map.new(Map.get(report, :cycles) || %{}, fn {node_id, result} ->
        {to_string(node_id), cycle_summary(result)}
      end)

    %{
      "ok" => true,
      "action" => "run_once",
      "global_stop" => Map.get(report, :global_stop, false) == true,
      "spawned" => string_list(Map.get(report, :spawned)),
      "already_live" => string_list(Map.get(report, :already_live)),
      "spawn_error_nodes" => report |> Map.get(:spawn_errors, %{}) |> Map.keys() |> string_list(),
      "cycles" => cycles,
      "cycles_ok" => Enum.count(cycles, fn {_id, c} -> c["outcome"] == "ok" end),
      "cycles_error" => Enum.count(cycles, fn {_id, c} -> c["outcome"] != "ok" end),
      "interventions" => integer_or_nil(Map.get(report, :interventions))
    }
  rescue
    _exception -> error_response("unavailable")
  catch
    :exit, _reason -> error_response("unavailable")
  end

  defp execute("raise_ceiling", funs) do
    case funs.raise_ceiling.(funs.request["amount"], funs.request["instruction_ref"]) do
      {:ok, balance} ->
        %{
          "ok" => true,
          "action" => "raise_ceiling",
          "instruction_ref" => funs.request["instruction_ref"],
          "delta" => funs.request["amount"],
          "budget_id" => balance[:budget_id],
          "day" => balance[:day],
          "token_ceiling" => balance[:token_ceiling],
          "tokens_spent" => balance[:tokens_spent],
          "tokens_remaining" => balance[:tokens_remaining],
          "coder_tasks_spent" => balance[:coder_tasks_spent],
          "coder_task_cap" => balance[:coder_task_cap],
          "auto_coder_max" => balance[:auto_coder_max]
        }

      {:error, reason} ->
        %{"ok" => false, "error" => "raise_refused", "reason" => to_string(reason)}
    end
  rescue
    _exception -> error_response("unavailable")
  catch
    :exit, _reason -> error_response("unavailable")
  end

  defp execute("check_budget", funs) do
    case funs.check_budget.(funs.request["amount"]) do
      {:ok, balance} ->
        check_budget_response(true, balance)

      {:error, reason, balance} ->
        balance
        |> check_budget_response(false)
        |> Map.put("error", to_string(reason))

      {:error, reason} ->
        %{"ok" => false, "error" => to_string(reason)}
    end
  rescue
    _exception -> error_response("unavailable")
  catch
    :exit, _reason -> error_response("unavailable")
  end

  defp check_budget_response(ok, balance) do
    %{
      "ok" => ok,
      "action" => "check_budget",
      "budget_id" => balance[:budget_id],
      "day" => balance[:day],
      "tokens_checked" => balance[:tokens_checked],
      "sufficient" => balance[:sufficient] == true,
      "auto_raised_delta" => balance[:auto_raised_delta] || 0,
      "auto_ceiling_max_tokens" => balance[:auto_ceiling_max_tokens],
      "token_ceiling" => balance[:token_ceiling],
      "tokens_spent" => balance[:tokens_spent],
      "tokens_reserved" => balance[:tokens_reserved],
      "tokens_remaining" => balance[:tokens_remaining],
      "coder_tasks_spent" => balance[:coder_tasks_spent],
      "coder_tasks_remaining" => balance[:coder_tasks_remaining],
      "coder_task_cap" => balance[:coder_task_cap]
    }
  end

  defp execute("shutdown", funs) do
    {%{"ok" => true, "action" => "shutdown", "pid" => os_pid()}, funs.shutdown}
  end

  defp default_shutdown do
    spawn(fn ->
      Process.sleep(100)
      System.stop(0)
    end)

    :ok
  end

  # Everything the old RPC verification printed, whitelisted:
  # enabled booleans only (admission/trust config can hold
  # clients and credentials — never dumped), intake owner/
  # modes/producing (that config holds no token; the fields
  # are still named one by one), stop state, chain summary.
  defp status do
    intake = Application.get_env(:cybernetic, Intake, [])

    %{
      "ok" => true,
      "action" => "status",
      "pid" => os_pid(),
      "distribution_alive" => Node.alive?(),
      "fleet" => fleet_summary(),
      "repo_running" => Process.whereis(Cybernetic.Repo) != nil,
      "stopped" => Intake.stopped?(),
      "admission_enabled" => enabled?(:admission),
      "trust_loop_enabled" => enabled?(:trust_loop),
      "github_mcp_enabled" => enabled?(:github_mcp),
      "amqp_enabled" => enabled?(:amqp),
      "intake" => %{
        "owner" => string_or_nil(intake[:owner]),
        "producing_repos" => string_list(intake[:producing_repos] || []),
        "accept_modes" => accept_modes(intake[:accept_modes] || [])
      },
      "audit_chain" => chain_summary(),
      "goldrush_fence_health" => fence_health()
    }
  rescue
    _exception -> error_response("unavailable")
  catch
    :exit, _reason -> error_response("unavailable")
  end

  # Read-only GoldRush fence health (asy3 fence-health leg):
  # the widening ledger's published state folded by
  # Cybernetic.Goldrush.FenceHealth — per-scope killed /
  # fenced / recovery debts outstanding, so a re-accrued
  # debt surfaces here as a named anomaly instead of at the
  # next failed resume. Observational only: one read-only
  # ledger call, no writes, no audit record. A ledger that
  # does not answer reports "unavailable", never a
  # fabricated clean bill, and never fails the status reply.
  # The rescue/catch here is a deliberate backstop behind
  # FenceHealth.report/1's own hardening (which already
  # converts every failure into the error tuple): no test
  # exercises this clause directly, by design — it exists
  # so a future defect in the readout still cannot reach
  # the status reply.
  defp fence_health do
    case Cybernetic.Goldrush.FenceHealth.report() do
      {:ok, health} -> health
      {:error, _reason} -> %{"state" => "unavailable"}
    end
  rescue
    _exception -> %{"state" => "unavailable"}
  catch
    :exit, _reason -> %{"state" => "unavailable"}
  end

  defp fleet_summary do
    if Process.whereis(Fleet) == nil do
      %{"state" => "not_running"}
    else
      status = Fleet.status(1_000)

      %{
        "state" => "running",
        "nodes" =>
          Enum.map(status.nodes, fn node ->
            %{
              "node_id" => to_string(node.node_id),
              "live" => node.live == true,
              "halted" => Map.get(node, :halted) == true
            }
          end),
        "interval_ms" =>
          if(is_integer(status.interval_ms), do: status.interval_ms, else: "manual"),
        "pass_running" => status.pass_running == true
      }
    end
  catch
    # A synchronous run_once pass holds the Fleet process;
    # status says so instead of timing the client out.
    :exit, _reason -> %{"state" => "busy_or_unavailable"}
  end

  defp chain_summary do
    case Log.verify_chain() do
      {:ok, info} ->
        %{
          "ok" => true,
          "files" => integer_or_nil(info[:files]),
          "entries" => integer_or_nil(info[:entries]),
          "anchors" => integer_or_nil(info[:anchors])
        }

      {:error, %{} = detail} ->
        # Reason and seq only: verify details can carry file
        # paths and raw line content.
        %{
          "ok" => false,
          "reason" => detail[:reason] |> to_string_or_nil(),
          "seq" => integer_or_nil(detail[:seq])
        }

      _other ->
        %{"ok" => false, "reason" => "unavailable"}
    end
  catch
    :exit, _reason -> %{"ok" => false, "reason" => "unavailable"}
  end

  defp cycle_summary({:ok, %{} = report}) do
    %{
      "outcome" => "ok",
      "cycle" => integer_or_nil(report[:cycle]),
      "new_items" => integer_or_nil(report[:new_items]),
      "admitted" => integer_or_nil(report[:admitted]),
      "denied" => integer_or_nil(report[:denied]),
      "eligible" => integer_or_nil(report[:eligible]),
      "gated" => integer_or_nil(report[:gated]),
      "gate_reasons" => gate_reason_summary(report[:gate_reasons]),
      "gate_reasons_truncated" => gate_reasons_truncated(report[:gate_reasons])
    }
  end

  defp cycle_summary({:error, reason}) when is_atom(reason),
    do: %{"outcome" => "error", "reason" => Atom.to_string(reason)}

  defp cycle_summary(_other), do: %{"outcome" => "error", "reason" => "error"}

  # The cycle report's per-item gate reasons, carried
  # into the control summary in the audit record's shape:
  # known fields only, closed vocabularies for reason/
  # disposition/filter/seen-state/mode, bounded strings
  # elsewhere, and a hard cap — the control reply is one
  # line with a client packet limit, and a first poll can
  # gate up to the feed's per-node item ceiling. The
  # audit cycle record carries the full uncapped list;
  # the summary counts what it truncated. Anything
  # malformed drops rather than riding the summary raw.
  @gate_reasons_cap 50
  @gate_reason_vocab ~w(admission_disabled global_stop discovery_failed
                        prior_disposition_not_revived seen_version_recorded
                        prior_trigger_undecided disposition_not_positive
                        category_repo_mismatch category_malformed category_not_auto)
  @disposition_vocab ~w(would_accept accepted ignored_filtered deferred_to_backstop
                        duplicate unavailable)
  @filter_reason_vocab ~w(global_stop self_originated sender_not_owner repo_not_in_fleet
                          category_off rule_outside_envelope)
  @seen_state_vocab ~w(terminal dead_lettered attempted trigger_recorded)
  @accept_mode_vocab ~w(observe auto off)

  defp gate_reasons_truncated(entries) when is_list(entries),
    do: max(length(entries) - @gate_reasons_cap, 0)

  defp gate_reasons_truncated(_other), do: 0

  defp gate_reason_summary(entries) when is_list(entries) do
    entries
    |> Enum.take(@gate_reasons_cap)
    |> Enum.flat_map(fn
      %{} = entry ->
        if entry[:reason] in @gate_reason_vocab do
          [
            %{
              "item_id" => bounded_string(entry[:item_id]),
              "item_version" => bounded_string(entry[:item_version]),
              "number" => integer_or_nil(entry[:number]),
              "reason" => entry[:reason],
              "disposition" => vocab_or_nil(entry[:disposition], @disposition_vocab),
              "filter_reason" => vocab_or_nil(entry[:filter_reason], @filter_reason_vocab),
              "seen_state" => vocab_or_nil(entry[:seen_state], @seen_state_vocab),
              "category" =>
                case entry[:category] do
                  %{repo: repo, kind: kind} when is_binary(repo) and is_binary(kind) ->
                    %{"repo" => bounded_string(repo), "kind" => bounded_string(kind)}

                  _other ->
                    nil
                end,
              "accept_mode" => vocab_or_nil(entry[:accept_mode], @accept_mode_vocab),
              "trigger_id" => bounded_string(entry[:trigger_id]),
              "prior_disposition" => entry[:prior_disposition] == true
            }
          ]
        else
          []
        end

      _other ->
        []
    end)
  end

  defp gate_reason_summary(_other), do: []

  defp vocab_or_nil(value, vocab), do: if(value in vocab, do: value)

  defp bounded_string(value) when is_binary(value),
    do: value |> String.replace(["\n", "\r"], " ") |> String.slice(0, 300)

  defp bounded_string(_other), do: nil

  defp accept_modes(modes) do
    Enum.flat_map(modes, fn
      {repo, kind, mode} when is_binary(repo) and is_atom(kind) and is_atom(mode) ->
        [%{"repo" => repo, "kind" => Atom.to_string(kind), "mode" => Atom.to_string(mode)}]

      _other ->
        []
    end)
  end

  defp enabled?(key) do
    :cybernetic |> Application.get_env(key, []) |> Keyword.get(:enabled, false) == true
  end

  defp os_pid do
    case Integer.parse(System.pid()) do
      {pid, ""} -> pid
      _other -> nil
    end
  end

  defp string_list(list) when is_list(list),
    do: list |> Enum.filter(&is_binary/1) |> Enum.sort()

  defp string_list(_other), do: []

  defp string_or_nil(value) when is_binary(value), do: value
  defp string_or_nil(_other), do: nil

  defp to_string_or_nil(value) when is_atom(value) and not is_nil(value),
    do: Atom.to_string(value)

  defp to_string_or_nil(_other), do: nil

  defp integer_or_nil(value) when is_integer(value), do: value
  defp integer_or_nil(_other), do: nil

  defp error_response(code), do: %{"ok" => false, "error" => code}
end
