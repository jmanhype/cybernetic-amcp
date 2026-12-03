---
id: amcp-yhu6
title: "Q-28 Router path — no fallback on network errors (live traffic path)"
status: closed
priority: 2
type: bug
labels: [q-28, gov:closed]
created_at: 2026-11-30T18:59:49Z
created_by: cosmo
updated_at: 2026-12-02T17:26:33Z
content_hash: "sha256:5e18d9b10df2ce1aea86a725081b2df4ce7aca3d556aec86533c332636b6816a"
closed_at: 2026-12-02T17:26:33Z
---

## Description
SOURCE: Q27-DESIGN.md §3 (census at main 638441d) + Q27-DESIGN-WC-REVIEW.md W1/G4 (caller census). FINDING: production episode flow (Cybernetic.VSM.System4.LLMBridge, llm_bridge.ex:45-59; also GenerateController, PolicyIntelligence) goes through Router.route/2, not the S4 Service. That path never crashes — Router.do_try_provider/5 (router.ex:170-199) returns {:error, _} as a value and rescues exceptions into classified atoms — but Router.try_chain/4 only falls back for reasons in [:rate_limited, :timeout, :invalid_response, :circuit_open] (router.ex:134); a {:network_error, _} tuple hits the catch-all clause (router.ex:145-148) and is returned as a permanent failure. So on the LIVE traffic path, a provider network error never triggers fallback to the next provider. Caller census (WC, executed): Service.analyze_episode/1 has zero callers in lib/ (tests only), so Q-27's crash is on the tested path while THIS gap is the user-visible defect in production. IMPACT: any single-provider network failure is a hard failure for the request despite healthy providers remaining in the chain. STATE: OPEN. NEXT ACTION: ruling on which error reasons deserve fallback on the Router path (a policy question — which reasons are transient), then scope the fix when Jay rules it. Excluded from the Q-27 build per D3 (adopted 2026-11-30).

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T17:26:33Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:12:43Z cosmo
DESIGN LANDED 2026-12-01: ~/workspace/cybernetic-amcp-audit/Q28-DESIGN.md (census at main 2a5e070). Headline: the router.ex:134 whitelist matches almost nothing providers emit — :circuit_open has no producer in lib/, :rate_limited/:timeout arrive only from the Router's own conversions, :invalid_response from Ollama only; every returned tuple ({:network_error,_}, {:http_error,_,_}, :max_retries_exceeded, ReqLLM double-wrapped shapes) bypasses fallback. Router path has NO circuit breaker (0 matches) despite moduledoc + :s4 config claims. Recommendation: Option A — pure classify_error/1 at the Router seam, original reason preserved in telemetry; 8 decisions D1-D8 for Jay (policy shape, auth class, malformed class, raised-5xx, ReqLLM scope, policy home, stall-exposure queueing, backoff posture). Q-29 boundary stated: Router path has no GenServer.call; its stall exposure is a separate item per D7. Status stays OPEN pending Jay's ruling.

### 2026-12-02T17:26:33Z cosmo
MERGED 2026-12-02 as main 2f3570b (tree a9d6c3a1). Targeted: only the 3 baseline select_chain names fail; 14/14 fallback tests pass. Suite: 1,422 tests, 33 failures = 29 accounted + 4 flake-controlled extras (2 RouterFallbackTest Gate 8 hackney-hang timeouts — tree-identity blob-identical to branch tip + isolation all-pass; VSMPathTest rotating member; ShadowVerdictTest arming, isolation 4/4). BOOT_OK. Receipt: #86 comment (see rulings log).
