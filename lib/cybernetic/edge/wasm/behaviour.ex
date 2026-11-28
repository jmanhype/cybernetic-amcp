defmodule Cybernetic.Edge.WASM.Behaviour do
  @moduledoc """
  Contract for WASM validators used at the edge. Implementations must be pure
  and side-effect free, returning validation results with metadata.

  The only implementation is `Cybernetic.Edge.WASM.Validator.PortImpl`,
  gated on a `wasmtime` executable at compile time; with no runtime the
  facade fails closed (`{:error, :no_wasm_runtime}`). WASM validation is
  not a shipped capability (Phase 3, IP-36: build killed, claim dropped).
  """
  @callback load(module_bytes :: binary(), opts :: keyword) ::
              {:ok, term()} | {:error, term()}
  @callback validate(instance :: term(), message :: map(), opts :: keyword) ::
              {:ok, map()} | {:error, term()}
end
