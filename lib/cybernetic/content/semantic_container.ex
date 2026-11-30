defmodule Cybernetic.Content.SemanticContainer do
  @moduledoc """
  Semantic Container for content storage with embeddings and capability/policy references.

  Containers wrap content with:
  - Content-addressable storage (SHA256 hash as ID)
  - Vector embeddings for semantic search
  - Capability references for access control
  - Policy references for governance
  - Rich metadata

  Integrates with:
  - pgvector (the `semantic_containers` table) as the primary
    vector store and durability layer — this GenServer is a
    write-through ETS cache over it, rehydrated from it at boot
    (Phase 4 §5). The hand-rolled HNSW index is demoted: retained
    in the tree, no longer referenced here.
  - Storage layer for content blobs
  - Cybernetic.Intelligence.Embeddings for embedding generation
  """

  use GenServer
  require Logger

  import Ecto.Query

  alias Cybernetic.Config
  alias Cybernetic.Intelligence.Embeddings
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.SemanticContainer, as: ContainerRow

  # Types
  @type capability_ref :: String.t()
  @type policy_ref :: String.t()
  @type container_id :: String.t()
  @type embedding :: [float()]

  @type t :: %__MODULE__{
          id: container_id(),
          content_hash: String.t(),
          content_type: String.t(),
          content_size: non_neg_integer(),
          capabilities: [capability_ref()],
          policy: policy_ref() | nil,
          metadata: map(),
          embedding: embedding() | nil,
          tenant_id: String.t(),
          created_at: DateTime.t(),
          updated_at: DateTime.t()
        }

  defstruct [
    :id,
    :content_hash,
    :content_type,
    :content_size,
    :capabilities,
    :policy,
    :metadata,
    :embedding,
    :tenant_id,
    :created_at,
    :updated_at
  ]

  # Configuration
  # 100MB
  @max_content_size 104_857_600
  # 64KB
  @max_metadata_size 65_536
  @max_capabilities 100
  @cleanup_interval :timer.minutes(5)

  @telemetry [:cybernetic, :content, :container]

  # Client API

  @doc "Start the semantic container server"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Create a new semantic container from content"
  @spec create(GenServer.server(), binary(), String.t(), keyword()) ::
          {:ok, t()} | {:error, term()}
  def create(server \\ __MODULE__, content, tenant_id, opts \\ []) do
    GenServer.call(server, {:create, content, tenant_id, opts}, 30_000)
  end

  @doc "Get a container by ID"
  @spec get(GenServer.server(), container_id()) :: {:ok, t()} | {:error, :not_found}
  def get(server \\ __MODULE__, id) do
    GenServer.call(server, {:get, id})
  end

  @doc "Get container with content from storage"
  @spec get_with_content(GenServer.server(), container_id()) ::
          {:ok, t(), binary()} | {:error, term()}
  def get_with_content(server \\ __MODULE__, id) do
    GenServer.call(server, {:get_with_content, id}, 30_000)
  end

  @doc "Update container metadata"
  @spec update_metadata(GenServer.server(), container_id(), map()) ::
          {:ok, t()} | {:error, term()}
  def update_metadata(server \\ __MODULE__, id, metadata) do
    GenServer.call(server, {:update_metadata, id, metadata})
  end

  @doc "Attach capabilities to container"
  @spec attach_capabilities(GenServer.server(), container_id(), [capability_ref()]) ::
          {:ok, t()} | {:error, term()}
  def attach_capabilities(server \\ __MODULE__, id, capabilities) do
    GenServer.call(server, {:attach_capabilities, id, capabilities})
  end

  @doc "Set policy reference"
  @spec set_policy(GenServer.server(), container_id(), policy_ref()) ::
          {:ok, t()} | {:error, term()}
  def set_policy(server \\ __MODULE__, id, policy_ref) do
    GenServer.call(server, {:set_policy, id, policy_ref})
  end

  @doc "Search containers by semantic similarity"
  @spec search_similar(GenServer.server(), binary() | embedding(), keyword()) ::
          {:ok, [{container_id(), float()}]} | {:error, term()}
  def search_similar(server \\ __MODULE__, query, opts \\ []) do
    GenServer.call(server, {:search_similar, query, opts}, 30_000)
  end

  @doc "List containers for tenant"
  @spec list(GenServer.server(), String.t(), keyword()) :: {:ok, [t()]}
  def list(server \\ __MODULE__, tenant_id, opts \\ []) do
    GenServer.call(server, {:list, tenant_id, opts})
  end

  @doc "Delete a container"
  @spec delete(GenServer.server(), container_id()) :: :ok | {:error, term()}
  def delete(server \\ __MODULE__, id) do
    GenServer.call(server, {:delete, id})
  end

  @doc """
  Find all container ids for a tenant carrying the given source
  identity in their metadata (`source` / `source_id`).

  Returns every match: after an edit, one source identity maps to
  multiple container versions until the stale ones are purged
  (Phase 4 §3.2/§3.3). The lookup is durable (Phase 4 §5.5): it
  unions the Repo rows — indexed `(tenant_id, source, source_id)`
  columns — with the ETS cache.
  """
  @spec find_by_source(GenServer.server(), String.t(), String.t(), String.t()) ::
          {:ok, [container_id()]}
  def find_by_source(server, tenant_id, source, source_id) do
    GenServer.call(server, {:find_by_source, tenant_id, source, source_id})
  end

  @doc """
  Find source containers on the default server.
  See `find_by_source/4`.
  """
  @spec find_by_source(String.t(), String.t(), String.t()) :: {:ok, [container_id()]}
  def find_by_source(tenant_id, source, source_id) do
    find_by_source(__MODULE__, tenant_id, source, source_id)
  end

  @doc "Get server statistics"
  @spec stats(GenServer.server()) :: map()
  def stats(server \\ __MODULE__) do
    GenServer.call(server, :stats)
  end

  # Server Implementation

  @impl true
  def init(opts) do
    Logger.info("Semantic Container server starting")

    # ETS table for container metadata (content stored separately)
    table = :ets.new(:semantic_containers, [:set, :protected, {:read_concurrency, true}])

    # Tenant index for fast tenant-scoped queries
    tenant_index = :ets.new(:container_tenant_index, [:bag, :protected])

    state = %{
      table: table,
      tenant_index: tenant_index,
      storage_adapter: Keyword.get(opts, :storage_adapter, Cybernetic.Storage),
      stats: %{
        containers_created: 0,
        containers_deleted: 0,
        searches: 0,
        embeddings_generated: 0,
        total_content_size: 0
      }
    }

    state = rehydrate(state)

    schedule_cleanup()

    {:ok, state}
  end

  @impl true
  def handle_call({:create, content, tenant_id, opts}, _from, state) do
    start_time = System.monotonic_time(:millisecond)

    with :ok <- validate_content(content),
         :ok <- validate_tenant_id(tenant_id),
         {:ok, container} <- build_container(content, tenant_id, opts),
         {:ok, container} <- maybe_generate_embedding(container, content, opts),
         :ok <- validate_embedding_dimension(container),
         :ok <- store_content(state, container, content),
         :ok <- persist_container_row(container) do
      # Store in ETS
      :ets.insert(state.table, {container.id, container})
      :ets.insert(state.tenant_index, {tenant_id, container.id})

      new_stats =
        state.stats
        |> Map.update!(:containers_created, &(&1 + 1))
        |> Map.update!(:total_content_size, &(&1 + container.content_size))

      emit_telemetry(:create, start_time, %{
        container_id: container.id,
        tenant_id: tenant_id,
        content_size: container.content_size
      })

      {:reply, {:ok, container}, %{state | stats: new_stats}}
    else
      {:error, reason} = error ->
        emit_telemetry(:create_error, start_time, %{reason: reason})
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:get, id}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] -> {:reply, {:ok, container}, state}
      [] -> {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:get_with_content, id}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] ->
        case fetch_content(state, container) do
          {:ok, content} -> {:reply, {:ok, container, content}, state}
          error -> {:reply, error, state}
        end

      [] ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:update_metadata, id, new_metadata}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] ->
        with :ok <- validate_metadata(new_metadata) do
          merged = Map.merge(container.metadata, new_metadata)
          updated = %{container | metadata: merged, updated_at: DateTime.utc_now()}

          # Write-through (mop-up M5): Repo first, ETS as the commit
          # point — a Repo error replies {:error, ...} with ETS holding
          # the pre-mutation value.
          with :ok <- persist_mutation(updated, :metadata) do
            :ets.insert(state.table, {id, updated})
            {:reply, {:ok, updated}, state}
          else
            {:error, _} = error -> {:reply, error, state}
          end
        end

      [] ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:attach_capabilities, id, capabilities}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] ->
        with :ok <- validate_capabilities(capabilities) do
          merged = Enum.uniq(container.capabilities ++ capabilities)

          if length(merged) > @max_capabilities do
            {:reply, {:error, :too_many_capabilities}, state}
          else
            updated = %{container | capabilities: merged, updated_at: DateTime.utc_now()}

            with :ok <- persist_mutation(updated, :capabilities) do
              :ets.insert(state.table, {id, updated})
              {:reply, {:ok, updated}, state}
            else
              {:error, _} = error -> {:reply, error, state}
            end
          end
        end

      [] ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:set_policy, id, policy_ref}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] ->
        updated = %{container | policy: policy_ref, updated_at: DateTime.utc_now()}

        with :ok <- persist_mutation(updated, :policy) do
          :ets.insert(state.table, {id, updated})
          {:reply, {:ok, updated}, state}
        else
          {:error, _} = error -> {:reply, error, state}
        end

      [] ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call({:search_similar, query, opts}, _from, state) do
    start_time = System.monotonic_time(:millisecond)
    k = Keyword.get(opts, :k, 10)
    tenant_id = Keyword.get(opts, :tenant_id)

    result =
      with {:ok, query_embedding} <- get_or_generate_embedding(query, opts),
           {:ok, results} <- search_pgvector(query_embedding, tenant_id, k) do
        {:ok, results}
      end

    new_stats = Map.update!(state.stats, :searches, &(&1 + 1))
    emit_telemetry(:search, start_time, %{k: k, tenant_id: tenant_id})

    {:reply, result, %{state | stats: new_stats}}
  end

  @impl true
  def handle_call({:list, tenant_id, opts}, _from, state) do
    limit = Keyword.get(opts, :limit, 100)
    offset = Keyword.get(opts, :offset, 0)

    container_ids =
      :ets.lookup(state.tenant_index, tenant_id)
      |> Enum.map(fn {_tenant, id} -> id end)
      |> Enum.drop(offset)
      |> Enum.take(limit)

    containers =
      Enum.flat_map(container_ids, fn id ->
        case :ets.lookup(state.table, id) do
          [{^id, container}] -> [container]
          [] -> []
        end
      end)

    {:reply, {:ok, containers}, state}
  end

  @impl true
  def handle_call({:find_by_source, tenant_id, source, source_id}, _from, state) do
    ets_ids =
      state.tenant_index
      |> :ets.lookup(tenant_id)
      |> Enum.map(fn {_tenant, id} -> id end)
      |> Enum.filter(fn id ->
        case :ets.lookup(state.table, id) do
          [{^id, container}] ->
            metadata_value(container, :source) == source and
              metadata_value(container, :source_id) == source_id

          [] ->
            false
        end
      end)

    repo_ids =
      case attempt_repo(fn ->
             Repo.all(
               from(c in ContainerRow,
                 where:
                   c.tenant_id == ^tenant_id and c.source == ^source and
                     c.source_id == ^source_id,
                 select: c.id
               )
             )
           end) do
        {:ok, ids} -> ids
        :unavailable -> []
      end

    {:reply, {:ok, Enum.uniq(ets_ids ++ repo_ids)}, state}
  end

  @impl true
  def handle_call({:delete, id}, _from, state) do
    case :ets.lookup(state.table, id) do
      [{^id, container}] ->
        # Hardened ordering (Phase 4 §3.2, gate G8): the blob delete
        # runs first and its result propagates. The Repo row removal
        # and the ETS row + tenant-index removal are the commit
        # point (Phase 4 §5.2), performed only when the blob step
        # succeeded — a failed purge leaves the container present
        # but degraded, never absent but leaked.
        with :ok <- delete_blob_unless_shared(state, container),
             :ok <- delete_container_row(id) do
          :ets.delete(state.table, id)
          :ets.match_delete(state.tenant_index, {container.tenant_id, id})

          new_stats =
            state.stats
            |> Map.update!(:containers_deleted, &(&1 + 1))
            |> Map.update!(:total_content_size, &max(0, &1 - container.content_size))

          {:reply, :ok, %{state | stats: new_stats}}
        else
          {:error, _reason} = error -> {:reply, error, state}
        end

      [] ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_call(:stats, _from, state) do
    stats =
      Map.merge(state.stats, %{
        container_count: :ets.info(state.table, :size),
        tenant_count: count_unique_tenants(state)
      })

    {:reply, stats, state}
  end

  @impl true
  def handle_info(:cleanup, state) do
    # Cleanup orphaned entries, validate integrity
    Logger.debug("Running semantic container cleanup")
    schedule_cleanup()
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, state) do
    :ets.delete(state.table)
    :ets.delete(state.tenant_index)
    :ok
  end

  # Private Functions

  @spec validate_content(binary()) :: :ok | {:error, term()}
  defp validate_content(content) when is_binary(content) do
    size = byte_size(content)

    cond do
      size == 0 -> {:error, :empty_content}
      size > @max_content_size -> {:error, :content_too_large}
      true -> :ok
    end
  end

  defp validate_content(_), do: {:error, :invalid_content}

  @spec validate_tenant_id(String.t()) :: :ok | {:error, term()}
  defp validate_tenant_id(tenant_id) when is_binary(tenant_id) do
    if Regex.match?(Config.tenant_id_pattern(), tenant_id) do
      :ok
    else
      {:error, :invalid_tenant_id}
    end
  end

  defp validate_tenant_id(_), do: {:error, :invalid_tenant_id}

  @spec validate_metadata(map()) :: :ok | {:error, term()}
  defp validate_metadata(metadata) when is_map(metadata) do
    encoded = Jason.encode!(metadata)

    if byte_size(encoded) > @max_metadata_size do
      {:error, :metadata_too_large}
    else
      :ok
    end
  rescue
    _ -> {:error, :invalid_metadata}
  end

  defp validate_metadata(_), do: {:error, :invalid_metadata}

  @spec validate_capabilities([capability_ref()]) :: :ok | {:error, term()}
  defp validate_capabilities(capabilities) when is_list(capabilities) do
    if Enum.all?(capabilities, &is_binary/1) do
      :ok
    else
      {:error, :invalid_capabilities}
    end
  end

  defp validate_capabilities(_), do: {:error, :invalid_capabilities}

  @spec build_container(binary(), String.t(), keyword()) :: {:ok, t()} | {:error, term()}
  defp build_container(content, tenant_id, opts) do
    now = DateTime.utc_now()
    content_hash = compute_content_hash(content)
    id = Keyword.get(opts, :id, generate_container_id(content_hash, tenant_id))

    container = %__MODULE__{
      id: id,
      content_hash: content_hash,
      content_type: Keyword.get(opts, :content_type, detect_content_type(content)),
      content_size: byte_size(content),
      capabilities: Keyword.get(opts, :capabilities, []),
      policy: Keyword.get(opts, :policy),
      metadata: Keyword.get(opts, :metadata, %{}),
      embedding: nil,
      tenant_id: tenant_id,
      created_at: now,
      updated_at: now
    }

    {:ok, container}
  end

  @spec compute_content_hash(binary()) :: String.t()
  defp compute_content_hash(content) do
    :crypto.hash(:sha256, content)
    |> Base.encode16(case: :lower)
  end

  @spec generate_container_id(String.t(), String.t()) :: String.t()
  defp generate_container_id(content_hash, tenant_id) do
    # Content-addressable with tenant namespace
    "#{tenant_id}:#{String.slice(content_hash, 0, 16)}"
  end

  @spec detect_content_type(binary()) :: String.t()
  defp detect_content_type(content) do
    Cybernetic.Storage.ContentType.detect(content, "unknown")
  end

  @spec maybe_generate_embedding(t(), binary(), keyword()) :: {:ok, t()} | {:error, term()}
  defp maybe_generate_embedding(container, content, opts) do
    if Keyword.get(opts, :generate_embedding, true) do
      case generate_embedding(content) do
        {:ok, embedding} ->
          {:ok, %{container | embedding: embedding}}

        {:error, reason} ->
          Logger.warning("Failed to generate embedding: #{inspect(reason)}")
          # Continue without embedding - can be added later
          {:ok, container}
      end
    else
      {:ok, container}
    end
  end

  # Embeddings come from the single shared DP
  # (Cybernetic.Intelligence.Embeddings). There is deliberately no
  # local fallback: if the provider fails, the error propagates and
  # the container is stored without an embedding (see
  # maybe_generate_embedding/3) instead of being indexed under a
  # fabricated hash vector.
  @spec generate_embedding(binary()) :: {:ok, embedding()} | {:error, term()}
  defp generate_embedding(content) do
    content
    |> truncate_for_embedding()
    |> Embeddings.embed()
  end

  @spec truncate_for_embedding(binary()) :: String.t()
  defp truncate_for_embedding(content) do
    max_chars = Config.llm_max_content_length()

    content
    |> to_string()
    |> String.slice(0, max_chars)
  end

  @spec store_content(map(), t(), binary()) :: :ok | {:error, term()}
  defp store_content(state, container, content) do
    path = content_path(container)

    case state.storage_adapter.put(container.tenant_id, path, content) do
      {:ok, _artifact} -> :ok
      :ok -> :ok
      {:error, _} = error -> error
    end
  end

  @spec fetch_content(map(), t()) :: {:ok, binary()} | {:error, term()}
  defp fetch_content(state, container) do
    path = content_path(container)
    state.storage_adapter.get(container.tenant_id, path)
  end

  @spec delete_content(map(), t()) :: :ok | {:error, term()}
  defp delete_content(state, container) do
    path = content_path(container)

    case state.storage_adapter.delete(container.tenant_id, path) do
      :ok -> :ok
      {:ok, _} -> :ok
      {:error, _} = error -> error
      other -> {:error, {:storage_delete_failed, other}}
    end
  rescue
    e -> {:error, {:storage_delete_failed, Exception.message(e)}}
  end

  # Blob aliasing is refcount-by-lookup (Phase 4 §3.2, gate G8): the
  # blob path is content-addressed per tenant, so another container id
  # in the same tenant may share the blob. The blob is deleted only
  # when no other container in the tenant carries the same
  # content_hash.
  @spec delete_blob_unless_shared(map(), t()) :: :ok | {:error, term()}
  defp delete_blob_unless_shared(state, container) do
    if blob_shared?(state, container) do
      :ok
    else
      delete_content(state, container)
    end
  end

  @spec blob_shared?(map(), t()) :: boolean()
  defp blob_shared?(state, container) do
    state.tenant_index
    |> :ets.lookup(container.tenant_id)
    |> Enum.any?(fn {_tenant, other_id} ->
      other_id != container.id and
        case :ets.lookup(state.table, other_id) do
          [{_id, other}] -> other.content_hash == container.content_hash
          [] -> false
        end
    end)
  end

  @spec metadata_value(t(), atom()) :: term()
  defp metadata_value(container, key) do
    container.metadata[key] || container.metadata[Atom.to_string(key)]
  end

  @spec content_path(t()) :: String.t()
  defp content_path(container) do
    "containers/#{container.content_hash}"
  end

  @spec get_or_generate_embedding(binary() | embedding(), keyword()) ::
          {:ok, embedding()} | {:error, term()}
  defp get_or_generate_embedding(query, _opts) when is_list(query) do
    # Already an embedding
    {:ok, query}
  end

  defp get_or_generate_embedding(query, _opts) when is_binary(query) do
    generate_embedding(query)
  end

  @spec count_unique_tenants(map()) :: non_neg_integer()
  defp count_unique_tenants(state) do
    :ets.tab2list(state.tenant_index)
    |> Enum.map(fn {tenant, _id} -> tenant end)
    |> Enum.uniq()
    |> length()
  end

  defp schedule_cleanup do
    Process.send_after(self(), :cleanup, @cleanup_interval)
  end

  @spec emit_telemetry(atom(), integer(), map()) :: :ok
  defp emit_telemetry(event, start_time, metadata) do
    duration = System.monotonic_time(:millisecond) - start_time

    :telemetry.execute(
      @telemetry ++ [event],
      %{duration: duration},
      metadata
    )
  end

  # ----------------------------------------------------------------
  # pgvector persistence (Phase 4 §5.2): write-through over the
  # semantic_containers table. ETS is the cache; the Repo row is
  # the durable record.
  # ----------------------------------------------------------------

  # Repo access from a long-lived GenServer is conditional by
  # construction (probe P4): the test tree starts the Repo under
  # SQL Sandbox :manual mode, and a process without an allowance
  # cannot query. attempt_repo makes that an explicit
  # :unavailable instead of a crash; callers decide what
  # unavailability means (create/delete degrade to the ETS-only
  # behaviour every pre-Phase-4 harness runs on; search reports
  # it; rehydration skips). Bar harnesses that exercise durability
  # run the sandbox in shared mode.
  @spec attempt_repo((-> term())) :: {:ok, term()} | :unavailable
  defp attempt_repo(fun) do
    if Process.whereis(Repo) do
      try do
        {:ok, fun.()}
      rescue
        DBConnection.OwnershipError -> :unavailable
        DBConnection.ConnectionError -> :unavailable
      catch
        # A checkout can also fail as an exit (e.g. a sandbox
        # shared-mode owner that already exited). Unavailability
        # is unavailability, whatever its shape.
        :exit, _ -> :unavailable
      end
    else
      :unavailable
    end
  end

  @spec rehydrate(map()) :: map()
  defp rehydrate(state) do
    case attempt_repo(fn -> Repo.all(ContainerRow) end) do
      {:ok, rows} ->
        Enum.each(rows, fn row ->
          container = row_to_container(row)
          :ets.insert(state.table, {container.id, container})
          :ets.insert(state.tenant_index, {container.tenant_id, container.id})
        end)

        if rows != [] do
          Logger.info("Semantic Container rehydrated #{length(rows)} containers from the Repo")
        end

        state

      :unavailable ->
        state
    end
  end

  @spec row_to_container(ContainerRow.t()) :: t()
  defp row_to_container(row) do
    %__MODULE__{
      id: row.id,
      content_hash: row.content_cid,
      content_type: row.content_type,
      content_size: row.content_size || 0,
      capabilities: row.capabilities || [],
      policy: row.policy,
      metadata: row.metadata || %{},
      embedding: row.embedding && Pgvector.to_list(row.embedding),
      tenant_id: row.tenant_id,
      created_at: row.inserted_at,
      updated_at: row.updated_at
    }
  end

  @spec persist_container_row(t()) :: :ok | {:error, term()}
  defp persist_container_row(container) do
    case attempt_repo(fn -> insert_container_row(container) end) do
      {:ok, :ok} ->
        :ok

      {:ok, {:error, _} = error} ->
        error

      :unavailable ->
        Logger.warning(
          "Semantic Container: Repo unavailable, container #{container.id} is ETS-only"
        )

        :ok
    end
  end

  # Mutation write-through (mop-up M5/G4). Persists ONLY the mutated
  # column through the schema's partial-update changesets, so a mutation
  # never re-derives the stored derived fields (indexed_at,
  # embedding_model, status) the way the create-path row_attrs/1 would.
  # Failure policy is create's, adopted not reinvented: a Repo error
  # fails the mutation (the caller leaves ETS untouched); Repo
  # unavailable degrades to ETS-only with a warning log — in that mode
  # the mutation replies {:ok, updated} but is exactly as lossy as the
  # pre-mop-up behaviour: it does not survive restart.
  @spec persist_mutation(t(), :metadata | :capabilities | :policy) :: :ok | {:error, term()}
  defp persist_mutation(container, field) do
    case attempt_repo(fn -> update_container_columns(container, field) end) do
      {:ok, :ok} ->
        :ok

      {:ok, {:error, _} = error} ->
        error

      :unavailable ->
        Logger.warning(
          "Semantic Container: Repo unavailable, mutation of container #{container.id} is ETS-only and will not survive restart"
        )

        :ok
    end
  end

  @spec update_container_columns(t(), :metadata | :capabilities | :policy) ::
          :ok | {:error, term()}
  defp update_container_columns(container, field) do
    case Repo.get(ContainerRow, container.id) do
      nil ->
        # No row exists: the container was created while the Repo was
        # unavailable. Its first successful persist is the
        # create-equivalent full-row write (design §4's stated
        # exception) — a first write, not a re-derivation.
        insert_container_row(container)

      row ->
        changeset =
          case field do
            :metadata -> ContainerRow.changeset(row, %{metadata: container.metadata})
            :capabilities -> ContainerRow.capabilities_changeset(row, container.capabilities)
            :policy -> ContainerRow.policy_changeset(row, container.policy)
          end

        case Repo.update(changeset) do
          {:ok, _row} -> :ok
          {:error, changeset} -> {:error, {:repo_update_failed, changeset}}
        end
    end
  rescue
    e in Postgrex.Error -> {:error, {:repo_update_failed, Postgrex.Error.message(e)}}
  end

  @spec insert_container_row(t()) :: :ok | {:error, term()}
  defp insert_container_row(container) do
    %ContainerRow{}
    |> ContainerRow.changeset(row_attrs(container))
    |> Repo.insert(
      on_conflict: {:replace_all_except, [:id, :inserted_at]},
      conflict_target: :id
    )
    |> case do
      {:ok, _row} -> :ok
      {:error, changeset} -> {:error, {:repo_insert_failed, changeset}}
    end
  rescue
    e in Postgrex.Error -> {:error, {:repo_insert_failed, Postgrex.Error.message(e)}}
  end

  @spec delete_container_row(container_id()) :: :ok | {:error, term()}
  defp delete_container_row(id) do
    case attempt_repo(fn -> Repo.delete_all(from(c in ContainerRow, where: c.id == ^id)) end) do
      {:ok, _} -> :ok
      :unavailable -> :ok
    end
  end

  @spec row_attrs(t()) :: map()
  defp row_attrs(container) do
    {status, indexed_at} =
      if container.embedding do
        {"indexed", DateTime.utc_now() |> DateTime.truncate(:second)}
      else
        # NULL embedding => failed, never indexed (§5.2).
        {"failed", nil}
      end

    %{
      id: container.id,
      tenant_id: container.tenant_id,
      content_cid: container.content_hash,
      title: short_string(metadata_value(container, :title), 500),
      content_type: container.content_type,
      embedding: container.embedding,
      embedding_model: embedding_model(),
      capabilities: container.capabilities,
      policy: container.policy,
      metadata: container.metadata,
      tags: string_list(metadata_value(container, :tags)),
      status: status,
      indexed_at: indexed_at,
      content_size: container.content_size,
      source: short_string(metadata_value(container, :source), 255),
      source_id: short_string(metadata_value(container, :source_id), 255)
    }
  end

  @spec short_string(term(), pos_integer()) :: String.t() | nil
  defp short_string(value, _max) when not is_binary(value), do: nil
  defp short_string(value, max), do: String.slice(value, 0, max)

  @spec string_list(term()) :: [String.t()]
  defp string_list(values) when is_list(values) do
    Enum.filter(values, &is_binary/1)
  end

  defp string_list(_), do: []

  # The dimension guard (§5.3): the write path validates the
  # vector against the config-resolved dimension — the operator's
  # declared intent, the same resolution the migration used —
  # before any Repo write, so a mismatch is a named error instead
  # of a raw pgvector type error.
  @spec validate_embedding_dimension(t()) :: :ok | {:error, :dimension_mismatch}
  defp validate_embedding_dimension(%{embedding: nil}), do: :ok

  defp validate_embedding_dimension(%{embedding: embedding}) do
    expected =
      Application.get_env(:cybernetic, :embeddings, [])
      |> Keyword.get(:dimensions, 768)

    if length(embedding) == expected do
      :ok
    else
      {:error, :dimension_mismatch}
    end
  end

  # embedding_model (§5.2): stamped from the same configuration
  # resolution Embeddings.embed/2 performs — config :model when
  # set, else the provider's embed default. Provenance only.
  @spec embedding_model() :: String.t() | nil
  defp embedding_model do
    config = Application.get_env(:cybernetic, :embeddings, [])

    case Keyword.get(config, :model) do
      model when is_binary(model) ->
        model

      _ ->
        provider_default_model(Keyword.get(config, :provider, :ollama))
    end
  end

  # The embed-path defaults in the providers' own code
  # (Providers.Ollama embed uses "nomic-embed-text";
  # Providers.OpenAI embed uses "text-embedding-3-small").
  @spec provider_default_model(term()) :: String.t() | nil
  defp provider_default_model(:ollama), do: "nomic-embed-text"
  defp provider_default_model(:openai), do: "text-embedding-3-small"

  defp provider_default_model(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :embedding_model, 0) do
      module.embedding_model()
    else
      nil
    end
  end

  defp provider_default_model(_other), do: nil

  @spec search_pgvector(embedding(), String.t() | nil, pos_integer()) ::
          {:ok, [{container_id(), float()}]} | {:error, term()}
  defp search_pgvector(query_embedding, tenant_id, k) do
    case attempt_repo(fn -> run_vector_query(query_embedding, tenant_id, k) end) do
      {:ok, results} -> {:ok, results}
      :unavailable -> {:error, :repo_unavailable}
    end
  end

  @spec run_vector_query(embedding(), String.t() | nil, pos_integer()) ::
          [{container_id(), float()}]
  defp run_vector_query(query_embedding, tenant_id, k) do
    vector = Pgvector.new(query_embedding)

    query =
      from(c in ContainerRow,
        where: c.status == "indexed",
        order_by: fragment("embedding <=> ?", ^vector),
        limit: ^k,
        select: {c.id, fragment("embedding <=> ?", ^vector)}
      )

    query =
      if tenant_id do
        from(c in query, where: c.tenant_id == ^tenant_id)
      else
        query
      end

    Repo.all(query)
  end
end
