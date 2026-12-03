# Boot soak with the Craft MCP bridge ENABLED but the configured
# binary MISSING: full (non-minimal) tree, AMQP disabled.
#
# Proves the gate-on degradation the CraftBridge hardening bought:
# the app BOOTS (no failed_to_start_child), the bridge stays alive
# with no client, zero craft tools register, the failure is one
# logged error line, and there is no restart churn (the bridge pid
# is stable across the soak).
Application.put_env(:cybernetic, :minimal_test_mode, false)
Application.put_env(:cybernetic, :amqp, enabled: false)

Application.put_env(:cybernetic, :craft_mcp,
  enabled: true,
  command: "/nonexistent/craft-anything-cli",
  args: ["--deep", "mcp"],
  toolsets: ["native", "browser"]
)

boot =
  case Application.ensure_all_started(:cybernetic) do
    {:ok, _apps} ->
      IO.puts("BOOT_OK")
      :ok

    {:error, reason} ->
      IO.puts("BOOT_FAILED #{inspect(reason)}")
      :error
  end

Process.sleep(10_000)
bridge_pid_1 = Process.whereis(Cybernetic.Core.MCP.CraftBridge)
Process.sleep(10_000)
bridge_pid_2 = Process.whereis(Cybernetic.Core.MCP.CraftBridge)

bridge_alive = is_pid(bridge_pid_2)
IO.puts("CraftBridge: #{if bridge_alive, do: "ALIVE", else: "DEAD"}")

stable = bridge_alive and bridge_pid_1 == bridge_pid_2

IO.puts(
  "CraftBridge pid stable (no restart churn): " <>
    if(stable, do: "YES", else: "NO (#{inspect(bridge_pid_1)} -> #{inspect(bridge_pid_2)})")
)

client_absent = Process.whereis(Cybernetic.Core.MCP.CraftClient) == nil
IO.puts("CraftClient absent: #{if client_absent, do: "YES", else: "NO"}")

registry_alive = Process.whereis(Cybernetic.Core.MCP.Hermes.Registry) != nil
IO.puts("MCP Registry: #{if registry_alive, do: "ALIVE", else: "DEAD"}")

tool_count =
  case Cybernetic.Core.MCP.Hermes.Registry.list_tools() do
    {:ok, tools} -> Enum.count(tools, &String.starts_with?(&1.name, "craft_"))
    _other -> -1
  end

IO.puts("craft_* tools registered: #{tool_count}")

if boot == :ok and bridge_alive and stable and client_absent and registry_alive and
     tool_count == 0 do
  IO.puts("BOOT_CHECK_CRAFT_MISSING: PASS")
else
  IO.puts("BOOT_CHECK_CRAFT_MISSING: FAIL")
  System.halt(1)
end
