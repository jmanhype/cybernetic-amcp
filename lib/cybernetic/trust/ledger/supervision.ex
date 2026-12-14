defmodule Cybernetic.Trust.Ledger.Supervision do
  @moduledoc """
  Fleet supervision for the bundled vaos-ledger.

  The ledger's host contract says a host embedding the
  library under its own supervision sets
  `:skip_ledger_start` and starts
  `Vaos.Ledger.Epistemic.Ledger` itself. This module is
  that decision, in one place:

  - trust loop disabled (the default) -> no children, so
    fleet boot and behavior are exactly as before the
    ledger was bundled;
  - explicitly enabled with a `:ledger_path` -> one
    `:permanent` ledger worker at that store path;
  - enabled without a usable path -> a loud boot error,
    never a silently absent or default-pathed ledger.

  The dependency is `runtime: false` in `mix.exs`, so the
  ledger OTP application is never auto-started; this
  child (or a test's own temp-path instance) is the only
  way a ledger process exists.
  """

  @ledger Vaos.Ledger.Epistemic.Ledger

  @doc """
  Supervision children for the given `:trust_loop` config
  (default: the application environment). `[]` unless
  `enabled: true`; an enabled config must carry a
  non-empty `:ledger_path` and may carry `:ledger_name`.
  """
  @spec children(keyword()) :: [Supervisor.child_spec()]
  def children(config \\ Application.get_env(:cybernetic, :trust_loop, [])) do
    if Keyword.get(config, :enabled, false) do
      [child_spec(config)]
    else
      []
    end
  end

  defp child_spec(config) do
    case Keyword.get(config, :ledger_path) do
      path when is_binary(path) and path != "" ->
        name = Keyword.get(config, :ledger_name, @ledger)

        %{
          id: name,
          start: {@ledger, :start_link, [[path: path, name: name]]},
          restart: :permanent,
          type: :worker
        }

      _missing ->
        raise ArgumentError,
              "trust_loop is enabled but :ledger_path is not set; " <>
                "refusing to boot a ledger at a default path"
    end
  end
end
