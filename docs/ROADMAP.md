# Roadmap

Source: `blackbox_roadmap_with_backlog.json`. Phases reflect delivery priority. Update with `python3 scripts/roadmap/generate.py`.

## Now
- Replay Protection at Edge — In Progress
  - NonceBloom + TTL; counters exported. DoD: Duplicate/non-fresh blocked; replay_rejects_total visible.
- Telegram Agent → Webhook + RBAC — In Progress
  - Allow-list admin chat IDs; per-chat rate-limit; audit commands. DoD: Commands throttled; audit offset returned.
- Admin Console (Read-Only) — To Do
  - Routes: /admin/overview, /admin/traffic, /admin/audit. DoD: LiveView charts, trace link & envelope drill-down.
- aMCP Envelope v1 — To Do
  - Struct: %Envelope{id, tenant, causal_id, nonce, ts, schema_v, priority, policy_ref}. Fns: validate/1, sign/verify. DoD: schema_v gated.
- GoldRush Rules (Shadow Mode) — To Do
  - Rules: burst_traffic, refusal_spike, cost_anomaly. DoD: FP/FN stats recorded; no mutations.
- k6/Artillery Harness — To Do
  - Scenarios: hit-heavy, miss-heavy, mixed @100rps. DoD: SLO gates wired into CI.
- LLM SOP Drafts — To Do
  - Batch telemetry → prompt LLM → SOP.Draft persisted. DoD: One incident summarized into a stored draft.
- Phoenix Edge Gateway — To Do
  - API: POST /v1/generate, GET /v1/events (SSE), POST /telegram/webhook. Guards: OIDC, tenant, rate-limit, circuit-break, quotas. DoD: TLS 1.3; Prom metrics.
- Tamper-Evident Audit — To Do
  - Append-only JSONL + rolling prev_hash; daily anchor record. CLI verify. DoD: Any range verifies; admin actions emit proof.

## Next
- CAIL.CID + IPFS Bridge — To Do
  - API: put/1 -> cid, get/1, pin/unpin, stat, verify/2. DoD: Test vectors pass.
- CAIL.Provenance (Merkle-DAG) — To Do
  - API: link(child, parents, meta), verify_path/2. DoD: Random DAGs verify; lineage retrievable.
- CEP → Workflow Hooks — To Do
  - Behaviour: Workflow.run(playbook, ctx). DoD: Shadow→Active toggle; playbook executes.
- Cross-Surface Memory — To Do
  - Contract: conversation_cid per user/session. DoD: Telegram recall via CID; admin detail shows memory.
- Deterministic Cache @ Edge — To Do
  - Keys: model+params_hash+input_hash. API: get/put/invalidate, prefetch. DoD: Hit-ratio chart.
- Zombie Detection & Drain — To Do
  - Gossip heartbeat, suspect after N misses. DoD: Auto-drain suspect nodes; log visible.

## Later
- BeliefSet (Delta-CRDT) — To Do
  - Types: notes/tasks/policies; decay & confidence. DoD: Multi-node convergence metric shown.
- HNSW ANN — To Do
  - API: upsert/2, search/3; concurrent insert/search. DoD: p95 & recall targets met.
- Live Stream Relay (Astro Demo) — To Do
  - RTMP/WebRTC ingest → media.ingest events; Telegram announces. DoD: Start/stop events visible.
- Policy → WASM Pipeline — **Killed**
  - KILLED by Phase 3 ruling (2026-11-28, IP-36): the WASM validator build is not being built; the claim is dropped. See PHASE-3-DESIGN-V2 §7.
- Quantizer (PQ/VQ) — To Do
  - API: fit/1, encode/1, decode/1; recall/storage knobs. DoD: Recall@10 target met.
- Rules Catalog & Marketplace — To Do
  - Export/import packs; signed bundles. DoD: Pack moves between envs with signatures verified.
- SDKs (Elixir/Rust/JS) — To Do
  - Envelope helpers, signing, SSE client, retry/backoff. DoD: Quickstart works in CI.
