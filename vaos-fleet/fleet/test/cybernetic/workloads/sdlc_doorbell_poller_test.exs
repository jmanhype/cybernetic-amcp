defmodule Cybernetic.Workloads.SDLC.DoorbellPollerTest do
  @moduledoc """
  Tests for the doorbell poller against a local stub server
  (the fleet's hermetic loopback HTTP server) implementing the
  Worker's /stop, /pull and /ack semantics in miniature: the
  pull surface is a drain — records leave the stub only when
  the poller acks them. The poller runs its real HTTP stack
  (Cybernetic.HTTP) against it; no network beyond loopback, no
  real token (an obviously fake one in a temp file).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.EmbeddingsHTTPServer
  alias Cybernetic.Workloads.SDLC.DoorbellPoller

  @token "fake-pull-token-not-a-real-credential"
  @page_size 2

  # ------------------------------------------------------------------
  # The stub Worker
  # ------------------------------------------------------------------

  defp start_stub(records, opts \\ []) do
    {:ok, agent} =
      Agent.start_link(fn ->
        %{
          records: records,
          stop_pushes: [],
          acked: [],
          stop_status: Keyword.get(opts, :stop_status, 200),
          ack_status: Keyword.get(opts, :ack_status, 200),
          fail_pull_after_pages: Keyword.get(opts, :fail_pull_after_pages, nil),
          non_advancing: Keyword.get(opts, :non_advancing, false),
          pull_pages: 0
        }
      end)

    responder = fn req ->
      cond do
        req.method == "POST" and req.path == "/stop" ->
          status = Agent.get(agent, & &1.stop_status)

          if status == 200 do
            Agent.update(agent, fn s ->
              %{s | stop_pushes: s.stop_pushes ++ [Jason.decode!(req.body)]}
            end)

            {200, Jason.encode!(%{status: "ok"})}
          else
            {status, Jason.encode!(%{error: "stub stop failure"})}
          end

        req.method == "POST" and req.path == "/ack" ->
          status = Agent.get(agent, & &1.ack_status)

          if status == 200 do
            %{"keys" => keys} = Jason.decode!(req.body)

            Agent.update(agent, fn s ->
              # In non_advancing mode the stub is non-conforming
              # through and through: it acknowledges the ack but
              # never deletes, and re-offers the record forever.
              kept =
                if s.non_advancing,
                  do: s.records,
                  else: Enum.reject(s.records, fn {key, _} -> key in keys end)

              %{s | records: kept, acked: s.acked ++ keys}
            end)

            {200, Jason.encode!(%{status: "ok", deleted: length(keys)})}
          else
            {status, Jason.encode!(%{error: "stub ack failure"})}
          end

        req.method == "GET" and String.starts_with?(req.path, "/pull") ->
          page =
            Agent.get_and_update(agent, fn s ->
              {s.pull_pages + 1, %{s | pull_pages: s.pull_pages + 1}}
            end)

          fail_after = Agent.get(agent, & &1.fail_pull_after_pages)

          if fail_after != nil and page > fail_after do
            {500, Jason.encode!(%{error: "stub pull failure"})}
          else
            %{"after" => after_key} =
              URI.parse(req.path).query |> URI.query_decoder() |> Map.new()

            all = Agent.get(agent, & &1.records)

            # A non-conforming Worker mode: always re-offers the
            # first record with more: true, never advancing.
            taken =
              if Agent.get(agent, & &1.non_advancing) and all != [] do
                [hd(all)]
              else
                all
                |> Enum.filter(fn {key, _} -> key > after_key end)
                |> Enum.take(@page_size)
              end

            remaining = Enum.filter(all, fn {key, _} -> key > after_key end)

            more =
              if Agent.get(agent, & &1.non_advancing),
                do: all != [],
                else: length(remaining) > length(taken)

            body = %{
              "records" =>
                Enum.map(taken, fn {key, record} ->
                  %{"key" => key, "record" => record}
                end),
              "head_key" =>
                case List.last(taken) do
                  {key, _} -> key
                  nil -> after_key
                end,
              "more" => more
            }

            {200, Jason.encode!(body)}
          end

        true ->
          {404, Jason.encode!(%{error: "not found"})}
      end
    end

    {:ok, _server, base_url} = EmbeddingsHTTPServer.start_link(responder)
    {agent, base_url}
  end

  defp stub_state(agent), do: Agent.get(agent, & &1)

  # ------------------------------------------------------------------
  # Files and config
  # ------------------------------------------------------------------

  defp tmp_config(base_url, dir, overrides \\ %{}) do
    token_file = Path.join(dir, "pull-token")
    File.write!(token_file, @token <> "\n")
    File.chmod!(token_file, 0o600)

    Map.merge(
      %{
        worker_base_url: base_url,
        token_file: token_file,
        outbox_path: Path.join(dir, "outbox.jsonl"),
        audit_dir: Path.join(dir, "audit")
      },
      overrides
    )
  end

  defp write_audit(dir, entries) do
    audit_dir = Path.join(dir, "audit")
    File.mkdir_p!(audit_dir)

    lines =
      Enum.map_join(entries, "\n", fn type ->
        Jason.encode!(%{"seq" => 1, "type" => type, "payload" => %{}})
      end)

    File.write!(Path.join(audit_dir, "audit-2026-12-21.jsonl"), lines <> "\n")
  end

  # The wired configuration: the outbox file exists before the
  # poller ever runs (the poller refuses to create it).
  defp precreate_outbox(config), do: File.write!(config.outbox_path, "")

  defp records(n) do
    for i <- 1..n do
      key = "handoff:" <> String.pad_leading(Integer.to_string(i), 12, "0") <> ":d-#{i}"
      {key, Jason.encode!(%{"n" => i, "delivery_id" => "d-#{i}"})}
    end
  end

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "doorbell-poller-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  # ------------------------------------------------------------------
  # Tests
  # ------------------------------------------------------------------

  test "happy path: stop pushed from the chain fold, records appended verbatim and acked",
       %{dir: dir} do
    recs = records(3)
    {agent, base_url} = start_stub(recs)
    write_audit(dir, ["fleet_global_stop", "fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.stop_state == false
    assert summary.pulled == 3
    assert summary.appended == 3
    assert summary.acked == 3

    # The stop push carried the folded state (latest wins: lifted).
    assert [%{"stopped" => false}] = stub_state(agent).stop_pushes

    # The outbox holds exactly the records, verbatim, one per line.
    expected = Enum.map_join(recs, "\n", fn {_, record} -> record end) <> "\n"
    assert File.read!(config.outbox_path) == expected

    # The drain acked everything: the stub holds nothing, and a
    # second run pulls nothing and appends nothing.
    assert stub_state(agent).records == []
    assert {:ok, second} = DoorbellPoller.run_once(config)
    assert second.pulled == 0
    assert File.read!(config.outbox_path) == expected

    # The single-instance lock was released.
    refute File.exists?(config.outbox_path <> ".poller.lock")
  end

  test "stop derivation: the latest stop record in the chain wins", %{dir: dir} do
    {agent, base_url} = start_stub([])
    write_audit(dir, ["fleet_global_stop_lifted", "fleet_global_stop"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.stop_state == true
    assert [%{"stopped" => true}] = stub_state(agent).stop_pushes
  end

  test "stop derivation folds across files: an early stop is not reset by a later quiet file",
       %{dir: dir} do
    {agent, base_url} = start_stub([])
    write_audit(dir, ["fleet_global_stop"])
    # A second, later chain file with no stop records at all.
    File.write!(
      Path.join([dir, "audit", "audit-2026-12-22.jsonl"]),
      Jason.encode!(%{"seq" => 2, "type" => "fleet_trigger_received", "payload" => %{}}) <>
        "\n"
    )

    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.stop_state == true
    assert [%{"stopped" => true}] = stub_state(agent).stop_pushes
  end

  test "corrupt audit chain refuses the run: no push, no pull", %{dir: dir} do
    {agent, base_url} = start_stub(records(1))
    audit_dir = Path.join(dir, "audit")
    File.mkdir_p!(audit_dir)

    File.write!(
      Path.join(audit_dir, "audit-2026-12-21.jsonl"),
      Jason.encode!(%{"seq" => 1, "type" => "fleet_global_stop", "payload" => %{}}) <>
        "\n" <> "{not json\n" <>
        Jason.encode!(%{"seq" => 3, "type" => "fleet_global_stop_lifted", "payload" => %{}}) <>
        "\n"
    )

    config = tmp_config(base_url, dir)

    assert {:error, :audit_chain_corrupt} = DoorbellPoller.run_once(config)
    assert stub_state(agent).stop_pushes == []
    assert stub_state(agent).pull_pages == 0
    assert length(stub_state(agent).records) == 1
    refute File.exists?(config.outbox_path)
  end

  test "token file with open permissions is refused before any HTTP", %{dir: dir} do
    {agent, base_url} = start_stub(records(1))
    write_audit(dir, [])
    config = tmp_config(base_url, dir)
    File.chmod!(config.token_file, 0o644)

    assert {:error, {:token_file, :token_file_too_open}} = DoorbellPoller.run_once(config)
    assert stub_state(agent).stop_pushes == []
    assert stub_state(agent).pull_pages == 0
    refute File.exists?(config.outbox_path)
  end

  test "missing audit chain refuses the run: no push, no pull", %{dir: dir} do
    {agent, base_url} = start_stub(records(1))
    config = tmp_config(base_url, dir)

    assert {:error, :audit_chain_unreadable} = DoorbellPoller.run_once(config)
    assert stub_state(agent).stop_pushes == []
    assert stub_state(agent).pull_pages == 0
    refute File.exists?(config.outbox_path)
  end

  test "a held lock refuses the run before any HTTP", %{dir: dir} do
    {agent, base_url} = start_stub(records(1))
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    File.write!(config.outbox_path <> ".poller.lock", "pid other\n")

    assert {:error, :poller_lock_held} = DoorbellPoller.run_once(config)
    assert stub_state(agent).stop_pushes == []
    assert stub_state(agent).pull_pages == 0
    refute File.exists?(config.outbox_path)
  end

  test "lost ack after a durable append re-offers the records: duplicates, nothing lost",
       %{dir: dir} do
    recs = records(2)
    {agent, base_url} = start_stub(recs, ack_status: 500)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    # The append lands and fsyncs; the ack fails, so the run
    # errors and the records stay in the Worker's store.
    assert {:error, {:ack_failed, 500}} = DoorbellPoller.run_once(config)
    assert length(stub_state(agent).records) == 2

    expected_once = Enum.map_join(recs, "\n", fn {_, record} -> record end) <> "\n"
    assert File.read!(config.outbox_path) == expected_once

    # The stub recovers; the next run re-pulls and appends the
    # same records a second time (duplicates are the fleet
    # claim's problem by design), then acks them away.
    Agent.update(agent, &%{&1 | ack_status: 200})
    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.appended == 2
    assert File.read!(config.outbox_path) == expected_once <> expected_once
    assert stub_state(agent).records == []
  end

  test "torn tail is truncated before appending, never glued onto the next record",
       %{dir: dir} do
    recs = records(1)
    {_agent, base_url} = start_stub(recs)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)

    good = Jason.encode!(%{"n" => 0, "delivery_id" => "d-0"})
    File.write!(config.outbox_path, good <> "\n" <> "torn-frag")

    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.repaired_tail_bytes == byte_size("torn-frag")

    assert File.read!(config.outbox_path) ==
             good <> "\n" <> elem(List.first(recs), 1) <> "\n"
  end

  test "stop push failure aborts the run: nothing pulled, nothing appended", %{dir: dir} do
    {agent, base_url} = start_stub(records(1), stop_status: 500)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)

    assert {:error, {:stop_push_failed, 500}} = DoorbellPoller.run_once(config)
    refute File.exists?(config.outbox_path)
    assert length(stub_state(agent).records) == 1
  end

  test "pull failure mid-drain keeps the completed pages acked and the rest in KV",
       %{dir: dir} do
    recs = records(3)
    {agent, base_url} = start_stub(recs, fail_pull_after_pages: 1)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:error, {:pull_failed, 500}} = DoorbellPoller.run_once(config)

    # Page 1 (2 records) is durable in the outbox and acked out
    # of the stub; record 3 was never pulled and stays put.
    first_page = Enum.take(recs, 2)
    expected = Enum.map_join(first_page, "\n", fn {_, r} -> r end) <> "\n"
    assert File.read!(config.outbox_path) == expected
    assert stub_state(agent).records == Enum.drop(recs, 2)

    # The stub recovers; the next run finishes without
    # duplicating the acked page.
    Agent.update(agent, &%{&1 | fail_pull_after_pages: nil})
    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.pulled == 1
    assert File.read!(config.outbox_path) ==
             Enum.map_join(recs, "\n", fn {_, r} -> r end) <> "\n"
    assert stub_state(agent).records == []
  end

  test "a pulled record that could break the line format refuses the page un-acked",
       %{dir: dir} do
    bad = [{"handoff:000000000001:d-1", "{\"n\":1}\n{\"n\":2}"}]
    {agent, base_url} = start_stub(bad)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:error, :invalid_pull_record} = DoorbellPoller.run_once(config)
    assert File.read!(config.outbox_path) == ""
    assert length(stub_state(agent).records) == 1
  end

  test "a non-string pulled record refuses the page un-acked", %{dir: dir} do
    bad = [{"handoff:000000000001:d-1", 123}]
    {agent, base_url} = start_stub(bad)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:error, :invalid_pull_record} = DoorbellPoller.run_once(config)
    assert File.read!(config.outbox_path) == ""
    assert length(stub_state(agent).records) == 1
  end

  test "missing outbox is a checked precondition: the poller refuses rather than creating it",
       %{dir: dir} do
    recs = records(1)
    {agent, base_url} = start_stub(recs)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    # No precreate_outbox: the unwired configuration.

    assert {:error, :outbox_missing} = DoorbellPoller.run_once(config)
    refute File.exists?(config.outbox_path)
    # Nothing was acked: the record stays in the Worker's store.
    assert length(stub_state(agent).records) == 1
    assert stub_state(agent).acked == []
  end

  test "stop fold ignores a torn final line: the durable state stands", %{dir: dir} do
    {agent, base_url} = start_stub([])
    audit_dir = Path.join(dir, "audit")
    File.mkdir_p!(audit_dir)

    # A durable stop record, then a torn (unterminated) lift
    # fragment from a crash mid-append: the fragment is not
    # durable, so the fold must still report stopped — and must
    # not refuse.
    File.write!(
      Path.join(audit_dir, "audit-2026-12-21.jsonl"),
      Jason.encode!(%{"seq" => 1, "type" => "fleet_global_stop", "payload" => %{}}) <>
        "\n" <> "{\"seq\":2,\"type\":\"fleet_global_stop_lif"
    )

    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:ok, summary} = DoorbellPoller.run_once(config)
    assert summary.stop_state == true
    assert [%{"stopped" => true}] = stub_state(agent).stop_pushes
  end

  test "missing outbox refuses even with an empty store, after the stop push",
       %{dir: dir} do
    {agent, base_url} = start_stub([])
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    # No precreate_outbox: the unwired configuration, quiet store.

    assert {:error, :outbox_missing} = DoorbellPoller.run_once(config)
    # The stop mirror still flowed: the check runs after the push.
    assert [%{"stopped" => false}] = stub_state(agent).stop_pushes
    assert stub_state(agent).pull_pages == 0
  end

  test "a non-advancing pull page errors instead of spinning under the lock",
       %{dir: dir} do
    recs = records(1)
    {agent, base_url} = start_stub(recs, non_advancing: true)
    write_audit(dir, ["fleet_global_stop_lifted"])
    config = tmp_config(base_url, dir)
    precreate_outbox(config)

    assert {:error, :pull_not_advancing} = DoorbellPoller.run_once(config)
    # The pages before the guard fired were appended and acked —
    # twice, because the non-conforming stub re-offered the same
    # record — and nothing was lost.
    {key, record} = hd(recs)
    assert File.read!(config.outbox_path) == record <> "\n" <> record <> "\n"
    assert stub_state(agent).acked == [key, key]
  end
end
