# Q-18 — Design v2: FR8.4 closure by ruling (amended ruling package)

Supersedes `Q18-DESIGN.md` v1 (md5 `d7eab5bef4027044f0b29872b63e4ca0`).
Census at main `2a5e070`; WC verification at `f60872b`; this v2's facts
re-verified at main `44f56a4` (the census files — `plan_board.ex`,
`handoff.ex`, `capabilities/supervisor.ex`, `plan_board_test.exs`, and the
committed FR register — are byte-identical from `2a5e070` through
`44f56a4`; both intervening merges were test-only). Queue item Q-18
(`amcp-a4xb`). Revised 2026-12-02 after the cross-family WC pass
(`Q18-DESIGN-WC-REVIEW.md`, Z.ai GLM-5.4 seat: **7 SURVIVES · 8 WEAKENED ·
0 REFUTED**); **Jay adopted all 8 WC gates on 2026-12-02**, and this v2
carries all eight as binding elements of the ruling package. What the WC
refuted inside WEAKENED claims — v1's merge-mechanism wording, ":ready is
terminal", and "only the FR statement and the typespec overclaim" — is
corrected in the record (§2), not patched over. Analysis only; no code
changed, no branch, no commits; the supersession pointer in §8 is
*specified* here, not applied.

---

## §0 Headline

Unchanged in disposition, changed in shape. **Option A stands: Q-18
closes by ruling.** The planner intent was killed by Jay's 2026-11-28
IP-28 ruling; the consumer census (§4) is decisive in its narrowed,
re-published form (§2.1): **nothing in the system produces goals for
PlanBoard, and nothing consumes plans.** Options B–E remain rejected
(§5).

What the WC changed is what a legitimate closure consists of. Per the
rulings file's own rule — nothing is built or deleted on the strength of
rulings alone — the IP-28 KILL closed the *product* question; it did not
itself execute a closure. **This package is therefore framed as what it
is: an authorization-bearing act that Jay is asked to grant (§12), not
"unexecuted paperwork of an existing ruling"** (Gate 6). And the closure
must reach the document the audits actually score against: v1's D4 left
the committed FR register untouched, and the repo's own precedent (two
post-KILL audits scoring FR8.4 as STILL OPEN against that register)
proves rulings alone do not propagate. **D4 is amended to add a
supersession pointer to `docs/AXIOMATIC-DESIGN-2026-11-26.md`** (Gate 4,
§7/§8). The honesty trim is likewise widened to every verified overclaim
in the file it touches (Gate 3, §6).

---

## §1 What the WC changed — map

| Gate | Folded at | Effect |
|---|---|---|
| G1 Re-published census | §2.1 | Corrected greps carried in this record, reproducibly |
| G2 Corrected state graph + retention decision | §2.2, §6 | `:ready`/`:failed` are cancellable; `:ready` plans are never deleted — gap **left and recorded** by explicit decision |
| G3 Widen-or-bound the trim | §6 | Trim **widened** to all three further overclaims as documentation corrections; **bounded** at the `@topics` declaration itself (wire rule), recorded as residue |
| G4 Supersession pointer (load-bearing) | §7 D4, §8 | D4 amended; exact pointer form specified |
| G5 Test disclosure by name | §2.3, §9 | One named test; **zero** test adjustments required |
| G6 Closure = Jay's authorization | §0, §3, §7, §12 | Framing corrected throughout; the slate in §12 is the ask |
| G7 D2 checked vs merge mechanism | §2.2, §7 D2 | D2 text verified clean and **adopted unchanged** |
| G8 README cosmetic (optional) | §11 RP2 | Optional rider, **not a bar** |

Decisions changed vs v1: **D3 and D4** (substance), **D1** (framing
language only, per G6). **D2 and D5 are unchanged** — D2 after the G7
check, D5 as carried. Each is flagged in §7.

---

## §2 The corrected census (Gates 1, 2, 5, 7)

### 2.1 Re-published census, reproducibly (Gate 1)

All greps at `44f56a4` (identical results at `f60872b`; census files
byte-identical `2a5e070`→`44f56a4`):

