defmodule Cybernetic.VSM.System4.MemoryTest do
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System4.Memory

  setup do
    # Start Memory if the application did not (pure GenServer;
    # starts brokerless, supervised per test for isolation).
    memory_pid =
      case Process.whereis(Memory) do
        nil -> start_supervised!(Memory)
        pid -> pid
      end

    # Clear memory before each test
    Memory.clear()
    {:ok, memory: memory_pid}
  end

  describe "store/4" do
    test "stores episode interactions", context do
      Memory.store("episode-1", :user, "What is the weather?", %{source: "test"})

      Memory.store("episode-1", :assistant, "I can help with weather information.", %{
        model: "claude"
      })

      {:ok, context} = Memory.get_context("episode-1")

      assert length(context) == 1
      assert [episode] = context
      assert episode.episode_id == "episode-1"
      assert length(episode.messages) == 2

      [msg1, msg2] = episode.messages
      assert msg1.role == :user
      assert msg1.content == "What is the weather?"
      assert msg2.role == :assistant
      assert msg2.content == "I can help with weather information."
    end

    test "maintains separate contexts for different episodes", context do
      Memory.store("episode-1", :user, "Question 1", %{})
      Memory.store("episode-2", :user, "Question 2", %{})

      {:ok, context1} = Memory.get_context("episode-1")
      {:ok, context2} = Memory.get_context("episode-2")

      assert length(context1) == 1
      assert length(context2) == 1

      [ep1] = context1
      [ep2] = context2

      assert ep1.episode_id == "episode-1"
      assert ep2.episode_id == "episode-2"
    end
  end

  describe "get_context/2" do
    test "retrieves context with token limit", context do
      # Store many messages
      for i <- 1..50 do
        Memory.store("episode-1", :user, String.duplicate("x", 100), %{index: i})
      end

      {:ok, context} = Memory.get_context("episode-1", max_tokens: 500)

      [episode] = context
      # Should have limited messages based on token count
      assert length(episode.messages) < 50
    end

    test "returns empty context for unknown episode", context do
      {:ok, context} = Memory.get_context("unknown-episode")
      assert context == []
    end
  end

  describe "search/2" do
    test "searches memories by query", context do
      Memory.store("episode-1", :user, "Tell me about quantum physics", %{})
      Memory.store("episode-2", :user, "Explain machine learning", %{})
      Memory.store("episode-3", :user, "What is quantum computing?", %{})

      {:ok, matches} = Memory.search("quantum", limit: 2)

      # Should find quantum-related entries
      assert length(matches) <= 2
    end
  end

  describe "clear/1" do
    test "clears specific episode memory", context do
      Memory.store("episode-1", :user, "Message 1", %{})
      Memory.store("episode-2", :user, "Message 2", %{})

      Memory.clear("episode-1")

      {:ok, context1} = Memory.get_context("episode-1")
      {:ok, context2} = Memory.get_context("episode-2")

      assert context1 == []
      assert length(context2) == 1
    end

    test "clears all memory when :all specified", context do
      Memory.store("episode-1", :user, "Message 1", %{})
      Memory.store("episode-2", :user, "Message 2", %{})

      Memory.clear(:all)

      {:ok, context1} = Memory.get_context("episode-1")
      {:ok, context2} = Memory.get_context("episode-2")

      assert context1 == []
      assert context2 == []
    end
  end

  describe "stats/0" do
    test "returns memory statistics", context do
      Memory.store("episode-1", :user, "Test message", %{})

      stats = Memory.stats()

      assert stats.total_entries >= 1
      assert stats.total_tokens > 0
      assert stats.active_episodes >= 1
      assert is_integer(stats.cache_hits)
      assert is_integer(stats.cache_misses)
    end
  end

  describe "context window management" do
    test "trims old messages when exceeding max episodes", context do
      # Store more than max episodes (20)
      for i <- 1..25 do
        Memory.store("episode-1", :user, "Message #{i}", %{})
        # Ensure different timestamps
        Process.sleep(1)
      end

      {:ok, context} = Memory.get_context("episode-1")

      [episode] = context
      # Should only keep last 20 messages
      assert length(episode.messages) == 20

      # Verify we have the most recent messages
      last_msg = List.last(episode.messages)
      assert last_msg.content == "Message 25"
    end

    test "respects token limits in context window", context do
      # Store messages with large content
      for i <- 1..10 do
        # ~500 tokens each
        content = String.duplicate("x", 2000)
        Memory.store("episode-1", :user, content, %{index: i})
      end

      {:ok, context} = Memory.get_context("episode-1", max_tokens: 2000)

      [episode] = context
      # Should have limited messages to fit token budget
      assert length(episode.messages) < 10
    end
  end

  describe "Q-35 non-string payload guards" do
    import ExUnit.CaptureLog

    test "store/4 rejects map, list, and integer content; Memory and prior entries survive",
         %{memory: pid} do
      Memory.store("ep-q35-good", :user, "a perfectly good string", %{})
      {:ok, [_]} = Memory.get_context("ep-q35-good")
      entries_before = Memory.stats().total_entries

      for payload <- [%{"text" => "hi"}, ["hi"], 42] do
        assert {:error, :non_string_content} = Memory.store("ep-q35", :user, payload, %{})
        assert Process.whereis(Memory) == pid
      end

      # Nothing rejected was stored, and the good entry is untouched.
      assert Memory.stats().total_entries == entries_before
      assert {:ok, [episode]} = Memory.get_context("ep-q35-good")
      assert [%{content: "a perfectly good string"}] = episode.messages
      assert {:ok, []} = Memory.get_context("ep-q35")

      # A string store after the rejections still succeeds.
      assert :ok = Memory.store("ep-q35", :user, "now a string", %{})
      assert Memory.stats().total_entries == entries_before + 1
    end

    test "store/4 rejects non-map metadata; the content rejection wins when both are wrong",
         %{memory: pid} do
      entries_before = Memory.stats().total_entries

      assert {:error, :non_map_metadata} = Memory.store("ep-q35", :user, "fine", [:not, :a, :map])
      assert {:error, :non_string_content} = Memory.store("ep-q35", :user, %{}, [:not, :a, :map])

      assert Process.whereis(Memory) == pid
      assert Memory.stats().total_entries == entries_before
      assert {:ok, []} = Memory.get_context("ep-q35")
    end

    test "rejections log episode_id, role, and shape class", %{memory: _pid} do
      log =
        capture_log(fn ->
          assert {:error, :non_string_content} =
                   Memory.store("ep-q35-log", :user, %{"text" => "hi"}, %{})

          assert {:error, :non_map_metadata} =
                   Memory.store("ep-q35-log", :assistant, "fine", [:not, :a, :map])
        end)

      assert log =~ ~s(episode_id="ep-q35-log")
      assert log =~ "role=:user"
      assert log =~ "role=:assistant"
      assert log =~ "shape_class=map"
      assert log =~ "shape_class=list"
      assert log =~ "reason=non_string_content"
      assert log =~ "reason=non_map_metadata"
    end

    test "a raw {:store, ...} cast with non-binary content stores nothing (server invariant)",
         %{memory: pid} do
      entries_before = Memory.stats().total_entries

      log =
        capture_log(fn ->
          GenServer.cast(Memory, {:store, "ep-raw", :user, %{"text" => "hi"}, %{}})
          GenServer.cast(Memory, {:store, "ep-raw", :user, "fine", [:not, :a, :map]})
          # A call after the casts flushes them through the mailbox.
          _ = Memory.stats()
        end)

      assert Process.whereis(Memory) == pid
      assert Memory.stats().total_entries == entries_before
      assert {:ok, []} = Memory.get_context("ep-raw")

      assert :ets.tab2list(:s4_memory)
             |> Enum.filter(fn {{episode_id, _ts}, _entry} -> episode_id == "ep-raw" end) ==
               []

      assert log =~ ~s(episode_id="ep-raw")
      assert log =~ "shape_class=map"
      assert log =~ "shape_class=list"
    end

    test "search/2 with a non-string query returns an error; Memory and caller survive",
         %{memory: pid} do
      assert {:error, :non_string_input} = Memory.search(%{})
      assert {:error, :non_string_input} = Memory.search(["query"])
      assert Process.whereis(Memory) == pid
    end
  end
end
