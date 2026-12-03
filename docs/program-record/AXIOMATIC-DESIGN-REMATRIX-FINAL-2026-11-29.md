# cybernetic-amcp — Axiomatic Design Re-Matrix, FINAL (2026-11-29)

Repo: [jmanhype/cybernetic-amcp](https://github.com/jmanhype/cybernetic-amcp) · Re-derived against main `07d0c1708c1feb64446d5d4c958f3710e0fee563` (tree `34d9ad9f1f53480d73201ac3df702992de0fbe4c`), read from the `amcp-merge` worktree (hash + tree verified before work began).
Lineage: `AXIOMATIC-DESIGN-ANALYSIS.md` (2026-11-26, at `ec6b8ee` — **23 off-diagonal terms**) → `AXIOMATIC-DESIGN-REMATRIX-2026-11-27.md` (at `d765602` — **17 terms**) → this pass (at `07d0c17`, after Phases 0–5). Same FRs (FR0 + FR1–FR12), same DPs, same conventions, so all three matrices are cell-comparable.
Method: **static code reading + grep verification against the final tree**, plus one executed probe (the audit-sanitizer check, §5) and the closing suite run (reported in `CLOSING-AUDIT-2026-11-29.md`). Every changed cell and every changed diagonal verdict below carries file-level evidence from `07d0c17`. Merge receipts were treated as claims and checked, not cited as evidence.

**Conventions (unchanged from both prior passes).** ✕ = a DP from another row *materially participates* in delivering that FR in the running system, benign or defective. Assignments carried forward: the shared `Cybernetic.Intelligence.Embeddings` module → **DP4**; `Cybernetic.Storage` → **DP7**. One assignment is new in effect and is argued explicitly in §4: the Phase 1 `Cybernetic.Audit.Log` is assigned to **DP3's family** (it is the DP that delivers FR3.5, tamper-evident audit — at baseline that DP lived inside ControlSupervisor as constant getters; it now lives in a dedicated store that ControlSupervisor's report builder reads). Writers *into* the log are observation plumbing (like telemetry) and are not drawn; *readers* whose FR delivery depends on the log are drawn.

---

## 1. The final level-1 matrix

|  | DP1 | DP2 | DP3 | DP4 | DP5 | DP6 | DP7 | DP8 | DP9 | DP10 | DP11 | DP12 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **FR1** | ● | | ✕ | | | ✕ | | | | ✕ | | |
| **FR2** | | ● | | | | ✕ | | | | | | |
| **FR3** | | | ● | | ✕ | ✕ | | | | | | |
| **FR4** | | | ✕ | ● | | ✕ | | | | | | |
| **FR5** | | | ✕ | ✕ | ● | ✕ | | | | | | |
| **FR6** | | | | | | ● | | | | | | ✕ |
| **FR7** | | | | | | | ● | | | | | |
| **FR8** | | | | ✕ | | | | ● | | | | ✕ |
| **FR9** | | | | ✕ | | | ✕ | | ● | | | |
| **FR10** | | | ✕ | ✕ | | | | | | ● | | |
| **FR11** | | | | | | | | | | | ● | |
| **FR12** | | | | | | | | | | | | ● |

**18 off-diagonal terms: 10 above the diagonal, 8 below.** (2026-11-27: 17 — 10 above, 7 below. Baseline: 23 — 16 above, 7 below.)

The count went *up* by one since `d765602`, and §2 explains why that is not a regression: the one new term is a designed audit-review edge that Phases 1+3 deliberately built, and it is drawn only because this pass assigns the audit store to DP3's family (the borderline is argued in §4). Every defect-shaped term the prior passes identified is gone; what remains is the VSM control triangle plus designed transport/config dependencies.

FR7, FR11, FR12 rows remain clean.

## 2. Verdict

**As drawn: NOT lower-triangular** (10 terms above the diagonal), as in both prior passes.

**Under any permutation: still coupled — but the cyclic core is now exactly the designed VSM control triangle, and nothing else.** The FR→DP dependency digraph has **two elementary cycles**, both inside {FR3, FR4, FR5}, sharing the FR3 × DP5 edge:

