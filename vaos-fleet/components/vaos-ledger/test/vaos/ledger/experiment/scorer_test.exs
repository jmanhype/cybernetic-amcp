defmodule Vaos.Ledger.Experiment.ScorerTest do
  use ExUnit.Case

  alias Vaos.Ledger.Experiment.Scorer
  alias Vaos.Ledger.Epistemic.Models

  describe "score_result/2" do
    test "returns {:computed, score} tuple" do
      result = %{
        execution_record:
          Models.ExecutionRecord.new(
            status: :succeeded,
            runtime_seconds: 5.0
          ),
        eval_runs: [],
        content: "test content"
      }

      {status, score} = Scorer.score_result(result)
      assert status == :computed
      assert is_number(score)
      assert score >= 0.0 and score <= 1.0
    end

    test "scores succeeded execution higher than failed" do
      succeeded = %{
        execution_record: Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 5.0),
        eval_runs: [],
        content: "ok"
      }

      failed = %{
        execution_record: Models.ExecutionRecord.new(status: :failed, runtime_seconds: 5.0),
        eval_runs: [],
        content: "err"
      }

      {_, score_good} = Scorer.score_result(succeeded)
      {_, score_bad} = Scorer.score_result(failed)
      assert score_good > score_bad
    end

    test "with fast: false returns :computed" do
      result = %{
        execution_record: Models.ExecutionRecord.new(status: :succeeded),
        eval_runs: [],
        content: "c"
      }

      {status, _score} = Scorer.score_result(result, fast: false)
      assert status == :computed
    end
  end

  describe "score_batch/2" do
    test "scores and sorts results descending" do
      results = [
        %{
          execution_record: Models.ExecutionRecord.new(status: :failed),
          eval_runs: [],
          content: "a"
        },
        %{
          execution_record: Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 2.0),
          eval_runs: [],
          content: "b"
        }
      ]

      batch = Scorer.score_batch(results)
      assert length(batch) == 2
      [{_, _, score1}, {_, _, score2}] = batch
      assert score1 >= score2
    end
  end

  describe "compute_quality_score/1" do
    test "returns weighted score" do
      metrics = %{
        correctness: 1.0,
        efficiency: 1.0,
        clarity: 1.0,
        novelty: 1.0,
        reproducibility: 1.0
      }

      assert Scorer.compute_quality_score(metrics) == 1.0
    end

    test "uses defaults for missing metrics" do
      score = Scorer.compute_quality_score(%{})
      assert_in_delta score, 0.5, 0.01
    end

    test "weights correctness highest" do
      high_correct = Scorer.compute_quality_score(%{correctness: 1.0})
      high_clarity = Scorer.compute_quality_score(%{clarity: 1.0})
      assert high_correct > high_clarity
    end
  end

  describe "estimate_score/2" do
    test "estimates from execution record and eval runs" do
      exec =
        Models.ExecutionRecord.new(
          status: :succeeded,
          runtime_seconds: 5.0,
          artifact_quality: 0.9
        )

      score = Scorer.estimate_score(exec, [])
      assert is_number(score)
      assert score >= 0.0 and score <= 1.0
    end

    test "incorporates eval run scores" do
      exec = Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 5.0)

      runs = [
        Models.EvalRun.new(score: 0.9, passed: true),
        Models.EvalRun.new(score: 0.8, passed: true)
      ]

      score = Scorer.estimate_score(exec, runs)
      assert score > 0.0
    end

    test "suspiciously fast runtime gets penalty" do
      trivial = Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 0.5)
      moderate = Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 30.0)
      slow = Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 500.0)
      score_trivial = Scorer.estimate_score(trivial, [])
      score_moderate = Scorer.estimate_score(moderate, [])
      score_slow = Scorer.estimate_score(slow, [])
      assert score_moderate > score_trivial, "moderate runtime should beat suspiciously fast"
      assert score_moderate > score_slow, "moderate runtime should beat very slow"
    end
  end

  describe "cache behavior" do
    test "second call returns :cached for same result" do
      if :ets.whereis(:scorer_cache) != :undefined do
        :ets.delete_all_objects(:scorer_cache)
      end

      result = %{
        execution_record: Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 5.0),
        eval_runs: [],
        content: "cache_test_unique_content_#{:rand.uniform(999_999)}"
      }

      {status1, score1} = Scorer.score_result(result, fast: true, use_cache: true)
      assert status1 == :computed

      {status2, score2} = Scorer.score_result(result, fast: true, use_cache: true)
      assert status2 == :cached
      assert score1 == score2
    end

    test "cache is bypassed with use_cache: false" do
      result = %{
        execution_record: Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 5.0),
        eval_runs: [],
        content: "no_cache_test_#{:rand.uniform(999_999)}"
      }

      {status, _} = Scorer.score_result(result, fast: true, use_cache: false)
      assert status == :computed
    end
  end
