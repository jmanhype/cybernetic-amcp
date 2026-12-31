# STUB SIDECAR — NOT REAL WASMTIME. DO NOT CLAIM OTHERWISE.
#
# Disposable policy sidecar for Cybernetic.Policy.WasmSidecar. Reads ONE
# JSON envelope line on stdin, verifies the stub WASM module and evaluates
# its rule set with Cybernetic.Policy.WasmSidecar.StubVerifier (pure Elixir),
# prints ONE JSON verdict line on stdout, exits.
#
# Envelope: {"request": {...}, "module_b64": "...", "expected_hash": "..."}
# Verdict:  {"verdict": "allow"|"deny", "reasons": [...],
#            "policy_hash": "..."|null, "stub": true}
#
# This process has no filesystem / network / clock authority BY
# CONSTRUCTION ONLY — it is an ordinary OS process and the stub code
# simply never touches those facilities. A real Wasmtime sidecar must
# enforce that at the OS level. The caller kills this process after
# every decision (one sidecar per decision); a crash, timeout, or
# malformed line is a deny on the caller side.
#
# Run by the caller as: elixir -pa <code paths...> stub_sidecar.exs
# so Jason and the compiled StubVerifier are loadable. No other
# dependencies; no Mix, no config, no secrets.

alias Cybernetic.Policy.WasmSidecar.StubVerifier

line =
  case IO.read(:stdio, :line) do
    :eof -> nil
    other -> other
  end

result =
  case line do
    nil ->
      %{
        "verdict" => "deny",
        "reasons" => ["sidecar: no request on stdin"],
        "policy_hash" => nil,
        "stub" => true
      }

    _ ->
      case Jason.decode(String.trim(line)) do
        {:ok,
         %{"request" => request, "module_b64" => b64, "expected_hash" => expected}}
        when is_map(request) and is_binary(b64) ->
          with {:ok, module} <- Base.decode64(b64),
               {:ok, %{hash: hash, rules: rules}} <-
                 StubVerifier.verify_module(module, expected_hash: expected),
               {verdict, reasons} <- StubVerifier.evaluate(rules, request) do
            %{
              "verdict" => Atom.to_string(verdict),
              "reasons" => reasons,
              "policy_hash" => hash,
              "stub" => true
            }
          else
            {:error, reason} ->
              %{
                "verdict" => "deny",
                "reasons" => ["sidecar: #{inspect(reason)}"],
                "policy_hash" => expected,
                "stub" => true
              }

            :error ->
              %{
                "verdict" => "deny",
                "reasons" => ["sidecar: bad base64 module"],
                "policy_hash" => expected,
                "stub" => true
              }
          end

        _ ->
          %{
            "verdict" => "deny",
            "reasons" => ["sidecar: malformed envelope"],
            "policy_hash" => nil,
            "stub" => true
          }
      end
  end

IO.puts(Jason.encode!(result))
