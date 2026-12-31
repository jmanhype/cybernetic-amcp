defmodule Vaos.Ledger.Epistemic.SqliteStore do
  @moduledoc """
  SQLite persistence for the Ledger (item 27), via Exqlite.

  Selected purely by file extension: a ledger `:path` ending in
  `.db` or `.sqlite` uses this store; any other path keeps the
  JSON file store (items 15/21), which remains the default.

  Layout inside the database file:

    * one entity table per Ledger collection (`claims`,
      `assumptions`, `evidence`, ...), each
      `(id TEXT PRIMARY KEY, body TEXT NOT NULL)` where `body` is
      the entity serialized as JSON -- the same bytes the JSON
      store would put in its file, so both stores round-trip
      through the Ledger's one deserialization path;
    * a `ledger_meta` table (`key TEXT PRIMARY KEY, value TEXT`)
      holding `schema_version` and `saved_at`;
    * an append-only `belief_events` table
      `(id INTEGER PRIMARY KEY AUTOINCREMENT, saved_at TEXT,
      event_type TEXT, payload TEXT)`. Every state save appends
      exactly one `state_saved` row (payload: per-collection entity
      counts) IN THE SAME TRANSACTION as the entity rewrite, so the
      event log can never claim a save the state does not reflect,
      or vice versa.

  The database runs in WAL mode with `synchronous=FULL`: an
  acknowledged save is durable, matching the JSON store's
  fsync protocol (item 15).
  """

  alias Exqlite.Sqlite3

  @collections ~w(claims assumptions evidence attacks artifacts inputs
                  hypotheses protocols targets eval_suites
                  mutation_candidates eval_runs decisions executions)

  @doc "True when `path` selects the SQLite store."
  def sqlite_path?(path) when is_binary(path) do
    String.ends_with?(path, ".db") or String.ends_with?(path, ".sqlite")
  end

  @doc """
  Persist a Ledger payload (the map built by the Ledger's
  `persist/1`, with atom keys and serialized entity maps) in one
  transaction, appending one `belief_events` row in the same
  transaction. Returns `:ok` or raises on failure, like the JSON
  store's `File.write!` path.
  """
  def save(path, payload) do
    File.mkdir_p!(Path.dirname(path))
    {:ok, conn} = Sqlite3.open(path)

    try do
      :ok = Sqlite3.execute(conn, "PRAGMA journal_mode=WAL")
      :ok = Sqlite3.execute(conn, "PRAGMA synchronous=FULL")
      :ok = create_tables(conn)
      :ok = Sqlite3.execute(conn, "BEGIN IMMEDIATE")

      try do
        :ok = write_state(conn, payload)
        :ok = Sqlite3.execute(conn, "COMMIT")
        :ok
      rescue
        e ->
          Sqlite3.execute(conn, "ROLLBACK")
          reraise e, __STACKTRACE__
      end
    after
      Sqlite3.close(conn)
    end
  end

  @doc """
  Load a payload from the SQLite store as a string-keyed map of the
  same shape the JSON store's decoder produces, or
  `{:error, reason}`.
  """
  def load(path) do
    {:ok, conn} = Sqlite3.open(path)

    try do
      with :ok <- require_tables(conn),
           {:ok, schema_version} <- meta_value(conn, "schema_version"),
           {:ok, saved_at} <- meta_value(conn, "saved_at"),
           {:ok, entities} <- read_entities(conn) do
        payload =
          entities
          |> Map.put("schema_version", parse_integer(schema_version))
          |> Map.put("saved_at", saved_at)

        {:ok, payload}
      end
    after
      Sqlite3.close(conn)
    end
  end

  @doc """
  All `belief_events` rows for the store at `path`, oldest first,
  as maps with `:id`, `:saved_at`, `:event_type`, `:payload` keys.
  Returns `[]` when no store/events exist.
  """
  def belief_events(path) do
    if File.exists?(path) do
      {:ok, conn} = Sqlite3.open(path)

      try do
        case query(
               conn,
               "SELECT id, saved_at, event_type, payload FROM belief_events ORDER BY id"
             ) do
          {:ok, rows} ->
            Enum.map(rows, fn [id, saved_at, event_type, payload] ->
              %{id: id, saved_at: saved_at, event_type: event_type, payload: payload}
            end)

          {:error, _} ->
            []
        end
      after
        Sqlite3.close(conn)
      end
    else
      []
    end
  end

  # -- internals --

  defp create_tables(conn) do
    statements =
      [
        "CREATE TABLE IF NOT EXISTS ledger_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
        "CREATE TABLE IF NOT EXISTS belief_events (id INTEGER PRIMARY KEY AUTOINCREMENT, saved_at TEXT NOT NULL, event_type TEXT NOT NULL, payload TEXT NOT NULL)"
      ] ++
        Enum.map(@collections, fn c ->
          "CREATE TABLE IF NOT EXISTS #{c} (id TEXT PRIMARY KEY, body TEXT NOT NULL)"
        end)

    Enum.reduce_while(statements, :ok, fn sql, :ok ->
      case Sqlite3.execute(conn, sql) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      :ok -> :ok
      {:error, reason} -> raise "sqlite create_tables failed: #{inspect(reason)}"
    end
  end

  defp write_state(conn, payload) do
    saved_at = payload[:saved_at] || payload["saved_at"]

    :ok =
      upsert_meta(conn, "schema_version", to_string(payload[:schema_version]))
      |> ok!()

    :ok = upsert_meta(conn, "saved_at", to_string(saved_at)) |> ok!()

    counts =
      Enum.reduce(@collections, %{}, fn collection, acc ->
        entities = Map.get(payload, String.to_atom(collection), [])
        :ok = replace_collection(conn, collection, entities) |> ok!()
        Map.put(acc, collection, length(entities))
      end)

    :ok =
      insert_event(conn, saved_at, "state_saved", Jason.encode!(counts))
      |> ok!()

    :ok
  end

  defp replace_collection(conn, collection, entities) do
    with :ok <- Sqlite3.execute(conn, "DELETE FROM #{collection}"),
         {:ok, stmt} <-
           Sqlite3.prepare(conn, "INSERT INTO #{collection} (id, body) VALUES (?1, ?2)") do
      try do
        Enum.reduce_while(entities, :ok, fn entity, :ok ->
          id = entity[:id] || entity["id"]

          with :ok <- Sqlite3.bind(stmt, [id, Jason.encode!(entity)]),
               :done <- Sqlite3.step(conn, stmt),
               :ok <- Sqlite3.reset(stmt) do
            {:cont, :ok}
          else
            other -> {:halt, {:error, other}}
          end
        end)
      after
        Sqlite3.release(conn, stmt)
      end
    end
  end

  defp upsert_meta(conn, key, value) do
    with {:ok, stmt} <-
           Sqlite3.prepare(
             conn,
             "INSERT INTO ledger_meta (key, value) VALUES (?1, ?2) " <>
               "ON CONFLICT(key) DO UPDATE SET value = excluded.value"
           ),
         :ok <- Sqlite3.bind(stmt, [key, value]),
         :done <- Sqlite3.step(conn, stmt) do
      Sqlite3.release(conn, stmt)
      :ok
    end
  end

  defp insert_event(conn, saved_at, event_type, payload) do
    with {:ok, stmt} <-
           Sqlite3.prepare(
             conn,
             "INSERT INTO belief_events (saved_at, event_type, payload) VALUES (?1, ?2, ?3)"
           ),
         :ok <- Sqlite3.bind(stmt, [saved_at, event_type, payload]),
         :done <- Sqlite3.step(conn, stmt) do
      Sqlite3.release(conn, stmt)
      :ok
    end
  end

  defp require_tables(conn) do
    case query(conn, "SELECT key FROM ledger_meta LIMIT 1") do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :not_a_sqlite_ledger}
    end
  end

  defp meta_value(conn, key) do
    with {:ok, stmt} <- Sqlite3.prepare(conn, "SELECT value FROM ledger_meta WHERE key = ?1"),
         :ok <- Sqlite3.bind(stmt, [key]) do
      result =
        case Sqlite3.step(conn, stmt) do
          {:row, [value]} -> {:ok, value}
          :done -> {:error, {:missing_meta, key}}
          {:error, _} = error -> error
        end

      Sqlite3.release(conn, stmt)
      result
    end
  end

  defp read_entities(conn) do
    Enum.reduce_while(@collections, {:ok, %{}}, fn collection, {:ok, acc} ->
      case query(conn, "SELECT body FROM #{collection}") do
        {:ok, rows} ->
          entities =
            Enum.map(rows, fn [body] ->
              case Jason.decode(body) do
                {:ok, entity} -> entity
                {:error, e} -> raise "corrupt entity body in #{collection}: #{inspect(e)}"
              end
            end)

          {:cont, {:ok, Map.put(acc, collection, entities)}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp query(conn, sql) do
    with {:ok, stmt} <- Sqlite3.prepare(conn, sql) do
      rows = collect_rows(conn, stmt, [])
      Sqlite3.release(conn, stmt)
      {:ok, rows}
    end
  end

  defp collect_rows(conn, stmt, acc) do
    case Sqlite3.step(conn, stmt) do
      {:row, row} -> collect_rows(conn, stmt, [row | acc])
      :done -> Enum.reverse(acc)
      {:error, reason} -> raise "sqlite query failed: #{inspect(reason)}"
    end
  end

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> value
    end
  end

  defp parse_integer(value), do: value

  defp ok!(:ok), do: :ok
  defp ok!(other), do: raise("sqlite operation failed: #{inspect(other)}")
end
