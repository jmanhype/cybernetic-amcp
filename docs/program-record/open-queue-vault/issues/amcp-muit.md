---
id: amcp-muit
title: "Q-09 Phase 3 deviation #7: no path from Policy Gap finding to draft policy artifact"
status: closed
priority: 3
type: feature
labels: [q-09, phase3-deviation-7, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-12-02T16:34:33Z
content_hash: "sha256:65a49083ab9747499fa6910602103e1cd71a8213d63e44c1df6cf68a1c36d276"
closed_at: 2026-12-02T16:34:33Z
---

## Description
SOURCE: CLOSING-AUDIT-2026-11-29.md §E item 4. OPENED: 2026-11-28. STATE: OPEN — real gap, never scoped. FINDING: ReviewCycle judges Policy Gaps via PolicyIntelligence and drafts SOPs from SOP findings, but no code creates a draft policy artifact in the Pipeline from a Policy Gap finding — the §3.8 review loop's last mile is missing. NEXT ACTION: none until a phase scopes it; candidate for a future design pass.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T16:34:33Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:15:03Z cosmo
Census + design complete 2026-12-01: Q09-DESIGN.md (~/workspace/cybernetic-amcp-audit/Q09-DESIGN.md). Census headline: the Policy Gap finding carries a concrete proposal (review_cycle.ex:258-262) that is judged by recommend_governance/2 and then dropped — it is not even in the recorded :policy_finding payload (review_cycle.ex:457-465), so it is not recomputable from the log. The SOP arm of the same design step was built (SOPShim.from_finding/1); the policy arm was specified in PHASE-3-DESIGN-V2 §2.1 step 5 but never entered any branch scope. Recommendation: Option A — a PolicyDraft converter mirroring SOPShim, registering the proposal as a :draft artifact via Pipeline.register_artifact/2 with finding-seq provenance; 6 decisions (D1-D6) await Jay's ruling. Status stays OPEN.

### 2026-12-02T16:34:32Z cosmo
MERGED 2026-12-02 as main 1669716 (tree f83be2a8). Merged-tree suite: 1,400 tests, 27 failures = 24 baseline + 3 flake-controlled extras (PolicyIntelligenceScorersTest timing, RestartComponentTest, ControlSupervisorHealthTest; tree-identity + isolation controls, disclosed in receipt). Targeted 106/106; BOOT_OK. Receipt: #86 comment (see rulings log).
