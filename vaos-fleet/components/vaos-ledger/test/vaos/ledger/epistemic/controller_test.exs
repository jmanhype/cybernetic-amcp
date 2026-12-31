defmodule Vaos.Ledger.Epistemic.ControllerTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{Controller, Ledger}

  setup do
    if pid = GenServer.whereis(Ledger) do
      GenServer.stop(pid)
    end

    path = Path.join(System.tmp_dir!(), "ctrl_test_#{:rand.uniform(999_999)}.json")
    {:ok, _pid} = Ledger.start_link(path: path)

    on_exit(fn ->
      try do
        if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      File.rm(path)
    end)

    %{path: path}
  end

  describe "decide/2" do
    test "returns bootstrap decision when no claims exist" do
      decision = Controller.decide(Ledger)
      assert decision.queue_state == "bootstrap"
      assert decision.primary_action.action_type == :propose_hypothesis
    end

    test "returns analysis decision when claims exist but no proposals" do
      Ledger.add_claim(title: "T", statement: "S")
      decision = Controller.decide(Ledger)
      # Should not be bootstrap since claims exist
      assert decision.queue_state != "bootstrap"
      assert decision.primary_action != nil
    end

    test "returns ranked proposals when claims have evidence" do
      claim = Ledger.add_claim(title: "T", statement: "S", novelty: 0.8, falsifiability: 0.7)

      Ledger.add_evidence(
        claim_id: claim.id,
        summary: "E",
        direction: :support,
        strength: 0.7,
        confidence: 0.6
      )

      Ledger.add_assumption(claim_id: claim.id, text: "A", risk: 0.8)

      decision = Controller.decide(Ledger)
      assert decision.primary_action != nil
      assert decision.primary_action.claim_id == claim.id
      assert is_binary(decision.summary)
    end

    test "respects backlog_limit option" do
      claim = Ledger.add_claim(title: "T", statement: "S", novelty: 0.9, falsifiability: 0.9)

      Ledger.add_evidence(
        claim_id: claim.id,
        summary: "E",
        direction: :support,
        strength: 0.8,
        confidence: 0.7
      )

      Ledger.add_assumption(claim_id: claim.id, text: "A", risk: 0.9)
      Ledger.add_attack(claim_id: claim.id, description: "Att", severity: 0.8)

      decision = Controller.decide(Ledger, backlog_limit: 2)
      assert length(decision.backlog) <= 2
    end
  end
end

