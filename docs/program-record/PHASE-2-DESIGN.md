# Phase 2 Design — Cluster 1: Reflexes (Finish the Loop)

**Status:** DESIGN ONLY — for Jay's ruling. No repo code modified, nothing committed or posted.
**Census basis:** remote main `f30f484` (read-only detached worktree `~/workspace/amcp-wtp2`, HEAD verified `f30f484a8f9226acd1c4b1632df572edf6a06d0d`). Every load-bearing claim below is cited against that tree.
**Governing rulings:** Cluster 1 KEEP (IP-01–IP-10), Phase 2 of the approved build order (`RULINGS-2026-11-28.md`). Phase 0 (kills + IP-30) and Phase 1 (Cluster 2, Conscience) are complete; the audit log this design uses as its evidence sink is `Cybernetic.Audit.Log` (`lib/cybernetic/audit/log.ex`, `record/2` at :97, `entries_between/2` at :112).
**Verification bar (same as Phases 0–1, applies to every branch below):** full suite with zero new failures vs the canonical 60-name baseline (`failures-transport-config-branch.txt`) + `boot_check.exs` BOOT_OK soak.

**Numbering note.** The slate (`INTENT-PASS-2026-11-27.md`) numbers this cluster: IP-01 Engine · IP-02 Collector · IP-03 Shadow mode · IP-04 Bridge pattern actions · IP-05 Pipeline input · IP-06 Erlang deps · IP-07 `:goldrush` config · IP-08 Aggregator episodes · IP-09 Aggregator match hook · IP-10 WorkflowHooks. This design uses slate numbers throughout. Two components the phase brief names are not slate entries and are treated as components, not IPs: the two Goldrush plugins (`LatencyToAlgedonic`, `TelemetryAlgedonic` — §5) and S4's `MessageHandler` algedonic producer (§7).

---

## 0. What is actually there at f30f484 (the ground this design stands on)

The reflex layer is started unconditionally in the full tree (`lib/cybernetic/application.ex:180–185`): `TelemetryAlgedonic`, `Bridge`, `Pipeline`, then `CentralAggregator`. Verified state of the arc, seam by seam:

**The sense layer is starved at every attach point — worse than the inventory recorded.**

- **Bridge receives zero events.** It attaches (`bridge.ex:36`) to `[:cybernetic, :agent, :event]`, `[:cybernetic, :bus, :pressure]`, `[:cybernetic, :vsm, :signal]`, `[:cybernetic, :mcp, :tool, :invocation]`. The first three have **no producer anywhere in `lib/`** (grep-verified). The fourth's only producer emits a *different name*: Hermes Registry emits `[:mcp, :tool, :invocation]` — no `:cybernetic` prefix — at `lib/cybernetic/core/mcp/hermes/registry.ex:244–248` (`%{duration: …}`, `%{tool: …, success: bool}`). Nobody consumes the unprefixed name either (single occurrence in the repo), so the Bridge's one near-live input is name-mismatched and the Bridge is a counter of nothing.
- **TelemetryAlgedonic's attach can never fire, and its counted events are produced by nobody.** `@telemetry_events` (`plugins/telemetry_algedonic.ex:12–21`) is `[:cybernetic, :*]`, `[:amqp, :message, :*]`, `[:vsm, :*, :*]`, `[:telegram, :*, :*]` — `:telemetry` matches names exactly, so wildcard segments never match. Compounding it: the only event names its metrics actually count (`update_metrics`, :173) are `[:amqp, :message, :processed]`, `[:amqp, :message, :error]`, `[:amqp, :message, :replay]` — and **no module in `lib/` emits any of them** (grep-verified). Fixing the attach alone feeds it nothing.
- **Pipeline's input is still producer-less.** `[:cybernetic, :work, :finished]` (`pipeline.ex:16`) is emitted nowhere in `lib/`; only `Mix.Tasks.Cyb.Probe` and tests drive it. Its output, `[:cybernetic, :algedonic]` (`pipeline.ex:33–45`), is consumed in-repo only by the probe — even a fed Pipeline's verdicts reach nobody.
- **The aggregator's match hook is still dead.** `CentralAggregator.attach_sources` (`central_aggregator.ex:99–121`) attaches to `[:cybernetic, :goldrush, :match]`, `[:cybernetic, :work, :finished]`, `[:cybernetic, :work, :failed]`; nothing in `lib/` emits `:match` or `:failed`. It emits only `[:cybernetic, :aggregator, :facts]` every 5 s, despite a moduledoc (:11–14) promising `[:cybernetic, :aggregator, :episode]`. LLMBridge is fully wired to receive episodes — `handle_cast({:episode, ep})` (`llm_bridge.ex:34`), `default_subscribe/1` attaches to `[:cybernetic, :aggregator, :episode]` (:140–150), episode shape `%{"id","type","severity","window_start","window_end"}` (`meta/1`, :152–154) — and starved.

**The match layer counts instead of acting (break 1, verified).** `Bridge.process_event/2` (`bridge.ex:80–86`) filters patterns and returns the *count*. The three patterns' `:action` funs (`bridge.ex:118–148`) — the sole callers of `emit_algedonic_signal/3` (:161) — are never invoked. If one fired, its `GenServer.cast(TelemetryAlgedonic, {:algedonic_signal, signal})` (:181–184) has **no matching `handle_cast`** in TelemetryAlgedonic (only `{:telemetry_event, …}`, :99) and would crash it. `Bridge.register_pattern/2` (:152) has **zero callers** outside the Bridge.

