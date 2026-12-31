import Config

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :tenant_id, :trace_id]

config :cybernetic, Cybernetic.Repo,
  migration_primary_key: [name: :id, type: :binary_id],
  migration_timestamps: [type: :utc_datetime_usec],
  priv: "priv/repo"

config :cybernetic, ecto_repos: [Cybernetic.Repo]

# Transport is always a bare module implementing
# Cybernetic.Transport.Behaviour. AMQP processes start only
# when a broker URL is configured at runtime.
config :cybernetic, :transport, Cybernetic.Transport.AMQP
config :cybernetic, :amqp, enabled: false

# Empty fleet by default: boots and idles until the owner
# configures repositories at runtime. No repository, owner,
# category mode, or credential is shipped.
config :cybernetic, Cybernetic.VSM.Node.Fleet, nodes: [], interval_ms: 60_000
config :cybernetic, :audit_log_dir, "priv/audit"

config :cybernetic, Cybernetic.VSM.System4.Service,
  attempt_deadline_ms: 250_000,
  request_timeout_ms: 1_010_000

config :cybernetic, Cybernetic.VSM.System4.Router, leg_deadline_ms: 260_000
config :cybernetic, :embeddings, provider: :ollama, dimensions: 768

# Default-off governance seams. Enabling admission/trust, any
# category to auto, GitHub MCP, or tool acquisition is a
# separate owner ruling; nothing here enables them.
config :cybernetic, :trust_loop, enabled: false, ledger_path: nil
config :cybernetic, :admission, enabled: false
config :cybernetic, :github_mcp, enabled: false
# B3 signed-event gate (UNI-c52l, staged 2026-12-16): default-off.
# Enabling + secret/nonce_path runtime supply + GitHub App +
# shadow→live cutover are owner rulings; no secret ships here.
config :cybernetic, :event_gate, enabled: false
config :vaos_ledger, skip_ledger_start: true

# Build the exqlite SQLite NIF from the locked Hex source, always.
# exqlite 0.44.0 (transitive, via the vaos_ledger path dep) reads
# this key as elixir_make's make_force_build; without it, its
# cc_precompiler downloads a precompiled NIF from a GitHub release
# at compile time -- an undisclosed non-Hex fetch that breaks
# offline / no-GitHub builds. With it, cc + make are required
# build tools (TOOLCHAIN.md) and no precompiler download occurs
# in dev, test, or prod. There is no environment-variable form
# of this key in the locked version.
config :exqlite, force_build: true

import_config "#{config_env()}.exs"
