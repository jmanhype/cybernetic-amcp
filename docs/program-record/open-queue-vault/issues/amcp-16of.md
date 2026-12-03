---
id: amcp-16of
title: "Q-26 Health.Monitor check_memory_system/0 uncaught GenServer.call exit kills the Monitor cycle (minimal tree)"
status: closed
priority: 3
type: bug
labels: [q-26, gov:closed]
created_at: 2026-11-30T09:49:48Z
created_by: cosmo
updated_at: 2026-12-02T16:22:46Z
content_hash: "sha256:3d54748bd307ff04eaf44e81cfbd05863b0bc85e823c2f1f272b7f94e2bacf13"
closed_at: 2026-12-02T16:22:44Z
---

## Description
SOURCE: backlog branch 4 (alert-sink) build observation, 2026-11-30. FINDING: Cybernetic.Health.Monitor's legacy check_memory_system/0 does not catch the GenServer.call exit raised when S4 Memory is not booted, which kills the Monitor's 5s cycle before any later step in the minimal test tree. Pre-existing; branch 4 deliberately did not fix it (out of scope) and placed its health emitter first in the cycle as the workaround. In the full tree Memory is booted and the boot soak is clean — no production impact observed. STATE: OPEN. NEXT ACTION: catch the exit (or guard on process presence) when scoped.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-02T16:22:44Z status: open -> closed

## Links


## Comments

### 2026-12-02T05:14:21Z cosmo
Census + design complete 2026-12-01: Q26-DESIGN.md (~/workspace/cybernetic-amcp-audit/Q26-DESIGN.md). Root cause pinned at monitor.ex:336-348 — check_memory_system wraps Memory.stats/0 (bare GenServer.call, memory.ex:91-93) in try/rescue, which does not catch the :noproc exit; cycle dies, results discarded, reschedule never runs. Sibling sweep: check_s4_service is a masked-absence sibling (absent S4 reports :healthy via Service.stats' error map); disksup/memsup calls are an unverified same-shape pair behind the defect. Recommendation: Option C — one safe-call helper in monitor.ex covering all in-tree checks, absent reported as :down. 5 decisions (D1-D5) await Jay. Status stays OPEN.

### 2026-12-02T16:22:44Z cosmo
MERGED 2026-12-02 as main c7dfedd (tree 2fbc0154, byte-identical to branch tip 88a89b5). Merged-tree suite: 1,386 tests, 24 failures, all baseline names, zero extras; targeted health battery 16/16; BOOT_OK. Receipt: #86 comment 7351854384.
