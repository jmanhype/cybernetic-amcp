defmodule Cybernetic.Content.Pipeline.IngestObanTest do
  @moduledoc """
  Phase 4 branch 3 special bars (§7), run against the P5 harness:
  a test-local Oban instance (`testing: :manual` + `drain_queue`)
  with SQL-sandbox ownership covering the Oban tables, the Ingest
  façade allowed to insert through the test's connection.

  Bars: (a) enqueue -> stop the façade entirely -> drain -> the
  job completes and the container exists; (b) an always-failing
  fetch is retried exactly max_attempts times and lands discarded
  with a `:failed` row in `ingest_results`, and a `:skipped`
  outcome cancels without retry with its row present; (c) after a
  simulated Pruner removal of the Oban row, `get_job` returns the
  persisted result with `attempt: nil`; (d) a raw-binary content
  source is rejected with the named error and enqueues nothing;
  (e) a TelegramDispatcher job executes (the `:telegram` queue
  exists). Bar (f) is a grep bar, verified outside ExUnit.
  """
  use ExUnit.Case, async: false
  @moduletag :db_required

  alias Cybernetic.Content.Pipeline.Ingest
  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Repo
  alias Cybernetic.Schemas.Content.IngestResult
  alias Cybernetic.Storage.Adapters.Memory
  alias Cybernetic.Workers.TelegramDispatcher

  @tenant "tenant-ingest"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)

    if Process.whereis(Memory) == nil do
      start_supervised!(Memory)
    end

    Memory.clear()

    previous = Application.get_env(:cybernetic, :storage, [])
    Application.put_env(:cybernetic, :storage, Keyword.put(previous, :adapter, Memory))
    on_exit(fn -> Application.put_env(:cybernetic, :storage, previous) end)

    sc_name = :"ingest_sc_#{System.unique_integer([:positive])}"
    start_supervised!({SemanticContainer, [name: sc_name]})

    # P5: the test-local Oban instance. Queues mirror the two
    # config sites this branch fixes (config.exs + runtime.exs).
    start_supervised!(
      {Oban,
       name: Oban, repo: Repo, testing: :manual, queues: [ingest: 3, telegram: 10], plugins: false}
    )

    server = :"ingest_facade_#{System.unique_integer([:positive])}"

    facade_pid =
      start_supervised!({Ingest, name: server, container_server: sc_name})

    # The façade inserts Oban jobs from its own process; the
    # sandbox connection is the test's.
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), facade_pid)

    %{server: server, facade_pid: facade_pid, sc: sc_name}
  end

  defp tmp_file!(name, content) do
    path =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "ingest-oban-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}-#{name}"
      )

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "bar (a): enqueue, stop the façade, drain — job completes, container created", %{
    server: server,
    facade_pid: facade_pid,
    sc: sc
  } do
    path = tmp_file!("note.txt", "durable ingest survives the façade")

    assert {:ok, job_id} =
             Ingest.queue_ingest(
               server,
               %{url: nil, path: path, content: nil, content_type: "text/plain"},
               @tenant
             )

    # No in-process state is load-bearing: the façade dies here.
    GenServer.stop(facade_pid)

    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :ingest)

    assert {:ok, job} = Ingest.get_job(server, job_id)
    assert job.status == :completed
    assert job.attempt == 1
    assert job.result.id == job_id
    assert job.result.status == :success
    assert job.result.bytes_ingested > 0

    assert {:ok, _container} = SemanticContainer.get(sc, job.result.container_id)
  end

  test "bar (b): always-failing fetch retries exactly max_attempts, fails in ingest_results",
       %{server: server} do
    assert {:ok, job_id} =
             Ingest.queue_ingest(
               server,
               %{
                 url: nil,
                 path:
                   "/nonexistent/definitely-missing-#{System.unique_integer([:positive])}.txt",
                 content: nil,
                 content_type: "text/plain"
               },
               @tenant
             )

    # Each drain executes the currently-due attempt; walk the
    # retry schedule until the job lands in its terminal state.
    oban_job =
      Enum.reduce_while(1..6, nil, fn _, _ ->
        Oban.drain_queue(queue: :ingest, with_scheduled: true)
        job = Repo.get!(Oban.Job, String.to_integer(job_id))

        if job.state in ["discarded", "completed", "cancelled"] do
          {:halt, job}
        else
          {:cont, job}
        end
      end)

    assert oban_job.state == "discarded"
    assert oban_job.attempt == 3
    assert oban_job.errors != []

    assert %IngestResult{status: "failed", error: error} = Repo.get!(IngestResult, job_id)
    assert error =~ "fetch_failed"

    assert {:ok, job} = Ingest.get_job(server, job_id)
    assert job.status == :failed
    assert job.result.status == :failed
  end

  test "bar (b): a skipped outcome cancels without retry and its result row exists", %{
    server: server
  } do
    path = tmp_file!("payload.bin", <<0, 1, 2, 3, 255>>)

    assert {:ok, job_id} =
             Ingest.queue_ingest(
               server,
               %{url: nil, path: path, content: nil, content_type: nil},
               @tenant
             )

    Oban.drain_queue(queue: :ingest, with_scheduled: true)

    oban_job = Repo.get!(Oban.Job, String.to_integer(job_id))
    assert oban_job.state == "cancelled"
    assert oban_job.attempt == 1

    assert %IngestResult{status: "skipped"} = Repo.get!(IngestResult, job_id)

    assert {:ok, job} = Ingest.get_job(server, job_id)
    assert job.result.status == :skipped
  end

  test "bar (c): after the Oban row is pruned, get_job returns the result with attempt nil",
       %{server: server} do
    path = tmp_file!("keep.txt", "retention contract content")

    assert {:ok, job_id} =
             Ingest.queue_ingest(
               server,
               %{url: nil, path: path, content: nil, content_type: "text/plain"},
               @tenant
             )

    assert %{success: 1} = Oban.drain_queue(queue: :ingest)
    assert {:ok, %{attempt: 1}} = Ingest.get_job(server, job_id)

    # Simulated Pruner removal of the Oban row.
    Repo.delete!(Repo.get!(Oban.Job, String.to_integer(job_id)))

    assert {:ok, job} = Ingest.get_job(server, job_id)
    assert job.attempt == nil
    assert job.status == :completed
    assert job.result.status == :success
    assert job.result.container_id != nil

    assert {:error, :not_found} = Ingest.get_job(server, "999999999")
  end

  test "bar (d): raw-binary content source is rejected and enqueues nothing", %{
    server: server
  } do
    assert {:error, :content_source_requires_sync_ingest} =
             Ingest.queue_ingest(
               server,
               %{url: nil, path: nil, content: "raw bytes", content_type: "text/plain"},
               @tenant
             )

    assert Repo.aggregate(Oban.Job, :count) == 0
  end

  test "bar (e): a TelegramDispatcher job executes — the :telegram queue exists" do
    assert {:ok, %Oban.Job{id: id}} =
             TelegramDispatcher.new(%{
               "type" => "telegram_command",
               "command" => "/start",
               "chat_id" => 123,
               "user_id" => 456
             })
             |> Oban.insert()

    Oban.drain_queue(queue: :telegram, with_scheduled: true)

    job = Repo.get!(Oban.Job, id)
    assert job.attempt >= 1
    assert job.state != "available"
  end
end
