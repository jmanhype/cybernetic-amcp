# cybernetic-amcp — Intent Pass Addendum: the slate cross-checked against the published aMCP litepaper

**Slate:** `INTENT-PASS-2026-11-27.md` (47 entries, IP-01–IP-47, repo @ `d765602`)
**External anchor:** "Cybernetic + aMCP White Paper" (the cybernetic.ai litepaper), read in full from the Wayback snapshot of 2025-08-10 (`web.archive.org/web/20250810230401/https://cybernetic.ai/litepaper`). People named on the page: Pedram Nimreezi (lead dev), Nicholas Del Negro (co-dev); flagship agent Astro; token $CYB.
**Date:** 2026-11-27 · **Ordered by Jay** after the litepaper surfaced in chat.
**Method:** every anchor below was verified against the fetched litepaper text (fetched via the Obscura fallback after the direct read was refused). Verbatim quotes are kept to short definitional phrases. Verdicts: **CONFIRMS** = paper matches the slate's reconstructed intent · **REFINES** = paper adds to or shifts the intent · **CONTRADICTS** = paper's intent differs materially · **NO ANCHOR** = paper is silent; the slate's repo evidence stands alone. This addendum does not edit the slate; it re-anchors it.

**Two cross-cutting facts before the rows:**

1. **The paper's VSM job descriptions differ from the repo's S1–S5 in two of five seats** (§3.1). Paper S1 (AMQP-backed task agents — execute commands, handle IO) and S4 (LLM reasoning modules — simulate scenarios, plan next actions) match the repo's implementations well. But paper **S2 is "zone aware sharding + plugin scheduling"** (balance workloads, detect conflicts) — the repo's S2 is a slot-accounting Coordinator with no zones and no sharding anywhere in the system. Paper **S3 is "policy agents + cybernetic notes"** (monitor performance, auto-tune responses) — it has **no audit function at all**; the evidence-checking work lives in §3.7/§3.8 under S4 and an LLM. And paper **S5 is "user prompt interface + Cybernetic configuration"** (define goals, constraints, personality) — an identity surface facing the *user*, where the repo's S5 is an internal policy store + PolicyIntelligence + SOPEngine. Every VSM-touching row below is checked against both versions.
2. **The paper never uses the words "shadow," "algedonic," "episode," "cache," "quantization," "Merkle," or "tamper-evident."** Several of the slate's most distinctive intents are therefore repo-generation inventions (or Beer's vocabulary, in the algedonic case), not published-design commitments. That does not make them bad intents — it changes what Jay is ruling on: published design vs. local invention.

---

## A. Reflex layer (IP-01–IP-09)

### IP-01 — `Cybernetic.Goldrush.Engine` (empty module)
- **Litepaper anchor** — §2.1, Reactive Stream Engine (Goldrush Runtime).
- **What the paper says it's for** — Goldrush is "an Erlang/Elixir based event processor" that applies "user defined pattern matchers over live streams," broadcasts structured event contexts, and triggers workflows or policies.
- **Verdict — REFINES.** The slate marked this "inferred from name and placement only"; the paper upgrades the inference: a Goldrush *runtime/engine role* is a named layer of the published design with a functional spec (match → broadcast → trigger). But the paper knows one Goldrush Runtime, not an Engine module sitting beside Bridge/Pipeline plumbing — the function is anchored, the module boundary is not. The shell remains evidence-free as a *module*; its would-be job description now exists in print.

