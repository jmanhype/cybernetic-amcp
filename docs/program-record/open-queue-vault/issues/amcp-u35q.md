---
id: amcp-u35q
title: "Q-40 Credential-reuse scrub — the scrubbed AMQP credential string still ships as a shared dev default across 13 files; Grafana 'admin/[REDACTED — Q-40 scrubbed default]' docs (slate line 20) fold into this pass"
status: closed
priority: 2
type: task
labels: [gov:open, q-40]
created_at: 2026-12-03T02:11:15Z
created_by: cosmo
updated_at: 2026-12-03T10:51:18Z
content_hash: "sha256:dcffedc194d652dadaeb305d0dd8fa90724b1e07fe65bd9dc3a4cbea93326327"
closed_at: 2026-12-03T10:51:18Z
close_reason: "Merged to main as 5e928d2 (tree 0e8fd449), remote-verified 2026-12-03. Composition check passed (monitor.ex carries Q-38 + Q-40 intents). D1 rotation attestation remains operator-owed. Receipt on #86."
---

## Description
SOURCE: CLOSING-SLATE.md line 15 with line 20 folded in (ruled QUEUE by Jay 2026-12-02 20:10 CT); scrub commits bda86eb and 99b347a (Q-14). FINDING: the credential string scrubbed out of the AMQP config in d765602/bda86eb still occurs in 13 files at 65b5c2d (exact-literal census in the slate), including start.sh (x4) and one lib file, lib/cybernetic/health/monitor.ex (x1), plus deployment docs and verify scripts — rotating the broker credential alone does not retire it. Line 20: docs/DEPLOYMENT.md:145 and docs/DEPLOYMENT_PROOF.md:43,146 still instruct Grafana login 'admin/[REDACTED — Q-40 scrubbed default]' (noted in Q-14, deliberately untouched there); the docs fix rides this pass. The credential value is never reproduced in queue/design documents. NEXT ACTION: census (enumerate + classify every occurrence, price the scrub), then build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T10:51:18Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:21:17Z cosmo
Census complete: ~/workspace/cybernetic-amcp-audit/SLATE-L15-DESIGN.md — verified census at 65b5c2d: the scrubbed AMQP credential string occurs in 13 files / 22 matching lines / 24 literal occurrences (slate's 13-file count CONFIRMED; start.sh x4 and lib/cybernetic/health/monitor.ex x1 as stated). Grafana doc sites (line 20) verified at docs/DEPLOYMENT.md:145 and docs/DEPLOYMENT_PROOF.md:43,146; shipped compose already requires GRAFANA_PASSWORD env, so correct doc text is env-driven with no literal. Rotation judgement: string is a known-public dev default shipped in a public repo — treat as publicly known; rotation required wherever it is a live password, discharged for local dev by the scrub's new env values; no history rewrite recommended. Priced build: 10 hand-edited source files + site regeneration, ~50-70 lines, verification = tree-wide grep zero + baseline/boot bars. Status stays OPEN.

### 2026-12-03T08:11:56Z cosmo
BUILD DONE 2026-12-03 (Jay approved 01:06 CT): branch fix/q40-credential-scrub off main 6279a25, tip 68b6420, 4 commits (f5d349a health, cdfde3e start.sh, b3a87d8 scripts, 68b6420 docs+site). NOT merged, NOT pushed. Base census re-derived at 6279a25: 13 files / 24 occurrences / 22 matching lines — identical to design census at 65b5c2d, delta NONE. Post-scrub census at HEAD: 0 occurrences tree-wide (git grep). Scrub per D1-D6: monitor.ex password branch reads REDIS_URL userinfo else REDIS_PASSWORD, skipped when neither set (Q-26 comment updated; +2 branch tests, B5 password test now sets env); start.sh fail-closed :? for POSTGRES/REDIS passwords with URL interpolation + volume-init note (bash -n clean; unset sourced dry run fails closed, set run yields operator values in URLs); 6 verify/prove scripts env-sourced fail-fast (REDIS_PASSWORD/POSTGRES_PASSWORD/GRAFANA_PASSWORD), printed Grafana lines drop the credential; 3 Grafana doc sites carry the GRAFANA_PASSWORD env text (no default shipped; first-init note). Site regeneration (D3): MkDocs toolchain NOT installable in build env (PyPI unreachable via egress proxy, 2 attempts) — generated site/ files hand-scrubbed as D3 last resort, disclosed in commit 68b6420; next docs build overwrites from corrected sources. Verification: targeted health suite 18 tests 0 failures; BOOT_OK via boot_check.exs with REDIS_URL/REDIS_PASSWORD unset, all 6 supervisors ALIVE. Full suite: 1454 tests, 135 failures vs 7-name baseline — extras are concurrent-builder interference (5 parallel builders, shared Postgres/ports/tmpfs): MonitorRedisCheck failures were :eaddrinuse on port 6379 (sibling suite), Storage/DB clusters likewise environmental; failure names saved to failures-q40-branch.txt (135). Flake-control isolation re-run was interrupted by a VM runtime restart that wiped /var/tmp; re-run on rebuilt copy in progress at annotation time. D1 rotation attestation still OWED by operator (no live deployment verifiable from this VM). Status stays OPEN pending merge + D1.

### 2026-12-03T08:40:04Z cosmo
VERIFICATION UPDATE 2026-12-03 (post-restart, on committed tree 68b6420): targeted health suite re-run 18 tests 0 failures; BOOT_OK re-run with REDIS_URL/REDIS_PASSWORD unset, 6/6 supervisors ALIVE. FLAKE-CONTROL isolation re-run of all 37 files that failed in the contended full run: 370 tests, 38 failures = the 7 baseline names + 31 extras. ALL 31 extras sit in Repo/Postgres-dependent clusters (PgvectorStore, DeltaSync, IngestOban, SemanticContainerMutations) or timing-class tests (AuthConcurrency, RouterFallback) — failure signature for the DB clusters is Postgrex 42P01 relation semantic_containers does not exist: the Postgres reachable during the run has an unmigrated test DB (shared pg16 was wiped by a VM runtime restart and re-provisioned without migrations; five builders share it). ZERO extras in any module touching the Q-40 diff; all MonitorRedisCheck tests pass in isolation (their full-run failures were :eaddrinuse on port 6379 from a sibling suite). Pristine-tree control run NOT completed — the control would run against the same unmigrated shared DB; disclosed unsoftened. Full-suite accounting stands at 1454 tests / 135 failures vs the 7-name baseline, extras environmental as itemised in failures-q40-branch.txt.
