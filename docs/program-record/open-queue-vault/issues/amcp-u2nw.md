---
id: amcp-u2nw
title: "Q-17 Issue #86 P2: weak tests"
status: closed
priority: 2
type: task
labels: [q-17, issue-86-p2, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T09:49:42Z
content_hash: "sha256:5d59e864b5ec1958b272a57650a8368cf7b1a46a2f7ec05dd4f7ca3b960da3c6"
closed_at: 2026-11-30T09:49:42Z
close_reason: "Merged to main at 73cb2ca; receipts on Issue #86 comment 7274732110"
---

## Description
SOURCE: Issue #86 P2 (verbatim): Fix weak tests. Some suites pass with zero assertions when their processes are absent, GoldRush smoke tests use assert true, and the pipeline golden tests are skipped. There are no dedicated test files for the CMS connectors or the circuit breakers. OPENED: 2026-11-23. STATE: OPEN — partially addressed across the arc (41 stub-certifying tests deleted with their stubs; new subsystems carry real tests; suite 1144 -> 1256) but the suite has never been green and the item was never closed by a receipt. NEXT ACTION: a test-integrity pass scoped against the current tree, not the 2026-11-23 text.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T09:49:42Z status: open -> closed

## Links


## Comments

### 2026-11-30T07:13:17Z cosmo
Scoped 2026-11-30 in BACKLOG-PHASE-DESIGN.md, census at main 7a26d98. Verdict: charge verified with a named list T1-T8 — Goldrush smoke assert-true x3, overlay task assert-true x3, nonce_bloom both-branches-pass test, 37 zero-assertion skip-guard tests in 4 files, golden tests hard-skipped, AMQP flow moduletag :skip making its own broker gate dead, missing per-connector tests (7 connectors) and missing circuit-breaker test files entirely, plus the type-only pattern (T8) commissioned as an in-branch scan with a stated method (no unexecuted count claimed). Decisions B11-B13; branches 3 and 5 of 5. State stays OPEN.

### 2026-11-30T09:02:05Z cosmo
Progress 2026-11-30: tests-first half of Q-17 landed — backlog phase merge 3 of 5, main 807c36b (branch backlog/breaker-tests-first, tip bca8e57). 21 characterization tests on main; suite 27 failures byte-identical to env baseline; BOOT_OK. Receipt: Issue #86 comment 7273651714. Q-17 stays OPEN — closes when branch 5 (backlog/test-integrity) lands.

### 2026-11-30T09:49:42Z cosmo
CLOSED by backlog merge 5/5: backlog/test-integrity merged to main at 73cb2ca (tree 49eca6a3), receipts on Issue #86 comment 7274732110. Silence bar verified on the merged tree (0 assert true, 0 unnamed skip guards); suite 1,364 tests / 27 failures fully accounted by name (23 baseline + the 4 merge-4 pin flips, which stay as named failures until the pins are rewritten); the 3 S4 routing-chain baseline failures branch 5 closed stay closed on the merged tree; BOOT_OK. The four #86 backlog checkboxes (Q-14–Q-17) were ticked in the same pass, diff-verified.
