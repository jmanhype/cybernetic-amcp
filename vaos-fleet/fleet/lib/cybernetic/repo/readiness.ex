defmodule Cybernetic.Repo.Readiness do
  @moduledoc """
  Fail-fast database readiness gate for the full application tree.

  Started immediately after `Cybernetic.Repo` and before every other
  full-tree child. Ecto's pool alone retries in the background, so
  without this gate a tree whose BeliefSet persistence is
  load-bearing would boot and idle with Postgres down, signalling
  the outage only through logs and refused writes. This child
  blocks supervision startup until, within one bounded deadline:

    * Postgres answers a query through the Repo pool, and
    * the packaged migration (`20251217000015`) is recorded in
      `schema_migrations` and `belief_snapshots` exists.

  On success it returns `:ignore` -- it is a boot gate, not a
  monitor, and adds no standing process. On deadline expiry it
  stops with a typed, secret-free error
  (`{:db_not_ready, :unavailable | :unmigrated, details}`), which
  fails the supervisor, so no later child ever starts and no idle
  tree can be mistaken for healthy. Database error messages are
  never carried into the error term (they can name hosts, users,
  and databases); only the classification, attempt count, bound,
  and required migration are reported.

  Admission/trust being default-off does not make the database
  optional: the full tree always carries write-through BeliefSet
  persistence. The minimal test tree and the `:test` environment
  start no Repo and therefore no gate, so hermetic tests never
  require Postgres.

  The bound is `VAOS_FLEET_DB_READINESS_TIMEOUT_MS` (runtime
  config, default 30_000, accepted 100..300_000). There is no
  setting that disables the gate.
  """

  use GenServer

  @required_migration 20_251_217_000_015
  @default_timeout_ms 30_000
  @min_timeout_ms 100
  @max_timeout_ms 300_000
  @retry_interval_ms 250
  @attempt_cap_ms 2_000

  @type reason :: :unavailable | :unmigrated
  @type details :: %{
          required_migration: pos_integer(),
          timeout_ms: pos_integer(),
          attempts: pos_integer()
        }

  @doc "The packaged migration version a ready database must carry."
  @spec required_migration() :: pos_integer()
  def required_migration, do: @required_migration

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, restart: :temporary}
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts)

  @impl GenServer
  def init(opts) do
    case check(opts) do
      :ok -> :ignore
      {:error, typed} -> {:stop, typed}
    end
  end

  @doc """
  Run the readiness check to its deadline.

  Options: `:timeout_ms` (default from
  `config :cybernetic, :db_readiness`, else #{@default_timeout_ms}),
  `:repo` (default `Cybernetic.Repo`), and `:query_fun`, a
  `fun(sql, params, timeout_ms) -> {:ok, %{rows: rows}} | {:error, term()}`
  seam for hermetic tests. An out-of-range bound is refused as
  `{:db_not_ready, :invalid_config, details}` rather than clamped.
  """
  @spec check(keyword()) ::
          :ok | {:error, {:db_not_ready, reason() | :invalid_config, details()}}
  def check(opts \\ []) do
    timeout_ms =
      Keyword.get_lazy(opts, :timeout_ms, fn ->
        :cybernetic
        |> Application.get_env(:db_readiness, [])
        |> Keyword.get(:timeout_ms, @default_timeout_ms)
      end)

    if is_integer(timeout_ms) and timeout_ms >= @min_timeout_ms and
         timeout_ms <= @max_timeout_ms do
      query_fun =
        Keyword.get(opts, :query_fun) ||
          default_query_fun(Keyword.get(opts, :repo, Cybernetic.Repo))

      deadline = System.monotonic_time(:millisecond) + timeout_ms
      attempt(query_fun, deadline, timeout_ms, 1)
    else
      {:error,
       {:db_not_ready, :invalid_config,
        %{required_migration: @required_migration, timeout_ms: timeout_ms, attempts: 0}}}
    end
  end

  defp default_query_fun(repo) do
    fn sql, params, timeout_ms ->
      # queue: false is load-bearing: DBConnection's checkout
      # queue ignores the call timeout while waiting (a closed
      # port queued ~6 s against a 3 s bound, proven live), so a
      # probe must refuse immediately when no connection is
      # ready and let the retry loop own the deadline.
      Ecto.Adapters.SQL.query(repo, sql, params, timeout: timeout_ms, queue: false)
    end
  end

  defp attempt(query_fun, deadline, timeout_ms, attempts) do
    remaining = deadline - System.monotonic_time(:millisecond)
    attempt_timeout = remaining |> min(@attempt_cap_ms) |> max(1)

    case probe(query_fun, attempt_timeout) do
      :ok ->
        :ok

      {:error, reason} ->
        remaining = deadline - System.monotonic_time(:millisecond)

        if remaining <= 0 do
          {:error,
           {:db_not_ready, reason,
            %{required_migration: @required_migration, timeout_ms: timeout_ms, attempts: attempts}}}
        else
          Process.sleep(min(@retry_interval_ms, remaining))
          attempt(query_fun, deadline, timeout_ms, attempts + 1)
        end
    end
  end

  # One probe: connectivity plus both tables, then the recorded
  # migration version. Any query error is :unavailable except a
  # missing table/version, which is :unmigrated; both retry to the
  # same deadline (a deployment may still be migrating).
  defp probe(query_fun, timeout_ms) do
    tables_sql =
      "SELECT to_regclass('public.belief_snapshots') IS NOT NULL, " <>
        "to_regclass('public.schema_migrations') IS NOT NULL"

    case safe_query(query_fun, tables_sql, [], timeout_ms) do
      {:ok, %{rows: [[true, true]]}} ->
        version_sql = "SELECT 1 FROM schema_migrations WHERE version = $1"

        case safe_query(query_fun, version_sql, [@required_migration], timeout_ms) do
          {:ok, %{rows: [[1]]}} -> :ok
          {:ok, %{rows: []}} -> {:error, :unmigrated}
          _other -> {:error, :unavailable}
        end

      {:ok, %{rows: [[_belief, _migrations]]}} ->
        {:error, :unmigrated}

      _other ->
        {:error, :unavailable}
    end
  end

  # Pool checkout can exit as well as return an error; both are
  # simply "not ready yet", and neither term is ever reported.
  defp safe_query(query_fun, sql, params, timeout_ms) do
    query_fun.(sql, params, timeout_ms)
  rescue
    _error -> {:error, :query_failed}
  catch
    :exit, _reason -> {:error, :query_failed}
  end
end