defmodule Vaos.Ledger.Epistemic.ControllerDepthTest do
  @moduledoc "Item 24: Controller depth — history feedback, bootstrap, backlog, mode hint."
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{Controller, Ledger, Models}

  setup do
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    path = Path.join(System.tmp_dir!(), "ctrl_depth_#{:rand.uniform(999_999)}.json")
    {:ok, _} = Ledger.start_link(path: path)

    on_exit(fn ->
      # Guarded like ledger_test.exs: the server may already be gone.
      try do
        if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      File.rm(path)
    end)

    :ok
  end

  defp rich_claim(title \\ "T") do
    claim = Ledger.add_claim(title: title, statement: "S", novelty: 0.9, falsifiability: 0.9)

    Ledger.add_evidence(
      claim_id: claim.id,
      summary: "E",
      direction: :support,
      strength: 0.8,
      confidence: 0.7
    )

    Ledger.add_assumption(claim_id: claim.id, text: "A", risk: 0.9)
    Ledger.add_attack(claim_id: claim.id, description: "Att", severity: 0.8)
    claim
  end

  defp find(decision, claim_id, action_type) do
    Enum.find([decision.primary_action | decision.backlog], fn p ->
      p.claim_id == claim_id and p.action_type == action_type
    end)
  end

  defp record_execution(claim, action_type, attrs) do
    Ledger.record_execution(
      Keyword.merge(
        [
          claim_id: claim.id,
          claim_title: claim.title,
          action_type: action_type,
          executor: :manual,
          mode: "experiment",
          notes: "n",
          runtime_seconds: 0.0,
          cost_estimate_usd: 0.0
        ],
        attrs
      )
    )
  end

  test "bootstrap honours mode_hint and carries full proposal fields" do
    decision = Controller.decide(Ledger, mode_hint: "deep_research")
    assert decision.queue_state == "bootstrap"
    assert decision.primary_action.mode == "deep_research"
    assert decision.primary_action.expected_information_gain == 1.0
    assert decision.primary_action.command_hint =~ "Register a target"
    assert decision.backlog == []
  end

  # NOTE (item 24 discrepancy): there is no public API path to an
  # archived claim — Ledger's add_claim handler whitelists its attrs
  # and silently drops :status (ledger.ex is owned by another
  # workstream; see ws-c.md integration notes). Controller/Policy
  # archived filtering is therefore exercised only via persisted
  # files and is not covered here.
  test "a bare claim still yields an exploration decision" do
    claim = Ledger.add_claim(title: "Bare", statement: "S")
    decision = Controller.decide(Ledger)
    assert decision.queue_state == "exploration"
    assert decision.primary_action.claim_id == claim.id
    assert decision.primary_action.action_type == :run_experiment
  end

  test "decision summary and queue state are populated for a single claim" do
    rich_claim("Solo")
    decision = Controller.decide(Ledger)
    assert decision.summary =~ "1 active claims tracked"
    assert is_binary(decision.queue_state) and decision.queue_state != ""
  end

  test "pending decision discounts the matching action by 0.75" do
    claim = rich_claim()
    before_p = find(Controller.decide(Ledger), claim.id, :run_experiment)

    Ledger.record_decision(%Models.ActionProposal{
      claim_id: claim.id,
      claim_title: claim.title,
      action_type: :run_experiment,
      expected_information_gain: 0.8,
      priority: "now",
      reason: "r",
      executor: :manual,
      mode: "ml_research",
      stage: "exploration",
      command_hint: ""
    })

    after_p = find(Controller.decide(Ledger), claim.id, :run_experiment)

    assert_in_delta after_p.expected_information_gain,
                    before_p.expected_information_gain * 0.75,
                    1.0e-6

    assert after_p.reason =~ "already queued or in flight"
  end

  test "running execution also discounts as queued/in-flight" do
    claim = rich_claim()
    before_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    record_execution(claim, :run_experiment, status: :running)
    after_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    assert after_p.expected_information_gain < before_p.expected_information_gain
    assert after_p.reason =~ "already queued or in flight"
  end

  test "failed execution discounts and explains itself" do
    claim = rich_claim()
    before_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    record_execution(claim, :run_experiment, status: :failed)
    after_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    assert after_p.expected_information_gain < before_p.expected_information_gain
    assert after_p.reason =~ "failed 1 time(s)"
  end

  test "failed executions report burned runtime and cost" do
    claim = rich_claim()

    record_execution(claim, :run_experiment,
      status: :failed,
      runtime_seconds: 900.0,
      cost_estimate_usd: 2.50
    )

    p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    assert p.reason =~ "burned about 900.0s and $2.50"
  end

  test "repeated failures discount more than a single failure" do
    claim = rich_claim()
    record_execution(claim, :run_experiment, status: :failed)
    once = find(Controller.decide(Ledger), claim.id, :run_experiment)
    record_execution(claim, :run_experiment, status: :failed)
    twice = find(Controller.decide(Ledger), claim.id, :run_experiment)
    assert twice.expected_information_gain < once.expected_information_gain
  end

  test "succeeded repeatable action is slightly discounted (factor 0.92 without quality)" do
    claim = rich_claim()
    before_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    record_execution(claim, :run_experiment, status: :succeeded)
    after_p = find(Controller.decide(Ledger), claim.id, :run_experiment)

    assert_in_delta after_p.expected_information_gain,
                    before_p.expected_information_gain * 0.92,
                    1.0e-6

    assert after_p.reason =~ "slightly discounting a repeated successful action"
  end

  test "succeeded action with perfect artifact quality is discounted by 0.82" do
    claim = rich_claim()
    before_p = find(Controller.decide(Ledger), claim.id, :run_experiment)
    record_execution(claim, :run_experiment, status: :succeeded, artifact_quality: 1.0)
    after_p = find(Controller.decide(Ledger), claim.id, :run_experiment)

    assert_in_delta after_p.expected_information_gain,
                    before_p.expected_information_gain * 0.82,
                    1.0e-6
  end

  test "succeeded triage_attack gets the critique-specific reason" do
    claim = rich_claim()
    record_execution(claim, :triage_attack, status: :succeeded)
    p = find(Controller.decide(Ledger), claim.id, :triage_attack)
    assert p.reason =~ "critique work already completed recently"
  end

  test "backlog_limit is respected across many claims" do
    rich_claim("One")
    rich_claim("Two")
    rich_claim("Three")
    decision = Controller.decide(Ledger, backlog_limit: 1)
    assert length(decision.backlog) <= 1
    assert decision.primary_action != nil
  end

  test "primary action is the highest-gain proposal returned" do
    rich_claim("One")
    rich_claim("Two")
    decision = Controller.decide(Ledger)
    gains = Enum.map(decision.backlog, & &1.expected_information_gain)
    assert Enum.all?(gains, &(&1 <= decision.primary_action.expected_information_gain))
  end

  test "summary counts active claims" do
    rich_claim("One")
    rich_claim("Two")
    rich_claim("Three")
    decision = Controller.decide(Ledger)
    assert decision.summary =~ "3 active claims tracked"
  end
end
