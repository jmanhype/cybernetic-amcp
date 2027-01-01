import Config

# Database Configuration
# Supports DATABASE_URL or individual components
database_url = System.get_env("DATABASE_URL")

if database_url do
  config :cybernetic, Cybernetic.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    queue_target: String.to_integer(System.get_env("ECTO_QUEUE_TARGET") || "50"),
    queue_interval: String.to_integer(System.get_env("ECTO_QUEUE_INTERVAL") || "1000"),
    timeout: String.to_integer(System.get_env("ECTO_TIMEOUT") || "30000"),
    ssl: System.get_env("DATABASE_SSL") == "true"
else
  config :cybernetic, Cybernetic.Repo,
    username: System.get_env("PGUSER") || "cybernetic",
    password: System.get_env("PGPASSWORD") || "cybernetic",
    hostname: System.get_env("PGHOST") || "localhost",
    database: System.get_env("PGDATABASE") || "cybernetic_#{config_env()}",
    port: String.to_integer(System.get_env("PGPORT") || "5432"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    timeout: String.to_integer(System.get_env("ECTO_TIMEOUT") || "30000")
end

# DatabaseTool Configuration
# Security settings for MCP database queries
config :cybernetic, :database_tool,
  max_result_rows: String.to_integer(System.get_env("DB_TOOL_MAX_ROWS") || "1000"),
  query_timeout_ms: String.to_integer(System.get_env("DB_TOOL_QUERY_TIMEOUT_MS") || "15000"),
  read_only_enforced: System.get_env("DB_TOOL_READ_ONLY") != "false"

# Circuit Breaker Alert Webhook (Q-16/B8)
# The webhook alert handler registers only when a URL is configured.
if alert_webhook_url = System.get_env("ALERT_WEBHOOK_URL") do
  config :cybernetic, :circuit_breaker_alerts, webhook_url: alert_webhook_url
end

case System.get_env("ALERT_WEBHOOK_MIN_SEVERITY") do
  "info" ->
    config :cybernetic, :circuit_breaker_alerts, webhook_min_severity: :info

  "warning" ->
    config :cybernetic, :circuit_breaker_alerts, webhook_min_severity: :warning

  "critical" ->
    config :cybernetic, :circuit_breaker_alerts, webhook_min_severity: :critical

  _unset_or_invalid ->
    :ok
end

# Oban production configuration
if config_env() == :prod do
  config :cybernetic, Oban,
    plugins: [
      # 7 days
      {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
      {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
      {Oban.Plugins.Cron,
       crontab: [
         {"0 * * * *", Cybernetic.Workers.HealthCheck, queue: :default},
         {"*/5 * * * *", Cybernetic.Workers.MetricsCollector, queue: :default}
       ]}
    ],
    queues: [
      default: 20,
      critical: 50,
      analysis: 10,
      notifications: 10,
      storage: 5,
      ingest: 3,
      telegram: 10
    ]
end

# Transport Configuration for VSM message passing
# runtime.exs loads AFTER {env}.exs, so pinning AMQP here
# unconditionally silently overrode test.exs's InMemory transport -
# the test suite's VSM forwarding routed to a dead AMQP transport
# and failed soft. Pin AMQP only outside test; test keeps the
# InMemory transport test.exs configures.
if config_env() != :test do
  config :cybernetic, :transport, Cybernetic.Transport.AMQP
end

# AMQP Configuration for production transport
# No hardcoded fallback URL: one would embed broker credentials in
# source, and any deployment missing AMQP_URL would silently connect
# with them. Following this file's convention for credential-bearing
# settings (CYBERNETIC_HMAC_SECRET and SECRET_KEY_BASE below),
# production refuses to boot without AMQP_URL. In dev/test an unset
# AMQP_URL leaves the URL nil, and the AMQP layer reports itself not
# configured instead of connecting with default credentials.
amqp_url =
  case {config_env(), System.get_env("AMQP_URL")} do
    {:prod, nil} ->
      raise "AMQP_URL is required in production"

    {:prod, ""} ->
      raise "AMQP_URL cannot be empty in production"

    {_, url} ->
      url
  end

config :cybernetic, :amqp,
  url: amqp_url,
  exchange: System.get_env("AMQP_EXCHANGE") || "cyb.commands",
  exchange_type: :topic,
  # Queue declarations are NOT configured here: the AMQP topology
  # has a single declaration site (Cybernetic.Core.Transport.AMQP.Topology)
  # which owns the canonical queues/bindings for the sN.* scheme.
  exchanges: %{
    events: "cyb.events",
    telemetry: "cyb.telemetry",
    commands: "cyb.commands"
  }

# Craft Anything MCP bridge command. config.exs carries
# the dev host's install path; a run environment (the
# fleet container) points CRAFT_ANYTHING_CLI at its own
# binary instead. Only the :command key is overridden
# here — enabled/args/toolsets stay as config.exs set
# them. Without the env var the dev default stands.
config :cybernetic, :craft_mcp,
  command: System.get_env("CRAFT_ANYTHING_CLI") || "/home/hatch/.local/bin/craft-anything-cli"

# Magg sidecar location (Track B). The defaults in
# config.exs point at this repo's dev machine (the sidecar
# venv under ~/workspace); a host that carries the sidecar
# elsewhere — the fleet image bakes it at /opt/magg (see
# docker/Dockerfile) — overrides the two paths here, with
# no code or config-file edit. Only the named keys are
# overridden; :enabled and :args keep their config.exs
# values.
if magg_command = System.get_env("MAGG_COMMAND") do
  config :cybernetic, :magg, command: magg_command
end

if magg_cd = System.get_env("MAGG_CD") do
  config :cybernetic, :magg, cd: magg_cd
end

# VSM System Configuration
config :cybernetic, :vsm,
  enable_system1: true,
  enable_system2: true,
  enable_system3: true,
  enable_system4: true,
  enable_system5: true,
  telemetry_interval: 5_000

# Goldrush Configuration (Phase 2, IP-07). The block's first
# reader is Cybernetic.Goldrush.Engine. The dead keys it used to
# carry (event_buffer_size / flush_interval / enable_telemetry)
# named a buffered design that was never built; they are removed,
# not carried. Rule modes here are the BOOT state - runtime
# promotions override until restart and are audit-recorded
# either way.
config :cybernetic, :goldrush,
  rules: [
    %{name: "burst_traffic", evaluator: :burst_traffic, mode: :shadow},
    %{name: "denial_spike", evaluator: :denial_spike, mode: :shadow},
    %{name: "cost_anomaly", evaluator: :cost_anomaly, mode: :shadow},
    %{name: "high_latency", evaluator: :high_latency, mode: :shadow},
    %{name: "tool_failure_burst", evaluator: :tool_failure_burst, mode: :shadow}
  ],
  signal_cooldown_ms: 300_000,
  summary_flush_ms: 3_600_000

# Security configuration
# P0 Security: HMAC secret must be consistent across nodes/restarts
hmac_secret =
  case {config_env(), System.get_env("CYBERNETIC_HMAC_SECRET")} do
    {:prod, nil} ->
      raise "CYBERNETIC_HMAC_SECRET is required in production"

    {:prod, ""} ->
      raise "CYBERNETIC_HMAC_SECRET cannot be empty in production"

    {_, secret} when is_binary(secret) ->
      secret

    {env, _} when env in [:dev, :test] ->
      # Only use random fallback in dev/test - NOT for production
      :crypto.strong_rand_bytes(32) |> Base.encode64()
  end

config :cybernetic, :security,
  hmac_secret: hmac_secret,
  # 5 minutes
  nonce_ttl: 300_000,
  bloom_size: 100_000,
  bloom_error_rate: 0.001

# OIDC/JWT verification (optional)
oidc_jwk_cache_ttl_ms =
  case System.get_env("OIDC_JWK_CACHE_TTL_MS") do
    nil ->
      :timer.minutes(5)

    value ->
      case Integer.parse(value) do
        {i, ""} when i > 0 -> i
        _ -> :timer.minutes(5)
      end
  end

oidc_clock_skew_sec =
  case System.get_env("OIDC_CLOCK_SKEW_SEC") do
    nil ->
      60

    value ->
      case Integer.parse(value) do
        {i, ""} when i >= 0 -> i
        _ -> 60
      end
  end

oidc_allowed_algs =
  case System.get_env("OIDC_ALLOWED_ALGS") do
    nil ->
      ["RS256", "HS256"]

    value ->
      value
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> then(fn
        [] -> ["RS256", "HS256"]
        list -> list
      end)
  end

config :cybernetic, :oidc,
  issuer: System.get_env("OIDC_ISSUER"),
  jwks_url: System.get_env("OIDC_JWKS_URL"),
  audience: System.get_env("OIDC_AUDIENCE"),
  allowed_algs: oidc_allowed_algs,
  jwk_cache_ttl_ms: oidc_jwk_cache_ttl_ms,
  clock_skew_sec: oidc_clock_skew_sec

# Telegram configuration (optional)
config :cybernetic, :telegram,
  bot_token: {:system, "TELEGRAM_BOT_TOKEN"},
  webhook_secret: {:system, "TELEGRAM_WEBHOOK_SECRET"}

# P0 Security: Phoenix secret_key_base from environment
secret_key_base =
  case {config_env(), System.get_env("SECRET_KEY_BASE")} do
    {:prod, nil} ->
      raise "SECRET_KEY_BASE is required in production (min 64 chars)"

    {:prod, secret} when byte_size(secret) < 64 ->
      raise "SECRET_KEY_BASE must be at least 64 characters in production"

    {_, secret} when is_binary(secret) and byte_size(secret) >= 64 ->
      secret

    {env, _} when env in [:dev, :test] ->
      # Dev/test fallback - never use in production
      "dev-only-secret-key-base-that-is-at-least-64-characters-long-for-testing"
  end

config :cybernetic, Cybernetic.Edge.Gateway.Endpoint, secret_key_base: secret_key_base

# In production releases, start the Phoenix server by default.
# Phoenix's default skeleton uses `PHX_SERVER=true`; here we opt-in for prod.
if config_env() == :prod do
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :cybernetic, Cybernetic.Edge.Gateway.Endpoint,
    server: true,
    http: [ip: {0, 0, 0, 0}, port: port]
end

# NonceBloom specific config
config :cybernetic, Cybernetic.Core.Security.NonceBloom,
  replay_window_sec: 90,
  bloom_bits_per_entry: 10,
  bloom_error_rate: 0.001,
  persist_path: System.get_env("CYB_BLOOM_FILE") || "/tmp/cyb.bloom"

# S4 Intelligence Multi-Provider Configuration
config :cybernetic, :s4,
  default_chain: [
    openai: [model: "glm-4.7"],
    anthropic: [model: "claude-3-5-sonnet-20241022"],
    together: [model: "meta-llama/Meta-Llama-3.1-70B-Instruct-Turbo"],
    ollama: [model: "llama3.2:3b"]
  ],
  timeout_ms: 30_000,
  health_check_interval: 60_000,
  circuit_breaker_threshold: 5

# LLM Stack Selection (req_llm_pipeline or legacy_httpoison)
llm_stack =
  case System.get_env("LLM_STACK", "legacy_httpoison") do
    "req_llm_pipeline" -> :req_llm_pipeline
    "legacy_httpoison" -> :legacy_httpoison
    other -> raise "Invalid LLM_STACK value: #{inspect(other)}"
  end

config :cybernetic, :llm_stack, stack: llm_stack

config :cybernetic, :llm_stack, stack: llm_stack

# Configure req_anthropic for req_llm pipeline
config :req_anthropic,
  api_key: System.get_env("ANTHROPIC_API_KEY"),
  base_url: System.get_env("ANTHROPIC_BASE_URL")

# Provider-specific configurations
env_or_default = fn name, default ->
  case System.get_env(name) do
    nil -> default
    "" -> default
    value -> value
  end
end

config :cybernetic, Cybernetic.VSM.System4.Providers.Anthropic,
  api_key: {:system, "ANTHROPIC_API_KEY"},
  base_url: env_or_default.("ANTHROPIC_BASE_URL", "https://api.anthropic.com"),
  model: env_or_default.("ANTHROPIC_MODEL", "claude-3-5-sonnet-20241022"),
  max_tokens: 8192,
  temperature: 0.1

config :cybernetic, Cybernetic.VSM.System4.Providers.OpenAI,
  api_key: {:system, "OPENAI_API_KEY"},
  base_url: env_or_default.("OPENAI_BASE_URL", "https://api.openai.com"),
  chat_path: env_or_default.("OPENAI_CHAT_COMPLETIONS_PATH", "/v1/chat/completions"),
  embeddings_path: env_or_default.("OPENAI_EMBEDDINGS_PATH", "/v1/embeddings"),
  model: env_or_default.("OPENAI_MODEL", "gpt-4o"),
  max_tokens: 4096,
  temperature: 0.1

config :cybernetic, Cybernetic.VSM.System4.Providers.Ollama,
  endpoint: System.get_env("OLLAMA_ENDPOINT") || "http://localhost:11434",
  model: "llama3.2:3b",
  max_tokens: 2048,
  temperature: 0.1

# Embeddings provider selection (the single embedding source for
# capabilities discovery, content semantic search, and S4 memory).
# config.exs defaults to :ollama, which only exists on dev machines;
# environments without Ollama (the fleet container) select a real
# provider here, from the environment only — credentials are never
# hardcoded. EMBEDDINGS_PROVIDER is :ollama, :openai, or
# :openai_http; an unknown value raises at boot rather than silently
# degrading the layer. For :openai_http, EMBEDDINGS_BASE_URL /
# EMBEDDINGS_PATH / EMBEDDINGS_API_KEY configure
# Cybernetic.Intelligence.Embeddings.OpenAICompatible (any
# OpenAI-shaped embeddings endpoint, independent of the chat
# endpoint — e.g. Google's Gemini OpenAI-compatibility endpoint with
# EMBEDDINGS_MODEL=gemini-embedding-001 and EMBEDDINGS_DIMENSIONS=768).
embeddings_config =
  Enum.reduce(
    [
      provider:
        case env_or_default.("EMBEDDINGS_PROVIDER", "") do
          "" ->
            nil

          "ollama" ->
            :ollama

          "openai" ->
            :openai

          "openai_http" ->
            :openai_http

          other ->
            raise "EMBEDDINGS_PROVIDER must be ollama, openai, or openai_http, got: #{other}"
        end,
      model:
        case env_or_default.("EMBEDDINGS_MODEL", "") do
          "" -> nil
          model -> model
        end,
      dimensions:
        case env_or_default.("EMBEDDINGS_DIMENSIONS", "") do
          "" ->
            nil

          raw ->
            case Integer.parse(raw) do
              {dims, ""} when dims > 0 -> dims
              _ -> raise "EMBEDDINGS_DIMENSIONS must be a positive integer, got: #{raw}"
            end
        end
    ],
    [],
    fn
      {_key, nil}, acc -> acc
      {key, value}, acc -> Keyword.put(acc, key, value)
    end
  )

if embeddings_config != [] do
  config :cybernetic, :embeddings, embeddings_config
end

config :cybernetic, Cybernetic.Intelligence.Embeddings.OpenAICompatible,
  base_url: env_or_default.("EMBEDDINGS_BASE_URL", "https://api.openai.com/v1"),
  path: env_or_default.("EMBEDDINGS_PATH", "/embeddings"),
  api_key: {:system, "EMBEDDINGS_API_KEY"}

config :cybernetic, Cybernetic.VSM.System4.Providers.Together,
  api_key: {:system, "TOGETHER_API_KEY"},
  model: "meta-llama/Meta-Llama-3.1-70B-Instruct-Turbo",
  max_tokens: 4096,
  temperature: 0.1

# OpenTelemetry Configuration
#
# Export is endpoint-driven: a deployment that sets
# OTEL_EXPORTER_OTLP_ENDPOINT exports traces to that
# collector (OTEL_EXPORTER_OTLP_PROTOCOL selects
# "grpc" — the default — "http_protobuf", or
# "http_json"). A deployment that does not set it
# gets traces_exporter: :none — the SDK stays quiet
# instead of retrying a default localhost endpoint
# that may not exist. Deployments that want export
# (docker-compose, k8s) already set the variable.
otel_endpoint = System.get_env("OTEL_EXPORTER_OTLP_ENDPOINT")

otel_protocol =
  case System.get_env("OTEL_EXPORTER_OTLP_PROTOCOL") do
    "http_protobuf" -> :http_protobuf
    "http_json" -> :http_json
    _other -> :grpc
  end

if config_env() == :test or otel_endpoint in [nil, ""] do
  # Keep test output clean and avoid external network dependencies;
  # the same :none reading covers any environment with no
  # collector endpoint configured.
  config :opentelemetry, traces_exporter: :none
else
  config :opentelemetry,
    span_processor: :batch,
    traces_exporter: :otlp,
    resource: [
      service: %{
        name: "cybernetic",
        version: "0.1.0"
      }
    ]

  config :opentelemetry_exporter,
    otlp_protocol: otel_protocol,
    otlp_endpoint: otel_endpoint,
    otlp_headers: System.get_env("OTEL_EXPORTER_OTLP_HEADERS") || "",
    otlp_compression: :gzip
end

# Prometheus metrics exporter
config :telemetry_metrics_prometheus_core,
  port: String.to_integer(System.get_env("METRICS_PORT") || "9568"),
  path: "/metrics",
  format: :text,
  registry: :default

# Application configuration
config :cybernetic,
  environment: config_env(),
  node_name: node()

# The standing SDLC node fleet: SDLC_FLEET_REPOS is a
# comma-separated list of owner/name repos; each becomes an
# SDLC node fed by the GitHub API (GITHUB_TOKEN). Unset —
# the fleet boots empty and idles. SDLC_FLEET_INTERVAL_MS
# overrides the pass cadence.
#
# SDLC_FLEET_TOOL_ACQUISITION_REPOS (a comma-separated
# subset of SDLC_FLEET_REPOS) names the repos whose nodes
# are granted the tool-acquisition allowance (Track B):
# the right to invoke Magg's management tools through the
# governance gate, plus the `:tool` worker kind that
# carries tool invocations. Adding or enabling an MCP
# server is a node acquiring capability, so no repo holds
# this grant by default — it is named here, per repo, or
# not at all.
#
# SDLC_FLEET_PRODUCING_REPOS (a comma-separated subset of
# SDLC_FLEET_REPOS) names the repos whose nodes are granted
# the producing worker kinds — reviewer, tester, coder —
# on top of triage. The grant is the node's founding
# ChildS5 envelope; every other node stays triage-only,
# and widening a live node remains the amendment path.
# Producing nodes work a local tree, prepared by the host:
# SDLC_FLEET_CHECKOUT_DIR names a directory holding one
# checkout per producing repo (named by the repo's last
# segment), and SDLC_FLEET_EVIDENCE_DIR a directory where
# each producing node's gated patch + evidence records
# land (same per-repo layout).
split_repos = fn value ->
  (value || "")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
end

fleet_repos = split_repos.(System.get_env("SDLC_FLEET_REPOS"))
producing_repos = split_repos.(System.get_env("SDLC_FLEET_PRODUCING_REPOS"))
tool_repos = split_repos.(System.get_env("SDLC_FLEET_TOOL_ACQUISITION_REPOS"))
checkout_dir = System.get_env("SDLC_FLEET_CHECKOUT_DIR")
evidence_dir = System.get_env("SDLC_FLEET_EVIDENCE_DIR")

# S3 memory budgets for the SDLC nodes (Decision 28,
# Jay Guthrie, 2026-12-31): the ChildS3 admission valve
# closes on the first memory-quota violation, and the
# spawner's default bound (256 MB) sits below every
# SDLC child's measured idle footprint — baselines
# 337.26 MB (recastroom-studio), 338.9 MB
# (cybernetic-amcp), 304.5 MB (amcp-s1-proof-sandbox),
# worst observed sample 495.0 MB, all from children
# doing no admitted work (era-3 run 53091049173:
# 60 coder offers denied gate_closed, the gate never
# opened). 1024 MB is twice the worst observed
# sample; the margin above it is for a child doing
# real coder/tester work. The map merges over the
# spawner defaults per node (Config.s3_budgets), so
# workers and rate_limit keep their defaults, and
# no other node class is affected.
fleet_nodes =
  Enum.map(fleet_repos, fn repo ->
    spec = %{repo: repo, s3_budgets: %{memory_mb: 1024}}

    spec =
      if repo in producing_repos do
        name = repo |> String.split("/") |> List.last()
        spec = Map.put(spec, :worker_kinds, [:triage, :reviewer, :tester, :coder])

        spec =
          if checkout_dir,
            do: Map.put(spec, :repo_path, Path.join(checkout_dir, name)),
            else: spec

        spec =
          if evidence_dir,
            do: Map.put(spec, :evidence_dir, Path.join(evidence_dir, name)),
            else: spec

        spec
      else
        spec
      end

    spec =
      if repo in tool_repos do
        kinds = Map.get(spec, :worker_kinds, [:triage])

        spec
        |> Map.put(:worker_kinds, Enum.uniq(kinds ++ [:tool]))
        |> Map.put(:tool_acquisition, true)
      else
        spec
      end

    spec
  end)

fleet_config = [nodes: fleet_nodes]

fleet_config =
  case System.get_env("SDLC_FLEET_INTERVAL_MS") do
    nil -> fleet_config
    ms -> Keyword.put(fleet_config, :interval_ms, String.to_integer(ms))
  end

# Fleet proactivity (Phase 1): a run may be woken by one
# GitHub event — the workflow passes the event name in
# FLEET_TRIGGER_EVENT and the event payload (the
# github.event JSON) in FLEET_TRIGGER_JSON — or carry
# Jay's control instruction in FLEET_CONTROL
# ("stop:<ref>" / "lift:<ref>", §9.3). Either becomes a
# fleet boot op; neither widens any token scope.
fleet_trigger =
  case {System.get_env("FLEET_TRIGGER_EVENT"), System.get_env("FLEET_TRIGGER_JSON")} do
    {event, json} when is_binary(event) and is_binary(json) ->
      case Jason.decode(json) do
        {:ok, payload} -> %{event_name: event, payload: payload}
        {:error, _reason} -> nil
      end

    _other ->
      nil
  end

fleet_control =
  case System.get_env("FLEET_CONTROL") do
    "stop:" <> ref -> {:stop, ref}
    "lift:" <> ref -> {:lift, ref}
    _other -> nil
  end

fleet_config =
  if fleet_trigger,
    do: Keyword.put(fleet_config, :boot_trigger, fleet_trigger),
    else: fleet_config

fleet_config =
  if fleet_control,
    do: Keyword.put(fleet_config, :boot_control, fleet_control),
    else: fleet_config

config :cybernetic, Cybernetic.VSM.Node.Fleet, fleet_config

# SDLC_FLEET_ACCEPT_MODES names per-Category accept modes
# as "owner/repo#kind=mode" entries (§5.1). Unset, every
# Category is observe — Phase 1 admits nothing on any
# path. Kinds and modes are whitelisted; anything else is
# dropped, never atomized.
kind_atoms = %{
  "triage" => :triage,
  "reviewer" => :reviewer,
  "tester" => :tester,
  "coder" => :coder,
  "tool" => :tool
}

mode_atoms = %{"observe" => :observe, "auto" => :auto, "off" => :off}

accept_modes =
  (System.get_env("SDLC_FLEET_ACCEPT_MODES") || "")
  |> String.split(",", trim: true)
  |> Enum.flat_map(fn entry ->
    case String.split(String.trim(entry), ["#", "="]) do
      [repo, kind, mode] ->
        with {:ok, kind_atom} <- Map.fetch(kind_atoms, kind),
             {:ok, mode_atom} <- Map.fetch(mode_atoms, mode) do
          [{repo, kind_atom, mode_atom}]
        else
          :error -> []
        end

      _other ->
        []
    end
  end)

config :cybernetic, Cybernetic.Workloads.SDLC.Intake,
  accept_modes: accept_modes,
  producing_repos: producing_repos

# Pedram-route step 5 (continuity): when a fleet is
# configured, the belief store restores its cross-run
# snapshot at boot and every fleet pass rewrites it — a
# run boundary (Stage 1) or a daemon restart (Stage 2) is
# no longer a memory wipe. With no fleet configured there
# is nothing to carry and boot stays exactly as before.
if fleet_repos != [] do
  config :cybernetic, :continuity_restore, true
end

# Per-node AMQP bus (Track E): SDLC_NODE_BUS=amqp opts every
# fleet node into the bus — each node gets its own work
# queue and publishes its algedonic escalations over the
# bus (see Cybernetic.VSM.Node.Bus). Unset, fleet nodes
# keep the injected-feed-only behavior exactly as before.
if System.get_env("SDLC_NODE_BUS") == "amqp" do
  config :cybernetic, :node_bus, enabled: true
end

# Production admission/trust construction (default off).
# Runtime config in a release cannot rely on application
# modules being loaded, so this only stores raw named
# values; Cybernetic.Trust.ProductionConfig validates and
# constructs the clients at application boot, before any
# child is built. When both enable flags are unset or
# "false" nothing else is read at all -- no secret is
# required, no client exists, and observe is unchanged.
# Any other flag value is carried through so construction
# can refuse it by name instead of guessing. Accept modes
# are not touched here; enabling a Category stays the
# separate SDLC_FLEET_ACCEPT_MODES ruling above.
admission_flags = [
  System.get_env("VAOS_FLEET_ADMISSION_ENABLED"),
  System.get_env("VAOS_FLEET_TRUST_LOOP_ENABLED")
]

if Enum.any?(admission_flags, &(&1 not in [nil, "false"])) do
  config :cybernetic,
         :admission_production_env,
         Map.new(
           [
             "VAOS_FLEET_ADMISSION_ENABLED",
             "VAOS_FLEET_TRUST_LOOP_ENABLED",
             "VAOS_KERNEL_BASE_URL",
             "VAOS_API_SECRET",
             "VAOS_FLEET_LEDGER_STORE_PATH",
             "VAOS_FLEET_OWNER",
             "VAOS_FLEET_AGENT_ID",
             "VAOS_KERNEL_RECEIVE_TIMEOUT_MS",
             "VAOS_KERNEL_CONNECT_TIMEOUT_MS",
             "VAOS_FLEET_INITIALIZE_NODES"
           ],
           fn name -> {name, System.get_env(name)} end
         )
end

# operator-owned JSON file configuring the sandbox
# bridge the gates/tester run through — adapter,
# exact command->check allowlist, per-check limits,
# and the Podman adapter's host configuration (pinned
# image, check argv, seccomp profile, allowed base).
# Unset, nothing is configured and every gate command
# is refused fail-closed by the Noop adapter, exactly
# as before. A set-but-malformed file raises at boot:
# a sandbox the operator meant to configure must never
# silently degrade to a different one. No value is
# atomized from the file; adapter and mode resolve
# through whitelists, unknown keys refuse, and the
# adapter's own validation (digest pin, argv shape,
# seccomp, trust chain) still runs on every check.
case System.get_env("VAOS_FLEET_SANDBOX_CONFIG_FILE") do
  nil ->
    :ok

  "" ->
    raise "VAOS_FLEET_SANDBOX_CONFIG_FILE must not be empty"

  file ->
    unless Path.type(file) == :absolute do
      raise "VAOS_FLEET_SANDBOX_CONFIG_FILE must be an absolute path"
    end

    sandbox =
      case File.read(file) do
        {:ok, content} ->
          case Jason.decode(content) do
            {:ok, decoded} when is_map(decoded) -> decoded
            _other -> raise "VAOS_FLEET_SANDBOX_CONFIG_FILE must contain a JSON object"
          end

        {:error, _reason} ->
          raise "VAOS_FLEET_SANDBOX_CONFIG_FILE cannot be read"
      end

    sandbox_keys = ["adapter", "command_checks", "command_limits", "podman"]

    unless Enum.all?(Map.keys(sandbox), &(&1 in sandbox_keys)) do
      raise "VAOS_FLEET_SANDBOX_CONFIG_FILE has unknown keys"
    end

    case sandbox["adapter"] do
      nil -> :ok
      "podman" -> config :cybernetic, :sandbox_adapter, Cybernetic.Sandbox.Podman
      _other -> raise "sandbox adapter must be \"podman\" when configured"
    end

    case sandbox["command_checks"] do
      nil ->
        :ok

      checks when is_map(checks) ->
        unless Enum.all?(checks, fn {command, check} ->
                 is_binary(command) and command != "" and is_binary(check) and
                   Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, check)
               end) do
          raise "sandbox command_checks must map command strings to check names"
        end

        config :cybernetic, :sandbox_command_checks, checks

      _other ->
        raise "sandbox command_checks must be a JSON object"
    end

    case sandbox["command_limits"] do
      nil ->
        :ok

      limits when is_map(limits) ->
        limit_keys = %{
          "timeout_ms" => :timeout_ms,
          "max_memory_bytes" => :max_memory_bytes,
          "max_cpu_ms" => :max_cpu_ms,
          "max_output_bytes" => :max_output_bytes
        }

        unless Enum.all?(limits, fn {key, value} ->
                 Map.has_key?(limit_keys, key) and is_integer(value) and value > 0
               end) do
          raise "sandbox command_limits must map known limit names to positive integers"
        end

        config :cybernetic,
               :sandbox_command_limits,
               Map.new(limits, fn {key, value} -> {limit_keys[key], value} end)

      _other ->
        raise "sandbox command_limits must be a JSON object"
    end

    case sandbox["podman"] do
      nil ->
        :ok

      podman when is_map(podman) ->
        string_keys = %{
          "image" => :image,
          "seccomp_profile" => :seccomp_profile,
          "allowed_base" => :allowed_base,
          "staging_base" => :staging_base,
          "podman_path" => :podman_path,
          "python_path" => :python_path,
          "snapshot_helper_path" => :snapshot_helper_path
        }

        number_keys = %{
          "pids_limit" => :pids_limit,
          "tmpfs_bytes" => :tmpfs_bytes,
          "max_snapshot_bytes" => :max_snapshot_bytes,
          "max_snapshot_entries" => :max_snapshot_entries,
          "client_timeout_ms" => :client_timeout_ms,
          "snapshot_prepare_timeout_ms" => :snapshot_prepare_timeout_ms,
          "operator_uid" => :operator_uid,
          "operator_gid" => :operator_gid
        }

        podman_config =
          Enum.map(podman, fn
            {"mode", "owner_beta"} ->
              {:mode, :owner_beta}

            # Live-gate dispatch (2026-12-13): optional
            # podman.dispatch object naming the remote
            # rootless-Podman host the fence runs on.
            # Whitelisted keys only, no atomization; the
            # adapter's own dispatch validation (host shape,
            # remote paths, operator identity, trust chain)
            # still runs on every check. Absent = local
            # execution exactly as before.
            {"dispatch", dispatch} when is_map(dispatch) ->
              dispatch_string_keys = %{
                "host" => :host,
                "ssh_config" => :ssh_config,
                "known_hosts" => :known_hosts,
                "remote_base" => :remote_base,
                "ssh_path" => :ssh_path,
                "scp_path" => :scp_path,
                "remote_podman_path" => :remote_podman_path,
                "remote_python_path" => :remote_python_path,
                "tar_path" => :tar_path
              }

              dispatch_number_keys = %{
                "remote_operator_uid" => :remote_operator_uid,
                "remote_operator_gid" => :remote_operator_gid,
                "connect_timeout_ms" => :connect_timeout_ms,
                "snapshot_cache_max_entries" => :snapshot_cache_max_entries,
                "snapshot_cache_max_bytes" => :snapshot_cache_max_bytes,
                "snapshot_cache_ttl_seconds" => :snapshot_cache_ttl_seconds
              }

              dispatch_config =
                Map.new(dispatch, fn
                  {"snapshot_cache", value} ->
                    unless is_boolean(value) do
                      raise "sandbox podman dispatch snapshot_cache must be a boolean"
                    end

                    {:snapshot_cache, value}

                  {key, value} when is_map_key(dispatch_string_keys, key) ->
                    unless is_binary(value) and value != "" do
                      raise "sandbox podman dispatch #{key} must be a non-empty string"
                    end

                    {dispatch_string_keys[key], value}

                  {key, value} when is_map_key(dispatch_number_keys, key) ->
                    min =
                      if key in ["remote_operator_uid", "remote_operator_gid"],
                        do: 0,
                        else: 1

                    unless is_integer(value) and value >= min do
                      raise "sandbox podman dispatch #{key} must be an integer >= #{min}"
                    end

                    {dispatch_number_keys[key], value}

                  {key, _value} ->
                    raise "sandbox podman dispatch has unknown or invalid key: #{key}"
                end)

              {:dispatch, dispatch_config}

            {"checks", checks} when is_map(checks) ->
              unless Enum.all?(checks, fn {name, argv} ->
                       Regex.match?(~r/\A[a-z][a-z0-9_]{0,63}\z/, name) and is_list(argv) and
                         argv != [] and
                         Enum.all?(argv, &(is_binary(&1) and &1 != "")) and
                         String.starts_with?(hd(argv), "/")
                     end) do
                raise "sandbox podman checks must map check names to absolute argv lists"
              end

              {:checks, checks}

            {key, value} when is_map_key(string_keys, key) ->
              unless is_binary(value) and value != "" do
                raise "sandbox podman #{key} must be a non-empty string"
              end

              {string_keys[key], value}

            {key, value} when is_map_key(number_keys, key) ->
              # operator ids may be 0-shaped here (the adapter
              # refuses a root operator identity itself); every
              # other number is a limit/timeout the adapter
              # requires >= 1, so refuse 0 at boot instead of
              # per-check (port addition, Opus H1/M2).
              min = if key in ["operator_uid", "operator_gid"], do: 0, else: 1

              unless is_integer(value) and value >= min do
                raise "sandbox podman #{key} must be an integer >= #{min}"
              end

              {number_keys[key], value}

            {key, _value} ->
              raise "sandbox podman has unknown or invalid key: #{key}"
          end)

        config :cybernetic, :sandbox_podman, podman_config

      _other ->
        raise "sandbox podman must be a JSON object"
    end

    # Cross-section validation (port addition, 2026-12-13,
    # Opus review H1; backport to kit): shape-valid sections
    # that disagree with each other used to boot cleanly and
    # then fail every gate check at run time, burning each
    # item's coder attempts into the dead-letter set — the
    # same rollout failure as deploying with no adapter at
    # all. A sandbox the operator meant to configure must
    # refuse at boot, not per item. This checks only what
    # the JSON itself proves; host facts (image pulled,
    # seccomp/helper trust, dispatch reachability) still
    # fail closed per check in the adapter.
    sandbox_adapter = sandbox["adapter"]
    sandbox_podman = sandbox["podman"]
    sandbox_checks = sandbox["command_checks"]

    cond do
      sandbox_adapter == "podman" and not is_map(sandbox_podman) ->
        raise "sandbox adapter \"podman\" requires a podman object"

      sandbox_adapter != "podman" and
          (is_map(sandbox_podman) or is_map(sandbox_checks)) ->
        raise "sandbox podman/command_checks without adapter \"podman\" " <>
                "would silently stay on the fail-closed Noop adapter"

      sandbox_adapter == "podman" ->
        required = ["mode", "image", "seccomp_profile", "allowed_base", "checks"]
        missing = Enum.reject(required, &Map.has_key?(sandbox_podman, &1))

        unless missing == [] do
          raise "sandbox podman is missing required keys: #{Enum.join(missing, ", ")}"
        end

        unless is_map(sandbox_podman["checks"]) and
                 map_size(sandbox_podman["checks"]) > 0 do
          raise "sandbox podman checks must be a non-empty JSON object"
        end

        if is_map(sandbox_podman["dispatch"]) do
          dispatch_required = [
            "host",
            "ssh_config",
            "remote_base",
            "remote_operator_uid",
            "remote_operator_gid"
          ]

          dispatch_missing =
            Enum.reject(dispatch_required, &Map.has_key?(sandbox_podman["dispatch"], &1))

          unless dispatch_missing == [] do
            raise "sandbox podman dispatch is missing required keys: " <>
                    Enum.join(dispatch_missing, ", ")
          end
        end

        if is_map(sandbox_checks) do
          unknown =
            sandbox_checks
            |> Map.values()
            |> Enum.reject(&Map.has_key?(sandbox_podman["checks"], &1))

          unless unknown == [] do
            raise "sandbox command_checks names checks missing from " <>
                    "podman checks: #{Enum.join(Enum.uniq(unknown), ", ")}"
          end
        end

      true ->
        :ok
    end
end