### IP-02 — `Cybernetic.Goldrush.Telemetry.Collector` (empty module)
- **Litepaper anchor** — NONE. (§3.7's passing mention of a `goldrush_module_config` that ensures events are "accurately captured and categorized" is about Goldrush managers feeding the aggregator, not a telemetry collection front-end.)
- **Verdict — NO ANCHOR.** Status unchanged: the second of the two shells stays inferred-from-name only, now confirmed against the paper as well as the repo.

### IP-03 — Shadow mode itself (Goldrush rules)
- **Litepaper anchor** — NONE. The word "shadow" appears nowhere in the paper; there is no evaluate-but-don't-act mode, no FP/FN accounting, no gradual rollout, no named rules (`burst_traffic`, `refusal_spike`, `cost_anomaly` are all absent).
- **Verdict — NO ANCHOR.** This is the cross-check's sharpest negative result. The slate's best-specified intent — a complete design with a crisp definition of done, sourced to Issues #8/#31 and the roadmap — has **zero support in the published design**. In the paper, Goldrush matches act immediately (triggering workflows, policies, WASM handlers); the trust-earning discipline is a repo-generation invention layered on top. Jay's ruling on IP-03 is a ruling on a local invention, not on the published architecture.

### IP-04 — Goldrush Bridge's pattern actions
- **Litepaper anchor** — §2.1 (Goldrush Runtime); §3.5 (plugin system).
- **What the paper says it's for** — Pattern matchers exist to *cause* things: "Triggering workflows or policies from matching events." The paper's example matchers are declarative conditions over streams (e.g. temp/CPU thresholds).
- **Verdict — CONFIRMS.** Detection-was-supposed-to-cause-a-reflex is exactly the paper's model. The paper's triggers fire workflows/policies rather than algedonic casts specifically (the algedonic vocabulary is Beer's via the repo, absent from the paper), but the intent the slate reconstructed — a match that only counts is a broken match — is the published intent.

### IP-05 — Goldrush Pipeline's input (`[:cybernetic, :work, :finished]`)
- **Litepaper anchor** — NONE for the mechanism. The paper's Goldrush consumes live event streams generally, and §3.5's Job Queue plugins "offload long running processes," but there is no finished-work event, and no latency→pain mapping: "algedonic," "pain," and "pleasure" appear nowhere in the paper.
- **Verdict — NO ANCHOR.** The Pipeline's specific shape (work-completion events → plugin chain → algedonic signal) is a repo-internal construction joining the paper's stream engine to Beer's algedonic channel. The slate's repo evidence (the moduledoc's one-line design) stands alone.

### IP-06 — The `goldrush` / `goldrush_elixir` Erlang dependencies
- **Litepaper anchor** — §2.1 (Goldrush Runtime); Abstract (Erlang/Elixir stack).
- **What the paper says it's for** — The paper itself names Goldrush as the runtime technology of its reactive layer: "Goldrush is an Erlang/Elixir based event processor."
- **Verdict — CONFIRMS.** Building the reflex layer on the actual Goldrush library is not just the repo's original intent — it is the published design's own framing. The hand-rolled substitute is the deviation.

### IP-07 — The `:goldrush` config block (`config/runtime.exs`)
- **Litepaper anchor** — §3.7 (Central Aggregator), via the `goldrush_module_config`.
- **What the paper says it's for** — The paper assumes Goldrush components ("hierarchical GoldRush managers") are *configured* — a module config "ensures that events are accurately captured and categorized by the managers" so S4 receives structured input.
- **Verdict — REFINES.** The slate read the dead config block as the tuning surface of a buffered CEP design that was never built. The paper supports the premise (Goldrush was meant to be configured per-component) but points the configuration at a different purpose — capture/categorization quality for the aggregator feed — and says nothing about buffer sizes or flush intervals. Config-for-Goldrush is published intent; these particular keys are repo invention.

### IP-08 — CentralAggregator's `:episode` event (never emitted)
- **Litepaper anchor** — §3.7 (Central Aggregator & Reporting Hub).
- **What the paper says it's for** — The aggregator receives "highly refined and potentially very complex event streams" from the Goldrush managers and gives System 4 "high-quality, structured input," from which S4 generates reports: observed event patterns, policy deviations/matches, SOP trigger points, anomalies.
- **Verdict — REFINES.** The paper confirms the aggregator→S4 feed and its purpose (structured situations for S4 reasoning, not raw telemetry) — but the unit of packaging in the paper is *reports and pattern summaries*, not "episodes." The word "episode" appears nowhere in the paper. The slate's fact→episode→analysis pipeline is right about the flow and repo-specific about the container.

### IP-09 — CentralAggregator's `[:cybernetic, :goldrush, :match]` hook
- **Litepaper anchor** — §3.7; §3.8 (the "GoldRush Merger").
- **What the paper says it's for** — Merged Goldrush queries are the aggregator's prized input: they provide "highly specific and nuanced event pattern detection" and "precise 'ground truth'" for downstream policy/SOP assessment; a single complex merged query firing "is a strong signal… that a significant, policy-relevant scenario has occurred."
- **Verdict — CONFIRMS.** Goldrush match results were meant to enter the aggregator as first-class, high-value facts — exactly the intent the slate inferred from the hook itself. The paper strengthens it: matches aren't just facts among facts, they are the aggregator's precision input.

---

## B. The never-booted layer (IP-10–IP-26)

### IP-10 — `Cybernetic.Intelligence.CEP.WorkflowHooks`
- **Litepaper anchor** — §2.1 (Goldrush: triggering workflows/policies); §3.3 (Policy Engine & Event Immune System); §4.4 (condition→action rules: "when cpu_util > 0.8 and disk_latency > 100ms then tag 'hot_path', initiate edge failover").
- **What the paper says it's for** — Matched patterns produce responses: workflows triggered, policies synthesized, handlers injected. The paper's immune-system loop is reactive detection → policy synthesis → "self healing injection."
- **Verdict — REFINES.** The paper confirms the core intent (CEP matches must have hands) but recasts the action side: in the published design the response to a match is primarily *policy/handler generation* (notes that become live handlers, WASM agents), and there is **no Shadow→Active promotion toggle** for workflows anywhere in the paper — that mechanism is Issue #15's, repo-side. A KEEP ruling should know it is keeping the trigger half on published authority and the shadow-toggle half on issue authority only.

### IP-11 — `Cybernetic.Intelligence.Zombie.Detector`
- **Litepaper anchor** — §3.2, "Zombie Node Detection (Split Brain Defense)" — a named section of the paper; also the Abstract's discipline list ("fault and zombie detection").
- **What the paper says it's for** — A node "may fail silently, responding intermittently, delaying packets, or routing stale data." Detection: "Heartbeat timeout + quorum gossip," request-tracing latency patterns, metrics-inconsistency analysis. On detection the node "is excluded from active routing," "its workload is re-sharded to adjacent nodes," and "a post mortem log is pushed to the LLM for pattern mining."
- **Verdict — REFINES (confirms and widens).** The paper is the strongest external anchor on this slate — zombie detection is a headline subsystem of the published design. But the published scope is **node/cluster-level split-brain defense** with routing exclusion and workload re-sharding; the repo module narrowed it to in-process heartbeat/hang/memory tracking, and the repo issue's audit-log drain events are replaced in the paper by LLM post-mortem mining. A KEEP on IP-11 as published means cluster machinery the current module only gestures at.

### IP-12 — `Cybernetic.Intelligence.Policy.DSL`
- **Litepaper anchor** — §1.1 (defining agent logic); §3.3 (policy synthesis); §2.4 (WASM compilation).
- **What the paper says it's for** — In the published design, humans do **not** author policy in a textual language: users define logic "not in code, but in structured conversational prompts, visual system map workflow and SOPs," which are "compiled into persistent Elixir/Erlang/WASM backed agents"; LLMs additionally autogenerate SOPs and policy definitions from observed events.
- **Verdict — REFINES (materially, on the authoring surface).** The paper confirms the destination the DSL served — policies as portable artifacts, compiled, executable in a WASM sandbox — but contradicts the slate's implied route to it: the published authoring surface is prompts/SOPs compiled by the system, not a hand-written declarative grammar (`require role: :editor`). Jay's ruling is really: keep the *artifact* intent (paper-backed) and separately decide whether a DSL grammar (repo invention) is the way to author it.

### IP-13 — `Cybernetic.Intelligence.Policy.Pipeline`
- **Litepaper anchor** — NONE. The paper has no policy lifecycle (no compile→deploy→evaluate pipeline, versioning, rollback, or A/B testing of policies). §3.4's rollback/versioning language concerns canvas interaction history, not policy publishing.
- **Verdict — NO ANCHOR.** Versioned, reversible policy deployment is a repo-side elaboration; the slate's issue/spec evidence stands alone.

### IP-14 — `Cybernetic.Intelligence.Policy.Runtime`
- **Litepaper anchor** — §2.4 (WebAssembly Runtime & Safety); §2.1 Security Layer (WASM verification at edge).
- **What the paper says it's for** — Handlers and plugins compile to WASM for sandboxed execution that "ensures consistent runtime behavior across devices" and enables push-to-browser/edge deployment.
- **Verdict — REFINES.** The paper anchors the sandbox/consistency half of the runtime's intent (same logic, same behavior, any device — executed in WASM) but frames it for handlers and plugins generally; a dedicated policy-evaluation runtime with bounded-execution guarantees is the repo's specialization of that idea.

### IP-15 — `Cybernetic.Intelligence.CRDT.BeliefSet`
- **Litepaper anchor** — §3.6 (Persistence, Memory & CRDTs); §2.2 (Contextual Logic Graph).
- **What the paper says it's for** — "All context and interaction state in Cybernetic is stored via CRDTs": agents work independently and sync without conflicts, shared memory survives partitions, and agents "drift, observe, and converge" ("eventual intelligence"). Graph nodes are "living, mutable structure[s] tied to CRDTs."
- **Verdict — REFINES.** The paper confirms the substrate intent — CRDT-backed shared state that converges without central coordination — in strong terms. The *belief* semantics (confidence scores, decay, notes/tasks/policies as decaying beliefs, a convergence metric) come only from Issue #19/#42. The paper's CRDTs carry context and interaction state; the epistemic layer is repo invention.

### IP-16 — `Cybernetic.Intelligence.Cache.DeterministicCache`
- **Litepaper anchor** — NONE. The word "cache" appears nowhere in the paper.
- **Verdict — NO ANCHOR.** Deterministic shared caching is a repo-issue intent (Issue #14/#37) with no published-design counterpart.

### IP-17 — `Cybernetic.Intelligence.Vectors.PQ`
- **Litepaper anchor** — NONE. No quantization, compression, or vector-store discussion of any kind.
- **Verdict — NO ANCHOR.**

### IP-18 — `Cybernetic.Intelligence.Vectors.VQ`
- **Litepaper anchor** — NONE (same as IP-17).
- **Verdict — NO ANCHOR.**

### IP-19 — `Cybernetic.Intelligence.Vectors.Quantizer` (facade)
- **Litepaper anchor** — NONE (same as IP-17/IP-18).
- **Verdict — NO ANCHOR.** The whole quantization cluster (IP-17–IP-19) is invisible to the published design — consistent with the slate's own finding that its founding issue presupposed a scale the system never reached.

### IP-20 — Recursive VSM
- **Litepaper anchor** — Abstract ("fractally organized"); §3.1 ("This recursive model ensures continuous adaptability"); §5 ("a recursive organism").
- **What the paper says it's for** — Recursion is a headline property of the published design: the system is "fractally organized," and every prompt/agent launch re-checks intent against feedback from lower layers.
- **Verdict — CONFIRMS.** The slate's moduledoc even claims "hierarchical control per white-paper," and the paper backs the ambition in its first paragraph. The mechanism differs in emphasis — the paper's recursion is the same VSM pattern recurring at every level (plus §3.1's prompt-time rebalancing), while quota envelopes and a ResourceGovernor are repo elaboration — but the intent itself is published, not inferred.

### IP-21 — `Cybernetic.Integrations.Streaming.LiveStreamRelay`
- **Litepaper anchor** — §3.5 (IoT Processor plugins: time-series sensor input); §4.6 (IoT Sensor Coordination); the Astro material (Astro simultaneously "live streaming").
- **What the paper says it's for** — Live streams enter the published design as *sensory input* (sensor/IoT streams feeding event processing) and as Astro's public presence — not as a media service.
- **Verdict — REFINES.** The paper anchors "live streams are a sense organ" but the relay product shape (RTMP/WebRTC ingest, real-time transcription, speaker-change detection) is the repo issue's ("Astro Demo," #21/#44) elaboration. Near-miss named: the paper's live-media intent is sensor streams plus Astro's persona, neither of which needs a transcription relay.

### IP-22 — `Cybernetic.Integrations.Streaming.TwitterSpaces`
- **Litepaper anchor** — NONE for the piece. The paper's only Spaces mention is one line of Astro persona copy (Astro "hosting a Twitter Spaces" while remembering Telegram conversations).
- **Verdict — NO ANCHOR.** A schedule/announce/transcribe Spaces bridge has no published-design basis; the slate's Issue #22/#45 + spec evidence stands alone. The paper treats Spaces as a place the *persona* appears, not a surface the *runtime* integrates.

### IP-23 — `Cybernetic.Intelligence.Supervisor` (as a decision)
- **Litepaper anchor** — NONE. The paper contains no supervision-tree or process-lifecycle content.
- **Verdict — NO ANCHOR.** (True of every supervisor entry: the paper is an architecture document, not an OTP design.)

### IP-24 — `Cybernetic.Integrations.Supervisor` (as a decision)
- **Litepaper anchor** — NONE. No tenant-scoped integration processes in the paper. (§5.3's marketplace APIs for deploying agents into a running instance are a different, future-tense idea.)
- **Verdict — NO ANCHOR.**

### IP-25 — `Cybernetic.Storage.Supervisor` (as a decision)
- **Litepaper anchor** — NONE.
- **Verdict — NO ANCHOR.**

### IP-26 — `Cybernetic.Integrations.SharedLLM.Router`
- **Litepaper anchor** — NONE. The paper's LLM material (§2.3) is about telemetry→intent conversion and anomaly explanation; there is no cross-platform shared inference economy, and oh-my-opencode — the other party to the sharing — is a repo-ecosystem actor the paper never mentions.
- **Verdict — NO ANCHOR.** The slate's platform-spec evidence (US5.2) stands alone, and the re-matrix's warning stands with it: a KEEP here still risks recreating a second budget path.

---

## C. Diagonal defects (IP-27–IP-38)

### IP-27 — FR3.5: S3's audit getters (`ControlSupervisor`)
- **Litepaper anchor** — §3.7/§3.8 (evidence-based reporting and review); Abstract discipline list (SOPs in "auditable" format). **Not** §3.1's S3 — see below.
- **What the paper says it's for** — The paper's conscience function is real but located elsewhere: events are treated "as evidence, not just triggers" (§3.3), the aggregator feeds the LLM "precise 'ground truth'" (§3.8), and the review engine cross-references what actually happened against the policy corpus. Of tamper-evidence there is **nothing**: no hash chains, no Merkle trees, no verification API, no <100 ms detection — "tamper" appears once, about detecting tampered *packets* in the nonce layer.
- **Verdict — REFINES.** The paper confirms the *function* the audit getters were faking — governance must run on ground truth that bypasses self-report — and simultaneously removes the published-design cover from the *mechanism*: Issue #5's cryptographic audit chain is a repo-only specification. It also relocates the function: in the paper, verification-of-record belongs to the S4/LLM review loop (§3.7/§3.8), and §3.1's S3 ("policy agents + cybernetic notes," monitor/auto-tune) contains no audit role at all. A KEEP on IP-27 keeps a repo-invented mechanism for a paper-confirmed function, in a seat the paper assigns differently.

### IP-28 — FR8.4: `Capabilities.Planner.Collaboration`
- **Litepaper anchor** — §3.1 S4 ("Simulate scenarios, plan next actions"); §3.4 (Tasks = "structured goals and subtasks for agent pipelines"; drag-and-drop pipeline building).
- **What the paper says it's for** — Planning in the published design happens in two places, neither of them a planner service: S4's LLM reasoning modules plan next actions, and the *user* decomposes goals into task graphs on the canvas.
- **Verdict — REFINES.** The paper agrees the system must plan, but assigns planning to S4 intelligence and the human task graph — not to a Capabilities-layer service querying a capability index and proposing DAGs. Issue #64's planner is a repo-generation elaboration; the paper's architecture partially covers the intent elsewhere (which weakens the case that this specific module is where planning must live).

### IP-29 — FR9.5: Incremental sync (Contentful + Google Drive)
- **Litepaper anchor** — NONE. The paper has no CMS connectors, no Drive, no content-ingest layer at all. (§3.6's CRDT sync is agent state convergence, a different subject.)
- **Verdict — NO ANCHOR.** The entire content layer is a repo-side expansion beyond the published design; the delta-sync intent stands on Issues #70/#74 alone.

### IP-30 — FR6.3: Retry-with-backoff (`RetryHelper` vs the live DLX path)
- **Litepaper anchor** — NONE for the mechanism. Nearest text: §2.1's Transport Layer promises topic routing, "durability flags, and delivery confirmations" so messages are "verifiably delivered and processed" — an AMQP-guarantees framing with no retry, backoff, or dead-letter design anywhere in the paper ("retry," "backoff," "dead letter": zero occurrences).
- **Verdict — NO ANCHOR.** Reliable-delivery *ambition* is published; the retry/backoff/poison machinery is standard-practice repo intent, standing on the moduledoc alone.

### IP-31 — FR6.4: Causality (`Transport.AMQP.Causality`)
- **Litepaper anchor** — §2.1 Context Layer (Semantic Fusion); §2.2 (Contextual Logic Graph); §2.3 (anomaly explanation).
- **What the paper says it's for** — Every message carries structured context metadata used to "Track causality chains"; the fusion graph is built across "event chains"; agents "explain anomalies using event provenance," so events become "causal evidence for decision making."
- **Verdict — CONFIRMS.** Causal ancestry per message is an explicit, named function of the published protocol layer — one of the paper's core claims ("reason about the narrative of message flows, not just the payloads"). The Lamport/vector-clock mechanism is the repo's choice of implementation, but the intent is published verbatim in substance. The wall-clock counterfeit is faking a headline paper feature, not a local nicety.

### IP-32 — PolicyIntelligence's scorers (constant 0.8 / 0.85)
- **Litepaper anchor** — §3.8 (LLM-Powered Policy & SOP Review Engine); §3.1 S5 (see the divergence note).
- **What the paper says it's for** — Policy assessment in the published design is an *LLM judgment over ground-truth reports*: the review engine identifies discrepancies, assesses policy effectiveness (e.g. a comprehensive policy whose "observed event sequences suggest potential bypasses"), and suggests updates. No numeric performance/alignment scoring exists in the paper.
- **Verdict — REFINES.** The paper confirms S5-side intelligence must judge the system from real evidence — and names a completely different mechanism (LLM + reporting hub + policy corpus) that already has an architectural home in §3.8. It also sharpens the S5 divergence: the paper's S5 is the user-facing identity/prompt surface, so a self-scoring internal "policy intelligence" is a repo reconception of the seat. Ruling implication: the *function* is paper-backed; the *scorers* are not, and the paper's version of the function overlaps IP-38's engine more than this module.

### IP-33 — FR9.2: Connector registry coverage (`list_connectors/0`)
- **Litepaper anchor** — NONE (no content layer in the paper; see IP-29).
- **Verdict — NO ANCHOR.**

### IP-34 — FR9.4: Ingest's Oban claim (moduledoc vs implementation)
- **Litepaper anchor** — NONE for ingest. Nearest concept: §3.5's Job Queue plugins, which "offload long running processes across nodes" — the paper does assume a job-offload mechanism exists in the runtime.
- **Verdict — NO ANCHOR.** Durable ingest orchestration stands on Issue #73 alone; the paper's job-queue plugin is a generic near-miss, not an ingest design.

### IP-35 — Tracing (`Core.Transport.AMQP.Tracing`)
- **Litepaper anchor** — §3.2 (Zombie Node Detection): detection via "Request tracing latency patterns."
- **What the paper says it's for** — Request tracing exists in the published design as an *input to health judgment* — latency patterns across requests are one of the three zombie-detection signals.
- **Verdict — REFINES.** The paper confirms tracing as a system capability with a named consumer (zombie detection, IP-11), which strengthens the slate's "observability half of the envelope" framing and gives the phantom module a published reason to exist. OpenTelemetry span propagation across the bus is not specified — the paper wants the latency patterns, not the span format.

### IP-36 — The WASM validator subsystem (`edge/wasm/`)
- **Litepaper anchor** — §2.4 (WebAssembly Runtime & Safety); §2.1 Security Layer; §3.3 (policies recompiled into WASM agents); §4.5 (browser edge agents); §2.5 comparison table ("WASM Security Sandbox: Yes").
- **What the paper says it's for** — WASM is the published design's universal portable-execution substrate: "Every handler or plugin in the aMCP pipeline can be compiled to WASM" for sandboxed execution; nonce verification runs in "Rust compiled WebAssembly modules" at browser/edge; a policy-violation note "auto generates a reactive WASM module" deployed to user interfaces.
- **Verdict — CONFIRMS — the most confirmed intent on the slate.** If anything, the slate *understates* it: the paper's WASM ambition is broader than edge message validation (it is how policies, handlers, and browser agents all execute). The always-pass Noop path is therefore not a local shortcut but a silent negation of one of the paper's five headline layers. (The paper still offers no cover for the repo's specific `/policies/:id.wasm` serving design — that remains Issue #20/#43's.)

### IP-37 — SOPEngine's execution depth (`run_steps`)
- **Litepaper anchor** — §3.3 (self-healing injection); §1.1 (SOPs compiled into agents); §3.4 (Notes as SOPs/policy agents).
- **What the paper says it's for** — SOPs in the published design *act*: synthesized policies "can be embedded as notes or tasks, and recompiled into WASM agents that run directly in user space or edge devices," and a violation note "is not passive, it becomes a live handler."
- **Verdict — REFINES.** The paper confirms the intent the slate reconstructed (procedures must execute, not merely document) but assigns execution a different vehicle — compilation into agents/WASM handlers — rather than an ETS-resident step interpreter with action runners. A KEEP on IP-37 keeps the function on published authority while choosing a repo-local mechanism the paper doesn't describe.

### IP-38 — `Cybernetic.VSM.System5.SOPShim`
- **Litepaper anchor** — §3.8 (LLM-Powered Policy & SOP Review Engine) — the closest section-to-module match in the entire paper; §3.3 (policy synthesis).
- **What the paper says it's for** — An LLM core with the policy/SOP corpus as knowledge base takes the Reporting Hub's structured account of "what actually happened," cross-references it, and produces discrepancy findings, effectiveness assessments, update suggestions, and categorized findings for human review ("Policy Gap," "SOP Inefficiency," "New Risk Identified," "Compliance Breach").
- **Verdict — CONFIRMS.** The learning loop the slate reconstructed from Issue #9/#32 — S4's analysis of reality becomes S5's revised procedures, with human review — is published design, nearly clause for clause, including the human-review note types the repo issue asked for. The shim's transitional modesty ("temporary… until the full SOP engine is implemented") is the repo underselling a headline paper subsystem (§3.8 is one of only eight runtime subsystems the paper names).

---

## D. Dead wiring & fossils (IP-39–IP-47)

### IP-39 — The AMQP → `Core.MCP.Handler` → Registry invocation path (FR8×DP6)
- **Litepaper anchor** — §2 (aMCP as the protocol layer over AMQP); §5.1 (aMCP as an open message-level specification).
- **What the paper says it's for** — In the published design there is no separate tool bus behind the protocol: aMCP messages over AMQP *are* the invocation fabric — agents, tools, and subsystems are reached by addressed protocol messages, and §5.1 aims to standardize exactly that message-level contract.
- **Verdict — REFINES.** The paper confirms bus-carried invocation as the architectural norm (an external party reaching capabilities through the message fabric is the design's premise), but reframes the mechanism: the paper has no internal tool registry sitting behind a handler — the protocol messages are the interface. Restoring the repo path is defensible on the paper's premise; the registry-behind-a-handler shape is the repo's (post-Anthropic-MCP) recasting of it.

### IP-40 — Dead `mcp.requests` / `mcp.responses` queues
- **Litepaper anchor** — NONE for the queue pair. (Bus invocation generally is anchored under IP-39; the paper names no queues.)
- **Verdict — NO ANCHOR.** Still purely IP-39's shadow: its ruling follows IP-39's, and the paper adds nothing either way.

### IP-41 — The dead `:mcp` config block (`config/runtime.exs`)
- **Litepaper anchor** — NONE.
- **Verdict — NO ANCHOR.**

### IP-42 — The second circuit breaker (`Cybernetic.Transport.CircuitBreaker`)
- **Litepaper anchor** — NONE for the mechanism. The paper's §1 names the underlying problem ("Fault tolerance at runtime: They fail quietly when infrastructure is unreachable or slow") and §1.1 answers it with zone-aware routing/self-healing — no circuit breaker is ever mentioned.
- **Verdict — NO ANCHOR.** The slate's "intent inferred from code shape" stands; the paper neither needs nor names a transport-local breaker.

### IP-43 — The second rate limiter (`Cybernetic.Core.Security.RateLimiter`)
- **Litepaper anchor** — NONE. The paper's two "rate limit" mentions are other systems' API limits (§1) and a client-side WASM agent enforcing rate limiting in a browser (§4.5) — neither is an internal budget choke point.
- **Verdict — NO ANCHOR.** The remediation's de facto ruling (one limiter, in S3) has no paper consequence either way.

### IP-44 — `Cybernetic.Security.valid_nonce?/1` (always-true stub)
- **Litepaper anchor** — §2.1 Security Layer (Nonce + Bloom Verification); §2.5 table ("Replay Protection: Yes (Nonce + Bloom)"); §5.1 (nonce verification in the future open spec).
- **What the paper says it's for** — "All aMCP messages are cryptographically signed and include nonces" to prevent replay and detect duplicated/tampered packets; "Bloom filters store recent nonces for rapid membership checking"; verification runs at browser/edge in Rust-compiled WASM.
- **Verdict — CONFIRMS.** Replay protection via nonce + Bloom is one of the paper's five named layers and a row in its competitive comparison table — the requirement behind the stub is published, headline-level design. The paper also validates the stub's instinct (a fast native check — the paper says Rust/WASM; the repo placeholder says Rustler NIF) while the real check sits in NonceBloom. The fail-open placeholder is faking a paper-headline security primitive; the slate's "decide this one on its own clock" advice survives the cross-check intact.

### IP-45 — `Cybernetic.Telegram.Infra.Service` (stub)
- **Litepaper anchor** — NONE for the piece. Telegram appears once in the paper, as an Astro persona surface (Astro "remembers conversations it had with you on Telegram").
- **Verdict — NO ANCHOR.** The webhook-bridge intent stands on Issue #7/#30 alone. Near-miss named: the paper does treat Telegram as a legitimate surface of the system — via the persona, not via an ingress bridge.

### IP-46 — `TestEvolution` (`lib/test_evolution.ex`, + `.bak`)
- **Litepaper anchor** — NONE.
- **Verdict — NO ANCHOR.** Unchanged: the one entry whose absence costs nothing under any ruling, now verified against the published design as well.

### IP-47 — LLMCDN's "Goldrush" branding (`Cybernetic.Capabilities.LLMCDN`)
- **Litepaper anchor** — §2.1 (Goldrush Runtime) — as a *conflicting* anchor.
- **What the paper says it's for** — In the published design, "Goldrush" names exactly one thing: the reactive stream engine. The paper contains no cache, no deduplication, no CDN concept of any kind ("cache"/"dedup": zero occurrences).
- **Verdict — CONTRADICTS.** The slate's only contradiction. Per the published design, the branding is not merely unsupported but misassigned: Issue #68's "Goldrush as LLM-CDN" repurposes the name of the paper's stream layer for an unrelated cache design that has no paper basis at all. Whatever Jay rules on the cache cluster (IP-16/IP-26), the *name* is indefensible against the paper.

---

## Paper-only elements — in the litepaper, absent from the slate and the repo

| # | Paper element | Where | Status vs repo |
|---|---|---|---|
| P-01 | **$CYB token & token-based compute economics** — token-based compute pricing, priority flows, utility models ("under active exploration but intentionally omitted" from this version); $CYB launched as a memecoin in honor of Astro, "in the future, $CYB will power Cybernetic's systems"; interactions "tracked, tokenized (internally)" (§3.4) | Abstract; §3.4; §5.4; closing note | **Never attempted.** No token, pricing, or priority-flow concept exists anywhere in the repo. |
| P-02 | **Astro** — the flagship agent: a robot-dog persona (from the 2019 quadruped) that is simultaneously live streaming, hosting Twitter Spaces, and remembering Telegram conversations — one persistent identity across surfaces | Abstract; Astro section | **Partially present.** Near-misses: Issue #21 is literally "Live Stream Relay (Astro Demo)" (IP-21) and the repo has a live TelegramAgent — Astro-adjacent surfaces exist, but no Astro: no persona, no cross-surface identity/memory. |
| P-03 | **Visual canvas / mindmap interface** — chat + tasks + notes in one semantic operating environment; nodes = agents/tools/datasets, links = streams; drag-and-drop pipeline building; rollback/versioning/explainability of configuration | §3.4; §5.2 | **Never attempted.** Near-miss: the gateway's HomeLive/LifecyclePage are status pages, not a programming canvas. Nothing in the repo lets a user build a pipeline visually. |
| P-04 | **Natural-language programming as the primary authoring model** — define distributed-agent logic "not in code, but in structured conversational prompts, visual system map workflow and SOPs," compiled into persistent agents | §1.1; §5.2 | **Never attempted.** Near-miss: SOPShim (IP-38) converts analysis into draft procedures — prompt-adjacent, but no prompt→agent compiler exists. |
| P-05 | **Agent marketplace & trust scoring** — searchable agent registry (by tag), exportable deployment templates (JSON chat/task/note graphs), optional attestation-based trust scoring, marketplace APIs | §5.3 | **Never attempted.** Near-miss: the Capabilities Registry is an internal capability registry — no sharing, templates, or trust model. (Future-tense in the paper itself: "once the protocol and runtime are battle tested.") |
| P-06 | **SDK program** — Elixir (backend/stream logic), Rust (WASM agents/validators), Python/JS (web/chat/canvas), plus a CLI for plain-language workflows and agent packaging | §5.2 | **Never attempted.** The repo has mix tasks and scripts for its own operation; no SDK in any language. |
| P-07 | **aMCP as an open protocol standard (RFC track)** — published message-level spec: event serialization, context metadata envelopes, nonce verification; "semantic durability"; complementing AMQP/XMPP/GraphQL | §5.1 | **Never attempted.** The repo's `specs/` are internal platform specs; no wire-protocol document, no envelope RFC. (IP-31/IP-39 implement fragments of what would be standardized.) |
| P-08 | **Zone-aware routing & sharding** — zone-aware health checking, self-healing around failure zones; the substance of the paper's S2 | §1.1; §3.1 | **Never attempted.** No zone concept exists in the repo; S2 does slot accounting instead (see the §3.1 divergence note). |
| P-09 | **Hallucination dampening** — a named capability of the stack in the Abstract | Abstract | **Never attempted** as such. Near-miss: the S3* audit intent (IP-27) is the repo's closest cousin — independent verification is how this repo would dampen hallucination, but nothing is framed or built as dampening. |
| P-10 | **Use case 4.1 — SIEM threat detection & adaptive defense** (.env-scan detection → policy LLM → live WASM block) | §4.1; §3.5 (Log Analyzer plugin) | **Never attempted** as a deployment. Near-misses: the Bridge's `security_anomaly` pattern (IP-04) and the plugin model are the intended parts, unassembled. |
| P-11 | **Use case 4.2 — Validator watchdog & fault-injection tracer** (blockchain validator monitoring, cross-chain sentinels for Ethereum/Solana/Avalanche) | §4.2 | **Never attempted.** Near-misses: Job Queue plugin concept; Zombie Detector (IP-11) is the generic machinery. |
| P-12 | **Use case 4.3 — Autonomous knowledge systems for teams** (feeds + style guides → drafted/translated/posted content, notes-linked) | §4.3 | **Never attempted** as a deployment. Near-miss: the repo's content layer (connectors, SemanticContainer) + S4 is the closest substrate — built for intake, never aimed at this workflow. |
| P-13 | **Use case 4.4 — Event-driven observability pipelines** (Prometheus/Grafana via AMQP bridge; condition→failover rules; LLM trend forecasting) | §4.4 | **Partially present.** Near-miss that is nearly the thing: PromEx/Telemetry supervision exists and Goldrush-style conditions are the design's own idiom — but no AMQP metrics bridge, no failover actions, no forecasting. |
| P-14 | **Use case 4.5 — Browser-powered edge agents** (prompt → WASM policy agent in the browser, local CRDT state, contextual event back to server) | §4.5 | **Never attempted.** Near-miss: the WASM validator subsystem (IP-36) is the server-side half of this idea; nothing generates or ships an agent to a browser. |
| P-15 | **Use case 4.6 — IoT sensor coordination** (wildfire-risk sensor/drone mesh, threshold rules → alerts and automated dispatch) | §4.6; §3.5 (IoT Processor) | **Never attempted.** Near-miss: none in code — the IoT Processor exists only as a paper plugin example; the repo has no sensor input path. |
| P-16 | **§5.4 ecosystem expansion** — distributed compute federations (GPU/WASM backend routing), sensor mesh gateways (AMQP/mDNS), behavioral governance engines ("why it matters," not just "what to do"), cross-chain observability, the "universal 'second brain' layer" framing | §5.4 | **Never attempted.** All future-tense in the paper itself; no repo counterpart or near-miss beyond the generic S4/routing substrate. |

**Paper-only count: 16 elements** (2 partially present: P-02 Astro, P-13 observability pipelines; 14 never attempted).

---

## Synthesis

**Verdict counts across the 47 entries:**

| Verdict | Count | Entries |
|---|---|---|
| CONFIRMS | 8 | IP-04, IP-06, IP-09, IP-20, IP-31, IP-36, IP-38, IP-44 |
| REFINES | 15 | IP-01, IP-07, IP-08, IP-10, IP-11, IP-12, IP-14, IP-15, IP-21, IP-27, IP-28, IP-32, IP-35, IP-37, IP-39 |
| CONTRADICTS | 1 | IP-47 |
| NO ANCHOR | 23 | IP-02, IP-03, IP-05, IP-13, IP-16, IP-17, IP-18, IP-19, IP-22, IP-23, IP-24, IP-25, IP-26, IP-29, IP-30, IP-33, IP-34, IP-40, IP-41, IP-42, IP-43, IP-45, IP-46 |

**What the counts mean.** The paper touches 24 of 47 entries and fully confirms only 8 — but the distribution is not random. The confirmed eight are the design's *load-bearing* intents: matches must act (IP-04), Goldrush is a real library (IP-06), matches feed the aggregator (IP-09), recursion (IP-20), causality (IP-31), WASM execution (IP-36), the SOP learning loop (IP-38), nonce+Bloom replay protection (IP-44). The 23 unanchored entries cluster in exactly two places: implementation plumbing the paper never pretends to specify (supervisors, config blocks, duplicate breakers/limiters, queue pairs) and the repo generations' own expansions (the entire content layer, the quantization cluster, deterministic caching, SharedLLM, shadow mode). In other words: **the published design anchors the ambitions and is silent on the plumbing** — which is the same shape as the slate's own conclusion that the 2025 build finished places and not loops.

**The three re-anchors that most change how Jay should rule:**

1. **IP-03 (shadow mode) — NO ANCHOR, and it was the slate's centerpiece.** Cluster 1's trust-earning discipline, the best-specified intent in the repo's own documents, has no basis in the published design, where Goldrush matches act immediately. Ruling KEEP on IP-03 is still available — but it is a decision to *improve on* the published design, not to restore it, and it should be made (and priced) as an invention, not a repair.
2. **IP-27 / IP-32 / IP-38 — the conscience cluster changes address.** The paper's §3.8 is a near-complete blueprint for the S4-analysis→SOP-revision loop (confirming IP-38 outright), and it relocates evidence-based governance into that LLM + reporting-hub loop — while §3.1's S3 has no audit role and S5 is a user prompt surface. Consequences: IP-27's tamper-evident audit chain and IP-32's numeric scorers are repo-only *mechanisms* for a paper-confirmed *function* whose published mechanism is §3.8's. A KEEP on the function does not imply a KEEP on either module's mechanism; Jay can rule the function in and the mechanisms out without contradicting the published design.
3. **IP-47 — the slate's only CONTRADICTS, and IP-11 — the quiet scope explosion.** IP-47: the paper reserves "Goldrush" for the stream engine, so the LLM-CDN branding should be retired regardless of how the cache cluster is ruled — the cheapest certain ruling on the slate. IP-11: zombie detection is a headline paper subsystem (§3.2) whose published scope is node-level split-brain defense with routing exclusion and workload re-sharding — the repo module is a narrowed, process-level shadow of it, so a KEEP "as published" is a much larger build than the existing 549 lines suggest, and a KEEP "as coded" is a smaller thing than the paper promises. Jay should know which of the two he is ruling on.

**One further note for the ruling session.** The paper itself is not a neutral spec: it is a vision document with a token attached, and its own future-tense sections (§5) plus the deferred tokenomics ("intentionally omitted") mark where it stops being engineering guidance. The cross-check treats it as what it is — the published statement of the design this repo set out to implement — which makes it the right authority for *intent* and no authority at all for *feasibility*. The slate's repo evidence remains the only record of what was actually attempted.

*Prepared 2026-11-27. The slate was not edited; no repo files were modified; nothing was committed or posted.*
