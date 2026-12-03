---
id: amcp-m9w6
title: "Q-27 S4 Service — provider network error kills the caller (bad return value exit) instead of degrading to fallback"
status: closed
priority: 2
type: bug
labels: [gov:closed, q-27]
created_at: 2026-11-30T15:21:30Z
created_by: cosmo
updated_at: 2026-12-01T15:43:07Z
content_hash: "sha256:feeebc1e89d003e3f88a3ea72b123af7b5956d8e79275cc8ea16f7f1037fdf1f"
closed_at: 2026-12-01T15:43:07Z
close_reason: "Fixed and merged to main as 2a5e070; receipt #86 comment 7316386236"
---

## Description
SOURCE: exposed by the Q-24 fix (branch fix/q24-rate-limiter-medium, 2026-11-30) — the :medium CaseClauseError had masked it; confirmed again on the merged tree at main 638441d. FINDING: Cybernetic.VSM.System4.Service.analyze_episode/1 (lib/cybernetic/vsm/system4/service.ex:67) attempts a real provider call; when the provider returns {:error, {:network_error, ...}}, that shape propagates as a GenServer bad return value and the caller's GenServer.call EXITS instead of the Service degrading to its provider-fallback chain / a graceful {:error, ...} return. Executed evidence (merged-tree suite, failures-q24-merge.txt): 'exited in: GenServer.call(Cybernetic.VSM.System4.Service, {:analyze, %Episode{priority: :medium}}, 30000) — (EXIT) bad return value: {:error, {:network_error, {:tls_alert, {:unknown_ca, ...}}}}'. The error path runs through the :s4_provider_anthropic AdaptiveCircuitBreaker caller path. TRIGGER on this VM: TLS unknown_ca through the MITM egress (stock Erlang SSL does not trust the proxy CA); whether an HTTP-level provider error (e.g. 401) takes a handled path is UNPROVEN. IMPACT: the two S4 tests un-gated by Q-24 — test/integration/s4_multi_provider_test.exs:208 'end-to-end episode analysis with provider fallback' and :334 'telemetry events are emitted during analysis' — fail on this defect until it is fixed; that visible failure is deliberate (Jay's ruling 2026-11-30: merge Q-24, queue this as Q-27, suite tells the truth). STATE: OPEN. NEXT ACTION: scope the fix at the Service/breaker seam (provider network errors degrade to fallback/graceful error) when Jay scopes it.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-01T15:43:07Z status: open -> closed

## Links


## Comments

### 2026-11-30T17:29:45Z cosmo
Scoped 2026-11-30: census + design at ~/workspace/cybernetic-amcp-audit/Q27-DESIGN.md (code verified at 638441d, mechanism execution-proven with a stubbed {:network_error, :stubbed} — no live network). Root cause: Service.attempt_providers signals provider failure by throw(error) (service.ex:329); AdaptiveCircuitBreaker.execute_and_handle_result/2 catches raises and :exit but has no catch :throw (adaptive_circuit_breaker.ex:270-308), so OTP treats the thrown {:error, _} as the handle_call return -> breaker terminates {:bad_return_value, ...}, the Service dies with it, fallback never runs, and the breaker records no failure. Exposure: all 4 HTTPoison providers, every error shape (not just network/TLS). Recommendation: Option B — catch :throw at the breaker seam (sole caller of Breaker.call is service.ex:319). 5 decisions (D1-D5) await Jay's ruling; status stays OPEN.

### 2026-11-30T18:59:53Z cosmo
Design v2 written 2026-11-30: ~/workspace/cybernetic-amcp-audit/Q27-DESIGN-V2.md (v1 Q27-DESIGN.md md5 310844695101706ae66bfa0cc735b151, byte-unchanged). WC pass on v1 (Q27-DESIGN-WC-REVIEW.md): 9 SURVIVES / 2 WEAKENED / 2 REFUTED + findings M1 (breaker handle_info has no catch-all — any stray message kills the breaker, and the Service via the link) and M2 (breaker call-timeout mismatch). Jay adopted WC gates G1-G5 in full 2026-11-30: G1 catch-all IN SCOPE for the Q-27 build (same file as Option B's catch :throw; Bar 2 restated — both acceptance tests pass with no test edits, conditional on BOTH fixes); G2 closed-port Service tests specify proxy-env scrubbing, pristine expectation stated exactly; G3 M2 explicitly OUT of this build, queued as Q-29 (amcp-q661), all caller-survival claims carry the 'fast failures' qualifier; G4 caller census printed beside D3 (analyze_episode/1 has zero lib/ callers; production runs the Router path); G5 half-open throw test added. D3's Router exclusion queued as Q-28 (amcp-yhu6) — the live-path defect. D1-D5 stand as recommended in v1/v2. Status stays OPEN — build awaits Jay's approval of v2 + D1-D5.

### 2026-12-01T15:43:06Z cosmo
CLOSED by merge 2a5e070 (branch fix/q27-breaker-throw-seam, tip 8fc14be) on Jay's approvals 2026-11-30 (v2 + build, gates G1–G5) and 2026-12-01 (one-line telemetry-handler test fix + merge). Seam fix + handle_info catch-all + D4 spec amendment landed; both acceptance tests green on the merged tree; full suite back to the 23 baseline names + flake-controlled extras only. Receipt: issue #86 comment 7316386236.
