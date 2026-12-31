defmodule Cybernetic.Goldrush.CreationCaller do
  @moduledoc """
  The standing GoldRush creation caller (UNI-asy3
  cutover checklist C1, wiring leg 2026-12-24, under
  Jay's Decision 20): the process that takes the
  ScoringFeed's ranked, certified output into
  `Cybernetic.Goldrush.WorkCreation.create_work/2`,
  and hands each created item to the fleet's intake —
  the caller Leg CA's one-shot exercise proved by
  hand, made standing.

  ## One process, both halves (term T8)

  A single GenServer runs both phases of every cycle,
  in order, so there is exactly one walker of the
  creation path by construction:

  1. **Drain.** Items a previous cycle's sink wrote
     to the caller's outbox are handed to intake, one
     at a time, in file order (the serialized-drain
     discipline of the doorbell outbox consumer: a
     byte-offset cursor folded from the chain, the
     line consumed first and the cursor recorded
     after, a partial trailing line held for its
     completion, a poison line skipped WITH an audit
     record). A line is handed to intake only when
     the chain proves it (the work item it names,
     under the same batch and version); an intake
     crash on a line is recorded and the line skipped
     — a poison handoff never strands the lines
     behind it — while a returned refusal halts the
     drain unconsumed under its own reason
     (`:intake_error`), recorded once per incarnation.
     A recorded offset past the end of a shrunk or
     replaced outbox — or a missing outbox under a
     nonzero offset — is a STRUCTURAL halt
     (`:outbox_shorter_than_cursor` / `:outbox_missing`):
     it stands for the rest of the incarnation (never
     self-healing when the file regrows, never a
     rewound cursor), it is recorded (the record is
     attempted until it lands), and the creation
     phase reads the same health and refuses to
     create while it stands — creating into an outbox
     whose lines the cursor can no longer name would
     strand the new items with the old. The drain
     runs whether or not creation is enabled: handing
     already-created items to intake is not creation,
     and an enable-period that ends with items
     undrained must not strand them.
  2. **Creation.** Only when enabled (below): the
     oldest certified batch the caller has not
     completed is reconstructed from the chain and
     created under the ceiling — one batch per cycle,
     so versions are created in rank order per item
     id across the whole standing path (term T10) and
     no cycle's work is unbounded.

  ## What a batch must prove before it is created

  - **Certified.** The batch carries a
    `:goldrush_batch_certified` record with walk
    `originated` — the ScoringFeed's standing
    read-back invariant already proved the ranking
    reconstructs and equals the shadow walk's
    decisions. The caller re-derives the ranking from
    the chain alone (`ScoringReadback.reconstruct/2`)
    and creates from THAT, never from process memory:
    what is created is what the chain certifies.
  - **Not already completed.** A batch is completed
    only when the chain carries the caller's
    `:goldrush_caller_cycle` record with outcome
    `walk_completed` AND no item failures in that
    walk. Every other outcome — an unavailable policy
    feed, a standing fence, a failed spent
    verification — and every partway walk (a kill
    landing mid-batch, an item whose sink append
    failed) leaves the batch pending for a later
    cycle: re-walking is safe because `create_work`
    dedupes against the chain's created set, so
    transient refusals retry, partway walks resume,
    and completed walks never re-decide.
  - **Spent verified (term T2 / checklist C3).**
    Before the FIRST creation attempt of an
    enable-period — and again on the first cycle
    after any restart of this process, which is a new
    enable-period by construction — the caller runs
    `Cybernetic.Goldrush.SpentVerification.verify/0`:
    the reconciled cross-check must reproduce, the
    creation fold is recomputed, and every work
    item's decision linkage must hold. A disagreement
    halts creation for the cycle and is recorded —
    on a `:goldrush_caller_spent_verification_failed`
    record, once per distinct reason per incarnation,
    attempted until it lands; it never waves through,
    and the latch is per-incarnation, so a restart
    re-verifies.

  ## The sink (term T9)

  Creation's sink is a durable append to the caller's
  outbox file — one JSON line per created item, in
  the exercise's shape — written BEFORE the item
  record lands (`WorkCreation` calls the sink between
  its decision record and its item record, so the
  order on disk and on the chain is: decision record,
  durable append, item record with `decision_seq`).
  Durable means datasynced: the append reports
  success only after the bytes are on disk, and a
  torn tail left by a crash is terminated with a
  newline before the next append, so a fragment can
  never glue itself onto a real item's line. A sink
  failure is a `:create_failed` decision in
  `WorkCreation`'s own account, never a silent drop.
  Divergence between the outbox and the chain is
  detectable from the chain side by the linkage half
  of the spent verification, and from the file side
  by the drain itself: a line is handed to intake
  only when the chain holds the work item it names
  (same batch, same signal version) — a line with no
  chain item, whatever wrote it, is skipped with its
  own record, never drained.

  ## The drain's trigger (term T13)

  The exercise fabricated GitHub issue payloads with
  exercise-local issue numbers (977001–977005) to
  reach intake; the standing path does not extend
  that. A created item is not a GitHub issue and
  claims no number: the drain builds the intake
  Trigger directly, in the goldrush namespace —
  identity `goldrush:v1:<item_id>`, transport
  `goldrush_caller`, the item's own id as the item
  identity (kind `:issue` in shape only: an intake
  item needs a kind, and the honest one is the shape
  it will be assessed as), the fleet owner as sender
  (the intake sender lock admits the owner's own
  items; anyone else's would refuse, as designed),
  the configured full repo as its target. Intake's
  gates — global stop, seen, rules, modes, the
  absent admission callback's observe clamp — decide
  the disposition exactly as for any other transport;
  the caller records the cursor with the disposition
  name and asserts nothing about it.

  ## Policy: the receipt feed, or nothing (Decision 19)

  The caller carries policy material ONLY in the
  receipt-feed shape (`%{receipt_path, envelope_hash,
  fleet_owner}`) — the daemon stays keyless, and
  `start_link/1` refuses the keyed shape with
  `ArgumentError`, exactly as the doorbell consumer
  refuses it: a caller holding an envelope and a
  keyring would be a second key-holder wearing a
  standing process's clothes. The feed's freshness is
  the wiring's standing refresher (the operator
  surface's `goldrush-feed`, on the promotion
  refresher's pattern); this module reads the receipt
  fresh inside `create_work/2` on every batch, so a
  stale feed refuses as `policy_unavailable` and the
  batch stays pending — the seam never creates on a
  stale receipt.

  ## Enablement is a separate step, deliberately

  The caller ships INERT in three independent layers,
  and this leg enables none of them:

  - **Supervision:** the process starts only when
    the goldrush caller is configured (application
    wiring, from `VAOS_FLEET_GOLDRUSH_CALLER_*`);
    unconfigured, the supervision tree is exactly the
    pre-caller tree.
  - **The enable flag:** `:enabled` defaults to
    false and is set only by the caller's own
    `enabled` configuration coordinate — a configured
    but unenabled caller drains its (empty) outbox
    and creates nothing, writes nothing.
  - **Policy coordinates:** creation context exists
    only when all three feed coordinates are
    configured; without them the caller carries no
    `:policy` at all, and even an enabled caller
    would refuse every batch as an invalid context —
    audited, on the record.

  Turning creation on is the enablement step Jay's
  Decision 20 reserves until C1–C4 are discharged
  and reported: set the coordinates, set the flag,
  restart. Nothing in this module performs it.
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.ScoringReadback
  alias Cybernetic.Goldrush.SpentVerification
  alias Cybernetic.Goldrush.WorkCreation
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.SeenSet

  @default_tick_ms 60_000
  @default_ceiling 50

  @type state :: %{
          outbox_path: binary(),
          outbox_id: binary(),
          repo: binary(),
          full_repo: binary(),
          fleet_owner: binary(),
          policy: map() | nil,
          ceiling: non_neg_integer(),
          enabled: boolean(),
          intake_context: map(),
          intake_fun: function(),
          seen_fun: function(),
          now_fun: function(),
          tick_ms: non_neg_integer() | nil,
          offset: non_neg_integer() | nil,
          verified: boolean(),
          cycles: non_neg_integer(),
          created_total: non_neg_integer(),
          batch_outcomes: %{optional(binary()) => binary()},
          last_report: map() | nil
        }

  # ----------------------------------------------------------------
  # State + pure cycle core
  # ----------------------------------------------------------------

  @doc """
  A fresh caller state. Required: `:outbox_path`,
  `:repo` (the canonical repo name signals are
  stamped with and the receipt must name),
  `:full_repo` (the intake target), `:fleet_owner`,
  `:intake_context`. Optional: `:policy` (the
  receipt-feed shape only — see the moduledoc),
  `:ceiling` (default #{@default_ceiling}),
  `:enabled` (default false), `:tick_ms` (default
  #{@default_tick_ms}; `nil` disables the timer),
  `:outbox_id` (default derived from the path),
  `:intake_fun` (default `Intake.process_trigger/2`;
  a test seam), `:seen_fun` (0-arity returning a
  SeenSet; default an empty set — the chain's created
  set remains the restart-safe dedupe truth, and the
  wiring passes the fleet's restored set), `:now_fun`
  (0-arity unix seconds; a test seam).
  """
  @spec new_state(keyword()) :: state()
  def new_state(opts) do
    %{
      outbox_path: Keyword.fetch!(opts, :outbox_path),
      outbox_id: Keyword.get(opts, :outbox_id) || derive_outbox_id(Keyword.fetch!(opts, :outbox_path)),
      repo: Keyword.fetch!(opts, :repo),
      full_repo: Keyword.fetch!(opts, :full_repo),
      fleet_owner: Keyword.fetch!(opts, :fleet_owner),
      policy: Keyword.get(opts, :policy),
      ceiling: Keyword.get(opts, :ceiling, @default_ceiling),
      enabled: Keyword.get(opts, :enabled, false),
      intake_context: Keyword.fetch!(opts, :intake_context),
      intake_fun: Keyword.get(opts, :intake_fun, &Intake.process_trigger/2),
      seen_fun: Keyword.get(opts, :seen_fun, fn -> SeenSet.new() end),
      now_fun: Keyword.get(opts, :now_fun, fn -> System.system_time(:second) end),
      tick_ms: Keyword.get(opts, :tick_ms, @default_tick_ms),
      offset: nil,
      verified: false,
      drain_health: :ok,
      cycles: 0,
      created_total: 0,
      batch_outcomes: %{},
      intake_failures_reported: MapSet.new(),
      drain_halts_reported: MapSet.new(),
      spent_failures_reported: MapSet.new(),
      last_report: nil
    }
  end

  @doc """
  Run one caller cycle over `state`, returning
  `{report, new_state}`. The report carries the
  drain account (`drained`, `skipped`, `paused`,
  `halted`) and the creation account (`creation`:
  `:disabled`, `:no_pending_batch`, or a map with
  the batch id, the outcome, and — on
  `walk_completed` — the created count and the
  walk's committed total). Pure with respect to
  `state`; its effects are the outbox appends, the
  intake handoffs, and the audit records the cycle
  itself makes.
  """
  @spec run_cycle(state()) :: {map(), state()}
  def run_cycle(state) do
    state = resolve_offset(state)
    {drain, state} = drain_phase(state)
    {creation, state} = creation_phase(state)

    report = %{
      drained: drain.drained,
      skipped: drain.skipped,
      paused: drain.paused,
      halted: drain.halted,
      creation: creation
    }

    {report, %{state | cycles: state.cycles + 1, last_report: report}}
  end

  # ----------------------------------------------------------------
  # Drain phase
  # ----------------------------------------------------------------

  defp drain_phase(%{offset: nil} = state) do
    {%{drained: 0, skipped: 0, paused: false, halted: :audit_unavailable}, state}
  end

  # A structural halt, once set, stands for the rest
  # of the incarnation: the drain does not re-derive
  # health from the file's current size (a file that
  # regrew past the offset would otherwise "heal" the
  # halt and resume mid-line, stranding every line
  # below the old offset), and the creation phase
  # checks the same health before it runs.
  defp drain_phase(%{drain_health: {:structural_halt, reason}} = state) do
    state = report_drain_halt(state, reason)
    {%{drained: 0, skipped: 0, paused: false, halted: reason}, state}
  end

  defp drain_phase(state) do
    case File.read(state.outbox_path) do
      {:ok, content} ->
        if state.offset > byte_size(content) do
          # The file shrank under the recorded offset
          # (replaced or truncated): nothing past the
          # offset can be trusted to be the lines the
          # cursor names.
          state = set_drain_halt(state, :outbox_shorter_than_cursor)
          {%{drained: 0, skipped: 0, paused: false, halted: :outbox_shorter_than_cursor}, state}
        else
          case chain_item_index() do
            {:ok, chain_items} ->
              lines = complete_lines(content, state.offset)
              summary = %{drained: 0, skipped: 0, paused: false, halted: nil}

              Enum.reduce_while(lines, {summary, state}, fn {line, line_start, next_offset},
                                                             {summary, state} ->
                cond do
                  Intake.stopped?() ->
                    {:halt, {%{summary | paused: true}, state}}

                  true ->
                    case drain_line(line, line_start, next_offset, state, chain_items) do
                      {:ok, :drained, state} ->
                        {:cont, {%{summary | drained: summary.drained + 1}, state}}

                      {:ok, :skipped, state} ->
                        {:cont, {%{summary | skipped: summary.skipped + 1}, state}}

                      {:halt, reason, state} ->
                        {:halt, {%{summary | halted: reason}, state}}

                      {:error, state} ->
                        {:halt, {%{summary | halted: :audit_unavailable}, state}}
                    end
                end
              end)

            :error ->
              {%{drained: 0, skipped: 0, paused: false, halted: :audit_unavailable}, state}
          end
        end

      {:error, :enoent} ->
        if state.offset > 0 do
          # A missing file under a nonzero offset is
          # the same structural break as a shrunk one:
          # the lines the cursor names are gone, and
          # the next append would recreate the file
          # under a stale cursor.
          state = set_drain_halt(state, :outbox_missing)
          {%{drained: 0, skipped: 0, paused: false, halted: :outbox_missing}, state}
        else
          {%{drained: 0, skipped: 0, paused: false, halted: nil}, state}
        end

      {:error, _reason} ->
        {%{drained: 0, skipped: 0, paused: false, halted: :outbox_unreadable}, state}
    end
  end

  defp set_drain_halt(state, reason) do
    state = %{state | drain_health: {:structural_halt, reason}}
    report_drain_halt(state, reason)
  end

  # The halt's record, attempted until it lands: the
  # latch marks only a landed record, so "recorded
  # once" never means "recorded zero times" after a
  # transient audit failure. The halt itself stands
  # whether or not the record lands.
  defp report_drain_halt(state, reason) do
    if MapSet.member?(state.drain_halts_reported, reason) do
      state
    else
      case safe_record_sync(:goldrush_caller_drain_halted, %{
             outbox_id: state.outbox_id,
             offset: state.offset,
             reason: Atom.to_string(reason)
           }) do
        {:ok, _seq} ->
          %{state | drain_halts_reported: MapSet.put(state.drain_halts_reported, reason)}

        {:error, _reason} ->
          state
      end
    end
  end

  # The chain's created items, indexed by item id:
  # the drain's provenance check. A line is handed to
  # intake only when the chain holds the work item it
  # names, under the same batch and signal version —
  # the sink writes the line and create_work writes
  # the item record, and the drain trusts the chain's
  # side of that pair, never the file's alone.
  defp chain_item_index do
    case safe_entries() do
      {:ok, entries} ->
        index =
          entries
          |> Enum.filter(&(&1["type"] == "goldrush_work_item"))
          |> Map.new(fn entry ->
            payload = entry["payload"]

            {payload["item_id"],
             %{batch_id: payload["batch_id"], signal_version: payload["signal_version"]}}
          end)

        {:ok, index}

      :error ->
        :error
    end
  end

  # A chain read that cannot complete is an
  # unavailable audit, never a caller crash: the
  # module's posture is that an audit-process exit
  # mid-cycle is reported, not raised through.
  defp safe_entries do
    {:ok, Log.entries_between()}
  catch
    :exit, _ -> :error
  end

  # One line: decode, prove it against the chain, hand
  # to intake, record the cursor — consume first,
  # cursor second, so a crash between them re-offers
  # the line (intake's trigger registry makes the
  # re-offer a duplicate, decided on the record)
  # rather than losing it. A line that cannot be an
  # item, or that names no chain item, is skipped WITH
  # its record (offset + line hash + reason, never
  # content). A cursor record that cannot land halts
  # the pass with the offset unadvanced.
  defp drain_line(line, line_start, next_offset, state, chain_items) do
    case decode_item(line) do
      :error ->
        record_skip(line, line_start, next_offset, state, "undecodable")

      {:ok, item} ->
        case chain_items[item.item_id] do
          %{batch_id: batch_id, signal_version: version}
          when batch_id == item.batch_id and version == item.signal_version ->
            hand_to_intake(item, line, line_start, next_offset, state)

          _no_chain_item ->
            record_skip(line, line_start, next_offset, state, "no_chain_item")
        end
    end
  end

  defp hand_to_intake(item, line, line_start, next_offset, state) do
    trigger = build_trigger(item, state)

    case safe_intake(state.intake_fun, trigger, state.intake_context) do
      {:ok, disposition} ->
        record_cursor(
          state,
          next_offset,
          %{
            item_id: item.item_id,
            trigger_id: trigger.identity,
            disposition: disposition_name(disposition)
          },
          :drained
        )

      {:raised, class} ->
        # A crash on this input is deterministic for
        # this line: record the failure, skip the line,
        # and let the lines behind it drain.
        case record_intake_failure(state, item, line, line_start, class, "raised") do
          {:ok, state} ->
            record_cursor(state, next_offset, %{disposition: "intake_failed"}, :skipped)

          {:error, state} ->
            {:error, state}
        end

      {kind, class} when kind in [:returned_error, :transient_exit] ->
        # A returned refusal — or an exit, which names
        # a dependency's condition rather than this
        # input's defect — is treated as transient
        # (the real intake returns only {:ok, _}; its
        # failures raise): record it once per
        # incarnation and halt WITHOUT consuming the
        # line, so the next cycle retries it.
        case report_intake_failure_once(state, item, line, line_start, class, Atom.to_string(kind)) do
          {:ok, state} -> {:halt, :intake_error, state}
          {:error, state} -> {:error, state}
        end
    end
  end

  defp record_intake_failure(state, item, line, line_start, class, kind) do
    payload = %{
      outbox_id: state.outbox_id,
      offset: line_start,
      line_sha256: :crypto.hash(:sha256, line) |> Base.encode16(case: :lower),
      item_id: item.item_id,
      error_class: class,
      kind: kind
    }

    case safe_record_sync(:goldrush_caller_intake_failed, payload) do
      {:ok, _seq} -> {:ok, state}
      {:error, _reason} -> {:error, state}
    end
  end

  defp report_intake_failure_once(state, item, line, line_start, class, kind) do
    if MapSet.member?(state.intake_failures_reported, line_start) do
      {:ok, state}
    else
      case record_intake_failure(state, item, line, line_start, class, kind) do
        {:ok, state} ->
          {:ok,
           %{state | intake_failures_reported: MapSet.put(state.intake_failures_reported, line_start)}}

        {:error, state} ->
          {:error, state}
      end
    end
  end

  defp record_skip(line, line_start, next_offset, state, reason) do
    payload = %{
      outbox_id: state.outbox_id,
      offset: line_start,
      line_sha256: :crypto.hash(:sha256, line) |> Base.encode16(case: :lower),
      reason: reason
    }

    case safe_record_sync(:goldrush_caller_outbox_line_skipped, payload) do
      {:ok, _seq} ->
        record_cursor(state, next_offset, %{disposition: "line_skipped"}, :skipped)

      {:error, _reason} ->
        {:error, state}
    end
  end

  defp record_cursor(state, next_offset, fields, outcome) do
    payload =
      Map.merge(
        %{outbox_id: state.outbox_id, offset: next_offset},
        fields
      )

    case safe_record_sync(:goldrush_caller_outbox_cursor, payload) do
      {:ok, _seq} -> {:ok, outcome, %{state | offset: next_offset}}
      {:error, _reason} -> {:error, state}
    end
  end

  # The item a sink line must carry to be handed to
  # intake: the created item's identity and the batch
  # it was created under. Anything else on the line is
  # the sink's own business; a line missing these is
  # not an item.
  defp decode_item(line) do
    with {:ok, %{} = decoded} <- Jason.decode(line),
         item_id when is_binary(item_id) and item_id != "" <- decoded["item_id"],
         signal_id when is_binary(signal_id) and signal_id != "" <- decoded["signal_id"],
         version when is_binary(version) and version != "" <- decoded["signal_version"],
         batch_id when is_binary(batch_id) and batch_id != "" <- decoded["batch_id"] do
      {:ok,
       %{
         item_id: item_id,
         signal_id: signal_id,
         signal_version: version,
         batch_id: batch_id,
         score: decoded["score"],
         cost: decoded["cost"]
       }}
    else
      _other -> :error
    end
  end

  # The goldrush-namespace trigger (term T13 — see
  # the moduledoc): no fabricated GitHub identity, no
  # issue number. The item mirrors the feed item's
  # shape with the created item's own facts.
  defp build_trigger(item, state) do
    intake_item = %{
      id: item.item_id,
      kind: :issue,
      number: nil,
      title: nil,
      body: "",
      age_days: nil,
      version: item.signal_version,
      labels: [],
      author: state.fleet_owner
    }

    %{
      identity: "goldrush:v1:" <> item.item_id,
      event_type: "goldrush_work",
      action: "created",
      repo: state.full_repo,
      number: nil,
      version: item.signal_version,
      sender: state.fleet_owner,
      sender_type: "User",
      transport: "goldrush_caller",
      item: intake_item
    }
  end

  defp disposition_name(%{disposition: name}) when is_binary(name), do: name
  defp disposition_name(_other), do: "unknown"

  # The intake call's four shapes: a disposition, a
  # returned refusal, a crash, and an exit. The real
  # intake (Intake.process_trigger/2) returns only
  # {:ok, _} — its failures raise — so a raise is the
  # failure shape that matters and a returned
  # {:error, _} arrives only from an injected seam.
  # Exceptions are this input's (deterministic: skip);
  # exits name a dependency's condition — a timeout, a
  # dead process — and are transient (halt unconsumed),
  # never a reason to skip a created item forever.
  defp safe_intake(fun, trigger, context) do
    case fun.(trigger, context) do
      {:ok, disposition} -> {:ok, disposition}
      {:error, reason} -> {:returned_error, error_class(reason)}
      _other -> {:returned_error, "unexpected_result"}
    end
  rescue
    error -> {:raised, error.__struct__ |> Module.split() |> List.last()}
  catch
    kind, _reason -> {:transient_exit, "exit_#{kind}"}
  end

  defp error_class(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp error_class(reason) when is_binary(reason), do: reason
  defp error_class(_reason), do: "other"

  # Complete lines only, from the offset: a trailing
  # line without its newline is a sink append in
  # flight (or a torn write) and is held whole for
  # the next pass — never consumed in part.
  defp complete_lines(content, offset) do
    size = byte_size(content)

    if offset >= size do
      []
    else
      content
      |> binary_part(offset, size - offset)
      |> String.split("\n")
      |> Enum.drop(-1)
      |> Enum.reduce({[], offset}, fn line, {acc, at} ->
        next = at + byte_size(line) + 1
        {[{line, at, next} | acc], next}
      end)
      |> elem(0)
      |> Enum.reverse()
    end
  end

  # The recorded offset for this outbox, folded from
  # the chain (the consumer's cursor discipline): the
  # latest cursor record for this outbox id wins.
  defp recorded_offset(outbox_id) do
    Log.replay_cached({:goldrush_caller_outbox_cursor, outbox_id}, 0, fn entry, acc ->
      case entry do
        %{
          "type" => "goldrush_caller_outbox_cursor",
          "payload" => %{"outbox_id" => ^outbox_id, "offset" => offset}
        }
        when is_integer(offset) and offset >= 0 ->
          offset

        _other ->
          acc
      end
    end)
  end

  # An unresolved offset (the log was down) stays
  # unresolved — never a silent 0, which would
  # re-offer the whole outbox as new.
  defp resolve_offset(%{offset: nil} = state) do
    case recorded_offset(state.outbox_id) do
      {:ok, offset} -> %{state | offset: offset}
      :not_running -> state
    end
  end

  defp resolve_offset(state), do: state

  # ----------------------------------------------------------------
  # Creation phase
  # ----------------------------------------------------------------

  defp creation_phase(%{enabled: false} = state), do: {:disabled, state}

  defp creation_phase(state) do
    cond do
      # The drain's structural halt blocks creation
      # outright: creating into an outbox whose lines
      # the cursor can no longer name would strand the
      # new items exactly as the halted ones are
      # stranded. One health, read by both phases.
      match?({:structural_halt, _reason}, state.drain_health) ->
        {:structural_halt, reason} = state.drain_health
        {{:drain_halted, reason}, state}

      Process.whereis(Log) == nil ->
        {:log_not_running, state}

      true ->
        case ensure_verified(state) do
          {:ok, state} -> create_next_batch(state)
          {:error, reason, state} -> {{:spent_verification_failed, reason}, state}
        end
    end
  end

  # The T2 latch: verify once per incarnation, before
  # the first creation attempt; a failure is recorded
  # against no batch (the verification is the cycle's
  # outcome, not a batch's — it lands on its own
  # record type, once per reason per incarnation,
  # attempted until it lands) and retried next cycle.
  defp ensure_verified(%{verified: true} = state), do: {:ok, state}

  defp ensure_verified(state) do
    case SpentVerification.verify() do
      {:ok, _report} ->
        {:ok, %{state | verified: true}}

      {:error, reason} ->
        Logger.warning(
          "goldrush creation caller: spent verification failed, creation halted: #{inspect(reason)}"
        )

        {:error, reason, report_spent_failure(state, reason)}
    end
  end

  # The spent-verification failure's record, on the
  # same discipline as the drain halt's: attempted
  # until it lands (the latch marks only a landed
  # record), once per distinct reason per incarnation.
  # The halt itself stands whether or not the record
  # lands — creation is already refused by the failed
  # verification; the record is the chain's account of
  # why, so a standing T2 failure is never
  # indistinguishable from an absent caller.
  defp report_spent_failure(state, reason) do
    if MapSet.member?(state.spent_failures_reported, reason) do
      state
    else
      case safe_record_sync(:goldrush_caller_spent_verification_failed, %{
             outbox_id: state.outbox_id,
             reason: reason_label(reason)
           }) do
        {:ok, _seq} ->
          %{state | spent_failures_reported: MapSet.put(state.spent_failures_reported, reason)}

        {:error, _reason} ->
          state
      end
    end
  end

  # A record-safe label for an arbitrary reason term:
  # atoms and binaries as-is, anything else inspected
  # and bounded — never a raise on a structured reason.
  defp reason_label(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_label(reason) when is_binary(reason), do: reason
  defp reason_label(reason), do: reason |> inspect() |> String.slice(0, 256)

  defp create_next_batch(state) do
    case safe_entries() do
      {:ok, entries} ->
        case next_pending_batch(entries) do
          nil -> {:no_pending_batch, state}
          batch_id -> create_batch(state, entries, batch_id)
        end

      :error ->
        {:log_not_running, state}
    end
  end

  # The oldest certified, originated batch that is
  # not completed (see the moduledoc). Completion is
  # the caller's own clean-walk record ONLY: a batch
  # whose walk stopped partway — a kill landing
  # mid-batch, a fence read failure, an audit outage,
  # an item whose sink append failed — stays pending
  # and is offered again, because re-walking is safe:
  # create_work dedupes against the chain's created
  # set, so the already-created signals come back
  # :already_created and only the unreached ones
  # create. (An earlier draft of this scan also
  # treated any work item under a batch as
  # completion; a review seat held it — a half-walked
  # batch would have abandoned its unreached signals
  # forever.)
  defp next_pending_batch(entries) do
    completed =
      MapSet.new(
        Enum.flat_map(entries, fn entry ->
          case entry do
            %{
              "type" => "goldrush_caller_cycle",
              "payload" => %{"batch_id" => id, "outcome" => "walk_completed"} = payload
            }
            when is_binary(id) ->
              if payload["failures"] in [0, nil], do: [id], else: []

            _other ->
              []
          end
        end)
      )

    entries
    |> Enum.filter(fn entry ->
      entry["type"] == "goldrush_batch_certified" and
        entry["payload"]["walk"] == "originated" and
        is_binary(entry["payload"]["batch_id"]) and
        not MapSet.member?(completed, entry["payload"]["batch_id"])
    end)
    |> Enum.sort_by(& &1["seq"])
    |> Enum.map(& &1["payload"]["batch_id"])
    |> List.first()
  end

  defp create_batch(state, entries, batch_id) do
    case ScoringReadback.reconstruct(entries, batch_id) do
      {:error, reason} ->
        finish_batch(state, batch_id, "reconstruct_failed", %{detail: inspect(reason)})

      {:ok, ranking} ->
        signals =
          Enum.map(ranking, fn entry ->
            %{
              id: entry.signal_id,
              version: entry.signal_version,
              score: entry.final_score,
              cost: entry.cost,
              repo: state.repo
            }
          end)

        context = %{
          ceiling: state.ceiling,
          seen: state.seen_fun.(),
          policy: state.policy,
          batch_id: batch_id,
          sink: sink_fun(state, batch_id),
          now: state.now_fun.()
        }

        case WorkCreation.create_work(signals, context) do
          {:ok, summary} ->
            state = %{state | created_total: state.created_total + length(summary.created)}

            # Item failures for the completion rule are
            # the retryable class only — a :create_failed
            # decision (sink or audit failure on an
            # otherwise-approved creation). Deliberate
            # per-signal refusals (envelope, dedupe,
            # ceiling) are terminal decisions for those
            # signals and do not hold the batch open.
            failures = Enum.count(summary.decisions, &(&1.decision == :create_failed))

            finish_batch(state, batch_id, "walk_completed", %{
              created: length(summary.created),
              committed: summary.committed,
              spent_before: summary.spent_before,
              failures: failures
            })

          {:error, reason} ->
            finish_batch(state, batch_id, reason_label(reason), %{})
        end
    end
  end

  # The cycle's outcome for a batch, recorded — but
  # only when it changed for that batch in this
  # incarnation, so a batch stuck on a transient
  # refusal does not write the same record every
  # tick. The change key is the outcome AND the
  # item-failure count: a walk_completed with
  # failures and the later clean walk_completed are
  # different outcomes for the completion rule, and
  # keying on the string alone would suppress the
  # clean record that completes the batch (a review
  # seat traced exactly that suppression). This
  # record is the caller's cycle account AND the
  # completion marker the pending scan reads: a clean
  # walk_completed (no item failures) is the only
  # thing that completes a batch.
  defp finish_batch(state, batch_id, outcome, fields) do
    report = Map.merge(%{batch_id: batch_id, outcome: outcome}, fields)
    change_key = {outcome, Map.get(fields, :failures)}

    if Map.get(state.batch_outcomes, batch_id) == change_key do
      {report, state}
    else
      payload =
        Map.merge(
          %{outbox_id: state.outbox_id, batch_id: batch_id, outcome: outcome},
          fields
        )

      case safe_record_sync(:goldrush_caller_cycle, payload) do
        {:ok, seq} ->
          {Map.put(report, :record_seq, seq),
           %{state | batch_outcomes: Map.put(state.batch_outcomes, batch_id, change_key)}}

        {:error, reason} ->
          {Map.put(report, :record_failed, reason), state}
      end
    end
  end

  # The sink (term T9): a durable append of one JSON
  # line per created item to the caller's outbox —
  # the exercise's shape, hardened by a review seat's
  # hold: the append is written and datasynced before
  # it reports success (a bare File.write reports
  # success for bytes still in flight, and the item
  # record on the chain would then promise a line the
  # disk never kept), and a torn tail — a fragment a
  # crash left without its newline — is terminated
  # with a newline FIRST, so the fragment becomes its
  # own (skippable, recorded) line instead of gluing
  # itself onto this item's line and eating it. The
  # drain is this same process, later in file order.
  # The batch id is closed over: the sink is built per
  # batch, inside the one process, so the line carries
  # the batch it was created under without any shared
  # state.
  defp sink_fun(state, batch_id) do
    path = state.outbox_path

    fn item ->
      line =
        Jason.encode!(%{
          item_id: item.item_id,
          signal_id: item.signal_id,
          signal_version: item.signal_version,
          score: item.score,
          cost: item.cost,
          repo: item.repo,
          batch_id: batch_id
        })

      prefix = if torn_tail?(path), do: "\n", else: ""
      durable_append(path, prefix <> line <> "\n")
    end
  end

  defp durable_append(path, bytes) do
    case :file.open(path, [:append, :raw, :binary]) do
      {:ok, io} ->
        result =
          with :ok <- :file.write(io, bytes),
               :ok <- :file.datasync(io) do
            :ok
          end

        # The handle closes on every path, failure
        # included.
        :file.close(io)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  # True when the file is non-empty and its last byte
  # is not a newline — a torn write's fragment. A tail
  # that cannot be read is treated as torn: the cost
  # of a needless leading newline is one empty line
  # the drain skips with a record, while the cost of
  # a missed tear is a glued, lost item.
  defp torn_tail?(path) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > 0 ->
        case :file.open(path, [:read, :raw, :binary]) do
          {:ok, io} ->
            torn =
              case :file.pread(io, size - 1, 1) do
                {:ok, "\n"} -> false
                {:ok, _byte} -> true
                _other -> true
              end

            :file.close(io)
            torn

          _error ->
            true
        end

      _other ->
        false
    end
  end

  # An audit-process crash mid-call must not kill the
  # caller; it is an unavailable audit, reported as
  # such.
  defp safe_record_sync(type, payload) do
    Log.record_sync(type, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end

  defp derive_outbox_id(path) do
    "goldrush-outbox-" <>
      (:crypto.hash(:sha256, path) |> Base.encode16(case: :lower) |> binary_part(0, 16))
  end

  # ----------------------------------------------------------------
  # GenServer wrapper
  # ----------------------------------------------------------------

  @doc """
  Start the caller. Options are `new_state/1`'s.
  Raises `ArgumentError` on a malformed option set —
  and on the keyed policy shape, which under
  Decision 19 this process never holds (see the
  moduledoc).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    validate_opts!(opts)
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc "Runs one cycle now and returns its report."
  @spec cycle_now(GenServer.server(), timeout()) :: map()
  def cycle_now(server \\ __MODULE__, timeout \\ 300_000) do
    GenServer.call(server, :cycle_now, timeout)
  end

  @doc "The caller's counters and configuration posture."
  @spec status(GenServer.server()) :: map()
  def status(server \\ __MODULE__) do
    GenServer.call(server, :status)
  end

  defp validate_opts!(opts) do
    path = Keyword.get(opts, :outbox_path)
    repo = Keyword.get(opts, :repo)
    full_repo = Keyword.get(opts, :full_repo)
    owner = Keyword.get(opts, :fleet_owner)
    context = Keyword.get(opts, :intake_context)
    policy = Keyword.get(opts, :policy)

    unless is_binary(path) and is_binary(repo) and repo != "" and is_binary(full_repo) and
             is_binary(owner) and owner != "" and is_map(context) do
      raise ArgumentError,
            "CreationCaller requires a binary :outbox_path, a non-empty binary " <>
              ":repo and :fleet_owner, a binary :full_repo, and a map :intake_context"
    end

    # Decision 19 is code-enforced here, as at the
    # doorbell consumer: the keyed policy shape is a
    # wiring error for a daemon-side standing process.
    # Either key alone refuses, under either key form:
    # a policy carrying only keys beside a feed shape
    # would still park a keyring in this process's
    # state, unused but held.
    keyed? =
      is_map(policy) and
        Enum.any?([:envelope, :keys, "envelope", "keys"], &Map.has_key?(policy, &1))

    if keyed? do
      raise ArgumentError,
            "CreationCaller refuses the keyed policy shape (a policy carrying " <>
              "an envelope and/or keys entry): under Decision 19 the daemon " <>
              "stays keyless — configure the receipt-feed shape " <>
              "%{receipt_path, envelope_hash, fleet_owner}"
    end

    feed? =
      is_map(policy) and is_binary(Map.get(policy, :receipt_path)) and
        is_binary(Map.get(policy, :envelope_hash)) and is_binary(Map.get(policy, :fleet_owner))

    unless policy == nil or feed? do
      raise ArgumentError,
            "CreationCaller :policy must be nil or the receipt-feed shape " <>
              "%{receipt_path, envelope_hash, fleet_owner}"
    end

    unless Keyword.get(opts, :enabled, false) in [true, false] do
      raise ArgumentError, "CreationCaller :enabled must be a boolean"
    end

    :ok
  end

  @impl true
  def init(opts) do
    state = new_state(opts) |> resolve_offset()
    if state.tick_ms, do: Process.send_after(self(), :cycle, state.tick_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:cycle_now, _from, state) do
    {report, state} = run_cycle(state)
    {:reply, report, state}
  end

  def handle_call(:status, _from, state) do
    {:reply,
     %{
       outbox_path: state.outbox_path,
       outbox_id: state.outbox_id,
       offset: state.offset,
       enabled: state.enabled,
       policy_configured: state.policy != nil,
       verified: state.verified,
       cycles: state.cycles,
       created_total: state.created_total,
       ceiling: state.ceiling
     }, state}
  end

  @impl true
  # The next tick is scheduled after this tick's work,
  # never before (the feed's timer discipline).
  def handle_info(:cycle, state) do
    {_report, state} = run_cycle(state)
    if state.tick_ms, do: Process.send_after(self(), :cycle, state.tick_ms)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
