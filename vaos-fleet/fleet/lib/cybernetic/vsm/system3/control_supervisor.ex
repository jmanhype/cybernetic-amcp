defmodule Cybernetic.VSM.System3.ControlSupervisor do
  @moduledoc """
  System 3 Control Supervisor - The operational management and control system.

  Implements Beer's VSM System 3 with:
  - Continuous monitoring of S1 operations
  - Coordination oversight of S2
  - Audit functions (System 3*)
  - Policy enforcement from S5
  - Algedonic signal processing
  - Circuit breaker patterns
  - Dynamic intervention capabilities
  """

  use GenServer
  require Logger
  alias Cybernetic.Core.Transport.AMQP.Publisher

  @type control_state :: :normal | :warning | :critical | :intervening
  @type health_status :: :healthy | :degraded | :failing | :failed

  defstruct [
    :state,
    :health_monitors,
    :compliance_checks,
    :circuit_breakers,
    :active_interventions,
    :policy_cache,
    :algedonic_buffer,
    :metrics,
    :seen_signal_ids,
    # The audit cycle's cursor fold (2026-12-11): the log
    # cursor, the entries at or after `audit_horizon` as
    # `{timestamp, entry}` in sequence order, and the
    # whole-chain logged-algedonic count. See
    # `refresh_audit_cycle/2`.
    :audit_cursor,
    :audit_retained,
    :audit_logged_algedonic,
    :audit_horizon
  ]

  # Monitoring intervals
  @health_check_interval 5_000
  @compliance_check_interval 30_000
  @audit_interval 60_000

  # Thresholds
  @pain_threshold 0.7
  @intervention_threshold 0.8
  @circuit_breaker_threshold 5

  # Algedonic signal dedup window (Phase 2, §7): the last N signal
  # ids are remembered; a repeat arrival is audit-recorded as a
  # duplicate, not re-counted. In-memory by design - a restart of
  # this supervisor resets the window.
  @max_seen_signal_ids 1_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    Logger.info("System 3 Control Supervisor initializing...")

    # AMQP consumption for this supervisor lives in
    # Cybernetic.VSM.AMQPConsumer on the cyb.s3.control queue
    # (started only when AMQP is enabled); it dispatches
    # deliveries to process_vsm_message/2 below.

    # Initialize monitoring systems
    health_monitors = init_health_monitors()
    compliance_checks = init_compliance_checks()
    circuit_breakers = init_circuit_breakers()

    state = %__MODULE__{
      state: :normal,
      health_monitors: health_monitors,
      compliance_checks: compliance_checks,
      circuit_breakers: circuit_breakers,
      active_interventions: %{},
      policy_cache: %{},
      algedonic_buffer: :queue.new(),
      metrics: init_metrics(),
      seen_signal_ids: %{ids: MapSet.new(), fifo: :queue.new()},
      audit_cursor: nil,
      audit_retained: [],
      audit_logged_algedonic: 0,
      audit_horizon: nil
    }

    # Start monitoring loops
    Process.send_after(self(), :health_check, @health_check_interval)
    Process.send_after(self(), :compliance_check, @compliance_check_interval)
    Process.send_after(self(), :audit_cycle, @audit_interval)

    # Load initial policies from S5
    send(self(), :load_policies)

    {:ok, state}
  end

  # ========== PUBLIC API ==========

  @doc """
  Get current control state and health status
  """
  def get_status do
    GenServer.call(__MODULE__, :get_status)
  end

  @doc """
  Trigger manual intervention
  """
  def intervene(target, action, reason) do
    GenServer.call(__MODULE__, {:intervene, target, action, reason})
  end

  @doc """
  Update policy from S5
  """
  def update_policy(policy_id, policy_data) do
    GenServer.cast(__MODULE__, {:update_policy, policy_id, policy_data})
  end

  @doc """
  Report algedonic signal from S1
  """
  def report_algedonic(signal_type, intensity, source) do
    report_algedonic(signal_type, intensity, source, nil, source)
  end

  @doc """
  Report an algedonic signal with its identity (Phase 2, §7).

  Every algedonic signal carries a `signal_id` and an origin: the
  id is minted by the first emitter (see `mint_signal_id/0`) and
  preserved across forwards, and `source` names that first emitter
  - never a forwarder. `via` names the immediate delivery path of
  this report (defaults to `source` for direct in-process reports;
  forwarders and the AMQP dispatch pass their own path).

  A `nil` signal id is minted at receipt. A report whose id was
  already seen is a duplicate arrival: it is not buffered, not
  counted in metrics, and is witnessed into the audit log as
  `:algedonic_duplicate` - duplicates are evidence of path
  redundancy, kept visible at the price of one audit line.
  """
  @spec report_algedonic(atom(), number(), atom(), String.t() | nil, atom()) :: :ok
  def report_algedonic(signal_type, intensity, source, signal_id, via) do
    GenServer.cast(
      __MODULE__,
      {:algedonic_signal, signal_type, intensity, source, signal_id, via}
    )
  end

  @doc """
  Report an algedonic signal with its identity, delivered directly
  by its origin (the common in-process case; `via` is the source).
  """
  @spec report_algedonic(atom(), number(), atom(), String.t() | nil) :: :ok
  def report_algedonic(signal_type, intensity, source, signal_id) do
    report_algedonic(signal_type, intensity, source, signal_id, source)
  end

  @doc """
  Mints a new algedonic signal id. The first emitter of a signal
  mints its id and every forwarder preserves it, so one physical
  signal keeps one identity on every path it travels (Phase 2, §7).
  """
  @spec mint_signal_id() :: String.t()
  def mint_signal_id do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end

  @doc """
  Dispatch a message delivered to System 3 from the transport
  layer - by `Cybernetic.VSM.AMQPConsumer` from the
  `cyb.s3.control` AMQP queue, or by an in-process
  `{:amqp_message, message}` delivery.

  Known message classes are routed to this supervisor's existing
  handlers:

    * algedonic signals - payloads whose `"type"` is
      `"algedonic.pain"` / `"algedonic.pleasure"`, or whose routing
      key is an `s3.algedonic.*` key - are reported through
      `report_algedonic/3`, with intensity and source extracted
      from the payload;
    * policy updates - payloads whose `"type"` or `"operation"`
      is `"policy_update"` and that carry a policy id and policy
      data - update the policy cache through `update_policy/2`.

  Anything else returns `{:error, :unknown_message_type}`: there
  is no silent no-op success for messages System 3 does not
  understand. A policy update missing its id or data returns
  `{:error, :invalid_policy_update}`.

  Algedonic intensity extraction: an explicit numeric
  `"intensity"` wins; otherwise the severity/intensity level -
  from the payload, its `"data"` sub-map, or the routing key's
  last segment - is mapped through the algedonic intensity scale
  shared with `Cybernetic.VSM.System4.MessageHandler` and the
  Goldrush TelemetryAlgedonic plugin (critical/euphoric 0.95,
  severe/high 0.85, moderate 0.75, anything else 0.5), calibrated
  against this supervisor's thresholds: pain is processed above
  0.7 and auto-intervenes above 0.8, so a moderate signal lands
  in the escalate-for-analysis band and only severe/critical
  intervene. Algedonic source extraction: the payload's
  `"source_system"` through the s1..s5 whitelist;
  Goldrush-shaped payloads (which carry `"metrics"` and no
  source) report as `:goldrush_telemetry`, matching the plugin's
  in-process reports; anything else reports as `:amqp_ingress`
  (Phase 2, §7: the signal arrived over the broker and nothing in
  it says from whom). Signal identity (Phase 2, §7): a payload's
  `"signal_id"` is preserved through dispatch; one is minted at
  dispatch for payloads that arrive without one.
  """
  @spec process_vsm_message(map(), String.t() | nil) :: :ok | {:error, term()}
  def process_vsm_message(message, routing_key) when is_map(message) do
    cond do
      algedonic_signal_type(message, routing_key) != nil ->
        dispatch_algedonic_message(message, routing_key)

      policy_update_message?(message) ->
        dispatch_policy_update_message(message)

      true ->
        Logger.warning(
          "System3 ControlSupervisor: unknown VSM message type: " <>
            inspect(message_type_of(message))
        )

        {:error, :unknown_message_type}
    end
  end

  def process_vsm_message(_message, _routing_key), do: {:error, :unknown_message_type}

  @doc """
  Get audit report
  """
  def get_audit_report(from \\ nil, to \\ nil) do
    GenServer.call(__MODULE__, {:get_audit_report, from, to})
  end

  # ========== CALLBACKS ==========

  @impl true
  def handle_info(:health_check, state) do
    # Monitor health of S1 and S2 systems
    new_state = perform_health_checks(state)

    # Determine if intervention is needed
    new_state = evaluate_intervention_need(new_state)

    # Schedule next check
    Process.send_after(self(), :health_check, @health_check_interval)

    {:noreply, new_state}
  end

  @impl true
  def handle_info(:compliance_check, state) do
    # Check compliance with S5 policies
    new_state = perform_compliance_checks(state)

    # Enforce policies if violations found
    new_state = enforce_policies(new_state)

    # Schedule next check
    Process.send_after(self(), :compliance_check, @compliance_check_interval)

    {:noreply, new_state}
  end

  @impl true
  def handle_info(:audit_cycle, state) do
    # System 3* audit function. perform_system_audit/1 records its
    # own audit_cycle entry into the audit log (Phase 1, IP-27).
    {audit_results, state} = perform_system_audit(state)

    # Send audit results to S4 for analysis
    send_to_s4(:audit_results, audit_results)

    Logger.info("System3 audit completed: #{inspect(Map.keys(audit_results))}")

    # Schedule next audit
    Process.send_after(self(), :audit_cycle, @audit_interval)

    new_state = %{state | metrics: Map.update!(state.metrics, :audit_cycles, &(&1 + 1))}

    {:noreply, new_state}
  end

  @impl true
  def handle_info(:load_policies, state) do
    # Resync pull (Phase 3 §6.4.1 ¶2): pull the currently active
    # operational artifact from S5 and apply it through the same
    # public cast the feed uses, so the volatile cache self-heals
    # after any restart and a missed push is corrected within one
    # compliance cycle. A failed pull leaves the cache untouched
    # and is audit-recorded.
    case fetch_policies_from_s5() do
      {:ok, {policy_id, policy_data}} ->
        Logger.info("Loaded active operational policy #{policy_id} from S5 (resync pull)")
        update_policy(policy_id, policy_data)
        {:noreply, state}

      :none ->
        Logger.info("Resync pull: no active operational policy in S5")
        {:noreply, state}

      {:error, reason} ->
        Cybernetic.Audit.Log.record(:policy_resync_failed, %{reason: inspect(reason)})
        Logger.warning("Policy resync pull failed: #{inspect(reason)}")
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:amqp_message, message}, state) do
    # In-process delivery (in-process senders, tests): dispatch
    # through the same entry point the AMQP queue consumer uses.
    # State changes flow through the dispatch targets
    # (report_algedonic/3, update_policy/2), so this process's own
    # state is unchanged here.
    case process_vsm_message(message, nil) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("System3 ControlSupervisor: dropped VSM message: #{inspect(reason)}")
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast({:algedonic_signal, signal_type, intensity, source, signal_id, via}, state) do
    signal_id = signal_id || mint_signal_id()

    if MapSet.member?(state.seen_signal_ids.ids, signal_id) do
      # Phase 2 (§7): a repeat arrival of an already-seen signal id
      # is a duplicate - the same physical signal reaching this
      # entry point by a second path. It is not buffered and not
      # counted; it is witnessed as evidence of the redundant path.
      Cybernetic.Audit.Log.record(:algedonic_duplicate, %{
        signal_id: signal_id,
        origin: source,
        via: via
      })

      {:noreply, state}
    else
      state = %{
        state
        | seen_signal_ids: remember_signal_id(state.seen_signal_ids, signal_id)
      }

      # Buffer algedonic signals for processing
      signal = %{
        type: signal_type,
        intensity: intensity,
        source: source,
        signal_id: signal_id,
        timestamp: DateTime.utc_now()
      }

      # Phase 1 (IP-27): the signal is witnessed into the audit log
      # at the moment it is received, and the metrics counter that
      # the audit cycle reconciles against the log is kept with it.
      # Phase 2 (§7): the entry carries the signal's identity, so
      # counts are counts of distinct signals, not of arrivals.
      Cybernetic.Audit.Log.record(:algedonic_signal, %{
        signal_type: signal_type,
        intensity: intensity,
        source: source,
        signal_id: signal_id
      })

      new_buffer = :queue.in(signal, state.algedonic_buffer)

      new_state = %{
        state
        | algedonic_buffer: new_buffer,
          metrics: Map.update!(state.metrics, :algedonic_signals, &(&1 + 1))
      }

      # Process if threshold exceeded
      new_state =
        if signal_type == :pain && intensity > @pain_threshold do
          handle_pain_signal(signal, new_state)
        else
          new_state
        end

      {:noreply, new_state}
    end
  end

  @impl true
  def handle_cast({:update_policy, policy_id, policy_data}, state) do
    # Phase 3 (§6.4.1 ¶2): S3's receipt record — the :policy_update
    # entry at this end of the feed, answering PolicyFeed's
    # side: :sent. (Phase 1 never wired this record.)
    Cybernetic.Audit.Log.record(:policy_update, %{
      policy_id: policy_id,
      side: :received
    })

    # Update policy cache
    new_policies = Map.put(state.policy_cache, policy_id, policy_data)
    new_state = %{state | policy_cache: new_policies}

    # Re-evaluate compliance with new policy
    new_state = perform_compliance_checks(new_state)

    # Enforce policies if violations found
    new_state = enforce_policies(new_state)

    Logger.info("Updated policy #{policy_id}")

    {:noreply, new_state}
  end

  @impl true
  def handle_call(:get_status, _from, state) do
    status = %{
      control_state: state.state,
      health_status: aggregate_health_status(state),
      active_interventions: map_size(state.active_interventions),
      circuit_breakers_open: count_open_breakers(state),
      recent_algedonic: get_recent_algedonic(state),
      metrics: state.metrics
    }

    {:reply, status, state}
  end

  @impl true
  def handle_call({:intervene, target, action, reason}, _from, state) do
    # Create intervention
    intervention = %{
      id: generate_intervention_id(),
      target: target,
      action: action,
      reason: reason,
      started_at: DateTime.utc_now(),
      status: :active
    }

    # Execute intervention
    case execute_intervention(intervention, state) do
      {:ok, result} ->
        # Track active intervention
        new_interventions =
          Map.put(
            state.active_interventions,
            intervention.id,
            intervention
          )

        new_state = %{state | active_interventions: new_interventions, state: :intervening}

        # The intervention itself is recorded by execute_intervention/2
        Logger.info("Intervention started: #{intervention.id} - #{result}")

        {:reply, {:ok, intervention.id}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:get_audit_report, from, to}, _from, state) do
    report = generate_audit_report(from, to, state)
    {:reply, report, state}
  end

  # ========== PRIVATE FUNCTIONS - MONITORING ==========

  defp perform_health_checks(state) do
    # Check S1 operational health
    s1_health = check_system_health(:system1)

    # Check S2 coordination health
    s2_health = check_system_health(:system2)

    # Check resource utilization
    resource_health = check_resource_utilization()

    # Update monitors
    new_monitors = %{
      system1: s1_health,
      system2: s2_health,
      resources: resource_health,
      timestamp: DateTime.utc_now()
    }

    # Update metrics
    new_metrics = update_health_metrics(state.metrics, new_monitors)

    # Check for degradation
    new_state = %{state | health_monitors: new_monitors, metrics: new_metrics}

    # Evaluate overall health
    evaluate_system_health(new_state)
  end

  defp check_system_health(system) do
    # Query system health endpoint
    {:ok, status} = query_system_status(system)

    %{
      status: determine_health_status(status),
      metrics: status.metrics,
      errors: status.errors || [],
      last_checked: DateTime.utc_now()
    }
  end

  defp check_resource_utilization do
    # Check CPU, memory, message queue depth
    %{
      cpu: :erlang.statistics(:scheduler_wall_time),
      memory: :erlang.memory(),
      processes: :erlang.system_info(:process_count),
      message_queues: check_message_queues()
    }
  end

  defp check_message_queues do
    # Check AMQP queue depths
    # In production, query RabbitMQ management API
    %{
      system1_queue: 0,
      system2_queue: 0,
      system3_queue: 0,
      system4_queue: 0,
      system5_queue: 0
    }
  end

  # ========== PRIVATE FUNCTIONS - COMPLIANCE ==========

  defp perform_compliance_checks(state) do
    # Check each policy for compliance
    violations =
      state.policy_cache
      |> Enum.flat_map(fn {policy_id, policy} ->
        check_policy_compliance(policy_id, policy, state)
      end)

    # Phase 3 (WC G3): every violation is witnessed into the audit
    # log at this seam — the one place policy id and violations meet —
    # for EVERY violation, not only the severities enforcement acts
    # on. Before this seam, :policy_violation existed only as a
    # reader filter over a permanently empty set (the WC pass refuted
    # "Compliance Breach" as a computable finding type); the review
    # loop's Compliance Breach findings read this record.
    Enum.each(violations, fn violation ->
      Cybernetic.Audit.Log.record(:policy_violation, %{
        policy_id: violation.policy_id,
        policy_type: violation.type,
        resource: Map.get(violation, :resource),
        severity: violation.severity,
        current: Map.get(violation, :current_value),
        limit: Map.get(violation, :limit)
      })
    end)

    # Update compliance status
    new_compliance = %{
      checked_at: DateTime.utc_now(),
      policies_checked: map_size(state.policy_cache),
      violations: violations,
      compliance_rate: calculate_compliance_rate(violations, state.policy_cache)
    }

    %{state | compliance_checks: new_compliance}
  end

  defp check_policy_compliance(policy_id, policy, state) do
    # Check specific policy rules. Violations carry the policy id
    # from this seam (Phase 3, WC G3) so the :policy_violation record
    # and any resulting intervention can name the policy they came
    # from.
    violations =
      case policy.type do
        :resource_limit ->
          check_resource_limit_policy(policy, state)

        :operational ->
          check_operational_policy(policy, state)

        :security ->
          check_security_policy(policy, state)

        :sla ->
          check_sla_policy(policy, state)

        _ ->
          []
      end

    Enum.map(violations, &Map.put(&1, :policy_id, policy_id))
  end

  defp enforce_policies(state) do
    case state.compliance_checks do
      %{violations: []} ->
        state

      %{violations: violations} ->
        # Enforce each violation
        Enum.reduce(violations, state, fn violation, acc_state ->
          enforce_policy_violation(violation, acc_state)
        end)
    end
  end

  defp enforce_policy_violation(violation, state) do
    # Take corrective action based on violation type
    case violation.severity do
      :critical ->
        # Immediate intervention
        intervention = create_policy_intervention(violation)

        case execute_intervention(intervention, state) do
          {:ok, _result} ->
            # Track active intervention and change state
            new_interventions =
              Map.put(
                state.active_interventions,
                intervention.id,
                intervention
              )

            %{state | active_interventions: new_interventions, state: :critical}

          {:error, _reason} ->
            # Still change state to indicate violation detected
            %{state | state: :critical}
        end

      :high ->
        # Trigger circuit breaker and change state
        new_state = trigger_circuit_breaker(violation.component, state)
        %{new_state | state: :warning}

      :medium ->
        # Send warning to S2 for coordination adjustment
        send_to_s2(:policy_warning, violation)
        %{state | state: :warning}

      :low ->
        # Log and monitor
        Logger.warning("Policy violation: #{inspect(violation)}")
        state
    end
  end

  # ========== PRIVATE FUNCTIONS - INITIALIZATION ==========

  defp init_health_monitors do
    %{
      system1: %{status: :healthy, last_checked: DateTime.utc_now()},
      system2: %{status: :healthy, last_checked: DateTime.utc_now()},
      resources: %{status: :healthy, last_checked: DateTime.utc_now()}
    }
  end

  defp init_compliance_checks do
    %{
      checked_at: DateTime.utc_now(),
      policies_checked: 0,
      violations: [],
      compliance_rate: 1.0
    }
  end

  # ========== PRIVATE FUNCTIONS - CIRCUIT BREAKERS ==========

  defp init_circuit_breakers do
    %{
      system1: create_circuit_breaker(:system1),
      system2: create_circuit_breaker(:system2),
      amqp: create_circuit_breaker(:amqp),
      database: create_circuit_breaker(:database),
      external_api: create_circuit_breaker(:external_api)
    }
  end

  defp create_circuit_breaker(name) do
    %{
      name: name,
      state: :closed,
      failure_count: 0,
      last_failure: nil,
      opened_at: nil,
      half_open_at: nil
    }
  end

  defp trigger_circuit_breaker(component, state) do
    breaker = Map.get(state.circuit_breakers, component)

    case breaker do
      nil ->
        state

      %{state: :closed} ->
        # Increment failure count
        new_breaker = %{
          breaker
          | failure_count: breaker.failure_count + 1,
            last_failure: DateTime.utc_now()
        }

        # Open if threshold exceeded
        new_breaker =
          if new_breaker.failure_count >= @circuit_breaker_threshold do
            open_circuit_breaker(new_breaker)
          else
            new_breaker
          end

        new_breakers = Map.put(state.circuit_breakers, component, new_breaker)
        %{state | circuit_breakers: new_breakers}

      %{state: :open} ->
        # Already open, check if should transition to half-open
        check_circuit_breaker_timeout(breaker, state)

      %{state: :half_open} ->
        # Failed again, reopen
        new_breaker = open_circuit_breaker(breaker)
        new_breakers = Map.put(state.circuit_breakers, component, new_breaker)
        %{state | circuit_breakers: new_breakers}
    end
  end

  defp open_circuit_breaker(breaker) do
    Logger.warning("Opening circuit breaker for #{breaker.name}")

    # Send alert to S4
    send_to_s4(:circuit_breaker_open, %{
      component: breaker.name,
      failure_count: breaker.failure_count
    })

    %{
      breaker
      | state: :open,
        opened_at: DateTime.utc_now(),
        half_open_at: DateTime.add(DateTime.utc_now(), 30, :second)
    }
  end

  # ========== PRIVATE FUNCTIONS - INTERVENTIONS ==========

  defp execute_intervention(intervention, _state) do
    Logger.info("Executing intervention: #{inspect(intervention)}")

    result =
      case intervention.action do
        :restart_component ->
          restart_component(intervention.target)

        :throttle_input ->
          throttle_component_input(intervention.target)

        :redirect_traffic ->
          redirect_traffic(intervention.target)

        :scale_resources ->
          scale_resources(intervention.target)

        :emergency_stop ->
          emergency_stop(intervention.target)

        _ ->
          {:error, :unknown_action}
      end

    # Phase 1 (IP-27): every intervention execution - manual,
    # algedonic-triggered, or policy-driven - is witnessed into the
    # audit log with its outcome.
    # Phase 3 (WC G3): the record also carries the intervention's
    # reason, rendered as a string, and its policy linkage, so the
    # review loop can group interventions by reason (the SOP
    # Inefficiency findings were not computable without them).
    Cybernetic.Audit.Log.record(:intervention, %{
      intervention_id: intervention.id,
      action: intervention.action,
      target: audit_target(intervention.target),
      outcome: audit_outcome(result),
      reason: audit_reason(Map.get(intervention, :reason)),
      policy_id: Map.get(intervention, :policy_id)
    })

    result
  end

  # Audit payloads are JSON data: targets and outcomes are rendered
  # as plain strings.
  defp audit_target({:system, system_num}), do: "system:#{system_num}"
  defp audit_target({:process, pid}) when is_pid(pid), do: inspect(pid)
  defp audit_target(target) when is_atom(target), do: Atom.to_string(target)
  defp audit_target(target), do: inspect(target)

  defp audit_outcome({:ok, result}) when is_atom(result), do: "ok:#{result}"
  defp audit_outcome({:ok, result}), do: "ok:#{inspect(result)}"
  defp audit_outcome({:error, reason}), do: "error:#{inspect(reason)}"
  defp audit_outcome(other), do: inspect(other)

  # Intervention reasons rendered for the record (Phase 3, G3):
  # policy-driven interventions carry {:policy_violation, type};
  # manual ones carry the caller's term.
  defp audit_reason(nil), do: nil
  defp audit_reason({:policy_violation, type}), do: "policy_violation:#{type}"
  defp audit_reason(reason) when is_binary(reason), do: reason
  defp audit_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp audit_reason(other), do: inspect(other)

  # VSM.Supervisor starts bare module specs, so its child ids are
  # the child modules themselves - not :"system#{n}" atoms.
  # Addressing a restart to :"system#{n}" returns
  # {:error, :not_found}; the old code discarded that result and
  # reported {:ok, :restarted} regardless, so automatic restarts
  # silently never happened.
  defp vsm_child_id(1), do: Cybernetic.VSM.System1.Operational
  defp vsm_child_id(2), do: Cybernetic.VSM.System2.Coordinator
  defp vsm_child_id(3), do: Cybernetic.VSM.System3.Control
  defp vsm_child_id(4), do: Cybernetic.VSM.System4.Intelligence
  defp vsm_child_id(5), do: Cybernetic.VSM.System5.Policy
  defp vsm_child_id(_), do: nil

  # restart_child/2 alone only starts a child that is not running;
  # for a live-but-unhealthy child it returns {:error, :running}.
  # Terminate first, then start it fresh.
  defp restart_vsm_child(child_id) do
    case Supervisor.restart_child(Cybernetic.VSM.Supervisor, child_id) do
      {:ok, _pid} ->
        {:ok, :restarted}

      {:error, :running} ->
        with :ok <- Supervisor.terminate_child(Cybernetic.VSM.Supervisor, child_id),
             {:ok, _pid} <- Supervisor.restart_child(Cybernetic.VSM.Supervisor, child_id) do
          {:ok, :restarted}
        else
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp restart_component(target) do
    # Restart the target component
    result =
      case target do
        {:system, system_num} ->
          # Restart VSM system, reporting the real outcome
          with child_id when not is_nil(child_id) <- vsm_child_id(system_num),
               true <- Process.whereis(Cybernetic.VSM.Supervisor) != nil do
            restart_vsm_child(child_id)
          else
            nil -> {:error, :invalid_target}
            false -> {:error, :vsm_supervisor_not_running}
          end

        {:process, pid} ->
          # Restart specific process
          Process.exit(pid, :restart)
          {:ok, :restarted}

        _ ->
          {:error, :invalid_target}
      end

    # Phase 1 (IP-27): restarts are witnessed into the audit log
    # with their real outcome.
    Cybernetic.Audit.Log.record(:component_restart, %{
      target: audit_target(target),
      outcome: audit_outcome(result)
    })

    result
  end

  defp throttle_component_input(target) do
    # Implement input throttling
    send_to_s2(:throttle, %{target: target, rate: 0.5})
    {:ok, :throttled}
  end

  # ========== PRIVATE FUNCTIONS - ALGEDONIC PROCESSING ==========

  defp handle_pain_signal(signal, state) do
    Logger.warning("Pain signal received: #{inspect(signal)}")

    # Check if intervention needed
    if signal.intensity > @intervention_threshold do
      # Create automatic intervention
      intervention = %{
        id: generate_intervention_id(),
        target: signal.source,
        action: determine_intervention_action(signal),
        reason: {:algedonic_pain, signal.intensity},
        started_at: DateTime.utc_now(),
        status: :active
      }

      # Execute intervention
      execute_intervention(intervention, state)

      # Update state
      new_interventions =
        Map.put(
          state.active_interventions,
          intervention.id,
          intervention
        )

      %{state | active_interventions: new_interventions, state: :critical}
    else
      # Escalate to S4 for analysis
      send_to_s4(:pain_signal, signal)

      %{state | state: :warning}
    end
  end

  defp determine_intervention_action(signal) do
    # Determine appropriate intervention based on signal
    cond do
      signal.intensity > 0.9 -> :emergency_stop
      signal.intensity > 0.8 -> :throttle_input
      signal.intensity > 0.7 -> :redirect_traffic
      true -> :monitor
    end
  end

  # ========== PRIVATE FUNCTIONS - VSM MESSAGE DISPATCH ==========

  defp message_type_of(message) do
    field(message, "type", :type) || field(message, "operation", :operation)
  end

  # Payloads arrive JSON-decoded (string keys) from AMQP, but
  # in-process senders may use atom keys; accept both.
  defp field(map, string_key, atom_key) when is_map(map) do
    Map.get(map, string_key) || Map.get(map, atom_key)
  end

  # The signal kind (:pain / :pleasure) is named by the payload
  # type ("algedonic.pain") or by the canonical routing key
  # ("s3.algedonic.pain.severe").
  defp algedonic_signal_type(message, routing_key) do
    type = field(message, "type", :type)

    cond do
      type == "algedonic.pain" -> :pain
      type == "algedonic.pleasure" -> :pleasure
      is_binary(routing_key) and String.contains?(routing_key, ".algedonic.pain") -> :pain
      is_binary(routing_key) and String.contains?(routing_key, ".algedonic.pleasure") -> :pleasure
      true -> nil
    end
  end

  defp dispatch_algedonic_message(message, routing_key) do
    case algedonic_signal_type(message, routing_key) do
      nil ->
        {:error, :unknown_message_type}

      signal_type ->
        # Phase 2 (§7): identity enters at dispatch. A payload that
        # carries a signal id keeps it (and its provenance); one
        # that arrives without an id is minted one here, and a
        # payload with no provenance at all is recorded as
        # :amqp_ingress rather than attributed to a system.
        signal_id = field(message, "signal_id", :signal_id) || mint_signal_id()

        report_algedonic(
          signal_type,
          algedonic_intensity_from(message, routing_key),
          dispatch_origin(message),
          signal_id,
          :amqp
        )

        :ok
    end
  end

  # The origin of an AMQP-dispatched signal: the payload's own
  # provenance where it carries any (see algedonic_source_from/1);
  # the bare catch-all becomes :amqp_ingress - the signal arrived
  # over the broker and nothing in it says from whom.
  defp dispatch_origin(message) do
    case algedonic_source_from(message) do
      :amqp -> :amqp_ingress
      source -> source
    end
  end

  # Remembers a signal id in the bounded dedup window (FIFO
  # eviction past @max_seen_signal_ids).
  defp remember_signal_id(%{ids: ids, fifo: fifo} = seen, signal_id) do
    ids = MapSet.put(ids, signal_id)
    fifo = :queue.in(signal_id, fifo)

    if MapSet.size(ids) > @max_seen_signal_ids do
      {{:value, oldest}, fifo} = :queue.out(fifo)
      %{seen | ids: MapSet.delete(ids, oldest), fifo: fifo}
    else
      %{seen | ids: ids, fifo: fifo}
    end
  end

  defp algedonic_intensity_from(message, routing_key) do
    explicit = field(message, "intensity", :intensity)

    if is_number(explicit) do
      explicit * 1.0
    else
      data = field(message, "data", :data)
      data = if is_map(data), do: data, else: %{}

      level =
        field(message, "severity", :severity) ||
          explicit ||
          field(data, "severity", :severity) ||
          field(data, "intensity", :intensity) ||
          routing_key_level(routing_key)

      algedonic_level_intensity(level)
    end
  end

  defp routing_key_level(routing_key) when is_binary(routing_key) do
    routing_key |> String.split(".") |> List.last()
  end

  defp routing_key_level(_routing_key), do: nil

  # The algedonic intensity scale shared with
  # Cybernetic.VSM.System4.MessageHandler and the Goldrush
  # TelemetryAlgedonic plugin (see process_vsm_message/2).
  defp algedonic_level_intensity(level) do
    case level && to_string(level) do
      "critical" -> 0.95
      "euphoric" -> 0.95
      "severe" -> 0.85
      "high" -> 0.85
      "moderate" -> 0.75
      _other -> 0.5
    end
  end

  defp algedonic_source_from(message) do
    case field(message, "source_system", :source_system) do
      "s1" ->
        :s1

      "s2" ->
        :s2

      "s3" ->
        :s3

      "s4" ->
        :s4

      "s5" ->
        :s5

      _other ->
        # Goldrush TelemetryAlgedonic signals carry metrics and no
        # source; the plugin's in-process reports use
        # :goldrush_telemetry, so the AMQP copies do too.
        if Map.has_key?(message, "metrics") or Map.has_key?(message, :metrics) do
          :goldrush_telemetry
        else
          :amqp
        end
    end
  end

  defp policy_update_message?(message) do
    field(message, "type", :type) == "policy_update" ||
      field(message, "operation", :operation) == "policy_update"
  end

  defp dispatch_policy_update_message(message) do
    policy_id = field(message, "policy_id", :policy_id) || field(message, "id", :id)

    policy_data =
      field(message, "policy_data", :policy_data) ||
        field(message, "policy", :policy) ||
        field(message, "data", :data) ||
        field(message, "payload", :payload)

    if policy_id && is_map(policy_data) do
      # Receiver-side guard (Phase 3 §6.4.1 ¶1): the same normalizer
      # that gates registration passes on policy_data arriving
      # through dispatch, before update_policy/2 stores anything —
      # so a malformed external policy_update is rejected and
      # audit-recorded instead of reaching the checkers' atom
      # dot-access (the crash / silent-pass pair the WC trace
      # demonstrated on this path).
      case Cybernetic.Intelligence.Policy.Pipeline.normalize_operational(policy_data) do
        {:ok, normalized} ->
          update_policy(policy_id, normalized)
          :ok

        {:error, reason} ->
          Cybernetic.Audit.Log.record(:policy_update_rejected, %{
            policy_id: policy_id,
            reason: inspect(reason)
          })

          Logger.warning(
            "System3 ControlSupervisor: policy_update for #{policy_id} rejected: " <>
              inspect(reason)
          )

          {:error, :policy_update_rejected}
      end
    else
      Logger.warning("System3 ControlSupervisor: policy_update message missing policy id or data")

      {:error, :invalid_policy_update}
    end
  end

  # ========== PRIVATE FUNCTIONS - AUDIT (SYSTEM 3*) ==========

  # Phase 1 (IP-27): the audit is rebuilt on evidence. Every number
  # in the report comes from (1) counts over the hash-chained audit
  # log for the period, or (2) a live read-only probe of the system
  # that owns the state (RateLimiter budgets, Coordinator slots,
  # S4 Service stats) - and the two are reconciled. Sections whose
  # numbers had no source (S1 operation counts, latency and error
  # rates, S2 coordination and fairness estimates, host CPU/memory)
  # are gone, not relabeled.
  defp perform_system_audit(state) do
    Logger.info("System 3* performing audit cycle")

    to = DateTime.utc_now()
    from = DateTime.add(to, -@audit_interval, :millisecond)

    {report, state} = build_cycle_audit_report(state, from, to)

    # The cycle appends its own entry: what it found, over what
    # period, and whether the chain it read verified.
    Cybernetic.Audit.Log.record(:audit_cycle, %{
      period_from: DateTime.to_iso8601(from),
      period_to: DateTime.to_iso8601(to),
      events_total: report.events.total,
      chain_verified: report.compliance.chain_verified,
      compliant: report.compliance.compliant
    })

    {report, state}
  end

  # The per-minute cycle's report (2026-12-11): the counts come
  # from this process's cursor fold over the log's proven tail
  # instead of two whole-chain decodes around the verification,
  # and the full `verify_chain` stays exactly where it was —
  # every cycle, whole chain, no cursor anywhere near it. That
  # verification is the cycle's duty and its floor: at ~250k
  # entries it alone costs seconds, so a cycle is never free,
  # but between cycles nothing re-scans history. The counts are
  # as of the refresh barrier, where the period read always
  # was; the logged-algedonic total used to be read again after
  # the verification, and a signal another process records
  # during one is now the next cycle's — this process's own
  # counter cannot move mid-cycle (its casts queue behind it)
  # and its records precede the barrier in mailbox order, so
  # the reconciliation below judges the same relation.
  # Exported without docs, like the log's snapshot consumers,
  # so tests can drive successive cycles against the full
  # report without waiting out the timer.
  @doc false
  def build_cycle_audit_report(state, from, to) do
    state = refresh_audit_cycle(state, from)

    entries =
      for {ts, entry} <- state.audit_retained,
          DateTime.compare(ts, to) != :gt,
          do: entry

    chain_result = Cybernetic.Audit.Log.verify_chain()

    {assemble_audit_report(state, from, to, entries, state.audit_logged_algedonic, chain_result),
     state}
  end

  # The cycle fold. The first refresh of an incarnation — and
  # any cursor the barrier cannot prove — is the full snapshot;
  # later ones decode only new entries. Retained are exactly
  # the entries a range read would admit (`Log.entry_timestamp/1`
  # is its parse) at or after the current period's start, in
  # sequence order, future-dated ones included, plus the
  # whole-chain logged-algedonic count the reconciliation
  # needs. Pruning below the period start is sound only while
  # periods move forward, so a period starting before the
  # retained horizon — a clock stepped backwards — discards
  # the cursor and reads full rather than answering from a
  # pruned set. A read, not a verification, as the decodes it
  # replaces always were; the cycle's own full `verify_chain`
  # still re-hashes every byte a minute later at the latest.
  # A down log is the empty record, as the whole-chain reads
  # answered, and the cursor drops with it.
  defp refresh_audit_cycle(state, from) do
    cursor =
      if state.audit_horizon && DateTime.compare(from, state.audit_horizon) == :lt do
        nil
      else
        state.audit_cursor
      end

    case Cybernetic.Audit.Log.entries_since(cursor) do
      :not_running ->
        %{
          state
          | audit_cursor: nil,
            audit_retained: [],
            audit_logged_algedonic: 0,
            audit_horizon: nil
        }

      {:full, entries, cursor} ->
        admitted = admitted_entries(entries)

        %{
          state
          | audit_cursor: cursor,
            audit_retained: at_or_after(admitted, from),
            audit_logged_algedonic: count_algedonic(admitted),
            audit_horizon: from
        }

      {:tail, entries, cursor} ->
        admitted = admitted_entries(entries)

        %{
          state
          | audit_cursor: cursor,
            audit_retained: at_or_after(state.audit_retained ++ admitted, from),
            audit_logged_algedonic: state.audit_logged_algedonic + count_algedonic(admitted),
            audit_horizon: from
        }
    end
  end

  defp admitted_entries(entries) do
    Enum.flat_map(entries, fn entry ->
      case Cybernetic.Audit.Log.entry_timestamp(entry) do
        nil -> []
        ts -> [{ts, entry}]
      end
    end)
  end

  defp at_or_after(admitted, from) do
    Enum.filter(admitted, fn {ts, _entry} -> DateTime.compare(ts, from) != :lt end)
  end

  defp count_algedonic(admitted) do
    Enum.count(admitted, fn {_ts, entry} -> entry["type"] == "algedonic_signal" end)
  end

  # The on-demand report keeps the whole-chain reads: its period
  # is the caller's, arbitrarily old, and no retained horizon
  # can answer it. Operator-priced, never a timer.
  @doc false
  def build_audit_report(state, from, to) do
    entries = Cybernetic.Audit.Log.entries_between(from, to)
    chain_result = Cybernetic.Audit.Log.verify_chain()

    logged_algedonic =
      Cybernetic.Audit.Log.entries_between(nil, nil)
      |> Enum.count(&(&1["type"] == "algedonic_signal"))

    assemble_audit_report(state, from, to, entries, logged_algedonic, chain_result)
  end

  defp assemble_audit_report(state, from, to, entries, logged_algedonic, chain_result) do
    events = summarize_audit_events(entries)
    chain_verified = match?({:ok, _}, chain_result)

    violations =
      entries
      |> Enum.filter(&(&1["type"] in ["causality_violation", "policy_violation"]))
      |> Enum.map(fn entry ->
        %{type: entry["type"], seq: entry["seq"], ts: entry["ts"], payload: entry["payload"]}
      end)

    # Reconciliation: this process's own algedonic counter counts
    # every signal this incarnation received; the log holds every
    # signal recorded since it started. The counter can lag the log
    # (signals recorded by a previous ControlSupervisor incarnation)
    # but it must never exceed it - if it does, recording is broken.
    counter = state.metrics.algedonic_signals
    algedonic_consistent = counter <= logged_algedonic

    anomalies =
      []
      |> add_anomaly(not chain_verified, {:audit_chain_unverified, chain_result})
      |> add_anomaly(
        not algedonic_consistent,
        {:algedonic_counter_exceeds_log, counter, logged_algedonic}
      )
      |> add_anomaly(violations != [], {:policy_or_causality_violations, length(violations)})

    %{
      timestamp: DateTime.utc_now(),
      period: %{from: from, to: to},
      events: events,
      resources: %{budgets: audit_budgets()},
      coordination: audit_coordination(),
      s4_service: audit_s4_service(),
      compliance: %{
        compliant: chain_verified and violations == [],
        chain_verified: chain_verified,
        violations: violations
      },
      reconciliation: %{
        algedonic_signals: %{
          counter: counter,
          logged_total: logged_algedonic,
          consistent: algedonic_consistent
        }
      },
      anomalies: anomalies
    }
  end

  defp add_anomaly(anomalies, true, anomaly), do: [anomaly | anomalies]
  defp add_anomaly(anomalies, false, _anomaly), do: anomalies

  defp summarize_audit_events(entries) do
    grouped = Enum.group_by(entries, & &1["type"])
    algedonic = Map.get(grouped, "algedonic_signal", [])
    interventions = Map.get(grouped, "intervention", [])
    denials = Map.get(grouped, "budget_denial", [])

    %{
      total: length(entries),
      algedonic_signals: %{
        total: length(algedonic),
        pain: Enum.count(algedonic, &(&1["payload"]["signal_type"] == "pain")),
        pleasure: Enum.count(algedonic, &(&1["payload"]["signal_type"] == "pleasure")),
        by_source: count_payload_values(algedonic, "source")
      },
      interventions: %{
        total: length(interventions),
        succeeded:
          Enum.count(interventions, &String.starts_with?(&1["payload"]["outcome"] || "", "ok:")),
        failed:
          Enum.count(
            interventions,
            &String.starts_with?(&1["payload"]["outcome"] || "", "error:")
          )
      },
      budget_denials: %{
        total: length(denials),
        by_key: count_payload_values(denials, "budget_key")
      },
      component_restarts: length(Map.get(grouped, "component_restart", [])),
      causality_violations: length(Map.get(grouped, "causality_violation", [])),
      audit_cycles: length(Map.get(grouped, "audit_cycle", []))
    }
  end

  defp count_payload_values(entries, key) do
    Enum.frequencies_by(entries, & &1["payload"][key])
  end

  # Live probes: each reads the state of the process that owns it.
  # A probe whose owner is not running reports that plainly instead
  # of estimating.
  defp audit_budgets do
    Cybernetic.VSM.System3.RateLimiter.all_budgets()
  catch
    :exit, {:noproc, _} -> %{status: :not_running}
  end

  # Q-38: Service.stats/0 catches only {:noproc, _} internally — a
  # hung Service (the 5 s GenServer.call timeout) or one that dies
  # mid-call exits the caller, and this process neither traps exits
  # nor had any catch in the audit chain, so either exit killed the
  # ControlSupervisor mid-audit: Q-26's kill mechanism at the site
  # Q-26 excluded by name (SLATE-L78-PROBE, line 8). The catch is
  # reason-matched: absence keeps the callee's own wording (it
  # cannot normally reach here — stats/0 swallows noproc itself);
  # a timeout or any other exit means the Service is present but
  # not answering.
  defp audit_s4_service do
    Cybernetic.VSM.System4.Service.stats()
  catch
    :exit, {:noproc, _} -> %{error: "Service not running"}
    :exit, _ -> %{error: "Service not responding"}
  end

  defp audit_coordination do
    case Cybernetic.VSM.System2.Coordinator.get_stats() do
      {:ok, stats} -> stats
      {:error, _} -> %{status: :not_running}
    end
  end

  # ========== PRIVATE FUNCTIONS - HELPERS ==========

  defp init_metrics do
    %{
      interventions_total: 0,
      interventions_success: 0,
      circuit_breaker_trips: 0,
      policy_violations: 0,
      audit_cycles: 0,
      algedonic_signals: 0
    }
  end

  defp update_health_metrics(metrics, monitors) do
    # Update telemetry metrics
    :telemetry.execute(
      [:cybernetic, :system3, :health],
      %{
        s1_health: health_to_score(monitors.system1.status),
        s2_health: health_to_score(monitors.system2.status),
        resource_usage: monitors.resources.cpu
      },
      %{}
    )

    metrics
  end

  defp health_to_score(:healthy), do: 1.0
  defp health_to_score(:degraded), do: 0.7
  defp health_to_score(:failing), do: 0.3
  defp health_to_score(:failed), do: 0.0

  defp aggregate_health_status(state) do
    statuses = [
      state.health_monitors[:system1][:status],
      state.health_monitors[:system2][:status]
    ]

    cond do
      :failed in statuses -> :failed
      :failing in statuses -> :failing
      :degraded in statuses -> :degraded
      true -> :healthy
    end
  end

  defp evaluate_system_health(state) do
    health = aggregate_health_status(state)

    new_state =
      case health do
        :failed -> %{state | state: :critical}
        :failing -> %{state | state: :warning}
        :degraded -> %{state | state: :warning}
        :healthy -> %{state | state: :normal}
      end

    # Send health update to S4
    send_to_s4(:health_update, %{
      status: health,
      details: state.health_monitors
    })

    new_state
  end

  defp evaluate_intervention_need(state) do
    # Determine if automatic intervention is needed
    cond do
      state.state == :critical && map_size(state.active_interventions) == 0 ->
        # Need immediate intervention
        intervention = create_automatic_intervention(state)
        execute_intervention(intervention, state)

        %{
          state
          | active_interventions:
              Map.put(
                state.active_interventions,
                intervention.id,
                intervention
              )
        }

      true ->
        state
    end
  end

  defp create_automatic_intervention(state) do
    %{
      id: generate_intervention_id(),
      target: determine_intervention_target(state),
      action: :restart_component,
      reason: {:automatic, state.health_monitors},
      started_at: DateTime.utc_now(),
      status: :active
    }
  end

  defp determine_intervention_target(state) do
    # Determine which component needs intervention
    cond do
      state.health_monitors[:system1][:status] == :failed ->
        {:system, 1}

      state.health_monitors[:system2][:status] == :failed ->
        {:system, 2}

      true ->
        {:system, 1}
    end
  end

  # Canonical addressing (coupling #6): inter-system traffic uses
  # sN.<channel> keys on the cyb.commands exchange. Coordination
  # traffic for S2 uses the same s2.coordinate key S1 uses.
  defp send_to_s2(operation, data) do
    Publisher.publish(
      "cyb.commands",
      "s2.coordinate",
      %{
        operation: operation,
        payload: data,
        source: "system3",
        timestamp: DateTime.utc_now()
      }
    )
  end

  # Intelligence traffic for S4 uses the canonical s4.intelligence
  # key (the same key S2 forwards with).
  defp send_to_s4(operation, data) do
    Publisher.publish(
      "cyb.commands",
      "s4.intelligence",
      %{
        operation: operation,
        payload: data,
        source: "system3",
        timestamp: DateTime.utc_now()
      }
    )
  end

  # The resync pull (§6.4.1 ¶2), replacing the hard-coded stub
  # (whose "resource_limits" entry carried a max_queue_depth key no
  # checker reads — the ¶1 normalizer now rejects that shape at
  # every door). System5.Policy delegates to the Pipeline; the
  # active S3-typed artifact, if one exists, is the pull's result.
  defp fetch_policies_from_s5 do
    Cybernetic.VSM.System5.Policy.active_operational_policy()
  end

  defp generate_intervention_id do
    "intervention_" <> (:crypto.strong_rand_bytes(8) |> Base.encode16())
  end

  defp count_open_breakers(state) do
    state.circuit_breakers
    |> Map.values()
    |> Enum.count(&(&1.state == :open))
  end

  defp get_recent_algedonic(state) do
    state.algedonic_buffer
    |> :queue.to_list()
    |> Enum.take(-10)
  end

  defp generate_audit_report(from, to, state) do
    # The state snapshot, plus the evidence-based audit for the
    # period (Phase 1, IP-27): log counts, live probes, compliance
    # from the verified chain. A nil period defaults to the last
    # hour for the audit section.
    audit_to = to || DateTime.utc_now()
    audit_from = from || DateTime.add(audit_to, -3600, :second)

    %{
      period: %{from: from, to: to},
      control_state: state.state,
      health_summary: state.health_monitors,
      compliance_summary: state.compliance_checks,
      interventions: state.active_interventions,
      circuit_breakers: state.circuit_breakers,
      metrics: state.metrics,
      audit: build_audit_report(state, audit_from, audit_to),
      generated_at: DateTime.utc_now()
    }
  end

  # Real health inputs: a system is queried through the process that
  # represents it in the supervision tree. A missing process is a
  # failed system; a live one reports its real queue/memory metrics.
  defp query_system_status(system) do
    case system_process(system) do
      nil ->
        {:ok,
         %{
           status: :failed,
           metrics: %{},
           errors: ["#{inspect(system)} process is not running"]
         }}

      pid ->
        info = Process.info(pid, [:message_queue_len, :memory])

        {:ok,
         %{
           metrics: %{
             message_queue_len: info[:message_queue_len],
             memory: info[:memory]
           },
           errors: []
         }}
    end
  end

  defp system_process(:system1), do: Process.whereis(Cybernetic.VSM.System1.Operational)
  defp system_process(:system2), do: Process.whereis(Cybernetic.VSM.System2.Coordinator)
  defp system_process(_system), do: nil

  # Health is computed from the queried status, never assumed:
  # an explicitly down system or a pile-up of errors is :failed,
  # any errors degrade, otherwise the system is :healthy.
  defp determine_health_status(status) do
    errors = Map.get(status, :errors) || []

    cond do
      Map.get(status, :status) in [:failed, :down] -> :failed
      length(errors) >= 3 -> :failed
      errors != [] -> :degraded
      Map.get(status, :status) == :degraded -> :degraded
      true -> :healthy
    end
  end

  defp check_resource_limit_policy(policy, _state) do
    violations = []

    # Check CPU usage against policy (a nil reading is no
    # measurement, not a pass and not a breach — D9)
    violations =
      if Map.has_key?(policy.rules, :max_cpu) do
        current_cpu = get_current_cpu_usage()
        max_cpu = policy.rules.max_cpu

        if is_number(current_cpu) and current_cpu > max_cpu do
          violation = %{
            type: :resource_limit,
            resource: :cpu,
            severity: :critical,
            current_value: current_cpu,
            limit: max_cpu,
            component: :system,
            description: "CPU usage #{current_cpu} exceeds limit #{max_cpu}"
          }

          [violation | violations]
        else
          violations
        end
      else
        violations
      end

    # Check memory usage against policy
    violations =
      if Map.has_key?(policy.rules, :max_memory) do
        current_memory = get_current_memory_usage()
        max_memory = policy.rules.max_memory

        if is_number(current_memory) and current_memory > max_memory do
          violation = %{
            type: :resource_limit,
            resource: :memory,
            severity: :high,
            current_value: current_memory,
            limit: max_memory,
            component: :system,
            description: "Memory usage #{current_memory} exceeds limit #{max_memory}"
          }

          [violation | violations]
        else
          violations
        end
      else
        violations
      end

    violations
  end

  defp check_operational_policy(_policy, _state), do: []
  defp check_security_policy(_policy, _state), do: []
  defp check_sla_policy(_policy, _state), do: []
  defp calculate_compliance_rate(_violations, _policies), do: 1.0

  defp create_policy_intervention(violation) do
    %{
      id: generate_intervention_id(),
      # Default to System 1 for resource violations
      target: {:system, 1},
      action: determine_policy_action(violation),
      reason: {:policy_violation, violation.type},
      # Phase 3 (G3): the violation's policy id, copied so the
      # :intervention audit record links back to the policy.
      policy_id: Map.get(violation, :policy_id),
      started_at: DateTime.utc_now(),
      status: :active
    }
  end

  defp determine_policy_action(violation) do
    case violation.type do
      :resource_limit when violation.severity == :critical -> :throttle_input
      :resource_limit -> :monitor
      _ -> :monitor
    end
  end

  defp redirect_traffic(_target), do: {:ok, :redirected}
  defp scale_resources(_target), do: {:ok, :scaled}
  defp emergency_stop(_target), do: {:ok, :stopped}
  defp check_circuit_breaker_timeout(_breaker, state), do: state
  # Helper functions for resource monitoring
  # Real readings (Phase 3, D9): the resource_limit checkers and
  # the Pipeline's shadow evaluation compare policies against
  # these. They replace jitter helpers that fabricated a plausible
  # number — a policy feed into a fabricated measurement would
  # repeat the original sin in the phase meant to end it. Both
  # return a fraction in [0, 1], or nil when :os_mon has no
  # reading: callers treat nil as "no measurement", never as zero.
  @doc """
  Current CPU utilization as a fraction in [0, 1] from `:cpu_sup`,
  or nil when unavailable.
  """
  def get_current_cpu_usage do
    case :cpu_sup.util() do
      percent when is_number(percent) -> Float.round(percent / 100, 4)
      _other -> nil
    end
  catch
    :exit, _ -> nil
  end

  @doc """
  Current memory utilization as a fraction in [0, 1] from
  `:memsup` (used / total system memory), or nil when unavailable.
  """
  def get_current_memory_usage do
    data = :memsup.get_system_memory_data()
    total = Keyword.get(data, :total_memory)
    free = Keyword.get(data, :free_memory)

    if is_integer(total) and total > 0 and is_integer(free) do
      Float.round((total - free) / total, 4)
    else
      nil
    end
  catch
    :exit, _ -> nil
  end
end
