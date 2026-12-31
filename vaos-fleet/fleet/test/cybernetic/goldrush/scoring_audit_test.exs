defmodule Cybernetic.Goldrush.ScoringAuditTest do
  @moduledoc """
  UNI-x49v signal scoring audited (Leg BO, 2026-12-21):
  per-rule scoring contributions in, one
  `:goldrush_scoring_decision` audit record per
  candidate, ranked origination-shaped signals out —
  and an independent read-back that reconstructs the
  ranking from the chain alone and proves it is the
  ranking the origination walk acted on. Every record
  is asserted IN the audit chain (record_sync is
  synchronous), with whole-chain verification.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.ScoringAudit
  alias Cybernetic.Goldrush.ScoringReadback
  alias Cybernetic.Workloads.SDLC.SeenSet

  # ---------------------------------------------------------------
  # Helpers (the Origination test pattern, Leg BJ)
  # ---------------------------------------------------------------

  defp start_audit_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "bo-kit-audit-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      # The log is linked to the test process and may
      # already be down (or die between the check and the
      # stop) when this runs — a cleanup race in the full
      # suite, not a test failure. Stop it if it is there;
      # tolerate its absence.
      if Process.alive?(log_pid) do
        try do
          GenServer.stop(log_pid)
        catch
          :exit, _ -> :ok
        end
      end

      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  defp scoring_payloads do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_scoring_decision"))
    |> Enum.map(& &1["payload"])
  end

  defp origination_payloads do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "goldrush_origination_decision"))
    |> Enum.map(& &1["payload"])
  end

  defp candidate(id, cost, contributions, extra \\ %{}) do
    Map.merge(%{id: id, cost: cost, contributions: contributions}, extra)
  end

  defp contrib(rule, intensity, components \\ %{}) do
    %{rule: rule, intensity: intensity, components: components}
  end

  # burst_traffic-shaped: two rules scored it, the
  # louder one (0.85, scaled from count/threshold) is
  # the final score.
  defp batch_candidates do
    [
      candidate("issue-1", 4, [
        contrib("burst_traffic", 0.85, %{count: 120, threshold: 90.0, median: 30.0}),
        contrib("high_latency", 0.3, %{duration_ms: 900, threshold_ms: 1000})
      ]),
      candidate("issue-2", 3, [
        contrib("denial_spike", 0.75, %{denials: 14, requests: 40, share: 0.35})
      ]),
      candidate("issue-3", 2, [
        contrib("cost_anomaly", 0.5, %{tokens_last_hour: 12_000, threshold: 10_000.0})
      ])
    ]
  end

  # ---------------------------------------------------------------
  # Scoring records
  # ---------------------------------------------------------------

  test "every candidate's scoring is recorded per rule, final score is the max intensity" do
    dir = start_audit_log!()

    assert {:ok, result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-1"})

    # Ranking: score descending — 0.85, 0.75, 0.5.
    assert [
             %{signal_id: "issue-1", rank: 1, final_score: 0.85},
             %{signal_id: "issue-2", rank: 2, final_score: 0.75},
             %{signal_id: "issue-3", rank: 3, final_score: 0.5}
           ] = result.scores

    # The ranked output is origination-shaped and in
    # rank order.
    assert [
             %{id: "issue-1", score: 0.85, cost: 4},
             %{id: "issue-2", score: 0.75, cost: 3},
             %{id: "issue-3", score: 0.5, cost: 2}
           ] = result.ranked

    assert result.refused == []

    # One record per candidate, in the chain, carrying
    # the per-rule components the final score rests on.
    assert [r1, r2, r3] = scoring_payloads()
    assert r1["batch_id"] == "bo-batch-1"
    assert r1["signal_id"] == "issue-1"
    assert r1["rank"] == 1
    assert r1["final_score"] == 0.85
    assert r1["candidate_count"] == 3
    assert r1["ranked_count"] == 3

    assert [
             %{"rule" => "burst_traffic", "intensity" => 0.85, "components" => burst},
             %{"rule" => "high_latency", "intensity" => 0.3}
           ] = r1["contributions"]

    assert burst["count"] == 120
    assert burst["threshold"] == 90.0
    assert burst["median"] == 30.0
    assert r2["signal_id"] == "issue-2"
    assert r3["signal_id"] == "issue-3"

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.entries >= 3
    assert info.checkpoint_state == :current
  end

  test "ties break by signal id ascending, and a candidate no rule scored ranks last at 0.0" do
    start_audit_log!()

    candidates = [
      candidate("issue-b", 1, [contrib("denial_spike", 0.75)]),
      candidate("issue-a", 1, [contrib("burst_traffic", 0.75)]),
      candidate("issue-c", 1, [])
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "bo-batch-2"})

    assert [
             %{signal_id: "issue-a", rank: 1, final_score: 0.75},
             %{signal_id: "issue-b", rank: 2, final_score: 0.75},
             %{signal_id: "issue-c", rank: 3, final_score: 0.0}
           ] = result.scores
  end

  test "a malformed candidate is refused per-candidate, audited, and excluded from the ranking" do
    start_audit_log!()

    candidates = [
      candidate("issue-good", 2, [contrib("burst_traffic", 0.6)]),
      # intensity off the Engine's 0..1 pain scale:
      candidate("issue-bad", 2, [contrib("burst_traffic", 1.7)]),
      # non-numeric component value (sender-shaped):
      candidate("issue-ugly", 2, [
        contrib("burst_traffic", 0.6, %{note: "free text"})
      ])
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "bo-batch-3"})

    assert [%{signal_id: "issue-good", rank: 1}] = result.scores
    assert [%{id: "issue-good"}] = result.ranked

    assert [
             %{signal_id: "issue-bad", reason: :invalid_scoring_input},
             %{signal_id: "issue-ugly", reason: :invalid_scoring_input}
           ] = result.refused

    assert [scored, bad, ugly] = scoring_payloads()
    assert scored["outcome"] == "scored"
    assert bad["outcome"] == "refused"
    assert bad["reason"] == "invalid_scoring_input"
    assert bad["rank"] == nil
    assert bad["final_score"] == nil
    assert bad["contributions"] == []
    assert bad["candidate_count"] == 3
    assert bad["ranked_count"] == 1
    assert ugly["outcome"] == "refused"

    # The read-back still reconstructs the batch: the
    # refused records are part of its completeness.
    entries = Log.entries_between()
    assert {:ok, [%{signal_id: "issue-good", rank: 1}]} =
             ScoringReadback.reconstruct(entries, "bo-batch-3")
  end

  # ---------------------------------------------------------------
  # Independent read-back
  # ---------------------------------------------------------------

  test "read-back reconstructs the ranking from the chain alone, matching the origination decisions" do
    dir = start_audit_log!()

    assert {:ok, result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-4"})

    # The origination walk acts on the ranked output,
    # naming the scoring batch it was fed from — every
    # decision record carries the linkage.
    assert {:ok, summary} =
             Origination.originate(result.ranked, %{
               ceiling: 10,
               spent: 0,
               seen: SeenSet.new(),
               batch_id: "bo-batch-4"
             })

    assert summary.committed == 9
    assert Enum.all?(origination_payloads(), &(&1["batch_id"] == "bo-batch-4"))

    entries = Log.entries_between()

    assert {:ok, ranking} = ScoringReadback.reconstruct(entries, "bo-batch-4")

    assert [
             %{signal_id: "issue-1", rank: 1, final_score: 0.85},
             %{signal_id: "issue-2", rank: 2, final_score: 0.75},
             %{signal_id: "issue-3", rank: 3, final_score: 0.5}
           ] = ranking

    # The reconstruction is exactly the ranking the
    # walk acted on: same signals, same ranks, same
    # scores as the origination decision records carry.
    assert :ok =
             ScoringReadback.verify_against_decisions(
               ranking,
               origination_payloads(),
               "bo-batch-4"
             )

    assert {:ok, info} = Log.verify_with_checkpoint(dir)
    assert info.checkpoint_state == :current
  end

  test "gap detection: a scoring record missing from the read is detected, not skipped" do
    start_audit_log!()

    assert {:ok, _result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-5"})

    entries = Log.entries_between()
    assert {:ok, _ranking} = ScoringReadback.reconstruct(entries, "bo-batch-5")

    # Drop the middle scoring record from the read: the
    # batch's own bookkeeping (candidate_count) exposes
    # the hole.
    dropped =
      Enum.reject(entries, fn entry ->
        entry["type"] == "goldrush_scoring_decision" and
          entry["payload"]["signal_id"] == "issue-2"
      end)

    assert {:error, {:incomplete_batch, %{records: 2, expected: 3}}} =
             ScoringReadback.reconstruct(dropped, "bo-batch-5")
  end

  test "gap detection: a missing rank inside a complete-looking read is a rank gap" do
    start_audit_log!()

    assert {:ok, _result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-6"})

    # Rewrite rank 2's record as a duplicate of rank 1
    # (record count still matches candidate_count, so
    # only the rank check can catch it).
    entries =
      Enum.map(Log.entries_between(), fn entry ->
        if entry["type"] == "goldrush_scoring_decision" and
             entry["payload"]["signal_id"] == "issue-2" do
          put_in(entry, ["payload", "rank"], 1)
        else
          entry
        end
      end)

    assert {:error, {:rank_gap, %{missing: [2], duplicated: [1]}}} =
             ScoringReadback.reconstruct(entries, "bo-batch-6")
  end

  test "tamper detection: a recorded score that does not recompute from its components is caught" do
    start_audit_log!()

    assert {:ok, _result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-7"})

    entries =
      Enum.map(Log.entries_between(), fn entry ->
        if entry["type"] == "goldrush_scoring_decision" and
             entry["payload"]["signal_id"] == "issue-1" do
          put_in(entry, ["payload", "final_score"], 0.99)
        else
          entry
        end
      end)

    assert {:error, {:score_mismatch, %{signal_id: "issue-1", recorded: 0.99}}} =
             ScoringReadback.reconstruct(entries, "bo-batch-7")
  end

  test "tamper detection: swapped recorded ranks are caught against the re-derived order" do
    start_audit_log!()

    assert {:ok, _result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-8"})

    entries =
      Enum.map(Log.entries_between(), fn entry ->
        cond do
          entry["type"] == "goldrush_scoring_decision" and
              entry["payload"]["signal_id"] == "issue-2" ->
            put_in(entry, ["payload", "rank"], 3)

          entry["type"] == "goldrush_scoring_decision" and
              entry["payload"]["signal_id"] == "issue-3" ->
            put_in(entry, ["payload", "rank"], 2)

          true ->
            entry
        end
      end)

    # Ranks are still exactly 1..3, so only the
    # re-derivation can catch the swap.
    assert {:error, {:rank_mismatch, %{signal_id: "issue-2", recorded: 3, derived: 2}}} =
             ScoringReadback.reconstruct(entries, "bo-batch-8")
  end

  # ---------------------------------------------------------------
  # Cross-check equality + batch scoping (Opus round 1)
  # ---------------------------------------------------------------

  defp score_and_walk!(batch_id, extra_signals \\ []) do
    assert {:ok, result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: batch_id})

    assert {:ok, _summary} =
             Origination.originate(result.ranked ++ extra_signals, %{
               ceiling: 10,
               spent: 0,
               seen: SeenSet.new(),
               batch_id: batch_id
             })

    assert {:ok, ranking} =
             ScoringReadback.reconstruct(Log.entries_between(), batch_id)

    {ranking, origination_payloads()}
  end

  test "cross-check is an equality: a walk that also acted on an unscored signal fails it" do
    start_audit_log!()

    # The walk is fed the ranked batch PLUS a signal no
    # scoring record exists for. It ranks last, so the
    # scored ranks are undisturbed — a containment check
    # would pass; the equality check must not.
    {ranking, decisions} =
      score_and_walk!("bo-batch-10", [%{id: "issue-z", score: 0.1, cost: 1}])

    assert {:error, {:unscored_decision, "issue-z"}} =
             ScoringReadback.verify_against_decisions(ranking, decisions, "bo-batch-10")
  end

  test "cross-check negatives: missing decision, rank mismatch, score mismatch" do
    start_audit_log!()
    {ranking, decisions} = score_and_walk!("bo-batch-11")

    assert :ok =
             ScoringReadback.verify_against_decisions(ranking, decisions, "bo-batch-11")

    missing = Enum.reject(decisions, &(&1["signal_id"] == "issue-2"))

    assert {:error, {:missing_decision, "issue-2"}} =
             ScoringReadback.verify_against_decisions(ranking, missing, "bo-batch-11")

    rank_off =
      Enum.map(decisions, fn payload ->
        if payload["signal_id"] == "issue-2",
          do: Map.put(payload, "rank", 9),
          else: payload
      end)

    assert {:error, {:decision_mismatch, %{signal_id: "issue-2", field: :rank}}} =
             ScoringReadback.verify_against_decisions(ranking, rank_off, "bo-batch-11")

    score_off =
      Enum.map(decisions, fn payload ->
        if payload["signal_id"] == "issue-2",
          do: Map.put(payload, "score", 0.99),
          else: payload
      end)

    assert {:error, {:decision_mismatch, %{signal_id: "issue-2", field: :score}}} =
             ScoringReadback.verify_against_decisions(ranking, score_off, "bo-batch-11")
  end

  test "cross-check is batch-scoped: another walk's decisions do not leak in" do
    start_audit_log!()
    {ranking_a, _decisions_a} = score_and_walk!("bo-batch-12a")
    {_ranking_b, _decisions_b} = score_and_walk!("bo-batch-12b")

    # An unlinked walk (no batch id) over the same
    # signals, as pre-x49v walks wrote.
    assert {:ok, _} =
             Origination.originate(
               [%{id: "issue-1", score: 0.85, cost: 4}],
               %{ceiling: 10, spent: 0, seen: SeenSet.new()}
             )

    # The chain now holds three walks' decisions over
    # overlapping signal ids; scoping to batch A still
    # certifies exactly walk A.
    assert :ok =
             ScoringReadback.verify_against_decisions(
               ranking_a,
               origination_payloads(),
               "bo-batch-12a"
             )
  end

  # ---------------------------------------------------------------
  # Bounds on recorded content (Opus round 1)
  # ---------------------------------------------------------------

  test "an over-cap id on a refused candidate is recorded by hash, never raw" do
    start_audit_log!()
    big_id = String.duplicate("x", 300)

    candidates = [
      candidate(big_id, 1, [contrib("burst_traffic", 1.7)]),
      candidate("issue-good", 1, [contrib("burst_traffic", 0.5)])
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "bo-batch-13"})
    assert [%{id: "issue-good"}] = result.ranked
    assert [%{signal_id: nil, signal_id_sha256: sha}] = result.refused
    assert sha == :crypto.hash(:sha256, big_id) |> Base.encode16(case: :lower)

    refused = Enum.find(scoring_payloads(), &(&1["outcome"] == "refused"))
    assert refused["signal_id"] == nil
    assert refused["signal_id_sha256"] == sha

    # The raw over-cap value appears in NO payload in
    # the chain.
    refute inspect(Log.entries_between()) =~ big_id
  end

  test "an over-cap version refuses the candidate; a free-text component key refuses it too" do
    start_audit_log!()

    candidates = [
      candidate("issue-v", 1, [contrib("burst_traffic", 0.5)], %{
        version: String.duplicate("v", 300)
      }),
      candidate("issue-k", 1, [
        contrib("burst_traffic", 0.5, %{"sender note" => 1})
      ]),
      candidate("issue-good", 1, [contrib("burst_traffic", 0.5)])
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "bo-batch-14"})
    assert [%{id: "issue-good"}] = result.ranked

    assert [
             %{signal_id: "issue-v", reason: :invalid_scoring_input},
             %{signal_id: "issue-k", reason: :invalid_scoring_input}
           ] = result.refused
  end

  test "the same identity+version twice in one batch: the later candidate is refused as a duplicate" do
    start_audit_log!()
    item = candidate("issue-1", 2, [contrib("burst_traffic", 0.9)], %{version: "v1"})

    assert {:ok, result} =
             ScoringAudit.score_and_rank([item, item], %{batch_id: "bo-batch-15"})

    assert [%{signal_id: "issue-1", rank: 1}] = result.scores
    assert [%{id: "issue-1"}] = result.ranked
    assert [%{signal_id: "issue-1", reason: :duplicate_signal}] = result.refused

    assert [scored, refused] = scoring_payloads()
    assert scored["outcome"] == "scored"
    assert refused["outcome"] == "refused"
    assert refused["reason"] == "duplicate_signal"
  end

  test "an unbounded integer component value is refused and reaches no chain payload (Opus round 3)" do
    start_audit_log!()

    # A bignum encoding arbitrary bytes ("sender text"
    # as a number): numeric, but not bounded.
    bignum = :binary.decode_unsigned("sender text smuggled as a component value")
    assert bignum > 9_007_199_254_740_992

    candidates = [
      candidate("issue-big", 1, [contrib("burst_traffic", 0.5, %{count: bignum})]),
      candidate("issue-good", 1, [contrib("burst_traffic", 0.5, %{count: 42})])
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "bo-batch-16"})
    assert [%{id: "issue-good"}] = result.ranked
    assert [%{signal_id: "issue-big", reason: :invalid_scoring_input}] = result.refused

    # The bignum's decimal form appears in NO payload.
    refute inspect(Log.entries_between()) =~ Integer.to_string(bignum)
  end

  test "recorded versions stay bounded however large the version-source fields are (Opus round 4)" do
    start_audit_log!()

    # No :version key: the recorded version is DERIVED
    # over the candidate's salient fields. Feed it
    # ~200 KB of source material; the derivation is a
    # SHA-256, and the scorer additionally validates the
    # derived value itself against the cap.
    big = String.duplicate("x", 200_000)

    candidate = %{
      id: "issue-derived",
      cost: 1,
      title: big,
      body: big,
      updated_at: big,
      contributions: [contrib("burst_traffic", 0.5, %{count: 3})]
    }

    assert {:ok, result} = ScoringAudit.score_and_rank([candidate], %{batch_id: "bo-batch-18"})
    assert [%{id: "issue-derived", version: version}] = result.ranked
    assert byte_size(version) <= 256

    for payload <- scoring_payloads() do
      assert byte_size(payload["signal_version"]) <= 256
    end
  end

  test "ranked output carries the scored version explicitly" do
    start_audit_log!()

    assert {:ok, result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-17"})

    for {signal, score} <- Enum.zip(result.ranked, result.scores) do
      assert signal.version == score.signal_version
      assert signal.id == score.signal_id
    end
  end

  test "read-back: a sub-epsilon score change that flips a tie is caught, not certified (Opus round 5)" do
    start_audit_log!()

    tied = [
      candidate("issue-a", 1, [contrib("burst_traffic", 0.75, %{count: 5})]),
      candidate("issue-b", 1, [contrib("burst_traffic", 0.75, %{count: 5})])
    ]

    assert {:ok, _result} = ScoringAudit.score_and_rank(tied, %{batch_id: "bo-batch-19"})

    # Simulate a write-time misrecording: issue-b's
    # recorded score nudged 5e-10 above the tie and the
    # ranks swapped to match. The recorded components
    # still say tie — the id tie-break puts issue-a
    # first — so certification must fail.
    entries =
      Enum.map(Log.entries_between(), fn entry ->
        payload = entry["payload"]

        cond do
          entry["type"] != "goldrush_scoring_decision" ->
            entry

          payload["signal_id"] == "issue-b" ->
            entry
            |> put_in(["payload", "final_score"], 0.7500000005)
            |> put_in(["payload", "rank"], 1)

          payload["signal_id"] == "issue-a" ->
            put_in(entry, ["payload", "rank"], 2)

          true ->
            entry
        end
      end)

    assert {:error, {:score_mismatch, %{signal_id: "issue-b"}}} =
             ScoringReadback.reconstruct(entries, "bo-batch-19")
  end

  test "read-back: non-integer batch counts are a clean error, not a raise (Opus round 5 note)" do
    start_audit_log!()

    assert {:ok, _result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-20"})

    entries =
      Enum.map(Log.entries_between(), fn entry ->
        if entry["type"] == "goldrush_scoring_decision" do
          put_in(entry, ["payload", "ranked_count"], 3.0)
        else
          entry
        end
      end)

    assert {:error, {:malformed_record, :counts_not_integers}} =
             ScoringReadback.reconstruct(entries, "bo-batch-20")
  end

  # ---------------------------------------------------------------
  # Fail-closed
  # ---------------------------------------------------------------

  test "scoring that cannot record does not proceed: no audit log, no ranked output" do
    assert Process.whereis(Log) == nil

    assert {:error, :audit_unavailable} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "bo-batch-9"})
  end

  test "an invalid context records nothing and refuses" do
    start_audit_log!()

    assert {:error, :invalid_context} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: ""})

    assert {:error, :invalid_context} =
             ScoringAudit.score_and_rank(batch_candidates(), %{})

    assert scoring_payloads() == []
  end

  # ---------------------------------------------------------------
  # Leg BR: cost recorded + cross-checked; version as
  # the final sort key on all three sides
  # ---------------------------------------------------------------

  test "cost is recorded on every scoring record and cross-checked against the walk (Leg BR)" do
    start_audit_log!()

    assert {:ok, result} =
             ScoringAudit.score_and_rank(batch_candidates(), %{batch_id: "br-batch-cost"})

    # Every scoring record carries its candidate's cost.
    costs =
      Map.new(scoring_payloads(), fn payload ->
        {payload["signal_id"], payload["cost"]}
      end)

    assert costs == %{"issue-1" => 4, "issue-2" => 3, "issue-3" => 2}

    assert {:ok, _summary} =
             Origination.originate(result.ranked, %{
               ceiling: 10,
               spent: 0,
               seen: SeenSet.new(),
               batch_id: "br-batch-cost"
             })

    entries = Log.entries_between()
    assert {:ok, ranking} = ScoringReadback.reconstruct(entries, "br-batch-cost")

    # The reconstruction carries the recorded costs.
    assert Map.new(ranking, fn entry -> {entry.signal_id, entry.cost} end) ==
             %{"issue-1" => 4, "issue-2" => 3, "issue-3" => 2}

    assert :ok =
             ScoringReadback.verify_against_decisions(
               ranking,
               origination_payloads(),
               "br-batch-cost"
             )

    # A walk decision whose cost disagrees with the
    # scoring record fails the cross-check on :cost.
    tampered =
      Enum.map(origination_payloads(), fn payload ->
        if payload["signal_id"] == "issue-2",
          do: %{payload | "cost" => 99},
          else: payload
      end)

    assert {:error,
            {:decision_mismatch,
             %{signal_id: "issue-2", field: :cost, scoring: 3, decision: 99}}} =
             ScoringReadback.verify_against_decisions(ranking, tampered, "br-batch-cost")
  end

  test "same id, different versions, equal scores: version orders the tie on all three sides (Leg BR)" do
    start_audit_log!()

    # Input order is v2 BEFORE v1: only the version
    # tie-break (not input order) can put v1 first.
    candidates = [
      candidate("issue-x", 1, [contrib("burst_traffic", 0.6)], %{version: "v2"}),
      candidate("issue-x", 1, [contrib("burst_traffic", 0.6)], %{version: "v1"})
    ]

    assert {:ok, result} = ScoringAudit.score_and_rank(candidates, %{batch_id: "br-batch-ver"})

    assert [%{version: "v1"}, %{version: "v2"}] = result.ranked
    assert [%{signal_version: "v1", rank: 1}, %{signal_version: "v2", rank: 2}] = result.scores

    # The walk is fed the REVERSED list: its own rank
    # key (not the scorer's output order) must restore
    # the v1, v2 order.
    assert {:ok, _summary} =
             Origination.originate(Enum.reverse(result.ranked), %{
               ceiling: 10,
               spent: 0,
               seen: SeenSet.new(),
               batch_id: "br-batch-ver"
             })

    # The walk's decisions land in the same v1, v2 order.
    assert [
             %{"signal_version" => "v1", "rank" => 1},
             %{"signal_version" => "v2", "rank" => 2}
           ] = origination_payloads()

    entries = Log.entries_between()

    assert {:ok, ranking} = ScoringReadback.reconstruct(entries, "br-batch-ver")

    assert [
             %{signal_id: "issue-x", signal_version: "v1", rank: 1},
             %{signal_id: "issue-x", signal_version: "v2", rank: 2}
           ] = ranking

    assert :ok =
             ScoringReadback.verify_against_decisions(
               ranking,
               origination_payloads(),
               "br-batch-ver"
             )
  end
end
