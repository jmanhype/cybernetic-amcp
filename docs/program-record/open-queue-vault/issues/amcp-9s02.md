---
id: amcp-9s02
title: "Q-45 CoordinatorTransportDispatchTest span test is order-dependent — stale OTEL span from the duplicate-lane test leaks through the async batch exporter into the span test's first-match wait_for_spans"
status: closed
priority: 2
type: bug
labels: [q-45, gov:closed]
created_at: 2026-12-03T06:42:59Z
created_by: cosmo
updated_at: 2026-12-03T12:27:09Z
content_hash: "sha256:29c6870143a2fc7b4d00c5e758ddc92204f76ee374d5c7b20dea2af1b1e42554"
closed_at: 2026-12-03T12:27:06Z
close_reason: "Merged and verified: main 4459fd7, #86 comment 7378257573"
---

## Description
Found at the Q-34 merge verification (2026-12-02, merged tree 5894c43). The Q-34 suite's span test (coordinator_transport_dispatch_test.exs:135) takes the FIRST s2.reserve_slot span its collector holds; OTEL spans export asynchronously (batch processor), so a reserve_slot span from the duplicate-lane test (topic "s1") can land after the next test's setup clear and be picked up instead of the test's own span (topic lane_q34_span). Order-dependence execution-proven on the merged tree: default seed fails the span test in file isolation (10 tests, 1 failure); seeds 1 and 424242 pass 10/10; the full suite (1,444 tests) passed the span test. Production behaviour is NOT implicated — every span emitted carries its correct topic; the defect is the test's first-match helper + cross-test exporter leakage, exposed by the telemetry merge (Q-32/Q-33) making handler spans fully exported OTEL spans. Fix shape (test-only): make wait_for_spans filter by the test's own topic/coordination_id, or drain in-flight exports before clear. Needs Jay's ruling to build (it edits the Q-34 branch's test file, which the merge deliberately did not touch).

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T12:27:06Z status: open -> closed

## Links


## Comments

### 2026-12-03T11:38:52Z cosmo
BUILD COMPLETE (2026-12-03) — branch fix/q45-span-test-isolation, tip 0d3911d, off main f31241b, worktree ~/workspace/amcp-wtq45. NOT merged, NOT pushed — merge is a separate verified step. Authority: Jay's delegated decision authority (2026-12-03 03:10 CT) — Q-45 approved for build by Cosmo under that delegation.

Fix (test-only, zero lib files; 1 file +23/-4): the span test in coordinator_transport_dispatch_test.exs now selects its reserve_slot span by its OWN topic attribute (coordinator.topic == lane_q34_span) via a filter parameter on wait_for_spans/3, instead of first-match on span name. Foreign spans landing after the setup clear are ignored by construction. Drain-in-setup was rejected: the leak is spans in flight inside the batch processor, which a collector clear cannot reach, and any finite drain window leaves the race open; the topic filter closes it deterministically.

Reproduction on pristine f31241b (file isolation, seed 0): 3 failures in 12 runs; captured failure asserts coordinator.topic == lane_q34_span, got lane_q34_a — in this reproduction the leaked span came from the Bar 1 test, not the duplicate-lane test named at merge time; same mechanism (any earlier test's reserve_slot span crossing the setup clear). Evidence: q45-repro-seed0-pristine.log.

Proof on the branch: seed matrix 19/19 green — seed 0 x10 (previously failing seed), seed 1 x3, seed 424242 x3, default x3; all 10 tests in the file ran every time. Full suite 1,481 tests, 3 failures, 27 excluded = ZERO attributable names vs failures-baseline-0.txt; the 3 are documented load-flake families, flake-controlled (tree-identity: diff touches only this test file; isolation runs exclude the changed file entirely — AuthConcurrencyTest passes 10/10 on retry x2; VSMPathTest members rotate, no-broker family, same names fail in isolation on the base tree per the Q-46 build record). Evidence: q45-seed-matrix-fixed.log, q45-full-suite.log, failures-q45-branch.txt, q45-flake-control.log. BOOT_OK (boot_check.exs via mix run --no-start; all six P0 supervisors ALIVE after soak). mix format clean on the touched file. Status stays OPEN pending the merge.

### 2026-12-03T12:27:06Z cosmo
MERGED 2026-12-03 (final sequence 1/4) under Jay's delegated decision authority (2026-12-03 03:10 CT): fix/q45-span-test-isolation @ 0d3911d merged --no-ff onto f31241b -> main 4459fd7 (tree b3c320c), remote-verified. Diff exactly the branch's 1 test file (+23/-4), zero lib. Targeted dispatch file 10/10 incl. span test at default seed. Full suite 1,481 tests, 2 failures, 27 excluded — zero attributable names vs baseline-0; both failures documented flake families, isolation-pass (VSMPathTest reconnection; ShadowVerdictTest arming). BOOT_OK. Receipt: issue #86 comment 7378257573. Failure list failures-q45-merge.txt.
