defmodule Cybernetic.Goldrush.ScoringFeed do
  @moduledoc """
  The GoldRush scoring caller and its standing shadow
  invariant (B3 UNI-x49v deploy leg, Leg BR 2026-12-21):
  the Engine's live verdicts, fed into audited scoring
  and shadow origination — and every batch the feed
  runs is read back and certified from the audit chain
  alone, automatically, as part of the same cycle.

  ## The wiring Leg BO left to this leg

  Leg BO built the scoring layer
  (`Cybernetic.Goldrush.ScoringAudit`) and its
  independent read-back
  (`Cybernetic.Goldrush.ScoringReadback`) but no
  caller: the running system's Engine verdicts never
  reached the scorer. This module is that caller. It
  changes neither the Engine nor the walk: the Engine
  already records every verdict it renders as a
  `:rule_match` audit entry (`rule`, `mode`, `window`
  statistics, and the `would_be_signal` it would have
  emitted), and this feed drains those records from
  the chain — the same cursor discipline the Engine's
  own `denial_spike` refresh uses over
  `Cybernetic.Audit.Log.entries_since/1` — so the
  Engine needs no new code path and its behaviour is
  untouched.

  ## One cycle

  1. **Drain.** New chain entries since the feed's
     cursor; the `:rule_match` entries among them are
     this cycle's verdicts. A cycle with no verdicts
     writes nothing and only advances the cursor. The
     feed's first cycle in an incarnation establishes
     its cursor by rebuilding from the chain (the
     cursor rebuild, below): verdicts no completed
     batch covers are drained and scored in that first
     cycle, so a restart does not silently skip
     verdicts the Engine wrote while the daemon was
     down. Only when the chain carries no completed
     batch at all — the feed has never scored — does
     the first cycle establish the cursor at the head
     and process nothing: the invariant certifies
     batches from the feed's own lifetime forward, and
     pre-feed history is the historical record's, not
     the invariant's.
  2. **Candidates.** Verdicts group by rule: one
     candidate per rule per chunk of at most 16
     verdicts (the scorer's per-candidate contribution
     cap), id `goldrush:<rule>`, version a content
     hash over the chunk's chain seqs (the exact
     verdict set the candidate rests on), cost the
     chunk's verdict count (each verdict is one
     would-be work unit against the origination
     ceiling), and one contribution per verdict — the
     rule's own id, the verdict's intensity, and its
     bounded numeric window statistics. A verdict
     whose intensity is missing or off the Engine's
     0..1 scale cannot form a contribution and is
     skipped (counted in the cycle report, never
     silently dropped); a verdict whose rule name
     cannot key a candidate is skipped the same way.
  3. **Score.** `ScoringAudit.score_and_rank/2` under
     a fresh single-use batch id derived from the
     verdicts' seq range plus a unique suffix. If the
     scoring records cannot be made durable, the cycle
     stops there and the cursor does NOT advance: the
     same verdicts are retried next cycle under a
     fresh batch id (single-use discipline), and the
     partial batch's records stand in the chain as an
     incomplete batch nobody certifies.
  4. **Walk.** The ranked signals go through
     `Origination.originate/2` in shadow, batch id
     threaded, against the feed's ceiling (config
     `:goldrush_scoring_feed, :ceiling`, default 50)
     and the feed's carried `spent` — the ceiling is a
     standing budget, not a per-cycle allowance, so
     deferrals accumulate honestly until the feed
     restarts. The feed's SeenSet starts empty and is
     never folded with gate outcomes (shadow
     origination renders none), so cross-batch dedupe
     is by version identity exactly as the walk's own
     rules state: a changed verdict set is a new
     version and is offered again.
  5. **Certify (the standing invariant).** The batch
     is read back from the chain alone:
     `ScoringReadback.reconstruct/2` must rebuild the
     ranking from the scoring records, and the
     reconstruction must equal the walk's batch-scoped
     decisions (`verify_against_decisions/3`). A
     killed walk is certified against its run-level
     record instead: the fence's refusal IS the
     batch's decision account, provided it suppressed
     exactly the ranked signals and no per-signal
     decision exists beside it. Success writes a
     `:goldrush_batch_certified` record — the
     invariant's operation is itself audited — and
     any failure writes an `:algedonic_signal` record
     (pain, source `:goldrush_scoring_readback`, the
     batch id as the signal's identity) naming the
     failed check. A batch that cannot be certified is
     never silently passed: the signal is the cycle's
     output, and if even the signal cannot be recorded
     the cycle report says so.

  ## Shadow discipline

  Everything here is shadow. The feed creates no work,
  admits nothing, and emits no algedonic signal into
  the live signal path — the mismatch record is an
  audit record in the chain's own `:algedonic_signal`
  shape, not a `report_algedonic` call. Its only
  writes are audit records: scoring decisions,
  origination decisions, certifications, and mismatch
  signals. The live (non-shadow) flip remains a
  separate, owner-gated step that nothing here
  performs or prepares a back door to.

  ## The cursor rebuild (UNI-asy3 term T1)

  The cursor is in-memory, so a restart used to
  re-establish it at the chain head — and every
  verdict the Engine wrote while the daemon was down
  fell into the gap between the last batch and the
  head: never scored, visible only to the hourly
  out-of-band gap report. The rebuild closes the gap
  structurally (Jay's ruling, Decision 20, choosing
  the rebuild over cursor persistence):

  - A batch is **completed** when the chain carries
    its outcome: a `:goldrush_batch_certified` record,
    or the read-back's `:algedonic_signal` mismatch
    record naming it. Both are written in the same
    cycle that advanced the cursor past the batch's
    verdicts — and if that outcome record itself
    fails to land, the batch is by this definition
    NOT completed, whatever the dying incarnation's
    cursor did: the definition reads the chain, never
    an incarnation's memory. What a later rebuild
    then does with it depends on its position: if no
    later batch completed, the batch is the suffix
    and is re-scored like any interrupted batch; if
    a later batch DID complete, the prefix property
    covers its verdicts — they were scored (their
    decision records stand), only the outcome record
    is missing, and re-scoring them would
    double-count; the missing certification is the
    hourly gap report's to surface. So a completed
    batch's verdict range —
    parsed from its batch id, `feed-<min>-<max>-<n>`,
    this module's own single-use id shape — is
    covered, and batches complete in drain order, so
    coverage is a prefix property: everything at or
    below the highest completed batch's max verdict
    seq was drained and accounted (scored, certified,
    mismatched, or skipped as unusable — the
    no-candidates cycles between batches leave no
    records, and their verdicts sit below the next
    completed batch's range by construction).
  - On the first cycle of an incarnation, the feed
    reads the whole chain (the cursor contract's
    full read), derives the covered-through seq, and
    drains every `:rule_match` entry above it as the
    cycle's batch — verdicts from a batch that died
    mid-cycle (scoring records but no outcome record:
    an incomplete batch is always the suffix, since
    cycles are sequential) are re-scored under a
    fresh batch id, the feed's existing retry
    discipline; the partial batch's records stand as
    an incomplete batch nobody certifies, exactly as
    a scoring failure's do.
  - If the chain earns no cursor (it did not prove
    itself), nothing is rebuilt: the cycle establishes
    nothing and processes nothing, and the next read
    is full again, per the cursor contract.
  - The rebuild's report carries `cursor_rebuilt:
    true`, the covered-through seq it derived, and
    the rebuilt verdict count, merged over the batch
    report on a batch outcome — a scoring failure
    reports itself plainly as `:score_failed` and
    claims no rebuild. The rebuild is visible in the
    feed's own account, not silent.
  - The same derivation owns a full read under a
    LIVE cursor mid-incarnation (the tail stopped
    validating but the chain proved itself whole):
    the whole chain is re-derived, never treated as
    a tail of new verdicts. If that derivation finds
    no completed batch, the cycle re-establishes at
    the head and the report names the window —
    `:reestablished_unscored`, with the read's
    verdict count — because verdicts written since
    the incarnation's first establishment went
    unscored; if it finds completed batches covering
    every verdict, the establishment is an exact
    boundary and reports plainly as
    `:cursor_established` with `cursor_rebuilt` and
    `covered_through_seq` riding it, claiming
    nothing unscored.

  The hourly gap report continues as the detector:
  it counts verdicts no scored batch covers, which
  after a rebuild is a claim about new verdicts, not
  about the restart gap.

  ## Process shape

  The GenServer is a thin wrapper over the pure cycle
  core (`new_state/1` + `run_cycle/1`), so tests and
  operator evals can drive cycles deterministically
  without the timer. In the daemon it ticks on
  `:goldrush_scoring_feed, :tick_ms` (default
  60_000), each tick scheduled after its work, never
  queued behind itself. State is in-memory: a restart
  rebuilds the cursor from the chain (above) and
  resets the spent window — the spent reset is
  disclosed, and safe precisely because this path is
  shadow; the creation path folds its own spent from
  the chain and never reads this window.
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.ScoringAudit
  alias Cybernetic.Goldrush.ScoringReadback
  alias Cybernetic.Workloads.SDLC.SeenSet

  @default_tick_ms 60_000
  @default_ceiling 50
  @max_contributions 16
  @component_key_pattern ~r/^[a-z0-9_]{1,32}$/
  @max_component_integer 9_007_199_254_740_992

  @type state :: %{
          cursor: term(),
          seen: SeenSet.t(),
          spent: non_neg_integer(),
          ceiling: non_neg_integer(),
          tick_ms: non_neg_integer() | nil,
          batches: non_neg_integer(),
          certified: non_neg_integer(),
          mismatches: non_neg_integer(),
          last_report: map() | nil
        }

  # ----------------------------------------------------------------
  # State + pure cycle core
  # ----------------------------------------------------------------

  @doc """
  A fresh feed state. Options: `:cursor` (an
  `entries_since/1` cursor; default `:uninitialized`,
  established by the first cycle's chain rebuild —
  see the moduledoc), `:spent`, `:ceiling`,
  `:tick_ms` (`nil` disables the GenServer's timer).
  `:ceiling` and `:tick_ms` fall back to the
  `:goldrush_scoring_feed` application config, then
  to the module defaults.
  """
  @spec new_state(keyword()) :: state()
  def new_state(opts \\ []) do
    config = Application.get_env(:cybernetic, :goldrush_scoring_feed, [])

    %{
      cursor: Keyword.get(opts, :cursor, :uninitialized),
      seen: SeenSet.new(),
      spent: Keyword.get(opts, :spent, 0),
      ceiling: Keyword.get(opts, :ceiling, Keyword.get(config, :ceiling, @default_ceiling)),
      tick_ms: Keyword.get(opts, :tick_ms, Keyword.get(config, :tick_ms, @default_tick_ms)),
      batches: 0,
      certified: 0,
      mismatches: 0,
      last_report: nil
    }
  end

  @doc """
  Run one feed cycle over `state`, returning
  `{report, new_state}`. The report's `:status` is one
  of `:log_not_running`, `:cursor_established`,
  `:chain_unproven`, `:reestablished_unscored`,
  `:no_matches`, `:no_candidates`,
  `:score_failed`, `:batch_certified`,
  or `:batch_mismatch`; batch reports carry the batch
  id, the verdict/candidate/ranked counts, the walk
  outcome, and the certification result. Pure with
  respect to `state` — its only effects are the audit
  records the cycle itself makes.
  """
  @spec run_cycle(state()) :: {map(), state()}
  def run_cycle(%{cursor: :uninitialized} = state) do
    case Log.entries_since(nil) do
      :not_running ->
        {%{status: :log_not_running}, state}

      {_kind, entries, cursor} ->
        rebuild_or_establish(state, entries, cursor)
    end
  end

  def run_cycle(%{cursor: cursor} = state) do
    case Log.entries_since(cursor) do
      :not_running ->
        {%{status: :log_not_running}, state}

      {_kind, _entries, nil} ->
        # The chain stopped proving itself under a
        # running incarnation (a corrupted write, a
        # broken linkage): the read earns no cursor,
        # so nothing in it is scored — a full read
        # misread as all-new verdicts would re-score
        # covered history wholesale. The incarnation
        # resets to :uninitialized; the next proven
        # read goes through the rebuild, which takes
        # coverage from the chain itself.
        report = %{status: :chain_unproven}
        {report, %{state | cursor: :uninitialized, last_report: report}}

      {:full, entries, new_cursor} ->
        # A full read under a live cursor (the tail
        # did not validate but the chain proved
        # itself whole): the entries are the whole
        # chain, not a tail of new verdicts — the
        # rebuild derivation owns this shape, exactly
        # as on a first cycle.
        {report, state} = rebuild_or_establish(state, entries, new_cursor)

        if report.status == :cursor_established and
             Map.get(report, :no_completed_batches) do
          # The narrow window a review seat named: a
          # live incarnation with no completed batch
          # on the chain re-establishes at the head,
          # and verdicts written since its first
          # establishment go unscored (the hourly gap
          # report is their detector; the window
          # closes for good once any batch completes).
          # The skip is named in the feed's own
          # account, never a plain establishment. The
          # relabel fires ONLY on that derivation: an
          # establishment whose derivation found
          # completed batches covering every verdict
          # is an exact boundary, not a gap, and keeps
          # its plain :cursor_established account
          # (with cursor_rebuilt and covered_through_seq
          # riding it — the rebuild is visible there
          # too, and claims nothing unscored).
          report = %{
            status: :reestablished_unscored,
            verdicts_in_read: Enum.count(entries, &(&1["type"] == "rule_match"))
          }

          {report, %{state | last_report: report}}
        else
          {report, state}
        end

      {:tail, entries, new_cursor} ->
        matches = Enum.filter(entries, &(&1["type"] == "rule_match"))

        if matches == [] do
          report = %{status: :no_matches, entries_seen: length(entries)}
          {report, %{state | cursor: new_cursor, last_report: report}}
        else
          run_batch(state, matches, new_cursor)
        end
    end
  end

  # The first cycle of an incarnation (the cursor
  # rebuild, T1 — see the moduledoc): with a proven
  # cursor and at least one completed batch on the
  # chain, verdicts no completed batch covers are
  # this cycle's batch, drained from the full read
  # and scored now. Anything else — no completed
  # batch yet, nothing uncovered, or a chain that
  # earned no cursor — is the plain establishment:
  # a proven cursor is stored and nothing is
  # processed; an unproven (nil) cursor is never
  # stored, so the incarnation stays uninitialized
  # and retries the derivation next cycle.
  defp rebuild_or_establish(state, entries, cursor) do
    derivation = if cursor == nil, do: :establish, else: uncovered_matches(entries)

    case derivation do
      {:ok, covered_through, matches} when matches != [] ->
        # The state goes into run_batch UNMODIFIED —
        # still :uninitialized. run_batch's success
        # paths store the head cursor themselves; its
        # scoring-failure path leaves the state as
        # handed in, so a failed rebuild is retried by
        # the next cycle's rebuild, exactly as a failed
        # steady-state batch is retried from the old
        # cursor. (An earlier draft pre-set the head
        # cursor here; both review seats held it — on
        # the failure path it advanced past the very
        # verdicts the rebuild exists to rescue.)
        {report, state} = run_batch(state, matches, cursor)

        if report.status == :score_failed do
          {report, state}
        else
          report =
            Map.merge(report, %{
              cursor_rebuilt: true,
              covered_through_seq: covered_through,
              rebuilt_matches: length(matches)
            })

          {report, %{state | last_report: report}}
        end

      {:ok, covered_through, []} ->
        # Completed batches cover every verdict on
        # the chain: the establishment is an exact
        # boundary, and its report says so — the
        # rebuild is visible (cursor_rebuilt, the
        # covered boundary) and nothing is claimed
        # unscored.
        report = %{
          status: :cursor_established,
          cursor_rebuilt: true,
          covered_through_seq: covered_through
        }

        {report, %{state | cursor: cursor, last_report: report}}

      _establish ->
        # A nil cursor is never stored: the incarnation
        # stays :uninitialized and the next cycle runs
        # the derivation again. Storing nil would hand
        # the steady-state clause a full read, which it
        # would treat as all-new verdicts — re-scoring
        # covered history wholesale. The report names
        # the two cases distinctly: an unproven chain
        # establishes nothing and does not claim to.
        if cursor == nil do
          report = %{status: :chain_unproven}
          {report, %{state | cursor: :uninitialized, last_report: report}}
        else
          # The derivation found no completed batch
          # (the only remaining case under a proven
          # cursor): the marker rides the report so a
          # full read under a live cursor can name the
          # unscored window exactly — and only there.
          report = %{status: :cursor_established, no_completed_batches: true}
          {report, %{state | cursor: cursor, last_report: report}}
        end
    end
  end

  # {covered_through_seq, uncovered_matches} from the
  # chain's own account of what was scored: a batch
  # is completed when its certification record — or
  # the read-back's mismatch signal naming it — is on
  # the chain, and its verdict range is parsed from
  # its batch id (`feed-<min>-<max>-<unique>`, this
  # module's own id shape; an id that does not parse
  # names no range and covers nothing). Verdicts
  # above the highest completed max are uncovered.
  # :no_completed_batches when the chain carries no
  # completed batch at all.
  defp uncovered_matches(entries) do
    ranges =
      entries
      |> Enum.filter(&completed_batch_entry?/1)
      |> Enum.flat_map(fn entry ->
        case batch_range(get_in(entry, ["payload", "batch_id"])) do
          {:ok, range} -> [range]
          :error -> []
        end
      end)

    case ranges do
      [] ->
        :no_completed_batches

      _ranges ->
        derived = ranges |> Enum.map(fn {_min, max} -> max end) |> Enum.max()

        # The boundary is clamped to the chain's own
        # verdicts. A legitimate completed range never
        # names a seq above the highest verdict that
        # existed when it was written, so a range above
        # the current verdict max is foreign or
        # corrupted; unclamped, it would sit above
        # every future verdict's seq too and silence
        # all later rebuilds. Clamped, it covers the
        # verdicts that exist — and the next verdict
        # written lands above the clamp and is judged
        # uncovered, as it should be.
        verdict_max =
          entries
          |> Enum.filter(&(&1["type"] == "rule_match" and is_integer(&1["seq"])))
          |> Enum.map(& &1["seq"])
          |> Enum.max(fn -> 0 end)

        covered_through = min(derived, verdict_max)

        matches =
          Enum.filter(entries, fn entry ->
            entry["type"] == "rule_match" and is_integer(entry["seq"]) and
              entry["seq"] > covered_through
          end)

        {:ok, covered_through, matches}
    end
  end

  defp completed_batch_entry?(%{"type" => "goldrush_batch_certified"}), do: true

  defp completed_batch_entry?(%{"type" => "algedonic_signal", "payload" => payload}),
    do: is_map(payload) and payload["source"] == "goldrush_scoring_readback"

  defp completed_batch_entry?(_entry), do: false

  defp batch_range(batch_id) when is_binary(batch_id) do
    case Regex.run(~r/\Afeed-(\d+)-(\d+)-(\d+)\z/, batch_id) do
      [_, min, max, _unique] ->
        min = String.to_integer(min)
        max = String.to_integer(max)
        # An inverted range names no verdicts and
        # covers nothing.
        if min <= max, do: {:ok, {min, max}}, else: :error

      _other ->
        :error
    end
  end

  defp batch_range(_other), do: :error


  defp run_batch(state, matches, new_cursor) do
    {candidates, skipped} = candidates_from_matches(matches)

    if candidates == [] do
      # Every verdict was unusable as a contribution:
      # there is no batch to score, walk, or certify.
      # The verdicts are accounted in this report and
      # the cursor advances — retrying cannot change
      # them, and an empty batch is not a mismatch.
      report = %{
        status: :no_candidates,
        matches: length(matches),
        skipped_matches: skipped
      }

      {report, %{state | cursor: new_cursor, last_report: report}}
    else
      score_and_walk(state, candidates, matches, skipped, new_cursor)
    end
  end

  defp score_and_walk(state, candidates, matches, skipped, new_cursor) do
    batch_id = batch_id(matches)

    case ScoringAudit.score_and_rank(candidates, %{batch_id: batch_id}) do
      {:error, reason} ->
        # The cursor does NOT advance: the same
        # verdicts are retried next cycle under a fresh
        # batch id. The partial batch's records stand
        # as an incomplete batch nobody certifies.
        report = %{
          status: :score_failed,
          reason: reason,
          batch_id: batch_id,
          matches: length(matches),
          skipped_matches: skipped
        }

        {report, %{state | last_report: report}}

      {:ok, scored} ->
        walk_and_certify(state, scored, batch_id, new_cursor, length(matches), skipped)
    end
  end

  defp walk_and_certify(state, scored, batch_id, new_cursor, match_count, skipped) do
    context = %{
      ceiling: state.ceiling,
      spent: state.spent,
      seen: state.seen,
      batch_id: batch_id
    }

    {spent, walk} =
      case Origination.originate(scored.ranked, context) do
        {:ok, summary} -> {summary.committed, :originated}
        {:error, :goldrush_killed} -> {state.spent, :killed}
        {:error, reason} -> {state.spent, {:walk_error, reason}}
      end

    {verify, signal} = verify_and_signal(batch_id, Log.entries_between())

    {status, certified_record} =
      case verify do
        :ok ->
          record = %{
            batch_id: batch_id,
            candidates: length(scored.ranked) + length(scored.refused),
            ranked: length(scored.ranked),
            refused: length(scored.refused),
            walk: walk_label(walk),
            committed: spent - state.spent,
            verified: true
          }

          case safe_record_sync(:goldrush_batch_certified, record) do
            {:ok, _seq} -> {:batch_certified, :recorded}
            {:error, reason} -> {:batch_certified, {:failed, reason}}
          end

        {:error, _reason} ->
          {:batch_mismatch, :not_applicable}
      end

    report = %{
      status: status,
      batch_id: batch_id,
      matches: match_count,
      skipped_matches: skipped,
      candidates: length(scored.ranked) + length(scored.refused),
      ranked: length(scored.ranked),
      refused: length(scored.refused),
      walk: walk,
      verify: verify,
      mismatch_signal: signal,
      certified_record: certified_record,
      spent: spent
    }

    new_state = %{
      state
      | cursor: new_cursor,
        spent: spent,
        batches: state.batches + 1,
        certified: state.certified + if(status == :batch_certified, do: 1, else: 0),
        mismatches: state.mismatches + if(status == :batch_mismatch, do: 1, else: 0),
        last_report: report
    }

    {report, new_state}
  end

  defp walk_label(:originated), do: "originated"
  defp walk_label(:killed), do: "killed"
  defp walk_label({:walk_error, reason}), do: "walk_error:#{inspect(reason)}"

  # ----------------------------------------------------------------
  # The standing invariant: read-back certification
  # ----------------------------------------------------------------

  @doc """
  Certify batch `batch_id` from decoded chain
  `entries` alone (the standing invariant's check,
  also the exercise's handle): the scoring records
  must reconstruct the ranking, and the reconstruction
  must equal the batch's origination decisions — or,
  for a killed walk, the run-level kill record must
  account for exactly the ranked signals. Returns
  `:ok`, or `{:error, reason}` — and on any failure
  an `:algedonic_signal` record naming the batch and
  the failed check is appended to the audit chain
  first (when the chain can take it), so a failed
  certification is itself on the record.
  """
  @spec verify_batch(binary(), [map()]) :: :ok | {:error, term()}
  def verify_batch(batch_id, entries) when is_binary(batch_id) and is_list(entries) do
    {result, _signal} = verify_and_signal(batch_id, entries)
    result
  end

  defp verify_and_signal(batch_id, entries) do
    case certify(batch_id, entries) do
      :ok ->
        {:ok, :not_applicable}

      {:error, reason} = error ->
        {error, signal_mismatch(batch_id, reason)}
    end
  end

  defp certify(batch_id, entries) do
    payloads =
      entries
      |> Enum.filter(&(&1["type"] == "goldrush_origination_decision"))
      |> Enum.map(& &1["payload"])

    scoped = Enum.filter(payloads, &(&1["batch_id"] == batch_id))
    kill_records = Enum.filter(scoped, &(&1["decision"] == "killed"))
    signal_decisions = Enum.filter(scoped, &is_binary(&1["signal_id"]))

    with {:ok, ranking} <- ScoringReadback.reconstruct(entries, batch_id),
         :ok <- check_walk(ranking, payloads, batch_id, kill_records, signal_decisions) do
      :ok
    end
  end

  # An unkilled walk is certified by the read-back's
  # own bidirectional cross-check.
  defp check_walk(ranking, payloads, batch_id, [], _signal_decisions) do
    ScoringReadback.verify_against_decisions(ranking, payloads, batch_id)
  end

  # A killed walk wrote no per-signal decisions: its
  # run-level record is the batch's whole decision
  # account, and it certifies exactly when it is the
  # ONLY batch-scoped record and it suppressed exactly
  # the ranked signals.
  defp check_walk(ranking, _payloads, _batch_id, [kill], []) do
    if kill["signals_suppressed"] == length(ranking) do
      :ok
    else
      {:error,
       {:kill_record_mismatch,
        %{suppressed: kill["signals_suppressed"], ranked: length(ranking)}}}
    end
  end

  defp check_walk(_ranking, _payloads, _batch_id, kill_records, signal_decisions) do
    {:error,
     {:unexpected_batch_records,
      %{kill_records: length(kill_records), signal_decisions: length(signal_decisions)}}}
  end

  # The mismatch surfaces as an algedonic signal
  # RECORD on the same audit chain (the chain's own
  # :algedonic_signal shape, as ControlSupervisor
  # witnesses signals) — never as a live
  # report_algedonic emission: this path is shadow,
  # and the record is the surfacing.
  defp signal_mismatch(batch_id, reason) do
    payload = %{
      signal_type: :pain,
      intensity: 0.9,
      source: :goldrush_scoring_readback,
      signal_id: "scoring-mismatch-" <> batch_id,
      batch_id: batch_id,
      check: "goldrush_scoring_readback",
      reason: reason |> inspect() |> String.slice(0, 256)
    }

    case safe_record_sync(:algedonic_signal, payload) do
      {:ok, _seq} -> :recorded
      {:error, record_reason} -> {:failed, record_reason}
    end
  end

  # ----------------------------------------------------------------
  # Candidate construction
  # ----------------------------------------------------------------

  # Verdicts -> {candidates, skipped_count}. Grouped by
  # rule in first-appearance order, chunked at the
  # scorer's contribution cap.
  defp candidates_from_matches(matches) do
    {usable, skipped} =
      Enum.reduce(matches, {[], 0}, fn entry, {acc, skipped} ->
        case contribution(entry) do
          {:ok, rule, contrib} -> {[{rule, entry["seq"], contrib} | acc], skipped}
          :skip -> {acc, skipped + 1}
        end
      end)

    candidates =
      usable
      |> Enum.reverse()
      |> Enum.group_by(fn {rule, _seq, _contrib} -> rule end, fn {_rule, seq, contrib} ->
        {seq, contrib}
      end)
      |> Enum.flat_map(fn {rule, verdicts} ->
        verdicts
        |> Enum.chunk_every(@max_contributions)
        |> Enum.map(fn chunk ->
          seqs = Enum.map(chunk, fn {seq, _contrib} -> seq end)

          %{
            id: "goldrush:" <> rule,
            version: "m" <> seqs_hash(seqs),
            cost: length(chunk),
            contributions: Enum.map(chunk, fn {_seq, contrib} -> contrib end)
          }
        end)
      end)

    {candidates, skipped}
  end

  # One verdict -> its scoring contribution, or :skip
  # when the verdict cannot form one (no usable rule
  # name, or an intensity missing / off the Engine's
  # 0..1 scale). Window statistics are filtered to the
  # scorer's bounds; what survives is exactly what the
  # intensity was scaled from, as recorded.
  defp contribution(entry) do
    payload = entry["payload"] || %{}
    rule = payload["rule"]
    signal = payload["would_be_signal"] || %{}
    intensity = signal["intensity"]

    if is_binary(rule) and rule != "" and is_number(intensity) and intensity >= 0 and
         intensity <= 1 do
      {:ok, rule,
       %{rule: rule, intensity: intensity * 1.0, components: components(payload["window"])}}
    else
      :skip
    end
  end

  defp components(window) when is_map(window) do
    Map.new(window, fn {key, value} -> {to_string(key), value} end)
    |> Enum.filter(fn {key, value} ->
      Regex.match?(@component_key_pattern, key) and bounded_number?(value)
    end)
    |> Map.new()
  end

  defp components(_other), do: %{}

  defp bounded_number?(value) when is_float(value), do: true
  defp bounded_number?(value) when is_integer(value), do: abs(value) <= @max_component_integer
  defp bounded_number?(_other), do: false

  defp seqs_hash(seqs) do
    :crypto.hash(:sha256, Enum.map_join(seqs, ",", &Integer.to_string/1))
    |> Base.encode16(case: :lower)
  end

  # Single-use by construction: the verdict seq range
  # names the batch's content, and the unique suffix
  # separates a retry of the same verdicts (after a
  # scoring failure) from the failed attempt — the
  # read-back treats each id as one complete account.
  defp batch_id(matches) do
    seqs = Enum.map(matches, & &1["seq"])

    "feed-#{Enum.min(seqs)}-#{Enum.max(seqs)}-#{System.unique_integer([:positive])}"
  end

  # An audit-process exit mid-call is an unavailable
  # audit, reported as such (the Origination /
  # ScoringAudit posture).
  defp safe_record_sync(type, payload) do
    Log.record_sync(type, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end

  # ----------------------------------------------------------------
  # GenServer wrapper
  # ----------------------------------------------------------------

  @doc "Starts the feed. Options are `new_state/1`'s."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Runs one cycle now and returns its report."
  @spec cycle_now(non_neg_integer()) :: map()
  def cycle_now(timeout \\ 30_000) do
    GenServer.call(__MODULE__, :cycle_now, timeout)
  end

  @doc "The most recent cycle's report, or nil."
  @spec last_report() :: map() | nil
  def last_report do
    GenServer.call(__MODULE__, :last_report)
  end

  @doc "Feed counters: batches run, certified, mismatched, current spent."
  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @impl true
  def init(opts) do
    state = new_state(opts)
    if state.tick_ms, do: Process.send_after(self(), :cycle, state.tick_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:cycle_now, _from, state) do
    {report, state} = run_cycle(state)
    {:reply, report, state}
  end

  def handle_call(:last_report, _from, state) do
    {:reply, state.last_report, state}
  end

  def handle_call(:status, _from, state) do
    {:reply,
     %{
       batches: state.batches,
       certified: state.certified,
       mismatches: state.mismatches,
       spent: state.spent,
       ceiling: state.ceiling,
       cursor_established: state.cursor != :uninitialized
     }, state}
  end

  @impl true
  # The next tick is scheduled after this tick's work,
  # never before (the Engine's timer discipline): a
  # cycle that outlasts its interval must not find its
  # successor already queued.
  def handle_info(:cycle, state) do
    {_report, state} = run_cycle(state)
    if state.tick_ms, do: Process.send_after(self(), :cycle, state.tick_ms)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
