defmodule Cybernetic.Goldrush.WideningTest do
  @moduledoc """
  Issue #8 (GoldRush + Pedram route) rebuild: live widening
  inside the parent-set cohesion ceiling, shadow evidence,
  the algedonic funnel fix, kill/rollback, and the Astra
  findings from the lost build, each as a test:

  - CRITICAL restart clamp: widened workers 8 recorded,
    restart ceiling 4 restores 4, never 8.
  - Refused widening never becomes operative (push timeout
    late landing rolled back; kill mid-flight; empty audit
    ledger does not erase the widening record).
  - Kill survives a worker restart (durable state file).
  - Kill does not wait behind widening work.
  - Transient read failure keeps rollback authority.
  - Kill fences the direct seam; resume(:all) needs the
    owner token.
  - No durable audit, no widening.
  - Every widening audit-logged; kill/resume carry the
    widening id.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Goldrush.ShadowWidening
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Goldrush.WideningPolicy
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  @moduletag timeout: 180_000
  @owner_token "test-owner-token-not-a-real-secret"

  setup context do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "widening_test_#{suffix}")
    File.mkdir_p!(dir)

    unless context[:manual_log] do
      start_supervised!({Log, dir: Path.join(dir, "audit"), name: Log})
    end

    start_supervised!(Supervisor)
    start_supervised!({BeliefSet, node_id: "widening-test-#{suffix}"})

    state_path = Path.join(dir, "widening_state.json")

    if context[:corrupt_state] do
      File.write!(state_path, "{not json")
    end

    if context[:empty_object_state] do
      File.write!(state_path, "{}")
    end

    start_supervised!({Widening, state_path: state_path, owner_token: @owner_token})

    {:ok, suffix: suffix, dir: dir, state_path: state_path}
  end

  defp spawn_child(id, opts \\ []) do
    spec =
      %{purpose: "widening test", id: id}
      |> Map.merge(Map.new(Keyword.take(opts, [:cohesion_ceiling, :cohesion_kinds])))

    assert {:ok, _pid, ^id} = Supervisor.spawn_child(spec, %{workers: 3})
    id
  end

  defp envelope_of(child_id) do
    child_id |> Supervisor.whereis(:s5) |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  defp entries(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == Atom.to_string(type)))
  end

  defp ask(child_id, bounds), do: %{rule_id: "burst_traffic", child_id: child_id, bounds: bounds}

  # Shared manual-adoption helper shape: raw ChildS5
  # self-amend calls with explicit transactions, so the
  # exact push interleavings Astra probed can be
  # replayed against the real ChildS3 handler.
  defp manual_adopt(s5, child, bounds, txn, generation, epoch) do
    GenServer.call(
      s5,
      {:self_amend, bounds, %{txn: txn, widening_generation: generation, widening_epoch: epoch},
       %{workers: 0, memory_mb: 0, rate_limit: 0}, System.monotonic_time(:millisecond) + 60_000}
    )
    |> tap(fn reply -> assert {:ok, _env, _prev, ^child, _seq} = reply end)
  end

  # ----------------------------------------------------------------
  # Policy: hard bans and the ceiling (pure)
  # ----------------------------------------------------------------

  describe "WideningPolicy hard bans" do
    test "credentials/secrets banned, nested and string-keyed" do
      assert {:error, :hard_ban, :self_granted_credentials} =
               WideningPolicy.validate_ask(%{
                 rule_id: "r",
                 child_id: "c",
                 bounds: %{workers: 4},
                 match: %{"api_key" => "x"}
               })

      assert {:error, :hard_ban, :self_granted_credentials} =
               WideningPolicy.validate_ask(%{
                 rule_id: "r",
                 child_id: "c",
                 bounds: %{workers: 4, credential_ref: "vault:x"}
               })
    end

    test "new categories banned: unknown kind and category keys" do
      assert {:error, :hard_ban, :new_category} =
               WideningPolicy.validate_ask(ask("c", %{worker_kinds: [:wizard]}))

      assert {:error, :hard_ban, :new_category} =
               WideningPolicy.validate_ask(%{
                 rule_id: "r",
                 child_id: "c",
                 bounds: %{workers: 4},
                 match: %{category: "new"}
               })
    end

    test "auto-merge/promotion banned" do
      for key <- [:auto_merge, :promote, :mode] do
        assert {:error, :hard_ban, :auto_merge_or_promotion} =
                 WideningPolicy.validate_ask(%{
                   rule_id: "r",
                   child_id: "c",
                   bounds: %{workers: 4},
                   match: %{key => true}
                 })
      end
    end

    test "purpose/policy/ceiling not self-amendable" do
      for key <- [:purpose, :policies, :cohesion_ceiling] do
        assert {:error, :hard_ban, :purpose_policy_not_self_amendable} =
                 WideningPolicy.validate_ask(%{
                   rule_id: "r",
                   child_id: "c",
                   bounds: %{workers: 4},
                   match: %{key => "x"}
                 })
      end
    end

    test "ceiling check: no ceiling is zero room, refusal atom verbatim" do
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      ceiling = WideningPolicy.effective_ceiling(founding, nil)
      assert ceiling == founding

      assert {:error, :exceeds_cohesion_ceiling} =
               WideningPolicy.check_ceiling(founding, %{workers: 4}, ceiling, nil)

      assert :ok = WideningPolicy.check_ceiling(founding, %{workers: 3}, ceiling, nil)

      room = WideningPolicy.effective_ceiling(founding, %{workers: 8})
      assert :ok = WideningPolicy.check_ceiling(founding, %{workers: 8}, room, nil)

      assert {:error, :exceeds_cohesion_ceiling} =
               WideningPolicy.check_ceiling(founding, %{workers: 9}, room, nil)

      # Tool acquisition flip is never self-granted.
      assert {:error, :exceeds_cohesion_ceiling} =
               WideningPolicy.check_ceiling(
                 founding,
                 %{tool_acquisition: true},
                 room,
                 nil
               )
    end

    test "clamp_to_frame: bounds, kinds, and tool allowance" do
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256, worker_kinds: [:coder]}
      ceiling = %{workers: 4, rate_limit: 100, memory_mb: 256}

      recorded = %{
        workers: 8,
        rate_limit: 100,
        memory_mb: 512,
        worker_kinds: [:coder, :tool],
        tool_acquisition: true
      }

      assert {clamped, true} =
               WideningPolicy.clamp_to_frame(recorded, founding, ceiling, [:coder])

      assert clamped.workers == 4
      assert clamped.memory_mb == 256
      assert clamped.worker_kinds == [:coder]
      refute Map.has_key?(clamped, :tool_acquisition)

      assert {^founding, false} =
               WideningPolicy.clamp_to_frame(founding, founding, ceiling, [:coder])
    end
  end

  # ----------------------------------------------------------------
  # Funnel fix
  # ----------------------------------------------------------------

  describe "algedonic funnel" do
    test "severity atoms keep the fixed scale" do
      assert {:pain, 0.75} = Engine.funnel_signal(%{severity: :pain}, %{})
      assert {:pleasure, 0.5} = Engine.funnel_signal(%{severity: :pleasure}, %{})
    end

    test "numeric 0-10 intensity is graded, clamped, capped at 0.75" do
      assert {:pain, 0.3} = Engine.funnel_signal(%{intensity: 3}, %{kind: :quota_violation})
      assert {:pain, 0.5} = Engine.funnel_signal(%{intensity: 5}, %{})
      assert {:pain, 0.75} = Engine.funnel_signal(%{intensity: 9}, %{kind: :self_stop})
      assert {:pain, 0.75} = Engine.funnel_signal(%{intensity: 42}, %{})
      assert {:pain, 0.75} = Engine.funnel_signal(%{severity: 8}, %{})
      assert {:pleasure, 0.4} = Engine.funnel_signal(%{intensity: 4}, %{type: :pleasure})
      assert nil == Engine.funnel_signal(%{intensity: 0}, %{})
      assert nil == Engine.funnel_signal(%{intensity: -2}, %{})
      assert nil == Engine.funnel_signal(%{}, %{})
    end

    test "engine emits numeric funnel signals and gates repeats in cooldown" do
      Process.register(self(), Cybernetic.VSM.System3.ControlSupervisor)

      on_exit(fn ->
        if Process.whereis(Cybernetic.VSM.System3.ControlSupervisor) == self(),
          do: Process.unregister(Cybernetic.VSM.System3.ControlSupervisor)
      end)

      start_supervised!({Engine, signal_cooldown_ms: 60_000, tap_inputs: false})

      :telemetry.execute([:cybernetic, :algedonic], %{intensity: 9}, %{kind: :self_stop})

      assert_receive {:"$gen_cast",
                      {:algedonic_signal, :pain, 0.75, :goldrush_pipeline, _id, _via}},
                     2_000

      # Same class inside cooldown: gated.
      :telemetry.execute([:cybernetic, :algedonic], %{intensity: 3}, %{kind: :quota_violation})
      refute_receive {:"$gen_cast", {:algedonic_signal, _, _, :goldrush_pipeline, _, _}}, 300

      # Severity atom, other class: emitted at fixed scale.
      :telemetry.execute([:cybernetic, :algedonic], %{severity: :pleasure}, %{})

      assert_receive {:"$gen_cast",
                      {:algedonic_signal, :pleasure, 0.5, :goldrush_pipeline, _id, _via}},
                     2_000
    end
  end

  # ----------------------------------------------------------------
  # Shadow widening
  # ----------------------------------------------------------------

  describe "shadow widening" do
    test "would_widen is audit-only: envelope untouched, no amendment route", %{suffix: s} do
      child = spawn_child("shadow-#{s}", cohesion_ceiling: %{workers: 8})
      metrics = child |> Supervisor.whereis(:s5) |> ChildS5.metrics()

      assert {:ok, :would_widen, record} =
               ShadowWidening.evaluate(ask(child, %{workers: 6}), %{
                 current: metrics.envelope,
                 founding: metrics.founding_envelope,
                 cohesion_ceiling: %{workers: 8},
                 cohesion_kinds: nil
               })

      assert record.verdict == :would_widen
      assert envelope_of(child).workers == 3
      assert entries(:self_amendment_adopted) == []
      assert [entry] = entries(:would_widen)
      assert entry["payload"]["verdict"] == "would_widen"
      assert entry["payload"]["cohesion_ceiling"]["workers"] == 8
    end

    test "would_refuse carries the verbatim ceiling reason and hard bans", %{suffix: s} do
      child = spawn_child("shadow-refuse-#{s}")
      metrics = child |> Supervisor.whereis(:s5) |> ChildS5.metrics()

      context = %{
        current: metrics.envelope,
        founding: metrics.founding_envelope,
        cohesion_ceiling: nil,
        cohesion_kinds: nil
      }

      assert {:ok, :would_refuse, :exceeds_cohesion_ceiling, _record} =
               ShadowWidening.evaluate(ask(child, %{workers: 6}), context)

      assert {:ok, :would_refuse, :self_granted_credentials, _record} =
               ShadowWidening.evaluate(
                 %{rule_id: "r", child_id: child, bounds: %{workers: 6}, match: %{secret: "x"}},
                 context
               )

      assert envelope_of(child).workers == 3
    end

    test "shadow module has no amendment route in source" do
      source = File.read!("lib/cybernetic/goldrush/shadow_widening.ex")
      refute source =~ "self_scale_child"
      refute source =~ "scale_child"
    end

    @tag :manual_log
    test "shadow evidence that cannot land is an error, not a claim", %{suffix: s} do
      child = spawn_child("shadow-nolog-#{s}", cohesion_ceiling: %{workers: 8})
      metrics = child |> Supervisor.whereis(:s5) |> ChildS5.metrics()

      assert {:error, :audit_unavailable} =
               ShadowWidening.evaluate(ask(child, %{workers: 6}), %{
                 current: metrics.envelope,
                 founding: metrics.founding_envelope,
                 cohesion_ceiling: %{workers: 8},
                 cohesion_kinds: nil
               })
    end
  end

  # ----------------------------------------------------------------
  # Live widening
  # ----------------------------------------------------------------

  describe "live widening" do
    test "act on match widens immediately, in force, fully audit-logged", %{suffix: s} do
      child = spawn_child("live-#{s}", cohesion_ceiling: %{workers: 8})

      assert {:ok, envelope, widening_id} =
               Widening.act_on_match(%{rule: "burst_traffic"}, ask(child, %{workers: 6}))

      assert envelope.workers == 6
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      assert [intent] = entries(:widening_intent)
      assert intent["payload"]["widening_id"] == widening_id
      assert intent["payload"]["rule_id"] == "burst_traffic"
      assert intent["payload"]["cohesion_ceiling"]["workers"] == 8
      assert intent["payload"]["before_envelope"]["workers"] == 3

      assert [adopted] = entries(:widening_adopted)
      assert adopted["payload"]["widening_id"] == widening_id
      assert adopted["payload"]["after_envelope"]["workers"] == 6
      assert adopted["payload"]["founding_envelope"]["workers"] == 3
    end

    test "no ceiling means zero room: verbatim refusal, nothing moves", %{suffix: s} do
      child = spawn_child("zero-room-#{s}")

      assert {:error, :exceeds_cohesion_ceiling} = Widening.widen(ask(child, %{workers: 4}))
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert [refused] = entries(:widening_refused)
      assert refused["payload"]["reason"] == "exceeds_cohesion_ceiling"
    end

    test "beyond the ceiling refused verbatim; hard ban refused live", %{suffix: s} do
      child = spawn_child("beyond-#{s}", cohesion_ceiling: %{workers: 8})

      assert {:error, :exceeds_cohesion_ceiling} = Widening.widen(ask(child, %{workers: 9}))

      assert {:error, :hard_ban, :auto_merge_or_promotion} =
               Widening.widen(%{
                 rule_id: "r",
                 child_id: child,
                 bounds: %{workers: 6},
                 match: %{auto_merge: true}
               })

      assert envelope_of(child).workers == 3
    end

    @tag :manual_log
    test "widening must not succeed when the audit log is absent", %{suffix: s} do
      child = spawn_child("nolog-#{s}", cohesion_ceiling: %{workers: 8})

      assert {:error, :audit_unavailable} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "rollback restores the founding envelope and keeps its authority", %{suffix: s} do
      child = spawn_child("rollback-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      assert {:ok, envelope} = Widening.rollback(child)
      assert envelope.workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3

      # Authority is not consumed by use or by the record.
      assert Widening.status().widenings[widening_id]["status"] == "rolled_back"
      assert {:ok, _envelope} = Widening.rollback(child)
      assert [rollback_entry | _] = entries(:widening_rollback)
      assert rollback_entry["payload"]["widening_id"] == widening_id
    end

    test "transient read failure does not remove rollback authority", %{suffix: s} do
      child = spawn_child("transient-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)

      try do
        assert {:error, :child_unavailable} = Widening.rollback(child, retries: 0)
      after
        :erlang.resume_process(s5)
      end

      # Record intact, rollback still works.
      assert Widening.status().widenings[widening_id]["status"] == "rollback_failed"
      assert {:ok, envelope} = Widening.rollback(child)
      assert envelope.workers == 3
    end

    test "empty audit ledger does not erase the widening record", %{
      suffix: s,
      dir: dir,
      state_path: state_path
    } do
      child = spawn_child("empty-ledger-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      # Restart the worker and the log: the new ledger is
      # empty, the durable widening state is not.
      stop_supervised!(Widening)
      stop_supervised!(Log)
      {:ok, _log} = Log.start_link(dir: Path.join(dir, "audit2"), name: Log)
      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

      assert entries(:widening_adopted) == []
      assert Widening.status().widenings[widening_id]["status"] == "adopted"
      assert {:ok, envelope} = Widening.rollback(child)
      assert envelope.workers == 3

      GenServer.stop(Widening)
      GenServer.stop(Log)
    end
  end

  # ----------------------------------------------------------------
  # Kill / resume
  # ----------------------------------------------------------------

  describe "kill switch" do
    test "kill fences the direct seam, restores founding, carries widening id", %{suffix: s} do
      child = spawn_child("kill-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      assert {:ok, %{widening_id: ^widening_id}} = Widening.kill(child)
      assert envelope_of(child).workers == 3

      assert {:error, :amendment_refused, :widening_killed} =
               Supervisor.self_scale_child(child, %{workers: 5})

      assert {:error, :widening_killed} = Widening.widen(ask(child, %{workers: 5}))
      assert envelope_of(child).workers == 3

      assert [killed] = entries(:widening_killed)
      assert killed["payload"]["widening_id"] == widening_id
    end

    test "resume(:all) requires the owner token; resume never re-widens", %{suffix: s} do
      child = spawn_child("resume-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))
      assert {:ok, _} = Widening.kill(:all)

      assert {:error, :unauthenticated} = Widening.resume(:all, "wrong-token")
      assert {:error, :unauthenticated} = Widening.resume(:all, nil)
      assert Widening.fenced?(child)

      assert {:ok, %{widening_ids: %{^child => ^widening_id}}} =
               Widening.resume(:all, @owner_token)

      refute Widening.fenced?(child)
      # Still at founding: resume lifted the fence only.
      assert envelope_of(child).workers == 3

      assert [resumed] = entries(:widening_resumed)
      assert resumed["payload"]["widening_ids"][child] == widening_id

      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 5}))
    end

    test "kill state is durable across a worker restart", %{
      suffix: s,
      state_path: state_path
    } do
      child = spawn_child("durable-kill-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert {:ok, _} = Widening.kill(child)

      stop_supervised!(Widening)
      # Fence table (owned by Recursive.Supervisor) still stands.
      assert Widening.fenced?(child)

      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)
      assert Widening.fenced?(child)

      assert {:error, :amendment_refused, :widening_killed} =
               Supervisor.self_scale_child(child, %{workers: 5})

      assert {:ok, _} = Widening.resume(child, @owner_token)
      refute Widening.fenced?(child)
      GenServer.stop(Widening)
    end

    @tag :corrupt_state
    test "unreadable kill state fails closed until owner resume", %{suffix: s} do
      child = spawn_child("corrupt-#{s}", cohesion_ceiling: %{workers: 8})
      assert Widening.fenced?(child)

      assert {:error, :amendment_refused, :widening_killed} =
               Supervisor.self_scale_child(child, %{workers: 5})

      assert {:error, :unauthenticated} = Widening.resume(:all, "nope")
      assert {:ok, _} = Widening.resume(:all, @owner_token)
      refute Widening.fenced?(child)
    end

    @tag :empty_object_state
    test "structurally invalid state ({}) fails closed until owner resume", %{suffix: s} do
      child = spawn_child("empty-state-#{s}", cohesion_ceiling: %{workers: 8})
      assert Widening.fenced?(child)
      assert {:error, :unauthenticated} = Widening.resume(:all, "nope")
      assert {:ok, _} = Widening.resume(:all, @owner_token)
      refute Widening.fenced?(child)
    end

    test "kill does not wait behind in-flight widening work", %{suffix: s} do
      child = spawn_child("kill-fast-#{s}", cohesion_ceiling: %{workers: 8})

      # Block the audit log: the widening caller stalls on
      # its intent record, in its own process.
      :erlang.suspend_process(Process.whereis(Log))

      task = Task.async(fn -> Widening.widen(ask(child, %{workers: 6})) end)
      Process.sleep(300)

      {elapsed_us, result} = :timer.tc(fn -> Widening.kill(child) end)
      assert {:ok, _} = result
      assert elapsed_us < 2_000_000
      assert Widening.fenced?(child)

      :erlang.resume_process(Process.whereis(Log))

      # The in-flight widening sees the fence and refuses;
      # nothing became operative.
      assert {:error, :widening_killed} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
    end
  end

  # ----------------------------------------------------------------
  # Refusal finality + restart clamp (Astra Critical)
  # ----------------------------------------------------------------

  describe "refusal finality and restart" do
    test "push timeout: late landing is rolled back in S5 and S3", %{suffix: s} do
      child = spawn_child("push-timeout-#{s}", cohesion_ceiling: %{workers: 8})
      s3 = Supervisor.whereis(child, :s3)
      :erlang.suspend_process(s3)

      task = Task.async(fn -> Supervisor.self_scale_child(child, %{workers: 6}) end)

      # Push call times out (5 s), restore + re-push queue
      # behind the suspended S3 (another timeout), then the
      # seam answers refused. The refusal has two legitimate
      # shapes and full-suite load decides which one lands:
      # the seam observes the child terminating
      # ({:error, :child_terminating}), or the widening
      # kill-fence check at the seam entrance fires first
      # while a kill_all window from a concurrent
      # kill-switch exercise is standing
      # ({:error, :amendment_refused, :widening_killed}) —
      # the fence is a suite-wide singleton (hunt run 4,
      # 2026-12-25, reproduced the second shape). Either
      # way the amendment is refused and nothing goes in
      # force; the finality assertions below are the pin.
      assert Task.await(task, 30_000) in [
               {:error, :child_terminating},
               {:error, :amendment_refused, :widening_killed}
             ]
      :erlang.resume_process(s3)

      # Late pushes land in order: widened, then previous.
      Process.sleep(200)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "CRITICAL: restart restores at most the current cohesion ceiling", %{suffix: s} do
      namespace = "clamp-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}

      # A widened envelope recorded under a wider frame.
      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 8, rate_limit: 100, memory_mb: 256})

      grant = %{
        purpose: "clamp test",
        limits: founding,
        cohesion_ceiling: %{workers: 4}
      }

      {:ok, s5} =
        ChildS5.start_link(
          child_id: "clamp-#{s}",
          grant: grant,
          belief_namespace: namespace
        )

      metrics = ChildS5.metrics(s5)
      assert metrics.envelope.workers == 4
      assert metrics.founding_envelope == founding

      assert [clamped] = entries(:envelope_restore_clamped)
      assert clamped["payload"]["recorded_envelope"]["workers"] == 8
      assert clamped["payload"]["clamped_envelope"]["workers"] == 4
      assert clamped["payload"]["cohesion_ceiling"]["workers"] == 4

      GenServer.stop(s5)
    end

    test "restart inside the ceiling restores exactly, no clamp record", %{suffix: s} do
      namespace = "exact-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      grant = %{purpose: "exact test", limits: founding, cohesion_ceiling: %{workers: 8}}

      {:ok, s5} =
        ChildS5.start_link(child_id: "exact-#{s}", grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope.workers == 6
      assert entries(:envelope_restore_clamped) == []
      GenServer.stop(s5)
    end
  end

  describe "Astra fix round" do
    test "kill during second widening restores founding, never the widened pre-ask", %{
      suffix: s
    } do
      child = spawn_child("kill-second-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6

      :erlang.suspend_process(Process.whereis(Log))
      task = Task.async(fn -> Widening.widen(ask(child, %{workers: 8})) end)
      Process.sleep(300)
      assert {:ok, _} = Widening.kill(child)
      :erlang.resume_process(Process.whereis(Log))

      assert {:error, :widening_killed} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "stale S5 adoption queued past caller timeout is refused, not adopted", %{suffix: s} do
      child = spawn_child("stale-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)

      task = Task.async(fn -> Supervisor.self_scale_child(child, %{workers: 6}) end)
      assert {:error, :child_terminating} = Task.await(task, 30_000)
      :erlang.resume_process(s5)
      Process.sleep(300)

      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "restart clamp: unrestricted recorded kinds do not survive a restricted frame", %{
      suffix: s
    } do
      namespace = "kinds-clamp-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256, worker_kinds: [:coder]}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 3, rate_limit: 100, memory_mb: 256})

      grant = %{
        purpose: "kinds clamp",
        limits: Map.delete(founding, :worker_kinds),
        worker_kinds: [:coder],
        cohesion_ceiling: %{workers: 8},
        cohesion_kinds: [:coder]
      }

      {:ok, s5} =
        ChildS5.start_link(child_id: "kinds-#{s}", grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope.worker_kinds == [:coder]
      GenServer.stop(s5)
    end

    test "rollback below current usage contracts emergently and verifies", %{suffix: s} do
      child =
        spawn_child("memory-#{s}", cohesion_ceiling: %{workers: 8, memory_mb: 512})

      assert {:ok, _env, _id} = Widening.widen(ask(child, %{memory_mb: 512}))
      s5 = Supervisor.whereis(child, :s5)
      ChildS5.usage_sample(s5, 300.0)
      Process.sleep(50)

      assert {:ok, envelope} = Widening.rollback(child)
      assert envelope.memory_mb == 256
      assert envelope_of(child).memory_mb == 256
    end

    test "startup reconciliation restores founding for an interrupted widening", %{
      suffix: s,
      state_path: state_path
    } do
      child = spawn_child("reconcile-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # Simulate caller death after adoption: a prepared
      # record in the durable state, worker restarted.
      stop_supervised!(Widening)
      decoded = state_path |> File.read!() |> Jason.decode!()

      widenings =
        Map.new(decoded["widenings"], fn {id, record} ->
          {id, Map.put(record, "status", "prepared")}
        end)

      File.write!(state_path, Jason.encode!(%{decoded | "widenings" => widenings}))
      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      GenServer.stop(Widening)
    end

    test "kill audit identifies each affected child widening, not the global last", %{
      suffix: s
    } do
      a = spawn_child("per-child-a-#{s}", cohesion_ceiling: %{workers: 8})
      b = spawn_child("per-child-b-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, id_a} = Widening.widen(ask(a, %{workers: 6}))
      assert {:ok, _env, _id_b} = Widening.widen(ask(b, %{workers: 6}))

      assert {:ok, %{widening_id: ^id_a}} = Widening.kill(a)
      assert [killed] = entries(:widening_killed)
      assert killed["payload"]["widening_id"] == id_a
      assert killed["payload"]["widening_ids"][a] == id_a
      assert envelope_of(b).workers == 6
    end

    test "full tree restart: durable kill re-asserted before seam use", %{
      suffix: s,
      state_path: state_path
    } do
      child = spawn_child("tree-restart-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert {:ok, _} = Widening.kill(child)

      stop_supervised!(Widening)
      stop_supervised!(Supervisor)
      start_supervised!(Supervisor)
      # Empty fence table, worker not yet started: legacy
      # window until the supervised worker asserts. Start
      # it (as application supervision does) and the kill
      # is back in force.
      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)
      assert Widening.fenced?(child)

      child2 = spawn_child(child, cohesion_ceiling: %{workers: 8})

      assert {:error, :amendment_refused, :widening_killed} =
               Supervisor.self_scale_child(child2, %{workers: 5})

      GenServer.stop(Widening)
    end

    test "engine active match acts through widening when admission+trust enabled", %{
      suffix: s
    } do
      # Producing contract (integration observe gate): live
      # dispatch requires admission AND trust both enabled.
      Application.put_env(:cybernetic, :admission, enabled: true)
      Application.put_env(:cybernetic, :trust_loop, enabled: true)

      on_exit(fn ->
        Application.put_env(:cybernetic, :admission, enabled: false)
        Application.put_env(:cybernetic, :trust_loop, enabled: false)
      end)

      child = spawn_child("engine-#{s}", cohesion_ceiling: %{workers: 8})

      start_supervised!(
        {Engine,
         signal_cooldown_ms: 0,
         tap_inputs: false,
         rules: [
           %{
             name: "latency_widen",
             evaluator: :high_latency,
             mode: :active,
             params: %{
               threshold_ms: 100,
               widening: %{child_id: child, bounds: %{workers: 6}}
             }
           }
         ]}
      )

      :telemetry.execute([:cybernetic, :work, :finished], %{duration: 5_000}, %{})
      assert_eventually(fn -> envelope_of(child).workers == 6 end)
      assert [_adopted] = entries(:widening_adopted)
    end

    test "observe gate: active match with admission/trust off records would_widen only", %{
      suffix: s
    } do
      # Defaults: admission and trust_loop both enabled: false.
      # An :active rule match must clamp to shadow evidence --
      # no envelope change, no widening_adopted record.
      child = spawn_child("engine-observe-#{s}", cohesion_ceiling: %{workers: 8})

      start_supervised!(
        {Engine,
         signal_cooldown_ms: 0,
         tap_inputs: false,
         rules: [
           %{
             name: "latency_widen_observe",
             evaluator: :high_latency,
             mode: :active,
             params: %{
               threshold_ms: 100,
               widening: %{child_id: child, bounds: %{workers: 6}}
             }
           }
         ]}
      )

      :telemetry.execute([:cybernetic, :work, :finished], %{duration: 5_000}, %{})
      assert_eventually(fn -> entries(:would_widen) != [] end)
      assert envelope_of(child).workers == 3
      assert entries(:widening_adopted) == []
    end

    test "state file is written 0600 regardless of umask", %{state_path: state_path} do
      assert {:ok, %File.Stat{mode: mode}} = File.stat(state_path)
      assert Bitwise.band(mode, 0o777) == 0o600
    end
  end

  describe "Astra re-review fix round" do
    test "CRITICAL: audit-failure cleanup after a completed kill restores founding, never pre-ask",
         %{suffix: s} do
      child = spawn_child("crit-audit-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6

      # Swap in a fake audit log that holds the adoption
      # record open: the second widening adopts 8, then
      # waits on its adoption audit while kill completes.
      stop_supervised!(Log)
      {:ok, fake} = __MODULE__.FakeLog.start_link(self())

      task = Task.async(fn -> Widening.widen(ask(child, %{workers: 8})) end)
      assert_receive {:fake_log, :widening_adopted, ^fake}, 5_000
      assert envelope_of(child).workers == 8

      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3

      # Now the adoption audit fails. Cleanup must not
      # restore the pre-ask 6 through the parent path.
      send(fake, :release_adopted)
      assert {:error, :widening_killed} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert Widening.fenced?(child)

      # The rollback outcome record went through the
      # contracting audit route (outbox-capable), not
      # best-effort.
      assert_receive {:fake_log, :widening_rolled_back, ^fake}, 5_000
      GenServer.stop(fake)
    end

    test "direct seam push queued before kill is rejected at ChildS3", %{suffix: s} do
      child = spawn_child("seam-race-#{s}", cohesion_ceiling: %{workers: 8})
      s3 = Supervisor.whereis(child, :s3)
      :erlang.suspend_process(s3)

      task = Task.async(fn -> Supervisor.self_scale_child(child, %{workers: 6}) end)
      Process.sleep(300)

      # Kill fences immediately; its founding restoration
      # push queues behind the suspended S3 and is reported
      # honestly as not yet restored.
      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)
      assert Widening.fenced?(child)
      :erlang.resume_process(s3)

      assert {:error, :amendment_refused, :widening_killed} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "ChildS3 itself refuses a stale-guarded self push", %{suffix: s} do
      child = spawn_child("s3-guard-#{s}", cohesion_ceiling: %{workers: 8})
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      assert {:ok, _} = Widening.kill(child)

      s3 = Supervisor.whereis(child, :s3)

      assert {:error, :widening_killed} =
               Cybernetic.VSM.Recursive.ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, Widening.envelope_seq(child)}
               )

      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "concurrent kill fences are not erased by another kill or by resume", %{suffix: s} do
      a = spawn_child("fence-a-#{s}", cohesion_ceiling: %{workers: 8})
      b = spawn_child("fence-b-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(a, %{workers: 6}))
      assert {:ok, _env, _id} = Widening.widen(ask(b, %{workers: 6}))

      # A pending kill fence for B, exactly as a concurrent
      # kill caller leaves it before its ledger application
      # runs: generation bumped, fence published at that
      # version, ledger has applied nothing for B.
      pending_version =
        :ets.update_counter(Widening.fence_table(), :generation, {2, 1}, {:generation, 0})

      :ets.insert(Widening.fence_table(), {{:kill, b}, pending_version})
      assert Widening.fenced?(b)

      # Killing A (ledger assert) must not erase B's fence.
      assert {:ok, _} = Widening.kill(a)
      assert Widening.fenced?(a)
      assert Widening.fenced?(b)

      # Resuming all must not erase the pending B fence
      # either; only applied fences are removed.
      assert {:ok, _} = Widening.resume(:all, @owner_token)
      refute Widening.fenced?(a)
      assert Widening.fenced?(b)

      # Once B's kill is applied by the ledger, resume
      # removes it normally.
      assert {:ok, _} = Widening.kill(b)
      assert {:ok, _} = Widening.resume(b, @owner_token)
      refute Widening.fenced?(b)
    end

    test "concurrent kills both stand and generation stays monotonic", %{suffix: s} do
      a = spawn_child("conc-a-#{s}", cohesion_ceiling: %{workers: 8})
      b = spawn_child("conc-b-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(a, %{workers: 6}))
      assert {:ok, _env, _id} = Widening.widen(ask(b, %{workers: 6}))
      before = Widening.current_generation() || 0

      results =
        [a, b]
        |> Enum.map(fn child -> Task.async(fn -> Widening.kill(child) end) end)
        |> Enum.map(&Task.await(&1, 15_000))

      assert [{:ok, _}, {:ok, _}] = results
      assert Widening.fenced?(a)
      assert Widening.fenced?(b)
      assert envelope_of(a).workers == 3
      assert envelope_of(b).workers == 3
      assert (Widening.current_generation() || 0) >= before + 2
    end

    test "kill reports not-durable on state write failure and retries to durable", %{
      suffix: s,
      state_path: state_path
    } do
      child = spawn_child("not-durable-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # Make the durable write fail: the state path is a
      # directory, so the atomic rename cannot land.
      stop_supervised!(Widening)
      File.rm!(state_path)
      File.mkdir_p!(state_path)
      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

      assert {:error, {:kill_not_durable, _reason}} = Widening.kill(child)
      # Contraction still happened and the fence stands.
      assert envelope_of(child).workers == 3
      assert Widening.fenced?(child)
      assert child in Widening.status().pending_kills

      # Clear the obstruction: the pending kill retry
      # makes it durable without another kill call.
      File.rmdir!(state_path)

      assert_eventually(fn ->
        case File.read(state_path) do
          {:ok, contents} ->
            decoded = Jason.decode!(contents)
            child in decoded["killed_children"]

          _other ->
            false
        end
      end)

      GenServer.stop(Widening)
    end

    test "late S5 adoption after caller timeout is cancelled and restored", %{suffix: s} do
      namespace = "late-adopt-#{s}"

      grant = %{
        purpose: "late adoption",
        limits: %{workers: 3, rate_limit: 100, memory_mb: 256},
        cohesion_ceiling: %{workers: 8}
      }

      {:ok, s5} =
        ChildS5.start_link(
          child_id: "late-#{s}",
          grant: grant,
          belief_namespace: namespace
        )

      # Stall synchronous belief persistence inside the
      # adoption handler past the caller's timeout.
      :erlang.suspend_process(Process.whereis(BeliefSet))

      task =
        Task.async(fn ->
          try do
            ChildS5.self_amend(s5, %{workers: 6})
          catch
            :exit, _ -> :caller_timeout
          end
        end)

      assert :caller_timeout = Task.await(task, 30_000)
      :erlang.resume_process(Process.whereis(BeliefSet))

      # The handler completes the adoption, then the
      # cancellation restores and persists the previous
      # envelope: operative nowhere, including restart.
      assert_eventually(fn -> ChildS5.metrics(s5).envelope.workers == 3 end)

      assert_eventually(fn ->
        case Beliefs.read_ns(namespace, "s5:envelope") do
          {:ok, recorded} -> recorded.workers == 3
          _other -> false
        end
      end)

      GenServer.stop(s5)
    end

    test "unresolved recovery status is not overwritten by a plain refusal", %{suffix: s} do
      child = spawn_child("unresolved-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      :ok = GenServer.call(Widening, {:complete, widening_id, :rollback_failed, %{}})
      :ok = GenServer.call(Widening, {:complete, widening_id, :refused, %{}})
      assert Widening.status().widenings[widening_id]["status"] == "rollback_failed"

      :ok = GenServer.call(Widening, {:complete, widening_id, :refused_unverified, %{}})
      :ok = GenServer.call(Widening, {:complete, widening_id, :refused, %{}})
      assert Widening.status().widenings[widening_id]["status"] == "refused_unverified"
    end

    test "rollback_failed recovery is reconciled at startup without a kill", %{
      suffix: s,
      state_path: state_path
    } do
      child = spawn_child("recover-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      stop_supervised!(Widening)
      decoded = state_path |> File.read!() |> Jason.decode!()

      widenings =
        Map.new(decoded["widenings"], fn {id, record} ->
          {id, Map.put(record, "status", "rollback_failed")}
        end)

      File.write!(state_path, Jason.encode!(%{decoded | "widenings" => widenings}))
      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      GenServer.stop(Widening)
    end

    test "disjoint kind intersection restores an empty allowance, never unrestricted", %{
      suffix: s
    } do
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      ceiling = %{workers: 8, rate_limit: 100, memory_mb: 256}
      recorded = %{workers: 6, rate_limit: 100, memory_mb: 256, worker_kinds: [:coder]}

      assert {clamped, true} =
               WideningPolicy.clamp_to_frame(recorded, founding, ceiling, [:reviewer])

      assert clamped.worker_kinds == []
      assert Map.has_key?(clamped, :worker_kinds)

      # No frame at all: the recorded narrowing is kept,
      # not deleted into unrestricted authority.
      assert {kept, _changed} = WideningPolicy.clamp_to_frame(recorded, founding, ceiling, nil)
      assert kept.worker_kinds == [:coder]

      namespace = "disjoint-kinds-#{s}"
      :ok = Beliefs.put_ns(namespace, "s5:envelope", recorded)

      grant = %{
        purpose: "disjoint kinds",
        limits: founding,
        cohesion_ceiling: %{workers: 8},
        cohesion_kinds: [:reviewer]
      }

      {:ok, s5} =
        ChildS5.start_link(
          child_id: "disjoint-#{s}",
          grant: grant,
          belief_namespace: namespace
        )

      assert ChildS5.metrics(s5).envelope.worker_kinds == []
      GenServer.stop(s5)
    end

    test "rate-floor heal never exceeds the restart ceiling", %{suffix: s} do
      namespace = "rate-floor-#{s}"

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 3, rate_limit: 3, memory_mb: 256})

      grant = %{
        purpose: "rate floor",
        limits: %{workers: 3, rate_limit: 3, memory_mb: 256},
        cohesion_ceiling: %{rate_limit: 4}
      }

      {:ok, s5} =
        ChildS5.start_link(
          child_id: "rate-#{s}",
          grant: grant,
          belief_namespace: namespace
        )

      assert ChildS5.metrics(s5).envelope.rate_limit == 4
      GenServer.stop(s5)
    end

    test "operator rollback invalidates an in-flight widening; later widening allowed", %{
      suffix: s
    } do
      child = spawn_child("rollback-invalidate-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      :erlang.suspend_process(Process.whereis(Log))
      task = Task.async(fn -> Widening.widen(ask(child, %{workers: 8})) end)
      Process.sleep(300)

      assert {:ok, envelope} = Widening.rollback(child)
      assert envelope.workers == 3
      :erlang.resume_process(Process.whereis(Log))

      assert {:error, :widening_killed} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3

      # A newly authorized widening after the rollback
      # captures the new epoch and may proceed.
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 5}))
      assert envelope_of(child).workers == 5
    end

    test "audit outbox keeps retrying past the first flush until the log returns", %{
      suffix: s,
      dir: dir,
      state_path: state_path
    } do
      child = spawn_child("outbox-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      stop_supervised!(Widening)

      {:ok, _worker} =
        Widening.start_link(
          state_path: state_path,
          owner_token: @owner_token,
          outbox_flush_ms: 200
        )

      stop_supervised!(Log)
      assert {:ok, _} = Widening.kill(child)
      assert Widening.status().audit_outbox != []

      # Outage outlasts several flush intervals; entries
      # remain queued, not stranded or dropped.
      Process.sleep(700)
      assert Widening.status().audit_outbox != []

      {:ok, _log} = Log.start_link(dir: Path.join(dir, "audit-outbox"), name: Log)

      assert_eventually(fn -> Widening.status().audit_outbox == [] end)
      assert [_killed] = entries(:widening_killed)

      GenServer.stop(Widening)
      GenServer.stop(Log)
    end
  end

  describe "Astra R3 fix round" do
    test "CRITICAL: kill snapshot at founding, then timeout cancellation cannot restore widened previous",
         %{suffix: s} do
      child = spawn_child("crit-cancel-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      s5 = Supervisor.whereis(child, :s5)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn = :erlang.unique_integer([:positive, :monotonic])
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}

      # Exact Critical interleaving. (1) A self-amendment
      # narrows S5 6 -> 3 and adopts locally; its caller
      # times out before pushing S3, so S3 stays at 6 and
      # the transaction stays unfinalized on S5's stack
      # with previous = 6. (Handler-level call: the client
      # finalize cast is exactly what a timed-out caller
      # never sends; it sends the cancellation instead.)
      assert {:ok, %{workers: 3}, %{workers: 6}, ^child, _seq} =
               GenServer.call(
                 s5,
                 {:self_amend, %{workers: 3},
                  %{txn: txn, widening_generation: generation, widening_epoch: epoch},
                  commitments, deadline}
               )

      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      # (2) Kill's snapshot reads founding in S5. The old
      # code skipped restoration on that snapshot alone,
      # leaving S3 widened; now both organs must verify at
      # founding under the kill's contraction generation.
      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3

      # (3) The timeout cancellation arrives, attempting to
      # restore the previous widened envelope 6. Its stamp
      # is stale and the fence stands, so the widened
      # restore is refused and founding stands in S5.
      GenServer.cast(s5, {:cancel_self_amendment, txn})
      Process.sleep(200)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert Widening.fenced?(child)
      assert ChildS5.metrics(s5).contraction_stamp != nil
    end

    test "kill verifies ChildS3 even when the S5 snapshot already reads founding",
         %{suffix: s} do
      child = spawn_child("verify-s3-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # S5 back at founding, S3 still widened: an S5-only
      # snapshot must not be treated as proof of restoration.
      s5 = Supervisor.whereis(child, :s5)
      founding = ChildS5.metrics(s5).founding_envelope
      assert {:ok, _seq, _installed} = ChildS5.restore(s5, founding, :test_setup)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "guarded cleanup fallback carrying a widened target installs founding in both organs",
         %{suffix: s} do
      child = spawn_child("cleanup-fallback-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      widened = %{workers: 6, rate_limit: 100, memory_mb: 256}

      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3

      # Cleanup computed before the kill, landing after it,
      # carrying the widened pre-kill envelope as both the
      # restore target and the fallback: each organ decides
      # against its own founding bounds under the stale
      # stamp, so founding stands.
      s3 = Supervisor.whereis(child, :s3)
      s5 = Supervisor.whereis(child, :s5)

      assert :ok =
               Cybernetic.VSM.Recursive.ChildS3.set_bounds(
                 s3,
                 widened,
                 {:restore, generation, epoch, nil}
               )

      assert Supervisor.get_child_metrics(child).worker_bound == 3

      assert {:ok, _seq, %{workers: 3}} =
               ChildS5.restore_guarded(s5, widened, widened, {generation, epoch}, :cleanup)

      assert envelope_of(child).workers == 3
    end

    test "pending kill survives resume even after the global counter passes it; publication never downgrades",
         %{suffix: s} do
      a = spawn_child("pending-a-#{s}", cohesion_ceiling: %{workers: 8})
      b = spawn_child("pending-b-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(a, %{workers: 6}))
      assert {:ok, _env, _id} = Widening.widen(ask(b, %{workers: 6}))
      assert {:ok, _} = Widening.kill(a)

      # A concurrent kill caller for B, exactly as kill/2
      # leaves it before its ledger application: generation
      # bumped (global counter now AT the fence version)
      # and fence published at that version. The global
      # counter passing the version proves nothing about
      # B's kill having been applied.
      version =
        :ets.update_counter(
          Widening.fence_table(),
          :generation,
          {2, 1},
          {:generation, 0}
        )

      :ets.insert(Widening.fence_table(), {{:kill, b}, version})
      assert Widening.current_generation() >= version
      assert Widening.fenced?(b)

      assert {:ok, _} = Widening.resume(:all, @owner_token)
      refute Widening.fenced?(a)
      assert Widening.fenced?(b)

      # Generation publication is monotonic: a ledger
      # assert/resume never writes the counter backwards.
      high =
        :ets.update_counter(Widening.fence_table(), :generation, {2, 5}, {:generation, 0})

      assert {:ok, _} = Widening.kill(b)
      assert Widening.current_generation() >= high
      assert envelope_of(b).workers == 3
      assert {:ok, _} = Widening.resume(b, @owner_token)
      refute Widening.fenced?(b)
    end

    test "cancellation unwinds an older transaction behind a later adoption", %{suffix: s} do
      child = spawn_child("txn-stack-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      # A adopts workers 6; B then adopts a rate change
      # inheriting A's envelope. Cancelling A must unwind
      # A exactly — replaying B over the founding envelope —
      # not find B's transaction and do nothing.
      assert {:ok, %{workers: 6}, _prev, ^child, _seq_a} = call.(%{workers: 6}, txn_a)

      assert {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, _seq_b} =
               call.(%{rate_limit: 50}, txn_b)

      GenServer.cast(s5, {:cancel_self_amendment, txn_a})

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 50
      end)
    end

    test "kill with an absent ledger fails closed, never ok, and still contracts",
         %{suffix: s} do
      child = spawn_child("absent-ledger-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env} = Supervisor.self_scale_child(child, %{workers: 6})
      assert envelope_of(child).workers == 6

      assert {:error, {:kill_not_durable, :ledger_unavailable}} =
               Widening.kill(:all,
                 server: :absent_review_ledger,
                 state_path: "/nonexistent-review-state/state.json"
               )

      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert Widening.fenced?(child)
    end

    test "kill(:all) contracts a child widened only through the direct seam", %{suffix: s} do
      child = spawn_child("direct-seam-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env} = Supervisor.self_scale_child(child, %{workers: 6})
      assert envelope_of(child).workers == 6
      assert Widening.status().widenings == %{}

      assert {:ok, _} = Widening.kill(:all)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
    end

    test "kill restore failure schedules live reconciliation, no restart needed",
         %{suffix: s} do
      child = spawn_child("recover-live-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)
      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)
      assert Widening.fenced?(child)
      :erlang.resume_process(s5)

      # The recovery debt is collected during normal
      # operation once S5 answers again.
      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Supervisor.get_child_metrics(child).worker_bound == 3 end)
      assert_eventually(fn -> Widening.status().recoveries == %{} end)
    end

    test "refused_unverified completion schedules live reconciliation", %{suffix: s} do
      child = spawn_child("recover-unverified-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, widening_id} = Widening.widen(ask(child, %{workers: 6}))

      :ok = GenServer.call(Widening, {:complete, widening_id, :refused_unverified, %{}})

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Supervisor.get_child_metrics(child).worker_bound == 3 end)
    end

    test "caller dying after preparation leaves a recovery debt reconciliation collects",
         %{suffix: s} do
      child = spawn_child("caller-died-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env} = Supervisor.self_scale_child(child, %{workers: 6})
      test_pid = self()

      spawn(fn ->
        {:ok, widening_id, _generation, _epoch} =
          GenServer.call(Widening, {:reserve, ask(child, %{workers: 6})})

        :ok = GenServer.call(Widening, {:complete, widening_id, :prepared, %{}})
        send(test_pid, :prepared_then_dying)
      end)

      assert_receive :prepared_then_dying, 5_000

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Supervisor.get_child_metrics(child).worker_bound == 3 end)
    end

    test "outbox enqueue failure surfaces, retains the entry, and delivers on recovery",
         %{suffix: s, dir: dir, state_path: state_path} do
      child = spawn_child("outbox-fail-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      stop_supervised!(Widening)

      {:ok, _worker} =
        Widening.start_link(
          state_path: state_path,
          owner_token: @owner_token,
          outbox_flush_ms: 200
        )

      stop_supervised!(Log)
      File.rm!(state_path)
      File.mkdir_p!(state_path)

      # Audit unavailable AND the outbox write failing:
      # kill contracts, but does not report ok, and the
      # audit entries are retained with a retry scheduled.
      assert {:error, _reason} = Widening.kill(child)
      assert envelope_of(child).workers == 3
      assert Widening.status().audit_outbox != []

      File.rmdir!(state_path)
      {:ok, _log} = Log.start_link(dir: Path.join(dir, "audit-medium"), name: Log)

      assert_eventually(fn -> Widening.status().audit_outbox == [] end)
      assert_eventually(fn -> entries(:widening_killed) != [] end)

      GenServer.stop(Widening)
      GenServer.stop(Log)
    end
  end

  describe "Astra R4 fix round" do
    test "CRITICAL: organ restart under a standing fence installs founding, belief widened or not",
         %{suffix: s} do
      child = "restart-fenced-#{s}"
      namespace = "restart-fenced-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "restart fenced", limits: founding, cohesion_ceiling: %{workers: 8}}

      # The widened record a failed contraction persistence
      # would leave behind, and a standing kill fence.
      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      assert {:error, _} = Widening.kill(child)
      assert Widening.fenced?(child)

      {:ok, s5} =
        ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      # Founding only, regardless of persisted belief, and
      # the founding envelope is persisted over the stale
      # widened record.
      assert ChildS5.metrics(s5).envelope == founding
      assert {:ok, recorded} = Beliefs.read_ns(namespace, "s5:envelope")
      assert recorded.workers == 3
      GenServer.stop(s5)

      # ChildS3 likewise starts at founding bounds under
      # the fence, never copying a widened envelope.
      {:ok, s3} =
        ChildS3.start_link(
          child_id: child,
          quotas: founding,
          cohesion_ceiling: %{workers: 8}
        )

      assert ChildS3.metrics(s3).bounds == founding
      GenServer.stop(s3)
    end

    test "CRITICAL: failed contraction persistence is recovery debt, verified only once persisted",
         %{suffix: s} do
      child = "persist-debt-#{s}"
      namespace = "persist-debt-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "persist debt", limits: founding, cohesion_ceiling: %{workers: 8}}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      assert {:error, _} = Widening.kill(child)

      # Belief store down: the contraction installs
      # founding in memory but cannot persist it.
      stop_supervised!(BeliefSet)

      {:ok, s5} =
        ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope == founding
      assert ChildS5.metrics(s5).persist_debt

      stamp = Widening.contraction_stamp(child)

      assert {:error, {:contraction_not_persisted, _envelope}} =
               ChildS5.verify_contraction(s5, stamp)

      # Durable recovery debt in the ledger, retried until
      # the founding envelope is actually persisted.
      assert_eventually(fn -> Map.has_key?(Widening.status().recoveries, child) end)

      {:ok, _store} = BeliefSet.start_link(node_id: "persist-debt-#{s}")

      assert_eventually(fn -> not ChildS5.metrics(s5).persist_debt end)
      assert :ok = ChildS5.verify_contraction(s5, Widening.contraction_stamp(child))
      assert {:ok, recorded} = Beliefs.read_ns(namespace, "s5:envelope")
      assert recorded.workers == 3

      GenServer.stop(s5)
      GenServer.stop(BeliefSet)
    end

    test "successive cancels rebase and cannot resurrect a cancelled widening; S3 converges",
         %{suffix: s} do
      child = spawn_child("txn-rebase-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      assert {:ok, %{workers: 6}, _prev, ^child, _seq_a} = call.(%{workers: 6}, txn_a)

      assert {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, _seq_b} =
               call.(%{rate_limit: 50}, txn_b)

      # B's push lands in the valve carrying A's widening.
      :ok = ChildS3.set_bounds(s3, %{workers: 6, rate_limit: 50, memory_mb: 256})

      GenServer.cast(s5, {:cancel_self_amendment, txn_a})

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 50
      end)

      # The valve converges to the unwound envelope.
      assert_eventually(fn ->
        bounds = ChildS3.metrics(s3).bounds
        bounds.workers == 3 and bounds.rate_limit == 50
      end)

      # Cancelling B now must reach founding — B's rebased
      # base no longer carries A's widened envelope.
      GenServer.cast(s5, {:cancel_self_amendment, txn_b})

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 100
      end)

      assert_eventually(fn ->
        bounds = ChildS3.metrics(s3).bounds
        bounds.workers == 3 and bounds.rate_limit == 100
      end)
    end

    test "finalized later change survives cancelling an older transaction", %{suffix: s} do
      child = spawn_child("txn-finalized-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      assert {:ok, %{workers: 6}, _prev, ^child, _seq_a} = call.(%{workers: 6}, txn_a)

      assert {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, _seq_b} =
               call.(%{rate_limit: 50}, txn_b)

      GenServer.cast(s5, {:finalize_self_amendment, txn_b})
      GenServer.cast(s5, {:cancel_self_amendment, txn_a})

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 50
      end)

      # A finalized transaction is not cancellable.
      GenServer.cast(s5, {:cancel_self_amendment, txn_b})
      Process.sleep(200)
      envelope = envelope_of(child)
      assert envelope.workers == 3 and envelope.rate_limit == 50
    end

    test "concurrent kill and resume never leave the ledger killed but unfenced", %{suffix: s} do
      child = spawn_child("fence-race-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      for _ <- 1..25 do
        kill_task = Task.async(fn -> Widening.kill(child) end)
        resume_task = Task.async(fn -> Widening.resume(child, @owner_token) end)
        Task.await(kill_task, 30_000)
        Task.await(resume_task, 30_000)

        status = Widening.status()

        if child in status.killed_children do
          assert Widening.fenced?(child),
                 "ledger says killed but the fence row is missing"
        end
      end

      assert {:ok, _} = Widening.kill(child)
      assert Widening.fenced?(child)
      assert envelope_of(child).workers == 3
    end

    test "verification rejects a stale stamp in both organs", %{suffix: s} do
      child = spawn_child("verify-stamp-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3

      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      stale = {0, 0}
      assert Widening.current_generation() > 0

      assert {:error, {:stale_contraction_stamp, ^stale}} =
               ChildS5.verify_contraction(s5, stale)

      assert {:error, {:stale_contraction_stamp, ^stale}} =
               ChildS3.verify_contraction(s3, stale)

      current = Widening.contraction_stamp(child)
      assert :ok = ChildS5.verify_contraction(s5, current)
      assert :ok = ChildS3.verify_contraction(s3, current)
    end

    test "stale recovery completion cannot delete a newer debt", %{suffix: s} do
      ghost = "ghost-debt-#{s}"

      GenServer.cast(
        Widening,
        {:schedule_recovery, ghost, nil, :kill_restore_failed, Widening.contraction_stamp(ghost),
         Widening.envelope_seq(ghost)}
      )

      assert_eventually(fn -> Map.has_key?(Widening.status().recoveries, ghost) end)
      first_id = Widening.status().recoveries[ghost]["id"]

      GenServer.cast(
        Widening,
        {:schedule_recovery, ghost, nil, :kill_restore_failed, Widening.contraction_stamp(ghost),
         Widening.envelope_seq(ghost)}
      )

      assert_eventually(fn ->
        Widening.status().recoveries[ghost]["id"] != first_id
      end)

      newer_id = Widening.status().recoveries[ghost]["id"]

      # A delayed success from the older contraction.
      GenServer.cast(
        Widening,
        {:reconciled, ghost, nil, first_id, {ghost, {:ok, %{workers: 3}}}}
      )

      Process.sleep(300)
      assert Widening.status().recoveries[ghost]["id"] == newer_id
    end

    test "kill-caller death leaves debt reconciliation collects, direct-seam child included",
         %{suffix: s} do
      child = spawn_child("kill-caller-died-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env} = Supervisor.self_scale_child(child, %{workers: 6})
      assert envelope_of(child).workers == 6
      assert Widening.status().widenings == %{}

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)
      test_pid = self()

      caller =
        spawn(fn ->
          send(test_pid, :kill_caller_started)
          Widening.kill(:all)
        end)

      assert_receive :kill_caller_started, 5_000

      # Debt established in the ledger before the kill is
      # acknowledged, while restoration is still stalled.
      assert_eventually(fn ->
        case Widening.status().recoveries[child] do
          %{"id" => id} -> String.starts_with?(id, "kill-")
          _other -> false
        end
      end)

      Process.exit(caller, :kill)
      :erlang.resume_process(s5)

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Supervisor.get_child_metrics(child).worker_bound == 3 end)
      assert_eventually(fn -> Widening.status().recoveries == %{} end)
    end

    test "draining the outbox persists its empty state", %{
      suffix: s,
      dir: dir,
      state_path: state_path
    } do
      child = spawn_child("outbox-drain-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      stop_supervised!(Widening)

      {:ok, _worker} =
        Widening.start_link(
          state_path: state_path,
          owner_token: @owner_token,
          outbox_flush_ms: 200
        )

      stop_supervised!(Log)

      # Queue one entry durably while the log is absent.
      assert :ok =
               GenServer.call(
                 Widening,
                 {:audit_outbox, :widening_killed, %{child_id: child}}
               )

      assert [%{}] = Widening.status().audit_outbox
      decoded = state_path |> File.read!() |> Jason.decode!()
      assert length(decoded["audit_outbox"]) == 1

      {:ok, _log} = Log.start_link(dir: Path.join(dir, "audit-drain"), name: Log)

      assert_eventually(fn -> Widening.status().audit_outbox == [] end)

      # The delivered entry's removal reached disk: a
      # restart must not replay it.
      assert_eventually(fn ->
        decoded = state_path |> File.read!() |> Jason.decode!()
        decoded["audit_outbox"] == []
      end)

      GenServer.stop(Widening)
      GenServer.stop(Log)
    end

    test "delayed forward push from before kill and resume is rejected at both organs",
         %{suffix: s} do
      child = spawn_child("delayed-push-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      {generation, epoch} = Widening.contraction_stamp(child)

      assert {:ok, _} = Widening.kill(child)
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert envelope_of(child).workers == 3

      s3 = Supervisor.whereis(child, :s3)
      s5 = Supervisor.whereis(child, :s5)

      # The gen-N push finally lands after kill + resume.
      assert {:error, :widening_killed} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, Widening.envelope_seq(child)}
               )

      assert ChildS3.metrics(s3).bounds.workers == 3

      assert {:error, :amendment_refused, :widening_killed} =
               GenServer.call(
                 s5,
                 {:self_amend, %{workers: 6},
                  %{
                    txn: :erlang.unique_integer([:positive, :monotonic]),
                    widening_generation: generation,
                    widening_epoch: epoch
                  }, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000}
               )

      assert envelope_of(child).workers == 3
    end
  end

  describe "Astra R5 fix round" do
    test "retired recovery failure cannot recreate debt or revoke a post-resume widening",
         %{suffix: s} do
      child = spawn_child("retired-recovery-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # Reconciliation for the kill debt starts; capture
      # the stamp/sequence a debt-creating cast from that
      # era would carry.
      stamp_before_kill = Widening.contraction_stamp(child)
      seq_before_kill = Widening.envelope_seq(child)

      assert {:ok, _} = Widening.kill(child)
      assert envelope_of(child).workers == 3
      assert Widening.status().recoveries == %{}

      # Owner resume retires the kill; a new widening is
      # legitimate and in force in both organs.
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      # The old reconciliation's failed result finally
      # arrives, naming the retired kill debt. It must
      # act on nothing: no recreated debt, no fence, no
      # founding restoration over the new widening.
      retired_id = "kill-#{elem(stamp_before_kill, 0) + 1}-#{child}"

      GenServer.cast(
        Widening,
        {:reconciled, child, nil, retired_id, {child, {:error, :boom}}}
      )

      # A debt-creating cast from the same retired era is
      # likewise dropped.
      GenServer.cast(
        Widening,
        {:schedule_recovery, child, nil, :kill_restore_failed, stamp_before_kill, seq_before_kill}
      )

      Process.sleep(500)
      assert Widening.status().recoveries == %{}
      refute Widening.fenced?(child)
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6
    end

    test "delayed ordinary forward push after S3 convergence cannot resurrect cancelled bounds",
         %{suffix: s} do
      child = spawn_child("delayed-ordinary-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      # A adopts workers 3 -> 6; B adopts rate 100 -> 50
      # inheriting workers=6. B's ordinary S3 push is
      # delayed (never landed yet).
      assert {:ok, %{workers: 6}, _prev, ^child, _seq_a} = call.(%{workers: 6}, txn_a)

      assert {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, seq_b} =
               call.(%{rate_limit: 50}, txn_b)

      GenServer.cast(s5, {:finalize_self_amendment, txn_b})

      # Cancel A: S5 rebases to workers=3/rate=50 and the
      # convergence push lands in S3.
      GenServer.cast(s5, {:cancel_self_amendment, txn_a})

      assert_eventually(fn ->
        bounds = ChildS3.metrics(s3).bounds
        bounds.workers == 3 and bounds.rate_limit == 50
      end)

      # B's delayed ordinary push finally lands. Its
      # contraction stamp is still current, but its
      # envelope sequence is stale: refused at the valve,
      # converged bounds stand. Same for a parent push
      # carrying the stale sequence.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_b}
               )

      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 50, memory_mb: 256},
                 {:parent, generation, epoch, seq_b}
               )

      bounds = ChildS3.metrics(s3).bounds
      assert bounds.workers == 3 and bounds.rate_limit == 50
      envelope = envelope_of(child)
      assert envelope.workers == 3 and envelope.rate_limit == 50
    end

    test "ordinary push queued in S3 before a cancel is refused stale and cleanup does not resurrect",
         %{suffix: s} do
      child = spawn_child("queued-ordinary-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, %{workers: 6}, _prev, ^child, _seq_a} =
               GenServer.call(
                 s5,
                 {:self_amend, %{workers: 6},
                  %{txn: txn_a, widening_generation: generation, widening_epoch: epoch},
                  %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000}
               )

      :ok = ChildS3.set_bounds(s3, %{workers: 6, rate_limit: 100, memory_mb: 256})

      # B adopts rate=50 through the real seam; its push
      # queues behind the suspended valve.
      :erlang.suspend_process(s3)
      task = Task.async(fn -> Supervisor.self_scale_child(child, %{rate_limit: 50}) end)
      Process.sleep(500)
      assert envelope_of(child).rate_limit == 50

      # Cancel A while B's push is queued: the unwind
      # rebases B and queues convergence behind B's push.
      GenServer.cast(s5, {:cancel_self_amendment, txn_a})
      Process.sleep(500)
      envelope = envelope_of(child)
      assert envelope.workers == 3 and envelope.rate_limit == 50

      :erlang.resume_process(s3)

      # B's push is refused stale at the valve. Refused
      # means refused (Astra R7): B unwinds too — the
      # convergence queued by A's unwind must not carry
      # B's refused envelope into force, and B's cleanup
      # must not restore the pre-B envelope (workers=6).
      # Both organs finish at founding, matching the
      # refusal B's caller was told.
      assert {:error, :amendment_refused, :stale_envelope_sequence} =
               Task.await(task, 15_000)

      assert_eventually(fn ->
        bounds = ChildS3.metrics(s3).bounds
        bounds.workers == 3 and bounds.rate_limit == 100
      end)

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 100
      end)
    end

    test "kill landing during a slow belief read governs organ init", %{suffix: s} do
      child = "slow-belief-#{s}"
      namespace = "slow-belief-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "slow belief", limits: founding, cohesion_ceiling: %{workers: 8}}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      # The belief read stalls inside init, after the
      # first contraction check.
      :erlang.suspend_process(Process.whereis(BeliefSet))

      task =
        Task.async(fn ->
          ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)
        end)

      Process.sleep(500)

      # Kill lands during the read. The organ is not
      # reachable yet, so restoration fails honestly —
      # but the fence stands.
      assert {:error, _} = Widening.kill(child)
      assert Widening.fenced?(child)

      :erlang.resume_process(Process.whereis(BeliefSet))
      assert {:ok, s5} = Task.await(task, 15_000)

      # Revalidation after the read: founding only,
      # never the widened recorded envelope.
      assert ChildS5.metrics(s5).envelope == founding
      GenServer.stop(s5)
    end

    test "global kill enumerates a child between organ init and Lifecycle registration",
         %{suffix: s} do
      child = "reg-gap-#{s}"

      :ok =
        Beliefs.put_ns(child, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      config = %Config{
        node_id: child,
        parent_id: "root",
        workload: Cybernetic.Goldrush.WideningTest.Workload,
        purpose: "registration gap",
        s3_budgets: %{workers: 3},
        cohesion_ceiling: %{workers: 8},
        target: %{feed: nil}
      }

      grant = %{
        purpose: "registration gap",
        policies: [],
        limits: %{workers: 3, rate_limit: 100, memory_mb: 256},
        worker_kinds: nil,
        cohesion_ceiling: %{workers: 8},
        cohesion_kinds: nil,
        tool_acquisition: nil
      }

      # Organs initialized (widened belief restored) but
      # Lifecycle registration has not happened: exactly
      # the gap a directory-only enumeration misses.
      child_spec = %{
        id: child,
        start:
          {Cybernetic.VSM.Recursive.ChildVSM, :start_link,
           [
             [
               name: Supervisor.via(child, :root),
               child_id: child,
               grant: grant,
               spec: %{config: config}
             ]
           ]},
        restart: :temporary,
        type: :supervisor
      }

      assert {:ok, _pid} =
               DynamicSupervisor.start_child(
                 Cybernetic.VSM.Recursive.DynamicSup,
                 child_spec
               )

      assert envelope_of(child).workers == 6
      assert Supervisor.live_child_ids() |> Enum.member?(child)

      assert {:ok, _} = Widening.kill(:all)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert Widening.fenced?(child)
    end

    test "child registering under a standing kill installs founding only", %{suffix: s} do
      child = "reg-handshake-#{s}"

      :ok =
        Beliefs.put_ns(child, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      assert {:ok, _} = Widening.kill(:all)

      config = %Config{
        node_id: child,
        parent_id: "root",
        workload: Cybernetic.Goldrush.WideningTest.Workload,
        purpose: "registration handshake",
        s3_budgets: %{workers: 3},
        cohesion_ceiling: %{workers: 8},
        target: %{feed: nil}
      }

      assert {:ok, _pid, ^child} = NodeSupervisor.spawn_node(config)
      assert envelope_of(child).workers == 3
      assert Supervisor.get_child_metrics(child).worker_bound == 3
      assert Widening.fenced?(child)

      # Resume releases the fence; widening works again.
      assert {:ok, _} = Widening.resume(:all, @owner_token)
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6
    end
  end

  describe "Astra R6 fix round" do
    test "retired kill failure and identity-less completion cannot recreate debt",
         %{suffix: s} do
      child = spawn_child("retired-binding-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # The binding this kill operation captures at its
      # start: its version stamp and the envelope sequence
      # its failure would be decided under.
      kill_binding = {Widening.current_generation() + 1, Widening.child_epoch(child)}
      seq_at_kill = Widening.envelope_seq(child)

      assert {:ok, _} = Widening.kill(child)
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6

      # The old kill caller, paused past resume and
      # re-widening (e.g. in its audit), finally schedules
      # recovery for its restoration failure. It carries
      # the originating kill's retired stamp, so the
      # ledger drops it instead of letting it acquire
      # current authority.
      GenServer.cast(
        Widening,
        {:schedule_recovery, child, nil, :kill_restore_failed, kill_binding, seq_at_kill}
      )

      # An identity-less reconciliation completion is
      # likewise never legitimate: nil matching an absent
      # debt must not recreate retired debt.
      GenServer.cast(Widening, {:reconciled, child, nil, nil, {child, {:error, :boom}}})

      Process.sleep(500)
      assert Widening.status().recoveries == %{}
      refute Widening.fenced?(child)
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6
    end

    test "record-only reconciliation attempt carries an identity and completes",
         %{suffix: s, state_path: state_path} do
      child = spawn_child("attempt-identity-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # An interrupted widening record with no recovery
      # debt: startup reconciliation must mint a live
      # attempt identity for it before dispatch, and its
      # completion must act on that identity.
      stop_supervised!(Widening)
      decoded = state_path |> File.read!() |> Jason.decode!()

      widenings =
        Map.new(decoded["widenings"], fn {id, record} ->
          {id, Map.put(record, "status", "prepared")}
        end)

      File.write!(
        state_path,
        Jason.encode!(%{decoded | "widenings" => widenings, "recoveries" => %{}})
      )

      {:ok, _worker} = Widening.start_link(state_path: state_path, owner_token: @owner_token)

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Widening.status().recoveries == %{} end)

      assert Widening.status().widenings
             |> Map.values()
             |> Enum.all?(&(&1["status"] == "rolled_back"))

      GenServer.stop(Widening)
    end

    test "successor cleanup cannot restore an already-refused predecessor",
         %{suffix: s} do
      child = spawn_child("successor-cleanup-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      # A adopts workers 3 -> 6, push delayed. B adopts
      # 6 -> 8 retaining workers=6 as its previous
      # snapshot, push delayed.
      assert {:ok, %{workers: 6}, _prev, ^child, seq_a} = call.(%{workers: 6}, txn_a)

      assert {:ok, %{workers: 8}, %{workers: 6}, ^child, seq_b} =
               call.(%{workers: 8}, txn_b)

      # A's push is refused stale at the valve; the refusal
      # is reported to ChildS5 by transaction and A is
      # unwound, B rebased over founding.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 8

      # B's push now fails and its cleanup runs: it must
      # restore current legitimate authority (founding),
      # never A's refused workers=6 snapshot.
      assert {:ok, seq, %{workers: 3}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_b,
                 txn_b
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      assert envelope_of(child).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
    end

    test "successor cleanup before predecessor outcome still excludes unacked predecessor",
         %{suffix: s} do
      child = spawn_child("successor-first-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      deadline = System.monotonic_time(:millisecond) + 60_000
      commitments = %{workers: 0, memory_mb: 0, rate_limit: 0}
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      call = fn bounds, txn ->
        GenServer.call(
          s5,
          {:self_amend, bounds,
           %{txn: txn, widening_generation: generation, widening_epoch: epoch}, commitments,
           deadline}
        )
      end

      assert {:ok, %{workers: 6}, _prev, ^child, seq_a} = call.(%{workers: 6}, txn_a)
      assert {:ok, %{workers: 8}, _prev, ^child, seq_b} = call.(%{workers: 8}, txn_b)

      # B's cleanup lands before A's push outcome is known:
      # A is unacknowledged, so cleanup excludes it too.
      assert {:ok, seq, %{workers: 3}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_b,
                 txn_b
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      # A's delayed push is refused stale and acts on
      # nothing; founding stands in both organs.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
    end

    test "parent successor cleanup rebases over a refused self predecessor",
         %{suffix: s} do
      child = spawn_child("parent-successor-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, %{workers: 6}, _prev, ^child, seq_a} =
               GenServer.call(
                 s5,
                 {:self_amend, %{workers: 6},
                  %{txn: txn_a, widening_generation: generation, widening_epoch: epoch},
                  %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000}
               )

      # Parent amendment adopts rate=50 inheriting A's
      # workers=6; A's push is then refused stale and the
      # parent transaction rebases to workers=3/rate=50.
      assert {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, seq_b, txn_b} =
               ChildS5.amend(s5, %{rate_limit: 50}, {generation, epoch})

      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      assert_eventually(fn ->
        envelope = envelope_of(child)
        envelope.workers == 3 and envelope.rate_limit == 50
      end)

      # The parent push fails; its cleanup restores
      # founding, never the pre-parent workers=6 snapshot.
      assert {:ok, _seq, %{workers: 3, rate_limit: 100}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_b,
                 txn_b
               )

      assert envelope_of(child).workers == 3
    end

    test "retired cleanup, convergence, and cancel cannot contract post-resume authority",
         %{suffix: s} do
      child = spawn_child("retired-cleanup-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      stamp_before = Widening.contraction_stamp(child)
      seq_before = Widening.envelope_seq(child)
      {generation_before, epoch_before} = stamp_before

      assert {:ok, _} = Widening.kill(child)
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      assert envelope_of(child).workers == 6
      assert Supervisor.get_child_metrics(child).worker_bound == 6

      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}

      # Delayed pre-kill cleanup in ChildS5: obsolete
      # stamp, no contraction standing — acts on nothing.
      assert {:ok, _seq, %{workers: 6}} =
               ChildS5.restore_guarded(s5, founding, founding, stamp_before, :cleanup, seq_before)

      assert envelope_of(child).workers == 6

      # Delayed pre-kill cleanup re-push and convergence
      # in ChildS3: refused, valve stays widened, organs
      # do not split.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 founding,
                 {:restore, generation_before, epoch_before, seq_before}
               )

      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 founding,
                 {:converge, seq_before, generation_before, epoch_before}
               )

      assert envelope_of(child).workers == 6
      assert ChildS3.metrics(s3).bounds.workers == 6

      # A delayed cancellation of a pre-kill transaction
      # likewise acts on nothing after resume+re-widen.
      child2 = spawn_child("retired-cancel-#{s}", cohesion_ceiling: %{workers: 8})
      s5_2 = Supervisor.whereis(child2, :s5)
      txn_old = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, %{workers: 6}, _prev, ^child2, _seq} =
               GenServer.call(
                 s5_2,
                 {:self_amend, %{workers: 6},
                  %{
                    txn: txn_old,
                    widening_generation: Widening.current_generation(),
                    widening_epoch: Widening.child_epoch(child2)
                  }, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000}
               )

      assert {:ok, _} = Widening.kill(child2)
      assert {:ok, _} = Widening.resume(child2, @owner_token)
      assert {:ok, _env, _id} = Widening.widen(ask(child2, %{workers: 6}))

      GenServer.cast(s5_2, {:cancel_self_amendment, txn_old})
      _ = ChildS5.metrics(s5_2)
      assert envelope_of(child2).workers == 6
      assert Supervisor.get_child_metrics(child2).worker_bound == 6
    end

    test "kill and resume during a slow belief read still govern organ init",
         %{suffix: s} do
      child = "slow-belief-aba-#{s}"
      namespace = "slow-belief-aba-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "slow belief aba", limits: founding, cohesion_ceiling: %{workers: 8}}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      :erlang.suspend_process(Process.whereis(BeliefSet))

      task =
        Task.async(fn ->
          ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)
        end)

      Process.sleep(500)

      # Kill and owner resume both complete during the
      # read: no contraction stands when init revalidates,
      # but the stamp progressed, so the widened belief
      # is retired authority and founding stands.
      assert {:error, _} = Widening.kill(child)
      assert {:ok, _} = Widening.resume(child, @owner_token)
      refute Widening.fenced?(child)

      :erlang.resume_process(Process.whereis(BeliefSet))
      assert {:ok, s5} = Task.await(task, 15_000)
      assert ChildS5.metrics(s5).envelope == founding
      GenServer.stop(s5)
    end
  end

  describe "Astra R7 fix round" do
    test "two refused pushes leave neither transaction operative", %{suffix: s} do
      child = spawn_child("two-refused-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      # A adopts workers 3 -> 6, B adopts 6 -> 8. Both
      # pushes are delayed.
      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      {:ok, _env, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{workers: 8}, txn_b, generation, epoch)

      # A's delayed push is refused stale because B
      # advanced the sequence. Processing the refusal
      # unwinds A and rebases B; convergence to workers=8
      # is queued.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 8

      # B's original push is refused stale too. The
      # latest transaction's refusal is not an
      # acknowledgement and convergence must not carry
      # it: B unwinds, the convergence target recomputes
      # without it, and both organs finish at founding —
      # not at workers=8 with both pushes refused.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 8, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_b, txn_b}
               )

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> ChildS3.metrics(s3).bounds.workers == 3 end)
    end

    test "acknowledged successor stays operative over a refused predecessor",
         %{suffix: s} do
      child = spawn_child("acked-successor-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      {:ok, _env, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{workers: 8}, txn_b, generation, epoch)

      # B's push lands and acknowledges first: B
      # legitimately superseded A.
      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 8, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_b, txn_b}
               )

      # A's delayed push is refused stale and A unwinds;
      # the acknowledged successor remains operative in
      # both organs.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 8
      assert_eventually(fn -> ChildS3.metrics(s3).bounds.workers == 8 end)
    end

    test "cleanup naming an acknowledged-but-unclosed transaction unwinds it",
         %{suffix: s} do
      child =
        spawn_child("acked-cleanup-#{s}", cohesion_ceiling: %{workers: 8, rate_limit: 100})

      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      # A adopts workers=6. Its S3 call times out in the
      # caller, but the queued push lands and
      # acknowledges.
      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)

      # Before A's caller executes cleanup, B adopts only
      # rate_limit=50, inheriting workers=6.
      {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, _seq_b} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_b, generation, epoch)

      # A's cleanup names its transaction and original
      # sequence. The acknowledgement did not discard
      # A's identity: cleanup unwinds A's contribution
      # and rebases B — rate stays 50, workers return to
      # founding.
      assert {:ok, seq, %{workers: 3, rate_limit: 50}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_a,
                 txn_a
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      envelope = envelope_of(child)
      assert envelope.workers == 3 and envelope.rate_limit == 50
      bounds = ChildS3.metrics(s3).bounds
      assert bounds.workers == 3 and bounds.rate_limit == 50

      # Once an operation closes (push success reported),
      # its identity folds and a delayed cleanup naming
      # it acts on nothing.
      txn_c = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_c} =
        manual_adopt(s5, child, %{workers: 6}, txn_c, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_c, txn_c}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn_c})

      assert {:ok, _seq, %{workers: 6, rate_limit: 50}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_c,
                 txn_c
               )

      assert envelope_of(child).workers == 6
    end

    test "unrelated child's kill and resume are not acceptance of this child",
         %{suffix: s} do
      x = spawn_child("scope-x-#{s}", cohesion_ceiling: %{workers: 8})
      y = spawn_child("scope-y-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(x, :s5)
      s3 = Supervisor.whereis(x, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(x)
      txn_x = :erlang.unique_integer([:positive, :monotonic])

      # X adopts workers 3 -> 6, push delayed. Killing
      # unrelated Y increments the global generation and
      # fences only Y.
      {:ok, _env, _prev, ^x, seq_x} =
        manual_adopt(s5, x, %{workers: 6}, txn_x, generation, epoch)

      assert {:ok, _} = Widening.kill(y)
      assert Widening.fenced?(y)
      refute Widening.fenced?(x)
      refute Widening.contracted?(x)

      # X's push is not refused by Y's kill: no scope
      # event applied to X, so its guard is still
      # current and the widening lands in both organs.
      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_x, txn_x}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(x).workers == 6
      assert ChildS3.metrics(s3).bounds.workers == 6

      # Resuming Y is likewise not owner acceptance of
      # X's unfinished operation: X's cleanup still
      # unwinds its transaction to founding instead of
      # folding workers=6 into accepted history.
      assert {:ok, _} = Widening.resume(y, @owner_token)

      assert {:ok, seq, %{workers: 3}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_x,
                 txn_x
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      assert envelope_of(x).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
    end

    test "successor cleanup retains an unacknowledged tighten predecessor",
         %{suffix: s} do
      child =
        spawn_child("tighten-retained-#{s}", cohesion_ceiling: %{workers: 8, rate_limit: 100})

      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_t = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      # Tighten workers 6 -> 4, push delayed and never
      # acknowledged. Successor B adopts rate_limit=50.
      assert {:ok, %{workers: 4}, _prev, ^child, _seq_t} =
               GenServer.call(
                 s5,
                 {:tighten, %{workers: 4}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000, txn_t, {generation, epoch}}
               )

      {:ok, %{workers: 4, rate_limit: 50}, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_b, generation, epoch)

      # B's cleanup unwinds B only: the unacknowledged
      # tighten predecessor is retained, so the envelope
      # stays tightened at workers=4 instead of widening
      # back to the pre-tighten workers=6.
      assert {:ok, seq, %{workers: 4, rate_limit: 100}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 4, rate_limit: 100, memory_mb: 256},
                 %{workers: 4, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_b,
                 txn_b
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 4, rate_limit: 100, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      assert envelope_of(child).workers == 4
      assert ChildS3.metrics(s3).bounds.workers == 4
    end

    test "rebase across a tighten clamps instead of widening to the tightened value",
         %{suffix: s} do
      child = spawn_child("tighten-clamp-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_t = :erlang.unique_integer([:positive, :monotonic])

      # A widens workers 3 -> 6 (unacknowledged), then a
      # tighten narrows 6 -> 4.
      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert {:ok, %{workers: 4}, _prev, ^child, _seq_t} =
               GenServer.call(
                 s5,
                 {:tighten, %{workers: 4}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000, txn_t, {generation, epoch}}
               )

      # A's push is refused stale and A unwinds. The
      # tighten rebases over founding as a clamp:
      # workers stays at founding 3, never widening to
      # the tightened value 4 without A's audit.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 3
      assert_eventually(fn -> ChildS3.metrics(s3).bounds.workers == 3 end)
    end

    test "pre-rebase push outcome cannot alias onto the rebased transaction",
         %{suffix: s} do
      child = spawn_child("outcome-alias-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      {:ok, _env, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{workers: 8}, txn_b, generation, epoch)

      # A is refused and unwinds; B rebases onto a new
      # push generation carried by convergence.
      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 8

      # A late acknowledgement naming B's pre-rebase
      # push generation acks nothing: B stays nameable
      # and its cleanup still unwinds it to founding.
      GenServer.cast(s5, {:push_outcome, txn_b, seq_b, :acked})
      _ = ChildS5.metrics(s5)

      assert {:ok, _seq, %{workers: 3}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_b,
                 txn_b
               )

      assert envelope_of(child).workers == 3
      assert_eventually(fn -> ChildS3.metrics(s3).bounds.workers == 3 end)

      # Late outcomes for the unwound transactions act
      # on nothing in either organ.
      GenServer.cast(s5, {:push_outcome, txn_a, seq_a, :acked})
      GenServer.cast(s5, {:push_outcome, txn_b, seq_b, {:refused, :stale_convergence}})
      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
    end

    test "init stamp carried through registration governs after kill and resume",
         %{suffix: s} do
      child = "init-stamp-#{s}"
      namespace = "init-stamp-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "init stamp", limits: founding, cohesion_ceiling: %{workers: 8}}

      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      # Organ init installs the widened belief under the
      # scope stamp current at init; registration has not
      # happened yet.
      assert {:ok, s5} =
               ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope.workers == 6

      # Owner resume for this scope completes after init
      # (the kill+resume pair's acceptance half): no
      # contraction stands, but acceptance after the
      # init stamp retires the belief-restored envelope.
      assert {:ok, _} = Widening.resume(child, @owner_token)
      refute Widening.fenced?(child)

      # The registration handshake validates the carried
      # init stamp inside the handler: founding installs.
      assert {:ok, _seq, %{workers: 3}, true} = ChildS5.validate_init_stamp(s5)
      assert ChildS5.metrics(s5).envelope == founding

      # A second validation is a no-op at founding.
      assert {:ok, _seq, %{workers: 3}, false} = ChildS5.validate_init_stamp(s5)
      GenServer.stop(s5)
    end
  end

  describe "Astra R8 fix round" do
    test "retention expiry unwinds an acknowledged-but-unclosed widening",
         %{suffix: s} do
      child =
        spawn_child("expiry-unwind-#{s}", cohesion_ceiling: %{workers: 8, rate_limit: 100})

      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      # A adopts workers 3 -> 6; its late push
      # acknowledges, but no close report ever arrives —
      # the caller never reported success.
      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert envelope_of(child).workers == 6

      # Retention expires. B adopts only rate_limit=50;
      # the sweep before B's adoption must unwind A
      # conservatively, not fold it as accepted history.
      expire_txn(s5, txn_a)

      {:ok, %{workers: 3, rate_limit: 50}, _prev, ^child, _seq_b} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_b, generation, epoch)

      # A's delayed cleanup acts on a retired identity:
      # B's rate stands, A's workers contribution is gone
      # in both organs — never permanent.
      assert {:ok, seq, %{workers: 3, rate_limit: 50}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 %{workers: 3, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_a,
                 txn_a
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {:restore, generation, epoch, seq}
               )

      assert envelope_of(child).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
      assert ChildS3.metrics(s3).bounds.rate_limit == 50
    end

    test "pruned tighten identity is tombstoned; delayed cleanup cannot undo it",
         %{suffix: s} do
      child =
        spawn_child("prune-tighten-#{s}", cohesion_ceiling: %{workers: 8, rate_limit: 100})

      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_t = :erlang.unique_integer([:positive, :monotonic])

      # T tightens workers 6 -> 4; push acknowledges
      # without caller closure.
      assert {:ok, %{workers: 4}, _prev, ^child, seq_t} =
               GenServer.call(
                 s5,
                 {:tighten, %{workers: 4}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000, txn_t, {generation, epoch}}
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 4, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_t, txn_t}
               )

      _ = ChildS5.metrics(s5)

      # Retention expires; an already-expired amendment
      # invokes the sweep and is refused, sequence
      # unchanged. The tighten folds — with its identity
      # tombstoned, not pruned away.
      expire_txn(s5, txn_t)
      seq_before = ChildS5.metrics(s5).envelope_seq

      assert {:error, :amendment_refused, :stale_request} =
               GenServer.call(
                 s5,
                 {:amend, %{workers: 5}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) - 1_000,
                  :erlang.unique_integer([:positive, :monotonic]), {generation, epoch}}
               )

      assert ChildS5.metrics(s5).envelope_seq == seq_before
      assert envelope_of(child).workers == 4

      # T's delayed timeout cleanup naming its
      # transaction acts on the tombstone: workers
      # stays 4, never restored to the snapshot's 6.
      assert {:ok, _seq, %{workers: 4}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_t,
                 txn_t
               )

      # Identity-less legacy cleanup carrying the current
      # sequence is clamped the same way.
      current_seq = ChildS5.metrics(s5).envelope_seq

      assert {:ok, _seq, %{workers: 4}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 current_seq,
                 nil
               )

      assert envelope_of(child).workers == 4
      assert ChildS3.metrics(s3).bounds.workers == 4
    end

    test "organ restart restores committed history only, never an unfinished adoption",
         %{suffix: s} do
      child = "restart-committed-#{s}"
      namespace = "restart-committed-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      grant = %{purpose: "restart committed", limits: founding, cohesion_ceiling: %{workers: 8}}
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, s5} =
               ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      # A adopts workers=6 without acknowledgement. The
      # persisted record is the committed envelope —
      # founding — not the candidate.
      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert ChildS5.metrics(s5).envelope.workers == 6
      assert {:ok, %{workers: 3}} = Beliefs.read_ns(namespace, "s5:envelope")

      # Restart: founding restores with an empty stack.
      # A's subsequent refusal and cleanup act on
      # nothing; workers=6 never becomes history.
      GenServer.stop(s5)

      assert {:ok, s5} =
               ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope == founding
      GenServer.cast(s5, {:push_outcome, txn_a, seq_a, {:refused, :stale_convergence}})
      _ = ChildS5.metrics(s5)
      assert ChildS5.metrics(s5).envelope == founding

      assert {:ok, _seq, %{workers: 3}} =
               ChildS5.restore_guarded(
                 s5,
                 founding,
                 founding,
                 {generation, epoch},
                 :cleanup,
                 seq_a,
                 txn_a
               )

      # A completed widening (closed end to end) IS
      # committed history and survives restart.
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, _seq_b} =
        manual_adopt(s5, child, %{workers: 6}, txn_b, generation, epoch)

      assert :ok = GenServer.call(s5, {:close_txn, txn_b})
      assert {:ok, %{workers: 6}} = Beliefs.read_ns(namespace, "s5:envelope")
      GenServer.stop(s5)

      assert {:ok, s5} =
               ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope.workers == 6

      # A retained tighten is committed too: unacked and
      # unclosed, it still survives restart, and its
      # delayed cleanup cannot undo it afterwards.
      txn_t = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, %{workers: 4}, _prev, ^child, seq_t} =
               GenServer.call(
                 s5,
                 {:tighten, %{workers: 4}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000, txn_t, {generation, epoch}}
               )

      assert {:ok, %{workers: 4}} = Beliefs.read_ns(namespace, "s5:envelope")
      GenServer.stop(s5)

      assert {:ok, s5} =
               ChildS5.start_link(child_id: child, grant: grant, belief_namespace: namespace)

      assert ChildS5.metrics(s5).envelope.workers == 4

      assert {:ok, _seq, %{workers: 4}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_t,
                 txn_t
               )

      GenServer.stop(s5)
    end

    test "transaction-state model: expiry, pruning, restart, delayed cleanup",
         %{suffix: s} do
      # Model invariant, asserted after every transition
      # in both organs: no unfinished, refused, or
      # expired contribution is ever permanent accepted
      # history, no delayed cleanup ever undoes a
      # committed tighten or resurrects a refused
      # widening, a completed successor behind an
      # unfinished predecessor is committed history that
      # survives restart, and a delayed close after
      # expiry reports refusal, never success. Committed
      # history here is exactly: rate_limit=50 (closed),
      # then rate_limit=40 (tighten, folded by expiry),
      # then rate_limit=30 (closed successor behind an
      # unfinished widening, across a restart). Workers
      # never leaves founding in committed history. The
      # organs are a registered standalone pair with a
      # belief namespace, so the restart leg restores
      # from the persisted committed envelope.
      child = "txn-model-#{s}"
      namespace = child
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      {s5, s3} = start_organ_pair(child, namespace, founding)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)

      assert_both = fn workers, rate ->
        assert_eventually(fn ->
          bounds = ChildS3.metrics(Supervisor.whereis(child, :s3)).bounds

          envelope_of(child).workers == workers and
            envelope_of(child).rate_limit == rate and
            bounds.workers == workers and
            bounds.rate_limit == rate
        end)
      end

      # 1. Unfinished widening A (acked, unclosed).
      txn_a = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)
      assert_both.(6, 100)

      # 2. Expiry + successor B: A unwinds, B (rate=50)
      # closes end to end and becomes committed history.
      expire_txn(s5, txn_a)
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, %{workers: 3, rate_limit: 50}, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_b, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_b, txn_b}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn_b})
      assert_both.(3, 50)

      # B folded as committed history: a repeated close
      # still confirms success.
      assert :ok = GenServer.call(s5, {:close_txn, txn_b})

      # 3. Delayed cleanups for A and B act on retired
      # identities; committed history stands.
      for {txn, seq} <- [{txn_a, seq_a}, {txn_b, seq_b}] do
        assert {:ok, _seq, %{workers: 3, rate_limit: 50}} =
                 ChildS5.restore_guarded(
                   s5,
                   founding,
                   founding,
                   {generation, epoch},
                   :cleanup,
                   seq,
                   txn
                 )
      end

      assert_both.(3, 50)

      # 4. Tighten T (rate 50 -> 40), acked, unclosed;
      # expiry folds it with a tombstone.
      txn_t = :erlang.unique_integer([:positive, :monotonic])

      assert {:ok, %{rate_limit: 40}, _prev, ^child, seq_t} =
               GenServer.call(
                 s5,
                 {:tighten, %{rate_limit: 40}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) + 60_000, txn_t, {generation, epoch}}
               )

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 40, memory_mb: 256},
                 {:self, generation, epoch, seq_t, txn_t}
               )

      _ = ChildS5.metrics(s5)
      expire_txn(s5, txn_t)

      assert {:error, :amendment_refused, :stale_request} =
               GenServer.call(
                 s5,
                 {:amend, %{workers: 5}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) - 1_000,
                  :erlang.unique_integer([:positive, :monotonic]), {generation, epoch}}
               )

      assert_both.(3, 40)

      # The expiry-folded tighten is committed history:
      # its delayed close confirms, unlike an expired
      # widening's.
      assert :ok = GenServer.call(s5, {:close_txn, txn_t})

      # 5. Delayed tighten cleanup, named and
      # identity-less, never undoes the tighten.
      assert {:ok, _seq, %{workers: 3, rate_limit: 40}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 seq_t,
                 txn_t
               )

      current_seq = ChildS5.metrics(s5).envelope_seq

      assert {:ok, _seq, %{workers: 3, rate_limit: 40}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 current_seq,
                 nil
               )

      assert_both.(3, 40)

      # 6. Refused widening C never becomes operative,
      # and its delayed cleanup resurrects nothing.
      txn_c = :erlang.unique_integer([:positive, :monotonic])
      txn_d = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_c} =
        manual_adopt(s5, child, %{workers: 8}, txn_c, generation, epoch)

      {:ok, _env, _prev, ^child, seq_d} =
        manual_adopt(s5, child, %{workers: 7}, txn_d, generation, epoch)

      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 8, rate_limit: 40, memory_mb: 256},
                 {:self, generation, epoch, seq_c, txn_c}
               )

      # Sync behind C's refusal outcome: C unwinds and
      # D rebases onto a new push generation, so D's
      # pre-rebase push below is stale deterministically,
      # not by handler race.
      _ = ChildS5.metrics(s5)

      assert {:error, :stale_convergence} =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 7, rate_limit: 40, memory_mb: 256},
                 {:self, generation, epoch, seq_d, txn_d}
               )

      assert_both.(3, 40)

      assert {:ok, _seq, %{workers: 3, rate_limit: 40}} =
               ChildS5.restore_guarded(
                 s5,
                 founding,
                 founding,
                 {generation, epoch},
                 :cleanup,
                 seq_c,
                 txn_c
               )

      assert_both.(3, 40)

      # 7. Completed successor F (rate 40 -> 30, closed)
      # behind unfinished predecessor E (workers=6,
      # acked, unclosed): committed history is workers
      # founding with rate=30, and restarting both
      # organs restores exactly that — F's restriction
      # is not discarded with E, and E never promotes.
      txn_e = :erlang.unique_integer([:positive, :monotonic])
      txn_f = :erlang.unique_integer([:positive, :monotonic])

      {:ok, %{workers: 6, rate_limit: 40}, _prev, ^child, seq_e} =
        manual_adopt(s5, child, %{workers: 6}, txn_e, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 40, memory_mb: 256},
                 {:self, generation, epoch, seq_e, txn_e}
               )

      _ = ChildS5.metrics(s5)

      {:ok, %{workers: 6, rate_limit: 30}, _prev, ^child, seq_f} =
        manual_adopt(s5, child, %{rate_limit: 30}, txn_f, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 30, memory_mb: 256},
                 {:self, generation, epoch, seq_f, txn_f}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn_f})
      assert_both.(6, 30)
      assert {:ok, %{workers: 3, rate_limit: 30}} = Beliefs.read_ns(namespace, "s5:envelope")

      {s5, s3} = restart_organ_pair(child, namespace, founding, s5, s3)
      assert_both.(3, 30)

      # 8. Delayed close after expiry reports refusal:
      # G widens and acknowledges without closing,
      # expiry unwinds it, and its close then answers
      # {:error, :txn_retired} with both organs standing
      # at committed history.
      txn_g = :erlang.unique_integer([:positive, :monotonic])

      {:ok, %{workers: 6, rate_limit: 30}, _prev, ^child, seq_g} =
        manual_adopt(s5, child, %{workers: 6}, txn_g, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 30, memory_mb: 256},
                 {:self, generation, epoch, seq_g, txn_g}
               )

      _ = ChildS5.metrics(s5)
      assert_both.(6, 30)
      expire_txn(s5, txn_g)

      assert {:error, :amendment_refused, :stale_request} =
               GenServer.call(
                 s5,
                 {:amend, %{workers: 5}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                  System.monotonic_time(:millisecond) - 1_000,
                  :erlang.unique_integer([:positive, :monotonic]), {generation, epoch}}
               )

      assert_both.(3, 30)
      assert {:error, :txn_retired} = GenServer.call(s5, {:close_txn, txn_g})
      assert_both.(3, 30)

      GenServer.stop(s3)
      GenServer.stop(s5)
    end
  end

  describe "Astra R9 fix round" do
    test "restart preserves a completed successor behind an unfinished predecessor",
         %{suffix: s} do
      # Exact Astra interleaving: founding workers=3,
      # rate_limit=100. A adopts workers=6 and
      # acknowledges without closing. B adopts
      # rate_limit=50, acknowledges, and closes. The
      # committed record must hold workers=3 rate=50 —
      # B's completed restriction is not discarded with
      # unfinished A — and restarting both organs
      # restores exactly that in both.
      child = "restart-successor-#{s}"
      namespace = child
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      {s5, s3} = start_organ_pair(child, namespace, founding)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{workers: 6}, txn_a, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)

      {:ok, %{workers: 6, rate_limit: 50}, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_b, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_b, txn_b}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn_b})

      # Live organs hold both contributions; the belief
      # holds only the completed one.
      assert envelope_of(child).workers == 6
      assert envelope_of(child).rate_limit == 50
      assert ChildS3.metrics(s3).bounds.workers == 6
      assert ChildS3.metrics(s3).bounds.rate_limit == 50
      assert {:ok, %{workers: 3, rate_limit: 50}} = Beliefs.read_ns(namespace, "s5:envelope")

      # Closing B again, still stacked behind A,
      # confirms again.
      assert :ok = GenServer.call(s5, {:close_txn, txn_b})

      {s5, s3} = restart_organ_pair(child, namespace, founding, s5, s3)

      assert envelope_of(child).workers == 3
      assert envelope_of(child).rate_limit == 50
      assert ChildS3.metrics(s3).bounds.workers == 3
      assert ChildS3.metrics(s3).bounds.rate_limit == 50

      GenServer.stop(s3)
      GenServer.stop(s5)
    end

    test "restart preserves a completed widening successor behind an unfinished predecessor",
         %{suffix: s} do
      # Mirror image: A adopts rate_limit=50 and
      # acknowledges without closing; B widens workers
      # to 8, acknowledges, and closes. Restart keeps
      # B's completed widening and drops A.
      child = "restart-widening-successor-#{s}"
      namespace = child
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}
      {s5, s3} = start_organ_pair(child, namespace, founding)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn_a = :erlang.unique_integer([:positive, :monotonic])
      txn_b = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq_a} =
        manual_adopt(s5, child, %{rate_limit: 50}, txn_a, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_a, txn_a}
               )

      _ = ChildS5.metrics(s5)

      {:ok, %{workers: 8, rate_limit: 50}, _prev, ^child, seq_b} =
        manual_adopt(s5, child, %{workers: 8}, txn_b, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 8, rate_limit: 50, memory_mb: 256},
                 {:self, generation, epoch, seq_b, txn_b}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn_b})
      assert {:ok, %{workers: 8, rate_limit: 100}} = Beliefs.read_ns(namespace, "s5:envelope")

      {s5, s3} = restart_organ_pair(child, namespace, founding, s5, s3)

      assert envelope_of(child).workers == 8
      assert envelope_of(child).rate_limit == 100
      assert ChildS3.metrics(s3).bounds.workers == 8
      assert ChildS3.metrics(s3).bounds.rate_limit == 100

      GenServer.stop(s3)
      GenServer.stop(s5)
    end

    test "expiry retires the operation and its delayed caller is refused, not told success",
         %{suffix: s} do
      # Exact Astra interleaving through the public
      # scale_child/3: the caller is suspended while
      # ChildS3 acknowledges workers=6, A advances past
      # deadline+grace, an already-expired amendment
      # triggers the sweep and is refused, both organs
      # converge to founding, and the resumed caller is
      # answered {:error, :amendment_refused,
      # :txn_retired} — never {:ok, workers=6} over
      # organs standing at founding.
      child = spawn_child("expiry-close-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)

      :erlang.suspend_process(s3)
      task = Task.async(fn -> Supervisor.scale_child(child, %{workers: 6}) end)

      # Adoption is finalized and the push is queued in
      # the suspended valve: the caller is inside the
      # push, before any acknowledgement.
      assert_eventually(fn ->
        match?([%{finalized: true}], :sys.get_state(s5).self_adoptions) and
          elem(Process.info(s3, :message_queue_len), 1) > 0
      end)

      [%{txn: txn_a}] = :sys.get_state(s5).self_adoptions
      expire_txn(s5, txn_a)

      # Suspend the caller itself, then let the valve
      # acknowledge: the ack lands in both organs while
      # the caller cannot proceed to close.
      :erlang.suspend_process(task.pid)
      :erlang.resume_process(s3)

      try do
        assert_eventually(fn -> ChildS3.metrics(s3).bounds.workers == 6 end)
        _ = ChildS5.metrics(s5)
        assert envelope_of(child).workers == 6

        # Already-expired amendment triggers the sweep
        # and is refused; A unwinds and both organs
        # converge to founding.
        assert {:error, :amendment_refused, :stale_request} =
                 GenServer.call(
                   s5,
                   {:amend, %{workers: 5}, %{workers: 0, memory_mb: 0, rate_limit: 0},
                    System.monotonic_time(:millisecond) - 1_000,
                    :erlang.unique_integer([:positive, :monotonic]), {generation, epoch}}
                 )

        assert envelope_of(child).workers == 3

        assert_eventually(fn ->
          envelope_of(child).workers == 3 and
            ChildS3.metrics(s3).bounds.workers == 3
        end)
      after
        if Process.alive?(task.pid) do
          try do
            :erlang.resume_process(task.pid)
          rescue
            ArgumentError -> :ok
          end
        end
      end

      # The resumed caller's close finds no transaction:
      # refusal, and both organs remain at founding.
      assert {:error, :amendment_refused, :txn_retired} = Task.await(task, 15_000)
      assert envelope_of(child).workers == 3
      assert ChildS3.metrics(s3).bounds.workers == 3
    end

    test "identity-less sequence-less cleanup cannot narrow committed history",
         %{suffix: s} do
      # Neon R8 point 5: a delayed snapshot naming no
      # transaction and no envelope sequence, under a
      # current stamp with no fence standing, acts on
      # nothing — clamping it would silently regress a
      # committed widening. The fenced founding path is
      # unchanged (covered by the cleanup-fallback
      # test).
      child = spawn_child("identity-less-#{s}", cohesion_ceiling: %{workers: 8})
      s5 = Supervisor.whereis(child, :s5)
      s3 = Supervisor.whereis(child, :s3)
      generation = Widening.current_generation()
      epoch = Widening.child_epoch(child)
      txn = :erlang.unique_integer([:positive, :monotonic])

      {:ok, _env, _prev, ^child, seq} =
        manual_adopt(s5, child, %{workers: 6}, txn, generation, epoch)

      assert :ok =
               ChildS3.set_bounds(
                 s3,
                 %{workers: 6, rate_limit: 100, memory_mb: 256},
                 {:self, generation, epoch, seq, txn}
               )

      assert :ok = GenServer.call(s5, {:close_txn, txn})
      current_seq = ChildS5.metrics(s5).envelope_seq

      assert {:ok, ^current_seq, %{workers: 6, rate_limit: 100}} =
               ChildS5.restore_guarded(
                 s5,
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 %{workers: 3, rate_limit: 50, memory_mb: 256},
                 {generation, epoch},
                 :cleanup,
                 nil,
                 nil
               )

      assert envelope_of(child).workers == 6
      assert envelope_of(child).rate_limit == 100
      assert ChildS3.metrics(s3).bounds.workers == 6
      assert ChildS3.metrics(s3).bounds.rate_limit == 100

      # Committed identity survived the no-op cleanup:
      # closing it again still confirms.
      assert :ok = GenServer.call(s5, {:close_txn, txn})
    end
  end

  # A registered standalone organ pair with a belief
  # namespace: ChildS5 persists the committed envelope,
  # ChildS3 reads ChildS5's restored envelope at start,
  # and push outcomes/convergence reach both organs by
  # registration — the restart shape the model and R9
  # tests exercise.
  defp start_organ_pair(child, namespace, founding) do
    grant = %{
      purpose: "organ pair",
      limits: founding,
      cohesion_ceiling: %{workers: 8, rate_limit: 100}
    }

    {:ok, s5} =
      ChildS5.start_link(
        name: Supervisor.via(child, :s5),
        child_id: child,
        grant: grant,
        belief_namespace: namespace
      )

    {:ok, s3} =
      ChildS3.start_link(
        name: Supervisor.via(child, :s3),
        child_id: child,
        quotas: founding,
        cohesion_ceiling: %{workers: 8, rate_limit: 100},
        check_interval_ms: 60_000
      )

    {s5, s3}
  end

  defp restart_organ_pair(child, namespace, founding, s5, s3) do
    GenServer.stop(s3)
    GenServer.stop(s5)
    start_organ_pair(child, namespace, founding)
  end

  # Advance a transaction past its retention window
  # (deadline + grace) in organ state — the same
  # timestamp advance Astra's retention probes used.
  defp expire_txn(s5, txn) do
    :sys.replace_state(s5, fn state ->
      stack =
        Enum.map(state.self_adoptions, fn adoption ->
          if adoption.txn == txn do
            %{adoption | deadline: System.monotonic_time(:millisecond) - 120_000}
          else
            adoption
          end
        end)

      %{state | self_adoptions: stack}
    end)

    :ok
  end

  # ---------------------------------------------------------------
  # Not-applicable contraction cure (UNI-asy3 recovery-cure
  # leg, 2026-12-24): a contraction is verified NOT
  # APPLICABLE only for a target outside the widening
  # topology (no organs, not a live child, no widening
  # record). A genuine child's debt — organs present, a
  # widening standing — is untouched by the cure: it
  # fences until reconciliation verifies the contraction,
  # and only kill-origin debts are retirable by an owner
  # resume, by ORIGIN, however reconciliation has since
  # mutated their current reason.
  # ---------------------------------------------------------------

  describe "not-applicable contraction cure" do
    test "genuine kill debt fences until reconciliation verifies the contraction",
         %{suffix: s} do
      child = spawn_child("genuine-debt-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)

      # The organ EXISTS (suspended): the contraction is
      # applicable and unverified — a real debt, and the
      # cure must not touch it.
      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)
      assert Widening.fenced?(child)
      assert Map.has_key?(Widening.status().recoveries, child)

      # Creation is refused while the child stands killed
      # with an unverified contraction (the refusal is the
      # kill fence's own; the debt-specific fencing is
      # pinned by the resume-window fixtures below).
      assert {:error, :widening_killed} = Widening.widen(ask(child, %{workers: 5}))

      :erlang.resume_process(s5)

      assert_eventually(fn -> envelope_of(child).workers == 3 end)
      assert_eventually(fn -> Widening.status().recoveries == %{} end)

      # The debt is gone; the fence that remains is the
      # KILL's own, and the owner's resume now opens it
      # cleanly — no debt is left to re-close it.
      assert Widening.fenced?(child)
      assert {:ok, _report} = Widening.resume(child, @owner_token)
      refute Widening.fenced?(child)
    end

    test "a crashed child's surviving widening record still owes its contraction",
         %{suffix: s} do
      child = spawn_child("crashed-record-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      # The child crashes outright while widened: organs
      # dead, registration gone. What survives is the
      # ledger's widening record (adopted, non-terminal)
      # — the durable limb of the applicability evidence.
      Supervisor.kill_child(child)

      assert_eventually(fn ->
        Supervisor.whereis(child, :s5) == nil and Supervisor.whereis(child, :s3) == nil
      end)

      refute child in Supervisor.live_child_ids()

      # The record itself still stands, non-terminal.
      assert %{"status" => "adopted"} =
               Widening.status().widenings
               |> Map.values()
               |> Enum.find(&(&1["child_id"] == child))

      # Isolate the record limb: no persisted envelope
      # belief may answer for this child either.
      Beliefs.remove_ns(child, "s5:envelope")
      assert {:error, :not_found} = Beliefs.read_ns(child, "s5:envelope")

      # The kill's restore cannot verify, the contraction
      # is applicable on the record alone, and the debt
      # stands: fail closed, never not-applicable.
      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)
      assert Widening.fenced?(child)
      assert Map.has_key?(Widening.status().recoveries, child)
    end

    test "a missing belief store leaves a belief-only child applicable — the debt stands",
         %{suffix: s} do
      child = "store-down-#{s}"
      namespace = "store-down-#{s}"
      founding = %{workers: 3, rate_limit: 100, memory_mb: 256}

      # A child holding ONLY a persisted widened belief:
      # no organs, no widening record (the Astra R4/R5/R6
      # shape the belief limb exists for).
      :ok =
        Beliefs.put_ns(namespace, "s5:envelope", %{workers: 6, rate_limit: 100, memory_mb: 256})

      # The store goes DOWN — stopped, not suspended.
      # Its absence is an outage, not evidence: with no
      # store-less declaration in this deployment, the
      # kill must read the contraction as applicable and
      # unverified. (The pre-cure liveness reading —
      # whereis == nil ⇒ no evidence — read exactly this
      # moment as "never a child" and opened the fence:
      # Opus bundle-A HOLD, cured by static declaration.)
      stop_supervised!(BeliefSet)

      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)
      assert Widening.fenced?(child)
      assert Map.has_key?(Widening.status().recoveries, child)

      # The store returns and the organs start under the
      # standing fence (registered, as a real spawn
      # registers them): founding only, and reconciliation
      # then verifies the contraction against the live
      # organs and retires the debt through its normal
      # path.
      start_supervised!({BeliefSet, node_id: "widening-test-#{s}"})

      {s5, _s3} = start_organ_pair(child, namespace, founding)

      assert ChildS5.metrics(s5).envelope == founding
      assert_eventually(fn -> Widening.status().recoveries == %{} end)
      GenServer.stop(s5)
    end

    test "owner resume retires a kill debt reconciliation already attempted",
         %{suffix: s} do
      child = spawn_child("resume-after-reconcile-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)

      assert {:error, {:kill_restore_failed, _failures}} = Widening.kill(child)

      # A reconciliation attempt runs against the
      # suspended organ and fails: the debt's current
      # reason mutates to reconcile_failed — the exact
      # mutation that made the live origination debt
      # unretirable by resume. Its ORIGIN stays the kill.
      assert_eventually(fn ->
        match?(%{"reason" => "reconcile_failed"}, Widening.status().recoveries[child])
      end)

      assert Widening.status().recoveries[child]["origin"] == "kill_restore_failed"

      # The owner resume retires the kill debt by origin:
      # the fence opens even though this contraction was
      # never verified — the owner accepts the current
      # envelope state, the standing resume semantics.
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert Widening.status().recoveries == %{}
      refute Widening.fenced?(child)

      :erlang.resume_process(s5)

      # Acceptance is real: the widened envelope the
      # resume accepted is still in force.
      assert envelope_of(child).workers == 6
    end

    test "owner resume does not retire a rollback debt", %{suffix: s} do
      child = spawn_child("rollback-debt-resume-#{s}", cohesion_ceiling: %{workers: 8})
      assert {:ok, _env, _id} = Widening.widen(ask(child, %{workers: 6}))

      s5 = Supervisor.whereis(child, :s5)
      :erlang.suspend_process(s5)

      assert {:error, :child_unavailable} = Widening.rollback(child, retries: 0)
      assert Widening.status().recoveries[child]["origin"] == "rollback_failed"
      assert Widening.fenced?(child)

      # Let reconciliation attempt and fail FIRST, so the
      # debt's current reason has mutated exactly as the
      # kill-side fixture's does — a retirement rule keyed
      # on the current reason (the pre-cure bug class,
      # widened) would retire this debt at the resume
      # below. The origin must be what governs.
      assert_eventually(fn ->
        match?(%{"reason" => "reconcile_failed"}, Widening.status().recoveries[child])
      end)

      assert Widening.status().recoveries[child]["origin"] == "rollback_failed"

      # A rollback debt is not the owner's kill to accept
      # away: resume leaves it standing, fence closed,
      # still owing a verified founding restoration.
      assert {:ok, _} = Widening.resume(child, @owner_token)
      assert Map.has_key?(Widening.status().recoveries, child)
      assert Widening.fenced?(child)

      :erlang.resume_process(s5)

      # The mutation wait above consumed the in-flight
      # reconcile attempt, and reconciliation retries
      # back off (delay = min(60s, 5s x (attempts + 1)))
      # after repeated failures — the discharge measured
      # ~10s out; the 40s fuse is 4x that and covers the
      # backoff steps this test can accumulate.
      assert_eventually(fn -> envelope_of(child).workers == 3 end, 400)
      assert_eventually(fn -> Widening.status().recoveries == %{} end)
      refute Widening.fenced?(child)
    end
  end

  defp assert_eventually(fun, attempts \\ 50) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condition not met in time")

      true ->
        Process.sleep(100)
        assert_eventually(fun, attempts - 1)
    end
  end
end

defmodule Cybernetic.Goldrush.WideningTest.FakeLog do
  @moduledoc """
  Test double for the audit log process (registered under
  the real log's name): records synchronously, except the
  widening-adopted record, which it holds open until the
  test releases it and then fails — the exact window in
  which a completed kill must stay final.
  """
  use GenServer

  def start_link(test_pid) do
    GenServer.start_link(__MODULE__, test_pid, name: Cybernetic.Audit.Log)
  end

  @impl true
  def init(test_pid), do: {:ok, test_pid}

  @impl true
  def handle_call({:record_sync, :widening_adopted, _payload}, _from, test_pid) do
    send(test_pid, {:fake_log, :widening_adopted, self()})

    receive do
      :release_adopted -> :ok
    after
      10_000 -> :ok
    end

    {:reply, {:error, :not_running}, test_pid}
  end

  def handle_call({:record_sync, type, _payload}, _from, test_pid) do
    send(test_pid, {:fake_log, type, self()})
    {:reply, {:ok, 1}, test_pid}
  end

  def handle_call(_other, _from, test_pid), do: {:reply, {:error, :not_running}, test_pid}

  @impl true
  def handle_cast(_other, test_pid), do: {:noreply, test_pid}
end

defmodule Cybernetic.Goldrush.WideningTest.Workload do
  @moduledoc "Contract-only workload stub for node spawns in widening tests."
  @behaviour Cybernetic.VSM.Node.Workload

  @impl true
  def init(_config), do: {:ok, %{}}

  @impl true
  def handle_trigger(_trigger, state), do: {:ignore, state}
end
