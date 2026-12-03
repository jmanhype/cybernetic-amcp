# Q-26 bar B8 / design §3.5 probe — run on PRISTINE 2a5e070 (unfixed),
# in the minimal test environment, with :os_mon NOT started.
# Records, for each of :disksup.get_disk_data/0 and
# :memsup.get_memory_data/0: exit (with reason), raise, or return value.
{:ok, _} = Application.ensure_all_started(:cybernetic)

started_apps = Application.started_applications() |> Enum.map(&elem(&1, 0))
IO.puts("os_mon_started=#{:os_mon in started_apps}")
IO.puts("disksup_present=#{inspect(Process.whereis(:disksup))}")
IO.puts("memsup_present=#{inspect(Process.whereis(:memsup))}")

probe = fn label, fun ->
  result =
    try do
      {:returned, fun.()}
    rescue
      e -> {:raise, e.__struct__, Exception.message(e)}
    catch
      :exit, reason -> {:exit, reason}
      kind, value -> {:caught, kind, value}
    end

  IO.puts("#{label}=#{inspect(result, limit: 8, printable_limit: 200)}")
end

probe.("disksup_get_disk_data", fn -> :disksup.get_disk_data() end)
probe.("memsup_get_memory_data", fn -> :memsup.get_memory_data() end)
