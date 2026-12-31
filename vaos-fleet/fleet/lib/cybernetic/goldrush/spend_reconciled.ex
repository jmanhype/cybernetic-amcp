defmodule Cybernetic.Goldrush.SpendReconciled do
  @moduledoc """
  The on-chain reconciliation record for GoldRush
  spend (B3, Leg BX 2026-12-21): a
  `:goldrush_spend_reconciled` audit record written
  FROM `Cybernetic.Goldrush.Reconciliation`'s report,
  under the design the UNI-j0h2 closure seats adopted
  (Leg BW, both seats ADOPT-DESIGN). It converts
  j0h2's hand-run pre/post evidence pattern into a
  standing, cumulative one: every record pins the
  checkpoint-verified chain prefix it reconciled —
  by checked seq range and by a digest of the
  range's entry hashes — and carries each walk's
  final committed value, so a later reader can
  detect divergence anywhere in the checked range
  from the record alone, without trusting the
  writer's say-so. UNI-eubx inherits this ledger;
  the hourly score digest is its first reader (the
  reader below is the one it will call; wiring the
  digest itself is a later leg).

  ## The adopted conditions, as built

  - **(a) Writer.** `Reconciliation.report/2` stays
    pure. This module is the thin non-pure caller:
    it takes the verified entries from
    `Cybernetic.Audit.Log.verify_with_checkpoint_entries/1`
    — the verification pass's own entries, never a
    separate lossy re-read — runs the report over
    them, and appends the record through
    `record_sync`. The write condition is
    "checkpoint-verified chain", NEVER "clean
    status": a discrepant report records too, with
    its discrepancies named in the record. The
    record carries the checkpoint seq it verified
    against. A `record_sync` failure returns
    `{:error, {:record_failed, reason}, report}` —
    the report without the record, the failure
    surfaced in the return value as a first-class
    outcome (never swallowed, never silently
    retried); no second append is attempted against
    a log that just refused one. The cadence guard
    likewise refuses to trust a stored watermark
    the verified chain contradicts: a latest record
    whose `relevant_through_seq` sits beyond the
    verified head returns
    `{:error, {:invalid_prior_record, _}, report}`,
    never a silent `:unchanged` — and the reader
    independently recomputes the watermark over the
    checked range and diffs it, so a record with a
    false watermark cannot pass cross-check either.
  - **(b) Exclusion.** The record type is NOT in
    `Reconciliation.walked_types/0`: a chain
    carrying `:goldrush_spend_reconciled` records
    anywhere yields a report identical to the same
    chain without them (pinned by test). The
    records therefore never feed the reconciliation
    they describe, and never advance the writer's
    own relevance watermark.
  - **(c) Cadence.** Write on change: a record is
    appended only when a walked-type record has
    landed since the last reconciled record's
    `relevant_through_seq` (the high-water mark of
    walked-type seqs in the checked range) — or,
    since Decision 21, when a creation-spend record
    has landed since its
    `creation_relevant_through_seq` (the same mark
    over `:goldrush_work_creation`,
    `:goldrush_work_item`, and
    `:goldrush_caller_cycle`). A call over unchanged
    ranges returns `{:ok, :unchanged, _}` and
    appends nothing.
  - **Era section (Decision 21, 2026-12-24).** The
    record carries `creation_spend`:
    `Cybernetic.Goldrush.EraBoundary`'s split of the
    creation fold over the same verified entries —
    live-era, exercise-era, and total spent and item
    counts, plus the boundary's status and, when
    established, its anchor cycle seq, boundary
    decision/item seqs, and batch id. The section is
    deterministic in the entries alone, so the
    cross-check compares it strictly whenever a
    record carries it; pre-era records (no section,
    no creation watermark) skip both checks — absent
    provenance is not divergence.
  - **Value discipline.** The record carries
    per-walk final committed values AND a SHA-256
    digest of the checked range's entry hashes —
    the "shrinks the last-record limit" benefit the
    seats priced: the walk arithmetic alone cannot
    see a dropped or rewritten last record of an
    uncertified walk. The two halves split that
    work: the digest (over the entries' own stored
    hashes) catches a dropped or reordered record,
    and the per-walk committed values catch a
    record whose payload was rewritten in the read
    (recomputing hashes is the chain verifier's
    job, not the digest's).
  - **Partition + fingerprint (GLM).** The record
    partitions registry-invariant claims (`status`,
    the discrepancy set, killed periods, per-walk
    arithmetic, the mismatch total, the checked
    range and its digest) from registry-sensitive
    claims (the organic/exercise totals and split,
    per-walk classifications), and carries the
    `Reconciliation.registry_fingerprint/1` of the
    registry it was computed under — so a later
    cross-check under an extended registry compares
    the invariant claims strictly and reports the
    sensitive ones as registry-changed instead of
    false-flagging divergence. The checked seq
    range is the record's self-scoping field: the
    cross-check recomputes over exactly that range.

  ## The reader (the acceptance term)

  `cross_check/1` is the reader this build was
  accepted on: it finds the latest reconciled
  record on the (freshly checkpoint-verified)
  chain, recomputes the report over the record's
  OWN checked range, and compares. `{:ok, _}` —
  with `registry: :same` or `:changed` — when every
  invariant claim reproduces (and the sensitive
  claims too, under the same registry);
  `{:diverged, diffs}` naming each field that does
  not. `cross_check_entries/2` is the same reader
  over caller-supplied decoded entries (the digest
  path and the tests).

  The record's checkpoint fields (`checkpoint_seq`,
  `checkpoint_state`) are provenance — what the
  writer verified against — and are not compared
  for equality: a recomputation has no checkpoint
  of its own. One sanity bound IS checked: a
  `checkpoint_seq` beyond the record's own checked
  range is impossible provenance (the checkpoint
  attests a prefix) and is flagged as divergence.
  The comparison otherwise covers the checked
  range, its digest, the relevance watermark, and
  the report claims.

  ## Record shape (as decoded from the chain)

  Top level: `scope`, `status` (`"reconciled"` or
  `"discrepancy"`), `checkpoint_seq`,
  `checkpoint_state`, `checked_from_seq`,
  `checked_through_seq`, `relevant_through_seq`,
  `creation_relevant_through_seq` (Decision 21;
  absent on pre-era records), `entry_count`,
  `entry_hash_digest`, `registry_fingerprint`,
  `invariant` (the registry-invariant claims),
  `sensitive` (the registry-sensitive claims),
  `creation_spend` (the Decision 21 era section;
  absent on pre-era records). Discrepancy terms are
  carried in a deterministic JSON-safe encoding
  (tuples, atoms, and maps tagged), so a reader
  compares encodings, never raw terms.

  ## Limits

  The writer reconciles the whole verified prefix
  on every call; the cadence guard keeps that to
  one record per change, but the read itself is
  O(chain). The record proves the prefix AS
  VERIFIED at write time; a chain rewritten after
  the fact is caught by the digest at cross-check
  time (and by checkpoint verification itself),
  not prevented. A record whose append timed out
  (`:timeout_may_have_landed`) is reported
  `record_failed`, never retried by this call —
  the next `record_current/1` call observes the
  chain as it then stands, landed record included.
  The writer is not serialized: two concurrent
  `record_current/1` calls can both pass the
  cadence guard and append duplicate records for
  one change. That is harmless to correctness —
  each record is self-scoped and the reader checks
  the latest — but "once per change" is a
  single-caller property; callers wanting it
  strictly serialize the calls. Only the LATEST
  record is cross-checked: earlier records' claims
  are pinned only indirectly (later records'
  digests cover their entry hashes) and are never
  re-derived, so a record written by a defective
  writer version stays wrong-but-unflagged once a
  newer record exists.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.EraBoundary
  alias Cybernetic.Goldrush.Reconciliation

  @record_type :goldrush_spend_reconciled
  @record_type_string "goldrush_spend_reconciled"

  # The record types the creation-spend era section
  # (Decision 21) folds and watermarks. They are NOT
  # walked types — the reconciliation report above
  # them is unchanged — but a creation landing is a
  # change this record now answers for, so the
  # write-on-change cadence watches them on their own
  # watermark.
  @creation_types [
    "goldrush_work_creation",
    "goldrush_work_item",
    "goldrush_caller_cycle"
  ]

  # ----------------------------------------------------------------
  # Writer
  # ----------------------------------------------------------------

  @doc """
  Reconcile the checkpoint-verified chain and, when
  new GoldRush-relevant (walked-type) records have
  landed since the last reconciled record, append
  the `:goldrush_spend_reconciled` record.

  Returns:

  - `{:ok, :recorded, %{seq, record, report}}` — the
    record landed at `seq`; `record` is the payload
    as written (pre-encoding), `report` the report
    it was written from.
  - `{:ok, :unchanged, %{report, last_record_seq}}`
    — nothing new to record; nothing appended.
  - `{:error, :audit_unavailable}` — no audit log
    is running.
  - `{:error, {:chain_invalid, detail}}` —
    checkpoint verification failed; nothing is
    recorded over an unverified chain.
  - `{:error, {:record_failed, reason}, report}` —
    the report was computed over the verified chain
    but the append failed; the report is returned
    without the record, never retried by this call.
  - `{:error, {:invalid_prior_record, detail},
    report}` — the latest stored record's
    `relevant_through_seq` watermark sits beyond
    the verified head, contradicting the chain it
    claims to describe; the cadence guard refuses
    to gate on it (an error, never a silent
    `:unchanged`).
  """
  @spec record_current(keyword()) ::
          {:ok, :recorded, map()}
          | {:ok, :unchanged, map()}
          | {:error, :audit_unavailable}
          | {:error, {:chain_invalid, map()}}
          | {:error, {:record_failed, term()}, map()}
          | {:error, {:invalid_prior_record, map()}, map()}
  def record_current(opts \\ []) do
    case Log.dir() do
      nil ->
        {:error, :audit_unavailable}

      dir ->
        case Log.verify_with_checkpoint_entries(dir) do
          {:ok, info, entries} -> maybe_record(info, entries, opts)
          {:error, detail} -> {:error, {:chain_invalid, detail}}
        end
    end
  catch
    :exit, _ -> {:error, :audit_unavailable}
  end

  defp maybe_record(info, entries, opts) do
    report = Reconciliation.report(entries, opts)
    relevant_through = relevant_through_seq(entries)
    creation_through = creation_relevant_through_seq(entries)
    last = latest_from_entries(entries)
    last_relevant = if last, do: last.payload["relevant_through_seq"] || 0, else: 0
    last_creation = if last, do: last.payload["creation_relevant_through_seq"] || 0, else: 0

    cond do
      # A stored watermark beyond the verified head
      # contradicts the chain it claims to describe:
      # the cadence guard must not gate on it. An
      # error, never a silent :unchanged — a too-high
      # watermark left standing would end "write on
      # change" without a sound. Both watermarks are
      # guarded: the creation watermark (Decision 21)
      # makes the same claim about the chain as the
      # walked one.
      last != nil and (last_relevant > info.head_seq or last_creation > info.head_seq) ->
        {:error,
         {:invalid_prior_record,
          %{
            record_seq: last.seq,
            relevant_through_seq: last_relevant,
            creation_relevant_through_seq: last_creation,
            checked_through_seq: info.head_seq
          }}, report}

      relevant_through <= last_relevant and creation_through <= last_creation ->
        {:ok, :unchanged, %{report: report, last_record_seq: last && last.seq}}

      true ->
        payload = build_payload(report, info, entries, opts, relevant_through, creation_through)

        case safe_record_sync(payload) do
          {:ok, seq} -> {:ok, :recorded, %{seq: seq, record: payload, report: report}}
          {:error, reason} -> {:error, {:record_failed, reason}, report}
        end
    end
  end

  # The cadence watermark: the highest seq among
  # walked-type entries. The reconciled record type
  # is not walked, so records never advance it.
  defp relevant_through_seq(entries) do
    walked = Reconciliation.walked_types()

    entries
    |> Enum.filter(fn entry -> entry["type"] in walked and is_integer(entry["seq"]) end)
    |> Enum.map(& &1["seq"])
    |> Enum.max(fn -> 0 end)
  end

  # The creation-spend watermark (Decision 21): the
  # highest seq among the records the era section
  # folds or derives from. A pre-era record carries
  # no such field and reads as 0, so the first call
  # after this leg over a chain with any creation
  # history records once — the section's arrival is
  # itself a change worth pinning.
  defp creation_relevant_through_seq(entries) do
    entries
    |> Enum.filter(fn entry -> entry["type"] in @creation_types and is_integer(entry["seq"]) end)
    |> Enum.map(& &1["seq"])
    |> Enum.max(fn -> 0 end)
  end

  defp build_payload(report, info, entries, opts, relevant_through, creation_through) do
    sorted = Enum.sort_by(entries, & &1["seq"])

    %{
      scope: report.scope,
      status: report.status,
      checkpoint_seq: info.checkpoint_seq,
      checkpoint_state: info.checkpoint_state,
      checked_from_seq: first_seq(sorted),
      checked_through_seq: last_seq(sorted) || info.head_seq,
      relevant_through_seq: relevant_through,
      creation_relevant_through_seq: creation_through,
      entry_count: length(sorted),
      entry_hash_digest: entry_hash_digest(sorted),
      registry_fingerprint: Reconciliation.registry_fingerprint(opts),
      invariant: invariant_map(report),
      sensitive: sensitive_map(report),
      creation_spend: creation_spend_map(entries)
    }
  end

  # The era section (Decision 21): the creation fold
  # split by era, computed from the same verified
  # entries the rest of the record describes, in the
  # record's string-keyed encoding. Deterministic in
  # the entries alone — no registry, no options — so
  # the cross-check compares it strictly whenever it
  # is present. An ambiguous boundary is recorded AS
  # ambiguous, with the fallback (chain-wide) figures
  # the fold itself would use: the record describes
  # the accounting as it stands, and the standing
  # verification is the surface that refuses over it.
  defp creation_spend_map(entries) do
    split = EraBoundary.split(entries)

    base = %{
      "live_spent" => split.live_spent,
      "exercise_spent" => split.exercise_spent,
      "total_spent" => split.total_spent,
      "live_items" => split.live_items,
      "exercise_items" => split.exercise_items,
      "total_items" => split.total_items
    }

    case split.era do
      {:established, boundary} ->
        Map.merge(base, %{
          "boundary_status" => "established",
          "anchor_cycle_seq" => boundary.anchor_cycle_seq,
          "boundary_decision_seq" => boundary.boundary_decision_seq,
          "boundary_item_seq" => boundary.boundary_item_seq,
          "boundary_batch_id" => boundary.batch_id
        })

      :fallback_chain_wide ->
        Map.put(base, "boundary_status", "fallback_chain_wide")

      {:ambiguous, detail} ->
        Map.merge(base, %{
          "boundary_status" => "ambiguous",
          "boundary_detail" => inspect(detail, limit: 20, printable_limit: 256)
        })
    end
  end

  defp first_seq([]), do: nil
  defp first_seq([first | _rest]), do: first["seq"]

  # ----------------------------------------------------------------
  # Reader
  # ----------------------------------------------------------------

  @doc """
  SHA-256 (lowercase hex) over the entry hashes of
  `entries` in seq order — the digest a reconciled
  record pins its checked range with.
  """
  @spec entry_hash_digest([map()]) :: String.t()
  def entry_hash_digest(entries) do
    hashes =
      entries
      |> Enum.sort_by(& &1["seq"])
      |> Enum.map(& &1["hash"])

    :crypto.hash(:sha256, Enum.join(hashes, "\n")) |> Base.encode16(case: :lower)
  end

  @doc """
  The latest `:goldrush_spend_reconciled` record in
  decoded `entries`, as `%{seq: seq, payload:
  payload}`, or nil when the chain carries none.
  """
  @spec latest_from_entries([map()]) :: %{seq: integer(), payload: map()} | nil
  def latest_from_entries(entries) do
    entries
    |> Enum.filter(fn entry ->
      entry["type"] == @record_type_string and is_integer(entry["seq"])
    end)
    |> Enum.max_by(& &1["seq"], fn -> nil end)
    |> case do
      nil -> nil
      entry -> %{seq: entry["seq"], payload: entry["payload"]}
    end
  end

  @doc """
  Cross-check the latest reconciled record on the
  running chain against a fresh report over the
  record's own checked range. The chain is
  checkpoint-verified first; an unverified chain
  is never cross-checked over.

  Returns `{:ok, %{record_seq, checked_through_seq,
  registry: :same | :changed}}`,
  `{:diverged, %{record_seq, checked_through_seq,
  diffs}}` with one diff per field that does not
  reproduce (`%{field, recorded, recomputed}`),
  `{:error, :no_record}`, `{:error,
  :audit_unavailable}`, or `{:error,
  {:chain_invalid, detail}}`.
  """
  @spec cross_check(keyword()) ::
          {:ok, map()}
          | {:diverged, map()}
          | {:error, :no_record | :audit_unavailable}
          | {:error, {:chain_invalid, map()}}
  def cross_check(opts \\ []) do
    case Log.dir() do
      nil ->
        {:error, :audit_unavailable}

      dir ->
        case Log.verify_with_checkpoint_entries(dir) do
          {:ok, _info, entries} -> cross_check_entries(entries, opts)
          {:error, detail} -> {:error, {:chain_invalid, detail}}
        end
    end
  catch
    :exit, _ -> {:error, :audit_unavailable}
  end

  @doc """
  `cross_check/1` over caller-supplied decoded
  entries: find the latest reconciled record among
  them, recompute the report over its checked
  range from these same entries, and compare.
  Callers passing their own entries get claim-level
  checking — the digest is taken over the `hash`
  fields as supplied, not recomputed — so chain-
  level assurance comes from `cross_check/1`,
  which verifies the chain first.
  """
  @spec cross_check_entries([map()], keyword()) ::
          {:ok, map()} | {:diverged, map()} | {:error, :no_record}
  def cross_check_entries(entries, opts \\ []) do
    case latest_from_entries(entries) do
      nil ->
        {:error, :no_record}

      %{seq: record_seq, payload: payload} ->
        through = payload["checked_through_seq"]

        range_entries =
          entries
          |> Enum.filter(fn entry ->
            is_integer(entry["seq"]) and is_integer(through) and entry["seq"] <= through
          end)
          |> Enum.sort_by(& &1["seq"])

        report = Reconciliation.report(range_entries, opts)
        diffs = compare_record(payload, report, range_entries, opts)

        cond do
          diffs != [] ->
            {:diverged,
             %{record_seq: record_seq, checked_through_seq: through, diffs: diffs}}

          payload["registry_fingerprint"] != Reconciliation.registry_fingerprint(opts) ->
            {:ok,
             %{record_seq: record_seq, checked_through_seq: through, registry: :changed}}

          true ->
            {:ok, %{record_seq: record_seq, checked_through_seq: through, registry: :same}}
        end
    end
  end

  # The comparison: the checked range and its
  # digest, then the registry-invariant claims,
  # then — only under the same registry fingerprint
  # — the registry-sensitive claims. A changed
  # registry is reported by cross_check_entries/2
  # as :changed, never as divergence.
  defp compare_record(payload, report, range_entries, opts) do
    invariant = invariant_map(report)
    recorded_invariant = payload["invariant"] || %{}

    diffs =
      []
      |> check(:checked_from_seq, payload["checked_from_seq"], first_seq(range_entries))
      |> check(:checked_through_seq, payload["checked_through_seq"], last_seq(range_entries))
      |> check(:entry_count, payload["entry_count"], length(range_entries))
      |> check(
        :entry_hash_digest,
        payload["entry_hash_digest"],
        entry_hash_digest(range_entries)
      )
      |> check(
        :relevant_through_seq,
        payload["relevant_through_seq"],
        relevant_through_seq(range_entries)
      )
      |> check_creation_section(payload, range_entries)
      |> check_checkpoint_provenance(payload)
      |> check(:status, payload["status"], invariant["status"])
      |> check(
        :discrepancies,
        recorded_invariant["discrepancies"],
        invariant["discrepancies"]
      )
      |> check(
        :killed_periods,
        recorded_invariant["killed_periods"],
        invariant["killed_periods"]
      )
      |> check(
        :mismatch_total,
        recorded_invariant["mismatch_total"],
        invariant["mismatch_total"]
      )
      |> check(
        :decision_count,
        recorded_invariant["decision_count"],
        invariant["decision_count"]
      )
      |> check(:batch_count, recorded_invariant["batch_count"], invariant["batch_count"])
      |> check(:walks, recorded_invariant["walks"], invariant["walks"])

    if payload["registry_fingerprint"] == Reconciliation.registry_fingerprint(opts) do
      sensitive = sensitive_map(report)
      recorded_sensitive = payload["sensitive"] || %{}

      diffs
      |> check(:totals, recorded_sensitive["totals"], sensitive["totals"])
      |> check(
        :mismatch_split,
        recorded_sensitive["mismatch_signals"],
        sensitive["mismatch_signals"]
      )
      |> check(
        :classifications,
        recorded_sensitive["classifications"],
        sensitive["classifications"]
      )
    else
      diffs
    end
  end

  # The Decision 21 era section, checked when
  # present: a pre-era record carries neither the
  # section nor its watermark, and their absence is
  # skipped, not flagged — absent provenance is not
  # divergence (the checkpoint fields' posture). A
  # record that DOES carry them must reproduce both
  # exactly over its own checked range.
  defp check_creation_section(diffs, payload, range_entries) do
    diffs =
      case payload["creation_relevant_through_seq"] do
        nil ->
          diffs

        recorded ->
          check(
            diffs,
            :creation_relevant_through_seq,
            recorded,
            creation_relevant_through_seq(range_entries)
          )
      end

    case payload["creation_spend"] do
      nil -> diffs
      recorded -> check(diffs, :creation_spend, recorded, creation_spend_map(range_entries))
    end
  end

  # Provenance sanity, not an equality check: the
  # checkpoint attests a prefix of the chain, so a
  # checkpoint_seq beyond the record's own checked
  # range is impossible provenance and is flagged;
  # any other value is the writer's business and is
  # not compared.
  defp check_checkpoint_provenance(diffs, payload) do
    checkpoint_seq = payload["checkpoint_seq"]
    through = payload["checked_through_seq"]

    if is_integer(checkpoint_seq) and is_integer(through) and checkpoint_seq > through do
      diffs ++
        [
          %{
            field: :checkpoint_seq,
            recorded: checkpoint_seq,
            recomputed: {:beyond_checked_through, through}
          }
        ]
    else
      diffs
    end
  end

  defp last_seq([]), do: nil
  defp last_seq(entries), do: List.last(entries)["seq"]

  defp check(diffs, _field, recorded, recomputed) when recorded == recomputed, do: diffs

  defp check(diffs, field, recorded, recomputed) do
    diffs ++ [%{field: field, recorded: recorded, recomputed: recomputed}]
  end

  # ----------------------------------------------------------------
  # Record encoding: the registry partition
  # ----------------------------------------------------------------

  # Registry-invariant claims: everything the walk
  # arithmetic, the period ledger, and the chain
  # itself decide, independent of how exercise
  # artifacts are labelled.
  defp invariant_map(report) do
    %{
      "status" => Atom.to_string(report.status),
      "discrepancies" => Enum.map(report.discrepancies, &encode_discrepancy/1),
      "killed_periods" => Enum.map(report.killed_periods, &encode_period/1),
      "mismatch_total" => report.mismatch_signals.total,
      "decision_count" => report.chain.origination_decisions,
      "batch_count" => report.chain.batches,
      "walks" => Enum.map(report.batches, &walk_invariant/1)
    }
  end

  defp walk_invariant(run) do
    %{
      "key" => encode_key(run.key),
      "kind" => Atom.to_string(run.kind),
      "seq_first" => run.seq_first,
      "seq_last" => run.seq_last,
      "ceiling" => run.ceiling,
      "spent_before" => run.spent_before,
      "committed" => run.committed,
      "decisions" => run.decisions,
      "originated" => run.originated,
      "deferred" => run.deferred,
      "dedupe_skips" => run.dedupe_skips,
      "refused" => run.refused,
      "signals_suppressed" => run.signals_suppressed
    }
  end

  # Registry-sensitive claims: the organic/exercise
  # split, which a legitimate registry extension
  # (a newly disclosed exercise batch) may move
  # without anything being wrong.
  defp sensitive_map(report) do
    %{
      "totals" => %{
        "organic" => encode_totals(report.totals.organic),
        "exercise" => encode_totals(report.totals.exercise)
      },
      "mismatch_signals" => %{
        "organic" => report.mismatch_signals.organic,
        "exercise" => report.mismatch_signals.exercise
      },
      "classifications" =>
        Enum.map(report.batches, fn run ->
          %{
            "key" => encode_key(run.key),
            "classification" => Atom.to_string(run.classification)
          }
        end)
    }
  end

  defp encode_totals(totals) do
    %{
      "batches" => totals.batches,
      "committed" => totals.committed,
      "decisions" => totals.decisions,
      "originated" => totals.originated,
      "deferred" => totals.deferred,
      "dedupe_skips" => totals.dedupe_skips,
      "refused" => totals.refused,
      "signals_suppressed" => totals.signals_suppressed
    }
  end

  defp encode_key({:batch, batch_id}), do: "batch:" <> batch_id
  defp encode_key({:killed_run, seq}), do: "killed_run:" <> Integer.to_string(seq)
  defp encode_key({:run, seq}), do: "run:" <> Integer.to_string(seq)

  defp encode_period(period) do
    %{
      "kill_seq" => period.kill_seq,
      "kill_seqs" => period.kill_seqs,
      "resume_seq" => period.resume_seq,
      "source" => Atom.to_string(period.source)
    }
  end

  defp encode_discrepancy(%{run: key, discrepancy: discrepancy}) do
    %{"run" => encode_key(key), "discrepancy" => encode_term(discrepancy)}
  end

  # A deterministic JSON-safe encoding for the
  # discrepancy terms the walker produces (tuples,
  # atoms, maps with atom keys, lists, scalars):
  # atoms and tuples and maps are tagged so the
  # encoding is injective over those shapes, and a
  # reader compares encodings, never raw terms.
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

  # An audit-process crash mid-append must not kill
  # the caller; it is an unavailable audit, reported
  # as such (the Origination / KillControl posture).
  defp safe_record_sync(payload) do
    Log.record_sync(@record_type, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end
end
