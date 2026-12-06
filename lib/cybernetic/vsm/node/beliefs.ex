defmodule Cybernetic.VSM.Node.Beliefs do
  @moduledoc """
  A node's beliefs: the per-node seam over the shared
  belief store (producing-S1 build, step 2.5).

  The store is `Cybernetic.Intelligence.CRDT.BeliefSet` —
  one app-level LWW element set, unchanged by this build.
  What a node owns is a *namespace* inside it: every key
  the seam writes is stored as `"<namespace>:<key>"`, and
  every read the seam makes is confined to that prefix.
  The namespace is the node's `belief_namespace` when its
  config sets one, and its `node_id` otherwise. There is
  no inter-node channel here by construction: a node can
  only address its own prefix, so another node's beliefs
  are not hidden from it by policy — they are
  inexpressible through this API.

  Who writes and who reads is the governance, stated in
  the build order: worker kinds write what they learn
  (triage classifications, review verdicts, test
  outcomes); the workload persists ChildS4's trend state
  (`"s4:state"`) after each cycle's settlement; ChildS4
  itself only ever reads (pull-only hydration of its
  demand history and calibration state at forecast time)
  and NEVER writes — its §7 boundaries are untouched.

  Beliefs are the node's working memory, not its record:
  the audit log remains the authoritative account of what
  happened. A belief write that fails (store down, value
  refused) therefore never fails the work that produced
  it — the seam answers `{:error, term()}` and callers in
  the work path treat persistence as best-effort. A store
  that is not running at all answers
  `{:error, :belief_store_unavailable}` rather than
  crashing the caller.
  """

  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Config

  @doc """
  The namespace a config's beliefs live under: the
  config's `belief_namespace` when it is a non-empty
  string, else the `node_id`.
  """
  @spec namespace(Config.t()) :: String.t()
  def namespace(%Config{} = config) do
    namespace_for(config.node_id, config.belief_namespace)
  end

  @doc "The namespace resolution rule, shared with ChildS4 (which holds a child_id, not a Config)."
  @spec namespace_for(String.t(), term()) :: String.t()
  def namespace_for(node_id, belief_namespace)
      when is_binary(belief_namespace) and belief_namespace != "" do
    belief_namespace
  end

  def namespace_for(node_id, _belief_namespace), do: node_id

  @doc """
  Write `value` as the node's belief `key` (re-adding a
  key re-asserts it — the store's LWW semantics). Options
  pass through to the store (`:server`, `:confidence`).
  """
  @spec put(Config.t(), atom() | String.t(), term(), keyword()) :: :ok | {:error, term()}
  def put(%Config{} = config, key, value, opts \\ []) do
    put_ns(namespace(config), key, value, opts)
  end

  @doc "Read the node's belief `key`: `{:ok, value}`, `{:error, :not_found}`, or `{:error, :belief_store_unavailable}`."
  @spec read(Config.t(), atom() | String.t(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def read(%Config{} = config, key, opts \\ []) do
    read_ns(namespace(config), key, opts)
  end

  @doc "All of the node's beliefs as `%{key => value}`, prefixes stripped."
  @spec read_all(Config.t(), keyword()) :: {:ok, %{String.t() => term()}} | {:error, term()}
  def read_all(%Config{} = config, opts \\ []) do
    read_all_ns(namespace(config), opts)
  end

  @doc """
  The node's slice of the store's delta since
  `since_seq`: the store's delta with its entries
  filtered to this namespace (entry ids keep their
  prefixes — a delta is a store-level artifact).
  """
  @spec delta(Config.t(), non_neg_integer(), keyword()) :: {:ok, map()} | {:error, term()}
  def delta(%Config{} = config, since_seq, opts \\ []) do
    delta_ns(namespace(config), since_seq, opts)
  end

  @doc "Namespace-level write (the form ChildS4-adjacent callers use when they hold a namespace, not a Config)."
  @spec put_ns(String.t(), atom() | String.t(), term(), keyword()) :: :ok | {:error, term()}
  def put_ns(namespace, key, value, opts \\ []) when is_binary(namespace) do
    BeliefSet.add(scoped_key(namespace, key), value, store_opts(opts))
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc """
  Remove the node's belief `key` (a tombstone in the
  store). Used by the continuity paths when a piece of
  persisted state is finally closed — a retired unit's
  open improvement windows, for instance — so a later
  respawn under the same id does not resurrect it.
  """
  @spec remove(Config.t(), atom() | String.t(), keyword()) :: :ok | {:error, term()}
  def remove(%Config{} = config, key, opts \\ []) do
    remove_ns(namespace(config), key, opts)
  end

  @doc "Namespace-level remove."
  @spec remove_ns(String.t(), atom() | String.t(), keyword()) :: :ok | {:error, term()}
  def remove_ns(namespace, key, opts \\ []) when is_binary(namespace) do
    BeliefSet.remove(scoped_key(namespace, key), store_opts(opts))
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc "Namespace-level read."
  @spec read_ns(String.t(), atom() | String.t(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def read_ns(namespace, key, opts \\ []) when is_binary(namespace) do
    case BeliefSet.get(scoped_key(namespace, key), store_opts(opts)) do
      {:ok, %{value: value}} -> {:ok, value}
      {:error, _reason} = error -> error
    end
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc "Namespace-level read of every belief under the prefix."
  @spec read_all_ns(String.t(), keyword()) ::
          {:ok, %{String.t() => term()}} | {:error, term()}
  def read_all_ns(namespace, opts \\ []) when is_binary(namespace) do
    prefix = namespace <> ":"

    beliefs =
      BeliefSet.get_all(store_opts(opts))
      |> Enum.filter(fn {id, _entry} -> String.starts_with?(id, prefix) end)
      |> Map.new(fn {id, entry} ->
        {String.replace_prefix(id, prefix, ""), entry.value}
      end)

    {:ok, beliefs}
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  @doc "Namespace-level delta (entries filtered to the prefix)."
  @spec delta_ns(String.t(), non_neg_integer(), keyword()) :: {:ok, map()} | {:error, term()}
  def delta_ns(namespace, since_seq, opts \\ []) when is_binary(namespace) do
    prefix = namespace <> ":"

    case BeliefSet.get_delta(since_seq, store_opts(opts)) do
      {:ok, delta} ->
        entries = Enum.filter(delta.entries, &String.starts_with?(&1.id, prefix))
        {:ok, %{delta | entries: entries}}

      {:error, _reason} = error ->
        error
    end
  catch
    :exit, _ -> {:error, :belief_store_unavailable}
  end

  defp scoped_key(namespace, key), do: namespace <> ":" <> to_string(key)

  # The seam's callers name the store only through the
  # store's own option; the default is the app-booted
  # server (the module name), as in production.
  defp store_opts(opts), do: Keyword.put_new(opts, :server, BeliefSet)
end
