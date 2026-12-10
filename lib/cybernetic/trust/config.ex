defmodule Cybernetic.Trust.Config do
  @moduledoc """
  The trust loop's feature flag. Default **off**, in code and
  in `config/config.exs`: this build changes no live
  behavior, wires into no admission path, and a loop run
  without an explicit enable refuses before touching the
  ledger or the kernel.

  Turning it on is an owner ruling per deployment (the
  kernel verify surface, agent registration, and bundled
  ledger have landed; admission wiring has not) — see
  `Cybernetic.Trust.Loop`. Nothing here reads secrets; the
  kernel client's secret is the host runtime's to supply.
  """

  @doc "Whether the trust loop is enabled for this deployment. Off unless ruled on."
  @spec enabled?() :: boolean()
  def enabled? do
    :cybernetic
    |> Application.get_env(:trust_loop, [])
    |> Keyword.get(:enabled, false)
  end
end
