defmodule Cybernetic.Edge.WASM.Validator do
  @moduledoc """
  Edge WASM validator facade — fail-closed.

  The implementation is selected **at compile time**. The only
  implementation is `Cybernetic.Edge.WASM.Validator.PortImpl`, selected
  when a `wasmtime` executable is present at compile time; installing
  `wasmtime` after compilation changes nothing until a recompile. With
  no runtime available, `load/2` and `validate/3` return
  `{:error, :no_wasm_runtime}` — validation never silently succeeds.

  WASM validation is **not a shipped capability** of this system: there
  is no WASM compiler, no `.wasm` validator artifact, and no caller of
  this facade in the running system. The WASM validator build was
  killed by ruling (Phase 3, IP-36) and its claim dropped. `PortImpl`
  is kept as the single standing start point if a future ruling funds
  all three flip conditions: a named consumer, a runtime present in
  the deployment, and one real `.wasm` artifact produced by a named
  compiler.

  Default export expected in WASM: `(func (export "validate") (param i32 i32) (result i32))`
  where the param pair points to a UTF-8 JSON slice of the message; return 0 = ok, nonzero = error.
  """
  @behaviour Cybernetic.Edge.WASM.Behaviour
  require Logger

  @telemetry [:cybernetic, :edge, :wasm, :validate]
  @default_limits [fuel: 5_000_000, timeout_ms: 50, max_memory_pages: 64]

  # Cache the implementation selection (compile time — see moduledoc).
  @implementation (cond do
                     System.find_executable("wasmtime") != nil ->
                       Cybernetic.Edge.WASM.Validator.PortImpl

                     true ->
                       nil
                   end)

  @impl true
  def load(bytes, opts \\ []) when is_binary(bytes) do
    case @implementation do
      nil -> {:error, :no_wasm_runtime}
      impl -> impl.load(bytes, Keyword.merge(@default_limits, opts))
    end
  end

  @impl true
  def validate(instance, message, opts \\ []) when is_map(message) do
    case @implementation do
      nil ->
        {:error, :no_wasm_runtime}

      impl ->
        start = System.monotonic_time()
        :telemetry.execute(@telemetry ++ [:start], %{count: 1}, %{opts: opts})

        # Merge defaults first, then user opts override
        res = impl.validate(instance, message, Keyword.merge(@default_limits, opts))

        :telemetry.execute(
          @telemetry ++ [:stop],
          %{duration: System.monotonic_time() - start},
          %{result: if(is_tuple(res), do: elem(res, 0), else: :unknown)}
        )

        res
    end
  rescue
    e ->
      :telemetry.execute(@telemetry ++ [:exception], %{count: 1}, %{error: e})
      {:error, {:exception, e}}
  end

  @doc """
  Returns the current WASM implementation selected at compile time,
  or `nil` when no runtime was available (the facade is fail-closed).
  """
  def implementation, do: @implementation
end
