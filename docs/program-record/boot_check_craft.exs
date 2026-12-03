# Boot soak with the Craft MCP bridge ENABLED: full (non-minimal) tree,
# AMQP disabled, craft_mcp gate on with the real binary path.
Application.put_env(:cybernetic, :minimal_test_mode, false)
Application.put_env(:cybernetic, :amqp, enabled: false)
Application.put_env(:cybernetic, :craft_mcp,
  enabled: true,
  command: Path.expand("~/.local/bin/craft-anything-cli"),
  args: ["--deep", "mcp"]
)

{:ok, _} = Application.ensure_all_started(:cybernetic)
Process.sleep(20_000)

checks = [
  {"CraftBridge", Cybernetic.Core.MCP.CraftBridge},
  {"MCP Registry", Cybernetic.Core.MCP.Hermes.Registry},
  {"Content Supervisor", Cybernetic.Content.Supervisor},
  {"VSM Supervisor", Cybernetic.VSM.Supervisor}
]

results =
  Enum.map(checks, fn {label, mod} ->
    alive = Process.whereis(mod) != nil
    IO.puts("#{label}: #{if alive, do: "ALIVE", else: "DEAD"}")
    alive
  end)

widened_check =
  case {Cybernetic.Core.MCP.Hermes.Registry.get_tool("craft_native_call_graph_show"),
        Cybernetic.Core.MCP.Hermes.Registry.get_tool("craft_web_site_open")} do
    {{:ok, _}, {:ok, _}} ->
      IO.puts("widened toolsets registered: YES (native + browser)")
      true

    other ->
      IO.puts("widened toolsets registered: NO (#{inspect(other)})")
      false
  end

tool_check =
  case Cybernetic.Core.MCP.Hermes.Registry.get_tool("craft_core_session_show") do
    {:ok, tool} ->
      IO.puts("craft_core_session_show registered: YES (remote=#{tool.metadata.remote_name})")
      true

    other ->
      IO.puts("craft_core_session_show registered: NO (#{inspect(other)})")
      false
  end

invoke_check =
  case Cybernetic.Core.MCP.Hermes.Registry.invoke_tool("craft_core_session_show", %{}) do
    {:ok, result} ->
      text = result |> Map.get("content", []) |> Enum.map_join(" ", & &1["text"])
      ok = String.contains?(text, "0.6")
      IO.puts("live invoke through registry: #{if ok, do: "OK (0.6 in result)", else: "UNEXPECTED RESULT"}")
      ok

    other ->
      IO.puts("live invoke through registry: FAILED #{inspect(other)}")
      false
  end

if Enum.all?(results) and tool_check and widened_check and invoke_check do
  IO.puts("BOOT_CHECK_CRAFT: PASS")
else
  IO.puts("BOOT_CHECK_CRAFT: FAIL")
  System.halt(1)
end
