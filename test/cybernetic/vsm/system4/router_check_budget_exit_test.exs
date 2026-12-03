defmodule Cybernetic.VSM.System4.RouterCheckBudgetExitTest do
  @moduledoc """
  Q-36: `Router.check_budget/2` wraps its `RateLimiter.request_tokens/3`
  call — a `GenServer.call` — in a function-level `rescue`. A dead, hung,
  or mid-call-dying RateLimiter does not raise; it EXITS the caller, and
  `rescue` cannot see an exit. Before the fix, the exit propagated out of
  `check_budget/2`, out of `route/2`, and killed whichever process called
  the Router before any provider was attempted.

  These tests exercise the missing-limiter case the existing
  `router_test.exs` check_budget test only claims in a comment (the
  limiter is running there, so the case is never hit). The fix adds
  `catch :exit` alongside the `rescue`, degrading to the documented
  fallback `:ok` — the limiter made no budget decision, so none is
  fabricated. Mirrors the S4 Service path's `check_rate_limit/1`, which
  already catches exactly this for the identical call.

  `async: false`: these tests terminate / impersonate the named
  RateLimiter singleton, so they must not run concurrently with other
  budget consumers. Every supervision mutation is restored in `on_exit`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.System3.RateLimiter
  alias Cybernetic.VSM.System4.{Episode, Router}
  alias Cybernetic.VSM.System4.Providers.Null

  @supervisor Cybernetic.Supervisor

  setup do
    on_exit(fn -> restore_limiter() end)
    :ok
  end

  # Terminate the real RateLimiter child under its supervisor so OTP
  # does not restart it mid-assertion (restart happens in on_exit).
  defp stop_limiter do
    assert {:ok, _pid} = {:ok, Process.whereis(RateLimiter)}
    :ok = Supervisor.terminate_child(@supervisor, RateLimiter)
    assert Process.whereis(RateLimiter) == nil
  end

  # Replace the limiter with a name-registered stub that accepts calls
  # and never replies, so GenServer.call exits with {:timeout, _}.
  defp start_hung_stub do
    stop_limiter()

    stub = spawn(fn -> hung_loop() end)

    Process.register(stub, RateLimiter)
    assert Process.whereis(RateLimiter) == stub
    stub
  end

  defp hung_loop do
    receive do
      _ -> hung_loop()
    end
  end

  defp restore_limiter do
    supervised_pid =
      @supervisor
      |> Supervisor.which_children()
      |> Enum.find_value(fn
        {RateLimiter, pid, _type, _modules} when is_pid(pid) -> pid
        _other -> nil
      end)

    case Process.whereis(RateLimiter) do
      nil ->
        :ok

      pid when pid == supervised_pid ->
        :ok

      pid ->
        # A hung stub impersonating the limiter: kill it and wait for
        # the name to actually unregister before restarting the child
        # (Process.exit is asynchronous).
        Process.exit(pid, :kill)
        wait_for(fn -> Process.whereis(RateLimiter) == nil end)
    end

    if Process.whereis(RateLimiter) == nil do
      Supervisor.restart_child(@supervisor, RateLimiter)
    end

    wait_for(fn -> limiter_callable?() end)
    if limiter_callable?(), do: RateLimiter.reset_budget(:s4_llm)
    :ok
  end

  defp limiter_callable? do
    if Process.whereis(RateLimiter) == nil do
      false
    else
      RateLimiter.budget_status(:s4_llm)
      true
    end
  catch
    :exit, _ -> false
  end

  defp wait_for(fun, attempts \\ 100)
  defp wait_for(_fun, 0), do: :timeout

  defp wait_for(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(20)
      wait_for(fun, attempts - 1)
    end
  end

  defp drain_budget do
    RateLimiter.reset_budget(:s4_llm)

    Enum.reduce_while(1..300, :ok, fn _, _ ->
      case RateLimiter.request_tokens(:s4_llm, :test, :critical) do
        :ok -> {:cont, :ok}
        {:error, :rate_limited} -> {:halt, :drained}
      end
    end)

    assert {:error, :rate_limited} = RateLimiter.request_tokens(:s4_llm, :test, :critical)
  end

  describe "dead RateLimiter (noproc exit)" do
    test "check_budget/2 returns :ok and the caller survives" do
      episode = Episode.new(:policy_review, "Q36 dead limiter budget", %{})
      stop_limiter()

      assert :ok = Router.check_budget(:anthropic, episode)
      assert Process.alive?(self())
    end

    test "route/2 still reaches the Null provider and the caller survives" do
      episode = Episode.new(:policy_review, "Q36 dead limiter route", %{})
      stop_limiter()

      assert {:ok, _result, %{provider: :null, attempts: 1}} =
               Router.route(episode, override_chain: [:null])

      assert Process.alive?(self())
    end
  end

  describe "hung RateLimiter (timeout exit)" do
    test "check_budget/2 returns :ok after the call timeout and the caller survives" do
      episode = Episode.new(:policy_review, "Q36 hung limiter budget", %{})
      start_hung_stub()

      assert :ok = Router.check_budget(:anthropic, episode)
      assert Process.alive?(self())
    end
  end

  describe "live RateLimiter (positive controls — behaviour unchanged)" do
    test "check_budget/2 returns :ok when budget is available" do
      episode = Episode.new(:policy_review, "Q36 live limiter budget", %{})
      RateLimiter.reset_budget(:s4_llm)

      assert :ok = Router.check_budget(:anthropic, episode)
    end

    test "check_budget/2 denies on an exhausted budget and try_provider/5 converts it" do
      episode = Episode.new(:policy_review, "Q36 drained budget", %{})
      drain_budget()

      assert {:error, :budget_exhausted} = Router.check_budget(:anthropic, episode)

      assert {:error, :rate_limited} =
               Router.try_provider(episode, Null, :null, [], 0)
    end
  end
end
