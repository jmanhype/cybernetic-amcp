# WC probe P3 — Recursive.Supervisor spawn crash + ETS-restart claim + VM memory
alias Cybernetic.VSM.Recursive.Supervisor, as: RecSup

total_mb = :erlang.memory(:total) / 1_048_576
IO.puts("VM total memory in this bare node: #{Float.round(total_mb, 1)} MB (default child quota: 256 MB)")

{:ok, sup} = RecSup.start_link([])
IO.puts("Recursive.Supervisor started: #{inspect(sup)}")

result =
  try do
    RecSup.spawn_child(%{purpose: "wc_probe"})
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  catch
    :exit, reason -> {:exit, reason}
  end

IO.puts("spawn_child result: #{inspect(result, limit: 8, printable_limit: 200)}")
IO.puts("supervisor alive after spawn attempt? #{Process.alive?(sup)}")

# ETS-restart claim: kill the DynamicSupervisor and restart it.
if Process.alive?(sup) do
  Process.exit(sup, :kill)
  Process.sleep(100)
end

restart =
  try do
    RecSup.start_link([])
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  catch
    :exit, reason -> {:exit, reason}
  end

IO.puts("restart after :kill: #{inspect(restart)}")

case restart do
  {:ok, sup2} ->
    IO.puts("ETS tables after restart: vsm_children=#{inspect(:ets.info(:vsm_children, :size))}")
    Process.exit(sup2, :kill)

  _ ->
    IO.puts("restart failed — design's ETS claim may hold")
end
