# REFUTATION BRIEF — WC (weaponized-curiosity) review of a design document

You are an adversarial reviewer from a different model family than the author
of the design below. Your mandate is to REFUTE this design where it can be
refuted. Do not be polite, do not summarize-and-agree. Attack, in order:

1. THE CENSUS CORRECTION ITSELF. The design claims the bug is narrower than
   originally charged: the "fn form" of OTEL.with_span/3 really spans, and
   only the "do-block form" is hollow. Attack both halves. Is the fn form
   really creating a span around the work (look at how Tracer.with_span is
   used, result tagging, exception paths)? Is the do-block really hollow —
   or does something rescue it (the Keyword.get clause, the span still being
   emitted, ambient context)? Is "~zero duration counterfeit span" the right
   characterization?
2. THE CALL-SITE CENSUS. 7 lib sites, 2 broken. Attack the count and the
   classification if the evidence given supports doubt.
3. THE RECOMMENDATION (Option A: convert with_span/3 to a defmacro).
   Attack it hard: macro hygiene (variable capture, caller context,
   `binding` leakage), the require-line touches at call sites (are they
   really sufficient — what about modules that call through the alias in
   nested contexts, function captures, or pipe usage?), compile-time cost,
   whether result tagging (`:result` success/error/unknown + `:error_reason`)
   survives macro expansion EXACTLY for both forms, what happens to the
   head-with-defaults (`def with_span(name, attributes \\ %{}, fun_or_opts \\ [])`)
   when it becomes a defmacro with defaults, whether a macro with the same
   name/arity can cleanly dispatch fn-vs-do forms, stacktrace quality,
   and whether the "zero call-site rewrites" claim is honest.
4. THE SELF-LIFTING GATE ACCEPTANCE BAR. The design says the fix is proven
   when a probe in test_helper.exs starts passing and a gated suite un-gates
   with zero test edits. Attack this: is the probe actually measuring the
   wrapper? Could the probe pass while production spans still fail? Is
   leaving the gate in place as a "tripwire" sound?
5. THE TEST PLAN (Collector pid-exporter span-presence proofs). Attack its
   sufficiency: does capturing a span record prove parenting/events in
   production config? What does the mutation bar actually prove?

For EACH major claim in the design, give a verdict: SURVIVES, WEAKENED, or
REFUTED, with a one-to-three sentence reason grounded in the code shown.
Then list GATES: conditions a v2 of this design must carry before a build
is approved. End with a one-line overall verdict on Option A.

The code excerpts below are the actual code at the commit the design
censuses. The design document follows in full.

