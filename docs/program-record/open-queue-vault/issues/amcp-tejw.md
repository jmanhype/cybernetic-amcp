---
id: amcp-tejw
title: "Q-34 S2 Coordinator kills itself on its own transport dispatch — lane allocation GenServer.calls the Coordinator from inside the Coordinator"
status: closed
priority: 1
type: bug
labels: [gov:open, q-34]
created_at: 2026-12-03T02:11:02Z
created_by: cosmo
updated_at: 2026-12-03T06:43:21Z
content_hash: "sha256:a2a7e2e101b9696b9ffe4f1f87dd94ea9b3abcdffbe1b94b10253132d0462e3d"
closed_at: 2026-12-03T06:43:21Z
close_reason: "Merged to main as 5894c43 (fix/q34-coordinator-self-call); verified on merged tree; #86 comment 7370153326"
---

## Description
SOURCE: CLOSING-SLATE.md line 3 (ruled QUEUE by Jay 2026-12-02 20:10 CT); BASELINE-23-TRIAGE.md Seam C (proposed item 3). FINDING: handle_cast({:transport_message, ...}) runs MessageHandler.handle_message/3 in-process (lib/cybernetic/vsm/system2/coordinator.ex:87ff), whose reserve_slot/1 is a self-call (coordinator.ex:37 x message_handler.ex:251-256) — the Coordinator exits on its own dispatch. Most severe defect on the closing slate. NEXT ACTION: census/design (dispatch restructure), then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T06:43:21Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:21:25Z cosmo
Design delivered: ~/workspace/cybernetic-amcp-audit/SLATE-L3-DESIGN.md — full census at 65b5c2d (one in-process entry path, one fatal self-call: reserve_slot via coordinate operation only; release_slot self-cast safe; get_stats unreachable from handler chain; legit external reserve_slot callers = handler itself + tests, no other lib caller). Recommended: Option A in-process allocation via allocator injection. Decisions D1-D7 for Jay (incl. D5 self-targeting payload residual, D6 WC recommended yes). Status stays OPEN.

### 2026-12-03T03:34:18Z cosmo
WC DONE 2026-12-02 (Grok seat, grok-4.7-build): SLATE-L3-DESIGN-WC-REVIEW.md — 13 SURVIVES / 6 WEAKENED / 1 REFUTED / 1 UNVERIFIABLE of 21; 10 gates for a v2. D5 REFUTED (self-target livelock ships with Option A as sketched); seat also found a second, already-live s2 republication loop the census missed. Status stays OPEN pending Jay's gate ruling.

### 2026-12-03T03:46:15Z cosmo
V2 DESIGN READY 2026-12-02: ~/workspace/cybernetic-amcp-audit/SLATE-L3-DESIGN-V2.md — all 10 WC gates (Grok seat) folded. D5 REPLACED: the self-target livelock is closed in-build by construction (rebuilt fan-out emits no self-addressed key on any input); second already-live republication loop verified and in scope as hazard H2, closed by the same change. Residual R2 (atom-vs-string target-key disagreement) named for a separate queue item on approval. Decisions D1–D10 as amended; Bars 1–7. Awaiting Jay's approval: approve v2 + authorize the Q-34 build as recommended. Status stays OPEN.

### 2026-12-03T04:59:57Z cosmo
Q-34 BUILD DONE 2026-12-02 (Jay approved v2 + build 22:13 CT; D1-D10 as amended, RP1-RP4 riding). Branch fix/q34-coordinator-self-call tip 61fa309 (2 commits: f8414e6 test suite, 61fa309 fix), worktree ~/workspace/amcp-wtq34, off main 65b5c2d. NOT merged, NOT pushed — status stays OPEN pending Jay's merge tap.

Diff vs bar: exactly 2 lib files (coordinator.ex, message_handler.ex) + 1 NEW test file (coordinator_transport_dispatch_test.exs, 10 tests); zero existing test files edited.

