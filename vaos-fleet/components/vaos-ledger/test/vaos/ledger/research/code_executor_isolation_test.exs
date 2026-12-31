defmodule Vaos.Ledger.Research.CodeExecutorIsolationTest do
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Research.CodeExecutor

  test "raising code_fn returns {:error, _} and the caller survives" do
    code_fn = fn _code, _opts -> raise "boom in code_fn" end

    assert {:error, _reason} = CodeExecutor.execute("code", code_fn)
    # reaching this line proves the caller was not taken down
    assert Process.alive?(self())
  end

  test "exiting code_fn returns {:error, _} and the caller survives" do
    code_fn = fn _code, _opts -> exit(:code_fn_died) end

    assert {:error, _reason} = CodeExecutor.execute("code", code_fn)
    assert Process.alive?(self())
  end

  test "hanging code_fn times out and the caller survives" do
    code_fn = fn _code, _opts ->
      Process.sleep(:infinity)
      {:ok, %{stdout: "", stderr: ""}}
    end

    assert {:error, {:timeout, 50}} = CodeExecutor.execute("code", code_fn, timeout_ms: 50)
    assert Process.alive?(self())
  end

  test "execute_with_retry also survives a raising code_fn" do
    code_fn = fn _code, _opts -> raise "boom" end

    assert {:error, _reason} =
             CodeExecutor.execute_with_retry("code", code_fn, max_attempts: 1)

    assert Process.alive?(self())
  end
end
