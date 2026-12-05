defmodule Cybernetic.VSM.System5.ReviewCycleTest do
  @moduledoc """
  Phase 3 branch 3 (§2, WC G3/G6) special bars:

  - a seeded denial cluster produces a Policy Gap finding citing
    the correct seq range, source :deterministic (no LLM involved);
  - a full loop iteration over a seeded incident (recurring
    interventions, grouped by reason) produces exactly one draft
    SOP with provenance pointing at the finding's seq, and zero
    promotions — and a second iteration over the same window drafts
    nothing new;
  - PolicyIntelligence's detector output on a planted corpus
    conflict appears in the finding's evidence;
  - G3 end-to-end: a seeded S3 cache with a breached
    :resource_limit policy produces a :policy_violation entry
    naming the policy id, severity, and current/limit, a Compliance
    Breach finding citing that entry's seq, and an :intervention
    entry carrying reason + policy_id;
  - causality clusters whose window opens with a component restart
    are discounted (no New Risk finding).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.System3.ControlSupervisor
  alias Cybernetic.VSM.System5.PolicyIntelligence
  alias Cybernetic.VSM.System5.ReviewCycle
  alias Cybernetic.VSM.System5.SOPEngine

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "review-cycle-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)
    start_if_needed(SOPEngine)
    start_if_needed(PolicyIntelligence)
    restart_review_cycle()

    on_exit(fn ->
      stop_if_running(ReviewCycle)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "denial cluster produces a Policy Gap finding citing the correct seq range" do
    for _ <- 1..3 do
      Log.record(:budget_denial, %{
        budget_key: "{:llm, :s4}",
        resource_type: ":llm",
        priority: :high,
        reason: "budget_exceeded"
      })
    end

    Log.record(:audit_cycle, %{note: "noise"})

    entries = Log.entries_between()
    denial_seqs = seqs_of(entries, "budget_denial")
    assert length(denial_seqs) == 3

    {:ok, report} = ReviewCycle.run_cycle(window())
    gaps = Enum.filter(report.findings, &(&1.category == "Policy Gap"))
    assert length(gaps) == 1
    [finding] = gaps

    assert finding.source == :deterministic
    assert finding.evidence.seq_from == Enum.min(denial_seqs)
    assert finding.evidence.seq_to == Enum.max(denial_seqs)
    assert finding.evidence.count == 3
    assert finding.evidence.corpus_absent == true

    # The finding is in the record, citing the same range.
    recorded = recorded_findings()
    assert length(recorded) == 1
    [entry] = recorded
    assert entry["payload"]["category"] == "Policy Gap"
    assert entry["payload"]["source"] == "deterministic"
    assert entry["payload"]["evidence"]["seq_from"] == Enum.min(denial_seqs)
    assert entry["payload"]["evidence"]["seq_to"] == Enum.max(denial_seqs)
    assert entry["seq"] == finding.seq
  end

  test "seeded incident: exactly one draft SOP, provenance at the finding's seq, zero promotions" do
    for n <- 1..3 do
      Log.record(:intervention, %{
        intervention_id: "iv_#{n}",
        action: "throttle_input",
        target: "system:1",
        outcome: "ok:throttled",
        reason: "policy_violation:resource_limit",
        policy_id: "p1"
      })
    end

    {:ok, report} = ReviewCycle.run_cycle(window())
    inefficiencies = Enum.filter(report.findings, &(&1.category == "SOP Inefficiency"))
    assert length(inefficiencies) == 1
    [finding] = inefficiencies

    assert finding.evidence.group == %{
             "kind" => "reason",
             "reason" => "policy_violation:resource_limit"
           }

    assert finding.evidence.count == 3

    assert length(report.drafts) == 1
    [sop_id] = report.drafts
    {:ok, sop} = SOPEngine.get(sop_id)
    assert sop["status"] == "draft"
    assert sop["provenance"]["created_by"] == "review_loop"
    assert sop["provenance"]["finding_seq"] == finding.seq
    assert sop["metadata"]["executable_steps"] == 0

    # The loop never promotes and never executes.
    assert {:error, :not_approved} = SOPEngine.execute(sop_id, %{})
    assert entries_of_type("sop_mode_changed") == []

    # A second iteration over the same window drafts nothing new.
    {:ok, report2} = ReviewCycle.run_cycle(window())
    assert report2.drafts == []
  end

  test "planted corpus conflict appears in the finding's evidence via the judge" do
    for _ <- 1..3 do
      Log.record(:budget_denial, %{
        budget_key: "{:llm, :s4}",
        resource_type: ":llm",
        priority: :high,
        reason: "budget_exceeded"
      })
    end

    corpus = [%{"id" => "corp-budget", "type" => "budget", "rules" => %{"llm" => 50}}]

    {:ok, report} = ReviewCycle.run_cycle(window(corpus: corpus))
    [finding] = Enum.filter(report.findings, &(&1.category == "Policy Gap"))

    judge = finding.evidence.judge
    assert judge.path == "policy_intelligence"
    assert judge.conflicts != []
    assert Enum.any?(judge.conflicts, fn c -> c.rule == "no_conflicting_authority" end)

    # And it survives into the recorded entry.
    [entry] = recorded_findings()
    recorded_judge = entry["payload"]["evidence"]["judge"]
    assert recorded_judge["conflicts"] != []
    assert entry["payload"]["corpus_versions"] == ["corp-budget"]
  end

  test "causality cluster preceded by a restart is discounted" do
    Log.record(:component_restart, %{target: "system:1", outcome: "ok:restarted"})

    for _ <- 1..2 do
      Log.record(:causality_violation, %{component: "s1", detail: "clock regression"})
    end

    {:ok, report} = ReviewCycle.run_cycle(window())
    assert Enum.filter(report.findings, &(&1.category == "New Risk Identified")) == []
  end

  test "causality cluster with no preceding restart is a New Risk finding" do
    for _ <- 1..2 do
      Log.record(:causality_violation, %{component: "s2", detail: "clock regression"})
    end

    {:ok, report} = ReviewCycle.run_cycle(window())
    risks = Enum.filter(report.findings, &(&1.category == "New Risk Identified"))
    assert length(risks) == 1
    assert hd(risks).evidence.kind == "causality_violation"
    assert hd(risks).evidence.count == 2
  end

  describe "policy drafting arm (Q-09)" do
    setup do
      restart_pipeline()
      on_exit(fn -> stop_if_running(Pipeline) end)
      :ok
    end

    test "denial cluster drafts exactly one :proposal artifact; the log chain binds it to the finding" do
      seed_denials()

      {:ok, report} = ReviewCycle.run_cycle(window())
      [finding] = Enum.filter(report.findings, &(&1.category == "Policy Gap"))

      assert length(report.policy_drafts) == 1
      [entry] = report.policy_drafts
      assert entry.status == :drafted
      assert entry.finding_id == finding.finding_id
      assert entry.version == 1
      artifact_id = entry.artifact_id

      assert {:ok, artifact} = Pipeline.get_artifact(artifact_id, 1)
      assert artifact.kind == :proposal
      assert artifact.status == :draft
      assert artifact.author == "review_loop"
      assert artifact.compiled == finding.proposal
      assert artifact.provenance["finding_seq"] == finding.seq
      assert artifact.provenance["judge"] == finding.evidence.judge

      # Zero promotions: the active set is unchanged.
      assert Pipeline.artifacts(status: :active) == []
      assert {:error, _} = Pipeline.get_active_version(artifact_id)

      # Log chain (VG4): the recorded finding's proposal is
      # byte-equal to the registered artifact's compiled body.
      [finding_entry] = recorded_findings()

      artifact_entries =
        await_entries("policy_artifact")
        |> Enum.filter(&(&1["payload"]["id"] == artifact_id))

      assert length(artifact_entries) == 1
      [artifact_entry] = artifact_entries
      assert finding_entry["payload"]["proposal"] == artifact_entry["payload"]["compiled"]
      assert finding_entry["payload"]["proposal"] == finding.proposal
    end

    test "dedup: a second cycle over the same window drafts nothing new; a new window versions the same id" do
      seed_denials()

      {:ok, report} = ReviewCycle.run_cycle(window())
      assert [%{status: :drafted, version: 1, artifact_id: artifact_id}] = report.policy_drafts

      {:ok, report2} = ReviewCycle.run_cycle(window())
      assert [%{status: :skipped, reason: :already_drafted}] = report2.policy_drafts
      assert {:error, :not_found} = Pipeline.get_artifact(artifact_id, 2)

      seed_denials()
      {:ok, report3} = ReviewCycle.run_cycle(window())
      assert [%{status: :drafted, version: 2, artifact_id: ^artifact_id}] = report3.policy_drafts
      assert {:ok, %{version: 2, kind: :proposal}} = Pipeline.get_artifact(artifact_id, 2)
    end

    test "Pipeline stopped: cycle completes, findings recorded, skip reported, ReviewCycle keeps its pid" do
      seed_denials()
      pid = Process.whereis(ReviewCycle)
      stop_if_running(Pipeline)
      assert Process.whereis(Pipeline) == nil

      {:ok, report} = ReviewCycle.run_cycle(window())

      assert [%{status: :skipped, reason: :pipeline_unavailable}] = report.policy_drafts
      assert length(recorded_findings()) == 1
      assert Process.whereis(ReviewCycle) == pid
      assert Process.alive?(pid)
    end

    test "SOPEngine stopped: the SOP arm degrades to a skip and the cycle completes" do
      for n <- 1..3 do
        Log.record(:intervention, %{
          intervention_id: "iv_#{n}",
          action: "throttle_input",
          target: "system:1",
          outcome: "ok:throttled",
          reason: "policy_violation:resource_limit",
          policy_id: "p1"
        })
      end

      pid = Process.whereis(ReviewCycle)
      stop_if_running(SOPEngine)
      assert Process.whereis(SOPEngine) == nil

      {:ok, report} = ReviewCycle.run_cycle(window())

      assert report.drafts == []
      assert length(Enum.filter(report.findings, &(&1.category == "SOP Inefficiency"))) == 1
      assert length(recorded_findings()) == 1
      assert Process.whereis(ReviewCycle) == pid
      assert Process.alive?(pid)
    end

    test "a conflicted judge verdict still drafts, with the verdict in provenance" do
      seed_denials()
      corpus = [%{"id" => "corp-budget", "type" => "budget", "rules" => %{"llm" => 50}}]

      {:ok, report} = ReviewCycle.run_cycle(window(corpus: corpus))
      assert [%{status: :drafted, artifact_id: artifact_id}] = report.policy_drafts

      assert {:ok, artifact} = Pipeline.get_artifact(artifact_id, 1)
      assert artifact.provenance["judge"].path == "policy_intelligence"
      assert artifact.provenance["judge"].conflicts != []
    end

    test "an unavailable judge still drafts, with the unavailability in provenance" do
      seed_denials()
      stop_if_running(PolicyIntelligence)
      assert Process.whereis(PolicyIntelligence) == nil

      {:ok, report} = ReviewCycle.run_cycle(window())
      assert [%{status: :drafted, artifact_id: artifact_id}] = report.policy_drafts

      assert {:ok, artifact} = Pipeline.get_artifact(artifact_id, 1)
      assert artifact.provenance["judge"].path == "unavailable"
    end

    defp seed_denials do
      for _ <- 1..3 do
        Log.record(:budget_denial, %{
          budget_key: "{:llm, :s4}",
          resource_type: ":llm",
          priority: :high,
          reason: "budget_exceeded"
        })
      end
    end

    defp restart_pipeline do
      stop_if_running(Pipeline)
      {:ok, _pid} = Pipeline.start_link([])
      :ok
    end
  end

  describe "G3 seams end-to-end (ControlSupervisor)" do
    setup do
      if Process.whereis(Cybernetic.VSM.Supervisor) == nil do
        {:ok, _pid} =
          Supervisor.start_link([], strategy: :one_for_one, name: Cybernetic.VSM.Supervisor)
      end

      stop_if_running(ControlSupervisor)
      {:ok, _pid} = ControlSupervisor.start_link()
      on_exit(fn -> stop_if_running(ControlSupervisor) end)
      :ok
    end

    test "breached resource_limit policy: :policy_violation record, Compliance Breach finding, linked intervention" do
      assert :ok =
               ControlSupervisor.update_policy("breach_policy", %{
                 type: :resource_limit,
                 rules: %{max_cpu: 0.0001}
               })

      violations = await_entries("policy_violation")
      assert violations != []
      [first | _] = violations
      payload = first["payload"]
      assert payload["policy_id"] == "breach_policy"
      assert payload["policy_type"] == "resource_limit"
      assert payload["resource"] == "cpu"
      assert payload["severity"] == "critical"
      assert payload["limit"] == 0.0001
      assert payload["current"] > payload["limit"]

      interventions = await_entries("intervention")
      linked = Enum.filter(interventions, &(&1["payload"]["policy_id"] == "breach_policy"))
      assert linked != []
      assert hd(linked)["payload"]["reason"] == "policy_violation:resource_limit"

      {:ok, report} = ReviewCycle.run_cycle(window())
      breaches = Enum.filter(report.findings, &(&1.category == "Compliance Breach"))
      assert length(breaches) == 1
      [breach] = breaches
      assert breach.evidence.seq_from <= first["seq"]
      assert first["seq"] <= breach.evidence.seq_to
      assert "breach_policy" in breach.evidence.policy_ids
    end
  end

  ## Helpers

  defp window(extra \\ []) do
    from = DateTime.add(DateTime.utc_now(), -3600, :second)
    to = DateTime.add(DateTime.utc_now(), 60, :second)
    Keyword.merge([from: from, to: to], extra)
  end

  defp seqs_of(entries, type) do
    entries |> Enum.filter(&(&1["type"] == type)) |> Enum.map(& &1["seq"])
  end

  defp entries_of_type(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp recorded_findings, do: entries_of_type("policy_finding")

  defp await_entries(type, attempts \\ 40)
  defp await_entries(_type, 0), do: []

  defp await_entries(type, attempts) do
    case entries_of_type(type) do
      [] ->
        Process.sleep(50)
        await_entries(type, attempts - 1)

      entries ->
        entries
    end
  end

  defp fresh_log(dir) do
    stop_if_running(Log)
    {:ok, _pid} = Log.start_link(dir: dir)
    :ok
  end

  defp start_if_needed(module) do
    if Process.whereis(module) == nil do
      {:ok, _pid} = module.start_link([])
    end

    :ok
  end

  defp restart_review_cycle do
    stop_if_running(ReviewCycle)
    {:ok, _pid} = ReviewCycle.start_link(schedule: false)
    :ok
  end

  defp stop_if_running(module) do
    case Process.whereis(module) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid)
    end
  end
end
