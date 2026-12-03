---
id: amcp-9e6s
title: "Q-14 Issue #86 P1: #78 deployment fixes"
status: closed
priority: 1
type: task
labels: [q-14, issue-86-p1, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T08:23:09Z
content_hash: "sha256:5fc0e3e75f9ab3c007c0b8e107a3b6f20babbd34f35fa6a7c5eaae5e4cac383b"
closed_at: 2026-11-30T08:23:05Z
close_reason: "Merged to main at e609f20; receipts on Issue #86 comment 7272838154"
---

## Description
SOURCE: Issue #86 P1 (verbatim): Fix the deployment story. Postgres image is not the pgvector pg17 #78 claims; the docker .env.example omits JWT_SECRET/PASSWORD_SALT and leaves SECRET_KEY_BASE/HMAC empty, which production config validation rejects; the README points at a different compose path with extra manual steps; Redis requires a password its health check does not use. (#78). OPENED: 2026-11-23 (on #86). STATE: OPEN — never scoped into a remediation phase. NEXT ACTION: scope as its own small phase or fold into a future deployment pass; #86 stays open carrying it.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T08:23:05Z status: open -> closed

## Links


## Comments

### 2026-11-30T07:13:17Z cosmo
Scoped 2026-11-30 in BACKLOG-PHASE-DESIGN.md (~/workspace/cybernetic-amcp-audit/), census at main 7a26d98. Verdict: all four charged defects verified STILL PRESENT (pg16 image at docker-compose.yml:25; docker/.env.example omits JWT_SECRET/PASSWORD_SALT and fails prod boot validation; README.md:51 points at nonexistent config/docker path; Redis healthcheck lacks auth vs --requirepass). Decisions B1-B3; branch 1 of 5 (backlog/deployment-fixes). Jay's ruling pending on B2 (move image to pg17 vs correct the claim). State stays OPEN per governance.

### 2026-11-30T08:23:05Z cosmo
CLOSED 2026-11-30 by merge e609f20 (backlog/deployment-fixes, backlog phase merge 1 of 5; tree 898e437a = branch tip tree). Bars re-verified on the merged tree: [REDACTED — Q-40 scrubbed default]/pg16/config-docker greps all zero, pg17 image present, diff = exactly the branch's six files, BOOT_OK soak. Receipt: Issue #86 comment 7272838154 (https://github.com/jmanhype/cybernetic-amcp/issues/86#issuecomment-7272838154). Carried limits: compose stack parse-verified only; Redis healthcheck unexecuted on this VM (no Redis binary).
