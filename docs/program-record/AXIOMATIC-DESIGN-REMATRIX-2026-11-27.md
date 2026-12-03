# cybernetic-amcp — Axiomatic Design Re-Matrix (2026-11-27)

Repo: [jmanhype/cybernetic-amcp](https://github.com/jmanhype/cybernetic-amcp) · Re-derived against main `d765602468e77bd166a487ea47df6a3c88406913` (2026-11-27), read from the `amcp-merge` worktree.
Baseline: `AXIOMATIC-DESIGN-ANALYSIS.md` (2026-11-26, against main `ec6b8ee`) — same FRs (FR0 + FR1–FR12), same DPs, same table format, so the two matrices are cell-comparable.
Method: **static code reading only.** No build, no test run, no boot. Every changed cell below carries file-level evidence from the current tree. Where static reading cannot date a change, that is said.

**Counting note (read first).** The baseline matrix *as printed* contains **23** off-diagonal ✕ marks — 16 above the diagonal, 7 below — verified by parsing the table cell-by-cell. The figure "22 (15 above, 7 below)" in circulation undercounts by one above-diagonal term. This re-matrix diffs against the 23 cells actually printed, enumerated individually in §3 so the count is auditable.

**Conventions (identical to the baseline's stated definition).** ✕ = a DP from another row *materially participates* in delivering that FR in the running system, whether the participation is benign or defective. Two DP assignments, made explicit because cells turn on them: the shared `Cybernetic.Intelligence.Embeddings` module is assigned to **DP4** (it is a wrapper over System4's providers' `embed/2`); `Cybernetic.Storage` is assigned to **DP7** (FR7's statement includes persistence). Monitoring probes that a supervisor runs over its own systems (e.g. S3 health checks) were not drawn as terms in the baseline (cf. no FR3×DP1 cell) and are not drawn here.

---

## 1. The new level-1 matrix

|  | DP1 | DP2 | DP3 | DP4 | DP5 | DP6 | DP7 | DP8 | DP9 | DP10 | DP11 | DP12 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **FR1** | ● | | ✕ | | | ✕ | | | | ✕ | | |
| **FR2** | | ● | | | | ✕ | | | | | | |
| **FR3** | | | ● | | ✕ | ✕ | | | | | | |
| **FR4** | | | ✕ | ● | | ✕ | | | | | | |
| **FR5** | | | | ✕ | ● | ✕ | | | | | | |
| **FR6** | | | | | | ● | | | | | | ✕ |
| **FR7** | | | | | | | ● | | | | | |
| **FR8** | | | | ✕ | | | | ● | | | | ✕ |
| **FR9** | | | | ✕ | | | ✕ | | ● | | | |
| **FR10** | | | ✕ | ✕ | | | | | | ● | | |
| **FR11** | | | | | | | | | | | ● | |
| **FR12** | | | | | | | | | | | | ● |

**17 off-diagonal terms: 10 above the diagonal, 7 below.** (Baseline: 23 — 16 above, 7 below.)

FR7's row is clean for the first time. FR11 and FR12 remain clean.

## 2. The verdict, in the three forms asked

**As drawn (FR1..FR12 × DP1..DP12 order): NOT lower-triangular.** 10 terms sit above the diagonal, which a lower-triangular matrix forbids. It is not upper-triangular either (7 terms below). The answer to the exact question — "is it lower-triangular?" — is **no**.

**Under any permutation: still not triangular.** A design matrix can be permuted into triangular form iff its FR→DP dependency digraph is acyclic. The new graph has **exactly one elementary cycle**:

> **FR3 → DP5 → FR5 → DP4 → FR4 → DP3** — S3's control enforces S5 policy (FR3×DP5); S5's intelligence obtains all inference through S4's Router (FR5×DP4); S4's inference consumes S3's budget limiter (FR4×DP3).

Every other term is acyclic: remove or reclassify any *one* of those three edges and the remaining 14-term graph permutes to triangular. So the formal classification is **(c) still coupled — by a single cycle**, where the baseline was coupled by at least three independent 2-cycles (FR3↔FR4, FR4↔FR8, FR7↔FR9) plus longer cycles routed through them (e.g. FR4→FR7→FR9→FR4).

**Character of the remaining cycle.** All three of its edges are *designed* VSM control-loop dependencies — S3↔S4↔S5 mutual regulation is Beer's architecture, not an accident of implementation — and each edge is now one-directional, honestly reported, and runs through a single named DP (the Router choke point, the S3 RateLimiter, the policy-update dispatch). The baseline's cycles, by contrast, were made of a bypass, a counterfeit, and a discarded-token seam. Axiom 1 is still formally violated; the violation is now the architecture's own shape rather than its defects. Whether to break the cycle (e.g. move budget *enforcement* into DP4 with DP3 auditing after the fact — an S3\* pattern) is a design decision this matrix now poses cleanly, because it is the *only* obstacle to a triangular matrix.

## 3. Cell diff — the baseline's 23 off-diagonal terms

| # | Cell | Status | Evidence (current tree) |
|---|---|---|---|
| 1 | FR1 × DP3 | UNCHANGED | S3's intervention engine still reaches into S1's lifecycle: `restart_component` maps system numbers to real child IDs (`vsm_child_id/1`, control_supervisor.ex) and health monitoring of S1/S2 runs in DP3. |
| 2 | FR1 × DP6 | UNCHANGED | S1 MessageHandler publishes via the transport: `Transport.Behaviour.publish` (system1/message_handler.ex:260,354) and the Core AMQP Publisher (:223). |
| 3 | FR1 × DP10 | **REDUCED** | The placement half is fixed: `TelegramAgent` is now a child of `System1.Operational` (system1/operational.ex:18) — register #7 closed. The intake half remains: the edge webhook still dispatches Telegram commands through Oban (`Workers.TelegramDispatcher`, telegram_controller.ex:173-175, 216-218), so DP10 still materially participates in FR1's Telegram work. |
| 4 | FR2 × DP6 | UNCHANGED | S2 MessageHandler publishes via `Transport.Behaviour.publish` (system2/message_handler.ex:106,169,185). |
| 5 | FR3 × DP4 | **GONE** | Its entire content was the budget bypass. `LLMBridge` now routes via `Router.route/2` (llm_bridge.ex:39); `PolicyIntelligence` likewise (policy_intelligence.ex:255, with the bypass called out in its own comment at :249-253). No DP4 module reaches a provider outside the Router. Residual S3→S4 interaction is DP3's own monitoring/dispatch design, which the baseline likewise did not draw (cf. FR3×DP1 never drawn). **This deletion breaks the FR3↔FR4 2-cycle.** |
| 6 | FR3 × DP5 | UNCHANGED | ControlSupervisor's moduledoc still lists "Policy enforcement from S5"; `process_vsm_message/2` dispatches policy-update messages into the control path (control_supervisor.ex:153-159). |
| 7 | FR3 × DP6 | UNCHANGED | S3 consumes `cyb.s3.control` via the shared `VSM.AMQPConsumer` (application.ex:94-95); `process_vsm_message/2` is the dispatch it feeds. |
| 8 | FR4 × DP3 | UNCHANGED (character transformed) | `Router.check_budget/2` (router.ex:254) and `Service.check_rate_limit/1` (service.ex:236) both consult the *same* `System3.RateLimiter`. The term remains — DP3 materially participates in FR4 — but it is now a single one-directional choke point instead of one leg of a bypass. |
| 9 | FR4 × DP5 | **MOVED** → FR5 × DP4 | `PolicyIntelligence` (physically in system5/) no longer participates in delivering FR4 — it *consumes* DP4: all its inference goes through `Router.route/1` (policy_intelligence.ex:255). The dependency's live direction is now S5→S4, drawn as the new FR5 × DP4 cell (§4). |
| 10 | FR4 × DP6 | UNCHANGED | `System4.AMQPConsumer` is supervised (application.ex:74) and S4's MessageHandler remains the transport-facing surface for intelligence requests. |
| 11 | FR4 × DP7 | **GONE** | No live call from any System4 module into CRDT/Repo/Graph exists in the tree. S4 `Memory` is ETS-local, and its CRDT broadcast is a commented-out TODO that returns `:ok` (memory.ex:389-397: "TODO: Implement CRDT integration when ContextGraph.add_event/3 is available"). The baseline's drawn dependency has no remaining code referent. |
| 12 | FR4 × DP8 | **GONE** | Its content was the shared counterfeit embedding generator entangling FR4.6 with FR8.2. The generator is deleted; the single `Embeddings` DP (assigned to DP4, §0) is consumed *by* DP8 — drawn once, as FR8 × DP4 — and no System4 module references Capabilities or the Hermes Registry (grep: zero hits in vsm/system4/). |
| 13 | FR5 × DP6 | UNCHANGED | S5 consumes `cyb.s5.policy` via the shared consumer (application.ex:96-97) into a real `System5.MessageHandler.handle_message/3`. |
| 14 | FR6 × DP12 | **REDUCED** | The harmful content is gone: `:transport` is a bare module in every config file (config.exs:59, with the coupling-#8 note at :51-58); runtime.exs pins AMQP only outside `:test`; `Behaviour.current_transport/0` *raises* on a wrong-shaped value (behaviour.ex:36-46); prod raises at config load without `AMQP_URL`. What remains — per-environment config selecting DP6's binding — is a designed, validated dependency, drawn ✕ per the stated convention. |
| 15 | FR7 × DP9 | **GONE** | Zero code references between DP7's modules (core/crdt, intelligence/crdt, storage) and Content/SemanticContainer in either direction. **This deletion breaks the FR7↔FR9 2-cycle** and leaves FR7's row clean. |
| 16 | FR8 × DP3 | **GONE** | Its content was the *second*, divergent budget DP in the capability path: `Service` checked `Core.Security.RateLimiter`. Service now consults `System3.RateLimiter` (service.ex:227-245, comment and code agree), and `Core.Security.RateLimiter` has **no live callers anywhere** — it survives only as dead code. The remaining limiter participation in inference is the single FR4 × DP3 term. (The served catalog's limiter use is counted under FR10 × DP3, where the baseline counted gateway limiting.) |
| 17 | FR8 × DP4 | UNCHANGED | Capability discovery/execution consumes DP4's inference family: `Capabilities.Registry.discover/1` embeds the query via the shared Embeddings DP (capabilities/registry.ex:293); `LLM_CDN.call_llm_embed/1` delegates to it (llm_cdn.ex:433-446). |
| 18 | FR8 × DP6 | **GONE** *(as a live term — see the corollary in §5)* | The baseline's basis was "AMQP Consumer → `Handler` → `Registry`". In the current tree `Cybernetic.Core.MCP.Handler.process/1` has **no production caller** (grep over lib/: only its own definition; exercised only by test/core/mcp_result_path_test.exs), and `Core.MCP.Server.handle_tool/3` is a delegation shim awaiting a future Hermes server integration. No AMQP consumer dispatches tool requests to either. Live invocation is in-process (`Registry.invoke_tool/3` callers) and via the Anubis HTTP catalog (DP10-mounted). |
| 19 | FR9 × DP4 | UNCHANGED (character transformed) | SemanticContainer embeds through the single shared DP: "Embeddings come from the single shared DP… There is deliberately no [fallback]" (semantic_container.ex:489-499). The participation is DP4's providers, as before — but the DP is real now. |
| 20 | FR9 × DP7 | UNCHANGED | SemanticContainer persists content bodies through DP7's persistence family: `storage_adapter` defaults to `Cybernetic.Storage` (semantic_container.ex:159), and since the arg-order fix the calls actually persist. (Container *metadata* remains ETS-local — a diagonal caveat on FR9.3, §5, not a term change.) |
| 21 | FR9 × DP8 | **GONE** | Its content was register #5: both semantic FRs sharing a *missing* HNSW DP. The DP now exists, is supervised (application.ex:207-215), and is consumed by DP9 (content/supervisor.ex:37 defaults `hnsw_index` to it). DP8's registry does **not** consume it — `match_semantic` is still a linear cosine scan (capabilities/registry.ex:325-335) — so no DP8 participation in FR9 remains; zero code refs between content/ and capabilities/ in either direction. |
| 22 | FR10 × DP3 | UNCHANGED | The gateway RateLimiter plug, the Telegram controller (telegram_controller.ex:25,85-94), and the served-MCP pipeline all consult `System3.RateLimiter`. |
| 23 | FR10 × DP4 | UNCHANGED | The edge's generate controller routes episodes through DP4: `Router.route(episode)` (generate_controller.ex:131); the health controller probes `System4.Service` (:17). |

**Tally: 7 GONE · 1 MOVED · 2 REDUCED · 13 UNCHANGED.**

## 4. New off-diagonal terms (not in the baseline)

| Cell | Status | Evidence |
|---|---|---|
| FR5 × DP4 (below diagonal) | NEW — the landing cell of the MOVED FR4 × DP5 term | `PolicyIntelligence` obtains all inference via `System4.Router` (policy_intelligence.ex:249-255); independently, `LLMBridge` (DP4) feeds `SOPEngine` its suggestions (`send(Cybernetic.VSM.System5.SOPEngine, {:s4_suggestions, payload})`, llm_bridge.ex:130). FR5's delivery now materially depends on DP4 in two places. This cell is one leg of the remaining cycle (§2). |
| FR8 × DP12 (above diagonal) | NEW | 131 of FR8's tools exist only if DP12-supplied config points at external processes by **machine-absolute path**: `config :cybernetic, :craft_mcp, command: "/home/hatch/.local/bin/craft-anything-cli"` and `config :cybernetic, :magg, command: "/home/hatch/workspace/magg-sidecar/venv/bin/magg", cd: "/home/hatch/workspace/magg-sidecar"` (config.exs:77-94). Same species as FR6 × DP12's residual — a designed configuration dependency — but new since the baseline commit (Craft registration and the Magg bridge both landed after `ec6b8ee`), and less benign: the paths are committed config, not environment variables, so the dependency is invisible to anyone deploying elsewhere. |

**Examined and deliberately not drawn:** the ToolProjection (coupling #9) is *intra*-DP8 — Hermes Registry → Capabilities Registry, one-way, atomic since the `Registry.replace/2` fix — so it creates no level-1 term; it is the mechanism that finally makes FR8.1's diagonal honest (one live registry, one mirror). The Anubis migration is likewise intra-surface: the served `/mcp` catalog (MCPProvider, `use Anubis.Server`) remains disjoint from the Hermes Registry exactly as the baseline census found, a split *inside* FR8's row, not a cross-row term. The served catalog's `DatabaseTool` calls `Repo` directly (database_tool.ex:345-350) — a sub-level DP7 dependency of the served surface, not drawn at level 1 in either pass, noted here for the record.

## 5. Diagonal re-census

The baseline flagged 18 diagonal cells as phantom / constant / counterfeit / stub / scope-mismatched (§3 tables + §5). Their state now:

| Cell | Baseline defect | Now | Evidence |
|---|---|---|---|
| FR5.3 algedonic path | Fragmented across 3 partial DPs, no complete path | **REAL** | Single entry `ControlSupervisor.report_algedonic/3` (control_supervisor.ex:109), fed in-process by S4's MessageHandler (message_handler.ex:238) and the Goldrush plugin (telemetry_algedonic.ex:385) on a shared intensity scale. |
| FR4.6 embeddings | Counterfeit (SHA-256-as-vector) | **REAL** | One shared `Cybernetic.Intelligence.Embeddings`; real providers; "no pseudo fallback" — errors propagate (embeddings.ex moduledoc + code). All three counterfeit generators deleted. |
| FR8.6 MCP protocol surface | Stubs (`MCP.Core` mock, `HermesClient` not-implemented, `MAGGAdapter` stub) | **REAL** | All three stub modules *deleted* with their 41 stub-certifying tests. `MAGGAdapter` rebuilt real: 16 tools via the Magg stdio sidecar, registered as `magg_*`. CraftBridge registers 115 real tools. Served catalog runs on anubis_mcp 2.2.0. Caveat: two surfaces (Hermes internal, Anubis served) remain disjoint — an intra-FR8 split, §4. |
| FR8.2 semantic discovery | Counterfeit + O(n) scan | **REAL, complexity caveat** | Query and capability embeddings are real vectors from the shared DP (registry.ex:293,301). Retrieval is *still* an exhaustive cosine scan in the Registry's handle_call (registry.ex:325-335) — the content defect is cured; the complexity-class defect is not. |
| FR9.3 semantic store/search | Broken diagonal (`{:error, :hnsw_not_configured}`, counterfeit embeddings, unpersistable) | **REAL, persistence caveat** | HNSW Index supervised and wired (application.ex:213; content/supervisor.ex:37); search runs through it (semantic_container.ex:287,564-573); embeddings real; storage calls persist (canonical arg order). Caveat: container *metadata* still lives in ETS tables created at init (semantic_container.ex:150-153) — a restart orphans metadata even though bodies persist. The `:hnsw_not_configured` error survives only on the unconfigured-server path (:560-562), which the assembled tree never takes. |
| FR5.2 SOP execution | Stub | **REAL, narrow** | `SOPEngine.execute/2` loads versioned SOPs from ETS, runs steps, logs executions, emits telemetry, and errors honestly on unknown steps (sop_engine.ex:92-118). Narrow: exactly one action type (`"tag"`) is implemented; the code says so itself — "naive, replace with proper action runners (AMQP, HTTP, function, etc.)" (:129). No longer a counterfeit; the DP delivers a small honest subset of the FR. |
| `Server` hard-coded VSM answers (§5) | Constant | **GONE (by removal)** | The registration code that carried the hard-coded answers was removed under coupling #9; `Core.MCP.Server` is now a quarantined shim that registers nothing and delegates to `Registry.invoke_tool/3` (server.ex moduledoc). |
| FR4.4 safe degradation | Counterfeit (`Providers.Null` success-noop in the default path) | **REDUCED, still defective** | `Providers.Null` still returns `{:ok, …}` no-ops (null.ex) — but it is in **no default chain**: Router's per-kind chains are real providers only (router.ex:71-75); `:null` is reachable only via an explicit chain override (:226-227). A residual masked success survives at the Service API boundary: when the Service process is not running, `route_episode/1` and `analyze_episode/1` return `{:ok, %{provider: :null, content: "Service not available"}}` (service.ex:57,68) — unavailability dressed as success, in a narrower place. |
| FR6.3 retry | Phantom (`RetryHelper` referenced by nothing) + broken live retry | **REDUCED, still defective** | `RetryHelper` is *still* referenced by nothing but itself. The live consumer path is now broker-native: ack after dispatch, reject without requeue into the declared DLX (vsm/amqp_consumer.ex:181-186; topology declares `vsm.dlx`). Dead-lettering is real; *backoff retry* — the FR as stated — still has no DP. |
| FR3.5 tamper-evident audit | Constant | **STILL CONSTANT** | Verbatim in the current tree: `audit_policy_compliance(_state) → %{compliant: true, violations: []}`, `get_s1_operation_count → 1000`, `get_s1_success_rate → 0.98` (control_supervisor.ex:1292-1295), feeding `get_audit_report/2` (:176). Issue #5's FR remains asserted, not designed. |
| FR8.4 planning | Scope mismatch | **STILL** | `Planner.Collaboration` is unchanged in kind: request/submit-contribution/finalize over PubSub topics (collaboration.ex:85-135) — a contribution coordinator. No goal decomposition, capability lookup, or step execution was added. |
| FR9.5 incremental sync | Counterfeit in part | **STILL** | Contentful's `get_changes` binds the sync continuation to `_next_token` and discards it (contentful.ex:178) — the token never advances in state. Drive's `fetch_changes` matches `%{"newStartPageToken" => _new_token}` with the comment "could store new_token for next sync" and discards it (google_drive.ex:405-407); trashed items are *counted* as deleted (sync reduce, :173) but never removed. Full refetch wearing an incremental interface, as before. |
| FR6.4 causality | Counterfeit (wall-clock "Lamport") | **STILL** | `put_headers` still emits `{"x-lamport", :erlang.system_time()}` (causality.ex:5-8); no increment/merge/compare exists; the module still has no caller in lib/. |
| PolicyIntelligence constants (§5) | Constant | **STILL** | Its inference path is fixed (FR5 × DP4, §4), but its scorers still ignore their inputs: `calculate_system_performance(_metrics) → 0.8`, `calculate_alignment_score(_conflicts, _gaps) → 0.85` (policy_intelligence.ex:406,410), with literal `evolution_score: 0.5` / `confidence: 0.7` in outputs (:307,336). A constant sub-DP inside DP5's diagonal. |
| FR9.2 connector registry sub-DP | Under-reports the DPs that exist | **STILL** | `Content.Supervisor.list_connectors/0` returns exactly 2 modules — WordPress and GoogleDrive (content/supervisor.ex:93-98) — of the 8 connector modules in content/connectors/. |
| FR9.4 ingest documentation | Moduledoc overstates the DP | **STILL** | `Pipeline.Ingest`'s moduledoc still claims "Async processing via Oban jobs" (ingest.ex:15); no Oban reference exists in the pipeline code. |
| Twitter Spaces `poll_space_status` (§5) | Counterfeit (`{:ok, :live}` always) | **STILL** | Unchanged, and now self-labelled: "poll_space_status is a stub that always returns {:ok, :live}" (twitter_spaces.ex:268,314). Peripheral (integrations), but still a counterfeit in the tree. |
| `Tracing` (§5) | Phantom | **STILL** | `core/transport/amqp/tracing.ex` is referenced by nothing outside itself. |

**Headline count: of the 18 baseline-flagged diagonal cells — 7 REAL now (2 with stated caveats), 2 REDUCED but still defective, 9 STILL defective.** (The 7: FR5.3, FR4.6, FR8.6, FR8.2, FR9.3, FR5.2, and the Server constants removed outright.)

Also tracked at baseline as PARTIAL and re-checked: **FR4.5** cross-surface memory — still partial (ETS-local storage; the CRDT sync is a TODO comment, memory.ex:389-397). **FR8.5** execution handoff — unchanged partial (a real state machine — initiate/accept/start/complete/rollback, handoff.ex:70-100 — that no remediation touched). **WASM validator** (FR10's policy-validation sub-DP) — still a stub: the host awaits a Wasmex dependency that was never added (validator_host.ex:68,82), and a noop implementation returning `{:ok, %{valid: true}}` exists in the tree (validator_noop_impl.ex:7). Issue #86's P1 "implement it or drop the claim" is still open either way.

### New defective diagonal cells (introduced or exposed since the baseline)

1. **A phantom second LLM router (exposed, not introduced).** `Cybernetic.Integrations.SharedLLM.Router` is a complete LLM routing DP — chat/embed entry points, its own limiter keying (`{:shared_llm, tenant_id}`, shared_llm/router.ex:348) — with **zero callers** anywhere in lib/. It was not in the baseline census. It harms nothing while unassembled, but it is exactly the phantom shape §5 of the baseline warned about, sitting one wiring commit away from becoming a second budget path.
2. **FR8's portability defect (introduced by the bridges).** See FR8 × DP12 (§4): 131 tools depend on committed, machine-absolute sidecar paths. FR8's diagonal *p* is high on this machine and near zero on any other checkout; FR12 inherits the defect. Graceful degradation (the CraftBridge hardening) means the failure is logged and survivable — but the tools are silently *absent*, which is the phantom failure shape wearing a config costume.
3. **FR8.3's transport surface is unassembled (exposed).** Corollary of cell #18 in §3: tool invocation *over the transport* — the path the baseline recorded as live — has no production caller in the current tree; only tests exercise `Handler.process/1`. Static reading cannot date when this path ceased to be assembled (or whether the #6 consumer rewrite dropped it); what is certain is that at `d765602` it is not wired. FR8.3 remains real for in-process callers; its AMQP surface is a phantom.

## 6. Coupling register cross-check

The baseline's §4 register, in matrix terms, after this pass: **#1 budget bypass — closed** (cell #5 GONE; #8 single-DP). **#2 duplicate budget DPs — closed** (cell #16 GONE; the duplicate module is dead code). **#3 algedonic fragmentation — closed** (FR5.3 REAL). **#4 shared counterfeit embedding — closed** (FR4.6 REAL; one DP). **#5 missing HNSW DP — closed** (FR9.3 REAL; cell #21 GONE). **#6 addressing ambiguity — closed** (one scheme, `sN.<channel>` over `cyb.commands`; Topology the single declaration site; all five `cyb.sN.*` queues consumed — application.ex:90-97 + :74). **#7 placement — closed** (cell #3 REDUCED; supervision home fixed). **#8 config shape — closed** (cell #14 REDUCED to a designed dependency). **#9 parallel registries — closed** (one live registry + one-way projection; intra-DP8). **#10 edge breaker — closed** (the plug now records via `register_before_send` — record_success/record_failure at plugs/circuit_breaker.ex:114,119 — and its state match fits the real shape, :55-58; FR11's `CircuitBreakerAlerts` is fed by real recordings for the first time, a diagonal improvement for FR11 with no matrix term, as designed).

## 7. Method note and limits

Static reading only: module bodies, supervision assembly (application.ex), config files, and cross-reference greps over `lib/` at `d765602`. No code was compiled or run; "no caller" claims are grep claims over `lib/` (and `test/` where stated), which cannot see dynamic dispatch (`apply/3` on computed module names) — the one place that caveat bites is cell #18, where the S4 consumer's dispatch table was also read directly and contains no MCP Handler route. Diagonal verdicts inherit the baseline's FR/DP decomposition unchanged, so this document measures *the remediation's effect on the baseline's own terms* — it does not re-derive FRs from the customer domain, and a fresh FR elicitation might draw FR8's two MCP surfaces as separate FRs, which would change cells in rows 8 and 10 without changing any code.

*Prepared 2026-11-27. Baseline: `AXIOMATIC-DESIGN-ANALYSIS.md` (2026-11-26). No repo files were modified; nothing was committed or posted.*