- **Module references.** `git grep PlanBoard` over `lib/` + `config/`:
  exactly one hit outside the module itself — the child spec at
  `lib/cybernetic/capabilities/supervisor.ex:46`. `config/` contains
  **zero** occurrences of "plan" at all. PlanBoard is booted
  (`Cybernetic.Capabilities.Supervisor` is an application child,
  application.ex:283; PlanBoard is its third child) and has **zero
  production callers**.
- **Tests.** `test/cybernetic/capabilities/plan_board_test.exs`: 18
  tests; the client API (`request_plan`/`submit_contribution`/
  `finalize_plan`/…) is called **35 times**. (The WC's C4 impeachment
  landed on the review brief's evidence pack, whose exclusion pattern
  had swallowed the test file; v1's own census statements were narrower
  and re-verify clean. The corrected counts are the ones above, and
  they are the record now.)
- **Topic strings, whole tree.** `planner.request`, `planner.update`,
  `planner.complete`, `planner.response`, `:planner_event`, and the
  telemetry prefix `[:cybernetic, :capabilities, :planner]` hit **only**
  the module, its test, and `specs/platform/plan.md` (the 2025 source
  sketch — a document, not a consumer).
- **Whole-tree "planner" file list** (case-insensitive, excluding the
  module and its test): `.beads/issues.jsonl` (GH#64 mirror, closed),
  `README.md` (see RP2), `archeology-results.json` (inert generated
  artifact), `docs/AUDIT-2026-11-23.md` (committed dossier),
  `docs/AXIOMATIC-DESIGN-2026-11-26.md` (the FR register itself),
  `lib/cybernetic/application.ex` (a comment + the supervisor child),
  `lib/cybernetic/capabilities/supervisor.ex`, and four 2025 spec files
  under `specs/platform/`. Every one is a document, a mirror, or a
  comment; none is a runtime surface.
- **Dynamic-dispatch residuals, closed.** `Module.concat` exists in the
  tree only in `archeology/catalog.ex` (a source scanner; it dispatches
  to nothing); a whole-tree string grep for `PlanBoard` covers string
  literals and finds only the child spec. Config-wired topic consumers
  are ruled out by the zero-"plan" `config/` result. Telemetry observers
  would not be drivers in any case.
- **Registry excerpts (v1 §3's line claims, verified at `44f56a4`).**
  `Hermes.Registry.invoke_tool/3` at `lib/cybernetic/core/mcp/hermes/registry.ex:133`;
  `Capabilities.Registry.discover/1` at `lib/cybernetic/capabilities/registry.ex:136`;
  `match_semantic/2` at `registry.ex:142`. The ingredients #64 assumed
  (capability index, tool invocation) are real; neither end of the
  planning chain is (§4).

### 2.2 The merge mechanism, corrected (Gates 7, 2)

V1 §2 described `merge_contributions/1` wrong in mechanism. The verified
mechanism (`plan_board.ex:396-410`): contributions are sorted by
priority descending, their steps flat-mapped and reindexed, and each
step is built as

```elixir
Map.merge(%{id: "step-#{idx}", status: :pending, dependencies: []}, step)
```

**The contributor's map wins.** A submitted
`%{dependencies: ["step-3"], status: :running, id: "my-id"}` survives
into the finalized plan verbatim — contributor-supplied
`id`/`status`/`dependencies` override the defaults. What survives of
v1's claim, and is load-bearing: **the board itself populates nothing
beyond defaults, never traverses or validates dependencies (no
topological sort, no DAG), never calls the capability registry, and
executes nothing.** Step-level fields are contributor-supplied data.
Likewise the `goal`: stored (`:164`), broadcast in the
`planner.request` payload (`:179`), logged (`:184`), and returned by
`get_plan/1` — but never read by any module logic. (Gate 7 consequence
for D2: §7.)

**The state graph, corrected.** State assignments in the module are
exactly `:pending` (`:166`), `:planning` (`:209`, first contribution),
`:ready` (`:256`, finalize), `:cancelled` (`:295`), `:failed` (`:354`,
timeout). `:executing` and `:complete` are **never assigned anywhere** —
`:executing` appears exactly once in `lib/` for this module (the `:49`
typespec); `:complete` appears three times (typespec `:49`, cancel
guard `:289`, cleanup filter `:361`). The cancel guard rejects only
`[:complete, :cancelled]`; since `:complete` is unreachable, **every
reachable non-cancelled state is cancellable — `:ready → :cancelled`
and `:failed → :cancelled` are real transitions, and only `:cancelled`
is truly terminal.** V1's ":ready is terminal in practice" is refuted
and withdrawn; v1's own §7 behaviour bar presupposed the `:ready`
cancel it denied. Cleanup's deletable filter (`:361`,
`[:complete, :failed, :cancelled]`, older than 24 h) **excludes
`:ready` — finalized plans are never deleted.** V1's "terminal plans
older than 24 h are deleted" is likewise withdrawn. §6 records the
explicit decision on this retention gap.

### 2.3 Test disclosure (Gate 5)

By name: **no test references a trimmed plan state.** An atom-exact
grep of `plan_board_test.exs` at `44f56a4` finds **zero** occurrences of
`:executing` or `:complete`. The one test the WC named —
`"cannot cancel completed plan"` (`plan_board_test.exs:153`) — never
constructs a `:complete` plan and never calls `cancel_plan/1`: it
finalizes to `:ready` and asserts `:ready`, under a comment conceding
finalized plans "can still be cancelled". Its assertions are honest;
its title overclaims (there is no completed plan and no cancel attempt
in it). **The trim requires zero test adjustments.** The suite's
`:ready`-cancel coverage (the cancel describe block, incl. the `:153`
test's concession and the cancel-to-`:cancelled` assertions above it)
remains untouched and is the standing spec for the corrected state
graph in §2.2. An optional retitle of the `:153` test is RP1 (§11) —
a pick, not a gate.

---

## §3 The requirement and the ruling (carried from v1 §1, reframed per Gate 6)

**FR8.4 as stated** in the committed register
(`docs/AXIOMATIC-DESIGN-2026-11-26.md:101`):

> FR8.4 — Plan multi-step work from a goal. DP: `Planner.Collaboration`.
> Verdict: **Scope mismatch** — "a contribution coordinator (sorts
> submitted steps by priority, flattens) — no goal decomposition,
> capability lookup, or step execution."

Its source, Issue #64 (via intent pass IP-28), is a four-part demand:
(1) goal → decomposition, (2) decomposition grounded in capability
lookup, (3) a DAG as the plan representation, (4) a downstream executor
(#65) that runs the DAG. PlanBoard does none of the four (§2, §4).

**The ruling already on record** (`RULINGS-2026-11-28.md:17`): IP-28 was
ruled **KILL** — "planner intent — code stays under an honest name."
The WC verified the seat's two-half reading of that text (C8): KILL/KEEP
in the rulings file are dispositions on *intents*, and "code stays under
an honest name" only makes sense if the ambition is dead while the
artifact is retained — **the KILL reaches FR8.4-as-written's demand**,
not merely the 2025 module's overclaim. The Q-11 rename (merge
`7a26d98`) executed the "honest name" half.

The second half of C8 binds this package's framing: the 2026-11-28
ruling never mentions FR8.4 or restatement, and the rulings file itself
states that nothing is built or deleted on the strength of rulings
alone. **D2's restatement text, D3's trim, D4's placement, and D5's note
are therefore new decisions, and Q-18's closure takes effect only as
authorized by Jay's ruling on this package (§12)** — it is the
execution of the IP-28 disposition under fresh authorization, not
administrative paperwork trailing an old one (Gate 6).

---

## §4 The consumer question (carried from v1 §3, narrowed per WC C6)

The claim this design needs, in its narrowed and proven form: **no goal
producer *for PlanBoard*, and no plan consumer** — proven by the caller
census (§2.1: zero `request_plan` callers outside the module's own
tests), not by a negative existential over all VSM flows.

- **Goal producers — none for the board.** The closest goal-shaped
  workload, S4's `Service.analyze_episode/1`, itself has **zero callers
  in `lib/`** outside `service.ex` (re-verified at `f60872b`) and never
  touches PlanBoard. The SOP system (Phase 3) is the system's
  authored-procedure mechanism: `SOPEngine` executes human-authored,
  review-promoted procedures through a bounded runner vocabulary
  (`tag`/`publish`/`audit_note`/`sop`/`workflow`; callers `:operator`/
  `:review_loop`/`:workflow_hook` — verified against its moduledoc). It
  neither needs nor accepts decomposed goals, and its step shape is not
  PlanBoard's.
- **Plan consumers — none.** `Execution.Handoff` (FR8.5) is a handoff
  tracker over an opaque context blob; it consumes no plan steps and
  has zero callers in `lib/`. #65's executor was never built: no module
  reads a finalized plan's `steps`. A `:ready` plan's steps are returned
  to whoever called `finalize_plan/1` — and nobody calls it.

**Verdict (unchanged):** planning built today is an orphan feature —
DAGs no process executes, from goals no process issues. Making
FR8.4-as-written true means building three things (goal source,
decomposer, executor), of which the decomposer is the smallest: a
phase-sized project that would reverse the IP-28 KILL, decidable only
as Option D (§5) under an explicit reversal.

---

## §5 Options B–E — still rejected, with the WC's reasoning

- **B — Rule-based decomposition over the capability registry.**
  Rejected (WC C10 SURVIVES, strengthened): there is no goal vocabulary
  to key rules to, and authored goal-pattern templates *are* procedure
  authoring — which the SOP engine already does with review and
  promotion gates, and SOPs additionally *execute*. B is
  authoring-without-governance **and** without execution, and its
  output still has no executor (§4).
- **C — LLM decomposition via the S4 Router.** Rejected (WC C11
  SURVIVES): without an execution consumer this is planning theatre —
  a module that calls an LLM and calls the output a plan, where the
  output is never run or checked. It is also independently barred by
  the standing KILL. Meaningful only as the front third of D.
- **D — The full #64→#65 chain.** The only route to FR8.4-as-written
  (WC C12 SURVIVES), and it requires Jay to **explicitly reverse the
  2026-11-28 IP-28 KILL**. Phase-sized (census → design → WC → build →
  merges), with a named goal source as its first scoping decision. Not
  smuggled into Q-18; if wanted, it enters as its own phase (D5).
- **E — Delete PlanBoard outright.** Rejected (WC C13 SURVIVES,
  strengthened): it contradicts the ruling's "code stays" half, and E
  *without* a restatement leaves the FR overclaim fully scored — E is
  strictly worse than A unless wrapped in A anyway. The defect was
  never the board's existence; it was the FR's overclaim.

---

## §6 The honesty trim, widened and bounded (Gates 3, 2)

V1's D3 trimmed only the typespec and its two dead references, on the
claim that "only the FR statement and the typespec overclaim". That
"only" is refuted (WC C15, all three items verified at `44f56a4` in the
very file the branch touches). **V2 widens the trim to every verified
overclaim in `plan_board.ex`, as documentation corrections with zero
wire impact:**

1. **The phantom states** (v1's trim, unchanged): remove `:executing`
   and `:complete` from the `plan_state` type (`:48-49`); cancel guard
   `:289` `[:complete, :cancelled]` → `[:cancelled]`; cleanup filter
   `:361` `[:complete, :failed, :cancelled]` → `[:failed, :cancelled]`.
   Both reference edits are **behaviour-equivalent**: `:complete` is
   never assigned, so no reachable behaviour changes — in particular
   `:ready` and `:failed` remain cancellable, exactly as today (§2.2).
2. **The transport overclaim** (new): moduledoc `:3` — "Shared plan
   board using AMQP topic routing." The module aliases `Phoenix.PubSub`
   (`:39`), broadcasts via `PubSub.broadcast` (`:426`), and contains no
   AMQP reference. Corrected to name Phoenix.PubSub.
3. **The execution promise** (new): `finalize_plan`'s @doc (`:104`) —
   "Finalize a plan and prepare for execution". No execution ever
   follows a finalize. Corrected to "Finalize a plan".
4. **The subscribe-and-contribute story** (new): the moduledoc's Topics
   list (`:13`) presents `planner.response` as "Contributions from
   systems", and the Example (`:27`) says "Systems subscribe and
   contribute". In fact `planner.response` is **declared but never
   emitted and never subscribed to** — the module's only broadcasts are
   `plan_request` (`:177`), `plan_update` (`:216`), and `plan_complete`
   (`:264`, `:301`) — and contributions arrive by direct
   `GenServer.call` to `submit_contribution/2` (`:100`); `subscribe/1`
   is for observing plan events. The moduledoc is corrected to say
   exactly that, including that `planner.response` is declared and
   unused.

**The bound (explicit, per Gate 3's either/or):** the trim stops at
documentation. The `planner.response` entry in `@topics` (`:43`) is
**retained** — removing a declared topic name is a wire-surface change,
and v1's wire bar (topic names byte-identical, the Q-11 stability rule)
binds this branch. The dead declaration is recorded here as **known
residue**: the wire-level twin of the phantom `:executing` state,
removable only under a future wire-change ruling, not under cover of
this trim. Likewise the step-level `status` vocabulary is
contributor-supplied data (§2.2) and stays untouched.

**The retention gap — decided explicitly (Gate 2): LEFT AND RECORDED,
not fixed in this branch.** Adding `:ready` to the cleanup deletable
filter would be a behaviour change (finalized plans older than 24 h
would begin to be deleted), and it would cut against the restated FR
itself: D2 promises a "finalized, **inspectable** plan", and silently
expiring the finalized artifacts undermines the inspectability the
restatement claims. With zero production callers there is no retention
pressure. The closure record (§8) states the gap plainly — finalized
plans are retained indefinitely — and if retention ever matters it
enters the queue as its own item. It does not slip in under the wire
bar.

Also carried from v1 D4: the moduledoc gains one line citing FR8.4 as
restated (D2 text + the 2026-12-02 ruling), so the module's own docs
point at the live requirement.

---

## §7 Decisions for Jay — amended package

- **D1 — Disposition of Q-18.** Close by ruling (Option A). Options
  B–E rejected per §5. *Recommended: A.*
  **[CHANGED — language only, per Gate 6.]** V1 framed A as completing
  "dangling paperwork" of the 2026-11-28 ruling. The disposition is
  identical; the framing is corrected: this closure is **authorized by
  Jay's ruling on this package**, executing the IP-28 disposition —
  per the rulings file's own rule that nothing executes on rulings
  alone (§3).
- **D2 — FR8.4 restatement text.** "Assemble multi-system contributed
  steps into a finalized, inspectable plan (contribution board; no goal
  decomposition, no execution)" — DP: `Capabilities.PlanBoard`.
  *Recommended: adopt as written.*
  **[UNCHANGED — after the Gate 7 check.]** Checked against the
  corrected merge mechanism (§2.2): the text claims "no goal
  decomposition, no execution" — both true — and says **nothing** about
  step-level `dependencies`/`status`, which are contributor-supplied
  data the board may carry verbatim. The restatement does not trade the
  old overclaim for a smaller one.
- **D3 — Honesty trim in the same branch.** The widened trim of §6:
  phantom states out of the type and their two dead references;
  moduledoc transport line, `finalize_plan` @doc, and
  subscribe-and-contribute story corrected; `@topics` declaration and
  step-level vocabulary untouched (the bound); retention gap left and
  recorded (the Gate 2 decision). *Recommended: adopt as widened and
  bounded in §6.*
  **[CHANGED — widened per Gate 3; state-graph references corrected
  per Gate 2.]** V1's D3 covered only the typespec/guard/filter and
  rested on the refuted "only … overclaim" claim.
- **D4 — Where the restatement lives.** Queue + rulings log + the
  PlanBoard moduledoc line (§6) **+ a supersession pointer in the
  committed FR register**, `docs/AXIOMATIC-DESIGN-2026-11-26.md`, in
  the exact form specified in §8. The original FR8.4 row is retained
  verbatim as the dated record; the pointer redirects future audits to
  the restated text. *Recommended: adopt as amended.*
  **[CHANGED — Gate 4, the load-bearing amendment.]** V1 left the
  register untouched as a "dated snapshot". The WC's precedent refutes
  that defence: the 2026-11-29 re-matrix and the 2026-11-29 closing
  audit both post-date the KILL and both scored FR8.4 as STILL OPEN
  against the committed register — the register is the de facto live
  FR table, and a closure that amends everything *except* it closes
  Q-18 on paper while the register keeps generating the false defect.
- **D5 — Future planning.** If real planning is wanted later, it enters
  the queue as a NEW item scoped as the full #64→#65 chain with a named
  goal source — Q-18 is not reopened. *Recommended: adopt as the
  standing note.*
  **[UNCHANGED from v1.]**

---

## §8 The execution package — exactly what executing this closure consists of

Two kinds of action, kept distinct. Nothing here executes until Jay
rules on §12.

### 8.1 Code-touching: one branch, two commits, one merge

Branch (suggested name `fix/q18-closure`) off the then-current main,
merged under the program's rules (Jay's tap, one at a time), containing
exactly:

- **Commit 1 — docs (the Gate 4 pointer).**
  `docs/AXIOMATIC-DESIGN-2026-11-26.md`, **+9 lines, 0 deletions**: one
  blockquote addendum inserted immediately after the §3.3 FR8 table
  (after the FR8.6 row, currently `:102`) and before the `### 3.4`
  heading, in this exact form:

  > **Supersession — FR8.4 (2026-12-02).** The FR8.4 row above is
  > retained verbatim as the record of the requirement as analysed on
  > 2026-11-26. By Jay's ruling of 2026-12-02 (queue item Q-18,
  > executing the 2026-11-28 IP-28 KILL of the planner intent), FR8.4
  > is restated as: **"Assemble multi-system contributed steps into a
  > finalized, inspectable plan (contribution board; no goal
  > decomposition, no execution)"** — DP: `Capabilities.PlanBoard`.
  > Audits after 2026-12-02 score FR8.4 against the restated text, not
  > the row above.

  History is not rewritten: the original row stands; the pointer is an
  addendum, dated and ruling-cited.
- **Commit 2 — code (the §6 trim).**
  `lib/cybernetic/capabilities/plan_board.ex` only, **~14 lines
  changed**: the `plan_state` type (`:48-49`), the cancel guard
  (`:289`), the cleanup filter (`:361`), the moduledoc transport line
  (`:3`), the moduledoc Topics/Example corrections (`:13`, `:27`), the
  `finalize_plan` @doc (`:104`), and one added moduledoc line citing
  FR8.4 as restated. No other lib file. No test file (Gate 5: zero
  adjustments required — §2.3).
- **Optional rider commits** (only if Jay picks them in §12; neither is
  a bar): RP1 (test retitle, 1 line) and RP2 (README word, 1 line) —
  §11.

Total mandatory footprint: **2 files, ~23 lines.** This is the smallest
execution in the queue's history, and it is priced as one branch and
one merge — not folded into any other branch.

### 8.2 Records-only: no repo change

- **Queue closure entry.** Q-18 (`amcp-a4xb`) closed in the vault,
  citing: the merge hash, the FR8.4 restatement (D2), the corrected
  state graph (§2.2), the retention gap left and recorded (§6), the
  `planner.response` declaration recorded as known residue (§6), and
  the framing that the closure was **authorized by Jay's ruling of
  2026-12-02 on the Q18 v2 package, executing the 2026-11-28 IP-28
  disposition** (Gate 6 wording — not "paperwork").
- **#86 receipt comment.** A closure receipt on GitHub issue #86
  (jmanhype/cybernetic-amcp) in the program's established receipts
  style: merge hash + tree hash, what landed (pointer + trim), the
  verification results (§9 bars), and the restatement.
- **Rulings-log entry.** An entry in
  `~/workspace/cybernetic-amcp-audit/RULINGS-2026-11-28.md` recording
  the closure, its authorization, and its effect: the 2026-11-28 IP-28
  ruling is now fully executed (honest name via Q-11; restatement +
  register pointer via Q-18), and FR8.4-as-written no longer scores as
  an open defect.

---

## §9 Verification bars (for the §8.1 branch)

Carried from v1 §7, corrected and extended per the gates:

- **Scope bar:** the branch touches only the files named in §8.1 (plus
  rider files only if the corresponding pick is approved).
- **Grep bar:** no `:executing` or `:complete` atom remains in
  `plan_board.ex`; the `plan_state` type lists exactly
  `:pending | :planning | :ready | :failed | :cancelled`.
- **Behaviour bar:** PlanBoardTest green, **18/18 with zero assertion
  adjustments** (Gate 5 disclosure, §2.3: no test references a trimmed
  state; the `:153` test is untouched and remains the suite's
  `:ready`-cancel witness); cancel from `:pending`/`:planning`/
  `:ready` and timeout → `:failed` still covered.
- **Wire bar:** PubSub topic names — all four declarations, including
  the retained `planner.response` — broadcast payload tags, and
  telemetry names byte-identical (the Q-11 stability rule).
- **Doc bar:** the supersession pointer present in the register in
  §8.1's form; the original FR8.4 row byte-identical.
- **Suite bar:** full suite vs the 23-name baseline accounting — zero
  new failures; BOOT_OK soak with PlanBoard ALIVE in the tree.
- **Records bar:** §8.2 completed, with the Gate 6 framing in the
  closure entry's own words.

---

## §10 Must-NOT list (carried from v1 §8, extended)

- No planning theatre: no option that generates "plans" nothing
  executes may be presented as satisfying FR8.4 (kills Option C as a
  standalone, by name).
- No silent reversal of the IP-28 ruling: Options B–D require Jay to
  reverse it explicitly, in the ruling that authorizes them.
- No executor without a goal source: Option D may not be scoped until
  its goal producer is named.
- No changes to PlanBoard's wire names (topics, tags, telemetry) under
  cover of the trim — the Q-11 stability rule binds this branch too;
  this is why the `planner.response` declaration stays (§6).
- No behaviour change smuggled into the trim: the retention gap is left
  and recorded (§6); the guard/filter edits are behaviour-equivalent
  or the branch does not ship.
- No closure language that calls this "paperwork": the records in §8.2
  state the authorization they execute under (Gate 6).

---

## §11 Reviser picks (labeled; none is a gate, none is smuggled)

- **RP1 — Retitle the `:153` test.** `"cannot cancel completed plan"`
  names a scenario the test never constructs (no `:complete` plan, no
  cancel call; it asserts a finalized plan is `:ready`). Retitling it
  to state the behaviour it actually pins (a finalized plan is
  `:ready`, and `:ready` remains cancellable) would remove the test
  file's one overclaim, in the same spirit as the trim. *Reviser's
  recommendation: adopt — one line in a file the program already
  treats as in-scope for disclosure; assertions untouched.* If not
  picked, the title stands as disclosed in §2.3.
- **RP2 — README cosmetic (Gate 8).** `README.md:88`'s tree comment
  still says `capabilities/ # LLM CDN, MCP router, planner` — the
  pre-rename word. One-word fix to "plan board" if it rides the §8.1
  branch. *Reviser's recommendation: adopt if the branch is open
  anyway; it is a cosmetic, not a bar — if not picked, it is recorded
  here as known stale naming and nothing depends on it.*

---

## §12 The ruling slate — what Jay is asked to approve

One ruling, three parts:

1. **Decisions D1–D5 as amended in §7** — close Q-18 by ruling
   (Option A): FR8.4 restated per D2, the widened-and-bounded honesty
   trim per D3/§6, the restatement placed per D4 including the
   supersession pointer in the committed FR register, and the D5
   standing note for any future planning item.
2. **The execution package in §8** — one branch (`fix/q18-closure`),
   two commits (register pointer; PlanBoard trim), one merge on Jay's
   tap, verified against the §9 bars, followed by the three
   records-only actions (queue closure, #86 receipt, rulings-log
   entry). Optional riders RP1/RP2 (§11) only if Jay picks them here.
3. **Explicitly NOT asked:** any reversal of the 2026-11-28 IP-28 KILL
   (none — this package executes it), any planning build (none),
   PlanBoard's deletion (no), and any wire change (none — the dead
   `planner.response` declaration is recorded as residue, §6).

On approval, Q-18 executes and closes; the diagonal defect count goes
to zero, and future audits score FR8.4 against the requirement its
owner actually holds.
