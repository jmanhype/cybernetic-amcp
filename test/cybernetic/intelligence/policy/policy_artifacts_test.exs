defmodule Cybernetic.Intelligence.Policy.PolicyArtifactsTest do
  @moduledoc """
  Phase 3 branch 4 (§6, WC G1/G2/G7, D9) special bars:

  - register → shadow → promote → rollback leaves the prior
    version active and its stored source hashes to the
    registration-time content_hash, with every transition in the
    audit log;
  - a promoted :operational artifact appears in S3's cache via
    update_policy/2 with a :policy_update entry at both ends, and
    S3's resync pull restores it after a restart;
  - a registration whose rules carry an unknown key or a
    checker-less type is rejected whole, and the rejection is in
    the log;
  - a string-keyed policy_update via S3's AMQP dispatch is
    normalized — never a checker crash, never a silent pass — and
    a malformed one is rejected and recorded;
  - promotion with zero shadow evaluations, inside the 24 h floor,
    or over an unoverridden detector conflict is refused by
    set_status/3 itself and records nothing (a reached detector
    run records its findings, per §6.3 floor 3);
  - shadow :access verdicts are recorded over live permission
    requests while every response remains :ok;
  - the governance rules are seeded as a corpus artifact, born
    in :shadow like every other artifact (Q-08);
  - D9: S3's resource readings are real :os_mon fractions.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.System3.ControlSupervisor
  alias Cybernetic.VSM.System5.MessageHandler
  alias Cybernetic.VSM.System5.Policy
  alias Cybernetic.VSM.System5.PolicyFeed
  alias Cybernetic.VSM.System5.PolicyIntelligence

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "policy-artifacts-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)
    clock_agent = Process.get(:audit_clock_agent)
    restart(Pipeline)
    restart(PolicyIntelligence)
    start_if_needed(Policy)
    start_if_needed(PolicyFeed)

    on_exit(fn ->
      if clock_agent && Process.alive?(clock_agent), do: Agent.stop(clock_agent)

      stop_if_running(PolicyFeed)
      stop_if_running(Policy)
      stop_if_running(PolicyIntelligence)
      stop_if_running(Pipeline)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "register → shadow → promote → rollback, hash-verified, every transition logged" do
    id = uid("access")

    assert {:ok, 1} = Pipeline.register(id, "allow")
    assert {:ok, v1} = Pipeline.get_artifact(id, 1)
    assert v1.status == :draft
    assert v1.content_hash == Pipeline.content_hash(v1.source)

    # The registration entry in the log carries the same hash.
    [registered] =
      entries_of_type("policy_artifact")
      |> Enum.filter(&(&1["payload"]["id"] == id and &1["payload"]["version"] == 1))

    assert registered["payload"]["content_hash"] == v1.content_hash

    promote!(id, 1)
    assert {:ok, 1} = Pipeline.get_active_version(id)
    assert :allow = Pipeline.evaluate(id, eval_context())

    assert {:ok, 2} = Pipeline.register(id, "deny")
    promote!(id, 2)
    assert {:ok, 2} = Pipeline.get_active_version(id)
    assert :deny = Pipeline.evaluate(id, eval_context())
    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(id, 1)

    # Rollback: the prior version is active again, and its stored
    # source still hashes to the registration-time content_hash.
    assert :ok = Pipeline.set_active_version(id, 1)
    assert :allow = Pipeline.evaluate(id, eval_context())
    assert {:ok, back} = Pipeline.get_artifact(id, 1)
    assert back.status == :active
    assert Pipeline.content_hash(back.source) == v1.content_hash
    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(id, 2)

    transitions =
      entries_of_type("policy_mode_changed")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == id))
      |> Enum.map(&{&1["payload"]["version"], &1["payload"]["to"]})

    assert {1, "shadow"} in transitions
    assert {1, "active"} in transitions
    assert {2, "shadow"} in transitions
    assert {2, "active"} in transitions

    rollback =
      entries_of_type("policy_mode_changed")
      |> Enum.filter(
        &(&1["payload"]["artifact_id"] == id and &1["payload"]["version"] == 1 and
            &1["payload"]["to"] == "active")
      )
      |> List.last()

    assert rollback["payload"]["evidence"]["via"] == "rollback"
  end

  test "promotion refusals: no verdicts, inside 24 h, detector conflict — status and log unchanged" do
    id = uid("refused")
    assert {:ok, 1} = Pipeline.register(id, "allow")

    # (a) zero shadow evaluations. The shadow transition is stamped
    # 25 h in the past by the log's own clock (see with_aged_log/2),
    # so the time floor is satisfied and floor 1 is the only failure.
    with_aged_log(25, fn -> :ok = Pipeline.set_status(id, :shadow) end)

    mode_changes_before = count_type("policy_mode_changed")

    assert {:error, [:no_shadow_verdicts]} = Pipeline.set_status(id, :active)

    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(id, 1)
    assert count_type("policy_mode_changed") == mode_changes_before
    assert count_type("policy_detector_findings") == 0

    # (b) inside the 24 h floor: a fresh artifact whose shadow
    # transition is stamped at real now, verdict seeded, attempt at
    # real now.
    fresh = uid("refused-fresh")
    assert {:ok, 1} = Pipeline.register(fresh, "allow")
    seed_verdict(fresh, 1)
    assert :ok = Pipeline.set_status(fresh, :shadow)
    mode_changes_before = count_type("policy_mode_changed")

    assert {:error, [:time_floor]} = Pipeline.set_status(fresh, :active)
    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(fresh, 1)
    assert count_type("policy_mode_changed") == mode_changes_before
    assert count_type("policy_detector_findings") == 0

    # (c) detector conflict, then the same promotion with an
    # override reason recorded verbatim.
    a = uid("corp-a")
    b = uid("corp-b")

    assert {:ok, 1} =
             Pipeline.register(a, ~s({"type":"resource_limit","rules":{"max_cpu":0.9}}),
               kind: :operational
             )

    promote!(a, 1)

    assert {:ok, 1} =
             Pipeline.register(b, ~s({"type":"resource_limit","rules":{"max_cpu":0.5}}),
               kind: :operational
             )

    seed_verdict(b, 1)
    with_aged_log(25, fn -> :ok = Pipeline.set_status(b, :shadow) end)

    assert {:error, [:detector_conflict]} = Pipeline.set_status(b, :active)

    assert {:ok, %{status: :shadow}} = Pipeline.get_artifact(b, 1)

    # The reached detector run recorded its findings (§6.3 floor 3).
    [findings] =
      entries_of_type("policy_detector_findings")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == b))

    assert findings["payload"]["conflicts"] != []

    assert :ok =
             Pipeline.set_status(b, :active, override_reason: "accepted: deliberate tightening")

    assert {:ok, %{status: :active}} = Pipeline.get_artifact(b, 1)

    activation =
      entries_of_type("policy_mode_changed")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == b and &1["payload"]["to"] == "active"))
      |> List.last()

    assert activation["payload"]["override_reason"] == "accepted: deliberate tightening"

    # The override promotion re-ran the detector; the activation's
    # evidence chains the findings entry of THAT run (the last one
    # recorded for b before the activation).
    last_findings =
      entries_of_type("policy_detector_findings")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == b))
      |> List.last()

    assert activation["payload"]["evidence"]["detector_findings_seq"] ==
             last_findings["seq"]

    assert findings["seq"] != last_findings["seq"]
  end

  test "whole-map rejection: unknown keys and checker-less types, rejection logged" do
    id = uid("bad")

    assert {:error, {:invalid_operational_rules, _details}} =
             Pipeline.register(
               id,
               ~s({"type":"resource_limit","rules":{"max_queue_depth":5}}),
               kind: :operational
             )

    assert Pipeline.list_versions(id) == []

    assert {:error, :no_checker_for_type} =
             Pipeline.register(id, ~s({"type":"sla","rules":{}}), kind: :operational)

    assert {:error, {:invalid_operational_rules, _details}} =
             Pipeline.register(
               id,
               ~s({"type":"resource_limit","rules":{"max_cpu":0.5},"extra":1}),
               kind: :operational
             )

    rejections =
      entries_of_type("policy_artifact_rejected")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == id))

    assert length(rejections) == 3
    assert Pipeline.list_versions(id) == []
  end

  test "shadow :access verdicts recorded over live permission requests; responses stay :ok" do
    id = uid("seam")
    assert {:ok, 1} = Pipeline.register(id, "allow")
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

    verdicts =
      await_entries("policy_shadow_verdict")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == id))

    assert length(verdicts) == 1
    [verdict] = verdicts
    assert verdict["payload"]["verdict"] == "allow"
    assert verdict["payload"]["seam"] == "s5_permission_request"
    assert verdict["payload"]["active_verdict"] == nil

    # A role outside the DSL allowlist makes the evaluation
    # :unevaluable — recorded, and the response is still :ok.
    assert :ok =
             MessageHandler.handle_message(
               "permission_request",
               %{"user_id" => "u2", "roles" => ["superuser"], "action" => "read"},
               %{}
             )

    unevaluable =
      await_entries("policy_shadow_verdict")
      |> Enum.filter(
        &(&1["payload"]["artifact_id"] == id and &1["payload"]["verdict"] == "unevaluable")
      )

    assert length(unevaluable) == 1
    assert hd(unevaluable)["payload"]["reason"] =~ "role_not_allowlisted"
  end

  test "governance seed is born in shadow — no boot bypass around the floors (Q-08)" do
    # PolicyIntelligence's boot seeding registered the corpus
    # artifact, but in :shadow like every other artifact: it is
    # absent from the active corpus, and governance_rules/0 reads
    # it only after an honest §6.3 promotion.
    assert {:ok, seed} = Pipeline.get_artifact("governance_rules", 1)
    assert seed.status == :shadow
    assert seed.author == "system"
    assert seed.kind == :corpus
    assert seed.compiled != []

    assert Enum.any?(seed.compiled, fn rule ->
             Map.get(rule, :rule) == "no_conflicting_authority"
           end)

    assert Pipeline.governance_rules() == :unavailable

    assert {:ok, corpus} = Pipeline.active_corpus()
    refute Enum.any?(corpus, fn artifact -> artifact.id == "governance_rules" end)

    seed_transitions =
      entries_of_type("policy_mode_changed")
      |> Enum.filter(&(&1["payload"]["artifact_id"] == "governance_rules"))
      |> Enum.map(& &1["payload"]["to"])

    assert seed_transitions == ["shadow"]
  end

  test "D9: resource readings are real :os_mon fractions" do
    cpu = ControlSupervisor.get_current_cpu_usage()
    memory = ControlSupervisor.get_current_memory_usage()
    assert is_number(cpu) and cpu >= 0 and cpu <= 1
    assert is_number(memory) and memory >= 0 and memory <= 1
  end

  describe "the S3 feed and dispatch guard (ControlSupervisor running)" do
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

    test "promoted operational artifact reaches S3's cache via update_policy/2, recorded at both ends; resync restores it" do
      id = uid("feed")

      assert {:ok, 1} =
               Pipeline.register(
                 id,
                 ~s({"type":"resource_limit","rules":{"max_memory":0.99}}),
                 kind: :operational
               )

      assert {:ok, artifact} = Pipeline.get_artifact(id, 1)
      assert artifact.compiled == %{type: :resource_limit, rules: %{max_memory: 0.99}}

      promote!(id, 1)

      updates = await_entries("policy_update")
      sent = Enum.filter(updates, &(&1["payload"]["side"] == "sent"))

      assert Enum.any?(sent, fn e ->
               e["payload"]["policy_id"] == id and
                 e["payload"]["artifact_version"] == 1 and
                 e["payload"]["content_hash"] == artifact.content_hash
             end)

      # The received record lands when S3's handler runs the cast;
      # poll for it specifically.
      assert await_received(id)

      assert await_cache(id) == %{type: :resource_limit, rules: %{max_memory: 0.99}}

      # Restart S3: the resync pull restores the cache from S5.
      stop_if_running(ControlSupervisor)
      {:ok, _pid} = ControlSupervisor.start_link()
      assert await_cache(id) == %{type: :resource_limit, rules: %{max_memory: 0.99}}
    end

    test "string-keyed dispatch is normalized; malformed dispatch is rejected and recorded, cache untouched" do
      message = %{
        "type" => "policy_update",
        "policy_id" => "ext1",
        "policy_data" => %{
          "type" => "resource_limit",
          "rules" => %{"max_memory" => 0.99}
        }
      }

      assert :ok = ControlSupervisor.process_vsm_message(message, "s3.policy")
      assert await_cache("ext1") == %{type: :resource_limit, rules: %{max_memory: 0.99}}

      malformed = %{
        "type" => "policy_update",
        "policy_id" => "ext2",
        "policy_data" => %{"type" => "resource_limit", "rules" => %{"bogus" => 1}}
      }

      assert {:error, :policy_update_rejected} =
               ControlSupervisor.process_vsm_message(malformed, "s3.policy")

      rejected = await_entries("policy_update_rejected")
      assert Enum.any?(rejected, &(&1["payload"]["policy_id"] == "ext2"))

      cache = :sys.get_state(ControlSupervisor).policy_cache
      refute Map.has_key?(cache, "ext2")
      assert Process.whereis(ControlSupervisor) != nil
    end
  end

  ## Helpers

  defp uid(prefix), do: "#{prefix}_#{System.unique_integer([:positive])}"

  defp eval_context do
    %{
      context: %{authenticated: true, roles: [:editor], user_id: "user_123"},
      resource: %{owner_id: "user_123", status: :draft},
      action: :edit,
      environment: %{}
    }
  end

  defp seed_verdict(id, version) do
    Log.record(:policy_shadow_verdict, %{
      artifact_id: id,
      version: version,
      seam: "test",
      verdict: "allow",
      input_digest: "seeded",
      active_verdict: nil
    })

    # A call orders after the cast.
    Log.entries_between()
    :ok
  end

  # The full §6.3 path with the evidence a live system would have:
  # a recorded shadow verdict, and a shadow transition the log
  # stamped 25 h ago (see with_aged_log/2), so the 24 h floor is
  # met against the real clock at the promotion attempt.
  defp promote!(id, version) do
    seed_verdict(id, version)
    with_aged_log(25, fn -> :ok = Pipeline.set_status(id, :shadow, version: version) end)
    :ok = Pipeline.set_status(id, :active, version: version)
  end

  defp entries_of_type(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp count_type(type), do: length(entries_of_type(type))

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

  defp await_received(policy_id, attempts \\ 40)
  defp await_received(_policy_id, 0), do: false

  defp await_received(policy_id, attempts) do
    found =
      entries_of_type("policy_update")
      |> Enum.any?(fn entry ->
        entry["payload"]["side"] == "received" and
          entry["payload"]["policy_id"] == policy_id
      end)

    if found do
      true
    else
      Process.sleep(50)
      await_received(policy_id, attempts - 1)
    end
  end

  defp await_cache(policy_id, attempts \\ 40)
  defp await_cache(_policy_id, 0), do: nil

  defp await_cache(policy_id, attempts) do
    cache = :sys.get_state(ControlSupervisor).policy_cache

    case Map.fetch(cache, policy_id) do
      {:ok, policy} ->
        policy

      :error ->
        Process.sleep(50)
        await_cache(policy_id, attempts - 1)
    end
  end

  defp fresh_log(dir) do
    stop_if_running(Log)
    {:ok, clock_agent} = Agent.start_link(fn -> 0 end)
    Process.put(:audit_clock_agent, clock_agent)

    {:ok, _pid} =
      Log.start_link(
        dir: dir,
        clock: fn ->
          DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
        end
      )

    :ok
  end

  # Run `fun` with the audit log's clock shifted `hours` into the
  # past, then restore it. Entries recorded inside the block are
  # stamped by the log's own clock (its documented `:clock` option)
  # — the test layer's own stubbing, in place of the struck
  # `opts[:now]` injection in Pipeline.set_status/3 (Q-07): the
  # promotion floors read the recorded timestamps against the
  # real clock, exactly as in production.
  defp with_aged_log(hours, fun) do
    agent = Process.get(:audit_clock_agent)
    Agent.update(agent, fn _offset -> -hours * 3600 end)

    try do
      result = fun.()
      # A call orders after the casts recorded inside the block, so
      # the aged stamps are written before the clock is restored.
      Log.entries_between()
      result
    after
      Agent.update(agent, fn _offset -> 0 end)
    end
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
      nil ->
        :ok

      pid ->
        # The pid can die between the alive? check and the stop —
        # it is linked to the test process, whose exit is exactly
        # what triggers the on_exit stops — and GenServer.stop on
        # a just-died pid exits with :noproc, failing the test in
        # its cleanup (observed on the PR #87 runner). Catch it:
        # already dead is the desired end state.
        try do
          if Process.alive?(pid), do: GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end
    end
  end
end
