# REFUTATION BRIEF — Q-09 design for the cybernetic-amcp repository (Elixir/OTP)

You are an adversarial reviewer from a different model family than the design's author. Your mandate is REFUTATION, not summary and not politeness. The design under review (full text below) proposes closing a gap in an Elixir VSM (Viable System Model) codebase at git commit `2a5e070`: a periodic review loop computes "Policy Gap" findings that carry a policy proposal, but no code converts such a finding into a draft policy artifact.

## Your mandate

Attack, in order of importance:

1. **The census claims.** (a) That the proposal "dies" exactly at `draft_sops/2`'s category filter and exists nowhere after the cycle returns, and is not recomputable from the audit log. (b) That the path "was designed but silently scoped out, not cut by a ruling" (the design's §4 history claim). (c) That `Pipeline.register_artifact/2`'s only production callers are the two `:corpus` ones named, and that no caller registers an artifact from a finding. (d) That a `:draft` artifact "is evaluated by nothing, enforced by nothing, executed by nothing." Check these against the code excerpts below; where an excerpt is insufficient to confirm or refute, say what additional evidence would settle it rather than giving the design the benefit of the doubt.
2. **The honest-representation call (§6/D3).** The design registers the proposal sketch as kind `:access` with `compiled` = the proposal map verbatim and provenance `form: "proposal_sketch"`. Attack this: `:access` artifacts' `compiled` is elsewhere defined as "the full DSL policy map" produced by parsing DSL text — what happens if this sketch artifact is ever shadow-evaluated, promoted, exported, or read by a consumer that assumes `:access` compiled shape? Is `form: "proposal_sketch"` in provenance a real guard or a comment-level hope? Is the draft SOP's `executable_steps: 0` really an analogue? Also attack the reverse: is D3(a) actually safe merely because drafts are inert today?
3. **Option A's placement and mechanics.** A loop-side converter mirroring `SOPShim.from_finding/1`. Attack the mirror claim: SOPEngine.create vs Pipeline.register_artifact differ how? Attack the dedup design (state MapSet keyed `{category, seq_from, seq_to}` — what happens across restarts, window drift, or a finding whose seq lookup returns nil?). Attack the artifact-id derivation `review-loop/<resource_type>-<budget_key>` (collisions, weird characters from `inspect/1`-derived resource types, versioning semantics when a *different* gap maps to the same id). Attack the fail-closed bar (Pipeline down → cycle completes): does ReviewCycle calling Pipeline create a boot-order or coupling problem the design ignores? Attack the claim "0 lines in pipeline.ex."
4. **The decision list (§7).** Are D1–D6 the real decisions? What decision is missing (e.g., who authors v2 and how do they find the draft; retention/retirement of sketch artifacts that are never authored; the judge's `approval_status` riding in provenance — could a sketch with a bad judge verdict still be drafted)? Is D5 (recording the proposal in the `:policy_finding` payload) as safe as claimed — payload size, the hash-chained audit log's handling of nested maps, any consumer that pattern-matches the payload shape?
5. **The build bars (§8).** Which bar would pass while the feature is still broken or dishonest? Is "compiled byte-identical to the emitted proposal" checkable as stated? Is the log-chain bar actually provable given `record_findings/2`'s seq lookup mechanism shown in the code?

## Required output format

- A verdict table: for EACH major claim (number them C1, C2, …), give **SURVIVES**, **WEAKENED**, or **REFUTED**, with a 2–5 sentence reason grounded in the provided text/code. A claim you cannot check from the provided material must be marked WEAKENED with the missing evidence named — never SURVIVES by default.
- A list of **gates** (G1, G2, …): concrete, testable conditions a revised (v2) design must carry before a build is approved. Each gate must name what would be observed if it failed.
- A closing section: the single strongest objection to the design as a whole, and whether you would approve Option A after your own gates are applied.

Be specific. Quote line numbers from the excerpts where you rely on them. Do not invent code that is not in the excerpts; flag inferences as inferences.

---

# PART 1 — THE DESIGN UNDER REVIEW (Q09-DESIGN.md, full text)

# Q-09 — Census + Design: no finding→draft-policy-artifact path

Census at main `2a5e070` (all citations file:line at that commit; read via `git show 2a5e070:<path>` — the shared clone's checkout was not switched). Queue item Q-09 (`amcp-muit`), Phase 3 deviation #7. Analysis only; no code changed.

## §0 Headline

Phase 3's review loop computes a Policy Gap finding **with a concrete policy proposal attached**, judges the proposal with PolicyIntelligence's detectors, records the finding — and then throws the proposal away. The recorded audit payload doesn't even contain it, so the proposal is not recomputable from the log. The SOP half of the same design step was built (SOP Inefficiency → draft SOP via `SOPShim.from_finding/1`); the policy half was specified in the design text but never entered any branch's scope. The missing hop is a single conversion step: finding → `Pipeline.register_artifact/2` born `:draft`, with the finding's seq in provenance — every piece of machinery it needs already exists and is bar-proven on the SOP side.

## §1 What a finding is

A finding is an in-memory map built by `Cybernetic.VSM.System5.ReviewCycle`'s deterministic passes and carried through one `execute_cycle/2` (`review_cycle.ex:140-170`):

- `category` — one of the litepaper §3.8 four, as a string: `"Policy Gap"` (`review_cycle.ex:244`), `"SOP Inefficiency"` (`review_cycle.ex:296`), `"New Risk Identified"` (`review_cycle.ex:334,354`), `"Compliance Breach"` (`review_cycle.ex:395`).
- `summary` — human-readable claim (counts, resource, policy ids).
- `source: :deterministic` — all four passes are LLM-free.
- `evidence` — `%{seq_from, seq_to, count, witnessed: "independently_witnessed" | "self_reported", ...}` plus category-specific keys (budget_key/resource_type/corpus_absent for Policy Gap).
- **`proposal` — Policy Gap only** (`review_cycle.ex:258-262`): a judge-facing policy map, `%{"type" => "budget", "id" => "review-loop-proposal", "rules" => %{<resource> => "uncovered"}}`. It is a *sketch*: the rules value literally records that no rule covers the resource. No other category carries a proposal — Compliance Breach and New Risk findings imply revisions to existing policies, a shape no finding supports today.

The scorers' role: Policy Gap proposals are graded before recording by `PolicyIntelligence.recommend_governance/2` (`policy_intelligence.ex:50`) via the loop's judge step (`review_cycle.ex:417-447`); the detector output (conflicts/overlaps/approval_status, or `path: "unavailable"`) rides in `finding.evidence.judge`. No other scorer output exists on this path.

## §2 Where findings land — and where the Policy Gap dies

Four consumers, in cycle order (`review_cycle.ex:153-158`):

1. **Audit log.** `record_findings/2` records each finding as a `:policy_finding` entry (`review_cycle.ex:467`). The payload is exactly `%{finding_id, category, summary, source, evidence, corpus_versions}` (`review_cycle.ex:457-465`) — **the `proposal` field is not in it**. After the cycle returns, the proposal exists nowhere: not in the log, not in any store. It is not recomputable (contrast the Phase 3 design's own §7 evidence chain, which requires `:policy_finding → draft artifact entry → …` to be provable from the log alone).
2. **WorkflowHooks.** Each recorded finding is cast to `WorkflowHooks.process_event/2` as a notification (`review_cycle.ex:503-522`). Hooks execute already-approved SOPs; nothing there drafts policies.
3. **SOP drafting.** `draft_sops/2` (`review_cycle.ex:484-498`) converts **only** `"SOP Inefficiency"` findings, via `SOPShim.from_finding/1` (`sop_shim.ex:253-282`), into draft SOPs in SOPEngine — provenance `%{created_by: "review_loop", finding_seq, finding_id, finding_category, evidence_seq_from/to}`, steps empty and `executable_steps: 0` (visibly unrunnable until an operator authors real steps), deduplicated across cycles by a `{category, seq_from, seq_to}` MapSet in ReviewCycle state. The cycle report's `drafts` field lists these SOP ids.
4. **Nothing.** For Policy Gap findings the cycle ends at step 2. The loop's own moduledoc states the boundary (`review_cycle.ex:25-29`): *"Policy changes implied by findings are policy artifacts' business (§6), not this loop's"* — and no §6-side consumer was ever built. `draft_sops/2` is the only drafting step; its category filter is the exact point of death.

## §3 How a policy artifact is created today

Entirely manually / by seed, through `Cybernetic.Intelligence.Policy.Pipeline`:

- `Pipeline.register/3` (`pipeline.ex:112`) — operator-authored source: DSL text for kind `:access` (parsed by `DSL.parse/2`, `dsl.ex:89` — an allow/deny access-control grammar), canonical JSON for `:operational` (through the resource_limit normalizer allowlist), `:compiled` opt for `:corpus`.
- `Pipeline.register_rules/3` (`pipeline.ex:121`) — rules list → `:access` artifact.
- `Pipeline.register_artifact/2` (`pipeline.ex:133`) — pre-built envelope for internal callers; its handler (`pipeline.ex:654-687`) stores `compiled` as given for non-`:operational` kinds, `source` defaulting to the canonical JSON of compiled. Its only production callers are the governance seed (`policy_intelligence.ex:80-85`, kind `:corpus`, author `"system"`) and `System5.Policy`'s `put_policy` (`policy.ex:83-89`, kind `:corpus`, transport/operator-driven).
- **A `:draft` state exists and is the birth state**: envelope `status: :draft | :shadow | :active | :retired` (`pipeline.ex:11`); *"Registration is born `:draft` — a draft is evaluated by nothing, enforced by nothing, executed by nothing"* (`pipeline.ex:15-17`). Registration accepts `:author` and `:provenance` opts (`pipeline.ex:109`). Every registration is audit-recorded as `:policy_artifact` (`pipeline.ex:26-29`).
- Promotion is the existing human gate and is out of scope here: `Pipeline.set_status/3` with the §6.3 refusal floors, driven by `mix cyb.policy_promote` (`lib/mix/tasks/cyb.policy_promote.ex`).

No caller anywhere registers an artifact from a finding: `git grep` for `Pipeline.register*` in `lib/` at `2a5e070` returns only the two `:corpus` callers above; `SOPShim.from_finding/1`'s only caller is `ReviewCycle.draft_sops/2`.

**Representation tension (the design's real problem).** The proposal is a judge-facing policy map, not artifact source in any kind's native shape: it is not DSL text (the DSL has no budget construct), and it is not the `:operational` S3 shape (the normalizer would reject `%{"llm" => "uncovered"}` whole). Registering it as `:corpus` would be a category error — corpus artifacts are data for corpus readers, never evaluated as policy (pipeline.ex:41-43), and an activated corpus draft would silently become judge input rather than policy. And its rules value is a placeholder, not a limit: any conversion that invents a numeric budget limit fabricates a value the finding never contained. The honest analogue already exists in-repo: the draft SOP's empty steps — a draft that is *visibly a sketch* until an operator authors the real content.

## §4 Was the path designed?

Designed, specified, and then scoped out silently — not cut by a ruling. `PHASE-3-DESIGN-V2.md` §2.1 step 5: *"Where a finding implies a procedure, SOPShim converts it into a draft SOP… Where it implies a policy change, the draft is a policy artifact in `draft` status (§6). The loop never promotes, never activates, never executes."* But branch 3's build scope in the same document (§8) names only *"SOPShim drafting from findings"*, and its special bars test only the SOP draft. The policy half appears in no branch scope, no bar, and no merge receipt; the closing audit carried it forward as Phase 3 deviation #7, and it entered the governed queue as Q-09. (v1's §2 says the same; the intent is identical in both versions.)

## §5 Options

### Option A — Loop-side converter mirroring SOPShim (RECOMMENDED)
A new small converter, `Cybernetic.VSM.System5.PolicyDraft.from_finding/1`, patterned 1:1 on `SOPShim.from_finding/1`: takes a Policy Gap finding, registers its proposal via `Pipeline.register_artifact/2` born `:draft`, author `"review_loop"`, provenance carrying `finding_seq`, `finding_id`, `finding_category`, evidence seq range, and the judge output. ReviewCycle gains a `draft_policy_artifacts/2` step beside `draft_sops/2` in `execute_cycle/2`, with the same dedup discipline (state MapSet keyed `{category, seq_from, seq_to}`), and the cycle report gains `policy_drafts: [artifact_id]`. Also record `proposal` in the `:policy_finding` payload so the chain is recomputable from the log (needed by every option; see D5).
*Price:* 1 new module (~70 lines, of which `from_finding`'s analogue is ~30), ~45 lines in `review_cycle.ex`, 0 lines in `pipeline.ex`. Two test files. Blast radius: the loop only; Pipeline's registration surface unchanged.

### Option B — Pipeline-owned intake API
`Pipeline.draft_from_finding/1`: the store owns conversion and registration; ReviewCycle calls it from `execute_cycle/2`.
*Price:* ~60 lines inside `pipeline.ex` (a 700+-line GenServer that also holds the §6.3 promotion gate — highest blast radius per line in the phase), ~10 lines in `review_cycle.ex`, same payload fix, same tests. Worse placement: conversion knowledge (finding shape, judge output, dedup) is loop knowledge; the Pipeline would grow a dependency on the finding shape for no enforcement gain — registration already enforces everything at its own seam.

### Option C — Operator-triggered draft generator
A mix task `cyb.policy_draft_from_finding --seq N`, patterned on `cyb.policy_promote`: reads the `:policy_finding` entry, registers the draft on operator demand. Requires the payload fix first (the proposal must be in the log — today it isn't, so the task would have nothing to read).
*Price:* 1 mix task (~70 lines), the payload fix, operator docs; no loop change. Cheapest code, but it does not close the designed gap: the loop still drafts nothing, §2.1 step 5's policy half stays manual, and a finding nobody hand-processes still dies. It is Option A's payload fix plus a manual substitute for the converter.

## §6 Recommendation

**Option A, Policy Gap only.** It closes exactly the designed hop with the pattern the same phase already proved under bars (SOPShim: draft-only, provenance-carrying, deduped, never promoted), touches no enforcement machinery, and leaves the human gate — authoring a real version, then §6.3 promotion — exactly where Phase 3 put it. The draft's representation: register via `register_artifact/2` with kind `:access`, `compiled` = the proposal map verbatim, `source` = its canonical JSON (the handler's own default), and provenance marking `form: "proposal_sketch"` — the direct analogue of the draft SOP's `executable_steps: 0`. The sketch is version 1 of its artifact id; the operator's authored policy is version 2 under the same id, registered with real DSL source through the existing `register/3`. Nothing in the sketch is ever evaluated as-is by the loop, and no number is invented. Artifact id derived from the finding's evidence (`review-loop/<resource_type>-<budget_key>`), so distinct gaps are distinct artifacts and a recurring gap versions its own artifact instead of colliding on the proposal's constant `"review-loop-proposal"` id.

## §7 Decisions for Jay

1. **D1 — Scope of categories.** (a) Policy Gap only (the only category carrying a proposal) · (b) also Compliance Breach / New Risk, as revision drafts against the implicated policy ids (no finding shape supports a revision body today — this invents one). **Recommended: (a).**
2. **D2 — Converter placement.** (a) Option A, loop-side `PolicyDraft` mirroring SOPShim · (b) Option B, Pipeline intake · (c) Option C, operator mix task only. **Recommended: (a).**
3. **D3 — Draft representation.** (a) kind `:access`, compiled = proposal verbatim, provenance `form: "proposal_sketch"`, operator authors v2 with real source · (b) kind `:corpus` (rejected in §3: category error, silently becomes judge input on activation) · (c) translate the sketch into an `:operational` resource_limit rule (rejected: fabricates a limit value). **Recommended: (a).**
4. **D4 — Artifact identity.** (a) id derived from evidence (`review-loop/<resource_type>-<budget_key>`); recurrences version the same artifact · (b) the proposal's constant id for all gaps (every gap becomes a version of one artifact — lineage lies). **Recommended: (a).**
5. **D5 — Record the proposal in the `:policy_finding` payload.** (a) Yes — without it the finding→draft chain is not recomputable from the log, failing Phase 3's own §7 evidence standard · (b) No — provenance cites the finding seq, but the drafted body is then unattested. **Recommended: (a).**
6. **D6 — Dedup + report.** Mirror `draft_sops/2`: one draft per finding evidence window, deduped in ReviewCycle state; report gains `policy_drafts`. **Recommended: yes** (deviating would make the two drafting arms behave differently for no reason).

## §8 Build bars (for the future build, if ruled)

- **Acceptance:** a seeded denial cluster (the existing `review_cycle_test.exs` fixture shape) produces exactly one draft artifact in the Pipeline: status `:draft`, author `"review_loop"`, provenance carrying the finding's seq + id + evidence range + judge path, compiled byte-identical to the emitted proposal (no invented values anywhere). Zero promotions: `Pipeline.active_corpus/0` and the active set are unchanged; the draft is evaluated by nothing.
- **Dedup:** a second cycle over the same window drafts nothing new (mirrors the existing SOP bar at `review_cycle_test.exs:123-125`); a new window's recurrence registers version 2 of the same artifact id.
- **Log chain:** from the audit log alone — `:policy_finding` entry (payload now including the proposal) → `:policy_artifact` entry whose provenance cites that finding's seq. If either link is missing, the claim did not happen.
- **Fail-closed:** Pipeline not running → the cycle completes, findings still recorded, drafting reports the failure (mirrors the judge step's `path: "unavailable"` honesty); a registration rejection drafts nothing and is logged, never retried into a second artifact.
- **Suite/soak:** full suite vs the 23-name baseline (`failures-q27-merge.txt`), zero new names; BOOT_OK soak with ReviewCycle alive.

## §9 Must-NOT list

- No auto-promotion, ever: the converter registers `:draft` and has no `set_status` call; §6.3 stays the only road to active, and it stays human.
- No masked provenance: author is `"review_loop"`, provenance carries the source finding's seq/id and the judge output; a draft that cannot name its finding does not get registered.
- No invented content: the sketch's rules stay `"uncovered"`; no limit values, no DSL text, no steps are fabricated on the finding's behalf.
- No `:corpus` registration for policy drafts, and no `:operational` translation (D3's rejected shapes).
- No behaviour change for the SOP arm, the hooks feed, or the judge step beyond D5's payload addition.

## §10 Files a build would touch (Option A)

- `lib/cybernetic/vsm/system5/policy_draft.ex` — NEW: the converter (~70 lines).
- `lib/cybernetic/vsm/system5/review_cycle.ex` — `record_findings/2` payload gains `proposal` (D5); `draft_policy_artifacts/2` step + state dedup set + report field in `execute_cycle/2`; moduledoc step 5 rewritten to describe both drafting arms.
- `test/cybernetic/vsm/system5/policy_draft_test.exs` — NEW: converter unit bars (provenance, verbatim compiled, rejection path).
- `test/cybernetic/vsm/system5/review_cycle_test.exs` — acceptance + dedup bars beside the existing SOP ones.
- Nothing in `pipeline.ex`, `sop_shim.ex`, or `policy_intelligence.ex`.

---

# PART 2 — CODE EXCERPTS AT COMMIT `2a5e070`

## 2a. `review_cycle.ex` — moduledoc (lines 1–41, abridged) and `execute_cycle/2`

```elixir
defmodule Cybernetic.VSM.System5.ReviewCycle do
  @moduledoc """
  The §3.8 review loop (Phase 3 §2, IP-38): S5's periodic,
  evidence-cited review of what the system actually did.
  ...
  5. drafts — never promotes, never activates, never executes. An
     SOP Inefficiency finding becomes a draft SOP via
     `SOPShim.from_finding/1`, provenance pointing at the finding's
     audit seq. Policy changes implied by findings are policy
     artifacts' business (§6), not this loop's.
  ...
  """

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
    Enum.each(findings, &cast_finding_to_hooks/1)
    shadow = shadow_evaluate_operational()

    report = %{
      findings: findings,
      drafts: drafts,
      seq_range: seq_range,
      entries: length(entries),
      corpus: corpus_status,
      shadow_evaluation: shadow
    }

    {report, %{state | window_from: to, drafted: drafted}}
  end
```

## 2b. `review_cycle.ex` — the Policy Gap finding construction (`denial_findings/2`)

```elixir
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
```

## 2c. `review_cycle.ex` — judge step, `record_findings/2`, `draft_sops/2`

```elixir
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
        case SOPShim.from_finding(finding) do
          {:ok, sop_id} -> {[sop_id | drafts], MapSet.put(drafted, key)}
          {:error, _reason} -> {drafts, drafted}
        end
      else
        {drafts, drafted}
      end
    end)
    |> then(fn {drafts, drafted} -> {Enum.reverse(drafts), drafted} end)
  end
```

## 2d. `sop_shim.ex` — `SOPShim.from_finding/1` (the claimed mirror)

```elixir
  @doc """
  Convert a review-loop finding into a draft SOP and store it
  (Phase 3 §2.1 step 5 — the loop's drafting arm, second intake).

  The finding implies a procedure; the draft carries the finding's
  summary as its description and the finding's audit seq in its
  provenance. Steps are empty: the loop does not invent
  machine-readable steps for a procedure it inferred, and
  `executable_steps: 0` keeps the draft visibly unrunnable until an
  operator writes real steps, dry-runs them, and promotes. The loop
  never promotes; this function only ever creates drafts.
  """
  def from_finding(finding) do
    sop = %{
      "id" => generate_sop_id(),
      "title" => "Draft from #{finding.category} finding",
      "category" => "operational",
      "priority" => "medium",
      "description" => finding.summary,
      "triggers" => [],
      "actions" => [],
      "steps" => [],
      "status" => "draft",
      "provenance" => %{
        "created_by" => "review_loop",
        "finding_seq" => finding.seq,
        "finding_id" => finding.finding_id,
        "finding_category" => finding.category,
        "evidence_seq_from" => finding.evidence.seq_from,
        "evidence_seq_to" => finding.evidence.seq_to
      },
      "metadata" => %{
        "executable_steps" => 0,
        "finding_seq" => finding.seq
      }
    }

    case SOPEngine.create(sop) do
      {:ok, %{id: id}} -> {:ok, id}
      {:error, _reason} = error -> error
    end
  end
```

## 2e. `pipeline.ex` — moduledoc excerpts and the registration surface

```elixir
defmodule Cybernetic.Intelligence.Policy.Pipeline do
  @moduledoc """
  The canonical policy artifact store (Phase 3 §6, IP-13).

  A policy is an **artifact**: a versioned envelope

      %{
        id, version, kind (:access | :operational | :corpus),
        source (canonical text), compiled, author, provenance,
        content_hash (sha256 over the canonical source),
        prev_version, status (:draft | :shadow | :active | :retired),
        created_at, signature (reserved, empty — §6.5)
      }

  stored in ETS beside the evaluation core. Registration is born
  `:draft` — a draft is evaluated by nothing, enforced by nothing,
  executed by nothing. Promotion runs through `set_status/3`, whose
  `:shadow → :active` transition enforces the §6.3 refusal floors
  (recorded shadow verdicts, a 24-hour shadow period, and a
  PolicyIntelligence detector pass recorded as
  `:policy_detector_findings`); a refusal returns `{:error, reasons}`,
  changes nothing, and — apart from a detector run that was reached
  and recorded — records nothing. Rollback is `set_active_version/2`
  to a version that has been active before.

  Every mutation is written to the audit log: `:policy_artifact`
  (the full artifact, on registration), `:policy_mode_changed`
  (status transitions, with the evidence snapshot for promotions),
  `:policy_artifact_rejected` (whole-map registration rejections).
  The corpus, with lineage, is reconstructible from the log: an
  artifact's source is its canonical text, its hash verifies it,
  and its compiled form is re-derivable from the source.

  `:operational` artifacts are normalized once, at registration,
  through the §6.4.1 ¶1 allowlist (`normalize_operational/1`): only
  the S3 map shape `%{type: :resource_limit, rules: %{...}}` with
  checker-read keys survives; anything else is rejected whole. When
  an operational artifact becomes active, the transition casts to
  `Cybernetic.VSM.System5.PolicyFeed`, which feeds S3 (§6.4.1 ¶2/¶3).

  `:corpus` artifacts are data for corpus readers (the governance
  rules seed, System5.Policy's delegated store): never fed to S3,
  never evaluated by the Runtime.
  ...
  - `:access` — `source` is DSL text; it is parsed and validated,
    and the full DSL policy map becomes `compiled` (§6.4.1 ¶5).
  - `:operational` — `source` is canonical JSON rules; it is
    decoded and passed through the ¶1 normalizer, and only the
    normalized S3 map is stored as `compiled`. Rejection is
    whole-map, fail-closed, and audit-recorded.
  - `:corpus` — data for corpus readers; requires opts `:compiled`.

  Also accepts opts `:author` and `:provenance`.
  """

  def register(policy_id, source, opts \\ [])   # GenServer.call {:register, ...}
  def register_rules(policy_id, rules, opts \\ [])  # GenServer.call {:register_rules, ...}

  @doc """
  Register an artifact from a pre-built envelope body (internal
  callers: the governance seed, System5.Policy's delegation).
  `attrs` carries `:kind`, `:source`, `:compiled`, `:author`,
  `:provenance`. `:operational` compiled maps pass through the ¶1
  normalizer here too — there is no registration path around it.
  """
  def register_artifact(policy_id, attrs) when is_binary(policy_id) and is_map(attrs) do
    GenServer.call(__MODULE__, {:register_artifact, policy_id, attrs})
  end

  # The handler:
  def handle_call({:register_artifact, policy_id, attrs}, _from, state) do
    kind = Map.get(attrs, :kind, :corpus)
    compiled = Map.get(attrs, :compiled)

    normalized =
      if kind == :operational do
        case normalize_operational(compiled) do
          {:ok, normalized} -> {:ok, normalized}
          {:error, reason} -> {:error, reason}
        end
      else
        {:ok, compiled}
      end

    case normalized do
      {:ok, compiled} ->
        source = Map.get(attrs, :source) || canonical_json(compiled)

        artifact =
          store_artifact(state, policy_id, %{
            kind: kind,
            source: source,
            compiled: compiled,
            author: Map.get(attrs, :author, "operator"),
            provenance: Map.get(attrs, :provenance, %{})
          })

        {:reply, {:ok, artifact.version}, state}

      {:error, reason} ->
        record_rejection(policy_id, reason)
        {:reply, {:error, reason}, state}
    end
  end
```

Note what the handler does NOT do for kind `:access`: no DSL parse, no shape validation of `compiled` — contrast `register/3`, which parses DSL text for `:access`. Also note `register_artifact/2` is a `GenServer.call` to the Pipeline process: if Pipeline is not running, the call exits in the caller.

---

# PART 3 — PHASE 3 DESIGN EXCERPTS (PHASE-3-DESIGN-V2.md)

## 3a. §2.1 step 5 (the "designed" claim's source)

> 5. **Drafts, not changes.** Where a finding implies a procedure, SOPShim converts it into a draft SOP (status `draft`, provenance = the finding's audit seq + episode/report references). Where it implies a policy change, the draft is a policy artifact in `draft` status (§6). **The loop never promotes, never activates, never executes.** Promotion is §6.3's operator gate; execution of a promoted SOP is §3/§5.

## 3b. §2.1 step 4

> 4. **Findings are audit entries.** Each finding is recorded as `:policy_finding` (category, summary, evidence seq range, source: `:deterministic | :llm`, corpus versions referenced). A finding is a claim about the record, stored in the record, recomputable by anyone with the log.

## 3c. §8 branch 3 scope (the "silently scoped out" claim's source)

> 3. **`phase3/review-loop`** — §2, as amended (G3, G6): `ReviewCycle` process, deterministic findings pass, PolicyIntelligence wired as the loop's judge (its first caller), findings as `:policy_finding` audit entries, SOPShim drafting from findings — **plus the evidence seams the findings read** … *Special bars:* a seeded audit period containing a denial cluster produces a `Policy Gap` finding citing the correct seq range, with no LLM involved; a full loop iteration over a seeded incident produces exactly one draft SOP with provenance pointing at the finding's seq, and zero promotions; PolicyIntelligence's detector output on a planted corpus conflict appears in the finding's evidence; …

(No mention of policy-artifact drafting anywhere in branch 3's scope or bars.)

## 3d. The evidence-chain text (the Q-09 design cites this as "§7"; it actually sits in §11, "Evidence discipline, test strategy, and premise corrections")

> **Evidence.** Every claim this phase makes is checkable in the Phase 1 record: loop findings cite audit seq ranges; drafts cite findings; promotions cite stats snapshots; S3 policy receipts are audit entries at both ends of the dispatch; SOP executions are audit entries, not ETS rows. The phase's end-to-end claim — "an incident became an approved, executed procedure" — is provable from the log alone as a chain: `:policy_finding` → draft artifact entry → `:policy_mode_changed` (or SOP approval) → `:sop_execution`. If any link is missing from the log, the claim did not happen.

---

END OF BRIEF. Now produce the verdict table, the gates list, and the closing objection, per the required output format.
