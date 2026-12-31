defmodule Vaos.Ledger.Epistemic.EIGTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.EIG

  @beliefs %{"a" => 0.5, "b" => 0.5}

  test "EIG is >= 0 for arbitrary actions" do
    action = %{
      observations: [
        %{id: :o1, likelihoods: %{"a" => 0.7, "b" => 0.2}},
        %{id: :o2, likelihoods: %{"a" => 0.3, "b" => 0.8}}
      ]
    }

    assert EIG.eig(@beliefs, action) >= 0.0
  end

  test "an uninformative action has EIG approximately 0" do
    action = %{
      observations: [
        %{id: :o1, likelihoods: %{"a" => 0.5, "b" => 0.5}},
        %{id: :o2, likelihoods: %{"a" => 0.5, "b" => 0.5}}
      ]
    }

    assert_in_delta EIG.eig(@beliefs, action), 0.0, 1.0e-9
  end

  test "a perfectly discriminating action has maximal EIG (1 bit for two equal claims)" do
    action = %{
      observations: [
        %{id: :says_a, likelihoods: %{"a" => 1.0, "b" => 0.0}},
        %{id: :says_b, likelihoods: %{"a" => 0.0, "b" => 1.0}}
      ]
    }

    analysis = EIG.analyze(@beliefs, action)
    assert_in_delta analysis.eig, 1.0, 1.0e-9
    assert_in_delta analysis.expected_posterior_entropy, 0.0, 1.0e-9
    assert_in_delta analysis.prior_entropy, 1.0, 1.0e-9
  end

  test "partially informative action lands strictly between 0 and max" do
    action = %{
      observations: [
        %{id: :o1, likelihoods: %{"a" => 0.9, "b" => 0.1}},
        %{id: :o2, likelihoods: %{"a" => 0.1, "b" => 0.9}}
      ]
    }

    eig = EIG.eig(@beliefs, action)
    assert eig > 0.1 and eig < 1.0
  end

  test "posterior/3 updates beliefs toward the indicated claim" do
    action = %{
      observations: [
        %{id: :says_a, likelihoods: %{"a" => 0.9, "b" => 0.1}},
        %{id: :says_b, likelihoods: %{"a" => 0.1, "b" => 0.9}}
      ]
    }

    assert {:ok, post} = EIG.posterior(@beliefs, action, :says_a)
    assert post["a"] > 0.8
    assert_in_delta post["a"] + post["b"], 1.0, 1.0e-9
    assert {:error, :unobservable} = EIG.posterior(@beliefs, action, :nope)
  end

  test "rejection filtering drops a falsified claim and renormalizes" do
    beliefs = %{"a" => 0.4, "b" => 0.4, "c" => 0.2}
    # One observation that claim b essentially rules out.
    history = [%{"a" => 0.9, "b" => 0.0, "c" => 0.5}]

    {kept, dropped} = EIG.reject(beliefs, history)
    assert dropped == ["b"]
    refute Map.has_key?(kept, "b")
    assert_in_delta Enum.sum(Map.values(kept)), 1.0, 1.0e-9
    assert kept["a"] > kept["c"]
  end

  test "rejection filtering uses the FULL history (product of likelihoods)" do
    beliefs = %{"a" => 0.5, "b" => 0.5}
    # Each observation alone leaves b above 0.01; together they falsify it.
    history = [%{"a" => 1.0, "b" => 0.09}, %{"a" => 1.0, "b" => 0.09}]
    {kept, dropped} = EIG.reject(beliefs, history, 0.01)
    assert dropped == ["b"]
    assert kept == %{"a" => 1.0}
  end

  test "reject/3 never annihilates the competing set" do
    beliefs = %{"a" => 0.5, "b" => 0.5}
    {kept, dropped} = EIG.reject(beliefs, [%{"a" => 0.0, "b" => 0.0}])
    assert dropped == []
    assert kept == beliefs
  end
end
