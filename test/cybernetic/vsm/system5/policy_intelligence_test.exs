defmodule Cybernetic.VSM.System5.PolicyIntelligenceTest do
  use ExUnit.Case, async: false
  alias Cybernetic.VSM.System5.PolicyIntelligence

  @moduletag :integration

  describe "Policy Intelligence Engine" do
    setup do
      # PolicyIntelligence needs the S5 Policy process, which since
      # Phase 3 delegates storage to the Policy Pipeline. Start
      # whatever is missing as supervised per-test instances (the
      # pattern the Phase 3 pipeline tests use); all three are
      # plain GenServers and start brokerless.
      if Process.whereis(Cybernetic.Intelligence.Policy.Pipeline) == nil do
        start_supervised!(Cybernetic.Intelligence.Policy.Pipeline)
      end

      if Process.whereis(Cybernetic.VSM.System5.Policy) == nil do
        start_supervised!(Cybernetic.VSM.System5.Policy)
      end

      pid =
        case Process.whereis(PolicyIntelligence) do
          nil -> start_supervised!(PolicyIntelligence)
          pid -> pid
        end

      {:ok, policy_intelligence: pid}
    end

    test "analyzes policy evolution patterns", context do
      policy_id = "test_policy_001"

      context = %{
        domain: "operational_efficiency",
        last_review: "2024-01-15",
        performance_metrics: %{
          compliance_rate: 0.95,
          effectiveness_score: 0.82
        }
      }

      assert {:ok, analysis} = PolicyIntelligence.analyze_policy_evolution(policy_id, context)
      assert Map.has_key?(analysis, :summary)
      assert Map.has_key?(analysis, :recommendations)
      assert is_list(analysis.recommendations)
    end

    test "provides governance recommendations", context do
      proposed_policy = %{
        "id" => "new_security_policy",
        "type" => "security",
        "scope" => "cross_system",
        "authority_level" => "high",
        "requirements" => ["encryption", "access_control", "audit_logging"]
      }

      current_policies = [
        %{"id" => "existing_auth_policy", "type" => "security", "scope" => "s1_operations"},
        %{"id" => "data_policy", "type" => "data_governance", "scope" => "enterprise"}
      ]

      assert {:ok, recommendations} =
               PolicyIntelligence.recommend_governance(proposed_policy, current_policies)

      assert Map.has_key?(recommendations, :summary)
      assert Map.has_key?(recommendations, :approval_status)
    end

    test "evolves meta-policies based on system performance", context do
      system_metrics = %{
        s1_performance: %{cpu: 0.75, memory: 0.60, throughput: 1250},
        s2_coordination: %{conflicts: 3, resolutions: 15, efficiency: 0.83},
        s3_control: %{interventions: 8, success_rate: 0.91},
        s4_intelligence: %{analyses: 42, accuracy: 0.88},
        s5_policy: %{updates: 5, compliance: 0.94}
      }

      historical_data = %{
        trends: %{
          performance_improving: true,
          stability_increasing: true,
          complexity_growing: false
        },
        period: "last_30_days"
      }

      assert {:ok, evolution_result} =
               PolicyIntelligence.evolve_meta_policies(system_metrics, historical_data)

      assert Map.has_key?(evolution_result, :evolved_policies) or
               Map.has_key?(evolution_result, :adaptation_reason)
    end

    test "assesses policy alignment across VSM systems", context do
      policies_by_system = %{
        s1: [
          %{"id" => "ops_sla", "type" => "performance", "targets" => ["99.9% uptime"]},
          %{"id" => "worker_config", "type" => "resource", "limits" => ["8GB memory"]}
        ],
        s2: [
          %{
            "id" => "coordination_rules",
            "type" => "workflow",
            "priorities" => ["customer_first"]
          },
          %{"id" => "resource_allocation", "type" => "resource", "algorithm" => "weighted_fair"}
        ],
        s3: [
          %{"id" => "monitoring_policy", "type" => "oversight", "thresholds" => ["cpu > 80%"]},
          %{"id" => "intervention_rules", "type" => "control", "escalation" => ["auto_scale"]}
        ],
        s4: [
          %{
            "id" => "learning_policy",
            "type" => "intelligence",
            "models" => ["trend_analysis"]
          },
          %{"id" => "prediction_rules", "type" => "forecasting", "horizon" => "24h"}
        ],
        s5: [
          %{"id" => "governance_framework", "type" => "meta", "version" => "2.1"},
          %{"id" => "identity_policy", "type" => "organizational", "values" => ["innovation"]}
        ]
      }

      assert {:ok, alignment_report} =
               PolicyIntelligence.assess_system_alignment(policies_by_system)

      assert Map.has_key?(alignment_report, :alignment_score)
      assert is_number(alignment_report.alignment_score)
      assert alignment_report.alignment_score >= 0.0
      assert alignment_report.alignment_score <= 1.0
    end

    test "handles missing Claude provider gracefully", context do
      # Test fallback behavior when Claude is not available
      policy_id = "fallback_test_policy"
      context = %{test: "fallback_mode"}

      # This should still work with fallback implementations
      assert {:ok, analysis} = PolicyIntelligence.analyze_policy_evolution(policy_id, context)
      assert Map.has_key?(analysis, :summary)
    end

    test "generates appropriate telemetry events", context do
      # Test that telemetry events are properly emitted
      test_pid = self()

      :telemetry.attach_many(
        "policy_intelligence_test",
        [
          [:cybernetic, :s5, :policy_intelligence, :analysis],
          [:cybernetic, :s5, :policy_intelligence, :governance],
          [:cybernetic, :s5, :policy_intelligence, :meta_evolution],
          [:cybernetic, :s5, :policy_intelligence, :alignment]
        ],
        fn event, measurements, metadata, _config ->
          send(test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        nil
      )

      # Trigger each type of analysis
      PolicyIntelligence.analyze_policy_evolution("telemetry_test", %{})

      # Verify telemetry events were emitted
      assert_receive {:telemetry_event, [:cybernetic, :s5, :policy_intelligence, :analysis],
                      %{count: 1}, %{type: :evolution}},
                     1000

      :telemetry.detach("policy_intelligence_test")
    end
  end

  describe "Policy Intelligence Integration" do
    setup do
      # Same contract as the engine describe above: Policy (backed
      # by the Phase 3 Pipeline) and PolicyIntelligence are started
      # as supervised per-test instances when the application did
      # not boot them; all are plain GenServers, brokerless.
      if Process.whereis(Cybernetic.Intelligence.Policy.Pipeline) == nil do
        start_supervised!(Cybernetic.Intelligence.Policy.Pipeline)
      end

      policy_pid =
        case Process.whereis(Cybernetic.VSM.System5.Policy) do
          nil -> start_supervised!(Cybernetic.VSM.System5.Policy)
          pid -> pid
        end

      pi_pid =
        case Process.whereis(PolicyIntelligence) do
          nil -> start_supervised!(PolicyIntelligence)
          pid -> pid
        end

      {:ok, policy: policy_pid, policy_intelligence: pi_pid}
    end

    test "integrates with existing S5 Policy system", context do
      # Test integration points with the existing Policy module
      policy_data = %{
        "type" => "integration_test",
        "description" => "Test policy for integration verification",
        "rules" => ["rule1", "rule2"]
      }

      # This tests that we can work with the existing policy system
      assert {:ok, _} =
               Cybernetic.VSM.System5.Policy.put_policy("integration_test", policy_data)

      # And that our intelligence engine can analyze it
      assert {:ok, analysis} =
               PolicyIntelligence.analyze_policy_evolution("integration_test", %{})

      assert Map.has_key?(analysis, :summary)
    end
  end
end
