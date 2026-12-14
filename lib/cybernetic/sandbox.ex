defmodule Cybernetic.Sandbox do
  @moduledoc """
  Sandbox behaviour: the single Elixir API through which the control
  plane runs a named check against a task snapshot.

  Slice-1 contract (cust-a1), carried into the fleet tree for slice 2
  (Podman adapter). A check is identified by **name only** — the caller
  never supplies a shell string, argv, or command line. The adapter
  resolves the name to host-configured argv itself. There is **no
  fallback path in code**: when no real sandbox adapter is available
  the gate fails closed with `{:error, :sandbox_unavailable}`.

  Front door: `run_check/3` validates the check name and the limits,
  then dispatches to the configured adapter
  (`config :cybernetic, :sandbox_adapter`, default
  `Cybernetic.Sandbox.Noop`). Invalid input is refused, never clamped.

  ## Ratified contract (integration, 2026-12-12)

  This is the kit's single `Cybernetic.Sandbox` definition. The
  slice-1 contract (cust-a1: limits keys, receipt required keys,
  `run_check/3`, fail-closed default) is ratified together with the
  slice-2 extensions: the receipt type gains optional keys
  (`limits_requested`, `limits_verified`, `hash_provenance`,
  `cleanup`, `host_proof`, `mode`) so a real adapter can distinguish
  requested limits from limits verified in `podman inspect`, state
  hash provenance, and record cleanup outcome. The slice-1 required
  keys are unchanged. Errors after a container has been created may
  return `{:error, {reason, details}}` where `details.cleanup`
  records the cleanup outcome; pre-creation refusals stay
  `{:error, atom}`.

  Start-outcome semantics (Opus High H2, 2026-12-12), Podman
  adapter: `{:ok, receipt}` means the check provably ran and
  exited 0 — a receipt's `exit_status` is therefore 0, and
  `host_proof` never rides a failed or unproven run. A workload
  that ran and exited non-zero returns
  `{:error, {:check_failed, details}}`; a container that never
  started returns `{:error, {:container_start_failed, details}}`;
  a run that cannot be proven either way returns
  `{:error, {:container_run_unverified, details}}`. Details carry
  `cleanup`, `container`, `check_name`, `exit_status`, and
  `output_hash`, never `host_proof` or `limits_verified`. Callers
  must not treat any non-zero or unproven outcome as a completed
  check. (The gated, unproven microVM adapter still returns a
  guest-exit receipt with `host_proof: :unproven_microvm_self_host`;
  aligning it is a separate, sequential decision — it is inert
  and carries no proven label.) Divergent behaviour definitions carried by other
  slice copies (different limits keys and receipt shapes) were not
  adopted: they are incompatible with the host-proven adapter and
  with each other. See the integration notes
  (`vaos-fleet-rebuild/INTEGRATION-2026-12-12/`) for the decision
  record.
  """

  @typedoc "Name of a host-configured check, e.g. `:mix_test`. Never a command."
  @type check_name :: atom() | String.t()

  @typedoc "Opaque reference to the task snapshot the check runs against."
  @type snapshot_ref :: term()

  @typedoc "Resource limits applied to one check run."
  @type limits :: %{
          optional(:timeout_ms) => pos_integer(),
          optional(:max_memory_bytes) => pos_integer(),
          optional(:max_cpu_ms) => pos_integer(),
          optional(:max_output_bytes) => pos_integer()
        }

  @typedoc """
  Receipt returned by a real adapter on a completed check run.
  For the Podman adapter a receipt means the check provably ran
  and exited 0; non-zero, never-started, and unproven outcomes
  are `{:error, {reason, details}}`, never receipts (H2).
  """
  @type receipt :: %{
          optional(:output_hash) => String.t(),
          optional(:limits_requested) => limits(),
          optional(:limits_verified) => map(),
          optional(:hash_provenance) => atom(),
          optional(:cleanup) => map(),
          optional(:host_proof) => atom(),
          optional(:mode) => atom(),
          check_name: check_name(),
          exit_status: integer(),
          limits_applied: limits(),
          snapshot_hash: String.t(),
          image_digest: String.t() | nil,
          started_at: DateTime.t(),
          finished_at: DateTime.t()
        }

  @limit_keys [:timeout_ms, :max_memory_bytes, :max_cpu_ms, :max_output_bytes]

  @doc "The callback every sandbox adapter must implement."
  @callback run_check(check_name(), snapshot_ref(), limits()) ::
              {:ok, receipt()} | {:error, atom() | {atom(), map()}}

  @doc """
  Runs a named check through the configured adapter. Invalid input is
  refused before any adapter is consulted. With the default
  (fail-closed) adapter the result is always
  `{:error, :sandbox_unavailable}`.
  """
  @spec run_check(check_name(), snapshot_ref(), limits()) ::
          {:ok, receipt()} | {:error, atom() | {atom(), map()}}
  def run_check(check_name, snapshot_ref, limits) do
    with :ok <- validate_check_name(check_name),
         {:ok, valid_limits} <- validate_limits(limits) do
      adapter().run_check(check_name, snapshot_ref, valid_limits)
    end
  end

  @doc "The configured sandbox adapter; defaults to the fail-closed Noop."
  @spec adapter() :: module()
  def adapter do
    Application.get_env(:cybernetic, :sandbox_adapter, Cybernetic.Sandbox.Noop)
  end

  @doc "Default limits applied when the caller omits a key."
  @spec default_limits() :: limits()
  def default_limits do
    %{
      timeout_ms: 60_000,
      max_memory_bytes: 512 * 1024 * 1024,
      max_cpu_ms: 60_000,
      max_output_bytes: 1 * 1024 * 1024
    }
  end

  @doc "Host ceiling: any limit above this is refused, never clamped."
  @spec max_limits() :: limits()
  def max_limits do
    %{
      timeout_ms: 600_000,
      max_memory_bytes: 4 * 1024 * 1024 * 1024,
      max_cpu_ms: 600_000,
      max_output_bytes: 16 * 1024 * 1024
    }
  end

  @doc """
  Validates a check name: an atom or string matching
  `^[a-z][a-z0-9_]{0,63}$`. Anything shaped like a command line,
  a path, or a shell fragment is refused.
  """
  @spec validate_check_name(check_name()) :: :ok | {:error, :invalid_check_name}
  def validate_check_name(name) when is_atom(name) and not is_nil(name) do
    validate_check_name(Atom.to_string(name))
  end

  def validate_check_name(name) when is_binary(name) do
    if Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, name) do
      :ok
    else
      {:error, :invalid_check_name}
    end
  end

  def validate_check_name(_), do: {:error, :invalid_check_name}

  @doc """
  Validates limits: a map with only known keys, each a positive
  integer no larger than the host ceiling. Missing keys are filled
  from `default_limits/0`. Unknown keys, non-maps, non-integers,
  non-positive and over-ceiling values return
  `{:error, :invalid_limits}`.
  """
  @spec validate_limits(term()) :: {:ok, limits()} | {:error, :invalid_limits}
  def validate_limits(limits) when is_map(limits) do
    max = max_limits()

    if Enum.all?(Map.keys(limits), &(&1 in @limit_keys)) and
         Enum.all?(limits, fn {key, value} ->
           is_integer(value) and value > 0 and value <= Map.fetch!(max, key)
         end) do
      {:ok, Map.merge(default_limits(), limits)}
    else
      {:error, :invalid_limits}
    end
  end

  def validate_limits(_), do: {:error, :invalid_limits}
