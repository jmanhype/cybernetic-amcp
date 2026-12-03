# Boot check (embeddings variant): full (non-minimal) tree, AMQP
# disabled (test env default). Asserts the app starts, survives a
# soak, the P0 supervisors are alive, and — for Axiomatic Design
# couplings #4/#5 — the HNSW index is started by the application and
# the SemanticContainer was handed it (a real semantic search through
# the running container must not return :hnsw_not_configured).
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
  Cybernetic.Intelligence.HNSW.Index
]

for name <- checks do
  pid = Process.whereis(name)
  IO.puts("CHECK #{inspect(name)} #{if is_pid(pid) and Process.alive?(pid), do: "ALIVE", else: "DEAD"}")
end

# The running SemanticContainer must have the index wired: a search
# returns {:ok, _} (possibly empty) or an honest provider error in
# this environment — never :hnsw_not_configured.
case Cybernetic.Content.SemanticContainer.search_similar(
       Cybernetic.Content.SemanticContainer,
       "boot check query"
     ) do
  {:ok, results} ->
    IO.puts("SEARCH_OK #{length(results)} results")

  {:error, :hnsw_not_configured} ->
    IO.puts("SEARCH_FAILED :hnsw_not_configured")

  {:error, reason} ->
    IO.puts("SEARCH_ERROR #{inspect(reason)}")
end

IO.puts("SOAK_DONE")