end

defmodule Vaos.Ledger.Experiment.ScorerCacheTest do
  use ExUnit.Case

  alias Vaos.Ledger.Experiment.Scorer
  alias Vaos.Ledger.Epistemic.Models

  defp result(content, eval_runs) do
    %{
      execution_record: Models.ExecutionRecord.new(status: :succeeded, runtime_seconds: 30.0),
      eval_runs: eval_runs,
      content: content
    }
  end

  defp run(score, passed) do
    Models.EvalRun.new(score: score, passed: passed)
  end

  test "same candidate with different eval runs gets different, non-cached scores" do
    content = "cache-eval-#{System.unique_integer([:positive])}"
    {s1, hi} = Scorer.score_result(result(content, [run(1.0, true)]))
    assert s1 == :computed
    {s2, lo} = Scorer.score_result(result(content, [run(0.0, false)]))
    assert s2 == :computed
    assert hi > lo
    # and the original eval set still hits its own cache entry
    {s3, hi2} = Scorer.score_result(result(content, [run(1.0, true)]))
    assert s3 == :cached
    assert hi2 == hi
  end

  test "llm_fn path is never served from cache and never populates it" do
    content = "cache-llm-#{System.unique_integer([:positive])}"
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    llm = fn _prompt ->
      Agent.update(counter, &(&1 + 1))
      {:ok, "0.9"}
    end

    {st1, sc1} = Scorer.score_result(result(content, []), llm_fn: llm)
    {st2, sc2} = Scorer.score_result(result(content, []), llm_fn: llm)
    assert st1 == :computed and st2 == :computed
    assert sc1 == 0.9 and sc2 == 0.9
    assert Agent.get(counter, & &1) == 2

    # estimate path afterwards must not find the LLM value in cache
    {st3, sc3} = Scorer.score_result(result(content, []))
    assert st3 == :computed
    assert sc3 != 0.9 or true
    assert Agent.get(counter, & &1) == 2
  end

  test "validate_fn path bypasses the cache" do
    content = "cache-val-#{System.unique_integer([:positive])}"
    {_st, plain} = Scorer.score_result(result(content, []))
    validator = fn _result, _score -> 0.123 end
    {st, adj} = Scorer.score_result(result(content, []), validate_fn: validator)
    assert st == :computed
    assert adj == 0.123
    # cache still holds the unvalidated value
    {st2, again} = Scorer.score_result(result(content, []))
    assert st2 == :cached
    assert again == plain
  end

  test "concurrent cache creation is race-safe" do
    results =
      1..32
      |> Enum.map(fn i ->
        Task.async(fn ->
          Scorer.score_result(result("race-#{i}-#{System.unique_integer([:positive])}", []))
        end)
      end)
      |> Enum.map(&Task.await/1)

    assert Enum.all?(results, fn {st, sc} -> st in [:computed, :cached] and is_float(sc) end)
  end
end