**The signal layer double-counts (the Phase 1 ground changed this picture).** The single entry point is real: `ControlSupervisor.report_algedonic/3` (`control_supervisor.ex:109`), witnessed into the audit log at receipt (`handle_cast`, :260–276), pain processed above 0.7 (:288), auto-intervention above 0.8 (:755, :789–791). But one physical TelemetryAlgedonic emission reaches it **up to three times** when AMQP is enabled: (1) the in-process `report_to_control/3` (`telemetry_algedonic.ex:373`); (2) the AMQP copy to `s3.algedonic.pain.severe` → S3 consumer → `process_vsm_message/2` → `report_algedonic` again; (3) the AMQP copy to `s4.algedonic.pain` → S4 `MessageHandler.handle_algedonic` (`message_handler.ex:95`) → `forward_algedonic/3` → `report_algedonic` a third time. There is **no signal identity and no dedup**: the report cast is `{:algedonic_signal, type, intensity, source}` (:110) with no id, and the S4 forward *replaces* provenance — `algedonic_source/1` (`message_handler.ex:224–233`) reads the payload's `"source_system"` and defaults to `:s4`; TelemetryAlgedonic's payloads carry no such field, so a Goldrush signal forwarded by S4 is audit-recorded as source `:s4`. Each arrival is separately buffered, counted in `state.metrics.algedonic_signals`, and audit-recorded — Phase 1's report counts are honest counts of *arrivals*, not of signals. S5 copies (`s5.algedonic.pain.critical`) land on a handler with no algedonic clause (generic dispatch) — a live error path, not a signal path.

**No transition gating (verified).** `check_algedonic_triggers/1` (`telemetry_algedonic.ex:205`) runs on every event and on every window cleanup (:111, :135) and *emits* whenever the window sits in a trigger zone; only the log line is gated on `algedonic_state` change (:236–238 region). Per-event re-emission, exactly as the inventory flagged.

**The shells are still shells.** `Cybernetic.Goldrush.Engine` (`lib/cybernetic/core/goldrush/elixir/engine.ex`, 3 lines) and `Cybernetic.Goldrush.Telemetry.Collector` (`lib/cybernetic/core/goldrush/telemetry/collector.ex`, 3 lines) — both `@moduledoc false`, no functions, not started anywhere. They remain the only two slate entries with **no intent evidence in any document** (the litepaper gives Engine's *role* an anchor — §2.1's Goldrush Runtime — but not the module; Collector has no anchor at all).

**Dead config and dead deps (verified).** `config :cybernetic, :goldrush, event_buffer_size: 1000, flush_interval: 100, enable_telemetry: true` at `config/runtime.exs:108–111` — read by no module. (Stale-doc correction: the inventory cited `runtime.exs:115–119`; Phase 0's `:mcp` block removal shifted it.) `{:goldrush, git: DeadZen/goldrush, ref: "57e71f2…"}` and `{:goldrush_elixir, …, ref: "1d39c73…", app: false}` at `mix.exs:53–58` — no `:gl`, `:grex`, or GoldrushEx call exists in `lib/` (the only hit is the Bridge moduledoc's claim, `bridge.ex:4`).

**Shadow mode: still zero.** The word appears in `lib/` only as CSS `box-shadow`. The spec is `docs/roadmap.csv:8` — *"GoldRush Rules (Shadow Mode) — Rules: burst_traffic, refusal_spike, cost_anomaly. DoD: FP/FN stats recorded; no mutations."* — plus Issue #8/#31's acceptance criteria (rule DSL, shadow-vs-prod telemetry comparison, false-positive tracking, alert suppression, gradual rollout, rollback; ISSUE-CATALOG-62.md #8). **No litepaper anchor**: the paper's Goldrush acts immediately. Shadow-first is Jay's improvement on the published design, recorded as such in the rulings; this design builds it as an invention, priced as one.

**WorkflowHooks (IP-10): real, unbooted, uncalled.** 642 lines (`lib/cybernetic/intelligence/cep/workflow_hooks.ex`): `register/2` (:91), `process_event/2` (:112), pattern + count/rate thresholds, actions `{:workflow, name} | {:notify, _} | {:log, _} | {:mfa, …}` behind a whitelist. Zero callers anywhere in `lib/` or `test/` (grep-verified). Its `{:workflow, name}` action is a log line + telemetry (`execute_action`, :551–560) — no SOPEngine integration exists.

**What Phase 1 gives this phase:** the audit log as a general evidence sink (`Audit.Log.record(type, payload)` — fire-and-forget cast, no-op when not running, `log.ex:97–106`); an existing audit-event vocabulary (`:algedonic_signal`, `:intervention`, `:component_restart`, `:budget_denial` at `rate_limiter.ex:171`, `:causality_violation` at `causality.ex:58`, `:audit_cycle`); and OTel spans at the Publisher/consumer seams — which measure durations but emit **no** telemetry events the reflex layer can eat.

---

## 1. The arc as one design

One reflex arc, four seams, named once and used everywhere below:

```
SENSE ──► MATCH ──► SIGNAL ──► ACT
telemetry   rules     report_     S3 thresholds
events      as data   algedonic/3 (exists: >0.7 process,
(producers  in Engine  one entry,  >0.8 intervene;
repaired)   (§3, §4)   deduped (§7) audit-witnessed, Phase 1)
```