- Twitter Spaces Bridge (MVP) — To Do
  - Schedule/announce via API; join link stored. DoD: Admin + Telegram show live Spaces link.


---

## VAOS Fleet roadmap — the 87-item record (as of 2026-12-31)

The sections above are the generated product roadmap (Now / Next / Later),
produced from `blackbox_roadmap_with_backlog.json` by
`scripts/roadmap/generate.py`. That JSON source is not committed to this
repo, so the generator cannot be re-run against the committed tree; the
generated sections are preserved exactly as they stand.

This section is the fleet's own roadmap: the unified 87-item programme —
the bounded phase (28 items), the B-phase lights-out phases B1–B7
(58 items), and 1 deferred decision — under which the VAOS fleet in
`vaos-fleet/` was built and is operated. Item titles and structure are
the unified vault's (`UNI-` ids); statuses trace to the fleet's closure
records and Jay's rulings (Decisions 1–24).

**Totals carried by this section (as of 2026-12-31): 53/87 closed** —
bounded phase 28/28, B-phase 25/58, deferred 0/1.

- The bounded phase closed 2026-12-15 under Jay's Decision 13: the
  observe window was **waived, not elapsed**. The closure stands on the
  waiver and is never relabelled as an elapsed observe.
- Three B4 wiring items (UNI-dwaz, UNI-z1ca, UNI-787h) are **live-ported**
  — in the production release since 2026-12-30 — with their formal
  closure vote still pending. They are marked "live-ported — closure
  pending" below and are **not** counted in the 53.

### Bounded phase — 28/28 CLOSED (2026-12-15, Decision 13 waiver)

