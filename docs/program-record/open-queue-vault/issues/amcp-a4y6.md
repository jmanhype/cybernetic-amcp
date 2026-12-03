---
id: amcp-a4y6
title: "Q-30 OTELTracePropagationTest gated suite — 5 tests fail on pre-existing defects (Coordinator not booted in minimal tree; enrich→validate replay by construction; stale header-shape assertion)"
status: closed
priority: 2
type: bug
labels: [gov:open, q-30]
created_at: 2026-12-02T16:48:47Z
created_by: cosmo
updated_at: 2026-12-02T22:34:36Z
content_hash: "sha256:addc05206c17416f6ee7242e7665595d714f9106122b4e4ebbc6b688f8da3840"
closed_at: 2026-12-02T22:34:36Z
close_reason: "Merged to main 44f56a4; receipt #86 comment 7360873390"
---

## Description
SOURCE: Q-25 build report + merge receipt (#86 comment 7352490364), 2026-12-02. FINDING: with the `:requires_otel_spans` gate lifted by the Q-25 macro fix, the 5 OTELTracePropagationTest tests now run and fail on three pre-existing defects in the gated suite itself — proven identical (5/5, same names) on pristine `2a5e070` with the gate force-bypassed: (1) the S2 Coordinator is not booted in the minimal test tree (tests 1, 3, 5 — reserve_slot exits :noproc); (2) enrich→validate is a replay by construction — `enrich_message/2` tracks its own nonce, so the suite's enrich→validate flow returns `{:error, :replay}` (tests 2, 3); (3) a stale header-shape assertion (test 4) — the test matches 2-tuples while `inject_context/1` has returned AMQP 3-tuples `{:traceparent, :longstr, _}` since the Phase 1 carrier fix. The span machinery itself is proven working (Q-25 Collector proofs). These 5 names are part of the honest 28-name baseline from the Q-25 merge until this item closes. STATE: OPEN. NEXT ACTION: census/design on Jay's ruling — repair the suite (boot the Coordinator in the suite's setup or scope its assertions, fix the enrich→validate flow construction, update the header-shape assertion to the 3-tuple carrier) without weakening what the suite proves about trace propagation.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T22:34:36Z status: open -> closed

## Links


## Comments

### 2026-12-02T21:08:01Z cosmo
CENSUS/DESIGN DONE 2026-12-02: ~/workspace/cybernetic-amcp-audit/Q30-DESIGN.md (census commit f60872b, executed: 5 tests / 5 failures reproduced, control run 34/34). All 5 failures classified TEST DEFECT; no lib change required. Two corrections to this item's framing: (1) cause (c) is misdated — inject_context/1 has returned AMQP 3-tuples since the initial commit 698d43d; the Phase 1 fix (6482a8d) repaired the input carrier, not the return shape; the test's 2-tuple match was never correct. (2) Test 3 is a two-cause test — cause (a) masks cause (b). Recommendation: A1 (guarded start_supervised! Coordinator in setup) + B1 (hand-built envelope in suite, mirroring nonce_bloom_test.exs) + C1 (3-tuple header predicate per span_seams pattern), test-only, stale test_helper/suite gate comments ride along. 7 decisions D1-D7 for Jay; WC skip recommended conditional on the build staying test-only. Named residual: the enrich-side nonce-tracking asymmetry (validate_message/1 has zero production callers) — D3 recommends a separate queue item if Jay wants it pursued. Status stays OPEN.

### 2026-12-02T21:41:52Z cosmo
BUILD DONE 2026-12-02 (Jay approved Q30-DESIGN.md as recommended + build, tap 15:31 CT; all 7 decisions at recommended answers; WC skipped per D7): branch fix/q30-gated-suite-repair, tip 61c6bd6, off f60872b. Test-only diff, exactly 2 files: test/integration/otel_trace_propagation_test.exs + test/test_helper.exs (gate comments only). Repairs: A1 guarded start_supervised!(Coordinator) in setup; B1 hand-built envelope helper (build_secured_message/1 + test_signature/2, mirroring nonce_bloom_test.exs) replacing both enrich_message call sites in the validate legs; C1 the single named assertion change — header predicate 2-tuple/string-key -> 3-tuple with to_string(key). All other assertions byte-identical. Verification: reproduction-red on pristine f60872b (5 tests, 5 failures; artifact wc-q30-probes/q30-build-repro-red-output.txt); gated suite 5/5 PASS under a normal run; BOOT_OK soak, all six checks ALIVE; full-suite accounting in failures-q30-branch.txt. Status stays OPEN until merge (Jay's tap).

### 2026-12-02T22:11:39Z cosmo
BUILD VERIFICATION COMPLETE 2026-12-02 (follow-up to the build annotation above): full suite run TWICE on branch tip 61c6bd6 (design bar 1) — both runs 1,428 tests / 26 failures / 23 excluded, and the gated suite was 5/5 green in-suite in both (zero OTELTracePropagationTest names in either failure list). Failure accounting vs failures-baseline-28.txt: exactly the 23 non-OTEL baseline names fail; the 5 OTEL names are GONE (baseline 28 -> 23 when this merges). Extras, all flake-controlled and disclosed unsoftened: run 1 — RouterFallbackTest Gate 8ii/8iii (60s hackney hang class; isolation all-pass) + VSMPathTest 'AMQP connection failure triggers reconnection' (load-order artifact: function_exported? false until Code.ensure_loaded!, proven true after on this tree; same proof as the Q-29 merge); run 2 — VSMPathTest reconnection (same) + VSMPathTest 'S2 failure is handled gracefully' (isolation pass) + Goldrush.TelemetryWindowTest 'pleasure zone' (GenServer.stop on dead pid in the test's own setup helper; isolation all-pass). Tree-identity: the branch diff touches zero lib/ files and no VSMPath/Router/Goldrush code. Failure list: failures-q30-branch.txt (run 2). Environment note: the VM was replaced mid-verification, wiping /var/tmp and the apt-installed PostgreSQL; the environment was rebuilt identically (PostgreSQL 16.15 + pgvector 0.6.0, cluster as nobody on 127.0.0.1:5432, cybernetic_test + vector, 15 migrations; build copy re-created from the committed branch tip, 0 zero-byte sources) and all runs above are post-rebuild. Status stays OPEN until merge.

### 2026-12-02T22:34:35Z cosmo
MERGED 2026-12-02 on Jay's tap: main 44f56a4 (tree d3c28086, remote-verified). Test-only gated-suite repair per Q30-DESIGN.md (A1+B1+C1). Gated suite 5/5 on merged tree; full suite 27 failures = 23 baseline + 4 flake-controlled extras; baseline 28 → 23 (canonical failures-baseline-23.txt); BOOT_OK. Receipt: #86 comment 7360873390.
