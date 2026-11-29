defmodule Cybernetic.Content.Connectors.Contentful do
  @moduledoc """
  Contentful Content Delivery API connector.

  Connects to Contentful spaces via the Content Delivery API to sync
  entries, assets, and content types.

  Configuration:
  - base_url: Optional custom API URL (defaults to Contentful CDN)
  - api_key: Content Delivery API access token (required)
  - credentials: %{space_id: "...", environment: "master"}
  - options: content_types, include depth, locale

  Supports:
  - Entry listing with content type filtering
  - Asset sync
  - Incremental sync via sync API
  - Multiple locales
  
  ## VSM Architecture

  This connector operates as part of System 1 (Operations) in the Viable
  System Model, handling the operational data flow from external CMS systems
  into the Cybernetic content pipeline.
  """

  @behaviour Cybernetic.Content.Connectors.Connector

  alias Cybernetic.Content.Connectors.SyncSupport
  alias Cybernetic.Content.SyncLedger

  require Logger

  alias Cybernetic.Content.Connectors.Connector

  @cdn_base "https://cdn.contentful.com"
  @preview_base "https://preview.contentful.com"
  @default_include 2
  @default_limit 100
  @max_limit 1000
  @request_timeout 30_000
  @fuse_name :contentful_connector_fuse
  @fuse_opts {{:standard, 5, 60_000}, {:reset, 30_000}}

  # Callbacks

  @doc "Initialize the connector with the given configuration"
  @spec init(Connector.config()) :: {:ok, term()} | {:error, term()}
  @impl Connector
  def init(config) do
    api_key = Map.fetch!(config, :api_key)
    credentials = Map.fetch!(config, :credentials)
    space_id = Map.fetch!(credentials, :space_id)
    environment = Map.get(credentials, :environment, "master")
    options = Map.get(config, :options, [])

    base_url =
      if Keyword.get(options, :preview, false) do
        @preview_base
      else
        Map.get(config, :base_url, @cdn_base)
      end

    state = %{
      api_key: api_key,
      space_id: space_id,
      environment: environment,
      base_url: "#{base_url}/spaces/#{space_id}/environments/#{environment}",
      include: Keyword.get(options, :include, @default_include),
      limit: Keyword.get(options, :limit, @default_limit) |> min(@max_limit),
      content_types: Keyword.get(options, :content_types),
      locale: Keyword.get(options, :locale, "*"),
      sync_token: nil
    }

    # Install circuit breaker if not already installed
    :fuse.install(@fuse_name, @fuse_opts)
    {:ok, state}
  end

  @doc "Test that the connection to the CMS is working"
  @spec test_connection(term()) :: :ok | {:error, term()}
  @impl Connector
  def test_connection(state) do
    url = "#{state.base_url}/content_types?limit=1"

    case make_request(state, url) do
      {:ok, %{status: 200}} ->
        :ok

      {:ok, %{status: 401}} ->
        {:error, :unauthorized}

      {:ok, %{status: 404}} ->
        {:error, :space_not_found}

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "List content items with optional filtering"
  @spec list_content(term(), keyword()) :: {:ok, [Connector.content_item()]} | {:error, term()}
  @impl Connector
  def list_content(state, opts \\ []) do
    content_type = Keyword.get(opts, :content_type, state.content_types)
    skip = Keyword.get(opts, :skip, 0)
    limit = Keyword.get(opts, :limit, state.limit)

    query_params = %{
      skip: skip,
      limit: limit,
      include: state.include,
      locale: state.locale
    }

    query_params =
      if content_type do
        Map.put(query_params, :content_type, content_type)
      else
        query_params
      end

    url = "#{state.base_url}/entries?" <> URI.encode_query(query_params)

    case make_request(state, url) do
      {:ok, %{status: 200, body: body}} ->
        entries = Map.get(body, "items", [])
        includes = Map.get(body, "includes", %{})
        items = Enum.map(entries, &parse_entry(&1, includes))
        {:ok, items}

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Get a specific content item by ID"
  @spec get_content(term(), String.t()) :: {:ok, Connector.content_item()} | {:error, term()}
  @impl Connector
  def get_content(state, id) do
    url = "#{state.base_url}/entries/#{id}?include=#{state.include}&locale=#{state.locale}"

    case make_request(state, url) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, parse_entry(body, %{})}

      {:ok, %{status: 404}} ->
        {:error, :not_found}

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Get content items that have changed since the given timestamp"
  @spec get_changes(term(), DateTime.t()) :: {:ok, [Connector.content_item()]} | {:error, term()}
  @impl Connector
  def get_changes(state, since) do
    # Contentful Sync API. When a sync token exists it governs alone;
    # the client-side since filter applies only to the initial,
    # tokenless walk (Phase 4 §3.1, advisory A9). Deletion records and
    # the derived next token are sync/2's concern, not this
    # behaviour's return shape.
    url =
      if state.sync_token do
        "#{state.base_url}/sync?sync_token=#{state.sync_token}"
      else
        "#{state.base_url}/sync?initial=true"
      end

    case fetch_sync_pages(state, url, [], []) do
      {:ok, items, _deletions, _next_token} ->
        if state.sync_token do
          {:ok, items}
        else
          {:ok, filter_since(items, since)}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec filter_since([Connector.content_item()], DateTime.t()) :: [Connector.content_item()]
  defp filter_since(items, since) do
    Enum.filter(items, fn item ->
      case item.updated_at do
        nil -> true
        dt -> DateTime.compare(dt, since) != :lt
      end
    end)
  end

  @doc "Synchronize content from the CMS to the container server"
  @spec sync(term(), keyword()) :: {:ok, Connector.sync_result()} | {:error, term()}
  @impl Connector
  def sync(state, opts \\ []) do
    opts = Keyword.put_new(opts, :run_started_at, DateTime.utc_now())
    tenant_id = Keyword.get(opts, :tenant_id)

    case SyncSupport.container_server(opts) do
      {:error, :no_container_server} = error ->
        SyncSupport.record_sync(__MODULE__, state, opts, %{error: "no_container_server"})
        error

      {:ok, container_server} ->
        token =
          Keyword.get(opts, :sync_token) || ledger_sync_token(state, opts) ||
            state.sync_token

        url =
          if token do
            "#{state.base_url}/sync?sync_token=#{token}"
          else
            "#{state.base_url}/sync?initial=true"
          end

        case fetch_sync_pages(state, url, [], []) do
          {:error, reason} ->
            SyncSupport.record_sync(__MODULE__, state, opts, %{error: inspect(reason)})
            {:error, reason}

          {:ok, upserts, deletions, next_token} ->
            upserts =
              if token do
                upserts
              else
                filter_since(upserts, SyncSupport.since_for(__MODULE__, state, opts))
              end

            {result, _applied} =
              SyncSupport.apply_items(upserts, &process_item(&1, container_server, tenant_id))

            case apply_deletions(deletions, container_server, tenant_id) do
              {:error, reason} ->
                # A failed purge fails the run's token commit with it
                # (Phase 4 §3.2): the token is not advanced past a
                # deletion that did not happen.
                SyncSupport.record_sync(__MODULE__, state, opts, %{
                  created: result.created,
                  updated: result.updated,
                  errors: length(result.errors),
                  error: inspect(reason)
                })

                {:error, {:deletion_failed, reason}}

              {:ok, purged, absent} ->
                result = %{result | deleted: purged}

                committed =
                  if tenant_id && next_token do
                    SyncLedger.commit_for(
                      __MODULE__,
                      state,
                      opts,
                      %{"sync_token" => next_token},
                      result
                    )
                  else
                    :ok
                  end

                SyncSupport.record_sync(__MODULE__, state, opts, %{
                  created: result.created,
                  updated: result.updated,
                  deleted: purged,
                  deletions_absent: absent,
                  errors: length(result.errors),
                  token_committed: committed == :ok and not is_nil(tenant_id)
                })

                {:ok, result}
            end
        end
    end
  end

  @spec ledger_sync_token(map(), keyword()) :: String.t() | nil
  defp ledger_sync_token(state, opts) do
    case SyncLedger.fetch_for(__MODULE__, state, opts) do
      {:ok, %{"sync_token" => token}} when is_binary(token) -> token
      _ -> nil
    end
  end

  @spec apply_deletions([map()], GenServer.server(), String.t() | nil) ::
          {:ok, non_neg_integer(), non_neg_integer()} | {:error, term()}
  defp apply_deletions(_deletions, _server, nil), do: {:ok, 0, 0}

  defp apply_deletions(deletions, server, tenant_id) do
    Enum.reduce_while(deletions, {:ok, 0, 0}, fn deletion, {:ok, purged, absent} ->
      case SyncSupport.purge_source(server, tenant_id, "contentful", deletion.id) do
        {:ok, p, a} -> {:cont, {:ok, purged + p, absent + a}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "Clean up any resources held by the connector"
  @spec cleanup(term()) :: :ok
  @impl Connector
  def cleanup(_state), do: :ok

  # Private Functions

  @spec make_request(map(), String.t()) :: {:ok, Req.Response.t()} | {:error, term()}
  defp make_request(state, url) do
    headers = [
      {"authorization", "Bearer #{state.api_key}"},
      {"content-type", "application/json"}
    ]

    case :fuse.ask(@fuse_name, :sync) do
      :ok ->
        case Req.get(
               url,
               [
                 headers: headers,
                 receive_timeout: @request_timeout,
                 decode_json: [keys: :strings]
               ] ++ Connector.req_plug_opts()
             ) do
          {:ok, response} ->
            {:ok, response}

          {:error, reason} ->
            :fuse.melt(@fuse_name)
            {:error, reason}
        end

      :blown ->
        {:error, :circuit_breaker_open}

      {:error, :not_found} ->
        # Fuse not installed, proceed without protection
        Req.get(
          url,
          [
            headers: headers,
            receive_timeout: @request_timeout,
            decode_json: [keys: :strings]
          ] ++ Connector.req_plug_opts()
        )
    end
  rescue
    e ->
      :fuse.melt(@fuse_name)
      {:error, Exception.message(e)}
  end

  @spec parse_entry(map(), map()) :: Connector.content_item()
  defp parse_entry(entry, includes) do
    sys = entry["sys"] || %{}
    fields = entry["fields"] || %{}

    # Get content from common field names
    content = extract_content(fields)
    title = extract_field(fields, ["title", "name", "headline"])

    %{
      id: sys["id"] || "",
      title: title || "",
      content: content,
      content_type: "application/json",
      url: nil,
      author: extract_author(fields, includes),
      published_at: parse_datetime(sys["createdAt"]),
      updated_at: parse_datetime(sys["updatedAt"]),
      metadata: %{
        content_type_id: get_in(sys, ["contentType", "sys", "id"]),
        space_id: get_in(sys, ["space", "sys", "id"]),
        environment_id: get_in(sys, ["environment", "sys", "id"]),
        revision: sys["revision"],
        locale: sys["locale"],
        fields: fields
      }
    }
  end

  @spec extract_content(map()) :: String.t()
  defp extract_content(fields) do
    # Try common content field names
    content_fields = ["body", "content", "text", "description", "richText"]

    Enum.find_value(content_fields, "", fn field ->
      case Map.get(fields, field) do
        nil -> nil
        value when is_binary(value) -> value
        value when is_map(value) -> Jason.encode!(value)
        _ -> nil
      end
    end)
  end

  @spec extract_field(map(), [String.t()]) :: String.t() | nil
  defp extract_field(fields, field_names) do
    Enum.find_value(field_names, fn name ->
      case Map.get(fields, name) do
        nil -> nil
        value when is_binary(value) -> value
        value when is_map(value) -> Map.get(value, "en-US") || Map.values(value) |> List.first()
        _ -> nil
      end
    end)
  end

  @spec extract_author(map(), map()) :: String.t() | nil
  defp extract_author(fields, includes) do
    case Map.get(fields, "author") do
      %{"sys" => %{"id" => author_id}} ->
        find_included_entry(includes, author_id)
        |> case do
          %{"fields" => %{"name" => name}} -> name
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @spec find_included_entry(map(), String.t()) :: map() | nil
  defp find_included_entry(includes, id) do
    entries = Map.get(includes, "Entry", [])
    Enum.find(entries, fn e -> get_in(e, ["sys", "id"]) == id end)
  end

  @spec parse_datetime(String.t() | nil) :: DateTime.t() | nil
  defp parse_datetime(nil), do: nil

  defp parse_datetime(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  # The Sync API walk. Returns upserts (Entries), deletion records
  # (DeletedEntry / DeletedAsset), and the continuation token derived
  # from the terminal page's nextSyncUrl — the raw URL is never what
  # gets committed (Phase 4 §3.2). Asset items are dropped
  # deliberately: assets are never ingested (advisory A1).
  @spec fetch_sync_pages(map(), String.t(), [Connector.content_item()], [map()]) ::
          {:ok, [Connector.content_item()], [map()], String.t() | nil} | {:error, term()}
  defp fetch_sync_pages(state, url, acc, deletions) do
    case make_request(state, url) do
      {:ok, %{status: 200, body: body}} ->
        items = Map.get(body, "items", [])
        includes = Map.get(body, "includes", %{})

        {entries, page_deletions} =
          Enum.reduce(items, {[], []}, fn item, {entries, deletions} ->
            case get_in(item, ["sys", "type"]) do
              "Entry" -> {[parse_entry(item, includes) | entries], deletions}
              "DeletedEntry" -> {entries, [%{id: get_in(item, ["sys", "id"])} | deletions]}
              "DeletedAsset" -> {entries, [%{id: get_in(item, ["sys", "id"])} | deletions]}
              _other -> {entries, deletions}
            end
          end)

        parsed = Enum.reverse(entries)
        page_deletions = Enum.reverse(page_deletions)

        case Map.get(body, "nextPageUrl") do
          nil ->
            next_token = sync_token_from_url(Map.get(body, "nextSyncUrl"))
            {:ok, acc ++ parsed, deletions ++ page_deletions, next_token}

          next_url ->
            fetch_sync_pages(state, next_url, acc ++ parsed, deletions ++ page_deletions)
        end

      {:ok, %{status: status}} ->
        {:error, {:http_error, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec sync_token_from_url(String.t() | nil) :: String.t() | nil
  defp sync_token_from_url(nil), do: nil

  defp sync_token_from_url(url) do
    case URI.parse(url).query do
      nil -> nil
      query -> query |> URI.decode_query() |> Map.get("sync_token")
    end
  end

  @spec process_item(Connector.content_item(), module() | nil, String.t() | nil) ::
          {:ok, :created | :updated} | {:error, term()}
  defp process_item(_item, nil, _tenant_id), do: {:error, :no_container_server}
  defp process_item(_item, _server, nil), do: {:error, :no_tenant_id}

  defp process_item(item, container_server, tenant_id) do
    content = Jason.encode!(item.metadata.fields)

    opts = [
      content_type: "application/json",
      metadata:
        Map.merge(item.metadata, %{
          source: "contentful",
          source_id: item.id,
          title: item.title,
          author: item.author
        })
    ]

    content_hash = compute_content_hash(content)
    container_id = "#{tenant_id}:#{String.slice(content_hash, 0, 16)}"

    case Cybernetic.Content.SemanticContainer.get(container_server, container_id) do
      {:ok, _existing} ->
        {:ok, :updated}

      {:error, :not_found} ->
        case Cybernetic.Content.SemanticContainer.create(
               container_server,
               content,
               tenant_id,
               opts
             ) do
          {:ok, _container} ->
            case SyncSupport.purge_prior_versions(
                   container_server,
                   tenant_id,
                   "contentful",
                   item.id,
                   container_id
                 ) do
              :ok -> {:ok, :created}
              {:error, reason} -> {:error, {:supersede_failed, reason}}
            end

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec compute_content_hash(binary()) :: String.t()
  defp compute_content_hash(content) do
    :crypto.hash(:sha256, content)
    |> Base.encode16(case: :lower)
  end
end
