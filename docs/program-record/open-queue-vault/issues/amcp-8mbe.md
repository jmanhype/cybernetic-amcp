---
id: amcp-8mbe
title: "Q-02 S4 Service masked success: outage returned as {:ok, provider: :null}"
status: closed
priority: 2
type: bug
assignee: cosmo
labels: [q-02, mopup, mopup-branch-1, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T04:16:34Z
content_hash: "sha256:9ad51baa5ff68463096db77bc5a7cbfd6c0994220eedd8b84d0fed36d3255686"
closed_at: 2026-11-30T04:16:34Z
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §0 item 2; MOP-UP-DESIGN.md item 2 (decision M3, branch 1). OPENED: 2026-11-29. STATE: IN-FLIGHT — design done, WC running. FINDING: System4.Service route_episode/1 and analyze_episode/1 return {:ok, %{provider: :null, content: Service not available}} when the Service process is down (service.ex:57,68) — FR4.4 residual. Census: no production caller consumes either function; the harm is the masked shape is indistinguishable from a legitimate Null-provider result. NEXT ACTION: after WC, build branch 1 — both catches return {:error, :service_unavailable}, catch not widened.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T01:47:05Z status: open -> in_progress
- 2026-11-30T04:16:34Z status: in_progress -> closed

## Links


## Comments

### 2026-11-30T04:16:33Z cosmo
CLOSED by merge 4f07e1d (mop-up merge 1/3, tree 79ce8559). Receipts: Issue #86 comment 7268625750 (https://github.com/jmanhype/cybernetic-amcp/issues/86#issuecomment-7268625750). Bar (f) verified on merged tree.
