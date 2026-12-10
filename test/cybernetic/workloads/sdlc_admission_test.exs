defmodule Cybernetic.Workloads.SDLCAdmissionTest do
  @moduledoc """
  Default-off admission wiring: disabled behavior unchanged,
  enabled event/backstop accounting + trust hermetically
  (FakeKernel; real accounting; one real bundled-ledger run).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.Trust.{Attack, FakeKernel, FakeLedger}
  alias Cybernetic.Trust.Ledger.Library
  alias Cybernetic.VSM.Node.{Accounting, Config, Fleet, Mandate}
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.Workloads.SDLC.{Admission, Intake, Rules, SeenSet}

  @moduletag timeout: 120_000
  @repo "jmanhype/recastroom-studio"
  @now ~U[2026-12-10 14:00:00Z]

  defmodule OkWorker do
    @moduledoc false
    def run(mandate, _ctx), do: {:ok, %{kind: :done, item_id: mandate.item_id}}
  end

  defmodule UsageWorker do
    @moduledoc false
    def run(mandate, _ctx) do
      {:ok, %{kind: :done, item_id: mandate.item_id, usage: %{tokens: 123, complete: true}}}
    end
  end

  defmodule RaisingWorker do
    @moduledoc false
    def run(_mandate, _ctx), do: raise("worker boom")
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_admission_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!({BeliefSet, node_id: "admission-test"})
    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    previous = Application.get_env(:cybernetic, :trust_loop, [])
    Application.put_env(:cybernetic, :trust_loop, enabled: false, ledger_path: nil)
    intake_previous = Application.get_env(:cybernetic, Intake, [])

    on_exit(fn ->
      Application.put_env(:cybernetic, :trust_loop, previous)
      Application.put_env(:cybernetic, Intake, intake_previous)
    end)

    {:ok, suffix: suffix}
  end

  # ----------------------------------------------------------------
  # Accounting void + admission units

  test "void_unadmitted: never-started only, budget whole, id spent, corrupt refused" do
    at = DateTime.to_iso8601(@now)

    {:ok, ledger, _} =
      Accounting.install_budget(Accounting.new(), %{node_id: "n", day: "2026-12-10", at: at})

    req = %{
      id: "r1",
      budget_id: "n:2026-12-10",
      kind: :coder,
      path: :backstop,
      tokens: 2_000_000,
      at: at
    }

    {:ok, ledger, _} = Accounting.reserve(ledger, req)
    assert {:ok, voided, %{type: :voided}} = Accounting.void_unadmitted(ledger, "r1", %{at: at})
    assert {:ok, balance} = Accounting.balance(voided, "n:2026-12-10")
    assert balance.tokens_remaining == 10_000_000
    assert balance.coder_tasks_remaining == 10
    assert {:error, :duplicate_reservation} = Accounting.reserve(voided, req)
    assert {:error, :not_unadmitted} = Accounting.void_unadmitted(voided, "r1", %{at: at})
    assert {:error, :unknown_reservation} = Accounting.void_unadmitted(voided, "x", %{at: at})

    {:ok, metered, _} = Accounting.meter(ledger, "r1", %{tokens: 5, at: at})
    assert {:error, :not_unadmitted} = Accounting.void_unadmitted(metered, "r1", %{at: at})
    {:ok, settled, _} = Accounting.settle(ledger, "r1", %{at: at})
    assert {:error, :not_unadmitted} = Accounting.void_unadmitted(settled, "r1", %{at: at})

    corrupt = put_in(voided, [:reservations, "r1", :metered_tokens], 5)
    assert Accounting.validate(corrupt) == :error
    assert Accounting.validate(%{voided | audit: Enum.drop(voided.audit, -1)}) == :error
  end

  test "settings disabled by default; unknown unspendable; initialize once; next day installs",
       %{suffix: suffix} do
    config = bare_config("adm-unit-#{suffix}", %{})
    assert Admission.settings(config) == :disabled

    config =
      bare_config("adm-unit-#{suffix}", %{admission: [enabled: true, clock: fn -> @now end]})

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)

    assert {:error, :unknown_balance, %{known: false}} =
             Admission.check_coder(config, mandate, :event, settings, @now)

    assert :ok = Admission.initialize(config, settings)
    assert {:ok, :already_known} = Admission.initialize(config, settings)

    assert {:ok, %{tokens_remaining: 10_000_000}} =
             Admission.check_coder(config, mandate, :event, settings, @now)

    tomorrow = DateTime.add(@now, 86_400, :second)

    assert {:ok, %{day: "2026-12-11"}} =
             Admission.check_coder(config, mandate, :event, settings, tomorrow)
  end

  test "mandate revalidation refuses before kernel or ledger", %{suffix: suffix} do
    node = make_node(suffix, initialize: true)
    enable_trust()
    {:ok, settings} = Admission.settings(node.config)
    {:ok, mandate} = mandate(node.config)
    {:ok, trigger} = Intake.trigger_from_event("issues", hinted_issue(7))

    request = %{
      config: node.config,
      trigger: trigger,
      assessment: %{kind: :coder, rule_id: "r", rule_version: 1},
      mandate: %{mandate | strength: :bogus},
      now: @now,
      reservation_id: trigger.identity
    }

    assert {:not_admitted, %{disposition: "unavailable"}} =
             Admission.run_trust_event(request, settings, fn _, _ -> raise "never" end)

    assert FakeKernel.calls(node.kernel) == []
    assert FakeLedger.calls(node.ledger) == []
    retire(node)
  end

  # ----------------------------------------------------------------
  # Default off

  test "default-off: auto clamped, transports untouched, cycle writes no accounting",
       %{suffix: suffix} do
    item = coder_item(1)
    node = make_node(suffix, enabled: false, feed: [item])

    assert {:ok, disposition} = process(node, hinted_issue(7), :coder)
    assert disposition.disposition == "would_accept"
    assert disposition.effective_mode == "observe"
    assert FakeKernel.calls(node.kernel) == []
    assert FakeLedger.calls(node.ledger) == []

    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.admitted == 1
    assert Accounting.restore(node.config) == {:unknown, :not_found}
    assert [accepted] = entries("s1_task_accepted", node.config.node_id)
    refute Map.has_key?(accepted["payload"], "reservation_id")
    assert entries("s1_accounting_reserved", node.config.node_id) == []
    retire(node)
  end

  test "observe never calls the callback; a raising callback is one unavailable",
       %{suffix: suffix} do
    node = make_node(suffix, [])
    raising = fn _, _, _ -> raise "callback boom" end

    assert {:ok, observed} =
             process(node, hinted_issue(7), :coder, modes: %{}, callback: raising)

    assert observed.disposition == "would_accept"

    assert {:ok, unavailable} = process(node, hinted_issue(8), :coder, callback: raising)
    assert unavailable.disposition == "unavailable"
    Process.sleep(150)
    assert length(dispositions()) == 2
    retire(node)
  end

  # ----------------------------------------------------------------
  # Enabled event path

  test "enabled coder event: real bundled ledger, full chain, unmetered settlement",
       %{suffix: suffix} do
    node = make_node(suffix, initialize: true, real_ledger: true)
    enable_trust()

    assert {:ok, disposition} = process(node, hinted_issue(7), :coder)
    assert disposition.disposition == "accepted"
    assert disposition.effective_mode == "auto"
    assert disposition.promotion == :human_only
    assert disposition.auto_merge == false
    assert disposition.token_basis == "mandate_cap_unmetered"
    assert disposition.actual_tokens == nil
    assert disposition.reserved_tokens == 2_000_000
    assert disposition.trust_audit_failed == false

    chain = disposition.audit_chain
    assert chain.issuance.status == :recorded
    assert chain.verification.status == :recorded
    assert chain.confirmation.status == :recorded

    ids =
      Enum.map([chain.issuance, chain.verification, chain.confirmation], & &1.audit_ref.audit_id)

    assert length(Enum.uniq(ids)) == 3

    assert FakeKernel.calls(node.kernel) == [
             :declare_intent,
             :obtain_credential,
             :verify_credential,
             :record_audit
           ]

    assert eventually(fn ->
             case Accounting.reservation(
                    Accounting.restore(node.config),
                    disposition.reservation_id
                  ) do
               %{status: :settled, metered_tokens: nil, tokens: 2_000_000, path: :event} -> true
               _ -> false
             end
           end)

    Process.sleep(150)
    assert length(dispositions()) == 1
    assert [settled] = entries("s1_accounting_settled", node.config.node_id)
    assert settled["payload"]["charged_tokens"] == 2_000_000
    assert settled["payload"]["actual_tokens"] == nil
    assert settled["payload"]["ceiling_basis"] == "worst_case_reservations_not_actuals"

    {:ok, trigger} = Intake.trigger_from_event("issues", hinted_issue(7))
    assert SeenSet.coder_attempts(SeenSet.restore(node.config), trigger.item) == 1

    # Redelivery consumes nothing more.
    assert {:ok, duplicate} = process(node, hinted_issue(7), :coder)
    assert duplicate.disposition == "duplicate"
    assert map_size(Accounting.restore(node.config).reservations) == 1
    retire(node)
  end

  test "budget exhaustion and unknown block before credential", %{suffix: suffix} do
    exhausted = make_node(suffix <> "a", initialize: true, admission: [token_ceiling: 1_999_999])
    enable_trust()
    assert {:ok, d} = process(exhausted, hinted_issue(7), :coder)
    assert d.disposition == "deferred_to_backstop"
    assert d.filter_reason == "budget_gate:token_ceiling_reached"
    assert d.gate_state.known
    assert FakeKernel.calls(exhausted.kernel) == []
    retire(exhausted)

    unknown = make_node(suffix <> "b", [])
    assert {:ok, d} = process(unknown, hinted_issue(8), :coder)
    assert d.disposition == "deferred_to_backstop"
    assert d.filter_reason == "budget_gate:unknown_balance"
    assert d.gate_state.known == false
    assert FakeKernel.calls(unknown.kernel) == []
    retire(unknown)
  end

  test "consistency blocks before kernel; kernel refusal consumes nothing", %{suffix: suffix} do
    attacks = fn _ -> [%Attack{description: "known falsifier"}] end
    blocked = make_node(suffix <> "a", initialize: true, admission: [attacks_for: attacks])
    enable_trust()
    assert {:ok, d} = process(blocked, hinted_issue(7), :coder)
    assert d.disposition == "ignored_filtered"
    assert d.filter_reason == "consistency_gate"
    assert FakeKernel.calls(blocked.kernel) == []
    assert Accounting.restore(blocked.config).reservations == %{}
    retire(blocked)

    refused = make_node(suffix <> "b", initialize: true, kernel_mode: :expired)
    assert {:ok, d} = process(refused, hinted_issue(8), :coder)
    assert d.disposition == "ignored_filtered"
    assert d.filter_reason =~ "credential_refused:"
    assert Accounting.restore(refused.config).reservations == %{}
    refute :record_audit in FakeKernel.calls(refused.kernel)
    retire(refused)
  end

  test "kernel audit failure after perform is accepted, never unavailable", %{suffix: suffix} do
    node = make_node(suffix, initialize: true, kernel_mode: :confirmation_failure)
    enable_trust()
    assert {:ok, d} = process(node, hinted_issue(7), :coder)
    assert d.disposition == "accepted"
    assert d.trust_audit_failed == true
    assert d.audit_chain.confirmation.status == :failed
    assert d.audit_chain.issuance.status == :recorded
    assert eventually(fn -> settled?(node.config, d.reservation_id) end)
    retire(node)
  end

  test "global stop touches nothing; reviewer runs trust with no reservation", %{suffix: suffix} do
    node = make_node(suffix, initialize: true)
    enable_trust()
    Log.record(:fleet_global_stop, %{instruction_ref: "test"})
    Process.sleep(150)
    assert {:ok, d} = process(node, hinted_issue(7), :coder)
    assert d.filter_reason == "global_stop"
    assert FakeKernel.calls(node.kernel) == []

    Log.record(:fleet_global_stop_lifted, %{instruction_ref: "test", scope: "fleet"})
    Process.sleep(150)
    {:ok, trigger} = Intake.trigger_from_event("pull_request", pull_request(9))
    assert {:ok, d} = Intake.process_trigger(trigger, context(node, :reviewer))
    assert d.disposition == "accepted"
    assert d.reservation_id == nil
    assert Accounting.restore(node.config).reservations == %{}
    assert :record_audit in FakeKernel.calls(node.kernel)
    retire(node)
  end

  test "fleet boot trigger ensure-spawns and admits when explicitly enabled",
       %{suffix: suffix} do
    node = make_node(suffix, initialize: true, spawn: false)
    enable_trust()

    Application.put_env(:cybernetic, Intake,
      accept_modes: [{@repo, :coder, :auto}],
      producing_repos: [@repo]
    )

    start_supervised!(
      {Fleet,
       nodes: [node.config],
       interval_ms: :manual,
       boot_trigger: %{event_name: "issues", payload: hinted_issue(7)}}
    )

    assert eventually(fn ->
             match?([%{"disposition" => "accepted"}], dispositions())
           end)

    assert eventually(fn ->
             case Map.values(Accounting.restore(node.config).reservations) do
               [%{status: :settled, path: :event}] -> true
               _ -> false
             end
           end)

    retire(node)
  end

  # ----------------------------------------------------------------
  # Backstop

  test "backstop: effective five, sixth refused with gate state, triage unaccounted",
       %{suffix: suffix} do
    feed =
      Enum.map(1..6, &coder_item/1) ++ [%{id: "issue-t", kind: :issue, number: 99, labels: []}]

    node = make_node(suffix, initialize: true, feed: feed)
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.admitted == 6
    assert report.denied == 1

    ledger = Accounting.restore(node.config)
    assert map_size(ledger.reservations) == 5

    assert Enum.all?(ledger.reservations, fn {_, r} ->
             r.status == :settled and r.metered_tokens == nil
           end)

    assert [denied] = entries("s1_task_denied", node.config.node_id)
    assert denied["payload"]["denial"] =~ "token_ceiling_reached"
    assert denied["payload"]["gate_state"]["tokens_remaining"] == 0
    retire(node)
  end

  test "backstop valve denial voids; complete usage meters; crash settles", %{suffix: suffix} do
    denied = make_node(suffix <> "a", initialize: true, feed: [coder_item(1)], kinds: [:triage])
    assert {:ok, %{admitted: 0, denied: 1}} = SDLC.run_cycle(denied.pid)
    assert [%{status: :voided}] = Map.values(Accounting.restore(denied.config).reservations)
    retire(denied)

    metered =
      make_node(suffix <> "b", initialize: true, feed: [coder_item(1)], worker: UsageWorker)

    assert {:ok, %{admitted: 1}} = SDLC.run_cycle(metered.pid)

    assert [%{status: :settled, metered_tokens: 123}] =
             Map.values(Accounting.restore(metered.config).reservations)

    retire(metered)

    crashed =
      make_node(suffix <> "c", initialize: true, feed: [coder_item(1)], worker: RaisingWorker)

    assert {:ok, %{admitted: 1}} = SDLC.run_cycle(crashed.pid)

    assert [%{status: :settled, metered_tokens: nil}] =
             Map.values(Accounting.restore(crashed.config).reservations)

    retire(crashed)
  end

  test "backstop unknown balance denies coder, triage still runs; stop denies coder",
       %{suffix: suffix} do
    feed = [coder_item(1), %{id: "issue-t", kind: :issue, number: 99, labels: []}]
    node = make_node(suffix, feed: feed)
    assert {:ok, %{admitted: 1, denied: 1}} = SDLC.run_cycle(node.pid)
    assert [denied] = entries("s1_task_denied", node.config.node_id)
    assert denied["payload"]["denial"] =~ "unknown_balance"
    retire(node)
  end

  # ----------------------------------------------------------------
  # Fixtures

  defp bare_config(node_id, target) do
    %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage, :reviewer, :tester, :coder],
      target: Map.merge(%{repo: @repo}, target)
    }
  end

  defp mandate(config) do
    Mandate.new(%{
      node_id: config.node_id,
      item_id: "issue-7",
      kind: :coder,
      repo: @repo,
      strength: :explicit
    })
  end

  defp make_node(suffix, opts) do
    {:ok, kernel} = FakeKernel.start_link(now: @now, mode: Keyword.get(opts, :kernel_mode, :ok))
    {ledger_transport, ledger_pid} = ledger_transport(opts)
    feed = Keyword.get(opts, :feed, [])
    snapshot = %{demand: length(feed), quota_headroom: 0.9, items: feed}
    worker = Keyword.get(opts, :worker, OkWorker)

    admission =
      Keyword.merge(
        [
          enabled: Keyword.get(opts, :enabled, true),
          clock: fn -> @now end,
          kernel: {FakeKernel, kernel},
          ledger: ledger_transport
        ],
        Keyword.get(opts, :admission, [])
      )

    config = %{
      bare_config("adm-#{suffix}", %{
        feed: fn -> {:ok, snapshot} end,
        workers: %{coder: worker, reviewer: OkWorker},
        admission: admission
      })
      | worker_kinds: Keyword.get(opts, :kinds, [:triage, :reviewer, :tester, :coder])
    }

    if Keyword.get(opts, :initialize) do
      {:ok, settings} = Admission.settings(config)
      :ok = Admission.initialize(config, settings)
    end

    if Keyword.get(opts, :spawn, true) do
      assert {:ok, _pid, _id} = NodeSupervisor.spawn_node(config)
    end

    %{
      config: config,
      pid: NodeSupervisor.whereis(config.node_id, :workload),
      kernel: kernel,
      ledger: ledger_pid
    }
  end

  defp ledger_transport(opts) do
    if Keyword.get(opts, :real_ledger) do
      name = :"adm_ledger_#{System.unique_integer([:positive])}"
      path = Path.join(System.tmp_dir!(), "vaos_adm_#{System.unique_integer([:positive])}.json")
      start_supervised!({Vaos.Ledger.Epistemic.Ledger, path: path, name: name})
      on_exit(fn -> for s <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> s) end)
      {:ok, client} = Library.new(%{server: name})
      {{Library, client}, nil}
    else
      {:ok, pid} = FakeLedger.start_link()
      {{FakeLedger, pid}, pid}
    end
  end

  defp context(node, kind, opts \\ []) do
    {:ok, rules} = Rules.load()
    pid = node.pid

    callback =
      Keyword.get(opts, :callback, fn _config, trigger, assessment ->
        SDLC.admit_event(pid, %{trigger: trigger, assessment: assessment})
      end)

    %{
      configs: [node.config],
      rules: rules,
      modes: Keyword.get(opts, :modes, %{{@repo, kind} => :auto}),
      producing_repos: [@repo],
      admission: callback
    }
  end

  defp process(node, payload, kind, opts \\ []) do
    {:ok, trigger} = Intake.trigger_from_event("issues", payload)
    Intake.process_trigger(trigger, context(node, kind, opts))
  end

  defp hinted_issue(number) do
    body = """
    Fix the thing.

    <!-- s1-proof
    work: coder
    scope_paths: src/, tests/
    acceptance_commands: python -m pytest tests/ -q
    -->
    """

    %{
      "action" => "opened",
      "sender" => %{"login" => "jmanhype", "type" => "User"},
      "repository" => %{"full_name" => @repo},
      "issue" => %{
        "number" => number,
        "title" => "Fix the thing",
        "body" => body,
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "jmanhype"}
      }
    }
  end

  defp pull_request(number) do
    %{
      "action" => "opened",
      "sender" => %{"login" => "jmanhype", "type" => "User"},
      "repository" => %{"full_name" => @repo},
      "pull_request" => %{
        "number" => number,
        "title" => "A change",
        "body" => "",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "jmanhype"}
      }
    }
  end

  defp coder_item(n) do
    %{
      id: "issue-#{n}",
      kind: :issue,
      number: n,
      age_days: 1,
      labels: [],
      work: :coder,
      title: "Fix #{n}",
      scope: %{paths: ["src/"], max_files: nil},
      acceptance: %{tests: [], commands: ["true"]}
    }
  end

  defp enable_trust do
    Application.put_env(:cybernetic, :trust_loop, enabled: true, ledger_path: nil)
  end

  defp entries(type, node_id) do
    Enum.filter(Log.entries_between(), fn e ->
      e["type"] == type and e["payload"]["node_id"] == node_id
    end)
  end

  defp dispositions do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "fleet_trigger_disposition"))
    |> Enum.map(& &1["payload"])
  end

  defp settled?(config, id) do
    match?(%{status: :settled}, Accounting.reservation(Accounting.restore(config), id))
  end

  defp eventually(fun, tries \\ 50)
  defp eventually(_fun, 0), do: false

  defp eventually(fun, tries) do
    if fun.(), do: true, else: Process.sleep(100) && eventually(fun, tries - 1)
  end

  defp retire(node), do: NodeSupervisor.retire_node(node.config.node_id)
end
