defmodule Cybernetic.Content.Connectors.Connector do
  @moduledoc """
  Behaviour for CMS connectors.

  Connectors integrate external content management systems with the
  Cybernetic platform, enabling content sync and incremental updates.
  Sync is inbound only: connectors read from the CMS and write into
  the platform. There are no write-back callbacks to the CMS.

  Supported CMS types:
  - WordPress (REST API)
  - Contentful (GraphQL)
  - Strapi (REST)
  - Sanity (GROQ)
  - Drupal (JSON:API)
  - Ghost (Content API)
  - Google Drive (Drive API)
  """

  @connectors [
    Cybernetic.Content.Connectors.Contentful,
    Cybernetic.Content.Connectors.Drupal,
    Cybernetic.Content.Connectors.Ghost,
    Cybernetic.Content.Connectors.GoogleDrive,
    Cybernetic.Content.Connectors.Sanity,
    Cybernetic.Content.Connectors.Strapi,
    Cybernetic.Content.Connectors.WordPress
  ]

  @doc """
  All connector implementations in the platform (Phase 4 §2, IP-33).

  This is the single canonical registry list: enumeration paths such
  as `Cybernetic.Content.Supervisor.list_connectors/0` delegate here,
  and a completeness test fails if a module under
  `content/connectors/` declares this behaviour without appearing in
  the list.
  """
  @spec connectors() :: [module()]
  def connectors, do: @connectors

  @type config :: %{
          base_url: String.t(),
          api_key: String.t() | nil,
          credentials: map() | nil,
          options: keyword()
        }

  @type content_item :: %{
          id: String.t(),
          title: String.t(),
          content: binary(),
          content_type: String.t(),
          url: String.t() | nil,
          author: String.t() | nil,
          published_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil,
          metadata: map()
        }

  @type sync_result :: %{
          created: non_neg_integer(),
          updated: non_neg_integer(),
          deleted: non_neg_integer(),
          errors: [{String.t(), term()}]
        }

  @doc """
  Initialize the connector with configuration.
  Returns {:ok, state} or {:error, reason}.
  """
  @callback init(config()) :: {:ok, term()} | {:error, term()}

  @doc """
  Test the connection to the CMS.
  """
  @callback test_connection(term()) :: :ok | {:error, term()}

  @doc """
  List content items with optional filtering.
  """
  @callback list_content(term(), keyword()) :: {:ok, [content_item()]} | {:error, term()}

  @doc """
  Get a single content item by ID.
  """
  @callback get_content(term(), String.t()) :: {:ok, content_item()} | {:error, term()}

  @doc """
  Get content items modified since a given timestamp.
  Used for incremental sync.
  """
  @callback get_changes(term(), DateTime.t()) :: {:ok, [content_item()]} | {:error, term()}

  @doc """
  Sync all content from the CMS.
  Returns counts of created, updated, deleted items.
  """
  @callback sync(term(), keyword()) :: {:ok, sync_result()} | {:error, term()}

  @doc """
  Clean up connector resources.
  """
  @callback cleanup(term()) :: :ok

  # Optional callbacks with default implementations
  @optional_callbacks [cleanup: 1]

  @doc """
  Req options for the connector HTTP stub seam (Phase 4, WP2).

  Every connector `Req` call site inside its `make_request` threads
  this in. When the `:cybernetic, :connector_req_plug` application env
  is set (tests set it to `{Req.Test, name}`), requests route through
  that plug; unset, requests are plain HTTPS as before. The seam is
  config-driven so production behaviour is unchanged by construction.
  Drive's two out-of-helper sites (OAuth refresh, `download_binary`)
  are deliberately excluded — see WP2 in the Phase 4 design.
  """
  @spec req_plug_opts() :: keyword()
  def req_plug_opts do
    case Application.get_env(:cybernetic, :connector_req_plug) do
      nil -> []
      plug -> [plug: plug]
    end
  end

  @doc """
  Create a connector instance.
  """
  @spec create(module(), config()) :: {:ok, {module(), term()}} | {:error, term()}
  def create(module, config) do
    case module.init(config) do
      {:ok, state} -> {:ok, {module, state}}
      error -> error
    end
  end

  @doc """
  Test connection for a connector instance.
  """
  @spec test({module(), term()}) :: :ok | {:error, term()}
  def test({module, state}) do
    module.test_connection(state)
  end

  @doc """
  List content from a connector instance.
  """
  @spec list({module(), term()}, keyword()) :: {:ok, [content_item()]} | {:error, term()}
  def list({module, state}, opts \\ []) do
    module.list_content(state, opts)
  end

  @doc """
  Get single item from a connector instance.
  """
  @spec get({module(), term()}, String.t()) :: {:ok, content_item()} | {:error, term()}
  def get({module, state}, id) do
    module.get_content(state, id)
  end

  @doc """
  Get changes since timestamp from a connector instance.
  """
  @spec changes({module(), term()}, DateTime.t()) :: {:ok, [content_item()]} | {:error, term()}
  def changes({module, state}, since) do
    module.get_changes(state, since)
  end

  @doc """
  Run sync for a connector instance.
  """
  @spec sync({module(), term()}, keyword()) :: {:ok, sync_result()} | {:error, term()}
  def sync({module, state}, opts \\ []) do
    module.sync(state, opts)
  end

  @doc """
  Cleanup a connector instance.
  """
  @spec cleanup({module(), term()}) :: :ok
  def cleanup({module, state}) do
    if function_exported?(module, :cleanup, 1) do
      module.cleanup(state)
    else
      :ok
    end
  end
end
