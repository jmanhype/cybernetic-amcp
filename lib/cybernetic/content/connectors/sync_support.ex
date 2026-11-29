defmodule Cybernetic.Content.Connectors.SyncSupport do
  @moduledoc """
  Shared machinery for connector sync runs (Phase 4 §3, branch 2).

  Every connector's `sync/2` runs the same protocol:

  1. Fail fast when no container server is configured — counts are
     never fabricated for writes that cannot happen (§3.2, A2).
  2. Resolve the run's `since` from the caller's opt, else the
     SyncLedger watermark, else the epoch (a full walk through the
     delta path).
  3. Walk; on success apply items, then commit the watermark to the
     ledger — on failure commit nothing (§3.1/§3.3: one commit rule
     for all seven connectors).
  4. Record one `:content_sync` audit entry per run.

  This module holds the pieces that are identical across connectors so
  each connector keeps only its own fetch/parse/apply shape.
  """

  alias Cybernetic.Audit.Log, as: AuditLog
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Content.SyncLedger

  @epoch DateTime.from_unix!(0)

  @doc """
  The container server for a sync run, or the honest error.

  Sync without a container server cannot write anything; returning
  `{:error, :no_container_server}` replaces the fabricated
  `:created`/`:updated` counts the per-item path used to manufacture
  (Phase 4 §3.2, advisory A2).
  """
  @spec container_server(keyword()) :: {:ok, GenServer.server()} | {:error, :no_container_server}
  def container_server(opts) do
    case Keyword.get(opts, :container_server) do
      nil -> {:error, :no_container_server}
      server -> {:ok, server}
    end
  end

  @doc """
  Resolve the run's `since`: the `:since` opt when given, else the
  ledger watermark for {connector, tenant, instance}, else the epoch.
  """
  @spec since_for(module(), map(), keyword()) :: DateTime.t()
  def since_for(connector, state, opts) do
    case Keyword.get(opts, :since) do
      %DateTime{} = since ->
        since

      _ ->
        case SyncLedger.fetch_for(connector, state, opts) do
          {:ok, %{"watermark" => watermark}} when is_binary(watermark) ->
            case DateTime.from_iso8601(watermark) do
              {:ok, dt, _} -> dt
              _ -> @epoch
            end

          _ ->
            @epoch
        end
    end
  end

  @doc """
  Apply items through a connector's `process_item` function,
  accumulating the sync result and the list of items actually applied
  (created or updated) — the watermark commits over applied items
  only (§3.3).
  """
  @spec apply_items([map()], (map() -> {:ok, :created | :updated} | {:error, term()})) ::
          {map(), [map()]}
  def apply_items(items, process_fun) do
    Enum.reduce(items, {%{created: 0, updated: 0, deleted: 0, errors: []}, []}, fn item,
                                                                                   {acc,
                                                                                    applied} ->
      case process_fun.(item) do
        {:ok, :created} -> {%{acc | created: acc.created + 1}, [item | applied]}
        {:ok, :updated} -> {%{acc | updated: acc.updated + 1}, [item | applied]}
        {:error, reason} -> {%{acc | errors: [{item.id, reason} | acc.errors]}, applied}
      end
    end)
  end

  @doc """
  The maximum `updated_at` over applied items, excluding nils
  (§3.3: nil-`updated_at` items are applied but excluded from the
  max). Returns nil when no applied item carries a timestamp.
  """
  @spec max_updated_at([map()]) :: DateTime.t() | nil
  def max_updated_at(items) do
    items
    |> Enum.map(& &1.updated_at)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  @doc """
  Commit the run's watermark to the SyncLedger (§3.3): the applied
  maximum, adjusted by `adjust` (WordPress commits max − 1s), or the
  run's start time when no applied item carried a timestamp. No-op
  (returns `:ok`) when the tenant is nil — the run proceeds
  unledgered (gate G9's nil-tenant rule).
  """
  @spec commit_watermark(
          module(),
          map(),
          keyword(),
          [map()],
          map(),
          (DateTime.t() -> DateTime.t())
        ) :: :ok | {:error, term()}
  def commit_watermark(connector, state, opts, applied_items, result, adjust \\ & &1) do
    if Keyword.get(opts, :tenant_id) do
      watermark =
        case max_updated_at(applied_items) do
          nil -> Keyword.get(opts, :run_started_at) || DateTime.utc_now()
          max -> adjust.(max)
        end

      SyncLedger.commit_for(
        connector,
        state,
        opts,
        %{"watermark" => DateTime.to_iso8601(watermark)},
        result
      )
    else
      :ok
    end
  end

  @doc """
  Purge every container version of a source identity except
  `keep_id` (supersede-on-upsert, §3.3).
  """
  @spec purge_prior_versions(GenServer.server(), String.t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, term()}
  def purge_prior_versions(server, tenant_id, source, source_id, keep_id) do
    {:ok, ids} = SemanticContainer.find_by_source(server, tenant_id, source, source_id)

    ids
    |> Enum.reject(&(&1 == keep_id))
    |> Enum.reduce_while(:ok, fn id, :ok ->
      case SemanticContainer.delete(server, id) do
        :ok -> {:cont, :ok}
        {:error, :not_found} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  Purge every container version of a source identity (a deletion,
  §3.2). Returns `{:ok, purged, absent}` — purges actually performed
  and deletions that named no container — or `{:error, reason}` when a
  purge fails, which fails the run's deletion step.
  """
  @spec purge_source(GenServer.server(), String.t(), String.t(), String.t()) ::
          {:ok, non_neg_integer(), non_neg_integer()} | {:error, term()}
  def purge_source(server, tenant_id, source, source_id) do
    {:ok, ids} = SemanticContainer.find_by_source(server, tenant_id, source, source_id)

    Enum.reduce_while(ids, {:ok, 0, 0}, fn id, {:ok, purged, absent} ->
      case SemanticContainer.delete(server, id) do
        :ok -> {:cont, {:ok, purged + 1, absent}}
        {:error, :not_found} -> {:cont, {:ok, purged, absent + 1}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, purged, absent} when ids == [] -> {:ok, purged, absent + 1}
      other -> other
    end
  end

  @doc """
  Record the run's `:content_sync` audit entry (§3.2). Payload values
  are JSON-safe scalars only. A silent no-op when the audit log is not
  running (its own contract).
  """
  @spec record_sync(module(), map(), keyword(), map()) :: :ok
  def record_sync(connector, state, opts, fields) do
    payload =
      Map.merge(
        %{
          connector: connector_name(connector),
          tenant_id: Keyword.get(opts, :tenant_id),
          instance: SyncLedger.instance(state, opts),
          created: 0,
          updated: 0,
          deleted: 0,
          deletions_absent: 0,
          errors: 0,
          token_committed: false,
          error: nil
        },
        fields
      )

    AuditLog.record(:content_sync, payload)
  end

  @doc """
  The short connector name used in audit payloads and source
  metadata (`"wordpress"`, `"google_drive"`, ...).
  """
  @spec connector_name(module()) :: String.t()
  def connector_name(connector) do
    # Matches the `source` string each connector stamps into
    # container metadata (Macro.underscore would give "word_press").
    case Module.split(connector) |> List.last() do
      "WordPress" -> "wordpress"
      last -> Macro.underscore(last)
    end
  end

  @doc """
  The epoch: a missing watermark means a full walk through the delta
  path.
  """
  @spec epoch() :: DateTime.t()
  def epoch, do: @epoch
end
