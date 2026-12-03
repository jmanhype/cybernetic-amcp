# cybernetic-amcp — Complete Component Inventory

**Repo:** jmanhype/cybernetic-amcp @ `d765602468e77bd166a487ea47df6a3c88406913` (current main)
**Date:** 2026-11-27 · **Method:** static reading of the tree at `~/workspace/amcp-merge` (application.ex, targeted greps, full reads of the Goldrush subsystem and keystone modules). Nothing was built or run. Status vocabulary: **real** = implemented and wired · **partial** = implemented but with a material gap, dead path, or overstated doc · **stub** = placeholder/shell · **dead-but-present** = real code that nothing starts or calls at runtime.

**Scale:** 223 `.ex` files under `lib/`, 242 `defmodule` occurrences (230 top-level; the rest nested, e.g. `TelemetryAlgedonic.State`, or multi-module files — `vsm/recursive/supervisor.ex` alone defines 8). 121 test `.exs` files. 11 Ecto migrations.

---

## Section 0 — Goldrush, in depth

### What Goldrush IS here, in plain language

Goldrush is the system's **reflex layer**: a complex-event-processing (CEP) / rules layer that sits on top of the internal event stream (`:telemetry`), watches for patterns in how the system is behaving (failures piling up, latency spiking, work succeeding), and converts what it sees into **algedonic signals** — Beer's pain/pleasure channel — which are delivered to System 3 control (and, at high severity, Systems 4 and 5) so the system can react to its own distress or health without waiting for a human. One naming caveat that matters: the repo declares the well-known Erlang `goldrush` library (DeadZen) as a dependency, but **no code in `lib/` ever calls it**. Everything named "Goldrush" in this repo is hand-rolled Elixir telemetry code wearing the library's name.

### The pieces (all under `lib/cybernetic/core/goldrush/` unless noted)

| Piece | File | What it does | Status |
|---|---|---|---|
| `Cybernetic.Core.Goldrush.Bridge` | `bridge.ex` (195 lines) | GenServer. Attaches `:telemetry` handlers for `[:cybernetic, :agent, :event]`, `[:cybernetic, :bus, :pressure]`, `[:cybernetic, :vsm, :signal]`, `[:cybernetic, :mcp, :tool, :invocation]`; converts events to a map envelope; matches them against 3 hard-coded patterns (`security_anomaly`, `high_latency`, `success_flow`); exposes `register_pattern/2` for runtime patterns. | **partial** — see defect note 1 |
| `Cybernetic.Core.Goldrush.Pipeline` | `pipeline.ex` (62 lines) | GenServer. Attaches to `[:cybernetic, :work, :finished]`, runs the message through a plugin chain (only `LatencyToAlgedonic` is loaded), and re-emits results as `[:cybernetic, :algedonic]` telemetry with `:pain`/`:pleasure` severity. | **partial** — chain is real, but see defect note 3 |
| `Cybernetic.Core.Goldrush.Plugins.Behaviour` | `plugins/behaviour.ex` (24 lines) | Contract for pipeline plugins: `capabilities/0`, `process/1` → `{:ok}/{:halt}/{:error}`. | **real** (contract) |
| `Cybernetic.Core.Goldrush.Plugins.LatencyToAlgedonic` | `plugins/latency_to_algedonic.ex` (38 lines) | Pure-function plugin: a `[:cybernetic, :work, :finished]` event with `duration ≥ 250 ms` → `:pain`; `≤ 40 ms` → `:pleasure`; otherwise passes through. | **real** |
| `Cybernetic.Core.Goldrush.Plugins.TelemetryAlgedonic` | `plugins/telemetry_algedonic.ex` (465 lines) | The heavyweight piece. GenServer implementing `Cybernetic.Core.Plugins.Behaviour` (the *core* plugin behaviour — `init_plugin/activate/deactivate/info` — not the Goldrush one). Keeps a 60-second sliding window of events with success/failure/latency metrics; success rate `< 0.30` → pain (severity `:mild/:moderate/:severe/:critical` at 0.3/0.2/0.1), `> 0.95` → pleasure (`:mild/:moderate/:high/:euphoric`). On trigger it (a) publishes the signal over AMQP on the canonical `cyb.commands` exchange with `sN.algedonic.*` routing keys (critical pain → S5, severe → S3, rest → S4; euphoric/high pleasure → S5/S4), (b) emits `[:goldrush, :algedonic, :pain\|:pleasure]` telemetry, and (c) since coupling #3, reports in-process to `Cybernetic.VSM.System3.ControlSupervisor.report_algedonic/3` with the shared intensity scale (`:critical/:euphoric → 0.95`, `:severe/:high → 0.85`, `:moderate → 0.75`, else 0.5; source `:goldrush_telemetry`). Also exposes `algedonic_routing_key/3`, the canonical-key builder. | **partial** — output side real; see defect notes 2 and 4 |
| `Cybernetic.Goldrush.Engine` | `elixir/engine.ex` (3 lines) | Empty module (`@moduledoc false`). | **stub** |
| `Cybernetic.Goldrush.Telemetry.Collector` | `telemetry/collector.ex` (3 lines) | Empty module (`@moduledoc false`). | **stub** |
| `goldrush` + `goldrush_elixir` deps | `mix.exs:53-57`, `mix.lock` | DeadZen goldrush git deps, pinned to SHAs `57e71f2…` / `1d39c73…`. | **dead-but-present** — declared, never called from `lib/` (no `:gl`, `:grex`, or GoldrushEx usage anywhere) |
| `:goldrush` config | `config/runtime.exs:115-119` | `event_buffer_size: 1000, flush_interval: 100, enable_telemetry: true`. | **dead-but-present** — no module reads this config |
| Goldrush hook in `CentralAggregator` | `lib/cybernetic/core/aggregator/central_aggregator.ex` | The fact bus attaches a handler named `{CentralAggregator, :goldrush}` to `[:cybernetic, :goldrush, :match]` (plus the work events below). | **dead-but-present hook** — nothing in `lib/` emits `[:cybernetic, :goldrush, :match]`; only the aggregator's own test does |

### Where it sits in the supervision tree

Goldrush is started **unconditionally** (no config gate) by `Cybernetic.Application`, as three consecutive root children, after the edge circuit breaker and before the Central Aggregator (positions 21–23 of the 45-child full tree, §1.1):

1. `{Cybernetic.Core.Goldrush.Plugins.TelemetryAlgedonic, []}`
2. `Cybernetic.Core.Goldrush.Bridge`
3. `Cybernetic.Core.Goldrush.Pipeline`

Root strategy is `:one_for_one`, so each restarts independently.

### Events consumed / produced

