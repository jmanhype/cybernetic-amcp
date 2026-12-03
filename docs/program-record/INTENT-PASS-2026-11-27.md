# cybernetic-amcp — Intent Pass: what every stub, dead, and defective piece was trying to be

**Repo:** jmanhype/cybernetic-amcp @ `d765602468e77bd166a487ea47df6a3c88406913` (current main, read from the `amcp-merge` worktree)
**Date:** 2026-11-27 · **Ordered by Jay:** "what every stub and dead layer was trying to be, then I rule piece by piece."
**Method:** archaeology of intent only. Nothing was built, run, modified, committed, or posted. Intent is reconstructed from, in descending strength: founding issue bodies (`ISSUE-CATALOG-62.md`), `docs/roadmap.csv` / `docs/ROADMAP.md`, `specs/platform/spec.md` + `plan.md`, module moduledocs, and code shape. Where the only evidence is a name or code shape, the entry says so explicitly.
**Companion docs:** `COMPONENT-INVENTORY-2026-11-27.md` (what exists), `AXIOMATIC-DESIGN-REMATRIX-2026-11-27.md` (the 9 still-defective diagonal cells), `DOSSIER.md` (the original Craft audit).

Each entry ends with Jay's ruling line. **47 entries.**

---

## A. Reflex layer — Goldrush and the event/algedonic path

### IP-01 — `Cybernetic.Goldrush.Engine` (empty module)
- **Intent** — *Intent inferred from name and placement only; no issue, roadmap row, or moduledoc names this module.* By its namespace (`Cybernetic.Goldrush.*`, beside the hand-rolled Bridge/Pipeline under `Cybernetic.Core.Goldrush.*`) it was meant to be the actual rule-engine core of the Goldrush subsystem — the place pattern definitions and evaluation would live, as opposed to the telemetry plumbing around it. The platform plan (`specs/platform/plan.md`) describes `core/goldrush/` as "CEP engine, plugins," which is the closest documentary trace of the ambition.
- **How far it got** — Empty shell: 3 lines, `@moduledoc false`, no functions.
- **What its absence costs** — Nothing directly; the partial pattern logic that exists lives in the Bridge instead. What is missing is a home for rules as data rather than hard-coded pattern maps.
- **Coupling note** — A real engine here is the natural owner of shadow mode (IP-03) and the pattern actions (IP-04); building it consolidates the reflex layer inside one DP rather than adding a matrix term.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-02 — `Cybernetic.Goldrush.Telemetry.Collector` (empty module)
- **Intent** — *Intent inferred from name and placement only.* A dedicated collection front-end for the Goldrush telemetry path: the piece that would gather raw telemetry events and hand them to the engine/plugins in a normalized form. Today that job is smeared across the Bridge's attach, TelemetryAlgedonic's (broken) attach, and the Pipeline's attach — three collectors, none of them this one.
- **How far it got** — Empty shell: 3 lines, `@moduledoc false`.
- **What its absence costs** — Nothing directly; its would-be function is duplicated, badly, by the three live attach sites.
- **Coupling note** — If built as the *single* collector, it would remove the duplicate-attach failure mode that currently starves TelemetryAlgedonic (wildcard event names) — an intra-reflex-layer cleanup, no new matrix term.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-03 — Shadow mode itself (Goldrush rules)
- **Intent** — The founding issue is explicit: Issues #8/#31, "GoldRush Rules (Shadow Mode)," want early detection of "gold rush" scenarios — sudden spikes indicating opportunity or threat — with a rule DSL, pattern matching in shadow mode, shadow-vs-prod telemetry comparison, false-positive tracking, alert suppression, gradual rollout, and rollback. `docs/roadmap.csv` names the three intended rules — `burst_traffic`, `refusal_spike`, `cost_anomaly` — with the DoD "FP/FN stats recorded; no mutations." The design intent is a reflex you *earn the right to activate*: rules prove their precision against live traffic before they may act.
- **How far it got** — Not implemented at all. The word "shadow" appears nowhere in `lib/`; none of the three named rules exists; no FP/FN accounting, no toggle. What exists instead (Bridge patterns, TelemetryAlgedonic) is always-active — the opposite posture.
- **What its absence costs** — The system has no safe way to trial detection rules: any reflex it gains goes live unmeasured, or stays off. The opportunity/threat early-warning requirement of #8/#31 is wholly unmet.
- **Coupling note** — Shadow mode is the missing *evaluation* half of the reflex layer: it consumes CEP/Goldrush matches and produces FP/FN telemetry; paired with IP-10 (WorkflowHooks) it is what makes the Shadow→Active promotion in Issue #15/#38 meaningful.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-04 — Goldrush Bridge's pattern actions
- **Intent** — The Bridge's moduledoc states it is the "bridge between Elixir telemetry and Goldrush reactive streams," integrating "GreEx/GoldrushEx." Its three hard-coded patterns — `security_anomaly`, `high_latency`, `success_flow` — each carry an `:action` whose job is to convert a matched pattern into an algedonic signal delivered to TelemetryAlgedonic: pattern detection was supposed to *cause* a reflex, not just count one.
- **How far it got** — Wired but unfed at the last inch: `process_event/2` filters patterns and returns only the *count* of matches; the action functions (sole callers of `emit_algedonic_signal/3`) are never invoked. Worse, the cast they would send (`{:algedonic_signal, _}`) has no matching `handle_cast` in TelemetryAlgedonic and would crash it.
- **What its absence costs** — Security anomalies and latency spikes that the Bridge *does* see produce no signal. S3's algedonic channel is fed by S4's handler and S3's own dispatch, not by the component built to feed it.
- **Coupling note** — Building this completes the intended Goldrush → S3 algedonic feed that coupling #3 wired on the receiving side (FR5.3's diagonal); it adds no new term, it makes an existing one honest.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-05 — Goldrush Pipeline's input (`[:cybernetic, :work, :finished]`)
- **Intent** — The Pipeline's moduledoc is a complete design in one line: "Telemetry → Goldrush plugins → algedonic out." Finished-work events were meant to flow through a plugin chain — the one real plugin, LatencyToAlgedonic, turns duration ≥250 ms into pain and ≤40 ms into pleasure — so that *the latency of completed work itself* becomes a continuous health signal, not something an operator reads off a dashboard later.
- **How far it got** — Chain is real, input is producer-less: no module in `lib/` emits `[:cybernetic, :work, :finished]`. Its only drivers are the `cyb.probe` mix task and tests.
- **What its absence costs** — The work-latency reflex is dead. Nothing in the running system converts "jobs are getting slow" into pain.
- **Coupling note** — Building this means S1/S4 work paths emit a completion event — a small, designed telemetry dependency from the reflex layer back to the systems it monitors; it feeds IP-04/IP-03 rather than standing alone.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-06 — The `goldrush` / `goldrush_elixir` Erlang dependencies
- **Intent** — The Bridge moduledoc's reference to "GreEx/GoldrushEx" and the README's note that "goldrush dependencies use git refs" show the original intent: build the reflex layer on DeadZen's actual Goldrush — a proven Erlang event-processing library — instead of hand-rolling pattern matching. The hand-rolled Elixir subsystem wearing the name is what happened when that integration never landed.
- **How far it got** — Declared and SHA-pinned in `mix.exs`/`mix.lock`; never called. No `:gl`, `:grex`, or GoldrushEx usage exists anywhere in `lib/`.
- **What its absence costs** — Nothing functionally today (nothing depends on it); it costs build weight, a stale pinned git dependency, and a permanently misleading name on the subsystem.
- **Coupling note** — Adopting it for real would be an intra-reflex-layer implementation swap; retiring it is a precondition for honestly naming whatever replaces it.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-07 — The `:goldrush` config block (`config/runtime.exs`)
- **Intent** — `event_buffer_size: 1000, flush_interval: 100, enable_telemetry: true` — the reflex layer was meant to be *tunable*: a buffered, periodically flushed event processor whose telemetry could be switched. This is the configuration surface of the buffered CEP design the Engine (IP-01) and Collector (IP-02) were presumably meant to implement.
- **How far it got** — Dead config: written in runtime.exs, read by no module.
- **What its absence costs** — Nothing today; it is evidence of the buffered design that was never built, and a trap for any operator who edits it expecting an effect.
- **Coupling note** — Its intent only makes sense attached to IP-01/IP-02; rule on it with them.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-08 — CentralAggregator's `:episode` event (never emitted)
- **Intent** — CentralAggregator is the "fact bus": it rolls telemetry into a 60-second window and emits `[:cybernetic, :aggregator, :facts]` every 5 s. Its moduledoc also promises an `:episode` emission — aggregated facts were meant to be packaged into *episodes*, the unit S4's LLMBridge exists to carry into LLM analysis ("bridges CentralAggregator episodes to LLM analysis"). Raw facts are telemetry; an episode is a situation, and S4 was designed to reason about situations.
- **How far it got** — The emit path sends only `:facts`. No `:episode` is ever produced; LLMBridge is fed by other paths.
- **What its absence costs** — S4's reasoning is triggered ad hoc rather than by the aggregator's situational packaging; the fact→episode→analysis pipeline drawn in the design does not exist as drawn.
- **Coupling note** — Building it would create a real DP11→DP4 feed (aggregator → LLMBridge) — potentially a new FR4×DP11 matrix term, and the honest version of a dependency the architecture already assumes.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-09 — CentralAggregator's `[:cybernetic, :goldrush, :match]` hook
- **Intent** — *Intent evidence is the hook itself plus its test; no issue names it.* The aggregator attaches a handler named `{CentralAggregator, :goldrush}` to `[:cybernetic, :goldrush, :match]`: Goldrush pattern matches were meant to enter the fact bus as first-class facts, so a detected pattern could be aggregated, windowed, and packaged into episodes (IP-08) alongside ordinary telemetry.
- **How far it got** — Dead hook: nothing in `lib/` emits that event; only the aggregator's own test does.
- **What its absence costs** — Nothing today (the matches it would carry are themselves never produced — IP-04). It is the second missing link in the same chain.
- **Coupling note** — This is the seam between the reflex layer and the aggregator; it only has meaning if IP-04 (actions firing) is kept.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

