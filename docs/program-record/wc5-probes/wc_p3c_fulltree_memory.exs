# WC probe P3c — full-tree resting memory vs the governor's 256 MB default quota.
Application.put_env(:cybernetic, :minimal_test_mode, false)

case Application.ensure_all_started(:cybernetic) do
  {:ok, _} -> IO.puts("BOOT_OK")
  {:error, reason} -> IO.puts("BOOT_FAILED #{inspect(reason)}")
end

Process.sleep(5_000)
mb = :erlang.memory(:total) / 1_048_576
IO.puts("FULL-TREE VM total memory: #{Float.round(mb, 1)} MB (governor default child quota: 256 MB)")
IO.puts(if mb > 256, do: "RESULT: resting VM total EXCEEDS default quota — governor self-kill premise holds", else: "RESULT: resting VM total under quota — self-kill premise fails at rest")
IO.puts("LamportClock running (AMQP disabled boot)? #{inspect(Process.whereis(Cybernetic.Transport.AMQP.LamportClock))}")
IO.puts("ClusterSupervisor running? #{inspect(Process.whereis(Cybernetic.ClusterSupervisor))}")
