defmodule Cybernetic.VSM.System3.RateLimiterTest do
  use ExUnit.Case, async: true

  alias Cybernetic.VSM.System3.RateLimiter

  test "resets consumed budget after the window passes" do
    {:ok, pid} =
      start_supervised(
        {RateLimiter,
         name: nil,
         default_budgets: %{
           test_budget: %{limit: 2, window_ms: 10}
         }}
      )

    assert :ok = RateLimiter.request_tokens(pid, :test_budget, :any, :normal)
    assert {:error, :rate_limited} = RateLimiter.request_tokens(pid, :test_budget, :any, :normal)

    Process.sleep(25)

    assert :ok = RateLimiter.request_tokens(pid, :test_budget, :any, :normal)
  end

  test "accepts :medium priority and consumes 2 tokens (Q-24 regression)" do
    {:ok, pid} =
      start_supervised(
        {RateLimiter,
         name: nil,
         default_budgets: %{
           test_budget: %{limit: 2, window_ms: 60_000}
         }}
      )

    # Before the Q-24 fix this raised CaseClauseError in
    # check_budget_limits/3 (no :medium clause) and killed the
    # RateLimiter process. :medium costs 2 tokens, like :normal,
    # so a limit-2 budget admits exactly one :medium request.
    assert :ok = RateLimiter.request_tokens(pid, :test_budget, :any, :medium)

    assert {:error, :rate_limited} =
             RateLimiter.request_tokens(pid, :test_budget, :any, :medium)

    assert Process.alive?(pid)
  end

  test "supports tuple budget keys for per-client isolation" do
    {:ok, pid} =
      start_supervised(
        {RateLimiter,
         name: nil,
         default_budgets: %{
           mcp_tools: %{limit: 2, window_ms: 60_000}
         }}
      )

    assert :ok = RateLimiter.request_tokens(pid, {:mcp_tools, "client_a"}, :any, :normal)

    assert {:error, :rate_limited} =
             RateLimiter.request_tokens(pid, {:mcp_tools, "client_a"}, :any, :normal)

    assert :ok = RateLimiter.request_tokens(pid, {:mcp_tools, "client_b"}, :any, :normal)
  end
end