> **C1 (from `d765602`, unchanged):** FR3 → DP5 → FR5 → DP4 → FR4 → DP3 — S3 enforces S5 policy; S5's intelligence obtains inference through S4's Router; S4's inference consumes S3's budget limiter.
>
> **C2 (new):** FR3 → DP5 → FR5 → DP3 — S3 enforces S5 policy (FR3 × DP5); S5's review loop reads S3's audit record to govern (FR5 × DP3, §4).

Every edge in both cycles is a *designed* Beer control-loop dependency — policy enforcement downward (S5→S3), audit review upward (S3→S5, Beer's S3* channel), inference upward (S5→S4), budget control downward (S4→S3) — each one-directional, each running through a single named choke point (the PolicyFeed/`update_policy/2` dispatch, the Audit.Log, the Router, the RateLimiter), each honestly reported in the code's own docs. At baseline the cycles were made of a bypass, a counterfeit, and a discarded-token seam; at `d765602` one designed cycle remained; at final main the cyclic core is the architecture's own shape, twice over. Axiom 1 is still formally violated — a VSM *is* a set of deliberate control loops, and this matrix now shows exactly that and nothing more. Breaking C2 is a one-line classification decision (re-house the audit store as unassigned platform substrate, §4); breaking C1 remains the design decision the 2026-11-27 pass posed (move budget *enforcement* into DP4 with DP3 auditing after the fact). Neither is a defect repair.

## 3. Cell diff — the 17 terms at `d765602`

| # | Cell | Status at final main | Evidence (final tree) |
|---|---|---|---|
| 1 | FR1 × DP3 | UNCHANGED | `restart_component` / `vsm_child_id/1` still map system numbers to real child IDs (control_supervisor.ex:822-825+); S3 health probes of S1/S2 are real process queries. |
| 2 | FR1 × DP6 | UNCHANGED | S1 MessageHandler still publishes via `Transport.Behaviour.publish` (system1/message_handler.ex:260,361) and the Core AMQP Publisher (:223). |
| 3 | FR1 × DP10 | UNCHANGED (was REDUCED at `d765602`) | Placement half stays fixed (TelegramAgent under S1.Operational); intake half stands: the edge webhook still dispatches via Oban `TelegramDispatcher` (telegram_controller.ex:173,216). |
| 4 | FR2 × DP6 | UNCHANGED | S2 MessageHandler publishes via the transport, as before. |
| 5 | FR3 × DP5 | UNCHANGED | Policy enforcement from S5 now runs through the Phase 3 artifact path: `PolicyFeed` casts active artifacts to `ControlSupervisor.update_policy/2` (policy_feed.ex:61); S3's AMQP dispatch feeds the same call. |
| 6 | FR3 × DP6 | UNCHANGED | S3 consumes `cyb.s3.control` via the shared `VSM.AMQPConsumer` (application.ex). |
| 7 | FR4 × DP3 | UNCHANGED (designed choke point) | `Router.check_budget/2` (router.ex:265) consults `System3.RateLimiter` before every provider call. One leg of cycle C1. |
| 8 | FR4 × DP6 | UNCHANGED | `System4.AMQPConsumer` supervised; S4 MessageHandler remains the transport-facing surface. |
| 9 | FR5 × DP4 | UNCHANGED | `PolicyIntelligence` routes all inference via `Router.route/1` (policy_intelligence.ex:269); `LLMBridge` still feeds `SOPEngine` its `{:s4_suggestions}`. One leg of cycle C1. |
| 10 | FR5 × DP6 | UNCHANGED | S5 consumes `cyb.s5.policy` via the shared consumer into a real MessageHandler. |
| 11 | FR6 × DP12 | UNCHANGED (designed, validated) | Per-environment config still selects DP6's binding; the wrong-shape value still raises (`Behaviour.current_transport/0`); prod still raises without `AMQP_URL`. |
| 12 | FR8 × DP4 | UNCHANGED | `Capabilities.Registry.discover/1` embeds the query via the shared Embeddings DP (capabilities/registry.ex:293). |
| 13 | FR8 × DP12 | UNCHANGED — **the least benign surviving term** | 131 bridge tools still exist only if committed config points at external processes by **machine-absolute path**: `config :cybernetic, :craft_mcp, command: "/home/hatch/.local/bin/craft-anything-cli"` (config.exs:99) and `config :cybernetic, :magg, command: "/home/hatch/workspace/magg-sidecar/venv/bin/magg", cd: "/home/hatch/workspace/magg-sidecar"` (config.exs:111-113). Still committed config, not environment variables; still invisible to anyone deploying elsewhere. Graceful degradation keeps the failure survivable and the tools silently absent — the phantom shape in a config costume, exactly as flagged at `d765602`. No phase touched it. |
| 14 | FR9 × DP4 | UNCHANGED (character transformed at `d765602`) | SemanticContainer embeds through the single shared DP with no fallback. |
| 15 | FR9 × DP7 | UNCHANGED as a term — **its caveat is cured** | At `d765602` this term carried the "metadata is ETS-only, a restart orphans it" caveat. Phase 4 made SemanticContainer a write-through cache over the `semantic_containers` Repo table (semantic_container.ex:679-772: Repo.insert on create, boot rehydration from Repo rows, pgvector search at :322). DP7 now genuinely persists what DP9 stores — on the create path. Residual: the three post-create mutations remain ETS-only (§5, open item). |
| 16 | FR10 × DP3 | UNCHANGED | Gateway RateLimiter plug, Telegram controller, and the served-MCP pipeline all consult `System3.RateLimiter`. |
| 17 | FR10 × DP4 | UNCHANGED | Generate controller routes episodes through `Router.route/1`; health controller probes `System4.Service`. |

**Tally: 17 UNCHANGED as terms (one with its caveat cured), 0 gone, 0 moved.** The remediation after `d765602` worked almost entirely on the *diagonal* (§5) and on assembly (supervision), not on the term structure — which is the correct order: the terms that remained at `d765602` were already the designed ones.

## 4. The one new term — FR5 × DP3, and the borderline it sits on

| Cell | Status | Evidence |
|---|---|---|
| FR5 × DP3 (below diagonal) | NEW — designed | Phase 3's §3.8 review loop (`Cybernetic.VSM.System5.ReviewCycle`, booted at root in application.ex) delivers part of FR5 — periodic governance review — by *reading the audit record*: `Audit.Log.entries_between/2` (review_cycle.ex:9,45). The audit store is FR3.5's DP (see below), housed in DP3's family, so S5's governance now materially depends on DP3's store. This is Beer's S3* audit channel running in its designed direction (S5 reviews what S3 recorded). |

**The borderline, stated plainly.** Phase 1 deliberately placed `Cybernetic.Audit.Log` *outside* the VSM supervision subtree ("no VSM system supervises, restarts, or configures it" — application.ex comment), i.e. its designers treated it as platform substrate, like PubSub — and neither prior pass drew terms for PubSub. If the audit store is classified as unassigned substrate, FR5 × DP3 vanishes and the final graph has exactly the one cycle (C1) found at `d765602`. This pass draws the term, for one consistency reason: the baseline assigned `Cybernetic.Storage` to DP7 because FR7's statement includes persistence, and FR9 × DP7 was drawn when DP9 persisted through it. The audit store stands in the same relation to FR3.5 — it *is* the tamper-evident audit DP (hash-chained JSONL, Merkle daily anchors, chain verification), and FR5's review loop reads it the way DP9 reads Repo rows. Drawing it makes the matrix *more* coupled on paper (18 terms, two cycles) while describing a system that is strictly better than the one at `d765602` — the honest price of a consistent assignment rule, and the reason this section exists: **the +1 is an accounting consequence of a designed feature, not a new defect.** A future pass that prefers the substrate classification should say so and report 17 terms / 1 cycle; the code facts are identical either way.

**Examined and deliberately not drawn:** audit *writes* (Goldrush.Engine `:rule_match` verdicts, Zombie Detector `:zombie_verdict` entries, CentralAggregator `:episode` entries, Causality `:causality_violation` records) — observation plumbing into FR3.5's store, the same convention that keeps telemetry out of every row. BeliefSet's snapshot persistence (Repo) is intra-DP7 (BeliefSet is a DP7-family CRDT). MiniS5's evaluation-time read of the Policy Pipeline is intra-recursive-VSM plumbing under FR1's umbrella (the recursive layer has no level-1 DP of its own in this decomposition, as at baseline). The Zombie Detector's designed-but-unwired promotion target (`ControlSupervisor.intervene({:process, pid}, :restart_component, …)`) is **not** a live term: the detector is shadow-only at final main and calls nothing in DP3 (detector.ex moduledoc states the wiring is deliberately not connected).

## 5. Diagonal re-census — the defect shapes, audited

The 2026-11-27 pass left 18 baseline-flagged diagonal cells at: **7 REAL · 2 REDUCED · 9 STILL defective**, plus 3 newly-flagged defective cells. Final state of every one, verified at `07d0c17`:

| Cell | At `d765602` | At final main | Evidence |
|---|---|---|---|
| FR5.3 algedonic path | REAL | **REAL — now genuinely fed end-to-end** | The two input breaks the inventory found are both fixed: TelemetryAlgedonic's wildcard attach is replaced with concrete event names (`[:amqp, :message, :processed/:error/:replay]`, telemetry_algedonic.ex:18-22) and the S4 consumer emits exactly those at its dispatch seam (system4/amqp_consumer.ex:137-171); the Goldrush Pipeline's `[:cybernetic, :work, :finished]` input now has in-app producers at *both* consumer seams (Phase 2 D4). Residual: S5's MessageHandler still has no algedonic-specific clause (grep: zero hits) — critical-pain copies addressed to S5 land in generic dispatch; the intervention path itself runs through S3 and is closed. |
| FR4.6 embeddings | REAL | **REAL** | Single shared DP; errors propagate; no fallback anywhere (grep-verified pattern from `d765602` unchanged in kind). |
| FR8.6 MCP protocol surface | REAL | **REAL** | As at `d765602` (stubs deleted; MAGGAdapter real; Anubis served catalog). |
| FR8.2 semantic discovery | REAL, complexity caveat | **REAL, complexity caveat STANDS** | Embeddings are real vectors, but `match_semantic` is *still* an exhaustive cosine scan over every capability in the Registry's state (capabilities/registry.ex, `handle_call({:match_semantic, …})`: Map.values → filter → cosine → sort → take). The content defect was cured in 2026-11; the complexity-class defect was never touched by any phase. |
| FR9.3 semantic store/search | REAL, persistence caveat | **REAL — caveat cured on the create path** | pgvector is the primary store and search path (semantic_container.ex:322); create is write-through (Repo.insert, :772) with boot rehydration (:714-723). Residual (open item, §7 of the closing audit): `update_metadata`/`attach_capabilities`/`set_policy` mutate ETS only (handle_call bodies verified — `:ets.insert`, no Repo write), so post-create mutations still do not survive a restart. |
| FR5.2 SOP execution | REAL, narrow | **REAL — broadened** | Phase 3 replaced the single `"tag"` action with a runner family: `sop_engine/runners/{tag, publish, sop, workflow, audit_note}.ex`, each a real `run/3`. Still an honest subset (no AMQP/HTTP/function runners), and the code no longer pretends otherwise. |
| `Server` hard-coded VSM answers | GONE (by removal) | **GONE** | Unchanged. |
| FR4.4 safe degradation | REDUCED, still defective | **REDUCED, still defective — verbatim** | `Providers.Null` remains out of every default chain (reachable only via an explicit `:null` chain key, router.ex:240,256). The masked success survives in exactly the place flagged at `d765602`: when the Service process is not running, `route_episode/1` and `analyze_episode/1` return `{:ok, %{provider: :null, content: "Service not available"}}` (service.ex:57,68) — unavailability dressed as success. No phase touched it. |
| FR6.3 retry | REDUCED, still defective | **REAL** | Phase 0 (IP-30) wired the phantom: both consumers now run failures through `RetryHelper.with_retry/4` (vsm/amqp_consumer.ex:216; system4/amqp_consumer.ex:264) — `_retries` counted in headers, republish with backoff expiration, poison at ≥5 → dead-letter (retry_helper.ex:23-149). The FR as stated (retry *with backoff*) has a DP for the first time. |
| FR3.5 tamper-evident audit | **STILL CONSTANT** | **REAL** | The constants are *gone from the tree* (grep for `1000` / `0.98` / `compliant: true` in control_supervisor.ex: zero hits). In their place: `Cybernetic.Audit.Log` — append-only JSONL, per-entry `sha256(prev_hash <> canonical(entry))` chain, daily anchor carrying the day's Merkle root, `verify_chain/0`, a `mix cyb.audit_verify` CLI — and `get_audit_report/2` now derives its audit section from log entries + chain verification + a counter-vs-log reconciliation anomaly check (control_supervisor.ex:1444+). Issue #5's narrowed scope (Phase 1 D1) is delivered; its external timestamp authority / verification API / per-entry proofs / <100 ms SLA remain *named non-goals by ruling*, not silent gaps. |
| FR8.4 planning | STILL (scope mismatch) | **STILL — the one untouched diagonal defect** | `Planner.Collaboration` is unchanged in kind: request / submit-contribution / finalize over PubSub (collaboration.ex). No goal decomposition, capability lookup, or step execution was added by any phase. The DP still answers a smaller FR than the one stated. (The module also still carries the name IP-28's held rename targets.) |
| FR9.5 incremental sync | STILL (counterfeit in part) | **REAL** | Phase 4: a Postgres `SyncLedger` + behaviour token plumbing — Contentful's sync token and Drive's startPageToken are now fetched from and committed to the ledger *only on a fully successful page walk* (contentful.ex:175-223; google_drive.ex:195,232; sync_ledger.ex); deletions are real purges through `SemanticContainer.delete/1` (connectors/sync_support.ex:139-161), and sync counts are the writes actually performed. Full-refetch-wearing-an-incremental-interface is gone. |
| FR6.4 causality | STILL (counterfeit) | **REAL** | Phase 1 replaced the wall-clock stamp with a real Lamport clock: `LamportClock.tick/0` at the publish choke point (publisher.ex:108 via `Causality.put_headers/0`), `observe/2` merge + regression detection at *both* consume choke points (`check_and_record/1`, called at vsm/amqp_consumer.ex:188 and system4/amqp_consumer.ex:228); regressions are recorded as `:causality_violation` audit entries. The old `x-clock` term_to_binary blob is gone (causality.ex moduledoc documents the replacement). The module has callers for the first time. |
| PolicyIntelligence constants | STILL (constant sub-DP) | **REAL** | Phase 1 scorers: `calculate_system_performance/1` computes from the metrics map and returns `:insufficient_data` when its inputs are absent (policy_intelligence.ex:691,722); `calculate_alignment_score/3` computes from conflicts/gaps/policies (:852); confidence is the fraction of formula inputs actually present; `evolution_score` is `nil` with `evolution_score_reason: :unavailable_without_history` (:331-332, D7). The `0.8` / `0.85` / `0.5` / `0.7` literals are gone. |
| FR9.2 connector registry sub-DP | STILL (2 of 8) | **REAL** | Phase 4 D3: one canonical `@connectors` list in the behaviour module holding **all seven** connector modules (connector.ex:20-28 — the count is seven; the `d765602` pass's "8" was corrected by the Phase 4 WC), `Content.Supervisor.list_connectors/0` delegates to it, and a completeness test fails on drift. |
| FR9.4 ingest documentation | STILL (moduledoc overstates) | **REAL** | Phase 4 D4: `queue_ingest/4` enqueues a real Oban job (`:ingest` queue); results persist in the `ingest_results` table because Oban discards `perform`'s return — and the moduledoc now *says exactly that* (ingest.ex:14-46), including the args restriction and the Pruner overlay. Documentation and DP agree. |
| Twitter Spaces `poll_space_status` | STILL (counterfeit) | **GONE (by removal)** | The whole integrations/streaming subtree was deleted in Phase 0's Cluster-7 kill; no `twitter_spaces.ex` exists in the tree. The counterfeit left with the FR, by ruling. |
| `Tracing` | STILL (phantom) | **GONE (by removal)** | Phase 1 D5 deleted the phantom module (no `tracing.ex` under core/transport, zero references) and wired OTel at the seams (`Cybernetic.Telemetry.OTEL.setup()` in application.ex; telemetry spans at handler seams). |

**Headline count: of the 18 baseline-flagged diagonal cells — 13 REAL, 3 GONE by removal, 1 REDUCED but still defective (FR4.4), 1 STILL defective (FR8.4).** At `d765602` the same 18 stood at 7 / 0 / 2 / 9. Every constant DP from the baseline is gone. Every counterfeit is gone except the FR4.4 residual. The one surviving phantom-shaped item from the prior pass's "new defective" list is FR8.3's transport surface (below).

### The 2026-11-27 pass's three newly-flagged defective cells — final state

1. **Phantom second LLM router (`Integrations.SharedLLM.Router`)** — **GONE.** The entire `integrations/shared_llm/` subtree was deleted (Phase 0 kills); zero `SharedLLM` references remain in `lib/`.
2. **FR8 portability defect (machine-absolute sidecar paths)** — **STILL.** See cell #13 in §3. Unchanged, untouched, and still the correct first item for any future DP12 pass.
3. **FR8.3's transport surface unassembled** — **STILL.** `Cybernetic.Core.MCP.Handler.process/1` still has **zero production callers** in `lib/` (grep over the final tree: only its own definition). Tool invocation is real for in-process callers (`Registry.invoke_tool/3`) and for external clients via the Anubis catalog; invocation *over the AMQP transport* — the path the baseline recorded as live — remains a phantom surface, exercised only by tests. No phase touched it, and none claimed to.

### New defective diagonal cell found by this pass (not in any prior census)

**`DatabaseTool.calculate_metrics/2` fabricates its metrics.** The served MCP catalog's `database.analyze` path computes table metrics as `{metric, :rand.uniform(100)}` for every requested metric (lib/cybernetic/mcp/tools/database_tool.ex:380-384) — random numbers returned to external MCP clients as database metrics. This is a counterfeit sub-DP inside FR8.6/FR10's served surface, present at baseline and at `d765602`, flagged in the remediation's backlog ("DatabaseTool random metric") but never scoped into any phase, and **still live at final main**. It is small, peripheral, and exactly the failure shape this remediation existed to kill; the closing audit records it as the one counterfeit the phases missed.

Also recorded, below counterfeit grade: S1's MessageHandler still calls `Cybernetic.VSM.System1.StatusManager` — a module that **does not exist** — behind a `Process.whereis` nil-guard that degrades to a debug log (system1/message_handler.ex:193-194). A phantom *reference*, fail-safe, unchanged since the DOSSIER noted the module "absent" in 2026-11-23.

## 6. Coupling register cross-check

The baseline's §4 register was already closed at `d765602` (§6 of the 2026-11-27 pass, all ten items). This pass re-verified the closures that Phases 0–5 could have disturbed: **#1 budget bypass** — still closed (PI + LLMBridge both route via Router, §3 cell 9). **#2 duplicate budget DPs** — still closed (`Core.Security.RateLimiter` still has no live callers; S3's limiter is the single choke point, and Phase 4/5 added no new limiter — the Zombie Detector and BeliefSet consult none). **#3 algedonic fragmentation** — still closed, and now fed (§5, FR5.3). **#4/#5 embeddings/HNSW** — still closed; Phase 4's pgvector demotion changed *which* DP serves FR9.3, not the term structure (cell 15). **#6 addressing** — still closed (Topology remains the single declaration site; Phase 5 added no queues). **#9 parallel registries** — still closed (Hermes live, ToolProjection one-way; Phase 5's BeliefSet is a CRDT, not a registry). **#10 edge breaker** — still closed (the plug still records via `register_before_send`). No register item reopened; no phase introduced a new register-grade coupling. The one genuinely new cross-DP dependency of the whole post-`d765602` period is the designed audit-review edge (§4).

## 7. Method note and limits

Static reading + grep verification over `lib/`, `config/`, and `test/` at `07d0c17`, following the two prior passes' method so the three matrices stay comparable. "No caller" claims are grep claims over `lib/`, which cannot see dynamic dispatch on computed module names — the same caveat as prior passes; the one place it bites (FR8.3) was additionally checked against the consumers' dispatch code directly at `d765602` and the consumer files were re-grepped here. One claim in §5's companion audit (the audit sanitizer's DateTime crash) was settled by *execution*, not reading — see `CLOSING-AUDIT-2026-11-29.md` §E. Diagonal verdicts inherit the baseline's FR/DP decomposition unchanged: this document measures the remediation's effect on the baseline's own terms, across the full arc `ec6b8ee` (23 terms, ~⅓ of the diagonal defective) → `d765602` (17 terms, 9 of 18 flagged cells still defective) → `07d0c17` (18 terms by a stricter assignment, 1 of 18 still defective, both cycles designed).

*Prepared 2026-11-29. Lineage: `AXIOMATIC-DESIGN-ANALYSIS.md` (2026-11-26), `AXIOMATIC-DESIGN-REMATRIX-2026-11-27.md`. No repo files were modified by this pass; the closing report is posted on Issue #86.*
