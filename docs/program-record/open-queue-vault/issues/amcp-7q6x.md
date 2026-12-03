---
id: amcp-7q6x
title: "Q-08 Phase 3 deviation #5: governance seed activates at boot, bypassing shadow floors"
status: closed
priority: 2
type: decision
assignee: cosmo
labels: [q-08, phase3-deviation-5, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T06:21:54Z
content_hash: "sha256:5b44ae83bbc5f4e47743948eeee444e6ff6f2f580063e16290b950ebbbc98e2c"
closed_at: 2026-11-30T06:21:53Z
close_reason: "Merged to main as b546f6a (mopup/ruled-slate); receipts Issue #86 comment 7270566558"
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §E item 2. OPENED: 2026-11-28. FINDING: seed_governance_rules/1 (pipeline.ex:487-489) activates governance rules from boot, bypassing the §6.3 shadow floors Phase 3 itself built. Recorded rationale: detector corpus, never fed/evaluated. RULING (Jay, 2026-11-29): STRIKE the boot bypass — the governance seed is born in :shadow status like every other artifact, subject to the same floors; tests that relied on the activation promote honestly or assert shadow state. STATE: RULED — cleanup branch mopup/ruled-slate pending merge on Jay's tap.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T06:21:54Z status: open -> closed

## Links


## Comments

### 2026-11-30T05:10:26Z cosmo
RULED by Jay 2026-11-29: STRIKE the boot bypass — governance seed born in :shadow, same floors as every artifact. Cleanup branch pending merge.

### 2026-11-30T06:21:44Z cosmo
CLOSED 2026-11-29 by merge b546f6a (mopup/ruled-slate, tip 0c60efa; tree d55f7a77 = branch tip tree, remote-verified). Bars re-verified on the merged tree; suite 29 = 27 baseline + 2 flake-controlled extras (VSMPathTest S2, CausalityTest special bar — tree-identity + 4/4 isolation each); BOOT_OK. Receipts: Issue #86 comment 7270566558.
