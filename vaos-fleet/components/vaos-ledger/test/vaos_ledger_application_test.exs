defmodule VaosLedger.ApplicationTest do
  @moduledoc """
  Item 18 (P1): `VaosLedger.Application` must honour app-env config —
  in particular `skip_ledger_start` from config/config.exs — instead of
  branching on `Mix.env() == :test`.
  """
  use ExUnit.Case, async: false

  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    on_exit(fn -> restart_app_with(skip: true) end)
    :ok
  end

  defp restart_app_with(opts) do
    Application.stop(:vaos_ledger)

    case Keyword.fetch(opts, :skip) do
      {:ok, skip} -> Application.put_env(:vaos_ledger, :skip_ledger_start, skip)
      :error -> Application.delete_env(:vaos_ledger, :skip_ledger_start)
    end

    case Keyword.fetch(opts, :path) do
      {:ok, path} -> Application.put_env(:vaos_ledger, :ledger_path, path)
      :error -> Application.delete_env(:vaos_ledger, :ledger_path)
    end

    {:ok, _} = Application.ensure_all_started(:vaos_ledger)
    :ok
  end

  defp ledger_children do
    VaosLedger.Supervisor
    |> Supervisor.which_children()
    |> Enum.map(fn {id, _pid, _type, _modules} -> id end)
  end

  test "skip_ledger_start: true starts the supervisor without the ledger" do
    restart_app_with(skip: true)
    assert Process.whereis(VaosLedger.Supervisor)
    assert Ledger |> Process.whereis() |> is_nil()
    refute Ledger in ledger_children()
  end

  test "skip_ledger_start: false starts the ledger at the configured path" do
    path =
      Path.join(
        System.tmp_dir!(),
        "ledger_app_test_#{:erlang.unique_integer([:positive])}.json"
      )

    restart_app_with(skip: false, path: path)
    assert pid = Process.whereis(Ledger)
    assert is_pid(pid)
    assert Ledger in ledger_children()
    assert Ledger.state().path == path
    File.rm(path)
  end

  test "absent skip_ledger_start defaults to starting the ledger" do
    path =
      Path.join(
        System.tmp_dir!(),
        "ledger_app_test_#{:erlang.unique_integer([:positive])}.json"
      )

    restart_app_with(path: path)
    assert Process.whereis(Ledger)
    File.rm(path)
  end
end
