defmodule Cybernetic.Goldrush.Reconciliation do
  @moduledoc """
  GoldRush spend reconciliation against the ceiling,
  derived from the audit chain alone (B3 UNI-j0h2,
  Leg BU 2026-12-21): the exit term "kill/spend,
  reconciled" as a read-back, in the
  `Cybernetic.Goldrush.ScoringReadback` pattern — the
  reader shares no state with the walker; it re-derives
  every total from the decoded chain entries and proves
  the chain's arithmetic is the arithmetic the walks
  acted on.

  ## What is reconciled

  - **Per batch.** Every `:goldrush_origination_decision`
    record is grouped into the walk that produced it —
    by its `batch_id` when the walk was fed from a
    scored batch (UNI-x49v), otherwise by sequential
    runs of unbatched records (the BK/BL-era shape: a
    run-level `:killed` record is its own singleton
    run). For each per-signal run the read-back
    re-walks the recorded `committed_before` chain:
    the first record's `committed_before` is the
    batch's spent base, every later record's must
    equal the running total, a `:would_originate`
    record must fit the ceiling at its position and
    adds its cost, an `:over_ceiling_defer` record
    must genuinely not fit, dedupe skips and refusals
    consume nothing, the ceiling is constant, and the
    ranks are exactly 1..N in order. Where a
    `:goldrush_batch_certified` record exists for the
    batch, its `committed` and `ranked` are
    cross-checked against the re-walked totals.
  - **Killed periods.** `:widening_killed` /
    `:widening_resumed` records for the origination
    scope (or `:all`) delimit the periods the fence
    stood. A run-level `:killed` origination record is
    accounted inside its period (its
    `signals_suppressed` is the period's suppressed
    count); a killed record outside any period, and
    any per-signal decision inside one, are
    discrepancies — origination must not decide while
    fenced, and must not claim a kill that never stood.
  - **Mismatch signals.** `:algedonic_signal` records
    from the scoring read-back are counted, split
    organic vs exercise (below).

  ## Discrepancy, never false reconciliation

  A batch whose arithmetic does not re-walk cleanly —
  a `committed_before` that does not continue the
  chain, a rank gap, a ceiling that moves mid-batch, a
  deferral that would have fit — is reported in
  `unverified` with its discrepancies named, and its
  apparent totals are EXCLUDED from the reconciled
  totals. The report's `status` is `:reconciled` only
  when no discrepancy exists anywhere. A decision
  record dropped from the read breaks the
  `committed_before` chain of its batch and is caught
  the same way (the read-back detects the record that
  never landed, or was dropped from the read, rather
  than reconciling around it). `report_from_chain/1`
  additionally refuses to reconcile over a chain whose
  own hash/checkpoint verification fails.

  The limit of the walk arithmetic, stated plainly:
  it verifies every record AGAINST ITS SUCCESSOR
  (and, for batched walks, against the batch's
  certification). A walk's LAST record has no
  successor: dropping it, or rewriting its cost
  within the ceiling, is not detectable from the
  walk arithmetic of an unbatched or uncertified
  batch — the totals then reconcile over the
  records that are present. Last-record integrity
  rests on the chain's own hash/checkpoint
  verification (which `report_from_chain/1` runs
  before reconciling, and which catches tampering
  and dropped reads of the chain as stored) and, for
  feed-era batches, on the certification cross-check
  (`committed` and `ranked` cover the last record).
  A decision record that never landed at all leaves
  no trace for any read-back; that is what the
  walker's own record-before-return discipline
  (Origination's `record_sync` before the walk
  continues) exists to prevent, and reconciliation
  does not claim to audit it.

  ## Walked types (the allowlist)

  The walker reads exactly these entry types:
  `:goldrush_origination_decision`,
  `:goldrush_batch_certified`, `:widening_killed`,
  `:widening_resumed`, and `:algedonic_signal` (the
  last further filtered to the scoring read-back's
  signals). Every other type on the chain is
  invisible to the report — in particular
  `:goldrush_spend_reconciled`, the record
  `Cybernetic.Goldrush.SpendReconciled` writes FROM
  this report: a chain carrying that record anywhere
  yields a report identical to the same chain
  without it (pinned by test in the SpendReconciled
  suite). `chain.entries` in the report counts
  walked entries only.

  ## Exercise labelling (BT carry-forward N3)

  Disclosed exercise artifacts are labelled, never
  silently folded into organic totals. A run is
  `:exercise` when its batch id is a disclosed
  exercise batch, or any of its records sits at a
  disclosed exercise seq. The defaults name this
  chain's disclosed artifacts: Leg BK's Phase 1
  batch (seqs 14563–14567), Leg BL's kill-fence run
  (seqs 14646–14649), Leg BR's forced-mismatch
  exercise batch (`feed-14901-14904-9794`, seqs
  14905–14911, with its deliberate algedonic
  artifact at seq 14912), and Leg CA's Decision-17
  work-creation exercise (batches
  `ca-exercise-20261221-a`, `-k`, `-k2`, `-b`, `-c`,
  seqs 15267–15304 — five exercise work items
  created under the ceiling; its kill control at
  seqs 15282/15286, kill at 15284, resume at 15287).
  Callers may ADD batches,
  seqs, or prefixes via opts; the disclosed defaults
  always apply — an opts mistake must not be able to
  unlabel a disclosed artifact. Totals are reported
  per class, and the algedonic counts follow the
  same split, so seq 14912-class artifacts never
  inflate the organic mismatch count.

  The defaults carry batches and seqs ONLY — no
  signal-id prefixes, deliberately. A default prefix
  rule would apply to every era: a future organic
  signal whose id happened to start `bk-` or `bl-`
  would be silently moved out of the organic totals,
  which is exactly the mislabelling this registry
  exists to prevent. Every disclosed exercise run is
  already covered by its batch id or its seqs.
  Callers running their own synthetic batches may
  still pass `:exercise_signal_prefixes` for those
  runs (a run whose every signal carries one) —
  additions only, like the rest of the registry.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination

  # Disclosed exercise artifacts on the live chain
  # (see the moduledoc). Seqs are historical and
  # unique. No default prefixes — see the moduledoc.
  @exercise_batches [
    "feed-14901-14904-9794",
    "ca-exercise-20261221-a",
    "ca-exercise-20261221-k",
    "ca-exercise-20261221-k2",
    "ca-exercise-20261221-b",
    "ca-exercise-20261221-c"
  ]
  @exercise_seqs [14563, 14564, 14565, 14566, 14567, 14646, 14647, 14648, 14649,
                  14905, 14906, 14907, 14908, 14909, 14910, 14911, 14912,
                  15267, 15268, 15269, 15270, 15271, 15272, 15273, 15274, 15275,
                  15276, 15277, 15278, 15279, 15280, 15281, 15282, 15283, 15284,
                  15285, 15286, 15287, 15288, 15289, 15290, 15291, 15292, 15293,
                  15294, 15295, 15296, 15297, 15298, 15299, 15300, 15301, 15302,
                  15303, 15304]
  @exercise_signal_prefixes []

  # The walked-type allowlist (see the moduledoc):
  # the only entry types this report reads. Anything
  # else on the chain — including the
  # :goldrush_spend_reconciled records written from
  # this report — is invisible to it.
  @walked_types [
    "goldrush_origination_decision",
    "goldrush_batch_certified",
    "widening_killed",
    "widening_resumed",
    "algedonic_signal"
  ]

  @doc """
  The entry types `report/2` walks — the allowlist
  stated in the moduledoc — as stored type strings.
  """
  @spec walked_types() :: [String.t()]
  def walked_types, do: @walked_types

  @doc """
  Whether `batch_id` is a disclosed exercise batch
  under the default registry (the disclosed defaults;
  no caller additions). The labelling of record the
  T3 tripwire's organic rule reads: a batch named
  here is exercise whatever its seq.
  """
  @spec exercise_batch?(term()) :: boolean()
  def exercise_batch?(batch_id) do
    MapSet.member?(exercise_registry([]).batches, batch_id)
  end

  @doc """
  Whether `seq` is a disclosed exercise seq under
  the default registry (see `exercise_batch?/1`).
  """
  @spec exercise_seq?(term()) :: boolean()
  def exercise_seq?(seq) do
    MapSet.member?(exercise_registry([]).seqs, seq)
  end

  @doc """
  A fingerprint of the effective exercise registry
  for `opts` (the disclosed defaults plus the
  caller's additions): SHA-256 over the canonical
  sorted encoding of the registry's three sets.
  Readers compare fingerprints to know whether two
  reports' registry-sensitive fields (the
  organic/exercise split) were computed under the
  same registry, without the registry itself
  travelling with every report. Deterministic: the
  same effective registry always fingerprints the
  same.
  """
  @spec registry_fingerprint(keyword()) :: String.t()
  def registry_fingerprint(opts \\ []) do
    registry = exercise_registry(opts)

    canonical =
      [
        registry.batches |> MapSet.to_list() |> Enum.sort() |> Enum.join(","),
        registry.seqs
        |> MapSet.to_list()
        |> Enum.sort()
        |> Enum.map(&Integer.to_string/1)
        |> Enum.join(","),
        registry.prefixes |> Enum.sort() |> Enum.uniq() |> Enum.join(",")
      ]
      |> Enum.join("|")

    :crypto.hash(:sha256, canonical) |> Base.encode16(case: :lower)
  end

  @type run_report :: %{
          key: term(),
          kind: :decisions | :killed,
          classification: :organic | :exercise,
          batch_id: binary() | nil,
          seq_first: integer() | nil,
          seq_last: integer() | nil,
          ceiling: integer() | nil,
          spent_before: integer() | nil,
          committed: integer(),
          decisions: non_neg_integer(),
          originated: non_neg_integer(),
          deferred: non_neg_integer(),
          dedupe_skips: non_neg_integer(),
          refused: non_neg_integer(),
          signals_suppressed: non_neg_integer(),
          discrepancies: [term()],
          notes: [term()]
        }

  @doc """
  Reconcile decoded audit `entries` (the string-keyed
  maps `Cybernetic.Audit.Log.entries_between/0`
  returns). Pure: the same entries always produce the
  same report. Opts `:exercise_batches`,
  `:exercise_seqs` (integers and/or ranges), and
  `:exercise_signal_prefixes` ADD to the disclosed
  default registry. Returns the report map described
  in the moduledoc; `status` is `:reconciled` iff no
  discrepancy was found anywhere.
  """
  @spec report([map()], keyword()) :: map()
  def report(entries, opts \\ []) when is_list(entries) do
    registry = exercise_registry(opts)

    entries =
      entries
      |> Enum.filter(fn entry ->
        is_integer(entry["seq"]) and is_map(entry["payload"]) and
          entry["type"] in @walked_types
      end)
      |> Enum.sort_by(& &1["seq"])

    decisions =
      Enum.filter(entries, fn entry -> entry["type"] == "goldrush_origination_decision" end)

    certified = certified_by_batch(entries)
    periods = killed_periods(entries)

    runs =
      decisions
      |> group_runs()
      |> check_killed_periods(periods)
      |> Enum.map(&verify_run(&1, certified, registry))

    algedonic = algedonic_counts(entries, registry)

    discrepancies =
      Enum.flat_map(runs, fn run ->
        Enum.map(run.discrepancies, fn d -> %{run: run.key, discrepancy: d} end)
      end)

    {clean, unverified} = Enum.split_with(runs, fn run -> run.discrepancies == [] end)

    %{
      status: if(discrepancies == [], do: :reconciled, else: :discrepancy),
      scope: Origination.scope(),
      chain: %{
        entries: length(entries),
        origination_decisions: length(decisions),
        batches: length(runs)
      },
      batches: runs,
      unverified: unverified,
      killed_periods: periods,
      totals: %{
        organic: class_totals(clean, :organic),
        exercise: class_totals(clean, :exercise)
      },
      mismatch_signals: algedonic,
      discrepancies: discrepancies
    }
  end

  @doc """
  Reconcile the running audit chain: verify the chain
  against its checkpoint first (a chain that fails its
  own verification is never reconciled over), then
  `report/2` over its entries. Returns
  `{:ok, report}`, `{:error, :audit_unavailable}` when
  no log is running, or `{:error, {:chain_invalid,
  detail}}` when checkpoint verification fails.
  """
  @spec report_from_chain(keyword()) :: {:ok, map()} | {:error, term()}
  def report_from_chain(opts \\ []) do
    case Log.dir() do
      nil ->
        {:error, :audit_unavailable}

      dir ->
        case Log.verify_with_checkpoint(dir) do
          {:ok, _info} -> {:ok, report(Log.entries_between(), opts)}
          {:error, detail} -> {:error, {:chain_invalid, detail}}
        end
    end
  catch
    :exit, _ -> {:error, :audit_unavailable}
  end

  # ----------------------------------------------------------------
  # Exercise registry
  # ----------------------------------------------------------------

  defp exercise_registry(opts) do
    seqs =
      opts
      |> Keyword.get(:exercise_seqs, [])
      |> Enum.flat_map(fn
        %Range{} = range -> Enum.to_list(range)
        seq when is_integer(seq) -> [seq]
      end)

    %{
      batches: MapSet.new(@exercise_batches ++ Keyword.get(opts, :exercise_batches, [])),
      seqs: MapSet.new(@exercise_seqs ++ seqs),
      prefixes:
        @exercise_signal_prefixes ++ Keyword.get(opts, :exercise_signal_prefixes, [])
    }
  end

  defp exercise_run?(run, registry) do
    cond do
      run.batch_id != nil and MapSet.member?(registry.batches, run.batch_id) ->
        true

      Enum.any?(run.records, fn entry -> MapSet.member?(registry.seqs, entry["seq"]) end) ->
        true

      run.signal_ids != [] and
          Enum.all?(run.signal_ids, fn id ->
            Enum.any?(registry.prefixes, fn prefix -> String.starts_with?(id, prefix) end)
          end) ->
        true

      true ->
        false
    end
  end

  # ----------------------------------------------------------------
  # Killed periods
  # ----------------------------------------------------------------

  # Periods from the ledger's own records for this
  # scope (a kill(:all) fences origination too). One
  # open period at a time: kills are operator actions,
  # sequential on the chain; a second kill while one
  # stands extends the same period's kill list. A
  # resume closes the open period ONLY when it lifts
  # what fences origination: resume("all") closes any
  # period; resume(scope) closes a period the scope's
  # own kill opened — but a period opened by
  # kill(:all) stays open across a scope resume,
  # because origination is still fenced by the
  # standing kill-all.
  defp killed_periods(entries) do
    scope = Origination.scope()

    {periods, open} =
      Enum.reduce(entries, {[], nil}, fn entry, {periods, open} ->
        payload = entry["payload"]

        cond do
          entry["type"] == "widening_killed" and payload["scope"] in [scope, "all"] ->
            case open do
              nil ->
                {periods,
                 %{
                   kill_seq: entry["seq"],
                   kill_seqs: [entry["seq"]],
                   resume_seq: nil,
                   source: if(payload["scope"] == "all", do: :kill_all, else: :scope)
                 }}

              open ->
                source =
                  if payload["scope"] == "all", do: :kill_all, else: open.source

                {periods,
                 %{open | kill_seqs: open.kill_seqs ++ [entry["seq"]], source: source}}
            end

          entry["type"] == "widening_resumed" and payload["scope"] in [scope, "all"] ->
            cond do
              open == nil ->
                {periods, open}

              payload["scope"] == "all" or open.source == :scope ->
                {periods ++ [%{open | resume_seq: entry["seq"]}], nil}

              # A scope resume under a standing
              # kill(:all): origination remains fenced;
              # the period stays open.
              true ->
                {periods, open}
            end

          true ->
            {periods, open}
        end
      end)

    case open do
      nil -> periods
      open -> periods ++ [open]
    end
  end

  defp in_period?(seq, period) do
    seq >= period.kill_seq and (period.resume_seq == nil or seq <= period.resume_seq)
  end

  # ----------------------------------------------------------------
  # Run grouping
  # ----------------------------------------------------------------

  # Group the decision records into walks. Batched
  # records group by batch id wherever they sit;
  # unbatched records group into sequential runs — a
  # run-level killed record is always a singleton run,
  # and a per-signal record that does not continue the
  # open run (rank and committed chain) closes it and
  # starts a new one, where the verification pass will
  # judge both runs on their own arithmetic.
  defp group_runs(decisions) do
    {sequential, batched, open} =
      Enum.reduce(decisions, {[], %{}, nil}, fn entry, {sequential, batched, open} ->
        payload = entry["payload"]
        batch_id = payload["batch_id"]

        cond do
          is_binary(batch_id) ->
            run =
              case Map.fetch(batched, batch_id) do
                :error -> new_run(entry)
                {:ok, existing} -> add_record(existing, entry)
              end

            {sequential, Map.put(batched, batch_id, run), open}

          payload["decision"] == "killed" ->
            {close_run(sequential, open) ++ [singleton_killed(entry)], batched, nil}

          true ->
            case open do
              nil ->
                {sequential, batched, new_run(entry)}

              open ->
                if continues?(open, payload) do
                  {sequential, batched, add_record(open, entry)}
                else
                  {close_run(sequential, open), batched, new_run(entry)}
                end
            end
        end
      end)

    (close_run(sequential, open) ++ Map.values(batched))
    |> Enum.sort_by(fn run -> run.seq_first || 0 end)
  end

  defp singleton_killed(entry), do: new_run(entry)

  defp new_run(entry) do
    payload = entry["payload"]

    %{
      key: nil,
      # A run whose only record is a run-level killed
      # record is a killed run (the batched shape too:
      # a killed walk fed from a scored batch writes
      # exactly that one record under the batch id). A
      # killed record among per-signal records is not
      # special-cased — verification flags it as an
      # unknown decision in a decisions run, which is
      # the honest reading of a shape the walker never
      # produces.
      kind: :decisions,
      batch_id: if(is_binary(payload["batch_id"]), do: payload["batch_id"], else: nil),
      records: [entry],
      seq_first: entry["seq"],
      seq_last: entry["seq"],
      signal_ids:
        if(is_binary(payload["signal_id"]), do: [payload["signal_id"]], else: []),
      discrepancies: []
    }
  end

  defp add_record(run, entry) do
    payload = entry["payload"]

    %{
      run
      | records: run.records ++ [entry],
        seq_last: entry["seq"],
        signal_ids:
          run.signal_ids ++
            if(is_binary(payload["signal_id"]), do: [payload["signal_id"]], else: [])
    }
  end

  defp close_run(runs, nil), do: runs
  defp close_run(runs, open), do: runs ++ [open]

  # A malformed record (rank or committed_before not
  # an integer) never continues a run: it starts its
  # own, where verification names the rank break —
  # the reader reports the record, it does not raise
  # on it.
  defp continues?(open, payload) do
    last = List.last(open.records)["payload"]

    is_integer(payload["rank"]) and is_integer(last["rank"]) and
      is_integer(payload["committed_before"]) and
      payload["rank"] == last["rank"] + 1 and
      payload["committed_before"] == running_total(open)
  end

  defp running_total(run) do
    first = hd(run.records)["payload"]
    base = first["committed_before"] || 0

    Enum.reduce(run.records, base, fn entry, acc ->
      payload = entry["payload"]

      if payload["decision"] == "would_originate" and is_integer(payload["cost"]) do
        acc + payload["cost"]
      else
        acc
      end
    end)
  end

  # ----------------------------------------------------------------
  # Per-run verification
  # ----------------------------------------------------------------

  # A run is a killed run iff its only record is a
  # run-level killed record — decidable from the
  # grouped records alone, at any pipeline stage.
  defp killed_run?(run) do
    case run.records do
      [single] -> single["payload"]["decision"] == "killed"
      _many -> false
    end
  end

  defp run_kind(run), do: if(killed_run?(run), do: :killed, else: :decisions)

  defp verify_run(run, certified, registry) do
    run = %{run | kind: run_kind(run)}

    run =
      if run.kind == :killed do
        verify_killed_run(run, certified)
      else
        verify_decision_run(run, certified)
      end

    key =
      cond do
        run.batch_id != nil -> {:batch, run.batch_id}
        run.kind == :killed -> {:killed_run, run.seq_first}
        true -> {:run, run.seq_first}
      end

    %{
      key: key,
      kind: run.kind,
      classification: if(exercise_run?(run, registry), do: :exercise, else: :organic),
      batch_id: run.batch_id,
      seq_first: run.seq_first,
      seq_last: run.seq_last,
      ceiling: run.ceiling,
      spent_before: run.spent_before,
      committed: run.committed,
      decisions: run.decisions,
      originated: run.originated,
      deferred: run.deferred,
      dedupe_skips: run.dedupe_skips,
      refused: run.refused,
      signals_suppressed: run.signals_suppressed,
      discrepancies: run.discrepancies,
      notes: run.notes
    }
  end

  defp verify_killed_run(run, certified) do
    payload = hd(run.records)["payload"]
    suppressed = payload["signals_suppressed"]

    discrepancies =
      run.discrepancies ++
        if is_integer(suppressed) and suppressed >= 0 do
          []
        else
          [{:malformed_killed_record, hd(run.records)["seq"]}]
        end

    # A killed walk fed from a scored batch is certified
    # too (walk: "killed", committed: 0); a certification
    # claiming anything else for this batch contradicts
    # the killed record.
    discrepancies =
      case run.batch_id && Map.fetch(certified, run.batch_id) do
        {:ok, %{cert: cert, conflict: conflict}} ->
          discrepancies
          |> add_if(conflict, {:duplicate_certification, run.batch_id})
          |> add_if(cert["walk"] != "killed", {:certification_mismatch, :walk})
          |> add_if(cert["committed"] != 0, {:certification_mismatch, :committed})

        _other ->
          discrepancies
      end

    Map.merge(run, %{
      ceiling: payload["ceiling"],
      spent_before: payload["committed_before"],
      committed: 0,
      decisions: 0,
      originated: 0,
      deferred: 0,
      dedupe_skips: 0,
      refused: 0,
      signals_suppressed: if(is_integer(suppressed), do: suppressed, else: 0),
      discrepancies: discrepancies,
      notes: []
    })
  end

  defp verify_decision_run(run, certified) do
    records = run.records
    payloads = Enum.map(records, & &1["payload"])
    first = hd(payloads)
    spent_before = first["committed_before"]

    ceilings = payloads |> Enum.map(& &1["ceiling"]) |> Enum.uniq()

    {running, counts, discrepancies} =
      Enum.with_index(payloads, 1)
      |> Enum.reduce({spent_before, %{originated: 0, deferred: 0, dedupe: 0, refused: 0}, []},
        fn {payload, index}, {running, counts, discrepancies} ->
          # Rank and committed-chain checks are
          # independent: an omitted record breaks both,
          # and both are named.
          discrepancies =
            if payload["rank"] != index do
              discrepancies ++
                [
                  {:rank_sequence,
                   %{
                     seq: payload_seq(records, index),
                     expected: index,
                     recorded: payload["rank"]
                   }}
                ]
            else
              discrepancies
            end

          discrepancies =
            if payload["committed_before"] != running do
              discrepancies ++
                [
                  {:committed_gap,
                   %{
                     seq: payload_seq(records, index),
                     expected_committed_before: running,
                     recorded_committed_before: payload["committed_before"]
                   }}
                ]
            else
              discrepancies
            end

          {running, counts, discrepancies} =
            case payload["decision"] do
              "would_originate" ->
                discrepancies =
                  if is_integer(payload["cost"]) and is_integer(running) and
                       is_integer(first["ceiling"]) and
                       running + payload["cost"] > first["ceiling"] do
                    discrepancies ++ [{:ceiling_breach, payload_seq(records, index)}]
                  else
                    discrepancies
                  end

                {if(is_integer(running) and is_integer(payload["cost"]),
                   do: running + payload["cost"],
                   else: running), %{counts | originated: counts.originated + 1}, discrepancies}

              "over_ceiling_defer" ->
                discrepancies =
                  if is_integer(payload["cost"]) and is_integer(running) and
                       is_integer(first["ceiling"]) and
                       running + payload["cost"] <= first["ceiling"] do
                    discrepancies ++ [{:defer_would_fit, payload_seq(records, index)}]
                  else
                    discrepancies
                  end

                {running, %{counts | deferred: counts.deferred + 1}, discrepancies}

              "dedupe_skip" ->
                {running, %{counts | dedupe: counts.dedupe + 1}, discrepancies}

              "refused" ->
                {running, %{counts | refused: counts.refused + 1}, discrepancies}

              other ->
                {running, counts,
                 discrepancies ++ [{:unknown_decision, %{seq: payload_seq(records, index), decision: other}}]}
            end

          {running, counts, discrepancies}
        end)

    discrepancies =
      if length(ceilings) == 1 do
        discrepancies
      else
        discrepancies ++ [{:ceiling_changed, ceilings}]
      end

    cert_fetch = if run.batch_id, do: Map.fetch(certified, run.batch_id), else: nil

    {discrepancies, notes} =
      case cert_fetch do
        nil ->
          {discrepancies, []}

        :error ->
          {discrepancies, [:uncertified]}

        {:ok, %{cert: cert, conflict: conflict}} ->
          discrepancies =
            discrepancies
            |> add_if(conflict, {:duplicate_certification, run.batch_id})
            |> Kernel.++(certification_discrepancies(cert, running, spent_before, counts))

          {discrepancies, []}
      end

    discrepancies = run.discrepancies ++ discrepancies

    Map.merge(run, %{
      ceiling: first["ceiling"],
      spent_before: spent_before,
      committed:
        if(is_integer(running) and is_integer(spent_before),
          do: running - spent_before,
          else: 0),
      decisions: length(records),
      originated: counts.originated,
      deferred: counts.deferred,
      dedupe_skips: counts.dedupe,
      refused: counts.refused,
      signals_suppressed: 0,
      discrepancies: discrepancies,
      notes: notes
    })
  end

  defp payload_seq(records, index), do: Enum.at(records, index - 1)["seq"]

  defp certification_discrepancies(cert, running, spent_before, counts) do
    committed = if is_integer(running) and is_integer(spent_before), do: running - spent_before

    []
    |> add_if(cert["committed"] != committed, {:certification_mismatch, :committed})
    |> add_if(cert["walk"] == "originated" and cert["ranked"] != counts.originated + counts.deferred + counts.dedupe + counts.refused, {:certification_mismatch, :ranked})
    |> add_if(cert["walk"] == "killed", {:certification_mismatch, :walk})
  end

  defp add_if(list, true, item), do: list ++ [item]
  defp add_if(list, _false, _item), do: list

  # ----------------------------------------------------------------
  # Killed-period cross-checks
  # ----------------------------------------------------------------

  defp check_killed_periods(runs, periods) do
    Enum.map(runs, fn run ->
      extra =
        if killed_run?(run) do
          if Enum.any?(periods, fn period -> in_period?(run.seq_first, period) end) do
            []
          else
            [{:killed_without_kill_record, run.seq_first}]
          end
        else
          run.records
          |> Enum.filter(fn entry ->
            Enum.any?(periods, fn period -> in_period?(entry["seq"], period) end)
          end)
          |> Enum.map(fn entry -> {:decision_while_killed, entry["seq"]} end)
        end

      %{run | discrepancies: run.discrepancies ++ extra}
    end)
  end

  # ----------------------------------------------------------------
  # Certified records + algedonic counts + totals
  # ----------------------------------------------------------------

  # batch_id -> %{cert:, conflict:}. A batch certified
  # twice with AGREEING records reads as one
  # certification; two records that disagree on any
  # certified field are a conflict, and the run's
  # verification flags it — silently keeping only the
  # last would let a contradictory certification pass
  # unremarked.
  defp certified_by_batch(entries) do
    entries
    |> Enum.filter(fn entry -> entry["type"] == "goldrush_batch_certified" end)
    |> Enum.reduce(%{}, fn entry, acc ->
      payload = entry["payload"]
      batch_id = payload["batch_id"]

      case Map.fetch(acc, batch_id) do
        :error ->
          Map.put(acc, batch_id, %{cert: payload, conflict: false})

        {:ok, existing} ->
          Map.put(acc, batch_id, %{
            cert: payload,
            conflict: existing.conflict or cert_conflict?(existing.cert, payload)
          })
      end
    end)
  end

  defp cert_conflict?(a, b) do
    a["committed"] != b["committed"] or a["ranked"] != b["ranked"] or
      a["walk"] != b["walk"] or a["verified"] != b["verified"]
  end

  defp algedonic_counts(entries, registry) do
    signals =
      Enum.filter(entries, fn entry ->
        entry["type"] == "algedonic_signal" and
          entry["payload"]["source"] == "goldrush_scoring_readback"
      end)

    exercise =
      Enum.count(signals, fn entry ->
        MapSet.member?(registry.seqs, entry["seq"]) or
          MapSet.member?(registry.batches, entry["payload"]["batch_id"])
      end)

    %{total: length(signals), organic: length(signals) - exercise, exercise: exercise}
  end

  defp class_totals(runs, class) do
    runs
    |> Enum.filter(fn run -> run.classification == class end)
    |> Enum.reduce(
      %{batches: 0, committed: 0, decisions: 0, originated: 0, deferred: 0, dedupe_skips: 0, refused: 0, signals_suppressed: 0},
      fn run, acc ->
        %{
          batches: acc.batches + 1,
          committed: acc.committed + run.committed,
          decisions: acc.decisions + run.decisions,
          originated: acc.originated + run.originated,
          deferred: acc.deferred + run.deferred,
          dedupe_skips: acc.dedupe_skips + run.dedupe_skips,
          refused: acc.refused + run.refused,
          signals_suppressed: acc.signals_suppressed + run.signals_suppressed
        }
      end
    )
  end
end
