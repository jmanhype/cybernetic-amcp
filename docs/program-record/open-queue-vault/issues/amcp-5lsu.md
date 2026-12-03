---
id: amcp-5lsu
title: "Q-24 RateLimiter check_budget_limits/3 missing :medium clause — crashes Service.analyze_episode/1"
status: closed
priority: 2
type: bug
labels: [gov:closed, q-24]
created_at: 2026-11-30T09:49:48Z
created_by: cosmo
updated_at: 2026-11-30T15:21:47Z
content_hash: "sha256:b14b7af97b52b248ec70c70a3c018938644bb3fc7204d04578aa0f2479eb93a1"
closed_at: 2026-11-30T15:21:47Z
---

## Description
SOURCE: backlog branch 5 (test-integrity) build finding, 2026-11-30. FINDING: Cybernetic.VSM.System4.RateLimiter.check_budget_limits/3 (lib/cybernetic/vsm/system4/llm/rate_limiter.ex:305) has no :medium clause, so a :medium budget check raises CaseClauseError and crashes Service.analyze_episode/1. Found by execution during branch 5's per-suite contract work; NOT fixed there (test-only scope). Two S4 analysis tests are gated behind the named :lib_blocked_rate_limiter_medium gate in test_helper and un-gate when this lands. Fix priced by branch 5: one line (:medium -> 2 beside :normal). STATE: OPEN. NEXT ACTION: one-line lib fix + un-gate the 2 tests, when Jay scopes it.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T15:21:47Z status: open -> closed

## Links


## Comments

### 2026-11-30T15:21:47Z cosmo
CLOSED by merge 2026-11-30: fix/q24-rate-limiter-medium merged to main at 638441d (tree ade07c54 = branch tip tree, byte-identical; diff vs prior main be34616 is exactly the branch's 4 files). Receipts on Issue #86 comment 7282869647. The :medium -> 2 clause landed at BOTH case sites (check_budget_limits/3 and consume_tokens/3 in lib/cybernetic/vsm/system3/rate_limiter.ex) plus typespec/moduledoc, with a regression unit test; crash proven before (CaseClauseError at the limiter, GenServer killed) and after (flow proceeds) during the build. The 2 gated S4 tests are un-gated and the :lib_blocked_rate_limiter_medium gate is removed tree-wide (grep: 0 references). Merged-tree verification: RateLimiter tests 3/3; full suite 1,365 tests, 26 failures = 23 baseline names + 2 expected Q-27 failures + 1 flake-controlled extra (VSMPathTest AMQP reconnection, documented no-broker family); BOOT_OK. The un-gating exposed the downstream provider-error defect, queued as Q-27 (amcp-m9w6) per Jay's 2026-11-30 ruling.
