defmodule Vaos.Ledger.Research.Executor do
  @moduledoc """
  Behaviour for policy-bound code execution (item #28).

  An executor runs a `code_fn` callback under an explicit
  `Vaos.Ledger.Research.Executor.Policy`. Implementations MUST fail
  closed: when no policy is configured they return
  `{:error, :policy_not_configured}` and must not invoke the code_fn.

  Minimum guarantees an implementation must provide (verified by the host
  conformance suite in test/vaos/ledger/research/executor_conformance_test.exs):

    - deadline: execution is killed when the policy timeout elapses
    - raise containment: a raising/exiting code_fn yields `{:error, _}`,
      never crashes the caller
    - output cap: combined stdout+stderr larger than the policy's
      max_output_bytes is an error, not a silent truncation

  Network policy: `:deny` is the default and the only policy this library's
  own implementation accepts as enforceable-by-contract (actual network
  denial remains the host sandbox's job — see the Pipeline security
  contract). Unknown policy values fail closed.
  """

  alias Vaos.Ledger.Research.CodeExecutor

  @callback execute(
              code :: String.t(),
              code_fn :: CodeExecutor.code_fn(),
              policy :: Vaos.Ledger.Research.Executor.Policy.t() | nil,
              opts :: keyword()
            ) :: {:ok, CodeExecutor.exec_result()} | {:error, term()}
end

defmodule Vaos.Ledger.Research.Executor.Policy do
  @moduledoc """
  Typed execution policy for `Vaos.Ledger.Research.Executor` (item #28).
  """

  defstruct timeout_ms: 60_000,
            max_output_bytes: 1_048_576,
            network: :deny

  @type t :: %__MODULE__{
          timeout_ms: pos_integer(),
          max_output_bytes: pos_integer(),
          network: :deny | :allow
        }
end
