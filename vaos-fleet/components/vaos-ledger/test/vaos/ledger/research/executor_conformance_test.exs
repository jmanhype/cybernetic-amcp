defmodule Vaos.Ledger.Research.ExecutorConformanceTest do
  @moduledoc """
  Host conformance suite for Executor implementations (item #28).
  Any host executor must pass equivalents of these: fail closed when
  unconfigured, deadline enforced, raises contained, output capped.
  """
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Research.SandboxedExecutor
  alias Vaos.Ledger.Research.Executor.Policy

  defp ok_fn(stdout \\ "ok") do
    fn _code, _opts -> {:ok, %{stdout: stdout, stderr: ""}} end
  end

  test "unconfigured policy fails closed and never invokes code_fn" do
    test_pid = self()

    code_fn = fn _code, _opts ->
      send(test_pid, :code_fn_invoked)
      {:ok, %{stdout: "ran", stderr: ""}}
    end

    assert {:error, :policy_not_configured} = SandboxedExecutor.execute("code", code_fn, nil)
    refute_received :code_fn_invoked
  end

  test "deadline is enforced: hanging code_fn is killed at the policy timeout" do
    code_fn = fn _code, _opts ->
      Process.sleep(:infinity)
      {:ok, %{stdout: "", stderr: ""}}
    end

    policy = %Policy{timeout_ms: 50}
    started = System.monotonic_time(:millisecond)
    assert {:error, {:timeout, 50}} = SandboxedExecutor.execute("code", code_fn, policy)
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed < 2_000
    assert Process.alive?(self())
  end

  test "raises in code_fn are contained and returned as errors" do
    code_fn = fn _code, _opts -> raise "kaboom" end
    assert {:error, _} = SandboxedExecutor.execute("code", code_fn, %Policy{})
    assert Process.alive?(self())
  end

  test "output size cap is enforced" do
    policy = %Policy{max_output_bytes: 10}

    assert {:error, {:output_limit_exceeded, _size, 10}} =
             SandboxedExecutor.execute("code", ok_fn(String.duplicate("x", 100)), policy)
  end

  test "execution within policy limits succeeds" do
    assert {:ok, result} = SandboxedExecutor.execute("code", ok_fn("hello"), %Policy{})
    assert result.stdout == "hello"
  end

  test "unknown network policy fails closed" do
    policy = %Policy{network: :carrier_pigeon}
    assert {:error, _} = SandboxedExecutor.execute("code", ok_fn(), policy)
  end
end

defmodule Vaos.Ledger.Research.PipelineExecutorTest do
  use ExUnit.Case

  alias Vaos.Ledger.Research.{Pipeline, SandboxedExecutor}
  alias Vaos.Ledger.Research.Executor.Policy
  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    path = Path.join(System.tmp_dir!(), "pipeline_exec_#{:rand.uniform(999_999)}.json")
    {:ok, _pid} = Ledger.start_link(path: path)

    on_exit(fn ->
      try do
        if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      File.rm(path)
    end)

    :ok
  end

  defp llm_fn do
    fn _prompt -> {:ok, "TITLE: T\n\nIDEA: idea\n\nRATIONALE: r"} end
  end

  test "pipeline routes code execution through a configured executor" do
    code_fn = fn _code, _opts -> {:ok, %{stdout: "via executor", stderr: ""}} end

    {:ok, state} =
      Pipeline.run(
        ledger: Ledger,
        llm_fn: llm_fn(),
        code_fn: code_fn,
        input: "topic",
        max_iterations: 4,
        executor: SandboxedExecutor,
        executor_policy: %Policy{}
      )

    assert state.status == :completed
    assert state.research.results == "via executor"
  end

  test "pipeline with an executor but no policy fails closed (no code results)" do
    code_fn = fn _code, _opts -> {:ok, %{stdout: "should not run", stderr: ""}} end

    {:ok, state} =
      Pipeline.run(
        ledger: Ledger,
        llm_fn: llm_fn(),
        code_fn: code_fn,
        input: "topic",
        max_iterations: 4,
        executor: SandboxedExecutor
      )

    assert state.status == :completed
    assert state.research.results == ""
  end
end
