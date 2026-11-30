defmodule Cybernetic.VSM.System5.SOPEngineTest do
  use ExUnit.Case

  alias Cybernetic.VSM.System5.SOPEngine

  setup do
    # Start the SOP engine if the application did not (pure
    # GenServer; starts brokerless, supervised per test).
    if Process.whereis(Cybernetic.VSM.System5.SOPEngine) == nil do
      start_supervised!(Cybernetic.VSM.System5.SOPEngine)
    end

    :ok
  end

  # Phase 3 (§3/§4/§6.3): execution is gated. The pre-Phase-3 version of
  # this test executed a freshly created SOP directly; a created SOP is
  # now a draft and drafts execute nothing — the flow is create →
  # dry-run → promote → execute.
  test "create, update, dry-run, promote, execute", context do
    # SOPEngine already started by application
    {:ok, %{id: id, version: 1}} =
      SOPEngine.create(%{
        "name" => "Block IP",
        "steps" => [%{"action" => "tag", "key" => "blocked", "value" => true}]
      })

    # A draft cannot execute live.
    assert {:error, :not_approved} = SOPEngine.execute(id, %{"ip" => "1.2.3.4"})

    {:ok, %{id: ^id, version: 2}} = SOPEngine.update(id, %{"description" => "v2"})

    # The update created a new version; the dry-run floor applies to it.
    assert {:error, :no_dry_run} = SOPEngine.promote(id)

    {:ok, %{result: dry_result}} =
      SOPEngine.execute(id, %{"ip" => "1.2.3.4"}, dry_run: true)

    assert dry_result["blocked"] == true

    {:ok, %{id: ^id, status: "approved"}} = SOPEngine.promote(id)

    {:ok, %{exec_id: _, result: r}} = SOPEngine.execute(id, %{"ip" => "1.2.3.4"})
    assert r["blocked"] == true
  end
end
