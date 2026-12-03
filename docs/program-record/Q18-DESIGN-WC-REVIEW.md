# Q-18 WC Review — FR8.4 / PlanBoard does not plan

Cross-family weaponized-curiosity refutation pass on `Q18-DESIGN.md`
(census at main `2a5e070`; verification at main `f60872b` — see §2),
run 2026-12-02 under Jay's ruling: WC first on all seven queue
designs, each reviewed from a genuinely different model family than
the designer. The design was written by a Claude-family agent; this
seat is **Z.ai GLM** via the z.ai coding API
(`https://api.z.ai/api/coding/paas/v4/`), model **`glm-5.4`** — the
strongest non-flash GLM on the endpoint's model list.

**Seat output, verbatim:** `wc-q18-probes/glm-raw-output.txt`
(26,719 bytes, two calls — see run history). Brief as sent:
`wc-q18-probes/glm-brief.md`.

**Run history, disclosed.** (1) The first attempt (2026-12-02) was
BLOCKED: `~/.zai_api_key` did not exist in this environment; no API
call was made and no family was substituted. That record is
preserved at `wc-q18-probes/glm-raw-output.blocked-record.txt`, and
the earlier version of this file (the BLOCKED mandate the re-run
followed) is superseded by this rewrite. (2) Jay restored the key
2026-12-02 (verified live before the run). (3) The re-run's first
call dropped mid-flight on a transport disconnect
(`RemoteDisconnected`, ~4.5 min, no response). (4) The retry,
streamed, completed but hit the output-length cap mid-Q2
(`finish_reason: length`; 18,246 chars of review). (5) A
continuation call on the same seat, given the truncated text plus
one new grep hit, completed the review (`finish_reason: stop`).
The raw file is the two completions concatenated at the truncation
point. No other family was substituted at any point.

**Headline:** the census's core survives refutation — no goal
producer, no plan consumer, no executor, and the IP-28 KILL's words
reach FR8.4-as-written. What does not survive is the design's
record-keeping around that core. **7 SURVIVES · 8 WEAKENED ·
0 REFUTED** of 15 claims — but three sub-claims were refuted inside
WEAKENED claims: C2's letter (the merge mechanism), C3's ":ready is
terminal", and C15's "only the FR statement and the typespec
overclaim". The seat's one-line summary: *"Option A stands — with
gates… Gate 4 is the one that decides it: add the supersession
pointer to the committed FR register, or Option A reproduces the
exact defect it exists to kill."*

---

## 1. The GLM seat's verdicts (attributed; full text in the raw output)

### SURVIVES

- **C1** — FR8.4-as-written is the four-part demand (goal →
  decomposition, capability-grounded, DAG, downstream executor).
  Verified against the intent-pass entry; the catalogue itself was
  not in the pack, and part (4) is #65-scoped chain demand.
- **C5** — Execution.Handoff consumes no plan steps and has zero
  callers; #65's executor was never built; nothing reads a
  finalized plan's steps. (Near-landing: `initiate/3` takes an
  opaque context map — a caller *could* smuggle steps into it —
  but with zero callers the question is moot.)
- **C10** — Option B duplicates procedure authoring minus
  governance. The seat's strongest attack (B is goal-pattern
  *selection*, not authoring) only makes B worse: SOPs additionally
  *execute*, so B is authoring-without-governance **and** without
  execution.
- **C11** — Option C standalone is planning theatre; independently
  barred by the standing KILL.
- **C12** — Option D is the only route to FR8.4-as-written and
  requires explicitly reversing the IP-28 KILL. ("Phase-sized" is
  an unverifiable estimate, not load-bearing.)
- **C13** — Option E contradicts the ruling's "code stays" half and
  buys nothing over A — understated, in fact: E *without* a
  restatement leaves the FR overclaim fully scored, so E is
  strictly worse than A unless wrapped in A anyway.
- **C14** — The trim's enumeration is complete for the two states:
  the seat's full-source scan found plan-level `:executing` exactly
  once (typespec) and `:complete` exactly three times (typespec,
  :289 guard, :361 filter); broadcast payloads and telemetry names
  carry no trimmed atoms, so the wire bar is satisfiable.
  (Residual: whether tests reference a trimmed state was
  unverifiable from the pack; the build bar's disclosure covers
  it. And the trim is not a complete honesty pass — see C15.)

### WEAKENED

