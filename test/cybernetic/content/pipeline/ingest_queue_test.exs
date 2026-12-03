defmodule Cybernetic.Content.Pipeline.IngestQueueTest do
  @moduledoc """
  The façade's synchronous contract (Phase 4 branch 3).

  This file previously specified the in-memory queue: `queue_ingest`
  with raw-binary content sources, polled `get_job` lifecycle
  states, and in-process processing-slot bookkeeping. Gate G5
  replaced that machinery with Oban — queued ingest is specified
  by `ingest_oban_test.exs` (the P5 harness bars), and
  `queue_ingest` now rejects content sources by ruling. What
  remains here is the synchronous path that was never the
  durability problem: `ingest_content/4` runs the stage chain in
  process and the stats count it.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Content.Pipeline.Ingest

  defmodule StubContainerServer do
    use GenServer

    def start_link(opts) do
      GenServer.start_link(__MODULE__, opts)
    end

    @impl true
    def init(_opts) do
      {:ok, %{counter: 0}}
    end

    @impl true
    def handle_call({:create, _content, tenant_id, _opts}, _from, state) do
      id = "container-#{state.counter + 1}"
      {:reply, {:ok, %{id: id, tenant_id: tenant_id}}, %{state | counter: state.counter + 1}}
    end
  end

  setup do
    # get_job/2 reads the job stores directly (Phase 4 §4), so the
    # caller needs a sandbox connection.
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Cybernetic.Repo)

    {:ok, container_server} = start_supervised(StubContainerServer)

    server = __MODULE__.IngestServer

    pid =
      start_supervised!(
        {Ingest, name: server, container_server: container_server, max_concurrent: 1}
      )

    {:ok, server: server, pid: pid}
  end

  test "sync ingest_content returns the pipeline result and feeds stats", %{server: server} do
    assert {:ok, result} =
             Ingest.ingest_content(server, "hello", "tenant-1", content_type: "text/plain")

    assert result.status == :success
    assert result.container_id == "container-1"
    assert is_integer(result.bytes_ingested) and result.bytes_ingested > 0

    stats = Ingest.stats(server)
    assert stats.total_ingested == 1
    assert stats.total_bytes == result.bytes_ingested
    assert stats.avg_duration_ms == result.duration_ms
  end

  test "queue_ingest rejects a raw-binary content source with the named error", %{
    server: server
  } do
    assert {:error, :content_source_requires_sync_ingest} =
             Ingest.queue_ingest(
               server,
               %{url: nil, path: nil, content: "hello", content_type: "text/plain"},
               "tenant-1"
             )
  end

  @tag :db_required
  test "get_job for an unknown id is :not_found", %{server: server} do
    assert {:error, :not_found} = Ingest.get_job(server, "424242424")
  end
end