=====================================================================
CODE: lib/cybernetic/telemetry/otel.ex (FULL, at 2a5e070)
=====================================================================
defmodule Cybernetic.Telemetry.OTEL do
  @moduledoc """
  OpenTelemetry configuration and helper functions for distributed tracing.

  Provides:
  - Resource attributes (service.name, version, env)
  - B3/W3C propagation
  - Span helpers with context propagation
  - AMQP header injection/extraction
  """

  require OpenTelemetry.Tracer, as: Tracer
  require OpenTelemetry.Span, as: Span
  require Record

  # Import the span record definition
  Record.defrecordp(
    :span_ctx,
    Record.extract(:span_ctx, from_lib: "opentelemetry_api/include/opentelemetry.hrl")
  )

  @doc """
  Initialize OpenTelemetry with resource attributes and exporters.
  Called from application.ex
  """
  def setup do
    # Resource attributes
    resource = %{
      "service.name" => "cybernetic",
      "service.version" => Application.spec(:cybernetic, :vsn) |> to_string(),
      "service.environment" => System.get_env("ENV", "development"),
      "deployment.environment" => System.get_env("ENV", "development"),
      "telemetry.sdk.language" => "elixir",
      "telemetry.sdk.name" => "opentelemetry",
      "telemetry.sdk.version" => Application.spec(:opentelemetry, :vsn) |> to_string()
    }

    # Set resource (use newer API if available)
    try do
      if function_exported?(:opentelemetry, :set_resource, 1) do
        apply(:opentelemetry, :set_resource, [:otel_resource.create(resource)])
      else
        # Fallback for older OpenTelemetry versions
        :ok
      end
    rescue
      _ -> :ok
    end

    # Configure text map propagator for B3 and W3C (with fallback)
    try do
      if function_exported?(:otel_propagator_text_map, :set, 1) do
        apply(:otel_propagator_text_map, :set, [
          [
            :otel_propagator_b3,
            :otel_propagator_trace_context
          ]
        ])
      else
        # Fallback for older OpenTelemetry versions
        :ok
      end
    rescue
      _ -> :ok
    end

    :ok
  end

  @doc """
  Extract trace context from AMQP headers
  """
  def extract_context(headers) when is_list(headers) do
    # Two carrier-contract fixes (opentelemetry_api 1.4.1), Phase 1
    # (IP-35): the propagator's default carrier is a list of
    # {key, value} tuples, not the map this function used to build
    # (a map carrier silently extracts nothing); and extract/1
    # attaches the result to the calling process and returns a
    # detach token, not a context - extract_to/2 returns the
    # extracted context itself, which is what callers here attach
    # and detach around a unit of work.
    carrier =
      Enum.map(headers, fn
        {k, _type, v} -> {to_string(k), to_string(v)}
        {k, v} -> {to_string(k), to_string(v)}
      end)

    :otel_propagator_text_map.extract_to(:otel_ctx.get_current(), carrier)
  end

  # P0 Security: Whitelist of known OTEL propagation headers to prevent atom DoS
  @otel_header_whitelist %{
    # W3C Trace Context
    "traceparent" => :traceparent,
    "tracestate" => :tracestate,
    "baggage" => :baggage,
    # B3 (multi and single)
    "b3" => :b3,
    "x-b3-traceid" => :"x-b3-traceid",
    "x-b3-spanid" => :"x-b3-spanid",
    "x-b3-parentspanid" => :"x-b3-parentspanid",
    "x-b3-sampled" => :"x-b3-sampled",
    "x-b3-flags" => :"x-b3-flags"
  }

  @doc """
  Inject trace context into AMQP headers
  """
  def inject_context(headers \\ []) do
    # The text-map propagator's default carrier is a list of
    # {key, value} tuples (opentelemetry_api 1.4.1). Passing a map
    # (as this function did) makes the composite propagator's
    # carrier-set fail internally and return the carrier unchanged
    # - injection silently no-oped. Fixed in Phase 1 (IP-35): the
    # publish seam's propagation depends on this working.
    injected = :otel_propagator_text_map.inject([])

    # Convert back to AMQP header format using whitelist
    amqp_headers =
      injected
      |> Enum.filter(fn {k, _v} -> Map.has_key?(@otel_header_whitelist, k) end)
      |> Enum.map(fn {k, v} ->
        {Map.fetch!(@otel_header_whitelist, k), :longstr, to_string(v)}
      end)

    headers ++ amqp_headers
  end

  @doc """
  Start a new span with attributes - supports both function and do block syntax
  """
  def with_span(name, attributes \\ %{}, fun_or_opts \\ [])

  # Handle do block syntax: with_span(name, attrs, do: ...)
  def with_span(name, attributes, opts) when is_list(opts) and opts != [] do
    case Keyword.get(opts, :do) do
      nil ->
        # No do block, treat as empty function
        with_span(name, attributes, fn -> :ok end)

      block ->
        # Execute the do block
        with_span(name, attributes, fn -> block end)
    end
  end

  # Handle function syntax: with_span(name, attrs, fn -> ... end)
  def with_span(name, attributes, fun) when is_function(fun) do
    Tracer.with_span name, %{attributes: attributes, kind: :internal} do
      result = fun.()

      # Add result as span attribute
      case result do
        {:ok, _} ->
          Span.set_attribute(Tracer.current_span_ctx(), :result, "success")

        {:error, reason} ->
          Span.set_attribute(Tracer.current_span_ctx(), :result, "error")
          Span.set_attribute(Tracer.current_span_ctx(), :error_reason, inspect(reason))

        _ ->
          Span.set_attribute(Tracer.current_span_ctx(), :result, "unknown")
      end

      result
    end
  end

  @doc """
  Add event to current span
  """
  def add_event(name, attributes \\ %{}) do
    Span.add_event(Tracer.current_span_ctx(), name, attributes)
  end

  @doc """
  Set attributes on current span
  """
  def set_attributes(attributes) do
    span_ctx = Tracer.current_span_ctx()

    Enum.each(attributes, fn {k, v} ->
      Span.set_attribute(span_ctx, k, v)
    end)
  end

  @doc """
  Record an exception on the current span
  """
  def record_exception(exception, stacktrace \\ nil) do
    span_ctx = Tracer.current_span_ctx()
    Span.record_exception(span_ctx, exception, stacktrace)
    Span.set_status(span_ctx, :error)
  end

  @doc """
  Get current trace and span IDs as hex strings
  """
  def current_ids do
    ctx = Tracer.current_span_ctx()

    case ctx do
      span_ctx(trace_id: trace_id, span_id: span_id) when trace_id != 0 and span_id != 0 ->
        %{
          trace_id: trace_id |> Integer.to_string(16) |> String.pad_leading(32, "0"),
          span_id: span_id |> Integer.to_string(16) |> String.pad_leading(16, "0")
        }

      _ ->
        %{trace_id: nil, span_id: nil}
    end
  end

  @doc """
  Create a child span linked to current context
  """
  def child_span(name, attributes \\ %{}) do
    parent_ctx = Tracer.current_span_ctx()
    Tracer.start_span(name, %{attributes: attributes, parent: parent_ctx})
  end
