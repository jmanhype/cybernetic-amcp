defmodule Cybernetic.VSM.Node.ImprovementTest.Workload do
  @moduledoc "A contract-only workload for improvement-engine tests (no startable process)."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end

defmodule Cybernetic.VSM.Node.ImprovementTest.ScriptedWorker do
  @moduledoc "A scripted worker for the SDLC-path test: accepts and finishes immediately."

  def run(_mandate, _ctx), do: {:ok, %{kind: :scripted}}
end

defmodule Cybernetic.VSM.Node.ImprovementTest do
  @moduledoc """
  Pedram-route redesign, step 3 (spec
  `docs/PEDRAM-ROUTE-SPEC.md` §6 + §10): the improvement
  engine — a node's own organ that analyzes its recorded
  performance, generates typed improvements from a closed
  vocabulary, applies them through its own ChildS5, scores
  every application over a 3-cycle window, and rolls a
  declining application back to its exact before-image.

  The §6.6 proving bar, mapped:

  - **correction with measured effect** — "corrects a
    miscalibrated forecaster" (direct drive) and "corrects
    an over-provisioned envelope through the workload"
    (the SDLC cycle path);
  - **rollback within one window** — "rolls back a
    deliberately harmful forecast change" and the trial
    sub-node expiry path;
  - **vocabulary closure at the construction seam** —
    "the closed vocabulary";
  - **refusal symmetry** — "refuses what ChildS5 refuses":
    the cohesion ceiling, the sub-node commitments line,
    and the kind allowance, each with ChildS5's own
    refusal shape;
  - **kill test** — "leaves legacy children and
    engine-less behavior untouched": no organ on a legacy
    child, default parameters reproduce the pre-step-3
    forecast exactly, a benign SDLC node hears nothing
    from the engine.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Improvement
  alias Cybernetic.VSM.Node.Improvement.Change
  alias Cybernetic.VSM.Node.Spawner
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS4
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  alias Cybernetic.VSM.Node.ImprovementTest.ScriptedWorker
  alias Cybernetic.VSM.Node.ImprovementTest.Workload

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "improvement_test_#{suffix}")

    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({BeliefSet, node_id: "improvement-test"})
    :ok
  end

  # -- Helpers -------------------------------------------------

  defp scripted_feed(demands) do
    snapshots =
      demands
      |> Enum.with_index(1)
      |> Enum.map(fn {d, n} ->
        %{
          demand: d,
          quota_headroom: 0.9,
          items: [CycleGate.hint(%{id: "issue-#{n}", kind: :issue, number: n, labels: []})]
        }
      end)

    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end
  end

  defp node_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and
        (e["payload"]["child_id"] == node_id or e["payload"]["node_id"] == node_id)
    end)
  end

  defp spawn_records(parent_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == "subnode_spawned" and e["payload"]["parent_id"] == parent_id
    end)
  end

  defp wait_until(fun, attempts \\ 60)
  defp wait_until(_fun, 0), do: :timeout

  defp wait_until(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(100)
      wait_until(fun, attempts - 1)
    end
  end

  defp spawn_direct_node(node_id, opts \\ []) do
    config = %Config{
      node_id: node_id,
      parent_id: Keyword.get(opts, :parent_id, "root"),
      workload: Workload,
      purpose: "improvement test node #{node_id}",
      s3_budgets: Keyword.get(opts, :s3_budgets, %{}),
      worker_kinds: Keyword.get(opts, :worker_kinds),
      cohesion_ceiling: Keyword.get(opts, :cohesion_ceiling),
      cohesion_kinds: Keyword.get(opts, :cohesion_kinds),
      target: %{feed: Keyword.get(opts, :feed)}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
    config
  end

  defp organ(node_id), do: Supervisor.whereis(node_id, :improvement)
  defp s4(node_id), do: Supervisor.whereis(node_id, :s4)

  defp forecast(node_id) do
    assert {:ok, _forecast} = ChildS4.forecast(s4(node_id))
    :ok
  end

  defp envelope_of(node_id) do
    node_id |> Supervisor.whereis(:s5) |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  # -- §6.6: vocabulary closure at the construction seam -------

  describe "the closed vocabulary (§6.3)" do
    test "constructs every vocabulary item" do
      assert {:ok, %Change{type: :efficiency, key: :envelope}} =
               Improvement.new_change(:efficiency, :envelope, %{workers: 4})

      assert {:ok, %Change{type: :effectiveness, key: :history_window}} =
               Improvement.new_change(:effectiveness, :history_window, 4)

      assert {:ok, %Change{}} = Improvement.new_change(:effectiveness, :low_headroom, 0.3)
      assert {:ok, %Change{}} = Improvement.new_change(:effectiveness, :tighten_bias, -0.1)

      assert {:ok, %Change{}} =
               Improvement.new_change(:effectiveness, :kind_mix, %{issue: :coder, pr: :triage})

      assert {:ok, %Change{}} =
               Improvement.new_change(:potentiality, :kind_mix, %{issue: :reviewer})

      assert {:ok, %Change{}} = Improvement.new_change(:efficiency, :cycle_interval_ms, 60_000)

      assert {:ok, %Change{type: :potentiality, key: :trial_subnode}} =
               Improvement.new_change(:potentiality, :trial_subnode, %{
                 segment: "trial",
                 budgets: %{workers: 1, rate_limit: 10, memory_mb: 64},
                 trial_cycles: 3
               })
    end

    test "never-change keys are inexpressible, not merely refused" do
      for key <- [
            :gate_stack,
            :evidence_rules,
            :mandate_ceilings,
            :cohesion_ceiling,
            :purpose,
            :policies,
            :algedonic_thresholds,
            :vocabulary,
            :audit_record,
            :worker_kinds,
            :nonsense
          ] do
        assert {:error, :inexpressible} = Improvement.new_change(:efficiency, key, %{}),
               "expected #{inspect(key)} to be inexpressible"
      end
    end

    test "type/key mismatches and out-of-range values are inexpressible" do
      # A key under the wrong improvement type.
      assert {:error, :inexpressible} = Improvement.new_change(:efficiency, :history_window, 4)
      assert {:error, :inexpressible} = Improvement.new_change(:potentiality, :history_window, 4)
      assert {:error, :inexpressible} = Improvement.new_change(:effectiveness, :envelope, %{})
      assert {:error, :inexpressible} = Improvement.new_change(:bogus_type, :history_window, 4)

      # Out-of-range values.
      assert {:error, :inexpressible} = Improvement.new_change(:effectiveness, :history_window, 1)

      assert {:error, :inexpressible} =
               Improvement.new_change(:effectiveness, :history_window, 17)

      assert {:error, :inexpressible} =
               Improvement.new_change(:effectiveness, :low_headroom, 0.01)

      assert {:error, :inexpressible} = Improvement.new_change(:effectiveness, :low_headroom, 0.9)
      assert {:error, :inexpressible} = Improvement.new_change(:effectiveness, :tighten_bias, 0.5)

      assert {:error, :inexpressible} =
               Improvement.new_change(:efficiency, :cycle_interval_ms, 999)

      assert {:error, :inexpressible} =
               Improvement.new_change(:efficiency, :cycle_interval_ms, 3_600_001)

      # Envelope changes stay inside the bound vocabulary.
      assert {:error, :inexpressible} = Improvement.new_change(:efficiency, :envelope, %{})

      assert {:error, :inexpressible} =
               Improvement.new_change(:efficiency, :envelope, %{workers: 0})

      assert {:error, :inexpressible} =
               Improvement.new_change(:efficiency, :envelope, %{workers: 4, bogus: 1})

      # Kind mixes name known classes and known kinds only.
      assert {:error, :inexpressible} = Improvement.new_change(:effectiveness, :kind_mix, %{})

      assert {:error, :inexpressible} =
               Improvement.new_change(:effectiveness, :kind_mix, %{issue: :bogus_kind})

      assert {:error, :inexpressible} =
               Improvement.new_change(:effectiveness, :kind_mix, %{bogus_class: :triage})

      # Trial sub-nodes: one clean segment, positive budgets, a real expiry.
      assert {:error, :inexpressible} =
               Improvement.new_change(:potentiality, :trial_subnode, %{
                 segment: "two/segments",
                 budgets: %{workers: 1},
                 trial_cycles: 3
               })

      assert {:error, :inexpressible} =
               Improvement.new_change(:potentiality, :trial_subnode, %{
                 segment: "trial",
                 budgets: %{workers: 0},
                 trial_cycles: 3
               })

      assert {:error, :inexpressible} =
               Improvement.new_change(:potentiality, :trial_subnode, %{
                 segment: "trial",
                 budgets: %{workers: 1},
                 trial_cycles: 0
               })
    end
  end

  # -- §6.6: correction with measured effect -------------------

  describe "correction with measured effect" do
    test "corrects a miscalibrated forecaster and the window score proves it" do
      node_id = "imp/correction"
      # Quadratic demand: a long trend window averages the
      # slope and lags the curve (skill ~0.68 in simulation);
      # halving the window tracks it (window skill ~0.81).
      demands = Enum.map(1..16, &(&1 * &1))
      feed = scripted_feed(demands)

      # The unit is founded with a stale parameter: window 12.
      :ok = Beliefs.put_ns(node_id, "improvement:params", %{history_window: 12})
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 100})
      assert Improvement.read_params(config).history_window == 12

      applied_cycle =
        Enum.find_value(1..14, fn cycle ->
          forecast(node_id)
          assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)

          case node_entries(:improvement_applied, node_id) do
            [] -> nil
            [_applied] -> cycle
          end
        end)

      assert is_integer(applied_cycle), "the engine never applied its correction"

      assert [generated] = node_entries(:improvement_generated, node_id)
      assert generated["payload"]["type"] == "effectiveness"
      assert generated["payload"]["key"] == "history_window"

      assert [applied] = node_entries(:improvement_applied, node_id)
      assert applied["payload"]["before_image"]["history_window"] == 12
      assert applied["payload"]["after_image"]["history_window"] == 6
      assert applied["payload"]["baseline_score"] < 0.7
      improvement_id = applied["payload"]["improvement_id"]

      # Three more cycles close the scoring window.
      for cycle <- (applied_cycle + 1)..(applied_cycle + 3) do
        forecast(node_id)
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["improvement_id"] == improvement_id
      assert scored["payload"]["window_score"] > scored["payload"]["baseline_score"]
      assert [kept] = node_entries(:improvement_kept, node_id)
      assert kept["payload"]["improvement_id"] == improvement_id
      assert node_entries(:improvement_rolled_back, node_id) == []

      # Audit coordinates: one deterministic candidate id
      # across generated/applied/scored/kept, parent unknown
      # (no candidate derives from another), live grants.
      cand =
        Cybernetic.Audit.Coordinates.candidate_id(node_id, :effectiveness, :history_window, 6)

      for entry <- [generated, applied, scored, kept] do
        assert entry["payload"]["candidate_id"] == cand
        assert entry["payload"]["parent_candidate_id"] == "unknown"
        assert entry["payload"]["tool_grants"]["magg_management"] == "none"
      end

      # The correction is in force: the organ's parameters
      # and the pull-only read ChildS4 uses agree.
      assert Improvement.metrics(organ(node_id)).params.history_window == 6
      assert Improvement.read_params(config).history_window == 6

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "corrects an over-provisioned envelope through the SDLC cycle path" do
      node_id = "imp/sdlc-efficiency"

      snap = fn cycle ->
        items =
          for n <- 1..2,
              do:
                CycleGate.hint(%{
                  id: "item-#{cycle}-#{n}",
                  kind: :issue,
                  number: cycle * 10 + n,
                  labels: []
                })

        %{demand: 2, quota_headroom: 0.9, items: items}
      end

      # Each cycle draws twice (workload snapshot + S4 scan).
      snapshots = Enum.flat_map(1..8, fn c -> [snap.(c), snap.(c)] end)
      {:ok, feed_agent} = Agent.start_link(fn -> snapshots end)

      feed = fn ->
        Agent.get_and_update(feed_agent, fn
          [last] -> {{:ok, last}, [last]}
          [head | tail] -> {{:ok, head}, tail}
        end)
      end

      config = %Config{
        node_id: node_id,
        parent_id: "root",
        workload: SDLC,
        purpose: "improvement test sdlc efficiency",
        s3_budgets: %{workers: 10},
        target: %{
          repo: "test/sandbox",
          feed: feed,
          workers: %{triage: ScriptedWorker},
          admission: [enabled: true]
        }
      }

      assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
      workload = NodeSupervisor.whereis(node_id, :workload)

      # Six items over three cycles against a 10-worker
      # envelope: efficiency 6 / (3 x 10) = 0.2. The engine,
      # invoked by the workload at each cycle's close,
      # tightens the envelope to the measured need.
      for _ <- 1..3 do
        assert {:ok, _report} = SDLC.run_cycle(workload)
      end

      assert :ok =
               wait_until(fn -> node_entries(:improvement_applied, node_id) != [] end)

      assert [applied] = node_entries(:improvement_applied, node_id)
      assert applied["payload"]["type"] == "efficiency"
      assert applied["payload"]["key"] == "envelope"
      assert applied["payload"]["before_image"]["workers"] == 10
      assert applied["payload"]["after_image"]["workers"] == 2
      assert envelope_of(node_id).workers == 2

      # The window closes three cycles later: at the new
      # bound the same demand is served at efficiency 1.0.
      for _ <- 1..3 do
        assert {:ok, _report} = SDLC.run_cycle(workload)
      end

      assert :ok = wait_until(fn -> node_entries(:improvement_scored, node_id) != [] end)
      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["window_score"] > scored["payload"]["baseline_score"]
      assert [_kept] = node_entries(:improvement_kept, node_id)
      assert node_entries(:improvement_rolled_back, node_id) == []

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "moves the dispatch mix toward an unused granted kind (§6.3.3)" do
      node_id = "imp/mix-generation"
      config = spawn_direct_node(node_id, worker_kinds: [:triage, :coder])

      # Six accepted tasks, all triage: kind exploration
      # is 1 of 2 granted kinds, and with no forecasts the
      # potentiality score is that component alone (0.5).
      for n <- 1..6 do
        Log.record(:s1_task_accepted, %{node_id: node_id, item_id: "m-#{n}", kind: :triage})
      end

      assert {:ok, report} = Improvement.run_cycle(organ(node_id), 1)
      assert report.applied != []

      assert [applied] = node_entries(:improvement_applied, node_id)
      assert applied["payload"]["key"] == "kind_mix"
      assert applied["payload"]["after_image"]["kind_mix"]["issue"] == "coder"
      assert Improvement.read_params(config).kind_mix.issue == :coder

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- §6.6: rollback within one window -------------------------

  describe "rollback within one window" do
    test "rolls back a deliberately harmful forecast change to the exact before-image" do
      node_id = "imp/rollback"
      # A noisy ramp: the long window averages the noise
      # out (skill ~0.47); window 2 extrapolates each zig
      # and zag (window skill ~0.28 in simulation).
      demands = Enum.map(1..14, fn k -> 5 * k + 20 + if(rem(k, 2) == 1, do: 4, else: -4) end)
      feed = scripted_feed(demands)

      :ok = Beliefs.put_ns(node_id, "improvement:params", %{history_window: 16})
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 100})

      # Phase 1: eight forecasts build the baseline record.
      # The engine is not run — nothing is generated yet.
      for _ <- 1..8, do: forecast(node_id)

      # The deliberately bad improvement, planted through
      # the same apply seam the engine itself uses.
      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 2)
      assert {:ok, improvement_id} = Improvement.apply_candidate(organ(node_id), change, 8)

      assert [applied] = node_entries(:improvement_applied, node_id)
      assert applied["payload"]["improvement_id"] == improvement_id
      assert applied["payload"]["before_image"]["history_window"] == 16
      assert applied["payload"]["after_image"]["history_window"] == 2
      assert applied["payload"]["baseline_score"] > 0.3
      assert applied["payload"]["baseline_score"] < 0.6
      assert Improvement.read_params(config).history_window == 2

      # The window: three forecast + engine cycles.
      for cycle <- 9..11 do
        forecast(node_id)
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["window_score"] < scored["payload"]["baseline_score"]

      assert [rolled_back] = node_entries(:improvement_rolled_back, node_id)
      assert rolled_back["payload"]["improvement_id"] == improvement_id

      # The exact before-image is restored, in the belief
      # every reader pulls from and in the organ's state —
      # and the rollback's cooldown means the engine does
      # not immediately re-decide the same score.
      assert Improvement.read_params(config).history_window == 16
      assert Improvement.metrics(organ(node_id)).params.history_window == 16
      assert length(node_entries(:improvement_applied, node_id)) == 1

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "an expired trial sub-node is retired by the rollback path" do
      node_id = "imp/trial-expire"
      # Half the observed demand is beyond the envelope:
      # potentiality (demand representation) = 0.5 < 0.7,
      # read over four forecasts — the trial's evidence
      # floor.
      feed = scripted_feed([5, 50, 5, 50, 50, 50, 50])
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      for _ <- 1..4, do: forecast(node_id)
      assert {:ok, _report} = Improvement.run_cycle(organ(node_id), 4)

      assert [applied] = node_entries(:improvement_applied, node_id)
      assert applied["payload"]["key"] == "trial_subnode"
      sub_id = applied["payload"]["after_image"]["sub_node_id"]
      assert sub_id == node_id <> "/trial"
      assert Supervisor.whereis(sub_id, :s5) != nil

      # The window's demand stays unrepresented: the trial
      # is scored a decline and retired — an expired,
      # unadopted trial is a recorded outcome.
      for cycle <- 5..7 do
        forecast(node_id)
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [rolled_back] = node_entries(:improvement_rolled_back, node_id)
      assert rolled_back["payload"]["key"] == "trial_subnode"
      assert Supervisor.whereis(sub_id, :s5) == nil
      assert length(spawn_records(node_id)) == 1

      assert :ok = NodeSupervisor.retire_node(node_id)
      _ = config
    end

    test "a trial sub-node the window vindicates is adopted, not retired" do
      node_id = "imp/trial-adopt"
      feed = scripted_feed([5, 50, 5, 50, 5, 5, 5])
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      for _ <- 1..4, do: forecast(node_id)
      assert {:ok, _report} = Improvement.run_cycle(organ(node_id), 4)

      assert [applied] = node_entries(:improvement_applied, node_id)
      sub_id = applied["payload"]["after_image"]["sub_node_id"]

      # The window's demand falls back inside the envelope:
      # representation 1.0 against a 0.5 baseline — the
      # trial is kept and adopted as an ordinary sub-node.
      for cycle <- 5..7 do
        forecast(node_id)
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [kept] = node_entries(:improvement_kept, node_id)
      assert kept["payload"]["key"] == "trial_subnode"
      assert Supervisor.whereis(sub_id, :s5) != nil
      assert node_entries(:improvement_rolled_back, node_id) == []

      assert :ok = Spawner.retire_subnode(config, sub_id)
      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- §6.6: refusal symmetry -----------------------------------

  describe "refusal symmetry" do
    test "an envelope widening past the cohesion ceiling is refused in ChildS5's shape" do
      node_id = "imp/refuse-ceiling"
      # A legacy grant: no cohesion ceiling field, so the
      # founding envelope IS the ceiling — zero room.
      _config = spawn_direct_node(node_id, s3_budgets: %{workers: 3})

      {:ok, change} = Improvement.new_change(:efficiency, :envelope, %{workers: 9})

      assert {:error, :refused, :exceeds_cohesion_ceiling} =
               Improvement.apply_candidate(organ(node_id), change, 1)

      assert envelope_of(node_id).workers == 3
      assert [refused] = node_entries(:improvement_refused, node_id)
      assert refused["payload"]["reason"] == "exceeds_cohesion_ceiling"

      # The refusal is remembered: the same change is not
      # re-decided in this incarnation — the second ask is
      # answered from the fingerprint, and the record still
      # holds exactly the one refusal.
      assert {:error, :already_refused} = Improvement.apply_candidate(organ(node_id), change, 2)
      assert length(node_entries(:improvement_refused, node_id)) == 1

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "an envelope shrink below live sub-node commitments is refused :subnode_commitments" do
      node_id = "imp/refuse-commitments"
      config = spawn_direct_node(node_id, s3_budgets: %{workers: 10})

      sub = %Config{
        node_id: node_id <> "/sub",
        parent_id: node_id,
        workload: Workload,
        purpose: "improvement test sub-node",
        s3_budgets: %{workers: 6, rate_limit: 10, memory_mb: 64}
      }

      assert {:ok, _pid, _sub_id} = Spawner.spawn_subnode(config, sub)

      # Measured idleness: six completed cycles, six
      # accepted tasks, a 10-worker envelope — efficiency
      # 0.1, and the engine's candidate (workers -> 1)
      # crosses the live sub-node's committed 6. Calm
      # forecasts (demand well inside the envelope, no
      # calibrations) keep the other two scores silent.
      for cycle <- 1..6 do
        Log.record(:sdlc_cycle, %{node_id: node_id, cycle: cycle})
        Log.record(:s1_task_accepted, %{node_id: node_id, item_id: "p-#{cycle}", kind: :triage})

        Log.record(:s4_forecast, %{
          child_id: node_id,
          cycle: cycle,
          predicted_demand: 2,
          recommendation: :hold,
          demand: 2,
          quota_headroom: 0.9
        })
      end

      assert {:ok, report} = Improvement.run_cycle(organ(node_id), 7)
      assert report.applied == []

      assert [refused] = node_entries(:improvement_refused, node_id)
      assert refused["payload"]["reason"] == "subnode_commitments"
      assert refused["payload"]["key"] == "envelope"
      assert envelope_of(node_id).workers == 10

      assert :ok = Spawner.retire_subnode(config, sub.node_id)
      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "an improvement whose score has no baseline measurement is refused :unscorable" do
      node_id = "imp/refuse-unscorable"
      config = spawn_direct_node(node_id)

      # The node has recorded nothing: effectiveness has no
      # measurement, so the change — however well-formed,
      # and ChildS5 allows it — cannot be scored, and the
      # engine will not apply what it cannot score.
      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 4)

      assert {:error, :refused, :unscorable} =
               Improvement.apply_candidate(organ(node_id), change, 1)

      assert Improvement.read_params(config) == Improvement.default_params()
      assert [refused] = node_entries(:improvement_refused, node_id)
      assert refused["payload"]["reason"] == "unscorable"

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a kind mix naming a kind outside the allowance is refused" do
      node_id = "imp/refuse-mix"
      config = spawn_direct_node(node_id, worker_kinds: [:triage])

      {:ok, change} =
        Improvement.new_change(:effectiveness, :kind_mix, %{issue: :coder, pr: :triage})

      assert {:error, :refused, :exceeds_cohesion_ceiling} =
               Improvement.apply_candidate(organ(node_id), change, 1)

      # Nothing was written: the parameters are the defaults.
      assert Improvement.read_params(config).kind_mix == Improvement.default_params().kind_mix
      assert [refused] = node_entries(:improvement_refused, node_id)
      assert refused["payload"]["key"] == "kind_mix"

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- Persistence, unscored windows, kill test -----------------

  describe "persistence and the window's edge cases" do
    test "parameters resume on respawn and the forecaster honors them" do
      node_id = "imp/resume"
      feed = scripted_feed(List.duplicate(3, 8))
      config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      # A baseline measurement first: an improvement whose
      # score cannot be measured is refused :unscorable,
      # so the application below is built on three calm
      # forecasts (constant demand — forecast skill 1.0).
      for _ <- 1..3, do: forecast(node_id)

      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 4)
      assert {:ok, _id} = Improvement.apply_candidate(organ(node_id), change, 3)
      assert Improvement.read_params(config).history_window == 4

      assert :ok = NodeSupervisor.retire_node(node_id)

      # The open window is closed honestly at shutdown:
      # unscored, never silently a success. (Retirement is
      # requested before it is complete — poll for both
      # the record and the old tree's disappearance.)
      assert :ok =
               wait_until(fn -> node_entries(:improvement_unscored, node_id) != [] end)

      assert [unscored] = node_entries(:improvement_unscored, node_id)
      assert unscored["payload"]["reason"] == "incarnation_ended"
      assert :ok = wait_until(fn -> s4(node_id) == nil end)

      config2 = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})
      assert Improvement.metrics(organ(node_id)).params.history_window == 4

      # ChildS4's history is capped by the resumed window.
      for _ <- 1..6, do: forecast(node_id)
      history = ChildS4.metrics(s4(node_id)).history
      assert length(history) <= 4

      assert :ok = NodeSupervisor.retire_node(node_id)
      _ = config2
    end

    test "a crashed organ's unit restarts with its parameters restored" do
      node_id = "imp/crash"
      feed = scripted_feed(List.duplicate(3, 6))
      _config = spawn_direct_node(node_id, feed: feed, s3_budgets: %{workers: 10})

      for _ <- 1..3, do: forecast(node_id)

      {:ok, change} = Improvement.new_change(:effectiveness, :history_window, 4)
      assert {:ok, _id} = Improvement.apply_candidate(organ(node_id), change, 3)

      old_organ = organ(node_id)
      Process.exit(old_organ, :kill)

      assert :ok =
               wait_until(fn ->
                 case organ(node_id) do
                   nil -> false
                   pid -> pid != old_organ
                 end
               end)

      assert Improvement.metrics(organ(node_id)).params.history_window == 4
      forecast(node_id)

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  describe "kill test: units without the engine are untouched" do
    test "a legacy child has no improvement organ and no S4" do
      assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "imp legacy"})
      assert Supervisor.whereis(child_id, :improvement) == nil
      assert Supervisor.whereis(child_id, :s4) == nil
      assert Supervisor.whereis(child_id, :s5) != nil
      assert :ok = Supervisor.kill_child(child_id)
    end

    test "absent parameters reproduce the pre-step-3 forecast exactly" do
      node_id = "imp/defaults"
      feed = scripted_feed([2, 4, 7])
      _config = spawn_direct_node(node_id, feed: feed)

      # The default parameter block, stated once.
      assert Improvement.read_params_ns(node_id) == Improvement.default_params()

      forecast(node_id)
      forecast(node_id)
      forecast(node_id)

      metrics = ChildS4.metrics(s4(node_id))
      assert metrics.history == [2, 4, 7]
      # trend([2, 4, 7]) = 7 + (7 - 2) / 2 = 9.5 -> 10.
      assert metrics.pending_prediction.predicted == 10

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a benign SDLC node hears nothing from the engine" do
      node_id = "imp/sdlc-benign"
      feed = scripted_feed(List.duplicate(2, 8))

      config = %Config{
        node_id: node_id,
        parent_id: "root",
        workload: SDLC,
        purpose: "improvement test sdlc benign",
        s3_budgets: %{workers: 10},
        target: %{repo: "test/sandbox", feed: feed, admission: [enabled: true]}
      }

      assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(config)
      workload = NodeSupervisor.whereis(node_id, :workload)

      for _ <- 1..3 do
        assert {:ok, report} = SDLC.run_cycle(workload)
        assert report.settlement == {:settled, :hold}
      end

      assert node_entries(:improvement_generated, node_id) == []
      assert node_entries(:improvement_applied, node_id) == []
      assert envelope_of(node_id).workers == 10

      assert :ok = NodeSupervisor.retire_node(node_id)
    end
  end

  # -- Per-class scoring in the window -------------------------
  #
  # The window's aggregate verdict used to be the whole
  # story: a change could improve the aggregate while one
  # class of work collapsed, with no line item to answer
  # for it (the autoharness gap, research §2 gap 4). The
  # scored record now carries a per-class table — each
  # worker kind's decided-outcome rate in the baseline and
  # the window, from the node's own task records — and a
  # regression budget: a class measured on both sides whose
  # rate collapses past the margin vetoes a keep.

  defp plant_cycles(node_id, cycles) do
    for cycle <- cycles do
      Log.record(:sdlc_cycle, %{node_id: node_id, cycle: cycle})
    end

    :ok
  end

  # One accepted task of `kind`, plus its decided outcome
  # record when `outcome` is given — the same records the
  # node's workers write for real work.
  defp plant_task(node_id, item_id, kind, outcome \\ nil) do
    Log.record(:s1_task_accepted, %{node_id: node_id, item_id: item_id, kind: kind})
    if outcome, do: plant_outcome(node_id, item_id, kind, outcome)
    :ok
  end

  defp plant_outcome(node_id, item_id, :coder, status) do
    Log.record(:s1_patch_gated, %{
      node_id: node_id,
      item_id: item_id,
      status: status,
      gates: %{},
      files_changed: []
    })
  end

  defp plant_outcome(node_id, item_id, :tester, verdict) do
    Log.record(:s1_test_run, %{
      node_id: node_id,
      item_id: item_id,
      verdict: verdict,
      command: "mix test",
      exit_code: 0,
      duration_ms: 1
    })
  end

  defp plant_outcome(node_id, item_id, :reviewer, verdict) do
    Log.record(:s1_review, %{node_id: node_id, item_id: item_id, verdict: verdict, summary: ""})
  end

  defp plant_outcome(node_id, item_id, :tool, outcome) do
    Log.record(:s1_tool_call, %{node_id: node_id, item_id: item_id, tool: "t", outcome: outcome})
  end

  defp plant_outcome(node_id, item_id, :triage, _outcome) do
    Log.record(:sdlc_triage, %{
      node_id: node_id,
      item_id: item_id,
      kind: :issue,
      priority: :normal
    })
  end

  defp class_row(scored, class) do
    Enum.find(scored["payload"]["classes"], fn row -> row["class"] == class end)
  end

  describe "per-class scoring in the window" do
    test "the scored record carries the per-class table, and a within-budget dip is kept" do
      node_id = "imp/perclass-table"
      config = spawn_direct_node(node_id, s3_budgets: %{workers: 10})
      _ = config

      # Baseline (cycles 1-3), the live-proof shape: an
      # efficiency window over mixed kinds. Ten accepted
      # against 3 cycles x 10 workers = 0.3333.
      plant_cycles(node_id, 1..3)
      for n <- 1..4, do: plant_task(node_id, "t-#{n}", :triage, :done)
      for n <- 1..4, do: plant_task(node_id, "o-#{n}", :tool, :ok)
      for n <- 1..2, do: plant_task(node_id, "c-#{n}", :coder, :verified)

      {:ok, change} = Improvement.new_change(:efficiency, :envelope, %{workers: 5})
      assert {:ok, improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)

      # Window (cycles 4-6): eight accepted against
      # 3 cycles x 5 workers = 0.5333 — an aggregate win.
      # The tool class dips 1.0 -> 0.75 on a full floor of
      # measurements: a drop of exactly the margin, which
      # does not exceed it, so the keep stands and the dip
      # is on the record.
      plant_cycles(node_id, 4..6)
      for n <- 5..6, do: plant_task(node_id, "t-#{n}", :triage, :done)
      for n <- 5..7, do: plant_task(node_id, "o-#{n}", :tool, :ok)
      plant_task(node_id, "o-8", :tool, :error)
      plant_task(node_id, "c-3", :coder, :verified)
      plant_task(node_id, "c-4", :coder, :rejected)

      for cycle <- 4..6 do
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["improvement_id"] == improvement_id
      assert scored["payload"]["verdict"] == "kept"
      assert scored["payload"]["window_score"] > scored["payload"]["baseline_score"]
      assert [_kept] = node_entries(:improvement_kept, node_id)
      assert node_entries(:improvement_rolled_back, node_id) == []

      assert triage = class_row(scored, "triage")
      assert triage["baseline_rate"] == 1.0
      assert triage["window_rate"] == 1.0
      assert triage["delta"] == 0.0
      assert triage["baseline_measured"] == 4
      assert triage["window_measured"] == 2
      assert triage["baseline_accepted"] == 4
      assert triage["window_accepted"] == 2

      assert tool = class_row(scored, "tool")
      assert tool["baseline_rate"] == 1.0
      assert tool["window_rate"] == 0.75
      assert tool["delta"] == -0.25
      assert tool["baseline_measured"] == 4
      assert tool["window_measured"] == 4

      assert coder = class_row(scored, "coder")
      assert coder["baseline_rate"] == 1.0
      assert coder["window_rate"] == 0.5
      assert coder["baseline_measured"] == 2
      assert coder["window_measured"] == 2

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a class collapse inside an aggregate win rolls back, naming the class" do
      node_id = "imp/perclass-collapse"
      _config = spawn_direct_node(node_id, s3_budgets: %{workers: 10})

      # Baseline: eight accepted over 3 cycles x 10
      # workers = 0.2667; the coder class is perfect.
      plant_cycles(node_id, 1..3)
      for n <- 1..4, do: plant_task(node_id, "c-#{n}", :coder, :verified)
      for n <- 1..4, do: plant_task(node_id, "t-#{n}", :triage, :done)

      {:ok, change} = Improvement.new_change(:efficiency, :envelope, %{workers: 5})
      assert {:ok, improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)

      # Window: six accepted over 3 cycles x 5 workers =
      # 0.4 — the aggregate improves. But the coder class
      # collapses 1.0 -> 0.25 on a full floor of decided
      # outcomes in both windows: the budget vetoes the
      # keep the aggregate alone would have granted.
      plant_cycles(node_id, 4..6)
      plant_task(node_id, "c-5", :coder, :verified)
      for n <- 6..8, do: plant_task(node_id, "c-#{n}", :coder, :rejected)
      for n <- 5..6, do: plant_task(node_id, "t-#{n}", :triage, :done)

      for cycle <- 4..6 do
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["improvement_id"] == improvement_id
      assert scored["payload"]["window_score"] > scored["payload"]["baseline_score"]
      assert scored["payload"]["verdict"] == "declined"

      assert regression = scored["payload"]["class_regression"]
      assert regression["class"] == "coder"
      assert regression["baseline_rate"] == 1.0
      assert regression["window_rate"] == 0.25

      assert [rolled_back] = node_entries(:improvement_rolled_back, node_id)
      assert rolled_back["payload"]["improvement_id"] == improvement_id
      assert node_entries(:improvement_kept, node_id) == []
      assert envelope_of(node_id).workers == 10

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a collapse measured below the floor cannot veto the keep" do
      node_id = "imp/perclass-floor"
      _config = spawn_direct_node(node_id, s3_budgets: %{workers: 10})

      plant_cycles(node_id, 1..3)
      for n <- 1..4, do: plant_task(node_id, "c-#{n}", :coder, :verified)
      for n <- 1..4, do: plant_task(node_id, "t-#{n}", :triage, :done)

      {:ok, change} = Improvement.new_change(:efficiency, :envelope, %{workers: 5})
      assert {:ok, _improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)

      # The coder class collapses completely — but on
      # three decided outcomes, below the floor of four.
      # The dip is recorded; it does not veto.
      plant_cycles(node_id, 4..6)
      for n <- 5..7, do: plant_task(node_id, "c-#{n}", :coder, :rejected)
      for n <- 5..7, do: plant_task(node_id, "t-#{n}", :triage, :done)

      for cycle <- 4..6 do
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["verdict"] == "kept"
      assert scored["payload"]["class_regression"] == nil

      assert coder = class_row(scored, "coder")
      assert coder["baseline_rate"] == 1.0
      assert coder["window_rate"] == 0.0
      assert coder["window_measured"] == 3

      assert [_kept] = node_entries(:improvement_kept, node_id)
      assert node_entries(:improvement_rolled_back, node_id) == []

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "a class present in only one window is unmeasured on the other side, never zero" do
      node_id = "imp/perclass-onesided"
      _config = spawn_direct_node(node_id, s3_budgets: %{workers: 10})

      # Baseline: reviewer and triage only.
      plant_cycles(node_id, 1..3)
      for n <- 1..2, do: plant_task(node_id, "r-#{n}", :reviewer, :approve)
      for n <- 1..3, do: plant_task(node_id, "t-#{n}", :triage, :done)

      {:ok, change} = Improvement.new_change(:efficiency, :envelope, %{workers: 5})
      assert {:ok, _improvement_id} = Improvement.apply_candidate(organ(node_id), change, 3)

      # Window: tool appears for the first time; reviewer
      # does no work at all.
      plant_cycles(node_id, 4..6)
      for n <- 1..3, do: plant_task(node_id, "o-#{n}", :tool, :ok)
      for n <- 4..5, do: plant_task(node_id, "t-#{n}", :triage, :done)

      for cycle <- 4..6 do
        assert {:ok, _report} = Improvement.run_cycle(organ(node_id), cycle)
      end

      assert [scored] = node_entries(:improvement_scored, node_id)
      assert scored["payload"]["verdict"] == "kept"

      assert reviewer = class_row(scored, "reviewer")
      assert reviewer["baseline_rate"] == 1.0
      assert reviewer["baseline_measured"] == 2
      assert reviewer["window_rate"] == "unmeasured"
      assert reviewer["window_measured"] == 0
      assert reviewer["delta"] == "unmeasured"

      assert tool = class_row(scored, "tool")
      assert tool["baseline_rate"] == "unmeasured"
      assert tool["baseline_measured"] == 0
      assert tool["window_rate"] == 1.0
      assert tool["window_measured"] == 3
      assert tool["delta"] == "unmeasured"

      assert :ok = NodeSupervisor.retire_node(node_id)
    end

    test "class_table/2 builds rows only from attributed task records" do
      entry = fn type, seq, payload -> %{"type" => type, "seq" => seq, "payload" => payload} end

      baseline = [
        entry.("s1_task_accepted", 1, %{"item_id" => "a", "kind" => "coder"}),
        entry.("s1_patch_gated", 2, %{"item_id" => "a", "status" => "verified"}),
        entry.("s1_task_accepted", 3, %{"item_id" => "b", "kind" => "tool"}),
        entry.("s1_task_denied", 4, %{"item_id" => "c", "kind" => "tool"}),
        # An outcome for an item no acceptance record
        # attributes to a class: it belongs to no row.
        entry.("s1_patch_gated", 5, %{"item_id" => "orphan", "status" => "verified"})
      ]

      assert [coder, tool] = Improvement.class_table(baseline, [])

      assert coder.class == :coder
      assert coder.baseline_rate == 1.0
      assert coder.baseline_measured == 1
      assert coder.baseline_accepted == 1
      assert coder.window_rate == :unmeasured
      assert coder.delta == :unmeasured

      assert tool.class == :tool
      assert tool.baseline_rate == :unmeasured
      assert tool.baseline_measured == 0
      assert tool.baseline_accepted == 1
      assert tool.baseline_denied == 1

      assert Improvement.class_table([], []) == []
    end

    test "the aggregate scores/2 is untouched by the per-class table" do
      scores = Improvement.scores([], %{workers: 10})

      assert Enum.sort(Map.keys(scores)) == [
               :components,
               :effectiveness,
               :efficiency,
               :potentiality
             ]
    end

    test "the regression budget parameters persist with stated defaults and ranges" do
      assert Improvement.default_params().class_regression_floor == 4
      assert Improvement.default_params().class_regression_margin == 0.25

      node_id = "imp/perclass-params"
      :ok = Beliefs.put_ns(node_id, "improvement:params", %{class_regression_floor: 2})
      config = spawn_direct_node(node_id)
      assert Improvement.read_params(config).class_regression_floor == 2
      assert Improvement.read_params(config).class_regression_margin == 0.25
      assert :ok = NodeSupervisor.retire_node(node_id)

      # An out-of-range stored value falls back to the
      # stated default rather than reaching the engine.
      node_id2 = "imp/perclass-params-range"
      :ok = Beliefs.put_ns(node_id2, "improvement:params", %{class_regression_margin: 7})
      config2 = spawn_direct_node(node_id2)
      assert Improvement.read_params(config2).class_regression_margin == 0.25
      assert :ok = NodeSupervisor.retire_node(node_id2)
    end
  end
end
