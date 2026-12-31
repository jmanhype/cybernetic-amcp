defmodule Vaos.Ledger.Research.SandboxedExecutor do
  @moduledoc """
  Reference `Vaos.Ledger.Research.Executor` implementation wrapping
  `Vaos.Ledger.Research.CodeExecutor` (item #28).

  Fails closed:

    - `policy == nil` → `{:error, :policy_not_configured}`, code_fn is
      never invoked
    - unknown/invalid policy values → `{:error, _}`
    - `network: :allow` → `{:error, :network_allow_not_supported}`: this
      in-process executor cannot grant network access safely, so a policy
      it cannot honour is refused rather than silently downgraded.
      (`network: :deny` states the contract the host sandbox enforces at
      the OS level; see the Pipeline moduledoc security contract.)

  Enforced in-process: deadline (via CodeExecutor's monitored execution,
  which kills the process on timeout — item #20), raise/exit containment
  (item #20), and the output size cap (combined stdout+stderr).
  """

  @behaviour Vaos.Ledger.Research.Executor

  alias Vaos.Ledger.Research.CodeExecutor
  alias Vaos.Ledger.Research.Executor.Policy

  def execute(code, code_fn, policy), do: execute(code, code_fn, policy, [])

  @impl true
  def execute(_code, _code_fn, nil, _opts), do: {:error, :policy_not_configured}

  def execute(code, code_fn, %Policy{} = policy, opts) do
    with :ok <- validate_policy(policy) do
      exec_opts =
        opts
        |> Keyword.take([:work_dir, :step_id, :env])
        |> Keyword.put(:timeout_ms, policy.timeout_ms)

      case CodeExecutor.execute(code, code_fn, exec_opts) do
        {:ok, result} -> enforce_output_cap(result, policy)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def execute(_code, _code_fn, _other_policy, _opts), do: {:error, :invalid_policy}

  defp validate_policy(%Policy{network: :deny, timeout_ms: t, max_output_bytes: m})
       when is_integer(t) and t > 0 and is_integer(m) and m > 0,
       do: :ok

  defp validate_policy(%Policy{network: :allow}),
    do: {:error, :network_allow_not_supported}

  defp validate_policy(%Policy{}), do: {:error, :invalid_policy}

  defp enforce_output_cap(result, %Policy{max_output_bytes: max}) do
    size = byte_size(result.stdout || "") + byte_size(result.stderr || "")

    if size > max do
      {:error, {:output_limit_exceeded, size, max}}
    else
      {:ok, result}
    end
  end
end
