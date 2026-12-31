defmodule Cybernetic.Workloads.SDLC.PostMergeWatch do
  @moduledoc """
  UNI-zmbq (B4, opened 2026-12-26), **the watch half
  only**: detect red main from evidence, and record
  the verdict. The item's other half — the auto-revert
  act — needs merge/push authority (Option-B
  territory) that does not exist, and is **not built
  here**: this module performs no act and reverts
  nothing. What it produces is the verdict, and —
  through `write_record/2`, the record generation in
  the same BootGate audit-incident pattern as
  UNI-lgj8's report — the durable verdict record a
  future authorized act would consume. It is built
  pure in the posture of the demotion machine and its
  thresholds: recorded evidence in, a verdict out,
  every field of the verdict traceable to the
  evidence given. Nothing calls it yet (see
  "deliberately unwired" below).

  **The question the watch answers.** A merge landed
  on main (under B4, a fleet merge on a `vaos/*`
  branch), putting a known commit — the merge's
  **resulting commit** — at main's head. Is main green
  or red *because of it*? The evidence is the merge
  record, the caller's set of **required checks**, and
  the observations recorded after the merge, all
  sequences on one clock (the audit chain's sequence
  is the fleet's standing clock; any monotonic
  sequence the caller records both sides on serves).

  **Attribution is by subject, not by timing alone.**
  Every observation names the commit it judged (its
  `subject`). Only observations whose subject **is**
  the merge's resulting commit can decide this
  merge's verdict: a check that ran late on the
  parent commit, or a red belonging to a later merge
  whose window overlaps this one, is not this merge's
  evidence, however the sequences interleave. Such
  observations are not hidden — the verdict record
  carries them as `other_subject_observations` — but
  they never indict or clear a merge they did not
  judge.

  **The decision is check-aware.** Main is not "green"
  because one fast check passed: a merge is cleared
  only when **every required check** has reported
  green on its resulting commit after it, and it is
  indicted by the first required-check red on that
  commit that arrives before that completion. The
  verdict walk, over the merge's own post-merge
  observations in sequence order:

    * an observation at or before the merge's
      sequence is **pre-merge evidence** and is
      excluded — it cannot be ordered after the merge
      on this clock, so it says nothing about the
      merge;
    * the first **red from a required check** decides
      the verdict `:red` — even if that check, or
      another, reported green earlier in the window:
      main that went red before every required check
      cleared is red, and the record names the merge
      it indicts and the observation that indicted it;
    * the verdict is `:green` at the moment every
      required check has a green on the resulting
      commit and no required-check red preceded that
      moment — the deciding observation is the green
      that completed the set;
    * otherwise — some required check has not
      reported on the commit, and none has gone red —
      the verdict is `:pending`, and the record names
      the checks still awaited (`awaiting`). Absence
      of evidence is a verdict of its own, never a
      default green.

  Observations from checks outside the required set
  are recorded in the window and their reds are
  surfaced, but they never decide the verdict: the
  caller named the checks a merge must answer to.
  Reds recorded **after** the deciding observation do
  not change the verdict — the window closed when the
  verdict was decided — but they are **surfaced** in
  the record (`surfaced_reds`), never dropped: a main
  that went red after this merge cleared is some
  later subject's evidence, and a watch record that
  hid it would understate main's history. A later
  green after an indicting red is likewise in the
  record's window listing — main recovering does not
  un-red the indictment; the verdict stands for the
  act it informs. Observations sharing a sequence
  keep their input order, and the first of them in
  that order is the one the walk meets first. The
  verdict record carries the full relevant window
  (every post-merge observation of the resulting
  commit, in sequence order, plus the other-subject
  observations set apart), so a reader never has to
  trust the verdict against evidence the record
  withheld.

  **The record.** `write_record/2` renders a verdict
  as a local record following BootGate's
  audit-incident pattern (`Cybernetic.Audit.Log.
  write_incident_record/3`): a standalone JSON file
  (`post-merge-watch-*.json`) beside the directory it
  is given, metadata only, written to a temporary
  sibling and renamed into place — so a record under
  its final name is always complete — then fsynced
  with the parent directory entry synced. Best-effort:
  the path, or `nil` on any failure, never raising; a
  failed write removes its temporary file.

  **Validation, never trust.** The merge record,
  every observation, and the required-check set are
  validated before any field is read
  (`validate_merge!/1` / `validate_observation!/1`,
  the shared boundary discipline of
  `Regraduation.validate!/1`): binary refs, commit
  subjects, and check names, non-negative **integer**
  sequences, a status in the two named values, and a
  required set that is a non-empty list of binaries —
  an empty required set would clear every merge
  vacuously, so it raises. A malformed record raises:
  a watch that papered over misshapen evidence could
  clear a merge on a status it never actually read.

  **Deliberately unwired.** Nothing in the gate
  stack, the workload, or the daemon calls this
  module, and no producer yet feeds it merge records
  or main observations; both are recorded-evidence
  contracts for the caller, like the demotion
  machine's events. Wiring the watch — and any act on
  its verdict — is a later, separately authorized
  step; the revert act in particular stays gated on
  authority that does not exist (Leg TG's receipt
  records this on the item).
  """

  @statuses [:green, :red]

  @type merge_record :: %{
          required(:merge_ref) => String.t(),
          required(:branch) => String.t(),
          required(:merged_seq) => non_neg_integer(),
          required(:result_commit) => String.t()
        }

  @type observation :: %{
          required(:seq) => non_neg_integer(),
          required(:status) => :green | :red,
          required(:check) => String.t(),
          required(:subject) => String.t()
        }

  @type verdict :: %{
          verdict: :red | :green | :pending,
          merge_ref: String.t(),
          branch: String.t(),
          merged_seq: non_neg_integer(),
          result_commit: String.t(),
          required_checks: [String.t()],
          awaiting: [String.t()],
          deciding_observation: observation() | nil,
          observations: [observation()],
          other_subject_observations: [observation()],
          surfaced_reds: [observation()]
        }

  @doc """
  Validate one merge record's shape, returning it
  unchanged. Raises `MatchError` on a missing key or a
  non-map, `ArgumentError` on a wrong-typed or
  out-of-range value.
  """
  @spec validate_merge!(merge_record()) :: merge_record()
  def validate_merge!(merge) when is_map(merge) do
    %{
      merge_ref: merge_ref,
      branch: branch,
      merged_seq: merged_seq,
      result_commit: result_commit
    } = merge

    cond do
      not is_binary(merge_ref) ->
        raise ArgumentError, "merge record: merge_ref must be a binary"

      not is_binary(branch) ->
        raise ArgumentError, "merge record: branch must be a binary"

      not (is_integer(merged_seq) and merged_seq >= 0) ->
        raise ArgumentError, "merge record: merged_seq must be a non-negative integer"

      not is_binary(result_commit) ->
        raise ArgumentError, "merge record: result_commit must be a binary"

      true ->
        merge
    end
  end

  def validate_merge!(other) do
    raise ArgumentError, "merge record must be a map, got: #{inspect(other)}"
  end

  @doc """
  Validate one main observation's shape, returning it
  unchanged. Raises `MatchError` on a missing key or a
  non-map, `ArgumentError` on a wrong-typed or
  out-of-range value.
  """
  @spec validate_observation!(observation()) :: observation()
  def validate_observation!(observation) when is_map(observation) do
    %{seq: seq, status: status, check: check, subject: subject} = observation

    cond do
      not (is_integer(seq) and seq >= 0) ->
        raise ArgumentError, "observation: seq must be a non-negative integer"

      status not in @statuses ->
        raise ArgumentError,
              "observation: status must be one of #{inspect(@statuses)}"

      not is_binary(check) ->
        raise ArgumentError, "observation: check must be a binary"

      not is_binary(subject) ->
        raise ArgumentError, "observation: subject must be a binary"

      true ->
        observation
    end
  end

  def validate_observation!(other) do
    raise ArgumentError, "observation must be a map, got: #{inspect(other)}"
  end

  @doc """
  Evaluate one merge against the recorded observations
  of main and the caller's required checks. Returns
  the verdict record described in the moduledoc: the
  verdict, the merge it judges and its resulting
  commit, the required set, the checks still awaited
  (empty unless `:pending`), the deciding observation
  (nil while `:pending`), every post-merge observation
  of the resulting commit in sequence order, the
  post-merge observations of other commits set apart,
  and the reds that did not decide the verdict,
  surfaced.

  Every record is validated before any field is read.
  """
  @spec evaluate(merge_record(), [observation()], [String.t()]) :: verdict()
  def evaluate(merge, observations, required_checks)
      when is_list(observations) and is_list(required_checks) do
    merge = validate_merge!(merge)
    Enum.each(observations, &validate_observation!/1)
    required = validate_required!(required_checks)

    post_merge =
      observations
      |> Enum.filter(fn observation -> observation.seq > merge.merged_seq end)
      |> Enum.sort_by(fn observation -> observation.seq end)

    {relevant, other_subject} =
      Enum.split_with(post_merge, fn observation ->
        observation.subject == merge.result_commit
      end)

    {verdict, deciding_index} = walk(relevant, required)
    deciding = deciding_index && Enum.at(relevant, deciding_index)

    %{
      verdict: verdict,
      merge_ref: merge.merge_ref,
      branch: merge.branch,
      merged_seq: merge.merged_seq,
      result_commit: merge.result_commit,
      required_checks: required,
      awaiting: if(verdict == :pending, do: awaiting(relevant, required), else: []),
      deciding_observation: deciding,
      observations: relevant,
      other_subject_observations: other_subject,
      surfaced_reds:
        relevant
        |> Enum.with_index()
        |> Enum.filter(fn {observation, index} ->
          observation.status == :red and index != deciding_index
        end)
        |> Enum.map(fn {observation, _index} -> observation end)
    }
  end

  def evaluate(_merge, observations, required_checks)
      when not is_list(observations) or not is_list(required_checks) do
    raise ArgumentError,
          "post-merge watch: observations and required checks must be lists, " <>
            "got: #{inspect({observations, required_checks})}"
  end

  # The verdict walk (see the moduledoc): in sequence
  # order, the first required-check red decides :red;
  # the green that completes the required set decides
  # :green; anything else leaves the merge :pending.
  # Returns {verdict, deciding_index | nil}.
  defp walk(relevant, required) do
    required_set = MapSet.new(required)

    result =
      Enum.reduce_while(
        relevant |> Enum.with_index(),
        {MapSet.new(), nil},
        fn {observation, index}, {greened, _deciding} ->
          cond do
            observation.check in required_set and observation.status == :red ->
              {:halt, {:red, index}}

            observation.check in required_set and observation.status == :green ->
              greened = MapSet.put(greened, observation.check)

              if MapSet.equal?(greened, required_set) do
                {:halt, {:green, index}}
              else
                {:cont, {greened, nil}}
              end

            true ->
              {:cont, {greened, nil}}
          end
        end
      )

    case result do
      {:red, index} -> {:red, index}
      {:green, index} -> {:green, index}
      {_greened, nil} -> {:pending, nil}
    end
  end

  # Required checks with no post-merge observation of
  # the resulting commit at all, in the caller's order.
  # Non-empty exactly while the verdict is :pending (a
  # silent check is the only way to be neither cleared
  # nor indicted).
  defp awaiting(relevant, required) do
    reported = relevant |> Enum.map(& &1.check) |> MapSet.new()
    Enum.reject(required, fn check -> MapSet.member?(reported, check) end)
  end

  defp validate_required!(required_checks) do
    if required_checks == [] do
      raise ArgumentError,
            "post-merge watch: the required-check set must not be empty — " <>
              "an empty set would clear every merge vacuously"
    end

    Enum.each(required_checks, fn check ->
      unless is_binary(check) do
        raise ArgumentError,
              "post-merge watch: required checks must be binaries, got: #{inspect(check)}"
      end
    end)

    Enum.uniq(required_checks)
  end

  @doc """
  Write a verdict as a local record, following
  BootGate's audit-incident pattern: a standalone
  JSON file (`post-merge-watch-*.json`) beside `dir`,
  metadata only (refs, sequences, statuses, check
  names, commit subjects — never diff content),
  written to a temporary sibling and renamed into
  place so a record under its final name is always
  complete, fsynced with the parent directory entry
  synced. Best-effort: returns the record's path, or
  `nil` on any failure — a failed write never raises
  and removes its temporary file.
  """
  @spec write_record(Path.t(), verdict()) :: Path.t() | nil
  def write_record(dir, verdict) do
    suffix =
      "#{System.os_time(:second)}-" <>
        Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

    path = Path.join(Path.dirname(dir), "post-merge-watch-#{suffix}.json")

    record = %{
      "type" => "post_merge_watch_verdict",
      "verdict" => to_string(verdict.verdict),
      "merge_ref" => verdict.merge_ref,
      "branch" => verdict.branch,
      "merged_seq" => verdict.merged_seq,
      "result_commit" => verdict.result_commit,
      "required_checks" => verdict.required_checks,
      "awaiting" => verdict.awaiting,
      "deciding_observation" => encode_observation(verdict.deciding_observation),
      "observations" => Enum.map(verdict.observations, &encode_observation/1),
      "other_subject_observations" =>
        Enum.map(verdict.other_subject_observations, &encode_observation/1),
      "surfaced_reds" => Enum.map(verdict.surfaced_reds, &encode_observation/1),
      "recorded_at" => DateTime.utc_now() |> DateTime.to_iso8601()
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

  defp encode_observation(nil), do: nil

  defp encode_observation(observation) do
    %{
      "seq" => observation.seq,
      "status" => to_string(observation.status),
      "check" => observation.check,
      "subject" => observation.subject
    }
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
