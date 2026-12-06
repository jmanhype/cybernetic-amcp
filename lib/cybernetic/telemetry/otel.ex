defmodule Cybernetic.Telemetry.OTEL do
  @moduledoc """
  OpenTelemetry configuration and helper functions for distributed tracing.

  Provides:
  - Resource attributes (service.name, version, env)
  - B3/W3C propagation
  - Span helpers with context propagation
  - AMQP header injection/extraction

  ## Span helper: `with_span/3` is a macro

  `with_span/3` accepts a function or a do-block and runs the
  wrapped work inside the span it creates. It is a macro (Q-25):
  a do-block reaches a plain function as its already-computed
  value, so only a macro receives the block unevaluated and can
  run it inside the span. Callers must
  `require Cybernetic.Telemetry.OTEL` to invoke it.

  The macro forwards to `do_with_span/3`, a public runtime helper
  marked `@doc false`. It is exported — not private — because
  macro expansions execute in caller modules, which cannot call a
  private function. It is safe to call directly (it is exactly the
  function form's implementation), and it is the correct route for
  any caller that needs a runtime function: after Q-25,
  `with_span` exists only as a macro, so capturing it
  (`&with_span/3`), passing it as a fun, or invoking it through
  `apply/3` fails loudly instead of spanning.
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
  Whether trace export is wired to a collector.

  Export is endpoint-driven (config/runtime.exs): the
  OTLP exporter is configured only when
  `OTEL_EXPORTER_OTLP_ENDPOINT` is set in the
  deployment's environment; otherwise the SDK's
  `traces_exporter` is `:none` and spans are dropped
  quietly — boot and span sites behave identically
  either way, nothing retries a collector that was
  never configured. A live export therefore needs
  exactly one thing from the deployment: a collector
  listening at the configured endpoint.
  """
  @spec export_configured?() :: boolean()
  def export_configured? do
    case Application.get_env(:opentelemetry, :traces_exporter, :none) do
      :none -> false
      nil -> false
      _exporter -> true
    end
  end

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
  Start a new span with attributes and run the wrapped work
  inside it, returning the work's value verbatim.

  Exactly three forms are supported:

      with_span(name, attrs, fn -> ... end)
      with_span(name, attrs, do: ...)
      with_span(name, do: ...)

  A bare two-argument call (`with_span(name, attrs)`) is not a
  supported form and raises at compile time: at expansion time
  the second argument cannot be told apart from a function, and
  guessing would silently mis-bind (Q-25, D2/RP3).

  This is a macro; callers must `require Cybernetic.Telemetry.OTEL`.
  All forms forward to `do_with_span/3`.
  """
  defmacro with_span(name, attributes \\ %{}, fun_or_opts \\ []) do
    cond do
      # Do-block, 2-arity: with_span(name, do: block) — under the
      # defaults head the keyword lands in the attributes position.
      match?([do: _block], attributes) and fun_or_opts == [] ->
        [do: block] = attributes
        fun_ast = quote do: fn -> unquote(block) end

        quote do
          Cybernetic.Telemetry.OTEL.do_with_span(unquote(name), %{}, unquote(fun_ast))
        end

      # Do-block, 3-arity: with_span(name, attrs, do: block). A
      # do-block always reaches a macro as a literal keyword list,
      # so dispatch is on that literal shape.
      is_list(fun_or_opts) and Keyword.keyword?(fun_or_opts) and
          Keyword.has_key?(fun_or_opts, :do) ->
        block = Keyword.fetch!(fun_or_opts, :do)
        fun_ast = quote do: fn -> unquote(block) end

        quote do
          Cybernetic.Telemetry.OTEL.do_with_span(
            unquote(name),
            unquote(attributes),
            unquote(fun_ast)
          )
        end

      # Bare forms — with_span(name) or with_span(name, attrs):
      # there is no work to run inside a span. Loud compile error
      # rather than a guessed binding (Q-25, RP3).
      fun_or_opts == [] ->
        raise ArgumentError,
              "Cybernetic.Telemetry.OTEL.with_span called without work to span; " <>
                "supported forms are with_span(name, attrs, fn -> ... end), " <>
                "with_span(name, attrs, do: ...) and with_span(name, do: ...)"

      # Function form, or a non-literal third argument: forwarded
      # unchanged. do_with_span/3's is_function/1 guard preserves
      # the loud runtime failure for junk arguments.
      true ->
        quote do
          Cybernetic.Telemetry.OTEL.do_with_span(
            unquote(name),
            unquote(attributes),
            unquote(fun_or_opts)
          )
        end
    end
  end

  @doc false
  # Runtime implementation behind the with_span/3 macro. Public
  # because macro expansions execute in caller modules (see the
  # moduledoc); safe to call directly with a function.
  def do_with_span(name, attributes, fun) when is_function(fun) do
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