end

defmodule Cybernetic.Sandbox.Noop do
  @moduledoc """
  Fail-closed sandbox adapter (also referred to as FailClosed).
  Always returns `{:error, :sandbox_unavailable}`; no host fallback.
  """

  @behaviour Cybernetic.Sandbox

  @impl Cybernetic.Sandbox
  @spec run_check(
          Cybernetic.Sandbox.check_name(),
          Cybernetic.Sandbox.snapshot_ref(),
          Cybernetic.Sandbox.limits()
        ) :: {:error, :sandbox_unavailable}
  def run_check(_check_name, _snapshot_ref, _limits) do
    {:error, :sandbox_unavailable}
  end
end

defmodule Cybernetic.Sandbox.FailClosed do
  @moduledoc "Alias name for the fail-closed adapter; delegates to Noop."

  @behaviour Cybernetic.Sandbox

  @impl Cybernetic.Sandbox
  @spec run_check(
          Cybernetic.Sandbox.check_name(),
          Cybernetic.Sandbox.snapshot_ref(),
          Cybernetic.Sandbox.limits()
        ) :: {:error, :sandbox_unavailable}
  def run_check(check_name, snapshot_ref, limits) do
    Cybernetic.Sandbox.Noop.run_check(check_name, snapshot_ref, limits)
  end
end
