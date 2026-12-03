# Verification probe P2 — closing-audit charge 2: S4 Service masked
# success. Run with NOTHING booted (the Service process is down by
# construction): both functions must return {:error, :service_unavailable}
# — never the masked {:ok, %{provider: :null, content: "Service not
# available"}} of service.ex:57,68 at 07d0c17.
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @2c1610b)
alias Cybernetic.VSM.System4.{Episode, Service}

IO.inspect(Process.whereis(Service), label: "whereis Service (must be nil)")

r1 =
  try do
    {:returned, Service.route_episode(%{id: "ep-verify-1"})}
  catch
    kind, reason -> {:caught, kind, reason}
  end

IO.inspect(r1, label: "route_episode/1 with Service down")

r2 =
  try do
    {:returned, Service.analyze_episode(%Episode{id: "ep-verify-2", kind: :classification})}
  catch
    kind, reason -> {:caught, kind, reason}
  end

IO.inspect(r2, label: "analyze_episode/1 with Service down")

masked? = fn
  {:returned, {:ok, %{provider: :null}}} -> true
  _ -> false
end

IO.puts("CHECK route_episode honest error: #{if r1 == {:returned, {:error, :service_unavailable}}, do: "PASS", else: "FAIL"}")
IO.puts("CHECK analyze_episode honest error: #{if r2 == {:returned, {:error, :service_unavailable}}, do: "PASS", else: "FAIL"}")
IO.puts("CHECK no masked {:ok, provider: :null} shape: #{if not masked?.(r1) and not masked?.(r2), do: "PASS", else: "FAIL"}")
IO.puts("DONE")
