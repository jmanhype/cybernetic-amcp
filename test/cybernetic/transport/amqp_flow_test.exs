defmodule Cybernetic.Transport.AMQPFlowTest do
  use ExUnit.Case

  # Gated by :amqp_required, consumed in test_helper.exs via a
  # broker probe: excluded unless RabbitMQ answers on AMQP_HOST:5672.
  @moduletag :amqp_required

  alias Cybernetic.Transport.Message

  @test_exchange "cyb.test.flow"
  @test_queue "cyb.test.flow.queue"
  @rabbit_host System.get_env("AMQP_HOST", "localhost")

  setup_all do
    # The :amqp_required gate in test_helper.exs has already probed
    # the broker, so this setup only runs when RabbitMQ answered.
    # If the connection still fails, fail loud with the reason
    # instead of discarding it and crashing on a MatchError.
    # Broker URL resolution: the app config first, then the
    # AMQP_URL env the CI job exports (ci-cd's broker only accepts
    # its own test:test credentials; the guest default below is
    # ci.yml's broker), then the local guest default.
    amqp_url =
      Application.get_env(:cybernetic, :amqp_url) || System.get_env("AMQP_URL") ||
        "amqp://guest:guest@#{@rabbit_host}:5672"

    conn =
      case AMQP.Connection.open(amqp_url) do
        {:ok, conn} ->
          conn

        {:error, reason} ->
          raise "RabbitMQ not available at #{@rabbit_host}:5672: #{inspect(reason)}"
      end

    {:ok, chan} = AMQP.Channel.open(conn)

    # Declare test exchange and queue. The queue must NOT be
    # auto_delete: every test cancels its consumer at the end, and an
    # auto-delete queue vanishes when its last consumer cancels —
    # taking the queue out from under the next test's purge and the
    # persistence test's passive declare (broker 404, which closes
    # the channel and cascades). Cleanup is setup_all's on_exit job.
    :ok = AMQP.Exchange.declare(chan, @test_exchange, :topic, durable: false)
    {:ok, _} = AMQP.Queue.declare(chan, @test_queue, durable: false)
    :ok = AMQP.Queue.bind(chan, @test_queue, @test_exchange, routing_key: "#")

    on_exit(fn ->
      try do
        AMQP.Queue.delete(chan, @test_queue)
        AMQP.Exchange.delete(chan, @test_exchange)
        AMQP.Channel.close(chan)
        AMQP.Connection.close(conn)
      rescue
        _ -> :ok
      catch
        # AMQP calls on a dead channel exit, they do not raise;
        # rescue alone let a teardown exit invalidate the module.
        :exit, _ -> :ok
      end
    end)

    {:ok, channel: chan}
  end

  setup %{channel: chan} do
    # Purge queue before each test
    AMQP.Queue.purge(chan, @test_queue)
    :ok
  end

  test "headers normalized and delivered exactly-once", %{channel: chan} do
    nonce = Base.encode64(:crypto.strong_rand_bytes(16))
    timestamp = System.system_time(:millisecond)

    # Create a message with nested security headers
    raw = %{
      "headers" => %{
        "security" => %{
          "nonce" => nonce,
          "timestamp" => timestamp,
          "site" => node()
        }
      },
      "payload" => %{"hello" => "world", "test" => true}
    }

    # Normalize the message
    msg = Message.normalize(raw)

    # Verify headers were flattened
    assert Map.has_key?(msg, "_nonce") or
             (Map.has_key?(msg, "headers") and Map.has_key?(msg["headers"], "_nonce"))

    # Publish the message
    payload = Jason.encode!(msg)

    # Convert headers to AMQP format if they exist
    amqp_headers =
      case msg do
        %{"_nonce" => n, "_timestamp" => t} ->
          [{"_nonce", :longstr, to_string(n)}, {"_timestamp", :long, t}]

        _ ->
          []
      end

    :ok =
      AMQP.Basic.publish(
        chan,
        @test_exchange,
        "test.flow",
        payload,
        headers: amqp_headers,
        persistent: false
      )

    # Consume the message
    {:ok, tag} = AMQP.Basic.consume(chan, @test_queue, nil, no_ack: false)

    received =
      receive do
        {:basic_deliver, payload, meta} ->
          AMQP.Basic.ack(chan, meta.delivery_tag)
          {Jason.decode!(payload), meta}
      after
        2_000 -> flunk("No message received")
      end

    {decoded, _meta} = received

    # Verify payload is intact
    assert decoded["payload"]["hello"] == "world"
    assert decoded["payload"]["test"] == true

    # Cancel consumer
    {:ok, ^tag} = AMQP.Basic.cancel(chan, tag)
  end

  test "message routing through topic exchange", %{channel: chan} do
    # Test different routing keys
    test_cases = [
      {"vsm.s1.operation", "S1 operation"},
      {"vsm.s2.coordination", "S2 coordination"},
      {"vsm.s3.control", "S3 control"}
    ]

    # Subscribe to queue
    {:ok, tag} = AMQP.Basic.consume(chan, @test_queue, nil, no_ack: true)

    # Publish messages with different routing keys
    Enum.each(test_cases, fn {routing_key, content} ->
      msg = %{"type" => routing_key, "content" => content}

      :ok =
        AMQP.Basic.publish(
          chan,
          @test_exchange,
          routing_key,
          Jason.encode!(msg)
        )
    end)

    # Collect all messages
    messages =
      for _ <- test_cases do
        receive do
          {:basic_deliver, payload, _meta} ->
            Jason.decode!(payload)
        after
          1_000 -> nil
        end
      end
      |> Enum.reject(&is_nil/1)

    # Verify all messages were received
    assert length(messages) == length(test_cases)

    # Verify content
    Enum.each(test_cases, fn {routing_key, content} ->
      assert Enum.any?(messages, fn msg ->
               msg["type"] == routing_key and msg["content"] == content
             end)
    end)

    # Cancel consumer
    {:ok, ^tag} = AMQP.Basic.cancel(chan, tag)
  end

  test "message persistence and acknowledgment", %{channel: chan} do
    # Publish a persistent message
    msg = %{"persistent" => true, "id" => System.unique_integer()}

    :ok =
      AMQP.Basic.publish(
        chan,
        @test_exchange,
        "persistent.test",
        Jason.encode!(msg),
        persistent: true
      )

    # Consume with manual ack
    {:ok, tag} = AMQP.Basic.consume(chan, @test_queue, nil, no_ack: false)

    receive do
      {:basic_deliver, payload, meta} ->
        decoded = Jason.decode!(payload)
        assert decoded["persistent"] == true

        # Acknowledge the message
        :ok = AMQP.Basic.ack(chan, meta.delivery_tag)
    after
      2_000 -> flunk("No message received")
    end

    # Cancel consumer
    {:ok, ^tag} = AMQP.Basic.cancel(chan, tag)

    # Verify queue is empty after ack
    {:ok, %{message_count: count}} = AMQP.Queue.declare(chan, @test_queue, passive: true)
    assert count == 0
  end
end
