---
id: amcp-ssuu
title: "Q-35 Memory.store crashes the S4 Memory GenServer on any non-string content payload"
status: closed
priority: 2
type: bug
labels: [gov:open, q-35]
created_at: 2026-12-03T02:11:02Z
created_by: cosmo
updated_at: 2026-12-03T07:03:23Z
content_hash: "sha256:fb86ab411cb0130305ab4382b9a60c24f98f43b8b83ca9b6b884f5f23132ac9e"
closed_at: 2026-12-03T07:03:23Z
close_reason: "Merged to main as 6279a25 (fix/q35-memory-store-guard); verified on merged tree; #86 comment 7370540550"
---

## Description
SOURCE: CLOSING-SLATE.md line 4 (ruled QUEUE by Jay 2026-12-02 20:10 CT); found by the Q-29 build, reported unscoped. FINDING: store/4 (lib/cybernetic/vsm/system4/memory.ex:63) passes caller content to Embeddings.embed(content) (memory.ex:346), whose guard is when is_binary(text) (lib/cybernetic/intelligence/embeddings.ex:57); a map payload raises FunctionClauseError inside the GenServer. Today's callers cast, hiding the crash from them; nothing protects the server. NEXT ACTION: census/design (guard shape at the store seam), then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T07:03:23Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:20:37Z cosmo
Design delivered: ~/workspace/cybernetic-amcp-audit/SLATE-L4-DESIGN.md — census at 65b5c2d verified the defect and found a live production path (Service.do_analyze passes Episode.data, typed any()), a second crash path via Memory.search/2, and a same-class exposure in Registry.discover; recommendation is A+D (store-seam rejection + total Embeddings.embed/1), decisions D1-D8 in the doc. Status stays OPEN pending Jay's ruling on the decisions and the build.

### 2026-12-03T03:34:18Z cosmo
WC DONE 2026-12-02 (Gemini seat — Pro 503'd, disclosed in-family fallback to gemini-3-flash-preview): SLATE-L4-DESIGN-WC-REVIEW.md — verified tally 8 SURVIVES / 1 WEAKENED / 2 REFUTED; 5 gates VG1–VG5 for a v2. Registry.discover 'free fix' dividend REFUTED on verification; D5 needs a re-rule with its invariant stated exactly. Status stays OPEN pending Jay's gate ruling.

### 2026-12-03T03:46:15Z cosmo
V2 DESIGN READY 2026-12-02: ~/workspace/cybernetic-amcp-audit/SLATE-L4-DESIGN-V2.md — all 5 WC gates (Gemini seat, Flash fallback disclosed) folded as binding bars VG1–VG5. Fix shape A+B+D + Registry clause; D5 REVERSED (Option B adopted per the seat); the false 'Registry.discover fixed for free' claim struck on the record — Registry.discover priced in-build as one handler clause. Decisions D1–D8 as amended; §7 diff/verification bars. Awaiting Jay's approval: approve v2 + authorize the Q-35 build as specified, in one ruling. Status stays OPEN.

### 2026-12-03T04:51:03Z cosmo
Q-35 BUILD DONE 2026-12-02 (Jay approved v2 + build 22:13 CT) — branch fix/q35-memory-store-guard tip 0e9cf70 (tree b9db2af), worktree ~/workspace/amcp-wtq35, off main 65b5c2d. NOT merged, NOT pushed; status stays OPEN pending Jay's merge tap.

Commits: c81b111 fix(memory) seam+handler guards; 63b2b5f fix(embeddings) embed/1 total; 0e9cf70 fix(registry) non-string discover clause. Diff exactly the v2 §7 bar: 3 lib + 3 test files (+194/-2), no existing test assertion edited.

Reproduction-red on pristine 65b5c2d (all three paths, evidence q35-repro-red.txt): store map payload -> FunctionClauseError in Embeddings.embed/2 via handle_cast, Memory pid -> nil, prior string entry gone; Memory.search(%{}) -> caller exit, Memory died; Registry.discover(%{}) -> caller exit at registry.ex:293, Registry died.

Post-fix: targeted battery — memory+embeddings_wiring+registry 44/44; wider §7 battery 49 tests with only the 3 baseline RouterTest select_chain names failing. Full suite: 1436 tests, 26 failures = 23 baseline names + 3 flake-controlled extras, disclosed unsoftened (failures-q35-branch.txt): (1) VSMPathTest 'AMQP connection failure triggers reconnection' — pristine-tree control: FAILS on untouched 65b5c2d too, member set rotates on both trees (no-broker family, same as Q-29/Q-18 receipts); (2) RestartComponentTest 'really restarts the Coordinator child' — isolation PASS 2/2; (3) AuthConcurrencyTest 'concurrent authentications' — isolation PASS 10/10. No new failure in any touched module. BOOT_OK, six P0 checks ALIVE. Honest baseline stays 23.

### 2026-12-03T07:03:23Z cosmo
MERGED 2026-12-02 as main 6279a25 (merge of fix/q35-memory-store-guard, tip 0e9cf70) under Jay's 'merge all' instruction. Merged-tree verification: targeted 44/44; full suite 1,452 tests, 11 failures = all 7 baseline names + 4 flake-controlled extras; BOOT_OK. Baseline unchanged at 7 names. Receipt: #86 comment 7370540550. CLOSED.
