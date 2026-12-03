---
id: amcp-ys1n
title: "Q-06 Algedonic S5 leg: System5.MessageHandler has no algedonic clause"
status: closed
priority: 2
type: bug
assignee: cosmo
labels: [q-06, mopup, mopup-branch-3, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T04:46:41Z
content_hash: "sha256:988ac3cb0bf9392ee1e25530e73dc66428489dcfcaad24d0275601e70b78976a"
closed_at: 2026-11-30T04:46:41Z
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §0 item 6; MOP-UP-DESIGN.md item 6 (decision M7, branch 3). OPENED: 2026-11-29. STATE: IN-FLIGHT. FINDING: the S3 algedonic leg is closed (coupling #3), but copies addressed to S5 land in generic dispatch ({:error, :unknown_operation}); Phase 2 removed the fan-out, so no live producer addresses S5 today — a handler-contract gap. S5 already consumes algedonic evidence via ReviewCycle over the audit log. NEXT ACTION: after WC, build branch 3 — algedonic clause = witness-and-acknowledge into the audit log; explicitly NOT a second intervention path (grep bar: no new report_algedonic caller outside S3).

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T01:47:06Z status: open -> in_progress
- 2026-11-30T04:46:41Z status: in_progress -> closed

## Links


## Comments

### 2026-11-30T04:46:41Z cosmo
CLOSED by merge 2c1610b (mop-up merge 3/3, tree 9c949064). Receipts: Issue #86 comment 7269069816 (https://github.com/jmanhype/cybernetic-amcp/issues/86#issuecomment-7269069816). Bars verified on merged tree: algedonic_witness_test 7/7 (both delivery shapes witnessed with S3's exact :algedonic_signal shape; duplicate -> :algedonic_duplicate, no storm-count inflation; witness down -> {:error, :witness_unavailable}; fall-through unchanged); AlgedonicWitness ALIVE as boot child; no new report_algedonic caller outside S3.
