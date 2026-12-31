defmodule Cybernetic.VSM.Recursive.RecursiveVSMTest do
  @moduledoc """
  Q-46 bars (§5 of RECURSION-RETROFIT-DESIGN-V2) for the
  embeds-3-4-5 reshape: (a′) shape and grant refusal,
  (b′) self-governance proven by instrumented call
  observation, (b2) the override positive control, (c′)
  metrics / admission / the dynamic worker bound, (d′)
  policy at the boundary, (e′) measurement correctness,
  (f) the ledger greps, (h) cleanup and ceiling.

  Negative claims rest on `:erlang.trace` observation of
  `Recursive.Supervisor.kill_child/{1,2}` with (b2) as the
  positive control — never on the absence of an audit
  record. Audit presence claims go through the synchronous
  `entries_between/2` read with a bounded poll.

  Bar (g) is not a unit test: it is the boot soak plus the
  scripted spawn/admit/self-stop/override cycle run against
  the built tree (audit workspace: q46_boot_cycle.exs),
  recorded in the Q-46 build receipt.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.VSM.Recursive.{ChildS3, ChildS5, Supervisor}

  @moduletag timeout: 120_000

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "recursive_test_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})
    Process.put(:audit_clock_agent, clock_agent)

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Supervisor)
    %{audit_dir: dir}
  end

  # Run `fun` with the audit log's clock shifted `hours` into
  # the past, then restore it (the promotion floors read the
  # recorded timestamps against the real clock).
  defp with_aged_log(hours, fun) do
    agent = Process.get(:audit_clock_agent)
    Agent.update(agent, fn _offset -> -hours * 3600 end)

    try do
      result = fun.()
      Log.entries_between()
      result
    after
      Agent.update(agent, fn _offset -> 0 end)
    end
  end

  defp eventually(fun, timeout_ms \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(50)
        poll(fun, deadline)
    end
  end

  defp audit_entries(type) do
    Log.entries_between()
    |> Enum.filter(fn e -> e["type"] == Atom.to_string(type) end)
  end

  defp audit_entry_for(type, child_id) do
    Enum.find(audit_entries(type), fn e -> e["payload"]["child_id"] == child_id end)
  end

  # Trace calls to one Recursive.Supervisor API function from
  # ANY process, tracer = the test process. Returns
  # {fun_result, [traced_call_args]}.
  #
  # Soundness (the negatives in bars (b′)/(d′)(6) rest on
  # this): on this OTP, [:local] traces BOTH global
  # (cross-module) and local calls — proven by experiment
  # and by the Q-46 red probe, which caught the base
  # governor's cross-module kill_child/1 under exactly
  # this pattern ([:local, :global] together is rejected
  # by trace_pattern/3, and a second pattern call replaces
  # the first). ONE limit, also proven by experiment: a
  # tracer process never receives trace messages for its
  # OWN calls — so the positive controls in bars (b2) and
  # (d′)(6) execute the controlled call from a SPAWNED
  # process. The negatives are unaffected: in their
  # windows the test process makes no traced call itself,
  # so any traced call would have to come from another
  # process — exactly what the negatives must exclude.
  # After `fun` completes the drain keeps collecting for
  # a bounded 300 ms window, so a trace message still in
  # flight when `fun` returns cannot slip past a negative.
  defp with_api_trace(fun_name, fun) do
    :erlang.trace_pattern({Supervisor, fun_name, :_}, true, [:local])
    :erlang.trace(:all, true, [:call, {:tracer, self()}])

    try do
      result = fun.()
      deadline = System.monotonic_time(:millisecond) + 300
      {result, collect_api_traces(fun_name, deadline)}
    after
      :erlang.trace_pattern({Supervisor, fun_name, :_}, false, [:local])
      :erlang.trace(:all, false, [:call])
    end
  end

  defp collect_api_traces(fun_name, deadline, acc \\ []) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      Enum.reverse(acc)
    else
      receive do
        {:trace, _pid, :call, {Supervisor, ^fun_name, args}} ->
          collect_api_traces(fun_name, deadline, [args | acc])
      after
        remaining -> Enum.reverse(acc)
      end
    end
  end

  defp safe_admit(s3) do
    ChildS3.admit(s3, fn -> :ok end)
  catch
    :exit, _ -> {:error, :gone}
  end

  defp task_sup_pid(child_id) do
    root = Supervisor.whereis(child_id, :root)

    root
    |> Elixir.Supervisor.which_children()
    |> Enum.find_value(fn
      {Task.Supervisor, pid, :supervisor, _} when is_pid(pid) -> pid
      _other -> nil
    end)
  end

  defp start_policy_stack do
    start_supervised!(Pipeline)
    # The promotion floors run the governance detector
    # (Phase 3 §6.3): without PolicyIntelligence running,
    # set_status refuses with :detector_unavailable.
    start_supervised!(Cybernetic.VSM.System5.PolicyIntelligence)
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

    AuditWait.await!("policy_shadow_verdict for #{id} v#{version}", fn entries ->
      Enum.any?(entries, fn e ->
        e["type"] == "policy_shadow_verdict" and e["payload"]["artifact_id"] == id and
          e["payload"]["version"] == version
      end)
    end)
  end

  defp promote!(id, version) do
    seed_verdict(id, version)
    with_aged_log(25, fn -> :ok = Pipeline.set_status(id, :shadow, version: version) end)
    :ok = Pipeline.set_status(id, :active, version: version)
  end

  # Registers and promotes a policy of the given kind
  # ("allow" / "deny") to active. Caller starts the policy
  # stack first (start_policy_stack/0), once per test.
  defp register_active_policy!(kind) do
    policy_id = "q46_#{kind}_#{:erlang.unique_integer([:positive])}"
    assert {:ok, 1} = Pipeline.register(policy_id, kind)
    promote!(policy_id, 1)
    policy_id
  end

  # ----------------------------------------------------------------
  # Bar (a′) — shape and grant refusal
  # ----------------------------------------------------------------

  test "bar (a'): spawn returns {:ok, pid, child_id}; roles are exactly :root | :s3 | :s5; the directory row carries the purpose" do
    assert {:ok, pid, child_id} = Supervisor.spawn_child(%{purpose: "bar_a"})
    assert Process.alive?(pid)

    for role <- [:root, :s3, :s5] do
      found = Supervisor.whereis(child_id, role)
      assert is_pid(found), "role #{role} not registered for #{child_id}"
      assert Process.alive?(found), "role #{role} not alive for #{child_id}"
    end

    # No embedded S1, no embedded S2, no governor, no S4, and
    # no named task supervisor.
    for role <- [:governor, :s1, :s2, :s4, :task_sup] do
      assert Supervisor.whereis(child_id, role) == nil,
             "role #{role} must not be registered for #{child_id}"
    end

    assert Supervisor.whereis(child_id, :root) == pid

    row = Enum.find(Supervisor.list_children(), &(&1.id == child_id))
    assert row != nil
    assert row.purpose == "bar_a"

    assert :ok = Supervisor.kill_child(child_id)
    assert eventually(fn -> Supervisor.whereis(child_id, :root) == nil end)
    refute Enum.any?(Supervisor.list_children(), &(&1.id == child_id))
  end

  test "bar (a'): a grant with no purpose, a non-positive bound, or an over-ceiling bound is refused and starts nothing" do
    assert {:error, :grant_refused, :purpose_required} = Supervisor.spawn_child(%{})
    assert {:error, :grant_refused, :purpose_required} = Supervisor.spawn_child(%{purpose: ""})

    assert {:error, :grant_refused, :invalid_limits} =
             Supervisor.spawn_child(%{purpose: "x"}, %{workers: 0})

    assert {:error, :grant_refused, :invalid_limits} =
             Supervisor.spawn_child(%{purpose: "x"}, %{rate_limit: -5})

    assert {:error, :grant_refused, :invalid_limits} =
             Supervisor.spawn_child(%{purpose: "x"}, %{memory_mb: "a lot"})

    assert {:error, :grant_refused, :exceeds_ceiling} =
             Supervisor.spawn_child(%{purpose: "x"}, %{memory_mb: 4096})

    assert {:error, :grant_refused, :exceeds_ceiling} =
             Supervisor.spawn_child(%{purpose: "x"}, %{workers: 101})

    assert Supervisor.list_children() == []
  end

  test "bar (a'): the child's own S5 refuses a bad grant at start — a direct ChildVSM start fails with the refusal in the error" do
    child_id = "vsm_child_direct_#{:erlang.unique_integer([:positive])}"

    grant = %{
      purpose: "direct",
      policies: [],
      limits: %{workers: 500, rate_limit: 100, memory_mb: 256}
    }

    assert {:error, reason} =
             start_supervised(
               {Cybernetic.VSM.Recursive.ChildVSM,
                [
                  name: Supervisor.via(child_id, :root),
                  child_id: child_id,
                  grant: grant,
                  spec: %{},
                  governor_check_interval_ms: 5_000
                ]}
             )

    # The refusal came from the child's own S5 init
    # ({:stop, {:grant_refused, _}}), surfaced through the
    # supervisor start error — not from any parent-side
    # pre-check (this start bypasses spawn_child entirely).
    assert inspect(reason) =~ "grant_refused"
    assert inspect(reason) =~ "exceeds_ceiling"
    assert Supervisor.whereis(child_id, :s5) == nil
  end

  # ----------------------------------------------------------------
  # Bar (b′) — self-governance, soundly proven
  # ----------------------------------------------------------------

  test "bar (b'): the child ends itself on its own S3's verdict — gate closes during violations 1-3, death at the 4th, no kill_child call in the window, sibling untouched" do
    assert {:ok, _pid, sibling_id} =
             Supervisor.spawn_child(%{purpose: "sibling"}, %{memory_mb: 256})

    {outcome, kill_calls} =
      with_api_trace(:kill_child, fn ->
        # The automatic cadence is parked far beyond the test
        # and the samples below are driven one at a time.
        # At the old 100 ms cadence this raced itself: the
        # subtree crosses 32 MB part-way through allocating
        # the list, so under full-suite load S3 could sample
        # four violations and self-stop the child before the
        # task finished allocating and sent :allocated (the
        # mailbox held only the child's :DOWN :shutdown) —
        # and the gate-closed window between violations 1
        # and 4 was ~300 ms wide. That was a test race, not
        # a product one: S3 did exactly what the ladder
        # says, on real memory. Driving the same
        # :check_resources message the timer sends keeps the
        # verdict, the measurement, the gate, and the
        # self-stop entirely the child's own; only when a
        # sample happens is synchronized. (That the timer
        # fires at all is proven by the intervention hog
        # test at a 1 s cadence, which observes no
        # intermediate state, and by the automatic
        # measurement tests below, whose envelopes the
        # measured heap never crosses.)
        assert {:ok, root_pid, child_id} =
                 Supervisor.spawn_child(
                   %{purpose: "hog", governor_check_interval_ms: 3_600_000},
                   %{memory_mb: 32}
                 )

        ref = Process.monitor(root_pid)
        s3 = Supervisor.whereis(child_id, :s3)
        test_pid = self()

        # Drive the child's subtree past its 32 MB envelope
        # with heap allocated inside its own Task.Supervisor,
        # admitted through the valve, then hold it. No sample
        # can run until this returns, however long allocation
        # takes under load.
        assert {:ok, _task} =
                 ChildS3.admit(s3, fn ->
                   data = List.duplicate(123_456_789, 4_000_000)
                   send(test_pid, :allocated)
                   Process.sleep(:infinity)
                   data
                 end)

        assert_receive :allocated, 30_000

        # Violations 1-3, one sample at a time: after each,
        # the child lives, the count is exact, and the gate
        # is closed. Signal ordering between this process
        # and S3 makes the metrics call a barrier — it is
        # answered only after the sample before it ran.
        for violation <- 1..3 do
          send(s3, :check_resources)
          metrics = ChildS3.metrics(s3)

          assert metrics.violations == violation,
                 "sample #{violation}: violations=#{metrics.violations}, " <>
                   "memory_mb=#{metrics.memory_mb}"

          assert metrics.memory_mb > 32
          assert metrics.gate_open == false
          assert safe_admit(s3) == {:error, :gate_closed}
          assert Process.alive?(root_pid)
        end

        # The 4th consecutive violation: the child dies on
        # its own S3's verdict — witnessed by this test's
        # own monitor.
        send(s3, :check_resources)
        assert_receive {:DOWN, ^ref, :process, ^root_pid, _reason}, 20_000

        assert eventually(fn ->
                 not Enum.any?(Supervisor.list_children(), &(&1.id == child_id))
               end),
               "directory row survived the self-stop"

        assert eventually(fn ->
                 audit_entry_for(:child_terminated_confirmed, child_id) != nil
               end),
               "no :child_terminated_confirmed record for the self-stopped child"

        confirmation = audit_entry_for(:child_terminated_confirmed, child_id)
        assert confirmation["payload"]["cause"] == "self_stop"

        # Exactly the four driven samples were recorded —
        # polled, because the audit records are casts.
        assert eventually(fn ->
                 audit_entries(:quota_violation)
                 |> Enum.count(fn e -> e["payload"]["child_id"] == child_id end) == 4
               end),
               "quota_violation records are not exactly the four driven samples"

        {child_id, sibling_id}
      end)

    {_child_id, sibling} = outcome

    # The trace shows NO kill_child call in the entire window:
    # the death was not the parent's hand.
    assert kill_calls == [],
           "kill_child was called during a self-stop: #{inspect(kill_calls)}"

    # The sibling at 256 MB is untouched.
    assert is_pid(Supervisor.whereis(sibling, :root))
    assert Process.alive?(Supervisor.whereis(sibling, :root))
    assert Enum.any?(Supervisor.list_children(), &(&1.id == sibling))
  end

  test "bar (b'): after a violation followed by a clean sample, the gate is observed open again" do
    # Driven samples, same reason as the bar above: at the
    # old 500 ms cadence the 1.2 s hold was meant to span
    # two violations, but the subtree crosses 16 MB
    # part-way through allocation (~725 ms alone for this
    # list), so under load allocation plus hold could span
    # four samples and S3 would correctly self-stop the
    # child before the task freed the heap.
    assert {:ok, root_pid, child_id} =
             Supervisor.spawn_child(
               %{purpose: "recovering", governor_check_interval_ms: 3_600_000},
               %{memory_mb: 16}
             )

    s3 = Supervisor.whereis(child_id, :s3)
    test_pid = self()

    # Allocate past the envelope and hold on a latch until
    # the test releases it; the task then ends, so the next
    # sample is clean.
    assert {:ok, task} =
             ChildS3.admit(s3, fn ->
               data = List.duplicate(123_456_789, 4_000_000)
               send(test_pid, :allocated)

               receive do
                 :release -> :ok
               end

               # Return a small atom, NOT the heap: a giant
               # task result is copied onto ChildS3's heap
               # (it owns async_nolink tasks) and would keep
               # the measurement inflated as uncollected
               # garbage after the task dies.
               if data == [], do: :empty, else: :ok
             end)

    assert_receive :allocated, 30_000
    task_ref = Process.monitor(task.pid)

    # Two violation samples: exact count, gate closed, the
    # child standing (self-stop needs four). The metrics
    # call is the barrier after each driven sample.
    for violation <- 1..2 do
      send(s3, :check_resources)
      metrics = ChildS3.metrics(s3)
      assert metrics.violations == violation
      assert metrics.memory_mb > 16
      assert metrics.gate_open == false
      assert safe_admit(s3) == {:error, :gate_closed}
      assert Process.alive?(root_pid)
    end

    # Free the heap and witness the task's death, so the
    # next sample measures a subtree without it.
    send(task.pid, :release)
    assert_receive {:DOWN, ^task_ref, :process, _pid, _reason}, 20_000

    # First clean sample: ladder resets, gate reopens.
    send(s3, :check_resources)
    metrics = ChildS3.metrics(s3)
    assert metrics.memory_mb <= 16
    assert metrics.violations == 0
    assert metrics.gate_open == true
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)

    metrics = Supervisor.get_child_metrics(child_id)
    assert metrics.quota_violations == 0
    assert metrics.gate_open == true
  end

  # ----------------------------------------------------------------
  # Bar (b2) — override, the positive control
  # ----------------------------------------------------------------

  test "bar (b2): override kill fires the trace (positive control), carries its cause, and a second request is a recorded conflict" do
    assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "override"})
    test_pid = self()

    # The controlled call runs in a spawned process: a
    # tracer never receives traces of its own calls.
    {result, kill_calls} =
      with_api_trace(:kill_child, fn ->
        spawn(fn ->
          send(test_pid, {:kill_result, Supervisor.kill_child(child_id, :policy_directive)})
        end)

        receive do
          {:kill_result, r} -> r
        after
          5_000 -> :timeout
        end
      end)

    assert result == :ok

    # The instrumentation CAN see the call it must not see in
    # bar (b′).
    assert kill_calls != [], "trace failed to observe the kill_child call"

    assert eventually(fn -> Supervisor.whereis(child_id, :root) == nil end)
    refute Enum.any?(Supervisor.list_children(), &(&1.id == child_id))

    assert eventually(fn ->
             audit_entry_for(:child_terminated_confirmed, child_id) != nil
           end)

    confirmation = audit_entry_for(:child_terminated_confirmed, child_id)
    assert confirmation["payload"]["cause"] == "policy_directive"

    # A second termination request: recorded conflict, not a
    # crash and not silence.
    assert {:error, :termination_conflict} = Supervisor.kill_child(child_id)

    assert eventually(fn ->
             audit_entry_for(:termination_conflict, child_id) != nil
           end)

    conflict = audit_entry_for(:termination_conflict, child_id)
    assert conflict["payload"]["winner"] == "policy_directive"
    assert conflict["payload"]["loser"] == "operator_kill"

    assert {:error, :not_found} = Supervisor.kill_child("vsm_child_never_existed")
  end

  # ----------------------------------------------------------------
  # Bar (c′) — metrics, admission, the dynamic worker bound
  # ----------------------------------------------------------------

  test "bar (c'): metrics come from ChildS3 state and live processes; admissions through the valve are counted" do
    assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "metrics"})
    s3 = Supervisor.whereis(child_id, :s3)

    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)

    metrics = Supervisor.get_child_metrics(child_id)
    assert metrics.submissions_in_window == 3
    assert eventually(fn -> Supervisor.get_child_metrics(child_id).workers_active == 0 end)
    assert is_float(metrics.memory_used_mb) and metrics.memory_used_mb >= 0
    assert metrics.quota_violations == 0
    assert metrics.gate_open == true
    assert metrics.worker_bound == 10
    assert metrics.uptime_seconds >= 0
  end

  test "bar (c'): the (limit+1)-th admission inside the window is rate_limited; after the window, admission succeeds again" do
    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "limited"}, %{rate_limit: 2})

    s3 = Supervisor.whereis(child_id, :s3)
    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
    assert {:error, :rate_limited} = ChildS3.admit(s3, fn -> :ok end)

    Process.sleep(1_100)
    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
  end

  test "bar (c'): the operative worker bound is enforced against live occupancy and moves by amendment on a running child, S3 pid unchanged" do
    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "workers"}, %{workers: 2, rate_limit: 100})

    s3 = Supervisor.whereis(child_id, :s3)
    s3_pid = s3
    test_pid = self()

    # Latch-held work: occupancy is deterministic — a task
    # holds until the test releases it, with no timed fallback
    # a loaded host could outlive; teardown kills the subtree
    # if an assertion reds first.
    hold = fn ->
      send(test_pid, {:holding, self()})

      receive do
        :release -> :ok
      end
    end

    assert {:ok, _} = ChildS3.admit(s3, hold)
    assert {:ok, _} = ChildS3.admit(s3, hold)
    assert {:error, :worker_limit} = ChildS3.admit(s3, hold)

    # Amendment raising the bound is adopted and in force;
    # ChildS3's pid is unchanged across it.
    assert {:ok, envelope} = Supervisor.scale_child(child_id, %{workers: 3})
    assert envelope.workers == 3
    assert Supervisor.whereis(child_id, :s3) == s3_pid

    assert {:ok, _} = ChildS3.admit(s3, hold)

    # Lowering the bound below live occupancy kills no task:
    # admissions refuse until occupancy drains, then resume.
    assert {:ok, envelope} = Supervisor.scale_child(child_id, %{workers: 1})
    assert envelope.workers == 1

    refused = ChildS3.admit(s3, hold)
    assert refused in [{:error, :worker_limit}, {:deny, :envelope, :workers}]
    assert Supervisor.get_child_metrics(child_id).workers_active == 3

    holders =
      for _ <- 1..3 do
        receive do
          {:holding, pid} -> pid
        after
          15_000 -> flunk("a holding task never announced itself")
        end
      end

    Enum.each(holders, &send(&1, :release))

    assert eventually(fn -> match?({:ok, _}, safe_admit(s3)) end, 10_000),
           "admissions never resumed after occupancy drained"
  end

  # ----------------------------------------------------------------
  # Bar (d′) — policy, two layers, enforced at the boundary
  # ----------------------------------------------------------------

  test "bar (d')(1): a bound policy that denies refuses admission as :parent_policy and no task exists; an allowing policy admits" do
    start_policy_stack()
    deny_id = register_active_policy!("deny")
    allow_id = register_active_policy!("allow")

    assert {:ok, _pid, denied_child} =
             Supervisor.spawn_child(%{purpose: "denied", policies: [deny_id]})

    s3 = Supervisor.whereis(denied_child, :s3)
    assert {:deny, :parent_policy} = ChildS3.admit(s3, fn -> :ok end)

    # Enforcement proven by occupancy, not the evaluator's
    # say-so: no task was started.
    assert Elixir.Supervisor.count_children(task_sup_pid(denied_child)).active == 0

    assert {:ok, _pid, allowed_child} =
             Supervisor.spawn_child(%{purpose: "allowed", policies: [allow_id]})

    s3b = Supervisor.whereis(allowed_child, :s3)

    test_pid = self()

    assert {:ok, _task} =
             ChildS3.admit(s3b, fn ->
               send(test_pid, {:holding, self()})

               receive do
                 :release -> :ok
               end
             end)

    assert_receive {:holding, holder}, 15_000
    assert Elixir.Supervisor.count_children(task_sup_pid(allowed_child)).active == 1
    ref = Process.monitor(holder)
    send(holder, :release)
    assert_receive {:DOWN, ^ref, :process, ^holder, _reason}, 15_000
  end

  test "bar (d')(2): parent allows but the unit already stands outside its envelope — admission denied as :envelope" do
    start_policy_stack()
    allow_id = register_active_policy!("allow")

    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "breached", policies: [allow_id]}, %{
               workers: 2,
               rate_limit: 100
             })

    # Work started AROUND the valve (the retired bypass, used
    # here deliberately): occupancy now exceeds the bound.
    # Latch-held with no timed fallback, so the occupancy
    # outlives the assertion deterministically; released and
    # awaited below.
    task_sup = task_sup_pid(child_id)

    holders =
      for _ <- 1..3 do
        Task.Supervisor.async_nolink(task_sup, fn ->
          receive do
            :release -> :ok
          end
        end)
      end

    assert eventually(fn ->
             Elixir.Supervisor.count_children(task_sup).active == 3
           end)

    s3 = Supervisor.whereis(child_id, :s3)
    assert {:deny, :envelope, :workers} = ChildS3.admit(s3, fn -> :ok end)
    Enum.each(holders, &send(&1.pid, :release))
    Enum.each(holders, &Task.await(&1, 15_000))
  end

  test "bar (d')(3): a bound policy with no active version denies as :policy_error, fail-closed" do
    start_policy_stack()
    missing_id = "q46_missing_#{:erlang.unique_integer([:positive])}"

    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "unbound_policy", policies: [missing_id]})

    s3 = Supervisor.whereis(child_id, :s3)
    assert {:deny, :policy_error, _reason} = ChildS3.admit(s3, fn -> :ok end)
    assert Elixir.Supervisor.count_children(task_sup_pid(child_id)).active == 0
  end

  test "bar (d')(4): with no bound policy the decision is the envelope leg's, recorded basis :envelope_only" do
    assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "envelope_only"})
    s3 = Supervisor.whereis(child_id, :s3)
    s5 = Supervisor.whereis(child_id, :s5)

    assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)

    decision = ChildS5.metrics(s5).last_decision
    assert decision != nil
    assert decision.decision == :allow
    assert decision.basis == :envelope_only
  end

  test "bar (d')(5): amendment refusals — over-ceiling and below-current-usage leave the envelope provably unchanged" do
    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(
               %{purpose: "amend", governor_check_interval_ms: 100},
               %{memory_mb: 256}
             )

    assert {:error, :amendment_refused, :exceeds_ceiling} =
             Supervisor.scale_child(child_id, %{memory_mb: 4096})

    assert {:error, :amendment_refused, :exceeds_ceiling} =
             Supervisor.scale_child(child_id, %{workers: 500})

    assert Supervisor.get_child_metrics(child_id).envelope.memory_mb == 256

    # Hold real heap in the child so its measured usage is
    # above 1 MB, then propose a lethal tightening. This
    # cadence stays automatic on purpose — it is part of
    # the timer-fires coverage, and it cannot race the
    # ladder: the held heap never approaches the 256 MB
    # envelope, so no sample can close the gate or stop
    # the child, however late the test polls.
    s3 = Supervisor.whereis(child_id, :s3)

    assert {:ok, task} =
             ChildS3.admit(s3, fn ->
               data = List.duplicate(123_456_789, 1_000_000)

               # Hold the heap until released, with no timed
               # fallback: the measured usage the amendment
               # is refused against cannot drain
               # mid-assertion, however long that takes.
               receive do
                 :release -> :ok
               end

               # Small-atom return (see the gate-recovery
               # hog): never hand the heap back as a result.
               if data == [], do: :empty, else: :ok
             end)

    assert eventually(fn ->
             m = Supervisor.get_child_metrics(child_id)
             m.memory_used_mb != nil and m.memory_used_mb > 1.0
           end),
           "measured usage never rose above 1 MB"

    assert {:error, :amendment_refused, :below_current_usage} =
             Supervisor.scale_child(child_id, %{memory_mb: 1})

    assert Supervisor.get_child_metrics(child_id).envelope.memory_mb == 256

    assert eventually(fn ->
             audit_entry_for(:amendment_refused, child_id) != nil
           end)

    send(task.pid, :release)
  end

  test "bar (d')(6): local tightening is exercised by the child alone — no parent call in the window" do
    assert {:ok, _pid, child_id} =
             Supervisor.spawn_child(%{purpose: "tighten"}, %{rate_limit: 100})

    s5 = Supervisor.whereis(child_id, :s5)
    s3 = Supervisor.whereis(child_id, :s3)

    # Positive control for THIS call shape: the tracer must
    # prove it can see a scale_child call before the
    # negative below is worth anything. Spawned, because a
    # tracer never receives traces of its own calls.
    test_pid = self()

    {_control_result, control_calls} =
      with_api_trace(:scale_child, fn ->
        spawn(fn ->
          send(test_pid, {:scale_result, Supervisor.scale_child(child_id, %{rate_limit: 99})})
        end)

        receive do
          {:scale_result, r} -> r
        after
          5_000 -> :timeout
        end
      end)

    assert control_calls != [], "trace failed to observe the scale_child control call"

    # The tightening target is the ratchet floor (10): the
    # floor refuses a unilateral tighten below it on the
    # same validation every amendment path shares, so the
    # hardest lawful tighten is the floor itself — still a
    # 10x narrowing of the founding 100, exercised by the
    # child alone.
    {tighten_result, scale_calls} =
      with_api_trace(:scale_child, fn ->
        ChildS5.tighten(s5, %{rate_limit: 10})
      end)

    assert {:ok, envelope} = tighten_result
    assert envelope.rate_limit == 10
    assert scale_calls == [], "tightening went through the parent API"

    for _ <- 1..10 do
      assert {:ok, _} = ChildS3.admit(s3, fn -> :ok end)
    end

    assert {:error, :rate_limited} = ChildS3.admit(s3, fn -> :ok end)

    # Tightening may only narrow.
    assert {:error, :amendment_refused, :would_widen} =
             ChildS5.tighten(s5, %{rate_limit: 500})
  end

  test "bar (d): read_active reads the active version at evaluation time; promotion moves the read; no active version fails closed" do
    start_policy_stack()

    s5 =
      case Supervisor.spawn_child(%{purpose: "policy_reader"}) do
        {:ok, _pid, child_id} -> Supervisor.whereis(child_id, :s5)
      end

    policy_id = "q46_read_#{:erlang.unique_integer([:positive])}"

    assert {:error, :no_active_policy} = ChildS5.read_active(s5, policy_id)

    assert {:ok, 1} = Pipeline.register(policy_id, "allow")
    promote!(policy_id, 1)

    assert {:ok, artifact_v1} = ChildS5.read_active(s5, policy_id)
    assert artifact_v1.version == 1

    assert {:ok, 2} = Pipeline.register(policy_id, "deny")
    seed_verdict(policy_id, 2)

    with_aged_log(25, fn ->
      :ok = Pipeline.set_status(policy_id, :shadow, version: 2)
    end)

    assert {:ok, still_v1} = ChildS5.read_active(s5, policy_id)
    assert still_v1.version == 1

    :ok = Pipeline.set_status(policy_id, :active, version: 2)
    assert {:ok, artifact_v2} = ChildS5.read_active(s5, policy_id)
    assert artifact_v2.version == 2
  end

  # ----------------------------------------------------------------
  # Bar (e′) — measurement correctness
  # ----------------------------------------------------------------

  # The pre-Q-46 list walk, reproduced verbatim in shape: a
  # :supervisor child lands in BOTH lists, and the recursive
  # call re-adds its own pid as the head of its result.
  defp old_subtree_pids(pid) do
    {direct, supervisors} =
      try do
        pid
        |> Elixir.Supervisor.which_children()
        |> Enum.reduce({[], []}, fn
          {_id, cpid, :supervisor, _mods}, {d, s} when is_pid(cpid) ->
            {[cpid | d], [cpid | s]}

          {_id, cpid, _type, _mods}, {d, s} when is_pid(cpid) ->
            {[cpid | d], s}

          _other, acc ->
            acc
        end)
      catch
        :exit, _ -> {[], []}
      end

    [pid] ++ direct ++ Enum.flat_map(supervisors, &old_subtree_pids/1)
  end

  defp set_subtree_pids(pid, acc \\ MapSet.new()) do
    acc = MapSet.put(acc, pid)

    children =
      try do
        Elixir.Supervisor.which_children(pid)
      catch
        :exit, _ -> []
      end

    Enum.reduce(children, acc, fn
      {_id, cpid, :supervisor, _}, a when is_pid(cpid) -> set_subtree_pids(cpid, a)
      {_id, cpid, _type, _}, a when is_pid(cpid) -> MapSet.put(a, cpid)
      _other, a -> a
    end)
  end

  defp mem_bytes(pid) do
    case Process.info(pid, :memory) do
      {:memory, bytes} -> bytes
      nil -> 0
    end
  end

  test "bar (e'): the reported measurement is the set-based sum; the old double-count formula overstates it on this tree" do
    # Automatic cadence, deliberately (timer-fires
    # coverage): an idle subtree never approaches its
    # envelope, so samples only refresh the measurement
    # the bounded poll below reads.
    assert {:ok, root_pid, child_id} =
             Supervisor.spawn_child(
               %{purpose: "measured", governor_check_interval_ms: 100},
               %{}
             )

    old_list = old_subtree_pids(root_pid)
    set = set_subtree_pids(root_pid)

    # The duplication the old formula commits exists on this
    # tree (the Task.Supervisor is counted twice).
    assert length(old_list) > MapSet.size(set),
           "old walk did not duplicate on this tree — regression pin cannot bite"

    # One snapshot, both sums: the difference is exact.
    snapshot =
      Map.new(Enum.uniq(old_list), fn pid -> {pid, mem_bytes(pid)} end)

    old_sum = Enum.sum(Enum.map(old_list, &snapshot[&1]))
    new_sum = Enum.sum(Enum.map(set, &snapshot[&1]))
    assert old_sum > new_sum

    # The child's reported measurement agrees with the set
    # sum within tolerance (±20% or ±2 MB, whichever larger).
    assert eventually(fn ->
             reported = Supervisor.get_child_metrics(child_id).memory_used_mb

             if reported == nil do
               false
             else
               fresh = Enum.sum(Enum.map(set_subtree_pids(root_pid), &mem_bytes/1))
               tolerance = max(0.2 * fresh, 2 * 1_048_576)
               abs(reported * 1_048_576 - fresh) <= tolerance
             end
           end),
           "reported measurement disagrees with the independent set walk"
  end

  # ----------------------------------------------------------------
  # Bar (f) — the ledger bar (grep pins on the reshaped file)
  # ----------------------------------------------------------------

  test "bar (f): the reshaped file carries the ledger's named absences" do
    path =
      Path.join(
        File.cwd!(),
        "lib/cybernetic/vsm/recursive/supervisor.ex"
      )

    src = File.read!(path)

    refute src =~ "defmodule Cybernetic.VSM.Recursive.MiniS",
           "a MiniS* module survives the reshape"

    refute src =~ ":ets.new(:vsm_quotas",
           "the :vsm_quotas table is still created"

    refute src =~ "via(child_id, :task_sup)",
           "the :task_sup via-name is still registered"

    # The only task-start call on a child's Task.Supervisor
    # in the file is ChildS3's (inside admit/2's start path).
    occurrences =
      src
      |> String.split("Task.Supervisor.async_nolink")
      |> length()
      |> Kernel.-(1)

    assert occurrences == 1,
           "expected exactly one Task.Supervisor.async_nolink in the reshaped file, found #{occurrences}"

    # Lib-wide: the retired :task_sup via-name survives
    # nowhere — the only :task_sup occurrences in lib/ are
    # this file's own prose recording the retirement.
    # (Other subsystems' Task.Supervisor uses — e.g.
    # BreakerTaskSupervisor — are their own supervisors,
    # not a child's, and are out of this bar's scope.)
    offenders =
      Path.wildcard(Path.join(File.cwd!(), "lib/**/*.ex"))
      |> Enum.reject(&String.ends_with?(&1, "vsm/recursive/supervisor.ex"))
      |> Enum.filter(fn p -> File.read!(p) =~ ":task_sup" end)

    assert offenders == [],
           ":task_sup referenced outside the reshaped file: #{inspect(offenders)}"
  end

  # ----------------------------------------------------------------
  # Bar (h) — cleanup and ceiling, the remaining death paths
  # ----------------------------------------------------------------

  test "bar (h)(1): an abnormal child death removes the directory row and records :child_died" do
    assert {:ok, root_pid, child_id} = Supervisor.spawn_child(%{purpose: "crasher"})

    Process.exit(root_pid, :kill)

    assert eventually(fn ->
             not Enum.any?(Supervisor.list_children(), &(&1.id == child_id))
           end),
           "directory row survived an abnormal death"

    assert eventually(fn -> audit_entry_for(:child_died, child_id) != nil end),
           "no :child_died record for the crashed child"
  end

  test "bar (h)(2)(3): the population ceiling refuses the 41st spawn, frees on death, and the amendment path does not consult it" do
    # Pedram-route step 2 (spec §5.3) replaced the flat
    # live-child ceiling (10) with three counts; the count
    # this depth-1 path consults is the global one (40).
    # The bar's shape is unchanged: refusal at the ceiling,
    # a death frees a slot, amendments never consult it.
    children =
      for i <- 1..40 do
        assert {:ok, _pid, child_id} = Supervisor.spawn_child(%{purpose: "bulk_#{i}"})
        child_id
      end

    assert {:error, :max_children_reached} =
             Supervisor.spawn_child(%{purpose: "one_too_many"})

    # The C12 regression pin: with the ceiling full, scaling
    # one of them succeeds — amendments do not consult the
    # spawn ceiling.
    assert {:ok, envelope} = Supervisor.scale_child(hd(children), %{rate_limit: 55})
    assert envelope.rate_limit == 55

    assert :ok = Supervisor.kill_child(hd(children))

    assert {:ok, _pid, _new_id} = Supervisor.spawn_child(%{purpose: "after_death"})
  end
end
