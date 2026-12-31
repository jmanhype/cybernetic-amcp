defmodule Cybernetic.Workloads.SDLC.DoorbellPoller do
  @moduledoc """
  The fleet-side poller for the hosted doorbell (B3 UNI-zrca):
  the bridge between the Cloudflare Worker's handoff store and
  the local JSONL outbox that
  `Cybernetic.Workloads.SDLC.DoorbellOutboxConsumer` drains.

  The Worker (webhook-endpoint/worker/) stores one handoff record
  per doorbell outcome in KV and serves the undrained records,
  verbatim and in key order, from an authenticated pull endpoint.
  This poller is the only process that moves them: each
  `run_once/1` —

    1. takes a single-instance lock (an exclusive-create lock
       file beside the outbox): the torn-tail repair below is
       only sound for one writer, so an overlapping run refuses
       with `:poller_lock_held` rather than racing one;
    2. reads the pull bearer token from a mode-0600 file (the
       path is config; the token is never logged, never put in a
       record, and a token file with any group/other permission
       bit set is refused outright);
    3. derives the fleet's global-stop state from the audit
       chain — the same fold `Intake.stopped?/0` performs, the
       latest `:fleet_global_stop` / `:fleet_global_stop_lifted`
       record wins — and pushes it to the Worker's stop mirror.
       The push happens on every run (and so on every change):
       the mirror is what lets the doorbell stop handing off
       promptly, and the Worker fails closed (503) until the
       first push lands, so this push precedes any pull. If the
       chain cannot be read or folded, the run refuses: it
       pushes nothing and pulls nothing, rather than mirroring
       a guessed state;
    4. drains: pulls a page of records, validates the page
       (every entry a string key and a string record containing
       no newline — anything else refuses the page before any
       append), appends each record **verbatim** (the exact
       bytes the Worker stored, plus the line newline) to the
       local outbox, fsyncs, and only then acknowledges the
       page to the Worker (`POST /ack`), which deletes those
       records from KV. It pages within the run until the
       Worker reports no more.

  ## Crash discipline: ack only after durable append, never lose

  A record leaves KV only after the append it names is durable
  in the local outbox. A crash — or a failed ack — between
  append and ack therefore re-offers records that are already
  in the outbox on the next run: they are appended a second
  time, as duplicates. That is deliberate. Duplicates are the
  fleet's dedupe problem by design: `DoorbellIntake`'s
  persisted claim (`doorbell_intake_claim`) settles a
  re-delivered Trigger before any decision is re-derived, and
  the outbox consumer is itself at-least-once. What this poller
  owes the pipeline is the other direction: no record is ever
  lost — not by a crash, not by a mid-drain failure (pages
  before the failed one are appended and acked; the failed
  page and everything after it stay in KV), and not by the
  Worker's storage being eventually consistent (an unseen
  record is an un-acked record, and un-acked records are
  offered again).

  ## The torn tail

  An append interrupted mid-write (crash, power) can leave the
  outbox ending in an unterminated fragment. The outbox
  consumer's discipline is the poller's licence here: it never
  consumes an unterminated trailing line — it holds it back
  whole. A fragment at the tail is therefore provably
  unconsumed and unconsumable, so before the first append of a
  run the poller truncates the outbox back to its last newline
  (the repair is reported in the run summary). Without it, the
  next record would be glued onto the fragment and the combined
  line would be undecodable. This is sound only because there
  is exactly one writer — see the lock above.

  ## The outbox must pre-exist

  The poller refuses (`:outbox_missing`) when the outbox file
  is absent, and never creates it. A file created by the append
  itself has a directory entry whose durability an fsync of the
  file does not guarantee (that takes an fsync of the
  containing directory, which this module cannot perform), so
  an ack resting on a just-created file could still lose the
  record in a crash. The wiring step must create the outbox
  file when it wires the consumer — at setup time, not in the
  ack path. The precondition is checked on every run, after
  the stop push and before the drain (so an unwired deployment
  is detected even with a quiet store), and again inside the
  first committing page. The companion obligation, on the
  wiring and the consumer alike: nothing removes or rotates
  the outbox while a run holds the lock.

  ## Cadence floor

  Run this on a timer of **five minutes or slower**. Every run
  pushes the stop mirror (one KV write), and the KV free tier
  allows 1,000 writes/day: a 5-minute cadence is 288 pushes/day,
  comfortably inside with the delivery writes; a 1-minute
  cadence (1,440 pushes/day) would breach the tier on pushes
  alone. See the Worker README's free-tier arithmetic.

  ## Configuration

  `run_once/1` takes a map:

    * `:worker_base_url` — the Worker's base URL
      (`https://…`), no trailing slash;
    * `:token_file` — path to the mode-0600 pull-token file;
    * `:outbox_path` — the local doorbell outbox JSONL the
      outbox consumer drains;
    * `:audit_dir` — the directory holding the fleet's
      `audit-*.jsonl` chain files;
    * `:lock_path` — optional; the single-instance lock file
      (default: `outbox_path <> ".poller.lock"`). A lock left
      behind by a killed run must be removed by the operator —
      the refusal is deliberate and loud (non-zero exit), never
      silent;
    * `:http_client` — optional test seam: a module exposing
      `get(url, headers)` and `post(url, json_body, headers, opts)`
      returning `{:ok, %{status_code: _, body: _}}` or
      `{:error, %{reason: _}}` (the `Cybernetic.HTTP` shape).
      Defaults to `Cybernetic.HTTP`;
    * `:now` — accepted for symmetry with the other doorbell
      components; the poller itself is not time-sensitive.

  Not wired anywhere by the leg that built it: no daemon, no
  timer. The deployment leg wires it (and records the durable
  `:doorbell_outbox_stranded` item first, per the outbox
  consumer's receipt).
  """

  import Bitwise, only: [band: 2]

  @required [:worker_base_url, :token_file, :outbox_path, :audit_dir]

  @doc """
  Runs one poll: lock, token, stop derivation + push, then the
  drain. Returns `{:ok, summary}` or `{:error, reason}`; on any
  error, records not yet acked remain in KV and are offered
  again next run.
  """
  @spec run_once(map()) :: {:ok, map()} | {:error, term()}
  def run_once(config) when is_map(config) do
    case validate_config(config) do
      :ok ->
        lock_path = config[:lock_path] || config.outbox_path <> ".poller.lock"

        case acquire_lock(lock_path) do
          :ok ->
            try do
              do_run(config)
            after
              File.rm(lock_path)
            end

          {:error, _} = err ->
            err
        end

      {:error, _} = err ->
        err
    end
  end

  defp validate_config(config) do
    missing = Enum.filter(@required, &(not is_binary(config[&1])))

    cond do
      missing != [] -> {:error, {:missing_config, missing}}
      String.ends_with?(config.worker_base_url, "/") -> {:error, :base_url_trailing_slash}
      true -> :ok
    end
  end

  # ----------------------------------------------------------------
  # Single-instance lock
  # ----------------------------------------------------------------

  defp acquire_lock(path) do
    case File.open(path, [:write, :exclusive]) do
      {:ok, io} ->
        IO.write(io, "pid #{System.pid()} #{DateTime.to_iso8601(DateTime.utc_now())}\n")
        File.close(io)
        :ok

      {:error, :eexist} ->
        {:error, :poller_lock_held}

      {:error, reason} ->
        {:error, {:lock_failed, reason}}
    end
  end

  defp do_run(config) do
    http = config[:http_client] || Cybernetic.HTTP

    with {:ok, token} <- read_token(config.token_file),
         {:ok, stopped} <- derive_stop_state(config.audit_dir),
         :ok <- push_stop(http, config, token, stopped),
         :ok <- check_outbox_present(config.outbox_path),
         {:ok, acc} <- drain(http, config, token) do
      {:ok,
       %{
         stop_state: stopped,
         stop_pushed: true,
         pulled: acc.pulled,
         appended: acc.appended,
         acked: acc.acked,
         repaired_tail_bytes: acc.repaired_tail_bytes
       }}
    end
  end

  # The outbox precondition, checked on every run after the
  # stop push (the mirror keeps flowing even when the fleet
  # side is unwired) and before the drain — so an unwired
  # deployment is detected immediately, not at the first real
  # record. The same refusal lives in the drain's repair step,
  # covering an outbox removed between this check and the
  # first committing page.
  defp check_outbox_present(path) do
    case File.stat(path) do
      {:ok, _stat} -> :ok
      {:error, :enoent} -> {:error, :outbox_missing}
      {:error, reason} -> {:error, {:outbox_stat_failed, reason}}
    end
  end

  # ----------------------------------------------------------------
  # Token
  # ----------------------------------------------------------------

  defp read_token(path) do
    with {:ok, %File.Stat{mode: mode}} <- File.stat(path),
         :ok <- check_token_mode(mode),
         {:ok, contents} <- File.read(path),
         token = String.trim(contents),
         :ok <- check_token_present(token) do
      {:ok, token}
    else
      {:error, {:token_file, _}} = err -> err
      {:error, reason} -> {:error, {:token_file, reason}}
    end
  end

  defp check_token_mode(mode) do
    if band(mode, 0o077) == 0,
      do: :ok,
      else: {:error, {:token_file, :token_file_too_open}}
  end

  defp check_token_present(""), do: {:error, {:token_file, :token_file_empty}}
  defp check_token_present(_token), do: :ok

  # ----------------------------------------------------------------
  # Stop derivation: the chain fold
  # ----------------------------------------------------------------

  # The chain lives in audit-*.jsonl files, appended in order;
  # file names sort chronologically. Each line is a chain entry
  # (a JSON object with a "type"). The latest fleet_global_stop
  # wins over an earlier lift and vice versa. A torn final line
  # (a crash mid-append) is ignored — the entry it may have
  # carried is not yet durable, so the last durable state is the
  # truthful one. Any other undecodable line, or a chain that
  # cannot be read at all, refuses the run: a wrong mirror is
  # worse than a stale one.
  defp derive_stop_state(audit_dir) do
    case File.ls(audit_dir) do
      {:ok, names} ->
        files =
          names
          |> Enum.filter(&Regex.match?(~r/\Aaudit-.*\.jsonl\z/, &1))
          |> Enum.sort()
          |> Enum.map(&Path.join(audit_dir, &1))

        case files do
          [] -> {:error, :audit_chain_unreadable}
          _ -> fold_files(files)
        end

      {:error, _} ->
        {:error, :audit_chain_unreadable}
    end
  end

  defp fold_files(files) do
    Enum.reduce_while(files, {:ok, false}, fn path, {:ok, stopped} ->
      case fold_file(path, stopped) do
        {:ok, stopped} -> {:cont, {:ok, stopped}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp fold_file(path, initial) do
    case File.read(path) do
      {:ok, contents} ->
        lines = String.split(contents, "\n")
        # The final segment is either "" (file ends with a
        # newline) or a torn tail; either way it is not a
        # complete line and is not folded.
        complete = Enum.drop(lines, -1)

        Enum.reduce_while(complete, {:ok, initial}, fn line, {:ok, stopped} ->
          case Jason.decode(line) do
            {:ok, %{"type" => "fleet_global_stop"}} ->
              {:cont, {:ok, true}}

            {:ok, %{"type" => "fleet_global_stop_lifted"}} ->
              {:cont, {:ok, false}}

            {:ok, _other} ->
              {:cont, {:ok, stopped}}

            {:error, _} ->
              {:halt, {:error, :audit_chain_corrupt}}
          end
        end)

      {:error, _} ->
        {:error, :audit_chain_unreadable}
    end
  end

  # ----------------------------------------------------------------
  # Stop push
  # ----------------------------------------------------------------

  defp push_stop(http, config, token, stopped) do
    url = config.worker_base_url <> "/stop"
    body = Jason.encode!(%{"stopped" => stopped})

    case http.post(url, body, auth_headers(token), []) do
      {:ok, %{status_code: 200}} -> :ok
      {:ok, %{status_code: status}} -> {:error, {:stop_push_failed, status}}
      {:error, %{reason: reason}} -> {:error, {:stop_push_failed, reason}}
      {:error, reason} -> {:error, {:stop_push_failed, reason}}
    end
  end

  # ----------------------------------------------------------------
  # The drain: pull, validate, append + fsync, ack
  # ----------------------------------------------------------------

  defp drain(http, config, token) do
    acc = %{pulled: 0, appended: 0, acked: 0, repaired_tail_bytes: 0, repaired?: false}
    drain_page(http, config, token, "", acc)
  end

  defp drain_page(http, config, token, after_key, acc) do
    url = config.worker_base_url <> "/pull?after=" <> URI.encode_www_form(after_key)

    with {:ok, page} <- pull_page(http, url, token),
         {:ok, entries} <- validate_page(page),
         {:ok, acc} <- commit_page(http, config, token, entries, acc) do
      keys = Enum.map(entries, & &1.key)
      last_key = if keys == [], do: after_key, else: List.last(keys)

      cond do
        entries == [] ->
          {:ok, acc}

        # A non-conforming Worker that reports more pages
        # without advancing past the current key would spin
        # this run under the lock forever; refuse instead.
        page.more and last_key <= after_key ->
          {:error, :pull_not_advancing}

        page.more ->
          drain_page(http, config, token, last_key, acc)

        true ->
          {:ok, acc}
      end
    end
  end

  defp pull_page(http, url, token) do
    case http.get(url, auth_headers(token)) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, %{"records" => records, "more" => more}}
          when is_list(records) and is_boolean(more) ->
            {:ok, %{records: records, more: more}}

          _ ->
            {:error, :pull_response_malformed}
        end

      {:ok, %{status_code: status}} ->
        {:error, {:pull_failed, status}}

      {:error, %{reason: reason}} ->
        {:error, {:pull_failed, reason}}

      {:error, reason} ->
        {:error, {:pull_failed, reason}}
    end
  end

  # Every entry must be a string key and a string record with no
  # newline in it, checked for the whole page before anything is
  # appended: a record that could break the outbox's
  # one-record-per-line format, or a non-string value that would
  # be written as something other than itself, refuses the page
  # (and stays in KV, un-acked).
  defp validate_page(%{records: records}) do
    entries =
      Enum.map(records, fn
        %{"key" => key, "record" => record}
        when is_binary(key) and is_binary(record) ->
          if String.contains?(record, "\n"), do: :invalid, else: %{key: key, record: record}

        _other ->
          :invalid
      end)

    if :invalid in entries do
      {:error, :invalid_pull_record}
    else
      {:ok, entries}
    end
  end

  defp commit_page(_http, _config, _token, [], acc), do: {:ok, acc}

  defp commit_page(http, config, token, entries, acc) do
    with {:ok, repaired, acc} <- maybe_repair_tail(config, acc),
         :ok <- append_records(config.outbox_path, entries),
         :ok <- ack_page(http, config, token, Enum.map(entries, & &1.key)) do
      acc = %{
        acc
        | pulled: acc.pulled + length(entries),
          appended: acc.appended + length(entries),
          acked: acc.acked + length(entries),
          repaired_tail_bytes: acc.repaired_tail_bytes + repaired,
          repaired?: true
      }

      {:ok, acc}
    end
  end

  defp ack_page(http, config, token, keys) do
    url = config.worker_base_url <> "/ack"

    case http.post(url, Jason.encode!(%{"keys" => keys}), auth_headers(token), []) do
      {:ok, %{status_code: 200}} -> :ok
      {:ok, %{status_code: status}} -> {:error, {:ack_failed, status}}
      {:error, %{reason: reason}} -> {:error, {:ack_failed, reason}}
      {:error, reason} -> {:error, {:ack_failed, reason}}
    end
  end

  defp append_records(path, entries) do
    data = Enum.map_join(entries, "", fn entry -> entry.record <> "\n" end)

    case File.open(path, [:append]) do
      {:ok, io} ->
        result =
          with :ok <- IO.binwrite(io, data),
               :ok <- :file.sync(io) do
            :ok
          end

        File.close(io)

        case result do
          :ok -> :ok
          {:error, reason} -> {:error, {:outbox_append_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:outbox_append_failed, reason}}
    end
  end

  # ----------------------------------------------------------------
  # Torn-tail repair (once per run, before the first append)
  # ----------------------------------------------------------------

  defp maybe_repair_tail(_config, %{repaired?: true} = acc), do: {:ok, 0, acc}

  defp maybe_repair_tail(config, acc) do
    path = config.outbox_path

    case File.stat(path) do
      {:ok, %File.Stat{size: 0}} ->
        {:ok, 0, acc}

      {:ok, %File.Stat{size: size}} ->
        case repair_tail(path, size) do
          {:ok, repaired_bytes} -> {:ok, repaired_bytes, acc}
          {:error, _reason} = err -> err
        end

      {:error, :enoent} ->
        # The outbox is a checked precondition, never created
        # here — see "The outbox must pre-exist" in the
        # moduledoc. (maybe_repair_tail runs before the first
        # append of a run, so this refusal precedes any ack.)
        {:error, :outbox_missing}

      {:error, reason} ->
        {:error, {:outbox_stat_failed, reason}}
    end
  end

  # Truncates an unterminated tail back to the last newline.
  # Returns {:ok, bytes_removed}.
  defp repair_tail(path, size) do
    case File.open(path, [:read, :write]) do
      {:ok, io} ->
        result =
          with {:ok, cut} <- find_cut(io, size),
               :ok <- truncate_at(io, cut) do
            {:ok, size - cut}
          end

        File.close(io)
        result

      {:error, reason} ->
        {:error, {:outbox_repair_failed, reason}}
    end
  end

  # The byte offset just past the last newline in the file, or 0
  # if there is none. Scans backwards in chunks.
  defp find_cut(io, size), do: find_cut(io, size, min(size, 8192))

  defp find_cut(_io, _size, 0), do: {:ok, 0}

  defp find_cut(io, size, chunk) do
    start = size - chunk

    with {:ok, _} <- :file.position(io, start),
         {:ok, data} <- :file.read(io, chunk) do
      case last_newline_index(data) do
        nil ->
          if start == 0, do: {:ok, 0}, else: find_cut(io, start, min(start, 8192))

        idx ->
          {:ok, start + idx + 1}
      end
    end
  end

  defp last_newline_index(data) do
    case :binary.matches(data, "\n") do
      [] -> nil
      matches -> matches |> List.last() |> elem(0)
    end
  end

  # cut == 0 with a non-empty file means no newline anywhere:
  # the whole file is one fragment, still provably unconsumed
  # (the consumer holds back any unterminated line), and
  # position(0) + truncate empties it — the same repair.
  defp truncate_at(io, cut) do
    case :file.position(io, cut) do
      {:ok, _} ->
        case :file.truncate(io) do
          :ok -> :ok
          {:error, reason} -> {:error, {:outbox_repair_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:outbox_repair_failed, reason}}
    end
  end

  defp auth_headers(token) do
    [
      {"authorization", "Bearer " <> token},
      {"content-type", "application/json"}
    ]
  end
end