end

=====================================================================
CODE: nonce_bloom.ex — header (alias at :9) and the do-block site (:99)
=====================================================================
defmodule Cybernetic.Core.Security.NonceBloom do
  @moduledoc """
  Nonce generation and bloom filter replay protection for AMQP messages.
  Prevents replay attacks by tracking seen nonces in a probabilistic data structure.
  """

  use GenServer
  require Logger
  alias Cybernetic.Telemetry.OTEL

  @bloom_size 100_000
  @bloom_error_rate 0.001

  @doc """
  Validate an incoming message's security headers
  """
  @spec validate_message(map()) :: {:ok, map()} | {:error, atom()}
  def validate_message(message) do
    OTEL.with_span "nonce_bloom.validate", %{"message.size" => byte_size(inspect(message))} do
      with {:ok, :has_headers} <- check_headers(message),
           {:ok, :valid_timestamp} <- validate_timestamp(message["_timestamp"]),
           {:ok, :new} <- check_nonce(message["_nonce"]),
           {:ok, :valid_signature} <- validate_signature(message) do
        OTEL.add_event("validation_success", %{"nonce" => message["_nonce"]})
        {:ok, strip_security_headers(message)}
      else
        {:error, reason} ->
          OTEL.add_event("validation_failed", %{"reason" => inspect(reason)})
          Logger.warning("Message validation failed: #{inspect(reason)}")
          {:error, reason}
      end
    end
  end

  # Server callbacks

=====================================================================
CODE: coordinator.ex — header (alias at :7) and the do-block site (:121)
inside handle_call({:reserve_slot, topic}, _from, state); the block body
returns {:reply, :ok, new_state} or {:reply, :backpressure, new_state}
=====================================================================
defmodule Cybernetic.VSM.System2.Coordinator do
  use GenServer

  @moduledoc """
  S2: Attention/coordination engine (Layer 6B analog).
  """
  alias Cybernetic.Telemetry.OTEL

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def handle_call({:reserve_slot, topic}, _from, state) do
    # Start OTEL span for reserve operation
    OTEL.with_span "s2.reserve_slot", %{"coordinator.topic" => topic} do
      start_time = System.monotonic_time(:nanosecond)
      max_slots = calculate_max_slots(topic, state)
      current = Map.get(state.resource_slots, topic, 0)

      OTEL.set_attributes(%{
        "coordinator.max_slots" => max_slots,
        "coordinator.current_slots" => current,
        "coordinator.available" => max_slots - current
      })

      if current < max_slots do
        new_state =
          state
          |> put_in([:resource_slots, topic], current + 1)
          |> put_in([:wait_since, topic], System.monotonic_time(:millisecond))

        duration_ns = System.monotonic_time(:nanosecond) - start_time

        # Golden telemetry emit
        :telemetry.execute(
          [:cyb, :s2, :reserve],
          %{duration: duration_ns, reserved: 1, requested: 1, current: current + 1},
          %{lane: to_string(topic), granted: true, max_slots: max_slots}
        )

        # Legacy telemetry for compatibility
        :telemetry.execute(
          [:cybernetic, :s2, :coordinator, :schedule],
          %{reserved: 1, requested: 1, current: current + 1},
          %{topic: topic, max_slots: max_slots}
        )

        OTEL.add_event("slot_reserved", %{"topic" => topic, "slot" => current + 1})
        {:reply, :ok, new_state}
      else
        # Update wait time if not already waiting
        new_state =
          Map.update(state, :wait_since, %{topic => System.monotonic_time(:millisecond)}, fn ws ->
            Map.put_new(ws, topic, System.monotonic_time(:millisecond))
          end)

        duration_ns = System.monotonic_time(:nanosecond) - start_time

        # Golden telemetry emit
        :telemetry.execute(
          [:cyb, :s2, :reserve],
          %{duration: duration_ns, current: current, max_slots: max_slots},
          %{lane: to_string(topic), granted: false}
        )

        # Legacy telemetry
        :telemetry.execute(
          [:cybernetic, :s2, :coordinator, :pressure],
          %{current: current, max_slots: max_slots},
          %{topic: topic}
        )

        OTEL.add_event("backpressure", %{"topic" => topic, "reason" => "max_slots_reached"})
        {:reply, :backpressure, new_state}
      end
    end
  end

