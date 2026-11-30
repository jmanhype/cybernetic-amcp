defmodule Cybernetic.VSM.System5.AlgedonicWitness do
  @moduledoc """
  The S5 algedonic witness (mop-up M7, gates G6/G7).

  S5's message handler is stateless and cannot know whether a signal
  id was already seen, so the seen-set lives here: a small supervised
  process holding a bounded MapSet of witnessed signal ids, with the
  same bounded FIFO-eviction discipline as S3's dedup set
  (`ControlSupervisor.remember_signal_id/2`, cap 1_000).

  On a first arrival the witness writes S3's exact audit entry —
  `Log.record(:algedonic_signal, %{signal_type, intensity, source,
  signal_id})` — so S5-addressed arrivals enter the same audit stream
  `ReviewCycle.risk_findings/2` already reads (it filters on
  `entry["type"] == "algedonic_signal"`), and returns
  `{:ok, :recorded}`. On a repeat arrival it writes an
  `:algedonic_duplicate` entry (S3's second type, S3's payload keys)
  and returns `{:ok, :duplicate}` — duplicates are witnessed, never
  counted, so one physical signal can never inflate ReviewCycle's
  storm count. The witness does not intervene, escalate, or mutate
  policy state, and it never calls S3's `report_algedonic` — S3 owns
  intervention; this process owns only S5's memory of arrivals.

  Fail-closed: if the witness is not running, `witness/4` returns
  `{:error, :witness_unavailable}` rather than witnessing un-deduped.

  The seen-set is in-memory: a witness restart forgets it, and a
  signal re-delivered across that restart is witnessed as first
  again — the identical property S3's GenServer-state dedup has,
  inherited knowingly (design §6).
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.System3.ControlSupervisor

  @max_seen_signal_ids 1_000

  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc """
  Witnesses an algedonic arrival addressed to S5. A nil `signal_id`
  is minted at receipt (S3's discipline: the entry always carries the
  signal's identity). Returns `{:ok, :recorded}` for a first arrival,
  `{:ok, :duplicate}` for a repeat, and
  `{:error, :witness_unavailable}` when the witness is not running.
  """
  @spec witness(atom(), number(), atom(), String.t() | nil) ::
          {:ok, :recorded} | {:ok, :duplicate} | {:error, :witness_unavailable}
  def witness(signal_type, intensity, source, signal_id) do
    GenServer.call(__MODULE__, {:witness, signal_type, intensity, source, signal_id})
  catch
    :exit, {:noproc, _} -> {:error, :witness_unavailable}
  end

  # Server callbacks

  @impl true
  def init(_opts) do
    {:ok, %{seen_signal_ids: %{ids: MapSet.new(), fifo: :queue.new()}}}
  end

  @impl true
  def handle_call({:witness, signal_type, intensity, source, signal_id}, _from, state) do
    signal_id = signal_id || ControlSupervisor.mint_signal_id()

    if MapSet.member?(state.seen_signal_ids.ids, signal_id) do
      # A repeat arrival of an already-seen signal: witnessed as a
      # duplicate (S3's second entry type, S3's payload keys), never
      # written as a second :algedonic_signal.
      Log.record(:algedonic_duplicate, %{
        signal_id: signal_id,
        origin: source,
        via: :system5
      })

      {:reply, {:ok, :duplicate}, state}
    else
      Log.record(:algedonic_signal, %{
        signal_type: signal_type,
        intensity: intensity,
        source: source,
        signal_id: signal_id
      })

      state = %{
        state
        | seen_signal_ids: remember_signal_id(state.seen_signal_ids, signal_id)
      }

      {:reply, {:ok, :recorded}, state}
    end
  end

  # Remembers a signal id in the bounded dedup window (FIFO eviction
  # past @max_seen_signal_ids) — S3's discipline, mirrored.
  defp remember_signal_id(%{ids: ids, fifo: fifo} = seen, signal_id) do
    ids = MapSet.put(ids, signal_id)
    fifo = :queue.in(signal_id, fifo)

    if MapSet.size(ids) > @max_seen_signal_ids do
      {{:value, oldest}, fifo} = :queue.out(fifo)
      %{seen | ids: MapSet.delete(ids, oldest), fifo: fifo}
    else
      %{seen | ids: ids, fifo: fifo}
    end
  end
end
