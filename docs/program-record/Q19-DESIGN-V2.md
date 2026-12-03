# Q-19 Design v2 — Residual Phantom References (scope corrected: four references, one automated bar)

**Queue:** Q-19 (`amcp-gj9l`), OPEN.
**Repo:** jmanhype/cybernetic-amcp @ `2a5e070`.
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Supersedes:** `Q19-DESIGN.md` (v1), md5 `e84f7342443fcabe5b751727989214c6` — verified before this revision; v1 stays byte-unchanged.
**WC pass:** `Q19-DESIGN-WC-REVIEW.md` — run 1 (2026-12-02 morning): the Gemini seat never answered (provider-wide 503s, 7 attempts; failure record stands in the review's §0). Run 2 (same day, `gemini-3-flash-preview`): **9 SURVIVES · 1 WEAKENED · 2 REFUTED**, plus the orchestrator's independent verification (§2 of the review) and its corrections of the seat's reasoning (§6). Verdict: **Items A and B are correctly identified and their dispositions stand; the design's completeness claim (C9) and build bars (C10) are REFUTED by both voices; v2 must carry gates G1–G4 and G6–G10.**
**Gates adopted:** Jay adopted WC gates **G1–G10 in full on 2026-12-02**. G5 (re-run the seat) was discharged by run 2 itself. This v2 folds the remaining nine in; each is marked where it lands.
**Charter:** v1 charged two items. The WC pass proved the tree holds **four** code-position references to modules that do not exist, and that v1's own sweep had all four in its unmatched output and dispositioned none of them individually. Q-19's defect was never the two charged items alone — it is that this repo grows phantom references silently, and v1's census method ("classify the leftovers by known kinds") is the mechanism that lets them survive. V2 therefore has two halves: dispose of all four references (§§1–3), and replace the census/bar method that missed two of them (§4, §5).

**Headline:** A and B survive as designed. The new content is Item C (`Cybernetic.Telemetry.PromEx`, unguarded, the most severe of the four), Item D (`Cybernetic.VSM.System5.PolicyEngine`, a second guarded probe), the full 28-name enumeration both voices converged on, and an automated undefined-module bar that runs against that enumeration as an allowlist — not the blanket sweep the seat specified, which §6 of the review proved would false-positive on names that are not modules at all.

---

## 0. What v2 changes, and what it does not

**Unchanged from v1** (seat verdicts in brackets):

- Item A's disposition: **delete the StatusManager reference** (A1). [C2–C5 SURVIVES]
- Item B's disposition: **keep `Handler.process/1`, honestly labelled** (B1). [C6, C7 SURVIVES; C8 WEAKENED — the rationale is rewritten in §1.2 to meet the weakening head-on]
- D3's archeology fold-in and D4's closure shape, restated in §6 with their status flagged.

**Changed:**

1. **Scope: two items become four.** Items C and D are folded into Q-19's build (G6). §2, §3.
2. **The sweep's unmatched set is enumerated name by name** — 28 names, each with a disposition (G1/G10). §4. V1's "almost all false positives of known kinds" summary is withdrawn; the scoped claim underneath it (StatusManager is the only undefined-module reference in `lib/cybernetic/vsm/system1/` and `lib/cybernetic/core/mcp/`) was verified true by both voices and is retained as a scoped claim only.
3. **The build bar is replaced.** V1's single-string grep bar is REFUTED (C10): it would pass a tree still containing Items C and D. The new bar is an automated undefined-module validation over the §4 enumeration (G9, corrected per review §6; G4). §5.
4. **Two wording sharpenings are carried into the design's own text** (G3, and review §2 on C3): Item A's path has **no production producer** in `lib/`, and Item B's AMQP leg **was never live** — the consumer that called it was itself never started. §§1.1, 1.2.
5. **Two new decisions** (D5, D6) for Items C and D, answers following adopted gates G6–G8. §6.

---

## 1. Items A and B — as v1, with the sharpenings carried

### 1.1 Item A: `Cybernetic.VSM.System1.StatusManager` — DELETE the reference (unchanged)

Census as v1 §1, verified at every point by the orchestrator (review §2, C2/C4) and the seat (C2–C5 SURVIVES): the reference at `lib/cybernetic/vsm/system1/message_handler.ex:193-196` is the only code mention; the module never existed (`git log -S` → initial commit `698d43d` only); the `whereis` nil-guard is total, so no crash is possible; nothing consumes `{:status_update, _, _}` anywhere in the tree.

One sharpening, carried per review §2/§6: v1 called this a "live path." Precisely: the `"status_update"` dispatch is **reachable on S1's real entry point** (`handle_message/3`, driven by the VSM AMQP consumer), and a committed run log shows the debug line firing under test. But **no production producer of S1 status updates exists in `lib/`** — the only in-tree enumerator of the operation is the archeology `TrafficGenerator`, and this VM has no broker, so production frequency is unproven and unprovable here. The seat's run-2 reasoning overstated this ("executes in production"); v2 uses the narrower wording. The disposition does not turn on it: reachable-or-not, the broadcast has no consumer and the target never existed.

**Disposition (A1, unchanged):** remove `broadcast_status_internally/2` and its call in `handle_status_update/2`; the handler keeps its debug log line. ~8 lines, 1 file. A2 (point at a real module) remains not honestly available — no module wants these messages. A3 (implement StatusManager) remains rejected — an unread mailbox, with telemetry already covering the neighbouring paths [C5 SURVIVES].

### 1.2 Item B: `Cybernetic.Core.MCP.Handler.process/1` — KEEP, with the honesty concession stated plainly

Census as v1 §2, verified (review §2, C6/C7; seat SURVIVES on both): real, working, tested function (`lib/cybernetic/core/mcp/handler.ex:13-27`; tests at `test/core/mcp_result_path_test.exs:65,84`); zero production callers; its only caller, the generic AMQP Consumer, was deleted in `a3fee05` (2026-11-27, coupling #6) as never-started dead code; the replacement VSM consumer routes elsewhere.

**The never-live sharpening (G3):** v1 wrote "the transport it served was retired." The `a3fee05` commit body states the deleted consumer was itself **never started by any supervisor** — so the AMQP leg Item B served was never live even before the deletion. B was not orphaned by a retirement; it was born attached to a transport that never ran. V2's narrative and the B1 moduledoc text (§5) both carry this wording.

**Meeting C8 head-on.** The seat WEAKENED B1's framing, and the weakening is correct: *"a caller-less surface kept for possible future use is dead code; labelling satisfies the doc standard, not the utility question."* V1's "honest retention, not dead-code keeping" was semantic deflection, and v2 withdraws it. The retention case, restated without deflection:

- **Conceded:** by the utility test, `Handler.process/1` is dead code today. It executes only under test. Any v2 text or moduledoc that implies otherwise fails the standard this item exists to enforce.
- **The retention argument is not utility — it is cost asymmetry plus evidence preservation.** (i) Runtime footprint of keeping it is exactly zero: the module is never started, never called, holds no state, appears in no supervision tree. (ii) Its tests are the regression record of the P0 MCP result-path fix (`1b19328`); deleting the handler deletes the subject those tests pin, and the result-path behaviour they protect is live on the Registry/Anubis paths that share the code underneath. (iii) Deletion is irreversible-ish in the only way that matters here — re-creating the seam later means re-deriving the protocol translation, not re-typing it — while retention is reversible at any time by a future D2 ruling at zero additional cost.
- **What retention is not:** a claim that MCP-over-AMQP is planned, wanted, or likely. No caller, client, or issue asks for it [v1 §4, B3 — unrefuted]. If Jay weighs the utility test above cost asymmetry, D2 (delete) is the honest alternative and v2 prices it unchanged.

**Disposition (B1, rationale rewritten):** keep the module and its tests; add the moduledoc paragraph specified in §5. The label must contain the concession ("no production caller; dead by the utility test; retained by ruling Q-19/D2 for the reasons recorded in Q19-DESIGN-V2 §1.2") and the never-live fact — not v1's softer "no production caller since `a3fee05`."

---

## 2. Item C (NEW): `Cybernetic.Telemetry.PromEx` — contract check first, disposition conditional on it (G7, sequenced per review §6)

**Census (orchestrator-found, seat-confirmed as C11 SURVIVES):** `lib/cybernetic/edge/gateway/router.ex:94` — the Phoenix LiveDashboard route carries `metrics: Cybernetic.Telemetry.PromEx`. No such module is defined anywhere; the real module is `Cybernetic.PromEx` (`lib/cybernetic/prom_ex.ex`). This is Item A's class — a reference to a module that does not exist — with two differences that make it the most severe of the four: it is **unguarded** (no `whereis`/`ensure_loaded?` softens it), and it sits on an operator-facing page.

**Blast radius, stated at the verified size (review §6 correction of the seat's "fatal"):** the reference is an atom in a keyword list; nothing resolves it at compile time or boot. Resolution happens when the LiveDashboard metrics page is mounted, so the failure is confined to that page's request — the application does not crash. Unguarded and real, but page-scoped, and the exact failure mode has not been execution-proven on this VM.

**Why the disposition is conditional — the contract problem.** LiveDashboard's `metrics:` option is not "a module that exists"; it is a module that **defines `metrics/0` returning a list of `Telemetry.Metrics` definitions**. Verified at `2a5e070`: `Cybernetic.PromEx` exports `plugins/0`, `dashboard_assigns/0`, and `dashboards/0` — **it has no `metrics/0`**. It is a PromEx application module (its dashboards are Grafana JSON, a different mechanism entirely). So the seat's G7 as written — "correct the reference to point at the real module, and verify whether it satisfies the contract" — presumes its conclusion: on the face of `prom_ex.ex`, the repoint target does **not** satisfy the contract, and a bare repoint would trade a page that fails on a missing module for a page that fails on a missing function. Review §6 flagged exactly this sequencing flaw. V2 therefore orders it:

1. **Step 1 — the contract check (before any edit).** In the build's preflight, execute: `Code.ensure_loaded?(Cybernetic.PromEx) and function_exported?(Cybernetic.PromEx, :metrics, 0)`, and read the LiveDashboard version's `metrics:` requirement from the locked dependency. Record the result in the build receipt either way. Expected outcome on current evidence: **fails** (no `metrics/0` exists).
2. **Step 2a — if the check passes** (the tree changed, or the check surprises): repoint `router.ex:94` to `Cybernetic.PromEx`. One line.
3. **Step 2b — if the check fails** (expected): the repoint is **not** made. The disposition falls to D5's fallback (§6): remove the `metrics:` option from the `live_dashboard` call. The dashboard keeps its other pages (`additional_pages: [lifecycle: …]` is untouched); the metrics page goes away rather than pointing at a module that cannot serve it. Writing a `metrics/0` adapter (a new module defining Telemetry.Metrics for the dashboard) is a feature — priced in §6 as D5's third option, not folded silently into a cleanup item.

Under no branch does the build ship a reference known not to resolve. That is the whole content of Item C.

## 3. Item D (NEW): `Cybernetic.VSM.System5.PolicyEngine` — DELETE the probe (G8)

**Census (orchestrator-found, seat-confirmed as C12 SURVIVES):** `lib/cybernetic/workers/telegram_dispatcher.ex:328-336` — a private `list_policies/0` assigns `policy_engine = Cybernetic.VSM.System5.PolicyEngine` and probes it with `Code.ensure_loaded?/1` + `function_exported?(policy_engine, :list_policies, 0)`, falling back to `{:error, :not_available}`. No such module exists; `Cybernetic.VSM.System5.Policy` does. This is Item A's exact shape — a guarded probe of a module that was never there, fail-safe, silently returning the fallback on every call since it was written. The `/policies` Telegram command (dispatcher :155) therefore always lands in its error/empty handling.

**The probe cannot be fixed by a rename — verified fact:** `System5.Policy` does **not** export `list_policies/0` (its API is `put_policy/2`, `get_policy/1`, `diff_policy/3`, `active_operational_policy/0`). The only `list_policies/0` in `lib/` belongs to `Cybernetic.Intelligence.Policy.Pipeline` (`pipeline.ex:373`) — a different subsystem, and one whose return is a bare list, not the `{:ok, policies}` shape the dispatcher's clauses expect. There is no one-word repair; the probe points at a function that exists nowhere in the form it expects.

**Disposition (G8, unified with Item A):** delete the probe. `list_policies/0` becomes the honest statement of current behaviour — `{:error, :not_available}` — with a comment recording that no policy-listing backend is wired to the dispatcher. **Behaviour change: none** (the probe's fallback is what executes today, on every call). Explicitly *not* done in this item: wiring the dispatcher to `Pipeline.list_policies/0`. That would change what `/policies` replies (from always-unavailable to live data), needs the `{:ok, _}` shape reconciled, and is a feature decision for its own item if Jay ever wants it — the same reasoning that rejected B3 for Item B.

## 4. The enumerated unmatched set (G1/G10) — 28 names, each dispositioned

Method, stated so the bar in §5 can reproduce it: uppercase-segment `Cybernetic.*` references extracted from `lib/**/*.ex` at `2a5e070` (254 names), minus names with a top-level `defmodule` in `lib/` (226) = **28 unmatched**. (V1 counted 246/254/29 and the review's re-run 226/254/28; the defined/unmatched variance is nested-`defmodule` extraction method, recorded in review §2. The reference count, 254, is identical across all three runs.) Per review §6's correction of G10's premise: **all 28 were in v1's sweep output** — v1's failure was classifying them by "known kinds" without per-name dispositions, which is what this table repairs. Every name not in §§1–3 is dispositioned **no action — not a module reference of the defect class**, with its kind named; the §5 bar treats this table as the allowlist.

| # | Name | Kind / where it appears | Disposition |
|---|---|---|---|
| 1 | `Cybernetic.VSM.System1.StatusManager` | **Item A** — `whereis` probe, message_handler.ex:193 | **Delete reference** (§1.1) |
| 2 | `Cybernetic.Telemetry.PromEx` | **Item C** — LiveDashboard `metrics:`, router.ex:94 | **Conditional** (§2/D5) |
| 3 | `Cybernetic.VSM.System5.PolicyEngine` | **Item D** — guarded probe, telegram_dispatcher.ex:329 | **Delete probe** (§3) |
| 4 | `Cybernetic.Core.Transport.AMQP.Consumer` | Deleted module (`a3fee05`); survives only as archeology metadata strings (dynamic_collector.ex:436,444) + a comment (entry_points.ex:149) | Inert text; fold-in is D3 (§6) |
| 5 | `Cybernetic.ClusterSupervisor` | Registered process name | No action — not a module |
| 6 | `Cybernetic.Supervisor` | Registered name (top supervisor) | No action — not a module |
| 7 | `Cybernetic.Integrations.Registry` | Registered process name | No action — not a module |
| 8 | `Cybernetic.Core.Resilience.AlertDeliverySupervisor` | Registered process name | No action — not a module |
| 9 | `Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry` | Registered name (Registry) | No action — not a module |
| 10 | `Cybernetic.VSM.Recursive.DynamicSup` | Registered process name | No action — not a module |
| 11 | `Cybernetic.VSM.Recursive.Registry` | Registered name (Registry) | No action — not a module |
| 12 | `Cybernetic.VSM.AMQPConsumer.S1` | Registered process name | No action — not a module |
| 13 | `Cybernetic.VSM.AMQPConsumer.S2` | Registered process name | No action — not a module |
| 14 | `Cybernetic.VSM.AMQPConsumer.S3` | Registered process name | No action — not a module |
| 15 | `Cybernetic.VSM.AMQPConsumer.S5` | Registered process name | No action — not a module |
| 16 | `Cybernetic.VSM.System1.AgentSupervisor` | Registered name (DynamicSupervisor, operational.ex:13) | No action — not a module |
| 17 | `Cybernetic.VSM.System1` | Namespace prefix (apps/vsm/query.ex) | No action — not a module |
| 18 | `Cybernetic.VSM.System2` | Namespace prefix | No action — not a module |
| 19 | `Cybernetic.VSM.System4` | Namespace prefix | No action — not a module |
| 20 | `Cybernetic.VSM.System5` | Namespace prefix | No action — not a module |
| 21 | `Cybernetic.Core.Transport.AMQP` | Namespace prefix | No action — not a module |
| 22 | `Cybernetic.VSM.System4.Providers` | Namespace prefix | No action — not a module |
| 23 | `Cybernetic.Intelligence.Policy` | Namespace prefix | No action — not a module |
| 24 | `Cybernetic.Edge.Gateway` | Namespace prefix | No action — not a module |
| 25 | `Cybernetic.Core.MCP.Hermes.Registry.Tool` | Nested struct (defined inside its parent, invisible to top-level extraction) | No action — real, extraction artifact |
| 26 | `Cybernetic.PubSub` | Phoenix.PubSub process name (child spec, not a `defmodule`) | No action — real, not a module def |
| 27 | `Cybernetic.PostgrexTypes` | Defined via `Postgrex.Types.define/2`, not a `defmodule` | No action — real, extraction artifact |
| 28 | `Cybernetic.Edge.Gateway.ConnectionTracker` | Commented-out child spec (sse_supervisor.ex:40) | No action — inert comment; noted, not edited |

After this build lands, the unmatched set on the merged tree must be exactly rows 4–28 minus any D3 fold-in effect on row 4 (its strings name row 4's module; if D3 folds them in, row 4 leaves the set too) — and rows 1–3 must be **gone**, not reclassified.

## 5. Build scope and bars

**Diff scope (if ruled):**

- `lib/cybernetic/vsm/system1/message_handler.ex` — Item A deletion (§1.1).
- `lib/cybernetic/core/mcp/handler.ex` — Item B moduledoc only, carrying the §1.2 concession + never-live wording (G3).
- `lib/cybernetic/edge/gateway/router.ex` — Item C, exactly one of: the repoint (Step 2a) or the `metrics:` removal (Step 2b), per the contract check's recorded result.
- `lib/cybernetic/workers/telegram_dispatcher.ex` — Item D probe deletion (§3).
- `lib/cybernetic/archeology/dynamic_collector.ex` + `entry_points.ex` — only if D3 folds the strings in.
- `test/support/` — the §5.1 validation helper (new file; the only test-tree addition).

### 5.1 The bar: automated undefined-module validation (G9 as corrected by review §6; G4)

V1's bar — `grep -rn "StatusManager"` returns zero — is withdrawn (C10 REFUTED: Items C and D sail past it). The seat's G9 as literally specified — extract every `Cybernetic.*` atom and assert `Code.ensure_loaded?/1` — is also not adopted as written: review §6 proved it false-positives on rows 5–24 of §4 (registered names and namespace prefixes are not modules and will never load). The adopted mechanism reconciles G9 with G1:

- A `test/support` helper (or script under `scripts/`, builder's choice — see reviser picks) re-runs the §4 extraction on the merged tree and asserts: **the unmatched set equals §4's allowlist (rows 4–28, adjusted for D3) — no more, no less.** Any new unmatched name fails; any of rows 1–3 still present fails. This is G9's intent (a class-wide automated bar, not a string grep) with G1's enumeration as its allowlist, which is the only form in which it can run green on a correct tree.
- The helper ships as a test the suite runs, so the bar re-fires on every future suite run — a phantom introduced next year fails CI instead of waiting for the next census. (Whether it also belongs in CI's credo/format jobs is out of scope; the suite is the bar.)
- Receipt must include the helper's output on the merged tree, listing the final unmatched set name by name against §4.

**Remaining bars (from v1, unchanged where they survive):**

- Suite accounting vs the then-current baseline names: zero new failures; S1 handler tests, MCP result-path tests, and the Telegram dispatcher tests pass (targeted runs named in the receipt).
- BOOT_OK soak (established `boot_check.exs`, `mix run --no-start`).
- Item C's contract-check output (§2 Step 1) printed in the receipt, whichever way it lands.
- No xref/compile-warning bar is claimed for Items A or D: a `whereis`/`ensure_loaded?` probe of a nonexistent module compiles silently — that is how both survived. §5.1's helper is the substitute, and unlike v1's grep it covers the class.

## 6. Decisions for Jay (restated; changes flagged)

1. **D1 — Item A disposition:** A1 delete the reference (recommended) / A3 implement StatusManager. **UNCHANGED from v1** [C2–C5 SURVIVES].
2. **D2 — Item B disposition:** B1 keep + honest moduledoc (recommended, on the §1.2 cost-asymmetry argument with the dead-code concession in the label itself) / B2 delete Handler + its tests / B3 scope wiring as its own item. **Recommendation unchanged; rationale rewritten** — v1's "honest retention, not dead-code keeping" framing is withdrawn per C8 WEAKENED.
3. **D3 — Archeology strings (§4 row 4):** fold the two metadata strings + comment into the same commit (recommended — same deletion, same class) / leave as known-accepted. **UNCHANGED from v1**; the seat did not examine D3 (recorded in review §6), so it carries no WC verdict either way.
4. **D4 — Closure shape:** Q-19 closes on the merge receipt covering Items A–D (+B1's doc note) — recommended; B and C's non-code halves close by their labels/receipts, mirroring the HNSW retention precedent. **Widened** from v1 (which covered A + B only) to the four-item scope; the seat did not examine D4.
5. **D5 — Item C disposition (NEW; follows adopted G6/G7):** run the contract check first, then: repoint if it passes / **remove the `metrics:` option if it fails (recommended expectation, per §2)** / commission a `metrics/0` adapter module as a separate item. The check's result, not this ruling, selects between the first two; this ruling pre-commits the fallback so the build never has to improvise one.
6. **D6 — Item D disposition (NEW; follows adopted G6/G8):** delete the PolicyEngine probe, behaviour unchanged (recommended) / wire the dispatcher to `Pipeline.list_policies/0` as a separate feature item (not this build).

## 7. [Reviser pick] calls made in this v2

No gate was silently re-decided; the following are judgment calls the gates left open, flagged per the standing rule:

1. **[reviser pick] Item C fallback = remove the `metrics:` option** (D5/§2 Step 2b) over writing a Telemetry.Metrics adapter in-item. G7 named the repoint and the check but no fallback; removal keeps Q-19 a cleanup item and prices the adapter honestly as its own decision. If Jay prefers the adapter, D5's third option carries it.
2. **[reviser pick] §5.1's bar is a suite test, not a CI-job addition** — the suite is where every prior item's bars have lived, and it re-fires without touching CI config (whose current state is itself an open flag on the Q-27 merge). The helper's exact home (`test/support` vs `scripts/`) is left to the builder.
3. **[reviser pick] Item B's moduledoc carries the concession verbatim** ("dead by the utility test; retained by ruling") rather than a paraphrase — C8's point was that softer wording is how the deflection happened, so the label uses the seat's own terms.

## 8. Must-NOT list

- No repoint of Item C before the contract check is executed and recorded (§2) — the seat's G7 ordering error is not to be repeated by the build.
- No behaviour change smuggled in as cleanup: Item D's deletion preserves today's always-`:not_available` outcome; wiring to Pipeline is D6's separate item or nothing.
- No blanket `Code.ensure_loaded?` sweep as the bar (§5.1) — it cannot pass on a correct tree.
- No softening of Item B's label (§1.2) at build time; if the concession wording is wrong, that is a D2 conversation, not an edit.
- No scope growth beyond §§1–5: the §4 allowlist rows marked "no action" are not a cleanup menu.
