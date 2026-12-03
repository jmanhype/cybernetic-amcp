defmodule WCQ27.Probe3bConnectTest do
  @moduledoc "WC Q-27 probe 3b: raw connect timing to a closed local port."
  use ExUnit.Case, async: false

  @moduletag capture_log: true
  @moduletag timeout: 120_000

  test "raw gen_tcp to closed port" do
    {us, result} =
      :timer.tc(fn ->
        :gen_tcp.connect(~c"127.0.0.1", 59998, [:binary, active: false], 5_000)
      end)

    IO.inspect(%{duration_ms: div(us, 1000), result: result}, label: "PROBE3B-GENTCP")
  end

  test "hackney via HTTPoison to closed port, 10s recv cap" do
    {us, result} =
      :timer.tc(fn ->
        HTTPoison.post("https://127.0.0.1:59998/v1/messages", "{}", [],
          timeout: 5_000,
          recv_timeout: 5_000
        )
      end)

    IO.inspect(%{duration_ms: div(us, 1000), result: result}, label: "PROBE3B-HACKNEY")
  end
end
