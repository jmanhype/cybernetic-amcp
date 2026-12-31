defmodule Cybernetic.VSM.System5.Policy do
  use GenServer

  @moduledoc """
  S5: Identity/goal setting + meta-system spawning.

  Phase 3 (§6.2): this module keeps its seat — S5's transport
  endpoint and identity holder — but its private policy store is
  retired. `put_policy/2`, `get_policy/1`, and `diff_policy/3`
  delegate to the canonical artifact store
  (`Cybernetic.Intelligence.Policy.Pipeline`), translating the map
  shape: a stored policy is a `:corpus` artifact whose compiled
  form is the policy map, and reads return it merged with the
  `version` / `timestamp` / `id` fields this module's callers have
  always seen. The 10-version in-GenServer history is subsumed by
  the Pipeline's versioning plus the audit record. When the
  Pipeline is not running, writes return
  `{:error, :policy_store_unavailable}` and reads return `nil` —
  there is no second store to fall back to.
  """

  alias Cybernetic.Intelligence.Policy.Pipeline

  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def init(state) do
    {:ok, Map.put(state, :identity, %{name: "Cybernetic"})}
  end

  @doc "Store a policy with versioning (delegates to the Pipeline)"
  def put_policy(id, policy), do: GenServer.call(__MODULE__, {:put_policy, id, policy})

  @doc "Get current policy version (delegates to the Pipeline)"
  def get_policy(id), do: GenServer.call(__MODULE__, {:get_policy, id})

  @doc "Get diff between two policy versions (delegates to the Pipeline)"
  def diff_policy(id, v1, v2), do: GenServer.call(__MODULE__, {:diff_policy, id, v1, v2})

  @doc """
  The currently active S3-typed operational artifact, for S3's
  resync pull (§6.4.1 ¶2): `{:ok, {policy_id, policy_data}}`,
  `:none` when no operational artifact is active, or
  `{:error, :policy_store_unavailable}`.
  """
  def active_operational_policy do
    case Pipeline.active_corpus() do
      {:ok, artifacts} ->
        case Enum.find(artifacts, fn artifact ->
               artifact.kind == :operational and is_map(artifact.compiled) and
                 Map.has_key?(artifact.compiled, :type)
             end) do
          nil -> :none
          artifact -> {:ok, {artifact.id, artifact.compiled}}
        end

      {:error, _reason} ->
        {:error, :policy_store_unavailable}
    end
  catch
    :exit, _ -> {:error, :policy_store_unavailable}
  end

  # Handle transport messages from in-memory transport
  def handle_cast({:transport_message, message, opts}, state) do
    # Route message to the appropriate message handler
    operation = Map.get(message, "operation", "unknown")
    meta = Keyword.get(opts, :meta, %{})

    # Process the message through the message handler
    Cybernetic.VSM.System5.MessageHandler.handle_message(operation, message, meta)

    {:noreply, state}
  end

  # Test interface - routes messages through the message handler
  def handle_message(message, meta \\ %{}) do
    operation = Map.get(message, :operation, "unknown")
    Cybernetic.VSM.System5.MessageHandler.handle_message(operation, message, meta)
  end

  def handle_call({:put_policy, id, policy}, _from, state) do
    result =
      Pipeline.register_artifact(id, %{
        kind: :corpus,
        source: Pipeline.canonical_json(policy),
        compiled: policy,
        author: "system5_policy",
        provenance: %{via: "put_policy"}
      })

    case result do
      {:ok, version} ->
        {:ok, artifact} = Pipeline.get_artifact(id, version)
        {:reply, {:ok, translate_out(artifact)}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  catch
    :exit, _ -> {:reply, {:error, :policy_store_unavailable}, state}
  end

  def handle_call({:get_policy, id}, _from, state) do
    reply =
      case Pipeline.get_artifact(id) do
        {:ok, artifact} -> translate_out(artifact)
        {:error, _not_found} -> nil
      end

    {:reply, reply, state}
  catch
    :exit, _ -> {:reply, nil, state}
  end

  def handle_call({:diff_policy, id, v1, v2}, _from, state) do
    diff =
      case {Pipeline.get_artifact(id, v1), Pipeline.get_artifact(id, v2)} do
        {{:error, _}, _} -> {:error, "Version #{v1} not found"}
        {_, {:error, _}} -> {:error, "Version #{v2} not found"}
        {{:ok, a1}, {:ok, a2}} -> compute_diff(translate_out(a1), translate_out(a2))
      end

    {:reply, diff, state}
  catch
    :exit, _ -> {:reply, {:error, :policy_store_unavailable}, state}
  end

  # The shape this module's callers have always read: the policy
  # map merged with its version, millisecond timestamp, and id.
  defp translate_out(artifact) do
    timestamp =
      case DateTime.from_iso8601(artifact.created_at) do
        {:ok, datetime, _offset} -> DateTime.to_unix(datetime, :millisecond)
        _ -> System.system_time(:millisecond)
      end

    Map.merge(artifact.compiled, %{
      version: artifact.version,
      timestamp: timestamp,
      id: artifact.id
    })
  end

  defp compute_diff(p1, p2) do
    keys = (Map.keys(p1) ++ Map.keys(p2)) |> Enum.uniq()

    Enum.reduce(keys, %{added: %{}, removed: %{}, changed: %{}}, fn key, acc ->
      case {Map.get(p1, key), Map.get(p2, key)} do
        {nil, value} -> put_in(acc.added[key], value)
        {value, nil} -> put_in(acc.removed[key], value)
        {v1, v2} when v1 != v2 -> put_in(acc.changed[key], {v1, v2})
        _ -> acc
      end
    end)
  end
end
