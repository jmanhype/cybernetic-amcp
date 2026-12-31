defmodule Cybernetic.TestSupport.EmbeddingsHTTPServer do
  @moduledoc """
  Minimal one-shot-per-connection HTTP server for hermetic provider
  tests ONLY.

  Listens on an ephemeral localhost port, captures each request
  (method, path, headers, body) for later assertion, and answers with
  whatever the responder fun returns: `{status, body}`. It speaks just
  enough HTTP/1.1 for Req/Finch — this is a test fixture, never a
  production server.
  """

  use GenServer

  @type request :: %{
          method: String.t(),
          path: String.t(),
          headers: %{optional(String.t()) => String.t()},
          body: String.t()
        }

  @type responder ::
          (request() ->
             {non_neg_integer(), String.t()}
             | {non_neg_integer(), [{String.t(), String.t()}], String.t()})

  ## Client API

  @doc """
  Start the server with a `responder` fun.

  Returns `{:ok, pid, base_url}` where `base_url` points at the
  ephemeral port, ready to hand to a provider's `:base_url` config.
  """
  @spec start_link(responder()) :: {:ok, pid(), String.t()}
  def start_link(responder) when is_function(responder, 1) do
    {:ok, pid} = GenServer.start_link(__MODULE__, responder)
    {:ok, port} = GenServer.call(pid, :port)
    {:ok, pid, "http://127.0.0.1:#{port}"}
  end

  @doc "The most recent request the server received, or `nil`."
  @spec last_request(pid()) :: request() | nil
  def last_request(pid), do: GenServer.call(pid, :last_request)

  @doc "How many requests the server has received."
  @spec request_count(pid()) :: non_neg_integer()
  def request_count(pid), do: GenServer.call(pid, :request_count)

  ## Server callbacks

  @impl true
  def init(responder) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen)
    server = self()

    acceptor =
      spawn_link(fn -> accept_loop(listen, responder, server) end)

    {:ok,
     %{
       listen: listen,
       port: port,
       acceptor: acceptor,
       last_request: nil,
       request_count: 0
     }}
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, {:ok, state.port}, state}
  def handle_call(:last_request, _from, state), do: {:reply, state.last_request, state}
  def handle_call(:request_count, _from, state), do: {:reply, state.request_count, state}

  @impl true
  def handle_info({:request_received, request}, state) do
    {:noreply, %{state | last_request: request, request_count: state.request_count + 1}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    :gen_tcp.close(state.listen)
    :ok
  end

  ## Accept loop (runs in its own linked process)

  defp accept_loop(listen, responder, server) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        handle_connection(socket, responder, server)
        accept_loop(listen, responder, server)

      {:error, _closed} ->
        :ok
    end
  end

  defp handle_connection(socket, responder, server) do
    case read_request(socket, "") do
      {:ok, request} ->
        send(server, {:request_received, request})

        {status, extra_headers, body} =
          case responder.(request) do
            {status, body} -> {status, [], body}
            {status, headers, body} -> {status, headers, body}
          end

        extra =
          Enum.map_join(extra_headers, "", fn {name, value} -> "#{name}: #{value}\r\n" end)

        response =
          "HTTP/1.1 #{status} Test\r\n" <>
            extra <>
            "content-type: application/json\r\n" <>
            "content-length: #{byte_size(body)}\r\n" <>
            "connection: close\r\n\r\n" <> body

        :gen_tcp.send(socket, response)
        :gen_tcp.close(socket)

      {:error, _reason} ->
        :gen_tcp.close(socket)
    end
  end

  defp read_request(socket, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      parse_request(socket, acc)
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_request(socket, acc <> data)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp parse_request(socket, raw) do
    [head, body_start] = String.split(raw, "\r\n\r\n", parts: 2)
    [request_line | header_lines] = String.split(head, "\r\n")
    [method, path, _version] = String.split(request_line, " ")

    headers =
      Map.new(header_lines, fn line ->
        [name, value] = String.split(line, ": ", parts: 2)
        {String.downcase(name), value}
      end)

    content_length =
      headers
      |> Map.get("content-length", "0")
      |> String.to_integer()

    with {:ok, body} <- read_body(socket, body_start, content_length) do
      {:ok, %{method: method, path: path, headers: headers, body: body}}
    end
  end

  defp read_body(_socket, acc, content_length) when byte_size(acc) >= content_length do
    {:ok, binary_part(acc, 0, content_length)}
  end

  defp read_body(socket, acc, content_length) do
    case :gen_tcp.recv(socket, 0, 5_000) do
      {:ok, data} -> read_body(socket, acc <> data, content_length)
      {:error, reason} -> {:error, reason}
    end
  end
end
