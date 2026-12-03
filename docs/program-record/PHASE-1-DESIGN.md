# Phase 1 Design — Cluster 2: A Conscience That Verifies

**Status:** DESIGN ONLY — for Jay's ruling. No repo code modified, nothing committed or posted.
**Census basis:** remote main `f76caac` (read-only detached worktree `~/workspace/amcp-wtp1`, HEAD verified `f76caac18272f0eb47592a30e8be4c6609557179`).
**Governing rulings:** Cluster 2 KEEP (IP-27, IP-32, IP-31, IP-35), Phase 1 of the approved build order (`RULINGS-2026-11-28.md`).
**Verification bar (same as Phase 0, applies to every branch below):** full suite with zero new failures vs the canonical 60-name baseline (`failures-transport-config-branch.txt`) + `boot_check.exs` BOOT_OK soak.

---

## 0. What is actually there at f76caac (the ground this design stands on)

- The S3 audit report is **twelve constants and four empty lists**. `lib/cybernetic/vsm/system3/control_supervisor.ex:1291–1306`: `audit_resource_usage → %{cpu_usage: 0.5, memory_usage: 0.6}`, `audit_policy_compliance(_state) → %{compliant: true, violations: []}`, `generate_recommendations(_state) → []`, `get_s1_operation_count → 1000`, `get_s1_success_rate → 0.98`, `get_s1_avg_latency → 50`, `analyze_s1_errors → []`, `calculate_s1_efficiency → 0.85`, `get_s2_coordination_count → 500`, `get_s2_resolution_rate → 0.95`, `get_s2_avg_time → 25`, `identify_s2_bottlenecks → []`, `calculate_s2_fairness → 0.9`. These feed `perform_system_audit/1` (:883), which runs on a 60 s `:audit_cycle` timer (:36, :211) inside the ControlSupervisor GenServer itself, and whose output is sent to S4 (`send_to_s4(:audit_results, …)`, :216) and exposed via `get_audit_report/2` (:176, handler :348).
- Four call sites carry the comment **"AuditLogger disabled for now"** — `control_supervisor.ex:218` (audit completion), `control_supervisor.ex:337` (intervention logging), `lib/cybernetic/mcp/tools/code_analysis_tool.ex:31`, `lib/cybernetic/mcp/tools/database_tool.ex:39`. No `AuditLogger` module exists. The intent to record was written into the code and never landed.
- PolicyIntelligence's non-LLM layer is **input-ignoring throughout**, not just at the two scorers: `lib/cybernetic/vsm/system5/policy_intelligence.ex:406` `calculate_system_performance(_metrics) → 0.8`, `:410` `calculate_alignment_score(_conflicts, _gaps) → 0.85`, plus `check_rule_violations → []`, `find_policy_overlaps → []`, `detect_policy_conflicts → []`, `detect_coverage_gaps → []`, `generate_governance_recommendations → []`, `alignment_recommendations → []`, `adjust_for_performance(policies, _score) → policies`, and literals `evolution_score: 0.5` (:307), `confidence: 0.7` (:336). The module has **zero callers** in `lib/` or `test/` outside its own supervision entry (`application.ex:185`); its LLM path (via S4 Router, coupling #1) is real, the fallbacks are the fiction.
- Causality is a 13-line module, `lib/cybernetic/core/transport/amqp/causality.ex`: `put_headers/3` stamps `{"x-lamport", :erlang.system_time()}` — wall-clock under a Lamport name — plus `x-node` and an opaque `x-clock` term. No increment, merge, or compare; **no caller in `lib/`**.
- Tracing is a complete-looking 110-line module, `lib/cybernetic/core/transport/amqp/tracing.ex` (`traced_publish/4` :18, `traced_consume/3` :68, `set_consume_callback/1` :103), with **zero callers**. It delegates to `Cybernetic.Telemetry.OTEL`, which is real and already running: `OTEL.setup()` is called at `application.ex:25`; `OTEL.with_span/3` (`lib/cybernetic/telemetry/otel.ex:121`) and `OTEL.inject_context/1` (:103) exist. OTel deps are in `mix.exs:118–123` (opentelemetry, api, exporter, telemetry/ecto/phoenix bridges).
- Real inputs the scorers and audit can use **do exist**: `Cybernetic.VSM.System3.RateLimiter.budget_status/1` and `all_budgets/0` (`rate_limiter.ex:99,114` — real token-bucket state, S3's own), `Cybernetic.VSM.System4.Service.stats/0` (`service.ex:74` — real GenServer stats with an honest noproc catch), S2 Coordinator's slot/priority state (`coordinator.ex:16–17` — real, but **no public stats API**; only `:sys.get_state` reaches it today), ControlSupervisor's own `state.metrics` counters (`init_metrics`, :964–972: interventions, circuit-breaker trips, policy violations, algedonic signals), and the Phase 0 retry path (`Cybernetic.VSM.AMQPConsumer.dispatch_with_retry/5`, `amqp_consumer.ex:173`; `RetryHelper.with_retry/4`).

---

## 1. IP-27 — The audit (centerpiece)

### 1.1 What is worth recording

Only events S3 (and its immediate witnesses) actually perform at f76caac — no speculative event taxonomy:

| Event | Seam (where it really happens) | Witness |
|---|---|---|
| `algedonic_signal` (pain/pleasure, intensity, source) | `ControlSupervisor.report_algedonic/3` (:109) and the AMQP dispatch path (:153–156) | S3 itself |
| `intervention` (type, target, outcome) | Intervention execution in ControlSupervisor — the :337 "Log intervention" comment marks the exact seam | S3 itself |
| `budget_denial` (budget key, resource type, priority) | `RateLimiter` `{:request_tokens,…}` handler (`rate_limiter.ex:162`) denial branch | **RateLimiter, not S3's report** |
| `component_restart` (child id, outcome) | `restart_component` path in ControlSupervisor (P0-closed VSM loop) | S3 itself |
| `audit_cycle` (period covered, counts found, chain head hash) | `perform_system_audit/1` (:883) at each 60 s cycle | The audit process itself |
| `causality_violation` (node, expected vs received clock) | Consumers, via IP-31 (§3) — lands in Phase 1 branch 2 | **Consumers, not S3** |
| `retry_exhausted` / poison reject (routing key, attempts) | `dispatch_with_retry/5` poison branch (Phase 0) — second-wave seam, optional in this phase | **Consumers** |

Second-wave (named, not built here): MCP tool executions — the two "AuditLogger disabled" comments in `code_analysis_tool.ex:31` / `database_tool.ex:39` mark the seams.

### 1.2 The three mechanisms, honestly

**(a) Issue #5 full spec** — hash-chained entries + Merkle trees + verification API + tamper detection < 100 ms + cryptographic proofs + log rotation with chain preservation + **external timestamp authority** + compliance report generation (ISSUE-CATALOG-62.md, #5 acceptance criteria; DoD: "Hash-chain entries; merkle roots published").
- *Records:* every auditable action as a chained entry; Merkle tree over entries; proofs per entry.
- *Storage/writer:* unspecified by the issue ("Log writer, hash chainer, merkle tree builder, verifier" components); in this codebase it would still be a new audit process (see §1.3).
- *Proves:* post-hoc modification, deletion, or reordering of recorded entries is detectable; with the external timestamp authority, also proves entries existed by a time S3 does not control.
- *Does NOT prove:* that S3 recorded everything (omission is invisible to any chain), or that recorded payloads were true when written.
- *Cost:* the largest of the three — Merkle machinery, a verification *API* (a served surface, with auth questions), rotation-with-preservation, and an external dependency (timestamp authority) this VM/deployment does not currently have. The <100 ms detection figure is a detection-*latency* SLA that implies continuous background verification, a fourth component.
- *Honest note:* roughly half the acceptance criteria (external TSA, compliance report generation, published roots) are about convincing *third parties*. This system has no third-party auditor today; the user story's "compliance auditor" is hypothetical.

**(b) Roadmap narrowing** — `docs/roadmap.csv` line 5, verbatim: *"Append-only JSONL + rolling prev_hash; daily anchor record. CLI verify. DoD: Any range verifies; admin actions emit proof."*
- *Records:* the §1.1 events as JSONL lines, each carrying `prev_hash` and its own hash (`sha256(prev_hash <> canonical_entry)`).
- *Storage:* one file per day under a configured directory (new config key `:audit_log_dir`); writer is a dedicated audit process (§1.3); the daily anchor record is the day's final entry.
- *Proves:* the same tamper-evidence as (a) for modification/deletion/reorder of what's in the file — a broken chain is detectable by anyone with the file, via the CLI, with no server and no API surface. Weaker than (a) in exactly one place: without an external anchor, whoever controls the file *and* the writer could rewrite the whole chain from genesis consistently. The daily anchor narrows that window to one day **if** the anchor's hash leaves the box (see decision D3).
- *Does NOT prove:* completeness (omission), payload truth — same limits as (a).
- *Cost:* the smallest real build of the three: one GenServer, one file format, one mix task (`cyb.audit_verify`, following the existing `cyb.*` task family, e.g. `lib/mix/tasks/cyb.trace.ex`). No new deps (`:crypto` is stdlib). No served surface.

**(c) Litepaper §3.8 mechanism** — the paper has **no audit function in S3 at all** (addendum IP-27 row: §3.1's S3 is "policy agents + cybernetic notes," monitor/auto-tune). Verification-of-record lives in the §3.7/§3.8 reporting hub + LLM review loop: the aggregator feeds the LLM "ground truth," the review engine cross-references what happened against the policy corpus and emits "Policy Gap" / "SOP Update Required" notes.
- *Records:* nothing tamper-evident; it *judges* reports rather than preserving them.
- *Proves:* nothing cryptographically. Its strength is semantic — an LLM can notice that a report doesn't square with policy. Its weakness for this phase: **its inputs are the reports**, and at f76caac the reports are the constants in §0. An LLM reviewing fabricated numbers produces fabricated assurance — the exact failure Cluster 2 exists to end.
- *Cost:* not buildable as Phase 1 in any case — §3.8's loop *is* IP-38/SOPShim, ruled into Cluster 4, Phase 3. Building it here would pull Phase 3 forward and still leave no record to review.
- *Verdict:* not a competitor for this phase; it is Phase 3's mechanism, and it becomes meaningful only once Phase 1 gives it a true record to read.

**Recommendation: build (b), with one element imported from (a): the daily anchor record's payload is the Merkle root of that day's entry hashes** (the roadmap says "daily anchor record" without specifying content; Issue #5's DoD says "merkle roots published" — a root over one day's hashes is ~20 lines on top of (b), no tree machinery, no per-entry proofs). Defer from (a), as named non-goals: external timestamp authority, verification API, per-entry Merkle proofs, the <100 ms continuous-detection SLA, compliance report generation. Take nothing from (c) in this phase.

### 1.3 Who writes, who reads — the independence shape

- **New process:** `Cybernetic.Audit.Log` — a GenServer whose only jobs are append, chain, rotate daily, and answer range queries. It is placed **outside the VSM supervision subtree**: a root child of `Cybernetic.Application` beside the telemetry children (`application.ex` `telemetry_children/0` pattern, :353–359), so no VSM system supervises, restarts, or configures it, and it starts in the full tree only (not in `minimal_test_mode`, mirroring how the tree already separates concerns).
- **Writers** call `Cybernetic.Audit.record(event_type, payload)` (a cast; the Log assigns sequence number, timestamp, prev_hash, hash). Writers are the acting modules at the seam (§1.1) — including two witnesses that are *not* S3 (RateLimiter, consumers).
- **Readers:** `ControlSupervisor.get_audit_report/2` is rewired to *query the Log* (§1.4); the verify CLI reads the files directly from disk, bypassing every running process — a checker that does not need the system's cooperation.
- **The audit cycle** (`perform_system_audit/1`) keeps its 60 s cadence and its send-to-S4 shape, but its inputs change (§1.4) and it appends its own `audit_cycle` entry — the conscience recording that it ran, with the counts it found.

### 1.4 What happens to the twelve constants

`perform_system_audit/1` is rebuilt on three sourced inputs, and **any section that cannot be sourced is removed from the report rather than estimated**:

1. **From the Log** (real counts over the report period): algedonic signals by type/source, interventions by outcome, budget denials by key, restarts, causality violations.
2. **From live probes at report time** (not self-report — direct reads of the owning processes): RateLimiter `all_budgets/0` for resource usage; S2 Coordinator state (slots in use vs `max_slots`, priorities) — this requires adding a small read-only `get_stats/0` to the Coordinator, the one additive API in this design; Service `stats/0` for S4 provider health.
3. **Reconciliation:** the cycle cross-checks Log counts against independent counters where both exist (e.g. budget denials in the Log vs RateLimiter's own budget state movement; algedonic entries vs ControlSupervisor's `state.metrics.algedonic_signals`). A mismatch is itself an anomaly in the report — this is the design's partial answer to omission (§5).

`audit_policy_compliance` becomes: violations = the period's recorded policy-violation and causality-violation entries; `compliant: true` is emitted only when the chain verified for the period **and** zero violation entries exist — compliance becomes a claim about a checked record, not a constant. CPU/memory leave the audit report entirely (they were never audit data; health monitoring already owns them elsewhere).

Existing tests (`test/cybernetic/vsm/system3/control_supervisor_test.exs:253–313`) assert report *shape* (period, control_state, health/compliance summary maps) in the sampled range, not the constant values — the branch must re-verify every assertion and update any that encode the fabricated values; that is expected work, not baseline paydown (§6).

---

## 2. IP-32 — PolicyIntelligence: real scorers, real detectors

Scope decision (see D6): the fiction is the **whole non-LLM layer**, so the design covers all of it, function by function. The LLM path is untouched.

| Function (public API) | Today | Design |
|---|---|---|
| `recommend_governance/2` (:47) — fallback `fallback_governance_check/3` | `check_rule_violations → []`, `find_policy_overlaps → []`, recommendations `→ []` | **Real deterministic detectors.** Policies are maps with `id`, `rules`, authority-domain fields: rule violations = proposed policy breaching the four `default_governance_rules` checks that are mechanically decidable (authority-domain overlap with an existing policy; missing version field; cross-system scope without the approval marker). Overlaps = shared authority domain or shared rule keys with different values. Recommendations generated from the actual conflicts/overlaps found (one per finding, templated from the finding, not from an LLM). |
| `assess_system_alignment/1` (:61) — fallback `basic_alignment_check/1` | detectors `→ []`, score `→ 0.85` | **Real detectors + real score.** Conflicts = same rule key set differently by two systems' policies; coverage gaps = systems in the VSM set (S1–S5) with no policy, plus governance-rule domains no policy covers. `alignment_score = 1 − (weighted findings / weighted possible)`: conflicts weigh 1.0, gaps 0.5, denominator = total rule keys examined + systems examined; score is 1.0 only when the detectors ran and found nothing. The detectors' inputs are the actual policy maps passed in — no external reads. |
| `evolve_meta_policies/2` (:54) — fallback `adaptive_meta_policy_evolution/2` | `calculate_system_performance(_metrics) → 0.8`; `adjust_for_performance(policies, _score) → policies`; `confidence: 0.7` literal | **Real performance score from the caller's metrics map**, with a defined formula over keys the design names and validates: `performance = 0.4·success_rate + 0.3·(1 − denial_rate) + 0.3·(1 − min(error_rate·5, 1))`, each input clamped to [0,1]; **if a key is absent the score is `:insufficient_data`, not a default** — `evolve_meta_policies` then returns the policies unadjusted with that reason, instead of adapting on a fabricated number. `adjust_for_performance` acts on the real score: below 0.5 → `governance_strictness` steps up one level and `learning_rate` halves; 0.5–0.8 → no change; above 0.8 → `learning_rate` +10% capped. `confidence` = fraction of the three formula inputs actually present (1.0, 0.67, or 0.33) — a data-completeness measure, labeled as such. |
| `analyze_policy_evolution/2` (:40) — fallback `fallback_evolution_analysis/2` | `evolution_score: 0.5` literal; history is `[policy]` (single version, `get_policy_history/1`) | **Score removed, not replaced.** The fallback returns its monitoring recommendation (which is honest — it is advice, not measurement) with `evolution_score: nil` and `score_basis: :unavailable_without_history`. Computing a real evolution score needs multi-version policy history, which the Policy store does not keep today; inventing a proxy (version count, age) would be a new painted instrument. Named as a follow-up, not built. |

**Callers:** none exist (§0), so no caller migration is needed; the supervision entry (`application.ex:185`) and public API signatures are unchanged. What changes is that the module's outputs become safe to consume — which is the precondition for Phase 3's SOP loop grading anything with them.

**Named real inputs, verified at f76caac:** the metrics map for `evolve_meta_policies` is caller-supplied by design; the design names its keys (`success_rate`, `denial_rate`, `error_rate`) and documents that at f76caac the natural producer of those values is the Phase 1 audit report itself (Log counts + RateLimiter state) — wiring a specific producer is a Phase 3 concern (the §3.8 loop is the consumer), deliberately not built here.

---

## 3. IP-31 — Causality: the smallest evidentiary change

Current: 13 lines, wall-clock `x-lamport`, no callers. The design makes the header mean what it says, at the two choke points the transport already has:

1. **A real Lamport clock.** New small module `Cybernetic.Transport.AMQP.LamportClock`: a per-node counter in an `:atomics` ref owned by a tiny GenServer started with the transport children (or, simpler and sufficient: the counter lives in the Publisher process state — see below). `tick/0` increments and returns; `merge/1` sets local to `max(local, received) + 1`. `Causality.put_headers/3` is rewritten to stamp the ticked value; the opaque `x-clock` term header is dropped (it carried a caller-supplied term nothing produced or read).
2. **Stamp at the single publish choke point:** `Cybernetic.Core.Transport.AMQP.Publisher.publish/4` (`publisher.ex:51`) — every publish (including the IP-30 retry republish, which therefore *continues* the chain instead of restarting it) gets `x-lamport` + `x-node` merged into its headers.
3. **Merge + check at the consume choke points:** `Cybernetic.VSM.AMQPConsumer` dispatch (the `dispatch_with_retry/5` path, `amqp_consumer.ex:173`) and S4's consumer (`process_delivery/4`). On each delivery: merge the received clock; **check** — a received `x-lamport` strictly less than the last value seen from that `x-node` is a regression (replay, reorder, or a second publisher sharing a node id).
4. **A violation produces evidence, not a log line:** the consumer calls `Cybernetic.Audit.record(:causality_violation, %{node: …, expected_after: …, received: …})` (the IP-27 sink — this is why causality is branch 2, after the audit core) and emits a `:telemetry` event `[:cybernetic, :transport, :causality_violation]`. Processing continues — causality is evidence, not a gate; rejecting on violation would let a malformed header become a denial-of-service.

What this proves: a per-node monotonic ordering over published messages, and detectable regressions. What it does **not** prove: cross-node causal order in the vector-clock sense — Lamport gives a consistent total order compatible with causality, not causality itself. Vector clocks are considered and rejected for this phase: no consumer of true causal order exists yet, and the audit needs a spine, not a lattice. (The litepaper CONFIRMS the intent — §2.1/§2.2 causal ancestry per message; the mechanism remains the repo's choice, per the addendum.)

Publisher-state vs standalone clock process: the design takes the standalone `:atomics` holder (started under the transport supervision) — the Publisher is pooled (`publisher_pool.ex`), so per-process counters would mint competing sequences under one node id and manufacture false violations.

---

## 4. IP-35 — Tracing: wire OTel, delete the phantom

**Recommendation: do not complete `Core.Transport.AMQP.Tracing`. Delete it, and put the spans at the seams through the already-running `Cybernetic.Telemetry.OTEL`.**

Reason, from the code: the phantom's `traced_publish` hard-codes a direct call to `Publisher.publish` — completing it means either routing all publishes through a second wrapper (a parallel seam to keep forever) or leaving it as an alternative path callers may or may not use, which is how it became a phantom. Meanwhile `OTEL.setup()` already runs at boot (`application.ex:25`) and `OTEL.with_span/3` + `inject_context/1` already exist and are the house API. The tracing the system needs is four call sites, not a module:

| Span | Seam | Context handling |
|---|---|---|
| `amqp.publish` (producer) | Inside `Publisher.publish/4` (`publisher.ex:51`), around the channel call | `OTEL.inject_context/1` into the AMQP headers — the same header list IP-31 stamps, so one message carries trace + causal context together |
| `amqp.consume` (consumer) | `AMQPConsumer` dispatch entry (`dispatch_with_retry/5` path) | Extract parent context from delivery headers; span covers dispatch + outcome |
| `vsm.dispatch` | Inside the per-system dispatch the consumer calls | Child of the consume span; attribute: system, routing key |
| `s4.route` | System4 Router's route seam | Child of the S4 consume span; attributes: episode kind, provider chosen |
| `amqp.retry` (event/link, not a span root) | `RetryHelper.with_retry/4` republish (`retry_helper.ex`) | Span event on the consume span + the republish goes through `Publisher.publish`, so it gets its own producer span linked by the carried headers |

`traced_consume`'s callback registry (`set_consume_callback/1`) has no analogue and none is needed — the consumers are known modules, not registrants.

Deletion note: `lib/cybernetic/core/transport/amqp/tracing.ex` (110 lines) is deleted on the tracing branch; its moduledoc's promise ("AMQP tracing instrumentation for OpenTelemetry") becomes true of the Publisher/Consumer instead. Baseline note: the 5 `DynamicTracingTest` failures in the canonical 60 concern a *different* feature (VSM handler tracing) and are untouched by this design — they stay baseline (§6).

Paper check (addendum IP-35: REFINES): the litepaper wants request-tracing *latency patterns* as an input to zombie detection (IP-11, Cluster 3, DEFERRED). OTel spans produce exactly that data; nothing in this design pre-builds the zombie consumer.

---

## 5. Independence statement (Beer S3*)

The requirement: the conscience must not depend on the audited systems' self-reports. How this design fares, place by place:

- **The record-keeper is independent.** `Cybernetic.Audit.Log` sits outside the VSM subtree, is supervised from the application root, and its files are verifiable offline by a CLI that never talks to the running system. S3 cannot edit, rotate, or suppress the record after the fact without breaking the chain detectably.
- **Two of the event classes have independent witnesses.** Budget denials are recorded by the RateLimiter itself; causality violations and poison rejects are recorded by consumers. S3 does not grade those papers.
- **The audit cycle reconciles.** Log counts are cross-checked against counters S3 does not solely control (RateLimiter state, consumer-side events), and a mismatch is reported as an anomaly (§1.4.3).
- **Named honestly — where this design still trusts a self-report:** algedonic signals, interventions, and restarts are recorded *by S3 at the moment it acts*. The recording seam is synchronous and in the acting call path (not a later summary), and the chain makes later editing evident — but **no mechanism in this phase can prove S3 did not omit an action entirely**. The mitigations are the reconciliation step and the independent witnesses; full omission-proofing would require the actions themselves to be mediated by an independent party (e.g. interventions executed *through* the audit process), which is a control-path redesign, not an audit build, and is explicitly out of scope (§8). The design also trusts the host clock for timestamps and the filesystem for the JSONL store; the daily anchor (D3) is the mitigation for the latter.
- **IP-32's detectors** read the policy maps they are handed — they verify *internal consistency of the corpus*, not that the corpus is complete. A policy nobody registered cannot conflict. Stated, accepted, and the same limit the paper's §3.8 loop has.

---

## 6. Test strategy and the baseline

- **The canonical 60 stays the bar, unchanged in definition:** every Phase 1 branch ships with zero *new* failures vs `failures-transport-config-branch.txt` + BOOT_OK soak, exactly as Phase 0.
- **No baseline paydown is bundled into this phase.** Verified against the baseline file: **zero** of the 60 failures are in the touched areas (ControlSupervisor, PolicyIntelligence, Causality, AMQP Tracing test files) — the only "tracing" matches are the 5 `DynamicTracingTest` failures, a different feature this design does not touch. There is therefore nothing in-scope to pay down, and sweeping unrelated baseline failures into the conscience build would blur exactly the measurement this phase exists to make honest. (The greenfield condition — the 60-failure debt must get paid — stands as its own future ruling; it is not discharged or worsened here.)
- **Expected test edits (not paydown):** audit-report tests that encode fabricated values, if any beyond the shape assertions sampled at `control_supervisor_test.exs:253–313`, are updated on branch 1 with the change named in the commit body, as Phase 0 did for the addressing test.
- **New tests per item:**
  - *Audit:* chain integrity (append N, verify range OK); tamper cases (edit a byte, delete a line, swap two lines → verify fails and names the first bad sequence); rotation/anchor (day boundary produces an anchor whose root matches recomputation); report sourcing (seeded Log + stubbed probes → report counts equal the seed, and a tampered period reports `compliant: false`); writer isolation (Log survives a ControlSupervisor restart with chain intact).
  - *Scorers/detectors:* governance fallback finds a planted authority overlap and a planted rule violation (previously returned `[]`); alignment score is 1.0 on a consistent corpus and drops by the formula on planted conflict/gap; performance formula on known inputs incl. clamping; **missing-input case returns `:insufficient_data` and leaves policies unadjusted** (the anti-constant test); evolution fallback returns `evolution_score: nil`.
  - *Causality:* stamped headers are monotonic across publishes from one node; merge advances the local clock; a replayed/regressed header produces exactly one audit entry + telemetry event and processing continues; retry republish carries a *higher* lamport than the original delivery.
  - *Tracing:* publish injects trace context into headers (assert header presence + span recorded via the OTel test exporter or span capture); consume extracts and parents the dispatch span; retry path emits the retry event. (If span capture proves impractical in the test env, the branch falls back to asserting header propagation + `OTEL.with_span` invocation via a test exporter — the branch report must state which was achieved.)

---

## 7. Sequencing inside Phase 1 (proposed branch split)

1. **`phase1/audit-core`** — `Cybernetic.Audit.Log` + config + S3/RateLimiter recording seams (§1.1, S3-domain rows) + `perform_system_audit`/`get_audit_report` rewire (§1.4) + `cyb.audit_verify` CLI. *First because IP-31's sink and IP-27's own cycle entries depend on it.*
2. **`phase1/causality`** — Lamport clock + Publisher stamp + consumer merge/check + audit sink wiring. *Depends on branch 1 merged (the sink).*
3. **`phase1/scorers`** — PolicyIntelligence detectors, scorers, `:insufficient_data` posture, evolution-score removal. *Independent of 1–2 in code; ordered third so its branch diff stays reviewable, and so a future producer can target the audit report's real fields.*
4. **`phase1/tracing`** — OTel spans at the five seams (§4) + deletion of `Core.Transport.AMQP.Tracing`. *Last: it touches Publisher.publish and the consumer dispatch, the same files branches 1–2 touched; going last avoids stacking three open branches on the transport choke points.*

Merges one at a time on Jay's tap, in this order, per the Phase 0 pattern.

---

## 8. Out of scope (deliberately not touched)

- **The §3.8 SOP / reporting-hub loop** (IP-38, IP-12–14, IP-36–37) — Phase 3, Cluster 4. Phase 1 builds the record that loop will read; it does not build the reader.
- **Shadow-mode FP/FN statistics** (IP-03) and the Goldrush reflex wiring (IP-01–10) — Phase 2, Cluster 1.
- **Recursive VSM / zombie detection** (Cluster 3) — DEFERRED by ruling; tracing produces latency data it will one day consume, nothing more.
- **Issue #5's deferred items:** external timestamp authority, verification API, per-entry Merkle proofs, <100 ms continuous tamper-detection, compliance report generation (§1.2a).
- **The Admin Console** (`/admin/audit` route, roadmap line 6 / Issue #6) — a reader UI over this phase's record; separate ruling if wanted.
- **Intervention mediation** (routing S3's actions *through* an independent party to defeat omission) — §5's named limit; a control-path redesign, not this phase.
- **IP-28 rename** — still held for Jay's name pick; untouched by every branch above.
- Neighboring constants noticed during census and **not** in this cluster's ruling: ControlSupervisor's intervention stubs (`redirect_traffic → {:ok, :redirected}`, `scale_resources → {:ok, :scaled}`, `emergency_stop → {:ok, :stopped}`, `control_supervisor.ex:1287–1289`) and its random-jitter CPU/memory health helpers (:1309–1330). Flagged for the record; fixing them is not Cluster 2 scope.

---

## 9. Decision points for Jay

1. **D1 — IP-27 mechanism.** (a) Issue #5 full spec (Merkle trees, verification API, external timestamp authority, <100 ms detection) · (b) Roadmap narrowing (append-only JSONL + rolling prev_hash + daily anchor + CLI verify) with the anchor carrying the day's Merkle root · (c) §3.8 LLM review loop instead of a record. **Recommendation: (b) as specified in §1.2** — (c) is Phase 3's mechanism and has nothing true to read until a record exists; (a)'s extra machinery serves third-party auditors who don't exist yet, and its deferred items are named so they can be added without redesign.
2. **D2 — Audit store medium.** JSONL files on local disk (roadmap's literal text; offline-verifiable; independent of the app's own database) vs an Ecto table in `Cybernetic.Repo` (queryable, but the record then lives in a store the system itself administers, and "verify" needs the DB's cooperation). **Recommendation: JSONL files.**
3. **D3 — Daily anchor publication.** File-only (anchor is the day's last JSONL entry) vs file + the root hash also emitted to a place outside the box (e.g. posted as an Issue #86 comment by a daily task, or written to a git-tracked file). File-only leaves the whole-chain-rewrite window at "anyone with write access to the audit dir + writer"; an external copy closes it to zero. **Recommendation: file-only for the build, with the anchor record designed to carry the root so external publication is a later one-line addition — rule on external publication when Phase 1 lands, not now.**
4. **D4 — Unsourced audit-report sections.** The rebuilt report (§1.4) covers only what the Log + live probes can source; the old S1 latency/error-pattern and S2 fairness/bottleneck sections have no real source at f76caac and would be **removed** (report shrinks, every number in it is checkable). Alternative: keep the sections and fill them with `source: :unavailable` markers. **Recommendation: remove them** — a conscience that prints "unavailable" in four places teaches readers to skip its output; the sections can return when a phase gives them a source.
5. **D5 — IP-35 route.** Wire spans through the existing `Cybernetic.Telemetry.OTEL` at the Publisher/Consumer/Router seams and **delete** `Core.Transport.AMQP.Tracing` (110 lines, zero callers) vs complete the Tracing module and route callers through it. **Recommendation: wire OTel + delete the module** (§4's reasoning: completing it preserves a parallel seam, which is how it became a phantom).
6. **D6 — IP-32 scope.** Scorers only (the two constant functions) vs the whole non-LLM layer (detectors, recommendations, adjust, literals — §2's table). **Recommendation: the whole layer** — fixing only the two scorers would leave governance returning "no conflicts, no overlaps" from detectors that return `[]` unconditionally, i.e. a real score computed over fabricated findings.
7. **D7 — Evolution score.** Remove `evolution_score` from the fallback output (`nil` + `:unavailable_without_history`) vs compute a proxy from available data (policy age, single-version history). **Recommendation: remove it** (§2) — a proxy metric here is a new painted instrument in the phase whose entire premise is not painting instruments.

---

*Prepared 2026-11-28. Census read-only at f76caac; no repo files modified, nothing committed or posted.*
