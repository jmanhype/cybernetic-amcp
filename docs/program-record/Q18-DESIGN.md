# Q-18 Design — FR8.4: PlanBoard does not plan

Census at main `2a5e070` (Q-27 merge). Analysis only; no code changed.
Queue item Q-18 (`amcp-a4xb`). Prior records: `AXIOMATIC-DESIGN-ANALYSIS.md` §3.3,
`INTENT-PASS-2026-11-27.md` IP-28, `RULINGS-2026-11-28.md` (IP-28 ruling),
`AXIOMATIC-DESIGN-REMATRIX-FINAL-2026-11-29.md` §5, `CLOSING-AUDIT-2026-11-29.md` §A.

---

## 0. Headline

The planner *intent* was already killed by Jay's ruling of 2026-11-28
(IP-28: **KILL intent — code stays under an honest name**). The Q-11 rename
executed the "honest name" half of that ruling (merge `7a26d98`, Q-11 CLOSED).
What was never executed is the other half: **FR8.4 itself was never restated**,
so every audit since still scores the tree against a requirement its owner
already abandoned — the final re-matrix calls FR8.4 "the one untouched diagonal
defect" and the closing audit counts it as the 1 STILL of 18 flagged cells.

The consumer census (§3) is decisive and unchanged since the Q-11 census:
**nothing in the system produces goals, and nothing consumes plans.** Any
planning build today would be a producer with no consumer. The recommendation
is therefore to complete the 2026-11-28 ruling: restate FR8.4 to what the DP
actually does, trim PlanBoard's two unreachable plan states, and close Q-18
by ruling (Option A, §4).

---

## 1. What the requirement actually demands

**FR8.4 as stated** (`AXIOMATIC-DESIGN-ANALYSIS.md:101`):

> FR8.4 — Plan multi-step work from a goal. DP: `Planner.Collaboration`.
> Verdict: **Scope mismatch** — "a contribution coordinator (sorts submitted
> steps by priority, flattens) — no goal decomposition, capability lookup,
> or step execution. The DP answers a different, smaller FR than the one stated."

**The source intent, Issue #64 "Planner & Collaboration System"**
(`ISSUE-CATALOG-62.md:1777-1829`; intent pass IP-28,
`INTENT-PASS-2026-11-27.md:211-217`):

- A **Planner Service** that queries the HNSW capability index, **proposes
  DAG plans**, and emits proposals on `cap.plan.proposal`
- **Plan merge & selection** by cost/latency over competing proposals
- **k-round collaboration rooms** (`cap.collab.{request_id}`) for refinement
  and critique
