---
id: amcp-upkb
title: "Q-03 Audit sanitizer crashes on struct payloads (Phase 3 deviation #6)"
status: closed
priority: 1
type: bug
assignee: cosmo
labels: [q-03, mopup, mopup-branch-2, phase3-deviation-6, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T04:35:26Z
content_hash: "sha256:b62c634e54f3e6b2c316c0f6f90587560aea506dcbb16b2cf543ba39f222002c"
closed_at: 2026-11-30T04:35:26Z
close_reason: "Merged: mop-up branch 2 (04ee9a0); receipts #86 comment 7268907014"
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §0 item 3 + §E item 3; MOP-UP-DESIGN.md item 3 (decision M4, branch 2 mopup/data-integrity). OPENED: 2026-11-28 (as Phase 3 deviation #6); entered mop-up scope 2026-11-29. STATE: IN-FLIGHT. CROSS-REFERENCE: this IS Phase 3 deviation #6 — one item, not two. FINDING: Audit.Log json_safe/1 (audit/log.ex:657-671) has no struct clause; any struct payload (DateTime proven by execution) raises Protocol.UndefinedError inside the Audit.Log process via the record/2 cast. 47 record/2 call sites. NEXT ACTION: after WC, build branch 2 — one struct clause (temporal/Decimal to ISO/string form, other structs to inspect), preserving the hash round-trip invariant.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T01:47:05Z status: open -> in_progress
- 2026-11-30T04:35:26Z status: in_progress -> closed

## Links


## Comments

### 2026-11-30T04:35:26Z cosmo
CLOSED by mop-up merge 2/3: merge 04ee9a0 (tree 0ce534e4), receipts Issue #86 comment 7268907014. Bars (a)+(f) verified on merged tree: struct payloads record/round-trip, Log survives; mixed pre/post-fix hash chain verifies.
