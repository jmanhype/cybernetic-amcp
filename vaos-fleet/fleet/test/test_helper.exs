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
# consumed HERE. The default suite is hermetic (2026-12-10):
# no gate probes the network, a broker, a database, or DNS, and
# ambient credentials or a reachable service never auto-enable a
# real-contact test. Real-contact tags are excluded by default;
# `mix test --include <tag>` is the explicit, operator-approved
# override for one run (see fleet/README.md, Tests). Every
# exclusion prints its reason, so a gated suite is visibly gated
# in the run output instead of silently passing.
# ---------------------------------------------------------------------------

exclude = []

# Live LLM providers. Any suite that would call a real provider
# carries :skip_if_no_api_keys and is excluded by default — a key
# merely present in the environment never authorizes spend or
# network contact. (No shipped test carries this tag today.)
IO.puts(
  "test gate: :skip_if_no_api_keys excluded by default (hermetic " <>
    "suite; live providers only via explicit --include)"
)

exclude = [:skip_if_no_api_keys | exclude]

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
# :amqp_required (the bus live proof) and are excluded by
# default, with no TCP probe: a broker answering nearby never
# auto-enables them.
IO.puts(
  "test gate: :amqp_required excluded by default (hermetic " <>
    "suite; real broker only via explicit --include)"
)

exclude = [:amqp_required | exclude]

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

# Real DNS and a real database. Suites whose premise needs a
# live resolver (:requires_non_wildcard_dns) or migrated Repo
# tables (:db_required) are excluded by default, with no DNS
# canary query and no Postgrex probe — ambient DATABASE_URL or
# PG* settings must never make a default test run touch an
# operator's database. (No shipped test carries either tag
# today; the exclusions keep future ones opt-in.)
IO.puts(
  "test gate: :requires_non_wildcard_dns and :db_required " <>
    "excluded by default (hermetic suite; explicit --include only)"
)

exclude = [:requires_non_wildcard_dns, :db_required | exclude]

# Exclusive well-known ports. Two health suites fake their service
# by binding the real port themselves: the Redis check suite binds
# 6379 (FakeRedis) and the RabbitMQ stall suite binds 5672
# (SilentBroker), and both also assert the :unhealthy shape of
# "nothing listening there". Their premise is an otherwise-empty
# port. Where a real service already owns the port (the GitHub
# runner image ships a live Redis on 6379; CI provisions a real
# broker on 5672) every test failed or inverted in a reference change's first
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

ExUnit.start(exclude: exclude)

# The Repo is NOT started by default: its pool would reach for
# whatever database the ambient config names. An explicitly
# approved database run opts in with VAOS_FLEET_TEST_REPO=1
# (plus --include db_required) against a disposable, migrated
# test database — never an operator's live one.
if System.get_env("VAOS_FLEET_TEST_REPO") == "1" do
  {:ok, _} = Cybernetic.Repo.start_link()
  Ecto.Adapters.SQL.Sandbox.mode(Cybernetic.Repo, :manual)
end
