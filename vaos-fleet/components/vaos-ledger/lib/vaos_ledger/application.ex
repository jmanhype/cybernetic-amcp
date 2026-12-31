defmodule VaosLedger.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:vaos_ledger, :skip_ledger_start, false) do
        # Configured off (config/config.exs sets this in test, so each
        # test module can start its own ledger instance). Hosts may set
        # it in any environment.
        []
      else
        ledger_path = Application.get_env(:vaos_ledger, :ledger_path, "ledger.json")
        [{Vaos.Ledger.Epistemic.Ledger, path: ledger_path}]
      end

    opts = [strategy: :one_for_one, name: VaosLedger.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
