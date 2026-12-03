# Boot check: full (non-minimal) tree, AMQP disabled (test env default).
# Asserts the app starts, survives a soak, and the three P0 supervisors
# wired in p0-wire-supervisors are alive in the tree.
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
  Cybernetic.VSM.System2.Coordinator
]

for name <- checks do
  pid = Process.whereis(name)
  IO.puts("CHECK #{inspect(name)} #{if is_pid(pid) and Process.alive?(pid), do: "ALIVE", else: "DEAD"}")
end

IO.puts("SOAK_DONE")
