defmodule Cybernetic.Goldrush.FenceHealth do
  @moduledoc """
  Read-only fence-health readout for the GoldRush widening
  ledger (asy3 fence-health leg, 2026-12-24 — the recovery-cure
  leg's named next addition).

  The recovery-debt cure removed the known debt-accrual paths,
  but a debt that ever re-accrues — any path, any future
  regression — would otherwise stay invisible until the next
  resume trips over it. This readout folds the state the
  ledger already publishes (`Cybernetic.Goldrush.Widening.status/1`:
  the same map the ledger persists to its state file) into a
  per-scope health summary:

    * `killed` — the scope stands in the ledger's killed set
      (or a `kill(:all)` fence stands, which kills every scope);
    * `fenced` — the scope's fence reads closed: killed, a
      recovery debt outstanding, a standing `kill(:all)`, or
      the ledger's own live fence read (`Widening.fenced?/1`)
      saying closed (the fail-closed table-recreated window
      the published state alone cannot see);
    * `debts_outstanding` / `debt_ids` — the persisted
      recovery debts for the scope, counted and named from
      the recovery records themselves.

  Scopes reported: the known GoldRush kill scope
  (`Cybernetic.Goldrush.Origination.scope/0`) plus every
  scope the ledger state itself names — any child id in the
  killed set or holding a recovery debt — so a debt on a
  scope nobody remembered to list still surfaces.

  The readout is purely observational. It performs one
  read-only ledger call (`:status`, a `handle_call` that
  replies from state and changes nothing) and direct ETS
  fence reads. It writes nothing: no ledger mutation, no
  fence change, no audit-chain record. A standing kill is
  operator intent and is reported as state, not anomaly;
  `debt_anomaly` is true exactly when recovery debts are
  outstanding — the condition that must never again be
  discovered by accident.

  Surfaced on the daemon's control-socket `status` action
  (`Cybernetic.FleetControl`, key `goldrush_fence_health`) —
  the status surface `jay-test.sh status` and the operator
  digest tooling already read — with a one-line `line`
  rendering for digest/grep consumption.
  """

  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Widening

  @type scope_health :: %{
          required(String.t()) => term()
        }

  @doc """
  The live readout: fold the running ledger's published
  state into fence health. `{:error, :widening_unavailable}`
  when no ledger answers (never started, or down) — the
  caller reports unavailability plainly rather than a
  fabricated clean bill.
  """
  @spec report(keyword()) :: {:ok, map()} | {:error, :widening_unavailable}
  def report(opts \\ []) do
    server = Keyword.get(opts, :server, Widening)

    case fetch_status(server) do
      {:ok, status} -> {:ok, from_status(status)}
      :error -> {:error, :widening_unavailable}
    end
  rescue
    # A malformed status reply (or any fold defect) is an
    # unavailable readout, never an exception in a caller
    # that only asked to observe.
    _exception -> {:error, :widening_unavailable}
  end

  @doc """
  The pure fold: a `Widening.status/1` map in, fence health
  out. Deterministic in the state alone except for the live
  fence read, which is OR-ed in per scope: the published
  state saying open can never override the fence itself
  saying closed.
  """
  @spec from_status(map()) :: map()
  def from_status(status) when is_map(status) do
    kill_all = status[:kill_all] == true
    killed_children = MapSet.new(status[:killed_children] || [])
    recoveries = status[:recoveries] || %{}

    scopes =
      [Origination.scope()]
      |> MapSet.new()
      |> MapSet.union(killed_children)
      |> MapSet.union(MapSet.new(Map.keys(recoveries)))
      |> Enum.sort()
      |> Enum.map(&scope_health(&1, kill_all, killed_children, recoveries))

    total_debts = Enum.sum(Enum.map(scopes, & &1["debts_outstanding"]))

    %{
      "state" => "ok",
      "kill_all" => kill_all,
      "debts_outstanding" => total_debts,
      "debt_anomaly" => total_debts > 0,
      "scopes" => scopes,
      "line" => line(kill_all, total_debts, scopes)
    }
  end

  defp scope_health(scope, kill_all, killed_children, recoveries) do
    # A scope key present in recoveries IS a debt, whatever
    # shape its record takes: an ill-shaped record counts
    # (and fences) rather than reading as no debt — the
    # fail-closed direction. Only the id extraction needs
    # the record to be a map.
    debts =
      case Map.fetch(recoveries, scope) do
        {:ok, recovery} -> [recovery]
        :error -> []
      end

    debt_ids =
      debts
      |> Enum.map(fn
        %{} = recovery -> recovery["id"]
        _other -> nil
      end)
      |> Enum.filter(&is_binary/1)
      |> Enum.sort()

    killed = kill_all or MapSet.member?(killed_children, scope)
    fenced = killed or debts != [] or Widening.fenced?(scope)

    %{
      "scope" => scope,
      "killed" => killed,
      "fenced" => fenced,
      "debts_outstanding" => length(debts),
      "debt_ids" => debt_ids
    }
  end

  defp line(kill_all, total_debts, scopes) do
    per_scope =
      Enum.map_join(scopes, "; ", fn s ->
        "#{s["scope"]} killed=#{s["killed"]} fenced=#{s["fenced"]} debts=#{s["debts_outstanding"]}"
      end)

    "fence-health: kill_all=#{kill_all} debts_outstanding=#{total_debts} " <>
      "debt_anomaly=#{total_debts > 0} | #{per_scope}"
  end

  defp fetch_status(server) do
    {:ok, Widening.status(server)}
  catch
    :exit, _reason -> :error
  end
end
