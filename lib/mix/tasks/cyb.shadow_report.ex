defmodule Mix.Tasks.Cyb.ShadowReport do
  use Mix.Task

  @shortdoc "Report Goldrush shadow-mode FP/FN stats from the audit log (IP-03)"

  @moduledoc """
  Recomputes every rule's shadow statistics from the Phase 1
  audit log alone and shows whether each rule meets the
  recalibrated promotion bar (Phase 2, §2.4 as recalibrated
  by the WC review, ruled 2026-11-28): fixtures primary for
  both error types; online shadow as ecological validation
  with 100% of the sampled matches labeled and every
  denominator printed; declared drills counting toward online
  matches; and the anti-limbo sunset - a rule at 60 days or
  1,000 traffic-bearing windows without meeting the bar is
  flagged SUNSET: RULING DUE for an explicit retune / drill /
  kill decision instead of sitting in shadow forever.

      mix cyb.shadow_report                 # configured audit dir
      mix cyb.shadow_report --dir priv/audit

  FP share here is 1 - precision over the labeled sample
  (fixtures: over evaluated fixture windows) - not the
  classical false positive rate; each line names its
  denominator. The unlabeled sampled seqs printed per rule
  are the labeling queue: label them with
  `mix cyb.shadow_label --rule <rule> --seq <seq> --label confirmed|false_positive|uncertain`.
  Candidate FNs are surfaced for operator confirmation,
  never auto-counted.

  Like `cyb.audit_verify`, this reads the log through a
  standalone `Cybernetic.Audit.Log` instance when the
  application is not running it - run it while the application
  is stopped, so the chain has exactly one writer.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.ShadowReport

  @doc """
  Runs the report. See the moduledoc for usage.
  """
  @spec run([String.t()]) :: :ok
  def run(args) do
    {opts, _remaining, _invalid} = OptionParser.parse(args, switches: [dir: :string])

    dir =
      Keyword.get(opts, :dir) ||
        Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")

    with_log(dir, fn ->
      entries = Log.entries_between()
      stats = ShadowReport.compute(entries)
      bar = ShadowReport.bar()
      now = System.system_time(:millisecond)

      if stats == %{} do
        IO.puts("No rule verdicts, labels, or summaries in #{dir} yet.")
      else
        stats
        |> Map.values()
        |> Enum.sort_by(& &1.rule)
        |> Enum.each(fn rule_stats -> print_rule(rule_stats, bar, now) end)
      end
    end)

    :ok
  end

  defp print_rule(stats, bar, now) do
    IO.puts("Rule: #{stats.rule}")

    case stats.fixtures do
      nil ->
        IO.puts("  fixtures: none recorded (mix cyb.shadow_fixtures)")

      fx ->
        IO.puts(
          "  fixtures: #{fx.evaluated_windows} windows · TP #{fx.true_positives} · " <>
            "near-miss #{fx.near_miss_negatives} · FP #{fx.false_positives} " <>
            "(share #{format_rate(fx_share(fx))} of windows) · FN #{fx.false_negatives}"
        )
    end

    IO.puts(
      "  online: #{stats.matches} matches (drills #{stats.drill_matches}) · " <>
        "#{stats.traffic_bearing_windows} traffic-bearing windows · " <>
        "sampled #{stats.sampled}, labeled #{stats.sampled_labeled} " <>
        "(FP #{stats.false_positives}, uncertain #{stats.uncertain}) · " <>
        "FP share #{format_rate(stats.fp_share)} of #{stats.confirmed + stats.false_positives} labeled"
    )

    if stats.sampled_unlabeled_seqs != [] do
      IO.puts(
        "  labeling queue (sampled, unlabeled): seqs #{inspect(stats.sampled_unlabeled_seqs)}"
      )
    end

    IO.puts(
      "  incidents #{stats.incidents} · candidate FNs #{length(stats.candidate_fns)}" <>
        if(stats.candidate_fns != [], do: " (seqs #{inspect(stats.candidate_fns)})", else: "") <>
        " · confirmed FNs #{stats.confirmed_fns}" <>
        if(stats.incidents == 0, do: " · recall rests on fixtures (0 incidents)", else: "")
    )

    case ShadowReport.promotion_check(stats, bar, now) do
      :ok ->
        IO.puts("  promotion bar: MET")

      {:error, reasons} ->
        IO.puts("  promotion bar: not met - #{Enum.map_join(reasons, ", ", &Atom.to_string/1)}")
    end

    if ShadowReport.sunset?(stats, bar, now) do
      IO.puts("  SUNSET: RULING DUE - retune, drill, or kill this rule (anti-limbo, WC G4).")
    end
  end

  defp fx_share(%{evaluated_windows: 0}), do: nil
  defp fx_share(fx), do: fx.false_positives / fx.evaluated_windows

  defp format_rate(nil), do: "n/a"
  defp format_rate(rate), do: "#{Float.round(rate * 100, 2)}%"

  # Uses the running log when there is one; otherwise starts a
  # standalone instance for the duration of the task.
  defp with_log(dir, fun) do
    case Process.whereis(Log) do
      nil ->
        {:ok, pid} = Log.start_link(dir: dir)

        try do
          fun.()
        after
          if Process.alive?(pid), do: GenServer.stop(pid)
        end

      _pid ->
        fun.()
    end
  end
end
