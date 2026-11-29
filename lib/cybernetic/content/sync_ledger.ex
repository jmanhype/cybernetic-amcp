defmodule Cybernetic.Content.SyncLedger do
  @moduledoc """
  Durable owner of sync continuation state (Phase 4 §3.1, decision D1).

  A sync run's continuation — a Contentful sync token, a Google Drive
  start page token, or a timestamp watermark for the timestamp
  connectors — lives in the `sync_states` table, keyed by
  `{connector, tenant_id, instance}`, so it survives restarts. This
  module is a thin Repo-backed API: no GenServer, no cache. State lives
  in the table; reads and writes are queries.

  ## Instance identity (v2, gate G9)

  Nothing in the connector API identifies an *instance* — which
  WordPress site or Contentful space a state belongs to lives only
  inside the connector state's `base_url`. The instance component of
  the key is therefore: the `:instance` sync opt when the caller
  supplies one, else derived deterministically as the first 16 hex
  chars of the SHA-256 of the state's `base_url`. Two operators looking
  at the same instance compute the same key.

  ## Commit rule

  The continuation advances only on a fully successful page walk
  (§3.1/§3.3 — one rule for all seven connectors). Connectors call
  `commit/5` only on success; the ledger enforces the same rule at its
  own boundary: a commit whose `result` reports failure (a `:status` of
  `:failed`/`"failed"`, or a non-nil `:error`) records the attempt
  (`last_result`, `last_sync_at`) but leaves the stored continuation
  untouched, so the next run resumes from the last good position
  instead of skipping a gap.

  ## Nil tenant (v2, gate G9)

  Both entry points refuse a nil `tenant_id` with
  `{:error, :no_tenant_id}` and write nothing. `sync/2` checks once at
  the top: nil tenant → ledger interaction is skipped entirely and the
  run proceeds unledgered, with the per-item `:no_tenant_id` errors
  unchanged.
  """

  import Ecto.Query

  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.SyncState

  @type connector_key :: module() | String.t()
  @type continuation :: map()
  @type result :: map()

  @doc """
  Fetch the stored continuation for `{connector, tenant_id, instance}`.

  Returns `{:ok, continuation}`, `:none` when no row exists, or
  `{:error, :no_tenant_id}` for a nil tenant.
  """
  @spec fetch(connector_key(), String.t() | nil, String.t()) ::
          {:ok, continuation()} | :none | {:error, :no_tenant_id}
  def fetch(_connector, nil, _instance), do: {:error, :no_tenant_id}

  def fetch(connector, tenant_id, instance) do
    case get_row(connector, tenant_id, instance) do
      nil -> :none
      %SyncState{continuation: continuation} -> {:ok, continuation}
    end
  end

  @doc """
  Commit a sync run's outcome for `{connector, tenant_id, instance}`.

  On a successful result the continuation advances to `continuation`.
  On a failed result the attempt is recorded but the stored
  continuation is left untouched (see the module doc's commit rule).

  Returns `:ok`, or `{:error, :no_tenant_id}` for a nil tenant.
  """
  @spec commit(connector_key(), String.t() | nil, String.t(), continuation(), result()) ::
          :ok | {:error, :no_tenant_id}
  def commit(_connector, nil, _instance, _continuation, _result), do: {:error, :no_tenant_id}

  def commit(connector, tenant_id, instance, continuation, result) do
    now = DateTime.utc_now()

    attrs = %{
      connector: connector_key(connector),
      tenant_id: tenant_id,
      instance: instance,
      last_result: stringify_result(result),
      last_sync_at: now
    }

    {attrs, replace} =
      if failed_result?(result) do
        # Failed run: record the attempt, never touch the continuation.
        {attrs, [:last_result, :last_sync_at, :updated_at]}
      else
        {Map.put(attrs, :continuation, continuation),
         [:continuation, :last_result, :last_sync_at, :updated_at]}
      end

    %SyncState{}
    |> SyncState.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, replace},
      conflict_target: [:connector, :tenant_id, :instance]
    )

    :ok
  end

  @doc """
  Derive the instance component of the ledger key for a connector
  state and sync opts: the `:instance` opt when given, else the first
  16 hex chars of the SHA-256 of the state's `base_url`.
  """
  @spec instance(map(), keyword()) :: String.t()
  def instance(state, opts) do
    case Keyword.get(opts, :instance) do
      nil ->
        base_url = state[:base_url] || state["base_url"] || ""

        :crypto.hash(:sha256, base_url)
        |> Base.encode16(case: :lower)
        |> String.slice(0, 16)

      instance ->
        to_string(instance)
    end
  end

  @doc """
  Fetch the continuation for a connector run, deriving `tenant_id` and
  `instance` from the sync opts and connector state.
  """
  @spec fetch_for(module(), map(), keyword()) ::
          {:ok, continuation()} | :none | {:error, :no_tenant_id}
  def fetch_for(connector, state, opts) do
    fetch(connector, Keyword.get(opts, :tenant_id), instance(state, opts))
  end

  @doc """
  Commit a connector run's outcome, deriving `tenant_id` and
  `instance` from the sync opts and connector state.
  """
  @spec commit_for(module(), map(), keyword(), continuation(), result()) ::
          :ok | {:error, :no_tenant_id}
  def commit_for(connector, state, opts, continuation, result) do
    commit(
      connector,
      Keyword.get(opts, :tenant_id),
      instance(state, opts),
      continuation,
      result
    )
  end

  # Private

  defp get_row(connector, tenant_id, instance) do
    key = connector_key(connector)

    Repo.one(
      from(s in SyncState,
        where: s.connector == ^key and s.tenant_id == ^tenant_id and s.instance == ^instance
      )
    )
  end

  defp connector_key(connector) when is_atom(connector), do: Atom.to_string(connector)
  defp connector_key(connector) when is_binary(connector), do: connector

  defp failed_result?(result) when is_map(result) do
    status = result[:status] || result["status"]
    error = result[:error] || result["error"]
    status in [:failed, "failed"] or not is_nil(error)
  end

  defp failed_result?(_result), do: false

  # `last_result` is stored as a plain map; sync results carry atom
  # keys, which the :map column round-trips as-is. Inspect-encode any
  # non-JSON-shaped values (tuples in :errors) so the row always casts.
  defp stringify_result(result) when is_map(result) do
    Map.new(result, fn
      {key, value} when is_list(value) ->
        {to_string(key), Enum.map(value, &stringify_value/1)}

      {key, value} ->
        {to_string(key), stringify_value(value)}
    end)
  end

  defp stringify_result(result), do: %{"value" => stringify_value(result)}

  defp stringify_value(value)
       when is_binary(value) or is_number(value) or is_boolean(value) or is_nil(value),
       do: value

  defp stringify_value(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify_value(value) when is_map(value), do: stringify_result(value)
  defp stringify_value(value), do: inspect(value)
end