Build: allocate_slot/2 core extracted (span + both telemetry emits + both branches' state), handle_call delegates; cast coordinate clause folds coordination_lanes/1 (now public, single derivation) through allocate_slot/2 into an ordered outcome list, injects via handle_message/4 :allocations (consume_allocations contains no reserve_slot/1 call; exhaustion/mismatch = logged backpressure denial); {:error,_} return rolls grants back with release discipline. coordinate_systems/3 codomain: self-addressed targets (first dot-segment s2) dropped + Logger.warning — H1 and H2 both closed by construction. R2 (atom/string target-key disagreement) NOT touched, per brief.

Reproduction-red on pristine 65b5c2d (saved: q34-reproduction-red-pristine.log): 10/10 fail — Bar 1 family dies with EXIT 'process attempted to call itself' on GenServer.call(Coordinator, {:reserve_slot, lane}) and no S4 forward; Bar 2b H2 live: 232 self-deliveries in the bounded window (companion [s2,s3]: 269), contained per RP4 by stopping the Coordinator; Bar 2a red via death at allocation (disclosed as designed).

Post-fix: new suite 10/10 green (incl. transport-path s2.reserve_slot span asserted via pid exporter, slot_reserved event; rollback shape = target_systems %{} post-grant rescued error, as designed). Targeted battery: 36 tests, 1 failure = VSMPathTest AMQP-reconnection name — pristine-tree control fails identically (documented load-order flake family); S1->S2->S4 name green there and in isolation.

Full suite x2 (Bar 6): both runs 1438 tests / 26 failures = 22 baseline names + 4 rotating extras. D7 CONDITIONAL LANDED 23->22: Bar 1 red proved the self-call exit on pristine AND the S1->S2->S4 name is green in both full runs. Extras, disclosed unsoftened: AMQP reconnection (both runs; pristine control fails identically), RouterFallback Gate 8ii/8iii (both runs; isolation all-pass — hackney hang class), AuthConcurrency concurrent authentications (run 1 only; 5s AuthManager call timeout under load; pristine control under same load fails identically, passes when load dips), EventBridge start_link tenant_id (run 2 only; isolation 16/16 pass; on_exit stop race). Failure lists: failures-q34-branch.txt (run 1), failures-q34-branch-run2.txt (run 2). No failures-baseline-22.txt written — that happens at merge only.

BOOT_OK on branch tree, all six P0 checks ALIVE incl. Coordinator, soak done.

Bar 4 grep proof: cast coordinate clause calls allocate_slot/2 + injected handle_message/4; injected path has no reserve_slot/1 call (only remaining handler occurrence is the preserved default allocate_lanes/1 at message_handler.ex:342 + doc mentions); no rescue/catch added in diff; no :skip/tags/gating in new suite; '*.coordination' publish sites in S2 handler = 1 before and 1 after (same sole site, restructured into the codomain else-branch) — no second publish door grown.

Residuals stand as designed: R1 benign self-casts, R2 target-key disagreement (separate queue item recommended), R3 sibling scope. Deviations: none from the v2 design. Environment note: VM had been replaced — Postgres 16.15 + pgvector 0.6.0 re-provisioned under /var/tmp/pg16 (cybernetic_test + vector, 15 migrations up) before suite runs.

### 2026-12-03T06:43:20Z cosmo
MERGED 2026-12-02 as main 5894c43 (merge of fix/q34-coordinator-self-call, tip 61fa309) under Jay's 'merge all' instruction. Merged-tree verification: full suite 1,444 tests, 8 failures = 7 baseline names + 1 controlled extra; the Q-34 target name (VSMPathTest S1→S2→S4) is retired; baseline 8 → 7 (failures-baseline-7.txt); BOOT_OK. One composition-exposed test defect found and queued separately as Q-45 (amcp-9s02) — production behaviour not implicated. Receipt: #86 comment 7370153326. CLOSED.
