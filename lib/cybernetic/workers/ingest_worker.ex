defmodule Cybernetic.Workers.IngestWorker do
  @moduledoc """
  Oban worker for queued content ingest (Phase 4 §4).

  Performs one ingest job end-to-end through
  `Cybernetic.Content.Pipeline.Runner` — the same stage chain the
  Ingest GenServer's synchronous path calls. Oban's attempts and
  backoff are the retry mechanism; the fetch inside the chain
  keeps `retry: false` so retry lives at exactly one layer.

  Oban discards `perform`'s return value, so the pipeline result
  is persisted to `ingest_results` (keyed by this job's id as a
  string) inside `perform`, before the return translation:

  - `:success` -> `:ok`
  - `:skipped` -> `{:cancel, reason}` (terminal, no retry)
  - `:failed` -> `{:error, reason}` (Oban retries to max_attempts)

  Args are JSON by construction: URL and path sources only (raw
  binary content cannot round-trip Oban args — `Ingest.queue_ingest/4`
  rejects it with `:content_source_requires_sync_ingest`), plus the
  tenant id and the container server's registered name.
  """
  use Oban.Worker, queue: :ingest, max_attempts: 3

  alias Cybernetic.Content.Pipeline.Runner
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.IngestResult

  @impl Oban.Worker
  def perform(%Oban.Job{id: id, args: args}) do
    job_id = Integer.to_string(id)

    source = %{
      url: args["url"],
      path: args["path"],
      content: nil,
      content_type: args["content_type"]
    }

    opts =
      case args["source_url"] do
        nil -> []
        url -> [source_url: url]
      end

    result =
      Runner.run(source, args["tenant_id"], opts, container_server(args), job_id)

    persist_result(job_id, args["tenant_id"], result)

    case result.status do
      :success -> :ok
      :skipped -> {:cancel, result.error}
      :failed -> {:error, result.error}
    end
  end

  @spec container_server(map()) :: GenServer.server()
  defp container_server(%{"container_server" => name}) when is_binary(name) do
    # The name was an atom when queue_ingest stamped it into the
    # args; to_existing_atom cannot invent atoms from job data.
    String.to_existing_atom(name)
  rescue
    ArgumentError -> SemanticContainer
  end

  defp container_server(_args), do: SemanticContainer

  @spec persist_result(String.t(), String.t(), Runner.pipeline_result()) :: IngestResult.t()
  defp persist_result(job_id, tenant_id, result) do
    attrs = %{
      id: job_id,
      tenant_id: tenant_id,
      status: Atom.to_string(result.status),
      container_id: result.container_id,
      bytes_ingested: result.bytes_ingested,
      error: encode_error(result.error),
      duration_ms: result.duration_ms
    }

    %IngestResult{}
    |> IngestResult.changeset(attrs)
    |> Repo.insert!(
      on_conflict: {:replace_all_except, [:id, :inserted_at]},
      conflict_target: :id
    )
  end

  @spec encode_error(term()) :: String.t() | nil
  defp encode_error(nil), do: nil
  defp encode_error(error), do: inspect(error)
end
