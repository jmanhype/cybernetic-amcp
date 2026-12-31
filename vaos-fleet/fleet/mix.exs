defmodule Cybernetic.MixProject do
  use Mix.Project

  def project do
    [
      app: :cybernetic,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: releases()
    ]
  end

  def application do
    [extra_applications: [:logger, :runtime_tools], mod: {Cybernetic.Application, []}]
  end

  # vaos_ledger is runtime: false so its OTP application never
  # auto-starts, but a release must still CARRY it (and the exqlite
  # NIF) or the default-off trust loop would be undefined modules
  # the day it is enabled. :load includes without starting; fleet
  # supervision starts its GenServer only when trust is enabled.
  defp releases do
    [cybernetic: [applications: [vaos_ledger: :load]]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # One HTTP stack (Req/Finch): HTTPoison/hackney was retired
  # 2026-12-10 because hackney 4's h2 and the OTel exporter's
  # grpcbox/chatterbox ship the same h2_* modules and a release
  # cannot assemble with both. See Cybernetic.HTTP.
  # External closure of the extracted fleet only. Instance-only
  # surfaces (Phoenix web, Oban, Telegram, clustering, MCP
  # server, Redis, WASM, auth UI) bring no dependency here.
  defp deps do
    [
      {:amqp, "~> 4.1"},
      {:jason, ">= 0.0.0"},
      {:telemetry, ">= 0.0.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:bloomex, "~> 1.0"},
      {:nanoid, "~> 2.0"},
      {:elixir_uuid, "~> 1.2"},
      {:decimal, "~> 3.1.2"},
      {:req, "~> 0.6.1"},
      {:req_llm, "~> 1.0.0"},
      {:ecto_sql, "~> 3.14.0"},
      {:postgrex, "~> 0.22.4"},
      {:opentelemetry, "~> 1.4"},
      {:opentelemetry_api, "~> 1.3"},
      {:opentelemetry_exporter, "~> 1.7"},
      {:stream_data, "~> 1.0", only: [:test, :dev]},
      {:plug, "~> 1.16", only: :test},
      # Packaged ledger component (relative to this tree).
      # runtime: false is load-bearing: its OTP application is
      # never auto-started; fleet supervision starts its
      # GenServer only when the trust loop is explicitly enabled.
      {:vaos_ledger, path: "../components/vaos-ledger", runtime: false}
    ]
  end
end
