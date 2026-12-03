defmodule WCQ27.Probe3ProviderTimingTest do
  @moduledoc """
  WC Q-27 probe 3: time a direct provider analyze_episode call with
  base_url at a closed local port; also time the real (default
  base_url) call in this VM's TLS-intercepted environment. Reports
  duration + return shape. No assertions on values.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System4.Episode
  alias Cybernetic.VSM.System4.Providers.Anthropic

  @moduletag capture_log: true

  test "closed port timing" do
    Application.put_env(:cybernetic, Anthropic, base_url: "https://127.0.0.1:59998")
    episode = Episode.new(:classification, "wc probe", %{}, priority: :normal)

    {us, result} = :timer.tc(fn -> Anthropic.analyze_episode(episode, budget: %{}) end)

    IO.inspect(%{duration_ms: div(us, 1000), result: result}, label: "PROBE3-CLOSEDPORT")
  end

  test "default base_url timing (this VM egress)" do
    Application.delete_env(:cybernetic, Anthropic)
    episode = Episode.new(:classification, "wc probe", %{}, priority: :normal)

    {us, result} = :timer.tc(fn -> Anthropic.analyze_episode(episode, budget: %{}) end)

    IO.inspect(%{duration_ms: div(us, 1000), result: result}, label: "PROBE3-DEFAULT")
  end
end