| Direction | Event | Producer → Consumer reality |
|---|---|---|
| In (Bridge) | `[:cybernetic, :agent, :event]`, `[:cybernetic, :bus, :pressure]`, `[:cybernetic, :vsm, :signal]`, `[:cybernetic, :mcp, :tool, :invocation]` | Bridge attaches with exact names — these handlers can fire. |
| In (Pipeline) | `[:cybernetic, :work, :finished]` | **No producer exists in `lib/`.** The only emitters in the repo are the `cyb.probe` mix task and tests. |
| In (TelemetryAlgedonic) | `[:cybernetic, :*]`, `[:amqp, :message, :*]`, `[:vsm, :*, :*]`, `[:telegram, :*, :*]` | See defect note 2 — as written, effectively nothing arrives. |
| Out (Pipeline) | `[:cybernetic, :algedonic]` telemetry | Consumed in-repo only by `cyb.probe`. |
| Out (TelemetryAlgedonic) | AMQP `s3.algedonic.pain.severe`, `s5.algedonic.pain.critical`, `s4.algedonic.pain`, `s4/s5.algedonic.pleasure[.high/.euphoric]` on `cyb.commands` | Real publish calls via `Cybernetic.Core.Transport.AMQP.Publisher`. The S3 copies land on `cyb.s3.control` → `ControlSupervisor.process_vsm_message/2`, which recognises algedonic payloads and re-reports them through `report_algedonic/3` (source `:goldrush_telemetry`). S4 copies land on `cyb.s4.llm` → S4's MessageHandler, which forwards to `report_algedonic/3` on the same shared scale. S5's MessageHandler has **no algedonic-specific clause** (generic operation dispatch, `{:error, :unknown_operation}` fallback). |
| Out (TelemetryAlgedonic) | In-process `ControlSupervisor.report_algedonic/3` | The coupling-#3 closure: fires in every deployment mode, AMQP or not. S3 processes pain above 0.7 and auto-intervenes above 0.8. |
| Out (TelemetryAlgedonic) | `[:goldrush, :algedonic, :pain\|:pleasure]` telemetry | Observed in-repo only by tests (`test/integration/vsm_path_test.exs`). |
| Out (Bridge) | `{:algedonic_signal, signal}` cast → TelemetryAlgedonic | Never sent in practice — see defect note 1. |

### Defect notes (static evidence)

1. **Bridge pattern actions never run.** `Bridge.process_event/2` filters the pattern map and returns the *count* of matches; the patterns' `:action` functions (the only callers of `emit_algedonic_signal/3`) are never invoked anywhere in the file. So the Bridge is today a supervised event counter with three inert rules. Compounding it: if an action ever did fire, its `GenServer.cast(TelemetryAlgedonic, {:algedonic_signal, signal})` has **no matching `handle_cast` clause** in TelemetryAlgedonic (its only clause is `{:telemetry_event, …}`) and would crash that GenServer.
2. **TelemetryAlgedonic's telemetry attach uses wildcard atoms.** `:telemetry.attach_many` is given event names containing `:*` segments (e.g. `[:amqp, :message, :*]`). `:telemetry` matches event names exactly — a handler attached to `[:amqp, :message, :*]` fires only for an event literally named that, never for `[:amqp, :message, :processed]`. Its metrics logic, however, counts exactly those real names (`:processed` → success, `:error`/`:replay` → failure). As written, the sliding-window metrics can only move if some other code casts `{:telemetry_event, …}` to it directly — and nothing does. The plugin's elaborate output machinery is therefore fed by an input side that appears inert. (This also means the coupling-#3 in-process report, while real code, is gated behind triggers that current traffic cannot reach through this path; S4's MessageHandler remains a live algedonic producer into the same entry point.)
3. **The Pipeline's input event has no in-app producer.** `[:cybernetic, :work, :finished]` is emitted nowhere in `lib/` — only by `Mix.Tasks.Cyb.Probe` (which attaches to `[:cybernetic, :algedonic]`, fires synthetic work events, and checks the result — the probe is effectively the Pipeline's only driver) and by tests.
4. **No transition gating on emission.** `check_algedonic_triggers/1` runs on every event and re-emits the pain/pleasure signal every time the window sits in a trigger zone; only the *log line* is gated on state change. If the input side were live, S3 would receive a signal per event, not per transition.

### Shadow mode (Issue #8/#31) — verdict: not implemented

"Shadow mode" appears **nowhere in `lib/`** (the only `shadow` hits are CSS `box-shadow` in the gateway's home LiveView). The concept lives only in planning docs: `docs/roadmap.csv` specifies "GoldRush Rules (Shadow Mode) — Rules: `burst_traffic`, `refusal_spike`, `cost_anomaly`. DoD: FP/FN stats recorded; no mutations", status **To Do** (also `docs/ROADMAP.md`, `docs/ROADMAP_KANBAN.md`; the 2026-11-23 audit rated #8/#31 PARTIAL with "shadow-rule specifics not assessed"). None of the three named rules exists as code; there is no shadow/active toggle, no false-positive/false-negative accounting, and no evaluate-but-don't-act mode. What exists instead is adjacent but different: the Bridge's three hard-coded patterns (whose actions don't run — note 1) and TelemetryAlgedonic, which is **always active**, the opposite of shadow mode.

### CEP → workflow hooks (Issue #15/#38) — verdict: not wired to Goldrush; a real engine exists elsewhere, unbooted

The roadmap DoD for #15/#38 is a `Workflow.run(playbook, ctx)` behaviour with a Shadow→Active toggle. No such behaviour, no playbook, and no Goldrush→workflow hook exists. What does exist is a separate, genuinely implemented CEP engine that nobody boots: **`Cybernetic.Intelligence.CEP.WorkflowHooks`** (`lib/cybernetic/intelligence/cep/workflow_hooks.ex`, 642 lines) — a GenServer offering pattern matching (field/nested conditions), count/rate thresholds over time windows with bounded memory, and actions `{:workflow, name} | {:notify, target} | {:log, level} | {:mfa, …}` guarded by an MFA whitelist. But it is supervised only by `Cybernetic.Intelligence.Supervisor`, which `Cybernetic.Application` never starts (§1.9), and nothing in the running system calls its `process_event/1`. The `{:workflow, name}` action is a dispatch label — there is no integration from it into S5's SOPEngine. Status: **real code, dead-but-present at runtime; the Issue #15 design as specified is unimplemented.**

### Goldrush test coverage

One file: `test/cybernetic/core/goldrush/smoke_test.exs` (alias `cyb.test.gr` in mix.exs). It is a smoke test in the weakest sense — it emits work events and asserts `true` ("passes if no errors occur"); it never asserts that an algedonic signal was emitted. Related coverage lives outside the folder: `test/cybernetic/core/aggregator/central_aggregator_test.exs`, `test/integration/vsm_path_test.exs` (observes `[:goldrush, :algedonic, _]`), `test/cybernetic/vsm/system3/process_vsm_message_test.exs`.

---

## Section 1 — The whole system, every piece

### 1.1 The application supervision tree (the skeleton)

`Cybernetic.Application` (`lib/cybernetic/application.ex`), root supervisor `Cybernetic.Supervisor`, `:one_for_one`, max 10 restarts / 60 s. The **full tree** (non-test env, AMQP enabled, health + telemetry on, Craft/Magg gates off) has **45 top-level children**, in start order:

