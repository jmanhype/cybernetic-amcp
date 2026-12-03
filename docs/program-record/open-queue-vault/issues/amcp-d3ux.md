---
id: amcp-d3ux
title: "Q-31 NonceBloom enrich/validate asymmetry — enrich-side nonce tracking makes publish→validate non-composable on one node"
status: closed
priority: 2
type: decision
labels: [gov:open, q-31]
created_at: 2026-12-02T21:42:05Z
created_by: cosmo
updated_at: 2026-12-03T00:03:14Z
content_hash: "sha256:50d4636ef097f51e6f0a83ef2e0faf2d4ce7e030c0933d09942082acfb6627fe"
closed_at: 2026-12-03T00:03:14Z
close_reason: "Closed by ruling (Jay's tap 2026-12-02 18:02 CT): two-party enrich/validate semantics are the correct permanent semantics; enrich-side nonce tracking is replay protection working as designed. validate_message/1 has zero production callers; no code change. See ruling comment on this item."
---

## Description
SOURCE: Q-30 census (~/workspace/cybernetic-amcp-audit/Q30-DESIGN.md §3), surfaced 2026-12-02; Jay ruled D3 option (ii) — a separate queue item — when approving the Q-30 build (tap 2026-12-02 15:31 CT). FINDING: Cybernetic.Core.Security.NonceBloom.enrich_message/2 (lib/cybernetic/core/security/nonce_bloom.ex:90) casts {:track_nonce, nonce, timestamp} to itself for every nonce it mints, inserting it into the bloom filter and seen_nonces. validate_message/1's check_nonce therefore returns {:error, :replay} for any message this same node enriched: enrich-side tracking conflates 'nonces this node minted' with 'nonces this node has seen inbound', making the enrich/validate pair non-composable on a single node. PRODUCTION EXPOSURE TODAY: none — enrich_message/2 has exactly one production caller (AMQP Publisher publish path, lib/cybernetic/core/transport/amqp/publisher.ex:93, publish-only, never validates), and validate_message/1 has ZERO callers in lib/ (neither AMQP consumer invokes it; both call OTEL.extract_context/1 and dispatch). The asymmetry bites the day validate_message/1 is wired into a consumer or a single-node deployment both publishes and validates: every self-published message that comes back would validate as a replay. THE QUESTION (security semantics, for Jay's ruling): is the two-party assumption — a node's NonceBloom only ever validates messages minted by OTHER nodes — the correct permanent semantics, to be recorded as an accepted design property? Or should validate be composable with enrich on one node? Candidate fix shape (NOT approved, NOT designed): remove the tracking cast at nonce_bloom.ex:90 — check_nonce's handler already tracks on first check (nonce_bloom.ex:137-142), so inbound replay protection as pinned by the unit tests would not weaken; BUT the enrich-side tracking also serves as a mint registry (a message this node published that is replayed back by an attacker is currently caught even if never validated here first), so removing it is a real security trade-off. Per Q30-DESIGN.md §10/D3, any lib change here needs its own census/design and its own cross-family WC before build. STATE: OPEN. NEXT ACTION: Jay's ruling on the semantics question; if pursued, census/design first. Deliberately NOT folded into Q-30 (test-only repair); Q-30's suite works around it test-side by hand-building the envelope, mirroring nonce_bloom_test.exs.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T00:03:14Z status: open -> closed

## Links


## Comments

### 2026-12-03T00:03:10Z cosmo
CLOSED BY RULING — Jay's tap 2026-12-02 18:02 CT ("Close Q-31 by ruling as recommended"), adopting Cosmo's recommendation.

RULING: the two-party semantics are the correct permanent semantics, recorded as an accepted design property. Enrich happens on the publishing node; validate happens on a different receiving node. Enrich-side nonce tracking (nonce_bloom.ex:90) is replay protection working as designed — it doubles as a mint registry, so a message this node published that is replayed back by an attacker is caught even if never validated here first.

RATIONALE: validate_message/1 has zero production callers in lib/ (per Q30-DESIGN.md §3). Making enrich→validate composable on a single node would weaken replay protection to serve a consumer that does not exist. No code change, no design, no WC.

REVIVAL CONDITION: if a real single-node consumer ever appears (validate wired into a consumer, or a deployment that both publishes and validates on one node), the question returns as its own item with its own census and cross-family WC.
