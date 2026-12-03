# Boot check, mop-up branch 3 variant: full (non-minimal) tree, AMQP
# disabled (test env default). Everything boot_check.exs asserts, plus
# the M6 bars: Cybernetic.VSM.Recursive.Supervisor and its Registry
# ALIVE in the booted tree, and a boot-mode spawn smoke through the
# public API (spawn -> child alive -> list_children reflects it ->
# terminate -> gone).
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
  Cybernetic.VSM.Recursive.Supervisor,
  Cybernetic.VSM.Recursive.Registry,
  Cybernetic.VSM.System5.AlgedonicWitness
]

for name <- checks do
  pid = Process.whereis(name)
  IO.puts("CHECK #{inspect(name)} #{if is_pid(pid) and Process.alive?(pid), do: "ALIVE", else: "DEAD"}")
end

alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor

case RecursiveSupervisor.spawn_child(%{purpose: "mopup_boot_smoke"}) do
  {:ok, pid, child_id} ->
    listed = RecursiveSupervisor.list_children()
    reflected = Enum.any?(listed, &(&1.id == child_id and &1.alive))

    IO.puts(
      "SPAWN_SMOKE child=#{child_id} alive=#{Process.alive?(pid)} listed_alive=#{reflected}"
    )

    case RecursiveSupervisor.kill_child(child_id) do
      :ok ->
        gone = RecursiveSupervisor.list_children() |> Enum.all?(&(&1.id != child_id))
        IO.puts("TERMINATE_SMOKE gone=#{gone}")

      other ->
        IO.puts("TERMINATE_SMOKE unexpected #{inspect(other)}")
    end

  other ->
    IO.puts("SPAWN_SMOKE FAILED #{inspect(other)}")
end

IO.puts("SOAK_DONE")
