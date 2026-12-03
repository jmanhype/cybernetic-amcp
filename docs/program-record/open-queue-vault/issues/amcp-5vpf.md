---
id: amcp-5vpf
title: "Q-01 DatabaseTool counterfeit: database.analyze fabricates its metrics"
status: closed
priority: 0
type: bug
assignee: cosmo
labels: [q-01, mopup, mopup-branch-1, gov:closed]
created_at: 2026-11-30T01:46:44Z
created_by: cosmo
updated_at: 2026-11-30T04:16:34Z
content_hash: "sha256:348744f43d7d2bc1aa8e2705491cacca23e4b4ce7f5a21ac3c3264d0c062b857"
closed_at: 2026-11-30T04:16:33Z
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §0 item 1; MOP-UP-DESIGN.md item 1 (decisions M1/M2, branch 1 mopup/served-honesty). OPENED: 2026-11-29. STATE: IN-FLIGHT — mop-up design done, WC pass running 2026-11-29. FINDING: the entire database.analyze operation is fabricated — calculate_metrics/2 returns :rand.uniform(100) per metric, plus hard-coded row_count 10000, size_bytes 1048576 and a constant statistics block (database_tool.ex:380-384). Served to external MCP clients at main 07d0c17. NEXT ACTION: WC verdict lands -> Jay rules M1 (closed metric vocabulary computed for real; unknown metric = error) and M1a (per-column pg_stats: recommended OUT) -> build branch 1. Probe P2 (pg stats readability via app Repo role) gates the M1 vocabulary.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T01:47:05Z status: open -> in_progress
- 2026-11-30T04:16:34Z status: in_progress -> closed

## Links


## Comments

### 2026-11-30T04:16:33Z cosmo
CLOSED by merge 4f07e1d (mop-up merge 1/3, tree 79ce8559). Receipts: Issue #86 comment 7268625750 (https://github.com/jmanhype/cybernetic-amcp/issues/86#issuecomment-7268625750). Bars (a)-(e),(g) verified on merged tree.
