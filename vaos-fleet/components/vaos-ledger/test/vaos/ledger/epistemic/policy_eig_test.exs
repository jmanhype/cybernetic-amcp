defmodule Vaos.Ledger.Epistemic.PolicyEIGTest do
  @moduledoc "Item 29: Policy uses real EIG for competing-claim sets when outcome models are supplied."
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{Ledger, Policy}

  setup do
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    path = Path.join(System.tmp_dir!(), "policy_eig_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      File.rm(path)
    end)

    a =
      Ledger.add_claim(
        title: "A",
        statement: "S",
        novelty: 0.5,
        falsifiability: 0.5,
        metadata: %{"competing_set" => "set1"}
      )

    b =
      Ledger.add_claim(
        title: "B",
        statement: "S",
        novelty: 0.5,
        falsifiability: 0.5,
        metadata: %{"competing_set" => "set1"}
      )

    %{a: a, b: b}
  end

  defp models(a, b, action_model) do
    %{
      a.id => %{
        beliefs: %{a.id => 0.5, b.id => 0.5},
        actions: %{run_experiment: action_model}
      }
    }
  end

  test "perfectly discriminating model gives run_experiment a normalized EIG of 1.0", %{
    a: a,
    b: b
  } do
    model = %{
      observations: [
        %{id: :says_a, likelihoods: %{a.id => 1.0, b.id => 0.0}},
        %{id: :says_b, likelihoods: %{a.id => 0.0, b.id => 1.0}}
      ]
    }

    proposals = Policy.rank_actions(Ledger, eig_models: models(a, b, model))
    p = Enum.find(proposals, &(&1.claim_id == a.id and &1.action_type == :run_experiment))
    assert p.expected_information_gain == 1.0
    assert p.reason =~ "EIG"
  end

  test "uninformative model gives run_experiment an EIG of 0", %{a: a, b: b} do
    model = %{
      observations: [
        %{id: :o1, likelihoods: %{a.id => 0.5, b.id => 0.5}},
        %{id: :o2, likelihoods: %{a.id => 0.5, b.id => 0.5}}
      ]
    }

    proposals = Policy.rank_actions(Ledger, eig_models: models(a, b, model))
    p = Enum.find(proposals, &(&1.claim_id == a.id and &1.action_type == :run_experiment))
    assert p.expected_information_gain == 0.0
  end

  test "without eig_models, heuristic scoring is unchanged", %{a: a} do
    proposals = Policy.rank_actions(Ledger)
    p = Enum.find(proposals, &(&1.claim_id == a.id and &1.action_type == :run_experiment))

    # heuristic: 0.20*ignorance(1) + 0.20*disagreement(0) + 0.25*0.5 + 0.20*0.5 + 0.15*0 + 0.10 (no evidence)
    assert_in_delta p.expected_information_gain, 0.525, 1.0e-6
  end
end
