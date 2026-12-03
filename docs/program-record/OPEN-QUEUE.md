# OPEN QUEUE — cybernetic-amcp governed queue

**Stood up 2026-11-29 by Jay's order.** Purpose: no open item for this repo ever again lives only as a footnote in a document. Every open item has an ID, an owner, a state, a source, and a next action — in ONE place that phase work must reference.

**Store:** the Paivot `nd` vault at `~/workspace/cybernetic-amcp-audit/open-queue/.vault` (prefix `amcp`). This file is the human front door and the governance charter; the vault is the system of record. If the two ever disagree, the vault wins and this file is corrected.

## Governance rules

1. **States.** Every item is in exactly one governance state, carried as an `nd` label (`gov:*`) and mirrored in the `nd` status:
   - **OPEN** (`gov:open`, nd status `open`) — recorded, not yet ruled or scoped into work.
   - **RULED** (`gov:ruled`, nd status `open`) — Jay has ruled on it; the ruling is recorded in the item; build not yet started.
   - **IN-FLIGHT** (`gov:in-flight`, nd status `in_progress`) — scoped into a named design/branch/phase that is actively moving.
   - **CLOSED** (`gov:closed`, nd status `closed`) — done, with the closing receipt named in the item.
2. **Leaving OPEN.** An item leaves OPEN only by (a) Jay's ruling, recorded in the item, or (b) a merge/design receipt that references its queue ID (Q-number and/or nd ID). Silence, drift, and "it was mentioned in a report" close nothing.
3. **Entry rule.** New findings from audits, WC passes, reviews, and builds enter this queue **before** any report about them is considered complete. A report that names a new open item without a queue ID is unfinished.
4. **Single source.** This queue is the single source for open work. Documents (designs, audits, rulings logs) may quote it; they may not fork it. Per-item detail lives in the `nd` issue body (source, finding, next action).
5. **Owners.** `jay` = a ruling or pick is owed by Jay. `cosmo` = agent-owned work in flight. Unassigned = recorded backlog, no owner until scoped.

## Commands (any future session)

```bash
ND="$HOME/.local/bin/nd --vault ~/workspace/cybernetic-amcp-audit/open-queue/.vault"
$ND list                      # everything not closed
$ND list --json               # machine-readable
$ND ready                     # actionable, unblocked
$ND show <amcp-id>            # one item, full body
$ND q "title"                 # quick-capture a new item (then flesh out the body + labels)
$ND create --title "…" -p 2 -t bug --assignee cosmo --labels "gov:open,q-NN" -d "SOURCE: … NEXT ACTION: …"
$ND update <id> --status in_progress --set-labels "gov:in-flight,…"   # state change
$ND close <id>                # only with a closing receipt named in the body
$ND doctor                    # vault integrity check
```

## Register (seeded 2026-11-29; nd ID in parentheses)

