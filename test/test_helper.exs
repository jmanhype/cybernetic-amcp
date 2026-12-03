# Test configuration is in config/test.exs
# This file only handles test framework setup

require Cybernetic.Telemetry.OTEL

# Start application services needed by unit tests
# In minimal_test_mode (default), only essential services are started
{:ok, _} = Application.ensure_all_started(:cybernetic)

# ---------------------------------------------------------------------------
# Test gates (Q-17, backlog branch 5)
#
# Tags that used to be inert — or were faked per-test with
# skip-flag setup returns and per-test context skip guards — are
# consumed HERE, against the real environment. Every
# exclusion prints its reason, naming the missing dependency, so a
# gated suite is visibly gated in the run output instead of silently
# passing. `mix test --include <tag>` overrides a gate for one run.
# ---------------------------------------------------------------------------

exclude = []

# G3: LLM API keys. The golden pipeline tests and the live provider
# integration tests carry :skip_if_no_api_keys; they run only when
# at least one provider key is present in the environment.
api_keys_present? =
  Enum.any?(["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "TOGETHER_API_KEY"], fn name ->
    System.get_env(name) not in [nil, ""]
  end)

exclude =
  if api_keys_present? do
    exclude
  else
    IO.puts(
      "test gate: :skip_if_no_api_keys excluded — no ANTHROPIC_API_KEY, " <>
        "OPENAI_API_KEY or TOGETHER_API_KEY is set in the environment"
    )

    [:skip_if_no_api_keys | exclude]
  end

# Full VSM supervision tree. Suites that drive the booted tree (or
# S3 interventions that restart VSM children) carry
# :requires_vsm_supervisor. The tree does not boot in minimal test
# mode; the gate lifts when the full tree is booted under :test
# with minimal mode off, or when a suite starts the tree itself.
exclude =
  if Process.whereis(Cybernetic.VSM.Supervisor) == nil do
    IO.puts(
      "test gate: :requires_vsm_supervisor excluded — " <>
        "Cybernetic.VSM.Supervisor is not running (minimal test mode; " <>
        "the full tree boots under :test with minimal mode off)"
    )

    [:requires_vsm_supervisor | exclude]
  else
    exclude
  end

# RabbitMQ. Suites that move real AMQP messages carry
# :amqp_required; a one-shot TCP probe decides.
amqp_host = System.get_env("AMQP_HOST", "localhost")

amqp_available? =
  case :gen_tcp.connect(String.to_charlist(amqp_host), 5672, [:binary, active: false], 250) do
    {:ok, socket} ->
      :gen_tcp.close(socket)
      true

    {:error, _reason} ->
      false
  end

exclude =
  if amqp_available? do
    exclude
  else
    IO.puts("test gate: :amqp_required excluded — RabbitMQ not available at #{amqp_host}:5672")

    [:amqp_required | exclude]
  end

# OpenTelemetry spans. The trace-propagation suite carries
# :requires_otel_spans; the gate probes the app's own span wrapper.
# (The raw OpenTelemetry SDK works in this environment; the suite
# goes through Cybernetic.Telemetry.OTEL.with_span/3. The probe is
# a regression guard for the wrapper: before Q-25, with_span/3's
# do-block form evaluated the block in the caller, outside any
# span; Q-25 made with_span/3 a macro and the probe has passed
# since. The probe runs in a fresh process so a stale span context
# in this process's dictionary cannot make the wrapper look alive.)
{:ok, _} = Application.ensure_all_started(:opentelemetry)

otel_spans? =
  Task.async(fn ->
    Cybernetic.Telemetry.OTEL.with_span "test_helper_gate_probe", %{} do
      :otel_tracer.current_span_ctx() != :undefined
    end
  end)
  |> Task.await()

exclude =
  if otel_spans? do
    exclude
  else
    IO.puts(
      "test gate: :requires_otel_spans excluded — " <>
        "Cybernetic.Telemetry.OTEL.with_span/3 does not wrap its block " <>
        "in a span in this build (:otel_tracer.current_span_ctx/0 is " <>
        ":undefined inside the block)"
    )

    [:requires_otel_spans | exclude]
  end

# Non-wildcard DNS. The SSRF unresolvable-host tests carry
# :requires_non_wildcard_dns; their premise is that the canary host
# does not resolve. The probe uses the same resolver call the code
# under test makes (SSRF.resolve_all_ips/1 calls :inet.getaddrs/2)
# against the same canary host the tests use, so the gate measures
# exactly the premise the tests depend on. A wildcard resolver
# resolves every name, so the premise is environmentally false and
# the tests are excluded; on a normal resolver the probe fails to
# resolve and the tests run.
dns_canary = ~c"definitely-not-a-real-domain-12345.invalid"

exclude =
  case :inet.getaddrs(dns_canary, :inet) do
    {:ok, [_ | _]} ->
      IO.puts(
        "test gate: :requires_non_wildcard_dns excluded — " <>
          "definitely-not-a-real-domain-12345.invalid resolves in this " <>
          "environment (wildcard DNS); the unresolvable-host SSRF tests " <>
          "require a resolver that returns NXDOMAIN/empty for " <>
          "nonexistent names"
      )

      [:requires_non_wildcard_dns | exclude]

    _no_resolution ->
      exclude
  end

# Migrated database. Suites that read and write real Repo tables
# carry :db_required; the probe opens a throwaway Postgrex
# connection on the Repo's own config and checks that the schema
# the suites depend on is actually there. A reachable server is
# not enough: CI provisions a bare Postgres with no migrations
# run, and every one of these suites failed there with
# 42P01 (undefined_table) in the first full-suite CI run
# (PR #87). When the schema is migrated the gate lifts and the
# suites run.
db_config = Application.get_env(:cybernetic, Cybernetic.Repo, [])

# Postgrex does not parse a :url opt itself (Ecto does that for
# the Repo), so the probe resolves the Repo config to discrete
# connection options either way it is configured.
db_opts =
  case Keyword.get(db_config, :url) do
    url when is_binary(url) ->
      uri = URI.parse(url)

      {username, password} =
        case String.split(uri.userinfo || "", ":", parts: 2) do
          [u, pw] -> {u, pw}
          [u] -> {u, nil}
          _ -> {nil, nil}
        end

      [
        hostname: uri.host,
        port: uri.port || 5432,
        database: String.trim_leading(uri.path || "", "/"),
        username: username,
        password: password
      ]
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    _no_url ->
      Keyword.take(db_config, [:hostname, :port, :database, :username, :password])
  end

db_schema_present? =
  try do
    {:ok, conn} = Postgrex.start_link(db_opts)

    {:ok, %{rows: [[present]]}} =
      Postgrex.query(
        conn,
        "SELECT count(*) FROM information_schema.tables " <>
          "WHERE table_schema = 'public' AND table_name = ANY($1)",
        [["semantic_containers", "sync_states", "oban_jobs", "belief_snapshots"]]
      )

    GenServer.stop(conn)
    present == 4
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

exclude =
  if db_schema_present? do
    exclude
  else
    IO.puts(
      "test gate: :db_required excluded \u2014 no migrated database on the " <>
        "Repo config (semantic_containers, sync_states, oban_jobs and " <>
        "belief_snapshots must all exist); run the migrations to enable " <>
        "the database suites"
    )

    [:db_required | exclude]
  end

# Exclusive well-known ports. Two health suites fake their service
# by binding the real port themselves: the Redis check suite binds
# 6379 (FakeRedis) and the RabbitMQ stall suite binds 5672
# (SilentBroker), and both also assert the :unhealthy shape of
# "nothing listening there". Their premise is an otherwise-empty
# port. Where a real service already owns the port (the GitHub
# runner image ships a live Redis on 6379; CI provisions a real
# broker on 5672) every test failed or inverted in PR #87's first
# full-suite run. The probe tries the same bind the fakes make.
free_port? = fn port ->
  case :gen_tcp.listen(port, [:binary, packet: :raw, active: false, reuseaddr: true]) do
    {:ok, listen} ->
      :gen_tcp.close(listen)
      true

    {:error, _reason} ->
      false
  end
end

exclude =
  if free_port?.(6379) do
    exclude
  else
    IO.puts(
      "test gate: :requires_free_redis_port excluded \u2014 something is " <>
        "already listening on 6379; the FakeRedis suite must own that port"
    )

    [:requires_free_redis_port | exclude]
  end

exclude =
  if free_port?.(5672) do
    exclude
  else
    IO.puts(
      "test gate: :requires_free_amqp_port excluded \u2014 something is " <>
        "already listening on 5672; the SilentBroker suite must own that port"
    )

    [:requires_free_amqp_port | exclude]
  end

# Integration tests run via `mix test --include integration`
ExUnit.start(exclude: exclude)

# Start the Repo for database tests
{:ok, _} = Cybernetic.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Cybernetic.Repo, :manual)
