---
id: amcp-gj9l
title: "Q-19 Residual phantoms: Handler.process/1 transport surface + S1 StatusManager ghost reference"
status: closed
priority: 3
type: task
labels: [q-19, re-matrix, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-12-02T19:24:15Z
content_hash: "sha256:f2cdcbb000bc2c7b12451d96a3b836514b1b3f340695e03a9f7aed076c9a1668"
closed_at: 2026-12-02T17:01:44Z
---

## Description
SOURCE: AXIOMATIC-DESIGN-REMATRIX-FINAL-2026-11-29.md §5 (phantoms); COMPONENT-INVENTORY-FINAL-2026-11-29.md §2. OPENED: 2026-11-29. STATE: OPEN. FINDING: FR8.3's transport surface (Handler.process/1) has zero production callers, unchanged since the 2026-11-27 census; S1 StatusManager is a ghost reference (named, not present). Both are honestly inventoried retentions, not hidden claims. NEXT ACTION: kill-or-wire ruling when Jay next scopes cleanup; no phase currently carries them.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T17:01:44Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:14:33Z cosmo
Census + design written 2026-12-01: ~/workspace/cybernetic-amcp-audit/Q19-DESIGN.md. Both references located at main 2a5e070. (A) StatusManager: message_handler.ex:193-196, live path via handle_status_update, nil-guarded fail-safe, module never existed (born in initial commit); recommendation A1 delete the reference. (B) Handler.process/1: real tested function, zero production callers since a3fee05 deleted its AMQP consumer; recommendation B1 keep + honest moduledoc. 4 decisions (D1-D4) await Jay's ruling. Status stays OPEN.

### 2026-12-02T17:01:44Z cosmo
MERGED 2026-12-02 as main e954454 (tree 1146f7b2). Allowlist bar green on the merged tree (targeted 40/40, in-suite green). Suite: 1,408 tests, 30 failures = 29 accounted + 1 flake-controlled ShadowVerdictTest extra (isolation 4/4). BOOT_OK. Receipt: #86 comment (see rulings log).

### 2026-12-02T19:24:15Z cosmo
Follow-up landed 2026-12-02 (Jay's ruling 12:47 CT): the phantom-bar allowlist was amended to add Cybernetic.Core.Resilience.BreakerTaskSupervisor — the registered Task.Supervisor name Q-29 added, flagged by this item's bar at the Q-29 merge and deliberately not edited there. Merge f60872b (tree 296933f3) on main; diff is the bar test file only (+7, test-only). Bar test passes on branch and merged tree; negative control still bites. Receipt: #86 comment 7356113728. Item stays CLOSED; queue unchanged 28 CLOSED / 2 OPEN of 30.
