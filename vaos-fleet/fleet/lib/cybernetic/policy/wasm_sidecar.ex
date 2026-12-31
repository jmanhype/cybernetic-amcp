defmodule Cybernetic.Policy.WasmSidecar do
  @moduledoc """
  WASM policy sidecar (#20). Decided plan: **policy in WASM, work in
  Podman** — this module is the small allow/deny policy layer only; it
  never runs customer work.

  `decide/2` verifies a signed, hash-pinned WASM policy module
  host-side (`StubVerifier.verify_binary/2`: structure, size, SHA-256
  pin, optional HMAC), then asks a disposable sidecar OS process for
  allow/deny + reasons. Every failure path denies; there is NO
  fallback to native DSL evaluation.

  ## Modes

  - `:stub` (default): pure-Elixir evaluator sidecar
    (`priv/policy_sidecar/stub_sidecar.exs`). Verdicts carry
    `stub?: true`. This is NOT Wasmtime execution.
  - `:wasm_node`: REAL WASM bytecode execution in a disposable
    Node/V8 sidecar (`priv/policy_sidecar/wasm_sidecar.js`), empty
    imports (importing modules rejected), one-page memory cap,
    caller deadline SIGKILLs a looping module. This is not Wasmtime
    and has no fuel metering — deadline+kill is the bound.
  - `:wasmtime`: denies — wasmtime is not in Ubuntu noble apt, not
    on this VM, and Z690 was unreachable 2026-12-12; no wasmtime
    adapter is claimed. `real_wasmtime_available?/0` reports PATH
    presence only.

  Coexistence: `Cybernetic.Intelligence.Policy.Runtime`'s `:wasm`
  backend still returns `{:error, :wasm_not_implemented}` (fail
  closed, untouched). This sidecar is the separate #20 path; wiring
  the runtime to it is an integration decision, not done here.

  ## Transport hardening

  Disposable `spawn_executable` Port per decision, never `sh -c`.
  Single monotonic deadline (slow-drip cannot extend it), child OS
  process SIGKILLed on timeout/oversize/abnormal exit, port monitor
  demonitored+flushed, full environment wipe with allowlist PATH,
  canonical JSON on the wire. `:sidecar_executable`/`:sidecar_args`
  overrides are rejected unless
  `Application.get_env(:cybernetic, :allow_wasm_sidecar_override)`
  is `true` (test-only), and partial overrides are always rejected.
  """

  alias Cybernetic.Policy.WasmSidecar.StubVerifier

  @default_timeout_ms 30_000
  @default_max_bytes 65_536

  @type verdict_map :: %{
          verdict: :allow | :deny,
          reasons: [String.t()],
          policy_hash: String.t() | nil,
          stub?: boolean()
        }

  def default_timeout_ms, do: @default_timeout_ms

  @spec real_wasmtime_available?() :: boolean()
  def real_wasmtime_available?, do: System.find_executable("wasmtime") != nil

  @doc "Canonical JSON: sorted string keys recursively. Raises on structs/collisions."
  @spec canonical_json(term()) :: String.t()
  def canonical_json(term) do
    case normalize(term) do
      {:ok, normalized} -> encode_canonical(normalized)
      {:error, reason} -> raise ArgumentError, "invalid request: #{inspect(reason)}"
    end
  end

  def request_hash(request) do
    :crypto.hash(:sha256, canonical_json(request)) |> Base.encode16(case: :lower)
  end

  @spec decide(term(), term()) :: {:ok, verdict_map()}
  def decide(request, opts \\ [])

  def decide(request, opts) when is_map(request) and is_list(opts) do
    mode = if Keyword.keyword?(opts), do: Keyword.get(opts, :sidecar_mode, :stub), else: :invalid
    expected_hash = if Keyword.keyword?(opts), do: Keyword.get(opts, :expected_policy_hash)

    try do
      with {:ok, cfg} <- validate_opts(opts, mode),
           {:ok, normalized} <- normalize(request),
           {:ok, canonical} <- encode_request(normalized, cfg.max_request_bytes),
           {:ok, verified} <- verify(Keyword.get(opts, :module), opts, expected_hash),
           {:ok, envelope} <-
             build_envelope(canonical, Keyword.get(opts, :module), expected_hash),
           {:ok, response} <- run_sidecar(envelope, opts, cfg),
           {:ok, verdict} <- validate_response(response, expected_hash, mode) do
        {:ok, %{verdict | policy_hash: verified.hash, stub?: mode == :stub}}
      else
        {:error, reason} -> {:ok, deny(reason, expected_hash, mode)}
      end
    rescue
      _ -> {:ok, deny(:invalid_request, expected_hash, mode)}
    end
  end

  def decide(_request, _opts), do: {:ok, deny(:invalid_request, nil, :stub)}

  # --- opts validation (fail closed, Neon blocker 4) ---

  defp validate_opts(opts, mode) do
    timeout = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    max_req = Keyword.get(opts, :max_request_bytes, @default_max_bytes)
    max_resp = Keyword.get(opts, :max_response_bytes, @default_max_bytes)

    cond do
      not Keyword.keyword?(opts) -> {:error, :invalid_opts}
      mode not in [:stub, :wasm_node, :wasmtime] -> {:error, :invalid_opts}
      not pos_int?(timeout) -> {:error, :invalid_opts}
      not pos_int?(max_req) -> {:error, :invalid_opts}
      not pos_int?(max_resp) -> {:error, :invalid_opts}
      true -> {:ok, %{timeout_ms: timeout, max_request_bytes: max_req, max_response_bytes: max_resp, mode: mode}}
    end
  end

  defp pos_int?(v), do: is_integer(v) and v > 0

  # --- request normalization: reject structs + key collisions ---

  defp normalize(map) when is_struct(map), do: {:error, :invalid_request}

  defp normalize(map) when is_map(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      key = key_string(k)

      cond do
        is_nil(key) -> {:halt, {:error, :invalid_request}}
        Map.has_key?(acc, key) -> {:halt, {:error, :invalid_request}}
        true ->
          case normalize(v) do
            {:ok, nv} -> {:cont, {:ok, Map.put(acc, key, nv)}}
            error -> {:halt, error}
          end
      end
    end)
  end

  defp normalize(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn v, {:ok, acc} ->
      case normalize(v) do
        {:ok, nv} -> {:cont, {:ok, acc ++ [nv]}}
        error -> {:halt, error}
      end
    end)
  end

  defp normalize(v) when is_binary(v) or is_number(v) or is_boolean(v) or is_nil(v),
    do: {:ok, v}

  defp normalize(_), do: {:error, :invalid_request}

  defp key_string(k) when is_atom(k) and not is_boolean(k) and not is_nil(k),
    do: Atom.to_string(k)

  defp key_string(k) when is_binary(k), do: k
  defp key_string(_), do: nil

  defp encode_request(normalized, max_bytes) do
    canonical = encode_canonical(normalized)
    if byte_size(canonical) <= max_bytes, do: {:ok, canonical}, else: {:error, :request_too_large}
  end

  defp encode_canonical(map) when is_map(map) do
    inner =
      map
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(",", fn {k, v} -> Jason.encode!(k) <> ":" <> encode_canonical(v) end)

    "{" <> inner <> "}"
  end

  defp encode_canonical(list) when is_list(list),
    do: "[" <> Enum.map_join(list, ",", &encode_canonical/1) <> "]"

  defp encode_canonical(other), do: Jason.encode!(other)

  # --- verification (host-side binary only; stub parsing in sidecar) ---

  defp verify(nil, _opts, _hash), do: {:error, :no_module}

  defp verify(module, opts, expected_hash) do
    verify_opts =
      opts
      |> Keyword.take([:hmac_key, :signature, :require_signature])
      |> Keyword.put(:expected_hash, expected_hash)

    StubVerifier.verify_binary(module, verify_opts)
  end

  defp build_envelope(canonical_request, module, expected_hash) do
    # Canonical JSON on the wire: request embedded as canonical bytes.
    envelope =
      ~s({"expected_hash":) <>
        Jason.encode!(expected_hash) <>
        ~s(,"module_b64":) <>
        Jason.encode!(Base.encode64(module)) <>
        ~s(,"request":) <> canonical_request <> "}"

    {:ok, envelope}
  rescue
    _ -> {:error, :invalid_request}
  end

  # --- sidecar transport ---

  defp run_sidecar(envelope, opts, cfg) do
    with {:ok, executable, args} <- sidecar_command(opts, cfg.mode),
         {:ok, port, os_pid} <- spawn_sidecar(executable, args) do
      talk_to_sidecar(port, os_pid, envelope, cfg)
    end
  end

  defp sidecar_command(opts, mode) do
    exe = Keyword.get(opts, :sidecar_executable)
    args = Keyword.get(opts, :sidecar_args)

    cond do
      is_nil(exe) and is_nil(args) ->
        default_command(mode)

      is_nil(exe) or is_nil(args) ->
        {:error, :invalid_sidecar_override}

      not override_allowed?() ->
        {:error, :sidecar_override_forbidden}

      not (is_binary(exe) and Path.type(exe) == :absolute and is_list(args) and Enum.all?(args, &is_binary/1)) ->
        {:error, :invalid_sidecar_override}

      true ->
        {:ok, exe, args}
    end
  end

  defp override_allowed?,
    do: Application.get_env(:cybernetic, :allow_wasm_sidecar_override, false) == true

  defp default_command(:wasmtime) do
    if real_wasmtime_available?(),
      do: {:error, :wasmtime_adapter_not_implemented},
      else: {:error, :wasmtime_unavailable}
  end

  defp default_command(:wasm_node) do
    case System.find_executable("node") do
      nil -> {:error, :node_unavailable}
      node -> {:ok, node, [Path.join([sidecar_priv(), "wasm_sidecar.js"])]}
    end
  end

  defp sidecar_priv do
    :code.priv_dir(:cybernetic) |> to_string() |> Path.join("policy_sidecar")
  end

  defp default_command(:stub) do
    case System.find_executable("elixir") do
      nil ->
        {:error, :sidecar_unavailable}

      elixir ->
        pa_args = :code.get_path() |> Enum.flat_map(fn p -> ["-pa", to_string(p)] end)
        {:ok, elixir, pa_args ++ [sidecar_script_path()]}
    end
  end

  defp sidecar_script_path, do: Path.join(sidecar_priv(), "stub_sidecar.exs")

  defp spawn_sidecar(executable, args) do
    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        args: args,
        env: minimal_env(executable)
      ])

    # Unlink: a broken-pipe port exit must not kill the caller (Opus M1).
    Process.unlink(port)

    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    {:ok, port, os_pid}
  rescue
    ArgumentError -> {:error, :sidecar_unavailable}
    ErlangError -> {:error, :sidecar_unavailable}
  end

  @doc """
  Full environment wipe + allowlist PATH (Neon blocker 5): every
  inherited variable is explicitly unset; PATH is `/usr/bin:/bin`
  plus the sidecar executable's own directory.
  """
  @spec minimal_env(String.t()) :: [{charlist(), charlist() | false}]
  def minimal_env(executable \\ "/usr/bin/elixir") do
    wipe = Enum.map(System.get_env(), fn {k, _} -> {String.to_charlist(k), false} end)
    otp_bin = Path.join(to_string(:code.root_dir()), "bin")
    path = Path.dirname(executable) <> ":" <> otp_bin <> ":/usr/bin:/bin"
    wipe ++ [{~c"PATH", String.to_charlist(path)}]
  end

  defp talk_to_sidecar(port, os_pid, envelope, cfg) do
    ref = Port.monitor(port)
    deadline = System.monotonic_time(:millisecond) + cfg.timeout_ms

    {exited?, result} =
      try do
        Port.command(port, envelope <> "\n")
        collect_response(port, ref, deadline, cfg.max_response_bytes, "")
      rescue
        ArgumentError -> {true, {:error, :sidecar_crash}}
      end

    cleanup(port, ref, os_pid, exited?)
    result
  end

  # Disposable child: close first (no EPIPE into caller), SIGKILL only
  # if exit_status was not already received (no recycled-PID kill),
  # demonitor+flush incl. EXIT messages.
  defp cleanup(port, ref, os_pid, exited?) do
    safe_close(port)
    unless exited?, do: kill_os_pid(os_pid)
    Port.demonitor(ref, [:flush])
    flush_port_messages(port)
  end

  defp kill_os_pid(nil), do: :ok

  defp kill_os_pid(pid) when is_integer(pid) do
    case System.find_executable("kill") do
      nil ->
        :ok

      kill ->
        try do
          p = Port.open({:spawn_executable, kill}, [:exit_status, args: ["-KILL", Integer.to_string(pid)]])
          Process.unlink(p)
          receive do {^p, {:exit_status, _}} -> :ok after 1_000 -> safe_close(p) end
          flush_port_messages(p)
        rescue
          _ -> :ok
        end
    end
  end

  defp safe_close(port) do
    Port.close(port)
  rescue
    ArgumentError -> :ok
  end

  defp flush_port_messages(port) do
    receive do
      {^port, _} -> flush_port_messages(port)
      {:DOWN, _, :port, ^port, _} -> flush_port_messages(port)
      {:EXIT, ^port, _} -> flush_port_messages(port)
    after
      0 -> :ok
    end
  end

  defp collect_response(port, ref, deadline, max_bytes, acc) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} ->
        acc = acc <> data

        cond do
          byte_size(acc) > max_bytes -> {false, {:error, :response_too_large}}
          String.contains?(acc, "\n") -> {false, {:ok, acc |> String.split("\n", parts: 2) |> hd()}}
          true -> collect_response(port, ref, deadline, max_bytes, acc)
        end

      {^port, {:exit_status, 0}} ->
        if String.trim(acc) != "",
          do: {true, {:ok, String.trim(acc)}},
          else: {true, {:error, :sidecar_crash}}

      {^port, {:exit_status, _}} ->
        {true, {:error, :sidecar_crash}}

      {:DOWN, ^ref, :port, ^port, _} ->
        {true, {:error, :sidecar_crash}}
    after
      remaining -> {false, {:error, :timeout}}
    end
  end

  # --- response validation ---

  defp validate_response(line, expected_hash, mode) do
    case Jason.decode(line) do
      {:ok, %{"verdict" => verdict, "reasons" => reasons, "policy_hash" => policy_hash} = resp}
      when verdict in ["allow", "deny"] and is_list(reasons) ->
        cond do
          policy_hash != expected_hash -> {:error, :policy_hash_mismatch}
          length(reasons) > 32 or not Enum.all?(reasons, &(is_binary(&1) and byte_size(&1) <= 512)) -> {:error, :bad_response}
          Map.get(resp, "stub") != (mode == :stub) -> {:error, :bad_response}
          true -> {:ok, %{verdict: String.to_existing_atom(verdict), reasons: reasons, policy_hash: policy_hash, stub?: mode == :stub}}
        end

      _ ->
        {:error, :bad_response}
    end
  end

  defp deny(reason, policy_hash, mode) do
    %{
      verdict: :deny,
      reasons: ["deny: #{inspect(reason)}"],
      policy_hash: if(is_binary(policy_hash), do: policy_hash, else: nil),
      stub?: mode == :stub
    }
  end
end
