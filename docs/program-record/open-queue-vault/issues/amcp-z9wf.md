---
id: amcp-z9wf
title: "Q-12 Missing ErrorView module: /mcp 500s masked by a second crash (ride-along R2)"
status: closed
priority: 2
type: bug
labels: [q-12, ride-along-r2, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T06:21:54Z
content_hash: "sha256:b9a591412d3ddb5b43d47b49853f14a099d8451ff28127fc1a56a8fdeb7d9fcd"
assignee: cosmo
closed_at: 2026-11-30T06:21:54Z
close_reason: "Merged to main as b546f6a (mopup/ruled-slate); receipts Issue #86 comment 7270566558"
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §E item 8; MOP-UP-DESIGN.md ride-along R2. OPENED: 2026-11-27 (flagged during the Anubis probe). FINDING: config/config.exs:84 configures render_errors view Cybernetic.Edge.Gateway.ErrorView; no such module exists in lib/ — an endpoint 500 raises a second crash instead of rendering. RULING (Jay, 2026-11-29): R2 IN — build the missing ErrorView, matching the codebase's view conventions, with a test rendering a 500-class error through the configured view. STATE: RULED — cleanup branch mopup/ruled-slate pending merge on Jay's tap.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T06:21:54Z status: open -> closed

## Links


## Comments

### 2026-11-30T05:10:26Z cosmo
RULED by Jay 2026-11-29: R2 IN — build the missing ErrorView. Cleanup branch pending merge.

### 2026-11-30T06:21:44Z cosmo
CLOSED 2026-11-29 by merge b546f6a (mopup/ruled-slate, tip 0c60efa; tree d55f7a77 = branch tip tree, remote-verified). Bars re-verified on the merged tree; suite 29 = 27 baseline + 2 flake-controlled extras (VSMPathTest S2, CausalityTest special bar — tree-identity + 4/4 isolation each); BOOT_OK. Receipts: Issue #86 comment 7270566558.
