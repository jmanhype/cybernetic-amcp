defmodule Vaos.Ledger.Epistemic.AgmRevisionInvariantsTest do
  @moduledoc """
  Item 36 (P3): filtered-AGM contract for the revision operator, encoded
  as invariant tests.

  The ledger's revision operator is `Ledger.refresh_claim/1` /
  `refresh_all/0` together with the evidence-ingest path
  (`add_evidence/1`, whose persist refreshes). "Filtered" AGM: the
  operator is only contracted over the evidence actually admitted to
  the ledger (post source-type confidence ceilings), so the invariants
  below are stated over admitted evidence, not over arbitrary caller
  input:

  * **Vacuity / idempotence** — revising with no new evidence changes
    nothing: belief and confidence are a pure function of the current
    evidence set, however often refresh/save/reload repeat.
  * **Success** — admitted supporting evidence never lowers belief;
    admitted contradicting evidence never raises it.
  * **Consistency** — belief, confidence, ignorance and disagreement
    stay in [0, 1], and confidence tracks belief exactly per the
    update rule: a fixed neutral prior of 0.5 blended toward belief
    with prior weight `2 / (2 + evidence_weight)`.
  * **Monotonicity sanity** — repeated support moves belief
    monotonically up; repeated contradiction moves it monotonically
    down.

  Property-style, hand-rolled (no new deps): deterministic
  pseudo-random evidence sets from fixed seeds.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  defp stop_if_running do
    if pid = GenServer.whereis(Ledger) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end
  end

  setup do
    stop_if_running()
    path = Path.join(System.tmp_dir!(), "ledger_agm_#{:rand.uniform(999_999)}.json")
    {:ok, _pid} = Ledger.start_link(path: path)

    on_exit(fn ->
      stop_if_running()
      File.rm(path)
    end)

    %{path: path}
  end

  defp add_claim(tag) do
    Ledger.add_claim(title: "AGM #{tag}", statement: "statement #{tag}")
  end

  defp add_evidence(claim_id, direction, strength, confidence \\ 0.8) do
    Ledger.add_evidence(
      claim_id: claim_id,
      summary: "#{direction} #{strength}",
      direction: direction,
      strength: strength,
      confidence: confidence
    )
  end

  defp belief(claim_id), do: Ledger.claim_metrics(claim_id)["belief"]

  defp confidence(claim_id) do
    {:ok, claim} = Ledger.get_claim(claim_id)
    claim.confidence
  end

  # Deterministic pseudo-random evidence set: n items with random
  # direction and strength in (0, 1].
  defp random_evidence_set(claim_id, seed, n) do
    :rand.seed(:exsss, seed)

    for _ <- List.duplicate(:evidence, n) do
      direction = Enum.at([:support, :contradict, :inconclusive], :rand.uniform(3) - 1)
      add_evidence(claim_id, direction, :rand.uniform())
    end
  end

  describe "vacuity / idempotence" do
    test "refresh, save and repeated refresh with no new evidence change nothing" do
      claim = add_claim("idem")
      random_evidence_set(claim.id, {1, 2, 3}, 4)

      before_metrics = Ledger.claim_metrics(claim.id)
      before_confidence = confidence(claim.id)

      Ledger.refresh_claim(claim.id)
      Ledger.save()
      Ledger.refresh_all()
      Ledger.refresh_claim(claim.id)

      after_metrics = Ledger.claim_metrics(claim.id)
      assert after_metrics["belief"] == before_metrics["belief"]
      assert after_metrics["evidence_weight"] == before_metrics["evidence_weight"]
      assert confidence(claim.id) == before_confidence
    end

    test "confidence survives a reload unchanged (pure function of the evidence set)", %{
      path: path
    } do
      claim = add_claim("reload")
      random_evidence_set(claim.id, {4, 5, 6}, 5)
      before_confidence = confidence(claim.id)

      stop_if_running()
      {:ok, _pid} = Ledger.start_link(path: path)

      assert confidence(claim.id) == before_confidence
    end

    test "vacuity at zero evidence: belief and confidence stay at the neutral prior" do
      claim = add_claim("empty")
      Ledger.refresh_claim(claim.id)
      Ledger.refresh_all()

      assert belief(claim.id) == 0.5
      assert confidence(claim.id) == 0.5
    end
  end

  describe "success" do
    test "adding support evidence never decreases belief (30 random cases)" do
      for i <- 1..30 do
        claim = add_claim("success-support-#{i}")
        random_evidence_set(claim.id, {i, 100, 7}, :rand.uniform(4))
        before = belief(claim.id)

        add_evidence(claim.id, :support, 0.3 + 0.7 * :rand.uniform())

        assert belief(claim.id) >= before - 1.0e-9,
               "case #{i}: belief fell from #{before} after support evidence"
      end
    end

    test "adding contradict evidence never increases belief (30 random cases)" do
      for i <- 1..30 do
        claim = add_claim("success-contra-#{i}")
        random_evidence_set(claim.id, {i, 200, 7}, :rand.uniform(4))
        before = belief(claim.id)

        add_evidence(claim.id, :contradict, 0.3 + 0.7 * :rand.uniform())

        assert belief(claim.id) <= before + 1.0e-9,
               "case #{i}: belief rose from #{before} after contradict evidence"
      end
    end
  end

  describe "consistency" do
    test "belief/confidence/ignorance/disagreement stay in [0,1] and confidence tracks belief per the update rule (40 random cases)" do
      for i <- 1..40 do
        claim = add_claim("consistency-#{i}")
        random_evidence_set(claim.id, {i, 300, 9}, :rand.uniform(7) - 1)

        metrics = Ledger.claim_metrics(claim.id)

        for key <- ["belief", "ignorance", "disagreement", "uncertainty"] do
          assert metrics[key] >= 0.0 and metrics[key] <= 1.0,
                 "case #{i}: #{key} = #{metrics[key]} out of [0, 1]"
        end

        conf = confidence(claim.id)
        assert conf >= 0.0 and conf <= 1.0

        # The update rule (ledger.ex refresh_claim_in_state/2): fixed
        # neutral prior 0.5, prior weight k/(k + evidence_weight), k = 2.
        evidence_weight = metrics["evidence_weight"]
        prior_weight = 2.0 / (2.0 + evidence_weight)
        expected = prior_weight * 0.5 + (1.0 - prior_weight) * metrics["belief"]

        assert_in_delta conf, expected, 1.0e-4
      end
    end
  end

  describe "monotonicity sanity" do
    test "repeated support moves belief monotonically up; repeated contradiction monotonically down" do
      up = add_claim("mono-up")
      add_evidence(up.id, :contradict, 0.6)

      up_beliefs =
        for _ <- 1..5 do
          add_evidence(up.id, :support, 0.5)
          belief(up.id)
        end

      assert up_beliefs == Enum.sort(up_beliefs)

      down = add_claim("mono-down")
      add_evidence(down.id, :support, 0.6)

      down_beliefs =
        for _ <- 1..5 do
          add_evidence(down.id, :contradict, 0.5)
          belief(down.id)
        end

      assert down_beliefs == Enum.sort(down_beliefs, :desc)
    end
  end
end
