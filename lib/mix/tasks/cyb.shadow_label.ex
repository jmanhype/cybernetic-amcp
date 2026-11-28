defmodule Mix.Tasks.Cyb.ShadowLabel do
  use Mix.Task

  @shortdoc "Label a Goldrush rule verdict or incident in the audit log (IP-03)"

  @moduledoc """
  Records an operator label in the audit log - the ground
  truth the shadow statistics are computed from (Phase 2,
  §2.3 as recalibrated by the WC review).

  Match labels (`:rule_label` entries):

      mix cyb.shadow_label --rule burst_traffic --seq 123 --label confirmed
      mix cyb.shadow_label --rule burst_traffic --seq 123 --label false_positive --note "deploy window"
      mix cyb.shadow_label --rule burst_traffic --seq 123 --label uncertain
      mix cyb.shadow_label --rule denial_spike --seq 98 --label confirmed_fn

  `--seq` names the entry being labeled: a `:rule_match`
  entry's sequence number for `confirmed` / `false_positive` /
  `uncertain`, or an incident entry's sequence number (as
  surfaced by `mix cyb.shadow_report`) for `confirmed_fn`.
  `:uncertain` labels are excluded from the FP numerator and
  denominator alike.

  Incident labels (`:incident_label` entries) label a *missed
  event* into the record - something no entry exists for:

      mix cyb.shadow_label --rule burst_traffic --label confirmed_fn \\
        --incident-start 2026-11-28T10:00:00Z --incident-end 2026-11-28T10:05:00Z \\
        --note "traffic spike paged a human; no rule fired"

  With `--incident-start`/`--incident-end` (and no `--seq`),
  the label covers an explicit incident window:
  `confirmed_fn` confirms a miss (or witnesses one no system
  incident recorded); `false_alarm` suppresses the incidents
  its window covers. `--actor` defaults to "operator".

  Like `cyb.audit_verify`, this runs against a standalone
  `Cybernetic.Audit.Log` instance when the application is not
  running it - run it while the application is stopped, so the
  chain has exactly one writer.
  """

  alias Cybernetic.Audit.Log

  @match_labels ~w(confirmed false_positive uncertain confirmed_fn)
  @incident_labels ~w(confirmed_fn false_alarm)

  @doc """
  Runs the labeling. See the moduledoc for usage.
  """
  @spec run([String.t()]) :: :ok
  def run(args) do
    {opts, _remaining, _invalid} =
      OptionParser.parse(args,
        switches: [
          dir: :string,
          rule: :string,
          seq: :integer,
          label: :string,
          actor: :string,
          note: :string,
          incident_start: :string,
          incident_end: :string
        ]
      )

    rule = Keyword.get(opts, :rule) || Mix.raise("--rule is required")
    label = Keyword.get(opts, :label) || Mix.raise("--label is required")

    dir =
      Keyword.get(opts, :dir) ||
        Application.get_env(:cybernetic, :audit_log_dir, "priv/audit")

    actor = Keyword.get(opts, :actor, "operator")
    note = Keyword.get(opts, :note, "")

    cond do
      Keyword.has_key?(opts, :incident_start) or Keyword.has_key?(opts, :incident_end) ->
        start = Keyword.get(opts, :incident_start) || Mix.raise("--incident-start is required")
        finish = Keyword.get(opts, :incident_end) || Mix.raise("--incident-end is required")

        unless label in @incident_labels do
          Mix.raise(
            "--label for an incident must be one of: #{Enum.join(@incident_labels, ", ")}"
          )
        end

        with_log(dir, fn ->
          Log.record(:incident_label, %{
            rule: rule,
            label: String.to_atom(label),
            incident_start: start,
            incident_end: finish,
            actor: actor,
            note: note
          })

          {head_seq, _hash} = Log.head()

          IO.puts(
            "Recorded :incident_label for #{rule} at seq #{head_seq} (#{label}, #{start}..#{finish})."
          )
        end)

      true ->
        seq =
          Keyword.get(opts, :seq) ||
            Mix.raise("--seq is required (or use --incident-start/--incident-end)")

        unless label in @match_labels do
          Mix.raise("--label must be one of: #{Enum.join(@match_labels, ", ")}")
        end

        with_log(dir, fn ->
          Log.record(:rule_label, %{
            rule: rule,
            target_seq: seq,
            label: String.to_atom(label),
            actor: actor,
            note: note
          })

          # Flush the cast (the call is queued behind it) so
          # the entry is chained before we stop a standalone log.
          {head_seq, _hash} = Log.head()

          IO.puts(
            "Recorded :rule_label for #{rule} at seq #{head_seq} (target seq #{seq}, #{label})."
          )
        end)
    end

    :ok
  end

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
