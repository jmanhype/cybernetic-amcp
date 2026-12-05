defmodule Cybernetic.VSM.System5.SOPExecutionTest do
  @moduledoc """
  Phase 3 branch 2 (§3/§4, WC G4/A1) special bars:

  - a draft SOP — including one just created via the rerouted
    SOPShim path — returns `{:error, :not_approved}` from execute/2;
  - a `create/1` carrying `"status" => "approved"` stores a draft, and
    execute/2 on it returns `{:error, :not_approved}` (forged status);
  - an `update/2` patching `"status"`, or patching `"steps"` on an
    approved SOP, is refused — patch-promotion is impossible, and the
    approved SOP's executed steps are identical to the reviewed ones;
  - an approved SOP with a `publish` step produces exactly one
    message at the Publisher choke point and one `:sop_execution`
    audit entry whose step digest matches its recorded step results;
  - a `dry_run` execution records the would-be publish and sends
    nothing;
  - a shim-converted SOP whose suggestion carried step maps, once
    promoted, executes exactly those steps (non-zero count).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Core.Transport.AMQP.Publisher
  alias Cybernetic.VSM.System4.Episode
  alias Cybernetic.VSM.System5.SOPEngine
  alias Cybernetic.VSM.System5.SOPShim

  setup do
    # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
    dir =
      Path.join(
        System.tmp_dir!(),
        "sop-execution-test-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    fresh_log(dir)

    # SOPEngine is not started by the application in minimal test
    # mode; start one for this module if absent.
    started_engine? =
      case Process.whereis(SOPEngine) do
        nil ->
          {:ok, _pid} = SOPEngine.start_link([])
          true

        _pid ->
          false
      end

    on_exit(fn ->
      if started_engine? do
        case Process.whereis(SOPEngine) do
          nil -> :ok
          pid -> if Process.alive?(pid), do: GenServer.stop(pid)
        end
      end

      case Process.whereis(Log) do
        nil -> :ok
        pid -> if Process.alive?(pid), do: GenServer.stop(pid)
      end

      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  test "draft SOP returns {:error, :not_approved} from execute" do
    {:ok, %{id: id}} =
      SOPEngine.create(%{
        "id" => uid("draft"),
        "steps" => [%{"action" => "tag", "key" => "x", "value" => 1}]
      })

    assert {:error, :not_approved} = SOPEngine.execute(id, %{})
  end

  test "forged-status create stores a draft and cannot execute" do
    id = uid("forged")

    {:ok, %{id: ^id}} =
      SOPEngine.create(%{
        "id" => id,
        "status" => "approved",
        "steps" => [%{"action" => "tag", "key" => "x", "value" => 1}]
      })

    {:ok, stored} = SOPEngine.get(id)
    assert stored["status"] == "draft"
    assert {:error, :not_approved} = SOPEngine.execute(id, %{})
  end

  test "update/2 refuses status patches and step patches on approved SOPs" do
    id = uid("gated")
    steps = [%{"action" => "tag", "key" => "reviewed", "value" => true}]
    {:ok, %{id: ^id}} = SOPEngine.create(%{"id" => id, "steps" => steps})

    # Status can never arrive via update — promotion is the only path.
    assert {:error, :status_via_promotion} = SOPEngine.update(id, %{"status" => "approved"})
    assert {:error, :not_approved} = SOPEngine.execute(id, %{})

    # Promote properly (dry-run of the current version first).
    {:ok, _} = SOPEngine.execute(id, %{}, dry_run: true)
    {:ok, %{status: "approved"}} = SOPEngine.promote(id, operator: "test")

    # Steps of an approved SOP are immutable via update.
    assert {:error, :approved_immutable} =
             SOPEngine.update(id, %{
               "steps" => [%{"action" => "tag", "key" => "swapped", "value" => true}]
             })

    # What executes is exactly what was reviewed.
    {:ok, %{result: result}} = SOPEngine.execute(id, %{})
    assert result["reviewed"] == true
    refute Map.has_key?(result, "swapped")
  end

  test "promote/2 refuses without a dry-run of the current version" do
    id = uid("nodry")
    {:ok, %{id: ^id}} = SOPEngine.create(%{"id" => id, "steps" => []})
    assert {:error, :no_dry_run} = SOPEngine.promote(id)

    # A step edit creates a new version and resets the floor.
    {:ok, _} = SOPEngine.execute(id, %{}, dry_run: true)
    {:ok, %{version: 2}} = SOPEngine.update(id, %{"description" => "edited"})
    assert {:error, :no_dry_run} = SOPEngine.promote(id)
  end

  test "publish step: exactly one choke-point message + one digest-matching audit entry" do
    test_pid = self()
    install_publisher_recorder(test_pid)

    id = uid("publish")

    steps = [
      %{"action" => "publish", "routing_key" => "s3.control", "payload" => %{"k" => "v"}},
      %{"action" => "tag", "key" => "done", "value" => true}
    ]

    {:ok, %{id: ^id}} = SOPEngine.create(%{"id" => id, "steps" => steps})
    {:ok, _} = SOPEngine.execute(id, %{}, dry_run: true)
    {:ok, %{status: "approved"}} = SOPEngine.promote(id, operator: "test")

    # The dry-run sent nothing.
    refute_receive {:publisher_call, _, _, _}, 100

    {:ok, %{exec_id: exec_id, result: result}} = SOPEngine.execute(id, %{}, caller: :operator)
    assert result["done"] == true

    # Exactly one message at the Publisher choke point.
    assert_receive {:publisher_call, "cyb.commands", "s3.control", %{"k" => "v"}}, 1000
    refute_receive {:publisher_call, _, _, _}, 100

    # Exactly one :sop_execution audit entry for this execution, and
    # its digest matches its recorded step results.
    entries =
      await_entries(fn e ->
        e["type"] == "sop_execution" and e["payload"]["exec_id"] == exec_id
      end)

    assert length(entries) == 1
    [entry] = entries
    payload = entry["payload"]
    assert payload["sop_id"] == id
    assert payload["dry_run"] == false
    assert payload["outcome"] == "ok"

    digest =
      :sha256
      |> :crypto.hash(:erlang.term_to_binary(payload["steps"]))
      |> Base.encode16(case: :lower)

    assert payload["steps_digest"] == digest
  end

  test "dry_run records the would-be publish and sends nothing" do
    test_pid = self()
    install_publisher_recorder(test_pid)

    id = uid("drypub")

    steps = [
      %{"action" => "publish", "routing_key" => "s1.ops", "payload" => %{"would" => "be"}}
    ]

    {:ok, %{id: ^id}} = SOPEngine.create(%{"id" => id, "steps" => steps})
    {:ok, %{exec_id: exec_id}} = SOPEngine.execute(id, %{}, dry_run: true)

    refute_receive {:publisher_call, _, _, _}, 200

    entries =
      await_entries(fn e ->
        e["type"] == "sop_execution" and e["payload"]["exec_id"] == exec_id
      end)

    assert length(entries) == 1
    [step] = hd(entries)["payload"]["steps"]
    assert step["would_publish"] == %{"would" => "be"}
    assert step["routing_key"] == "s1.ops"
  end

  test "shim-converted SOP with step maps executes exactly those steps once promoted" do
    episode = %Episode{id: "ep_bar", kind: :anomaly_detection, source_system: :s4}

    suggestion = %{
      "title" => "Step-mapped suggestion",
      "steps" => [
        %{"action" => "tag", "key" => "first", "value" => 1},
        %{"action" => "tag", "key" => "second", "value" => 2}
      ]
    }

    {:ok, [sop_id]} = SOPShim.from_s4(episode, %{sop_suggestions: [suggestion]})
    {:ok, stored} = SOPEngine.get(sop_id)
    assert stored["status"] == "draft"
    assert stored["metadata"]["executable_steps"] == 2
    assert length(stored["steps"]) == 2

    # Just created via the rerouted path: still a draft, cannot execute.
    assert {:error, :not_approved} = SOPEngine.execute(sop_id, %{})

    {:ok, _} = SOPEngine.execute(sop_id, %{}, dry_run: true)
    {:ok, %{status: "approved"}} = SOPEngine.promote(sop_id, operator: "test")
    {:ok, %{result: result}} = SOPEngine.execute(sop_id, %{})
    assert result["first"] == 1
    assert result["second"] == 2
  end

  test "free-text-only suggestion drafts visibly unrunnable (executable_steps: 0)" do
    episode = %Episode{id: "ep_text", kind: :anomaly_detection, source_system: :s4}

    suggestion = %{
      "title" => "Prose only",
      "actions" => ["Review the thing", "Do the other thing"]
    }

    {:ok, [sop_id]} = SOPShim.from_s4(episode, %{sop_suggestions: [suggestion]})
    {:ok, stored} = SOPEngine.get(sop_id)
    assert stored["steps"] == []
    assert stored["metadata"]["executable_steps"] == 0
    assert {:error, :not_approved} = SOPEngine.execute(sop_id, %{})
  end

  test "nested sop runner composes approved SOPs and refuses cycles" do
    inner = uid("inner")
    outer = uid("outer")

    {:ok, %{id: ^inner}} =
      SOPEngine.create(%{
        "id" => inner,
        "steps" => [%{"action" => "tag", "key" => "inner", "value" => true}]
      })

    {:ok, %{id: ^outer}} =
      SOPEngine.create(%{
        "id" => outer,
        "steps" => [
          %{"action" => "sop", "sop_id" => inner},
          %{"action" => "tag", "key" => "outer", "value" => true}
        ]
      })

    {:ok, _} = SOPEngine.execute(inner, %{}, dry_run: true)
    {:ok, _} = SOPEngine.promote(inner)
    {:ok, _} = SOPEngine.execute(outer, %{}, dry_run: true)
    {:ok, _} = SOPEngine.promote(outer)

    {:ok, %{result: result}} = SOPEngine.execute(outer, %{})
    assert result["inner"] == true
    assert result["outer"] == true

    # A self-invoking SOP fails closed instead of looping.
    selfish = uid("selfish")

    {:ok, %{id: ^selfish}} =
      SOPEngine.create(%{"id" => selfish, "steps" => [%{"action" => "sop", "sop_id" => selfish}]})

    # The cycle is caught in dry-run too; the recorded (failed) dry-run
    # still satisfies the promotion floor — the floor is a recorded
    # dry-run execution of the current version, per §6.3.
    assert {:error, {:sop_cycle, ^selfish}} = SOPEngine.execute(selfish, %{}, dry_run: true)
    {:ok, _} = SOPEngine.promote(selfish)
    assert {:error, {:sop_cycle, ^selfish}} = SOPEngine.execute(selfish, %{})
  end

  test "workflow step fails closed while WorkflowHooks is not running" do
    id = uid("wf")

    {:ok, %{id: ^id}} =
      SOPEngine.create(%{
        "id" => id,
        "steps" => [%{"action" => "workflow", "event" => %{"type" => "anything"}}]
      })

    # The workflow runner fails closed in dry-run too (dry-run
    # changes only the publish step's behavior); the recorded failed
    # dry-run satisfies the promotion floor.
    assert {:error, :workflow_hooks_unavailable} = SOPEngine.execute(id, %{}, dry_run: true)
    {:ok, _} = SOPEngine.promote(id)
    assert {:error, :workflow_hooks_unavailable} = SOPEngine.execute(id, %{})
  end

  ## Helpers

  defp uid(prefix), do: "#{prefix}_#{System.unique_integer([:positive])}"

  defp fresh_log(dir) do
    case Process.whereis(Log) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid)
    end

    {:ok, _pid} = Log.start_link(dir: dir)
    :ok
  end

  # Registers a recorder process under the Publisher's name: it speaks
  # just enough of the GenServer call protocol to answer publish/4
  # with :ok and forwards every call to the test process.
  defp install_publisher_recorder(test_pid) do
    case Process.whereis(Publisher) do
      nil -> :ok
      pid -> Process.unregister(Publisher) && Process.exit(pid, :kill)
    end

    recorder =
      spawn(fn -> publisher_loop(test_pid) end)

    Process.register(recorder, Publisher)

    on_exit(fn ->
      case Process.whereis(Publisher) do
        nil -> :ok
        pid -> Process.unregister(Publisher) && Process.exit(pid, :kill)
      end
    end)

    :ok
  end

  defp publisher_loop(test_pid) do
    receive do
      {:"$gen_call", from, {:publish, exchange, routing_key, payload, _opts}} ->
        send(test_pid, {:publisher_call, exchange, routing_key, payload})
        GenServer.reply(from, :ok)
        publisher_loop(test_pid)

      _other ->
        publisher_loop(test_pid)
    end
  end

  # Audit records are casts; poll until the predicate matches (bounded).
  defp await_entries(pred, attempts \\ 40)
  defp await_entries(_pred, 0), do: []

  defp await_entries(pred, attempts) do
    entries = Log.entries_between() |> Enum.filter(pred)

    if entries == [] do
      Process.sleep(50)
      await_entries(pred, attempts - 1)
    else
      entries
    end
  end
end
