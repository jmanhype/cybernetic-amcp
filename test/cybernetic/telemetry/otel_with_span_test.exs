defmodule Cybernetic.Telemetry.OTELWithSpanTest do
  @moduledoc """
  Q-25 proof tests: the do-block form of `Cybernetic.Telemetry.OTEL.with_span/3`
  must run its block INSIDE the span it creates.

  Same harness pattern as SpanSeamsTest: the test env configures
  the OTel SDK with `traces_exporter: :none`, so this module
  temporarily reconfigures the SDK with a pid exporter to a
  collector process, restarts :opentelemetry, and restores the
  stock config on exit. All assertions are on captured span
  records — the tracer is never mocked, and no assertion rests on
  span duration.
  """
  use ExUnit.Case, async: false

  require Record

  Record.defrecord(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  require Cybernetic.Telemetry.OTEL

  alias Cybernetic.Core.Security.NonceBloom
  alias Cybernetic.Telemetry.OTEL
  alias Cybernetic.VSM.System2.Coordinator
  alias Cybernetic.VSM.System4.AMQPConsumer, as: System4Consumer

  defmodule Collector do
    @moduledoc false
    use GenServer

    def start_link(_arg), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)
    def spans, do: GenServer.call(__MODULE__, :spans)
    def clear, do: GenServer.call(__MODULE__, :clear)

    @impl true
    def init(state), do: {:ok, state}

    @impl true
    def handle_call(:spans, _from, state), do: {:reply, Enum.reverse(state), state}
    def handle_call(:clear, _from, _state), do: {:reply, :ok, []}

    @impl true
    def handle_info({:span, span}, state), do: {:noreply, [span | state]}
    def handle_info(_other, state), do: {:noreply, state}
  end

  setup_all do
    {:ok, collector} = Collector.start_link([])

    Application.put_env(:opentelemetry, :traces_exporter, {:otel_exporter_pid, collector})

    Application.put_env(:opentelemetry, :processors, [
      {:otel_batch_processor, %{scheduled_delay_ms: 50}}
    ])

    restart_opentelemetry()

    on_exit(fn ->
      Application.put_env(:opentelemetry, :traces_exporter, :none)
      Application.delete_env(:opentelemetry, :processors)
      restart_opentelemetry()
      if Process.alive?(collector), do: GenServer.stop(collector)
    end)

    :ok
  end

  setup do
    Collector.clear()

    # The S2 Coordinator does not boot in the minimal test tree;
    # start it under the test supervisor for the reserve_slot drive
    # (same pattern as NonceBloomTest's NonceBloom handling).
    if Process.whereis(Coordinator) == nil do
      start_supervised!(Coordinator)
    end

    :ok
  end

  defp restart_opentelemetry do
    case Application.stop(:opentelemetry) do
      :ok -> :ok
      {:error, _} -> :ok
    end

    {:ok, _apps} = Application.ensure_all_started(:opentelemetry)
    :ok
  end

  # §6.1 — do-block context proof (2-arity and 3-arity forms)
  test "do-block runs inside its span: current context is set and nested spans parent" do
    inner_ctx =
      OTEL.with_span "probe.outer" do
        OTEL.with_span "probe.inner", %{"probe" => "inner"} do
          :otel_tracer.current_span_ctx()
        end
      end

    assert inner_ctx != :undefined

    [outer_span] = wait_for_spans("probe.outer", 1)
    [inner_span] = wait_for_spans("probe.inner", 1)

    assert span(inner_span, :trace_id) == span(outer_span, :trace_id)
    assert span(inner_span, :parent_span_id) == span(outer_span, :span_id)
  end

  test "3-arity do-block runs inside its span" do
    ctx =
      OTEL.with_span "probe.three_arity", %{"probe" => "three"} do
        :otel_tracer.current_span_ctx()
      end

    assert ctx != :undefined
    [probe_span] = wait_for_spans("probe.three_arity", 1)
    assert span(probe_span, :trace_id) != 0
  end

  # §6.2 — site #1: NonceBloom validation event lands on the validate span
  test "NonceBloom.validate_message emits validation_success on the nonce_bloom.validate span" do
    # Build the enriched message manually, without tracking the
    # nonce: enrich_message/2 tracks its own nonce, so an
    # enrich->validate round trip on one node is a replay by
    # construction (the established NonceBloomTest pattern).
    payload = %{"data" => "q25_probe", "source" => "otel_test"}
    nonce = NonceBloom.generate_nonce()
    timestamp = System.system_time(:millisecond)

    message =
      Map.merge(payload, %{
        "_nonce" => nonce,
        "_timestamp" => timestamp,
        "_site" => node(),
        "_signature" => test_signature(payload, nonce, timestamp)
      })

    assert {:ok, validated} = NonceBloom.validate_message(message)
    assert validated["data"] == "q25_probe"

    [validate_span] = wait_for_spans("nonce_bloom.validate", 1)
    assert "validation_success" in collect_strings(span(validate_span, :events))
  end

  # §6.3 — site #2: Coordinator slot reservation span carries its
  # attributes and event. Server-side span existence is what is
  # claimed; no caller-side parenting is asserted (GenServer.call
  # carries no otel context).
  test "Coordinator.reserve_slot emits s2.reserve_slot span with attributes and slot_reserved event" do
    topic = "q25_otel_probe_topic"

    assert :ok = Coordinator.reserve_slot(topic)

    [reserve_span] = wait_for_spans("s2.reserve_slot", 1)
    attrs = attrs_map(span(reserve_span, :attributes))
    assert Map.get(attrs, "coordinator.topic") == topic
    assert "slot_reserved" in collect_strings(span(reserve_span, :events))

    Coordinator.release_slot(topic)
  end

  # §6.4 — sites #6/#7: the System4 consumer's own drive. Name
  # matching cannot distinguish its amqp.consume / vsm.dispatch
  # spans from the VSM consumer's identically-named pair; driving
  # this module in isolation is the discriminator.
  test "System4 AMQPConsumer drive emits its consume span with dispatch as child" do
    message = %{"operation" => "span_probe", "payload" => %{"probe" => "q25"}}
    payload = Jason.encode!(message)
    meta = %{routing_key: "s4.span_probe", headers: []}

    assert :ack = System4Consumer.process_delivery(message, payload, meta)

    [consume_span] = wait_for_spans("amqp.consume", 1)
    [dispatch_span] = wait_for_spans("vsm.dispatch", 1)

    assert span(dispatch_span, :trace_id) == span(consume_span, :trace_id)
    assert span(dispatch_span, :parent_span_id) == span(consume_span, :span_id)

    dispatch_attrs = attrs_map(span(dispatch_span, :attributes))
    assert Map.get(dispatch_attrs, :system) == :system4
  end

  # §6.6 — compatibility spot-checks (§4.2, §4.4)
  test "a nil-returning do-block returns nil, not a fabricated :ok" do
    result = OTEL.with_span("probe.nil", %{}, do: nil)

    assert result == nil
  end

  test "a raising do-block re-raises the same error to the caller" do
    assert_raise RuntimeError, "q25 boom", fn ->
      OTEL.with_span "probe.raise", %{} do
        raise "q25 boom"
      end
    end
  end

  # ========== helpers ==========

  # Mirrors NonceBloomTest's signature helper: HMAC over the
  # canonical string with the configured (or default) secret.
  defp test_signature(payload, nonce, timestamp) do
    secret =
      Application.get_env(:cybernetic, :security)[:hmac_secret] ||
        System.get_env("CYBERNETIC_HMAC_SECRET") ||
        "default-insecure-key-change-in-production"

    data =
      [nonce, timestamp, node(), "", "", "application/json", Jason.encode!(payload)]
      |> Enum.join("|")

    :crypto.mac(:hmac, :sha256, secret, data) |> Base.encode16(case: :lower)
  end

  defp wait_for_spans(name, count, attempts \\ 100) do
    spans =
      Collector.spans()
      |> Enum.filter(&(span(&1, :name) == name))

    cond do
      length(spans) >= count ->
        Enum.take(spans, count)

      attempts <= 0 ->
        flunk("expected #{count} span(s) named #{name}, got: #{inspect(Collector.spans())}")

      true ->
        Process.sleep(20)
        wait_for_spans(name, count, attempts - 1)
    end
  end

  defp attrs_map(attrs) when is_map(attrs), do: attrs

  defp attrs_map(attrs) when is_tuple(attrs) do
    attrs |> Tuple.to_list() |> Enum.find(&is_map/1) || %{}
  end

  defp attrs_map(_other), do: %{}

  defp collect_strings(term) when is_tuple(term) do
    term |> Tuple.to_list() |> Enum.flat_map(&collect_strings/1)
  end

  defp collect_strings(term) when is_list(term), do: Enum.flat_map(term, &collect_strings/1)
  defp collect_strings(term) when is_binary(term), do: [term]
  defp collect_strings(_term), do: []
end
