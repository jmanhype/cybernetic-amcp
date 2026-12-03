# Closing Slate — cybernetic-amcp

**Prepared 2026-12-02, per Jay's closing-slate ruling (voice call, 2026-12-02; `RULINGS-2026-11-28.md` §Closing-slate ruling).** The governed queue is empty (31 CLOSED / 0 OPEN of 31; Q-31 closed by ruling today). The program is **not** declared done until this slate is ruled line by line: survivors are queued and finished (in parallel, per Jay's instruction), kills die on this record, and only then does Issue #86 close as the final receipt.

**Method.** Every line below was swept from the audit records (baseline triage, closing audit, phase receipts, Q-designs/WC reviews/build reports, the rulings log) and cross-checked two ways: (a) against the queue vault — none of these items was ever entered as Q-01–Q-31; and (b) against the code at current main `65b5c2d` (read via `git show`/`git grep` at that commit; the shared clone's checkout was not switched). Items that turned out to be already disposed are listed separately at the end, with their dispositions, so the sweep's completeness is itself on the record.

---

## REAL DEFECTS

**1. DynamicCollector span ingestion is dead — the collector attaches to an event `:telemetry.span/3` never emits, so no span from any producer is ever collected (4 baseline names), and the archeology tests' own `:telemetry.span` misuse (8 names) must be repaired in the same build.**
Evidence: `BASELINE-23-TRIAGE.md` Seam A + test-defect section (proposed item 1, never ruled); verified at `65b5c2d` — `attach_span_handlers/0` still attaches to the bare `[:cybernetic, :archeology, :span]` (`lib/cybernetic/archeology/dynamic_collector.ex:267-274`). Cost: one build (lib + test). **Recommendation: QUEUE** — the largest single block of real baseline names, and a served observability surface that collects nothing is the counterfeit shape this program exists to eliminate.

**2. VSMBridge `push_state`/`pull_state` reply bare `:ok` and silently discard their payloads.**
Evidence: `BASELINE-23-TRIAGE.md` Seam B (proposed item 2, never ruled); verified verbatim at `65b5c2d` — both `handle_call`s destructure `:telemetry.span/3`'s result-only return as `{result, _metadata}` (`lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:179` and `:213`). Cost: small build. **Recommendation: QUEUE** — silent payload loss on an integration surface; same `:telemetry.span/3` misunderstanding as line 1, so the two can be ruled as one telemetry-contract build if Jay prefers.

**3. S2 Coordinator kills itself on its own transport dispatch — lane allocation synchronously `GenServer.call`s the Coordinator from inside the Coordinator.**
Evidence: `BASELINE-23-TRIAGE.md` Seam C (proposed item 3, never ruled); verified at `65b5c2d` — `handle_cast({:transport_message, …})` runs `MessageHandler.handle_message/3` in-process (`lib/cybernetic/vsm/system2/coordinator.ex:87ff`), whose `reserve_slot/1` is a self-call (coordinator.ex:37 × message_handler.ex:251-256). Cost: one build (dispatch restructure). **Recommendation: QUEUE** — the most severe single defect on this slate: a core VSM process dies mid-coordination on a real lib path.

**4. `Memory.store` crashes the S4 Memory GenServer on any non-string content payload.**
Evidence: found by the Q-29 build (reported, unscoped); verified at `65b5c2d` — `store/4` (memory.ex:63) passes caller content to `Embeddings.embed(content)` (memory.ex:346), whose guard is `when is_binary(text)` (`lib/cybernetic/intelligence/embeddings.ex:57`), so a map payload raises FunctionClauseError inside the GenServer. Today's callers cast, which hides the crash from them; nothing protects the server. Cost: small build. **Recommendation: QUEUE** — a server crash on a caller-supplied data shape is exactly the class Q-26/Q-27 spent three items eliminating elsewhere.

**5. Router `check_budget/2` rescues errors but not exits — a dead RateLimiter propagates an exit into the Router's caller.**
Evidence: `Q28-DESIGN-V2.md:20` ("adjacent exposure, noted by WC and not in this item's scope"), restated in the Q-28 build report as found-but-unscoped. Cost: small build. **Recommendation: QUEUE** — Q-26 fixed this exact catch-the-exit shape across the Health tree; this is the one named survivor of the same class, in the live request path.

**6. Q-28 D7 — the Router-side stall exposure: a slow or hung provider leg stalls the LLMBridge mailbox / HTTP request, and Q-28's fallback knowingly amplifies it across legs two through four.**
Evidence: `Q28-DESIGN-V2.md:115` and decision D7 at `:164` — the v2 recommended queueing it; Jay's approvals covered the build, never this item. Cost: census first, then a priced build. **Recommendation: QUEUE** — the design's own recommendation, still unruled; the exposure was accepted knowingly only as a recorded, queued risk, not as a permanent one.

**7. Q-26 residuals, part 1 — `Health.Monitor.check_rabbitmq/0` and `check_prometheus/0` are try/rescue-only; their libraries' exit behaviour is unexamined, so the Health tree's "survives absent subsystems" claim explicitly does not cover them.**
Evidence: `Q26-DESIGN-V2.md:42` and the closure wording at `:129` ("named residuals for Jay to queue or strike at ruling time"). Cost: read-only probe, then a small fix only if the probe finds an exit path. **Recommendation: QUEUE as a probe item** — a health checker carrying two self-declared blind spots should either certify them or fix them, not carry "unexamined" forever.

**8. Q-26 residuals, part 2 — `ControlSupervisor`'s bare `Service.stats()` call (`lib/cybernetic/vsm/system3/control_supervisor.ex:1199`) was excluded from Q-26 by name and never exit-audited.**
Evidence: `Q26-DESIGN-V2.md:44`, `:125`, `:172` (reviser pick 5: left as a named residual for the queue). Cost: small census; fix only if the audit finds the Q-26 kill mechanism. **Recommendation: QUEUE with line 7** — same question, same subsystem family; one residuals item can carry both.

**9. Telegram webhook secret is compared with a plain pattern match, not a constant-time compare.**
Evidence: closing audit charge C24 (STILL OPEN, never queued); verified at `65b5c2d` — `verify_webhook_secret/1` matches `[^expected_secret]` against the header (`lib/cybernetic/edge/gateway/controllers/telegram_controller.ex:61-72`). Cost: tiny build (one function). **Recommendation: QUEUE** — the cheapest security fix on the slate, on a live webhook path; it has survived three audit passes by never being scoped, not by being judged acceptable.

**10. Capabilities Registry `match_semantic/2` is still an exhaustive cosine scan over every capability — real vectors, wrong complexity class.**
Evidence: closing audit charge C7 caveat ("never scoped"); verified at `65b5c2d` — `lib/cybernetic/capabilities/registry.ex:142`, scan body at `:298-307`. Cost: build-sized if indexed; ruling-only if accepted. **Recommendation: RULE IT NOW — accept and document** — Phase 4's D5 already ruled pgvector the primary index; this in-memory scan is a dev-scale path, and building a second index to fix a complexity class nothing in production exercises is scope the record doesn't support. Record it as a named limitation in the moduledoc and move on.

---

## DECISIONS & PROMOTIONS

**11. Goldrush promotion question — all five Engine rules remain `:shadow`; the evidence-gated promotion mechanism exists, no rule has ever been promoted, and no promotion has ever been ruled.**
Evidence: verified at `65b5c2d` — engine moduledoc: five rules born `:shadow`, promotion is manual against a fixture/online bar, "no code path promotes a rule automatically" (`lib/cybernetic/core/goldrush/elixir/engine.ex:13, 62-95`); Phase 2 WC additionally found two rules can never promote on dev traffic. Cost: ruling-only today (no live traffic exists to meet the bar). **Recommendation: RULE IT NOW — shadow until a live-evidence record exists**, as a standing rule rather than a per-rule promotion decision; promoting on fixture evidence alone would be ceremony dressed as the evidence discipline the phase built.

**12. Zombie promotion question — the Detector's verdicts remain shadow-only; wiring a verdict to `ControlSupervisor.intervene({:process, pid}, :restart_component, …)` was deliberately left to "a later ruling on the shadow record" that has never happened.**
Evidence: verified at `65b5c2d` — detector moduledoc (`lib/cybernetic/intelligence/zombie/detector.ex:71-80`); closing audit C17 closed the charge "as designed" with auto-restart explicitly unwired. Cost: ruling-only now; a build if ruled yes. **Recommendation: RULE IT NOW — leave it shadow** — production cluster membership is empty on every current deployment, so wiring restarts to an empty membership buys nothing and risks acting on simulation-scoped verdicts; the question revives on its own when a real cluster exists.

**13. Cluster topology — the shipped config still defaults to libcluster Gossip discovery, which the Phase 5 WC proved does not form a cluster on this VM (NO_PEER), while explicit `Node.connect` works.**
Evidence: verified at `65b5c2d` — `config/config.exs:51-54` (`strategy: Cluster.Strategy.Gossip`); `PHASE-5-DESIGN-WC-REVIEW.md` H4 (weakened on exactly this evidence); Phase 5 v2 built its harness on explicit-connect instead. Cost: ruling-only, plus a small config change if ruled. **Recommendation: RULE IT NOW — explicit-connect is the supported topology**; strike or annotate the Gossip default so the shipped config stops claiming a discovery mode the record proves does not form.

**14. Cluster 3 (Recursion) — final disposition of the 2026-11-28 DEFER.**
Evidence: `RULINGS-2026-11-28.md` (DEFER as sequencing, "not a rejection"); `PHASE-5-DESIGN.md:1-7` — Phase 5 *is* Cluster 3, its defer condition discharged when Phases 1–2 landed; built and merged 2026-11-29 (Phase 5 complete at `07d0c17`), and the Recursive Supervisor's boot question was separately closed as Q-05 (booted, mop-up M6). Cost: ruling-only. **Recommendation: RULE IT NOW — close Cluster 3 as EXECUTED.** Nothing remains to build; this line exists because Jay's closing-slate ruling named the disposition itself, and the record should show the DEFER formally discharged rather than silently forgotten. (This corrects the slate brief's "never executed" framing — verification found the opposite.)

**15. Credential-reuse follow-up — the credential string scrubbed out of the AMQP config in `d765602`/`bda86eb` still ships across the tree as a shared dev default, so rotating the broker credential alone does not retire it.**
Evidence: scrub commits `bda86eb` (runtime.exs fallback removed) and `99b347a` (Q-14: compose-level silent defaults removed); verified at `65b5c2d` by exact-literal match (value deliberately not reproduced here): the scrubbed string still occurs in 13 files, including `start.sh` (×4) and one lib file, `lib/cybernetic/health/monitor.ex` (×1), plus deployment docs and verify scripts. Cost: ruling + one small scrub build. **Recommendation: QUEUE the scrub** — `d765602` retired the string from the one place it was a live config fallback; finishing the job everywhere else it ships is the same hygiene, and a lib-file occurrence is not a docs nit.

**16. The four never-built 2025 subsystems — Issues #11 (IPFS bridge), #12 (Merkle provenance), #23 (SDKs), #24 (Rules Marketplace) — still sit open on GitHub, never built, never entered in the intent pass, never ruled.**
Evidence: closing audit charge C25 (STILL OPEN — never built); `issues-open.json` confirms all four GitHub issues remain open; no intent-pass entry covers them. Cost: ruling-only. **Recommendation: KILL on the record** — close the four GitHub issues as not-planned. Two years, zero evidence, zero consumers; carrying them as open work contradicts the honesty standard the whole program ran on, and anything genuinely wanted later can be filed fresh with evidence.

**17. The live-environment proof boundary — no phase of this program ever ran against a live RabbitMQ broker or live provider keys (none exist on this VM); AMQP behaviour is dispatch-tested and provider behaviour is stub-tested, and that boundary has never been formally accepted.**
Evidence: the standing record of every merge receipt and the closing audit §D environment note. Cost: ruling-only (it cannot be executed from this VM). **Recommendation: RULE IT NOW — accept it as a named, permanent limitation of the remediation's evidence**, so the program's "done" never silently implies live-proven. If a live smoke is ever wanted, it is a new item with its own setup, not a leftover.

---

## RECORDS & HYGIENE

**18. The Q-27 CI read — two GitHub CI runs for the exact Q-27 merge commit `2a5e070` failed (run 46679260100: Test Suite; run 46679260105: test, credo, and format) and the logs have never been read, so nobody knows whether CI failed on the baseline names or on something the local accounting missed.**
Evidence: CI failure notifications of 2026-12-01; flagged to Jay the same day; reading them was never authorized. Cost: read-only investigation. Caveat on the record: the GitHub PAT named 'muse' returned 401 on 2026-12-01, so the read may first need Jay's token decision (regenerate or lapse). **Recommendation: QUEUE as a read-only item** — it is the one piece of standing evidence about a merged tree that nobody has ever looked at, and credo/format are gates this program's local practice deliberately never ran.

**19. Test hygiene — retire the baseline names that measure broken tests, not product: (a) the three RouterTest `select_chain/2` expectations that have disagreed with the shipped chains since the initial commit; (b) System1.MessageHandlerTest's inert `:integration` tag (its full-tree dependency should carry the Q-17 named gate); (c) gate the three wildcard-DNS SSRF names behind an environment gate, per the triage's own disposition.**
Evidence: `BASELINE-23-TRIAGE.md` (test-defect and environment sections; proposed item 4, never ruled). Cost: small test-only build; zero lib change. **Recommendation: QUEUE** — cheap, test-only, and it stops 7 of the 23 baseline names from pricing broken tests as accepted product debt. (Lines 1–3 retire the remaining 8 real-defect names; with this line, the honest baseline becomes zero names plus the documented flake families.)

**20. Two deployment docs still instruct logging into Grafana with "admin/[REDACTED — Q-40 scrubbed default]".**
Evidence: verified verbatim at `65b5c2d` — `docs/DEPLOYMENT.md:145` and `docs/DEPLOYMENT_PROOF.md:43,146`; noted during the backlog phase (Q-14) and deliberately left untouched there. Cost: tiny docs edit. **Recommendation: QUEUE, folded into line 15's pass** — either the docs are wrong or the default is live; both readings are the same credential-hygiene job, and it should be done once, together.

**21. SSESupervisor supervises zero children — its only child spec is commented out; it exists to own the `:sse_connections` ETS table.**
Evidence: closing audit charge C23 (PARTIALLY CLOSED residual, never queued); verified at `65b5c2d` — `lib/cybernetic/edge/gateway/sse_supervisor.ex` `init/1` children list contains only the commented-out ConnectionTracker spec. Cost: ruling-only (plus a moduledoc correction if accepted). **Recommendation: RULE IT NOW — accept it as an ETS-owning supervisor by design and make the moduledoc say exactly that**; the shape is honest once the documentation stops presenting commented code as a child.

**22. File the program's closing record into the repo — the audit/design/WC/rulings record lives only in this workspace (`~/workspace/cybernetic-amcp-audit/`); the repo itself carries only `docs/AUDIT-2026-11-23.md` and `docs/AXIOMATIC-DESIGN-2026-11-26.md`.**
Evidence: offered 2026-11-27, not picked; every subsequent record (closing audit, verification pass, all Q-designs and WC reviews, this slate, the rulings log) exists only workspace-side. Cost: small records action at program close. **Recommendation: QUEUE** — the evidence chain is the program's product as much as the code is; it should survive in the repo it describes, filed once, at the end, including this slate and Jay's rulings on it.

---

## Already disposed — not on the slate (sweep completeness)

- **Closing audit §0 items 1–6** (DatabaseTool counterfeit, S4 masked success, sanitizer DateTime crash, ETS-only mutations, Recursive VSM boot status, algedonic S5 leg) → entered the queue as **Q-01–Q-06**, closed in the mop-up phase, and independently re-verified 6/6 CLOSED by execution (`CLOSING-AUDIT-VERIFICATION-2026-11-29.md`).
- **Closing audit §E register** → Q-07 (clock struck), Q-08 (seed born shadow), Q-09 (finding→draft path built), Q-10 (anchor publication — closed by ruling, no), Q-11 (PlanBoard rename), Q-12 (ErrorView built), Q-13 (debris deleted), Q-14 (deployment fixes) — all CLOSED.
- **Closing audit charges C21/C22** (AuthManager, alert sink) and the weak-tests backlog → **Q-15, Q-16, Q-17** — CLOSED.
- **Charge C20 (Planner scope)** → **Q-18**, closed by ruling and executed (IP-28 fully executed; merge `65b5c2d`).
- **Charge C1's StatusManager ghost reference** → **Q-19 Item A**, CLOSED. (C1's other residual — S1's handler verifies-and-forwards — is the handler's designed behaviour per the Phase record, not a flagged defect.)
- **Q-24** (RateLimiter `:medium` crash) → CLOSED; its downstream defect became **Q-27** → CLOSED; Q-27's timeout mismatch (M2) became **Q-29** → CLOSED.
- **Q-25's** gated-suite defects → **Q-30** → CLOSED; Q-30's decision D3 → **Q-31** → CLOSED BY RULING 2026-12-02 (two-party NonceBloom semantics accepted as the permanent design). *Records note: the rulings log (`RULINGS-2026-11-28.md`, Q-31 entry) records this closure with `nd doctor` clean over all 31 issues; a vault `nd list --all` read during this sweep still rendered `amcp-d3ux` with the open symbol — flagged here so the discrepancy is reconciled on the record rather than discovered later.*
- **Backlog-phase finds** (Health.Monitor memory crash → Q-26; alert cooldown defect → fixed inside Q-16's branch; flipped pins → rewritten and merged) — all CLOSED.
- **Q-19's Item C/D finds** (PromEx `metrics:` option, PolicyEngine phantom probe) — disposed inside Q-19 itself, CLOSED.
- **Closing audit §B's "one stale comment in LLMBridge"** — checked at `65b5c2d` during this sweep; no matching stale text found by grep. Not presented: unverified at current main, likely already cleaned by a later phase.
- **Issue #86's stale checkboxes** — all ticked by 2026-11-30 (Q-20–Q-23 record four of the closures); #86 itself stays open only as the program's receipt thread, per the procedural note below.

---

## Procedural note and counts

Per Jay's ruling: Jay rules each line above **keep / kill / queue**. Lines ruled *queue* enter the governed queue as new items and are worked **in parallel** (Jay's instruction, 2026-12-02); lines ruled *kill* die on this record; lines marked "rule it now" are decided by the ruling itself and need no build. **Issue #86 closes as the program's final receipt only after every surviving line is finished** — and only then is cybernetic-amcp declared done.

**Counts: 22 lines** — Real Defects 10 (lines 1–10) · Decisions & Promotions 7 (lines 11–17) · Records & Hygiene 5 (lines 18–22). Recommendations by kind: queue 14 (lines 1–9, 15, 18–20, 22 — line 20 folded into line 15's pass) · rule it now 7 (lines 10–14, 17, 21) · kill 1 (line 16).
