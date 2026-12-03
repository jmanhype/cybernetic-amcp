# cybernetic-amcp — Complete Component Inventory, FINAL

**Repo:** jmanhype/cybernetic-amcp @ `07d0c1708c1feb64446d5d4c958f3710e0fee563` (tree `34d9ad9f`), the final main after Phases 0–5.
**Date:** 2026-11-29 · **Method:** same as the 2026-11-27 inventory (`COMPONENT-INVENTORY-2026-11-27.md`, at `d765602`) — static reading of the tree at `~/workspace/amcp-merge` (application.ex read in full, targeted greps, full reads of keystone modules), extended with the closing suite run (1,256 tests; see `CLOSING-AUDIT-2026-11-29.md` §D). Status vocabulary unchanged: **real** = implemented and wired · **partial** = implemented with a material gap, dead path, or overstated doc · **stub** = placeholder/shell · **dead-but-present** = real code nothing starts or calls.

**Scale:** **227 `.ex` files** under `lib/` (was 223 — a net +4 that conceals the real motion: roughly thirty files deleted across the Phase 0 kills and the stub removals, offset by the phases' new modules), **245 `defmodule` lines** (was 242), **140 test `.exs` files** (was 121), of which **125 `*_test.exs`** (was 106), **15 Ecto migrations** (was 11; new: `sync_states`, `ingest_results`, `reconcile_semantic_containers`, `belief_snapshots`).

---

## Section 0 — Goldrush, re-checked

The 2026-11-27 inventory's §0 found the reflex layer **unfed via three independent breaks**, two of its seven files empty shells, shadow mode absent, and its namesake Erlang library declared but never called. Final state, claim by claim:

| 2026-11-27 finding | At final main |
|---|---|
| DeadZen `goldrush` / `goldrush_elixir` deps declared, SHA-pinned, never called | **RETIRED.** Phase 2 D7 removed both deps (mix.exs:53 carries the retirement comment; no dep lines, no lock entries). The hand-rolled layer now owns the name honestly. |
| `Cybernetic.Goldrush.Engine` — 3-line empty module (**stub**) | **REAL — the subsystem's centre.** 992 lines: a genuine rule registry (engine.ex, now under `core/goldrush/elixir/`). Five rules ship in the registry, **all born `:shadow`**; a shadow match writes only a `:rule_match` verdict to the Phase 1 audit log; an `:active` match additionally emits. Promotion is `set_mode/2`, gated on evidence *recomputed from the audit log*, runtime-reversible, and no code path promotes autonomously. |
| `Cybernetic.Goldrush.Telemetry.Collector` — 3-line empty module (**stub**) | **DELETED** (Phase 2 D2). The file does not exist. |
| `Cybernetic.Core.Goldrush.Bridge` — pattern actions never invoked; its cast would crash TelemetryAlgedonic (**partial**, defect note 1) | **DELETED.** The Bridge is gone from the tree and from the supervision tree; its pattern-matching role is absorbed by the Engine, whose matches have real effects (audit verdicts in shadow, emission when active). The crash-shaped cast path left with it. |
| TelemetryAlgedonic's wildcard telemetry attach could never fire (defect note 2) | **FIXED.** The attach is now to concrete event names — `[:amqp, :message, :processed]`, `[:amqp, :message, :error]`, `[:amqp, :message, :replay]` (telemetry_algedonic.ex:18-22) — and the S4 AMQP consumer emits exactly those names at its dispatch seam (system4/amqp_consumer.ex:137-171). The sliding-window metrics can now move. |
| Pipeline's input `[:cybernetic, :work, :finished]` has no in-app producer (defect note 3) | **FIXED.** Phase 2 D4: work events are born at *both* consumer dispatch seams — `[:cybernetic, :work, :finished]` (with duration) and `[:cybernetic, :work, :failed]` are emitted by `vsm/amqp_consumer.ex` and `system4/amqp_consumer.ex` on every dispatch. The Engine attaches to the same events (engine.ex:150-151,276). The `cyb.probe` task is no longer the Pipeline's only driver. |
| No transition gating on TelemetryAlgedonic emission (defect note 4) | Not separately re-verified in this pass; the algedonic entry point it feeds (`ControlSupervisor.report_algedonic/3`) has dedup recording (`:algedonic_duplicate` audit entries, control_supervisor.ex:336), which bounds the harm at the receiving end. Recorded as *not re-verified*, not as fixed. |
| **Shadow mode (Issue #8/#31): not implemented anywhere in `lib/`** | **IMPLEMENTED.** The Engine's rules are born `:shadow`; shadow matches produce audit-log verdicts and nothing else; promotion is per-rule, operator-invoked, evidence-gated on the log, and reversible (engine.ex:13-95 moduledoc states the discipline; `Cybernetic.Goldrush.ShadowReport` + `FixtureReplay` — two new modules under `lib/cybernetic/goldrush/` — provide the promotion-evidence reporting and fixture replay). The Phase 3 WorkflowHooks implement the same discipline independently (born shadow, `set_mode/2` refuses promotion with `{:error, :no_shadow_matches}`). |
| `:goldrush` runtime config block read by no module (**dead-but-present**) | Not re-verified in this pass (config surface spot-check covered `:craft_mcp` / `:magg` only). Carried as *not re-verified*. |
| CentralAggregator's dead `[:cybernetic, :goldrush, :match]` hook | The aggregator changed materially in Phase 4 (episode emission, §1.10); the goldrush-match hook was not separately re-grepped. Carried as *not re-verified*. |

**Section 0 verdict:** the reflex layer is fed, its registry is real, shadow mode exists as designed, and the library-name fiction is retired. Of the inventory's four Goldrush defect notes, two are fixed outright, one left with its module, and one is bounded at the receiver and flagged not-re-verified.

### CEP → workflow hooks (Issue #15/#38) — re-checked

At `d765602`: a real engine (`WorkflowHooks`, 642 lines) that nobody booted. **At final main: WIRED.** Phase 3 D8 boots it standalone in application.ex (full tree only), born in shadow per its moduledoc, fed by a new companion process `Cybernetic.Intelligence.CEP.HookFeed` (the telemetry adapter feeding Engine rule-match transitions to the hooks). The roadmap's literal `Workflow.run(playbook, ctx)` behaviour still does not exist — what shipped is the engine + shadow discipline + feed, which is the design Phase 3 ruled. Status: **real (shadow-born by design)**.

---

## Section 1 — The supervision tree, diffed

`Cybernetic.Application` (read in full at `07d0c17`), root `Cybernetic.Supervisor`, `:one_for_one`. The **full tree** (non-test env, AMQP enabled, health + telemetry on, Craft/Magg gates off) has **50 top-level children** (was 45). The diff, in start order:

| Change | Child | Phase |
|---|---|---|
| **+** | `Cybernetic.Transport.AMQP.LamportClock` (inside the AMQP splice) | 1 |
| **−** | `Cybernetic.Core.Goldrush.Bridge` | 2 (deleted) |
| **+** | `Cybernetic.Goldrush.Engine` (takes the Bridge's slot, beside TelemetryAlgedonic + Pipeline) | 2 |
| **+** | `Cybernetic.Intelligence.CEP.WorkflowHooks` | 3 |
| **+** | `Cybernetic.Intelligence.CEP.HookFeed` | 3 |
| **+** | `Cybernetic.Intelligence.Zombie.Detector` (standalone, starter timeouts 20 s / 5 s / progress 20 s) | 5 |
| **+** | `Cybernetic.Intelligence.CRDT.BeliefSet` — booted with `node_id: NodeIdentity.id(), sync: true, persistence: true` (the merge-4 enablement) | 5 |
| **+** | `Cybernetic.VSM.System5.ReviewCycle` (the §3.8 loop, beside PolicyIntelligence) | 3 |
| **+** | `Cybernetic.Intelligence.Policy.Pipeline` (the canonical policy-artifact store, booted before VSM.Supervisor) | 3 |
| **+** | `Cybernetic.VSM.System5.PolicyFeed` (casts active artifacts to S3) | 3 |
| **−** | `Cybernetic.Intelligence.HNSW.Index` — **demoted**: no longer booted; pgvector is the primary vector store; the module is retained in the tree and its deletion requires a separate kill ruling (application.ex comment states this verbatim) | 4 |
| **+** | `Cybernetic.Audit.Log` (appended last via `audit_children/0`; sits deliberately outside the VSM subtree) | 1 |

Everything else from the 45-child tree stands, including the AMQP-gated consumers (S4's own + the four shared `VSM.AMQPConsumer` instances), Content.Supervisor, Capabilities.Supervisor, ControlSupervisor, and VSM.Supervisor. The `:minimal_test_mode` tree is unchanged at 7 children.

Supervisors that exist as files at final main: Capabilities, Content, Health, Telemetry, VSM, VSM.Recursive — six. The 2026-11-27 inventory's "never started" list is resolved as follows: `Intelligence.Supervisor` **deleted** (Phase 5 D1 dissolution — Detector, BeliefSet, WorkflowHooks, and the Policy Pipeline all boot standalone instead); `Integrations.Supervisor` **deleted**; `Storage.Supervisor` **deleted**. `VSM.Recursive.Supervisor` remains **not an application boot child** — it is an on-demand DynamicSupervisor whose spawn/governor/metrics internals Phase 5 made real (verified by its own test file, 4/4 on the merged tree at merge 5); nothing in application.ex starts it, which matches its design as a spawn-on-demand mechanism, but a reader of the tree alone should not mistake it for a booted subsystem.

## Section 2 — The named-but-unreal list, closed out

Every entry the 2026-11-27 inventory (§1.9 + Appendix B) named as dead-but-present, stub, or unbooted, with its final state:

| Subsystem (at `d765602`) | Final state |
|---|---|
| CEP WorkflowHooks (dead-but-present) | **REAL** — booted standalone, shadow-born, HookFeed-wired (Phase 3). |
| Zombie Detector (dead-but-present) | **REAL** — booted standalone; two-class registration (Class P consumers + self-reporters; Class H self-ticking singletons); shadow `:zombie_verdict` audit entries; node-level suspect-marking via arrival bookkeeping (Phase 5). Deliberately *not* wired to act: the `intervene({:process, pid}, :restart_component, …)` promotion target is documented in its moduledoc and unconnected — promotion is a future ruling, stated in the code. |
| Policy DSL / Pipeline / Runtime (dead-but-present) | **REAL** — the Pipeline is the canonical policy-artifact store, booted at root; `Pipeline.evaluate/3` delegates to `Policy.Runtime.evaluate/3` on the live path (pipeline.ex:233,258); the DSL is the canonical text form for `:access` artifacts (Phase 3 D4). The subtree the inventory called dead is now FR5's centre. |
| BeliefSet (dead-but-present) | **REAL** — booted standalone with stable config-derived node identity, sync + persistence enabled in production boot; LWW pair-stamp merge; PubSub delta sync with repaired substrate; snapshot write-through (Phase 5). |
| DeterministicCache (dead-but-present) | **DELETED.** Zero references in `lib/`. |
| Vectors PQ / VQ / Quantizer (dead-but-present; Issues #17/#40) | **DELETED.** The whole `intelligence/vectors/` directory is gone. The capability was never real; the code no longer claims it. |
| LiveStreamRelay (dead-but-present) | **DELETED** (Phase 0, Cluster 7). |
| TwitterSpaces (dead-but-present + counterfeit `poll_space_status`) | **DELETED** (Phase 0, Cluster 7). Counterfeit left with it. |
| Integrations.Supervisor / Storage.Supervisor (never started) | **DELETED.** Both files are gone. |
| `TestEvolution` (dead-but-present leftover in `lib/`) | **DELETED.** |
| `Cybernetic.Telegram.Infra.Service` (7-line **stub**) | **DELETED.** |
| `Cybernetic.Security.valid_nonce?/1` — always `true` (**stub**, "the trap is armed", Appendix B #4) | **DELETED.** Phase 0 removed the file (`core/security/security.ex` does not exist). The real check (NonceBloom) is the only path. The armed trap is disarmed. |
| `Cybernetic.Integrations.SharedLLM.Router` (phantom second LLM router, flagged 2026-11-27) | **DELETED.** Whole `integrations/shared_llm/` subtree gone; integrations/ now contains only `oh_my_opencode/` (4 files). |
| Recursive VSM (dead-but-present) | **REAL CODE, on-demand** — spawn fixed (Registry + via-tuples), governor measures the child's own subtree with consecutive-violation enforcement, metrics read governor state (`:rand` grep-clean), `cpu_share` struck, MiniS5 reads the Pipeline's *active* policy version fail-closed, MiniS4 an honestly labelled placeholder. Not a boot child (see §1). Its first-ever test file exists (4 tests). |
| HNSW.Index (real and started, root child #39) | **DEMOTED, retained.** Unbooted by Phase 4 ruling D5; pgvector serves FR9.3. The module remains for test-local uses; deletion reserved for a separate kill ruling. Honest status: dead-but-present *by ruling, labelled as such in application.ex*. |
| S3 audit getters (constants — Appendix B #5, "still fictional") | **REAL.** Constants deleted; `Cybernetic.Audit.Log` + evidence-derived reports (see the re-matrix §5, FR3.5). |
| CentralAggregator's unemitted `:episode` telemetry (Appendix B #7) | **FIXED.** `do_emit` now detects episodes and emits `[:cybernetic, :aggregator, :episode]` (central_aggregator.ex:276) and records `:episode` audit entries (:302); LLMBridge's receiving end (its `default_subscribe/1` telemetry attach, llm_bridge.ex:143-152) now has a live event to receive. The stale "Replace with your real aggregator subscription" comment survives in LLMBridge above a subscription that is, in fact, now real — a doc nit, recorded here. |

**What remains named-but-unreal at final main (the complete list, verified):**
1. **`Cybernetic.Core.MCP.Handler`'s transport surface** — the module exists and is tested, but `Handler.process/1` has zero production callers; MCP invocation over AMQP is unassembled (in-process and Anubis paths are the live ones).
2. **`Cybernetic.Intelligence.HNSW.Index`** — retained unbooted, by ruling (above).
3. **`Cybernetic.VSM.Recursive.Supervisor`** — real but not booted; on-demand by design.
4. **`Cybernetic.VSM.System1.StatusManager`** — *still does not exist*; S1's handler references it behind a nil-guard (a phantom reference, fail-safe).
5. **Archeology toolkit** (§1.14 of the old inventory) — still 10 files of offline tooling inside the app tree, unchanged in status: real as tooling, not part of the running system.

## Section 3 — Layer-by-layer deltas (only what changed since `d765602`)

- **VSM S1:** MessageHandler unchanged in structure (dispatch → handlers → publishes); still the thinnest handler — its `"operation"` path verifies the supervisor, forwards to S2 coordination, and emits telemetry rather than executing work itself; StatusManager ghost reference stands (§2 #4). TelegramAgent gained polling-failure accounting (`polling_failures`, `last_poll_success` in state) — the DOSSIER's "polling errors treated as successful polls" is addressed in state, though this pass did not trace every poll path.
- **VSM S2:** unchanged since the Nov 24 real-grants fix (re-verified: `"coordinated"` is returned only when `denied == []`, message_handler.ex:211).
- **VSM S3:** ControlSupervisor's audit section rebuilt on the Audit.Log (constants gone); `update_policy/2` is now the policy-artifact sink fed by PolicyFeed + the AMQP dispatch; algedonic entries are audit-recorded with duplicate detection. RateLimiter unchanged (still the cleanest DP; now also an audit writer).
- **VSM S4:** Router/Service unchanged as choke point (residual masked success in Service — see re-matrix §5, FR4.4); Memory's fake CRDT claim *struck by its own moduledoc* — `broadcast_memory_update/2` is now a labelled no-op ("No-op by design (Phase 4 §6.3): there is no CRDT integration", memory.ex:386-391) — the capability is still absent (Phase 5 §7 ruled it a non-goal: node-local TTL cache vs convergent substrate are different lifetimes), but the counterfeit claim is gone. AMQPConsumer is now a work-event + causality seam (Phases 1–2). New: `ReviewCycle` is S5, not S4 — see below.
- **VSM S5:** the largest delta of any layer. Policy store delegates to the Phase 3 Pipeline; PolicyIntelligence's scorers are real (constants gone, `:insufficient_data` honesty, `evolution_score: nil`); SOPEngine executes through five runner modules; **ReviewCycle** (new) runs the §3.8 loop hourly — reads the audit record, records findings, judges Policy Gaps via PolicyIntelligence, drafts SOPs — and never promotes or executes; **PolicyFeed** (new) casts active artifacts to S3. SOPShim unchanged in role.
- **Transport:** LamportClock (new, Phase 1) booted inside the AMQP splice; Causality rewritten onto it; RetryHelper wired at both consumers (Phase 0); Tracing deleted, OTel at the seams (Phase 1). Topology unchanged as single declaration site. Duplication fossils from Appendix B #6: `Transport.CircuitBreaker` and `Core.Security.RateLimiter` were not re-verified in this pass (carried as *not re-verified*; the RateLimiter's no-live-callers status was confirmed incidentally by the re-matrix's register cross-check).
- **MCP layer:** unchanged in structure since the Anubis migration (Hermes internal + Anubis served, disjoint, as censused). One new finding *inside* the served surface: `DatabaseTool.calculate_metrics/2` fabricates metrics with `:rand.uniform(100)` (database_tool.ex:380-384) — see the re-matrix §5. Craft/Magg bridges unchanged (115 + 16 tools, machine-absolute config paths — the FR8 × DP12 term stands).
- **Capabilities:** Registry unchanged in kind (real embeddings, still an exhaustive cosine scan in `match_semantic`); ToolProjection unchanged; Planner.Collaboration unchanged (the FR8.4 scope mismatch stands); Handoff unchanged (partial; no phase touched it — not re-verified beyond its file's presence).
- **Content:** the Phase 4 rebuild — SyncLedger + SyncState schema (new), token plumbing in all connectors, real deletion purges (sync_support.ex), canonical 7-connector registry, Ingest on Oban with an `ingest_results` store and an honest moduledoc, SemanticContainer as write-through pgvector cache with boot rehydration. Workers: `PolicyEvaluator` **deleted** (Phase 3 D3), `IngestWorker` **added** (Phase 4).
- **Edge:** LayoutView's root now carries a full `<head>` with LiveView scripts (the DOSSIER's #2 nit is fixed). SSESupervisor still supervises **zero children** (its only child spec is commented out; it exists to own the `:sse_connections` ETS table) — unchanged. Telegram webhook secret still compared by pattern match (`[^expected_secret]`), not a constant-time compare — unchanged, minor. WASM: **disarmed** — `ValidatorHost`, `Validator.WasmexImpl`, and the always-pass `Validator.NoopImpl` are **deleted**; the facade is fail-closed (`{:error, :no_wasm_runtime}` when no wasmtime was present at compile time) and its moduledoc states "WASM validation is not a shipped capability of this system" with the three flip conditions for any future ruling (Phase 3, IP-36). The `native/validator-runtime` Rust source was deleted with the build. Two competing behaviour contracts remain (15 + 19 lines) — a fossil, harmless.
- **Data layer:** schemas under `lib/**/schemas/` now number 8 files (was 7): `SyncState` and `IngestResult` added, `Schemas.VSM.Policy` **deleted** (Phase 3 D3 retired the Ecto policies schema), plus `BeliefSnapshot` housed in `intelligence/crdt/`. Migrations 15 (was 11).
- **Ops surface:** mix tasks now 11 (was 6; new incl. `cyb.audit_verify`); scripts unchanged at 69 files; CI unchanged (not re-audited in this pass).

## Section 4 — Debris and leftovers found by this pass

1. **`lib/cybernetic/intelligence/hnsw/index.ex.failed`** — a 15 KB stale duplicate of the HNSW Index module (dated 2026-11-27) sitting in `lib/` with a `.failed` suffix. Not compiled (not `.ex`), not referenced — tree litter from a November working session, still present at final main. Harmless to the runtime; exactly the kind of artifact a closing audit should name.
2. **LLMBridge's stale subscription comment** (llm_bridge.ex:144: "Replace with your real aggregator subscription; minimal safe default:") above a subscription that Phase 4 made real. Doc-only.
3. **Two WASM behaviour contracts** for a disarmed capability (above). Doc/structure-only.

## Section 5 — Test suite shape (final)

140 `.exs` files under `test/` (was 121): 125 `*_test.exs` + support/loose files. The suite's centre of gravity moved with the phases: dedicated files now exist for the Goldrush Engine (shadow, recalibration, fixture replay), the audit log + causality, the policy pipeline + review cycle, connector sync + SyncLedger, ingest-Oban, pgvector write-through, episode emission, zombie detection (process + node levels), BeliefSet ordering + sync, and the recursive VSM (its first tests). **The suite has still never been green** — see the closing audit §D for the final numbers and the honest baseline statement. The 2026-11-27 inventory's structural complaint (no dedicated files for content connectors or circuit breakers) is half-cured: connector sync now has dedicated coverage; circuit breakers were not re-censused in this pass.

*Prepared 2026-11-29. Companion: `AXIOMATIC-DESIGN-REMATRIX-FINAL-2026-11-29.md`, `CLOSING-AUDIT-2026-11-29.md`. No repo files were modified by this pass.*
