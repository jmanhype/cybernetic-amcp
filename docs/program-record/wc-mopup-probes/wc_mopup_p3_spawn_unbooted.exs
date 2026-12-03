# WC mop-up probe P3 — M6/item 5: the exact failure shape of the
# Recursive VSM's production API when the supervisor is not booted
# (the production state at 07d0c17). Design claims ":noproc exit".
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @07d0c17)
alias Cybernetic.VSM.Recursive.Supervisor, as: Rec

IO.puts("== ETS state before any boot ==")
IO.inspect(:ets.info(:vsm_children, :size), label: ":ets.info(:vsm_children, :size)")
IO.inspect(Process.whereis(Rec), label: "whereis Recursive.Supervisor")

IO.puts("\n== spawn_child/1 unbooted ==")
result =
  try do
    {:returned, Rec.spawn_child(%{purpose: "wc_mopup_probe"})}
  catch
    kind, reason -> {:caught, kind, reason}
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  end

IO.inspect(result, label: "spawn_child unbooted")

IO.puts("\n== list_children/0 unbooted ==")
result2 =
  try do
    {:returned, Rec.list_children()}
  catch
    kind, reason -> {:caught, kind, reason}
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  end

IO.inspect(result2, label: "list_children unbooted")

IO.puts("\n== booted: start_link, spawn, list, kill (the reachable shape) ==")
{:ok, sup} = Rec.start_link([])
IO.inspect(Process.alive?(sup), label: "supervisor alive")
{:ok, child_pid, child_id} = Rec.spawn_child(%{purpose: "wc_mopup_probe"})
IO.inspect({child_id, Process.alive?(child_pid)}, label: "spawned")
IO.inspect(Rec.list_children() |> Enum.map(& &1.id), label: "list_children ids")
IO.inspect(Rec.kill_child(child_id), label: "kill_child")
GenServer.stop(sup)
IO.puts("\nDONE")
