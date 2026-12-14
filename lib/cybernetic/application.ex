defmodule Cybernetic.Application do
  @moduledoc """
  Boots the Cybernetic runtime mapped to VSM systems.

  In test mode (`:minimal_test_mode`), only essential services are started:
  - JWKSCache, AuthManager (for auth/JWT tests)
  - Phoenix.PubSub (for event tests)

  This dramatically improves test speed and reduces noise.
  """
  use Application
  require Logger

  @impl Application
  @spec start(Application.start_type(), term()) :: {:ok, pid()} | {:error, term()}
  def start(_type, _args) do
    # Default-off production admission/trust clients: a
    # no-op unless deployment env explicitly enabled both,
    # and a secret-free boot refusal when that config is
    # partial or malformed. Before children, so ledger
    # supervision and the ledger client share one path.
    Cybernetic.Trust.ProductionConfig.install!()

    # Validate critical configuration before starting
    with :ok <- validate_configuration() do
      env = Application.get_env(:cybernetic, :environment, :prod)
      minimal_test? = Application.get_env(:cybernetic, :minimal_test_mode, false)

      # Initialize OpenTelemetry: resource attributes and
      # propagators always; trace export only when a
      # collector endpoint is configured
      # (OTEL_EXPORTER_OTLP_ENDPOINT, config/runtime.exs).
      # Without an endpoint the SDK records nothing and
      # stays quiet — boot never depends on a collector.
      if env != :test do
        Cybernetic.Telemetry.OTEL.setup()

        if Cybernetic.Telemetry.OTEL.export_configured?() do
          Logger.info("OpenTelemetry initialized for service: cybernetic (trace export enabled)")
        else
          Logger.info(
            "OpenTelemetry initialized for service: cybernetic " <>
              "(trace export off — OTEL_EXPORTER_OTLP_ENDPOINT not set)"
          )
        end
      end

      amqp_enabled? =
        Application.get_env(:cybernetic, :amqp, [])
        |> Keyword.get(:enabled, true)

      repo_children =
        if env == :test do
          []
        else
          [
            # Database - must start first
            Cybernetic.Repo,
            # Background job processor
            {Oban, Application.fetch_env!(:cybernetic, Oban)},
            # PromEx metrics
            Cybernetic.PromEx
          ]
        end

      cluster_children =
        if env == :test do
          []
        else
          [
            # Cluster discovery
            {Cluster.Supervisor,
             [
               Application.get_env(:libcluster, :topologies, []),
               [name: Cybernetic.ClusterSupervisor]
             ]}
          ]
        end

      # S4 AMQP Consumer - only when AMQP is enabled. It was previously
      # started unconditionally; with AMQP disabled its first
      # GenServer.call to the (absent) AMQP Connection process exits,
      # crash-looping until the root supervisor exhausts its restarts
      # and the whole application shuts down.
      s4_amqp_consumer_children =
        if amqp_enabled? do
          [{Cybernetic.VSM.System4.AMQPConsumer, []}]
        else
          []
        end

      # VSM AMQP Consumers for the remaining canonical queues
      # (coupling #6, stage 2) - the same AMQP-enabled gate as the
      # S4 consumer above, for the same reason: with AMQP disabled
      # a consumer's first channel request to the absent Connection
      # process would crash-loop it. Each instance of the shared
      # consumer module owns one queue and dispatches deliveries to
      # that system's message handler; System3 deliveries go to
      # ControlSupervisor.process_vsm_message/2.
      vsm_amqp_consumer_children =
        if amqp_enabled? do
          [
            {Cybernetic.VSM.AMQPConsumer,
             queue: "cyb.s1.ops", system: :system1, name: Cybernetic.VSM.AMQPConsumer.S1},
            {Cybernetic.VSM.AMQPConsumer,
             queue: "cyb.s2.coord", system: :system2, name: Cybernetic.VSM.AMQPConsumer.S2},
            {Cybernetic.VSM.AMQPConsumer,
             queue: "cyb.s3.control", system: :system3, name: Cybernetic.VSM.AMQPConsumer.S3},
            {Cybernetic.VSM.AMQPConsumer,
             queue: "cyb.s5.policy", system: :system5, name: Cybernetic.VSM.AMQPConsumer.S5}
          ]
        else
          []
        end

      # Craft Anything MCP bridge - only when explicitly enabled via
      # config :cybernetic, :craft_mcp, enabled: true. It spawns the
      # external `craft-anything-cli mcp` process and registers its
      # tools in the Hermes registry, so it stays off by default.
      craft_mcp_children =
        if Application.get_env(:cybernetic, :craft_mcp, []) |> Keyword.get(:enabled, false) do
          [Cybernetic.Core.MCP.CraftBridge]
        else
          []
        end

      # Magg MCP aggregator bridge - only when explicitly enabled
      # via config :cybernetic, :magg, enabled: true. It spawns the
      # external `magg serve` sidecar process and registers its
      # tools in the Hermes registry, so it stays off by default.
      magg_children =
        if Application.get_env(:cybernetic, :magg, []) |> Keyword.get(:enabled, false) do
          [Cybernetic.MCP.MAGGAdapter]
        else
          []
        end

      amqp_children =
        if amqp_enabled? do
          [
            # AMQP Transport
            Cybernetic.Transport.AMQP.Connection,
            {Cybernetic.Core.Transport.AMQP.Topology, []},
            # Lamport clock (Phase 1, IP-31): ticks at the publish
            # choke point, merges and detects regressions at the
            # consume choke points
            Cybernetic.Transport.AMQP.LamportClock,
            Cybernetic.Core.Transport.AMQP.Publisher,
            # Performance Optimizations
            {Cybernetic.Core.Transport.AMQP.PublisherPool, []}
          ]
        else
          []
        end

      children =
        if minimal_test? do
          # Minimal children for fast unit tests - only essential services
          minimal_test_children()
        else
          # Full children for production/integration tests
          (repo_children ++
             [
               # Phoenix PubSub (used by SSE and event broadcasting)
               {Phoenix.PubSub, name: Cybernetic.PubSub},
               # SSE Supervisor (owns connection tracking ETS table)
               Cybernetic.Edge.Gateway.SSESupervisor,
               # Cluster discovery
               cluster_children,
               # Phoenix Edge Gateway Endpoint
               Cybernetic.Edge.Gateway.Endpoint,
               # oh-my-opencode MCP server (mounted at /mcp).
               # `start: true` is load-bearing (track C audit):
               # without it the Anubis supervisor only stores
               # its session config when PHX_SERVER /
               # ANUBIS_MCP_SERVER is set in the environment —
               # nothing in the shipped image sets either, so
               # /mcp answered every request with a 500 while
               # the rest of the app booted healthy.
               {Cybernetic.Integrations.OhMyOpencode.MCPProvider,
                transport: {:streamable_http, start: true}},
               # Core Security
               Cybernetic.Core.Security.NonceBloom,
               # CRDT Graph
               Cybernetic.Core.CRDT.Graph,
               # CRDT Context Graph for semantic triples
               Cybernetic.Core.CRDT.ContextGraph,
               # AMQP Transport
               amqp_children,
               {Cybernetic.Core.CRDT.Cache, []},
               {Cybernetic.Telemetry.BatchedCollector, []},
               # MCP Registry
               Cybernetic.Core.MCP.Hermes.Registry,
               craft_mcp_children,
               magg_children,
               # Circuit Breaker Registry
               {Registry,
                keys: :unique, name: Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry},
               # Breaker Task Supervisor (Q-29): hosts the circuit
               # breakers' attempt tasks and the S4 Service's chain
               # tasks — one supervisor for the whole attempt path.
               {Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor},
               # Edge Gateway Circuit Breaker
               {Cybernetic.Core.Resilience.AdaptiveCircuitBreaker, name: :edge_gateway},
               # Goldrush Integration
               {Cybernetic.Core.Goldrush.Plugins.TelemetryAlgedonic, []},
               {Cybernetic.Goldrush.Engine, []},
               Cybernetic.Core.Goldrush.Pipeline,
               # CEP Workflow Hooks (Phase 3 §5): wired standalone,
               # full tree only. Hooks are born in shadow; see
               # WorkflowHooks' moduledoc.
               {Cybernetic.Intelligence.CEP.WorkflowHooks, []},
               # HookFeed (Phase 3 §5): the telemetry adapter
               # feeding Engine rule-match transitions to the hooks.
               {Cybernetic.Intelligence.CEP.HookFeed, []},
               # Zombie Detector (Phase 5 §2/§3): booted standalone
               # after the intelligence layer supervisor's
               # dissolution (Cluster 3, D1). Starter timeouts §3.1:
               # heartbeat 20 s, check 5 s, decoupled progress
               # horizon 20 s. Verdicts are shadow-only audit
               # entries; nothing acts on them (D2).
               {Cybernetic.Intelligence.Zombie.Detector, zombie_detector_opts()},
               # BeliefSet CRDT (Phase 5 §2): booted standalone
               # with the stable, config-derived node identity
               # (G3) — never Utils.generate_node_id/0, whose
               # per-boot random suffix would orphan its stamps,
               # clock keys, and (from branch 4) its snapshot.
               {Cybernetic.Intelligence.CRDT.BeliefSet,
                node_id: Cybernetic.Intelligence.NodeIdentity.id(), sync: true, persistence: true}
             ] ++
             [
               # Recursive VSM Supervisor (mop-up M6, Jay's ruling:
               # BOOT): the supervisor Phase 5 repaired is booted in
               # the full tree as a :permanent root child — a crash
               # here terminates live child VSMs; that blast radius
               # was stated in the design and accepted with the
               # ruling. The on-demand start alternative is NOT
               # built.
               # Q-46 (2026-12-03): the booted subtree is the
               # embeds-3-4-5 reshape — each child VSM is a
               # System 1 embedding its own 3 and 5 (no S1/S2
               # replica; embedded 4 absent, spec-unmet,
               # recorded in Recursive.Supervisor's ledger).
               {Cybernetic.VSM.Recursive.Supervisor, []},
               # Pedram-route step 4: the algedonic
               # intervention ladder — the parent's only
               # coercive instrument over the node fleet.
               # Fleet passes drive its evaluations; it
               # witnesses cohesion signals and, on
               # persistence, attenuates, suspends, or
               # retires a unit. (The settlement actor it
               # replaces was removed at this step: routine
               # settlement is over.)
               {Cybernetic.VSM.Node.Intervention, []},
               # The standing fleet: ensures the configured
               # SDLC nodes are spawned and cycles them on a
               # cadence, driving the intervention ladder's
               # evaluation each pass. Ships with an empty
               # node list (see config/runtime.exs,
               # SDLC_FLEET_REPOS) and idles until nodes are
               # configured.
               {Cybernetic.VSM.Node.Fleet, []},
               # Central Aggregator (must be before S4 Bridge)
               {Cybernetic.Core.Aggregator.CentralAggregator, []},
               # S5 SOP Engine (must be before S4 Bridge so it can receive messages)
               {Cybernetic.VSM.System5.SOPEngine, []},
               # S5 Policy Intelligence Engine
               {Cybernetic.VSM.System5.PolicyIntelligence, []},
               # S5 Review Cycle (Phase 3 §2): the §3.8 loop — reads
               # the audit record on an hourly cadence, records
               # findings, drafts SOPs; never promotes or executes.
               # Full tree only, beside PolicyIntelligence.
               {Cybernetic.VSM.System5.ReviewCycle, []},
               # S5 Algedonic Witness (mop-up M7): holds the bounded
               # seen-signal-id set behind the S5 handler's algedonic
               # recognition; first arrivals are witnessed into the
               # audit log, repeats as duplicates — never counted.
               {Cybernetic.VSM.System5.AlgedonicWitness, []},
               # S4 Intelligence Layer
               Cybernetic.VSM.System4.LLMBridge,
               # S4 Provider Circuit Breakers (Q-29): parented
               # statically here, immediately before the Service, so
               # a Service death no longer takes breaker state with
               # it (the Service used to start_link them in init/1).
               {Cybernetic.VSM.System4.BreakerSupervisor, []},
               # S4 Multi-Provider Intelligence Service
               {Cybernetic.VSM.System4.Service, []},
               # S4 AMQP Consumer for processing intelligence requests
               # (spliced only when AMQP is enabled - see above)
               s4_amqp_consumer_children,
               # VSM AMQP Consumers for the s1/s2/s3/s5 canonical
               # queues (spliced only when AMQP is enabled - see above)
               vsm_amqp_consumer_children,
               # S4 Memory for conversation context
               {Cybernetic.VSM.System4.Memory, []},
               # S3 Rate Limiter for budget management
               {Cybernetic.VSM.System3.RateLimiter, []},
               # JWKS Cache for JWT/OIDC verification (must start before AuthManager)
               {Cybernetic.Security.JWKSCache, []},
               # LockoutStore owns the :auth_lockouts ETS table and
               # must start before AuthManager (design v2 B5/G1)
               {Cybernetic.Security.LockoutStore, []},
               # Security AuthManager for MCP tools
               {Cybernetic.Security.AuthManager, []},
               # Edge WASM Validator is stateless - use Cybernetic.Edge.WASM.Validator.load/2 where needed
               # Policy artifact store (Phase 3 §6.2): the Pipeline
               # is booted before VSM.Supervisor so the store exists
               # before either feed endpoint (S5's PolicyFeed, S3's
               # ControlSupervisor) boots.
               {Cybernetic.Intelligence.Policy.Pipeline, []},
               # S5 Policy Feed (Phase 3 §6.4.1 ¶2): casts active
               # :operational artifacts to S3's update_policy/2.
               {Cybernetic.VSM.System5.PolicyFeed, []},
               # VSM Supervisor (includes S1-S5)
               Cybernetic.VSM.Supervisor,
               # Phase 4 §5.4: the hand-rolled HNSW index is
               # demoted — no longer booted in the application
               # tree. pgvector is the primary vector store;
               # Cybernetic.Intelligence.HNSW.Index is retained
               # in the tree (test-local uses remain) and its
               # deletion requires a separate kill ruling.
               # Content subsystem (semantic containers, CBCP buckets,
               # ingest pipeline) - implemented but never started before
               # the 2026-11-23 audit (Issue #86, P0)
               Cybernetic.Content.Supervisor,
               # Capabilities subsystem (registry, planner collaboration,
               # execution handoff, MCP router, LLM CDN) - likewise
               # implemented but never started
               Cybernetic.Capabilities.Supervisor,
               # S3 ControlSupervisor (audit/health/compliance monitoring).
               # Distinct from VSM.System3.Control inside VSM.Supervisor;
               # Cybernetic.Core.Resilience.AdaptiveCircuitBreaker already
               # looks this process up by name
               Cybernetic.VSM.System3.ControlSupervisor
             ])
          |> List.flatten()
          |> Kernel.++(health_children())
          |> Kernel.++(telemetry_children())
          |> Kernel.++(audit_children())
          |> Kernel.++(continuity_restore_children())
          |> Kernel.++(Cybernetic.Trust.Ledger.Supervision.children())
        end

      opts = [
        strategy: :one_for_one,
        name: Cybernetic.Supervisor,
        max_restarts: 10,
        max_seconds: 60
      ]

      {:ok, sup} = Supervisor.start_link(children, opts)

      # Block on MCP tools so S1-S5 workers can assume availability
      Task.start(fn ->
        case Cybernetic.Core.MCP.Hermes.Registry.await_ready(2_000) do
          :ok ->
            Logger.info("MCP Registry ready with builtin tools")

          {:error, :timeout} ->
            Logger.error("MCP registry not ready in time")
        end
      end)

      {:ok, sup}
    else
      {:error, reason} ->
        Logger.error("Configuration validation failed: #{reason}")
        {:error, reason}
    end
  end

  # Configuration validation
  defp validate_configuration do
    env = Application.get_env(:cybernetic, :environment, :prod)

    case env do
      env when env in [:test, :dev] ->
        # In dev/test, just warn about missing production variables
        if System.get_env("JWT_SECRET") == "dev-secret-change-in-production" do
          Logger.info("Using default JWT_SECRET for #{env} environment")
        end

        :ok

      :prod ->
        # In production, require proper configuration
        required_env_vars = [
          "JWT_SECRET",
          "PASSWORD_SALT",
          "SECRET_KEY_BASE",
          "CYBERNETIC_HMAC_SECRET"
        ]

        missing =
          Enum.filter(required_env_vars, fn var ->
            case {var, System.get_env(var)} do
              {_var, nil} ->
                true

              {_var, ""} ->
                true

              # Default not allowed in prod
              {"JWT_SECRET", "dev-secret-change-in-production"} ->
                true

              {"PASSWORD_SALT", "cybernetic_default_salt_change_in_prod"} ->
                true

              {_var, _} ->
                false
            end
          end)

        if missing != [] do
          {:error,
           "Missing/invalid required environment variables in production: #{Enum.join(missing, ", ")}"}
        else
          # Validate JWT secret strength in production
          jwt_secret = System.get_env("JWT_SECRET")

          if String.length(jwt_secret) < 32 do
            {:error, "JWT_SECRET must be at least 32 characters in production"}
          else
            # Validate Phoenix secret_key_base strength in production
            secret_key_base = System.get_env("SECRET_KEY_BASE")

            if byte_size(secret_key_base) < 64 do
              {:error, "SECRET_KEY_BASE must be at least 64 characters in production"}
            else
              password_salt = System.get_env("PASSWORD_SALT")

              if byte_size(password_salt) < 16 do
                {:error, "PASSWORD_SALT must be at least 16 characters in production"}
              else
                :ok
              end
            end
          end
        end

      other ->
        {:error, "unknown environment #{inspect(other)} — expected :dev, :test, or :prod"}
    end
  end

  # Add health monitoring children conditionally
  defp health_children do
    if Application.get_env(:cybernetic, :enable_health_monitoring, true) do
      [
        Cybernetic.Health.Supervisor,
        # Alert webhook delivery (Q-16/B8, G7): the supervised task
        # pool the webhook alert handler dispatches into, so a slow
        # or hanging endpoint can never stall CircuitBreakerAlerts.
        {Task.Supervisor, name: Cybernetic.Core.Resilience.AlertDeliverySupervisor},
        Cybernetic.Core.Resilience.CircuitBreakerAlerts
      ]
    else
      []
    end
  end

  # Zombie Detector starter-set options (Phase 5 §3.1): the
  # bounds Issue #16 prices — heartbeat timeout 20 s and check
  # interval 5 s put the no-heartbeat verdict at ≈25 s; the
  # progress horizon is its own config (progress_timeout_ms,
  # 20 s), decoupled from the heartbeat timeout. Overridable via
  # `config :cybernetic, :zombie_detector, ...`.
  defp zombie_detector_opts do
    defaults = [
      default_timeout_ms: 20_000,
      check_interval_ms: 5_000,
      progress_timeout_ms: 20_000,
      # Phase 5 §3.3 node level: heartbeat over the
      # cluster:heartbeat topic (idle while membership is
      # empty, which is the production state as configured).
      node_heartbeat: true,
      node_timeout_ms: 20_000,
      node_heartbeat_interval_ms: 5_000
    ]

    Keyword.merge(defaults, Application.get_env(:cybernetic, :zombie_detector, []))
  end

  # Pedram-route step 5: the belief-state restore worker.
  # Present only when `:continuity_restore` is set (by
  # config/runtime.exs, exactly when a fleet is configured).
  # It runs LAST in the tree, after the audit log: the
  # restore's own outcome record must land, and the audit
  # log boots at the end of the assembly — a restore worker
  # placed beside the belief store records into a log that
  # is not running yet and its :belief_state_restored is
  # silently dropped (proven by the first merged live runs:
  # the beliefs themselves restored — the next run's cycles
  # continued the restored numbering — but no record did).
  # Nothing is lost by the late placement: nodes spawn only
  # after boot, through the fleet, and every node's restore
  # reads find the recovered store by then.
  defp continuity_restore_children do
    if Application.get_env(:cybernetic, :continuity_restore, false) do
      [{Cybernetic.VSM.Node.Continuity, []}]
    else
      []
    end
  end

  # The audit log (Phase 1, IP-27): the system's record-keeper. It
  # sits outside the VSM supervision subtree - no VSM system
  # supervises, restarts, or configures it - and starts only in the
  # full tree (never in minimal test mode).
  defp audit_children do
    [Cybernetic.Audit.Log]
  end

  # Add telemetry children conditionally
  defp telemetry_children do
    if Application.get_env(:cybernetic, :enable_telemetry, true) do
      [Cybernetic.Telemetry.Supervisor]
    else
      []
    end
  end

  # Minimal children for fast unit tests
  # Only starts services actually needed by most unit tests
  defp minimal_test_children do
    Logger.info("Starting in minimal test mode - only essential services")

    [
      # Phoenix PubSub (for event tests)
      {Phoenix.PubSub, name: Cybernetic.PubSub},
      # Core Security (for nonce/replay tests)
      Cybernetic.Core.Security.NonceBloom,
      # JWKS Cache (for JWT tests)
      {Cybernetic.Security.JWKSCache, []},
      # LockoutStore (owns the lockout ETS table; before AuthManager)
      {Cybernetic.Security.LockoutStore, []},
      # AuthManager (for auth tests)
      {Cybernetic.Security.AuthManager, []},
      # MCP Registry (for capability tests)
      Cybernetic.Core.MCP.Hermes.Registry,
      # Integrations Registry (for streaming/integration tests)
      {Registry, keys: :unique, name: Cybernetic.Integrations.Registry},
      # Rate Limiter (for rate limit tests)
      {Cybernetic.VSM.System3.RateLimiter, []}
    ]
  end
end
