defmodule Cybernetic.Intelligence.CEP.WorkflowHooksWiringTest do
  @moduledoc """
  Phase 3 branch 5 (§5, WC G6) special bars:

  - a hook match in shadow records :hook_match and executes
    nothing; after promotion, the same event executes the named
    approved SOP exactly once;
  - a hook naming a draft SOP fails closed at promotion time
    (:sop_not_approved), not at trigger time; a hook with no
    shadow matches cannot promote either (:no_shadow_matches);
  - feed (a): a rule-match transition reaches a shadow hook via
    the HookFeed adapter and records :hook_match without
    executing, while a promoted hook on the same pattern executes;
  - feed (b): a :policy_finding cast from the ReviewCycle reaches
    a promoted hook and executes its named approved SOP exactly
    once;
  - {:notify} gains its sink (:hook_notification), and the MFA
    whitelist defaults to the minimal [Phoenix.PubSub, Logger].
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CEP.HookFeed
  alias Cybernetic.Intelligence.CEP.WorkflowHooks
  alias Cybernetic.VSM.System5.ReviewCycle
  alias Cybernetic.VSM.System5.SOPEngine

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "workflow-hooks-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)
    start_if_needed(SOPEngine)
    restart(WorkflowHooks)

    on_exit(fn ->
      stop_if_running(HookFeed)
      stop_if_running(ReviewCycle)
      stop_if_running(WorkflowHooks)
      stop_if_running(Log)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "shadow match records and executes nothing; after promotion the same event executes exactly once" do
    sop = approved_sop!(uid("sop"))

    {:ok, hook_id} =
      WorkflowHooks.register(%{
        name: "shadow-then-active",
        pattern: %{type: :alert},
        action: {:workflow, sop}
      })

    {:ok, hook} = WorkflowHooks.get_hook(hook_id)
    assert hook.mode == :shadow
    assert Enum.any?(entries_of_type("hook_registered"), &(&1["payload"]["hook_id"] == hook_id))

    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :alert})

    matches = hook_matches(hook_id)
    assert length(matches) == 1
    assert hd(matches)["payload"]["mode"] == "shadow"
    assert sop_executions(sop) == 0

    assert :ok = WorkflowHooks.set_mode(hook_id, :active, operator: "test")

    assert Enum.any?(
             entries_of_type("hook_mode_changed"),
             &(&1["payload"]["hook_id"] == hook_id and &1["payload"]["to"] == "active")
           )

    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :alert})
    assert sop_executions(sop) == 1
    assert length(hook_matches(hook_id)) == 2
  end

  test "promotion refuses a hook naming a draft SOP, and a hook with no shadow matches" do
    draft = draft_sop!(uid("draft"))

    {:ok, draft_hook} =
      WorkflowHooks.register(%{
        name: "draft-namer",
        pattern: %{type: :alert},
        action: {:workflow, draft}
      })

    # The hook matches fine in shadow — the failure is at
    # promotion time, not trigger time.
    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :alert})
    assert {:error, :sop_not_approved} = WorkflowHooks.set_mode(draft_hook, :active)
    {:ok, hook} = WorkflowHooks.get_hook(draft_hook)
    assert hook.mode == :shadow

    approved = approved_sop!(uid("approved"))

    {:ok, fresh_hook} =
      WorkflowHooks.register(%{
        name: "no-matches",
        pattern: %{type: :never_fired},
        action: {:workflow, approved}
      })

    assert {:error, :no_shadow_matches} = WorkflowHooks.set_mode(fresh_hook, :active)
  end

  test "feed (a): rule-match transition via HookFeed — shadow hook records without executing, promoted hook executes" do
    {:ok, _pid} = HookFeed.start_link([])

    shadow_sop = approved_sop!(uid("feed-shadow"))
    active_sop = approved_sop!(uid("feed-active"))
    pattern = %{type: :rule_match, name: "burst_traffic"}

    {:ok, shadow_hook} =
      WorkflowHooks.register(%{
        name: "feed-shadow",
        pattern: pattern,
        action: {:workflow, shadow_sop}
      })

    {:ok, active_hook} =
      WorkflowHooks.register(%{
        name: "feed-active",
        pattern: pattern,
        action: {:workflow, active_sop}
      })

    # Earn the active hook its shadow match (this also matches the
    # shadow hook — both are in shadow at this point).
    assert {:ok, 2} =
             WorkflowHooks.process_event_sync(%{type: :rule_match, name: "burst_traffic"})

    assert :ok = WorkflowHooks.set_mode(active_hook, :active)
    assert sop_executions(active_sop) == 0
    assert sop_executions(shadow_sop) == 0

    # The transition arrives through the telemetry channel, as the
    # Engine emits it.
    :telemetry.execute(
      [:cybernetic, :goldrush, :match],
      %{count: 1},
      %{rule: "burst_traffic", mode: :active, severity: "info", labels: %{rule: "burst_traffic"}}
    )

    # Both hooks record the match; only the promoted one executes.
    assert await_condition(fn -> length(hook_matches(shadow_hook)) == 2 end)
    assert await_condition(fn -> length(hook_matches(active_hook)) == 2 end)
    assert await_condition(fn -> sop_executions(active_sop) == 1 end)
    assert sop_executions(shadow_sop) == 0
  end

  test "feed (b): a ReviewCycle finding cast reaches a promoted hook and executes its SOP exactly once" do
    {:ok, _pid} = ReviewCycle.start_link(schedule: false)

    sop = approved_sop!(uid("finding"))

    {:ok, hook_id} =
      WorkflowHooks.register(%{
        name: "finding-hook",
        pattern: %{type: :policy_finding},
        action: {:workflow, sop}
      })

    # Earn and promote.
    assert {:ok, 1} =
             WorkflowHooks.process_event_sync(%{
               type: :policy_finding,
               category: "test",
               seq: 0,
               source: :test
             })

    assert :ok = WorkflowHooks.set_mode(hook_id, :active)
    assert sop_executions(sop) == 0

    # Seed a denial cluster and run the real loop: its Policy Gap
    # finding is cast to the hooks on recording (branch 3's
    # producer half).
    for _ <- 1..3 do
      Log.record(:budget_denial, %{
        budget_key: "{:llm, :s4}",
        resource_type: ":llm",
        priority: :high,
        reason: "budget_exceeded"
      })
    end

    Log.entries_between()

    {:ok, report} =
      ReviewCycle.run_cycle(
        from: DateTime.add(DateTime.utc_now(), -3600, :second),
        to: DateTime.add(DateTime.utc_now(), 60, :second)
      )

    assert Enum.count(report.findings, &(&1.category == "Policy Gap")) == 1
    assert await_condition(fn -> sop_executions(sop) == 1 end)
  end

  test "notify sink records :hook_notification; MFA whitelist is the minimal default" do
    {:ok, hook_id} =
      WorkflowHooks.register(%{
        name: "notifier",
        pattern: %{type: :ping},
        action: {:notify, "ops"}
      })

    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :ping})
    assert entries_of_type("hook_notification") == []

    assert :ok = WorkflowHooks.set_mode(hook_id, :active)
    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :ping})

    notifications = entries_of_type("hook_notification")
    assert length(notifications) == 1
    assert hd(notifications)["payload"]["channel"] == "ops"
    assert hd(notifications)["payload"]["hook_id"] == hook_id

    # The whitelist restriction (§5): the config carries the
    # minimal list, and a non-listed module's MFA action on an
    # active hook is rejected without disturbing the process.
    assert Application.get_env(:cybernetic, :cep_mfa_whitelist) == [Phoenix.PubSub, Logger]

    {:ok, mfa_hook} =
      WorkflowHooks.register(%{
        name: "mfa-rejected",
        pattern: %{type: :ping2},
        action: {:mfa, {IO, :inspect, []}}
      })

    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :ping2})
    assert :ok = WorkflowHooks.set_mode(mfa_hook, :active)
    assert {:ok, 1} = WorkflowHooks.process_event_sync(%{type: :ping2})
    assert Process.whereis(WorkflowHooks) != nil
    assert %{active_hooks: _} = WorkflowHooks.stats()
  end

  ## Helpers

  defp uid(prefix), do: "#{prefix}_#{System.unique_integer([:positive])}"

  defp approved_sop!(id) do
    {:ok, _} =
      SOPEngine.create(%{
        "id" => id,
        "steps" => [%{"action" => "audit_note", "note" => "hook fired"}]
      })

    {:ok, _} = SOPEngine.execute(id, %{}, dry_run: true)
    {:ok, _} = SOPEngine.promote(id)
    id
  end

  defp draft_sop!(id) do
    {:ok, _} =
      SOPEngine.create(%{
        "id" => id,
        "steps" => [%{"action" => "audit_note", "note" => "never runs"}]
      })

    id
  end

  defp entries_of_type(type) do
    Log.entries_between() |> Enum.filter(&(&1["type"] == type))
  end

  defp hook_matches(hook_id) do
    entries_of_type("hook_match")
    |> Enum.filter(&(&1["payload"]["hook_id"] == hook_id))
  end

  # Live executions only: the promotion prep's dry-run is also a
  # recorded :sop_execution (branch 2 records every execution,
  # dry-run included) and is not a hook firing.
  defp sop_executions(sop_id) do
    entries_of_type("sop_execution")
    |> Enum.count(fn entry ->
      entry["payload"]["sop_id"] == sop_id and entry["payload"]["dry_run"] == false
    end)
  end

  defp await_condition(fun, attempts \\ 40)
  defp await_condition(_fun, 0), do: false

  defp await_condition(fun, attempts) do
    if fun.() do
      true
    else
      Process.sleep(50)
      await_condition(fun, attempts - 1)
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