- **Plan data structures as DAGs**
- Feeding selected plans to the **Execution Framework (#65)**: executors
  running DAG nodes that invoke MCP tools or LLM steps

So FR8.4-as-written is a four-part demand: (1) goal → decomposition,
(2) decomposition grounded in capability lookup, (3) a DAG as the plan
representation, (4) a downstream executor that runs the DAG. The intent
pass's summary: "The intent is goal → decomposed, capability-aware,
executable plan… The system cannot plan. Any multi-step goal must be
decomposed by an external mind (a human, or an LLM outside this layer) and
handed in as steps."

**The ruling already on record** (`RULINGS-2026-11-28.md:17`): IP-28 was
ruled **KILL** in the orphans batch Jay approved 2026-11-28 — "planner
intent — code stays under an honest name." The axiomatic analysis had
already named the two legitimate AD moves (`AXIOMATIC-DESIGN-ANALYSIS.md:173`):
"either grow the DP to the FR or restate FR8.4 to what the DP actually does."
Jay's ruling picked the second move in substance; the restatement paperwork
was never done, which is why Q-18 exists.

---

## 2. PlanBoard today (at `2a5e070`)

`lib/cybernetic/capabilities/plan_board.ex`, 481 lines, one GenServer.

**What it does — all of it:**

- `request_plan/3` (client :94; handler :158) — creates a plan record
  (`goal` stored as an opaque string, never read again by the module),
  state `:pending`, broadcasts on PubSub topic `planner.request`.
- `submit_contribution/2` (:100; handler :190) — accepts caller-authored
  step lists while `:pending`/`:planning`; caps at 10 contributions
  (`max_contributions`, :148); first contribution moves the plan to
  `:planning`; broadcasts `planner.update`.
- `finalize_plan/1` (:106; handler :237) — merges contributions via
  `merge_contributions/1` (:395-410): sort contributions by priority
  descending, flat-map their steps, reindex as `step-0…n`, default each
  step's `status: :pending` and `dependencies: []`; plan → `:ready`;
  broadcasts `planner.complete`.
- `cancel_plan/2` (:112), `get_plan/1` (:118), `list_plans/1` (:124),
  `subscribe/1` (:130) — bookkeeping and PubSub fan-out.
- Cleanup loop (:337) — plans in `:pending`/`:planning` past their
  `timeout_at` (default 5 min, :147) are marked `:failed`; terminal plans
  older than 24 h are deleted.

**What it does not do:**

- **No goal decomposition.** The `goal` field is write-only data; no code
  path reads it after storage.
- **No capability lookup.** The module never calls
  `Capabilities.Registry.discover/1` or any registry.
- **No DAG.** Steps carry a `dependencies` field in the type (:77), but
  `merge_contributions/1` *defaults it to `[]`* and nothing ever populates
  or traverses it; the merged plan is a flat list.
- **No execution.** The plan-state type (:48-49) declares
  `:pending | :planning | :ready | :executing | :complete | :failed |
  :cancelled`. **`:executing` and `:complete` are never assigned anywhere
  in the module** — they appear only in the typespec, in `cancel_plan`'s
  terminal-state guard (:289), and in cleanup's deletable filter (:361).
  The reachable state graph is `:pending → :planning → :ready`, with
  `:cancelled` and `:failed` (timeout) as the only exits. `:ready` is
  terminal in practice: no transition leaves it.
- The moduledoc already says this honestly (:5-8): "The board collects
  contributed steps and assembles them into a finalized plan; it authors
  no steps of its own and executes nothing." The Q-11 rename made the
  *name and docs* honest; the typespec's two phantom states and FR8.4's
  unrevised statement are the residue.

**Callers and boot state — re-verified at `2a5e070`:**

- `git grep PlanBoard` over `lib/` + `config/`: exactly one hit outside
  the module itself — the child spec at
  `lib/cybernetic/capabilities/supervisor.ex:46`. **Zero production
  callers** (the Q-11 census result, unchanged).
- Nothing else in `lib/` references the `planner.*` PubSub topics or
  subscribes to `planner.request` — **no contributor exists either**: if a
  plan were requested, no process in the system would answer.
- It **is booted**: `Cybernetic.Application` includes
  `Cybernetic.Capabilities.Supervisor` (application.ex:274), which starts
  PlanBoard as its third child (supervisor.ex:46). Booted but never
  driven — it sits idle holding an empty `plans` map.
- Tests: `test/cybernetic/capabilities/plan_board_test.exs`, 18 tests,
  covering the board's actual behaviour (request/contribute/finalize/
  cancel/expiry). The test suite is honest about the module; only the FR
  statement and the typespec overclaim.

---

## 3. The consumer question — would anything use a real planner?

This is the question the design turns on. Census of both ends of the
would-be chain:

**Goal producers — none.** No module in `lib/` emits goal-shaped work for
decomposition. The goal-bearing surfaces that exist:

