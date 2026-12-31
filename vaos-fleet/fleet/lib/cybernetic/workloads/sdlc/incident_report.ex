defmodule Cybernetic.Workloads.SDLC.IncidentReport do
  @moduledoc """
  UNI-lgj8 (B4, opened 2026-12-26): the incident
  auto-report — the report that discharges the demotion
  state machine's incident obligation (UNI-787h,
  `Cybernetic.Workloads.SDLC.Demotion`). The machine
  records only that an incident is owed and that one
  was recorded; this module builds the report itself,
  as a local incident record, following the standing
  pattern for local incident records: BootGate's
  audit-incident file (`Cybernetic.Audit.Log.
  write_incident_record/3`) — a standalone JSON record
  beside the audit directory, metadata only, fsynced
  with the parent directory entry synced, written
  best-effort so a failed write reports failure and
  never raises.

  **The obligation this answers.** Every demotion that
  arms the incident obligation (an escape from either
  standing; a flake from `:graduated`) is owed an
  incident. The machine's obligation is a boolean —
  one recorded incident discharges it, however many
  demotions armed it — and the report is therefore
  written against **every demotion since the last
  discharge** (Leg TG's recorded input for this leg):
  the report lists each one, and its `covers` list
  carries every demotion ref in that window. The
  discharge rule (Opus's suggestion, recorded in Leg
  TG's receipt and adopted here as this module's
  contract): an incident discharges the obligation
  only when every demotion since the last discharge
  is covered — `covers_all?/2` is that rule as a
  checkable predicate, and a report from `build/2`
  satisfies it against its own input history by
  construction, because `covers` is exactly the
  history's refs. A caller assembling a report by
  hand runs the predicate before feeding
  `{:incident_recorded, ref}` to the machine; the
  machine itself is unchanged and still discharges on
  the event alone — enforcing the predicate at that
  seam is a wiring-step decision, not this leg's.

  **What counts as a demotion here.** The input is the
  recorded demotion history: one record per demotion
  event, in chronological order, each carrying the
  event's `kind` (`:escape` | `:flake`), its `ref`,
  and the `standing_before` it demoted from. Whether a
  demotion armed the obligation is **derived**, never
  recorded on the input, from the machine's own
  transition table: an escape arms from either
  standing; a flake arms only from `:graduated`. A
  flake from `:quarantined` — a quarantine-internal
  flake — does not re-arm the obligation (the standing
  incident covers the quarantine), but it **surfaces**
  in the report, in its own field: a flaky gate stack
  measured the quarantine's evidence window, and a
  report that omitted it would understate the
  quarantine (GLM's observation, recorded in Leg TG's
  receipt). The complete source for the history is the
  audit chain: the wiring leg's `:s1_standing_event`
  entries carry each event's kind, ref, effects, and
  resulting standing, from which `standing_before` is
  the previous entry's standing. The machine's own
  state cannot enumerate the window — it holds only
  the demotion count and the last demotion — and this
  module does not pretend otherwise: slicing the
  record at the last discharge is the caller's
  contract, exactly as feeding the machine well-formed
  events is.

  **Namespaces.** The report's `ref` is an incident
  ref; demotion refs are escape/flake refs. The two
  namespaces are separate (Leg TG's recorded caller
  contract): a ref reused across them counts as new
  in the machine, and a report must not spend a
  demotion ref as its own — the caller mints the
  report ref from the incident namespace.

  **Validation, never trust.** Every demotion record
  is validated before any field is read
  (`validate_demotion!/1`, the shared boundary check
  in the `Regraduation.validate!/1` discipline): full
  shape, `kind` in the two named values, binary `ref`,
  `standing_before` in the two standings. A malformed
  record raises. An empty history raises
  `ArgumentError`: an auto-report fires on an owed
  obligation, and a report covering nothing would mint
  a single-use incident ref to discharge nothing.

  **Pure builder, one writer.** `build/2` and
  `covers_all?/2` hold no process, write nothing, and
  call nothing. `write_record/2` is the record
  generation the item names: it renders the report as
  the BootGate-pattern JSON file (`standing-incident-
  *.json` beside the directory it is given), stamps
  `generated_at` at write time (a write-time fact, as
  BootGate's `detected_at` is), fsyncs the file and
  syncs the parent directory entry, and returns the
  path — or `nil` on any failure, never raising, so a
  failed write can never mask the incident it reports.
  Nothing in the gate stack, the workload, or the
  daemon calls this module: it is **deliberately
  unwired**, in the posture Leg TG built Demotion and
  Regraduation in. Wiring it — a caller that slices the
  audit record, builds the report on `:incident_required`,
  writes it, and feeds `{:incident_recorded, ref}` back
  — is a reliance step for a later leg.
  """

  @kinds [:escape, :flake]
  @standings [:graduated, :quarantined]

  @type demotion :: %{
          required(:kind) => :escape | :flake,
          required(:ref) => String.t(),
          required(:standing_before) => :graduated | :quarantined
        }

  @type report :: %{
          type: :standing_incident_report,
          ref: String.t(),
          covers: [String.t()],
          demotions: [
            %{
              kind: :escape | :flake,
              ref: String.t(),
              standing_before: :graduated | :quarantined,
              armed_incident: boolean(),
              quarantine_internal: boolean()
            }
          ],
          demotion_count: non_neg_integer(),
          armed_count: non_neg_integer(),
          quarantine_internal_flakes: [String.t()]
        }

  @doc """
  Validate one demotion record's shape, returning it
  unchanged. Raises `MatchError` on a missing key or a
  non-map, `ArgumentError` on a wrong-typed or
  out-of-range value. Every public reader in this
  module validates before reading a single field.
  """
  @spec validate_demotion!(demotion()) :: demotion()
  def validate_demotion!(demotion) when is_map(demotion) do
    %{kind: kind, ref: ref, standing_before: standing_before} = demotion

    cond do
      kind not in @kinds ->
        raise ArgumentError,
              "demotion record: kind must be one of #{inspect(@kinds)}"

      not is_binary(ref) ->
        raise ArgumentError, "demotion record: ref must be a binary"

      standing_before not in @standings ->
        raise ArgumentError,
              "demotion record: standing_before must be one of #{inspect(@standings)}"

      true ->
        demotion
    end
  end

  def validate_demotion!(other) do
    raise ArgumentError, "demotion record must be a map, got: #{inspect(other)}"
  end

  @doc """
  Did this demotion arm the incident obligation?
  Derived from the demotion machine's transition
  table: an escape arms from either standing; a flake
  arms only from `:graduated` (from `:quarantined` the
  standing incident already covers the quarantine, so
  the flake resets the window but does not re-arm).
  Validates the record first.
  """
  @spec armed_incident?(demotion()) :: boolean()
  def armed_incident?(demotion) do
    demotion = validate_demotion!(demotion)

    case {demotion.kind, demotion.standing_before} do
      {:escape, _standing} -> true
      {:flake, :graduated} -> true
      {:flake, :quarantined} -> false
    end
  end

  @doc """
  Is this demotion a quarantine-internal flake — a
  flake recorded while the subject was already
  `:quarantined`? It arms nothing, but it surfaces in
  every report that covers its window. Validates the
  record first.
  """
  @spec quarantine_internal?(demotion()) :: boolean()
  def quarantine_internal?(demotion) do
    demotion = validate_demotion!(demotion)
    demotion.kind == :flake and demotion.standing_before == :quarantined
  end

  @doc """
  Build the incident report for the demotions recorded
  since the last discharge, under the incident ref
  `ref` (a fresh ref from the incident namespace —
  incident refs are single-use in the machine,
  forever).

  The report lists every demotion in the input, in
  order, each with its derived `armed_incident` and
  `quarantine_internal` flags; `covers` is the
  history's distinct refs in first-appearance order;
  `quarantine_internal_flakes` names the surfaced
  quarantine-internal flakes by ref.

  Raises `ArgumentError` on an empty history (see the
  moduledoc) or a non-binary ref, and on any malformed
  demotion record.
  """
  @spec build([demotion()], String.t()) :: report()
  def build(demotions, ref) when is_list(demotions) do
    unless is_binary(ref) do
      raise ArgumentError, "incident report: ref must be a binary"
    end

    if demotions == [] do
      raise ArgumentError,
            "incident report: no demotions since the last discharge — " <>
              "an incident report fires on an owed obligation, and a report " <>
              "covering nothing would spend a single-use incident ref to " <>
              "discharge nothing"
    end

    entries =
      Enum.map(demotions, fn demotion ->
        demotion = validate_demotion!(demotion)

        %{
          kind: demotion.kind,
          ref: demotion.ref,
          standing_before: demotion.standing_before,
          armed_incident: armed_incident?(demotion),
          quarantine_internal: quarantine_internal?(demotion)
        }
      end)

    %{
      type: :standing_incident_report,
      ref: ref,
      covers: entries |> Enum.map(& &1.ref) |> Enum.uniq(),
      demotions: entries,
      demotion_count: length(entries),
      armed_count: Enum.count(entries, & &1.armed_incident),
      quarantine_internal_flakes:
        entries |> Enum.filter(& &1.quarantine_internal) |> Enum.map(& &1.ref)
    }
  end

  def build(other, _ref) do
    raise ArgumentError,
          "incident report: demotion history must be a list, got: #{inspect(other)}"
  end

  @doc """
  The discharge rule as a predicate: does `covers`
  cover every demotion in the history — every
  demotion since the last discharge? True exactly
  when each demotion's ref appears in `covers`;
  extra refs in `covers` do not affect the answer
  (the recorded rule is coverage of the window, not
  equality with it). Validates every demotion record
  first.
  """
  @spec covers_all?([String.t()], [demotion()]) :: boolean()
  def covers_all?(covers, demotions) when is_list(covers) and is_list(demotions) do
    Enum.each(demotions, &validate_demotion!/1)
    covered = MapSet.new(covers)
    Enum.all?(demotions, fn demotion -> MapSet.member?(covered, demotion.ref) end)
  end

  @doc """
  Write the report as a local incident record,
  following BootGate's audit-incident pattern: a
  standalone JSON file (`standing-incident-*.json`)
  beside `dir`, metadata only (refs, kinds, standings,
  counts — never cycle evidence or diff content),
  fsynced with the parent directory entry synced.
  Best-effort: returns the record's path, or `nil` on
  any failure — a failed write never raises, writes to
  a temporary sibling renamed into place so a record
  under its final name is always complete, and never
  masks the incident it reports.
  """
  @spec write_record(Path.t(), report()) :: Path.t() | nil
  def write_record(dir, report) do
    suffix =
      "#{System.os_time(:second)}-" <>
        Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

    path = Path.join(Path.dirname(dir), "standing-incident-#{suffix}.json")

    record = %{
      "type" => "standing_incident_report",
      "ref" => report.ref,
      "covers" => report.covers,
      "demotions" =>
        Enum.map(report.demotions, fn demotion ->
          %{
            "kind" => to_string(demotion.kind),
            "ref" => demotion.ref,
            "standing_before" => to_string(demotion.standing_before),
            "armed_incident" => demotion.armed_incident,
            "quarantine_internal" => demotion.quarantine_internal
          }
        end),
      "demotion_count" => report.demotion_count,
      "armed_count" => report.armed_count,
      "quarantine_internal_flakes" => report.quarantine_internal_flakes,
      "generated_at" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    case write_file(path, Jason.encode!(record) <> "\n") do
      :ok ->
        sync_parent_dir(Path.dirname(path))
        path

      :error ->
        nil
    end
  rescue
    _error -> nil
  end

  # Write to a temporary sibling, fsync, close, rename
  # into place: a record under its final name is always
  # complete. On any failure, close the handle and
  # remove the temporary file.
  defp write_file(path, contents) do
    tmp_path =
      path <>
        ".tmp-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

    result =
      case File.open(tmp_path, [:write]) do
        {:ok, io} ->
          with :ok <- IO.binwrite(io, contents),
               :ok <- :file.sync(io),
               :ok <- File.close(io),
               :ok <- File.rename(tmp_path, path) do
            :ok
          else
            _error ->
              File.close(io)
              :error
          end

        {:error, _reason} ->
          :error
      end

    if result == :error, do: File.rm(tmp_path)
    result
  end

  # Erlang cannot open a directory; sync the parent entry
  # through python3 os.fsync, else `sync <dir>`. This is
  # the mechanism of Cybernetic.Audit.Log's incident
  # writer, mirrored here because that one is private to
  # the audit log; the pattern — fsync the file, then
  # sync the directory entry — is BootGate's.
  defp sync_parent_dir(dir) do
    cond do
      python3 = System.find_executable("python3") ->
        script =
          "import os,sys; fd=os.open(sys.argv[1], os.O_RDONLY); " <>
            "os.fsync(fd); os.close(fd)"

        case System.cmd(python3, ["-c", script, dir], stderr_to_stdout: true) do
          {_out, 0} -> :ok
          _failed -> sync_via_sync_cmd(dir)
        end

      true ->
        sync_via_sync_cmd(dir)
    end
  rescue
    _error -> :unavailable
  end

  defp sync_via_sync_cmd(dir) do
    case System.find_executable("sync") do
      nil ->
        :unavailable

      sync ->
        case System.cmd(sync, [dir], stderr_to_stdout: true) do
          {_out, 0} -> :ok
          _failed -> :unavailable
        end
    end
  rescue
    _error -> :unavailable
  end
end