#### A1 — Bounded gates (UNI-0n1o)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-0n1o | Phase A1 Bounded gates: land governed wedge | epic | CLOSED |
| UNI-sv12 | Coder stops removing assertions (issue #10) | feature | CLOSED |
| UNI-fsfc | Fix coder hint forbidding assertion removal, additive only | task | CLOSED |
| UNI-2xrr | Poll after budget reset, verdict receipt | task | CLOSED |
| UNI-xirx | Gate-failure feedback bounded retry audited | task | CLOSED |
| UNI-6y91 | Metering/budgets + legal/product gates | feature | CLOSED |
| UNI-aapp | Metering reconciliation proof | task | CLOSED |
| UNI-ijs2 | Counsel/GPL/Q-40/support decision record | task | CLOSED |
| UNI-rpb1 | Packet current, tester-send gate | task | CLOSED |
| UNI-zp95 | Isolation + secret hygiene + observe window | feature | CLOSED |
| UNI-5got | Host isolation proof or Podman scope | task | CLOSED |
| UNI-ezs3 | Observe window receipt | task | CLOSED (waiver — observe waived, not elapsed) |
| UNI-uqdz | Burned-secret decision/rotation record | task | CLOSED |

#### A2 — Durability (UNI-wgkq)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-wgkq | Phase A2 Durability bounded | epic | CLOSED |
| UNI-c3u0 | State survives VM/host loss | feature | CLOSED |
| UNI-2hva | Off-host audit anchor + restore drill | task | CLOSED |
| UNI-ab24 | Multi-day continuity run | task | CLOSED |
| UNI-omnt | Automate gate image/sandbox/trust restore PREP_TRUST_OK | task | CLOSED |

#### A3 — Graduate workers on evidence (UNI-3ulc)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-3ulc | Phase A3 Graduate workers on evidence | epic | CLOSED |
| UNI-feul | Observe->producing category graduation | feature | CLOSED |
| UNI-7oxg | Tier table + thresholds | task | CLOSED |
| UNI-iwqo | Graduation/demotion proofs | task | CLOSED |
| UNI-lbkl | Ratchet top-tier definition (earned autonomy candidate) | task | CLOSED |

#### Transition Gate (UNI-ya85)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-ya85 | TRANSITION GATE Jay decision: bounded -> lights-out | epic | CLOSED (gate 20/0 by waiver) |
| UNI-s6uv | Jay reviews bounded evidence, sets autonomy envelope | feature | CLOSED |
| UNI-f2i3 | Jay ruling recorded in audit | task | CLOSED |
| UNI-mrzq | Bounded evidence packet: cycles, verdicts, spend, incidents | task | CLOSED |
| UNI-yrzo | Envelope draft: repos/paths/actions/spend/external classes | task | CLOSED |

### B1 — Autonomy constitution (L1) — 9/9 CLOSED (2026-12-19)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-i14w | Phase B1 Autonomy constitution (L1) | epic | CLOSED |
| UNI-073v | Envelope policy replaces human promotion gate | feature | CLOSED |
| UNI-rj4k | Envelope schema + signed versioning | task | CLOSED |
| UNI-9vdp | Policy decision receipts | task | CLOSED |
| UNI-ptv4 | Self-modification refusal test | task | CLOSED |
| UNI-ro5k | Kill/budget/audit hard stops under autonomy | feature | CLOSED |
| UNI-67ry | Kill propagation drill | task | CLOSED |
| UNI-tx6s | Audited ceiling auto-stop | task | CLOSED |
| UNI-7477 | Audit anchor tamper fixture | task | CLOSED |

### B2 — Reliable unattended worker (L2) — 5/5 CLOSED (2026-12-19)

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-12wc | Phase B2 Reliable unattended worker (L2 remainder) | epic | CLOSED |
| UNI-jkpd | >=10 unattended cycles self-repairing | feature | CLOSED |
| UNI-jhbb | Self-repair loop hardening | task | CLOSED |
| UNI-n02s | Self-healing host-loss unattended drill | task | CLOSED |
| UNI-tvqc | Success-rate dashboard/receipts | task | CLOSED |

### B3 — Event act-immediately + GoldRush (L3) — 9/9 CLOSED (2026-12-25)

The GoldRush caller has been ENABLED live since 2026-12-24 under
Decision 20, with the live-era ceiling baseline reset by Decision 21
(live 4/50 at last reconciliation) — the generated product section
above still lists GoldRush as a shadow-mode To Do; this section is the
current record.

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-xo3a | Phase B3 Event act-immediately + GoldRush (L3) | epic | CLOSED |
| UNI-zrca | Signed events, no hint gate, no poll wait | feature | CLOSED |
| UNI-c52l | Event signing/persisted nonce | task | CLOSED |
| UNI-hlok | Auto-admit triage policy | task | CLOSED |
| UNI-asy3 | Shadow then live cutover | task | CLOSED |
| UNI-g647 | GoldRush live in ceiling | feature | CLOSED |
| UNI-x49v | Signal scoring audited | task | CLOSED |
| UNI-eubx | Auto-create work under cap | task | CLOSED |
| UNI-j0h2 | GoldRush kill/spend reconcile | task | CLOSED |

### B4 — Autonomous promotion (L4) — 2/9 closed, 3 live-ported (closure pending), 4 open

Runs under the signed B4 amendment (envelope hash `24c437e5…`, expiry
2027-01-25): `push_branch` / `pr_create` admitted on `vaos/*` branches
of the granted repos only; merge stays Jay's. First fleet use
2026-12-30: PR #159 (kit snapshot) and PR #160 (roadmap scripts),
both merged by Jay's own tap.

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-bx2c | Phase B4 Autonomous promotion (L4) | epic | OPEN (closes last, on its children's evidence) |
| UNI-f33w | Auto-PR/merge/verify/revert | feature | OPEN |
| UNI-0b0s | Auto-PR/merge in envelope | task | OPEN (capability first exercised 2026-12-30 via PR #159/#160; item not formally closed) |
| UNI-dwaz | Machine hygiene gate | task | LIVE-PORTED 2026-12-30 — closure pending |
| UNI-zmbq | Post-merge watch auto-revert | task | CLOSED (watch half) 2026-12-30 — auto-revert act not built; gated on Option-B authority that does not exist |
| UNI-nw0w | Auto-demotion/incident | feature | OPEN |
| UNI-787h | Demotion state machine | task | LIVE-PORTED 2026-12-30 — closure pending |
| UNI-lgj8 | Incident auto-report | task | CLOSED 2026-12-30 |
| UNI-z1ca | Re-graduation thresholds | task | LIVE-PORTED 2026-12-30 — closure pending |

Machine hygiene is ruled proven (Jay, 2026-12-28): a MachineHygiene
machine pass discharges the human hygiene flag at gate 4, CI files
included (Decision 24 confirms those rulings were the observe→auto
go-live step for gate-4 hygiene auto-discharge).

### B5 — Recursion + S2/AMQP (L5) — 0/9 closed

Blocked behind B4. A prep map and a fenced first slice (recursion gate,
2026-12-16) exist; no item is started and nothing is enabled.

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-8on1 | Phase B5 Recursion + S2/AMQP (L5/E5/E6) | epic | OPEN |
| UNI-syk9 | Depth-2+ child agents inherited constitution | feature | OPEN |
| UNI-paux | Depth cap envelope | task | OPEN |
| UNI-m9qh | Budget inheritance accounting | task | OPEN |
| UNI-cibs | Stop/orphan proofs | task | OPEN |
| UNI-0fly | S2 slots + AMQP bus | feature | OPEN |
| UNI-zud5 | Child System-5-in-envelope audit | task | OPEN |
| UNI-mz1i | AMQP signing/nonce | task | OPEN |
| UNI-ve0e | Slot allocation fixtures | task | OPEN |

### B6 — Self-improvement (L6) — 0/8 closed

Blocked behind B5. Prep map + fenced first slice (2026-12-16) only.

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-pa71 | Phase B6 Self-improvement loop (L6) | epic | OPEN |
| UNI-t9e9 | SOP/policy learning shadow->promote | feature | OPEN |
| UNI-nsm3 | Outcome dataset from audit | task | OPEN |
| UNI-bvvn | Shadow variant testing | task | OPEN |
| UNI-07m8 | Auto-rollback guard | task | OPEN |
| UNI-x9jh | Auto-graduation/demotion | feature | OPEN |
| UNI-v84y | Threshold automation | task | OPEN |
| UNI-w8to | Weekly organism report | task | OPEN |

### B7 — Distributed organism (L7) — 0/9 closed

Blocked behind B6. Prep map + fenced first slice (2026-12-16) only.
UNI-3ypi cannot start without Jay picking the domain; UNI-g8kj's
proof routes are host-gated on Jay's approval.

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-09ob | Phase B7 Distributed organism (L7/E7) | epic | OPEN |
| UNI-olfn | CRDT multi-replica | feature | OPEN |
| UNI-3sbg | CRDT design review | task | OPEN |
| UNI-l55c | Convergence fixture | task | OPEN |
| UNI-4irs | Replica kill drill | task | OPEN |
| UNI-8r0h | Non-coding domain + isolation platform | feature | OPEN |
| UNI-3ypi | Domain pilot Jay-picked | task | OPEN |
| UNI-g8kj | MicroVM/WASM/eBPF proof or scope | task | OPEN |
| UNI-wnvw | Platform docs after evidence | task | OPEN |

### Deferred — 0/1

| Item | Title | Type | Status |
|---|---|---|---|
| UNI-xfm3 | STILL DEFERRED Jay+legal: $CYB, marketplace, Canvas/IoT/SIEM, unbounded spend/external | decision | DEFERRED |

---

*This fleet section is maintained by hand from the fleet's closure
records (last sync 2026-12-31, count 53/87). The generated product
sections above it are unchanged. The signed envelope expires
2027-01-25; Pedram lights-out is the goal and is not complete —
53 of 87 items are closed.*
