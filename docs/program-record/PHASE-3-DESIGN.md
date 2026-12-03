# Phase 3 Design — Cluster 4: Policy as a Portable Artifact

**Status:** DESIGN ONLY — for Jay's ruling. No repo code modified, nothing committed or posted.
**Census basis:** remote main `a69e5cf` (shared clone `~/workspace/cybernetic-amcp`, `main` ref verified `a69e5cf89b793bf35f99c891e3e7d6384516612e`; census read-only via `git show`/`git grep` at that ref — the clone's checkout was not switched). Every load-bearing claim below is cited against that tree.
**Governing rulings:** Cluster 4 KEEP (IP-12, IP-13, IP-14, IP-36, IP-37, IP-38), Phase 3 of the approved build order (`RULINGS-2026-11-28.md`): *"Execution links first (SOPEngine depth, SOPShim), authoring chain (DSL → pipeline → runtime → WASM) as the tail."* Two deferrals are owed to this phase and discharged here: Phase 1's D1 left the §3.8 loop mechanism to Phase 3 (§2 of this design), and Phase 2's D5 deferred WorkflowHooks to Phase 3 (§5).
**Litepaper discipline:** where the addendum REFINES a Cluster 4 entry, this design follows the refined reading. In particular: IP-12's *artifact* destination is paper-backed but its hand-written grammar is a repo invention (addendum IP-12); IP-13 has **no litepaper anchor at all**; IP-37's *function* is confirmed but the paper assigns execution to compiled agents/WASM handlers, not an ETS step interpreter; IP-38 is CONFIRMED nearly clause for clause (§3.8); IP-36 is the most confirmed intent on the slate — which makes its census state (§0.4) worse, not better.
**Verification bar (same as Phases 0–2, applies to every branch below):** full suite with zero new failures vs the canonical 60-name baseline (`failures-transport-config-branch.txt`) + `boot_check.exs` BOOT_OK soak. Verified against the baseline file for this design: **zero** of the 60 failures are in Cluster 4's test areas (policy, SOP, WASM, WorkflowHooks) — there is nothing in-scope to pay down, and none is bundled.

---

## 0. What is actually there at a69e5cf (the ground this design stands on)

### 0.1 The headline: policy exists in six disconnected representations, and the only enforcement point is fed by nobody

| # | Representation | Where | State at a69e5cf |
|---|---|---|---|
| 1 | `System5.Policy` store — versioned maps in GenServer state, 10-deep history, `diff_policy/3` | `lib/cybernetic/vsm/system5/policy.ex` (`put_policy` :19, history :59–62) | **Booted** (VSM.Supervisor child) and reachable as the S5 transport seat — but `put_policy`/`get_policy` have **zero callers in `lib/`**. A versioned store nobody writes to. |
| 2 | `PolicyIntelligence.default_governance_rules/0` — governance rules as a private function's return value | `policy_intelligence.ex:394` | Code constants. Real detectors read them (Phase 1), but the rules themselves are not data anyone can inspect, version, or change without a deploy. |
| 3 | S3's enforcement cache — untyped maps keyed on `policy.type` ∈ `:resource_limit \| :operational \| :security \| :sla`, with `policy.rules` | `control_supervisor.ex`: `policy_cache` state (:74), `update_policy/2` (:110), dispatch of `policy_update` messages (:213–214), cast handler (:378) | **The system's only live policy enforcement** — and its only in-repo producer of a `policy_update` message is the archeology `TrafficGenerator` (`archeology/traffic_generator.ex:215`). In the running system the cache is empty. See §0.2. |
| 4 | The DSL → Pipeline → Runtime chain — policy as authored text → AST → ETS-versioned store → interpreter | `intelligence/policy/dsl.ex` (524 lines), `pipeline.ex` (367), `runtime.ex` (393) | **Complete-looking, unbooted, unsupervised, callerless.** Not a child of any supervisor — `Intelligence.Supervisor` (§0.5) doesn't even list it. Detailed in §0.3. |
| 5 | Ecto `policies` table + `Schemas.VSM.Policy` — JSON `conditions`/`actions` rules, priority, `active` flag, effective windows, tenant-scoped | `lib/cybernetic/schemas/vsm/policy.ex`; migration `20251217000004_create_policies.exs` | Schema + migration only. **Zero readers, zero writers** in `lib/` (the only reference is the Tenant `has_many` at `schemas/storage/tenant.ex:40`). Nothing evaluates its rules format — except #6, which doesn't read the table. |
| 6 | `Workers.PolicyEvaluator` — an Oban worker evaluating the JSON conditions format against events, executing `enqueue_job` / `send_notification` / `publish_event` actions | `lib/cybernetic/workers/policy_evaluator.ex` (`perform` :46, storage fetch :99–117, action execution ~:277–330) | Real evaluation + real actions — reading policy JSON files from `Cybernetic.Storage` (`policies/index.json`) that **nothing writes**, falling back to hard-coded default policies. **Zero enqueuers** in `lib/`, and the Oban config (`config/config.exs:17–32`) defines queues `default/critical/analysis/notifications/storage` — **there is no `:policy` queue**, so even an enqueued job would never run. |

Plus the procedures: **SOPEngine's ETS store** (`sop_engine.ex`): append-only versions (`:sop_versions`), an exec log (`:sop_exec_log`), private tables owned by the GenServer — booted at `application.ex:187`, and the one Cluster 4 store that is actually fed (§0.6).

No config file holds policy (grep of `config/` finds only a comment in `config/CLAUDE.md`). No representation references any other. There is no signing, versioning-of-artifacts, or promotion machinery anywhere in the repo beyond what individual stores do internally — the only signing code in `lib/` is NonceBloom's HMAC-SHA256 *message* signing (`core/security/nonce_bloom.ex:333–349`, secret from `CYBERNETIC_HMAC_SECRET`), a transport-integrity mechanism, not an artifact mechanism.

### 0.2 S3's enforcement: a working receiver, no sender, and three of its four checkers are stubs

`perform_compliance_checks/1` (`control_supervisor.ex:516`) runs `check_policy_compliance/3` (:534) over the cache by type:

- `:resource_limit` → `check_resource_limit_policy/2` (:1441) — real comparisons of `policy.rules.max_cpu` / memory against `get_current_cpu_usage/0` (:1527) — **which is still the random-jitter helper** Phase 1 flagged as an out-of-scope neighbor (`0.1 ± :rand.uniform() * 0.05`, comment: "For testing: return realistic value with slight randomness"). The one real checker measures against fabricated input.
- `:operational`, `:security`, `:sla` → one-line stubs returning `[]` (:1497–1499). Those policy types can never produce a violation.

Enforcement of found violations is real (severity-graded into interventions, :554–610). But: the `{:update_policy, …}` cast handler (:378–392) writes **no audit record** — Phase 1 wired `Audit.Log.record` at the algedonic (:350), intervention (:734), restart (:815), and cycle (:1066) seams of this same module, and policy updates are not among them. A policy change to the enforcement cache is the one S3 action that leaves no trace in the tamper-evident record. The cache itself is volatile GenServer state: unversioned, overwritten by id, no rollback, gone on restart.

### 0.3 The authoring chain (IP-12/13/14): real code, both ends consumerless

- **DSL (IP-12)** — a line-based parser (`dsl.ex:87` `parse/2`) with an honest moduledoc: no mixed AND/OR, no parentheses, an atom allowlist against table exhaustion. `serialize/1` (:162) is `:erlang.term_to_binary` — the "portable artifact" format today is an Erlang term binary, readable by nothing outside the BEAM. The moduledoc's claim "Compiled to WASM for sandboxed execution" is **a sentence, not code**: `wasm` appears nowhere else in the file. There is no DSL→WASM compiler anywhere in the repo.
- **Pipeline (IP-13)** — genuinely the most-built link: ETS tables for `{id, version} → AST`, an active-version pointer, a latest pointer, stats counters (moduledoc :18–21); `register/3` (:51), `evaluate/3` reading ETS directly (:69), `set_active_version/2` (:134) — **rollback already exists as a mechanism** (repoint the active version). Two moduledoc overclaims, verified absent from the code: "Audit logging" is `Logger.info` calls (:250, :269, :287, :303) — nothing reaches the Phase 1 audit log; "A/B testing with policy variants" has **no implementation at all** (no variant/traffic logic exists in the file).
- **Runtime (IP-14)** — a real native interpreter with stated bounds (100 ms default timeout, max recursion 100). Its WASM backend is the honest kind of stub: `evaluate_wasm` → `{:error, :wasm_not_implemented}` (`runtime.ex:376–391`), gated on `wasm_available?/0` (:95) checking a `Wasmex` module that is not a dependency.
- **The premise problem, stated plainly:** the chain evaluates *access-control* decisions (allow/deny for user/resource/action). **Nothing in the running system asks that question.** The one place an access question arrives — S5's `permission_request` operation — is log-and-`:ok` (`system5/message_handler.ex:60–63`), as are `policy_update`, `identity_check`, and `compliance_check` in the same handler (:50–73): the S5 message surface is the DOSSIER pattern intact. And S3's live enforcement speaks a *different vocabulary* (operational limits, §0.2) that the DSL's AST cannot express as written. The intent pass framed IP-12→14 as a chain awaiting connection; the census shows it is a chain awaiting a *consumer*, at both ends.

### 0.4 The WASM validator (IP-36): an armed always-pass that nothing fires — yet

- `Edge.WASM.Validator` (`edge/wasm/validator.ex:15–24`) selects its implementation **at compile time**: `wasmtime` executable present → `PortImpl`; `Wasmex` loaded → `WasmexImpl`; otherwise → `NoopImpl`, whose `validate/3` returns `{:ok, %{valid: true, noop: true}}` for everything (`validator_noop_impl.ex:8`). The hazard the intent pass named is real — in any environment without a runtime, "validation" silently means "valid" — but at a69e5cf it is **unfed**: `Validator` has zero callers in `lib/` (only the wistful comment at `application.ex:208`, "use … where needed"). The gateway never calls it. Nobody was ever validated by the Noop, because nobody asked.
- `ValidatorHost` (`validator_host.ex`) is a GenServer wrapper whose `Runner.call/3` returns `{:error, :no_wasm_runtime}` unconditionally (:80–85) and whose loader returns the same after reading the file (:67–77). Its default module path, `priv/validator.wasm`, **does not exist** (no `.wasm` file anywhere in the tree; the only WASM artifact is a test fixture, `test/fixtures/wasm/validator.wat`). Zero references to `ValidatorHost` exist in `lib/` or `test/`. It is not supervised.
- `PortImpl` (215 lines) is real code driving the `wasmtime` CLI via `System.cmd` with fuel/memory limits — and `wasmtime` is not installed on this VM and appears in no deployment config in the repo. `WasmexImpl` (182 lines) is real code calling `Wasmex` through `apply/3` (which is why it compiles), against a dependency that is **commented out** in `mix.exs:100–102` with the reason recorded: "conflicts with rustler 0.36" (rustler itself is a live dep, `mix.exs:44`). Issue #20/#43's serving half — modules at `/policies/:id.wasm`, SSE update notifications, client installation — **does not exist**: no such route in the edge gateway router, no SSE policy channel, no client.

### 0.5 WorkflowHooks and the Intelligence.Supervisor subtree: the boot question has a hard edge

`Intelligence.Supervisor` (`intelligence/supervisor.ex:32–59`) parents four children: `WorkflowHooks`, `Zombie.Detector` (IP-11), `HNSW.Index`, `CRDT.BeliefSet` (IP-15). It is referenced **nowhere** in `lib/` or `test/` — never booted. Phase 2's design noted booting WorkflowHooks alone is mechanically possible; the census adds the harder fact Phase 2 didn't have: **booting the supervisor wholesale is now blocked by a name collision** — `application.ex:217–228` starts `Cybernetic.Intelligence.HNSW.Index` directly, under its own name, as the shared similarity DP (coupling #5's fix). A wholesale boot would crash on the duplicate name before the Cluster 3 question (Zombie/BeliefSet are DEFERRED by ruling, and would ride along) is even reached. The only clean route is the one Phase 2 priced: a standalone child spec for WorkflowHooks in `application.ex`.

WorkflowHooks itself (642 lines) is unchanged since the Phase 2 census: `register/2` (:91), `process_event/2` (:112) — callers must push events; it attaches to nothing — pattern + count/rate thresholds, and an action vocabulary in which `{:workflow, name}` (`execute_action`, :551–560) and `{:notify, channel}` are **log line + telemetry only**; only `{:mfa, …}` executes, behind a whitelist whose defaults (`workflow_hooks.ex:69–77`) include `Kernel`, `GenServer`, and `Task` — a broad list to inherit unexamined. Zero callers in `lib/`; its only exercise is its own test file. Issue #15/#38's DoD — a `Workflow.run(playbook, ctx)` behaviour with a Shadow→Active toggle — still does not exist as code anywhere.

### 0.6 The SOP path (IP-37/38): the live wire bypasses the shim, and lands unreviewed

- **SOPEngine is fed, live, by a bypass.** `LLMBridge.notify_sop_engine/2` (`llm_bridge.ex:~109–134`) sends `{:s4_suggestions, payload}` directly to SOPEngine, whose `handle_info` (:35–46) calls `create/1` on each raw suggestion map. What arrives becomes a stored SOP immediately: no draft status, no provenance enrichment, no review, no conversion. (LLMBridge's own episode input is starved until Phase 4's IP-08 episode emission — so this wire is live but rarely fed; when it fires, it fires unreviewed.)
- **SOPShim is the unused, better path.** `from_s4/2` (`sop_shim.ex:24`) extracts suggestions, converts them with `"status" => "draft"` and full provenance (episode, provider, model, trace id, :74–108), and stores via `SOPEngine.create/1` (:114–137). Its only caller is a test (`test/integration/s4_multi_provider_test.exs:410`). Its moduledoc still calls itself "temporary … until the full SOP engine is implemented" — the addendum's verdict stands: the repo undersells a headline paper subsystem. Its `list`-dependent helper is a TODO against a `SOPEngine.list/0` that doesn't exist (`sop_shim.ex:231`).
- **Execution depth is exactly where the intent pass left it.** `run_steps/2` (`sop_engine.ex:126–132`): one action type, `"tag"` (put a key/value into the input map); the code's own annotation: *"naive, replace with proper action runners (AMQP, HTTP, function, etc.)"*. Unknown steps error honestly. `execute/2` has **zero callers in `lib/`** (tests only). Executions are logged to the ETS `:sop_exec_log` — volatile, and not audit-recorded.
- **PolicyIntelligence, post-Phase-1 (a correction to the phase brief):** its non-LLM layer was not *deleted* in Phase 1; the fiction was — the constants and `[]` detectors were replaced with real detectors, real scorers, and the `:insufficient_data` posture (module now 863 lines; `:insufficient_data` handling at :339–343 and :652–687; `evolution_score: nil` at :319–320). What is left is a real, booted (`application.ex:189`), **callerless** judge: its four public functions (`analyze_policy_evolution/2`, `recommend_governance/2`, `evolve_meta_policies/2`, `assess_system_alignment/1`, :42–63) have zero callers in `lib/`. Its one store read is `Policy.get_policy/1` (:384). Its LLM path goes through the S4 Router (coupling #1's choke point, `analyze_with_claude`, ~:246–262) — and nothing ever calls it. Phase 3 is where this module was always supposed to get its caller: the §3.8 loop (§2).

### 0.7 What Phases 1–2 hand this phase

- **The audit log** (`lib/cybernetic/audit/log.ex`): `record/2` (:97, fire-and-forget cast, no-op when not running), `entries_between/2` (:112), `verify_chain/0` (:135), daily anchor carrying the day's Merkle root (moduledoc :22–26), files under `priv/audit` (`config/config.exs:65`). Existing vocabulary this phase extends: `:algedonic_signal`, `:intervention`, `:component_restart`, `:budget_denial`, `:causality_violation`, `:audit_cycle`, and Phase 2's `:rule_match` / `:rule_evaluation_summary` / `:rule_label` / `:rule_mode_changed` / `:incident_label` / `:drill_declared`.
- **A working promotion template.** Phase 2's Engine: rules as data in a registry (`engine.ex`: `register_rule/1` :218, `set_mode/3` :211), every rule born `:shadow`, mode changes audit-recorded with the stats snapshot chained into the `:rule_mode_changed` entry (:469–487), FP/FN recomputed from the log by `ShadowReport.compute/1` (`shadow_report.ex:183`) and `promotion_check/3` (:231), operator tooling as `cyb.*` mix tasks. One limit to note: Engine rules are *parameterizations of a closed evaluator vocabulary* (`evaluator in @evaluators`, `build_rule_checked`, engine.ex:545–556) — data-shaped, but not portable artifacts. Phase 3's artifacts are the real thing, and the distinction matters in §6.
- **The audit report with nowhere to go.** Phase 1's rebuilt `perform_system_audit/1` runs every 60 s and `send_to_s4(:audit_results, …)` (`control_supervisor.ex:269–272`) — and `audit_results` appears **nowhere else in `lib/`**. S4 has no handler for it. The §3.8 loop's first link already fires, into the void, once a minute.

---

## 1. The cluster as one design

Cluster 4's six entries are one loop with an artifact at its center:

```
RECORD ──► REVIEW ──► DRAFT ──► APPROVE ──► ARTIFACT ──► ACT
Phase 1     §3.8 loop   SOPShim   operator   Pipeline      SOPEngine runners (§3)
audit log   (§2, IP-38) (IP-38)   gate (§6)  store (§6,     WorkflowHooks (§5)
                                             IP-12/13/14)  S3 feed (§6.4)
```

- **RECORD** exists (Phase 1). The audit log is the loop's ground truth — the litepaper's Reporting Hub, except ours is tamper-evident instead of a report stream.
- **REVIEW** (§2) is the §3.8 mechanism Phase 1 deferred: a scheduled cycle that reads the audit record, cross-references it against the policy/SOP corpus, and emits categorized findings. Its judge is PolicyIntelligence — real since Phase 1, callerless until now.
- **DRAFT** is SOPShim, promoted from "temporary shim" to the loop's drafting arm, and rerouted so *all* S4-originated SOPs pass through it (the LLMBridge bypass closes).
- **APPROVE** is a human gate with Phase 2's shape: nothing the loop drafts enforces or executes until an operator promotes it, on evidence recorded in the audit log. The loop proposes; it never disposes.
- **ARTIFACT** (§6) is the canonical policy object: authored source (DSL text where the DSL fits), compiled form, content hash, version lineage — stored in the Pipeline's ETS registry with the audit log as its record of provenance, promoted draft → shadow → active.
- **ACT** is two execution surfaces: SOPEngine with real action runners (§3, IP-37) executing *approved* SOPs, and S3's compliance cycle consuming *active* operational policies fed from the artifact store (§6.4) — plus WorkflowHooks (§5) as the event-trigger surface that connects Phase 2's reflex verdicts to approved procedures.

Build order within the phase follows Jay's approved rationale (execution links first, authoring chain as the tail), with one Phase 0-style exception argued in §8: the WASM disarm is a deletion-class branch and goes first if Jay wants the trap disarmed before anything is built on the surface near it.

---

## 2. IP-38 + the §3.8 loop — designed here (Phase 1's deferral, discharged)

Phase 1's D1 named this loop Phase 3's mechanism and built the record it reads. The litepaper's §3.8 (addendum: CONFIRMS IP-38) specifies the shape: an LLM core with the policy/SOP corpus as knowledge base takes the Reporting Hub's structured account of what actually happened, cross-references it, and produces categorized findings **for human review** — "Policy Gap," "SOP Inefficiency," "New Risk Identified," "Compliance Breach." The design below is that loop, built from parts that exist.

### 2.1 The cycle

A new small process, `Cybernetic.VSM.System5.ReviewCycle`, booted in S5 beside PolicyIntelligence (full tree only, mirroring the audit log's placement discipline). On a configurable cadence (default: hourly; the audit cycle's 60 s is a *recording* cadence, not a review cadence — reviewing every minute would manufacture findings from noise):

1. **Read the record.** `Audit.Log.entries_between/2` over the review period, plus the Phase 1 audit report for the same period (the report is *also* finally consumed: S4's missing `audit_results` handler is not built — the loop reads the log directly, which is the more independent shape; `send_to_s4(:audit_results)` remains as a notification that a report exists, and this design says so rather than pretending the send was the integration).
2. **Deterministic findings first.** A findings pass that needs no LLM: counts and joins over the period's entries — budget-denial clusters with no covering policy in the active corpus (candidate **Policy Gap**), interventions whose type recurs ≥ N times with no SOP covering it (candidate **SOP Inefficiency** / uncovered response), causality violations and algedonic storms (candidate **New Risk Identified**), any recorded policy-violation entries (candidate **Compliance Breach**). Every deterministic finding cites the audit `seq` range it was computed from.
3. **LLM cross-reference second.** The period's deterministic findings + the active policy/SOP corpus (from the artifact store, §6) are handed to PolicyIntelligence's existing LLM path (Router-routed, budget-checked — the FR5×DP4 edge doing its designed job) for the semantic pass §3.8 describes: does the corpus *cover* what happened, are existing SOPs contradicted by the record, what revisions are suggested. Its deterministic detectors (Phase 1) grade corpus-internal consistency of any proposed change (`recommend_governance/2` finally gets its caller — the loop, proposing to itself, with the operator as the actual gate).
4. **Findings are audit entries.** Each finding is recorded as `:policy_finding` (category, summary, evidence seq range, source: `:deterministic | :llm`, corpus versions referenced). A finding is a claim about the record, stored in the record, recomputable by anyone with the log.
5. **Drafts, not changes.** Where a finding implies a procedure, SOPShim converts it into a draft SOP (status `draft`, provenance = the finding's audit seq + episode/report references). Where it implies a policy change, the draft is a policy artifact in `draft` status (§6). **The loop never promotes, never activates, never executes.** Promotion is §6.3's operator gate; execution of a promoted SOP is §3/§5.

### 2.2 What this design deliberately does not build in the loop

- **No draft quality scoring as a number.** Issue #9/#32 asks for it; Phase 1's lesson applies — a score needs a defensible formula over real inputs or it is a painted instrument. What the review UI/task shows instead: the finding's evidence (seq range, counts), the draft's provenance, and PolicyIntelligence's deterministic detector output (conflicts/overlaps found or none). If a scoring formula earns its inputs later, it can be added; it is not invented here.
- **No export to markdown/PDF** (also #9/#32). Drafts are exportable trivially once they are artifacts (the artifact's source *is* text); a formatted export pipeline is a presentation feature, named a non-goal (§9).
- **No automatic re-review triggers.** The cadence is the trigger. Event-driven review (on intervention, on incident label) is a plausible later addition once the scheduled loop's finding quality is observable.

### 2.3 The loop's honesty limit, stated now

The loop reads the audit log — and the log's known limit (Phase 1 §5) is omission: S3's self-recorded actions could in principle be absent. The loop inherits that limit; a finding of "no incidents" means "no *recorded* incidents." The deterministic pass mitigates where independent witnesses exist (RateLimiter-recorded denials, consumer-recorded violations — the same reconciliation Phase 1 built), and the design keeps that asymmetry visible: findings cite whether their evidence class is independently witnessed or self-reported.

---

## 3. IP-37 — SOPEngine execution depth: runners, behind the approval gate

`run_steps/2` grows from one action to a bounded runner vocabulary. The design principle: an SOP is an artifact (§6's discipline applies to SOPs as well as policies — SOPEngine's store already versions them; this phase adds status), and **only `approved` SOPs execute**. Drafts — including everything the §3.8 loop and LLMBridge produce — are inert data until promoted (§6.3 applies to SOPs unchanged).

Runner vocabulary for this phase (each runner is a named module under `SOPEngine.Runners`, each execution — success or failure — written to the audit log as `:sop_execution` with sop id + version + step results digest, replacing the volatile ETS-only exec log as the record of consequence; the ETS log stays as a local cache):

| Action | Runner | Notes |
|---|---|---|
| `"tag"` | exists (`sop_engine.ex:129–130`) | kept |
| `"publish"` | AMQP publish through the single Publisher choke point (`Core.Transport.AMQP.Publisher`) with the canonical `sN.<channel>` addressing | the "act on the system" verb; payload is data from the SOP + execution input, no code |
| `"audit_note"` | `Audit.Log.record(:sop_note, …)` | a procedure step that records an observation — the honest form of several would-be "notify" steps |
| `"sop"` | invoke another **approved** SOP by id, depth-bounded (max depth 3, cycle-checked against the invocation stack) | composition without a general call mechanism |
| `"workflow"` | hand a named event to WorkflowHooks' `process_event/2` (§5) | the IP-10/IP-37 seam, in the direction SOP → hooks |

Deliberately **not** in the vocabulary: a general `"http"` runner and a general `"mfa"`/function runner. HTTP egress from a learned procedure is a new trust surface (the system's own egress is proxy-mediated and partial, per the VM record) and no SOP in the corpus needs it; a general MFA runner inside SOPs would duplicate WorkflowHooks' whitelist problem in a second place. If a real SOP ever needs one, it arrives as its own ruling with its own whitelist — the same discipline §5 applies to WorkflowHooks' inherited list.

Execution semantics: steps run in order; a failed step halts the SOP with `{:error, step, reason}` recorded (no partial-completion ambiguity); executions carry the caller's identity (`:review_loop | :workflow_hook | :operator | :s4_direct` — the last exists only for the legacy wire and is removed by §4's reroute). `execute/2` gains a status check: non-approved SOP → `{:error, :not_approved}`. This is the change that makes "drafts cannot act" a mechanism instead of a convention.

---

## 4. IP-38's other half — closing the LLMBridge bypass

`LLMBridge.notify_sop_engine/2` is rerouted: instead of `send(SOPEngine, {:s4_suggestions, payload})`, LLMBridge calls `SOPShim.from_s4/2` (the conversion that already exists), so every S4-originated SOP lands as a **draft with provenance**. SOPEngine's `handle_info({:s4_suggestions, …})` clause is deleted — after this branch, SOPEngine has exactly one intake: its API, with status enforced. SOPShim's moduledoc loses the word "Temporary" and gains the §3.8 description (the addendum's point: this is a headline subsystem, not a shim); the module name stays (renaming a live module is churn with no functional content — and this project has one rename already held for the owner's pick). SOPShim's TODO at :231 is discharged by adding the `SOPEngine.list/0` it waits for (a read over `:sop_store`), which the review tooling (§6.3) needs anyway.

Issue #9/#32's remaining acceptance items, dispositioned: telemetry batch processing → the loop reads the audit log, which *is* the batch (§2.1; a separate telemetry batch processor would duplicate the record); prompt templates → PolicyIntelligence's existing episode construction is the template surface, named as such; draft quality scoring → §2.2 (refused as a number, replaced with evidence display); human review workflow → §6.3; version tracking → SOPEngine already versions, the artifact envelope (§6.1) adds lineage; one real incident documented → the loop's first live finding is the acceptance test (§8 bar); export → non-goal (§9).

---

## 5. WorkflowHooks — the deferred decision (Phase 2 D5, discharged)

**Recommendation: wire it — standalone, shadow-first, as the loop's trigger surface.** Not a deferral. The reasoning, and the two conditions that make it safe:

**Why wire it now.** Phase 2 deferred WorkflowHooks because its `{:workflow}` action had nowhere real to go. That blocker is removed by this phase's own §3: once approved SOPs execute, `{:workflow, name}` has an execution end with the right shape (a named, versioned, approved procedure — not arbitrary code). Wiring it in any earlier phase would have shipped a second shadow apparatus with an inert active mode; wiring it now makes it the third surface of one discipline: hooks are born in shadow (matches recorded, nothing executed), promoted per-hook on the Phase 2 evidence pattern, and an active hook's workflow action executes an *approved* SOP by name. Issue #15/#38's missing `Workflow.run(playbook, ctx)` behaviour is discharged honestly: the "playbook" is an approved SOP, the "run" is `SOPEngine.execute/2`, and the Shadow→Active toggle is the hook's mode — the behaviour module itself is not invented as a fifth execution surface.

**Condition 1 — boot standalone, never via Intelligence.Supervisor.** §0.5's census: the supervisor is unbootable as a unit (HNSW.Index name collision with `application.ex:217`, plus two DEFERRED Cluster 3 children riding along). WorkflowHooks gets its own child spec in `application.ex`, full tree only. `Intelligence.Supervisor` itself is left in place, unbooted, its fate tied to Cluster 3's eventual ruling — this phase neither boots nor deletes it, and says so.

**Condition 2 — the feed and the whitelist are decided, not inherited.** The feed: hooks consume (a) Phase 2 Engine `:rule_match` verdicts (via the audit-derived summary path and a direct telemetry attach on the Engine's match emission) and (b) `:policy_finding` events from §2's loop — the two event classes this system now genuinely produces. No new generic event bus is built; `process_event/2` is called by two named producers. The whitelist: the inherited default (`Kernel`, `GenServer`, `Task`, `Oban`, `Phoenix.PubSub`, `Logger`, `workflow_hooks.ex:69–77`) is **not** carried into production use — `{:mfa}` actions in hooks registered by this phase's wiring are restricted to a named, minimal list set in config (default: `Phoenix.PubSub` and `Logger` only), and `{:notify}` gains its first real sink: an audit record (`:hook_notification`) — a notification the system can prove it sent, instead of a log line claiming it did.

Hooks as artifacts: hook registrations made through this phase's wiring are recorded in the audit log (`:hook_registered`, `:hook_mode_changed`) with the same promotion evidence shape as rules and policies. Hooks registered by direct API calls outside the wiring remain possible (the module's API is unchanged) but are outside the discipline — stated, not hidden.

---

## 6. IP-12/13/14 — the artifact chain, consolidated onto one store

### 6.1 The artifact

A policy artifact is a single map, serializable as JSON (not `term_to_binary` — portability is the cluster's entire claim, and an Erlang term binary is portable to nothing):

```
%{
  id: String,                 # stable policy id
  version: pos_integer,       # assigned by the store on register
  kind: :access | :operational,
  source: String,             # DSL text for :access; canonical JSON rules for :operational (§6.4)
  compiled: term,             # DSL AST for :access; normalized rules map for :operational
  author: String,             # who/what authored it: operator id, "review_loop", "sop_shim", …
  provenance: map,            # finding seq / episode / provider+model, when machine-drafted
  content_hash: String,       # sha256 over the canonical source
  prev_version: pos_integer | nil,
  status: :draft | :shadow | :active | :retired,
  created_at: iso8601
}
```

`DSL.serialize/1`'s term binary is replaced as the artifact format (the function can remain for internal use; it stops being the format anything is stored or exchanged in). The DSL parser and Runtime interpreter are unchanged in substance — they were the finished parts.

### 6.2 The store: Pipeline, booted, with the audit log as its record

`Policy.Pipeline` becomes the canonical policy store: booted as a standalone child in `application.ex` (full tree), keeping its ETS design (versioned ASTs, active pointer, direct-ETS evaluation reads). Every mutation — register, promote, demote, rollback (`set_active_version`), retire — writes an audit entry (`:policy_artifact` with the full artifact including source + content hash; `:policy_mode_changed` for status transitions, carrying the evidence snapshot for promotions, §6.3). Consequence: the entire policy corpus, with lineage, is reconstructible from the audit log alone — the same evidence discipline Phase 2 gave rules, applied to the artifact the cluster is named for. Pipeline's moduledoc is corrected where the census found overclaims: audit logging becomes true (via the log, not `Logger.info`), and the A/B claim is **deleted from the doc** — variant testing of policies is not built in this phase (a shadow version *is* the canary mechanism, §6.3; traffic-split A/B is a named non-goal, §9).

**The other stores' fates** (decision D3, recommended here): 
- `System5.Policy` keeps its seat (it is S5's transport endpoint and identity holder) but its private policy store is retired: `put_policy/get_policy/diff_policy` delegate to the Pipeline (translating the map shape), so PolicyIntelligence's one read (`Policy.get_policy/1`, :384) keeps working against the canonical corpus. Its 10-version in-GenServer history is subsumed by the Pipeline's versioning + the audit record.
- The Ecto `policies` schema/table and `Workers.PolicyEvaluator` are **retired as a deletion branch** (see D3 for the alternative and its cost). The census case: a tenant-scoped multi-tenant policy database for a single-operator system, with zero readers/writers, an evaluator whose queue doesn't exist and whose input files nothing writes. Deleting real code is a cost and is recorded as one — PolicyEvaluator's condition evaluator is the only other evaluator in the repo, and it evaluates a format nothing produces.
- `PolicyIntelligence.default_governance_rules/0` (representation #2) becomes data: the governance rules are seeded as an `operational`-kind artifact in the store at boot (author: `"system"`), and the detectors read the active version — governance rules become governable by the same artifact discipline, instead of by deploy.

### 6.3 Promotion: artifacts are born in shadow too

Phase 2's question — should policy artifacts inherit shadow discipline? — answers itself from the census: the failure mode shadow exists for (an unmeasured rule acting on the live system) is *worse* for policies, which are the system's governance. The discipline, adapted to what policies are:

- **Born `:draft`.** A draft is stored, versioned, hash-chained — and evaluated by nothing, enforced by nothing, executed by nothing. Machine-drafted artifacts (review loop, SOPShim) can be born no other way; there is no code path by which the loop produces an active artifact.
- **`:draft → :shadow`** (operator action, audit-recorded): the artifact begins to be *evaluated* at its seams with verdicts recorded and **zero enforcement effect** (§6.4 names the seams). For policies, shadow evidence is: would-be verdicts on live inputs (permission/compliance evaluations), plus FixtureReplay-style evaluation over recorded contexts from the audit log — the replay machinery Phase 2 built generalizes, since the inputs are in the same log.
- **`:shadow → :active`** (operator action only, via a `cyb.policy_promote` mix task in the `cyb.*` family, beside `cyb.shadow_label`): requires a stats snapshot computed from the log (evaluations, would-deny/would-allow counts, detector findings from `recommend_governance` on the artifact itself) chained into the `:policy_mode_changed` entry — the promotion cites its evidence or it does not happen, exactly the Engine's rule. No numeric promotion *bar* is set for policies in this phase (unlike rules, there is no FP/FN ground truth for a governance decision; inventing thresholds would repeat the WC H3 error in a new place). The gate is: evidence exists, is recorded, and a human signs it. Rollback is `set_active_version` to a prior version + a `:policy_mode_changed` entry — available immediately, no redeploy (IP-13's rollback intent, discharged by the mechanism that already existed).
- **SOPs follow the identical lifecycle** in SOPEngine's store: `draft → approved` (this design uses `:approved` for SOPs where policies use `:active` — one promotion step for SOPs, since an SOP's "shadow" is its draft being read; an SOP dry-run mode — execute with runners in record-only mode — is specified as the SOP analogue of shadow and is in §3's branch scope: runners accept a `dry_run` flag under which `publish` records its would-be message instead of sending).

### 6.4 The consumers this phase actually creates

Being precise about §0.3's premise problem — the phase creates exactly two real consumption paths and one shadow path, and claims no others:

1. **S5 → S3 operational feed (real).** S3's compliance vocabulary (`:resource_limit` etc.) is the live enforcement surface, so `operational`-kind artifacts carry rules in S3's shape (`%{type: :resource_limit, rules: %{max_cpu: …, …}}` as canonical JSON). On any `:operational` artifact becoming `:active` (and on rollback), S5 sends the corresponding `policy_update` to S3 through the existing dispatch — **the FR3×DP5 edge gains its first real sender**. S3's side gains the missing audit record: the `{:update_policy, …}` handler records `:policy_update` (policy id, artifact version, content hash) at receipt. Two of S3's three stub checkers (`:operational`, `:security`, `:sla` returning `[]`) are **not** silently left: this phase either implements the `:operational` checker against real state or — the honest minimum — the design names them in §9 as known-empty types that an `operational` artifact may not claim (the artifact validator rejects types with no checker, so a policy can never *claim* a coverage that doesn't exist). The jitter helpers behind `:resource_limit` (`get_current_cpu_usage/0` and its memory twin) are replaced with real readings (`:os_mon`/`:cpu_sup` are already in the tree — the boot soak's own output shows them running) — flagged here because a policy feed into a fabricated measurement would repeat the original sin in the phase meant to end it; if Jay prefers, this is severable into its own decision (D9).
2. **S5 permission/compliance seams (shadow-only in this phase).** `MessageHandler`'s `permission_request` and `compliance_check` stop being log-and-`:ok` *for shadow purposes*: they evaluate the request against `:shadow` (and, for comparison, `:active`) `:access` artifacts via `Runtime.evaluate/3`, record the would-be verdict as `:policy_shadow_verdict`, and **still return `:ok`** — enforcement at the S5 message surface is *not* turned on in this phase. This gives the DSL chain its first real input stream and its shadow evidence, without pretending an authorization surface exists that the rest of the system consults. Turning any of it enforcing is a future ruling with this phase's evidence in hand.
3. **The review loop's corpus reads (§2)** — PolicyIntelligence and the loop read the active corpus from the Pipeline; the corpus is finally an input to something.

### 6.5 Signing: what a signature would prove here, and the recommendation

The artifact already gets, from §6.2: a content hash (sha256 over canonical source) and a hash-chained audit entry recording that hash, its author field, and its lineage. That combination proves **tamper-evidence and provenance-as-recorded**: any later modification of a stored artifact is detectable against the chained hash, by an offline verifier, exactly as with the audit log itself.

A cryptographic signature would add precisely one thing: **authorship that a third party (or a future distrusting process) can verify without trusting the audit log's keeper** — i.e., proof against the log-keeper rewriting history wholesale (the same whole-chain-rewrite window Phase 1's D3 named for the log). The available machinery: HMAC-SHA256 via the existing `CYBERNETIC_HMAC_SECRET` (NonceBloom's precedent) — but HMAC is a *shared* secret: it proves "someone holding the system secret signed this," which, in a single-operator single-deployment system, is the same someone who keeps the log. It adds no separation. Public-key signing (Ed25519 via `:crypto`) would add real separation — an author key the runtime cannot forge — but there is today no second party, no external verifier, and no distribution channel for artifacts to leave the box (that was IP-36's serving half, §7). **Recommendation: no signatures in this phase** — hash + chain is the proportionate mechanism; the artifact envelope carries an optional `signature` field, empty, so adding Ed25519 author signing later is a field population, not a format change. Decision D5 prices the alternatives.

---

## 7. IP-36 — the WASM validator: kill the build, disarm the trap

The addendum calls IP-36 the most confirmed intent on the slate, and the paper's WASM ambition is genuinely broad. The census (§0.4) is what a build decision has to answer to:

- There is **no WASM artifact** to validate with (no `.wasm` in the tree), **no compiler** to produce one (the DSL has no WASM code path), **no runtime** available (dep commented out over a named rustler conflict; `wasmtime` absent from the VM and from every deployment config), **no consumer** (zero callers; the gateway never validates), and **no distribution surface** (no `/policies/:id.wasm` route, no SSE channel, no client — Issue #20/#43's serving half is entirely absent).
- Building IP-36 "for real" in this phase therefore means: resolving a NIF dependency conflict (or adopting a wasmtime-in-production deployment requirement), inventing a DSL→WASM compiler (a research-grade component — the DSL's AST has no defined WASM lowering, memory model, or host ABI), and building a serving/distribution layer for clients that don't exist. That is not a phase branch; it is a product. The greenfield verdict's standing advice — remove every named-but-unreal subsystem rather than carrying its claim — applies.

**Recommendation (decision D7): kill the IP-36 build in this phase; disarm and shrink what exists.**
- **Disarm:** `Validator`'s compile-time fallback to `NoopImpl` is removed. With no runtime available, `Validator.validate/3` returns `{:error, :no_wasm_runtime}` — fail-closed, the same honest shape `ValidatorHost.Runner` and `Runtime.evaluate_wasm` already use. `NoopImpl` is deleted. (If a test needs an always-pass validator, it can define one in test support, where its meaning is visible.)
- **Shrink:** `ValidatorHost` and its stub `Runner` are deleted (zero references; its function is subsumed by the facade). `WasmexImpl` is deleted with the dep it targets (it cannot run; `apply/3` camouflage is how it survived audits). **`PortImpl` is kept** — it is real, bounded (fuel/memory), and gated on a `wasmtime` executable actually existing; it becomes the single standing start point if a future ruling funds a runtime, and the design records the flip condition in its moduledoc: a named consumer + a runtime present in the deployment + one real `.wasm` artifact produced by a named compiler.
- Runtime's `{:error, :wasm_not_implemented}` backend stays exactly as is — it was already honest.
- The FR10 consequence is stated, not hidden: Issue #86's P1 line "implement it or drop the claim" is discharged by **dropping the claim** — the `/policies/:id.wasm` serving design and the DSL's "compiled to WASM" moduledoc sentence are removed/corrected in the same branch, so no document in the repo continues to assert a capability the system doesn't have.

If Jay rules the other way (D7 alternative b), the scoped-down build that *is* phase-sized is: keep PortImpl as the only backend, hand-author **one** validator in WAT→WASM (the test fixture is the seed), wire `Validator` at exactly one gateway seam (the events controller's inbound validation), and prove fuel-bounded rejection of a malformed message end-to-end. The compiler and the serving layer remain non-goals even under (b).

---

## 8. Sequencing inside Phase 3 (proposed branch split)

Per-IP disposition, for the record:

| IP | Disposition in this design |
|---|---|
| IP-12 (DSL) | Kept as the `:access` authoring surface; artifact format replaces its term-binary serialization (§6.1). Its WASM sentence is removed (§7). |
| IP-13 (Pipeline) | Booted as the canonical artifact store; versioning/rollback already existed — audit recording and promotion are what's added (§6.2–6.3). A/B claim deleted, not built. |
| IP-14 (Runtime) | Native interpreter becomes the shadow/active evaluator at the §6.4 seams. WASM backend stays an honest error (§7). |
| IP-36 (WASM validator) | Build **killed** (D7); Noop disarmed, Host + WasmexImpl deleted, PortImpl kept gated (§7). |
| IP-37 (SOPEngine depth) | Runner vocabulary built (§3), execution gated on approval, executions audit-recorded. |
| IP-38 (SOPShim / §3.8) | The loop designed and built (§2); shim promoted to the drafting arm; LLMBridge bypass closed (§4). |
| WorkflowHooks (Phase 2 D5) | Wired standalone, shadow-first (§5). A decision, not a deferral. |

Branches, in build order (Jay's approved rationale — execution links first, authoring chain as the tail — with the disarm available first on request):

1. **`phase3/wasm-disarm`** *(deletion-class; Jay may run it first, Phase 0-style, or in listed order)* — §7 in full: NoopImpl + ValidatorHost + WasmexImpl deleted, facade fail-closed, DSL moduledoc sentence corrected, Issue #86's claim dropped in the branch's receipts. *Special bar:* grep-verified zero references to the deleted modules; a call to `Validator.validate/3` in an environment with no runtime returns `{:error, :no_wasm_runtime}` — never `valid: true`.
2. **`phase3/sop-execution`** — §3 + §4: runner vocabulary (`tag`, `publish`, `audit_note`, `sop`, `workflow`), approval gate in `execute/2`, `dry_run` mode, `:sop_execution` audit records, LLMBridge rerouted through SOPShim, `{:s4_suggestions}` handler deleted, `SOPEngine.list/0` added. *Special bars:* a draft SOP (including one just created via the rerouted LLMBridge path) returns `{:error, :not_approved}` from `execute/2`; an approved SOP with a `publish` step produces exactly one message at the Publisher choke point and one `:sop_execution` audit entry whose step digest matches; a `dry_run` execution records the would-be publish and sends nothing.
3. **`phase3/review-loop`** — §2: `ReviewCycle` process, deterministic findings pass, PolicyIntelligence wired as the loop's judge (its first caller), findings as `:policy_finding` audit entries, SOPShim drafting from findings. *Depends on branch 2* (drafts must land in a store whose execution is gated). *Special bars:* a seeded audit period containing a denial cluster produces a `Policy Gap` finding citing the correct seq range, with no LLM involved; a full loop iteration over a seeded incident produces exactly one draft SOP with provenance pointing at the finding's seq, and zero promotions; PolicyIntelligence's detector output on a planted corpus conflict appears in the finding's evidence.
4. **`phase3/policy-artifacts`** — §6: artifact envelope + JSON serialization, Pipeline booted with audit-recorded mutations, governance rules seeded as an artifact, `System5.Policy` delegation, promotion lifecycle + `cyb.policy_promote`, S5→S3 operational feed + S3's `:policy_update` audit record (+ D9's measurement fix if ruled in), S5 shadow evaluation at the permission/compliance seams. *Special bars:* register → shadow → promote → rollback reproduces the prior active version bit-for-bit (content hash equality) with every transition in the audit log; an `:operational` artifact promoted to active appears in S3's cache via the dispatch (not by direct state access) with a `:policy_update` entry at both ends; a shadow `:access` artifact's would-be verdicts are recorded over live permission requests while every response remains `:ok`; an artifact claiming a checker-less policy type is rejected at registration.
5. **`phase3/workflow-hooks`** — §5: standalone boot, the two named producers wired, `{:workflow}` → approved-SOP execution, hook shadow discipline + audit-recorded registration/mode changes, restricted MFA whitelist, `:hook_notification` as the notify sink. *Depends on branches 2 and 4* (execution end + promotion discipline). *Special bars:* a hook match in shadow records `:hook_match` and executes nothing; after promotion, the same event executes the named approved SOP exactly once; a hook naming a draft SOP fails closed at promotion time, not at trigger time.

**Merge-risk note (the Phase 2 lesson, applied in advance):** `application.ex` is this phase's shared surface — branches 3, 4, and 5 each add a child spec to it (ReviewCycle; Pipeline; WorkflowHooks), and branch 4 also touches `control_supervisor.ex` and `system5/message_handler.ex` while branch 2 touches `llm_bridge.ex`/`sop_engine.ex`/`sop_shim.ex`. Expect exactly one merge conflict, in `application.ex`'s children list, when the later of branches 4/5 merges; resolution is additive (take both child specs — neither branch edits the other's lines), and the merged tree must be compile-checked before the suite runs, per the telemetry-window lesson (a clean-looking auto-merge paired mismatched halves there; the children list is the analogous seam here). Branches 2→3 are stacked in substance (3's drafts need 2's gate) and should merge in order; 4 is independent of 2/3 in code and can merge before them if Jay prefers the artifact store landed earlier; 5 merges last in all cases.

Merges one at a time on Jay's tap, in merge order, per the Phase 0–2 pattern.

---

## 9. Out of scope (deliberately not touched)

- **Cluster 3 (IP-11, IP-15, IP-20, IP-23)** — DEFERRED by ruling. `Intelligence.Supervisor` is not booted and not deleted by any branch above; its fate rides with Cluster 3.
- **Cluster 6 / Phase 4 (IP-29, IP-33, IP-34, IP-08 episodes)** — the loop's episode-shaped inputs improve when episodes exist; this phase's loop runs on the audit record, which exists now. LLMBridge's episode starvation is Phase 4's to fix; §4 only reroutes its output side.
- **Enforcement at the S5 message surface** — shadow verdicts only (§6.4.2). No `permission_request` is denied by a policy in this phase.
- **The `:security` and `:sla` S3 checkers** — left as known-empty; the artifact validator (§6.4.1) prevents any artifact from claiming those types until a checker exists. Implementing them is real work with no current policy corpus demanding it.
- **Policy A/B / traffic-split variants** — the Pipeline moduledoc's claim is deleted (§6.2); shadow *is* the canary. Split-traffic policy experiments are a future ruling.
- **Draft export (markdown/PDF), an admin/review UI** — review happens through the `cyb.*` tasks and the audit log; a UI is a separate ruling (the Admin Console precedent from Phase 1 stands).
- **Public-key artifact signing** — §6.5 / D5; the envelope field is reserved.
- **A DSL→WASM compiler, WASM serving/distribution (`/policies/:id.wasm`, SSE, clients)** — §7; killed, not deferred, under the recommended D7.
- **General HTTP/MFA action runners in SOPs** — §3; each arrives only as its own ruling.
- **IP-28 rename** — still held for Jay's name pick; SOPShim keeps its name for the same reason (§4).

---

## 10. What this phase does to the one remaining cycle

The re-matrix at `d765602` left exactly one elementary cycle — **FR3 → DP5 → FR5 → DP4 → FR4 → DP3** — and classified all three edges as designed VSM regulation (S3 enforces S5 policy; S5's intelligence runs on S4's Router; S4 consumes S3's budget). Phase 3 does not break the cycle and does not try to: breaking it would mean breaking Beer's loop, and the re-matrix's own framing — the violation is now the architecture's shape, not its defects — stands.

What Phase 3 changes is the *content* of two edges:

- **FR3 × DP5 gains a sender.** Today the edge is a receiver with no producer (§0.1 #3, §0.2): S3's cache waits for `policy_update` messages that only a traffic generator sends. After branch 4, active operational artifacts flow S5 → S3 versioned, hash-identified, and audit-recorded at both ends. The edge becomes what the matrix always claimed it was.
- **FR5 × DP4 gains its designed consumer.** PolicyIntelligence-via-Router already existed as a mechanism; the §3.8 loop makes it a *workload* — S5's intelligence now actually runs on S4's Router, on a cadence, against the real record.

A post-Phase-3 re-matrix should show: FR5.2 (SOP execution) moving from stub to a real DP; the WASM validator FR resolved by claim-removal rather than by build (an Axiomatic Design-valid move the original analysis named explicitly); and the cycle intact, with every edge now carrying real traffic. If a future ruling wants the matrix triangular, the re-matrix already named the price (move budget *enforcement* into DP4 with DP3 auditing after the fact) — that is an S3* redesign, not a Cluster 4 item, and this design does not smuggle it in.

---

## 11. Evidence discipline, test strategy, and premise corrections

**Evidence.** Every claim this phase makes is checkable in the Phase 1 record: loop findings cite audit seq ranges; drafts cite findings; promotions cite stats snapshots; S3 policy receipts are audit entries at both ends of the dispatch; SOP executions are audit entries, not ETS rows. The phase's end-to-end claim — "an incident became an approved, executed procedure" — is provable from the log alone as a chain: `:policy_finding` → draft artifact entry → `:policy_mode_changed` (or SOP approval) → `:sop_execution`. If any link is missing from the log, the claim did not happen.

**Tests.** Suite bar unchanged: zero new failures vs the canonical 60 + BOOT_OK per branch (zero of the 60 are in this phase's areas — §0 header). Per-branch special bars are in §8. Expected test edits (named, not paydown): `test/integration/s4_multi_provider_test.exs` exercises the SOPShim path the reroute makes canonical (assertions should survive; the LLMBridge-side tests that stub SOPEngine to capture `{:s4_suggestions}` — e.g. `anthropic_integration_test.exs:154` — must be re-pointed at the shim seam on branch 2, named in its commit body, per the Phase 0–2 pattern); the WASM validator tests (`validator_test.exs`, `validator_wasmex_test.exs`) are rewritten/deleted with their modules on branch 1, named in its receipts.

**Premise corrections this design carries** (each stated where it bites, collected here for the ruling):
1. The phase brief described PolicyIntelligence's non-LLM layer as "deleted in Phase 1." It was not deleted; its *fiction* was — the layer exists, is real, and is callerless (§0.6). Phase 3 gives it its caller rather than rebuilding it.
2. The intent pass framed IP-12→14 as a chain awaiting connection. The census shows a chain awaiting a *consumer*: no access-control question exists anywhere in the running system, and the one live enforcement vocabulary (S3's) is one the DSL cannot speak (§0.3). This design creates the consumers (§6.4) instead of assuming them.
3. SOPShim is not the S4→SOP path and never was in the live tree — LLMBridge bypasses it with a raw send, landing suggestions unreviewed and unstatused (§0.6). "Wire the shim" understates the work; the bypass must close.
4. Pipeline's moduledoc claims audit logging and A/B testing; neither exists in its code (§0.3). The design makes the first true and deletes the second claim.
5. IP-36's always-pass Noop is real but has never validated anything — it has zero callers (§0.4). The hazard is a loaded trap on a path nobody walks, which is an argument for disarming it cheaply now, not for emergency.
6. Phase 2's D5 text said booting WorkflowHooks alone "is mechanically possible" — true, and the census adds that booting its supervisor is *not* (HNSW.Index name collision, §0.5). The standalone route is the only route.

---

## 12. Decision points for Jay

1. **D1 — The §3.8 loop's scope (§2).** (a) As designed: deterministic findings + LLM cross-reference via PolicyIntelligence/Router, findings as audit entries, drafts only, hourly default cadence · (b) Deterministic-only loop (the LLM pass omitted; PolicyIntelligence's detectors still grade, its LLM path stays callerless) · (c) Execution links only (§3/§4), loop deferred again. **Recommendation: (a)** — (c) would defer the same mechanism a second time, now with its record existing; (b) is (a) with a config switch off, and remains available if the LLM pass's finding quality disappoints — the deterministic pass is the load-bearing half in both.
2. **D2 — The canonical policy store (§6.2).** (a) Pipeline ETS + audit log as the record of provenance · (b) The Ecto `policies` table as store of record (durable, queryable — but tenant-shaped, and its rules format has no evaluator in the running system) · (c) `System5.Policy`'s GenServer store (booted and seated — but volatile state, 10-version cap, and the corpus dies on restart). **Recommendation: (a)** — it is the only store whose versioning/rollback mechanics already exist and whose format has an evaluator; durability of record comes from the audit chain, not from ETS.
3. **D3 — The other representations' fate (§6.2).** (a) Retire the Ecto schema module + `PolicyEvaluator` worker in a deletion branch (the inert table itself is left in the database; nothing reads it), `System5.Policy` delegates to the Pipeline · (b) Keep the Ecto store and worker, and sync the Pipeline to them · (c) Keep all stores; Pipeline serves DSL policies only, S3 keeps its own feed. **Recommendation: (a)** — (b) and (c) preserve exactly the disease the census documents (six representations, none canonical) and add sync machinery to maintain it; the cost of (a) is recorded honestly: it deletes the repo's only other policy evaluator, one that evaluates a format nothing produces, on a queue that doesn't exist.
4. **D4 — The authoring surface (§6.1, §6.4).** (a) DSL text canonical for `:access` artifacts; canonical JSON rules for `:operational` artifacts (S3's existing shape) · (b) The JSON conditions/actions format (Ecto/worker shape) for everything, DSL retired · (c) The litepaper's route: natural-language prompts/SOPs compiled by the system (no compiler exists; building one is a research project, not a branch). **Recommendation: (a)** — per the addendum's refined IP-12 reading, the *artifact* is the paper-backed intent and the grammar is our route; (a) keeps the tested grammar where it fits and doesn't force operational limits into an access-control syntax. Under (b) the DSL's 524 tested lines are discarded to unify on the format with no live evaluator.
5. **D5 — Signing posture (§6.5).** (a) Content hash + audit chain only; `signature` field reserved, empty · (b) Add HMAC envelope signing now, using the existing `CYBERNETIC_HMAC_SECRET` · (c) Ed25519 author signing now (author keypairs, verification at promotion). **Recommendation: (a)** — (b) proves only "a holder of the system secret signed," the same party who keeps the log; (c) is real separation with no second party to separate from. Both remain field-populations later, not redesigns.
6. **D6 — The promotion gate (§6.3).** (a) Draft → shadow → active, operator-only via `cyb.policy_promote`, evidence snapshot chained into the mode-change entry, no numeric bar for policies · (b) Draft → active directly, operator action audit-recorded · (c) PolicyIntelligence auto-promotes artifacts whose detectors pass. **Recommendation: (a)** — (c) hands promotion to the module whose predecessor behavior was returning constants, two phases after that was the scandal; (b) skips the only stage that produces evidence about live behavior. SOPs follow the same gate (draft → approved, with dry-run as their shadow).
7. **D7 — IP-36, the WASM validator (§7).** (a) Kill the build: disarm the Noop (fail-closed), delete ValidatorHost + WasmexImpl + NoopImpl, keep PortImpl gated as the standing start point, drop the claim in docs/moduledocs · (b) Scoped build: PortImpl only, one hand-authored WAT→WASM validator, wired at one gateway seam, fuel-bounded rejection proven end-to-end · (c) Full Issue #20/#43: DSL→WASM compiler + `/policies/:id.wasm` serving + SSE + client install. **Recommendation: (a)** — (c) is a product wearing a phase's clothes (no artifact, no compiler, no runtime, no consumer, no client); (b) is honestly phase-sized and is the right answer if Jay wants the sandbox claim *kept* rather than dropped — but it builds a real validator for a gateway that currently validates nothing because nothing needs validating yet.
8. **D8 — WorkflowHooks (§5).** (a) Wire it standalone, shadow-first: two named producers, `{:workflow}` → approved SOPs, restricted MFA whitelist, hooks under the same audit-recorded promotion discipline · (b) Boot it standalone with `{:notify}`/`{:log}`/`{:mfa}` live and `{:workflow}` recorded-not-executed · (c) Kill it: delete the module and its supervisor child spec, leaving Issue #15/#38 to the SOP/loop machinery alone. **Recommendation: (a)** — Phase 2's blocker (no execution end) is removed by §3 in this same phase; (b) re-creates the "second shadow apparatus whose active mode cannot act" that Phase 2 declined; under (c) the system loses its only pattern+threshold trigger surface and §2's findings have no path to procedures except the loop's own cadence.
9. **D9 — S3's fabricated measurements (§6.4.1).** (a) Replace the jitter CPU/memory helpers with real `:os_mon` readings on the policy-artifacts branch · (b) Sever it: the operational feed ships, but the artifact validator rejects `:resource_limit` artifacts until the measurement fix lands as its own branch. **Recommendation: (a)** — the feed's entire content is limit-checking against those two helpers; shipping (b)'s version means the phase's one real enforcement path compares real policies against invented numbers, which is the failure shape every phase so far has existed to end. (b) is offered because the fix touches S3's health machinery, which Jay may prefer to keep out of a policy phase.

---

*Prepared 2026-11-28. Census read-only at a69e5cf; no repo files modified, nothing committed or posted.*
