import Config

# VAOS Fleet product runtime config. Every identity,
# repository, endpoint credential, and category mode comes
# from the owner's deployment environment; no instance
# value is shipped. Admission/trust stay default-off.

if database_url = System.get_env("DATABASE_URL") do
  config :cybernetic, Cybernetic.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    ssl: System.get_env("DATABASE_SSL") == "true"
else
  config :cybernetic, Cybernetic.Repo,
    username: System.get_env("PGUSER") || "cybernetic",
    password: System.get_env("PGPASSWORD"),
    hostname: System.get_env("PGHOST") || "localhost",
    database: System.get_env("PGDATABASE") || "cybernetic_#{config_env()}",
    port: String.to_integer(System.get_env("PGPORT") || "5432"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")
end

# DB readiness bound for Cybernetic.Repo.Readiness. The gate
# itself cannot be disabled -- the full tree carries
# write-through BeliefSet persistence even with admission/trust
# off -- only its deadline is configurable. Malformed or
# out-of-range values raise here, secret-free, never clamp.
case System.get_env("VAOS_FLEET_DB_READINESS_TIMEOUT_MS") do
  nil ->
    :ok

  raw ->
    case Integer.parse(raw) do
      {ms, ""} when ms >= 100 and ms <= 300_000 ->
        config :cybernetic, :db_readiness, timeout_ms: ms

      _other ->
        raise "VAOS_FLEET_DB_READINESS_TIMEOUT_MS must be an integer in 100..300000"
    end
end

# AMQP is optional in the product recipe: broker processes
# start only when the owner supplies AMQP_URL. No fallback
# URL or broker credential exists.
if config_env() != :test do
  config :cybernetic, :transport, Cybernetic.Transport.AMQP
end

amqp_url = System.get_env("AMQP_URL")

config :cybernetic, :amqp,
  enabled: is_binary(amqp_url) and amqp_url != "" and config_env() != :test,
  url: amqp_url,
  exchange: System.get_env("AMQP_EXCHANGE") || "cyb.commands",
  exchange_type: :topic,
  exchanges: %{events: "cyb.events", telemetry: "cyb.telemetry", commands: "cyb.commands"}

config :cybernetic, :opencode,
  command: System.get_env("OPENCODE_COMMAND") || "opencode",
  mcp_url: nil

config :cybernetic, Cybernetic.Core.Security.NonceBloom,
  replay_window_sec: 90,
  bloom_bits_per_entry: 10,
  bloom_error_rate: 0.001,
  # No /tmp default: NonceBloom is in-memory only today (this path
  # has zero readers); Cybernetic.BootGate refuses a relative
  # CYB_BLOOM_FILE in production. See that module.
  persist_path: System.get_env("CYB_BLOOM_FILE")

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

# LLM Stack Selection (req_llm_pipeline or legacy_httpoison).
# The legacy value keeps its historical name for deployment-env
# compatibility; the legacy providers run on Cybernetic.HTTP
# (Req/Finch) since 2026-12-10, HTTPoison is not a dependency.
llm_stack =
  case System.get_env("LLM_STACK", "legacy_httpoison") do
    "req_llm_pipeline" -> :req_llm_pipeline
    "legacy_httpoison" -> :legacy_httpoison
    other -> raise "Invalid LLM_STACK value: #{inspect(other)}"
  end

config :cybernetic, :llm_stack, stack: llm_stack

config :cybernetic, :llm_stack, stack: llm_stack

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

# Application configuration. :environment is NOT set here: it is
# the compile-time value from config/{dev,test,prod}.exs, which is
# what a release (no Mix) must read; overwriting it at runtime
# would make the boot gate depend on config evaluation context.
config :cybernetic, node_name: node()

# Durable audit directory: VAOS_FLEET_AUDIT_LOG_DIR names it;
# Cybernetic.BootGate requires it absolute in production (the
# CWD-relative "priv/audit" compile default is dev/test only).
case System.get_env("VAOS_FLEET_AUDIT_LOG_DIR") do
  nil -> :ok
  "" -> raise "VAOS_FLEET_AUDIT_LOG_DIR must not be empty"
  dir -> config :cybernetic, :audit_log_dir, dir
end

# GoldRush widening ledger (integration, 2026-12-12):
# VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH names the durable
# kill/rollback state file; Cybernetic.BootGate requires it
# absolute in production (the CWD-relative
# "priv/goldrush_widening_state.json" code default is
# dev/test only — a kill fence that lands wherever the daemon
# was launched is not durable). The state file itself is
# written 0600; keep its directory 0700.
# VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE names a
# 0600-class regular file holding the owner resume token
# (read here, trimmed, never logged; same secret-file shape
# as fleet control). Unset, no token is configured and resume
# stays refused fail-closed — widening can be killed but not
# resumed until the owner configures one. Neither variable
# enables widening dispatch: that stays behind admission +
# trust (observe clamps active matches to shadow evidence).
case System.get_env("VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH") do
  nil ->
    :ok

  path ->
    if Path.type(path) == :absolute do
      config :cybernetic, :goldrush_widening_state_path, path
    else
      raise "VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH must be an absolute path"
    end
end

# GoldRush era-boundary witness (observe mode,
# 2026-12-25): VAOS_FLEET_GOLDRUSH_WITNESS_STATE_PATH
# names the witness's local observation state file
# (its events log is the sibling "-events.jsonl").
# The witness records the derived era boundary on
# every standing verification run and reports a
# change; it never acts. Unset, the code default
# derives the path from the audit directory's parent
# `goldrush/` directory (dev/test only — production
# names it here, the widening discipline). The state
# file itself is written 0600; keep its directory
# 0700.
case System.get_env("VAOS_FLEET_GOLDRUSH_WITNESS_STATE_PATH") do
  nil ->
    :ok

  path ->
    if Path.type(path) == :absolute do
      config :cybernetic, :goldrush_boundary_witness_state_path, path
    else
      raise "VAOS_FLEET_GOLDRUSH_WITNESS_STATE_PATH must be an absolute path"
    end
end

# GoldRush T3 tripwire (observe mode, 2026-12-25):
# VAOS_FLEET_GOLDRUSH_TRIPWIRE_STATE_PATH names the
# tripwire's local state file (its events log is the
# sibling "-events.jsonl"; its staged reports land
# in the same directory). The tripwire watches for
# the first organic certified batch, fires once when
# it is consumed, and stands down; it never acts.
# Unset, the code default derives the path from the
# audit directory's parent `goldrush/` directory
# (dev/test only — production names it here, the
# widening discipline). The state file itself is
# written 0600; keep its directory 0700.
case System.get_env("VAOS_FLEET_GOLDRUSH_TRIPWIRE_STATE_PATH") do
  nil ->
    :ok

  path ->
    if Path.type(path) == :absolute do
      config :cybernetic, :goldrush_tripwire_state_path, path
    else
      raise "VAOS_FLEET_GOLDRUSH_TRIPWIRE_STATE_PATH must be an absolute path"
    end
end

case System.get_env("VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE") do
  nil ->
    :ok

  file ->
    # 0600-class contract enforced, not just documented
    # (Astra integration review): absolute path, regular
    # file (lstat, symlink refused), no group/other bits.
    case File.lstat(file) do
      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        if Path.type(file) != :absolute or Bitwise.band(mode, 0o077) != 0 do
          raise "VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE must be an absolute 0600-class regular file"
        end

      _other ->
        raise "VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE must be an absolute 0600-class regular file"
    end

    token =
      case File.read(file) do
        {:ok, content} -> String.trim(content)
        {:error, _reason} -> raise "VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE cannot be read"
      end

    if token == "" do
      raise "VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE must not be empty"
    end

    config :cybernetic, :goldrush_widening_owner_token, token
end

# Local digest directory: VAOS_FLEET_DIGEST_DIR names it, captured
# raw and validated only when bin/digest runs (Cybernetic.FleetDigest
# requires an absolute path there). The daemon writes no digest --
# generation is a manual operator command, no schedule ships -- so
# boot never requires or refuses this variable.
case System.get_env("VAOS_FLEET_DIGEST_DIR") do
  nil -> :ok
  dir -> config :cybernetic, :digest_dir, dir
end

# Authenticated local control (Cybernetic.FleetControl):
# VAOS_FLEET_CONTROL_SOCKET + VAOS_FLEET_CONTROL_SECRET_FILE,
# captured raw; Cybernetic.BootGate requires both valid in
# production (absolute socket, 0600-class regular secret
# file), and the server re-validates before listening. The
# secret value is never read here. Either variable set
# configures the pair, so a half-configuration refuses
# plainly instead of booting uncontrolled.
control_socket = System.get_env("VAOS_FLEET_CONTROL_SOCKET")
control_secret_file = System.get_env("VAOS_FLEET_CONTROL_SECRET_FILE")

if control_socket != nil or control_secret_file != nil do
  config :cybernetic, :fleet_control,
    socket_path: control_socket,
    secret_file: control_secret_file
end

# Audit-anchor HMAC keyring (UNI-wgkq): VAOS_FLEET_ANCHOR_KEYRING_FILE
# names the operator-provisioned mode-0600 keyring store; its
# monotonic epoch floor is always "<keyring>.epoch" (not env-
# overridable — redirecting it would reset rollback protection).
# Captured
# raw, never read here: only the bin/fleet-control anchor-sign /
# anchor-verify CLI loads it (Cybernetic.Audit.KeyringStore); the
# daemon holds no signing key and boot neither requires nor
# refuses either variable. Unset, anchor-sign/verify refuse
# plainly and the anchor stays digest-only.
anchor_keyring_file = System.get_env("VAOS_FLEET_ANCHOR_KEYRING_FILE")

if anchor_keyring_file != nil do
  config :cybernetic, :anchor_keyring, keyring_file: anchor_keyring_file
end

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

# B1 slice 4 live promotion receipt feed:
# SDLC_FLEET_PROMOTION_RECEIPT_FILE +
# SDLC_FLEET_PROMOTION_ENVELOPE_HASH (all-or-none) name
# the CLI-refreshed decision-receipt file and the signed
# envelope hash it must match; producing nodes then
# auto-promote verified in-envelope patches locally.
# SDLC_FLEET_PROMOTION_MAX_AGE_SECONDS bounds receipt
# freshness (default 3600). The daemon holds no key.
promotion_receipt_file = System.get_env("SDLC_FLEET_PROMOTION_RECEIPT_FILE")
promotion_envelope_hash = System.get_env("SDLC_FLEET_PROMOTION_ENVELOPE_HASH")
# UNI-073v commit executor: optional dedicated promotion
# checkout root; producing node commits verified patches
# on vaos/promote-* branches in <root>/<repo-name>.
promotion_checkout_dir = System.get_env("SDLC_FLEET_PROMOTION_CHECKOUT_DIR")

if promotion_receipt_file == nil != (promotion_envelope_hash == nil) do
  raise "SDLC_FLEET_PROMOTION_RECEIPT_FILE and SDLC_FLEET_PROMOTION_ENVELOPE_HASH are all-or-none"
end

promotion_max_age =
  case System.get_env("SDLC_FLEET_PROMOTION_MAX_AGE_SECONDS") do
    nil ->
      3600

    raw ->
      case Integer.parse(raw) do
        {n, ""} when n >= 60 and n <= 86_400 -> n
        _ -> raise "SDLC_FLEET_PROMOTION_MAX_AGE_SECONDS must be an integer in 60..86400"
      end
  end

fleet_nodes =
  Enum.map(fleet_repos, fn repo ->
    spec = %{repo: repo}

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

        spec =
          if promotion_receipt_file do
            promotion = %{
              receipt_path: promotion_receipt_file,
              repo: name,
              envelope_hash: promotion_envelope_hash,
              max_age_seconds: promotion_max_age
            }

            promotion =
              if promotion_checkout_dir do
                promotion
                |> Map.put(:checkout_path, Path.join(promotion_checkout_dir, name))
                |> Map.put(:require_audit_provenance, true)
              else
                promotion
              end

            Map.put(spec, :promotion, promotion)
          else
            spec
          end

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
# github.event JSON) in FLEET_TRIGGER_JSON. That becomes a
# fleet boot op; it widens no token scope. The §9.3 global
# stop is NOT env-carried: the unauthenticated FLEET_CONTROL
# boot road was removed 2026-12-10, and a set value refuses
# boot plainly rather than being silently ignored. Stop and
# lift go over the authenticated Unix socket below
# (bin/fleet-control).
if System.get_env("FLEET_CONTROL") not in [nil, ""] do
  raise "FLEET_CONTROL was removed; use bin/fleet-control (authenticated Unix socket)"
end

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

fleet_config =
  if fleet_trigger,
    do: Keyword.put(fleet_config, :boot_trigger, fleet_trigger),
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
  producing_repos: producing_repos,
  owner:
    System.get_env("SDLC_FLEET_OWNER") ||
      if(config_env() == :test, do: "example-owner")

# UNI-zrca doorbell outbox (Leg CH, 2026-12-23): the
# serialized consumer starts only when the outbox path is
# configured. The file is created by the wiring, never by
# the daemon or the poller; without the env var the daemon
# boots exactly as before.
doorbell_outbox_path = System.get_env("VAOS_FLEET_DOORBELL_OUTBOX_PATH")

# Decision 19 receipt feed (Leg CP, 2026-12-23): the
# consumer's policy material — the receipt file the
# key-holding side refreshes out-of-band and the envelope
# hash a receipt must name. Leg CQ (2026-12-23) adds the
# third coordinate: the fleet owner the consumer
# canonicalizes trigger repos under, read from the same
# owner configuration the endpoint and the intake sender
# lock already trust (VAOS_FLEET_OWNER, falling back to
# SDLC_FLEET_OWNER). All coordinates or none: a
# half-configured feed leaves the consumer without
# policy material, and every candidate refuses
# policy_unavailable — fail-closed.
doorbell_receipt_path = System.get_env("VAOS_FLEET_DOORBELL_RECEIPT_FILE")
doorbell_envelope_hash = System.get_env("VAOS_FLEET_DOORBELL_ENVELOPE_HASH")

doorbell_fleet_owner =
  System.get_env("VAOS_FLEET_OWNER") || System.get_env("SDLC_FLEET_OWNER")

# UNI-hlok triage policy (hlok deploy leg, 2026-12-24):
# the operator's triage policy file — raw
# hlok_triage_policy material the boot path decodes into
# the consumer's context (application.ex,
# doorbell_put_triage_policy/2). Independent of the
# receipt-feed coordinates above: triage material is
# class policy, not envelope material, and the stage
# runs only after the envelope gate has passed a
# candidate. Unset, the consumer runs the pre-hlok path
# exactly.
doorbell_triage_policy_path = System.get_env("VAOS_FLEET_DOORBELL_TRIAGE_POLICY_FILE")

if doorbell_outbox_path not in [nil, ""] do
  doorbell_config = [outbox_path: doorbell_outbox_path]

  doorbell_config =
    if doorbell_receipt_path not in [nil, ""] and doorbell_envelope_hash not in [nil, ""] and
         doorbell_fleet_owner not in [nil, ""] do
      doorbell_config ++
        [
          receipt_path: doorbell_receipt_path,
          envelope_hash: doorbell_envelope_hash,
          fleet_owner: doorbell_fleet_owner
        ]
    else
      doorbell_config
    end

  doorbell_config =
    if doorbell_triage_policy_path not in [nil, ""] do
      doorbell_config ++ [triage_policy_path: doorbell_triage_policy_path]
    else
      doorbell_config
    end

  config :cybernetic, :doorbell, doorbell_config
end

# UNI-asy3 standing creation caller (wiring leg,
# 2026-12-24, under Decision 20): the caller starts
# only when its four identity coordinates are all
# configured — the outbox it sinks created items into
# and drains from, the canonical repo name its
# signals are stamped with (and its policy receipt
# must name), the full repo its intake triggers
# target, and the fleet owner (read from the same
# owner configuration the doorbell feed trusts). The
# Decision 19 policy coordinates (receipt file +
# envelope hash) are independent and all-or-none in
# application wiring: either may be absent without
# affecting the caller's presence, and absent, the
# caller carries no policy. The enable flag is its
# own coordinate and only the literal "true" sets
# it: VAOS_FLEET_GOLDRUSH_CALLER_ENABLED unset, or
# anything else, leaves the caller inert — draining
# only, creating nothing. Setting the flag and the
# policy coordinates is the enablement step Decision
# 20 reserves; this wiring performs none of it.
goldrush_caller_outbox_path = System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_OUTBOX_PATH")
goldrush_caller_repo = System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_REPO")
goldrush_caller_full_repo = System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_FULL_REPO")
goldrush_caller_receipt_path = System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_RECEIPT_FILE")
goldrush_caller_envelope_hash = System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_ENVELOPE_HASH")

goldrush_caller_owner =
  System.get_env("VAOS_FLEET_OWNER") || System.get_env("SDLC_FLEET_OWNER")

if goldrush_caller_outbox_path not in [nil, ""] and goldrush_caller_repo not in [nil, ""] and
     goldrush_caller_full_repo not in [nil, ""] and goldrush_caller_owner not in [nil, ""] do
  goldrush_caller_config = [
    outbox_path: goldrush_caller_outbox_path,
    repo: goldrush_caller_repo,
    full_repo: goldrush_caller_full_repo,
    fleet_owner: goldrush_caller_owner,
    enabled: System.get_env("VAOS_FLEET_GOLDRUSH_CALLER_ENABLED") == "true"
  ]

  goldrush_caller_config =
    if goldrush_caller_receipt_path not in [nil, ""] and
         goldrush_caller_envelope_hash not in [nil, ""] do
      goldrush_caller_config ++
        [receipt_path: goldrush_caller_receipt_path, envelope_hash: goldrush_caller_envelope_hash]
    else
      goldrush_caller_config
    end

  config :cybernetic, :goldrush_caller, goldrush_caller_config
end

if workflow_repo = System.get_env("SDLC_FLEET_WORKFLOW_REPO") do
  config :cybernetic, :workflow_repo, workflow_repo
end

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
             "VAOS_FLEET_INITIALIZE_NODES",
             "VAOS_FLEET_AUTO_CEILING_MAX_TOKENS",
             "VAOS_FLEET_AUTO_CEILING_STEP_TOKENS",
             "VAOS_FLEET_AUTO_CEILING_REF",
             "VAOS_FLEET_AUTO_CODER_MAX",
             "VAOS_FLEET_AUTO_CODER_STEP",
             "VAOS_FLEET_AUTO_CODER_REF",
             "VAOS_FLEET_AUTO_CODER_ENVELOPE_FILE",
             "VAOS_FLEET_AUTO_CODER_ATTESTATION_FILE"
           ],
           fn name -> {name, System.get_env(name)} end
         )
end

# Sandbox gate execution (poll 6, 2026-12-13):
# VAOS_FLEET_SANDBOX_CONFIG_FILE names an absolute,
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
                    unless is_integer(value) and value >= 0 do
                      raise "sandbox podman dispatch #{key} must be a non-negative integer"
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
              unless is_integer(value) and value >= 0 do
                raise "sandbox podman #{key} must be a non-negative integer"
              end

              {number_keys[key], value}

            {key, _value} ->
              raise "sandbox podman has unknown or invalid key: #{key}"
          end)

        config :cybernetic, :sandbox_podman, podman_config

      _other ->
        raise "sandbox podman must be a JSON object"
    end
end
