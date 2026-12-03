---
id: amcp-q661
title: "Q-29 Breaker call-timeout mismatch — slow/hung provider attempt kills the S4 Service by timeout exit"
status: closed
priority: 2
type: bug
labels: [gov:open, q-29]
created_at: 2026-11-30T18:59:49Z
created_by: cosmo
updated_at: 2026-12-02T18:24:10Z
content_hash: "sha256:6f2569107c2031fd17d4a970524b8c7ecec9d015e78cf1c7a7862e46b7986a4b"
closed_at: 2026-12-02T18:24:10Z
close_reason: "Merged to main 8babefe; verified on the merged tree (battery 41/41, suite vs 28-name baseline with 4 controlled extras, BOOT_OK). #86 comment 7354512819."
---

## Description
SOURCE: Q27-DESIGN-WC-REVIEW.md finding M2 (executed on pristine main 638441d, WC probe 2); adopted as a queue item by Jay 2026-11-30 (gate G3). FINDING: AdaptiveCircuitBreaker.call/3 defaults to a 5,000 ms GenServer.call timeout (lib/cybernetic/core/resilience/adaptive_circuit_breaker.ex:86); Cybernetic.VSM.System4.Service passes no timeout (service.ex:319); the provider stack allows 30 s connect + 30 s recv x 3 retries with backoff. Executed consequence: a slow or hung provider attempt kills the analyze caller with a {:timeout, {GenServer, :call, [...]}} exit, and the breaker dies afterwards via the start_link link (noproc). So even after Q-27's fix (fast provider failures degrade gracefully), a provider that hangs or answers slowly still kills the Service and every linked breaker through the timeout door. IMPACT: caller-killing exposure on slow-provider behaviour; distinct mechanism from Q-27 (throw) and Q-28 (Router fallback policy). STATE: OPEN. NEXT ACTION: ruling on scope/shape when Jay rules it — e.g. price a Service-side timeout >= the provider budget passed to AdaptiveCircuitBreaker.call/3 at service.ex:319, with a test — explicitly NOT in the Q-27 build (Q27-DESIGN-V2.md §3/§8).

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T18:24:10Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:14:33Z cosmo
Census + design complete 2026-12-01: Q29-DESIGN.md (~/workspace/cybernetic-amcp-audit/Q29-DESIGN.md). Worst case per provider attempt ~194s (3 attempts x (30s timeout + 30s recv_timeout) + <=14s backoff) vs the 5,000ms Breaker.call default — a ~21-39x mismatch; at the timeout the Service dies mid-handle_call and takes all four linked breakers with it, and the attempt is never recorded. Recommendation: Option B (one named derived attempt budget passed explicitly; the Service outer 30s confronted as D3). Decisions D1-D5 await Jay. Status stays OPEN.

### 2026-12-02T18:24:10Z cosmo
MERGED 2026-12-02 — main 8babefe (tree 2c5f74da, remote-verified), on Jay's tap (11:51 CT). Breaker attempts run as supervised tasks under BreakerTaskSupervisor with a 250s default deadline recording :attempt_timeout; Service chain async; breakers reparented under the static BreakerSupervisor. Gate 6 proven on the merged tree: targeted battery 41/41 incl. Q-27 acceptance; suite 1,428 tests / 32 failures = 28 baseline names + 4 flake-controlled extras (RouterFallback Gate 8ii/8iii hackney hang class, isolation all-pass; VSMPathTest AMQP reconnection load-order artifact, execution-proven; PhantomReferenceBarTest flagging only the BreakerTaskSupervisor registered supervisor name — allowlist reconciliation is a separate follow-up, not edited here). BOOT_OK with all Q-29 tree checks ALIVE. Receipt: GitHub issue #86 comment 7354512819.
