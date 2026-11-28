defmodule Cybernetic.Edge.WASM.Behaviours.Validator do
  @moduledoc """
  Contract for stateful message validators.

  No implementation of this contract exists in the running system, and
  no message is executed in a WASM sandbox today: the WASM validator
  build was killed by ruling (Phase 3, IP-36) and the surviving gated
  start point (`Cybernetic.Edge.WASM.Validator.PortImpl`) implements
  `Cybernetic.Edge.WASM.Behaviour` instead. This contract is retained
  only as the shape a future stateful validator would implement if the
  flip condition in `Cybernetic.Edge.WASM.Validator`'s moduledoc is met.
  """

  @type message :: map()
  @type decision :: :ok | {:error, term()}

  @callback init(opts :: map()) :: {:ok, state :: term()}
  @callback validate(message(), state :: term()) :: {decision(), state :: term()}
end
