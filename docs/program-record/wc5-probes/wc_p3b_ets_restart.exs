# WC probe P3b — does Recursive.Supervisor restart after :kill crash on :ets.new?
alias Cybernetic.VSM.Recursive.Supervisor, as: RecSup

{:ok, sup} = RecSup.start_link([])
Process.unlink(sup)
Process.exit(sup, :kill)
Process.sleep(150)
IO.puts("after kill: vsm_children table exists? #{:ets.info(:vsm_children) != :undefined}")

restart =
  try do
    RecSup.start_link([])
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  catch
    :exit, reason -> {:exit, reason}
  end

IO.puts("restart result: #{inspect(restart)}")

case restart do
  {:ok, sup2} ->
    IO.puts("RESULT: restart OK — :ets.new in init did NOT raise (tables died with owner)")
    Process.unlink(sup2)
    Process.exit(sup2, :kill)

  other ->
    IO.puts("RESULT: restart failed: #{inspect(other)} — design's ETS claim holds")
end
