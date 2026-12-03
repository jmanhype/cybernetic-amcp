# Boot soak with the Magg MCP bridge ENABLED: full (non-minimal)
# tree, AMQP disabled, magg gate on with the real sidecar paths.
Application.put_env(:cybernetic, :minimal_test_mode, false)
Application.put_env(:cybernetic, :amqp, enabled: false)

Application.put_env(:cybernetic, :magg,
  enabled: true,
  command: "/home/hatch/workspace/magg-sidecar/venv/bin/magg",
  args: ["serve"],
  cd: "/home/hatch/workspace/magg-sidecar"
)

{:ok, _} = Application.ensure_all_started(:cybernetic)
Process.sleep(20_000)

checks = [
  {"MAGGAdapter", Cybernetic.MCP.MAGGAdapter},
  {"MaggClient", Cybernetic.Core.MCP.MaggClient},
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

tool_check =
  case Cybernetic.Core.MCP.Hermes.Registry.get_tool("magg_magg_status") do
    {:ok, tool} ->
      IO.puts("magg_magg_status registered: YES (remote=#{tool.metadata.remote_name})")
      true

    other ->
      IO.puts("magg_magg_status registered: NO (#{inspect(other)})")
      false
  end

invoke_check =
  case Cybernetic.Core.MCP.Hermes.Registry.invoke_tool("magg_magg_status", %{}) do
    {:ok, result} ->
      text = result |> Map.get("content", []) |> Enum.map_join(" ", & &1["text"])
      ok = String.contains?(text, "\"tools\"")
      IO.puts("live invoke through registry: #{if ok, do: "OK (status payload)", else: "UNEXPECTED RESULT"}")
      ok

    other ->
      IO.puts("live invoke through registry: FAILED #{inspect(other)}")
      false
  end

if Enum.all?(results) and tool_check and invoke_check do
  IO.puts("BOOT_CHECK_MAGG: PASS")
else
  IO.puts("BOOT_CHECK_MAGG: FAIL")
  System.halt(1)
end
