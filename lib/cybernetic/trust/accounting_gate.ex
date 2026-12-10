defmodule Cybernetic.Trust.AccountingGate do
  @moduledoc """
  The accounting-to-trust adapter: `Cybernetic.VSM.Node.Accounting`
  behind the trust loop's `budget_gate` seam.

  Accounting's gate returns `{:ok, gate_state}` or
  `{:error, reason, gate_state}`; the loop accepts exactly
  those shapes beside its plain `:ok | {:error, reason}`,
  and preserves a carried `gate_state` verbatim in the
  result, the action record, or the block -- so the
  disposition/audit record always states the count, cap,
  and day (or `known: false`) the decision was made
  against. This module is the thin translation, nothing
  more:

  - the worker kind is derived from the mandate the loop
    hands the callback, never from the request, so coder
    work cannot be presented to the gate as reviewer work;
  - an unknown accounting state stays unspendable -- the
    adapter never fabricates a ledger, a budget, or a
    zero balance;
  - this is a gate *check*. Reserving, metering, and
    settling remain the admission call site's transitions
    (see `Accounting`); a check alone consumes nothing, so
    wiring must still `reserve/2` at acceptance.

  Daily budget initialization is explicit here:
  `initialize_daily/1` is the `new/0` + first
  `install_budget/2` act for a node that has never had a
  ledger, and `install_daily/2` adds a new day's budget
  to a known ledger. Restore never calls either.
  """

  alias Cybernetic.VSM.Node.Accounting
  alias Cybernetic.VSM.Node.Mandate

  @type request :: %{
          required(:budget_id) => String.t(),
          required(:path) => :event | :backstop,
          required(:tokens) => pos_integer(),
          required(:at) => String.t(),
          optional(atom()) => term()
        }

  @type verdict :: {:ok, map()} | {:error, atom(), map()}

  @doc """
  Explicit first initialization: a known empty accounting
  ledger with one daily budget installed. Attrs are
  `Accounting.install_budget/2`'s (`:node_id`, `:day`,
  `:at`, optional caps). Never a restore fallback.
  """
  @spec initialize_daily(map()) ::
          {:ok, Accounting.ledger(), Accounting.audit_record()} | {:error, atom()}
  def initialize_daily(attrs) when is_map(attrs) do
    Accounting.install_budget(Accounting.new(), attrs)
  end

  @doc """
  Install a new day's budget on a known ledger. An unknown
  state is refused by accounting, unchanged.
  """
  @spec install_daily(Accounting.t(), map()) ::
          {:ok, Accounting.ledger(), Accounting.audit_record()} | {:error, atom()}
  def install_daily(state, attrs), do: Accounting.install_budget(state, attrs)

  @doc """
  Check one request against accounting, preserving the
  gate state on both outcomes. The request must carry its
  own `:kind` here; `callback/2` derives it from the
  mandate instead.
  """
  @spec check(Accounting.t(), map()) :: verdict()
  def check(state, request), do: Accounting.gate(state, request)

  @doc """
  The trust loop's `budget_gate:` callback over an
  accounting state and a request (`:budget_id`, `:path`,
  `:tokens`, `:at`). The mandate supplies the kind.
  """
  @spec callback(Accounting.t(), request()) :: (Mandate.t() -> verdict())
  def callback(state, request) when is_map(request) do
    fn %Mandate{} = mandate ->
      check(state, Map.put(request, :kind, mandate.kind))
    end
  end
end
