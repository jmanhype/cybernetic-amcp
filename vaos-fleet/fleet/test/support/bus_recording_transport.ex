defmodule Cybernetic.VSM.Node.BusRecordingTransport do
  @moduledoc """
  A `Cybernetic.Transport.Behaviour` double for the node
  bus suites: every publish is sent to the registered
  collector pid as
  `{:bus_published, exchange, routing_key, message}` and
  answered `:ok`. Register with `collect/1` (the test pid,
  typically); the registration lives in `:persistent_term`
  and is cleared with `stop_collecting/0`.
  """

  @behaviour Cybernetic.Transport.Behaviour

  @key {__MODULE__, :collector}

  @doc "Route this process's publishes to `pid`."
  @spec collect(pid()) :: :ok
  def collect(pid) when is_pid(pid) do
    :persistent_term.put(@key, pid)
    :ok
  end

  @doc "Stop collecting publishes."
  @spec stop_collecting() :: :ok
  def stop_collecting do
    :persistent_term.erase(@key)
    :ok
  end

  @impl Cybernetic.Transport.Behaviour
  def publish(exchange, routing_key, message, _opts) do
    case :persistent_term.get(@key, nil) do
      nil ->
        :ok

      pid ->
        send(pid, {:bus_published, exchange, routing_key, message})
        :ok
    end
  end
end
