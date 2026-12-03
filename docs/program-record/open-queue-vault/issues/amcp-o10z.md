---
id: amcp-o10z
title: "Q-15 Issue #86 P2: AuthManager hardening"
status: closed
priority: 2
type: task
labels: [q-15, issue-86-p2, gov:closed]
created_at: 2026-11-30T01:46:45Z
created_by: cosmo
updated_at: 2026-11-30T08:45:27Z
content_hash: "sha256:4cc1d9dc2a799672de01c903caa3d5ed4c5d3b76b57c3cba598424cbcccfb1fb"
closed_at: 2026-11-30T08:45:14Z
close_reason: "Merged to main at 63f12af; receipts on Issue #86 comment 7273297602"
---

## Description
SOURCE: Issue #86 P2 (verbatim): AuthManager hardening. Unknown usernames skip Argon2 verification (timing leak), lockout is in-memory only, and the audit integration is explicitly disabled. (#4, #5). Also closing audit §E item 10 (C21 verified still present at 07d0c17). OPENED: 2026-11-23. STATE: OPEN. NEXT ACTION: scope with the P2 backlog; per the Axiomatic Design analysis this is an Information-Axiom precondition, not hygiene.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-11-30T08:45:14Z status: open -> closed

## Links


## Comments

### 2026-11-30T07:13:17Z cosmo
Scoped 2026-11-30 in BACKLOG-PHASE-DESIGN.md, census at main 7a26d98. Verdict: all four C21 sub-charges verified STILL PRESENT in auth_manager.ex (timing leak :495-507, Argon2.no_user_verify unused; lockout in GenServer state only; audit literally disabled at :251; plaintext env passwords hashed at startup :604-645). Flake families (AuthManagerTest/AuthConcurrencyTest) distinguished from the defects: the defects are untested, not flaky. Census extras named: ETS-only sessions, refresh-mints-viewer fallback (B7 rider, Jay rules). Decisions B4-B7; branch 2 of 5 (backlog/auth-hardening). State stays OPEN.

### 2026-11-30T08:45:14Z cosmo
CLOSED 2026-11-30 by merge 63f12af (backlog/auth-hardening, backlog phase merge 2 of 5; merged tree 4fe49780 — branch files byte-identical to tip c7317db, diff vs prior main exactly the branch's seven files). Bars re-verified on the merged tree: full suite 1,291 tests, 28 failures = 27-name env baseline + 1 flake-controlled extra (ShadowVerdictTest arming; tree-identity + isolation 4/4 both refute regression); BOOT_OK soak with LockoutStore + AuthManager ALIVE. Receipt: Issue #86 comment 7273297602 (https://github.com/jmanhype/cybernetic-amcp/issues/86#issuecomment-7273297602).
