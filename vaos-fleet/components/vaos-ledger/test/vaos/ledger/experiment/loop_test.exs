defmodule Vaos.Ledger.Experiment.LoopTest do
  use ExUnit.Case

  alias Vaos.Ledger.Experiment.Loop
  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    try do
      if pid = GenServer.whereis(Loop), do: GenServer.stop(pid)
    catch
      :exit, _ -> :ok
    end

    try do
      if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    catch
      :exit, _ -> :ok
    end

    :timer.sleep(20)

    path = Path.join(System.tmp_dir!(), "loop_test_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      try do
        if pid = GenServer.whereis(Loop), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      try do
        if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      File.rm(path)
    end)

    %{path: path}
  end

  describe "start_link/1" do
    test "starts the loop GenServer" do
      {:ok, pid} = Loop.start_link(max_iterations: 5)
      assert Process.alive?(pid)
    end
  end

  describe "get_status/0" do
    test "returns initial status" do
      {:ok, _} = Loop.start_link(max_iterations: 10)
      {:ok, status} = Loop.get_status()
      assert status.iteration == 0
      assert status.best_score == 0.0
      assert status.max_iterations == 10
    end
  end

  describe "handle_call catch-all" do
    test "unknown call returns {:error, :unknown_call} without crashing" do
      {:ok, pid} = Loop.start_link(max_iterations: 5)
      result = GenServer.call(pid, :totally_unknown)
      assert result == {:error, :unknown_call}
      assert Process.alive?(pid)
    end
  end

  describe "handle_info catch-all" do
    test "unexpected message does not crash the process" do
      {:ok, pid} = Loop.start_link(max_iterations: 5)
      send(pid, :unexpected_message)
      :timer.sleep(20)
      assert Process.alive?(pid)
    end
  end

  describe "run/2 with active claims" do
    test "loop iterates and returns final state with best_score set" do
      {:ok, _} = Loop.start_link(max_iterations: 3)

      # Seed a claim so the controller can propose real actions
      claim = Ledger.add_claim(title: "Loop Test Claim", statement: "Automated experiment")
      Ledger.add_assumption(claim_id: claim.id, text: "Assume convergence", risk: 0.6)

      {:ok, final} = Loop.run(Ledger, max_iterations: 3)
      assert final.iteration == 3
      assert is_float(final.best_score)
    end

    test "loop skips execution when no claims exist (bootstrap mode)" do
      {:ok, _} = Loop.start_link(max_iterations: 2)
      # No claims in ledger — controller returns bootstrap proposal with claim_id ""
      {:ok, final} = Loop.run(Ledger, max_iterations: 2)
      # Should still complete all iterations without error
      assert final.iteration == 2
      # best_score stays 0.0 because no executions were scored
      assert final.best_score == 0.0
    end
  end
end

defmodule Vaos.Ledger.Experiment.LoopVerdictTest do
  @moduledoc "Item 8: the Loop must honour the Verdict and never fabricate stub successes."
  use ExUnit.Case

  alias Vaos.Ledger.Experiment.Loop
  alias Vaos.Ledger.Epistemic.Ledger

  defp stop_safely(mod) do
    try do
      if pid = GenServer.whereis(mod), do: GenServer.stop(pid)
    catch
      :exit, _ -> :ok
    end
  end

  setup do
    stop_safely(Loop)
    stop_safely(Ledger)
    :timer.sleep(20)
    path = Path.join(System.tmp_dir!(), "loop_verdict_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      stop_safely(Loop)
      stop_safely(Ledger)
      File.rm(path)
    end)

    %{path: path}
  end

  defp seed_claim do
    claim =
      Ledger.add_claim(title: "Verdict Claim", statement: "S", novelty: 0.9, falsifiability: 0.9)

    Ledger.add_assumption(claim_id: claim.id, text: "A", risk: 0.6)
    claim
  end

  test "stops on :plateau verdict before max_iterations" do
    seed_claim()

    {:ok, _} =
      Loop.start_link(
        max_iterations: 10,
        experiment_fn: fn _ -> {:ok, %{runtime_seconds: 30.0}} end
      )

    {:ok, final} = Loop.run(Ledger, max_iterations: 10)
    assert final.last_verdict == :plateau
    assert final.iteration == 2
    assert length(Ledger.list_executions()) == 2
  end

  test "stops on :converged verdict at iteration 1 when score does not move" do
    claim = seed_claim()

    target =
      Ledger.register_target(
        claim_id: claim.id,
        mode: "optimize",
        target_type: "code",
        title: "T"
      )

    suite =
      Ledger.register_eval_suite(
        claim_id: claim.id,
        target_id: target.id,
        name: "Suite",
        compatible_target_type: "code"
      )

    cand =
      Ledger.add_mutation_candidate(
        claim_id: claim.id,
        target_id: target.id,
        summary: "M",
        content: "C"
      )

    Ledger.record_eval_run(
      claim_id: claim.id,
      target_id: target.id,
      suite_id: suite.id,
      candidate_id: cand.id,
      case_id: "case_1",
      run_index: 1,
      score: 0.0,
      passed: false
    )

    {:ok, _} =
      Loop.start_link(
        max_iterations: 10,
        experiment_fn: fn _ -> {:ok, %{runtime_seconds: 30.0}} end
      )

    {:ok, final} = Loop.run(Ledger, max_iterations: 10)
    assert final.last_verdict == :converged
    assert final.iteration == 1
  end

  test "without experiment_fn, runs are skipped and NOTHING is written to the ledger" do
    seed_claim()
    {:ok, _} = Loop.start_link(max_iterations: 3)

    {:ok, final} = Loop.run(Ledger, max_iterations: 3)
    assert final.iteration == 3
    assert final.skipped == 3
    assert final.best_score == 0.0
    assert Ledger.list_executions() == []
  end

  test "with experiment_fn, the real execution (notes and cost) is recorded" do
    seed_claim()

    {:ok, _} =
      Loop.start_link(
        max_iterations: 1,
        experiment_fn: fn _ ->
          {:ok, %{runtime_seconds: 30.0, cost_estimate_usd: 0.25, detail: "real result"}}
        end
      )

    {:ok, _final} = Loop.run(Ledger, max_iterations: 1)
    [execution] = Ledger.list_executions()
    assert execution.status == :succeeded
    assert execution.cost_estimate_usd == 0.25
    assert execution.notes =~ "real result"
  end
end
