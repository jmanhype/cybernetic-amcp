# Boot check variant for coupling #7: full (non-minimal) tree, AMQP
# disabled. Runs the standard soak checks, then asserts the Telegram
# placement: TelegramAgent is alive, appears in
# Supervisor.which_children(System1.Operational), and does NOT appear
# as a direct child of the root supervisor (Cybernetic.Supervisor).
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

alias Cybernetic.VSM.System1.Agents.TelegramAgent
alias Cybernetic.VSM.System1.Operational

agent_pid = Process.whereis(TelegramAgent)

IO.puts(
  "CHECK TelegramAgent #{if is_pid(agent_pid) and Process.alive?(agent_pid), do: "ALIVE", else: "DEAD"}"
)

s1_children =
  case Process.whereis(Operational) do
    nil -> []
    _pid -> Supervisor.which_children(Operational)
  end

s1_ids = Enum.map(s1_children, fn {id, _pid, _type, _mods} -> id end)
IO.puts("PLACEMENT in_operational=#{TelegramAgent in s1_ids}")

root_children =
  case Process.whereis(Cybernetic.Supervisor) do
    nil -> []
    _pid -> Supervisor.which_children(Cybernetic.Supervisor)
  end

root_ids = Enum.map(root_children, fn {id, _pid, _type, _mods} -> id end)
IO.puts("PLACEMENT in_root=#{TelegramAgent in root_ids}")

IO.puts("SOAK_DONE")
