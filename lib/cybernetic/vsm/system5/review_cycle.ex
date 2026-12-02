defmodule Cybernetic.VSM.System5.ReviewCycle do
  @moduledoc """
  The §3.8 review loop (Phase 3 §2, IP-38): S5's periodic,
  evidence-cited review of what the system actually did.

  On a configurable cadence (default hourly — a *review* cadence,
  not the audit log's recording cadence) the cycle:

  1. reads the period's audit entries (`Audit.Log.entries_between/2`
     is a timestamp-range query; the period's seq range is *derived*
     from the returned entries and findings cite that range);
  2. computes deterministic findings first — no LLM: budget-denial
     clusters with no covering policy (Policy Gap), interventions
     whose reason recurs (SOP Inefficiency), causality violations
     and algedonic storms (New Risk Identified — clusters whose
     window opens with a component restart are discounted, per the
     Lamport clock's documented restart regressions), and recorded
     `:policy_violation` entries (Compliance Breach — computable
     only since branch 3's G3 seam records them);
  3. hands Policy Gap proposals to PolicyIntelligence's
     `recommend_governance/2` — its first caller — and carries the
     detector output (conflicts/overlaps) in the finding's evidence;
  4. records every finding as a `:policy_finding` audit entry and
     casts it to WorkflowHooks (feed (b), §5) when hooks are running;
  5. drafts — never promotes, never activates, never executes. An
     SOP Inefficiency finding becomes a draft SOP via
     `SOPShim.from_finding/1`; a Policy Gap finding becomes a draft
     policy artifact via `PolicyDraft.from_finding/1`, registered
     under the `:proposal` kind — a sketch refused by construction
     (never evaluable, never shadow-verdicted, never activatable).
     Both carry provenance pointing at the finding's audit seq, and
     the policy draft carries the judge's output verbatim. Both
     drafting arms are guarded: a drafting dependency (SOPEngine,
     Pipeline) that is down degrades that arm to a reported skip
     (`drafts` / `policy_drafts` in the report) instead of killing
     the cycle. Promotion of anything the loop drafts stays with
     the operator.

  The loop also carries the shadow-evaluation call site for
  `:operational` artifacts (§6.3): a guarded call to the function
  branch 4's Pipeline provides, so either merge order compiles; the
  verdicts themselves are recorded by that function, not here.

  Honesty limit (§2.3), inherited from the log: the loop reads the
  audit record, and the record's known limit is omission. A finding
  of "no incidents" means "no *recorded* incidents"; findings cite
  whether their evidence class is independently witnessed or
  self-reported.
  """

  use GenServer

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.Pipeline
  alias Cybernetic.VSM.System5.PolicyDraft
  alias Cybernetic.VSM.System5.PolicyIntelligence
  alias Cybernetic.VSM.System5.SOPEngine
  alias Cybernetic.VSM.System5.SOPShim

  @default_interval_ms 3_600_000
  @default_denial_threshold 3
  @default_intervention_threshold 3
  @default_storm_threshold 10

  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc """
  Runs one review cycle synchronously and returns its report:
  `%{findings: [...], drafts: [sop_id], policy_drafts: [entry],
  seq_range: {lo, hi} | nil, entries: count,
  shadow_evaluation: term}`, where each `policy_drafts` entry
  accounts for one Policy Gap finding — drafted (artifact id and
  version) or skipped with its reason. Options: `:from`,
  `:to` (DateTime bounds; default the window since the last cycle),
  `:corpus` (policy maps for the judge step; default the guarded
  Pipeline read), and the threshold overrides `:denial_threshold`,
  `:intervention_threshold`, `:storm_threshold`.
  """
  def run_cycle(opts \\ []) do
    GenServer.call(__MODULE__, {:run_cycle, opts}, 30_000)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    config = Application.get_env(:cybernetic, :review_cycle, [])

    interval_ms =
      Keyword.get(opts, :interval_ms, Keyword.get(config, :interval_ms, @default_interval_ms))

    state = %{
      interval_ms: interval_ms,
      window_from: DateTime.utc_now(),
      thresholds: %{
        denial: threshold(opts, config, :denial_threshold, @default_denial_threshold),
        intervention:
          threshold(opts, config, :intervention_threshold, @default_intervention_threshold),
        storm: threshold(opts, config, :storm_threshold, @default_storm_threshold)
      },
      drafted: MapSet.new()
    }

    if Keyword.get(opts, :schedule, true) and interval_ms > 0 do
      Process.send_after(self(), :review_tick, interval_ms)

      # Phase 5 (§3.1): Class H self-registration with the Zombie
      # Detector — heartbeat-only, judged on heartbeat + memory
      # with a timeout sized to this cycle's own tick (2x the
      # interval). Best-effort; never crashes this init.
      Cybernetic.Intelligence.Zombie.Detector.register_self(%{
        name: "ReviewCycle",
        class: :heartbeat,
        timeout_ms: interval_ms * 2
      })
    end

    {:ok, state}
  end

  @impl true
  def handle_call({:run_cycle, opts}, _from, state) do
    {report, state} = execute_cycle(state, opts)
    {:reply, {:ok, report}, state}
  end

  @impl true
  def handle_info(:review_tick, state) do
    # Phase 5 (§3.1): the tick itself is this singleton's liveness
    # evidence for its Class H registration.
    Cybernetic.Intelligence.Zombie.Detector.heartbeat_self()

    {_report, state} = execute_cycle(state, [])
    Process.send_after(self(), :review_tick, state.interval_ms)
    {:noreply, state}
  end

  # The cycle

  defp execute_cycle(state, opts) do
    to = Keyword.get(opts, :to, DateTime.utc_now())
    from = Keyword.get(opts, :from, state.window_from)
    entries = Log.entries_between(from, to)
    seq_range = derive_seq_range(entries)

    {corpus, corpus_status, corpus_versions} = resolve_corpus(opts)
    thresholds = Map.merge(state.thresholds, threshold_overrides(opts))

    candidates =
      deterministic_findings(entries, thresholds, corpus_status) ++
        compliance_findings(entries)

    candidates = judge_policy_gaps(candidates, corpus)

    findings = record_findings(candidates, corpus_versions)
    {drafts, drafted} = draft_sops(findings, state.drafted)
    {policy_drafts, drafted} = draft_policy_artifacts(findings, drafted)
    Enum.each(findings, &cast_finding_to_hooks/1)
    shadow = shadow_evaluate_operational()

    report = %{
      findings: findings,
      drafts: drafts,
      policy_drafts: policy_drafts,
      seq_range: seq_range,
      entries: length(entries),
      corpus: corpus_status,
      shadow_evaluation: shadow
    }

    {report, %{state | window_from: to, drafted: drafted}}
  end

  defp derive_seq_range([]), do: nil

  defp derive_seq_range(entries) do
    seqs = Enum.map(entries, & &1["seq"])
    {Enum.min(seqs), Enum.max(seqs)}
  end

  # Corpus: an explicit option wins; otherwise the guarded Pipeline
  # read (branch 4 provides active_corpus/0 — until it lands, and
  # whenever the store is down, the corpus is absent and Policy Gap
  # findings are labeled corpus-absent, per §2.1). Returns the
  # judge-facing policy maps, the status, and the corpus versions
  # findings cite.
  defp resolve_corpus(opts) do
    case Keyword.fetch(opts, :corpus) do
      {:ok, corpus} when is_list(corpus) ->
        {corpus, :provided, Enum.map(corpus, &policy_label/1)}

      _ ->
        if Code.ensure_loaded?(Pipeline) and function_exported?(Pipeline, :active_corpus, 0) and
             Process.whereis(Pipeline) != nil do
          case Pipeline.active_corpus() do
            {:ok, artifacts} when is_list(artifacts) ->
              {judge_corpus(artifacts), :pipeline, Enum.map(artifacts, &artifact_label/1)}

            _ ->
              {[], :absent, []}
          end
        else
          {[], :absent, []}
        end
    end
  end

  # The judge consumes policy maps; artifacts contribute their
  # compiled form when it is a map (§6.4.3's corpus readers).
  defp judge_corpus(artifacts) do
    Enum.flat_map(artifacts, fn
      %{compiled: compiled} when is_map(compiled) -> [compiled]
      %{"compiled" => compiled} when is_map(compiled) -> [compiled]
      _other -> []
    end)
  end

  defp artifact_label(artifact) when is_map(artifact) do
    id = Map.get(artifact, :id) || Map.get(artifact, "id") || "unknown"
    version = Map.get(artifact, :version) || Map.get(artifact, "version")
    if version, do: "#{id}@#{version}", else: to_string(id)
  end

  defp policy_label(policy) when is_map(policy) do
    Map.get(policy, "id") || Map.get(policy, :id) || Map.get(policy, "name") ||
      Map.get(policy, :name) || "unknown"
  end

  # Deterministic findings (§2.1 step 2)

  defp deterministic_findings(entries, thresholds, corpus_status) do
    denial_findings(entries, thresholds.denial, corpus_status) ++
      intervention_findings(entries, thresholds.intervention) ++
      risk_findings(entries, thresholds.storm)
  end

  defp denial_findings(entries, threshold, corpus_status) do
    entries
    |> Enum.filter(&(&1["type"] == "budget_denial"))
    |> Enum.group_by(fn e ->
      {e["payload"]["budget_key"], e["payload"]["resource_type"]}
    end)
    |> Enum.filter(fn {_key, group} -> length(group) >= threshold end)
    |> Enum.map(fn {{budget_key, resource_type}, group} ->
      %{
        category: "Policy Gap",
        summary:
          "#{length(group)} budget denials for #{resource_type} (#{budget_key}) " <>
            "with no covering policy in the active corpus",
        source: :deterministic,
        evidence: %{
          seq_from: group |> Enum.map(& &1["seq"]) |> Enum.min(),
          seq_to: group |> Enum.map(& &1["seq"]) |> Enum.max(),
          count: length(group),
          budget_key: budget_key,
          resource_type: resource_type,
          witnessed: "independently_witnessed",
          corpus_absent: corpus_status == :absent
        },
        proposal: %{
          "type" => "budget",
          "id" => "review-loop-proposal",
          "rules" => %{resource_key(resource_type) => "uncovered"}
        }
      }
    end)
  end

  # RateLimiter records resource_type as inspect/1 of an atom
  # (":llm"); the proposal's rule key is the bare name.
  defp resource_key(resource_type) when is_binary(resource_type) do
    String.trim_leading(resource_type, ":")
  end

  defp resource_key(other), do: inspect(other)

  defp intervention_findings(entries, threshold) do
    entries
    |> Enum.filter(&(&1["type"] == "intervention"))
    |> Enum.group_by(fn e ->
      case e["payload"]["reason"] do
        reason when is_binary(reason) and reason != "" ->
          {:reason, reason}

        _ ->
          {:shape, e["payload"]["action"], e["payload"]["target"], e["payload"]["outcome"]}
      end
    end)
    |> Enum.filter(fn {_key, group} -> length(group) >= threshold end)
    |> Enum.map(fn {key, group} ->
      label =
        case key do
          {:reason, reason} -> "reason #{inspect(reason)}"
          {:shape, action, target, _outcome} -> "#{action} on #{target}"
        end

      %{
        category: "SOP Inefficiency",
        summary:
          "Intervention #{label} recurred #{length(group)} times in the period " <>
            "with no SOP covering the response",
        source: :deterministic,
        evidence: %{
          seq_from: group |> Enum.map(& &1["seq"]) |> Enum.min(),
          seq_to: group |> Enum.map(& &1["seq"]) |> Enum.max(),
          count: length(group),
          group: group_key(key),
          witnessed: "self_reported"
        }
      }
    end)
  end

  defp group_key({:reason, reason}), do: %{"kind" => "reason", "reason" => reason}

  defp group_key({:shape, action, target, outcome}) do
    %{"kind" => "shape", "action" => action, "target" => target, "outcome" => outcome}
  end

  defp risk_findings(entries, storm_threshold) do
    violations = Enum.filter(entries, &(&1["type"] == "causality_violation"))
    restarts = Enum.filter(entries, &(&1["type"] == "component_restart"))
    signals = Enum.filter(entries, &(&1["type"] == "algedonic_signal"))

    causality =
      cond do
        violations == [] ->
          []

        restart_discounted?(violations, restarts) ->
          []

        true ->
          [
            %{
              category: "New Risk Identified",
              summary:
                "#{length(violations)} causality violation(s) recorded in the period " <>
                  "with no preceding component restart to explain them",
              source: :deterministic,
              evidence: %{
                seq_from: violations |> Enum.map(& &1["seq"]) |> Enum.min(),
                seq_to: violations |> Enum.map(& &1["seq"]) |> Enum.max(),
                count: length(violations),
                kind: "causality_violation",
                witnessed: "independently_witnessed"
              }
            }
          ]
      end

    storm =
      if length(signals) >= storm_threshold do
        [
          %{
            category: "New Risk Identified",
            summary:
              "Algedonic storm: #{length(signals)} signals in the period " <>
                "(threshold #{storm_threshold})",
            source: :deterministic,
            evidence: %{
              seq_from: signals |> Enum.map(& &1["seq"]) |> Enum.min(),
              seq_to: signals |> Enum.map(& &1["seq"]) |> Enum.max(),
              count: length(signals),
              kind: "algedonic_storm",
              witnessed: "independently_witnessed"
            }
          }
        ]
      else
        []
      end

    causality ++ storm
  end

  # A causality cluster whose window opens with a component restart
  # is discounted: the Lamport clock documents restart-induced
  # apparent regressions (lamport_clock.ex), so a violation preceded
  # in the period by a restart is not evidence of a new risk.
  defp restart_discounted?(violations, restarts) do
    first = violations |> Enum.map(& &1["seq"]) |> Enum.min()
    Enum.any?(restarts, fn restart -> restart["seq"] < first end)
  end

  defp compliance_findings(entries) do
    violations = Enum.filter(entries, &(&1["type"] == "policy_violation"))

    if violations == [] do
      []
    else
      policy_ids =
        violations |> Enum.map(& &1["payload"]["policy_id"]) |> Enum.uniq()

      [
        %{
          category: "Compliance Breach",
          summary:
            "#{length(violations)} policy violation(s) recorded in the period " <>
              "across policies: #{Enum.join(policy_ids, ", ")}",
          source: :deterministic,
          evidence: %{
            seq_from: violations |> Enum.map(& &1["seq"]) |> Enum.min(),
            seq_to: violations |> Enum.map(& &1["seq"]) |> Enum.max(),
            count: length(violations),
            policy_ids: policy_ids,
            witnessed: "self_reported"
          }
        }
      ]
    end
  end

  # Judge step (§2.1 step 3): Policy Gap proposals are graded by
  # PolicyIntelligence's detectors against the corpus; the detector
  # output rides in the finding's evidence. The loop proposes to
  # itself; the operator remains the actual gate. When
  # PolicyIntelligence is not running, the evidence says so.
  defp judge_policy_gaps(candidates, corpus) do
    Enum.map(candidates, fn
      %{category: "Policy Gap", proposal: proposal} = finding ->
        judge = run_judge(proposal, corpus)
        %{finding | evidence: Map.put(finding.evidence, :judge, judge)}

      finding ->
        finding
    end)
  end

  defp run_judge(proposal, corpus) do
    if Process.whereis(PolicyIntelligence) == nil do
      %{path: "unavailable", conflicts: [], overlaps: []}
    else
      case PolicyIntelligence.recommend_governance(proposal, corpus) do
        {:ok, result} ->
          %{
            path: "policy_intelligence",
            conflicts: Map.get(result, :conflicts, []),
            overlaps: Map.get(result, :overlaps, []),
            approval_status: Map.get(result, :approval_status)
          }

        {:error, reason} ->
          %{path: "error", error: inspect(reason), conflicts: [], overlaps: []}
      end
    end
  rescue
    _ -> %{path: "error", error: "judge call failed", conflicts: [], overlaps: []}
  end

  # Recording (§2.1 step 4): findings are audit entries. The record
  # call is a cast; the seq lookup afterwards (a call, ordered after
  # the casts) learns each finding's own seq for provenance.
  defp record_findings(candidates, corpus_versions) do
    staged =
      Enum.map(candidates, fn finding ->
        finding_id = "finding_#{System.unique_integer([:positive])}"

        payload =
          %{
            finding_id: finding_id,
            category: finding.category,
            summary: finding.summary,
            source: finding.source,
            evidence: finding.evidence,
            corpus_versions: corpus_versions
          }
          # D5 (Q-09): a Policy Gap finding's proposal is recorded
          # with it — attestation: the payload binds the body the
          # judge graded to the draft the converter registers from
          # it, byte for byte.
          |> then(fn payload ->
            case Map.fetch(finding, :proposal) do
              {:ok, proposal} -> Map.put(payload, :proposal, proposal)
              :error -> payload
            end
          end)

        Log.record(:policy_finding, payload)
        Map.put(finding, :finding_id, finding_id)
      end)

    seq_by_id =
      Log.entries_between()
      |> Enum.filter(&(&1["type"] == "policy_finding"))
      |> Map.new(fn e -> {e["payload"]["finding_id"], e["seq"]} end)

    Enum.map(staged, fn finding ->
      Map.put(finding, :seq, Map.get(seq_by_id, finding.finding_id))
    end)
  end

  # Drafting (§2.1 step 5): SOP Inefficiency findings imply a
  # procedure; each becomes exactly one draft SOP, once per evidence
  # window (the drafted set survives across cycles in state).
  defp draft_sops(findings, drafted) do
    Enum.reduce(findings, {[], drafted}, fn finding, {drafts, drafted} ->
      key = {finding.category, finding.evidence.seq_from, finding.evidence.seq_to}

      if finding.category == "SOP Inefficiency" and not MapSet.member?(drafted, key) do
        case draft_sop(finding) do
          {:ok, sop_id} -> {[sop_id | drafts], MapSet.put(drafted, key)}
          {:error, _reason} -> {drafts, drafted}
        end
      else
        {drafts, drafted}
      end
    end)
    |> then(fn {drafts, drafted} -> {Enum.reverse(drafts), drafted} end)
  end

  # Q-09 §5 (reviser pick 2): the SOP arm carries the same whereis +
  # catch :exit guard as the policy arm — SOPEngine.create/1 is a
  # bare GenServer.call, so an engine that is down or dies mid-draft
  # degrades this arm to a skip instead of exiting the cycle. No
  # behaviour change while SOPEngine is up.
  defp draft_sop(finding) do
    if Process.whereis(SOPEngine) == nil do
      {:error, :sop_engine_unavailable}
    else
      SOPShim.from_finding(finding)
    end
  catch
    :exit, _reason -> {:error, :sop_engine_unavailable}
  end

  # Drafting (§2.1 step 5, policy arm — Q-09): Policy Gap findings
  # carry a proposal; each becomes exactly one `:proposal` draft
  # artifact, once per evidence window (the same drafted set the
  # SOP arm uses). The report accounts for every Policy Gap finding
  # in the window: drafted, already drafted in an earlier cycle, or
  # skipped with the reason — never silently absent. A skip is not
  # marked drafted, so a later cycle can retry it.
  defp draft_policy_artifacts(findings, drafted) do
    Enum.reduce(findings, {[], drafted}, fn finding, {entries, drafted} ->
      key = {finding.category, finding.evidence.seq_from, finding.evidence.seq_to}

      cond do
        finding.category != "Policy Gap" ->
          {entries, drafted}

        MapSet.member?(drafted, key) ->
          {[skip_entry(finding, :already_drafted) | entries], drafted}

        true ->
          case PolicyDraft.from_finding(finding) do
            {:ok, %{artifact_id: artifact_id, version: version}} ->
              entry = %{
                finding_id: finding.finding_id,
                artifact_id: artifact_id,
                version: version,
                status: :drafted
              }

              {[entry | entries], MapSet.put(drafted, key)}

            {:error, reason} ->
              {[skip_entry(finding, reason) | entries], drafted}
          end
      end
    end)
    |> then(fn {entries, drafted} -> {Enum.reverse(entries), drafted} end)
  end

  defp skip_entry(finding, reason) do
    entry = %{finding_id: finding.finding_id, status: :skipped, reason: reason}

    case PolicyDraft.artifact_id(finding) do
      {:ok, artifact_id} -> Map.put(entry, :artifact_id, artifact_id)
      _other -> entry
    end
  end

  # Feed (b) producer (§5): a recorded finding is cast to
  # WorkflowHooks when hooks are running. Hooks are shadow-first;
  # the cast is a notification, never an execution path by itself.
  defp cast_finding_to_hooks(%{seq: seq} = finding) when is_integer(seq) do
    hooks = Cybernetic.Intelligence.CEP.WorkflowHooks

    if Code.ensure_loaded?(hooks) and function_exported?(hooks, :process_event, 2) and
         Process.whereis(hooks) != nil do
      hooks.process_event(
        %{
          type: :policy_finding,
          category: finding.category,
          seq: seq,
          source: :review_cycle
        },
        []
      )
    end

    :ok
  end

  defp cast_finding_to_hooks(_finding), do: :ok

  # §6.3's shadow-evaluation call site for :operational artifacts:
  # branch 4's Pipeline records the verdicts; this call is guarded
  # so either merge order compiles and runs.
  defp shadow_evaluate_operational do
    if Code.ensure_loaded?(Pipeline) and
         function_exported?(Pipeline, :shadow_evaluate_operational, 0) and
         Process.whereis(Pipeline) != nil do
      Pipeline.shadow_evaluate_operational()
    else
      :unavailable
    end
  rescue
    _ -> :error
  end

  defp threshold(opts, config, key, default) do
    Keyword.get(opts, key, Keyword.get(config, key, default))
  end

  defp threshold_overrides(opts) do
    %{}
    |> maybe_put(:denial, Keyword.get(opts, :denial_threshold))
    |> maybe_put(:intervention, Keyword.get(opts, :intervention_threshold))
    |> maybe_put(:storm, Keyword.get(opts, :storm_threshold))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
