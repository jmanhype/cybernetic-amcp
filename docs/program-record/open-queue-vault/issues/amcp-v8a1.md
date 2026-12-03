---
id: amcp-v8a1
title: "Q-25 OTEL.with_span/3 never wraps code in a span — wrapper tracing is decorative"
status: closed
priority: 2
type: bug
labels: [q-25, gov:closed]
created_at: 2026-11-30T09:49:48Z
created_by: cosmo
updated_at: 2026-12-02T16:48:43Z
content_hash: "sha256:22c1cdb020db6a2245709a681152d3f1dbf54188fdbc43badc17bcdfc7db9c57"
closed_at: 2026-12-02T16:48:43Z
---

## Description
SOURCE: backlog branch 5 (test-integrity) build finding, 2026-11-30. FINDING: Cybernetic.Telemetry.OTEL.with_span/3 is a plain function, not a macro — its do-block evaluates in the caller BEFORE any span starts, so wrapped code never runs inside a span, anywhere it is used. Probe-verified by branch 5 (probe matrix executed: the raw OTel SDK works; the wrapper does not span). Consequence: production tracing through this wrapper — the Phase 1 OTel-at-seams surface — is decorative. The OTel trace suite (5 tests) sits behind the named :requires_otel_spans gate, which probes exactly this. STATE: OPEN. NEXT ACTION: ruling on fix shape (macro rewrite of with_span/3 vs call-site migration) when scoped.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T16:48:43Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:15:34Z cosmo
Scoped 2026-12-01: census + design at ~/workspace/cybernetic-amcp-audit/Q25-DESIGN.md (at main 2a5e070). Census correction to the queue wording: the fn form of OTEL.with_span/3 works (5 of 7 lib call sites span, proven by Phase 1 seams tests); only the do-block form is broken — exactly 2 lib call sites (nonce_bloom.ex:99 nonce_bloom.validate, coordinator.ex:121 s2.reserve_slot), whose in-block add_event/set_attributes calls land on no span, and a hollow ~0-duration span is still emitted (counterfeit, not absent). SDK pipeline behind the wrapper is real (deps mix.exs:117-122, prod OTLP config runtime.exs:328-347, OTEL.setup at application.ex:22-30) — fixing the wrapper suffices. Gated unit is one integration suite of 5 tests (otel_trace_propagation_test.exs), self-lifting via the test_helper probe. Recommendation: Option A — convert with_span/3 to a defmacro forwarding to the existing fn impl; zero call-site rewrites, up to 5 one-line require headers. 6 decisions (D1-D6) await Jay's ruling. Status stays OPEN.

### 2026-12-02T16:48:43Z cosmo
MERGED 2026-12-02 as main 3dd1e44 (tree 79cef22b), as built with the §6.7 deviation per Jay's ruling. Baseline change: honest baseline 23 → 28 names (the 5 OTELTracePropagationTest names now visible; pre-existing, pristine-proven). Merged-tree suite: 1,407 tests, 30 failures = 29 accounted + 1 flake-controlled ShadowVerdictTest extra (isolation 4/4). BOOT_OK. Receipt: #86 comment 7352490364.
