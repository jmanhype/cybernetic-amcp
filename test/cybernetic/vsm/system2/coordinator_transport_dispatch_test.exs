defmodule Cybernetic.VSM.System2.CoordinatorTransportDispatchTest do
  @moduledoc """
  Q-34 (amcp-tejw) regression suite: the S2 Coordinator must survive
  its own transport dispatch.

  Bar 1 drives a "coordinate" message through the Coordinator's
  `{:transport_message, ...}` cast via the production-shaped
  InMemory publish path — never by calling the handler from the
  test process. Bar 2 covers the two republication loops (H1: the
  "coordinate" fan-out; H2: the already-live "coordination" loop).
  Bar 3 covers duplicate-lane multiplicity and post-grant rollback.
  """
  use ExUnit.Case, async: false

  require Record

  Record.defrecord(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  alias Cybernetic.Transport.InMemory
  alias Cybernetic.VSM.System2.Coordinator

  defmodule SpanCollector do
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
    {:ok, collector} = SpanCollector.start_link([])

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
    previous_transport = Application.get_env(:cybernetic, :transport)
    Application.put_env(:cybernetic, :transport, Cybernetic.Transport.InMemory)
    InMemory.set_test_collector(self())

    test_pid = self()
    handler_id = "q34-reserve-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      [:cyb, :s2, :reserve],
      fn _event, measurements, metadata, _config ->
        send(test_pid, {:reserve_telemetry, measurements, metadata})
      end,
      nil
    )

    SpanCollector.clear()
    stop_coordinator()

    on_exit(fn ->
      :telemetry.detach(handler_id)
      InMemory.set_test_collector(nil)

      if previous_transport do
        Application.put_env(:cybernetic, :transport, previous_transport)
      else
        Application.delete_env(:cybernetic, :transport)
      end

      stop_coordinator()
    end)

    :ok
  end

  # ------------------------------------------------------------------
  # Bar 1 — reproduction of the self-call death, through the cast
  # ------------------------------------------------------------------

  test "transport coordinate cast allocates a real slot, forwards to S4, coordinator survives" do
    pid = start_coordinator()

    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordinate",
               %{
                 "type" => "vsm.s2.coordinate",
                 "coordination_id" => "q34_bar1",
                 "target_systems" => ["lane_q34_a"]
               },
               []
             )

    assert_receive {:system4_message, s4}, 2_000
    data = s4["coordination_data"]
    assert data["coordination_id"] == "q34_bar1"
    assert data["status"] == "coordinated"
    assert data["resources_allocated"] == ["lane_q34_a"]
    assert data["resources_denied"] == []

    # The allocation core ran on the transport path (golden telemetry).
    assert_receive {:reserve_telemetry, _measurements, %{lane: "lane_q34_a", granted: true}}

    assert Process.whereis(Coordinator) == pid
    assert Process.alive?(pid)

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["lane_q34_a"] == 1
  end

  test "transport path fires the s2.reserve_slot span with slot_reserved event" do
    start_coordinator()

    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordinate",
               %{
                 "type" => "vsm.s2.coordinate",
                 "coordination_id" => "q34_span",
                 "target_systems" => ["lane_q34_span"]
               },
               []
             )

    assert_receive {:system4_message, _s4}, 2_000

    # Select THIS test's span by its own topic attribute. Spans are
    # exported by the async batch processor, so a previous test's
    # reserve_slot span can land in the collector after this test's
    # setup clear; a first-match on the span name alone would take
    # that foreign span (Q-45 order-dependence).
    own_span? = fn s ->
      s
      |> span(:attributes)
      |> attrs_map()
      |> Map.get("coordinator.topic") == "lane_q34_span"
    end

    [reserve_span] = wait_for_spans("s2.reserve_slot", 1, own_span?)
    attrs = attrs_map(span(reserve_span, :attributes))
    assert Map.get(attrs, "coordinator.topic") == "lane_q34_span"
    assert "slot_reserved" in collect_strings(span(reserve_span, :events))
  end

  test "second identical cast at per-topic cap reports backpressure; completion releases" do
    pid = start_coordinator(max_slots: 1)

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_bp_1",
      "target_systems" => ["lane_q34_b"]
    })

    assert_receive {:system4_message, first}, 2_000
    assert first["coordination_data"]["status"] == "coordinated"
    assert first["coordination_data"]["resources_allocated"] == ["lane_q34_b"]

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_bp_2",
      "target_systems" => ["lane_q34_b"]
    })

    assert_receive {:system4_message, second}, 2_000
    assert second["coordination_data"]["status"] == "backpressure"
    assert second["coordination_data"]["resources_allocated"] == []
    assert second["coordination_data"]["resources_denied"] == ["lane_q34_b"]

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["lane_q34_b"] == 1
    assert Process.whereis(Coordinator) == pid

    # coordination_complete through the cast releases the granted lane.
    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordination_complete",
               %{
                 "type" => "vsm.s2.coordination_complete",
                 "coordination_id" => "q34_bp_1",
                 "resources_allocated" => ["lane_q34_b"]
               },
               []
             )

    assert_receive {:system4_message, _completion_forward}, 2_000
    assert wait_until(fn -> slot_count("lane_q34_b") == 0 end)
    assert Process.whereis(Coordinator) == pid
  end

  # ------------------------------------------------------------------
  # Bar 2a — H1: the "coordinate" fan-out must not republish to s2
  # ------------------------------------------------------------------

  test "coordinate fan-out drops the s2 self-target and delivers s3 exactly once" do
    pid = start_coordinator()

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_h1",
      "target_systems" => ["s2", "s3"]
    })

    counts =
      collect_until_and_drain(fn c -> c.system4 >= 1 and c.system3 >= 1 end)

    # Exactly one processing: the original publish is the only
    # system2 delivery; no fan-out self-delivery, no repeats.
    assert counts.system2 == 1
    assert counts.system3 == 1
    assert counts.system4 == 1

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["s2"] == 1
    assert stats.resource_slots["s3"] == 1
    assert Process.whereis(Coordinator) == pid
  end

  test "coordinate fan-out with only an s2 self-target delivers no fan-out at all" do
    pid = start_coordinator()

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_h1_solo",
      "target_systems" => ["s2"]
    })

    counts = collect_until_and_drain(fn c -> c.system4 >= 1 end)

    assert counts.system2 == 1
    assert counts.system3 == 0
    assert counts.system4 == 1

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["s2"] == 1
    assert Process.whereis(Coordinator) == pid
  end

  # ------------------------------------------------------------------
  # Bar 2b — H2: the already-live "coordination" republication loop.
  # Containment per RP4: count deliveries in a bounded window, then
  # stop the Coordinator (the loop IS its mailbox) before asserting.
  # ------------------------------------------------------------------

  test "coordination message with atom-keyed :systems [s2] does not republish to itself" do
    start_coordinator()

    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordination",
               %{
                 "type" => "vsm.s2.coordination",
                 "action" => "coordinate",
                 :systems => ["s2"]
               },
               []
             )

    counts = collect_counts(250)

    # Kill any live loop before asserting: stopping the Coordinator
    # is the containment (RP4); the supervised restart that follows
    # is harness action, not defect evidence.
    stop_coordinator()
    drained = collect_counts(200)
    total_system2 = counts.system2 + drained.system2

    assert total_system2 == 1
  end

  test "coordination message with :systems [s2, s3] delivers s3 once and never s2" do
    pid = start_coordinator()

    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordination",
               %{
                 "type" => "vsm.s2.coordination",
                 "action" => "coordinate",
                 :systems => ["s2", "s3"]
               },
               []
             )

    counts = collect_until_and_drain(fn c -> c.system3 >= 1 end)

    assert counts.system2 == 1
    assert counts.system3 == 1
    assert Process.whereis(Coordinator) == pid
  end

  # ------------------------------------------------------------------
  # Bar 3 — multiplicity and rollback
  # ------------------------------------------------------------------

  test "duplicate lanes allocate two slots and release both on completion" do
    start_coordinator()

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_dup",
      "target_systems" => ["s1", "s1"]
    })

    assert_receive {:system4_message, s4}, 2_000
    assert s4["coordination_data"]["resources_allocated"] == ["s1", "s1"]
    assert s4["coordination_data"]["resources_denied"] == []

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["s1"] == 2

    assert :ok =
             InMemory.publish(
               "cyb.commands",
               "s2.coordination_complete",
               %{
                 "type" => "vsm.s2.coordination_complete",
                 "coordination_id" => "q34_dup",
                 "resources_allocated" => ["s1", "s1"]
               },
               []
             )

    assert_receive {:system4_message, _completion_forward}, 2_000
    assert wait_until(fn -> slot_count("s1") == 0 end)
  end

  test "duplicate lanes at per-topic cap 1 yield [:ok, :backpressure] in order" do
    start_coordinator(max_slots: 1)

    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_dup_cap",
      "target_systems" => ["s1", "s1"]
    })

    assert_receive {:system4_message, s4}, 2_000
    data = s4["coordination_data"]
    assert data["status"] == "partially_coordinated"
    assert data["resources_allocated"] == ["s1"]
    assert data["resources_denied"] == ["s1"]

    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.resource_slots["s1"] == 1
  end

  test "handler error after a grant rolls the grant back" do
    pid = start_coordinator()

    # "target_systems" => %{} : lane derivation falls through to the
    # topic lane and grants it; the fan-out then raises
    # Protocol.UndefinedError interpolating the map, which the
    # handler rescue converts to {:error, _} after the grant.
    publish_coordinate(%{
      "type" => "vsm.s2.coordinate",
      "coordination_id" => "q34_rollback",
      "topic" => "rollback_lane",
      "target_systems" => %{}
    })

    # The S4 forward happens before the fan-out raise, proving the
    # grant path ran; the cast must then roll the grant back.
    assert_receive {:system4_message, s4}, 2_000
    assert s4["coordination_data"]["resources_allocated"] == ["rollback_lane"]

    assert wait_until(fn -> slot_count("rollback_lane") == 0 end)
    assert {:ok, stats} = Coordinator.get_stats()
    assert stats.slots_in_use == 0
    assert Process.whereis(Coordinator) == pid
  end

  # ------------------------------------------------------------------
  # Helpers
  # ------------------------------------------------------------------

  defp publish_coordinate(payload) do
    assert :ok = InMemory.publish("cyb.commands", "s2.coordinate", payload, [])
  end

  defp start_coordinator(opts \\ []) do
    stop_coordinator()
    start_supervised!({Coordinator, opts})
  end

  defp stop_coordinator do
    if pid = Process.whereis(Coordinator) do
      try do
        GenServer.stop(pid, :normal, 1_000)
      catch
        :exit, _ -> :ok
      end
    end

    # A supervised (test-supervised) coordinator restarts on stop;
    # if one is registered again, leave it — start_supervised!/1 in
    # the next setup replaces state via a fresh stop+start cycle is
    # not guaranteed, so wait briefly for registration stability.
    :ok
  end

  defp slot_count(lane) do
    case Coordinator.get_stats() do
      {:ok, stats} -> Map.get(stats.resource_slots, lane, 0)
      _ -> -1
    end
  end

  defp wait_until(fun, timeout_ms \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(25)
        do_wait_until(fun, deadline)
    end
  end

  # Collect until `pred` holds for the counts (bounded), then drain
  # a further fixed window so any extra deliveries are counted too.
  defp collect_until_and_drain(pred, timeout_ms \\ 2_000, drain_ms \\ 300) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    counts =
      do_collect_until(
        %{system1: 0, system2: 0, system3: 0, system4: 0, system5: 0},
        pred,
        deadline
      )

    drained = collect_counts(drain_ms)
    Map.merge(counts, drained, fn _k, a, b -> a + b end)
  end

  defp do_collect_until(counts, pred, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      pred.(counts) ->
        counts

      remaining <= 0 ->
        counts

      true ->
        receive do
          {:system1_message, _} ->
            do_collect_until(%{counts | system1: counts.system1 + 1}, pred, deadline)

          {:system2_message, _} ->
            do_collect_until(%{counts | system2: counts.system2 + 1}, pred, deadline)

          {:system3_message, _} ->
            do_collect_until(%{counts | system3: counts.system3 + 1}, pred, deadline)

          {:system4_message, _} ->
            do_collect_until(%{counts | system4: counts.system4 + 1}, pred, deadline)

          {:system5_message, _} ->
            do_collect_until(%{counts | system5: counts.system5 + 1}, pred, deadline)
        after
          remaining -> counts
        end
    end
  end

  # Drain system messages for a fixed window and count them per
  # system. The original publish of an s2.* key itself counts as one
  # system2 delivery.
  defp collect_counts(window_ms) do
    deadline = System.monotonic_time(:millisecond) + window_ms
    do_collect_counts(%{system1: 0, system2: 0, system3: 0, system4: 0, system5: 0}, deadline)
  end

  defp do_collect_counts(counts, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      counts
    else
      receive do
        {:system1_message, _} ->
          do_collect_counts(%{counts | system1: counts.system1 + 1}, deadline)

        {:system2_message, _} ->
          do_collect_counts(%{counts | system2: counts.system2 + 1}, deadline)

        {:system3_message, _} ->
          do_collect_counts(%{counts | system3: counts.system3 + 1}, deadline)

        {:system4_message, _} ->
          do_collect_counts(%{counts | system4: counts.system4 + 1}, deadline)

        {:system5_message, _} ->
          do_collect_counts(%{counts | system5: counts.system5 + 1}, deadline)
      after
        remaining -> counts
      end
    end
  end

  defp restart_opentelemetry do
    case Application.stop(:opentelemetry) do
      :ok -> :ok
      {:error, _} -> :ok
    end

    {:ok, _apps} = Application.ensure_all_started(:opentelemetry)
    :ok
  end

  defp wait_for_spans(name, count, filter \\ fn _span -> true end) do
    do_wait_for_spans(name, count, filter, 40)
  end

  defp do_wait_for_spans(name, count, filter, attempts) do
    spans =
      SpanCollector.spans()
      |> Enum.filter(fn s -> span(s, :name) == name end)
      |> Enum.filter(filter)

    cond do
      length(spans) >= count ->
        Enum.take(spans, count)

      attempts <= 0 ->
        raise "timed out waiting for #{count} span(s) named #{name}; got #{length(spans)}"

      true ->
        Process.sleep(50)
        do_wait_for_spans(name, count, filter, attempts - 1)
    end
  end

  defp attrs_map(attributes) do
    attributes
    |> :otel_attributes.map()
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
  end

  defp collect_strings(term) when is_list(term) do
    Enum.flat_map(term, &collect_strings/1)
  end

  defp collect_strings(term) when is_tuple(term) do
    term |> Tuple.to_list() |> collect_strings()
  end

  defp collect_strings(term) when is_binary(term), do: [term]
  defp collect_strings(_term), do: []
end
