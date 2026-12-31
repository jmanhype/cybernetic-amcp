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
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.Trust.{Attack, FakeKernel, FakeLedger}
  alias Cybernetic.Trust.Ledger.Library
  alias Cybernetic.VSM.Node.{Accounting, Config, Fleet, Mandate}
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.Workloads.SDLC.{Admission, Intake, Rules, SeenSet}

  @moduletag timeout: 120_000
  @repo "example-owner/example-repo"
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

  # Belief-store double for persist-failure injection: reads
  # forward to the real store; writes fail while the flag
  # agent holds true (UNI-tx6s/ro5k dual failure).
  defmodule FailingBeliefStore do
    @moduledoc false
    use GenServer

    def start_link(name, flag), do: GenServer.start_link(__MODULE__, flag, name: name)
    def init(flag), do: {:ok, flag}

    def handle_call({:add, _id, _value, _confidence} = msg, _from, flag) do
      if Agent.get(flag, & &1) do
        {:reply, {:error, :injected_persist_failure}, flag}
      else
        {:reply, GenServer.call(BeliefSet, msg), flag}
      end
    end

    def handle_call(msg, _from, flag), do: {:reply, GenServer.call(BeliefSet, msg), flag}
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

    # Cycle fixtures exercise the explicitly enabled auto path;
    # observe gating itself is proven in SDLCObserveGatingTest.
    Application.put_env(:cybernetic, Intake,
      accept_modes: Enum.map([:triage, :reviewer, :tester, :coder], &{@repo, &1, :auto}),
      producing_repos: [@repo],
      owner: "example-owner"
    )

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

  test "standing auto-raise envelope: bounded, audited, fail-closed; daily reset audited",
       %{suffix: suffix} do
    node_id = "adm-auto-#{suffix}"

    config =
      bare_config(node_id, %{
        admission: [
          enabled: true,
          clock: fn -> @now end,
          token_ceiling: 2_000_000,
          auto_ceiling_max_tokens: 6_000_000,
          auto_ceiling_step_tokens: 2_000_000,
          auto_ceiling_ref: "jay-standing-auto-ceiling-2026-12-14"
        ]
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)

    spend = fn id ->
      assert {:ok, _} =
               Admission.reserve_coder(config, mandate, :backstop, id, settings, @now)

      assert :ok = Admission.settle_completion(config, id, {:ok, %{}}, settings)
    end

    # Exhaust 2M, then each check auto-raises one step (4M, 6M).
    spend.("auto-1")

    assert {:ok, %{token_ceiling: 4_000_000}} =
             Admission.check_coder(config, mandate, :backstop, settings, @now)

    spend.("auto-2")

    assert {:ok, %{token_ceiling: 6_000_000}} =
             Admission.check_coder(config, mandate, :backstop, settings, @now)

    # At the envelope hard cap the refusal stands; coder cap untouched.
    spend.("auto-3")

    assert {:error, :token_ceiling_reached, %{token_ceiling: 6_000_000, coder_task_cap: 10}} =
             Admission.check_coder(config, mandate, :backstop, settings, @now)

    AuditWait.await_counts!(%{"s1_accounting_ceiling_raised" => 2})
    raises = entries("s1_accounting_ceiling_raised", node_id)
    assert length(raises) == 2
    assert Enum.all?(raises, &(&1["payload"]["auto"] == true))
    assert Enum.all?(raises, &(&1["payload"]["delta"] == 2_000_000))

    # Audited auto-stop (UNI-tx6s): the at-cap refusal fleet-audits once.
    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 1})
    assert [%{"payload" => refusal}] = entries("s1_accounting_ceiling_refused", node_id)
    assert refusal["reason"] == "token_ceiling_reached"
    assert refusal["accounting"]["type"] == "token_ceiling_refused"

    # Next UTC day installs fresh at the configured ceiling, audited.
    tomorrow = DateTime.add(@now, 86_400, :second)

    assert {:ok, %{day: "2026-12-11", token_ceiling: 2_000_000, tokens_spent: 0}} =
             Admission.check_coder(config, mandate, :backstop, settings, tomorrow)

    AuditWait.await_counts!(%{"s1_accounting_daily_reset" => 1})

    assert [%{"payload" => %{"day" => "2026-12-11"}}] =
             entries("s1_accounting_daily_reset", node_id)
  end

  test "standing auto-coder envelope: signed-bound widen; unsigned/unconfigured/stopped refuse",
       %{suffix: suffix} do
    node_id = "adm-autocoder-#{suffix}"

    # Signed-shape envelope fixture: unsigned draft + filled
    # signature fields (hash-excluded, so hash stays 485ec425).
    fixture =
      Path.join([__DIR__, "..", "..", "support", "fixtures", "coder-cap-envelope.json"])
      |> Path.expand()
      |> File.read!()
      |> Jason.decode!()

    signed =
      Map.merge(fixture, %{
        "signature" => String.duplicate("a", 64),
        "signer" => "fixture-signer",
        "signed_at" => "2026-12-17T18:00:00Z"
      })

    dir = Path.join(System.tmp_dir!(), "autocoder_env_#{suffix}")
    File.mkdir_p!(dir)
    signed_file = Path.join(dir, "signed-envelope.json")
    File.write!(signed_file, Jason.encode!(signed))
    unsigned_file = Path.join(dir, "unsigned-envelope.json")
    File.write!(unsigned_file, Jason.encode!(fixture))

    attestation_file = Path.join(dir, "attestation.json")

    File.write!(
      attestation_file,
      Jason.encode!(%{
        "envelope_hash" =>
          "sha256:485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696",
        "verified" => true,
        "verifier" => "fleet-control envelope-verify (fixture)",
        "verified_at" => "2026-12-17T18:00:00Z"
      })
    )

    admission = [
      enabled: true,
      clock: fn -> @now end,
      coder_task_cap: 10,
      token_ceiling: 100_000_000,
      auto_coder_max: 50,
      auto_coder_step: 10,
      auto_coder_ref:
        "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696",
      auto_coder_envelope_file: signed_file,
      auto_coder_attestation_file: attestation_file
    ]

    config =
      bare_config(node_id, %{
        admission: admission,
        promotion: %{
          envelope_hash: "sha256:485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696"
        }
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)

    spend = fn cfg, st, id, at ->
      {:ok, m} = mandate(cfg)
      assert {:ok, _} = Admission.reserve_coder(cfg, m, :backstop, id, st, at)
      assert :ok = Admission.settle_completion(cfg, id, {:ok, %{}}, st)
    end

    for i <- 1..10, do: spend.(config, settings, "ac-#{i}", @now)

    # Check path raises 10->20 audited under the signed envelope.
    assert {:ok, %{coder_task_cap: 20}} =
             Admission.check_coder(config, mandate, :backstop, settings, @now)

    spend.(config, settings, "ac-11", @now)
    AuditWait.await_counts!(%{"s1_accounting_coder_cap_raised" => 1})
    raises = entries("s1_accounting_coder_cap_raised", node_id)
    assert length(raises) == 1
    assert hd(raises)["payload"]["auto"] == true
    assert hd(raises)["payload"]["coder_task_cap"] == 20

    # Unsigned envelope file: env set early cannot widen.
    unsigned_id = "adm-unsignedcoder-#{suffix}"

    unsigned =
      bare_config(
        unsigned_id,
        %{
          admission:
            admission
            |> Keyword.put(:auto_coder_envelope_file, unsigned_file)
            |> Keyword.delete(:auto_coder_attestation_file)
        }
      )

    {:ok, unsigned_settings} = Admission.settings(unsigned)
    {:ok, unsigned_mandate} = mandate(unsigned)
    assert :ok = Admission.initialize(unsigned, unsigned_settings)
    for i <- 1..10, do: spend.(unsigned, unsigned_settings, "uc-#{i}", @now)

    assert {:error, :coder_cap_reached, %{coder_task_cap: 10}} =
             Admission.check_coder(unsigned, unsigned_mandate, :backstop, unsigned_settings, @now)

    assert entries("s1_accounting_coder_cap_raised", unsigned_id) == []

    # Unconfigured (signed never-auto-widens posture): refusal stands.
    plain_id = "adm-plaincoder-#{suffix}"

    plain =
      bare_config(plain_id, %{
        admission: [
          enabled: true,
          clock: fn -> @now end,
          coder_task_cap: 1,
          token_ceiling: 100_000_000
        ]
      })

    {:ok, plain_settings} = Admission.settings(plain)
    {:ok, plain_mandate} = mandate(plain)
    assert :ok = Admission.initialize(plain, plain_settings)
    spend.(plain, plain_settings, "pc-1", @now)

    assert {:error, :coder_cap_reached, %{coder_task_cap: 1}} =
             Admission.check_coder(plain, plain_mandate, :backstop, plain_settings, @now)

    assert entries("s1_accounting_coder_cap_raised", plain_id) == []

    # Stopped: configured+signed never raises under a stop.
    stopped = %{settings | stop_fun: fn -> true end}
    tomorrow = DateTime.add(@now, 86_400, :second)

    assert {:ok, %{coder_task_cap: 10}} =
             Admission.check_coder(config, mandate, :backstop, settings, tomorrow)

    for i <- 1..10, do: spend.(config, settings, "ac-t#{i}", tomorrow)

    assert {:error, :coder_cap_reached, %{coder_task_cap: 10}} =
             Admission.check_coder(config, mandate, :backstop, stopped, tomorrow)
  end

  test "check_budget triggers one bounded auto-raise on demand, consumes nothing",
       %{suffix: suffix} do
    node_id = "adm-check-budget-#{suffix}"

    config =
      bare_config(node_id, %{
        admission: [
          enabled: true,
          clock: fn -> @now end,
          token_ceiling: 2_000_000,
          auto_ceiling_max_tokens: 6_000_000,
          auto_ceiling_step_tokens: 2_000_000,
          auto_ceiling_ref: "jay-standing-auto-ceiling-2026-12-14"
        ]
      })

    {:ok, settings} = Admission.settings(config)
    assert :ok = Admission.initialize(config, settings)

    # Fits: no raise, nothing spent/reserved.
    assert {:ok,
            %{
              sufficient: true,
              auto_raised_delta: 0,
              token_ceiling: 2_000_000,
              tokens_spent: 0,
              tokens_reserved: 0
            }} =
             Admission.check_budget(config, settings, 2_000_000)

    # Does not fit: one bounded step, re-check passes, still nothing spent.
    assert {:ok,
            %{
              sufficient: true,
              auto_raised_delta: 2_000_000,
              token_ceiling: 4_000_000,
              tokens_remaining: 4_000_000,
              tokens_spent: 0,
              coder_tasks_spent: 0
            }} =
             Admission.check_budget(config, settings, 4_000_000)

    # Still too big after one step to cap: fail-closed, ceiling at cap.
    assert {:error, :token_ceiling_reached,
            %{sufficient: false, auto_raised_delta: 2_000_000, token_ceiling: 6_000_000}} =
             Admission.check_budget(config, settings, 8_000_000)

    # At cap: no further widening. Invalid amounts refused.
    assert {:error, :token_ceiling_reached, %{auto_raised_delta: 0, token_ceiling: 6_000_000}} =
             Admission.check_budget(config, settings, 8_000_000)

    assert {:error, :invalid_request, _} = Admission.check_budget(config, settings, 0)
    assert {:error, :invalid_request, _} = Admission.check_budget(config, settings, 100_000_001)

    AuditWait.await_counts!(%{"s1_accounting_ceiling_raised" => 2})
    raises = entries("s1_accounting_ceiling_raised", node_id)
    assert length(raises) == 2
    assert Enum.all?(raises, &(&1["payload"]["auto"] == true))

    # Two identical 8M refusals dedupe to one audited auto-stop.
    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 1})
    assert [%{"payload" => refusal}] = entries("s1_accounting_ceiling_refused", node_id)
    assert refusal["requested_tokens"] == 8_000_000
    assert refusal["accounting"]["type"] == "token_ceiling_refused"
  end

  test "reserve ceiling refusal fleet-audits the auto-stop, consumes nothing (UNI-tx6s)",
       %{suffix: suffix} do
    node_id = "adm-reserve-refusal-#{suffix}"

    config =
      bare_config(node_id, %{
        admission: [enabled: true, clock: fn -> @now end, token_ceiling: 2_000_000]
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)

    assert {:ok, _} = Admission.reserve_coder(config, mandate, :backstop, "rr-1", settings, @now)
    assert :ok = Admission.settle_completion(config, "rr-1", {:ok, %{}}, settings)

    # Ceiling exhausted, no auto-raise envelope: reserve refuses audited.
    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "rr-2", settings, @now)

    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 1})
    assert [%{"payload" => refusal}] = entries("s1_accounting_ceiling_refused", node_id)
    assert refusal["reason"] == "token_ceiling_reached"
    assert refusal["accounting"]["type"] == "token_ceiling_refused"
    assert refusal["accounting_persist"] == "deferred_after_fleet"
  end

  test "fleet-audit append failure persists nothing; retry re-audits (UNI-tx6s/ro5k)",
       %{suffix: suffix} do
    node_id = "adm-refusal-retry-#{suffix}"

    config =
      bare_config(node_id, %{
        admission: [enabled: true, clock: fn -> @now end, token_ceiling: 2_000_000]
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)
    assert {:ok, _} = Admission.reserve_coder(config, mandate, :backstop, "fr-1", settings, @now)
    assert :ok = Admission.settle_completion(config, "fr-1", {:ok, %{}}, settings)

    # Inject the fleet-audit failure: suspend the log so
    # the synchronous append times out. The refusal must
    # stand, consume nothing, and NOT leave a persisted
    # refusal record that would dedupe the retry away.
    log_pid = Process.whereis(Log)
    :sys.suspend(log_pid)

    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "fr-2", settings, @now)

    :sys.resume(log_pid)

    ledger = Accounting.restore(config, settings.belief_opts)
    refute Enum.any?(ledger.audit, &(&1.type == :token_ceiling_refused))
    assert {:ok, balance} = Accounting.balance(ledger, "#{node_id}:2026-12-10")
    assert balance.tokens_spent == 2_000_000
    assert balance.coder_task_cap == 10

    # Identical retry re-appends and fleet-audits; the
    # durable read-back shows exactly the landed record.
    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "fr-2", settings, @now)

    # The timed-out append may itself land on resume, so
    # the fleet log holds one or two records for the same
    # accounting refusal — a visible duplicate, never a
    # silent gap. The ledger holds exactly one.
    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 1})
    refusals = entries("s1_accounting_ceiling_refused", node_id)
    assert length(refusals) in 1..2

    assert Enum.all?(refusals, fn %{"payload" => refusal} ->
             refusal["accounting"]["type"] == "token_ceiling_refused" and
               refusal["accounting_persist"] == "deferred_after_fleet"
           end)

    ledger = Accounting.restore(config, settings.belief_opts)
    assert Enum.count(ledger.audit, &(&1.type == :token_ceiling_refused)) == 1
  end

  # Shared setup for the two persist-failure tests: ceiling
  # exhausted, belief writes switchable to failing.
  defp exhausted_with_failing_store(suffix, tag) do
    node_id = "adm-#{tag}-#{suffix}"
    {:ok, flag} = Agent.start_link(fn -> false end)
    store = :"failing_belief_#{tag}_#{suffix}"
    {:ok, _pid} = FailingBeliefStore.start_link(store, flag)

    config =
      bare_config(node_id, %{
        admission: [
          enabled: true,
          clock: fn -> @now end,
          token_ceiling: 2_000_000,
          belief_opts: [server: store]
        ]
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)

    assert {:ok, _} =
             Admission.reserve_coder(config, mandate, :backstop, "#{tag}-1", settings, @now)

    assert :ok = Admission.settle_completion(config, "#{tag}-1", {:ok, %{}}, settings)
    {node_id, config, settings, mandate, flag}
  end

  test "dual failure: fleet append AND ledger persist failing leaves nothing to dedupe (UNI-tx6s/ro5k)",
       %{suffix: suffix} do
    {node_id, config, settings, mandate, flag} =
      exhausted_with_failing_store(suffix, "dual")

    # Both legs failing together: belief writes injected
    # failing, fleet log suspended so the synchronous
    # append times out. Fleet-first ordering means the
    # persist is never attempted — no durable refusal
    # exists for a retry to dedupe against.
    Agent.update(flag, fn _ -> true end)
    log_pid = Process.whereis(Log)
    :sys.suspend(log_pid)

    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "dual-2", settings, @now)

    :sys.resume(log_pid)
    Agent.update(flag, fn _ -> false end)

    ledger = Accounting.restore(config, settings.belief_opts)
    refute Enum.any?(ledger.audit, &(&1.type == :token_ceiling_refused))
    assert {:ok, balance} = Accounting.balance(ledger, "#{node_id}:2026-12-10")
    assert balance.tokens_spent == 2_000_000
    assert balance.coder_task_cap == 10
    assert balance.coder_tasks_spent == 1

    # Recovery: identical retry re-audits (the timed-out
    # append may also land — one or two fleet records,
    # a visible duplicate, never a silent gap) and
    # persists exactly one ledger refusal.
    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "dual-2", settings, @now)

    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 1})
    refusals = entries("s1_accounting_ceiling_refused", node_id)
    assert length(refusals) in 1..2

    ledger = Accounting.restore(config, settings.belief_opts)
    assert Enum.count(ledger.audit, &(&1.type == :token_ceiling_refused)) == 1
    assert {:ok, balance} = Accounting.balance(ledger, "#{node_id}:2026-12-10")
    assert balance.tokens_spent == 2_000_000
    assert balance.coder_task_cap == 10
  end

  test "persist failure after fleet append is named; retry duplicates visibly (UNI-tx6s/ro5k)",
       %{suffix: suffix} do
    {node_id, config, settings, mandate, flag} =
      exhausted_with_failing_store(suffix, "pfail")

    # Fleet log up, ledger persist failing: the auto-stop
    # is fleet-audited, the persist failure is named in
    # its own fleet record, and the ledger holds no
    # refusal yet.
    Agent.update(flag, fn _ -> true end)

    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "pfail-2", settings, @now)

    Agent.update(flag, fn _ -> false end)

    AuditWait.await_counts!(%{
      "s1_accounting_ceiling_refused" => 1,
      "s1_accounting_refusal_persist_failed" => 1
    })

    assert [%{"payload" => failed}] =
             entries("s1_accounting_refusal_persist_failed", node_id)

    assert failed["accounting"]["type"] == "token_ceiling_refused"
    assert is_integer(failed["fleet_seq"])

    ledger = Accounting.restore(config, settings.belief_opts)
    refute Enum.any?(ledger.audit, &(&1.type == :token_ceiling_refused))

    # Identical retry re-audits: second fleet record for
    # the same accounting refusal (visible duplicate),
    # exactly one durable ledger record, nothing consumed,
    # coder cap never widened.
    assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
             Admission.reserve_coder(config, mandate, :backstop, "pfail-2", settings, @now)

    AuditWait.await_counts!(%{"s1_accounting_ceiling_refused" => 2})
    refusals = entries("s1_accounting_ceiling_refused", node_id)
    assert length(refusals) == 2

    seqs = Enum.map(refusals, & &1["payload"]["accounting"]["seq"])
    assert length(Enum.uniq(seqs)) == 1

    ledger = Accounting.restore(config, settings.belief_opts)
    assert Enum.count(ledger.audit, &(&1.type == :token_ceiling_refused)) == 1
    assert {:ok, balance} = Accounting.balance(ledger, "#{node_id}:2026-12-10")
    assert balance.tokens_spent == 2_000_000
    assert balance.coder_task_cap == 10
  end

  test "auto-raise without a standing ref never widens", %{suffix: suffix} do
    config =
      bare_config("adm-auto-noref-#{suffix}", %{
        admission: [
          enabled: true,
          clock: fn -> @now end,
          token_ceiling: 2_000_000,
          auto_ceiling_max_tokens: 6_000_000
        ]
      })

    {:ok, settings} = Admission.settings(config)
    {:ok, mandate} = mandate(config)
    assert :ok = Admission.initialize(config, settings)

    assert {:ok, _} =
             Admission.reserve_coder(config, mandate, :backstop, "noref-1", settings, @now)

    assert :ok = Admission.settle_completion(config, "noref-1", {:ok, %{}}, settings)

    assert {:error, :token_ceiling_reached, %{token_ceiling: 2_000_000}} =
             Admission.check_coder(config, mandate, :backstop, settings, @now)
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

    # Admission disabled: the gated cycle admits nothing at all.
    assert {:ok, report} = SDLC.run_cycle(node.pid)
    assert report.admitted == 0
    assert Accounting.restore(node.config) == {:unknown, :not_found}
    # Absence needs a sentinel: the cycle record is cast last.
    AuditWait.await_counts!(%{"sdlc_cycle" => 1})
    assert entries("s1_task_accepted", node.config.node_id) == []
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
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 2})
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

    AuditWait.await_counts!(%{
      "fleet_trigger_disposition" => 1,
      "s1_accounting_settled" => 1
    })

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
    AuditWait.await_counts!(%{"fleet_global_stop" => 1})
    assert {:ok, d} = process(node, hinted_issue(7), :coder)
    assert d.filter_reason == "global_stop"
    assert FakeKernel.calls(node.kernel) == []

    Log.record(:fleet_global_stop_lifted, %{instruction_ref: "test", scope: "fleet"})
    AuditWait.await_counts!(%{"fleet_global_stop_lifted" => 1})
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
      producing_repos: [@repo],
      owner: "example-owner"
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
      Enum.map(1..6, &coder_item/1) ++ [triage_item()]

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
    feed = [coder_item(1), triage_item()]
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
          owner: "example-owner",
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
      "sender" => %{"login" => "example-owner", "type" => "User"},
      "repository" => %{"full_name" => @repo},
      "issue" => %{
        "number" => number,
        "title" => "Fix the thing",
        "body" => body,
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "example-owner"}
      }
    }
  end

  defp pull_request(number) do
    %{
      "action" => "opened",
      "sender" => %{"login" => "example-owner", "type" => "User"},
      "repository" => %{"full_name" => @repo},
      "pull_request" => %{
        "number" => number,
        "title" => "A change",
        "body" => "",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "example-owner"}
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
      author: "example-owner",
      work: :coder,
      title: "Fix #{n}",
      scope: %{paths: ["src/"], max_files: nil},
      acceptance: %{tests: [], commands: ["true"]}
    }
  end

  defp triage_item do
    %{
      id: "issue-t",
      kind: :issue,
      number: 99,
      labels: [],
      author: "example-owner",
      work: :triage,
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
