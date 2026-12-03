---
id: amcp-672b
title: "Q-32 DynamicCollector span ingestion is dead — attaches to an event :telemetry.span/3 never emits; archeology tests' own span misuse repaired in the same build"
status: closed
priority: 2
type: bug
labels: [gov:open, q-32]
created_at: 2026-12-03T02:11:02Z
created_by: cosmo
updated_at: 2026-12-03T06:29:51Z
content_hash: "sha256:afcbbe7dd3f6138fe2930517250d0d31d663fadebcdd2de6429673d68df18e1b"
closed_at: 2026-12-03T06:29:51Z
close_reason: "Merged to main as d7a01e7 (fix/telemetry-contract); verified on merged tree; #86 comment 7369897602"
---

## Description
SOURCE: CLOSING-SLATE.md line 1 (closing slate, ruled QUEUE by Jay 2026-12-02 20:10 CT); BASELINE-23-TRIAGE.md Seam A + test-defect section (proposed item 1). FINDING: attach_span_handlers/0 attaches to the bare [:cybernetic, :archeology, :span] (lib/cybernetic/archeology/dynamic_collector.ex:267-274), an event :telemetry.span/3 never emits — no span from any producer is ever collected (4 baseline names); the archeology tests' own :telemetry.span misuse accounts for 8 more names and must be repaired in the same build. Lines 1+2 may be ruled as one telemetry-contract build. NEXT ACTION: census/design (telemetry-contract design with line 2), then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T06:29:51Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:21:03Z cosmo
Design complete 2026-12-02: ~/workspace/cybernetic-amcp-audit/TELEMETRY-CONTRACT-DESIGN.md (joint Q-32+Q-33 telemetry-contract design, census at 65b5c2d). Recommendation: A1 (attach to real :start/:stop/:exception events, record once at completion) + Seam B result fix + 9 test wrapped-fn repairs, one build; decisions D1-D8 await Jay (incl. D2 trace-id threading for the correlation name, D3 attribution contingency, D8 WC recommended). Status stays OPEN.

### 2026-12-03T03:34:18Z cosmo
WC DONE 2026-12-02 (Codex seat, gpt-6.1-terra): TELEMETRY-CONTRACT-DESIGN-WC-REVIEW.md — 4 SURVIVES / 11 WEAKENED / 7 REFUTED / 3 UNSETTLED of 25; 8 gates for a v2. D3 contingency, D7 lifecycle riders, exception-shape safety and joint sufficiency refuted (all verified at 65b5c2d). Status stays OPEN pending Jay's gate ruling.

### 2026-12-03T03:46:15Z cosmo
V2 DESIGN READY 2026-12-02: ~/workspace/cybernetic-amcp-audit/TELEMETRY-CONTRACT-DESIGN-V2.md — all 8 WC gates (Codex seat) folded as binding bars. Joint build with Q-33 (amcp-5f0e): A1+P (attach_many/4 start/stop/exception pairing) + Seam B fix + enumerated test repairs; D2 adopted as revised, D3 replaced (string caller_info), Gate 3 lifecycle contract replaces D7. Headline forecast is receipt-measured (D2-adopted target residual 8; D2-declined 23→9). Awaiting Jay's approval: approve v2 + build as recommended (one branch, one merge, closes Q-32 + Q-33). Status stays OPEN.

### 2026-12-03T05:07:46Z cosmo
BUILD DONE 2026-12-02 (Jay approval tap 22:13 CT) — TELEMETRY-CONTRACT-DESIGN-V2 built on branch fix/telemetry-contract (worktree ~/workspace/amcp-wttel, off main 65b5c2d), tip 92149f6, 4 commits, NOT merged, NOT pushed. A1+P pairing collector + Gate 3 lifecycle + Gate 4 metadata policy + D2 trace threading + D3 string-form caller_info (TRIGGERED by probe evidence: drop-5 fallback records the caller frame at :start events). Measured: all 15 contract names cleared; full suite = 8-name residual + flake-controlled VSMPath/RouterFallback extras only (failures-telemetry-branch.txt). BOOT_OK. Status stays OPEN pending merge ruling.

### 2026-12-03T06:29:51Z cosmo
MERGED 2026-12-02 as main d7a01e7 (merge of fix/telemetry-contract, tip 92149f6) under Jay's 'merge all' instruction. Merged-tree verification: targeted 34/34; full suite 1,434 tests, 11 failures = 8 residual baseline names + 3 flake-controlled extras; BOOT_OK. Baseline change on the record: 23 → 8 names (failures-baseline-8.txt). Receipt: #86 comment 7369897602. CLOSED.
