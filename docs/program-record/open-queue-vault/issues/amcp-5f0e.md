---
id: amcp-5f0e
title: "Q-33 VSMBridge push_state/pull_state reply bare :ok and silently discard their payloads"
status: closed
priority: 2
type: bug
labels: [gov:open, q-33]
created_at: 2026-12-03T02:11:02Z
created_by: cosmo
updated_at: 2026-12-03T06:29:51Z
content_hash: "sha256:e602bfd12eb9612941ea45ac143d0b96fca4b55eb7bb4d94507976a0e5a2098c"
closed_at: 2026-12-03T06:29:51Z
close_reason: "Merged to main as d7a01e7 (fix/telemetry-contract); verified on merged tree; #86 comment 7369897602"
---

## Description
SOURCE: CLOSING-SLATE.md line 2 (ruled QUEUE by Jay 2026-12-02 20:10 CT); BASELINE-23-TRIAGE.md Seam B (proposed item 2). FINDING: both handle_calls destructure :telemetry.span/3's result-only return as {result, _metadata} (lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:179 and :213), discarding payloads. Same :telemetry.span/3 misunderstanding as Q-32; may be ruled as one telemetry-contract build. NEXT ACTION: census/design with Q-32 (telemetry-contract design), then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T06:29:51Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:21:03Z cosmo
Design complete 2026-12-02: ~/workspace/cybernetic-amcp-audit/TELEMETRY-CONTRACT-DESIGN.md (joint Q-32+Q-33 telemetry-contract design, census at 65b5c2d). Seam B fix is the contract's only shape: result = :telemetry.span(...) at vsm_bridge.ex:179/:213, wrapped fns untouched (decision D4). One build with Q-32 per D6; decisions D1-D8 await Jay. Status stays OPEN.

### 2026-12-03T03:34:18Z cosmo
WC DONE 2026-12-02 (Codex seat, gpt-6.1-terra): covered jointly with Q-32 in TELEMETRY-CONTRACT-DESIGN-WC-REVIEW.md — Seam B / D4 survived; joint sufficiency refuted (A1 wakes a nil-dereference in a passing test the bars forbid fixing). 8 gates for a v2. Status stays OPEN pending Jay's gate ruling.

### 2026-12-03T03:46:15Z cosmo
V2 DESIGN READY 2026-12-02: ~/workspace/cybernetic-amcp-audit/TELEMETRY-CONTRACT-DESIGN-V2.md — Seam B fix (D4) survives the WC verbatim; this item closes jointly with Q-32 (amcp-672b) in the single telemetry-contract build. Awaiting Jay's approval of the v2 + build. Status stays OPEN.

### 2026-12-03T05:07:46Z cosmo
BUILD DONE 2026-12-02 (Jay approval tap 22:13 CT) — Seam B fixed in the joint Q-32+Q-33 telemetry-contract build: branch fix/telemetry-contract, tip 92149f6, NOT merged, NOT pushed. vsm_bridge.ex push_state/pull_state now take :telemetry.span/3's result directly ({:ok, deltas} / {:ok, remote_updates} reach callers); all 3 VSMBridgeTest names pass in isolation and in both full-suite runs. Payload contents are accepted by the tests' match?({:ok, _}) shapes but not content-verified, per design §5. Status stays OPEN pending merge ruling.

### 2026-12-03T06:29:51Z cosmo
MERGED 2026-12-02 as main d7a01e7 (merge of fix/telemetry-contract, tip 92149f6) under Jay's 'merge all' instruction. VSMBridge push/pull payload names cleared on the merged tree (3/3 VSMBridgeTest baseline names gone). Receipt: #86 comment 7369897602. CLOSED.
