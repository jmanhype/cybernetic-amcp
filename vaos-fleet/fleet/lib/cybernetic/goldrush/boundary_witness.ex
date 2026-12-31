defmodule Cybernetic.Goldrush.BoundaryWitness do
  @moduledoc """
  The GoldRush era-boundary witness (UNI-asy3,
  observe mode; Jay's ruling 2026-12-25, proposed by
  both review seats in the Decision 21 ceiling-baseline
  leg): on every standing verification run, derive the
  era boundary from the chain and record what was
  derived; when a later run derives something
  DIFFERENT, record that as an alarm-grade event.

  ## Why it exists

  Decision 21's ceiling binds the live-era figure only
  while `Cybernetic.Goldrush.EraBoundary` establishes
  the boundary. An established boundary cannot move
  within the derivation — the anchor is the earliest
  candidate and the chain is append-only — but a
  post-anchor record can make a later derivation come
  back ambiguous (a late-landing prior-caller-activity
  shape), and a chain that somehow lost its anchor
  derives absent. Either way the creation fold falls
  back to the chain-wide figure and the caller is
  re-pinched with no error anywhere. The witness is
  the tripwire: the first verification run that
  derives the new shape records the flip, with the old
  and new observations side by side.

  ## Observe mode — the whole contract

  The witness records and reports ONLY. It never
  writes to the audit chain, never touches the
  caller, the ceiling, or the fence, and never gates
  the verification it rides: `SpentVerification`
  carries the witness outcome in its report, and a
  witness failure rides as an error entry in that
  report without changing the verification's own
  verdict. There is no auto-remediation and no
  disabling — a boundary change is a fact for a human
  ruling, surfaced the moment it is derived.

  ## The recording: local files, not chain records

  The witness state is a JSON file (default
  `state/goldrush/boundary-witness.json`, beside the
  caller's own state files; configured exactly like
  the widening ledger's state file via
  `:goldrush_boundary_witness_state_path`), and
  events are appended as JSON lines to a sibling
  events file. A chain write on every verification
  run would make the "read-only witness" a chain
  writer whose records are one more claim to verify,
  and would spend the derivation's indifference to
  unknown record types for no benefit; the
  fence-health precedent is likewise observational
  with no chain writes. State writes follow the
  widening persist discipline: tmp file, chmod 0600,
  fsync, rename, dir fsync.

  ## Outcomes and fail-closed posture

  - **Baseline.** The first run against a state path
    records the derived observation silently — a
    baseline is a starting point, not a change.
  - **No change.** A later run deriving the same
    observation refreshes the state (head seq, run
    count) and reports `:no_change`.
  - **Changed.** A later run deriving a different
    observation — different anchor or item seqs,
    established ↔ fallback, established ↔ ambiguous,
    or a different ambiguity reason — is an EVENT.
    The event line is appended to the events file
    FIRST — and synced (file, then directory) — and
    the state file advanced second: the ordering is
    only real if the event is durable first. If the
    state write then fails, the next run re-derives
    the same change and appends a duplicate event
    rather than losing it (duplicates are visible; a
    lost alarm is not). If the event append or its
    sync itself fails, the state is NOT advanced and
    the error is returned, so the change is
    re-detected next run.
    A `Logger.warning` is emitted with the event.
  - **Unreadable prior state.** A state file that
    exists but cannot be read, decoded, or validated
    returns `{:error, {:witness_state_unreadable,
    detail}}`; nothing is written and no "no change"
    is fabricated. A state file that is MISSING
    while the events file behind it is non-empty is
    the same posture, not a fresh baseline: events
    exist only because a change was once recorded,
    so the state was lost after the fact, and
    silently re-baselining would re-arm exactly the
    condition the witness exists to catch. A witness
    that cannot read the chain returns the audit's
    own unavailability as an error, never a pass.
    (The unconfigured-path error is `observe/2`'s:
    `observe_current/1` derives the documented
    default path from the running log's directory
    when no path is configured.)
  - **Never raises.** Any internal failure is caught
    and returned as `{:error, {:witness_failed,
    detail}}` — the witness must not be able to break
    the verification it observes.
  """

  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.EraBoundary

  @state_version 1
  @known_statuses ["established", "fallback_chain_wide", "ambiguous"]

  @type observation ::
          %{
            status: :established,
            anchor_cycle_seq: pos_integer(),
            boundary_decision_seq: pos_integer(),
            boundary_item_seq: pos_integer(),
            batch_id: binary()
          }
          | %{status: :fallback_chain_wide}
          | %{status: :ambiguous, detail: map()}

  @type result ::
          %{
            outcome: :baseline | :no_change,
            observation: observation(),
            head_seq: non_neg_integer(),
            state_path: Path.t()
          }
          | %{
              outcome: :changed,
              observation: observation(),
              previous: observation(),
              event: map(),
              head_seq: non_neg_integer(),
              state_path: Path.t()
            }

  @typedoc """
  The witness outcome as `SpentVerification`'s report
  carries it: the observation (plus the previous
  observation and the recorded event on a change), or
  the witness's own error — visible, never gating.
  """
  @type report ::
          %{outcome: :baseline | :no_change, observation: observation()}
          | %{
              outcome: :changed,
              observation: observation(),
              previous: observation(),
              event: map()
            }
          | %{outcome: :error, error: term()}

  # ----------------------------------------------------------------
  # The observation (pure)
  # ----------------------------------------------------------------

  @doc """
  Derive the boundary observation from decoded audit
  `entries`: the established boundary's anchor and
  boundary seqs, the labelled fallback when no anchor
  exists, or the ambiguity with its precise reason.
  Pure; this is `EraBoundary.derive/1` in the
  witness's recording shape — the derivation itself
  is untouched.

  The ambiguity reason is carried in a canonical
  tagged encoding (`encode_term/1`, the
  SpendReconciled discrepancy encoding), NOT as
  truncated `inspect` text: the encoding is
  injective over the atom-keyed detail maps
  EraBoundary produces, and exact, so two
  derivations compare
  equal iff their reasons are the same term — no
  truncation collision can hide a change, and no
  formatting variance can fake one. Every
  `EraBoundary` detail shape is a flat map of a
  `:reason` atom plus anchor-relative integers, so
  the encoding is small and stable across runs.
  """
  @spec observation([map()]) :: observation()
  def observation(entries) when is_list(entries) do
    case EraBoundary.derive(entries) do
      {:ok, boundary} ->
        %{
          status: :established,
          anchor_cycle_seq: boundary.anchor_cycle_seq,
          boundary_decision_seq: boundary.boundary_decision_seq,
          boundary_item_seq: boundary.boundary_item_seq,
          batch_id: boundary.batch_id
        }

      :absent ->
        %{status: :fallback_chain_wide}

      {:ambiguous, detail} ->
        %{status: :ambiguous, detail: encode_term(detail)}
    end
  end

  # A deterministic JSON-safe encoding for the
  # ambiguity detail terms EraBoundary produces
  # (maps with atom keys, atoms, integers): atoms,
  # tuples, and maps are tagged so the encoding is
  # injective over those shapes, and a reader
  # compares encodings, never raw terms — the
  # SpendReconciled discrepancy encoding, adopted
  # verbatim in shape.
  defp encode_term(nil), do: nil
  defp encode_term(true), do: true
  defp encode_term(false), do: false
  defp encode_term(term) when is_atom(term), do: %{"a" => Atom.to_string(term)}

  defp encode_term(term) when is_tuple(term) do
    %{"t" => term |> Tuple.to_list() |> Enum.map(&encode_term/1)}
  end

  defp encode_term(term) when is_list(term), do: Enum.map(term, &encode_term/1)

  defp encode_term(term) when is_map(term) do
    pairs =
      term
      |> Enum.map(fn {key, value} -> [to_string(key), encode_term(value)] end)
      |> Enum.sort()

    %{"m" => pairs}
  end

  defp encode_term(term) when is_integer(term) or is_float(term) or is_binary(term),
    do: term

  # ----------------------------------------------------------------
  # The witness run
  # ----------------------------------------------------------------

  @doc """
  Observe the boundary over decoded `entries` against
  the recorded witness state. Options: `:state_path`
  (default: the configured
  `:goldrush_boundary_witness_state_path`), and
  `:events_path` (default: the state path's sibling
  `-events.jsonl`).

  Returns `{:ok, result}` — with `:event` and
  `:previous` added when the outcome is `:changed` —
  or an `{:error, reason}` where reason is one of:
  `:witness_state_path_unconfigured` (a bare atom:
  no path in the options and none configured),
  `{:witness_state_unreadable, detail}`,
  `{:witness_event_write_failed, reason}`,
  `{:witness_state_write_failed, reason}`, or
  `{:witness_failed, detail}` for anything else. On
  every error, no clean bill is recorded.
  """
  @spec observe([map()], keyword()) :: {:ok, result()} | {:error, term()}
  def observe(entries, opts \\ []) when is_list(entries) do
    state_path = state_path(opts)

    if is_binary(state_path) do
      do_observe(entries, state_path, events_path(opts, state_path))
    else
      {:error, :witness_state_path_unconfigured}
    end
  rescue
    error -> {:error, {:witness_failed, {error.__struct__, Exception.message(error)}}}
  catch
    kind, reason -> {:error, {:witness_failed, {kind, reason}}}
  end

  @doc """
  Observe the boundary over the running audit log's
  entries — the shell `SpentVerification` invokes on
  every verification run. `{:error, :audit_unavailable}`
  when no audit log is running (an unverifiable chain
  is never a witness pass).
  """
  @spec observe_current(keyword()) :: {:ok, result()} | {:error, term()}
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
    # a witness failure must never escape into the
    # verification it observes.
    error -> {:error, {:witness_failed, {error.__struct__, Exception.message(error)}}}
  catch
    :exit, _reason -> {:error, :audit_unavailable}
    kind, reason -> {:error, {:witness_failed, {kind, reason}}}
  end

  @doc """
  The recorded witness state at the resolved state
  path, read-only: `{:ok, state}`, `:no_prior` when
  no run has recorded yet, or `{:error,
  {:witness_state_unreadable, detail}}`. Writes
  nothing.
  """
  @spec recorded_state(keyword()) ::
          {:ok, map()}
          | :no_prior
          | {:error, :audit_unavailable}
          | {:error, :witness_state_path_unconfigured}
          | {:error, {:witness_state_unreadable, term()}}
  def recorded_state(opts \\ []) do
    # The same path resolution observe_current/1
    # uses, including the Log-dir code default when a
    # log is running — the inspector reads what the
    # observer writes.
    opts =
      if state_path(opts) || Process.whereis(Log) == nil do
        opts
      else
        default_state_path(opts)
      end

    case state_path(opts) do
      nil -> {:error, :witness_state_path_unconfigured}
      path -> read_state(path)
    end
  catch
    :exit, _reason -> {:error, :audit_unavailable}
  end

  # ----------------------------------------------------------------
  # The run, step by step
  # ----------------------------------------------------------------

  defp do_observe(entries, state_path, events_path) do
    current = observation(entries)
    head = head_seq(entries)

    case read_state(state_path) do
      {:error, _detail} = error ->
        error

      prior ->
        case prior do
          :no_prior ->
            with :ok <- check_events_without_state(events_path),
                 state <- new_state(current, head, nil),
                 :ok <- write_state(state_path, state) do
              {:ok,
               %{
                 outcome: :baseline,
                 observation: current,
                 head_seq: head,
                 state_path: state_path
               }}
            else
              {:error, {:witness_state_unreadable, _detail}} = error -> error
              {:error, reason} -> {:error, {:witness_state_write_failed, reason}}
            end

          {:ok, recorded} ->
            previous = decode_observation(recorded["observation"])

            cond do
              encode_observation(previous) == encode_observation(current) ->
                state = refresh_state(recorded, current, head)

                case write_state(state_path, state) do
                  :ok ->
                    {:ok,
                     %{
                       outcome: :no_change,
                       observation: current,
                       head_seq: head,
                       state_path: state_path
                     }}

                  {:error, reason} ->
                    {:error, {:witness_state_write_failed, reason}}
                end

              true ->
                event = %{
                  "kind" => "boundary_changed",
                  "previous" => encode_observation(previous),
                  "current" => encode_observation(current),
                  "head_seq" => head,
                  "observed_at" => now()
                }

                # The event lands FIRST: if the state
                # write then fails, the next run
                # re-derives this change and appends a
                # duplicate rather than losing the
                # alarm. If the append itself fails,
                # the state is not advanced and the
                # change is re-detected next run.
                with :ok <- append_event(events_path, event),
                     state <- refresh_state(recorded, current, head, event),
                     :ok <- write_state(state_path, state) do
                  Logger.warning(
                    "goldrush boundary witness: BOUNDARY CHANGED " <>
                      "#{summarize(previous)} -> #{summarize(current)} " <>
                      "(head seq #{head}; event recorded in #{events_path})"
                  )

                  {:ok,
                   %{
                     outcome: :changed,
                     observation: current,
                     previous: previous,
                     event: event,
                     head_seq: head,
                     state_path: state_path
                   }}
                else
                  {:error, {:event, reason}} ->
                    {:error, {:witness_event_write_failed, reason}}

                  {:error, reason} ->
                    {:error, {:witness_state_write_failed, reason}}
                end
            end
        end
    end
  end

  # A missing state file with a NON-EMPTY events
  # file behind it is not a first run: events exist
  # only because a change was once recorded, so the
  # state was lost after the fact — and baselining
  # silently here would re-arm exactly the silent
  # condition the witness exists to catch. An error,
  # surfaced in every verification report until a
  # human restores the state or clears both files.
  defp check_events_without_state(events_path) do
    case File.stat(events_path) do
      {:ok, %{size: size}} when size > 0 ->
        {:error, {:witness_state_unreadable, :state_missing_events_present}}

      _absent_or_empty ->
        :ok
    end
  end

  # ----------------------------------------------------------------
  # State: read, validate, write
  # ----------------------------------------------------------------

  defp read_state(path) do
    case File.read(path) do
      {:error, :enoent} ->
        :no_prior

      {:error, reason} ->
        {:error, {:witness_state_unreadable, {:read, reason}}}

      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, decoded} ->
            if valid_state?(decoded) do
              {:ok, decoded}
            else
              {:error, {:witness_state_unreadable, :invalid_shape}}
            end

          {:error, decode_error} ->
            {:error, {:witness_state_unreadable, {:json, Exception.message(decode_error)}}}
        end
    end
  end

  defp valid_state?(decoded) when is_map(decoded) do
    observation = decoded["observation"]

    decoded["version"] == @state_version and is_map(observation) and
      observation["status"] in @known_statuses and
      is_integer(decoded["head_seq"]) and valid_observation_fields?(observation)
  end

  defp valid_state?(_decoded), do: false

  defp valid_observation_fields?(%{"status" => "established"} = observation) do
    is_integer(observation["anchor_cycle_seq"]) and
      is_integer(observation["boundary_decision_seq"]) and
      is_integer(observation["boundary_item_seq"]) and
      is_binary(observation["batch_id"])
  end

  defp valid_observation_fields?(%{"status" => "ambiguous"} = observation) do
    is_map(observation["detail"])
  end

  defp valid_observation_fields?(%{"status" => "fallback_chain_wide"}), do: true
  defp valid_observation_fields?(_observation), do: false

  defp new_state(observation, head, last_event) do
    timestamp = now()

    %{
      "version" => @state_version,
      "observation" => encode_observation(observation),
      "head_seq" => head,
      "runs" => 1,
      "baseline" => true,
      "first_observed_at" => timestamp,
      "last_observed_at" => timestamp,
      "last_event" => last_event
    }
  end

  defp refresh_state(recorded, current, head, last_event \\ :keep) do
    %{
      "version" => @state_version,
      "observation" => encode_observation(current),
      "head_seq" => head,
      "runs" => (recorded["runs"] || 0) + 1,
      "baseline" => recorded["baseline"] == true and last_event == :keep,
      "first_observed_at" => recorded["first_observed_at"],
      "last_observed_at" => now(),
      "last_event" =>
        case last_event do
          :keep -> recorded["last_event"]
          event -> event
        end
    }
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
  # directory (which also covers the file's creation)
  # — BEFORE the state write that follows it: the
  # ordering guarantee (event first) is only real if
  # the event is durable first. A sync failure is an
  # event failure: the state is not advanced and the
  # change is re-detected next run.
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
  # the file is created empty and chmodded BEFORE the
  # event lands, so a chmod failure is an event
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

  defp encode_observation(%{status: :established} = observation) do
    %{
      "status" => "established",
      "anchor_cycle_seq" => observation.anchor_cycle_seq,
      "boundary_decision_seq" => observation.boundary_decision_seq,
      "boundary_item_seq" => observation.boundary_item_seq,
      "batch_id" => observation.batch_id
    }
  end

  defp encode_observation(%{status: :fallback_chain_wide}) do
    %{"status" => "fallback_chain_wide"}
  end

  defp encode_observation(%{status: :ambiguous, detail: detail}) do
    %{"status" => "ambiguous", "detail" => detail}
  end

  defp decode_observation(%{"status" => "established"} = observation) do
    %{
      status: :established,
      anchor_cycle_seq: observation["anchor_cycle_seq"],
      boundary_decision_seq: observation["boundary_decision_seq"],
      boundary_item_seq: observation["boundary_item_seq"],
      batch_id: observation["batch_id"]
    }
  end

  defp decode_observation(%{"status" => "fallback_chain_wide"}) do
    %{status: :fallback_chain_wide}
  end

  defp decode_observation(%{"status" => "ambiguous"} = observation) do
    %{status: :ambiguous, detail: observation["detail"]}
  end

  defp summarize(%{status: :established} = observation) do
    "established(anchor #{observation.anchor_cycle_seq}, item #{observation.boundary_item_seq})"
  end

  defp summarize(%{status: :fallback_chain_wide}), do: "fallback_chain_wide"
  defp summarize(%{status: :ambiguous}), do: "ambiguous"

  defp state_path(opts) do
    Keyword.get(opts, :state_path) ||
      Application.get_env(:cybernetic, :goldrush_boundary_witness_state_path)
  end

  defp events_path(opts, state_path) do
    Keyword.get(opts, :events_path) ||
      Path.rootname(state_path) <> "-events.jsonl"
  end

  # The code default, dev/test only (production names
  # the path by env, the widening discipline): beside
  # the caller's own state files, under the audit
  # dir's parent `goldrush/` directory.
  defp default_state_path(opts) do
    if state_path(opts) do
      opts
    else
      case Log.dir() do
        nil -> opts
        dir -> Keyword.put(opts, :state_path, Path.join([Path.dirname(dir), "goldrush", "boundary-witness.json"]))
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
