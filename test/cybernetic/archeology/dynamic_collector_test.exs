defmodule Cybernetic.Archeology.DynamicCollectorTest do
  use ExUnit.Case, async: false
  alias Cybernetic.Archeology.DynamicCollector

  doctest Cybernetic.Archeology.DynamicCollector

  describe "start_link/1" do
    test "starts the collector with default options" do
      assert {:ok, pid} = DynamicCollector.start_link([])
      assert is_pid(pid)
      assert Process.alive?(pid)
      DynamicCollector.stop()
    end

    test "starts the collector with custom max_traces" do
      assert {:ok, pid} = DynamicCollector.start_link(max_traces: 100)
      assert is_pid(pid)
      DynamicCollector.stop()
    end
  end

  describe "get_traces/0" do
    test "returns empty list when no traces collected" do
      {:ok, _pid} = DynamicCollector.start_link([])

      assert [] = DynamicCollector.get_traces()

      DynamicCollector.stop()
    end

    test "returns traces grouped by trace_id" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "test_operation"},
        fn ->
          {:ok, %{}}
        end
      )

      # Small delay to allow span to be processed
      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert is_list(traces)
      assert not Enum.empty?(traces)

      # Check trace structure
      trace = List.first(traces)
      assert Map.has_key?(trace, :trace_id)
      assert Map.has_key?(trace, :spans)
      assert Map.has_key?(trace, :span_count)
      assert is_list(trace.spans)
      assert trace.span_count == length(trace.spans)

      DynamicCollector.stop()
    end
  end

  describe "export_traces/1" do
    test "exports traces to JSON file" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s2, operation: "test_coordination"},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      output_file = "test-dynamic-traces.json"

      assert :ok = DynamicCollector.export_traces(output_file)
      assert File.exists?(output_file)

      # Verify JSON structure
      {:ok, json} = File.read(output_file)
      assert {:ok, data} = Jason.decode(json)

      assert Map.has_key?(data, "summary")
      assert Map.has_key?(data, "traces")
      assert is_list(data["traces"])

      # Cleanup
      File.rm!(output_file)
      DynamicCollector.stop()
    end
  end

  describe "stop_and_export/1" do
    test "stops collector and exports traces" do
      {:ok, pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s3, operation: "test_control"},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      output_file = "test-stop-export.json"

      assert :ok = DynamicCollector.stop_and_export(output_file)
      assert File.exists?(output_file)

      # Verify process is stopped
      refute Process.alive?(pid)

      # Cleanup
      File.rm!(output_file)
    end
  end

  describe "memory management" do
    test "evicts old traces when max_traces exceeded" do
      max_traces = 5
      {:ok, _pid} = DynamicCollector.start_link(max_traces: max_traces)

      # Generate more traces than max_traces
      Enum.each(1..(max_traces + 3), fn i ->
        :telemetry.span(
          [:cybernetic, :archeology, :span],
          %{system: :s1, operation: "operation_#{i}"},
          fn ->
            Process.sleep(1)
            {:ok, %{}}
          end
        )

        Process.sleep(10)
      end)

      # Wait for processing
      Process.sleep(100)

      traces = DynamicCollector.get_traces()

      # Should not exceed max_traces
      assert length(traces) <= max_traces

      DynamicCollector.stop()
    end
  end

  describe "trace ID extraction" do
    test "extracts trace_id from OpenTelemetry context when available" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit span with OTEL context
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "otel_test"},
        fn ->
          # OTEL trace_id should be extracted
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert not Enum.empty?(traces)

      trace = List.first(traces)
      assert is_binary(trace.trace_id)
      # 16 bytes * 2 (hex)
      assert String.length(trace.trace_id) == 32

      DynamicCollector.stop()
    end

    test "generates fallback trace_id when OTEL context unavailable" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit span without OTEL context (in test environment)
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s2, operation: "fallback_test"},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert not Enum.empty?(traces)

      trace = List.first(traces)
      assert is_binary(trace.trace_id)

      DynamicCollector.stop()
    end
  end

  describe "telemetry contract (Q-32/Q-33)" do
    test "records attribution from string-form caller_info metadata (Gate 2)" do
      {:ok, _pid} = DynamicCollector.start_link([])

      caller_info =
        {Atom.to_string(Cybernetic.VSM.System1.MessageHandler), Atom.to_string(:handle_message),
         3, "lib/cybernetic/vsm/system1/message_handler.ex", 11}

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "caller_info_test", caller_info: caller_info},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      span = traces |> Enum.flat_map(& &1.spans) |> List.first()

      assert span.module == "Elixir.Cybernetic.VSM.System1.MessageHandler"
      assert span.function == "handle_message"
      assert span.arity == 3

      DynamicCollector.stop()
    end

    test "stop/0 detaches all collector telemetry handlers (Gate 3)" do
      {:ok, _pid} = DynamicCollector.start_link([])

      DynamicCollector.stop()

      assert :telemetry.list_handlers([:cybernetic, :archeology, :span, :start]) == []
      assert :telemetry.list_handlers([:cybernetic, :archeology, :span, :stop]) == []
      assert :telemetry.list_handlers([:cybernetic, :archeology, :span, :exception]) == []
      assert :telemetry.list_handlers([:cyb, :amqp, :publish]) == []
      assert :telemetry.list_handlers([:cyb, :amqp, :consume]) == []
      assert :telemetry.list_handlers([:cybernetic, :edge, :endpoint, :stop]) == []
    end

    test "restart under the same name records spans again (Gate 3)" do
      {:ok, _pid} = DynamicCollector.start_link([])
      DynamicCollector.stop()

      {:ok, _pid} = DynamicCollector.start_link([])

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "restart_test"},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      assert not Enum.empty?(DynamicCollector.get_traces())

      DynamicCollector.stop()
    end

    test "span emitted while no collector is registered is dropped without raising (Gate 3)" do
      # No collector is started in this test; any persisted handler
      # must drop the span silently rather than raise in the emitter.
      assert :ok =
               :telemetry.span(
                 [:cybernetic, :archeology, :span],
                 %{system: :s1, operation: "unregistered_test"},
                 fn ->
                   {:ok, %{}}
                 end
               )
    end

    test "exception span is recorded, raise propagates, export succeeds (Gate 4)" do
      {:ok, _pid} = DynamicCollector.start_link([])

      assert_raise RuntimeError, "boom", fn ->
        :telemetry.span(
          [:cybernetic, :archeology, :span],
          %{system: :s1, operation: "exception_test"},
          fn -> raise "boom" end
        )
      end

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      span = traces |> Enum.flat_map(& &1.spans) |> List.first()

      assert span != nil
      assert Map.get(span.metadata, :kind) == :error
      assert is_binary(Map.get(span.metadata, :reason))
      refute Map.has_key?(span.metadata, :stacktrace)
      refute Map.has_key?(span.metadata, :telemetry_span_context)

      output_file = "test-exception-export.json"
      assert :ok = DynamicCollector.export_traces(output_file)
      {:ok, json} = File.read(output_file)
      assert {:ok, _decoded} = Jason.decode(json)
      File.rm!(output_file)

      DynamicCollector.stop()
    end

    test "duration is microseconds and nested spans order parent before child (Gate 5)" do
      {:ok, _pid} = DynamicCollector.start_link([])

      trace_id = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "outer", trace_id: trace_id},
        fn ->
          Process.sleep(5)

          :telemetry.span(
            [:cybernetic, :archeology, :span],
            %{system: :s1, operation: "inner", trace_id: trace_id},
            fn ->
              {:ok, %{}}
            end
          )

          {:ok, %{}}
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert length(traces) == 1

      trace = List.first(traces)
      assert trace.span_count == 2

      [outer, inner] = trace.spans
      assert Map.get(outer.metadata, :operation) == "outer"
      assert Map.get(inner.metadata, :operation) == "inner"
      assert outer.timestamp <= inner.timestamp
      assert outer.duration_us >= 4_000 and outer.duration_us < 50_000

      DynamicCollector.stop()
    end
  end

  describe "span structure" do
    test "spans have correct structure" do
      {:ok, _pid} = DynamicCollector.start_link([])

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "structure_test"},
        fn ->
          {:ok, %{}}
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      trace = List.first(traces)
      span = List.first(trace.spans)

      # Required fields
      assert Map.has_key?(span, :trace_id)
      assert Map.has_key?(span, :span_id)
      assert Map.has_key?(span, :module)
      assert Map.has_key?(span, :function)
      assert Map.has_key?(span, :arity)
      assert Map.has_key?(span, :timestamp)
      assert Map.has_key?(span, :metadata)

      # Verify types
      assert is_binary(span.trace_id)
      assert is_binary(span.span_id)
      assert is_binary(span.module)
      assert is_binary(span.function)
      assert is_integer(span.arity)
      assert is_integer(span.timestamp)

      DynamicCollector.stop()
    end
  end
end
