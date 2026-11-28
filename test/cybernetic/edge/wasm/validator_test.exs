defmodule Cybernetic.Edge.WASMValidatorFailClosedTest do
  @moduledoc """
  Phase 3 (IP-36) special bars for the disarmed WASM validator facade.

  The WASM validator build was killed by ruling; the facade must fail
  closed. On this VM there is no `wasmtime` executable, so no
  implementation is selected at compile time and every call returns
  `{:error, :no_wasm_runtime}` — never a success shape.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Edge.WASM.Validator

  test "no implementation is selected without a runtime" do
    assert Validator.implementation() == nil
  end

  test "load/2 fails closed with no runtime — never an instance" do
    assert {:error, :no_wasm_runtime} = Validator.load(<<0, 0, 0>>, fuel: 10)
  end

  test "validate/3 fails closed with no runtime — never valid: true" do
    assert {:error, :no_wasm_runtime} = Validator.validate(:any_instance, %{"x" => 1})
  end

  test "the deleted implementations are gone" do
    refute Code.ensure_loaded?(Cybernetic.Edge.WASM.Validator.NoopImpl)
    refute Code.ensure_loaded?(Cybernetic.Edge.WASM.Validator.WasmexImpl)
    refute Code.ensure_loaded?(Cybernetic.Edge.WASM.ValidatorHost)
  end
end
