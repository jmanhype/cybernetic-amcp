---
id: amcp-ag54
title: "Q-04 SemanticContainer post-create mutations are ETS-only (lost on restart)"
status: closed
priority: 2
type: bug
assignee: cosmo
labels: [q-04, mopup, mopup-branch-2, phase4-gap, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T04:35:26Z
content_hash: "sha256:5c7775d581f7716bfa4e2ba782a00a3dc7e8668fce7525a85746fab6fd1c0199"
closed_at: 2026-11-30T04:35:26Z
close_reason: "Merged: mop-up branch 2 (04ee9a0); receipts #86 comment 7268907014"
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §0 item 4 + §E item 7; MOP-UP-DESIGN.md item 4 (decision M5, branch 2). OPENED: 2026-11-28 (named by Phase 4 builder); in mop-up scope 2026-11-29. STATE: IN-FLIGHT. FINDING: update_metadata/2, attach_capabilities/2, set_policy/2 write :ets.insert only, no Repo write — post-create metadata/policy changes do not survive restart. The three functions have zero callers in lib/ and test/ today. NEXT ACTION: after WC, build branch 2 — mutations reuse create's upsert persist path and failure policy verbatim; bar is restart-survival.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T01:47:05Z status: open -> in_progress
- 2026-11-30T04:35:26Z status: in_progress -> closed

## Links


## Comments

### 2026-11-30T04:35:26Z cosmo
CLOSED by mop-up merge 2/3: merge 04ee9a0 (tree 0ce534e4), receipts Issue #86 comment 7268907014. Bars (b)-(e) verified on merged tree: restart survival x3 mutations, derived fields byte-identical, forced Repo error honest + ETS unmutated, degraded mode pinned/named lossy.
