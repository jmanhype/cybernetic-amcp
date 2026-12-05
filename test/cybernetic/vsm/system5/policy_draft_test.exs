defmodule Cybernetic.VSM.System5.PolicyDraftTest do
  @moduledoc """
  Q-09 (Q09-DESIGN-V2) converter bars for `PolicyDraft.from_finding/1`:

  - a Policy Gap finding registers exactly one `:proposal` draft:
    compiled byte-identical to the finding's proposal, author
    `"review_loop"`, provenance naming the finding and carrying
    the judge output verbatim;
  - refusal by construction (VG1): the sketch is not in the
    evaluation table, `evaluate_version/4` answers
    `{:error, :not_evaluable}`, a shadow pass records no
    `:policy_shadow_verdict` for it (a control `:access` artifact
    in the same pass does earn one), and `:shadow → :active` is
    refused at floor 1;
  - the guard (VG2): Pipeline down returns
    `{:error, :pipeline_unavailable}` and the caller survives;
  - the judge is provenance, not a veto (§6): approving,
    conflicted, unavailable, and error judge outcomes all draft;
  - the id alphabet (VG6): hostile producer input is sanitised
    into the stated alphabet; an unsanitisable segment skips.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.System5.MessageHandler
  alias Cybernetic.VSM.System5.Policy
  alias Cybernetic.VSM.System5.PolicyDraft

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "policy-draft-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)
    restart(Pipeline)
    start_if_needed(Policy)

    on_exit(fn ->
      stop_if_running(Policy)
      stop_if_running(Pipeline)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "registers a :proposal draft: verbatim compiled, review_loop author, full provenance" do
    finding = gap_finding()

    assert {:ok, %{artifact_id: id, version: 1}} = PolicyDraft.from_finding(finding)
    assert {:ok, ^id} = PolicyDraft.artifact_id(finding)
    assert id =~ ~r/\Areview-loop\/[a-z0-9._-]+-[a-z0-9._-]+\z/

    assert {:ok, artifact} = Pipeline.get_artifact(id, 1)
    assert artifact.kind == :proposal
    assert artifact.status == :draft
    assert artifact.author == "review_loop"
    assert artifact.compiled == finding.proposal

    provenance = artifact.provenance
    assert provenance["form"] == "proposal_sketch"
    assert provenance["created_by"] == "review_loop"
    assert provenance["finding_seq"] == finding.seq
    assert provenance["finding_id"] == finding.finding_id
    assert provenance["finding_category"] == "Policy Gap"
    assert provenance["evidence_seq_from"] == finding.evidence.seq_from
    assert provenance["evidence_seq_to"] == finding.evidence.seq_to
    assert provenance["judge"] == finding.evidence.judge

    # Born draft: nothing active, nothing evaluable.
    assert {:error, _} = Pipeline.get_active_version(id)
    assert Pipeline.artifacts(status: :active) == []
  end

  test "refusal by construction: not in the evaluation table, not evaluable, no verdicts, no activation" do
    finding = gap_finding()
    assert {:ok, %{artifact_id: id, version: 1}} = PolicyDraft.from_finding(finding)

    # Never inserted into the evaluation table.
    assert :ets.lookup(:policy_pipeline_policies, {id, 1}) == []
    assert {:error, :not_evaluable} = Pipeline.evaluate_version(id, 1, eval_context())
    assert {:error, :policy_not_found} = Pipeline.evaluate(id, eval_context())

    # Control: a real :access artifact in :shadow earns verdicts
    # in the same shadow pass the sketch is exposed to.
    control = "control-#{System.unique_integer([:positive])}"
    assert {:ok, 1} = Pipeline.register(control, "allow")
    assert :ok = Pipeline.set_status(control, :shadow)
    assert :ok = Pipeline.set_status(id, :shadow)

    assert :ok =
             MessageHandler.handle_message(
               "permission_request",
               %{
                 "user_id" => "u1",
                 "roles" => ["admin"],
                 "action" => "read",
                 "resource" => "doc"
               },
               %{}
             )

    verdicts = await_entries("policy_shadow_verdict")
    assert Enum.any?(verdicts, &(&1["payload"]["artifact_id"] == control))
    refute Enum.any?(verdicts, &(&1["payload"]["artifact_id"] == id))

    # Floor 1 can never be satisfied: activation is refused.
    assert {:error, reasons} = Pipeline.set_status(id, :active)
    assert :no_shadow_verdicts in List.wrap(reasons)
    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(id, 1)
  end

  test "Pipeline down: {:error, :pipeline_unavailable} and the caller survives" do
    stop_if_running(Pipeline)
    assert Process.whereis(Pipeline) == nil

    assert {:error, :pipeline_unavailable} = PolicyDraft.from_finding(gap_finding())
    assert Process.alive?(self())
  end

  test "wrong category, missing proposal, and unrecorded findings are refused" do
    assert {:error, :not_a_policy_gap} =
             PolicyDraft.from_finding(%{category: "SOP Inefficiency"})

    assert {:error, :not_a_policy_gap} = PolicyDraft.from_finding(%{category: "Policy Gap"})

    assert {:error, :unrecorded_finding} =
             PolicyDraft.from_finding(gap_finding(%{seq: nil}))

    assert {:error, :unrecorded_finding} =
             PolicyDraft.from_finding(gap_finding(%{finding_id: nil}))
  end

  test "judge outcome never gates drafting; the outcome rides in provenance verbatim" do
    judges = [
      %{path: "policy_intelligence", conflicts: [], overlaps: [], approval_status: :approved},
      %{
        path: "policy_intelligence",
        conflicts: [%{rule: "no_conflicting_authority"}],
        overlaps: [],
        approval_status: :rejected
      },
      %{path: "unavailable", conflicts: [], overlaps: []},
      %{path: "error", error: "judge call failed", conflicts: [], overlaps: []}
    ]

    for {judge, n} <- Enum.with_index(judges) do
      finding =
        gap_finding(%{
          evidence:
            Map.merge(gap_finding().evidence, %{
              judge: judge,
              budget_key: "key-#{n}"
            })
        })

      assert {:ok, %{artifact_id: id, version: 1}} = PolicyDraft.from_finding(finding)
      assert {:ok, artifact} = Pipeline.get_artifact(id, 1)
      assert artifact.provenance["judge"] == judge
    end
  end

  test "a recurrence registers version 2 of the same artifact id" do
    finding = gap_finding()

    assert {:ok, %{artifact_id: id, version: 1}} = PolicyDraft.from_finding(finding)
    assert {:ok, %{artifact_id: ^id, version: 2}} = PolicyDraft.from_finding(finding)
    assert {:ok, %{version: 2, kind: :proposal}} = Pipeline.get_artifact(id)
  end

  test "hostile budget_key is sanitised into the stated alphabet" do
    finding =
      gap_finding(%{
        evidence: Map.put(gap_finding().evidence, :budget_key, "A B:C/D")
      })

    assert {:ok, %{artifact_id: "review-loop/llm-a-b-c-d", version: 1}} =
             PolicyDraft.from_finding(finding)

    for artifact <- Pipeline.artifacts() do
      assert artifact.id =~ ~r/\Areview-loop\/[a-z0-9._-]+-[a-z0-9._-]+\z/
    end
  end

  test "an unsanitisable segment skips drafting instead of registering a mangled id" do
    finding =
      gap_finding(%{evidence: Map.put(gap_finding().evidence, :budget_key, "")})

    assert {:error, :unsanitisable_id} = PolicyDraft.artifact_id(finding)
    assert {:error, :unsanitisable_id} = PolicyDraft.from_finding(finding)
    assert Pipeline.artifacts() == []
  end

  ## Helpers

  defp gap_finding(overrides \\ %{}) do
    Map.merge(
      %{
        category: "Policy Gap",
        summary:
          "3 budget denials for :llm ({:llm, :s4}) with no covering policy in the active corpus",
        source: :deterministic,
        seq: 42,
        finding_id: "finding_1",
        evidence: %{
          seq_from: 10,
          seq_to: 12,
          count: 3,
          budget_key: "{:llm, :s4}",
          resource_type: ":llm",
          witnessed: "independently_witnessed",
          corpus_absent: true,
          judge: %{
            path: "policy_intelligence",
            conflicts: [],
            overlaps: [],
            approval_status: :approved
          }
        },
        proposal: %{
          "type" => "budget",
          "id" => "review-loop-proposal",
          "rules" => %{"llm" => "uncovered"}
        }
      },
      overrides
    )
  end

  defp eval_context do
    %{
      context: %{authenticated: true, roles: [:editor], user_id: "user_123"},
      resource: %{owner_id: "user_123", status: :draft},
      action: :edit,
      environment: %{}
    }
  end

  defp entries_of_type(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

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

  defp restart(module) do
    stop_if_running(module)
    {:ok, _pid} = module.start_link([])
    :ok
  end

  defp start_if_needed(module) do
    if Process.whereis(module) == nil do
      {:ok, _pid} = module.start_link([])
    end

    :ok
  end

  defp stop_if_running(module) do
    case Process.whereis(module) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid)
    end
  end
end
