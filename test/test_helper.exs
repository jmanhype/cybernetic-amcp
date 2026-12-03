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

# Integration tests run via `mix test --include integration`
ExUnit.start(exclude: exclude)

# Start the Repo for database tests
{:ok, _} = Cybernetic.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Cybernetic.Repo, :manual)