- **SENSE** — telemetry events with real producers (§6): consumer message outcomes, work finished/failed, MCP invocations (name-fixed), S4 usage. Attach sites attach to *exact names that exist*.
- **MATCH** — one rule registry, rules as data, owned by the rebuilt Engine (§3). Two evaluation shapes: *window rules* (rates/counts over sliding windows — the three shadow rules, the TelemetryAlgedonic success-rate window) and *instant patterns* (single-event conditions — the Bridge patterns' honest descendants, §4). TelemetryAlgedonic's window stays in place as a window evaluator (§5); it is not merged into Engine, because its input contract (message outcomes) and output (severity scale) are already the arc's — what it needs is food, gating, and dedup, not relocation.
- **SIGNAL** — every candidate signal, from every producer, enters through `ControlSupervisor.report_algedonic/3` and nowhere else (coupling #3's rule, kept). This phase adds the two things the entry point lacks: **signal identity** (`signal_id` + `origin`, minted at first emission, preserved across forwards) and **dedup** (§7).
- **ACT** — S3's existing processing/intervention path, unchanged. The second act path (WorkflowHooks → workflows) is *not* part of this phase's arc unless Jay rules otherwise (D5, §9).

Shadow mode (§2) is a property of the MATCH→SIGNAL seam: a rule in `:shadow` mode evaluates and records its verdict but does not cross the seam. It is not a separate pipeline.

---

## 2. IP-03 — Shadow mode (the centerpiece)

### 2.1 What "shadow" means mechanically

Each rule in the Engine registry carries `mode: :shadow | :active`, per rule, independently. Evaluation is **identical** in both modes — same windows, same thresholds, same verdict. The fork is at emission:

- **`:shadow`** — a match produces an audit record and nothing else. No `report_algedonic` call, no AMQP publish, no S3 buffer entry, no metric increment. "No mutations" (roadmap DoD) is enforced structurally: the shadow path has no code route to the signal seam.
- **`:active`** — a match produces the same audit record (marked `mode: :active`) **and** a signal through `report_algedonic/3`, subject to the arc's gating: per-rule transition gating (a rule emits on entering its match state, not on every evaluation while in it) plus a per-rule cooldown (default 300 s) — Issue #8's *alert suppression* criterion, implemented as mechanism rather than policy.

All rules are born `:shadow`. There is no code path by which a rule becomes active except the promotion procedure in §2.4.

### 2.2 Where verdicts are recorded

In the Phase 1 audit log, as three new event types joining the existing vocabulary:

| Event | When | Payload (essentials) |
|---|---|---|
| `:rule_match` | Every match verdict, both modes | `rule`, `mode`, window stats that fired (count, rate, threshold), `would_be_signal` (type/intensity the rule *would* emit — in active mode, the emitted signal's `signal_id`) |
| `:rule_evaluation_summary` | Per rule, hourly flush from Engine state | `rule`, `evaluated` (windows evaluated), `matched`, period bounds — the FP/FN denominators |
| `:rule_label` | Operator labels a past match (§2.3) | `rule`, `target_seq` (the `:rule_match` entry's audit seq), `label: :confirmed \| :false_positive`, `actor`, `note` |
| `:rule_mode_changed` | Any mode change, either direction | `rule`, `from`, `to`, `actor`, `reason`, and for promotions the stats snapshot (§2.4) |

Because labels and verdicts are audit entries, FP/FN statistics are **recomputable from the log alone** (`Audit.Log.entries_between/2`) by a `mix cyb.shadow_report` task (following the `cyb.*` family, beside Phase 1's `cyb.audit_verify`) — no separate stats store to trust. A promotion decision is itself evidence: the `:rule_mode_changed` entry carries the numbers it was based on, chained like everything else.

### 2.3 Ground truth — honestly

FP/FN needs labels, and labels come from exactly three sources, in descending order of strength:

1. **Labeled fixtures (exact, offline).** A deterministic fixture corpus — scripted event sequences with known labels (true bursts, true denial storms, quiet periods, near-miss traffic that *should not* fire) — shipped as a test/support data set. Against fixtures, FP/FN is computed exactly. This is the only source where FN is *measured* rather than estimated.
2. **Operator labels (exact for FP, online).** A match is a claim about the world ("traffic burst at 14:03"); the operator (Jay) can confirm or refute it after the fact via `mix cyb.shadow_label` writing a `:rule_label` entry. FP rate over labeled matches is a real number. This is a human-in-the-loop cost and the design says so: promotion requires a minimum label count (§2.4), so an unlabeled rule simply never promotes — it does not promote on unlabeled optimism.
3. **Labeled incidents (estimated FN, online).** A *missed* burst leaves no verdict to label. The design's FN proxy: incidents the system already records independently — `:intervention` and `:budget_denial` clusters in the audit log, S3 pain processing from other producers — are cross-checked for a preceding `:rule_match` from the relevant rule in the incident's window. An incident with no preceding match is surfaced by `cyb.shadow_report` as a **candidate FN for operator confirmation**, never auto-counted. Stated plainly: **online FN is an estimate over operator-confirmed incidents; anyone quoting a recall number for these rules is quoting fixtures + confirmed incidents, and the report says which.**

Cross-instrument corroboration (e.g. a `burst_traffic` match with no corresponding rise in the aggregator's `:facts` counts) is used only as a *prompt for labeling*, not as ground truth — the aggregator is a consumer of the same events, not an independent witness.

### 2.4 Promotion: shadow → active

Per rule, **all** of the following, computed from the audit log by `cyb.shadow_report`:

1. **Exposure:** ≥ 200 evaluated windows **and** ≥ 14 days in shadow, whichever completes later.
2. **Sample:** ≥ 30 `:rule_match` verdicts.
3. **Precision:** operator-labeled FP rate ≤ 5%, over ≥ 20 labeled matches.
4. **Recall screen:** zero operator-confirmed candidate FNs in the shadow period.
5. **Act:** promotion is a config change (§8) plus a runtime `Engine.set_mode/2` call; both are recorded as `:rule_mode_changed` with the stats snapshot attached. Rollback is the same operation in reverse, available immediately, no redeploy (Issue #8: gradual rollout + rollback).

The specific numbers are a genuine fork — see **D3**. What is not forked: promotion is per-rule, evidence-cited, reversible, and never automatic. No code in this design promotes a rule by itself.

### 2.5 The three named rules, as data

Rules are data in the Engine registry (shape in §4). Definitions against inputs that exist *after §6 lands* — each rule names its input's provenance, and its honesty limits:

| Rule | Input (provenance) | Fires when (initial thresholds, tunable via §8 config) | Would-be signal |
|---|---|---|---|
| `burst_traffic` | `[:cybernetic, :work, :finished]` + `[:cybernetic, :work, :failed]` counts (§6 consumer seams); cross-checked against aggregator facts | 60 s completion count ≥ max(50, 3× trailing-hour median rate) | pain, intensity scaled 0.5–0.85 by ratio |
| `refusal_spike` | `:budget_denial` audit events (`rate_limiter.ex:171` seam) + S4 request errors (§6 usage/outcome events) | ≥ 10 denials in 10 min **and** denial share ≥ 20% of S4 requests in the window | pain 0.75 |
| `cost_anomaly` | **New** `[:cybernetic, :s4, :usage]` telemetry from the Router seam (§6), carrying `tokens_in`/`tokens_out` (the Router already computes them, `router.ex:324–327`) | Hourly token rate ≥ 2× trailing-24 h median, with an absolute floor | pain 0.5, escalating by ratio |

Named limits, on the record: `refusal_spike` measures *metered* refusals — budget denials and request errors. LLM content refusals are metered **nowhere** in this codebase (grep-verified: no refusal telemetry exists); if "refusal" meant provider content refusals, that input does not exist and building it is not in this phase. `cost_anomaly` measures **tokens, not dollars** — no price table exists in the repo; the rule is a spend-*rate* anomaly detector wearing the roadmap's name, and its moduledoc must say so.

---

## 3. IP-01 / IP-02 — The two shells

**IP-01 `Cybernetic.Goldrush.Engine` — recommendation: BUILD it, with this exact job.** The arc in §1 has a missing center: nothing owns rules-as-data, evaluation, modes, or verdict recording. The Engine becomes that owner, and nothing more:

- Holds the rule registry (data, §4) — loaded from config (§8) at init, extensible via `register_rule/2` (the honest successor to Bridge's caller-less `register_pattern/2`).
- Owns the telemetry attach for rule inputs (the exact event names of §6) and the window state for window rules.
- Evaluates, applies mode (§2.1), records verdicts/summaries (§2.2), applies transition gating + cooldown for active rules.
- Consumes the Pipeline's `[:cybernetic, :algedonic]` output (§6.3) as candidate signals under the same gating.
- Emits `[:cybernetic, :goldrush, :match]` on every match (§7 of the aggregator split, §8 below) — the aggregator hook's first producer.
- Supervised in the full tree where the Bridge sits today (`application.ex:182` position), full-tree only.

It does **not** own: the TelemetryAlgedonic window (§5, stays in place), the signal entry point (S3's), or workflow actions (IP-10, §9).

**IP-02 `Cybernetic.Goldrush.Telemetry.Collector` — recommendation: DELETE it.** Its inferred job — one normalized collection front-end — is discharged by this design without a process: producers emit at named seams (§6), and each consumer attaches to exact names. A Collector process would re-emit every event through a GenServer hop, adding latency and a single point of failure, to solve a problem (wildcard attaches, name mismatches) that is solved by *naming events correctly*, not by forwarding them. The duplicate-attach failure mode the slate worried about is removed by §5's exact-name attach and §6's single emission seams. Name without intent, job without need: the Phase 0 kill logic applies. Both shells are decision points (**D1**, **D2**) because Cluster 1's KEEP ruling covers them and Jay rules on shells explicitly.

---

## 4. IP-04 — Bridge patterns become data; the Bridge is retired

The three hard-coded patterns (`bridge.ex:118–148`) migrate into the Engine registry as data — `%{name, on: [event names], conditions, window, signal, mode}` — with two honest adjustments forced by §0's census:

- **`high_latency`** — survives, re-pointed: its condition (`latency > 1000`) now reads `duration` on events that exist (MCP invocations, §6 name fix; work finished). Born `:shadow` like every rule.
- **`security_anomaly`** — its input (`[:cybernetic, :agent, :event]` with `metadata.failures > 3`) **never existed**; the pattern cannot be "repaired," only replaced. Its honest descendant is a window rule over MCP invocation failures (`success: false` on the name-fixed event): `tool_failure_burst` — ≥ 4 failed invocations in 5 min. The design names it as a replacement, not a restoration.
- **`success_flow`** — retired without a descendant. Its job (pleasure from success) is the TelemetryAlgedonic window's job (§5); a second success-rate evaluator would double-count pleasure at the source.

With its patterns migrated and its attach moved into Engine, **the Bridge module is deleted** (Phase 1 precedent: delete the phantom, wire the real thing — here, delete the counter, keep the events). `register_pattern/2` dies with it; zero callers exist to migrate (grep-verified). The Bridge's stats counters are subsumed by `:rule_evaluation_summary`.

---

## 5. The two plugins (components, not slate entries)

### 5.1 `LatencyToAlgedonic` — keep, unchanged in shape

Pure function, real, correct against its contract (`plugins/latency_to_algedonic.ex`: ≥250 ms → pain, ≤40 ms → pleasure). It starts working when §6 feeds the Pipeline. No design change beyond its output gaining a consumer (§6.3).

### 5.2 `TelemetryAlgedonic` — repair in place: food, gating, single-path emission

Three repairs, no relocation:

1. **Attach to exact names that §6 produces:** `[:amqp, :message, :processed]`, `[:amqp, :message, :error]`, `[:amqp, :message, :replay]` — the three names `update_metrics` (:173) already counts. The four wildcard entries are deleted from `@telemetry_events`. (Its metrics never counted anything else; latency rides the message events' `duration` measurement, which §6's seams provide.)
2. **Transition gating:** state gains `last_emitted: {kind, level} | :none`. `check_algedonic_triggers/1` (:205) emits **only** when the computed `{kind, level}` differs from `last_emitted` — entering pain, escalating severe→critical, recovering to neutral are emissions; sitting in a zone is not. The window-cleanup path (:135) passes through the same gate.
3. **Single-path emission:** the AMQP algedonic publishes in `emit_pain_signal`/`emit_pleasure_signal` (:242, :301) are **removed**. The in-process `report_to_control/3` (:373) — coupling #3's loop-closer, which works in every deployment mode — becomes the only path, now carrying `signal_id` + `origin: :goldrush_telemetry` (§7). The `[:goldrush, :algedonic, :pain|:pleasure]` telemetry emissions stay (tests and the probe observe them). Named consequence: the `s5.algedonic.pain.critical` publish — which today lands on a handler with no algedonic clause and errors — disappears, and `algedonic_routing_key/3` (:168–185) loses its last caller; it is deleted with the publishes, its addressing knowledge preserved in the audit payload. S4/S5 no longer receive Goldrush signals by queue; S3 is the actor, and Phase 1's audit report is how the rest of the system reads what the reflex layer did. If a future cross-node deployment needs the AMQP path back, §7's identity contract is what makes it safe to restore.

---

## 6. IP-05 — Pipeline input: producers at the consumer seams

**Recommendation: emit at the two consumer dispatch seams** — the points where the system already knows a unit of work finished, failed, and how long it took:

| Seam | Success | Failure | Also emitted here |
|---|---|---|---|
| `Cybernetic.VSM.AMQPConsumer.dispatch_with_retry/5` (`amqp_consumer.ex:173`) — S1/S2/S3/S5 deliveries | `[:cybernetic, :work, :finished]` `%{duration: ms}` | `[:cybernetic, :work, :failed]` (poison/final failure; decode rejects included, labeled) | `[:amqp, :message, :processed]` / `[:amqp, :message, :error]`; `[:amqp, :message, :replay]` at the IP-30 republish |
| `Cybernetic.VSM.System4.AMQPConsumer.process_delivery/4` (`system4/amqp_consumer.ex:123`) — S4 deliveries | same | same | same |

Plus two small emissions the rules need: the Hermes Registry event name is corrected to `[:cybernetic, :mcp, :tool, :invocation]` (`registry.ex:245` — safe: no consumer of either name exists today), and the S4 Router emits `[:cybernetic, :s4, :usage]` `%{tokens_in, tokens_out}` per completed call at the seam where it already computes them (`router.ex:324–327`).

Why the seams and not per-handler emission (the alternative, **D4**): every AMQP-driven unit of work in the system passes exactly one of these two points — coverage is total by construction, durations are measured once in one place (the same seams Phase 1 put OTel spans on), and no handler author can forget to emit. Per-handler emission is N seams, uneven coverage, and the 2025 failure mode again. Named limit: in-process work that never crosses AMQP (direct GenServer calls) is not "work" for these events — stated, accepted; the arc senses the message spine.

### 6.3 The Pipeline's output gains its consumer

The Pipeline stays as-is (attach, plugin chain) and starts receiving §6's events. Its `[:cybernetic, :algedonic]` output is consumed by **Engine**, which treats a severity verdict as a candidate signal: per-severity-class transition gating + cooldown (a stream of slow jobs is one pain episode, not five hundred signals), then `report_algedonic/3` with `origin: :goldrush_pipeline` and a minted `signal_id`. The probe's contract is unchanged.

---

## 7. Signal integrity — one entry, no double-counting (S4's producer, brief item)

S4's `MessageHandler` is a real second producer: it handles AMQP algedonic messages (its live input is S1-originated signals — `lib/cybernetic/vsm/system1/message_handler.ex` is the S1 counterpart) and forwards to S3 (`message_handler.ex:146–152, 231–242`). Its forwarding is correct in intent (coupling #3) and defective in identity: it drops provenance and mints nothing, so the same signal can be counted at S3 once per path it traveled. The design fixes identity **at the entry point**, once, for all producers:

1. **Contract:** every algedonic signal carries `signal_id` (UUID, minted by the *first* emitter) and `origin` (the first emitter's source atom). Minting sites: Engine, TelemetryAlgedonic (§5.2), the Pipeline funnel (§6.3), and — for AMQP-ingress signals that arrive without one — `process_vsm_message/2` at dispatch (recorded as origin `:amqp_ingress` with the routing key).
2. **Preservation:** `forward_algedonic/3` passes `signal_id` and the *original* `origin` through; `algedonic_source/1`'s default-to-`:s4` behavior is replaced — a payload without provenance is recorded as origin `:unknown`, never re-attributed to the forwarder. (Phase 1's report groups algedonic signals by source; after this phase, source means origin, and the report's meaning sharpens without a format change.)
3. **Dedup:** `report_algedonic/3` gains an optional identity — new arity `report_algedonic/4` with `signal_id`, the /3 form minting one (back-compatible for existing callers). `ControlSupervisor` keeps a bounded seen-set (last 1,000 ids, FIFO) in state. A repeat arrival is **not** buffered, **not** counted in metrics, and is audit-recorded as `:algedonic_duplicate` `%{signal_id, origin, via}` — duplicates are evidence of path redundancy, kept visible, priced at one audit line. Named limit: the seen-set is in-memory; a ControlSupervisor restart resets it, so a signal in flight across the restart can double-count once. Stated, accepted — the alternative (dedup state in the audit log) makes the hot path read the chain.
4. **Audit payload:** `:algedonic_signal` entries gain `signal_id` and `origin` fields (additive; Phase 1's verify/report code tolerates extra keys by construction of the JSONL format).

Result for the §0 triple-arrival: one buffered signal, one metric increment, one `:algedonic_signal` entry, two `:algedonic_duplicate` entries naming the redundant paths — and if §5.2's publish removal lands, the s3/s4 round-trips stop occurring for Goldrush signals at all, leaving dedup as the guard for S1-originated and future paths.

---

## 8. IP-08 / IP-09 — The aggregator split

Cluster 6's member list includes IP-08; Cluster 1's range includes it too. The split this design proposes (**D6**):

- **Phase 2 (now) — IP-09, the match hook:** Engine emits `[:cybernetic, :goldrush, :match]` on every rule match (§3). The aggregator's existing attach (`central_aggregator.ex:108`) starts receiving it with **no aggregator change** — matches become first-class facts in the `:facts` summaries immediately, which is the litepaper's confirmed intent for this seam (§3.7/§3.8: matches as the aggregator's precision input). §6's producers simultaneously feed its `:work, :finished` / `:work, :failed` attaches. The aggregator goes from starved to fed as a side effect of the arc, at zero aggregator-branch cost.
- **Phase 4 (Cluster 6, unchanged) — IP-08, episodes:** emitting `[:cybernetic, :aggregator, :episode]` and making LLMBridge's premise real. Rationale: episode *packaging* (windowing facts into situations with `window_start`/`window_end` semantics, LLMBridge consumption testing) is memory/situation work — Cluster 6's "memory that stays current" — and nothing in the reflex arc waits on it. The arc's outputs (matches as facts, signals in the audit log) are the raw material episodes will package; building the packager now would spend Phase 2's budget on Phase 4's deliverable.

---

## 9. IP-10 — WorkflowHooks: the second act path

Verified state (§0): a real 642-line engine with zero callers, an action vocabulary whose `{:workflow, name}` verb executes nothing, and a founding issue (#15/#38) whose DoD — a `Workflow.run(playbook, ctx)` behaviour with a Shadow→Active toggle — does not exist as code anywhere. Its supervision home (`Intelligence.Supervisor`) also parents Cluster 3's deferred children; booting WorkflowHooks alone (one child spec in `application.ex`) is mechanically possible without booting the supervisor.

**Recommendation: DEFER the wiring to Phase 3 (D5).** Reasons, from the code: (1) its actions have nowhere real to go — `{:workflow}` is a log line until Phase 3's SOP execution (IP-37/IP-38) exists, so a Phase 2 wiring would ship a second shadow system whose active mode *still* cannot act; (2) Phase 2's promotion discipline (§2.4) is exactly the Shadow→Active toggle #15's DoD asks for — proving it once, on the algedonic arc, gives Phase 3 a tested mechanism to inherit instead of a second invention; (3) scope: the arc + shadow + integrity work is already four branches. What Phase 2 does for IP-10: nothing in code, and this section on the record — the deferral is a sequencing ruling for Jay to make explicitly, not a silent drop. The alternative (boot it shadow-only in Phase 2, `{:notify}`/`{:log}` actions live, `{:workflow}` recorded-not-executed) is priced in D5.

---

## 10. IP-07 — The `:goldrush` config block: wire it, honestly

The block survives; its dead keys die. `config/runtime.exs:108–111` is rewritten to the knobs this design actually reads — the first reader the block has ever had is Engine's init:

```elixir
config :cybernetic, :goldrush,
  rules: [
    %{name: "burst_traffic", mode: :shadow, …},
    %{name: "refusal_spike", mode: :shadow, …},
    %{name: "cost_anomaly", mode: :shadow, …},
    %{name: "high_latency", mode: :shadow, …},
    %{name: "tool_failure_burst", mode: :shadow, …}
  ],
  signal_cooldown_ms: 300_000,
  summary_flush_ms: 3_600_000
```

`event_buffer_size` / `flush_interval` named a buffered design that was never built; they are removed, not carried. Modes in config are the *boot* state; runtime changes (§2.4) override until restart and are audit-recorded either way. Per Phase 0/1 precedent (dead config goes or becomes true), this is designed, not a decision point.

## 11. IP-06 — The Erlang deps: retire them

The litepaper CONFIRMS the library framing (§2.1 names Goldrush the runtime technology) — and the design still recommends **retiring the deps** (`mix.exs:53–58`) and removing the Bridge moduledoc's GreEx/GoldrushEx claim with the Bridge. Rationale: adopting DeadZen goldrush as the match substrate means rewriting the evaluation layer onto `:gl`/`:grex` — a dormant upstream, git-pinned 2025 SHAs — at the exact moment the hand-rolled layer is finally being made honest, fed, and measured. The paper anchors the *function* (match → broadcast → trigger); the substrate is an implementation choice, and this phase's evidence discipline is better served by one engine whose behavior the suite can see. This is a genuine fork (paper-faithful adoption is defensible) — **D7**.

---

## 12. Evidence discipline

Every reflex claim this phase makes is checkable with Phase 1's instruments:

- **Shadow verdicts** are `:rule_match` audit entries — a claimed burst can be re-derived from the chained log by anyone, offline, with `cyb.audit_verify` + `entries_between/2`.
- **Promotions** are `:rule_mode_changed` entries carrying their stats snapshot — a promotion that cannot cite its snapshot did not happen, and `cyb.shadow_report` recomputes FP/FN from the log rather than trusting Engine state.
- **Signal counts** after §7 are counts of distinct `signal_id`s; duplicates are separately counted as `:algedonic_duplicate`, so Phase 1's audit report gets *more* truthful without a format change.
- **The arc's end-to-end claim** ("a burst produces a signal S3 acts on") is provable from the log alone: `:rule_match` (active) → `:algedonic_signal` (same `signal_id`) → `:intervention` if thresholds were crossed — a three-link chain in one tamper-evident record.

## 13. Test strategy

Suite bar unchanged: zero new failures vs the canonical 60 + BOOT_OK per branch. New tests per item, with the special bars this phase deserves:

- **Shadow end-to-end bar (the phase's headline test):** drive a synthetic burst through the consumer-seam events with `burst_traffic` in `:shadow` → the audit log gains a `:rule_match` and **zero** new `:algedonic_signal` entries; flip the rule active via `set_mode/2` → the same burst produces **exactly one** `:algedonic_signal` (gating + dedup), carrying the rule's `signal_id`, followed by a `:rule_mode_changed`-consistent trail. Both halves asserted against the log, not against mocks.
- **FP/FN bar:** the labeled fixture corpus (§2.3) run through `cyb.shadow_report`'s computation → FP/FN equal the hand-computed values, including one confirmed-FN incident case.
- **Dedup bar:** one signal delivered via in-process report, S4 forward, and AMQP dispatch → buffer/metrics count 1; audit shows 1 `:algedonic_signal` + 2 `:algedonic_duplicate`.
- **Window gating bar:** N message events holding TelemetryAlgedonic in the pain zone → exactly 1 control report; severity escalation → 1 more; recovery → 1 pleasure/neutral transition emission. (This test fails on today's code by construction — per-event emission — which is the point.)
- **Pipeline bar:** `work:finished` at 300 ms through the real Pipeline → one gated `:algedonic_signal` (`origin: :goldrush_pipeline`); a burst of 50 slow jobs in one episode → still one.
- **Producer bar:** a delivery through each consumer seam emits the §6 event set exactly once, with duration > 0; a poison delivery emits `:failed` + `:error`, and its retries emit `:replay`.
- **Aggregator bar:** a rule match appears in the aggregator's next `:facts` summary under the `:goldrush, :match` source.
- **Deletion bars:** Bridge/Collector/deps branches ship with grep-verified zero references (the Phase 0/1 pattern).

Existing coverage to respect: `test/cybernetic/core/goldrush/smoke_test.exs` (drives Pipeline + TelemetryAlgedonic directly — will need its emissions updated to the §6 event names, named in the branch commit, as Phase 0/1 did for expected test edits); `test/integration/vsm_path_test.exs` observes `[:goldrush, :algedonic, _]` and belongs to the documented VSMPathTest flake family — watched, not chased.

## 14. Sequencing inside Phase 2 (proposed branch split)

1. **`phase2/signal-integrity`** — `signal_id`/`origin` contract, `report_algedonic/4` + dedup + `:algedonic_duplicate`, S4 forward preservation, audit payload fields (§7). *First: every later branch's evidence depends on signals being counted once.*
2. **`phase2/event-producers`** — §6 seam emissions (work/message events at both consumers), Registry event-name fix, Router usage event. *Second: the match layer's food; TelemetryAlgedonic and Engine both consume these names.*
3. **`phase2/telemetry-window`** — TelemetryAlgedonic exact-name attach, transition gating, AMQP publish removal (§5.2). *Depends on branch 2's event names.*
4. **`phase2/engine-shadow`** — Engine built (registry, evaluation, modes, verdict/label/summary recording, Pipeline funnel, `:goldrush, :match` emission), Bridge + Collector deleted, patterns migrated as data, `:goldrush` config wired (§10), Erlang deps retired (if D7 approves), `cyb.shadow_report` + `cyb.shadow_label` tasks. *Last and largest: it consumes branches 1–3's contracts.*
5. *(Only if D5 rules build-now)* **`phase2/workflow-hooks-shadow`** — WorkflowHooks booted standalone, fed from Engine matches, shadow-only actions.

Merges one at a time on Jay's tap, in this order, per the Phase 0/1 pattern.

## 15. Out of scope (deliberately not touched)

- **Cluster 3 (IP-11, IP-15, IP-20, IP-23)** — DEFERRED by ruling; `Intelligence.Supervisor` is not booted by any branch above.
- **The §3.8 SOP loop and policy-as-artifact chain (Cluster 4)** — Phase 3. WorkflowHooks' `{:workflow}` execution end lives there (§9).
- **IP-08 episode emission + LLMBridge's episode premise** — Phase 4, Cluster 6 (§8 split).
- **Cluster 6's remaining memory work** (IP-29, IP-33, IP-34) — Phase 4.
- **Issue #5's deferred items, the Admin Console, intervention mediation** — as scoped out in Phase 1, unchanged.
- **IP-28 rename** — still held for Jay's name pick.
- **A priced cost ledger for `cost_anomaly`** — no price data exists in the repo; the rule measures tokens (§2.5) until a pricing source is ruled in.

---

## 16. Decision points for Jay

1. **D1 — IP-01, the Engine shell.** (a) Build `Cybernetic.Goldrush.Engine` with the §3 job description (rule registry as data, evaluation, per-rule shadow/active modes, verdict recording, Pipeline funnel, match emission) · (b) Delete the shell and repair the Bridge in place as the rule owner (patterns stay in the Bridge; modes and verdict recording added there). **Recommendation: (a)** — the Bridge's shape (count-only process_event, caller-less register API, crash-armed cast) is the thing being replaced; keeping it as the owner preserves the broken shape around new code. Under (b) the arc still works, but the registry lives in the module whose design caused break 1.
2. **D2 — IP-02, the Collector shell.** (a) Delete it — collection is discharged by named seams (§6) + exact-name attaches · (b) Build it as the single telemetry collection process all reflex consumers subscribe to. **Recommendation: (a)** — a forwarding hop adds latency and a failure point to solve a naming problem that §5/§6 solve directly; under (b) every consumer's input passes through one GenServer that must never be slow, forever.
3. **D3 — The shadow promotion bar (§2.4).** (a) As specified: ≥ 200 evaluated windows **and** ≥ 14 days, ≥ 30 matches, labeled FP ≤ 5% over ≥ 20 labels, zero confirmed FNs · (b) Faster: ≥ 100 windows / 7 days, ≥ 15 matches, FP ≤ 10% over ≥ 10 labels · (c) Stricter: ≥ 500 windows / 30 days, ≥ 50 matches, FP ≤ 2% over ≥ 30 labels. **Recommendation: (a)** — (b) promotes on a sample too small to distinguish a 5%-FP rule from a 15%-FP rule; (c) delays the first live reflex by a month or more past the point where its evidence stops changing the decision. Under any option: per-rule, evidence-cited in the audit log, reversible at runtime, never automatic.
4. **D4 — IP-05, where work events are born.** (a) The two consumer dispatch seams (§6) — total coverage of AMQP-driven work by construction · (b) Per-handler emission at each system's message handler — finer-grained durations, N seams, uneven coverage. **Recommendation: (a).**
5. **D5 — IP-10, WorkflowHooks.** (a) Defer wiring to Phase 3, where its `{:workflow}` action gains a real execution end (SOP engine) and inherits §2.4's proven Shadow→Active discipline · (b) Boot it standalone in Phase 2, shadow-only, fed by Engine matches, `{:notify}`/`{:log}` actions live and `{:workflow}` recorded-not-executed. **Recommendation: (a)** — under (b) the system gains a second shadow apparatus whose active mode still cannot act; the ruling Cluster 1 gave IP-10 is honored by sequencing it with its execution half, not by dropping it.
6. **D6 — The IP-08 split (§8).** (a) Phase 2 wires the match hook only (IP-09); episode emission (IP-08) stays in Phase 4 with Cluster 6, where its rulings also list it · (b) Pull episode emission into Phase 2 as a fifth branch. **Recommendation: (a)** — the arc needs matches-as-facts now; episodes are situation packaging for S4 reasoning, and LLMBridge's consumption tests belong with Cluster 6's memory work.
7. **D7 — IP-06, the Erlang deps.** (a) Retire `goldrush`/`goldrush_elixir` from `mix.exs`; the hand-rolled Engine (§3) is the honest implementation, and the litepaper's §2.1 anchor is read as anchoring the *function* (match → broadcast → trigger) · (b) Adopt DeadZen goldrush as the match substrate and rebuild Engine's evaluation on `:gl`/`:grex`. **Recommendation: (a)** — (b) is the paper-faithful reading, but it swaps a now-measurable hand-rolled layer for a dormant upstream at the moment measurement starts; if adoption is ever right, it is right *after* shadow stats show the hand-rolled evaluator's limits, with data.

---

*Prepared 2026-11-28. Census read-only at f30f484; no repo files modified, nothing committed or posted.*