---

## B. The never-booted layer

### IP-10 — `Cybernetic.Intelligence.CEP.WorkflowHooks`
- **Intent** — The founding issue is precise: #15/#38, "CEP → Workflow Hooks," wants a `Workflow.run(playbook, ctx)` behaviour with a Shadow→Active toggle, so detected event patterns trigger automated responses — playbooks — instead of merely logging. The module's own moduledoc delivers the engine half of that: field/nested pattern matching, count/rate thresholds over time windows with bounded memory, and actions `{:workflow, name} | {:notify, target} | {:log, level} | {:mfa, …}` behind an MFA whitelist. `specs/platform/plan.md` §4.3.2 states the wiring in one line: "Goldrush rule → workflow trigger."
- **How far it got** — Real code (642 lines), never started, never called: supervised only by Intelligence.Supervisor, which the application never starts; nothing calls `process_event/1`; the `{:workflow, name}` action is a label with no integration into S5's SOPEngine.
- **What its absence costs** — Event-driven automation — the payoff of the entire CEP/Goldrush investment — does not exist. Detection (such as it is) has no hands.
- **Coupling note** — This is the missing consumer half of Goldrush's intent: IP-03/IP-04 produce matches; this was meant to act on them. Building it adds a designed reflex→SOP path (a new term toward DP5's SOP execution) and completes Issue #15.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-11 — `Cybernetic.Intelligence.Zombie.Detector`
- **Intent** — Issue #16/#39, "Zombie Detection & Drain," wants cluster health management: gossip heartbeat, suspect marking after N misses, auto-drain of suspect nodes, drain events in the audit log, <1% false positives, <30 s detection. The module's moduledoc narrows that to the process level it actually implements: register processes, track heartbeats and progress reports, detect missing heartbeats, hung processes, and memory bloat, and list zombies. `specs/platform/plan.md` §4.3.3: "Hung process detection (no progress > 60s) — graceful drain and restart."
- **How far it got** — Real code (549 lines), never booted (Intelligence.Supervisor never starts), and nothing registers processes with it.
- **What its absence costs** — Hung-but-alive processes — the failure mode OTP supervisors cannot see, because nothing crashed — are undetected. The system's self-healing covers death, not paralysis.
- **Coupling note** — Building it feeds S3's intervention machinery (FR3) with a new class of evidence; it is a producer for the control loop, not a consumer of anything.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-12 — `Cybernetic.Intelligence.Policy.DSL`
- **Intent** — A declarative policy definition language for access control and business rules: `require :authenticated`, `require role: :editor`, `allow when: resource.status in [:draft, :review]`, compiling to an AST that can be "interpreted directly in Elixir (default)" or "compiled to WASM for sandboxed execution." It serves Issue #20/#43's policy-portability ambition from the authoring side: policies as *text a policy author writes once*, not as Elixir code a developer edits. The platform spec (US3.7) frames the consumer: "As S5 Policy, I want WASM policy execution so that policies are portable and sandboxed."
- **How far it got** — Real code (524 lines), never booted, no policy is written in it, nothing loads it.
- **What its absence costs** — Policy in this system is code and ETS rows, not an authored, reviewable, portable artifact. S5 governs, but nobody can *write* governance in a language designed for it.
- **Coupling note** — First link of a three-piece chain (DSL → Pipeline → Runtime, IP-13/IP-14) and the source half of the WASM intent (IP-36); rule on the chain, not the link.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-13 — `Cybernetic.Intelligence.Policy.Pipeline`
- **Intent** — The lifecycle half of the policy language: "compile → deploy → evaluate," with policy storage and versioning in ETS, hot updates without restart, version rollback, A/B testing with policy variants, and audit logging. Where the DSL (IP-12) is authoring, this was meant to be *publishing*: a policy could be deployed, rolled back, and canaried like code — because in this design policy effectively is code.
- **How far it got** — Real code (367 lines), never booted; no caller registers or deploys a policy through it.
- **What its absence costs** — Nothing consumes it today; the cost is the absence of versioned, reversible policy change anywhere in the system — policy edits are deployments, with no rollback story.
- **Coupling note** — Middle link of the IP-12→IP-14 chain; its audit-logging intent also feeds the FR3.5 audit requirement (IP-27) if ever wired.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-14 — `Cybernetic.Intelligence.Policy.Runtime`
- **Intent** — The evaluation half: run a compiled policy deterministically — "no side effects allowed, bounded execution time, memory limits, consistent results across backends" — natively in Elixir by default, or in a WASM sandbox when Wasmex is available. This is the piece that would make policy evaluation a *guaranteed-bounded, untrusted-code-safe* operation rather than a function call into application code.
- **How far it got** — Real code (393 lines), never booted, no evaluation request ever reaches it; the WASM backend depends on the same never-added Wasmex dependency as IP-36.
- **What its absence costs** — Policy evaluation in the live system is ordinary code paths with no bounded-execution or sandbox guarantee; the portability promise (same policy, same result, any backend) is unmet.
- **Coupling note** — Final link of the policy chain; its WASM backend and IP-36 are the same intent wearing two coats — a KEEP on one is evidence for the other.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-15 — `Cybernetic.Intelligence.CRDT.BeliefSet`
- **Intent** — Issue #19/#42 is specific: a delta-state CRDT holding notes/tasks/policies with decay and confidence tracking, whose DoD is "multi-node convergence metric shown." The moduledoc implements exactly that shape — an OR-Set with causal ordering, delta propagation, tombstone GC, conflict-free merging. The design intent is *shared beliefs that converge without coordination*: every node holds opinions about the world (with confidence that decays), and the system as a whole eventually agrees — the substrate for distributed S4 intelligence that no single node owns.
- **How far it got** — Real code (551 lines), never booted. The integrations that were supposed to use it explicitly note they use plain maps "instead of BeliefSet GenServer for simplicity."
- **What its absence costs** — There is no convergent shared-belief state; cross-node agreement is whatever the CRDT Graph/ContextGraph (which are live) provide for triples, with no confidence/decay semantics anywhere.
- **Coupling note** — Building it would give DP7 a second, belief-shaped citizen beside Graph/ContextGraph; its intended consumers (integrations, S4) currently route around it, so a KEEP also means re-pointing them.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-16 — `Cybernetic.Intelligence.Cache.DeterministicCache`
- **Intent** — Issue #14/#37, "Deterministic Cache @ Edge": deterministic keys (`model+params_hash+input_hash`), get/put/invalidate plus prefetch, and a hit-ratio chart — repeated requests should be *instant and predictable*, with the same input provably yielding the same key on every node. The moduledoc implements the storage half seriously: content-addressable SHA-256 keys, a Bloom filter for O(1) existence checks, TTL expiration, O(1) LRU eviction. `specs/platform/spec.md` US3.1: "As an edge service, I want deterministic caching so that repeated requests are instant."
- **How far it got** — Real code (572 lines), never booted. Its intended cross-platform consumer, SharedLLM.Router (IP-26), notes it is "reserved for future cross-platform sharing" and does not use it; the live LLM cache is LLMCDN's own.
- **What its absence costs** — Nothing operational today (LLMCDN covers in-system caching); the unmet requirement is *deterministic, shared* caching across platforms/nodes — every cache in the system is currently a private one.
- **Coupling note** — Natural partner of IP-26 (SharedLLM) and IP-47 (LLMCDN): three pieces, one intent — rule on them as a set.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-17 — `Cybernetic.Intelligence.Vectors.PQ` (product quantization)
- **Intent** — Issue #17/#40, "Quantizer (PQ/VQ)": compress embeddings so the system can "scale to millions of vectors affordably," with `fit/1, encode/1, decode/1`, tunable recall/storage trade-off, Recall@10 > 95%, and 8x compression as the DoD. PQ's moduledoc is the engineering version: split vectors into sub-vectors, quantize each to a learned codebook, store indices — its worked example claims 32x on a 1536-dim vector.
- **How far it got** — Real code (349 lines), referenced only by its own docs/examples; no production consumer ever existed (the HNSW index and SemanticContainer store full vectors).
- **What its absence costs** — Nothing at current scale: vector memory is uncompressed, which only becomes a cost at the millions-of-vectors scale the issue presupposed and the system has never reached.
- **Coupling note** — Would sit inside DP9/DP4's vector path (index-time compression); keeping it only makes sense alongside a scale requirement that does not yet exist.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-18 — `Cybernetic.Intelligence.Vectors.VQ` (vector quantization)
- **Intent** — The simpler sibling of IP-17 under the same founding issue (#17/#40): quantize whole vectors to nearest codebook centroids — lower compression than PQ, far simpler model, extreme ratios when the codebook is large (its moduledoc works a 3072x example). Together PQ and VQ were meant to offer two points on the compression/simplicity curve for the same requirement.
- **How far it got** — Real code (317 lines), no consumer, same status as PQ.
- **What its absence costs** — Nothing today, for the same reason as IP-17.
- **Coupling note** — Rule with IP-17 and IP-19; the three are one intent at three altitudes.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-19 — `Cybernetic.Intelligence.Vectors.Quantizer` (facade)
- **Intent** — The unified front door over IP-17/IP-18: one `train/encode/decode/search` API with `:pq | :vq | :auto` strategy selection "based on dimension and requirements," promising 4–8x compression with <5% recall loss. The intent is that no caller should have to know which quantizer it is using — quantization as a *service* of the vector layer, per Issue #17/#40's API-first framing.
- **How far it got** — Real code (367 lines), no callers.
- **What its absence costs** — Nothing today; it is a facade over two unused engines — the third story of a building with no ground-floor tenant.
- **Coupling note** — A KEEP here is meaningless without a KEEP on at least one of IP-17/IP-18 *and* a consumer in the HNSW/discovery path.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-20 — Recursive VSM (`Recursive.Supervisor` + `ChildVSM` + `MiniS1..MiniS5` + `ResourceGovernor`)
- **Intent** — Beer's recursion principle, implemented literally: the moduledoc says each child VSM gets worker, rate, memory, and CPU quotas under "hierarchical control per white-paper." A viable system should contain viable systems — sub-organizations (a tenant, a project, a swarm) that run their own complete S1–S5 loop inside a resource envelope the parent enforces, so autonomy can be delegated without being surrendered. The platform plan's architecture draws the same nested shape.
- **How far it got** — Real code (8 modules in one 445-line file), never started, only self-references. The DOSSIER's Codex slice adds that its rate/CPU limits are not actually enforced, its metrics are random values, and its spawn path passes a generated string as a supervisor name — suspect even if booted.
- **What its absence costs** — The system is flat: one organism, no sub-organisms. Multi-tenant or per-project autonomy with enforced quotas — the requirement this exists for — has no substrate.
- **Coupling note** — The most architecturally expensive intent on this slate: building it multiplies every other DP by recursion depth and re-opens the matrix at a second level. It is also the intent most distinctive to this design — nothing in the mainstream agent stack attempts it.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-21 — `Cybernetic.Integrations.Streaming.LiveStreamRelay`
- **Intent** — Issue #21/#44, "Live Stream Relay (Astro Demo)": RTMP/WebRTC ingest emitting `media.ingest` events, with Telegram announcing start/stop. The moduledoc grows that demo into a product shape: stream ingestion, real-time transcription via LLM, speaker-change detection, windowed audio buffering, and event emission into Cybernetic's event system — live media as just another sensory surface of the organism, transcribed into its event stream in real time.
- **How far it got** — Real code (383 lines), dead-but-present: Integrations.Supervisor never starts, nothing ingests a stream.
- **What its absence costs** — Nothing to the core system; the live-media surface simply does not exist.
- **Coupling note** — A peripheral sense organ: if built, it feeds the event stream (and thus Goldrush/aggregator) and the Telegram surface; it consumes the core, it does not complete it.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-22 — `Cybernetic.Integrations.Streaming.TwitterSpaces`
- **Intent** — Issue #22/#45, "Twitter Spaces Bridge (MVP)": schedule and announce Spaces via API, store join links, show live status in admin and Telegram. The moduledoc aims higher than the issue: Space discovery, audio capture, speaker diarization, and real-time transcript streaming into Cybernetic's PubSub — a Space becomes a transcribed, diarized document the system can reason about. `specs/platform/spec.md` US5.5: "As a Spaces host, I want audio bridge so that Spaces are transcribed."
- **How far it got** — Real code (425 lines), never booted; and it carries a self-labelled counterfeit: `poll_space_status` "is a stub that always returns {:ok, :live}."
- **What its absence costs** — Nothing to the core; the social-audio surface does not exist, and its one live-looking answer is fictional.
- **Coupling note** — Same class as IP-21 (peripheral sense organ, PubSub producer). Its counterfeit status poll is a small FR-defect in its own right if the module is kept in any form.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-23 — `Cybernetic.Intelligence.Supervisor` (as a decision)
- **Intent** — Its moduledoc lists the layer it was meant to own: DeterministicCache, WorkflowHooks, ZombieDetector, HNSW Index, BeliefSet — one lifecycle owner for the "intelligence extras," so the layer boots, restarts, and dies as a coherent unit under the root supervisor. The intent is not any single component; it is that these components were designed as a *layer*, not a pile.
- **How far it got** — Never started by `Cybernetic.Application`. Two of its intended children escaped and live independently (Embeddings is called directly; HNSW Index is root child #39); the rest never boot.
- **What its absence costs** — The layer has no runtime existence as a layer: five real modules are orphaned by a single missing child entry.
- **Coupling note** — This is the cheapest KEEP on the slate mechanically (one supervision entry) and the most consequential: it activates IP-10, IP-11, IP-15, and IP-16 simultaneously. Rule on the children first; this entry is their sum.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-24 — `Cybernetic.Integrations.Supervisor` (as a decision)
- **Intent** — Its moduledoc: an integration registry for per-tenant process lookup, a DynamicSupervisor for tenant integration processes, and global integration services. The intent is that external integrations (oh-my-opencode bridges, streaming, future connectors) are *tenant-scoped processes with a lifecycle*, not modules invoked ad hoc — each tenant's integrations can start, stop, and be found independently.
- **How far it got** — Never started. The integrations that are live (MCPProvider, bridges) are started individually from the root tree instead.
- **What its absence costs** — No per-tenant integration lifecycle or lookup exists; integration processes have no uniform home, which is invisible until a second tenant or a second integration arrives.
- **Coupling note** — Building it reorganizes DP8/DP10's integration surface under one owner; it is the would-be home of IP-21/IP-22.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-25 — `Cybernetic.Storage.Supervisor` (as a decision)
- **Intent** — Its moduledoc: supervise storage-related processes — the Memory adapter GenServer when configured, and "future: connection pools, cache servers" — with documented instructions for adding it to the application tree. The intent is modest: stateful storage processes should have a supervisor like everything else, rather than being started by hand or not at all.
- **How far it got** — Never started; the storage adapters are stateless modules called directly through the `Cybernetic.Storage` facade, so nothing currently needs it.
- **What its absence costs** — Nothing today. It is a supervisor waiting for a stateful storage process that has not been built.
- **Coupling note** — Pure DP7 housekeeping; a KEEP only acquires content if a stateful adapter (pool, cache server) is also kept or built.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-26 — `Cybernetic.Integrations.SharedLLM.Router`
- **Intent** — The platform spec is explicit (US5.2): "As an oh-my-opencode user, I want shared LLM caching so that costs are reduced." The moduledoc designs a cross-platform routing layer: Cybernetic and oh-my-opencode both call one router providing in-flight request deduplication (coalescing), a shared deterministic cache, load balancing, per-tenant rate limiting, and unified metrics — one inference economy shared by two products, so the same prompt asked in either place is paid for once. `specs/platform/plan.md` §4.5.2 adds ReqLLM as the provider abstraction beneath it.
- **How far it got** — Complete code (378 lines) with **zero callers** anywhere in `lib/` (re-matrix, new defective cell #1). It even delegates caching to LLMCDN and keys its limiter separately (`{:shared_llm, tenant_id}`).
- **What its absence costs** — Nothing inside this system — S4's Router is the live inference path. What is unmet is only the *cross-platform* requirement: oh-my-opencode and Cybernetic do not share dedup, cache, or metrics.
- **Coupling note** — The dangerous KEEP on this slate: wired naively, it becomes a **second inference/budget path** beside S4's Router — precisely the FR4×DP3-style bypass the coupling register spent #1–#2 eliminating. A KEEP here must be as a *client of* the Router choke point, never a peer of it.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

---

## C. Diagonal defects — pieces that exist but lie about their function

### IP-27 — FR3.5: S3's audit getters (`ControlSupervisor`)
- **Intent** — Issue #5/#28, "Tamper-Evident Audit," is one of the strongest specs in the catalog: hash-chained log entries with Merkle trees, a verification API, tamper detection <100 ms, cryptographic proofs, compliance report generation — "so that I can trust the integrity of historical records." The roadmap narrows it to an implementable shape: "Append-only JSONL + rolling prev_hash; daily anchor record. CLI verify. DoD: Any range verifies; admin actions emit proof." S3's audit getters (`get_audit_report/2` fed by operation count, success rate, and policy compliance) are where that requirement surfaces in the running system: S3* — Beer's audit channel, the one function that must bypass self-report and *count real things*.
- **How far it got** — Constant-fake, verbatim in the current tree: `audit_policy_compliance(_state) → %{compliant: true, violations: []}`, `get_s1_operation_count → 1000`, `get_s1_success_rate → 0.98` (control_supervisor.ex:1292-1295). No hash chain, no JSONL, no verify CLI exists behind them.
- **What its absence costs** — The audit function — the system's conscience and the compliance/forensics requirement of Issue #5 — is fictional. Every report built on these getters inherits the fiction.
- **Coupling note** — A real audit is a *reader* of ground truth (queues, telemetry, storage); building it strengthens FR3's diagonal without new terms, and it is the natural consumer of IP-35 (Tracing) and IP-31 (Causality) evidence.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-28 — FR8.4: `Capabilities.Planner.Collaboration`
- **Intent** — Issue #64, "Planner & Collaboration System," specifies a real planner: a Planner Service that queries the HNSW capability index, *proposes DAG plans*, emits proposals on `cap.plan.proposal`; plan merge/selection by cost/latency; k-round collaboration rooms for refinement and critique; plan data structures as DAGs — feeding selected plans to the Execution Framework (#65: Runic/Handoff executors running DAG nodes that invoke MCP tools or LLM steps). The intent is goal → decomposed, capability-aware, executable plan.
- **How far it got** — Scope mismatch, unchanged in kind: the module is a contribution coordinator — request a plan, accept submitted step-lists over PubSub topics, finalize by sorting contributions by descending priority and flattening them. No goal decomposition, no capability lookup, no DAG, no execution. It assembles plans other minds wrote.
- **What its absence costs** — The system cannot plan. Any multi-step goal must be decomposed by an external mind (a human, or an LLM outside this layer) and handed in as steps.
- **Coupling note** — A real planner is the missing front end of the #64→#65→#66 chain (plan → execute → invoke tools via the MCP router); building it creates the demand that IP-39's dead AMQP invocation path was presumably built to serve.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-29 — FR9.5: Incremental sync (Contentful + Google Drive)
- **Intent** — Both founding issues assume incremental sync as a core property. Issue #70 (CMS Connectors) wants change detection and deduplication across six CMSs; Issue #74 (Google Drive) specifies the Changes API contract in detail — incremental change tokens, page iteration, deletion handling that marks containers deleted and purges the index, move/rename handling that preserves relationships. Sync was meant to be a *delta protocol*: ask the source what changed since last time, apply exactly that, remember the token.
- **How far it got** — Counterfeit in both implementations: Contentful's `get_changes` binds the continuation to `_next_token` and discards it, refetching from `initial=true` every time; Drive's `fetch_changes` matches `%{"newStartPageToken" => _new_token}` beside the comment "could store new_token for next sync" and discards it, while trashed items are *counted* as deleted but never removed.
- **What its absence costs** — Every sync is a full refetch wearing an incremental interface: wasted API quota, stale deleted content that never leaves the index, and sync cost that grows with the corpus instead of with the change rate.
- **Coupling note** — Intra-DP9 fix; no matrix term changes. It is the difference between the content layer being a mirror and being a photocopier.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-30 — FR6.3: Retry-with-backoff (`RetryHelper` vs the live DLX path)
- **Intent** — RetryHelper's moduledoc states the intent plainly: "Centralized retry logic with poison routing and telemetry. Ensures consistent retry behavior across all message processors" — exponential backoff (1 s base, jitter), a retry count in headers, and a poison route when attempts are exhausted. The design intent is that a transient failure is *retried later*, a permanent one is *dead-lettered*, and the two are different fates decided by attempt count.
- **How far it got** — Split in two: RetryHelper is fully written and referenced by nothing but itself; the live consumer path does the second half only — ack after dispatch, reject without requeue into the declared `vsm.dlx`. Dead-lettering is real; backoff retry has no DP at all (re-matrix, FR6.3: REDUCED, still defective).
- **What its absence costs** — Transient failures (a provider blip, a locked row) go straight to the dead-letter queue as if they were poison. FR6's "move messages reliably" quietly means "move them once."
- **Coupling note** — Intra-DP6 completion; wiring RetryHelper (or broker-native delayed retry) into the shared consumer closes FR6.3 without touching any other row.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-31 — FR6.4: Causality (`Transport.AMQP.Causality`)
- **Intent** — Issue #3/#26, "aMCP Envelope v1," defines the message envelope as `%Envelope{id, tenant, causal_id, nonce, ts, schema_v, priority, policy_ref}` with validate/sign/verify — every message was meant to carry its *causal ancestry*, so the system can order events, replay histories, and prove what caused what. The Causality module is the transport-level remnant of that intent: "Causal ordering helpers (Lamport/vector clock in headers)."
- **How far it got** — Counterfeit: `put_headers` emits `{"x-lamport", :erlang.system_time()}` — wall-clock time wearing a Lamport counter's name. No increment, merge, or compare exists, and the module has no caller in `lib/`.
- **What its absence costs** — No trustworthy ordering or causal tracing across messages exists; debugging distributed behavior is timestamp archaeology, and Issue #5's audit (IP-27) has no causal spine to chain to.
- **Coupling note** — Building it means the Publisher stamps and consumers merge — a DP6-internal discipline that would also feed IP-35 (Tracing) and IP-27 (Audit).
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-32 — PolicyIntelligence's scorers (constant 0.8 / 0.85)
- **Intent** — PolicyIntelligence is S5's intelligence engine: it was meant to *measure* the system it governs — calculate system performance from real metrics, calculate alignment from real conflicts and coverage gaps — and let policy evolve on evidence. Its outputs carry `evolution_score` and `confidence` fields because S5's decisions were supposed to be *scored judgments*, with the score derived from the system being judged.
- **How far it got** — Its inference path is now honest (all inference routes through S4's Router since coupling #1), but its scorers ignore their inputs verbatim: `calculate_system_performance(_metrics) → 0.8`, `calculate_alignment_score(_conflicts, _gaps) → 0.85` (policy_intelligence.ex:406,410), with literal `evolution_score: 0.5` / `confidence: 0.7` in outputs.
- **What its absence costs** — S5's picture of the system it governs is a constant. Policy "intelligence" that always reports 0.8 performance and 0.85 alignment cannot detect decline, improvement, or misalignment — governance flying on painted instruments, the DP5 twin of IP-27's painted audit.
- **Coupling note** — Intra-DP5 fix; its natural inputs are the same ground-truth sources (telemetry, aggregator facts, audit) that IP-27 needs — building either creates evidence the other consumes.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-33 — FR9.2: Connector registry coverage (`Content.Supervisor.list_connectors/0`)
- **Intent** — Issue #70 names six target CMSs (WordPress, Contentful, Strapi, Sanity, Drupal, Ghost) plus Google Drive via #74, all syncing into Semantic Containers through one connector behaviour — a *universal content intake*. A registry/listing function in that design has one job: tell the truth about which connectors the system has, so operators, health checks, and sync schedulers can enumerate them.
- **How far it got** — `list_connectors/0` returns exactly 2 modules — WordPress and GoogleDrive (content/supervisor.ex:93-98) — of the 8 connector modules that exist in `content/connectors/`. The other six are implemented and invisible to the listing.
- **What its absence costs** — Discoverability: anything that trusts the registry believes the system has two connectors. Implemented work (Drupal, Ghost, Sanity, Strapi, Contentful) is unreachable through the sanctioned enumeration path.
- **Coupling note** — Intra-DP9 honesty fix; no matrix term. The smallest entry on this slate and the purest example of its disease: the code exists, the census lies.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-34 — FR9.4: Ingest's Oban claim (moduledoc vs implementation)
- **Intent** — Issue #73 designs ingest as a five-stage orchestrated pipeline (Fetcher → Normalizer → Container Builder → Embedding Generator → Indexer) with explicit error handling: "Retry transient failures, Dead letter queue for permanent failures, Partial completion tracking," plus parallel fetching and batch embedding. The pipeline's own moduledoc claims the orchestration machinery that design implies: "Async processing via Oban jobs" and "Retry with exponential backoff" — durable, resumable, observable background work, because ingest of a large corpus is exactly the job class Oban exists for.
- **How far it got** — The fetch/normalize/containerize core is real (SSRF-pinned fetch, size caps), but the async machinery is GenServer state and `send(self(), …)` + Task: no Oban reference exists in the pipeline code, jobs live only in GenServer memory, and the fetch itself runs with `retry: false`.
- **What its absence costs** — Ingest work is not durable: a restart loses queued jobs silently, and there is no DLQ or partial-completion record for a failed corpus run. The moduledoc's claim makes the gap worse — an operator believes durability exists.
- **Coupling note** — Building it ties DP9's ingest to the already-running Oban root child (DP12 platform surface) — a designed dependency the tree already pays for elsewhere (Telegram dispatch uses it).
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-35 — Tracing (`Core.Transport.AMQP.Tracing`)
- **Intent** — Its moduledoc: "AMQP tracing instrumentation for OpenTelemetry," with `traced_publish`/`traced_consume` that open spans, inject/extract trace context through message headers, and mark span status. The intent is end-to-end visibility of a message's journey — publish → queue → consume → dispatch — as one trace, so a lost or slow message can be followed rather than guessed at. It is the observability half of the envelope design (IP-31's causality is the ordering half).
- **How far it got** — Phantom: fully written (110 lines), referenced by nothing outside itself (DOSSIER fnd_39/40 classed it with RetryHelper as "fully written but referenced by nothing").
- **What its absence costs** — Message journeys are invisible. When something dies between systems, there is no trace to interrogate — a direct tax on every future debugging session and on IP-27's audit ambitions.
- **Coupling note** — Intra-DP6/DP11 wiring (Publisher/Consumer call sites); paired with IP-30 it is the "finish the transport's own promises" package.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-36 — The WASM validator subsystem (`edge/wasm/`)
- **Intent** — Issue #20/#43, "Policy → WASM Pipeline," is the fullest statement: spec → WASM module, modules served at `/policies/:id.wasm`, SSE notification on update, client installation verified, telemetry round-trip — "so that policies execute consistently everywhere," sandboxed. The edge validator is the local end of that pipeline: validate messages/policies inside a WASM sandbox at the gateway, where untrusted or portable logic can run with bounded risk. README records why it stalled: "WASM policy evaluation is commented out in mix.exs due to rustler version conflicts."
- **How far it got** — Stub at the center: ValidatorHost's Runner returns `{:error, :no_wasm_runtime}` unconditionally ("Wasmex dependency not yet added — stub for now"); a compile-time facade picks Port/Wasmex/Noop implementations by environment; the NoopImpl returns `{:ok, %{valid: true}}` for everything; no supervised host consumes any of it. Issue #86's P1 still reads "implement it or drop the claim."
- **What its absence costs** — The portability/sandbox requirement of #20/#43 is wholly unmet, and the Noop path is an active hazard: in an environment without a runtime, "validation" silently means "valid."
- **Coupling note** — The execution end of the IP-12→IP-14 policy chain and a would-be FR10 participant: a real validator wired into the gateway adds a designed DP10 dependency on DP5-authored policy artifacts.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-37 — SOPEngine's execution depth (`run_steps`)
- **Intent** — Issue #9/#32, "LLM SOP Drafts," plus the SOP system it feeds: SOPs were meant to be *executable procedures*, not documents — an engine that runs a procedure's steps against the real system (call a service, publish a message, invoke a function) so that a learned response to an incident becomes a repeatable, automatic response. The engine's own code concedes the gap at the exact spot: its step runner is annotated "naive, replace with proper action runners (AMQP, HTTP, function, etc.)."
- **How far it got** — Narrow-but-honest (re-matrix): `execute/2` loads versioned SOPs from ETS, runs steps, logs executions, emits telemetry, errors on unknown steps — but exactly one action type is implemented (`"tag"`: put a key/value into the input map). There is no general `run_steps` over real-world actions.
- **What its absence costs** — SOPs can annotate; they cannot *act*. The learn-from-incident loop (IP-38) terminates in procedures that do nothing to the system they describe.
- **Coupling note** — The execution half of IP-10's `{:workflow, name}` action and IP-38's drafts: three entries, one loop — detect, draft, execute.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-38 — `Cybernetic.VSM.System5.SOPShim`
- **Intent** — Issue #9/#32's pipeline in one module: batch telemetry → prompt LLM → persist an SOP draft, so "documentation stays current with reality" and one real incident gets summarized into a stored draft (the issue's DoD). The shim's moduledoc states its transitional role honestly: "Temporary shim for integrating S4 analysis results with the SOP engine… until the full SOP engine is implemented" — convert S4's analysis of an episode into structured SOPs in the policy store. The intent is a *learning loop*: S4 understands an incident, S5 keeps the lesson as a procedure.
- **How far it got** — Partial: the conversion path exists (`from_s4/2` extracts suggestions, converts, stores), but it feeds the narrow engine of IP-37, and the issue's full batch-telemetry → draft → human-review workflow (draft quality scoring, review workflow, version tracking, export) was never built around it.
- **What its absence costs** — Incidents do not become procedures. Whatever S4 learns from an episode evaporates with the episode; the system's memory of *how to respond* is whatever a human wrote down elsewhere.
- **Coupling note** — This is one concrete mechanism behind the FR5×DP4 term (S4 → S5): LLMBridge already sends S4 suggestions toward SOPEngine. Building IP-37 without IP-38 gives execution without learning; building both closes the loop.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

---

## D. Dead wiring & fossils

### IP-39 — The AMQP → `Core.MCP.Handler` → Registry invocation path (FR8×DP6)
- **Intent** — Issue #66, "Unified MCP Router (MCP Everywhere)," designs transport-agnostic tool invocation: a canonical `mcp://{transport}/{authority}/{server}/{tool}` URI, adapters per transport, invocation over the message bus with RBAC preserved and audit logging — so a tool call could arrive over AMQP (or MQTT via bridge) and be routed to the registry like any other. The Handler is that design's on-bus endpoint: `process/1` takes a `tool_request` message and returns the registry's real result.
- **How far it got** — Unassembled: at `d765602`, `Handler.process/1` has **no production caller** (re-matrix cell #18) — no AMQP consumer dispatches to it; only a test exercises it. Live invocation is in-process (`Registry.invoke_tool/3`) plus the disjoint Anubis HTTP catalog. Static reading cannot date when the path ceased to be assembled.
- **What its absence costs** — Tool invocation over the transport — a documented capability of the design and the baseline matrix's recorded live term — does not exist. Anything external that speaks to the bus cannot reach the tools.
- **Coupling note** — Restoring it re-creates the FR8×DP6 term deliberately, this time as a designed dependency; it is also the transport half that IP-28's planner/executor chain (#65) expected to invoke through.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-40 — Dead `mcp.requests` / `mcp.responses` queues
- **Intent** — The queue pair on the `cyb.mcp.tools` exchange is the transport footprint of IP-39's design: request/response queues through which MCP tool calls would travel between producers and the Handler, with the response queue carrying results back — the asynchronous, bus-native shape of "MCP everywhere" (Issue #66).
- **How far it got** — Declared in Topology (the single declaration site), bound, durable — and consumed by nothing. No consumer, no producer in the running system.
- **What its absence costs** — Nothing functionally; it costs topology noise — two queues that imply a live integration to anyone reading the broker, and a small lie in the declaration site the coupling work made authoritative.
- **Coupling note** — Pure shadow of IP-39: KEEP there implies KEEP here; KILL there makes this a deletion, not a decision.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-41 — The dead `:mcp` config block (`config/runtime.exs`)
- **Intent** — `registry_timeout`, `client_timeout`, `max_retries`, `enable_vsm_tools` — the MCP layer was meant to be operable: timeouts and retries tunable per deployment, and VSM tools toggleable. This is the configuration surface of the pre-Anubis, client-oriented MCP design (the era when the repo's MCP surface included a client that would call out with retries).
- **How far it got** — Dead config: no module reads the `:mcp` block (MCP census, 2026-11-27). The Anubis-served catalog and the internal registry take their settings elsewhere.
- **What its absence costs** — Nothing functionally; like IP-07, it is a knob connected to nothing, and evidence of a superseded design generation.
- **Coupling note** — Rule with IP-39/IP-40: if the bus-MCP design is killed, this block is part of the same retirement.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-42 — The second circuit breaker (`Cybernetic.Transport.CircuitBreaker`)
- **Intent** — *Intent inferred from code shape and placement; no issue names this module separately.* A transport-local breaker (150 lines) was meant to protect AMQP publishing/consuming at the point of use — fail fast when the broker path is unhealthy, without depending on the edge-oriented AdaptiveCircuitBreaker in Core.Resilience. Two breakers, two scopes: edge traffic and message transport.
- **How far it got** — Partial and unwired in practice: the live protection story is the AdaptiveCircuitBreaker (edge instance, wired and recording since coupling #10); the transport breaker has no comparable recorded role in the assembled system.
- **What its absence costs** — Nothing measured today; the cost is ambiguity — two implementations of one safety concept, one of which a future developer will wire by mistake or maintain in parallel.
- **Coupling note** — A KEEP would need a named protection scope the adaptive breaker does not cover; otherwise this is the duplicate-DP pattern the coupling register (#2, #10) repeatedly retired.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-43 — The second rate limiter (`Cybernetic.Core.Security.RateLimiter`)
- **Intent** — *Intent inferred from code shape and history.* A token-bucket limiter living in core/security was the original budget/rate guard for service-level checks — S4's Service historically consulted it with a budget key. Its intent was legitimate: rate limiting as a *security/core* utility, available to any subsystem without depending on a VSM system.
- **How far it got** — Dead code: couplings #1–#2 moved every live check to `System3.RateLimiter`, the single choke point; the re-matrix records Core.Security.RateLimiter has **no live callers anywhere** and "survives only as dead code."
- **What its absence costs** — Nothing — its retirement-in-place is already a fact. What remains is the risk that its continued presence invites a second budget path (the exact defect of register #2).
- **Coupling note** — This is the one entry where the remediation has already ruled in substance; a formal KILL merely ratifies the matrix (FR8×DP3 GONE because this module stopped participating).
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-44 — `Cybernetic.Security.valid_nonce?/1` (always-true stub)
- **Intent** — Issue #4/#27, "Replay Protection at Edge," requires nonce/timestamp checks with a sliding-window cache: "Duplicate requests rejected within window," with the migrated spec comment adding Nonce+Bloom detail. This 6-line module — "Nonce + Bloom verification (Rustler NIF placeholder)" — was meant to be the fast verification front door for that requirement, presumably a NIF-accelerated check in front of the Bloom filter.
- **How far it got** — Armed stub: `valid_nonce?(_nonce)` returns `true` for every input. The real check lives in `Core.Security.NonceBloom` (live, supervised, used); nothing currently routes through this function — but anything that ever does will accept every nonce.
- **What its absence costs** — Nothing today (NonceBloom carries the requirement). The cost is latent: a security control whose placeholder fails *open*, one call-site away from a replay vulnerability.
- **Coupling note** — No matrix significance; pure security hygiene. Unlike most entries, the risk asymmetry argues for deciding this one on its own clock rather than with its cluster.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-45 — `Cybernetic.Telegram.Infra.Service` (stub)
- **Intent** — A small seam with a stated purpose: an "HTTP bridge/webhook placeholder" between the edge's Telegram webhook and the S1 TelegramAgent — the ingress half of Issue #7/#30's design (webhook endpoint receiving updates, allowlisted admin chats, per-chat rate limiting, command audit trail). Its one function, `push_update/1`, casts an incoming update to the agent; the moduledoc concedes the rest: "add real Telegram client."
- **How far it got** — 7-line stub: the cast exists; the bridge/webhook/client substance does not. The live Telegram path runs through the gateway controller → Oban TelegramDispatcher and the agent's own polling instead.
- **What its absence costs** — Nothing to current function (two other paths carry Telegram); it is a placeholder seam where the webhook architecture was supposed to attach.
- **Coupling note** — Rule with the Telegram surface generally (FR1×DP10 was REDUCED, not closed, in the re-matrix partly because Telegram intake still routes through Oban at the edge).
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-46 — `TestEvolution` (`lib/test_evolution.ex`, + `.bak`)
- **Intent** — *Intent evidence is its own moduledoc only:* "Refactored module for idiomatic Elixir patterns and efficiency" — a leftover experiment in refactoring style (it carries `hello/0` and an `ugly_code/1` comparison pair), almost certainly an artifact of an AI-assisted refactoring exercise that was never meant to ship as part of the application. There is no requirement behind it; its "intent" is pedagogical, not architectural.
- **How far it got** — Dead-but-present *inside `lib/`*: compiled with the application, referenced by nothing, accompanied by a `.bak` sibling.
- **What its absence costs** — Nothing. It is the only entry on this slate whose absence would cost nothing under any ruling.
- **Coupling note** — None. Its significance is diagnostic: it is what an unreviewed generation session leaves behind.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

### IP-47 — LLMCDN's "Goldrush" branding (`Cybernetic.Capabilities.LLMCDN`)
- **Intent** — Issue #68, "Goldrush as LLM-CDN," is a fully specified ambition: transform Goldrush into an LLM content-delivery network — request deduplication collapsing "10k→1," CID-based memoization, per-model rate limiting (≤1 rps/model), cached fan-out — for "99.99% reduction in redundant LLM calls." LLMCDN's moduledoc still carries that branding verbatim: "Goldrush LLM-CDN for caching and deduplicating LLM requests." The module itself is the surviving, working fragment of that design: fingerprinting, an in-memory cache layer, dedup — the CDN's cache, without the CID store, the fan-out bus, or the Goldrush event machinery the name invokes.
- **How far it got** — Real module, false flag: LLMCDN works (and since the coupling #4 mop-up delegates embeddings to the shared Embeddings DP), but it contains no Goldrush code path whatsoever; the branding is moduledoc-only.
- **What its absence costs** — The module costs nothing; the *branding* costs truth-in-documentation — a reader reasonably concludes the Goldrush subsystem includes a working LLM-CDN, inflating the reflex layer's apparent scope. Issue #68's full design (CID memoization, fan-out) remains unbuilt behind the name.
- **Coupling note** — Rule the *name* with this entry and the *design* with IP-16/IP-26 (the shared-cache cluster): three artifacts — a cache, a router, a cache — all reaching for one cross-system inference economy.
RULING: [ ] KEEP intent (build it) · [ ] KILL intent (delete/retire it) · [ ] DEFER

---

## Synthesis — the intent clusters

The 47 pieces are not 47 ambitions. They group into seven, and Jay may rule at this level instead:

**Cluster 1 — The system was trying to have reflexes.** (IP-01–IP-10, IP-03 above all.) Sense → match → signal → act, with shadow mode as the discipline that lets a reflex earn trust before it may move. This is the design's most original ambition and its most completely unbuilt: the sensors count, the signals are wired at the receiver, and everything in between — actions, producers, workflow hands — is missing. A cluster KEEP is a commitment to finish the loop; a cluster KILL retires the algedonic idea to the two producers that happen to feed it today.

**Cluster 2 — The system was trying to have a conscience that verifies.** (IP-27, IP-32, IP-31, IP-35.) Audit that counts real operations, policy intelligence that scores real metrics, causal ordering and tracing that make both provable. Every member of this cluster is currently a constant, a wall clock, or an unwired helper — the instruments are painted on. This cluster is S3* in Beer's sense: the function that exists to not believe the system's own reports. It is also the cluster the greenfield verdict named as the first thing a rebuild would design in from day one.

**Cluster 3 — The system was trying to contain organisms within organisms.** (IP-20, IP-11, IP-15, IP-23.) Recursive VSMs under quotas, zombie detection to police them, beliefs that converge across them, and a supervisor to own the layer. This is Beer's recursion taken literally — the ambition that most separates this design from every mainstream agent framework, and the one with the highest build cost and the least partial credit: none of it boots.

**Cluster 4 — The system was trying to make policy a portable artifact.** (IP-12, IP-13, IP-14, IP-36, IP-37, IP-38.) Policies authored in a DSL, versioned through a pipeline, evaluated deterministically — natively or in a WASM sandbox — and procedures (SOPs) that are learned from incidents and then *executed*. Governance as a published, sandboxed, reversible artifact rather than as code. The chain exists link by link, unconnected, with the WASM link broken at the dependency line.

**Cluster 5 — The system was trying to never pay full price twice.** (IP-16, IP-17, IP-18, IP-19, IP-26, IP-47, IP-43.) Deterministic shared caching, cross-platform request dedup, vector compression, one rate limiter to rule the budget. The intent is an inference economy: every repeated question answered from cache, every vector stored compressed, every budget checked once. Half of this cluster was achieved by *deletion* (one limiter, one embeddings DP); the other half (shared/cross-platform) never booted.

**Cluster 6 — The system was trying to keep its memory current.** (IP-29, IP-33, IP-34, IP-08.) Content that syncs by delta rather than by refetch, a connector registry that tells the truth, ingest that survives restarts, facts that mature into episodes. The content layer's organs are real; its *metabolism* — the continuous, incremental staying-current — is the part that was faked with discarded tokens and in-memory queues.

**Cluster 7 — The system was trying to reach beyond itself.** (IP-21, IP-22, IP-39, IP-40, IP-41, IP-45, IP-24.) Live media in, Spaces transcribed, tools invocable over the bus, integrations living as tenant-scoped processes. Peripheral senses and external surfaces. Every member is optional to the organism's survival — which is precisely why each was started, demonstrated, and abandoned when the generation session ended.

**The pattern across clusters:** the 2025 build finished everything that is a *place* (a registry, a connector, a provider, a supervisor shape) and almost nothing that is a *loop* (sense→act, observe→audit, learn→execute, sync→stay current). The stubs are not randomly distributed; they sit exactly where a component's value depends on another component's behavior over time. Ruling cluster by cluster is therefore ruling on which loops this system will actually close.

*Prepared 2026-11-27. No repo files were modified; nothing was committed or posted. Entry count: 47 (IP-01–IP-47).*
