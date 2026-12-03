---
id: amcp-6be0
title: "Q-39 Telegram webhook secret compared with a plain pattern match, not a constant-time compare"
status: closed
priority: 2
type: bug
labels: [gov:open, q-39]
created_at: 2026-12-03T02:11:07Z
created_by: cosmo
updated_at: 2026-12-03T10:41:38Z
content_hash: "sha256:235ad9c61962ec4edab5e7dbe32870ff969a1eec3928bced4d012358438868b5"
closed_at: 2026-12-03T10:41:38Z
close_reason: "Merged to main as cc2b26a (tree dac00869), remote-verified 2026-12-03. Receipt on #86."
---

## Description
SOURCE: CLOSING-SLATE.md line 9 (ruled QUEUE by Jay 2026-12-02 20:10 CT); closing audit charge C24 (STILL OPEN, never queued). FINDING: verify_webhook_secret/1 matches [^expected_secret] against the header (lib/cybernetic/edge/gateway/controllers/telegram_controller.ex:61-72) — a plain pattern match on a live webhook path, not a constant-time compare. Cost: tiny build (one function). NEXT ACTION: census/design (small), then WC/build per program pattern.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T10:41:38Z status: open -> closed

## Links


## Comments

### 2026-12-03T02:20:06Z cosmo
Design complete: ~/workspace/cybernetic-amcp-audit/SLATE-L9-DESIGN.md — census verified at 65b5c2d (plain [^expected_secret] pin match at telegram_controller.ex:61-72; secret sourced from TELEGRAM_WEBHOOK_SECRET env via Cybernetic.Config; failure = 401 invalid_secret). Recommended primitive: hash-then-:crypto.hash_equals/2 helper in Cybernetic.Security.Crypto (follows the tree's only existing idiom, crypto.ex:34, and removes the length leak). Decisions D1-D3 in doc. Status stays OPEN.

### 2026-12-03T08:54:12Z cosmo
BUILD DONE 2026-12-03 (Jay approved 2026-12-03 01:06 CT). Branch fix/q39-telegram-secure-compare off main 6279a25, tip 5dd302b. Commits: 99ed601 fix(security) + 5dd302b test(edge). Per SLATE-L9-DESIGN option 3 / D1-D3: Cybernetic.Security.Crypto.secure_compare/2 (SHA-256 both sides, :crypto.hash_equals/2 on the digests) added to lib/cybernetic/security/crypto.ex; TelegramController.verify_webhook_secret/1 verification branch now uses it — pin match removed. Dev/test bypass untouched (D2); 401 body, log line, fail-closed prod default, exactly-one-header rule unchanged (D3). New test file test/cybernetic/edge/gateway/telegram_controller_test.exs (8 tests: secure_compare equal/unequal/length-mismatched; controller correct=200, wrong/missing/duplicated=401). Diff scope exactly the design bar: 3 files. Targeted: 13 tests 0 failures. Full suite run 1: 1460 tests, 122 failures = all 7 baseline-7 names + 115 extras, all extras flake-controlled as environmental (shared-Postgres/tmpfs EPERM storm during six-builder concurrency; isolation re-runs pass 113/115; the remaining 2 — AuthConcurrency load test, VSMPath AMQP reconnection — also fail on pristine 6279a25 control; no RabbitMQ in env). BOOT_OK (boot_check.exs, all 6 supervisor checks ALIVE). Failures saved: failures-q39-branch.txt. NOT merged, NOT pushed. Status stays OPEN pending merge.

### 2026-12-03T09:00:54Z cosmo
FOLLOW-UP — confirmatory full run 2026-12-03 (rebuilt copy, re-provisioned Postgres after the service restart wiped /var/tmp): 1460 tests, 11 failures = all 7 baseline-7 names + 4 extras (RestartComponentTest intervene-restart, RouterFallbackTest Gate 8ii/8iii, VSMPathTest AMQP reconnection). Isolation re-runs: RestartComponent + RouterFallback pass 16/16 on the branch; VSMPath AMQP test also fails on pristine 6279a25 (no RabbitMQ in env). No branch-attributable failures. failures-q39-branch.txt holds the first full run's 122-name list (7 baseline + 115 extras from the EPERM storm window, flake-controlled as documented in the previous note).
