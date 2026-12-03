defmodule Cybernetic.VSM.System2.MessageHandlerCoordinationTest do
  @moduledoc """
  coordinate_operation must do real coordination: reserve actual
  slots from the System2 Coordinator and report what was really
  allocated or denied, instead of returning fixed values.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System2.Coordinator
  alias Cybernetic.VSM.System2.MessageHandler

  setup do
    # config/runtime.exs forces the AMQP transport even in test env,
    # which would route the S4 forward away from the in-memory
    # collector. Point the transport at InMemory for these tests and
    # restore the previous value afterwards.
    previous_transport = Application.get_env(:cybernetic, :transport)
    Application.put_env(:cybernetic, :transport, Cybernetic.Transport.InMemory)
    Cybernetic.Transport.InMemory.set_test_collector(self())

    on_exit(fn ->
      Cybernetic.Transport.InMemory.set_test_collector(nil)

      if previous_transport do
        Application.put_env(:cybernetic, :transport, previous_transport)
      else
        Application.delete_env(:cybernetic, :transport)
      end

      stop_coordinator()
    end)

    :ok
  end

  defp stop_coordinator do
    if pid = Process.whereis(Coordinator) do
      try do
        GenServer.stop(pid, :normal, 1_000)
      catch
        :exit, _ -> :ok
      end
    end
  end

  defp start_coordinator(opts \\ []) do
    stop_coordinator()

    case Coordinator.start_link(opts) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  defp coordinate(payload) do
    assert :ok = MessageHandler.handle_message("coordinate", payload, %{})

    assert_receive {:system4_message, msg}, 1_000
    msg["coordination_data"]
  end

  test "allocates the requested lanes from the Coordinator" do
    start_coordinator()

    data =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "coordination_id" => "coord_input_1",
        "target_systems" => ["lane_alpha", "lane_beta"]
      })

    assert data["coordination_id"] == "coord_input_1"
    assert data["status"] == "coordinated"
    assert Enum.sort(data["resources_allocated"]) == ["lane_alpha", "lane_beta"]
    assert data["resources_denied"] == []
  end

  test "result varies with the request: different lanes in, different allocation out" do
    start_coordinator()

    data =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "target_systems" => ["lane_gamma"]
      })

    assert data["resources_allocated"] == ["lane_gamma"]
    refute "worker_1" in data["resources_allocated"]
    refute "worker_2" in data["resources_allocated"]
  end

  test "reports backpressure once a lane's real slots are exhausted" do
    start_coordinator(max_slots: 1)

    first =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "target_systems" => ["lane_delta"]
      })

    assert first["status"] == "coordinated"
    assert first["resources_allocated"] == ["lane_delta"]

    second =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "target_systems" => ["lane_delta"]
      })

    assert second["status"] == "backpressure"
    assert second["resources_allocated"] == []
    assert second["resources_denied"] == ["lane_delta"]
  end

  test "coordination_complete releases the lane's slot again" do
    start_coordinator(max_slots: 1)

    first =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "coordination_id" => "coord_cycle_1",
        "target_systems" => ["lane_epsilon"]
      })

    assert first["status"] == "coordinated"

    assert :ok =
             MessageHandler.handle_message(
               "coordination_complete",
               %{
                 "type" => "vsm.s2.coordination_complete",
                 "coordination_id" => "coord_cycle_1",
                 "resources_allocated" => ["lane_epsilon"]
               },
               %{}
             )

    # The completion forwarded an intelligence message; drain it
    assert_receive {:system4_message, _}, 1_000

    again =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "target_systems" => ["lane_epsilon"]
      })

    assert again["status"] == "coordinated"
    assert again["resources_allocated"] == ["lane_epsilon"]
  end

  test "reports coordinator_unavailable instead of fabricating an allocation" do
    stop_coordinator()
    assert Process.whereis(Coordinator) == nil

    data =
      coordinate(%{
        "type" => "vsm.s2.coordinate",
        "target_systems" => ["lane_zeta"]
      })

    assert data["status"] == "coordinator_unavailable"
    assert data["resources_allocated"] == []
    assert data["resources_denied"] == ["lane_zeta"]
  end

  # Q-44: the target list of a coordination request was read three
  # different ways in this handler (lanes: four spellings; the
  # "coordination" fan-out: :systems alone; the "coordinate" fan-out:
  # "target_systems" alone), so spellings the lane derivation accepts
  # allocated slots for targets that were never delivered to. These
  # tests pin the single shared derivation: every spelling delivers
  # identically under both operations, and what S4 is told was
  # allocated is what was actually delivered. Delivery is matched on
  # the fan-out's own "coordinator" mark, which keeps the oracle
  # specific to the fan-out.
  describe "Q-44 target spelling matrix" do
    @spellings [
      {"target_systems (string key)", "target_systems"},
      {"target_systems (atom key)", :target_systems},
      {"systems (string key)", "systems"},
      {"systems (atom key)", :systems}
    ]

    for {label, key} <- @spellings do
      test "coordinate op delivers to the targets named by #{label}" do
        start_coordinator()

        payload =
          Map.merge(
            %{"type" => "vsm.s2.coordinate", "coordination_id" => "q44_coord"},
            %{unquote(key) => ["s3"]}
          )

        data = coordinate(payload)

        assert data["status"] == "coordinated"
        assert data["resources_allocated"] == ["s3"]
        assert_receive {:system3_message, %{"coordinator" => "system2"}}, 1_000
      end

      test "coordination op delivers to the targets named by #{label}" do
        payload = Map.merge(%{"action" => "coordinate"}, %{unquote(key) => ["s3"]})

        assert :ok = MessageHandler.handle_message("coordination", payload, %{})
        assert_receive {:system3_message, %{"coordinator" => "system2"}}, 1_000
      end
    end

    test "mixed spellings: coordinate op lanes and fan-out agree on one set (P6)" do
      start_coordinator()

      payload = %{
        "type" => "vsm.s2.coordinate",
        "coordination_id" => "q44_p6",
        "target_systems" => ["s1"],
        :systems => ["s3"]
      }

      data = coordinate(payload)

      assert data["resources_allocated"] == ["s1"]
      assert_receive {:system1_message, %{"coordinator" => "system2"}}, 1_000
      refute_receive {:system3_message, %{"coordinator" => "system2"}}, 200
    end

    test "mixed spellings: coordination op fans out to the lanes' set (P6)" do
      payload = %{"action" => "coordinate", "target_systems" => ["s1"], :systems => ["s3"]}

      assert :ok = MessageHandler.handle_message("coordination", payload, %{})
      assert_receive {:system1_message, %{"coordinator" => "system2"}}, 1_000
      refute_receive {:system3_message, %{"coordinator" => "system2"}}, 200
    end

    test "a single (non-list) target value is wrapped and delivered" do
      start_coordinator()

      data =
        coordinate(%{
          "type" => "vsm.s2.coordinate",
          "coordination_id" => "q44_single",
          "systems" => "s3"
        })

      assert data["resources_allocated"] == ["s3"]
      assert_receive {:system3_message, %{"coordinator" => "system2"}}, 1_000
    end
  end
end
