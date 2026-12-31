defmodule Cybernetic.TestSupport.CycleGate do
  @moduledoc """
  Test fixtures for cycle machinery under observe gating: the
  explicitly enabled auto/admission path, spelled out. No
  production bypass — these helpers only set the same owner,
  accept modes, admission flag, budget, and complete hints a
  real enabled instance would carry.
  """

  alias Cybernetic.Workloads.SDLC.{Admission, Intake}

  @owner "example-owner"
  @kinds [:triage, :reviewer, :tester, :coder, :tool]

  @doc "Owner + every kind auto (non-producing, so hints decide), for the given repos."
  def auto!(repos) do
    repos = List.wrap(repos)

    existing = Keyword.get(Application.get_env(:cybernetic, Intake, []), :accept_modes, [])

    Application.put_env(:cybernetic, Intake,
      accept_modes:
        Enum.uniq_by(
          for(repo <- repos, kind <- @kinds, do: {repo, kind, :auto}) ++ existing,
          fn {repo, kind, _mode} -> {repo, kind} end
        ),
      producing_repos: [],
      owner: @owner
    )
  end

  @doc "Restore Intake env (call from on_exit with the setup snapshot)."
  def restore(previous), do: Application.put_env(:cybernetic, Intake, previous)

  @doc "Snapshot Intake env for restore/1."
  def snapshot, do: Application.get_env(:cybernetic, Intake, [])

  @doc """
  A complete owner hint on an item, preserving any work kind,
  scope, or acceptance the fixture already carries. Tool-hinted
  items hint `:tool`; PRs without a kind stay unhinted only when
  `kind` is nil (the shipped PR rule then decides).
  """
  def hint(item, kind \\ :triage) do
    item
    |> Map.put_new(:author, @owner)
    |> Map.put_new(:work, if(is_map(item[:tool]), do: :tool, else: kind))
    |> Map.put_new(:scope, %{paths: ["src/"], max_files: nil})
    |> Map.put_new(:acceptance, %{tests: [], commands: ["true"]})
  end

  def hints(items, kind \\ :triage), do: Enum.map(items, &hint(&1, kind))

  @doc "Wrap a feed so its items carry complete owner hints."
  def feed(fun) do
    fn ->
      case fun.() do
        {:ok, %{items: items} = snapshot} -> {:ok, %{snapshot | items: hints(items)}}
        other -> other
      end
    end
  end

  @doc """
  Enable admission on a node config's target and initialize its
  coder budget (a no-op when already known). Requires the
  belief store the calling test already starts; when it is not
  running, budget initialization is skipped and coder work will
  be refused unknown — tests that need coder start BeliefSet.
  """
  def enabled(config, opts \\ []) do
    config = %{
      config
      | target: Map.put_new(config.target, :admission, enabled: true)
    }

    if Keyword.get(opts, :initialize, true) and
         Process.whereis(Cybernetic.Intelligence.CRDT.BeliefSet) do
      {:ok, settings} = Admission.settings(config)
      _ = Admission.initialize(config, settings)
    end

    config
  end
end
