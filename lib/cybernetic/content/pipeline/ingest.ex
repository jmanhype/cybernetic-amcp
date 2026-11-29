defmodule Cybernetic.Content.Pipeline.Ingest do
  @moduledoc """
  Content Ingest Pipeline façade: processes external content into
  semantic containers through the stage chain in
  `Cybernetic.Content.Pipeline.Runner` (Fetch -> Normalize ->
  Extract -> Containerize).

  Two execution shapes:

  - **Synchronous** (`ingest/4`, `ingest_url/4`, `ingest_file/4`,
    `ingest_content/4`, `ingest_batch/3`): runs the stage chain in
    process and returns the pipeline result. Raw-binary sources
    live here — this is their only home.
  - **Queued** (`queue_ingest/4`): enqueues an Oban job on the
    `:ingest` queue, performed by `Cybernetic.Workers.IngestWorker`.
    Queued jobs are durable: they survive this process and this
    GenServer entirely. Retry is Oban's — attempts with backoff at
    the job layer; the fetch inside the chain keeps `retry: false`
    so retry exists at exactly one layer.

  Queued-job contract (Phase 4 §4):

  - **Args restriction:** Oban args are JSON, so `queue_ingest`
    accepts URL and path sources only. A raw-binary `content`
    source is rejected with
    `{:error, :content_source_requires_sync_ingest}` — use
    `ingest_content/4`. A path source must be readable on the node
    that executes the job. The container server must be
    addressable by registered name (an atom, or a pid with a
    registered name — the default `SemanticContainer` qualifies);
    its name is stamped into the job args.
  - **Where results live:** Oban discards `perform`'s return
    value, so the worker persists each result to the
    `ingest_results` table inside `perform`. `get_job/2` merges
    the two stores: status and attempts are Oban-backed while the
    job row lives; the result is the durable record.
  - **Retention:** `ingest_results` rows are not pruned in this
    phase's scope. The Oban overlay is Pruner-bounded (60 s for
    completed/discarded jobs under the dev config's bare Pruner
    default, 7 days under prod's runtime override). After the
    Oban row is pruned, `get_job/2` returns the persisted result
    with `attempt: nil`. An id in neither store returns
    `{:error, :not_found}`.
  - `get_job/2` reads the stores directly (it is not mediated by
    this GenServer), and `stats/1` counts synchronous ingests
    only — queued-job observability is `get_job/2` and Oban's own
    surface.
  """

  use GenServer
  require Logger

  alias Cybernetic.Content.Pipeline.Runner
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.IngestResult
  alias Cybernetic.Workers.IngestWorker

  # Types
  @type source :: Runner.source()

  @type pipeline_result :: Runner.pipeline_result()

  @type job :: %{
          id: String.t(),
          source: source(),
          tenant_id: String.t(),
          options: keyword(),
          status: :pending | :processing | :completed | :failed,
          result: pipeline_result() | nil,
          attempt: non_neg_integer() | nil,
          created_at: DateTime.t(),
          started_at: DateTime.t() | nil,
          completed_at: DateTime.t() | nil
        }

  # Configuration
  @max_concurrent 10
  @fetch_timeout 30_000

  # Client API

  @doc "Start the ingest pipeline server"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Ingest content from a URL"
  @spec ingest_url(GenServer.server(), String.t(), String.t(), keyword()) ::
          {:ok, pipeline_result()} | {:error, term()}
  def ingest_url(server \\ __MODULE__, url, tenant_id, opts \\ []) do
    source = %{url: url, path: nil, content: nil, content_type: nil}
    ingest(server, source, tenant_id, opts)
  end

  @doc "Ingest content from a file path"
  @spec ingest_file(GenServer.server(), String.t(), String.t(), keyword()) ::
          {:ok, pipeline_result()} | {:error, term()}
  def ingest_file(server \\ __MODULE__, path, tenant_id, opts \\ []) do
    source = %{url: nil, path: path, content: nil, content_type: nil}
    ingest(server, source, tenant_id, opts)
  end

  @doc "Ingest raw content directly"
  @spec ingest_content(GenServer.server(), binary(), String.t(), keyword()) ::
          {:ok, pipeline_result()} | {:error, term()}
  def ingest_content(server \\ __MODULE__, content, tenant_id, opts \\ []) do
    content_type = Keyword.get(opts, :content_type)
    source = %{url: nil, path: nil, content: content, content_type: content_type}
    ingest(server, source, tenant_id, opts)
  end

  @doc "Ingest from a source map"
  @spec ingest(GenServer.server(), source(), String.t(), keyword()) ::
          {:ok, pipeline_result()} | {:error, term()}
  def ingest(server \\ __MODULE__, source, tenant_id, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 60_000)
    GenServer.call(server, {:ingest, source, tenant_id, opts}, timeout)
  end

  @doc "Ingest multiple items in batch"
  @spec ingest_batch(GenServer.server(), [{source(), String.t(), keyword()}], keyword()) ::
          {:ok, [pipeline_result()]}
  def ingest_batch(server \\ __MODULE__, items, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 300_000)
    GenServer.call(server, {:ingest_batch, items, opts}, timeout)
  end

  @doc """
  Queue an async ingest job on Oban's `:ingest` queue and return
  its job id (the Oban job id as a string).

  URL and path sources only — a raw-binary `content` source
  returns `{:error, :content_source_requires_sync_ingest}` and
  enqueues nothing.
  """
  @spec queue_ingest(GenServer.server(), source(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def queue_ingest(server \\ __MODULE__, source, tenant_id, opts \\ []) do
    GenServer.call(server, {:queue_ingest, source, tenant_id, opts})
  end

  @doc """
  Read a queued job: the durable `ingest_results` record merged
  with the live Oban overlay (status, attempt) while the Oban row
  lives. After the row is pruned, returns the persisted result
  with `attempt: nil`. Reads the stores directly; the `server`
  argument is retained for API compatibility.
  """
  @spec get_job(GenServer.server(), String.t()) :: {:ok, job()} | {:error, :not_found}
  def get_job(_server \\ __MODULE__, job_id) do
    case parse_job_id(job_id) do
      {:ok, numeric_id} ->
        oban_job = Repo.get(Oban.Job, numeric_id)
        result_row = Repo.get(IngestResult, Integer.to_string(numeric_id))
        merge_job_view(Integer.to_string(numeric_id), oban_job, result_row)

      :error ->
        {:error, :not_found}
    end
  end

  @doc "Get pipeline statistics (synchronous ingests only)"
  @spec stats(GenServer.server()) :: map()
  def stats(server \\ __MODULE__) do
    GenServer.call(server, :stats)
  end

  # Server Implementation

  @impl true
  def init(opts) do
    Logger.info("Ingest Pipeline starting")

    state = %{
      container_server: Keyword.get(opts, :container_server, SemanticContainer),
      max_concurrent: Keyword.get(opts, :max_concurrent, @max_concurrent),
      stats: %{
        total_ingested: 0,
        total_failed: 0,
        total_bytes: 0,
        avg_duration_ms: 0
      }
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:ingest, source, tenant_id, opts}, _from, state) do
    result = Runner.run(source, tenant_id, opts, state.container_server)
    new_state = update_stats(state, result)
    {:reply, {:ok, result}, new_state}
  end

  @impl true
  def handle_call({:ingest_batch, items, _opts}, _from, state) do
    # Process items with limited concurrency
    results =
      items
      |> Task.async_stream(
        fn {source, tenant_id, opts} ->
          Runner.run(source, tenant_id, opts, state.container_server)
        end,
        max_concurrency: state.max_concurrent,
        timeout: @fetch_timeout * 3
      )
      |> Enum.map(fn
        {:ok, result} ->
          result

        {:exit, reason} ->
          %{
            id: nil,
            status: :failed,
            container_id: nil,
            bytes_ingested: 0,
            error: reason,
            duration_ms: 0
          }
      end)

    new_state = Enum.reduce(results, state, &update_stats(&2, &1))
    {:reply, {:ok, results}, new_state}
  end

  @impl true
  def handle_call({:queue_ingest, source, tenant_id, opts}, _from, state) do
    {:reply, enqueue(source, tenant_id, opts, state), state}
  end

  @impl true
  def handle_call(:stats, _from, state) do
    {:reply, state.stats, state}
  end

  # Queued ingest (Oban)

  @spec enqueue(source(), String.t(), keyword(), map()) ::
          {:ok, String.t()} | {:error, term()}
  defp enqueue(source, tenant_id, opts, state) do
    with :ok <- validate_queue_source(source),
         {:ok, server_name} <- container_server_name(opts, state) do
      args = %{
        "url" => source.url,
        "path" => source.path,
        "content_type" => source.content_type,
        "tenant_id" => tenant_id,
        "container_server" => server_name,
        "source_url" => Keyword.get(opts, :source_url)
      }

      case Oban.insert(IngestWorker.new(args)) do
        {:ok, %Oban.Job{id: id}} -> {:ok, Integer.to_string(id)}
        {:error, _} = error -> error
      end
    end
  end

  @spec validate_queue_source(source()) :: :ok | {:error, term()}
  defp validate_queue_source(%{content: content}) when is_binary(content) do
    {:error, :content_source_requires_sync_ingest}
  end

  defp validate_queue_source(%{url: url}) when is_binary(url), do: :ok
  defp validate_queue_source(%{path: path}) when is_binary(path), do: :ok
  defp validate_queue_source(_source), do: {:error, :invalid_source}

  # The queued job must be able to address the container server
  # from whatever node executes it: registered names only.
  @spec container_server_name(keyword(), map()) ::
          {:ok, String.t()} | {:error, :container_server_not_addressable}
  defp container_server_name(opts, state) do
    server = Keyword.get(opts, :container_server, state.container_server)

    cond do
      is_atom(server) ->
        {:ok, Atom.to_string(server)}

      is_pid(server) ->
        case Process.info(server, :registered_name) do
          {:registered_name, name} when is_atom(name) -> {:ok, Atom.to_string(name)}
          _ -> {:error, :container_server_not_addressable}
        end

      true ->
        {:error, :container_server_not_addressable}
    end
  end

  # get_job merge (retention contract in the moduledoc)

  @spec parse_job_id(String.t()) :: {:ok, integer()} | :error
  defp parse_job_id(job_id) when is_binary(job_id) do
    case Integer.parse(job_id) do
      {id, ""} -> {:ok, id}
      _ -> :error
    end
  end

  defp parse_job_id(_), do: :error

  @spec merge_job_view(String.t(), Oban.Job.t() | nil, IngestResult.t() | nil) ::
          {:ok, job()} | {:error, :not_found}
  defp merge_job_view(_job_id, nil, nil), do: {:error, :not_found}

  defp merge_job_view(job_id, nil, %IngestResult{} = row) do
    {:ok,
     %{
       id: job_id,
       source: %{url: nil, path: nil, content: nil, content_type: nil},
       tenant_id: row.tenant_id,
       options: [],
       status: status_from_result(row.status),
       result: result_view(row),
       attempt: nil,
       created_at: row.inserted_at,
       started_at: nil,
       completed_at: row.updated_at
     }}
  end

  defp merge_job_view(job_id, %Oban.Job{} = oban_job, row) do
    {:ok,
     %{
       id: job_id,
       source: source_from_args(oban_job.args),
       tenant_id: oban_job.args["tenant_id"],
       options: [],
       status: status_from_oban(oban_job.state),
       result: row && result_view(row),
       attempt: oban_job.attempt,
       created_at: oban_job.inserted_at,
       started_at: oban_job.attempted_at,
       completed_at:
         oban_job.completed_at || oban_job.discarded_at || oban_job.cancelled_at
     }}
  end

  @spec source_from_args(map()) :: source()
  defp source_from_args(args) do
    %{
      url: args["url"],
      path: args["path"],
      content: nil,
      content_type: args["content_type"]
    }
  end

  @spec status_from_oban(String.t()) :: :pending | :processing | :completed | :failed
  defp status_from_oban("completed"), do: :completed
  defp status_from_oban("discarded"), do: :failed
  # A cancelled job is the :skipped outcome: terminal, not a
  # failure — the result row carries the distinction.
  defp status_from_oban("cancelled"), do: :completed
  defp status_from_oban("executing"), do: :processing
  defp status_from_oban(_other), do: :pending

  @spec status_from_result(String.t()) :: :completed | :failed
  defp status_from_result("failed"), do: :failed
  defp status_from_result(_other), do: :completed

  @spec result_view(IngestResult.t()) :: pipeline_result()
  defp result_view(row) do
    %{
      id: row.id,
      status: String.to_existing_atom(row.status),
      container_id: row.container_id,
      bytes_ingested: row.bytes_ingested,
      # The stored error is inspect-encoded (the results table is
      # JSON/text-safe by construction).
      error: row.error,
      duration_ms: row.duration_ms
    }
  end

  # Stats (synchronous path only)

  @spec update_stats(map(), pipeline_result()) :: map()
  defp update_stats(state, %{status: :success, duration_ms: duration} = result) do
    old_total = state.stats.total_ingested
    new_total = old_total + 1
    old_avg = state.stats.avg_duration_ms
    bytes_ingested = Map.get(result, :bytes_ingested, 0)

    new_avg_duration =
      if old_total == 0 do
        duration
      else
        div(old_avg * old_total + duration, new_total)
      end

    new_stats =
      state.stats
      |> Map.put(:total_ingested, new_total)
      |> Map.put(:avg_duration_ms, new_avg_duration)
      |> Map.update!(:total_bytes, &(&1 + bytes_ingested))

    %{state | stats: new_stats}
  end

  defp update_stats(state, %{status: :failed}) do
    new_stats = Map.update!(state.stats, :total_failed, &(&1 + 1))
    %{state | stats: new_stats}
  end

  defp update_stats(state, _), do: state
end