| Q | Item | State | Owner | Next action |
|---|---|---|---|---|
| Q-01 (`amcp-5vpf`) | DatabaseTool counterfeit — `database.analyze` fabricates metrics | CLOSED | cosmo | Closed by mop-up merge 1/3 (`4f07e1d`); receipts #86 comment 7268625750 |
| Q-02 (`amcp-8mbe`) | S4 Service masked success (`{:ok, provider: :null}` on outage) | CLOSED | cosmo | Closed by mop-up merge 1/3 (`4f07e1d`); receipts #86 comment 7268625750 |
| Q-03 (`amcp-upkb`) | Audit sanitizer crashes on struct payloads (= Phase 3 deviation #6) | CLOSED | cosmo | Closed by mop-up merge 2/3 (`04ee9a0`); receipts #86 comment 7268907014 |
| Q-04 (`amcp-ag54`) | SemanticContainer post-create mutations ETS-only | CLOSED | cosmo | Closed by mop-up merge 2/3 (`04ee9a0`); receipts #86 comment 7268907014 |
| Q-05 (`amcp-4zof`) | Recursive VSM boot status never decided | CLOSED | cosmo | Closed by mop-up merge 3/3 (`2c1610b`); receipts #86 comment 7269069816 |
| Q-06 (`amcp-ys1n`) | Algedonic S5 leg — no clause in System5.MessageHandler | CLOSED | cosmo | Closed by mop-up merge 3/3 (`2c1610b`); receipts #86 comment 7269069816 |
| Q-07 (`amcp-l1vp`) | Phase 3 deviation #3 — injectable `opts[:now]` clock | CLOSED | cosmo | Closed by ruled-slate merge (`b546f6a`); receipts #86 comment 7270566558 |
| Q-08 (`amcp-7q6x`) | Phase 3 deviation #5 — governance seed bypasses shadow floors | CLOSED | cosmo | Closed by ruled-slate merge (`b546f6a`); receipts #86 comment 7270566558 |
| Q-09 (`amcp-muit`) | Phase 3 deviation #7 — no finding→draft-policy-artifact path | CLOSED | cosmo | Closed by merge `1669716`; receipts #86 comment 7352146098 |
| Q-10 (`amcp-hpe3`) | Phase 1 D3 — external publication of daily audit anchor | CLOSED | cosmo | Closed by Jay's ruling 2026-11-29: NO external publication; file-only anchor stands, no code |
| Q-11 (`amcp-8973`) | IP-28 rename — Planner → PlanBoard | CLOSED | cosmo | Closed by PlanBoard rename merge (`7a26d98`); receipts #86 comment 7271166616 |
| Q-12 (`amcp-z9wf`) | Missing `ErrorView` module (ride-along R2) | CLOSED | cosmo | Closed by ruled-slate merge (`b546f6a`); receipts #86 comment 7270566558 |
| Q-13 (`amcp-98g0`) | Debris file `hnsw/index.ex.failed` (ride-along R1) | CLOSED | cosmo | Closed by ruled-slate merge (`b546f6a`); receipts #86 comment 7270566558 |
| Q-14 (`amcp-9e6s`) | Issue #86 P1 — #78 deployment fixes | CLOSED | cosmo | Closed by backlog merge 1/5 (`e609f20`); receipts #86 comment 7272838154 |
| Q-15 (`amcp-o10z`) | Issue #86 P2 — AuthManager hardening | CLOSED | cosmo | Closed by backlog merge 2/5 (`63f12af`); receipts #86 comment 7273297602 |
| Q-16 (`amcp-u2dq`) | Issue #86 P2 — alerts have no sink | CLOSED | cosmo | Closed by backlog merge 4/5 (`cec4d2a`); receipts #86 comment 7274482988 |
| Q-17 (`amcp-u2nw`) | Issue #86 P2 — weak tests | CLOSED | cosmo | Closed by backlog merge 5/5 (`73cb2ca`); receipts #86 comment 7274732110 |
| Q-24 (`amcp-5lsu`) | RateLimiter `check_budget_limits/3` missing `:medium` clause — crashes `Service.analyze_episode/1` | CLOSED | cosmo | Closed by Q-24 merge (`638441d`); receipts #86 comment 7282869647 |
| Q-27 (`amcp-m9w6`) | S4 Service — provider network error kills the caller (bad return value exit) instead of degrading to fallback | CLOSED | cosmo | Closed by merge `2a5e070` (branch `fix/q27-breaker-throw-seam`, tip `8fc14be`): breaker `catch :throw` + `handle_info` catch-all + D4 spec widening, plus Jay's authorized one-line telemetry-handler test fix (2026-12-01); both acceptance tests green on main; receipts #86 comment 7316386236 |
| Q-28 (`amcp-yhu6`) | Router path — no fallback on network errors (whitelist at router.ex:134); the live/production path per the Q-27 caller census | CLOSED | cosmo | Closed by merge `2f3570b`; receipts #86 comment 7353307728 |
| Q-29 (`amcp-q661`) | Breaker call-timeout mismatch — `Breaker.call/3` default 5,000 ms vs provider stack 30 s + retries; slow/hung provider kills the Service by `{:timeout}` exit | CLOSED | cosmo | Closed by merge `8babefe`; receipts #86 comment 7354512819 |
| Q-30 (`amcp-a4y6`) | Q-25 gated-suite repair — the 5 OTEL propagation tests the Q-25 macro un-gated fail for three pre-existing causes | CLOSED | cosmo | Closed by merge `44f56a4`; receipts #86 comment 7360873390 (baseline 28 → 23 names) |
| Q-31 (`amcp-d3ux`) | NonceBloom enrich/validate asymmetry — publish→validate non-composable on one node | CLOSED | cosmo | Closed by Jay’s ruling 2026-12-02 (close-by-ruling: two-party semantics are the accepted design; `validate_message/1` has zero production callers); #86 comment 7362748530 |
| Q-25 (`amcp-v8a1`) | `OTEL.with_span/3` is a plain function — wrapped code never runs inside a span; wrapper tracing decorative | CLOSED | cosmo | Closed by merge `3dd1e44`; receipts #86 comment 7352490364 |
| Q-26 (`amcp-16of`) | Health.Monitor `check_memory_system/0` uncaught exit when S4 Memory isn't booted (minimal tree only) | CLOSED | cosmo | Closed by merge `c7dfedd`; receipts #86 comment 7351854384 |
| Q-18 (`amcp-a4xb`) | Planner scope mismatch (FR8.4) — still defective | CLOSED | cosmo | Closed by closure merge `65b5c2d` (IP-28 fully executed); receipts #86 comment 7362660078 |
| Q-19 (`amcp-gj9l`) | Residual phantoms — `Handler.process/1`, S1 StatusManager ghost | CLOSED | cosmo | Closed by merge `e954454`; receipts #86 comment 7352795270 (allowlist follow-up merged `f60872b`, #86 comment 7356113728) |
| Q-20 (`amcp-p5rx`) | #86 P1 embeddings/index — **CLOSED** by couplings #4–#5 (2026-11-26) | CLOSED | cosmo | Tick the stale #86 checkbox when next editing it |
| Q-21 (`amcp-9y41`) | #86 P1 LLM budget routing — **CLOSED** by couplings #1–#2 (2026-11-26) | CLOSED | cosmo | Tick the stale #86 checkbox |
| Q-22 (`amcp-6adf`) | #86 P1 WASM validator — **CLOSED** by disarm, Phase 3 (2026-11-28) | CLOSED | cosmo | Tick the stale #86 checkbox |
| Q-23 (`amcp-yh3o`) | #86 P2 Anubis migration — **CLOSED** 2026-11-27 | CLOSED | cosmo | Tick the stale #86 checkbox |
| Q-32 (`amcp-672b`) | Closing slate line 1 — DynamicCollector span ingestion dead (event `:telemetry.span/3` never emits); archeology test span misuse in same build | CLOSED | cosmo | Closed by telemetry-contract merge `d7a01e7` (with Q-33); receipts #86 comment 7369897602 |
| Q-33 (`amcp-5f0e`) | Closing slate line 2 — VSMBridge `push_state`/`pull_state` discard payloads | CLOSED | cosmo | Closed by telemetry-contract merge `d7a01e7` (with Q-32); receipts #86 comment 7369897602 |
| Q-34 (`amcp-tejw`) | Closing slate line 3 — S2 Coordinator self-call on transport dispatch | CLOSED | cosmo | Closed by merge `5894c43`; receipts #86 comment 7370153326 |
| Q-35 (`amcp-ssuu`) | Closing slate line 4 — `Memory.store` crashes Memory GenServer on non-string content | CLOSED | cosmo | Closed by merge `6279a25`; receipts #86 comment 7370540550 |
| Q-36 (`amcp-lysr`) | Closing slate line 5 — Router `check_budget/2` does not catch exits (dead RateLimiter) | CLOSED | cosmo | Closed by merge `dd0cb53`; receipts #86 comment 7374881738 |
| Q-37 (`amcp-tl7n`) | Closing slate line 6 — Q-28 D7 Router-side stall exposure | CLOSED | cosmo | Closed by merge `2554bff`; receipts #86 comment 7375134381 |
| Q-38 (`amcp-430a`) | Closing slate lines 7+8 — Q-26 residuals probe (`check_rabbitmq`/`check_prometheus` exits; ControlSupervisor `Service.stats()` at :1199) | CLOSED | cosmo | Closed by merge `d5996aa`; receipts #86 comment 7375394440 |
| Q-39 (`amcp-6be0`) | Closing slate line 9 — Telegram webhook secret plain pattern match (closing audit C24) | CLOSED | cosmo | Closed by merge `cc2b26a`; receipts #86 comment 7375621826 |
| Q-40 (`amcp-u35q`) | Closing slate line 15 (+ line 20 folded in) — credential-reuse scrub across 13 files; Grafana default-credential docs | CLOSED | cosmo | Closed by merge `5e928d2`; receipts #86 comment 7375864713. **D1 rotation attestation remains operator-owed (Jay)** — the one obligation surviving the program |
| Q-41 (`amcp-qet8`) | Closing slate line 18 — Q-27 CI read (runs 46679260100 / 46679260105 for `2a5e070`, never read) | CLOSED | cosmo | Read complete (`SLATE-L18-CI-READ.md`): all CI redness inherited from parent `638441d`, nothing Q-27-introduced; Q-27 closure stands clean. Closed 2026-12-03 by Cosmo under Jay's delegated authority (2026-12-03 03:10 CT) |
| Q-42 (`amcp-9b3f`) | Closing slate line 19 — test hygiene (RouterTest `select_chain` expectations; inert `:integration` tag; SSRF env gate) | CLOSED | cosmo | Closed by merge `f31241b` (baseline 7 → 0 names); receipts #86 comment 7376084290 |
| Q-43 (`amcp-z5f1`) | Closing slate line 22 — file the program's closing record into the repo | OPEN | — | **EXECUTES LAST**, at program close, immediately before #86 closes |
| Q-44 (`amcp-e7lm`) | Residual R2 from SLATE-L3-DESIGN-V2 §8 — S2 Coordinator target-key disagreement: `handle_coordination/2` reads `:systems` (atom) alone while `coordination_lanes/1` reads four key spellings; string-keyed `"coordination"` payloads silently fan out to nobody | CLOSED | cosmo | Closed by merge `c4e447f`; receipts #86 comment 7379479474 |
| Q-45 (`amcp-9s02`) | Q-34 span test is order-dependent — a stale OTEL span from the duplicate-lane test leaks through the async batch exporter into the span test's first-match `wait_for_spans` (found at the Q-34 merge verification, 2026-12-02; order-dependence execution-proven by seed variation; production behaviour not implicated) | CLOSED | cosmo | Closed by merge `4459fd7`; receipts #86 comment 7378257573 |
| Q-46 (`amcp-8opz`) | Recursion retrofit — reshape Recursive Supervisor children to the adopted spec: every System 1 embeds its own subsystems 3, 4, 5 (Jay's rulings 2026-12-03: spec adopted in his words; retrofit ordered. Source: DeadZen DM Aug 6, 2024; full read `DEADZEN-DM-FULL-READ.md`) | CLOSED | cosmo | Closed by merge `e51034d`; receipts #86 comment 7379960114. Embedded 4 stands SPEC-UNMET by design (v2 §3.7/§7) |
| Q-47 (`amcp-693o`) | `MIX_ENV=integration` cannot boot — env-keyed cases (`validate_configuration/0` application.ex:328, runtime.exs secret cases :150/:228, two gateway plugs) have no `:integration` clause; born broken at initial commit `698d43d`, never a working env | CLOSED | cosmo | Closed by merge `e28b747`; receipts #86 comment 7378892396 |

## Inventory disagreements found at seeding (2026-11-29)

1. **Issue #86's checkboxes are stale against its own receipts.** Four #86 items (P1 embeddings, P1 budget routing, P1 WASM, P2 Anubis) show as open checkboxes on GitHub but were closed by merged work with receipts posted on that same issue. They are seeded here as CLOSED (Q-20–Q-23) with the closing merges named; the GitHub checkboxes should be ticked whenever Jay next edits #86. The queue, not the checkbox list, is now authoritative.
2. **Phase 3 deviation #6 = mop-up item 3.** The closing audit carries the sanitizer crash in both §0 (item 3) and §E (item 3); seeded once as Q-03 with the cross-reference in its body.
3. **Missing ErrorView = §E item 8 = mop-up ride-along R2.** One item (Q-12), two source names; same for the debris file (closing-audit §B debris = ride-along R1 = Q-13).
4. No other source disagreements: where the closing audit (2026-11-29, verified at `07d0c17`) and the rulings log differed in emphasis, the audit's verified state was used.
