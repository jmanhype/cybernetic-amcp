# WC probe P1 — can two BEAM nodes on this VM form the configured
# libcluster Gossip cluster? Run on two nodes (wc5a, wc5b) concurrently.
# Each prints its Node.list() over time; decisive line: PEER_SEEN / NO_PEER.
tag = System.get_env("WC_TAG") || "?"
topologies = Application.get_env(:libcluster, :topologies, [])
IO.puts("[#{tag}] topologies: #{inspect(topologies)}")

{:ok, sup} = Cluster.Supervisor.start_link([topologies, [name: WcClusterSup]])
IO.puts("[#{tag}] Cluster.Supervisor up: #{inspect(sup)}; self=#{Node.self()}")

seen =
  Enum.reduce_while(1..15, false, fn i, _ ->
    peers = Node.list()
    IO.puts("[#{tag}] t=#{i * 2}s peers=#{inspect(peers)}")
    if peers != [], do: {:halt, true}, else: (Process.sleep(2_000); {:cont, false})
  end)

IO.puts(if seen, do: "[#{tag}] RESULT: PEER_SEEN", else: "[#{tag}] RESULT: NO_PEER")
