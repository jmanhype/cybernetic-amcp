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
