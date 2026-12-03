---
id: amcp-lysr
title: "Q-36 Router check_budget/2 rescues errors but not exits — a dead RateLimiter propagates an exit into the Router's caller"
status: closed
priority: 2
type: bug
labels: [gov:open, q-36]
created_at: 2026-12-03T02:11:06Z
created_by: cosmo
updated_at: 2026-12-03T10:12:05Z
content_hash: "sha256:43960ec3a1ace2975cb61d45969fa6fdd3211a0dc17a84bd6a9b6e555cd37c13"
closed_at: 2026-12-03T10:12:05Z
close_reason: "Merged to main as dd0cb53 (tree 8808adb6), remote-verified 2026-12-03. Full protocol in RULINGS-2026-11-28.md; receipt #86 comment 7374881738."
---

## Description
SOURCE: CLOSING-SLATE.md line 5 (ruled QUEUE by Jay 2026-12-02 20:10 CT); Q28-DESIGN-V2.md:20 (adjacent exposure noted by WC, out of Q-28 scope); Q-28 build report (found-but-unscoped). FINDING: check_budget/2 in the S4 Router rescues errors but not exits; a dead RateLimiter's exit propagates into the Router's caller. Q-26 fixed this exact catch-the-exit shape across the Health tree; this is the one named survivor of the class, in the live request path. NEXT ACTION: census/design, then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T10:12:05Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:20:47Z cosmo
Design delivered: ~/workspace/cybernetic-amcp-audit/SLATE-L5-DESIGN.md — census verified at 65b5c2d (check_budget/2 router.ex:417-427 rescue-only; RateLimiter.request_tokens is GenServer.call 5000ms at rate_limiter.ex:93; exit propagates route/2 -> LLMBridge/GenerateController/PolicyIntelligence, no provider attempted). Router audit exhaustive: 1 defect site + do_try_provider/5 examined/cleared as named residual (D5). Precedent: Service.check_rate_limit/1 service.ex:308-323 already catches exactly this, comment says matching Router fallback. Recommendation: Option A — catch :exit in check_budget/2 -> documented fallback :ok (+ warning log, D3 reviser pick). Decisions D1-D6 in doc. Status stays OPEN.

### 2026-12-03T08:55:10Z cosmo
Q-36 BUILT 2026-12-03 (Jay approved 2026-12-03 01:06 CT, parallel build). Branch fix/q36-router-budget-exit off main 6279a25, tip 3433c97 (NOT merged, NOT pushed). Commits: 16dcab6 fix(router): catch :exit in check_budget/2 (+10 lines, router.ex only, confined to check_budget/2 per design Option A / D1-D3: catch-all :exit -> Logger.warning + documented fallback :ok; no fabricated denial); 3433c97 test(router): new router_check_budget_exit_test.exs (async: false; dead limiter -> :ok + route to Null succeeds; hung limiter -> :ok after 5s timeout; live-limiter positive controls incl. drained budget -> {:error, :budget_exhausted} and try_provider conversion to :rate_limited). Reproduction-red on pristine PROVEN (q36-reproduction-red-pristine.log: catch_exit matched {:noproc, {GenServer, :call, [RateLimiter, {:request_tokens, :s4_llm, provider, :normal}, 5000]}} at both check_budget/2 and route/2; new tests 3-red/2-green on pristine). Targeted suites: 55 tests, only the 3 baseline RouterTest select_chain names fail. Full suite (1457 tests): 15 failures = all 7 baseline-7 names + 8 extras, ALL extras flake-proven: 5 pass on isolation re-run (RouterFallback Gate 8ii/8iii, MAGG real-server, VSMPath algedonic, AuthConcurrency token-validations); VSMPath AMQP-reconnection and CoordinatorTransportDispatch span fail IDENTICALLY on a pristine-tree control run; AuthConcurrency concurrent-authentications is a 5s AuthManager call timeout under 6-builder CPU contention (module has no Router path). First full-suite attempt (153 failures) was environmental collapse: /var/tmp filled during 6 concurrent suites (Postgres could not extend file: Operation not permitted, + 120 File.Errors) and a runtime restart wiped /var/tmp; suite re-run after recovery. Branch failure list: failures-q36-branch.txt (15 names). Boot soak: BOOT_OK, all 6 supervisor checks ALIVE. Status stays OPEN pending merge ruling.
