---
id: amcp-tl7n
title: "Q-37 Q-28 D7 — Router-side stall exposure: a slow/hung provider leg stalls the LLMBridge mailbox / HTTP request; Q-28 fallback amplifies across legs 2-4 (census first)"
status: closed
priority: 2
type: task
labels: [gov:open, q-37]
created_at: 2026-12-03T02:11:07Z
created_by: cosmo
updated_at: 2026-12-03T10:22:16Z
content_hash: "sha256:124423615b214854af508fbc490279723f9e2e93806c81db6a0c436280e86206"
closed_at: 2026-12-03T10:22:16Z
close_reason: "Merged to main as 2554bff (tree 7b62da0e), remote-verified 2026-12-03. Composition check passed (router.ex carries Q-36 + Q-37 intents). Receipt on #86."
---

## Description
SOURCE: CLOSING-SLATE.md line 6 (ruled QUEUE by Jay 2026-12-02 20:10 CT); Q28-DESIGN-V2.md:115 and decision D7 at :164 — the v2 recommended queueing it; Jay's approvals covered the build, never this item. FINDING: a slow or hung provider leg stalls the LLMBridge mailbox / HTTP request, and Q-28's fallback knowingly amplifies the stall across legs two through four. The exposure was accepted only as a recorded, queued risk. NEXT ACTION: census first (exposure shape, options, decisions), then a priced build only on Jay's ruling.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T10:22:16Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:20:53Z cosmo
Census delivered: ~/workspace/cybernetic-amcp-audit/SLATE-L6-DESIGN.md — Router path traced end-to-end at 65b5c2d; bounded legacy worst case ≈845s (≈14.1 min) per route/2, true worst case UNBOUNDED (uncapped provider Retry-After in anthropic/openai/together; no repo-set timeout on ReqLLM pipeline legs). Recommendation: Option B — per-leg deadline inside Router via existing BreakerTaskSupervisor, callers unchanged; decisions J1–J6 in the doc. Status stays OPEN pending Jay's ruling.

### 2026-12-03T08:42:20Z cosmo
Q-37 BUILD COMPLETE (branch only — not merged, not pushed). Branch fix/q37-router-leg-deadline off 6279a25, tip 8fe5e2c. Commits: d97fd0e test bars (red on pristine: 8 tests, 6 failures — Retry-After sleep inline at router.ex:336), 8fe5e2c fix. Option B per SLATE-L6 J1-J6: each Router leg runs as async_nolink task under existing BreakerTaskSupervisor, per-leg deadline leg_deadline_ms=260_000 (config/config.exs, J3 arithmetic printed), wraps entire leg (retries + Retry-After sleeps + timeout-free ReqLLM legs); expiry terminates task, leg returns {:error, :attempt_timeout}, classify_error -> :fallback, chain advances. Callers and provider modules byte-identical. Diff: router.ex + config/config.exs + new test file only. Verify: new tests 8/8 pass; targeted Router/Service/breaker suites 48 tests, only the 3 baseline RouterTest select_chain names fail; FULL suite 1460 tests, 37 failures = 7 baseline + 30 extras, ALL extras in the concurrent-builder load/EPERM flake family (Audit.Log /tmp 'not owner' writes, Goldrush, PolicyArtifacts, SOP, Oban, Auth timeouts) — pristine control of the same 13 files failed 18/88 with names a strict subset of the branch batch's, zero Router/Service names among extras; failures saved to failures-q37-branch.txt. BOOT_OK. Status stays OPEN pending merge ruling.
