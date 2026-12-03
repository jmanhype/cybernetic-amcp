# Boot check variant for coupling #9: full (non-minimal) tree, AMQP
# disabled (test env default). Asserts the standard boot soak passes
# AND the ToolProjection is alive in the tree AND Capabilities
# discovery finds a projected Hermes builtin end-to-end.
Application.put_env(:cybernetic, :minimal_test_mode, false)

case Application.ensure_all_started(:cybernetic) do
  {:ok, _apps} -> IO.puts("BOOT_OK")
  {:error, reason} -> IO.puts("BOOT_FAILED #{inspect(reason)}")
end

Process.sleep(20_000)

checks = [
  Cybernetic.Content.Supervisor,
  Cybernetic.Capabilities.Supervisor,
  Cybernetic.VSM.System3.ControlSupervisor,
  Cybernetic.VSM.Supervisor,
  Cybernetic.VSM.System3.Control,
  Cybernetic.VSM.System2.Coordinator,
  Cybernetic.Capabilities.Registry,
  Cybernetic.Capabilities.ToolProjection,
  Cybernetic.Core.MCP.Hermes.Registry
]

for name <- checks do
  pid = Process.whereis(name)
  IO.puts("CHECK #{inspect(name)} #{if is_pid(pid) and Process.alive?(pid), do: "ALIVE", else: "DEAD"}")
end

case Cybernetic.Capabilities.Registry.get_by_name("generate_nonce") do
  {:ok, cap} ->
    IO.puts(
      "PROJECTED generate_nonce provider=#{inspect(cap.provider)} " <>
        "source=#{inspect(cap.metadata[:source])} embedding=#{if is_list(cap.embedding), do: "YES", else: "NO"}"
    )

  {:error, reason} ->
    IO.puts("PROJECTED generate_nonce MISSING #{inspect(reason)}")
end

case Cybernetic.Capabilities.Registry.discover("cryptographic nonce", threshold: 0.3) do
  {:ok, results} ->
    found = Enum.any?(results, &(&1.name == "generate_nonce"))
    IO.puts("DISCOVER generate_nonce #{if found, do: "FOUND", else: "NOT_FOUND"}")

  {:error, reason} ->
    IO.puts("DISCOVER ERROR #{inspect(reason)}")
end

IO.puts("SOAK_DONE")
