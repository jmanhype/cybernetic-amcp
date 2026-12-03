---
id: amcp-l1vp
title: "Q-07 Phase 3 deviation #3: injectable opts[:now] clock in Pipeline.set_status/3"
status: closed
priority: 2
type: decision
assignee: cosmo
labels: [q-07, phase3-deviation-3, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T06:21:53Z
content_hash: "sha256:7fc9569904738ebd50d4fddfebf9ebc2fdbf9960571a815e2d0e41cf87cd6568"
closed_at: 2026-11-30T06:21:53Z
close_reason: "Merged to main as b546f6a (mopup/ruled-slate); receipts Issue #86 comment 7270566558"
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §E item 1. OPENED: 2026-11-28. FINDING: pipeline.ex:1033 Keyword.get(opts, :now, DateTime.utc_now()), documented at :197 as an operator/test clock; flagged by the Phase 3 builder as a possible backdoor (a caller can backdate/forge promotion-gate timing). RULING (Jay, 2026-11-29): STRIKE the injectable opts[:now] clock from Pipeline.set_status/3 — no replacement backdoor; callers/tests use honest time or their own test-layer stubbing. STATE: RULED — cleanup branch mopup/ruled-slate pending merge on Jay's tap.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T06:21:53Z status: open -> closed

## Links


## Comments

### 2026-11-30T05:10:26Z cosmo
RULED by Jay 2026-11-29: STRIKE the injectable opts[:now] clock from Pipeline.set_status/3. Cleanup branch pending merge.

### 2026-11-30T06:21:44Z cosmo
CLOSED 2026-11-29 by merge b546f6a (mopup/ruled-slate, tip 0c60efa; tree d55f7a77 = branch tip tree, remote-verified). Bars re-verified on the merged tree; suite 29 = 27 baseline + 2 flake-controlled extras (VSMPathTest S2, CausalityTest special bar — tree-identity + 4/4 isolation each); BOOT_OK. Receipts: Issue #86 comment 7270566558.