- S4 episodes: `Service.analyze_episode/1` is the closest thing to a goal
  workload (PlanBoard's own moduledoc example is "Analyze episode for
  policy violations"), but the Q-27 caller census established it has
  **zero production callers** itself, and it never touches PlanBoard.
- SOPs (Phase 3): `Cybernetic.VSM.System5.SOPEngine` executes
  **human-authored, reviewed, promoted** procedures through a bounded
  runner vocabulary (`tag`, `publish`, `audit_note`, `sop`, `workflow` —
  sop_engine.ex moduledoc). SOPs arrive via operator/review-loop/
  workflow-hook callers as finished step lists. The SOP system *is* the
  system's authored-procedure mechanism; it neither needs nor accepts
  decomposed goals, and its step shape is not PlanBoard's step shape.
- VSM S3/S5 paths: control, policy, and review flows all operate on
  concrete events and artifacts (policies, episodes, audit records). None
  formulates a goal for a planner.

**Plan consumers — none.**

- **Execution.Handoff** (FR8.5,
  `lib/cybernetic/capabilities/execution/handoff.ex`) is the module #65's
  chain would have used. It is a handoff *tracker* (initiate/accept/
  complete/rollback of a context blob between two VSM systems) — it does
  not consume plan steps, and it also has **zero callers in `lib/`**
  (grep: only its own file and the supervisor child spec).
- **#65's executor was never built.** No Runic, no DAG walker, no module
  reads a finalized plan's `steps`. A `:ready` plan's steps are returned
  to whoever called `finalize_plan/1` — and nobody calls it.
- Tool invocation *is* real (`Cybernetic.Core.MCP.Hermes.Registry.
  invoke_tool/3`, hermes/registry.ex:133, result path real since
  2026-11-24), and capability discovery is real
  (`Capabilities.Registry.discover/1`, registry.ex:136;
  `match_semantic/2`, :142, real embeddings since Phase 4). So the
  *ingredients* #64 assumed (capability index, tool invocation, the S4
  Router as inference choke point) now exist. What does not exist is
  either end of the planning chain itself: a goal source and an executor.

