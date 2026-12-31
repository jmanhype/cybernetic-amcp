defmodule Vaos.Ledger.Epistemic.ControllerInstanceTest do
  @moduledoc """
  Item 9: Controller/Policy must operate on the ledger instance they
  are given — never the default-named server.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{Controller, Ledger, Policy}

  @named :ws_c_named_ledger

  setup do
    # The default server must be ABSENT for these tests.
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    if pid = Process.whereis(@named), do: GenServer.stop(pid)
    :timer.sleep(20)

    path = Path.join(System.tmp_dir!(), "named_ledger_#{:rand.uniform(999_999)}.json")
    {:ok, _pid} = Ledger.start_link(path: path, name: @named)

    on_exit(fn ->
      if pid = Process.whereis(@named), do: GenServer.stop(pid)
      File.rm(path)
    end)

    %{path: path}
  end

  test "default server is absent in this test" do
    assert GenServer.whereis(Ledger) == nil
  end

  test "decide/2 reads claims from the named instance" do
    claim =
      Ledger.add_claim(
        [title: "Named Claim", statement: "S", novelty: 0.9, falsifiability: 0.9],
        @named
      )

    Ledger.add_evidence(
      [claim_id: claim.id, summary: "E", direction: :support, strength: 0.8, confidence: 0.7],
      @named
    )

    decision = Controller.decide(@named)
    assert decision.queue_state != "bootstrap"
    assert decision.primary_action.claim_id == claim.id
    assert decision.summary =~ "1 active claims"
  end

  test "decide/2 applies history feedback from the named instance" do
    claim =
      Ledger.add_claim(
        [title: "Named Claim", statement: "S", novelty: 0.9, falsifiability: 0.9],
        @named
      )

    before_decision = Controller.decide(@named)
    before = find_proposal(before_decision, claim.id, :run_experiment)

    Ledger.record_execution(
      [
        claim_id: claim.id,
        claim_title: claim.title,
        action_type: :run_experiment,
        executor: :manual,
        status: :failed,
        mode: "experiment",
        notes: "boom",
        runtime_seconds: 1.0,
        cost_estimate_usd: 0.0
      ],
      @named
    )

    after_decision = Controller.decide(@named)
    discounted = find_proposal(after_decision, claim.id, :run_experiment)
    assert discounted.expected_information_gain < before.expected_information_gain
    assert discounted.reason =~ "failed 1 time"
  end

  test "Policy.rank_actions/2 works against the named instance" do
    claim =
      Ledger.add_claim(
        [title: "Named Claim", statement: "S", novelty: 0.9, falsifiability: 0.9],
        @named
      )

    proposals = Policy.rank_actions(@named)
    assert Enum.any?(proposals, &(&1.claim_id == claim.id))
  end

  test "Policy.rank_actions/2 raises when called from inside the ledger process" do
    # Passing self() as the server exercises the guard directly: the
    # caller IS the process that would be called, which is exactly
    # the deadlock the rule exists to prevent.
    assert_raise ArgumentError, ~r/must not be called from inside the Ledger process/, fn ->
      Policy.rank_actions(self())
    end
  end

  defp find_proposal(decision, claim_id, action_type) do
    Enum.find([decision.primary_action | decision.backlog], fn p ->
      p.claim_id == claim_id and p.action_type == action_type
    end)
  end
end
