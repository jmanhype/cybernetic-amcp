defmodule Cybernetic.VSM.Node.BusTest do
  @moduledoc """
  Track E, hermetic half: per-node AMQP addressing, the
  message-contract envelope, work-item and algedonic
  publication through a recording transport double, the
  wire → item decode, and the Child System 4 spec §7
  refusals (no S4-to-S4 channel in the binding data; no
  upward forecast delivery at the publication seam).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Core.Transport.AMQP.Topology
  alias Cybernetic.VSM.Node.Bus
  alias Cybernetic.VSM.Node.BusRecordingTransport
  alias Cybernetic.VSM.Node.Config

  @node_id "sdlc/cybernetic-amcp"
  @slug "sdlc_cybernetic-amcp"

  setup do
    BusRecordingTransport.collect(self())
    on_exit(fn -> BusRecordingTransport.stop_collecting() end)
    :ok
  end

  # A minimal AMQP topic matcher, for asserting what a
  # binding pattern would and would not route.
  defp topic_match?(pattern, key) do
    match_words(String.split(pattern, "."), String.split(key, "."))
  end

  defp match_words(["#"], _key), do: true
  defp match_words([], []), do: true

  defp match_words(["*" | pattern], [_word | key]),
    do: match_words(pattern, key)

  defp match_words([word | pattern], [word | key]),
    do: match_words(pattern, key)

  defp match_words(_pattern, _key), do: false

  defp config(extra_target \\ %{}) do
    %Config{
      node_id: @node_id,
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:test",
      target: Map.merge(%{repo: "test/repo"}, extra_target)
    }
  end

  describe "addressing" do
    test "slug makes a node id topic-safe and stable" do
      assert Bus.slug(@node_id) == @slug
      assert Bus.slug("a/b.c d") == "a_b_c_d"
    end

    test "work queue and key name exactly one node" do
      assert Bus.work_queue(@node_id) == "cyb.node.#{@slug}.work"
      assert Bus.work_routing_key(@node_id) == "vsm.s1.node.#{@slug}.work"
      assert Bus.work_routing_key(config()) == "vsm.s1.node.#{@slug}.work"
    end

    test "a config's amqp_prefix replaces the default work-key prefix" do
      prefixed = %{config() | amqp_prefix: "custom.prefix"}
      assert Bus.work_routing_key(prefixed) == "custom.prefix.work"
    end

    test "the work key is NOT routed by the parent's s1.# binding" do
      # The parent's S1 queue binds s1.# on cyb.commands; a
      # node's work item must reach the node only, never be
      # double-delivered to the parent's S1.
      refute topic_match?("s1.#", Bus.work_routing_key(@node_id))
      assert topic_match?("vsm.s1.node.#{@slug}.#", Bus.work_routing_key(@node_id))
    end

    test "the algedonic key rides the parent's standing s3.# binding" do
      key = Bus.algedonic_routing_key(@node_id, :pain)
      assert key == "s3.algedonic.pain.node.#{@slug}"
      assert topic_match?("s3.#", key)
      assert String.contains?(key, ".algedonic.pain")
    end
  end

  describe "topology data (§7: no S4-to-S4 channel)" do
    test "a node gets exactly one binding: its work key to its own queue" do
      assert Topology.node_bindings(@node_id) ==
               [{"cyb.commands", "cyb.node.#{@slug}.work", "vsm.s1.node.#{@slug}.work"}]

      assert {queue, opts} = Topology.node_queue(@node_id)
      assert queue == "cyb.node.#{@slug}.work"
      assert opts[:durable] == true
    end

    test "no node binding routes toward any System 4 queue or key" do
      for {exchange, queue, key} <- Topology.node_bindings(@node_id) do
        assert exchange == "cyb.commands"
        refute queue == Topology.queue_for_system(4)
        refute String.starts_with?(key, "s4.")
        refute String.starts_with?(key, "vsm.s4.")
      end
    end
  end

  describe "publication" do
    test "a work item publishes under the contract envelope, attributed to the node" do
      item = %{id: "issue-9", kind: :issue, number: 9, age_days: 3, labels: ["bug"]}

      assert :ok =
               Bus.publish_work_item(@node_id, item, transport: BusRecordingTransport)

      assert_received {:bus_published, "cyb.commands", key, message}
      assert key == "vsm.s1.node.#{@slug}.work"

      assert message["version"] == "1.0"
      assert message["type"] == "vsm.s1.node.work_item"
      assert is_binary(message["correlation_id"])
      assert is_binary(message["timestamp"])
      assert message["source"] == "node.#{@slug}"
      assert message["payload"]["node_id"] == @node_id
      assert message["payload"]["item"]["id"] == "issue-9"
      assert message["payload"]["item"]["kind"] == "issue"
    end

    test "an algedonic escalation publishes to the parent S3 fabric with node attribution" do
      assert :ok =
               Bus.publish_algedonic(
                 config(),
                 %{kind: :amendment_proposal, intensity: 5, detail: %{cycle: 2}},
                 transport: BusRecordingTransport
               )

      assert_received {:bus_published, "cyb.commands", key, message}
      assert key == "s3.algedonic.pain.node.#{@slug}"

      assert message["version"] == "1.0"
      assert message["type"] == "vsm.s3.algedonic.node_escalation"
      assert message["source"] == "node.#{@slug}"

      payload = message["payload"]
      assert payload["type"] == "algedonic.pain"
      assert payload["node_id"] == @node_id
      assert payload["kind"] == "amendment_proposal"
      assert payload["intensity"] == 5
      assert is_binary(payload["signal_id"])
    end
  end

  describe "§7 refusals" do
    test "an escalation carrying a forecast is refused and nothing is published" do
      assert {:error, :s7_no_upward_forecast_delivery} =
               Bus.publish_algedonic(
                 @node_id,
                 %{kind: :forecast_report, forecast: %{demand: 12}},
                 transport: BusRecordingTransport
               )

      assert {:error, :s7_no_upward_forecast_delivery} =
               Bus.publish_algedonic(
                 @node_id,
                 %{kind: :report, detail: %{"forecast" => %{"demand" => 12}}},
                 transport: BusRecordingTransport
               )

      refute_received {:bus_published, _, _, _}
    end
  end

  describe "decode_work_item/1" do
    test "a published item round-trips back to feed shape" do
      item = %{
        id: "issue-4",
        kind: :issue,
        number: 4,
        age_days: 1,
        labels: [],
        work: :coder,
        strength: :explicit,
        scope: %{paths: ["lib/"], max_files: 2},
        acceptance: %{tests: ["mix test"], commands: []}
      }

      assert :ok = Bus.publish_work_item(@node_id, item, transport: BusRecordingTransport)
      assert_received {:bus_published, _, _, message}

      assert {:ok, decoded} = Bus.decode_work_item(message["payload"])
      assert decoded.id == "issue-4"
      assert decoded.kind == :issue
      assert decoded.work == :coder
      assert decoded.strength == :explicit
      assert decoded.scope == %{paths: ["lib/"], max_files: 2}
      assert decoded.acceptance == %{tests: ["mix test"], commands: []}
    end

    test "unknown fields do not cross, and malformed payloads are refused" do
      assert {:ok, item} =
               Bus.decode_work_item(%{
                 "item" => %{"id" => "x", "kind" => "issue", "evil" => "nope"}
               })

      refute Map.has_key?(item, :evil)

      assert {:error, :invalid_work_item} =
               Bus.decode_work_item(%{"item" => %{"kind" => "issue"}})

      assert {:error, :invalid_work_item} =
               Bus.decode_work_item(%{"item" => %{"id" => "x", "kind" => "memo"}})

      assert {:error, :invalid_work_item} = Bus.decode_work_item(%{})
      assert {:error, :invalid_work_item} = Bus.decode_work_item("junk")
    end
  end

  describe "selection" do
    test "the bus is on only when the node's target opts in" do
      refute Bus.enabled?(config())
      assert Bus.enabled?(config(%{bus: :amqp}))
      refute Bus.enabled?(config(%{bus: true}))
    end

    test "drain with no live consumer is an unavailable inbox, not a crash" do
      assert {:error, :bus_unavailable} = Bus.drain("sdlc/no-such-node")
    end
  end
end
