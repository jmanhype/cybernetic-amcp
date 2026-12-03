---
id: amcp-u2dq
title: "Q-16 Issue #86 P2: alerts have no sink"
status: closed
priority: 2
type: task
labels: [q-16, issue-86-p2, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T10:36:51Z
content_hash: "sha256:ad1c4ab23d88de17298598bb49bc6201461743b6f66d0d2890bd1294f8fe5039"
closed_at: 2026-11-30T09:38:28Z
close_reason: "Merged to main at cec4d2a; receipts on Issue #86 comment 7274482988"
---

## Description
SOURCE: Issue #86 P2 (verbatim): Give alerts a sink. Resilience alerts have no notification path — no Slack, webhook, or PagerDuty — and the adaptive breaker's recovery timer can half-open it early. (#16). Also closing audit §E item 10 (C22 verified still present). OPENED: 2026-11-23. STATE: OPEN. NEXT ACTION: Jay picks a sink (webhook is the /tmp/seed_queue.sh route) when scoped.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T09:38:28Z status: open -> closed

## Links


## Comments

### 2026-11-30T07:13:17Z cosmo
Scoped 2026-11-30 in BACKLOG-PHASE-DESIGN.md, census at main 7a26d98. Verdict: charge verified AND WIDER — no production caller registers any alert handler (default handler is log+telemetry only), and the multi-provider health path is dead code: [:cybernetic, :health, :circuit_breakers] has NO emitter in lib/. Half-open-early mechanism verified (call path probes at timeout_ms, ignoring the backoff schedule). Decisions B8-B10 (recommendation: audit-log + generic webhook handlers, config-gated; Jay picks the sink per this item's standing note); branch 4 of 5 (backlog/alert-sink), gated on branch 3's breaker tests. State stays OPEN.

### 2026-11-30T09:38:28Z cosmo
CLOSED by merge 2026-11-30: backlog/alert-sink merged to main at cec4d2a (tree f5a8ab09); receipts on Issue #86 comment 7274482988. Verification on the merged tree: targeted 27 tests with exactly the 4 designed branch-3 pin flips (dispatch lives, telemetry re-emits, health event consumed with active_alerts 1, B10 deadline governs) — no test edited; full suite 1,318 tests, 31 failures = 27-name environment baseline + the same 4 flips, zero other extras; BOOT_OK soak, six CHECK supervisors ALIVE. Push was held under Jay's 2026-11-30 ruling until a clean lane verified after the 03:21 CT VM replacement; PostgreSQL re-provisioned identically (16.15 + pgvector 0.6.0) and disclosed in the receipt.

### 2026-11-30T10:36:51Z cosmo
Progress 2026-11-30: the four defect pins this item's fix flipped (merge cec4d2a) were rewritten as positive assertions of the corrected behaviour and merged to main as be34616 (branch fix/flipped-pins-positive, tip 00b448c). Merged-tree verification: resilience files 21/21; full suite 26 failures = 23 baseline names + 3 flake-controlled extras (VSMPathTest x2, AMQP CausalityTest x1; pristine-tree control reproduced the VSMPath isolation pair). Receipt: Issue #86 comment 7275838567. Q-16 remains CLOSED.
