defmodule Cybernetic.Integration.OTELTracePropagationTest do
  use ExUnit.Case
  alias Cybernetic.Telemetry.OTEL
  require Cybernetic.Telemetry.OTEL

  @moduletag :integration

  # Gated by :requires_otel_spans, consumed in test_helper.exs via
  # a probe of Cybernetic.Telemetry.OTEL.with_span/3: the probe is
  # a regression guard for the wrapper (Q-25 made with_span/3 a
  # macro; before that, its do-block form did not wrap its block
  # in a span). The raw OpenTelemetry SDK itself works in this
  # environment.
  @moduletag :requires_otel_spans
  alias Cybernetic.Core.Security.NonceBloom
  alias Cybernetic.VSM.System2.Coordinator

  @moduledoc """
  Integration test for OpenTelemetry trace propagation across system boundaries.
  Tests that traces flow from S1 → S2 → AMQP with proper context propagation.
  """

  setup do
    # Ensure OTEL is configured
    OTEL.setup()

    # The S2 Coordinator does not boot in the minimal test tree;
    # start it under the test supervisor for the reserve_slot calls
    # (same pattern as otel_with_span_test.exs / coordinator_test.exs).
    if Process.whereis(Coordinator) == nil do
      start_supervised!(Coordinator)
    end

    # Clear any existing spans for clean test state
    # Note: force_flush/0 is not available in all otel_batch_processor versions
    try do
      :otel_batch_processor.force_flush()
    rescue
      UndefinedFunctionError -> :ok
    end

    :ok
  end

  test "S1 to S2 trace propagation", context do
    # Create a root span simulating S1 operation
    OTEL.with_span "s1.operation", %{"operation" => "test_coordination"} do
      parent_span_ctx = :otel_tracer.current_span_ctx()
      parent_trace_id = :otel_span.trace_id(parent_span_ctx)

      # Simulate coordination request that flows to S2
      OTEL.with_span "s1.coordinate_request", %{"target" => "s2"} do
        # Reserve a slot through S2 Coordinator (this creates s2.reserve_slot span)
        result = Coordinator.reserve_slot("test_topic")

        # Verify the operation succeeded
        assert result == :ok

        # Get current span context to verify trace propagation
        current_span_ctx = :otel_tracer.current_span_ctx()
        current_trace_id = :otel_span.trace_id(current_span_ctx)

        # Trace ID should be the same across S1 and S2 operations
        assert current_trace_id == parent_trace_id
      end
    end

    # Clean up the slot
    Coordinator.release_slot("test_topic")
  end

  test "NonceBloom validation with tracing", context do
    OTEL.with_span "test.nonce_validation", %{"component" => "security"} do
      parent_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()

      # Create a test message
      test_message = %{
        "data" => "test_payload",
        "source" => "integration_test"
      }

      # Build the secured message as a remote sender would (see
      # build_secured_message/1 below)
      enriched = build_secured_message(test_message)

      # Validate the enriched message (this creates nonce_bloom.validate span)
      case NonceBloom.validate_message(enriched) do
        {:ok, validated} ->
          assert validated["data"] == "test_payload"

          # Verify trace context is maintained
          current_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()
          assert current_trace_id == parent_trace_id

        {:error, reason} ->
          flunk("Message validation failed: #{inspect(reason)}")
      end
    end
  end

  test "end-to-end S1→S2→Security trace flow", context do
    # Root span simulating external request
    OTEL.with_span "external.request", %{"source" => "api", "endpoint" => "/coordinate"} do
      root_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()

      # S1 processing
      OTEL.with_span "s1.process_request", %{"operation" => "coordinate"} do
        s1_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()
        assert s1_trace_id == root_trace_id

        # Create and secure message (as a remote sender would; see
        # build_secured_message/1 below)
        message = %{"operation" => "coordinate", "topic" => "test_flow"}
        secured_message = build_secured_message(message)

        # S2 coordination
        OTEL.with_span "s1.request_coordination", %{"target" => "s2"} do
          # Reserve slot (creates s2.reserve_slot span internally)
          slot_result = Coordinator.reserve_slot("test_flow")
          assert slot_result == :ok

          # Validate the secured message (creates nonce_bloom.validate span)
          validation_result = NonceBloom.validate_message(secured_message)
          assert {:ok, _} = validation_result

          # Verify trace propagation maintained throughout
          final_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()
          assert final_trace_id == root_trace_id
        end
      end
    end

    # Clean up
    Coordinator.release_slot("test_flow")
  end

  test "trace context injection and extraction", context do
    # Test that we can manually inject and extract trace context
    OTEL.with_span "test.context_propagation", %{"test" => "manual"} do
      # Get current context
      context = :otel_ctx.get_current()

      # Inject into headers (simulating AMQP headers)
      headers = OTEL.inject_context([])

      # Verify headers contain trace context
      assert is_list(headers)

      assert Enum.any?(headers, fn {key, _type, _value} ->
               to_string(key) in ["traceparent", "tracestate", "x-trace-id"]
             end)

      # Extract context from headers in a new span
      OTEL.with_span "test.extracted_context", %{"extracted" => true} do
        extracted_context = OTEL.extract_context(headers)

        # Context should contain trace information
        assert extracted_context != :undefined
      end
    end
  end

  test "telemetry integration with spans", context do
    # Test that our telemetry events work within span context
    OTEL.with_span "test.telemetry_integration", %{"component" => "telemetry"} do
      trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()

      # Reserve a slot to trigger telemetry events
      result = Coordinator.reserve_slot("telemetry_test")
      assert result == :ok

      # The telemetry event should be emitted within our span context
      # We can't directly assert on the telemetry events here, but the span
      # should capture the coordinator operation

      # Verify we're still in the same trace
      current_trace_id = :otel_tracer.current_span_ctx() |> :otel_span.trace_id()
      assert current_trace_id == trace_id

      # Clean up
      Coordinator.release_slot("telemetry_test")
    end
  end

  # Hand-build a secured message WITHOUT tracking its nonce.
  #
  # NonceBloom.enrich_message/2 tracks the nonce it mints in this
  # node's own NonceBloom, so validating an enriched message on the
  # same node is a replay by construction. The flow this suite
  # models is two-party — a sender enriches, a *different* receiver
  # validates — so, like the NonceBloom unit suite
  # (nonce_bloom_test.exs), the envelope is built by hand with a
  # fresh, untracked nonce and a locally computed signature.
  defp build_secured_message(payload) do
    nonce = NonceBloom.generate_nonce()
    timestamp = System.system_time(:millisecond)

    Map.merge(payload, %{
      "_nonce" => nonce,
      "_timestamp" => timestamp,
      "_site" => node(),
      "_signature" => test_signature(payload, nonce, timestamp)
    })
  end

  # Mirror of the signing recipe in nonce_bloom_test.exs: HMAC-SHA256
  # over the canonical field string, keyed by the configured secret.
  defp test_signature(payload, nonce, timestamp) do
    secret =
      Application.get_env(:cybernetic, :security)[:hmac_secret] ||
        System.get_env("CYBERNETIC_HMAC_SECRET") ||
        "default-insecure-key-change-in-production"

    data =
      [
        nonce,
        timestamp,
        node(),
        # exchange
        "",
        # routing_key
        "",
        # content_type
        "application/json",
        Jason.encode!(payload)
      ]
      |> Enum.join("|")

    :crypto.mac(:hmac, :sha256, secret, data) |> Base.encode16(case: :lower)
  end
end
