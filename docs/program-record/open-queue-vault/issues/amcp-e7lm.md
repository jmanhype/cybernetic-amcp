---
id: amcp-e7lm
title: "S2 Coordinator target-key disagreement — handle_coordination/2 reads :systems (atom) alone; string-keyed coordination payloads silently fan out to nobody"
status: closed
priority: 2
type: bug
labels: [q-44, gov:closed]
created_at: 2026-12-03T04:14:08Z
created_by: cosmo
updated_at: 2026-12-03T13:12:53Z
content_hash: "sha256:14cdc7c5d863767f2d45de0d21c0a609d2c8871d221e9fedd791ee4bd19699fa"
closed_at: 2026-12-03T13:12:53Z
close_reason: "Merged and verified: main c4e447f, #86 comment 7379479474"
---

## Description
SOURCE: Residual R2 named in SLATE-L3-DESIGN-V2.md §8 (Q-34 / amcp-tejw), created by the coordinator on Jay's approval of the L3 v2 + build (tap 2026-12-02 22:13 CT), per the v2 §10 ruling slate. FINDING (v2 §8, verbatim substance): handle_coordination/2 reads :systems (atom) alone while coordination_lanes/1 reads four key spellings (v2 §3). Post-Q-34-build this is a reachability wart, not a livelock — but string-keyed "coordination" payloads silently fan out to nobody, which is its own latent dishonesty. Explicitly NOT fixed by the Q-34 build; named there so it is not silently dropped. NEXT ACTION: census/design when scoped; no ruling yet.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T13:12:53Z status: open -> closed

## Links


## Comments

### 2026-12-03T11:25:14Z cosmo
CENSUS/DESIGN DONE 2026-12-03 (Q44-DESIGN.md, census at f31241b; authority: Jay's 2026-12-03 03:10 CT delegation). Census found a THIRD reader the L3 v2 did not name: handle_coordinate/3's fan-out (message_handler.ex:112) reads "target_systems" string alone, while coordination_lanes/1 reads four spellings — so 3 of 4 accepted spellings allocate slots for targets never delivered to. Probe 6/6 (wc-q44-probes/q44-probe-output.txt): string-keyed "systems" on the coordination op fans out to nobody returning :ok; on the coordinate op it allocates the slot, reports status "coordinated" to S4, and delivers nothing (masked success); a mixed payload yields lanes [s1] but fan-out to s3 only. VERDICT: real defect, latent exposure (fires on the archeology TrafficGenerator today and any JSON producer choosing "systems"; no live broker/deployment on this VM). RECOMMENDATION: Option A — one shared coordination_targets/1 derivation (lanes precedence preserved), both fan-outs consume it, no fallback at fan-out, no producer edits; diff bar = message_handler.ex only + tests. WC SKIP recommended, conditional on the build staying inside the diff bar (Q-30 precedent). Decisions D1-D7 in the design. Status stays OPEN pending build approval inside the program.

### 2026-12-03T12:09:28Z cosmo
BUILD COMPLETE (2026-12-03) — Option A as designed in Q44-DESIGN.md, approved by Cosmo under Jay's delegated decision authority (2026-12-03 03:10 CT). Branch fix/q44-coordination-targets (worktree ~/workspace/amcp-wtq44) off f31241b, tip c7344af, 2 commits (0497d48 fix, c7344af tests). NOT merged, NOT pushed — merge is a separate verified step.

SHAPE: one shared key-precedence derivation, coordination_targets/1, consumed by all three readers (coordination_lanes/1 + both fan-outs via fan_out_targets/1). DEVIATION from the design's literal normalization clauses, disclosed: §6's wrap-any-single clause inside the shared derivation provably breaks Q-34's unedited rollback bar (payload "target_systems" => %{} must fall back to the topic lane for the grant, then raise Protocol.UndefinedError in the fan-out AFTER the S4 forward so the grant rolls back). The derivation therefore returns the raw value under the shared precedence; each reader keeps its prior value-shape handling (lanes stringify/fallback; fan-out wraps a single). The shared element is which keys are read — the census defect's locus. No Coordinator, transport, or lanes-fallback-semantics change: the §8 stop condition was not triggered.

PROOF: reproduction-red on pristine (final oracle form): 16 tests, 8 failures — exactly the new Q-44 names; 3 controls + 5 pre-existing pass (evidence wc-q44-probes/q44-build-repro-red-output.txt). Post-fix targeted: coordination file 16/16; Q-34 fence 10/10 (default seed and seed 1; one combined-run span failure is the documented Q-45 order-dependence, isolation-pass). Full suite: 1492 tests, 2 failures, 27 excluded — ZERO attributable vs failures-baseline-0.txt; both failures are documented flake families, controlled (RecursiveVSM bar (b): isolation 4/4; VSMPathTest reconnection: identical failure on pristine handler, no-broker environment). BOOT_OK (boot_check.exs, all six core supervisors alive). Diff: exactly the design's bar — message_handler.ex only in lib (+66/-19 incl. explanatory comments; code delta 4 hunks) + the one test file (+83). Q-34's suite unedited. Failure list: failures-q44-branch.txt. Status stays OPEN pending the separate merge.

### 2026-12-03T13:12:53Z cosmo
MERGED 2026-12-03 (final sequence 3/4) under Jay's delegated decision authority (2026-12-03 03:10 CT): fix/q44-coordination-targets @ c7344af merged --no-ff onto e28b747 -> main c4e447f (tree c897c71), remote-verified. Diff exactly the branch's 2 files; coordination_targets/1 at message_handler.ex:321. Targeted 26/26 (16 matrix + Q-34 fence 10/10 unedited). Full suite 1,492 tests, 5 failures, 27 excluded — zero attributable names vs baseline-0; all 5 flake-controlled (PolicyArtifacts D9 + AlertSink bar (f) isolation pass trace-verified; RouterFallback isolation 14/14; VSMPath reconnection pristine-identical at e28b747). BOOT_OK. Receipt: issue #86 comment 7379479474. Failure list failures-q44-merge.txt.
