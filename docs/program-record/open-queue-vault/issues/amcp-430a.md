---
id: amcp-430a
title: "Q-38 Q-26 residuals — Health.Monitor check_rabbitmq/0 and check_prometheus/0 exit behaviour unexamined; ControlSupervisor bare Service.stats() call (control_supervisor.ex:1199) never exit-audited"
status: closed
priority: 3
type: task
labels: [gov:open, q-38]
created_at: 2026-12-03T02:11:07Z
created_by: cosmo
updated_at: 2026-12-03T10:32:47Z
content_hash: "sha256:a62b14c06253ba0dbf1a60d1340ffa5f3c6bc2dcf2615c23c3152d5708ed2d0b"
closed_at: 2026-12-03T10:32:47Z
close_reason: "Merged to main as d5996aa (tree 51814462), remote-verified 2026-12-03. Receipt on #86."
---

## Description
SOURCE: CLOSING-SLATE.md lines 7+8 (ruled QUEUE as ONE residuals item by Jay 2026-12-02 20:10 CT); Q26-DESIGN-V2.md:42, :129 (line 7), :44, :125, :172 (line 8, reviser pick 5). FINDING: check_rabbitmq/0 and check_prometheus/0 are try/rescue-only; their libraries' exit behaviour is unexamined, so the Health tree's 'survives absent subsystems' claim explicitly does not cover them. ControlSupervisor's bare Service.stats() call at lib/cybernetic/vsm/system3/control_supervisor.ex:1199 was excluded from Q-26 by name and never exit-audited. NEXT ACTION: read-only execution probes; a small fix only if a probe finds an exit path.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T10:32:47Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:27:45Z cosmo
Probe complete (read-only, code at 65b5c2d): ~/workspace/cybernetic-amcp-audit/SLATE-L78-PROBE.md, evidence in q38-probe-evidence/. Verdicts: check_prometheus/0 CERTIFIED SAFE (absent returns {:error,:econnrefused}; hung bounded ~5s to :unhealthy; Monitor survived 5 cycles in situ). check_rabbitmq/0 FIX NEEDED on the stall mechanism (absent broker safe — returns {:error,:econnrefused} — but a silent TCP-accepting broker blocks AMQP.Connection.open >=45s and wedges the real Monitor inside its first cycle, unresponsive to calls). ControlSupervisor Service.stats() at cs:1199 FIX NEEDED, exit path demonstrated (absent safe via stats' internal noproc catch; hung Service exits caller at 5001ms {:timeout,{GenServer,:call,[Service,:stats,5000]}}; mid-call crash exits caller likewise; no catch/trap_exit anywhere in the CS chain). One small fix build warranted (bound rabbitmq connect + catch :exit at cs:1199). Status stays OPEN.

### 2026-12-03T08:53:23Z cosmo
Q-38 BUILD LANDED 2026-12-03 (branch fix/q38-health-residuals, tip 8d48014, off main 6279a25; NOT merged, NOT pushed — awaits Jay's merge tap). Scope exactly the SLATE-L78-PROBE's two FIX-NEEDED verdicts; check_prometheus/0 CERTIFIED SAFE by the probe and untouched.

Commits: 2aa75d9 fix(health) bound the RabbitMQ check; 8d48014 fix(system3) catch :exit at the audit Service.stats() call site. Files: lib/cybernetic/health/monitor.ex, lib/cybernetic/vsm/system3/control_supervisor.ex + 2 new test files (6 tests).

Fix shapes (Q-26 mechanism-matched pattern): (a) check_rabbitmq — the failure is a BLOCK, not an exit: the AMQP connection attempt now runs in a spawned, monitored (never linked) process under a 5s bounded wait; :unhealthy on expiry/opener death. Absent-broker and no-URL shapes unchanged. (b) cs:1199 — build_audit_report/3 now calls audit_s4_service/0, catch :exit reason-matched: noproc -> %{error: "Service not running"} (callee's wording), timeout/other -> %{error: "Service not responding"} (probe-prescribed).

Reproduction on pristine 6279a25 (probe's own scripts): silent broker wedged the real Monitor (alive at 12s, detailed_status timed out at 3s, no cycle completed); Service.stats caller-shape exits at 5001ms (hung) and 9ms (mid-call crash). Post-fix: stall probe answers detailed_status with rabbitmq :unhealthy and last_check set; 6/6 new regression tests green.

Verification: targeted (health + system3) 67 tests 0 failures. Full suite run 1 (peak 6-builder contention, load 13-30): 1458 tests / 84 failures = 7 baseline + 77 extras, all extras flake-controlled (isolation batch 1: 91 tests 0 failures; batch 2 rerun: 68 tests 2 failures — MAGGAdapter + AuthConcurrency, both fail on pristine control too). Full suite run 2 (post-VM-reboot rebuild): 1458 tests / 12 failures = all 7 baseline names + 5 extras (VSMPathTest AMQP reconnection — rotating no-broker family; AuthConcurrency x2 — file fails on pristine; RouterFallback Gate 8ii/8iii — documented hackney-hang class, isolation-passed), disclosed unsoftened; list in failures-q38-branch.txt. BOOT_OK (all six P0 checks ALIVE incl. ControlSupervisor).

Deviations: environmental only — VM reboot mid-verification wiped /var/tmp (build copy + PG); build copy rebuilt from the committed worktree, PG re-provisioned identically by the platform/sibling builders; all post-reboot results are on the identical committed tree (tip 8d48014). Status stays OPEN pending Jay's merge tap.