- **C2 — letter refuted, substance intact.** `merge_contributions/1`
  is `Map.merge(%{id: "step-#{idx}", status: :pending,
  dependencies: []}, step)` — the contributor's map wins, so a
  submitted `%{dependencies: ["step-3"], status: :running,
  id: "my-id"}` survives into the finalized plan verbatim. The
  design's "defaults it to `[]`", "nothing ever populates it", and
  "reindex as step-0…n" are wrong in mechanism. What survives is
  load-bearing: the board itself populates nothing and **never
  traverses** dependencies — no topological sort, no validation,
  flat priority-ordered list. Same nit on the goal: it is broadcast
  in the `planner.request` payload, logged, and returned by
  `get_plan/1`; what's true is that no module logic reads it.
  *"Q-18 must not trade one overclaim for a smaller one."*
- **C3 — ":ready is terminal" refuted; the design contradicts
  itself.** The cancel guard (plan_board.ex:289) rejects only
  `[:complete, :cancelled]`; since `:complete` is unreachable,
  every reachable non-cancelled state is cancellable — `:ready →
  :cancelled` and `:failed → :cancelled` are real transitions, and
  only `:cancelled` is truly terminal. The design's own §7
  behaviour bar ("cancel from `:pending`/`:planning`/`:ready` …
  still covered") presupposes the transition §2 denies. Bonus
  finding: cleanup's deletable filter (:361) **excludes `:ready`** —
  finalized plans are never deleted, so §2's "terminal plans older
  than 24 h are deleted" is inaccurate. The trim stays safe
  (post-trim guard `[:cancelled]` is behaviour-equivalent), but
  the closure record's state graph must be corrected.
- **C4 — census integrity impeached.** The operative claim (one
  lib/+config/ hit outside the module) stands, but the brief's
  Exhibit 9 stated "zero hits for request_plan /
  submit_contribution / finalize_plan … anywhere in lib/ or
  test/", which is incompatible with 18 tests exercising those
  functions — at least one census statement is demonstrably wrong,
  so §0's "the consumer census is decisive" is overstated until
  the greps are re-published with correct exclusions and counts.
  Also: the topic grep was scoped to lib/ only; no stated grep
  covered the telemetry plane or the `:planner_event` wrapper.
  (See §2 for whose statements these were — it matters.)
- **C6 — half censused, half attested only by the author.** The
  PlanBoard-directed half is covered by the `request_plan` grep
  and the SOP characterization verifies from the SOPEngine
  moduledoc; but "VSM S3/S5 flows formulate no goals" is a
  negative existential over code not in the evidence pack.
- **C7 — unverifiable from the pack.** `hermes/registry.ex` and
  `capabilities/registry.ex` were not attached; the :133/:136/:142
  line claims could not be checked by the seat. Nothing
  contradicted them. (Resolved by the orchestrator — §2.)
- **C8 — first half forced by the text; the tail overstates.**
  KILL/KEEP in the rulings file are dispositions on *intents*
  (KEEP IP-30 keeps an intent; KILL IP-44 kills a function that
  "does not survive"); one does not "KILL" a documentation
  overclaim — overclaims get corrected, not killed — and "code
  stays under an honest name" only makes sense if the ambition is
  dead while the artifact is retained. **The KILL reaches
  FR8.4-as-written's demand, not merely the 2025 module's
  overclaim.** But "not an open product question / unexecuted
  paperwork" overreaches: the ruling never mentions FR8.4 or
  restatement, the same file says nothing is built or deleted on
  the strength of rulings alone, and D2's text, D3's trim, D4's
  placement, D5's note are new decisions requiring Jay's sign-off.
  The *product* question is closed; the *closure* is an
  authorization-bearing act, not paperwork.
- **C9 — the precedent in the pack points the other way.** The
  2026-11-29 re-matrix post-dates the 2026-11-28 KILL and **still
  scored FR8.4 as "STILL — the one untouched diagonal defect"**,
  against the committed FR text and under the pre-rename module
  name. The repo's audit practice demonstrably scores against the
  committed FR table, not the rulings log. D4 amends everything
  *except* the document the audits actually read and leaves no
  in-doc pointer. The "dated snapshot" defence is **a loophole**:
  legitimate only for documents actually functioning as snapshots;
  `docs/AXIOMATIC-DESIGN-2026-11-26.md` is the de facto live FR
  register (two audits scored live code against it). The remedy
  preserves the snapshot concept: a supersession pointer (an
  addendum line beneath the FR table, or a successor register the
  audit protocol names as authoritative) — history not rewritten,
  the original row stands, the auditor opening line 101 is
  redirected in one line.
- **C15 — the "only" clause is refuted by the module itself.**
  Moduledoc: "Shared plan board using AMQP topic routing" — false;
  the module uses Phoenix.PubSub exclusively. `finalize_plan`'s
  @doc: "Finalize a plan and prepare for execution" — an execution
  that never follows. Both are overclaims **in the very file the
  honesty branch touches**, beyond the typespec. The
  tests-are-honest half was unverifiable from the pack. The
  continuation added a third: `planner.response` is declared in
  `@topics` and listed in the moduledoc ("Contributions from
  systems") but is never emitted on or subscribed to —
  contributions arrive by direct `GenServer.call` — so the
  moduledoc's subscribe-and-contribute story is itself an
  overclaim, and the dead topic is the wire-level twin of the
  phantom `:executing` state.

### The seat's Q2 judgments (counterexample hunt)

- `.beads/issues.jsonl:16` (GH#64 mirror, closed) — not a consumer;
  mildly *supports* the design (the source demand is closed at the
  issue level too).
- `README.md:88` ("planner" in a tree comment) — stale naming
  residue post-rename; cosmetic, not a census miss that matters.
- `archeology-results.json` — inert generated artifact; no threat.
- `docs/AUDIT-2026-11-23.md` — a committed audit dossier, no
  runtime existence; genre evidence for C9 (the repo keeps
  producing dossiers that score against the FR table).
- Tests as spec — **not a consumer in any sense that matters**:
  tests are a client of the API, not a driver of the function; if
  anything, "tests are the only caller" sharpens the orphan
  characterization. The suite does corroborate C3: its cancel
  coverage encodes the `:ready → :cancelled` transition §2 denied.
- `specs/platform/plan.md` §4.2.2 (fed to the seat in the
  continuation) — **the demand's own source text**: stub signatures
  and the topic map match the shipped module; the ancestor sketch
  the module was built from. Not a consumer. Its existence
  strengthens C8's first half (the KILL's object is the ambition
  this spec embodies) — and it impeached a second Exhibit 9
  statement (see §2).
- Census-method attack: classes a lib/ grep can miss are
  string-constructed module names, config-wired topic consumers
  (the topic grep was lib/-only), and telemetry observers (an
  observer is not a driver — immaterial). MCP registration is
  ruled out by the whole-tree module-name grep. *"The runtime
  conclusion survives; the census's reliability as executed does
  not."*

---

## 2. Orchestrator verification (my own checks, separate voice)

Verification point: main `f60872b`. `plan_board.ex`, `handoff.ex`,
`capabilities/supervisor.ex`, and `plan_board_test.exs` are
**byte-identical between the census commit `2a5e070` and
`f60872b`** (git diff, per-file). `application.ex` changed only by
the unrelated Q-29 additions (BreakerTaskSupervisor /
BreakerSupervisor child specs); the design's boot claim re-verified
at `f60872b` — `Cybernetic.Capabilities.Supervisor` is an
application child at application.ex:283 (line drifted from :274),
and PlanBoard is its third child (supervisor.ex:46).

- **C2 mechanism — CONFIRMED from source.** `merge_contributions/1`
  (plan_board.ex:395-410) is exactly the `Map.merge(defaults, step)`
  the seat quoted; contributor-supplied `id`/`status`/
  `dependencies` override the defaults. The design's §2 mechanism
  wording is wrong; its substance (no board-side population, no
  traversal, no lookup, no execution) is correct. Also confirmed:
  zero `Registry`/`discover` references in the module; `goal`
  occurrences are the type (:53), the client (:94-95), storage
  (:164), the broadcast payload (:179), and a Logger line (:184) —
  never read by any logic.
- **C3 — CONFIRMED on both legs, plus corroboration.** State
  assignments in the module are exactly `:pending` (:166),
  `:planning` (:209), `:ready` (:256), `:cancelled` (:295),
  `:failed` (:354) — no `:executing`/`:complete` assignment
  anywhere; `:executing` appears exactly once in all of `lib/` for
  this module (the :49 typespec; Handoff's `:executing` is a
  different module's real state). Cancel guard at :289 and the
  cleanup filter at :361 (`[:complete, :failed, :cancelled]`,
  `:ready` excluded → finalized plans are never deleted) read
  exactly as the seat described. My addition: the test literally
  named "cannot cancel completed plan" (plan_board_test.exs:153)
  never creates a `:complete` plan — it finalizes to `:ready` and
  asserts `:ready`, with a comment conceding finalized plans "can
  still be cancelled". The suite's assertions are honest; that one
  title overclaims, and its behaviour corroborates the seat's
  refutation of ":ready is terminal".
- **C4 — the impeached statements were the brief's, not the
  design's; the design's census re-verifies clean.** Plainly: the
  two false statements the seat proved (Exhibit 9's "zero hits …
  in lib/ or test/" and "case-insensitive 'planner' hits are
  exactly the four items") were introduced by **me** when
  assembling the evidence pack. The first came from an exclusion
  pattern (`capabilities/plan_board`) that also swallowed
  `plan_board_test.exs` — the tests in fact call the client API
  **35 times**. The second came from a `head -20` truncation of
  the grep output. The **design's own** census statements are
  narrower and correct: §2 claims the grep over `lib/` + `config/`
  (module name: exactly one outside hit, supervisor.ex:46 —
  re-verified at `f60872b`, whole-tree as well), and §2 describes
  the 18 tests separately and accurately. The seat's verdict
  stands against the pack; against the design, C4's operative
  claim is **verified**, and what survives of the weakening is
  (a) §0's rhetoric ("decisive") should have been scoped to what
  was actually grepped, and (b) the design never grepped `config/`
  for topic strings or the specs corpus — gaps I have now closed:
  topic strings (`planner.request/update/complete`,
  `:planner_event`, the telemetry prefix) over the **whole tree**
  hit only the module, its test, and `specs/platform/plan.md`;
  `config/` contains zero occurrences of "plan" at all; the
  whole-tree file list for case-insensitive "planner" (excluding
  module + test) is: `.beads/issues.jsonl`, `README.md`,
  `archeology-results.json`, `docs/AUDIT-2026-11-23.md`,
  `docs/AXIOMATIC-DESIGN-2026-11-26.md` (the FR register itself),
  `lib/cybernetic/application.ex` (a comment + the supervisor
  child), `lib/cybernetic/capabilities/supervisor.ex`, and four
  2025 spec files under `specs/platform/` — every one a document,
  a mirror, or a comment; none a runtime surface.
- **Census-method residuals — now closed.** String-constructed
  module names: `Module.concat` exists in the tree only in
  `archeology/catalog.ex` (a source scanner; it dispatches to
  nothing), and a whole-tree string grep for `PlanBoard` covers
  string literals and finds only the child spec. Config-wired
  consumers: ruled out (zero "plan" in `config/`). Telemetry
  observers: no `[:cybernetic, :capabilities, :planner]` reference
  exists outside the module — and as the seat noted, an observer
  would not be a driver anyway.
- **C6 — narrowed and verified in its operative form.** The claim
  the design's argument needs is "no goal producer *for
  PlanBoard*", which the caller census proves (zero `request_plan`
  callers outside the module's own tests). `Service.
  analyze_episode/1` callers in `lib/` outside service.ex: none
  (re-verified at `f60872b`). The SOP characterization verifies
  against the moduledoc (born draft, promotion-gated, bounded
  runner vocabulary `tag`/`publish`/`audit_note`/`sop`/`workflow`,
  callers `:operator`/`:review_loop`/`:workflow_hook`). The seat
  is right that the sentence as written ("VSM S3/S5 flows
  formulate no goals") is broader than the evidence; the v2
  should carry the narrowed form.
- **C7 — CONFIRMED by the orchestrator; the seat's weakening was
  a pack defect.** At `f60872b`: `Hermes.Registry.invoke_tool/3`
  at hermes/registry.ex:133, `Capabilities.Registry.discover/1` at
  registry.ex:136, `match_semantic/2` at registry.ex:142 — the
  design's line numbers are exact. (My brief should have attached
  the excerpts; Gate 1 below keeps the requirement for the v2
  record.)
- **C8 — text verified.** The orphans paragraph
  (RULINGS-2026-11-28.md:17) reads exactly as quoted in the brief,
  including "IP-28 (planner intent — code stays under an honest
  name)", and the same file's framing line ("Nothing is built or
  deleted on the strength of these rulings alone…") is verbatim.
  The seat's two-half reading is anchored in both texts. The
  intent-pass IP-28 entry (Exhibit 5) also verifies verbatim
  against INTENT-PASS-2026-11-27.md.
- **C9 — CONFIRMED.** Dates and texts: KILL ruled 2026-11-28; the
  final re-matrix is dated 2026-11-29 and scores FR8.4 "**STILL —
  the one untouched diagonal defect**" against the original FR
  text, naming the DP by its pre-rename name
  (`Planner.Collaboration`, `collaboration.ex`); the closing
  audit (2026-11-29) likewise carries the Planner charge as
  STILL OPEN (C20). Two post-ruling audits, both scoring against
  the committed register — the seat's precedent argument is
  factually exact.
- **C15 — CONFIRMED, with one line-number correction.** The AMQP
  sentence is the moduledoc's first line (plan_board.ex:3; the
  seat said line 4). The module aliases Phoenix.PubSub and
  contains no AMQP reference. `finalize_plan`'s @doc at :104
  reads "Finalize a plan and prepare for execution" verbatim.
  `planner.response`: declared at :43 in `@topics` (:41-46) and
  listed in the moduledoc at :13; the only broadcasts in the
  module are plan_request (:177), plan_update (:216), and
  plan_complete (:264, :301) — `plan_response` is never emitted,
  and `submit_contribution/2` (:100) is a direct `GenServer.call`.
  The seat's correction of my continuation message (I called it "a
  topic the shipped module does not have"; it is declared and
  dead, not absent) is accepted and recorded here.
- **Seat quality:** not shallow. The review is code-cited
  throughout; its three hardest hits (C2's `Map.merge` precedence,
  C3's cancel/cleanup mechanics, C15's moduledoc overclaims) all
  verified from source after the fact, and two of its catches
  (C3's internal contradiction with §7, C9's re-matrix precedent)
  are arguments from the design's own documents, not grep luck.
  Its C4 impeachment landed on the evidence pack rather than the
  design — disclosed as such above — but the pack was the
  orchestrator's work, and the seat was right to refuse the census
  as presented.

---

## 3. Gates for v2 (the seat's list, adopted as the review's output)

A Q18 v2 — i.e., the amended ruling package Jay is asked to rule
on (D1–D5 as revised) — must satisfy all of the following.
(Bracketed notes are my verification status, not amendments.)

1. **Re-publish the census, reproducibly.** Corrected greps:
   test-file API-call counts; a whole-tree case-insensitive
   "planner" list that accounts for `specs/platform/plan.md`;
   topic-string greps extended to `config/`; a telemetry-prefix
   grep; and the two registry files' excerpts verifying
   `invoke_tool/3`, `discover/1`, `match_semantic/2` with line
   numbers. *[Substantially executed in §2 above — the v2 must
   carry the corrected greps in its own record, not cite this
   review's prose.]*
2. **Correct the state-graph record.** The closure must state:
   `:ready` is cancellable, `:failed` is cancellable, and
   `:ready` plans are never deleted (the :361 filter excludes
   `:ready`). Decide explicitly whether the retention gap is
   fixed in the trim branch (a behaviour change — disclosed) or
   left and recorded; it must not slip in under the wire bar.
3. **Re-scope or explicitly bound the honesty trim.** The
   moduledoc's "AMQP topic routing" line, `finalize_plan`'s
   "prepare for execution", and the subscribe-and-contribute
   story (incl. the declared-dead `planner.response`) are in the
   same file the branch already touches, with zero wire impact.
   Either extend D3 to them or record them as known residue; the
   closure record may not repeat "only the FR and typespec
   overclaim".
4. **Amend D4 — the load-bearing gate.** Add a supersession
   pointer to `docs/AXIOMATIC-DESIGN-2026-11-26.md`: one addendum
   line beneath the FR table (ruling ref + the restated FR8.4
   text; the original row retained as the dated record), or a
   designated successor register the audit protocol names as
   authoritative. Without this, C9 is unsupported by the repo's
   own precedent and Option A closes Q-18 on paper while the
   committed register keeps generating the false defect.
5. **Test disclosure by name** for any test referencing a trimmed
   plan state; confirm the suite's `:ready`-cancel coverage
   remains — it is the spec for the transition §2 wrongly denied.
6. **Records-bar wording:** the closure must state that Q-18's
   resolution is *authorized* by Jay via D1–D5 (per the rulings
   file's own rule that nothing executes on rulings alone), not
   "unexecuted paperwork of an existing ruling".
7. **D2 text check against the actual merge mechanism:** the
   restated FR may say "no goal decomposition, no execution"
   (true) but must not claim the board never carries dependencies
   — contributor-supplied `dependencies`/`status` survive
   `Map.merge`. One overclaim must not be traded for a smaller
   one.
8. Optional cosmetic: README.md:88's "planner" comment — fix or
   record as known stale naming.

**Net effect on the queue item:** Q-18's recommendation (Option A,
close by ruling) **stands with gates**. The census core — no goal
producer, no plan consumer, no executor, and a KILL whose words
reach FR8.4-as-written — survived a genuinely adversarial
cross-family pass, and Options B–E remain correctly rejected. What
the WC changed is the closure's shape: D4 must be amended (Gate 4),
D3 widened or explicitly bounded (Gate 3), §2's state graph and
merge mechanism corrected in the record (Gates 2, 7), and the
closure framed as Jay's authorization, not paperwork (Gate 6).
With those amendments the design is ready for Jay's ruling step;
no further WC is required.
