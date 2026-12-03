# WC probe P1b (control) — plain Node.connect between the two probe nodes.
# Run on node B with WC_PEER=wc5a@<host>.
peer = System.get_env("WC_PEER")
IO.puts("self=#{Node.self()} attempting connect to #{peer}")
result = Node.connect(String.to_atom(peer))
IO.puts("Node.connect -> #{inspect(result)}; Node.list=#{inspect(Node.list())}")
IO.puts(if result == true, do: "CONTROL: DISTRIBUTION WORKS (only gossip discovery fails)", else: "CONTROL: DISTRIBUTION DEAD")
