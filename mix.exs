defmodule Cybernetic.MixProject do
  use Mix.Project

  def project do
    [
      app: :cybernetic,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      test_coverage: [
        summary: [threshold: 24],
        tool: ExCoveralls
      ],
      preferred_cli_env: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :runtime_tools],
      mod: {Cybernetic.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # Core dependencies
      {:amqp, "~> 4.1"},
      {:jason, ">= 0.0.0"},
      {:telemetry, ">= 0.0.0"},
      {:libcluster, ">= 0.0.0"},
      {:delta_crdt, ">= 0.0.0"},
      {:rustler, ">= 0.0.0"},
      {:gen_stage, "~> 1.2"},
      {:fuse, "~> 2.5"},

      # MCP integration. The library formerly known as hermes_mcp
      # (sourced from Hex at 0.14.1 after its git repo vanished) was
      # renamed upstream to Anubis; migrated 2026-11-27 (Issue #86).
      {:anubis_mcp, "~> 2.2"},

      # The goldrush / goldrush_elixir Erlang deps were retired
      # in Phase 2 (IP-06, D7): no lib/ code ever called :gl or
      # :grex - the hand-rolled Cybernetic.Goldrush.Engine is
      # the match layer, and the litepaper's Goldrush anchor is
      # read as anchoring the function, not the substrate.

      # Telegram bot integration
      # More modern Telegram bot library
      {:ex_gram, "~> 0.52"},

      # Security and utilities
      # Bloom filter for replay protection
      {:bloomex, "~> 1.0"},
      # Nonce generation
      {:nanoid, "~> 2.0"},
      # UUID generation
      {:elixir_uuid, "~> 1.2"},
      # JWT/JWK verification (OIDC/JWKS support)
      {:jose, "~> 1.11"},
      # Password hashing (Argon2id)
      {:argon2_elixir, "~> 4.0"},

      # HTTP clients
      # For Claude API
      {:req, "~> 0.5.0"},
      # Unified LLM provider interface
      {:req_llm, "~> 1.0.0-rc.3"},
      # For Telegram bot
      {:httpoison, "~> 2.2"},

      # Database
      {:ecto_sql, "~> 3.11"},
      {:postgrex, "~> 0.18"},
      {:pgvector, "~> 0.2"},

      # Background Jobs
      {:oban, "~> 2.17"},

      # Metrics
      {:prom_ex, "~> 1.9"},

      # Redis client
      {:redix, "~> 1.2"},

      # Environment variable loading
      {:dotenv, "~> 3.1", only: [:dev, :test]},

      # No WASM runtime dependency: the WASM validator build was killed
      # by ruling (Phase 3, IP-36) and the Wasmex implementation deleted.
      # wasmex/extism also conflict with rustler 0.36. The only surviving
      # WASM code is the compile-time-gated PortImpl (wasmtime CLI).

      # Testing
      {:stream_data, "~> 1.0", only: [:test, :dev]},
      {:excoveralls, "~> 0.18", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},

      # Web UI (Phoenix)
      {:phoenix, "~> 1.7"},
      {:phoenix_live_view, "~> 0.20"},
      {:phoenix_live_dashboard, "~> 0.8"},
      {:plug_cowboy, "~> 2.5"},

      # OpenTelemetry
      {:opentelemetry, "~> 1.4"},
      {:opentelemetry_api, "~> 1.3"},
      {:opentelemetry_exporter, "~> 1.7"},
      {:opentelemetry_telemetry, "~> 1.1"},
      {:opentelemetry_ecto, "~> 1.2"},
      {:opentelemetry_phoenix, "~> 1.2"},

      # Prometheus metrics exporter
      {:telemetry_metrics_prometheus_core, "~> 1.1"},

      # vaos-ledger (Stream F): pinned git dependency at the
      # re-verified commit d49adf2c so any host (incl. CI) can
      # build it; VAOS_LEDGER_PATH overrides with a local path
      # checkout for ledger development. runtime: false is
      # load-bearing: the ledger OTP application is never auto-started;
      # Cybernetic.Trust.Ledger.Supervision starts its GenServer under
      # fleet supervision only when the trust loop is explicitly enabled.
      if ledger_path = System.get_env("VAOS_LEDGER_PATH") do
        {:vaos_ledger, path: ledger_path, runtime: false}
      else
        {:vaos_ledger,
         git: "https://github.com/jmanhype/vaos-ledger.git",
         ref: "d49adf2cfe45acf9d49fc02cb6db75b24888a0aa",
         runtime: false}
      end
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp aliases do
    [
      "cyb.up": [
        "deps.get",
        "compile",
        "run --no-halt"
      ],
      "cyb.test": ["test", "run test/system_validation.exs"],
      "cyb.test.core": [
        "test test/cybernetic/core/security test/cybernetic/core/crdt"
      ],
      "cyb.test.io": ["test test/cybernetic/transport"],
      "cyb.test.gr": ["test test/cybernetic/core/goldrush"],
      "cyb.test.all": ["cyb.test.core", "cyb.test.io", "cyb.test.gr"],
      "cyb.probe": ["cyb.probe"],
      "cyb.reset": ["deps.clean --all", "deps.get", "compile"],
      "cyb.docker": ["cmd docker-compose up -d"]
    ]
  end
end
