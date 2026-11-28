defmodule Mix.Tasks.Cyb.ShadowFixtures do
  use Mix.Task

  @shortdoc "Replay tapped shadow traffic into :fixture_run evidence (IP-03)"

  @moduledoc """
  Replays the raw-input tap's recorded traffic from the audit
  log through an isolated Engine and records one
  `:fixture_run` entry per rule - the fixture evidence the
  recalibrated promotion bar treats as primary for both error
  types (WC G4/G5). See `Cybernetic.Goldrush.FixtureReplay`
  for the scoring definitions.

      mix cyb.shadow_fixtures                 # configured audit dir
      mix cyb.shadow_fixtures --dir priv/audit

  Run it while the application is stopped: the replay needs
  the audit log's one-writer rule and an Engine slot of its
  own, and it refuses (fail closed) if either is already
  running.
  """

  alias Cybernetic.Goldrush.FixtureReplay

  @doc """
  Runs the replay. See the moduledoc for usage.
  """
  @spec run([String.t()]) :: :ok
  def run(args) do
    {opts, _remaining, _invalid} = OptionParser.parse(args, switches: [dir: :string])

    dir =
      Keyword.get(opts, :dir) ||
        Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")

    case FixtureReplay.run(dir) do
      {:ok, stats} ->
        stats
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.each(fn {rule, fx} ->
          IO.puts(
            "#{rule}: #{fx.evaluated_windows} windows · TP #{fx.true_positives} · " <>
              "FP #{fx.false_positives} · FN #{fx.false_negatives} · " <>
              "near-miss #{fx.near_miss_negatives} - recorded as :fixture_run"
          )
        end)

        :ok

      {:error, reason} ->
        Mix.raise("fixture replay refused: #{inspect(reason)}")
    end
  end
end
