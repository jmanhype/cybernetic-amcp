defmodule Cybernetic.Security.LockoutStore do
  @moduledoc """
  Holder process for the authentication lockout ETS table.

  This GenServer's only responsibilities are creating the public
  `:auth_lockouts` ETS table in `init/1` and staying alive. The table
  holds failed-login-attempt timestamps per username for
  `Cybernetic.Security.AuthManager`'s rate limiting (design v2 B5/G1).

  ## Why a dedicated holder

  Before this module existed, failed attempts lived in AuthManager's
  own GenServer state, so every AuthManager restart silently zeroed
  every lockout. An ETS table owned by AuthManager would have the
  same defect — ETS tables die with their owner, which is exactly
  what happens to the Sessions tables today (they are owned by the
  AuthManager pid and are gone after it is killed). Ownership
  therefore sits here, in a process whose lifecycle is independent
  of AuthManager's: LockoutStore boots immediately before
  AuthManager in both application child lists and does nothing else,
  so it has no other reason to crash.

  ## Durability class, stated honestly

  A lockout survives an **AuthManager** restart. It does not survive
  node loss, and it does not survive a restart of LockoutStore
  itself (a holder crash recreates an empty table — the same failure
  shape as before, now confined to a process that does nothing
  else). This is the same durability class as sessions, and sessions
  themselves are unchanged: they still die with AuthManager.

  AuthManager reads and writes the table directly (it is `:public`)
  — no message passing is added to the authentication hot path.
  """

  use GenServer
  require Logger

  @typedoc "Failed-attempt timestamps for one username, newest first"
  @type attempts :: [DateTime.t()]

  @table :auth_lockouts

  # ========== CLIENT API ==========

  @doc """
  Starts the LockoutStore GenServer.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Returns the ETS table name holding lockout state.
  """
  @spec table() :: :auth_lockouts
  def table, do: @table

  @doc """
  Returns the recorded failed-attempt timestamps for `username`
  (newest first), or `[]` when the user has none — including when
  the table does not exist yet (LockoutStore not started), so
  readers on the auth path never crash on a missing table.
  """
  @spec attempts(String.t()) :: attempts()
  def attempts(username) when is_binary(username) do
    case :ets.lookup(@table, username) do
      [{^username, attempts}] -> attempts
      [] -> []
    end
  rescue
    ArgumentError -> []
  end

  @doc """
  Replaces the recorded failed-attempt timestamps for `username`.
  """
  @spec record_attempts(String.t(), attempts()) :: :ok
  def record_attempts(username, attempts)
      when is_binary(username) and is_list(attempts) do
    :ets.insert(@table, {username, attempts})
    :ok
  end

  @doc """
  Drops all recorded failed attempts for `username`.
  """
  @spec clear(String.t()) :: :ok
  def clear(username) when is_binary(username) do
    :ets.delete(@table, username)
    :ok
  end

  @doc """
  Prunes attempts older than `cutoff`: entries whose attempts are
  all older than the cutoff are deleted, and surviving entries keep
  only their attempts after the cutoff. Returns the number of
  entries deleted. Called periodically by AuthManager's cleanup.
  """
  @spec prune(DateTime.t()) :: non_neg_integer()
  def prune(cutoff) do
    Enum.reduce(:ets.tab2list(@table), 0, fn {username, attempts}, deleted ->
      recent =
        Enum.filter(attempts, fn time -> DateTime.compare(time, cutoff) == :gt end)

      cond do
        recent == [] ->
          :ets.delete(@table, username)
          deleted + 1

        recent != attempts ->
          :ets.insert(@table, {username, recent})
          deleted

        true ->
          deleted
      end
    end)
  rescue
    ArgumentError -> 0
  end

  # ========== CALLBACKS ==========

  @impl true
  def init(_opts) do
    :ets.new(@table, [
      :set,
      :public,
      :named_table,
      {:read_concurrency, true},
      {:write_concurrency, true}
    ])

    Logger.info("LockoutStore started, owning #{inspect(@table)}")
    {:ok, %{}}
  end
end
