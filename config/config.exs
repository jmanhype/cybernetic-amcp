import Config

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :tenant_id, :trace_id]

# Ecto Repo configuration
# types: Phase 4 §5 — the pgvector extension types. Without this
# the Repo cannot encode/decode `vector` columns at all (the
# dormant semantic_containers table was never queried through
# the app Repo before this phase).
config :cybernetic, Cybernetic.Repo,
  migration_primary_key: [name: :id, type: :binary_id],
  migration_timestamps: [type: :utc_datetime_usec],
  types: Cybernetic.PostgrexTypes,
  priv: "priv/repo"

config :cybernetic,
  ecto_repos: [Cybernetic.Repo]

# Oban Background Job Queue
config :cybernetic, Oban,
  engine: Oban.Engines.Basic,
  repo: Cybernetic.Repo,
  plugins: [
    Oban.Plugins.Pruner,
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    {Oban.Plugins.Cron,
     crontab: [
       # Health check every hour
       {"0 * * * *", Cybernetic.Workers.HealthCheck, queue: :default}
     ]}
  ],
  queues: [
    default: 10,
    critical: 20,
    analysis: 5,
    notifications: 5,
    storage: 3,
    ingest: 3,
    telegram: 10
  ]

# PromEx metrics configuration
config :cybernetic, Cybernetic.PromEx,
  disabled: false,
  manual_metrics_start_delay: :no_delay,
  drop_metrics_groups: [],
  grafana: :disabled

# Cluster topology (closing-slate ruling, line 13, 2026-12-02):
# explicit Node.connect is the SUPPORTED topology. The Gossip
# default below is retained for reference only and is NOT
# supported: the Phase 5 WC proved libcluster Gossip does not
# form a cluster on the reference VM (NO_PEER), while explicit
# connect works (PHASE-5-DESIGN-WC-REVIEW.md, H4). Do not rely
# on this block to form a cluster.
config :libcluster,
  topologies: [
    cybernetic: [
      strategy: Cluster.Strategy.Gossip
    ]
  ]

# Transport configuration - Using AMQP as primary transport.
# Coupling #8: :transport is ALWAYS a bare module implementing
# Cybernetic.Transport.Behaviour - never a keyword list. The old
# keyword form (adapter/max_demand/nested amqp options) had no
# readers anywhere in lib/ and only "worked" because runtime.exs /
# test.exs overwrote it later in config load order. AMQP connection
# settings live under the top-level :amqp key (see runtime.exs);
# per-env transport overrides live in config/{env}.exs / runtime.exs.
config :cybernetic, :transport, Cybernetic.Transport.AMQP

# The standing SDLC node fleet (Cybernetic.VSM.Node.Fleet):
# an empty node list by default — the scheduler boots and
# idles. runtime.exs populates :nodes from the
# SDLC_FLEET_REPOS env var (comma-separated owner/name).
config :cybernetic, Cybernetic.VSM.Node.Fleet, nodes: [], interval_ms: 60_000

# Audit log (Phase 1, IP-27): Cybernetic.Audit.Log writes one
# append-only, hash-chained JSONL file per day into this directory.
# Verification (`mix cyb.audit_verify`) reads these files directly
# from disk, without the running system.
config :cybernetic, :audit_log_dir, "priv/audit"

# Circuit breaker alert sinks (Q-16/B8): the audit handler is on by
# default; the webhook handler registers only when a URL is set —
# see config/runtime.exs (ALERT_WEBHOOK_URL / ALERT_WEBHOOK_MIN_SEVERITY).
config :cybernetic, :circuit_breaker_alerts,
  audit_handler: true,
  webhook_min_severity: :warning

# S4 Service time budgets (Q-29 design §7). NOT the S3 token budget
# (the `budget:` option passed into analyze_episode/2 is a different
# DP — Gate 8).
#
# attempt_deadline_ms: the breaker-enforced deadline for one provider
# attempt, charged from attempt start. Sizing: the longest *bounded*
# provider path is Ollama's ≈242 s (2 × (60 s timeout + 60 s
# recv_timeout) + one backoff sleep); the Anthropic shape's bounded
# worst is 194 s. 250 s covers every bounded path with margin and is
# the only bound on the unbounded ones (uncapped Retry-After sleeps,
# dribbling peers). This is a policy constant, deliberately NOT
# derived from provider constants — if provider timeouts are raised,
# raise this by hand.
#
# request_timeout_ms: the public analyze_episode/1 / route_episode/1
# caller-patience bound (4 × attempt_deadline + 10 s at the
# defaults). It is NOT a processing bound: the Service runs chains
# asynchronously, so a caller whose patience expires exits and
# nothing else happens — the chain completes and its outcome is
# recorded regardless.
config :cybernetic, Cybernetic.VSM.System4.Service,
  attempt_deadline_ms: 250_000,
  request_timeout_ms: 1_010_000

# S4 Router per-leg deadline (Q-37 design J3). The Router runs each
# chain leg as a task under BreakerTaskSupervisor and cuts it at
# this deadline; the deadline wraps the ENTIRE leg — all provider
# retries and all sleeps inside it. Sizing: the slowest bounded
# legit leg is Ollama's 252 s (2 x (60 s timeout + 60 s
# recv_timeout) + backoff sleeps); the hosted legacy legs bound at
# 194 s. 260 s covers every bounded path and truncates nothing that
# succeeds today, while deleting the unbounded terms (uncapped
# Retry-After sleeps; ReqLLM pipeline legs with no repo-set
# timeout). Chain ceiling at this value: 4 x 260 s + <=10.5 s
# inter-leg backoff ~= 17.5 min. This is a policy constant,
# deliberately NOT derived from provider constants — if provider
# timeouts are raised, raise this by hand.
config :cybernetic, Cybernetic.VSM.System4.Router, leg_deadline_ms: 260_000

