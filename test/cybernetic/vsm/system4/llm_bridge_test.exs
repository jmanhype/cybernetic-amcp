defmodule Cybernetic.VSM.System4.LLMBridgeTest do
  use ExUnit.Case

  defmodule Dummy do
    @behaviour Cybernetic.VSM.System4.LLMProvider
    def analyze_episode(ep, _),
      do: {:ok, %{summary: "ok #{ep["id"]}", recommendations: [], sop_suggestions: []}}
  end

  test "LLMBridge process is running" do
    # Start the bridge if the application did not (it was
    # previously allowed to be silently absent: an if/else that
    # asserted nothing in the absent branch).
    pid =
      case Process.whereis(Cybernetic.VSM.System4.LLMBridge) do
        nil -> start_supervised!(Cybernetic.VSM.System4.LLMBridge)
        pid -> pid
      end

    assert is_pid(pid)
    assert Process.alive?(pid)
  end
end
