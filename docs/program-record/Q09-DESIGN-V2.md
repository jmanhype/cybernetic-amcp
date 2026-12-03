# Q-09 — Census + Design v2: no finding→draft-policy-artifact path

Supersedes `Q09-DESIGN.md` v1 (md5 `c4b16a308545de0141ee8af8a3fe8a7c`). Census at main `2a5e070` (all citations file:line at that commit; read via `git show 2a5e070:<path>`). Queue item Q-09 (`amcp-muit`), Phase 3 deviation #7. Revised 2026-12-02 after the cross-family WC pass (`Q09-DESIGN-WC-REVIEW.md`, Gemini seat + coordinator verification); **Jay adopted gates VG1–VG6 in full on 2026-12-02**, and this v2 carries all six. What survived from v1 is carried forward; what the WC refuted — the D3 representation (C5) and the §8 fail-closed bar (C7) — is replaced, not patched. Analysis only; no code changed.

## §0 Headline

Unchanged from v1, and WC-verified (C1, C2 SURVIVES): Phase 3's review loop computes a Policy Gap finding **with a concrete policy proposal attached**, judges the proposal with PolicyIntelligence's detectors, records the finding — and then throws the proposal away. The SOP half of the same design step was built (SOP Inefficiency → draft SOP via `SOPShim.from_finding/1`); the policy half was specified in the Phase 3 design text but never entered any branch's scope. The missing hop is a single conversion step: finding → draft policy artifact, with the finding's seq in provenance — but v2 registers that draft under a **new artifact kind, `:proposal`**, whose compiled slot carries the sketch without ever entering the evaluation machinery, and the conversion is **guarded** so a down Pipeline degrades the cycle instead of killing it. Both changes are WC-mandated (VG1, VG2); neither requires Pipeline logic changes beyond kind documentation (§12).

## §1 What a finding is

Carried from v1 §1 (WC C1 SURVIVES). A finding is an in-memory map built by `Cybernetic.VSM.System5.ReviewCycle`'s deterministic passes and carried through one `execute_cycle/2` (`review_cycle.ex:140-170`):

- `category` — one of the litepaper §3.8 four, as a string: `"Policy Gap"` (`review_cycle.ex:244`), `"SOP Inefficiency"` (`review_cycle.ex:296`), `"New Risk Identified"` (`review_cycle.ex:334,354`), `"Compliance Breach"` (`review_cycle.ex:395`).
- `summary`, `source: :deterministic`, and `evidence` — `%{seq_from, seq_to, count, witnessed, ...}` plus category-specific keys.
- **`proposal` — Policy Gap only** (`review_cycle.ex:258-262`): `%{"type" => "budget", "id" => "review-loop-proposal", "rules" => %{<resource> => "uncovered"}}`. A *sketch*: the rules value literally records that no rule covers the resource.
- The judge step (`review_cycle.ex:417-447`) grades Policy Gap proposals via `PolicyIntelligence.recommend_governance/2`; the output (`path`, `conflicts`, `overlaps`, `approval_status`) rides in `finding.evidence.judge`. §6 of this v2 states the drafting rule for every judge outcome, which v1 never did (VG5).

