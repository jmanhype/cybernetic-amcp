defmodule Cybernetic.Workloads.SDLC.DoorbellOutboxConsumer do
  @moduledoc """
  The serialized outbox consumer for the doorbell path
  (B3 UNI-zrca): the single process that drains doorbell
  deliveries from the endpoint's outbox into
  `Cybernetic.Workloads.SDLC.DoorbellIntake.consume/2`.

  ## Why this process exists: the binding condition

  Leg BP's seat review left a condition written into
  `DoorbellIntake`'s moduledoc: its persisted claim is
  exact for **sequential** consumption only — the
  fold-check and the claim append are two steps, not one
  atomic operation — so before any outbox reader is wired
  to it, the wiring must either serialize consumption (a
  single consumer process) or make the claim atomic. This
  module is the serialized consumer: exactly one process
  calls `consume/2`, one delivery at a time, in outbox
  order. There is no second caller and no concurrency to
  race the claim.

  ## The outbox and the cursor

  The doorbell endpoint's sink appends one JSON handoff
  record per line (`vaos-fleet.webhook-handoff.v1`) to a
  JSONL outbox file. This consumer reads complete lines
  (a trailing partial line — a writer mid-append — is
  held back for the next pass, never consumed torn) and
  feeds each decoded record to `consume/2` in file order.

  Read position is a byte offset **recorded in the audit
  chain** (`:doorbell_outbox_cursor`, keyed by outbox id)
  after every handled line: consume first, cursor second.
  On start, the consumer folds the chain for its outbox's
  latest cursor and resumes there; an outbox shorter than
  the recorded cursor (rotated or replaced) restarts from
  offset 0, where the same claim discipline keeps re-reads
  safe.

  ## Crashes: the two cases, stated exactly

  A crash *between consume and cursor* re-reads a fully
  decided line, which is refused harmlessly as a
  duplicate. A crash *inside* consume — the claim landed,
  no disposition did — strands that one delivery: it is
  refused on re-read and never assessed. That is BP's
  at-most-once claim discipline, accepted by both seats
  there: not silent (the claim stands in the chain with
  no decision behind it), but the delivery is **not**
  recovered by this consumer — the poll backstop or an
  operator must pick the item up. The drain summary
  tallies the two cases separately — `duplicates` for
  re-reads of decided deliveries, `stranded` for re-reads
  of claimed-but-undecided ones — told apart from the
  chain: a delivery is decided iff a `:doorbell_handoff`
  completion record, or a `:doorbell_handoff_refused`
  record from a stage other than the claim stage, stands
  against its delivery id. An operator who sees
  `stranded > 0` has a delivery to attend to; a claim
  record with no disposition or completion behind it is
  what to look for.

  Lines that cannot become deliveries — undecodable JSON,
  or a record `consume/2` refuses as
  `:malformed_handoff` (no claimable delivery identity) —
  are **skipped, audited**: a `:doorbell_outbox_line_skipped`
  record carries the line's byte offset and SHA-256 (never
  its content) and the drain continues. A poison line can
  neither wedge the drain nor pass silently.

  ## Stop discipline

  The consumer answers to the fleet's standing stop
  machinery, and to nothing else: before every line it
  checks `Intake.stopped?/0` — the audit-derived global
  stop fold, the same read intake itself gates on. A
  standing stop pauses the pass where it stands: the
  offset does not advance past an unconsumed line, queued
  deliveries stay queued in the outbox, and a later pass
  (after the stop lifts) resumes exactly there. The
  consumer holds no stop state of its own and can neither
  lift nor bypass the fleet's. A stop that lands between
  the per-line check and the consume itself is caught by
  intake's own stop gate inside `process_trigger/2` —
  this consumer's check is the drain-level pause, not a
  replacement for it. In that window the delivery is
  refused and recorded by intake (disposition
  `ignored_filtered` / `global_stop`), and the cursor
  advances past it: it is decided, not held in the queue.
  The "drops nothing" property belongs to the drain-level
  pause; the window case is a recorded refusal, exactly
  as the same stop produces on every other road. As an ordinary supervised process
  it also dies with its supervisor; nothing about it
  survives outside the chain and the outbox file.

  ## Audit discipline

  `consume/2` already records every decision it makes; the
  consumer adds only its own bookkeeping — cursor and skip
  records — through the same `Audit.Log.record_sync/3`. If
  a bookkeeping append fails (`{:error, :audit_unavailable}`
  from a consume, or a failed cursor/skip append), the
  pass **halts without advancing**: nothing is consumed
  unaudited, and the un-advanced line is retried by a
  later pass, where the claim fold settles what already
  landed. The drain summary reports the halt plainly
  (`halted: :audit_unavailable`). A missing outbox halts
  the pass plainly (`halted: :outbox_missing`); an outbox
  that stats but cannot be read halts as
  `:outbox_unavailable`. Neither consumes anything.

  ## Operation

  The consumer is started with the outbox `:path` and the
  `DoorbellIntake` `:context` (configs, rules, modes,
  producing repos, and at deployment the policy material
  and admission callback — supplied by the caller, exactly
  as on every other road; this module supplies none).
  Under Decision 19 (2026-12-23) the deployed policy
  material is the receipt-feed shape — a receipt file
  path and the expected envelope hash — never an
  envelope or a keyring: the daemon stays keyless (see
  `DoorbellIntake`, "Policy"). That is enforced here, in
  code, not left to configuration habit: `start_link/1`
  **refuses to start** when the context's `:policy` is
  the keyed `%{envelope, keys}` shape (Leg CN, on the
  Leg CL seat review's recommendation). The keyed shape
  remains available on `DoorbellIntake.consume/2`
  directly — the operator/test seam — but no consumer
  process will ever hold it. A
  pass runs on `drain/1` (synchronous, returns the pass
  summary), on `wake/1` (asynchronous), on start when
  `:drain_on_start` is set, and on a timer when
  `:interval_ms` is set. An optional `:on_consume` hook
  (`fn event, delivery_id -> any`) is called with `:enter`
  before and `:exit` after each `consume/2` — a telemetry
  seam; it must be total and non-raising, as a raising
  hook is a caller bug and propagates, the fleet's
  standing stance on caller-supplied callbacks.

  ## Shadow discipline

  Built and tested in the kit only. Nothing in the daemon
  starts this process, no outbox is wired, the doorbell
  endpoint stays observe-only and undeployed. Wiring it
  into the daemon — with a real outbox, policy material,
  and an admission decision — is the zrca deployment leg,
  separately gated (App creation under Jay's Decision 18,
  hosting ruling, asy3 for anything beyond observe).
  """

  use GenServer

  alias Cybernetic.Audit.Log
  alias Cybernetic.Workloads.SDLC.DoorbellIntake
  alias Cybernetic.Workloads.SDLC.Intake

  @max_id_bytes 256

  @type summary :: %{
          consumed: non_neg_integer(),
          duplicates: non_neg_integer(),
          stranded: non_neg_integer(),
          skipped: non_neg_integer(),
          paused: boolean(),
          halted: atom() | nil,
          offset: non_neg_integer(),
          complete: boolean()
        }

  # ------------------------------------------------------------------
  # Client API
  # ------------------------------------------------------------------

  @doc """
  Start the consumer. Required: `:path` (the outbox
  file), `:context` (a `DoorbellIntake` context).
  Optional: `:name` (default this module), `:outbox_id`
  (default derived from the path), `:interval_ms` (timer
  passes), `:drain_on_start` (boolean), `:on_consume`
  (telemetry hook, arity 2).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    path = Keyword.fetch!(opts, :path)
    context = Keyword.fetch!(opts, :context)
    outbox_id = Keyword.get(opts, :outbox_id) || derive_outbox_id(path)

    unless is_binary(path) and is_map(context) and is_binary(outbox_id) and
             outbox_id != "" and byte_size(outbox_id) <= @max_id_bytes do
      raise ArgumentError,
            "DoorbellOutboxConsumer requires a binary :path, a map :context, " <>
              "and a bounded binary :outbox_id"
    end

    # Decision 19 is code-enforced here (Leg CN): the
    # daemon-side consumer never holds an envelope or a
    # keyring. The keyed policy shape is the
    # operator/test seam on DoorbellIntake.consume/2;
    # handed to this process, it is a wiring error and
    # the consumer refuses to start rather than quietly
    # becoming a key-holder. Either key alone refuses,
    # under either key form (atom or string): a policy
    # carrying only keys beside a feed shape would
    # still park a keyring in this process's state,
    # unused but held.
    policy = if is_map(context), do: Map.get(context, :policy)

    keyed? =
      is_map(policy) and
        Enum.any?([:envelope, :keys, "envelope", "keys"], &Map.has_key?(policy, &1))

    if keyed? do
      raise ArgumentError,
            "DoorbellOutboxConsumer refuses the keyed policy shape " <>
              "(a policy carrying an envelope and/or keys entry): under " <>
              "Decision 19 the daemon stays keyless — configure the " <>
              "receipt-feed shape %{receipt_path, envelope_hash, fleet_owner}"
    end

    GenServer.start_link(__MODULE__, %{
      path: path,
      context: context,
      outbox_id: outbox_id,
      interval_ms: Keyword.get(opts, :interval_ms),
      drain_on_start: Keyword.get(opts, :drain_on_start, false),
      on_consume: Keyword.get(opts, :on_consume)
    }, name: Keyword.get(opts, :name, __MODULE__))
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
  Run one drain pass synchronously and return its
  summary: how many lines `consume/2` decided
  (`consumed` counts every decided line — assessed,
  endpoint-terminal, or refused — not admissions), how
  many re-reads the claim refused as duplicates (decided in a
  prior consumption) and how many as stranded (claimed,
  never decided — see "Crashes" in the moduledoc), how
  many lines were skipped (audited), whether the fleet
  global stop paused the pass, any halt, the recorded
  offset, and whether the pass reached the end of the
  outbox.
  """
  @spec drain(GenServer.server(), timeout()) :: {:ok, summary()}
  def drain(server \\ __MODULE__, timeout \\ 300_000) do
    GenServer.call(server, :drain, timeout)
  end

  @doc "Trigger a drain pass without waiting for it."
  @spec wake(GenServer.server()) :: :ok
  def wake(server \\ __MODULE__) do
    GenServer.cast(server, :drain)
  end

  @doc """
  The consumer's current path, outbox id and recorded
  offset. The offset is `nil` while it is unresolved —
  the audit log was down at start and no pass has
  resolved it yet — never a silent 0.
  """
  @spec status(GenServer.server()) :: map()
  def status(server \\ __MODULE__) do
    GenServer.call(server, :status)
  end

  defp derive_outbox_id(path) do
    "outbox-" <>
      (:crypto.hash(:sha256, path) |> Base.encode16(case: :lower) |> binary_part(0, 16))
  end

  # ------------------------------------------------------------------
  # Server
  # ------------------------------------------------------------------

  @impl true
  def init(state) do
    # Resolve the resume offset from the chain when the
    # log is up. If it is down, the offset stays
    # unresolved (nil) rather than silently falling back
    # to 0 — the first pass resolves it once the log
    # answers, or halts :audit_unavailable (Opus round-1
    # note N4).
    state =
      case recorded_offset(state.outbox_id) do
        {:ok, offset} -> Map.put(state, :offset, offset)
        :not_running -> Map.put(state, :offset, nil)
      end

    if state.interval_ms, do: schedule_tick(state.interval_ms)
    if state.drain_on_start, do: send(self(), :drain_tick)

    {:ok, state}
  end

  @impl true
  def handle_call(:drain, _from, state) do
    {summary, state} = run_pass(state)
    {:reply, {:ok, summary}, state}
  end

  def handle_call(:status, _from, state) do
    state = resolve_offset(state)
    {:reply, %{path: state.path, outbox_id: state.outbox_id, offset: state.offset}, state}
  end

  # Fill in an unresolved offset from the chain fold;
  # leaves it unresolved while the log is down.
  defp resolve_offset(%{offset: nil} = state) do
    case recorded_offset(state.outbox_id) do
      {:ok, offset} -> %{state | offset: offset}
      :not_running -> state
    end
  end

  defp resolve_offset(state), do: state

  @impl true
  def handle_cast(:drain, state) do
    {_summary, state} = run_pass(state)
    {:noreply, state}
  end

  @impl true
  def handle_info(:drain_tick, state) do
    {_summary, state} = run_pass(state)
    if state.interval_ms, do: schedule_tick(state.interval_ms)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp schedule_tick(interval_ms), do: Process.send_after(self(), :drain_tick, interval_ms)

  # ------------------------------------------------------------------
  # The drain pass — the only place consume/2 is called,
  # from this one process, one line at a time, in order.
  # ------------------------------------------------------------------

  defp run_pass(state) do
    state = resolve_offset(state)

    summary = %{
      consumed: 0,
      duplicates: 0,
      stranded: 0,
      skipped: 0,
      paused: false,
      halted: nil,
      offset: state.offset || 0,
      complete: false
    }

    cond do
      is_nil(state.offset) ->
        {%{summary | halted: :audit_unavailable}, state}

      Intake.stopped?() ->
        {%{summary | paused: true}, state}

      true ->
        case read_outbox(state) do
          {:ok, lines, state} -> drain_lines(lines, state, summary)
          {:halt, reason, state} -> {%{summary | halted: reason, offset: state.offset}, state}
        end
    end
  end

  # Read the complete lines waiting at the recorded
  # offset. A missing outbox is a deployment that has not
  # happened yet, not an error: the pass halts plainly and
  # consumes nothing. A file shorter than the cursor was
  # rotated or replaced: restart from 0 (claim-safe).
  defp read_outbox(state) do
    case File.stat(state.path) do
      {:ok, %{size: size}} ->
        offset = if size < state.offset, do: 0, else: state.offset
        state = %{state | offset: offset}

        case read_bytes(state.path, offset, size - offset) do
          {:ok, data} -> {:ok, complete_lines(data, offset), state}
          {:error, _reason} -> {:halt, :outbox_unavailable, state}
        end

      {:error, _reason} ->
        {:halt, :outbox_missing, state}
    end
  end

  defp read_bytes(_path, _offset, 0), do: {:ok, ""}

  defp read_bytes(path, offset, count) do
    case File.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        result = :file.pread(io, offset, count)
        File.close(io)

        case result do
          {:ok, data} -> {:ok, data}
          :eof -> {:ok, ""}
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Split into {line, start_offset, next_offset} triples.
  # Only newline-terminated lines are complete; a trailing
  # unterminated chunk is a writer mid-append and is held
  # back whole for the next pass.
  defp complete_lines(data, base_offset) do
    parts = :binary.split(data, "\n", [:global])
    complete = Enum.drop(parts, -1)

    {lines, _next} =
      Enum.map_reduce(complete, base_offset, fn line, start ->
        {{line, start, start + byte_size(line) + 1}, start + byte_size(line) + 1}
      end)

    lines
  end

  defp drain_lines([], state, summary) do
    {%{summary | complete: true, offset: state.offset}, state}
  end

  defp drain_lines([{line, line_start, next_offset} | rest], state, summary) do
    if Intake.stopped?() do
      {%{summary | paused: true, offset: state.offset}, state}
    else
      case handle_line(line, line_start, next_offset, state) do
        {:advance, kind} ->
          state = %{state | offset: next_offset}
          summary = tally(summary, kind)
          drain_lines(rest, state, %{summary | offset: next_offset})

        {:halt, reason} ->
          {%{summary | halted: reason, offset: state.offset}, state}
      end
    end
  end

  defp tally(summary, :consumed), do: %{summary | consumed: summary.consumed + 1}
  defp tally(summary, :duplicate), do: %{summary | duplicates: summary.duplicates + 1}
  defp tally(summary, :stranded), do: %{summary | stranded: summary.stranded + 1}
  defp tally(summary, :skipped), do: %{summary | skipped: summary.skipped + 1}

  # One line: decode → consume → cursor. The offset only
  # ever advances past a line whose outcome is recorded —
  # by consume/2 itself, by a skip record, and finally by
  # the cursor record that makes the advance durable.
  defp handle_line(line, line_start, next_offset, state) do
    case Jason.decode(line) do
      {:ok, handoff} when is_map(handoff) ->
        consume_line(handoff, line, line_start, next_offset, state)

      _undecodable_or_non_object ->
        skip_line(line, line_start, next_offset, "undecodable_line", state)
    end
  end

  defp consume_line(handoff, line, line_start, next_offset, state) do
    notify(state, :enter, handoff["delivery_id"])
    result = DoorbellIntake.consume(handoff, state.context)
    notify(state, :exit, handoff["delivery_id"])

    case result do
      {:ok, %{outcome: :refused, filter_reason: "replay_delivery"}} ->
        # A re-read: harmless if the delivery was decided
        # in its first consumption, a stranded delivery
        # (claimed, never decided — the crash-inside-
        # consume case) if it was not. The chain tells
        # them apart; the summary tallies them apart.
        if decided?(handoff["delivery_id"]) do
          advance_with_cursor(state, next_offset, :duplicate)
        else
          advance_with_cursor(state, next_offset, :stranded)
        end

      {:ok, _outcome} ->
        advance_with_cursor(state, next_offset, :consumed)

      {:error, :malformed_handoff} ->
        skip_line(line, line_start, next_offset, "malformed_handoff", state)

      {:error, :audit_unavailable} ->
        {:halt, :audit_unavailable}

      {:error, _unexpected} ->
        # consume/2's documented errors are the two above;
        # anything else halts the pass unadvanced rather
        # than raising into a crash loop against the same
        # line (Opus round-1 note N3). The halt is in the
        # summary; the line is retried by a later pass.
        {:halt, :unexpected_consume_error}
    end
  end

  # Whether a delivery was *decided* in a prior
  # consumption: a completion link (:doorbell_handoff),
  # or a refusal recorded from any stage other than the
  # claim stage (the re-read's own refusal is a claim-
  # stage record, so it never counts itself decided).
  # Folded from the chain like every fleet registry.
  defp decided?(delivery_id) do
    case Log.replay_cached(:doorbell_delivery_decisions, MapSet.new(), fn entry, decided ->
           case entry do
             %{"type" => "doorbell_handoff", "payload" => %{"delivery_id" => id}}
             when is_binary(id) ->
               MapSet.put(decided, id)

             %{
               "type" => "doorbell_handoff_refused",
               "payload" => %{"delivery_id" => id, "stage" => stage}
             }
             when is_binary(id) and stage != "claim" ->
               MapSet.put(decided, id)

             _other ->
               decided
           end
         end) do
      {:ok, decided} -> MapSet.member?(decided, delivery_id)
      :not_running -> false
    end
  end

  defp skip_line(line, line_start, next_offset, reason, state) do
    payload = %{
      outbox_id: state.outbox_id,
      offset: line_start,
      line_sha256: :crypto.hash(:sha256, line) |> Base.encode16(case: :lower),
      reason: reason
    }

    case Log.record_sync(:doorbell_outbox_line_skipped, payload) do
      {:ok, _seq} -> advance_with_cursor(state, next_offset, :skipped)
      {:error, _reason} -> {:halt, :audit_unavailable}
    end
  end

  # The cursor record is what makes an advance survive
  # this process. If it cannot land, the advance does not
  # happen: the line is re-read by a later pass and the
  # claim fold settles what already landed there.
  defp advance_with_cursor(state, next_offset, kind) do
    case Log.record_sync(:doorbell_outbox_cursor, %{
           outbox_id: state.outbox_id,
           offset: next_offset
         }) do
      {:ok, _seq} -> {:advance, kind}
      {:error, _reason} -> {:halt, :audit_unavailable}
    end
  end

  defp notify(state, event, delivery_id) do
    case state.on_consume do
      hook when is_function(hook, 2) -> hook.(event, delivery_id)
      _absent -> :ok
    end
  end

  # ------------------------------------------------------------------
  # The cursor fold
  # ------------------------------------------------------------------

  # The latest recorded offset for this outbox, folded
  # from the chain the same way intake folds its
  # registries: the chain is the only store, this is its
  # process-local derivation. Returns :not_running when
  # the log is down — the caller must not mistake that
  # for an empty chain (offset 0).
  defp recorded_offset(outbox_id) do
    Log.replay_cached({:doorbell_outbox_cursor, outbox_id}, 0, fn entry, acc ->
      case entry do
        %{
          "type" => "doorbell_outbox_cursor",
          "payload" => %{"outbox_id" => ^outbox_id, "offset" => offset}
        }
        when is_integer(offset) and offset >= 0 ->
          offset

        _other ->
          acc
      end
    end)
  end
end