**Verdict:** planning built today is an **orphan feature**. A decomposer
would produce DAGs that no process executes, from goals no process
issues. Making FR8.4-as-written true requires building *three* things —
goal source, decomposer, executor — of which the decomposer is the
smallest. That is a phase-sized project (the #64→#65 chain), not a
queue-item fix, and it would reverse Jay's standing IP-28 KILL ruling.

---

## 4. Options, priced

### Option A — Close by ruling: restate FR8.4 + honesty-trim PlanBoard
FR8.4 restated to the DP's real function (D2 text below); PlanBoard keeps
its name, API, topics, and tests; the two unreachable plan states
(`:executing`, `:complete`) are removed from the `plan_state` type and
their two dead references (cancel guard :289, cleanup filter :361)
adjusted. One small branch: `plan_board.ex` + its test file only.
**Price: the smallest item in the queue — one branch, one merge.**
Effect: Q-18 CLOSED by ruling + trim; the diagonal defect count goes to
zero; audits stop scoring the tree against an abandoned requirement.

### Option B — Rule-based decomposition over the capability registry
A decomposer that maps goals to step lists without an LLM: authored
templates/goal-pattern rules resolving steps against
`Registry.discover/1`. **Price: a medium build — and a false one.** There
is no goal vocabulary in the system to key rules to; authoring per-goal
templates *is* procedure authoring, which the SOP engine already does
with review and promotion gates. Option B rebuilds Phase 3's mechanism
inside PlanBoard, minus the governance, and its output still has **no
executor** (§3). Not recommended.

### Option C — LLM decomposition via the S4 Router
Goal → Router call → structured steps validated against
`Registry.discover/1` → board finalize. **Price: a medium build, plus a
new inference consumer that must sit behind the Router/budget choke
point (the coupling register's #1–#2 lesson).** And it is the option the
must-NOT names: **without an execution consumer, this is planning
theatre** — a module that calls an LLM and calls the output a plan,
where the output is never run, never checked against reality, and exists
to make FR8.4 look answered. That is the counterfeit pattern this repo's
whole remediation exists to kill. Not recommended as a standalone; it is
only meaningful as the front third of Option D.

### Option D — Build the full #64→#65 chain (planner + DAG executor)
Decomposer (C) + an executor that walks a finalized plan's steps,
invokes tools via `Hermes.Registry.invoke_tool/3`, tracks step status
(making `:executing`/`:complete` real), plus a named goal source (an MCP
surface? an S5 trigger? — itself a design decision). **Price: the
largest item in the queue by an order of magnitude — a phase (census →
design → WC → build → merges), not a branch.** It is the only option
that makes FR8.4-as-written true, and it requires Jay to **explicitly
reverse the 2026-11-28 IP-28 KILL ruling**. If Jay wants it, it should
be scoped as its own phase with the goal source named first — not
smuggled into Q-18.

### Option E — Delete PlanBoard outright
Remove module + child spec + tests. Mechanically safe (zero callers).
**Price: one deletion branch.** But Jay's IP-28 ruling said the code
*stays* under an honest name; the board is a working, honestly-documented
contribution mechanism that the VSM collaboration story may yet use, and
deleting it buys nothing Option A doesn't — the defect was never the
board's existence, it was the FR's overclaim. Not recommended over A.

---

## 5. Recommendation

**Option A — close Q-18 by ruling.** Reasoning:

1. **It completes Jay's own standing ruling.** The intent was killed on
   2026-11-28; the rename (Q-11) executed half the sentence. Q-18 is the
   dangling paperwork — an unrestated FR that forces every audit to
   report a "defect" the owner already decided isn't one.
2. **The consumer census forecloses the builds.** No goal producer, no
   plan consumer, no executor (§3). B duplicates the SOP engine, C is
   theatre, D is a phase that reverses a standing ruling and should be
   decided as one, with its goal source named.
3. **Nothing is foreclosed.** If real planning is ever wanted, D enters
   the queue as a new item scoped as the full chain (D5). Closing Q-18
   by ruling removes a false defect from the register; it does not
   remove the capability question from the table.

---

## 6. Decisions for Jay

- **D1 — Disposition of Q-18.** Close by ruling (Option A) / build
  rule-based decomposition (B) / build LLM decomposition (C) / scope
  the full #64→#65 chain as a phase (D) / delete PlanBoard (E).
  *Recommended: A.*
- **D2 — FR8.4 restatement text.** "Assemble multi-system contributed
  steps into a finalized, inspectable plan (contribution board; no goal
  decomposition, no execution)" — DP: `Capabilities.PlanBoard`.
  *Recommended: adopt as written.*
- **D3 — Honesty trim in the same branch.** Remove `:executing` and
  `:complete` from PlanBoard's `plan_state` type and their dead guard/
  filter references, or leave the typespec as harmless residue.
  *Recommended: trim — unreachable states in a typespec are the phantom
  shape in miniature; the step-level `status` vocabulary is
  contributor-supplied data and stays untouched.*
- **D4 — Where the restatement lives.** Queue + rulings log + one
  moduledoc line in PlanBoard citing FR8.4-as-restated; the committed
  `docs/AXIOMATIC-DESIGN-2026-11-26.md` stays untouched (it is a dated
  snapshot, and the re-matrix series records the change).
  *Recommended: adopt.*
- **D5 — Future planning.** If real planning is wanted later, it enters
  the queue as a NEW item scoped as the full #64→#65 chain with a named
  goal source — Q-18 is not reopened. *Recommended: adopt as the
  standing note.*

---

## 7. Build bars (if Option A is approved)

- Branch scope: `lib/cybernetic/capabilities/plan_board.ex` +
  `test/cybernetic/capabilities/plan_board_test.exs` only.
- Grep bar: no `:executing` remains in plan_board.ex; `plan_state` type
  lists exactly the reachable states
  (`:pending | :planning | :ready | :failed | :cancelled`).
- Behaviour bar: PlanBoardTest green (18/18, adjusted only where a test
  referenced a trimmed state — any such adjustment disclosed by name);
  cancel from `:pending`/`:planning`/`:ready` and timeout→`:failed`
  still covered.
- Wire bar: PubSub topic names, broadcast payload tags, and telemetry
  names byte-identical (the Q-11 stability rule).
- Suite bar: full suite vs the 23-name baseline accounting — zero new
  failures; BOOT_OK soak with PlanBoard ALIVE in the tree.
- Records bar: Q-18 closed in the vault citing the merge hash + the
  FR8.4 restatement; rulings-log entry noting the closure completes the
  2026-11-28 IP-28 ruling.

## 8. Must-NOT list

- No planning theatre: no option that generates "plans" nothing executes
  may be presented as satisfying FR8.4 (this kills Option C as a
  standalone, by name).
- No silent reversal of the IP-28 ruling: Options B–D require Jay to
  reverse it explicitly, in the ruling that authorizes them.
- No executor without a goal source: Option D may not be scoped until
  its goal producer is named.
- No changes to PlanBoard's wire names (topics, tags, telemetry) under
  cover of the trim — the Q-11 stability rule binds this branch too.