=====================================================================
CODE: test/test_helper.exs — the self-lifting gate probe (:81-111)
=====================================================================
# OpenTelemetry spans. The trace-propagation suite carries
# :requires_otel_spans; the gate probes the app's own span wrapper.
# (The raw OpenTelemetry SDK works in this environment; the suite
# goes through Cybernetic.Telemetry.OTEL.with_span/3, whose
# do-block form currently evaluates the block in the caller,
# outside any span — a lib/ defect outside this branch's scope.
# The probe runs in a fresh process so a stale span context in
# this process's dictionary cannot make the wrapper look alive.)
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

=====================================================================
CODE: fn-form call style (publisher.ex, fully-qualified remote call)
=====================================================================
        # context is injected into the AMQP headers so consumers
        # can parent their spans to it.
        Cybernetic.Telemetry.OTEL.with_span(
          "amqp.publish",
          %{exchange: exchange, routing_key: routing_key},
          fn ->
            headers =
              []
              # Phase 1 (IP-31): every publish is stamped with the
              # node's Lamport tick at this single choke point.
              |> Cybernetic.Transport.AMQP.Causality.put_headers()
              |> Cybernetic.Telemetry.OTEL.inject_context()

            Basic.publish(
              channel,

=====================================================================
THE DESIGN DOCUMENT UNDER REVIEW (Q25-DESIGN.md, in full)
=====================================================================
# Q-25 Design — `OTEL.with_span/3` do-block form never spans

Census + design at main `2a5e070` (merge of Q-27). Analysis only; no code changed.
Queue item Q-25 (`amcp-v8a1`), found by backlog branch 5 (test-integrity).

## 0. Headline — the queue wording needs one correction

The defect is real, but narrower than "wrapped code never runs inside a span,
anywhere." `OTEL.with_span/3` has **two** call forms:

- The **fn form** (`with_span(name, attrs, fn -> … end)`) **works** — it invokes
  the function inside the real `OpenTelemetry.Tracer.with_span` macro, and
  Phase 1's seams tests capture its spans by execution (see §4).
- The **do-block form** (`with_span name, attrs do … end`) **never spans the
  work** — the block is evaluated in the caller, before the wrapper is entered.

Of **7 call sites in `lib/`**, exactly **2 use the broken do-block form**
(NonceBloom validation, S2 Coordinator slot reservation) — and those two are
precisely the seams the gated trace-propagation suite exists to verify. The
other 5 (AMQP publish/consume/dispatch) use the fn form and span correctly
today. The fix therefore prices at 2 broken sites, not 7 — but the trap is in
the shared wrapper, so any *future* do-block caller breaks silently too.

A second correction: the gated unit is **one integration suite of 5 tests**
(`test/integration/otel_trace_propagation_test.exs`), not "two S4 tests."

## 1. The wrapper — exact failure mechanism

`lib/cybernetic/telemetry/otel.ex` (221 lines at `2a5e070`):

- Head at **:132** — `def with_span(name, attributes \\ %{}, fun_or_opts \\ [])`.
  It is a plain `def`, not a macro.
- Do-block clause at **:135–145**: matches `opts` when it is a non-empty list,
  pulls `Keyword.get(opts, :do)`, and delegates with
  `with_span(name, attributes, fn -> block end)` (:143).
- Fn clause at **:148**: the real implementation — `Tracer.with_span` (the
  `OpenTelemetry.Tracer` macro, required at :12) with `fun.()` inside, plus
  result tagging (`:result` = success/error/unknown, `:error_reason`) at
  :153–160.

Why the do-block clause cannot work: in Elixir, `foo a, b do body end` passes
`[do: <value of body>]` as the last argument. For a **plain function**, that
argument is *evaluated in the caller before the call is dispatched*. By the
time clause :135 runs, `block` is the body's already-computed return value;
`fn -> block end` (:143) wraps a constant, not the computation. Only a macro
receives the block as unevaluated AST.

The failure is subtler than "no span," and worse for observability:

1. A span **is** emitted for a do-block call — created by the fn clause around
   a no-op — with ~zero duration and a `:result` attribute derived from the
   precomputed value. A dashboard shows `nonce_bloom.validate` spans that
   appear to cost nothing. The tracing is not absent; it is *counterfeit*.
2. Everything inside the block that depends on a current span runs with
   **no current span** (or an unrelated ambient one):
   - `OTEL.add_event/2` calls in the block attach events to nothing.
   - `OTEL.set_attributes/1` calls write attributes to nothing.
   - Nested `with_span` calls parent to nothing — trace trees break.
   - `:otel_tracer.current_span_ctx()` reads return `:undefined`.

Executed proof of the mechanism already runs on every test-suite boot: the
gate probe in `test/test_helper.exs:91–97` runs the do-block form in a fresh
`Task` and checks `:otel_tracer.current_span_ctx() != :undefined` *inside* the
block; it is `:undefined`, so the gate excludes the propagation suite and
prints the reason, naming this defect (`test_helper.exs:103–108`).

## 2. Call-site census (lib/, at `2a5e070`)

| # | Site | Form | Span name | Status |
|---|------|------|-----------|--------|
| 1 | `lib/cybernetic/core/security/nonce_bloom.ex:99` | do-block | `nonce_bloom.validate` | **BROKEN** — body calls `OTEL.add_event` at :104 (`validation_success`) and :108 (`validation_failed`); both events are lost |
| 2 | `lib/cybernetic/vsm/system2/coordinator.ex:121` | do-block | `s2.reserve_slot` | **BROKEN** — body calls `OTEL.set_attributes` at :126 (`coordinator.max_slots` etc.) and `OTEL.add_event` at :154 (`slot_reserved`) and :179 (`backpressure`); all lost |
| 3 | `lib/cybernetic/core/transport/amqp/publisher.ex:100` | fn | `amqp.publish` | works (Phase 1 seam) |
| 4 | `lib/cybernetic/vsm/amqp_consumer.ex:204` | fn | `amqp.consume` | works (Phase 1 seam) |
| 5 | `lib/cybernetic/vsm/amqp_consumer.ex:209` | fn, nested in #4 | `vsm.dispatch` | works (Phase 1 seam) |
| 6 | `lib/cybernetic/vsm/system4/amqp_consumer.ex:243` | fn | `amqp.consume` | works |
| 7 | `lib/cybernetic/vsm/system4/amqp_consumer.ex:248` | fn, nested in #6 | `vsm.dispatch` | works |

Test-side call sites (not production, but they shape the build's test work):
`test/cybernetic/telemetry/span_seams_test.exs:87,124` (fn form — the working
proof harness); `test/cybernetic/vsm/system4/anthropic_integration_test.exs:269`
(do-block); `test/integration/otel_trace_propagation_test.exs` — 9 do-block
call sites (:37, :42, :63, :92, :96, :105, :127, :142, :153), several nested,
reading `:otel_tracer.current_span_ctx()` inside the blocks and asserting
trace-id equality across them.

Adjacent, **not** Q-25 scope: 8 lib sites call the SDK macro
`OpenTelemetry.Tracer.with_span` directly and span correctly —
`vsm/system4/router.ex:28,159`, providers `ollama.ex:34`, `openai.ex:36`,
`together.ex:35`, `vsm/system5/policy_intelligence.ex:98,109,120`,
`vsm/system5/sop_shim.ex`. (The Anthropic provider's direct call is commented
out at `providers/anthropic.ex:91` — a separate wiring question, decision D5.)

## 3. The SDK pipeline behind the wrapper — real, not missing

Fixing the wrapper is sufficient; nothing behind it needs building:

- **Deps present** — `mix.exs:117–122`: `opentelemetry ~> 1.4` (the SDK),
  `opentelemetry_api ~> 1.3`, `opentelemetry_exporter ~> 1.7`,
  `opentelemetry_telemetry`, `opentelemetry_ecto`, `opentelemetry_phoenix`.
  The `:opentelemetry` OTP application starts as a dependency application.
- **Production config is real** — `config/runtime.exs:328–347`: non-test
  environments get `span_processor: :batch`, `traces_exporter: :otlp`, and
  exporter config `otlp_protocol: :grpc`,
  `otlp_endpoint: OTEL_EXPORTER_OTLP_ENDPOINT || "http://localhost:4317"`.
  Collector configs ship in-repo (`config/otel-collector-config.yml`,
  `docker/otel/otel-collector.yaml`).
- **Boot wiring** — `lib/cybernetic/application.ex:22–30` calls
  `Cybernetic.Telemetry.OTEL.setup()` (resource attributes + B3/W3C
  propagators, `otel.ex` `setup/0`), logging and continuing on failure.
- **Test env** — `config/test.exs:26–27` and the test branch of
  `runtime.exs`: `traces_exporter: :none`. Spans are created and recorded but
  discarded unless a test installs an exporter — which is exactly what the
  seams harness does (§4).

One honest boundary: whether a collector is actually listening at the OTLP
endpoint in a given deployment is operations, not code — the batch processor
drops silently when the endpoint is absent. Q-25's scope is that spans are
*created around the work and handed to the configured pipeline*; endpoint
liveness is not verifiable from this repo and is not claimed.

## 4. Evidence the SDK + fn form work (branch 5 and Phase 1)

- **Phase 1 (IP-35)** — `test/cybernetic/telemetry/span_seams_test.exs`:
  a `Collector` GenServer is installed as the exporter
  (`{:otel_exporter_pid, collector}` + processor reconfig + `:opentelemetry`
  restart, :46–68) and the tests capture **real span records**: an
  `amqp.publish` span whose injected context parents the consumer's
  `amqp.consume` span, `vsm.dispatch` as its child (:85–120), an `amqp.retry`
  event landing on the consume span (:122–132), and the `s4.route` span at the
  Router seam (:134+). All of these go through the wrapper's **fn form** or
  the SDK macro directly. This is the executed proof the raw SDK works and
  the template for the build's span-presence proof.
- **Backlog branch 5 (Q-17)** — commit `2763d19` built the
  `:requires_otel_spans` gate on an executed probe of the wrapper itself; its
  commit body and the `test_helper.exs:81–88` comment record the matrix:
  raw SDK works in this environment; the wrapper's do-block form evaluates
  its block outside any span (named there as a lib defect outside branch 5's
  scope — that deferral is Q-25). No separate probe file survives; the probe
  itself is the surviving executed evidence, re-run at every suite boot.

## 5. The gated tests — what they expect

`test/integration/otel_trace_propagation_test.exs`, `@moduletag
:requires_otel_spans` at :11 (also `@moduletag :integration` at :5). Five
tests:

| Line | Test | What it needs from the wrapper |
|------|------|-------------------------------|
| :35 | S1 to S2 trace propagation | nested do-block spans share one trace id; the inner call drives the real `Coordinator.reserve_slot` (site #2) |
| :62 | NonceBloom validation with tracing | drives the real `NonceBloom.validate_message` (site #1) inside spans |
| :90 | end-to-end S1→S2→Security trace flow | both broken sites in one trace |
| :125 | trace context injection and extraction | `inject_context`/`extract_context` round-trip under a live span |
| :151 | telemetry integration with spans | spans coexist with `:telemetry` events |

The gate in `test/test_helper.exs:81–111` is **self-lifting**: it excludes the
suite only while its probe of the wrapper fails. Fix the wrapper and the
probe passes — the suite un-gates with **no test_helper edit**, the same
shape Q-24's closure had (there the gate was deleted; here the gate is a
behaviour probe, and leaving it in place keeps a tripwire — decision D4).

## 6. Options, priced

### Option A — convert `with_span/3` to a macro (RECOMMENDED)
`defmacro with_span(name, attributes \\ %{}, fun_or_opts \\ [])` in
`otel.ex`: a do-block arrives as unevaluated AST in `[do: ast]`; the macro
wraps it — `fn -> unquote(ast) end` — and forwards to the existing fn
implementation, renamed private (`do_with_span/3`). An fn argument forwards
unchanged. Result tagging, span kind, and attributes logic are reused
verbatim.
- **Files:** 1 lib file (`lib/cybernetic/telemetry/otel.ex`, ~35 lines
  changed). **Call-site rewrites: 0** — all 7 lib sites and every test site
  keep their exact syntax.
- Kills the trap for future callers: the do-block form becomes correct by
  construction, which is the only option that does.
- Risks, named: macro AST opacity is fine for both broken bodies (the
  NonceBloom `with/else` chain, the Coordinator's long `handle_call` body —
  both are ordinary expressions); callers must `require` the module instead
  of only `alias` — sites #1/#2 currently `alias` it
  (`nonce_bloom.ex:9`, `coordinator.ex:7`), so the build touches those two
  files' headers (alias → require/import line), a 1-line change each, counted
  here rather than discovered mid-build. The fn-form sites call through
  fully-qualified or alias names too — a macro invoked via a remote call
  requires the module be required in the caller; the publisher/consumer
  sites use the fully-qualified `Cybernetic.Telemetry.OTEL.with_span(...)`
  form, which for a macro needs `require Cybernetic.Telemetry.OTEL` in those
  modules as well. **Total header touches: up to 5 files, 1 line each**
  (nonce_bloom, coordinator, publisher, both amqp_consumers). The build must
  grep-verify every call site compiles against the macro — the compiler
  fails loud on any miss, so this risk is self-checking.

### Option B — keep the function; migrate the broken call sites to fn form; delete the do-block clause
Wrap site #1 and #2 bodies in `fn -> … end`, migrate the gated suite's 9
do-block sites and the anthropic test's 1 site the same way, and delete
clause :135–145 so a future do-block call hits the `is_function` guard and
fails loud (FunctionClauseError) instead of silently not spanning.
- **Files:** 2 lib files with large re-indented diffs (the Coordinator body
  is ~70 lines inside a `handle_call`), 2 test files (~10 sites), `otel.ex`
  (clause deletion + @doc correction at :129–131, which currently advertises
  "supports both function and do block syntax").
- Leaves the API permanently one form poorer than its own documentation and
  Phase 1's house-API decision (`PHASE-1-DESIGN.md`: OTEL is the house
  tracing API); every future author must know the do-form is forbidden —
  enforced only by a crash.

### Option C — delete the wrapper at the broken sites; call the SDK macro directly
Rewrite sites #1/#2 to `OpenTelemetry.Tracer.with_span` (the Router/provider
pattern), keep the wrapper for the 5 fn sites.
- **Files:** 2 lib files. Cheapest diff today.
- Worst drift: two tracing idioms in the codebase indefinitely; the migrated
  sites lose the wrapper's result tagging (`:result`/`:error_reason`) unless
  re-implemented inline; the do-block trap remains armed in the wrapper for
  the next caller. Rejected on the same reasoning Phase 1 used to delete the
  phantom Tracing module rather than leave a parallel seam.

## 7. Recommendation

**Option A.** The defect lives in the wrapper's kind (function vs macro), so
the fix belongs in the wrapper. It is the only option with zero call-site
rewrites, the only one that makes the documented API true, and its one real
risk (require-lines at call sites) is compiler-checked. Options B and C both
leave a way to write plausible-looking tracing code that does not trace.

## 8. Build shape (Option A)

Files:
- `lib/cybernetic/telemetry/otel.ex` — macro + private impl (only lib logic).
- 1-line header touches (require) in up to: `nonce_bloom.ex`,
  `coordinator.ex`, `core/transport/amqp/publisher.ex`,
  `vsm/amqp_consumer.ex`, `vsm/system4/amqp_consumer.ex` — only where the
  compiler demands; the build reports exactly which.
- New test file `test/cybernetic/telemetry/otel_with_span_test.exs`
  (span-presence proof, §9). No edits to the gated suite or `test_helper`.

## 9. Test plan — executed span-presence proof, no mocks

Reuse the `SpanSeamsTest.Collector` pattern verbatim (pid exporter +
`:opentelemetry` restart + restore on exit). The tracer is never mocked;
spans are captured as real span records from the SDK.

1. **Do-block context proof** — inside `OTEL.with_span "probe" do … end`,
   `:otel_tracer.current_span_ctx()` is not `:undefined`; a nested do-block
   span is captured with the outer span as parent and the same trace id.
2. **Site #1 proof** — call the real `NonceBloom.validate_message/1` on a
   valid message; a captured span named `nonce_bloom.validate` carries the
   `validation_success` **event on that span record** and non-trivial
   duration. (On the pristine tree this test is red in a specific way: a
   hollow span may be captured, but the event is not on it — the bar states
   the event + parenting assertions, not mere span existence.)
3. **Site #2 proof** — drive the real `Coordinator.reserve_slot/1`; the
   captured `s2.reserve_slot` span carries the `coordinator.*` attributes
   and the `slot_reserved` event.
4. **Fn-form regression** — `span_seams_test.exs` passes unchanged (the
   macro must not break the 5 working sites or the Phase 1 parenting chain).
5. **Acceptance / un-gating** — with the fix, the `test_helper` gate probe
   passes (no `:requires_otel_spans` exclusion printed) and
   `mix test --include integration test/integration/otel_trace_propagation_test.exs`
   runs all 5 tests green. No test file is edited to achieve this.
6. **Mutation bar** — reverting the macro to the current function (in the
   build copy) makes tests 1–3 fail and the gate probe exclude the suite
   again. This proves the new tests measure the wrapper, not the harness.
7. Full suite vs the 23-name environment baseline; BOOT_OK soak
   (`boot_check.exs`, `mix run --no-start`).

## 10. Decisions for Jay

- **D1 — Fix shape.** Macro conversion (A) vs call-site migration (B) vs
  SDK-direct at the broken sites (C). **Recommend A.**
- **D2 — One public form.** The macro accepts both the do-block and the fn
  form (fn args forwarded to the private impl), so no existing call site
  changes shape. **Recommend yes** (a name/arity cannot be both a function
  and a macro; splitting forms across two names would recreate the
  two-idiom problem).
- **D3 — Result tagging preserved exactly** (`:result` success/error/unknown
  + `:error_reason` on the span). **Recommend preserve** — dashboards and
  the seams tests' expectations build on the current attribute shape.
- **D4 — The test_helper gate stays.** It is a behaviour probe that lifts
  itself once the wrapper works, and remains as a tripwire if the wrapper
  ever regresses. **Recommend leave untouched** ( contrast Q-24, where the
  gate was a static tag and was deleted).
- **D5 — Anthropic provider's commented-out span**
  (`providers/anthropic.ex:91`) is **out of scope**: it is the SDK-direct
  idiom, not this wrapper, and enabling it is a separate wiring ruling.
  **Recommend out.**
- **D6 — Hollow historical spans.** Production has been emitting ~0-duration
  `nonce_bloom.validate` / `s2.reserve_slot` spans with no events. They are
  ephemeral telemetry; no backfill or correction is possible or needed.
  **Recommend note-only** (this document is the note).

## 11. Must-NOT list

- No call site left silently unspanned: after the build, all 7 lib sites are
  proven spanned **by name** — the 5 fn sites by the unchanged seams tests,
  the 2 do-block sites by the new Collector proofs (§9.2–9.3).
- No mocking the tracer or asserting "the wrapper was invoked" — the proof
  is captured span records with events/attributes/parenting on them.
- No un-gating by editing the gate, the tag, or the gated suite. The suite
  un-gates because the probe passes, or Q-25 is not closed.
- No behaviour change at the 5 working fn sites beyond what the macro
  conversion mechanically requires (require-lines); their span names,
  attributes, and parenting are pinned by the existing seams tests.
- No scope creep into the direct-SDK sites (§2) or the Anthropic comment
  (D5).

## 12. Build bars (summary)

1. Reproduction-red on pristine `2a5e070`: §9 tests 1–3 fail (event/parenting
   assertions), gate probe excludes the propagation suite.
2. §9 tests 1–4 green on the branch; seams suite byte-unchanged and green.
3. Acceptance (§9.5): gate lifts with zero test-helper/gated-suite edits;
   all 5 propagation tests pass under `--include integration`.
4. Mutation bar (§9.6) trips as specified.
5. Full suite: no names outside the 23-name environment baseline; BOOT_OK.
6. Diff audit: lib logic confined to `otel.ex`; any other lib file touched
   is a 1-line require header, enumerated in the build report.