| # | Child | Notes |
|---|---|---|
| 1 | `Cybernetic.Repo` | Ecto/Postgres (skipped in test env) |
| 2 | `{Oban, …}` | Background jobs (skipped in test env) |
| 3 | `Cybernetic.PromEx` | Metrics (skipped in test env) |
| 4 | `{Phoenix.PubSub, Cybernetic.PubSub}` | Event broadcast (SSE) |
| 5 | `Cybernetic.Edge.Gateway.SSESupervisor` | Owns SSE connection-tracking ETS |
| 6 | `{Cluster.Supervisor, Cybernetic.ClusterSupervisor}` | libcluster (skipped in test env) |
| 7 | `Cybernetic.Edge.Gateway.Endpoint` | Phoenix endpoint |
| 8 | `{Cybernetic.Integrations.OhMyOpencode.MCPProvider, transport: :streamable_http}` | Anubis MCP server, mounted at `/mcp` |
| 9 | `Cybernetic.Core.Security.NonceBloom` | Replay protection |
| 10 | `Cybernetic.Core.CRDT.Graph` | CRDT graph |
| 11 | `Cybernetic.Core.CRDT.ContextGraph` | Semantic triples |
| 12 | `Cybernetic.Transport.AMQP.Connection` | Real connection manager (see §1.4) |
| 13 | `{Cybernetic.Core.Transport.AMQP.Topology, []}` | Declares exchanges/queues/bindings |
| 14 | `Cybernetic.Core.Transport.AMQP.Publisher` | Publisher (confirms, causal headers) |
| 15 | `{Cybernetic.Core.Transport.AMQP.PublisherPool, []}` | Pooled/batch publisher |
| 16 | `{Cybernetic.Core.CRDT.Cache, []}` | CRDT operation cache |
| 17 | `{Cybernetic.Telemetry.BatchedCollector, []}` | Batched telemetry |
| 18 | `Cybernetic.Core.MCP.Hermes.Registry` | The MCP tool registry |
| — | `Cybernetic.Core.MCP.CraftBridge` | **Gate:** `config :cybernetic, :craft_mcp, enabled:` (on in current config) |
| — | `Cybernetic.MCP.MAGGAdapter` | **Gate:** `config :cybernetic, :magg, enabled:` (on in current config) |
| 19 | `{Registry, Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry}` | Breaker process registry |
| 20 | `{Cybernetic.Core.Resilience.AdaptiveCircuitBreaker, name: :edge_gateway}` | Edge breaker (records since coupling #10) |
| 21 | `{Cybernetic.Core.Goldrush.Plugins.TelemetryAlgedonic, []}` | §0 |
| 22 | `Cybernetic.Core.Goldrush.Bridge` | §0 |
| 23 | `Cybernetic.Core.Goldrush.Pipeline` | §0 |
| 24 | `{Cybernetic.Core.Aggregator.CentralAggregator, []}` | Fact bus (comment: "must be before S4 Bridge") |
| 25 | `{Cybernetic.VSM.System5.SOPEngine, []}` | Started here *and* referenced by S5 Policy (see §1.3) |
| 26 | `{Cybernetic.VSM.System5.PolicyIntelligence, []}` | S5 intelligence engine |
| 27 | `Cybernetic.VSM.System4.LLMBridge` | Episode→LLM bridge |
| 28 | `{Cybernetic.VSM.System4.Service, []}` | Multi-provider intelligence service |
| 29 | `{Cybernetic.VSM.System4.AMQPConsumer, []}` | **AMQP-gated.** Consumes `cyb.s4.llm` |
| 30–33 | `{Cybernetic.VSM.AMQPConsumer, …}` ×4 | **AMQP-gated.** Shared consumer for `cyb.s1.ops` / `cyb.s2.coord` / `cyb.s3.control` / `cyb.s5.policy` |
| 34 | `{Cybernetic.VSM.System4.Memory, []}` | Conversation memory |
| 35 | `{Cybernetic.VSM.System3.RateLimiter, []}` | Budget/rate choke point |
| 36 | `{Cybernetic.Security.JWKSCache, []}` | Must precede AuthManager |
| 37 | `{Cybernetic.Security.AuthManager, []}` | MCP/tool auth |
| 38 | `Cybernetic.VSM.Supervisor` | S5→S1 subtree (§1.3) |
| 39 | `{Cybernetic.Intelligence.HNSW.Index, …}` | Shared vector index (dims from `:embeddings` config; m=16, ef=200) |
| 40 | `Cybernetic.Content.Supervisor` | Content subtree (§1.7) |
| 41 | `Cybernetic.Capabilities.Supervisor` | Capabilities subtree (§1.6) |
| 42 | `Cybernetic.VSM.System3.ControlSupervisor` | S3 audit/health/compliance; algedonic owner |
| 43 | `Cybernetic.Health.Supervisor` | Gate: `:enable_health_monitoring` (default on) |
| 44 | `Cybernetic.Core.Resilience.CircuitBreakerAlerts` | Gate: same as above |
| 45 | `Cybernetic.Telemetry.Supervisor` | Gate: `:enable_telemetry` (default on) |

In `:minimal_test_mode` only 7 children start: PubSub, NonceBloom, JWKSCache, AuthManager, Hermes Registry, `Cybernetic.Integrations.Registry` (a plain Registry), S3 RateLimiter. After boot, a fire-and-forget task blocks on `Hermes.Registry.await_ready(2_000)`.

Sub-trees: **VSM.Supervisor** (`:rest_for_one`, start order S5 Policy → S4 Intelligence → S3 Control → S2 Coordinator → S1 Operational, all `:permanent`). **S1 Operational** supervises a `DynamicSupervisor` (`…System1.AgentSupervisor`) and `TelegramAgent`. **Content.Supervisor**: SemanticContainer, CBCP, IngestPipeline (§1.7). **Capabilities.Supervisor**: Registry, ToolProjection, Planner.Collaboration, Execution.Handoff, LLMCDN (§1.6). **Health.Supervisor**: Monitor, Collector, WebSocket. **Telemetry.Supervisor**: Prometheus, Dashboard.

Supervisors that exist but are **never started** by the application: `Cybernetic.Intelligence.Supervisor`, `Cybernetic.Integrations.Supervisor`, `Cybernetic.Storage.Supervisor`, `Cybernetic.VSM.Recursive.Supervisor` — everything under them is dead-but-present at runtime (§1.9).

### 1.2 Top-level / platform (9 files in `lib/cybernetic/` + root)

| Module | Function | Status |
|---|---|---|
| `Cybernetic` | Top-level module; moduledoc frames the system ("Reactive Stream Engine (Goldrush)" among its claims) | real (doc-level) |
| `Cybernetic.Application` | Boots the runtime; prod config validation (JWT_SECRET ≥32, SECRET_KEY_BASE ≥64, salt ≥16, HMAC required) | real |
| `Cybernetic.Repo` | Ecto Repo | real |
| `Cybernetic.Release` | Release tasks (migrations/seeds) | real |
| `Cybernetic.PromEx` | PromEx Prometheus metrics config | real |
| `Cybernetic.Config` | Centralized configuration management | partial |
| `Cybernetic.Validation` | Input validation utilities | real |
| `Cybernetic.Plugin` | Behaviour for domain pluggable handlers | real (contract) |
| `Cybernetic.Plugin.Registry` | Plugin registry (process) | partial |
| `TestEvolution` (`lib/test_evolution.ex`, + `.bak`) | "Refactored module for idiomatic Elixir patterns" — leftover experiment sitting in `lib/` | dead-but-present |

### 1.3 VSM systems (27 files)

**System 1 — Operations** (`vsm/system1/`, 3 files)

| Module | Function | Status |
|---|---|---|
| `…System1.Operational` | S1 supervisor: AgentSupervisor (DynamicSupervisor) + TelegramAgent | real |
| `…System1.Agents.TelegramAgent` | Telegram bot agent; routes complex queries to S4 via AMQP (moved under S1 in coupling #7; registered name unchanged) | real |
| `…System1.MessageHandler` | Handles `cyb.s1.ops` deliveries; also an algedonic producer (error bursts → S3) | real |

**System 2 — Coordination** (`vsm/system2/`, 2 files)

| Module | Function | Status |
|---|---|---|
| `…System2.Coordinator` | Slot-accounting coordination engine (real grants/releases since 2026-11-24) | real |
| `…System2.MessageHandler` | Coordination message handling for `cyb.s2.coord` | real |

**System 3 — Control** (`vsm/system3/`, 4 files)

| Module | Function | Status |
|---|---|---|
| `…System3.Control` | In-VSM-supervisor S3: resource mgmt, policy hooks, algedonic signals (distinct from ControlSupervisor) | partial |
| `…System3.ControlSupervisor` | Root-tree S3: health probes of real processes, intervention/`restart_component`, `process_vsm_message/2` dispatch for `cyb.s3.control`, and **the** algedonic entry point `report_algedonic/3` (processes pain > 0.7, auto-intervenes > 0.8) | **partial** — control path real; **audit getters are still constants**: `get_s1_operation_count → 1000`, `get_s1_success_rate → 0.98`, `audit_policy_compliance → %{compliant: true, violations: []}` (control_supervisor.ex:1292-1295) |
| `…System3.RateLimiter` | Token-bucket budget/rate limiter; the single choke point Router, gateway plug, and Telegram key into | real |
| `…System3.MessageHandler` | Control/monitoring message handling | real |

**System 4 — Intelligence** (`vsm/system4/`, 9 + 8 pipeline-step + 6 provider + 1 llm files = 24 files)

| Module | Function | Status |
|---|---|---|
| `…System4.Intelligence` | S4 process inside VSM.Supervisor: LLM reasoning, scenario simulation, MCP tool calls | real |
| `…System4.Service` | Multi-provider intelligence service; classification + routing of episodes | real |
| `…System4.Router` | Provider-chain selection (capability/cost/health/breaker); budget check delegates to S3 RateLimiter — the single inference choke point since couplings #1–#2 | real |
| `…System4.LLMBridge` | Bridges CentralAggregator episodes to LLM analysis; routes through Router (coupling #1) | real |
| `…System4.AMQPConsumer` | Consumes `cyb.s4.llm`; dispatches to MessageHandler | real |
| `…System4.MessageHandler` | Intelligence/analytics handling; algedonic pain/pleasure handling that forwards into `ControlSupervisor.report_algedonic/3` on the shared intensity scale | real |
| `…System4.Memory` | Conversation/episode memory for S4 | real |
| `…System4.Episode` | Episode data structure | real |
| `…System4.LLMProvider` | Behaviour for LLM providers | real (contract) |
| `…Providers.Ollama / OpenAI / Anthropic / Together` | Per-vendor provider implementations | real |
| `…Providers.ReqLLMProvider` | Unified provider over the ReqLLM pipeline | real |
| `…Providers.Null` | No-op provider (echoes placeholders) for tests/dev | partial (by design) |
| `…System4.LLM.Pipeline` | Req-style pipeline for LLM operations | real |
| `…LLM.Pipeline.Steps.{ContextInit, PromptTemplate, Redactor, Guardrails, Router, Invoke, Postprocess, Accounting}` | Pipeline steps: context init, templating, PII redaction, policy guardrails, provider/model selection, the sole `req_llm` invocation step, post-processing, usage/cost accounting telemetry | real |

**System 5 — Policy** (`vsm/system5/`, 5 files)

| Module | Function | Status |
|---|---|---|
| `…System5.Policy` | S5 process inside VSM.Supervisor: identity/goal setting, policy store | real |
| `…System5.PolicyIntelligence` | Policy intelligence engine (412 lines); routes inference through Router since coupling #1 | real |
| `…System5.SOPEngine` | Append-only SOP registry + executor (137 lines); started at root (#25) so S4 can reach it | partial — registry real; step-execution depth limited (no `run_steps` entry point found) |
| `…System5.SOPShim` | Shim integrating S4 analysis results with the SOP engine | partial |
| `…System5.MessageHandler` | Handles `cyb.s5.policy` deliveries; generic operation dispatch, no algedonic-specific clause | real |

**VSM plumbing** (`vsm/`, 2 files + recursive)

| Module | Function | Status |
|---|---|---|
| `Cybernetic.VSM.Supervisor` | Root VSM supervisor, S5→S1, `:rest_for_one` | real |
| `Cybernetic.VSM.AMQPConsumer` | Shared parameterized consumer; one instance per canonical queue (S1/S2/S3/S5), dispatches to each system's handler (S3 → `ControlSupervisor.process_vsm_message/2`) | real |
| `Cybernetic.VSM.Recursive.{Supervisor, ChildVSM, MiniS1..MiniS5, ResourceGovernor}` | Recursive child-VSM spawning with resource quotas (8 modules in one file) | dead-but-present — supervisor never started, only self-references |

### 1.4 Transport (13 files)

Canonical addressing (coupling #6): topic keys `sN.<channel>` on the `cyb.commands` exchange; `Cybernetic.Core.Transport.AMQP.Topology` is the **single declaration site**. Queues declared: `cyb.s1.ops` ← `s1.#`, `cyb.s2.coord` ← `s2.#`, `cyb.s3.control` ← `s3.#`, `cyb.s4.llm` ← `s4.#`, `cyb.s5.policy` ← `s5.#` (all with `x-dead-letter-exchange: vsm.dlx`), plus `mcp.requests`/`mcp.responses` on the `cyb.mcp.tools` exchange (declared; no consumers — leftover of the pre-Anubis design), `cyb.telemetry.q`, `cyb.events.retry` (TTL, dead-letters to `cyb.events`), `cyb.events.failed`.

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Transport.Behaviour` | Transport contract + `current_transport/0` (raises a clear error on a wrong-shaped config value since coupling #8) | real |
| `Cybernetic.Transport.InMemory` | In-process transport for tests; routes directly to VSM GenServers | real |
| `Cybernetic.Transport.AMQP` | AMQP implementation of the Behaviour over the publisher below | real |
| `Cybernetic.Transport.AMQP.Connection` | The real connection manager (reconnect, channel pool) | real |
| `Cybernetic.Core.Transport.AMQP.Connection` | Two-function alias delegating to the above, kept for backward compatibility | real (shim) |
| `Cybernetic.Core.Transport.AMQP.Topology` | Declares all exchanges/queues/bindings (above) | real |
| `Cybernetic.Core.Transport.AMQP.Publisher` | Publisher with confirms, durability, causal headers; returns `{:error, :publisher_not_available}` when down | real |
| `Cybernetic.Core.Transport.AMQP.PublisherPool` | Pooled/batching publisher | real |
| `Cybernetic.Transport.AMQP.Causality` | Lamport/vector-clock causal headers | partial |
| `Cybernetic.Core.Transport.AMQP.Tracing` | OpenTelemetry instrumentation for AMQP | partial |
| `Cybernetic.Core.Transport.RetryHelper` | Centralized retry with poison routing + telemetry | real |
| `Cybernetic.Transport.Backpressure` | GenStage-based flow control | partial |
| `Cybernetic.Transport.CircuitBreaker` | A second, transport-local circuit breaker (150 lines) alongside the adaptive one in Core.Resilience | partial |
| `Cybernetic.Transport.Message` | Message normalization utilities | real |

Config shape: bare module under `config :cybernetic, :transport` (config.exs); test env pins InMemory via test.exs (runtime.exs no longer overrides it).

### 1.5 MCP layer (8 files + 3 tool files)

Two disjoint surfaces, per the 2026-11-27 census: the **internal Hermes registry** (in-process tool invocation) and the **served `/mcp` catalog** (Anubis, for external clients). Zero tool-name overlap between them.

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Core.MCP.Hermes.Registry` | The repo's own tool registry (a namesake of the old Hermes library — zero library dependency): registration, ETS storage, `invoke_tool/3` returning real results, `:ready` event, `await_ready/1`. **5 builtins:** `vsm_query`, `crdt_merge`, `crdt_query`, `telemetry_emit`, `send_telegram` (all made real 2026-11-27) | real |
| `Cybernetic.Core.MCP.Handler` | Routes MCP protocol messages to the registry; the live internal invocation path | real |
| `Cybernetic.Core.MCP.Server` | Quarantined compatibility shim: registers nothing (its old capture-handler registration was removed under coupling #9 because it could never dispatch and would have shadowed builtins); `handle_tool/3` delegates to `Registry.invoke_tool/3` | partial (deliberately inert) |
| `Cybernetic.Integrations.OhMyOpencode.MCPProvider` | Anubis 2.2.0 server (since the 2026-11-27 migration) exposing the served catalog at `/mcp` over streamable HTTP, behind OIDC + per-tool auth + S3 rate limiting. **8 tools:** `code_analysis.analyze`, `code_analysis.generate`, `code_analysis.refactor`, `code_analysis.security_scan`, `database.query`, `database.schema`, `database.transaction`, `database.analyze` (compile-time `@tool_specs`, `x-cybernetic-*` annotations) | real |
| `Cybernetic.MCP.Tool` | Behaviour definition for MCP tools | real (contract) |
| `Cybernetic.MCP.Tools.CodeAnalysisTool` / `DatabaseTool` | Implementations behind the served catalog's tool families | real |
| `Cybernetic.Core.MCP.CraftBridge` + `Cybernetic.Core.MCP.CraftClient` | Bridge + purpose-built stdio JSON-RPC client registering the external Craft Anything server's **115 tools** into the Hermes registry as `craft_*` (with `--deep` + native/browser toolsets); re-registers on registry `:ready`; degrades gracefully (app still boots) if the binary is missing. Gate: `:craft_mcp` | real |
| `Cybernetic.MCP.MAGGAdapter` + `Cybernetic.Core.MCP.MaggClient` | Bridge + stdio JSON-RPC client for the Magg meta-MCP aggregator sidecar (Python/FastMCP, separate process); registers its **16 tools** as `magg_*`; restart-heals. Gate: `:magg` | real |
| `Cybernetic.Capabilities.ToolProjection` | One-way Hermes→Capabilities mirror (§1.6) — listed here because it is the coupling-#9 bridge between the two registry worlds | real |

### 1.6 Capabilities (7 files)

Supervised by `Cybernetic.Capabilities.Supervisor`: Registry, ToolProjection, Planner.Collaboration, Execution.Handoff, LLMCDN.

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Capabilities.Registry` | Capability registry: register/discover (incl. semantic discovery over real embeddings since couplings #4–#5), and **`replace/2`** — the atomic single-transition swap added for the resync-race fix | real |
| `Cybernetic.Capabilities.ToolProjection` | Mirrors Hermes tools into the Capabilities registry (boot catch-up + live events + resync/prune on registry `:ready`); one-way only, never overwrites a manual capability, embedding failure projects without a vector | real |
| `Cybernetic.Capabilities.Planner.Collaboration` | Collaborative planning over AMQP topic routing | partial |
| `Cybernetic.Capabilities.Execution.Handoff` | Execution handoff protocol between VSM systems | partial |
| `Cybernetic.Capabilities.LLMCDN` | LLM response cache/dedup; delegates embedding work to the shared Embeddings module (coupling #4 mop-up). Its "Goldrush" branding is moduledoc-only — no Goldrush code path | real |
| `Cybernetic.Capabilities.Validation` | Shared validation utilities for the layer | real |
| `Cybernetic.Capabilities.Supervisor` | Layer supervisor | real |

### 1.7 Content (12 files)

Supervised by `Cybernetic.Content.Supervisor` (started at root #40 — it was implemented but never started before the 2026-11-23 audit): SemanticContainer (hnsw_index wired to the shared HNSW Index, 1536-dim default, 100 MB content cap), CBCP (10 GB default quota, hourly cleanup), IngestPipeline (10 concurrent, 60 s timeout).

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Content.Connectors.Connector` | Behaviour for CMS connectors | real (contract) |
| `…Connectors.WordPress` | WordPress REST API | real |
| `…Connectors.Drupal` | Drupal JSON:API | real |
| `…Connectors.Ghost` | Ghost Content API | real |
| `…Connectors.Sanity` | Sanity GROQ API | real |
| `…Connectors.Strapi` | Strapi REST API | real |
| `…Connectors.Contentful` | Contentful Content Delivery API | real |
| `…Connectors.GoogleDrive` | Google Drive API v3 | real |
| `Cybernetic.Content.Pipeline.Ingest` | Ingest pipeline (791 lines): SSRF-pinned fetch, size caps, normalize → semantic containers. Its moduledoc claims S3 fetch, entity extraction, Oban queueing, retry/backoff that are not all implemented | partial (doc overstates) |
| `Cybernetic.Content.SemanticContainer` | Content-addressable storage with embeddings + capability/policy refs; persists through `Cybernetic.Storage` with the canonical `(tenant_id, path, content)` argument order (fixed 2026-11-27 — before that, every create failed `:invalid_tenant`) | real |
| `Cybernetic.Content.Buckets.CBCP` | Content Bucket Control Protocol: bucket quotas/lifecycle | real |
| `Cybernetic.Content.Supervisor` | Layer supervisor + health check | real |

Known content-layer gap (from the audit record, code-confirmed at the time): incremental sync is partial — Contentful discards `nextSyncUrl`, Drive discards `startPageToken`, so syncs are full refetches wearing an incremental interface.

### 1.8 Edge gateway (16 files) + WASM (7 files)

`Cybernetic.Edge.Gateway.Endpoint` (TLS 1.3, CORS, telemetry) and `Router`: `/v1` API scopes, `/telegram` webhook scope, `/mcp` forward to the Anubis provider, `/metrics`, LiveView home at `/`.

| Module | Function | Status |
|---|---|---|
| `…Gateway.Endpoint` / `…Gateway.Router` | Phoenix endpoint + routing with security/multi-tenancy pipelines | real |
| `…Gateway.Plugs.OIDC` | OIDC authentication plug | real |
| `…Gateway.Plugs.RateLimiter` | Rate limiting backed by S3 RateLimiter | real |
| `…Gateway.Plugs.CircuitBreaker` | Edge protection over the `:edge_gateway` AdaptiveCircuitBreaker; records outcomes on response (5xx = failure) since coupling #10 | real |
| `…Gateway.Plugs.TenantIsolation` | Per-tenant request isolation | real |
| `…Gateway.Plugs.RequestId` | Request ID assignment | real |
| `…Gateway.Controllers.GenerateController` | `/v1/generate` → routes to S4 intelligence | real |
| `…Gateway.Controllers.TelegramController` | Telegram webhook ingress → Oban TelegramDispatcher | real |
| `…Gateway.Controllers.EventsController` | SSE streaming of VSM updates | real |
| `…Gateway.Controllers.HealthController` / `MetricsController` | Health endpoints / Prometheus metrics endpoint | real |
| `…Gateway.SSESupervisor` | Supervises SSE support processes; owns the connection-tracking ETS table | real |
| `…Gateway.HomeLive` / `LifecyclePage` / `Views.LayoutView` | LiveView landing/lifecycle pages + layout | partial |

**WASM validators** (`edge/wasm/`): two competing contracts (`Cybernetic.Edge.WASM.Behaviour` and `Cybernetic.Edge.WASM.Behaviours.Validator`), a facade (`Validator`, 57 lines) that picks an implementation at compile time — PortImpl if a wasmtime CLI is available, else WasmexImpl, else NoopImpl — plus `ValidatorHost` (86 lines, per-instance store), `Validator.PortImpl` (215 lines, external wasmtime via Port), `Validator.WasmexImpl` (182 lines), `Validator.NoopImpl` (8 lines, always-pass). A `native/validator-runtime` directory exists at repo root. The facade is **stateless and not started** (application.ex notes "use `Validator.load/2` where needed"). Status: **partial** — real implementations exist, but which one runs is environment-dependent and no supervised host consumes them in the tree.

### 1.9 Intelligence extras (13 files) — the unbooted layer

`Cybernetic.Intelligence.Supervisor` would start WorkflowHooks, the Zombie Detector, and the Policy pipeline — but **the application never starts this supervisor**, so everything below is dead-but-present at runtime unless started manually.

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Intelligence.Embeddings` | **Exception — real and central:** the single embedding DP for the whole system (Ollama `nomic-embed-text` 768d default, OpenAI 1536d configurable; errors propagate, no pseudo fallback). It lives in this folder but is called directly, not via the supervisor | real |
| `Cybernetic.Intelligence.HNSW.Index` | **Exception — real and started** (root child #39): HNSW ANN index wired into SemanticContainer and Capabilities discovery | real |
| `Cybernetic.Intelligence.CEP.WorkflowHooks` | CEP engine: pattern + threshold + window → workflow/notify/log/MFA actions (§0) | dead-but-present |
| `Cybernetic.Intelligence.Zombie.Detector` | Process heartbeat monitoring / zombie detection & drain | dead-but-present |
| `Cybernetic.Intelligence.Policy.DSL` | Policy definition language for access control/business rules | dead-but-present |
| `Cybernetic.Intelligence.Policy.Pipeline` | Policy lifecycle: compile → deploy → evaluate | dead-but-present |
| `Cybernetic.Intelligence.Policy.Runtime` | Policy evaluation runtime | dead-but-present |
| `Cybernetic.Intelligence.CRDT.BeliefSet` | Delta-state CRDT for belief propagation; integrations explicitly note they use plain maps "instead of BeliefSet GenServer for simplicity" | dead-but-present |
| `Cybernetic.Intelligence.Cache.DeterministicCache` | Content-addressable cache with Bloom existence checks; SharedLLM router notes it is "reserved for future cross-platform sharing" and not used directly | dead-but-present |
| `Cybernetic.Intelligence.Vectors.PQ` / `VQ` / `Quantizer` | Product/vector quantization for embedding compression; referenced only by their own docs/examples (the issues behind them, #17/#40, had no production consumer) | dead-but-present |
| `Cybernetic.Intelligence.Utils` | Shared utilities for the layer | partial |
| `Cybernetic.Intelligence.Supervisor` | Layer supervisor | dead-but-present (never started) |

### 1.10 Core / shared (20 files)

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Core.CRDT.Graph` | CRDT distributed graph (GraphQueries bridges onto it for the `crdt_query` tool) | real |
| `Cybernetic.Core.CRDT.ContextGraph` | Delta-CRDT semantic triple graph with causal metadata | real |
| `Cybernetic.Core.CRDT.GraphQueries` | Graph query validator/executor | real |
| `Cybernetic.Core.CRDT.Cache` | LRU+TTL cache for CRDT operations | real |
| `Cybernetic.Core.Aggregator.CentralAggregator` | The "fact bus": ETS rolling 60 s window over telemetry (incl. the dead Goldrush-match hook, §0), emits `[:cybernetic, :aggregator, :facts]` every 5 s. Its moduledoc also promises `[:cybernetic, :aggregator, :episode]` emission — the emit path only sends `:facts` | partial |
| `Cybernetic.Core.Aggregator.Behaviour` | Contract for fact aggregators (CentralAggregator does not declare it) | partial (contract) |
| `Cybernetic.Core.Resilience.AdaptiveCircuitBreaker` | Adaptive breaker (573 lines) with threshold adjustment; the `:edge_gateway` instance is started at root and wired to the gateway plug + alerts | real |
| `Cybernetic.Core.Resilience.CircuitBreakerAlerts` | Alerts on breaker state changes/health degradation → into S3 | real |
| `Cybernetic.Core.Security.NonceBloom` | Nonce generation + Bloom-filter replay protection for AMQP messages | real |
| `Cybernetic.Core.Security.RateLimiter` | A second token-bucket limiter (core/security) alongside S3's — S3's is the wired choke point | partial |
| `Cybernetic.Security` (`core/security/security.ex`) | "Nonce + Bloom verification (Rustler NIF placeholder)" — 6 lines; `valid_nonce?/1` **always returns `true`** | **stub** (the real check lives in NonceBloom) |
| `Cybernetic.Core.Telemetry` | Handler behind the registry's `telemetry_emit` tool: validates, then `:telemetry.execute/3` | real |
| `Cybernetic.Core.Plugins.Behaviour` | Core plugin contract (`init_plugin/activate/deactivate/info`) — TelemetryAlgedonic's behaviour | real (contract) |
| `Cybernetic.Health.Monitor` | Unified VSM health service (incl. broker health check; its hard-coded AMQP fallback URL was scrubbed 2026-11-27) | real |
| `Cybernetic.Health.Collector` | Health metrics collection/aggregation | real |
| `Cybernetic.Health.WebSocket` | Real-time health broadcast socket | real |
| `Cybernetic.Health.Supervisor` | Monitor + Collector + WebSocket | real |
| `Cybernetic.Telemetry.BatchedCollector` | Batched telemetry collector (root child #17) | real |
| `Cybernetic.Telemetry.{Metrics, Prometheus, Dashboard, OTEL, Tracer}` | Metrics definitions, Prometheus exporter, dashboard, OpenTelemetry setup/helpers, Jaeger tracer helpers — under Telemetry.Supervisor (Prometheus + Dashboard) or called at boot (OTEL) | real / partial |

### 1.11 Security (10 files in `security/` + 3 in `core/security/`, §1.10)

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Security.AuthManager` | AuthN/AuthZ manager for the framework and MCP tools (root child #37) | real |
| `Cybernetic.Security.JWKSCache` | GenServer JWKS/OIDC discovery cache (root child #36) | real |
| `Cybernetic.Security.JWT` | JWT verification utilities | real |
| `Cybernetic.Security.RBAC` | Role-based access control | real |
| `Cybernetic.Security.ApiKeys` | API key management | real |
| `Cybernetic.Security.Passwords` | Password hashing/verification | real |
| `Cybernetic.Security.Sessions` | JWT session management | real |
| `Cybernetic.Security.Crypto` | Cryptographic utilities | real |
| `Cybernetic.Security.Secrets` | Centralized secret management | real |
| `Cybernetic.Security.SSRF` | Shared SSRF protections for outbound fetches (used by content ingest) | real |

### 1.12 Storage (10 files)

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Storage` | Storage facade over the adapter contract — `put/get/delete(tenant_id, path, …)` | real |
| `Cybernetic.Storage.Adapter` | Adapter behaviour | real (contract) |
| `Cybernetic.Storage.Adapters.Local` | Filesystem adapter | real |
| `Cybernetic.Storage.Adapters.Memory` | In-memory adapter (tests) | real |
| `Cybernetic.Storage.Adapters.S3` | S3-compatible adapter | real |
| `Cybernetic.Storage.BlobRegistry` | Schema tracking container storage locations | real |
| `Cybernetic.Storage.{ContentType, Error, PathValidator}` | MIME detection, structured errors, path sanitization (tenant validation is what caught the SemanticContainer bug) | real |
| `Cybernetic.Storage.Supervisor` | Storage supervisor | dead-but-present (never started; adapters are called directly) |

### 1.13 Integrations & apps (11 files)

| Module | Function | Status |
|---|---|---|
| `Cybernetic.Integrations.OhMyOpencode.MCPProvider` | The Anubis served catalog (§1.5) | real |
| `…OhMyOpencode.EventBridge` | Bidirectional event bridge with oh-my-opencode | partial |
| `…OhMyOpencode.VSMBridge` | VSM state bridge (uses plain delta maps, not BeliefSet) | partial |
| `…OhMyOpencode.ContextGraph` | Shared context graph with oh-my-opencode (plain maps, not BeliefSet) | partial |
| `Cybernetic.Integrations.SharedLLM.Router` | Cross-platform LLM routing/dedup (delegates caching to LLMCDN) | partial |
| `Cybernetic.Integrations.Streaming.LiveStreamRelay` | Live audio/video stream relay | dead-but-present |
| `Cybernetic.Integrations.Streaming.TwitterSpaces` | Twitter Spaces capture/processing | dead-but-present |
| `Cybernetic.Integrations.Supervisor` | Integrations supervisor | dead-but-present (never started) |
| `Cybernetic.Apps.Telegram.Client` | Handler behind the registry's `send_telegram` tool; honest `:telegram_unavailable` / `:telegram_not_configured` states | real |
| `Cybernetic.Telegram.Infra.Service` | "HTTP bridge/webhook placeholder; add real Telegram client" (7 lines) | stub |
| `Cybernetic.Telegram.Telemetry` | Telegram telemetry emitter helper | real |
| `Cybernetic.Apps.VSM.Query` | Handler behind `vsm_query`; backed by `ControlSupervisor.get_status/0` + real probes | real |

### 1.14 Archeology (9 files) — code-analysis tooling inside the app tree

A self-analysis toolkit (drives the `cyb.archeology / cyb.trace / cyb.overlay` mix tasks): `Analyzer` (trace pattern analysis), `Catalog` (AST function catalog), `DynamicCollector` (ephemeral runtime trace collector — one of the known load-flake test subjects), `EntryPoints` (entry-point discovery), `MockPublisher` (in-memory AMQP publisher for tracing), `Orphans` (zero-reference function detection), `Overlay` (static–dynamic overlay analysis), `Tracer` (DFS execution traces), `TrafficGenerator` (synthetic traffic for tracing). Status: **real as offline tooling; not part of the running system** — none is supervised or called by the runtime. Repo root carries its exhaust: `archeology-results.json`, `dynamic-traces.json`, `overlay-report.json`, `refactored_code.ex`.

### 1.15 Workers (Oban, 6 files)

`EpisodeAnalyzer` (LLM episode analysis), `HealthCheck` (periodic health snapshots), `MetricsCollector` (coarse metrics snapshots), `NotificationSender` (multi-channel notifications), `PolicyEvaluator` (policy evaluation against events), `TelegramDispatcher` (async Telegram commands/callbacks — the webhook's other half). Status: real (Oban itself is root child #2; cron/periodic scheduling lives in the Oban config).

### 1.16 Data layer

- `Cybernetic.Repo` (Ecto, Postgres + pgvector).
- **Schemas (7):** `Schemas.VSM.Episode`, `Schemas.VSM.Policy`, `Schemas.VSM.SystemState`, `Schemas.Storage.Artifact`, `Schemas.Storage.Tenant`, `Schemas.Content.SemanticContainer`, `Schemas.Capability.Manifest`.
- **Migrations: 11** (`priv/repo/migrations/`): tenants, system_states, episodes, policies, artifacts, Oban tables, row-level security, pgvector enablement, blob_registry, semantic_containers, capability_manifests.

### 1.17 Ops surface

- **Mix tasks (6):** `cyb.probe` (comprehensive live probe — MCP registry readiness, transport, and the only in-repo driver of the Goldrush Pipeline path), `cyb.doctor` (diagnose/treat via S4), `cyb.evolve` (S4-driven source evolution), `cyb.archeology`, `cyb.trace`, `cyb.overlay`.
- **Scripts (69 files under `scripts/`):** grouped as `audit/` (resilience audit + runner), `prove/` (14 prove-it-live scripts: deployment, circuit breaker, memory, reactive system, Telegram, Together, …), `demo/` (policy intelligence, S4 routing), `roadmap/` (GitHub issue generators), plus ratchet/fix/template helpers.
- **Docker:** `docker/Dockerfile` (+ `.dev`), three compose files (base/dev/prod), and service config folders (grafana, otel, postgres, prometheus, rabbitmq). Broker/Postgres passwords now require caller-supplied env (scrubbed 2026-11-27).
- **CI (`.github/workflows/`, 5):** `ci.yml`, `ci-cd.yml`, `deploy-pages.yml`, `mkdocs.yml`, `self-improve.yml`.
- **Root miscellany:** `Makefile`, `start.sh` (now requires `RABBITMQ_PASSWORD` from the caller), `mkdocs.yml` + `site/` (generated docs), `infrastructure/`, `native/validator-runtime/`, `specs/`, `.specify/` (constitution — the source of the repo's AGENTS.md rules).

### 1.18 Test suite shape

121 `.exs` files under `test/`: **106 `*_test.exs`** + 15 loose scripts (incl. `test_system.exs`, `system_validation.exs`, `test_amqp.exs`) + 1 support file (`test/support/embeddings_test_provider.ex` — the deterministic 64-dim test embeddings provider). Densest areas: `vsm/system4` (6), `capabilities` (6), `integration` (5), `vsm/system3` (5), `transport` (5), `storage` (5), `security` (5), `workers` (4), `vsm/system2` (4), `integrations/oh_my_opencode` (4), `edge/gateway` (4), `core` (4). **The suite has never been green:** the canonical baseline is 60 known failure names (`failures-transport-config-branch.txt` in the audit workspace); every Nov 24–27 branch was verified by diffing its failure set against that baseline (zero new failures), plus a short list of documented load flakes (VSMPathTest rotations, AuthConcurrencyTest, DynamicCollectorTest, CRDTMergeTest, RestartComponentTest, EventBridgeTest).

### 1.19 Config surface

| File | Carries |
|---|---|
| `config/config.exs` | Base config; canonical bare-module `:transport` |
| `config/dev.exs` / `prod.exs` | Env overrides |
| `config/test.exs` | `:minimal_test_mode`, InMemory transport pin, test embeddings provider |
| `config/integration.exs` | Integration env; `RABBITMQ_URL` env-driven (default scrubbed) |
| `config/runtime.exs` | The live wire: AMQP block (prod raises without `AMQP_URL` since the scrub), `:goldrush` block (**dead — §0**), `:mcp` block (dead leftover per census), HMAC secret (prod raise), feature gates below |
| Feature gates | `:craft_mcp, enabled:` → CraftBridge (115 tools) · `:magg, enabled:` → MAGGAdapter (16 tools) · `:amqp, enabled:` → all AMQP children + consumers · `:enable_health_monitoring` → Health.Supervisor + CircuitBreakerAlerts · `:enable_telemetry` → Telemetry.Supervisor · `:minimal_test_mode` → 7-child test tree · `:embeddings` → provider + dimensions (drives HNSW Index) |

---

## Appendix A — Removed in the Nov 24–27 remediation (explains the absences)

| Removed | When / why |
|---|---|
| `Cybernetic.MCP.Core` | Deleted 2026-11-27 (cleanup package): stub whose `call_tool` returned a hard-coded "Mock result" — its tests asserted the mock |
| `Cybernetic.MCP.HermesClient` | Deleted 2026-11-27: `call_tool → {:error, :not_implemented}` stub |
| `Cybernetic.Capabilities.MCPRouter` | Deleted 2026-11-27: dead router superseded by Handler + projection |
| The 41 tests certifying the three stubs above | Deleted with them (zero canonical failures hidden by the deletions) |
| `Cybernetic.Core.MCP.Server.register_tools/1` | Removed under coupling #9: capture handlers could never dispatch and would have shadowed working builtins (§1.5) |
| Hash/random counterfeit embedding generators (3 sites) + `LLM_CDN`'s own embed path | Deleted under couplings #4–#5: replaced by the single real `Intelligence.Embeddings` DP |
| Dead `vsm.sN.*` queue set + duplicate topology declarations | Removed under coupling #6: Topology is now the single declaration site |
| `test/integration/test_real_mcp_connection.exs` | Deleted under the Anubis migration (D4): used the removed `use Hermes.Client`, against a dead git source |
| Embedded default AMQP credential (runtime.exs → Connection → health monitor → probe task → integration.exs chain, plus `start.sh`, compose defaults, `.env.example` values) | Scrubbed 2026-11-27: prod now raises without `AMQP_URL`; dev/test resolve nil into the honest `:amqp_url_not_configured` posture |

## Appendix B — Surprises and flags from this pass

1. **Goldrush's namesake library is never called**, and two of its seven files are empty shells (`Engine`, `Telemetry.Collector`) — the subsystem is smaller than its footprint suggests: effectively Bridge + Pipeline + LatencyToAlgedonic + TelemetryAlgedonic.
2. **Two independent breaks in Goldrush's input paths** (Bridge actions never invoked; TelemetryAlgedonic's wildcard telemetry attach) mean the algedonic signals that *do* reach S3 today come from S4's MessageHandler and S3's own AMQP dispatch — not from the Goldrush components built for the job. The coupling-#3 wiring is real; its Goldrush producer is not currently fed.
3. **A whole layer is compiled but never booted**: Intelligence.Supervisor's subtree (CEP WorkflowHooks, Zombie Detector, Policy DSL/Pipeline/Runtime, BeliefSet, DeterministicCache, PQ/VQ quantizers) plus Integrations.Supervisor, Storage.Supervisor, and the Recursive VSM — roughly 20 modules of real code with no runtime existence.
4. **`Cybernetic.Security.valid_nonce?/1` always returns `true`** (core/security/security.ex) — a NIF placeholder that would be a live vulnerability if anything routed nonce checks through it instead of NonceBloom. Nothing found doing so in this pass, but the trap is armed.
5. **S3's audit is still fictional**: operation count 1000, success rate 0.98, compliance always true — unchanged by the remediation (it was FR3.5, outside the coupling register).
6. **Duplication fossils**: two circuit breakers (Transport.CircuitBreaker vs Core.Resilience.AdaptiveCircuitBreaker), two token-bucket rate limiters (Core.Security vs System3 — only S3's is the choke point), two AMQP Connection modules (one is a 2-function alias), two WASM validator behaviours, and a dead `[:cybernetic, :goldrush, :match]` consumer hook + dead `:goldrush` and `:mcp` runtime config blocks.
7. **The CentralAggregator's promised `:episode` telemetry is never emitted** — only `:facts` — despite episodes being the stated input to S4's LLMBridge (which is fed by other paths).
