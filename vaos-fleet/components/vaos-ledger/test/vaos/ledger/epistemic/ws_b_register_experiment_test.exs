defmodule Vaos.Ledger.Epistemic.WsBRegisterExperimentTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Ledger

  @server :ws_b_experiment_ledger

  setup do
    path = Path.join(System.tmp_dir!(), "ws_b_exp_#{:rand.uniform(999_999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path, name: @server)
    claim = Ledger.add_claim([title: "C", statement: "S"], @server)

    on_exit(fn ->
      if pid = GenServer.whereis(@server), do: GenServer.stop(pid)
      File.rm(path)
    end)

    %{claim: claim}
  end

  defp spec(claim_id, overrides \\ []) do
    [
      target:
        Keyword.merge(
          [claim_id: claim_id, mode: "code", target_type: "function", title: "fn"],
          Keyword.get(overrides, :target, [])
        ),
      eval_suite:
        Keyword.merge(
          [name: "suite", compatible_target_type: "function"],
          Keyword.get(overrides, :eval_suite, [])
        ),
      candidates:
        Keyword.get(overrides, :candidates, [
          [summary: "cand 1", content: "v1"],
          [summary: "cand 2", content: "v2"]
        ])
    ]
  end

  test "registers target + suite + candidates in one call", %{claim: claim} do
    assert {:ok, %{target: target, eval_suite: suite, candidates: candidates}} =
             Ledger.register_experiment(spec(claim.id), @server)

    assert length(candidates) == 2
    assert {:ok, ^target} = Ledger.get_target(target.id, @server)
    assert {:ok, ^suite} = Ledger.get_eval_suite(suite.id, @server)
    assert suite.target_id == target.id
    assert suite.claim_id == claim.id

    for c <- candidates do
      assert {:ok, _} = Ledger.get_mutation_candidate(c.id, @server)
      assert c.target_id == target.id
    end

    {:ok, claim_after} = Ledger.get_claim(claim.id, @server)
    assert target.id in claim_after.target_ids
    assert suite.id in claim_after.eval_suite_ids
    for c <- candidates, do: assert(c.id in claim_after.mutation_candidate_ids)
  end

  test "invalid candidate leaves zero new entities (dogfood failure)", %{claim: claim} do
    bad = spec(claim.id, candidates: [[summary: "ok", content: "v"], [summary: "broken"]])
    assert {:error, _} = Ledger.register_experiment(bad, @server)

    state = Ledger.state(@server)
    assert state.targets == %{}
    assert state.eval_suites == %{}
    assert state.mutation_candidates == %{}

    {:ok, claim_after} = Ledger.get_claim(claim.id, @server)
    assert claim_after.target_ids == []
    assert claim_after.eval_suite_ids == []
    assert claim_after.mutation_candidate_ids == []
  end

  test "invalid suite leaves no orphaned target", %{claim: claim} do
    bad = Keyword.put(spec(claim.id), :eval_suite, compatible_target_type: "function")
    assert {:error, _} = Ledger.register_experiment(bad, @server)
    assert Ledger.state(@server).targets == %{}
    assert Ledger.state(@server).eval_suites == %{}
  end

  test "unknown claim registers nothing" do
    assert {:error, _} = Ledger.register_experiment(spec("no_such_claim"), @server)
    state = Ledger.state(@server)
    assert state.targets == %{}
    assert state.eval_suites == %{}
    assert state.mutation_candidates == %{}
  end
end