# CEP workflow hooks MFA whitelist (Phase 3 §5): {:mfa} hook
# actions may call only these modules. The inherited default
# (Kernel, GenServer, Task, Oban, ...) is deliberately NOT carried
# into production use; extend this list per deployment, by ruling.
config :cybernetic, :cep_mfa_whitelist, [Phoenix.PubSub, Logger]

# Phoenix Edge Gateway configuration
# P0 Security: secret_key_base moved to runtime.exs - DO NOT hardcode secrets
config :cybernetic, Cybernetic.Edge.Gateway.Endpoint,
  url: [host: "localhost"],
  render_errors: [view: Cybernetic.Edge.Gateway.ErrorView, accepts: ~w(json)],
  live_view: [signing_salt: "GI8HdsmX-Wn5IyWB"]

# Craft Anything MCP bridge: registers the external Craft Anything
# MCP server's tools in the Hermes registry. Enabled on Jay's
# instruction (2026-11-27, MCP cleanup branch). The command is an
# absolute path because the boot process's PATH may not include
# ~/.local/bin; on hosts without the binary the bridge degrades to
# a logged absence (CraftClient stops with :command_not_found and
# the bridge stays up registering nothing) — no boot crash.
# Run environments override the path via the CRAFT_ANYTHING_CLI
# env var (see config/runtime.exs).
# The --deep flag runs Craft in Deep mode (reads inside study
# targets); the native toolset's tools are only listed in Deep mode.
config :cybernetic, :craft_mcp,
  enabled: true,
  command: "/home/hatch/.local/bin/craft-anything-cli",
  args: ["--deep", "mcp"],
  toolsets: ["native", "browser"]

# Magg MCP aggregator bridge - only started when enabled: true.
# Magg (https://github.com/sitbon/magg) is an external Python
# sidecar ("The MCP Aggregator"); the bridge spawns `magg serve`
# over stdio and registers its tools - its magg_* management tools
# plus every aggregated backend tool - in the Hermes registry.
# Magg persists its server config in .magg/config.json under its
# working directory, so :cd pins the sidecar directory.
# The command/cd below are this dev machine's paths; hosts that
# carry the sidecar elsewhere override them with the
# MAGG_COMMAND / MAGG_CD env vars (see config/runtime.exs) —
# the fleet image bakes the sidecar at /opt/magg. Registration
# is discovery, not permission: a node's invocations are
# governed by Cybernetic.VSM.Node.ToolAccess.
config :cybernetic, :magg,
  enabled: true,
  command: "/home/hatch/workspace/magg-sidecar/venv/bin/magg",
  args: ["serve"],
  cd: "/home/hatch/workspace/magg-sidecar"

# oh-my-opencode executor (track C): a :coder mandate
# naming `executor: :opencode` runs the external
# `opencode run` harness through
# Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor.
# :command is the binary; :mcp_url, when set, is
# registered in the run's opencode.json as the Cybernetic
# MCP server (the MCPProvider mounted at /mcp), so the
# agent works with this system's own tools while it
# codes. Hosts without the binary fail opencode-mandated
# tasks honestly as :opencode_unavailable — there is no
# silent fallback to the GLM executor.
config :cybernetic, :opencode,
  command: "opencode",
  mcp_url: nil

# Embeddings: the single embedding source for capabilities discovery,
# content semantic search, and S4 memory (Axiomatic Design couplings
# #4/#5). Default provider is Ollama (local, no API key) with its
# nomic-embed-text model (768 dimensions). To use OpenAI instead:
#   config :cybernetic, :embeddings, provider: :openai, dimensions: 1536
# `dimensions` must match the provider model's output; it sizes the
# HNSW index started by the application.
#
# Environments without Ollama (e.g. the fleet container) select a
# provider at runtime instead: config/runtime.exs reads
# EMBEDDINGS_PROVIDER (:ollama | :openai | :openai_http),
# EMBEDDINGS_MODEL, and EMBEDDINGS_DIMENSIONS. The :openai_http
# provider (Cybernetic.Intelligence.Embeddings.OpenAICompatible)
# talks to any OpenAI-shaped embeddings endpoint with its own
# EMBEDDINGS_BASE_URL / EMBEDDINGS_PATH / EMBEDDINGS_API_KEY, so the
# embeddings endpoint can differ from the chat endpoint — the z.ai
# chat account serves no embedding models, while Google's Gemini
# OpenAI-compatibility endpoint serves gemini-embedding-001 at
# 768 dimensions (both verified 2026-12-05).
config :cybernetic, :embeddings, provider: :ollama, dimensions: 768

# Trust loop (Cybernetic.Trust.Loop): the vaos-kernel +
# vaos-ledger layer. OFF by default and wired into no
# admission path in this build; enabling it is an owner
# ruling per deployment, after the seams named in the loop's
# moduledoc close. No secret lives here — the kernel
# client's secret is supplied by the host runtime.
config :cybernetic, :trust_loop, enabled: false, ledger_path: nil

# Fleet admission wiring (Cybernetic.Workloads.SDLC.Admission):
# OFF by default. Enabling, any Category to auto, trust
# clients, and deployment secrets are separate owner rulings;
# no secret or client is constructed here.
config :cybernetic, :admission, enabled: false

# Bundled vaos-ledger: its own application never auto-starts a ledger
# (the dependency is also runtime: false). The fleet starts
# Vaos.Ledger.Epistemic.Ledger itself, only when :trust_loop is
# explicitly enabled with a :ledger_path -- see
# Cybernetic.Trust.Ledger.Supervision.
config :vaos_ledger, skip_ledger_start: true

# Import environment specific config
import_config "#{config_env()}.exs"
