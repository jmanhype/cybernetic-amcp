defmodule Cybernetic.Goldrush.Tripwire do
  @moduledoc """
  The T3 tripwire (UNI-asy3 closure follow-up,
  Opus §8 of the closure record; Jay's ruling
  2026-12-25): a ONE-SHOT, observe-mode alert on
  the first ORGANIC `:goldrush_batch_certified`
  record. When that batch has been consumed by the
  standing creation caller, the tripwire fires
  exactly once: it runs the chain-alone readback
  for the batch, measures the event-to-dispatch
  latency from chain timestamps, stages the report,
  and stands down forever. Live mode runs on
  exercise-proven certification only (the closure
  record's T3 statement); this module is the watch
  that makes the first organic batch its own event
  instead of a line in a later digest.

  ## What "organic" means — chain evidence only

  A `:goldrush_batch_certified` entry is ORGANIC
  iff all three limbs hold:

  1. **The live era is established.**
     `Cybernetic.Goldrush.EraBoundary.derive/1`
     returns `{:ok, boundary}`. Absent or ambiguous,
     NO classification is made at all: the run
     reports `:era_unestablished`, writes nothing,
     and fires nothing. Without the chain-proven
     boundary there is no live era for a
     certification to be organic *in*; classifying
     anyway would be guessing, and firing on a guess
     is what fail-closed forbids.
  2. **The certification landed after the live
     era's chain-proven start:** the cert entry's
     seq is strictly greater than
     `boundary.anchor_cycle_seq`. Enablement wrote
     no chain record; the anchor cycle is the first
     chain evidence of the live era, and
     `CreationCaller` is the only writer of cycle
     records — everything certified at or before
     the anchor is exercise/shadow era by the
     chain's own account. (The exercise cert of
     record, seq 14911 against anchor 20517, fails
     this limb.)
  3. **The fleet's labelling of record does not
     name it exercise:** the batch id is not in
     `Cybernetic.Goldrush.Reconciliation`'s
     disclosed exercise registry and the cert seq
     is not a disclosed exercise seq. (The exercise
     batch `feed-14901-14904-9794` fails this limb
     independently — double coverage with limb 2.)

  A cert failing limb 2 or 3 is classified
  `:exercise` — a positive classification from
  chain evidence — and recorded as seen. A cert
  record with no binary batch id is not
  classifiable and is skipped (never seen, never
  fired on).

  ## Consumption (dispatch)

  A batch is CONSUMED when a
  `:goldrush_caller_cycle` entry carries its batch
  id with outcome `walk_completed` and `failures`
  in `[0, nil]` — the caller's own completion
  definition, the same record `CreationCaller`'s
  pending scan treats as completion. The first
  such cycle is the dispatch of record.

  ## Observe mode — the whole contract

  The tripwire records and reports ONLY, in the
  boundary witness's discipline. It never writes
  to the audit chain, never touches the caller,
  the ceiling, or the fence, and never gates the
  verification it rides: `SpentVerification`
  carries the tripwire outcome in its report, and
  a tripwire failure rides as an error entry in
  that report without changing the verification's
  own verdict. State is a local JSON file (default
  `state/goldrush/tripwire.json`, beside the
  witness's; configured exactly like the witness's
  via `:goldrush_tripwire_state_path`), events are
  appended as JSON lines to a sibling events file,
  and staged reports land in the state file's
  directory. State writes follow the widening
  persist discipline: tmp file, chmod 0600, fsync,
  rename, dir fsync. There is no re-arm: once
  fired, the tripwire stands down.

  ## Outcomes and fail-closed posture

  - **Baseline.** The first run under an
    established era classifies every current cert
    and records it as seen — silently, UNLESS an
    organic + consumed batch is already on the
    chain, in which case the tripwire fires on it
    at baseline (the watch is for the first
    organic batch ever; if it predates the
    tripwire, the first observation is when the
    alert can happen — the fire record carries
    `at_baseline: true`). An organic unconsumed
    batch at baseline is recorded pending.
  - **No change.** Nothing new.
  - **Pending.** An organic cert is recorded
    awaiting consumption. First sight appends ONE
    `organic_batch_pending` event and a
    `Logger.warning`; later runs re-report pending
    without duplicating the event.
  - **Fired.** The earliest organic batch THAT
    HAS BEEN CONSUMED is consumed: the fire
    record is built from the chain alone
    (certification, scoring window, consuming
    cycle, items, dispositions, the
    `ScoringReadback` verification, and the
    latency spans), the `tripwire_fired` event
    line is appended and synced FIRST, the staged
    reports (`TRIPWIRE-REPORT.md` +
    `tripwire-report.json` in the state directory)
    are written second, and the state advances
    last — the witness ordering: a failure after
    the event lands re-fires (a duplicate event,
    visible) rather than losing the alert. The
    readback outcome is RECORDED in the fire
    record; a readback failure does not suppress
    the fire — if the first organic batch fails
    its readback, that is exactly what the report
    exists to show. The fire condition is the
    earliest CONSUMED organic batch, not the
    earliest certified one: an earlier organic
    batch that never completes its walk (a cycle
    that keeps reporting failures) cannot
    head-of-line block the alert forever — any
    such earlier unconsumed organic batches are
    named in the fire record's
    `earlier_unconsumed_organic`, and the state's
    pending field names the earliest unconsumed
    one AS OF FIRE TIME (after the fire the
    tripwire has stood down; the field is a
    documentary snapshot, not a live tracker).
  - **Already fired.** The fire stands; the state
    refreshes (head seq, run count) and nothing
    else happens. One-shot.
  - **Era unestablished.** No boundary: nothing
    written, nothing classified, nothing fired.
  - **Unreadable prior state.** A state file that
    exists but cannot be read, decoded, or
    validated returns `{:error,
    {:tripwire_state_unreadable, detail}}`; nothing
    is written and no clean bill is fabricated. A
    state file MISSING while the events file
    behind it is non-empty is the same posture
    (the witness's tripwire): events exist only
    because something was once recorded, so the
    state was lost after the fact.
  - **Never raises.** Any internal failure is
    caught and returned as `{:error,
    {:tripwire_failed, detail}}` — the tripwire
    must not be able to break the verification it
    observes.

  ## Latency — chain timestamps only

  Every span derives from entry `ts` fields; a
  missing or unparseable ts makes that span nil,
  never a fabricated number. `event_ts` is the
  earliest ts over the batch's
  `:goldrush_scoring_decision` entries (the scored
  verdicts landing — the event); `certified_ts`
  the certified entry's ts; `dispatched_ts` the
  consuming cycle's ts; `last_disposition_ts` the
  latest ts over the `goldrush_caller_outbox_cursor`
  records for the batch's work items. The headline
  span is event → dispatch.
  """

  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.EraBoundary
  alias Cybernetic.Goldrush.Reconciliation
  alias Cybernetic.Goldrush.ScoringReadback

  @state_version 1
  @known_classifications ["exercise", "organic"]

  @type report ::
          %{outcome: :baseline | :no_change, seen: non_neg_integer(), organic_seen: non_neg_integer()}
          | %{outcome: :pending, batch_id: binary(), cert_seq: pos_integer()}
          | %{
              outcome: :fired,
              batch_id: binary(),
              cert_seq: pos_integer(),
              event_to_dispatch_ms: integer() | nil,
              report_path: Path.t()
            }
          | %{outcome: :already_fired, batch_id: binary(), cert_seq: pos_integer()}
          | %{outcome: :era_unestablished, era: :absent | :ambiguous}
          | %{outcome: :error, error: term()}

  # ----------------------------------------------------------------
  # Classification (pure)
  # ----------------------------------------------------------------

  @doc """
  Classify every `:goldrush_batch_certified` entry
  in decoded `entries` under the era `boundary`
  EraBoundary established: a list of
  `%{batch_id, cert_seq, cert_ts, classification}`
  maps, one per batch (the FIRST cert record is a
  batch's certification of record), sorted by cert
  seq. Pure. The organic rule is the moduledoc's
  three limbs.
  """
  @spec certifications([map()], EraBoundary.boundary()) :: [map()]
  def certifications(entries, boundary) when is_list(entries) and is_map(boundary) do
    entries
    |> Enum.filter(fn entry -> entry["type"] == "goldrush_batch_certified" end)
    |> Enum.sort_by(& &1["seq"])
    |> Enum.reduce(%{}, fn entry, acc ->
      batch_id = entry["payload"]["batch_id"]
      seq = entry["seq"]

      # A certification without a binary batch id, or
      # without a positive-integer seq, is not a
      # certification of record: skipped entirely —
      # never classified, never persisted. (Persisting
      # a non-integer seq would write a seen record
      # the state validation then refuses to re-read:
      # the module must never write a state it cannot
      # itself read back.)
      cond do
        not is_binary(batch_id) -> acc
        not (is_integer(seq) and seq > 0) -> acc
        Map.has_key?(acc, batch_id) -> acc
        true -> Map.put(acc, batch_id, cert_record(entry, batch_id, boundary))
      end
    end)
    |> Map.values()
    |> Enum.sort_by(& &1.cert_seq)
  end

  defp cert_record(entry, batch_id, boundary) do
    seq = entry["seq"]

    classification =
      cond do
        not (is_integer(seq) and seq > boundary.anchor_cycle_seq) -> :exercise
        Reconciliation.exercise_batch?(batch_id) -> :exercise
        Reconciliation.exercise_seq?(seq) -> :exercise
        true -> :organic
      end

    %{batch_id: batch_id, cert_seq: seq, cert_ts: entry["ts"], classification: classification}
  end

  @doc """
  The consuming cycle entry for `batch_id` in
  decoded `entries`: the FIRST
  `:goldrush_caller_cycle` entry carrying the
  batch id with outcome `walk_completed` and
  `failures` in `[0, nil]` — the caller's own
  completion definition — or nil. Pure.
  """
  @spec consuming_cycle([map()], binary()) :: map() | nil
  def consuming_cycle(entries, batch_id) when is_list(entries) and is_binary(batch_id) do
    entries
    |> Enum.filter(fn entry ->
      entry["type"] == "goldrush_caller_cycle" and
        entry["payload"]["batch_id"] == batch_id and
        entry["payload"]["outcome"] == "walk_completed" and
        entry["payload"]["failures"] in [0, nil]
    end)
    |> Enum.sort_by(& &1["seq"])
    |> List.first()
  end

  # ----------------------------------------------------------------
  # The tripwire run
  # ----------------------------------------------------------------

  @doc """
  Observe the chain's certifications over decoded
  `entries` against the recorded tripwire state.
  Options: `:state_path` (default: the configured
  `:goldrush_tripwire_state_path`), `:events_path`
  (default: the state path's sibling
  `-events.jsonl`), and `:reports_dir` (default:
  the state path's directory).

  Returns `{:ok, result}` or `{:error, reason}`
  where reason is one of:
  `:tripwire_state_path_unconfigured` (a bare atom:
  no path in the options and none configured),
  `{:tripwire_state_unreadable, detail}`,
  `{:tripwire_event_write_failed, reason}`,
  `{:tripwire_report_write_failed, reason}`,
  `{:tripwire_state_write_failed, reason}`, or
  `{:tripwire_failed, detail}` for anything else.
  On every error, no clean bill is recorded.
  """
  @spec observe([map()], keyword()) :: {:ok, map()} | {:error, term()}
  def observe(entries, opts \\ []) when is_list(entries) do
    state_path = state_path(opts)

    if is_binary(state_path) do
      do_observe(entries, state_path, events_path(opts, state_path), reports_dir(opts, state_path))
    else
      {:error, :tripwire_state_path_unconfigured}
    end
  rescue
    error -> {:error, {:tripwire_failed, {error.__struct__, Exception.message(error)}}}
  catch
    kind, reason -> {:error, {:tripwire_failed, {kind, reason}}}
  end

  @doc """
  Observe the running audit log's entries — the
  shell `SpentVerification` invokes on every
  verification run. `{:error, :audit_unavailable}`
  when no audit log is running (an unverifiable
  chain is never a tripwire pass).
  """
  @spec observe_current(keyword()) :: {:ok, map()} | {:error, term()}
  def observe_current(opts \\ []) do
    if Process.whereis(Log) == nil do
      {:error, :audit_unavailable}
    else
      opts = default_state_path(opts)
      observe(Log.entries_between(), opts)
    end
  rescue
    # Total, like observe/2: the shell's own calls
    # (Log.dir/0 inside the path default, the entry
    # read) run outside observe/2's rescue scope, and
    # a tripwire failure must never escape into the
    # verification it observes.
    error -> {:error, {:tripwire_failed, {error.__struct__, Exception.message(error)}}}
  catch
    :exit, _reason -> {:error, :audit_unavailable}
    kind, reason -> {:error, {:tripwire_failed, {kind, reason}}}
  end

  @doc """
  The recorded tripwire state at the resolved state
  path, read-only: `{:ok, state}`, `:no_prior` when
  no run has recorded yet, or `{:error,
  {:tripwire_state_unreadable, detail}}`. Writes
  nothing.
  """
  @spec recorded_state(keyword()) ::
          {:ok, map()}
          | :no_prior
          | {:error, :audit_unavailable}
          | {:error, :tripwire_state_path_unconfigured}
          | {:error, {:tripwire_state_unreadable, term()}}
  def recorded_state(opts \\ []) do
    opts =
      if state_path(opts) || Process.whereis(Log) == nil do
        opts
      else
        default_state_path(opts)
      end

    case state_path(opts) do
      nil -> {:error, :tripwire_state_path_unconfigured}
      path -> read_state(path)
    end
  catch
    :exit, _reason -> {:error, :audit_unavailable}
  end

  # ----------------------------------------------------------------
  # The run, step by step
  # ----------------------------------------------------------------

  defp do_observe(entries, state_path, events_path, reports_dir) do
    head = head_seq(entries)

    case EraBoundary.derive(entries) do
      {:ok, boundary} ->
        do_observe_established(entries, boundary, head, state_path, events_path, reports_dir)

      :absent ->
        {:ok,
         %{
           outcome: :era_unestablished,
           era: :absent,
           head_seq: head,
           state_path: state_path
         }}

      {:ambiguous, detail} ->
        {:ok,
         %{
           outcome: :era_unestablished,
           era: :ambiguous,
           detail: encode_term(detail),
           head_seq: head,
           state_path: state_path
         }}
    end
  end

  defp do_observe_established(entries, boundary, head, state_path, events_path, reports_dir) do
    certs = certifications(entries, boundary)

    case read_state(state_path) do
      {:error, _detail} = error ->
        error

      :no_prior ->
        with :ok <- check_events_without_state(events_path) do
          state = new_state(certs, head, boundary)
          advance(state, certs, entries, head, state_path, events_path, reports_dir, true)
        else
          {:error, {:tripwire_state_unreadable, _detail}} = error -> error
        end

      {:ok, recorded} ->
        state = refresh_state(recorded, merge_seen(recorded, certs), head, boundary)
        advance(state, certs, entries, head, state_path, events_path, reports_dir, false)
    end
  end

  # The shared advance: fired stands down; otherwise
  # the earliest organic cert decides — consumed
  # fires, unconsumed pends (event on first sight),
  # none settles as baseline / no_change.
  defp advance(state, _certs, entries, head, state_path, events_path, reports_dir, baseline?) do
    cond do
      state["fired"] != nil ->
        fired = state["fired"]

        case write_state(state_path, state) do
          :ok ->
            {:ok,
             %{
               outcome: :already_fired,
               batch_id: fired["batch_id"],
               cert_seq: fired["cert_seq"],
               head_seq: head,
               state_path: state_path
             }}

          {:error, reason} ->
            {:error, {:tripwire_state_write_failed, reason}}
        end

      true ->
        organics = organic_certs(state["seen"])

        case Enum.find(organics, fn cert -> consuming_cycle(entries, cert.batch_id) != nil end) do
          nil ->
            case organics do
              [] ->
                case write_state(state_path, state) do
                  :ok ->
                    {:ok,
                     %{
                       outcome: if(baseline?, do: :baseline, else: :no_change),
                       seen: length(state["seen"]),
                       organic_seen: 0,
                       head_seq: head,
                       state_path: state_path
                     }}

                  {:error, reason} ->
                    {:error, {:tripwire_state_write_failed, reason}}
                end

              [earliest | _rest] ->
                pend(state, earliest, head, state_path, events_path, baseline?)
            end

          cert ->
            earlier = Enum.take_while(organics, fn other -> other.cert_seq < cert.cert_seq end)
            cycle = consuming_cycle(entries, cert.batch_id)

            # The documentary pending posture after
            # the fire: the earliest organic batch
            # still unconsumed (the fired batch
            # excluded) — the state keeps naming it
            # even though the tripwire has stood down.
            next_pending =
              Enum.find(organics, fn other ->
                other.batch_id != cert.batch_id and
                  consuming_cycle(entries, other.batch_id) == nil
              end)

            fire(
              state,
              cert,
              cycle,
              earlier,
              next_pending,
              entries,
              head,
              state_path,
              events_path,
              reports_dir,
              baseline?
            )
        end
    end
  end

  # An organic cert awaiting consumption. The event
  # lands on FIRST SIGHT only (the state carries the
  # pending batch; a state that already pends this
  # batch re-reports without a duplicate event).
  defp pend(state, cert, head, state_path, events_path, baseline?) do
    pending = %{
      "batch_id" => cert.batch_id,
      "cert_seq" => cert.cert_seq,
      "cert_ts" => cert.cert_ts
    }

    first_sight? = state["pending"] == nil or state["pending"]["batch_id"] != cert.batch_id
    state = %{state | "pending" => pending}

    event =
      if first_sight? do
        %{
          "kind" => "organic_batch_pending",
          "batch_id" => cert.batch_id,
          "cert_seq" => cert.cert_seq,
          "certified_ts" => cert.cert_ts,
          "head_seq" => head,
          "observed_at" => now()
        }
      end

    with :ok <- maybe_append_event(events_path, event),
         state <- put_last_event(state, event),
         :ok <- write_state(state_path, state) do
      if event do
        Logger.warning(
          "goldrush tripwire: first ORGANIC batch certified, awaiting consumption: " <>
            "#{cert.batch_id} (cert seq #{cert.cert_seq}; event recorded in #{events_path})"
        )
      end

      {:ok,
       %{
         outcome: :pending,
         batch_id: cert.batch_id,
         cert_seq: cert.cert_seq,
         baseline: baseline?,
         head_seq: head,
         state_path: state_path
       }}
    else
      {:error, {:event, reason}} -> {:error, {:tripwire_event_write_failed, reason}}
      {:error, reason} -> {:error, {:tripwire_state_write_failed, reason}}
    end
  end

  # The one-shot fire. Ordering is the witness's:
  # the event lands (and syncs) FIRST, the staged
  # reports second, the state advance last — a
  # failure after the event re-fires (duplicate
  # event, visible) rather than losing the alert.
  defp fire(state, cert, cycle, earlier_unconsumed, next_pending, entries, head, state_path, events_path, reports_dir, baseline?) do
    record =
      build_fire_record(entries, cert, cycle, earlier_unconsumed, state["era_boundary"], baseline?)

    event = %{
      "kind" => "tripwire_fired",
      "batch_id" => cert.batch_id,
      "cert_seq" => cert.cert_seq,
      "certified_ts" => record["certified_ts"],
      "dispatched_ts" => record["dispatched_ts"],
      "event_to_dispatch_ms" => record["latency_ms"]["event_to_dispatch"],
      "readback" => record["readback"]["status"],
      "report" => Path.join(reports_dir, "TRIPWIRE-REPORT.md"),
      "head_seq" => head,
      "observed_at" => now()
    }

    pending_after =
      case next_pending do
        nil ->
          nil

        other ->
          %{"batch_id" => other.batch_id, "cert_seq" => other.cert_seq, "cert_ts" => other.cert_ts}
      end

    state = %{state | "pending" => pending_after, "fired" => record}

    with :ok <- append_event(events_path, event),
         :ok <- write_reports(reports_dir, record),
         state <- put_last_event(state, event),
         :ok <- write_state(state_path, state) do
      Logger.warning(
        "goldrush tripwire: FIRED — first organic batch #{cert.batch_id} " <>
          "(cert seq #{cert.cert_seq}) consumed at seq #{cycle["seq"]}; " <>
          "event-to-dispatch #{inspect(record["latency_ms"]["event_to_dispatch"])} ms; " <>
          "report staged at #{Path.join(reports_dir, "TRIPWIRE-REPORT.md")}"
      )

      {:ok,
       %{
         outcome: :fired,
         fire: record,
         event: event,
         head_seq: head,
         state_path: state_path
       }}
    else
      {:error, {:event, reason}} -> {:error, {:tripwire_event_write_failed, reason}}
      {:error, {:report, reason}} -> {:error, {:tripwire_report_write_failed, reason}}
      {:error, reason} -> {:error, {:tripwire_state_write_failed, reason}}
    end
  end

  defp maybe_append_event(_events_path, nil), do: :ok
  defp maybe_append_event(events_path, event), do: append_event(events_path, event)

  defp put_last_event(state, nil), do: state
  defp put_last_event(state, event), do: %{state | "last_event" => event}

  # ----------------------------------------------------------------
  # The fire record (chain evidence alone)
  # ----------------------------------------------------------------

  defp build_fire_record(entries, cert, cycle, earlier_unconsumed, era_boundary, baseline?) do
    batch_id = cert.batch_id

    scoring =
      Enum.filter(entries, fn entry ->
        entry["type"] == "goldrush_scoring_decision" and
          entry["payload"]["batch_id"] == batch_id
      end)

    items =
      entries
      |> Enum.filter(fn entry ->
        entry["type"] == "goldrush_work_item" and entry["payload"]["batch_id"] == batch_id
      end)
      |> Enum.sort_by(& &1["seq"])

    item_ids = MapSet.new(items, & &1["payload"]["item_id"])

    dispositions =
      entries
      |> Enum.filter(fn entry ->
        entry["type"] == "goldrush_caller_outbox_cursor" and
          MapSet.member?(item_ids, entry["payload"]["item_id"])
      end)
      |> Enum.sort_by(& &1["seq"])

    event_ts = scoring |> Enum.map(& &1["ts"]) |> earliest_ts()
    scoring_last_ts = scoring |> Enum.map(& &1["ts"]) |> latest_ts()
    first_item_ts = items |> Enum.map(& &1["ts"]) |> earliest_ts()
    last_disposition_ts = dispositions |> Enum.map(& &1["ts"]) |> latest_ts()

    %{
      "kind" => "t3_tripwire_fire",
      "version" => @state_version,
      "batch_id" => batch_id,
      "cert_seq" => cert.cert_seq,
      "certified_ts" => cert.cert_ts,
      "at_baseline" => baseline?,
      "fired_at" => now(),
      "era_boundary" => era_boundary,
      "earlier_unconsumed_organic" =>
        Enum.map(earlier_unconsumed, fn other ->
          %{"batch_id" => other.batch_id, "cert_seq" => other.cert_seq, "cert_ts" => other.cert_ts}
        end),
      "scoring_window" => %{
        "decisions" => length(scoring),
        "first_ts" => event_ts,
        "last_ts" => scoring_last_ts
      },
      "consuming_cycle" => %{
        "seq" => cycle["seq"],
        "ts" => cycle["ts"],
        "created" => cycle["payload"]["created"],
        "committed" => cycle["payload"]["committed"],
        "failures" => cycle["payload"]["failures"]
      },
      "dispatched_ts" => cycle["ts"],
      "items" =>
        Enum.map(items, fn entry ->
          %{
            "item_id" => entry["payload"]["item_id"],
            "seq" => entry["seq"],
            "ts" => entry["ts"],
            "cost" => entry["payload"]["cost"],
            "decision_seq" => entry["payload"]["decision_seq"]
          }
        end),
      "first_item_ts" => first_item_ts,
      "dispositions" =>
        Enum.map(dispositions, fn entry ->
          %{
            "item_id" => entry["payload"]["item_id"],
            "disposition" => entry["payload"]["disposition"],
            "seq" => entry["seq"],
            "ts" => entry["ts"]
          }
        end),
      "last_disposition_ts" => last_disposition_ts,
      "readback" => readback(entries, batch_id),
      "latency_ms" => %{
        "event_to_certified" => span_ms(event_ts, cert.cert_ts),
        "certified_to_dispatch" => span_ms(cert.cert_ts, cycle["ts"]),
        "event_to_dispatch" => span_ms(event_ts, cycle["ts"]),
        "event_to_last_disposition" => span_ms(event_ts, last_disposition_ts)
      }
    }
  end

  # The chain-alone verification (UNI-x49v): the
  # ranking must reconstruct from the scoring
  # records and equal the origination walk's
  # decisions. The outcome is recorded, never
  # gating the fire — and "never gating" is total:
  # an unexpected return shape, a raise, or an exit
  # inside the readback on malformed entries is
  # caught HERE and recorded as a readback error,
  # so the readback cannot escape into observe/2's
  # rescue and silently veto the fire it was only
  # meant to witness.
  defp readback(entries, batch_id) do
    decision_payloads =
      entries
      |> Enum.filter(fn entry -> entry["type"] == "goldrush_origination_decision" end)
      |> Enum.map(& &1["payload"])

    with {:ok, ranking} <- ScoringReadback.reconstruct(entries, batch_id),
         :ok <- ScoringReadback.verify_against_decisions(ranking, decision_payloads, batch_id) do
      top = List.first(ranking)

      %{
        "status" => "ok",
        "ranked" => length(ranking),
        "top_signal_id" => if(top, do: top.signal_id),
        "top_final_score" => if(top, do: top.final_score)
      }
    else
      {:error, reason} -> %{"status" => "error", "error" => encode_term(reason)}
      other -> %{"status" => "error", "error" => encode_term({:unexpected_readback_return, other})}
    end
  rescue
    error ->
      %{
        "status" => "error",
        "error" => encode_term({:readback_raised, error.__struct__, Exception.message(error)})
      }
  catch
    kind, reason ->
      %{"status" => "error", "error" => encode_term({:readback_caught, kind, reason})}
  end

  # Earliest/latest by PARSED time, never by raw
  # string order: ISO-8601 strings of differing
  # precision do not sort chronologically
  # ("…10:00:00Z" sorts after "…10:00:00.5Z"), and a
  # wrong pick would produce a wrong number that
  # looks valid. Unparseable timestamps are ignored;
  # if none parse, the span is unmeasurable (nil).
  defp earliest_ts(timestamps), do: extreme_ts(timestamps, :earliest)
  defp latest_ts(timestamps), do: extreme_ts(timestamps, :latest)

  defp extreme_ts(timestamps, which) do
    parsed =
      timestamps
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(fn raw ->
        case DateTime.from_iso8601(raw) do
          {:ok, dt, _offset} -> [{dt, raw}]
          _unparseable -> []
        end
      end)

    case parsed do
      [] ->
        nil

      _nonempty ->
        {_, raw} =
          Enum.reduce(parsed, fn {dt, _raw} = candidate, {best_dt, _best_raw} = best ->
            case {which, DateTime.compare(dt, best_dt)} do
              {:earliest, :lt} -> candidate
              {:latest, :gt} -> candidate
              _keep -> best
            end
          end)

        raw
    end
  end

  defp span_ms(nil, _to), do: nil
  defp span_ms(_from, nil), do: nil

  # A non-binary endpoint (a malformed entry's ts)
  # is unmeasurable, not an exception.
  defp span_ms(from, to) when not is_binary(from) or not is_binary(to), do: nil

  defp span_ms(from, to) do
    with {:ok, from_dt, _} <- DateTime.from_iso8601(from),
         {:ok, to_dt, _} <- DateTime.from_iso8601(to),
         diff when diff >= 0 <- DateTime.diff(to_dt, from_dt, :millisecond) do
      diff
    else
      # Unparseable, or a negative span (a dispatch
      # recorded before its event — a chain that
      # contradicts itself): not a measurement.
      _unmeasurable -> nil
    end
  end

  # ----------------------------------------------------------------
  # The staged reports
  # ----------------------------------------------------------------

  defp write_reports(reports_dir, record) do
    md_path = Path.join(reports_dir, "TRIPWIRE-REPORT.md")
    json_path = Path.join(reports_dir, "tripwire-report.json")

    with :ok <- File.mkdir_p(reports_dir),
         :ok <- write_file_0600(md_path, render_report_safe(record)),
         :ok <- write_file_0600(json_path, Jason.encode!(record, pretty: true) <> "\n") do
      :ok
    else
      {:error, reason} -> {:error, {:report, reason}}
    end
  end

  # The renderer interpolates chain fields; a field
  # of an unexpected shape (a non-String.Chars value
  # in a ts or id slot) must not strand the fire
  # after its event has already landed — every later
  # run would append another fired event and still
  # stage no report. On any render failure, fall
  # back to the JSON record itself, which is
  # JSON-safe by construction.
  defp render_report_safe(record) do
    render_report(record)
  rescue
    _error ->
      "# GoldRush T3 tripwire — FIRED (fallback rendering)\n\n" <>
        "The structured report could not be rendered from the fire record; " <>
        "the full record follows as JSON (the same content as tripwire-report.json).\n\n" <>
        "```json\n" <> Jason.encode!(record, pretty: true) <> "\n```\n"
  end

  # Atomic 0600 write, the state discipline: tmp,
  # chmod before rename, fsync, rename, dir fsync.
  defp write_file_0600(path, contents) do
    tmp = path <> ".tmp." <> Integer.to_string(:erlang.unique_integer([:positive]))

    with :ok <- File.write(tmp, contents),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- sync_file(tmp),
         :ok <- File.rename(tmp, path),
         :ok <- sync_dir(Path.dirname(path)) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end

  defp render_report(record) do
    latency = record["latency_ms"]
    cycle = record["consuming_cycle"]
    window = record["scoring_window"]
    readback = record["readback"]

    readback_line =
      case readback["status"] do
        "ok" -> "ok — ranking reconstructed, #{readback["ranked"]} ranked signal(s), verified against the origination walk"
        _other -> "ERROR — #{inspect(readback["error"])}"
      end

    items =
      case record["items"] do
        [] ->
          "- none on chain"

        items ->
          Enum.map_join(items, "\n", fn item ->
            "- `#{item["item_id"]}` — seq #{item["seq"]}, cost #{inspect(item["cost"])}, decision seq #{inspect(item["decision_seq"])}, at #{item["ts"]}"
          end)
      end

    dispositions =
      case record["dispositions"] do
        [] ->
          "- none on chain at fire time"

        dispositions ->
          Enum.map_join(dispositions, "\n", fn disposition ->
            "- `#{disposition["item_id"]}` — #{disposition["disposition"]}, seq #{disposition["seq"]}, at #{disposition["ts"]}"
          end)
      end

    earlier =
      case record["earlier_unconsumed_organic"] do
        [] ->
          ""

        earlier ->
          lines =
            Enum.map_join(earlier, "\n", fn other ->
              "- `#{other["batch_id"]}` — certified seq #{other["cert_seq"]} at #{other["cert_ts"]}, not consumed at fire time"
            end)

          "\n    ## Earlier organic batches not yet consumed\n\n    #{lines}\n"
      end

    """
    # T3 TRIPWIRE — first organic GoldRush batch

    **The first organic certified batch has landed and been
    consumed.** Live mode no longer runs on exercise-proven
    certification only; the T3 first-organic watch is
    discharged by this event.

    - Batch: `#{record["batch_id"]}`
    - Certified: seq #{record["cert_seq"]} at #{record["certified_ts"]}
    - Fired at: #{record["fired_at"]}#{if record["at_baseline"], do: " (at tripwire baseline — the batch predates the tripwire)", else: ""}
    - Scoring window: #{window["decisions"]} scoring decision(s), #{window["first_ts"]} → #{window["last_ts"]}
    - Consuming cycle: seq #{cycle["seq"]} at #{cycle["ts"]} — created #{inspect(cycle["created"])}, committed #{inspect(cycle["committed"])}, failures #{inspect(cycle["failures"])}
    - Readback (chain-alone, UNI-x49v): #{readback_line}

    ## Latency (chain timestamps)

    - Event → certified: #{span_text(latency["event_to_certified"])}
    - Certified → dispatch: #{span_text(latency["certified_to_dispatch"])}
    - **Event → dispatch: #{span_text(latency["event_to_dispatch"])}**
    - Event → last disposition: #{span_text(latency["event_to_last_disposition"])}

    ## Work items

    #{items}

    ## Dispositions

    #{dispositions}
    #{earlier}
    """
  end

  defp span_text(nil), do: "not measurable from the chain (a timestamp is absent)"
  defp span_text(ms), do: "#{ms} ms"

  # ----------------------------------------------------------------
  # State: read, validate, write
  # ----------------------------------------------------------------

  defp read_state(path) do
    case File.read(path) do
      {:error, :enoent} ->
        :no_prior

      {:error, reason} ->
        {:error, {:tripwire_state_unreadable, {:read, reason}}}

      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, decoded} ->
            if valid_state?(decoded) do
              {:ok, decoded}
            else
              {:error, {:tripwire_state_unreadable, :invalid_shape}}
            end

          {:error, decode_error} ->
            {:error, {:tripwire_state_unreadable, {:json, Exception.message(decode_error)}}}
        end
    end
  end

  defp valid_state?(decoded) when is_map(decoded) do
    decoded["version"] == @state_version and is_integer(decoded["head_seq"]) and
      is_list(decoded["seen"]) and Enum.all?(decoded["seen"], &valid_seen?/1) and
      valid_pending?(decoded["pending"]) and valid_fired?(decoded["fired"]) and
      is_map(decoded["era_boundary"])
  end

  defp valid_state?(_decoded), do: false

  defp valid_seen?(seen) when is_map(seen) do
    is_binary(seen["batch_id"]) and is_integer(seen["cert_seq"]) and
      seen["classification"] in @known_classifications
  end

  defp valid_seen?(_seen), do: false

  defp valid_pending?(nil), do: true

  defp valid_pending?(pending) when is_map(pending) do
    is_binary(pending["batch_id"]) and is_integer(pending["cert_seq"])
  end

  defp valid_pending?(_pending), do: false

  defp valid_fired?(nil), do: true

  defp valid_fired?(fired) when is_map(fired) do
    fired["kind"] == "t3_tripwire_fire" and is_binary(fired["batch_id"]) and
      is_integer(fired["cert_seq"]) and is_map(fired["latency_ms"])
  end

  defp valid_fired?(_fired), do: false

  defp new_state(certs, head, boundary) do
    timestamp = now()

    %{
      "version" => @state_version,
      "era_boundary" => encode_boundary(boundary),
      "seen" => Enum.map(certs, &encode_cert/1),
      "pending" => nil,
      "fired" => nil,
      "head_seq" => head,
      "runs" => 1,
      "baseline" => true,
      "first_observed_at" => timestamp,
      "last_observed_at" => timestamp,
      "last_event" => nil
    }
  end

  defp refresh_state(recorded, seen, head, boundary) do
    %{
      "version" => @state_version,
      "era_boundary" => encode_boundary(boundary),
      "seen" => seen,
      "pending" => recorded["pending"],
      "fired" => recorded["fired"],
      "head_seq" => head,
      "runs" => (recorded["runs"] || 0) + 1,
      "baseline" => false,
      "first_observed_at" => recorded["first_observed_at"],
      "last_observed_at" => now(),
      "last_event" => recorded["last_event"]
    }
  end

  # New certs join the seen list; a batch already
  # seen keeps its recorded classification (the
  # first cert record is the certification of
  # record, and the boundary it was classified
  # under is the one that stood when it was seen —
  # the boundary cannot move within the derivation,
  # so a re-classification could only differ if the
  # era itself flipped, which the boundary witness
  # alarms on separately).
  defp merge_seen(recorded, certs) do
    known = MapSet.new(recorded["seen"], & &1["batch_id"])

    additions =
      certs
      |> Enum.reject(fn cert -> MapSet.member?(known, cert.batch_id) end)
      |> Enum.map(&encode_cert/1)

    Enum.sort_by(recorded["seen"] ++ additions, & &1["cert_seq"])
  end

  # Every organic cert in the seen list, earliest
  # first, in the atom-keyed shape the run logic
  # uses. The fire condition reads the earliest
  # CONSUMED one; the pending posture reads the
  # earliest overall.
  defp organic_certs(seen) do
    seen
    |> Enum.filter(fn entry -> entry["classification"] == "organic" end)
    |> Enum.sort_by(& &1["cert_seq"])
    |> Enum.map(fn entry ->
      %{batch_id: entry["batch_id"], cert_seq: entry["cert_seq"], cert_ts: entry["cert_ts"]}
    end)
  end

  defp encode_cert(cert) do
    %{
      "batch_id" => cert.batch_id,
      "cert_seq" => cert.cert_seq,
      "cert_ts" => cert.cert_ts,
      "classification" => Atom.to_string(cert.classification)
    }
  end

  defp encode_boundary(boundary) do
    %{
      "anchor_cycle_seq" => boundary.anchor_cycle_seq,
      "boundary_decision_seq" => boundary.boundary_decision_seq,
      "boundary_item_seq" => boundary.boundary_item_seq,
      "batch_id" => boundary.batch_id
    }
  end

  # A missing state file with a NON-EMPTY events
  # file behind it is not a first run: events exist
  # only because something was once recorded, so the
  # state was lost after the fact — and baselining
  # silently here would re-arm exactly the silent
  # condition the tripwire exists to catch. An
  # error, surfaced in every verification report
  # until a human restores the state or clears both
  # files. (The witness's tripwire, adopted.)
  defp check_events_without_state(events_path) do
    case File.stat(events_path) do
      {:ok, %{size: size}} when size > 0 ->
        {:error, {:tripwire_state_unreadable, :state_missing_events_present}}

      _absent_or_empty ->
        :ok
    end
  end

  # The widening persist discipline: tmp file, chmod
  # 0600 before the rename so the state path never
  # exists with looser bits, fsync, rename, dir fsync.
  defp write_state(path, state) do
    payload = Jason.encode!(state)
    tmp = path <> ".tmp." <> Integer.to_string(:erlang.unique_integer([:positive]))

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, payload),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- sync_file(tmp),
         :ok <- File.rename(tmp, path),
         :ok <- sync_dir(Path.dirname(path)) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end

  # The event is synced to disk — file, then its
  # directory (which also covers the file's
  # creation) — BEFORE the state write that follows
  # it: the ordering guarantee (event first) is only
  # real if the event is durable first. A sync
  # failure is an event failure: the state is not
  # advanced and the change is re-detected next run.
  defp append_event(path, event) do
    line = Jason.encode!(event) <> "\n"
    creating? = not File.exists?(path)

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- create_events_file(path, creating?),
         :ok <- File.write(path, line, [:append]),
         :ok <- sync_file(path),
         :ok <- sync_dir(Path.dirname(path)) do
      :ok
    else
      {:error, reason} -> {:error, {:event, reason}}
    end
  end

  # The events file carries the same 0600 discipline
  # as the state file: when this append creates it,
  # the file is created empty and chmodded BEFORE
  # the event lands, so a chmod failure is an event
  # failure with nothing recorded — never a landed
  # event mislabelled as failed. (An existing file's
  # mode is the operator's.)
  defp create_events_file(_path, false), do: :ok

  defp create_events_file(path, true) do
    with :ok <- File.write(path, "", [:write]),
         :ok <- File.chmod(path, 0o600) do
      :ok
    end
  end

  # The widening persist helpers, verbatim in shape:
  # a file is synced through an append handle, a
  # directory through a directory handle (a plain
  # read open of a directory is :eisdir here).
  defp sync_file(path) do
    case File.open(path, [:append]) do
      {:ok, io_device} ->
        result = :file.sync(io_device)
        File.close(io_device)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp sync_dir(dir) do
    case File.open(dir, [:read, :directory]) do
      {:ok, io_device} ->
        result = :file.sync(io_device)
        File.close(io_device)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ----------------------------------------------------------------
  # Encodings and paths
  # ----------------------------------------------------------------

  # A deterministic JSON-safe encoding for arbitrary
  # terms (the SpendReconciled discrepancy encoding,
  # adopted in the witness's shape): atoms, tuples,
  # and maps are tagged so the encoding is injective
  # over those shapes, and a reader compares
  # encodings, never raw terms.
  defp encode_term(nil), do: nil
  defp encode_term(true), do: true
  defp encode_term(false), do: false
  defp encode_term(term) when is_atom(term), do: %{"a" => Atom.to_string(term)}

  defp encode_term(term) when is_tuple(term) do
    %{"t" => term |> Tuple.to_list() |> Enum.map(&encode_term/1)}
  end

  defp encode_term(term) when is_list(term), do: Enum.map(term, &encode_term/1)

  defp encode_term(term) when is_map(term) do
    if Map.has_key?(term, :__struct__) do
      # A struct does not implement Enumerable; it
      # is recorded by its inspected form rather
      # than raising inside the encoder.
      %{"i" => inspect(term)}
    else
      pairs =
        term
        |> Enum.map(fn {key, value} -> [encode_key(key), encode_term(value)] end)
        |> Enum.sort()

      %{"m" => pairs}
    end
  end

  # Map keys: binaries pass through; atoms and
  # numbers stringify; anything else (a tuple, a
  # nested map, a pid used as a key) is recorded by
  # its inspected form. `to_string/1` alone would
  # raise on those, and the encoder runs inside
  # error paths — including the readback's own catch
  # clause, which has no rescue of its own.
  defp encode_key(key) when is_binary(key), do: key
  defp encode_key(key) when is_atom(key) or is_number(key), do: to_string(key)
  defp encode_key(key), do: inspect(key)

  defp encode_term(term) when is_integer(term) or is_float(term) or is_binary(term),
    do: term

  # Totality: anything else (a pid, a reference, a
  # function, a port) is recorded by its inspected
  # form. The encoder itself must never raise — it
  # runs inside error paths.
  defp encode_term(term), do: %{"i" => inspect(term)}

  defp state_path(opts) do
    Keyword.get(opts, :state_path) ||
      Application.get_env(:cybernetic, :goldrush_tripwire_state_path)
  end

  defp events_path(opts, state_path) do
    Keyword.get(opts, :events_path) ||
      Path.rootname(state_path) <> "-events.jsonl"
  end

  defp reports_dir(opts, state_path) do
    Keyword.get(opts, :reports_dir) || Path.dirname(state_path)
  end

  # The code default, dev/test only (production names
  # the path by env, the widening discipline): beside
  # the witness's own state file, under the audit
  # dir's parent `goldrush/` directory.
  defp default_state_path(opts) do
    if state_path(opts) do
      opts
    else
      case Log.dir() do
        nil -> opts
        dir -> Keyword.put(opts, :state_path, Path.join([Path.dirname(dir), "goldrush", "tripwire.json"]))
      end
    end
  end

  defp head_seq([]), do: 0

  defp head_seq(entries) do
    entries
    |> Enum.map(& &1["seq"])
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> 0 end)
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
