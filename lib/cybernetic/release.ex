defmodule Cybernetic.Release do
  @moduledoc """
  Release tasks for running migrations and seeds.

  Used by the entrypoint script to run migrations before starting the app:

      bin/cybernetic eval "Cybernetic.Release.migrate()"
      bin/cybernetic eval "Cybernetic.Release.seed()"
  """
  @app :cybernetic

  @doc """
  Run all pending migrations.
  """
  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  @doc """
  Run standing-fleet passes against the RUNNING
  application — the Stage 1 deployment entry point (see
  `docs/../FLEET-DEPLOYMENT-SPEC` in the audit record;
  invoked in the fleet workflow via
  `bin/cybernetic rpc "Cybernetic.Release.fleet_pass()"`,
  and equally usable from any session attached to the
  node, e.g. the Stage 2 daemon host).

  Waits up to `:wait_timeout_ms` (default 60 s) for the
  Fleet process, then runs `:passes` (default 3)
  `Cybernetic.VSM.Node.Fleet.run_once/0` passes spaced by
  `:interval_ms` (default 120 s — the spacing is what lets
  demand move between scans so forecasts calibrate), and
  returns the pass reports (an rpc caller sees them as
  the call's result). A pass that fails is reported in
  place as `%{pass_error: term}` and does not stop the
  remaining passes.
  """
  @spec fleet_pass(keyword()) :: {:ok, [map()]} | {:error, :fleet_not_running}
  def fleet_pass(opts \\ []) do
    passes = Keyword.get(opts, :passes, 3)
    interval_ms = Keyword.get(opts, :interval_ms, 120_000)
    wait_timeout_ms = Keyword.get(opts, :wait_timeout_ms, 60_000)

    if wait_for_fleet(wait_timeout_ms) == :ok do
      {:ok, run_fleet_passes(passes, interval_ms)}
    else
      {:error, :fleet_not_running}
    end
  end

  defp wait_for_fleet(timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for_fleet(deadline)
  end

  defp do_wait_for_fleet(deadline) do
    cond do
      Process.whereis(Cybernetic.VSM.Node.Fleet) != nil ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        :timeout

      true ->
        Process.sleep(500)
        do_wait_for_fleet(deadline)
    end
  end

  defp run_fleet_passes(passes, interval_ms) do
    Enum.map(1..passes, fn index ->
      if index > 1, do: Process.sleep(interval_ms)
      safe_fleet_pass()
    end)
  end

  defp safe_fleet_pass do
    Cybernetic.VSM.Node.Fleet.run_once()
  rescue
    e -> %{pass_error: Exception.message(e)}
  catch
    :exit, reason -> %{pass_error: {:exit, reason}}
  end

  @doc """
  Rollback the last migration.
  """
  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Run database seeds.
  """
  def seed do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          seeds_path = priv_path_for(repo, "seeds.exs")

          if File.exists?(seeds_path) do
            Code.eval_file(seeds_path)
          end
        end)
    end
  end

  @doc """
  Create the database if it doesn't exist.
  """
  def create do
    load_app()

    for repo <- repos() do
      case repo.__adapter__().storage_up(repo.config()) do
        :ok -> IO.puts("Database created for #{inspect(repo)}")
        {:error, :already_up} -> IO.puts("Database already exists for #{inspect(repo)}")
        {:error, term} -> raise "Failed to create database: #{inspect(term)}"
      end
    end
  end

  @doc """
  Drop the database.
  """
  def drop do
    load_app()

    for repo <- repos() do
      case repo.__adapter__().storage_down(repo.config()) do
        :ok -> IO.puts("Database dropped for #{inspect(repo)}")
        {:error, :already_down} -> IO.puts("Database already dropped for #{inspect(repo)}")
        {:error, term} -> raise "Failed to drop database: #{inspect(term)}"
      end
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end

  defp priv_path_for(repo, filename) do
    app = Keyword.get(repo.config(), :otp_app)

    repo_underscore =
      repo
      |> Module.split()
      |> List.last()
      |> Macro.underscore()

    priv_dir = "#{:code.priv_dir(app)}"

    Path.join([priv_dir, repo_underscore, filename])
  end
end