**Attestation correction (VG4, WC §C1).** V1 claimed the discarded proposal "is not recomputable." That is overstated: the proposal is a deterministic template of one recorded value — `%{"type" => "budget", "id" => "review-loop-proposal", "rules" => %{resource_key(resource_type) => "uncovered"}}` (`denial_findings/2`, `review_cycle.ex:245-267`) — and `resource_type` **is** in the recorded evidence, so anyone holding the log and the code at that commit can reconstruct the exact map. What is genuinely lost is **attestation**: the log does not prove that this map is the object the judge graded (the judge's output is recorded in `evidence.judge`; its input is not), and it does not bind any future draft body to the finding entry. D5 (§9) is justified on attestation grounds, and the log-chain bar (§10) asserts payload↔artifact body equality — not "recomputability." (V1 also twice cited the Phase 3 evidence chain as "§7"; in `PHASE-3-DESIGN-V2.md` that text is **§11** — §7 is the WASM validator. Corrected throughout this v2.)

## §2 Where findings land — and where the Policy Gap dies

Carried from v1 §2 (WC-verified). Four consumers, in cycle order (`review_cycle.ex:153-158`):

1. **Audit log.** `record_findings/2` records each finding as a `:policy_finding` entry; the payload (`review_cycle.ex:457-465`) is exactly `%{finding_id, category, summary, source, evidence, corpus_versions}` — **the `proposal` field is not in it**. After the cycle returns, the proposal exists nowhere.
2. **WorkflowHooks.** Each recorded finding is cast to `WorkflowHooks.process_event/2` (`review_cycle.ex:503-522`). Hooks execute already-approved SOPs; nothing there drafts policies.
3. **SOP drafting.** `draft_sops/2` (`review_cycle.ex:484-498`) converts **only** `"SOP Inefficiency"` findings, via `SOPShim.from_finding/1` (`sop_shim.ex:253-282`), provenance carrying `finding_seq`/`finding_id`/evidence range, steps empty and `executable_steps: 0`. This is the pattern the policy arm mirrors — including, until §5 of this v2, its unguarded-call flaw.
4. **Nothing.** For Policy Gap findings the cycle ends at step 2. The loop's moduledoc states the boundary (`review_cycle.ex:25-29`): *"Policy changes implied by findings are policy artifacts' business (§6), not this loop's"* — and no §6-side consumer was ever built. `draft_sops/2`'s category filter is the exact point of death.

## §3 How a policy artifact is created today — corrected census (VG3)

WC §C3 found v1's caller census factually wrong on one of its two named callers. The corrected census, from `git grep register_artifact` at `2a5e070` over `lib/`:

- `Pipeline.register_artifact/2` (`pipeline.ex:133`) has **exactly one** production caller outside `pipeline.ex`: `System5.Policy.put_policy` (`policy.ex:83-89`, kind `:corpus`, transport/operator-driven).
- The governance seed is **not** a `register_artifact/2` caller. `PolicyIntelligence` calls `Pipeline.seed_governance_rules/1` (`policy_intelligence.ex:410-411`, whereis-guarded), whose handler calls `store_artifact` directly — and seeds at status **`:shadow`**, not `:draft`.
- `Pipeline.register/3` (`pipeline.ex:112`) — operator-authored source: DSL text for kind `:access` (parsed by `DSL.parse/2`), canonical JSON for `:operational` (through the normalizer allowlist), `:compiled` opt for `:corpus`. `Pipeline.register_rules/3` (`pipeline.ex:121`) — rules list → `:access`.
- The `register_artifact/2` handler (`pipeline.ex:654-687`) stores `compiled` as given for non-`:operational` kinds, `source` defaulting to the canonical JSON of compiled. No shape validation for `:access` or `:corpus` — this is the unvalidated door WC C5 indicted.
- **A `:draft` state exists and is the birth state**: envelope `status: :draft | :shadow | :active | :retired` (`pipeline.ex:11`); registration is born `:draft` (`store_artifact`, `pipeline.ex:829`). Registration accepts `:author` and `:provenance` opts (`pipeline.ex:109`). Every registration is audit-recorded as `:policy_artifact`.
- Promotion is the existing human gate and stays out of scope: `Pipeline.set_status/3` with the §6.3 refusal floors, driven by `mix cyb.policy_promote`.

The load-bearing core of v1's census survives untouched: **no caller anywhere registers an artifact from a finding.** But v1's "bar-proven machinery" colour is re-earned here against the corrected census: the intake this design uses has exactly one existing caller, and the guard pattern it needs (§5) is proven by `seed_governance_rules` and `run_judge`, not by the seed-as-caller claim v1 made.

**Was the path designed?** Carried from v1 §4 (WC C2 SURVIVES): designed, specified, then scoped out silently — not cut by a ruling. `PHASE-3-DESIGN-V2.md` §2.1 step 5 specifies both drafting arms; branch 3's build scope (§8) names only *"SOPShim drafting from findings"*. The closing audit carried it forward as Phase 3 deviation #7; it entered the governed queue as Q-09.

## §4 The representation (VG1) — kind `:proposal`, refused by construction

V1's D3(a) — kind `:access`, `compiled` = the proposal map verbatim, defended by provenance `form: "proposal_sketch"` and draft status — is **REFUTED** (WC C5, verified): `register_artifact/2` performs no shape validation, the proposal map is not the DSL compiled shape (`%{ast: {:policy, rules}}`), no consumer checks the provenance label, and the `:draft → :shadow` transition is unguarded — an operator can move the sketch to exactly the status `System5.MessageHandler` shadow-evaluates, where it would record `{:error, :invalid_policy}` verdicts into the §6.3 evidence chain. Not a crash (the Runtime fails closed); **evidence poisoning**, which is worse because it is silent.

**V2's representation: a distinct kind, `:proposal`.** The converter registers via `register_artifact/2` with:

- `kind: :proposal` — a new envelope kind whose compiled slot has no DSL shape contract, the way `:corpus`'s compiled slot holds arbitrary data maps. The sketch is not punned into any existing kind's shape-space.
- `compiled` = the proposal map **verbatim** (byte-identical to the emitted finding proposal; no invented values, per §11).
- `source` = the canonical JSON of compiled (the handler's own default).
- `provenance` = `%{form: "proposal_sketch", created_by: "review_loop", finding_seq, finding_id, finding_category, evidence_seq_from, evidence_seq_to, judge: <judge output>}` — the label now describes a kind, not an apology for a wrong one.
- Born `:draft`, author `"review_loop"`.

**Refusal behaviour — specified, and structural rather than label-deep.** Every evaluation and judging path that could touch the sketch is closed by an existing mechanism, verified at `2a5e070`:

1. **Never in the evaluation table.** `store_artifact` inserts into `@policies_table` **only** for kind `:access` (`pipeline.ex:845-850`). A `:proposal` artifact is stored in `@artifacts_table`/`@latest_table` only.
2. **Direct evaluation refuses by design.** `Pipeline.evaluate_version/4` reads `@policies_table` exclusively; on a miss for an existing artifact, the existing `version_error/2` path returns **`{:error, :not_evaluable}`** (`pipeline.ex:1222-1227`). The Runtime is never invoked; no verdict-shaped output is produced. This is a designed refusal already in the code, not the `:invalid_policy` catch-all.
3. **Shadow evaluation never selects it.** `System5.MessageHandler.shadow_evaluate/2` enumerates `Pipeline.artifacts(kind: :access, status: :shadow)` (`message_handler.ex:245`). A `:proposal` artifact at `:shadow` is never selected, never evaluated, and can never accumulate a `:policy_shadow_verdict`.
4. **Activation is permanently refused by the existing gate.** §6.3 floor 1 requires at least one recorded `:policy_shadow_verdict` for the artifact version before `:shadow → :active` (`pipeline.ex` `set_status` doc, floors at `promotion_refusal/2`). By (3), a `:proposal` version can never earn one. The road from sketch to active does not exist; an operator who moves a sketch to `:shadow` has moved it to a waiting room with no exit, not to the edge of enforcement.
5. **The active path is unreachable.** `Pipeline.evaluate/3` resolves the active version through `@policies_table`, where a `:proposal` artifact never lands (1); and no active pointer can be set, by (4).
6. **Never judge input.** Corpus judging (`judge_corpus/1`, fed by `active_corpus/0`) consumes `:active` artifacts; by (4) a sketch can never be one.

**The operator's road stays exactly where Phase 3 put it.** The authored policy is version 2 of the same artifact id (D4, §9), registered with real DSL source through the existing `register/3` as kind `:access` — versions are per-id and kind is a per-version field in the store, so the lineage reads honestly: v1 the sketch (never evaluable), v2 the authored policy (evaluable, promotable through §6.3 like any other). Nothing about the sketch's presence changes v2's treatment.

**Alternatives considered and rejected** (VG1 named three acceptable shapes; v2 picks the first and prices the others honestly):

- *Deny-all `:access` map* — an `:access` registration whose compiled is a valid DSL policy that provably denies everything, sketch carried in source/provenance. Rejected: it places a **real, evaluable, enforceable** policy in the slot whose content — "deny everything for this resource" — is a rule the finding never asserted (the finding asserts *absence of coverage*, not a denial posture). If ever activated it would enforce a fabricated rule. The sketch must be inert in fact, not merely in intent.
- *Pipeline-side shape check on `register_artifact/2` for `:access`* — closes the unvalidated door for everyone, but it is Pipeline surgery beyond this queue item's scope, and it still leaves the sketch needing a home kind. Noted as a legitimate future hardening; not this build.
- *`:corpus`* — rejected in v1 and still rejected: corpus artifacts are data for corpus readers, and activation would make the sketch judge input rather than policy (v1 §3; the category error stands).

## §5 The fail-closed guard (VG2) — specified mechanism, restated claim

V1's §8 bar — "Pipeline not running → the cycle completes" — is **REFUTED** (WC C7, confirmed in full): `register_artifact/2` is a bare `GenServer.call` (`pipeline.ex:134`) with no whereis guard and no catch; `execute_cycle/2`, `handle_call({:run_cycle, …})`, and `handle_info(:review_tick, …)` have no rescue. A down Pipeline at drafting time exits ReviewCycle mid-cycle. The mirrored SOP arm has the identical property (`SOPEngine.create/1` is likewise a bare `GenServer.call`, `sop_engine.ex:60`) — v1's bar asserted a property neither the existing pattern nor the proposed mechanism possesses.

**V2 specifies the mechanism, following the in-repo pattern that already exists twice** (`run_judge` whereis-guards PolicyIntelligence, `review_cycle.ex:430-432`; `seed_governance_rules` whereis-guards Pipeline, `policy_intelligence.ex:410-411`):

- `PolicyDraft.from_finding/1` first checks `Process.whereis(Pipeline)`. If `nil`, it returns `{:error, :pipeline_unavailable}` without calling. If present, the `register_artifact/2` call is wrapped in a `catch :exit` so a Pipeline crash *between* the check and the call also returns `{:error, :pipeline_unavailable}` rather than exiting the caller.
- `draft_policy_artifacts/2` in ReviewCycle treats `{:error, :pipeline_unavailable}` (and any registration rejection) as a **reported skip**: the artifact id is recorded in the report's `policy_drafts` as a failure entry naming the reason, the finding stays recorded, and the cycle proceeds to hooks and report. No retry within the cycle; no second artifact.
- **[reviser pick — see §13]** The same whereis+catch guard is applied to the SOP arm's `SOPEngine.create/1` call inside `draft_sops/2`, for the same reason and at the same price (~3 lines). WC scoped VG2 to the converter; but the restated claim below is about the cycle, and it would remain false for SOPEngine without this. The guard changes no SOP behaviour when SOPEngine is up.

**The claim, restated to what the guard actually provides:** *a drafting dependency (Pipeline, SOPEngine) being down or crashing mid-draft degrades that drafting arm to a reported skip; findings are still recorded (recording precedes drafting in cycle order), the cycle completes, and ReviewCycle survives with the same pid.* Nothing stronger is claimed: this is not a boot-order property (in the full tree Pipeline boots before the loop; in the minimal tree the loop doesn't boot) — the exposure covered is the runtime crash/restart window, per WC §C7's bounds. Blast radius of an unguarded crash, for the record: that cycle's hooks cast and report are lost; the findings are not.

**Dedup honesty (WC §C6, seat G4 downgraded to a note — carried).** Dedup state (`state.drafted`) is memory-only, as on the SOP arm. That is safe on the tick path — `init/1` also resets `window_from` to boot time, so a restarted loop never re-reads the pre-restart window and no restart flood can occur. The residual exposure is stated, not hidden: an explicit `run_cycle(from: …, to: …)` re-run over a past window after a restart re-drafts — on the policy arm as version bumps on the same artifact id, on the SOP arm as duplicate draft SOPs under fresh ids. Pre-existing property of the mirrored pattern; v2 introduces no new form of it.

## §6 Judge-verdict drafting rule (VG5)

V1 never stated whether a Policy Gap finding whose judge output carries conflicts or a non-approving `approval_status` still drafts; neither did the WC seat. **V2 states the rule: draft regardless of judge outcome.** Specifically:

- Judge output `path: "policy_intelligence"` with any `approval_status` (approving, non-approving, or absent) and any conflicts/overlaps → **draft**.
- Judge output `path: "unavailable"` (PolicyIntelligence not running) or `path: "error"` → **draft**. **[reviser pick — see §13]** The judge being down is the same degraded-honesty posture as the rest of the loop (`run_judge` already records the unavailability in evidence rather than suppressing the finding); suppressing drafts would make a detector outage silently indistinguishable from "no gaps found."
- The judge output rides in the draft's provenance verbatim (§4), so a draft born from a conflicted or unjudged proposal **says so on its face**.

Reasoning: the judge is advisory evidence, not a gate — Phase 3's own framing is *"the loop proposes to itself; the operator remains the actual gate"* (`review_cycle.ex:414-416`). A draft is inert by construction (§4); the human decision happens at authoring/promotion time, where the judge's conflicts are exactly what the operator needs to see attached to the draft. Making the judge a drafting gate would invert the design: an unaccountable detector veto over what the operator is allowed to see. Suppression would also break D6's report honesty — `policy_drafts` must account for every Policy Gap finding in the window, drafted or explicitly skipped-with-reason (§5), never silently absent.

## §7 Artifact-id alphabet (VG6)

D4 derives the artifact id from finding evidence: `review-loop/<resource_type>-<budget_key>`. Both inputs are producer-controlled text: `resource_type` arrives as `inspect/1` of an atom, trimmed (`resource_key/1`, `review_cycle.ex:270-274`); `budget_key` is whatever the denial producer recorded. `store_artifact` performs **no** id validation (any binary is accepted), so no rejecting consumer is known — and none is needed for this gate to be worth carrying: an unconstrained id can carry `/`, whitespace, or inspect artefacts into log records, mix-task arguments, and ETS keys where later tooling must quote it.

**V2 constrains the derived id to a stated alphabet** **[reviser pick — the concrete alphabet, see §13]**: lowercase ASCII letters, digits, and `-`, `_`, `/`, `.` — i.e. each derived segment is downcased and any character outside `[a-z0-9._-]` is replaced with `-`; segments are joined with `/` and `-` as in the D4 shape; an empty segment after sanitisation makes the finding **skip drafting with a reported reason** rather than registering under a mangled id. The build bars (§10) include a hostile-`budget_key` test (spaces, `:`, `/`, unicode, inspect-shaped input) asserting the registered id matches `\Areview-loop/[a-z0-9._-]+-[a-z0-9._-]+\z` and that the unsanitised form appears nowhere in the store or the log record.

## §8 Options, revisited

### Option A v2 — Loop-side converter mirroring SOPShim (RECOMMENDED, as amended)
`Cybernetic.VSM.System5.PolicyDraft.from_finding/1`, patterned on `SOPShim.from_finding/1`: takes a Policy Gap finding, registers its proposal via `Pipeline.register_artifact/2` as kind `:proposal` born `:draft` (§4), through the §5 guard, under the §6 rule and the §7 id constraint. ReviewCycle gains a `draft_policy_artifacts/2` step beside `draft_sops/2`, the same dedup discipline, and a `policy_drafts` report field. The `:policy_finding` payload gains `proposal` (D5, attestation). *Price, repriced honestly against VG3:* 1 new module (~75 lines), ~50 lines in `review_cycle.ex` (payload, step, dedup, report, the SOP-arm guard), ~6 lines in `pipeline.ex` (kind documentation and the envelope kind union only — no logic), two test files. Blast radius: the loop only; Pipeline's registration and evaluation logic unchanged.

### Option B — Pipeline-owned intake API
Unchanged from v1, and still not recommended: ~60 lines inside `pipeline.ex` (the GenServer holding the §6.3 gate — highest blast radius per line), conversion knowledge placed in the store that owns none of it. The WC pass gave no reason to revisit this; VG1's shape-check variant of B is recorded in §4 as future hardening, not this build.

### Option C — Operator-triggered draft generator
Unchanged from v1, and still not recommended: cheapest code, but the loop still drafts nothing and the designed gap (§3) stays manual. It also inherits a new problem under VG1: a mix task registering the sketch would face the same representation question with less context to answer it.

## §9 Decisions for Jay — restated, with changes flagged

1. **D1 — Scope of categories.** (a) Policy Gap only · (b) also Compliance Breach / New Risk as revision drafts. **Recommended: (a). — UNCHANGED from v1.** (Only Policy Gap carries a proposal; no finding shape supports a revision body.)
2. **D2 — Converter placement.** (a) Option A v2, loop-side `PolicyDraft` · (b) Option B · (c) Option C. **Recommended: (a). — UNCHANGED from v1** (the WC pass did not refute the placement; §8).
3. **D3 — Draft representation.** **RECOMMENDATION CHANGED.** V1's (a) — kind `:access`, compiled = proposal verbatim, provenance label — is **withdrawn as refuted** (WC C5). New options: (a) **kind `:proposal`**, compiled = proposal verbatim, refusal by construction (§4) · (b) kind `:corpus` (rejected: category error) · (c) `:operational` translation (rejected: fabricates a limit value) · (d) deny-all `:access` map (rejected in §4: an evaluable fabricated rule). **Recommended: (a).**
4. **D4 — Artifact identity.** (a) id derived from evidence (`review-loop/<resource_type>-<budget_key>`, sanitised per §7); recurrences version the same artifact · (b) the proposal's constant id for all gaps. **Recommended: (a). — UNCHANGED from v1**, with the VG6 alphabet now part of the derivation.
5. **D5 — Record the proposal in the `:policy_finding` payload.** (a) Yes · (b) No. **Recommended: (a). — UNCHANGED answer, justification REPLACED (VG4):** attestation, not recomputability — the payload binds the drafted body to the judged object (§1).
6. **D6 — Dedup + report.** Mirror `draft_sops/2`: one draft per finding evidence window, deduped in ReviewCycle state (runtime-scoped, §5); report gains `policy_drafts` accounting for every Policy Gap finding — drafted, or skipped with reason. **Recommended: yes. — UNCHANGED from v1**, with the runtime-scope honesty note and the §5/§6 skip accounting made explicit.

## §10 Build bars (for the future build, if ruled)

- **Acceptance:** a seeded denial cluster (the existing `review_cycle_test.exs` fixture shape) produces exactly one draft artifact in the Pipeline: kind `:proposal`, status `:draft`, author `"review_loop"`, provenance carrying the finding's seq + id + evidence range + judge output + `form: "proposal_sketch"`, compiled byte-identical to the emitted proposal (no invented values anywhere). Zero promotions: the active set is unchanged.
- **Refusal (VG1):** the sketch artifact is not in `@policies_table`; `Pipeline.evaluate_version/3` on it returns `{:error, :not_evaluable}`; with the sketch moved to `:shadow`, a shadow-evaluation pass records **no** `:policy_shadow_verdict` for it, and `set_status(..., :active)` is refused by floor 1. If any of these fail, the representation claim did not happen.
- **Fail-closed (VG2):** Pipeline stopped → the cycle completes, findings are recorded, `policy_drafts` reports the failure entry, and ReviewCycle is alive afterwards **with the same pid**. Same bar with SOPEngine stopped for the SOP arm. A registration rejection drafts nothing, is logged, and is never retried into a second artifact within the cycle.
- **Judge rule (VG5):** cycles with judge outcomes approving, non-approving/conflicted, `path: "unavailable"`, and `path: "error"` each produce a draft whose provenance judge field matches the outcome verbatim.
- **Id alphabet (VG6):** the hostile-`budget_key` test of §7 — registered id matches the stated pattern; an unsanitisable segment yields a reported skip, not a registration.
- **Dedup:** a second cycle over the same window drafts nothing new (mirrors the existing SOP bar at `review_cycle_test.exs:123-125`); a new window's recurrence registers version 2 of the same artifact id.
- **Log chain (VG4):** from the audit log alone — `:policy_finding` entry whose payload proposal is **byte-equal** to the `:policy_artifact` entry's registered compiled body for the draft whose provenance cites that finding's seq. Equality is the assertion; "recomputability" is not tested and not claimed.
- **Suite/soak:** full suite vs the 23-name baseline (`failures-q27-merge.txt`), zero new names; BOOT_OK soak with ReviewCycle alive.

## §11 Must-NOT list

- No auto-promotion, ever: the converter registers `:draft` and has no `set_status` call; §6.3 stays the only road to active, and it stays human.
- No masked provenance: author is `"review_loop"`, provenance carries the source finding's seq/id and the judge output; a draft that cannot name its finding does not get registered.
- No invented content: the sketch's rules stay `"uncovered"`; no limit values, no DSL text, no steps are fabricated on the finding's behalf — including via the rejected deny-all shape (§4).
- No `:access`, `:corpus`, or `:operational` registration for policy drafts (D3's rejected shapes).
- No drafting suppression by judge outcome (§6): conflicts and unavailability are provenance, not vetoes.
- No behaviour change for the SOP arm, the hooks feed, or the judge step beyond D5's payload addition and §5's SOP-arm crash guard.

## §12 Files a build would touch (Option A v2)

- `lib/cybernetic/vsm/system5/policy_draft.ex` — NEW: the converter (~75 lines: guard, sanitised id derivation, registration, provenance).
- `lib/cybernetic/vsm/system5/review_cycle.ex` — `record_findings/2` payload gains `proposal` (D5); `draft_policy_artifacts/2` step + state dedup set + `policy_drafts` report field in `execute_cycle/2`; the §5 guard on the SOP arm's `SOPEngine.create/1` call; moduledoc step 5 rewritten to describe both drafting arms.
- `lib/cybernetic/intelligence/policy/pipeline.ex` — kind documentation only: `:proposal` added to the envelope kind union (moduledoc ~line 8) and the `register/3` kinds list (~line 99) marked as registerable via `register_artifact/2` only. **No logic changes.** (This corrects v1's "0 lines in pipeline.ex": the kind must be named where kinds are enumerated, or the documentation lies about the type.)
- `test/cybernetic/vsm/system5/policy_draft_test.exs` — NEW: converter unit bars (provenance, verbatim compiled, refusal, id alphabet, guard).
- `test/cybernetic/vsm/system5/review_cycle_test.exs` — acceptance, fail-closed, judge-rule, and dedup bars beside the existing SOP ones.
- Nothing in `sop_shim.ex` or `policy_intelligence.ex`.

## §13 [reviser pick] calls — marked, none silent

1. **The distinct kind's name and shape: `:proposal`.** VG1 offered three acceptable shapes and required v2 to pick one and price it. V2 picks the distinct kind (priced in §8) and names it `:proposal`. The deny-all and shape-check alternatives are rejected with reasons in §4, so the pick is contestable on the record, not buried.
2. **Extending the VG2 guard to the SOP arm.** WC scoped VG2 to the converter's Pipeline call. V2 applies the same whereis+catch guard to `draft_sops/2`'s `SOPEngine.create/1` call (~3 lines), because §5's restated cycle-completion claim would otherwise remain false for the other drafting dependency. Flagged in §5 and §11; if Jay wants the SOP arm untouched, the claim in §5 narrows to the policy arm and this pick reverses cleanly.
3. **Drafting when the judge is unavailable or errors (§6).** VG5's stated recommendation — draft regardless of verdict — did not explicitly cover `path: "unavailable"` / `path: "error"`. V2 extends the rule to both, on the loop's existing degraded-honesty posture. The alternative (draft only when the judge actually graded) is a defensible rule; it is not the one v2 recommends, and the difference is visible here rather than emergent at build time.
4. **The concrete id alphabet (§7).** VG6 required "a stated alphabet" without stating one. V2 states `[a-z0-9._-]` segments joined per the D4 shape, with replace-with-`-` sanitisation and skip-on-empty. Any other concrete alphabet satisfying VG6 would serve; this one matches the observed producer inputs.
