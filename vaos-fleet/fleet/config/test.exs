import Config

config :cybernetic,
  transport: Cybernetic.Transport.InMemory,
  test_mode: true,
  environment: :test,
  minimal_test_mode: true

config :cybernetic, :amqp, enabled: false
config :opentelemetry, traces_exporter: :none

# Test-only sole originator. Production reads the owner's
# login from SDLC_FLEET_OWNER; unconfigured admits nobody.
config :cybernetic, Cybernetic.Workloads.SDLC.Intake, owner: "example-owner"

config :cybernetic, :embeddings,
  provider: Cybernetic.TestSupport.EmbeddingsProvider,
  dimensions: 64

config :cybernetic, Cybernetic.Repo,
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10,
  ownership_timeout: 60_000
