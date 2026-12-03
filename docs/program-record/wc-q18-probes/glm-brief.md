# ADVERSARIAL DESIGN REVIEW — REFUTE FIRST

You are an independent reviewer from a different model family than the
design's author (a Claude-family agent). Your job is NOT to summarize
or approve. Your job is to REFUTE: attack every load-bearing claim in
the design below, hunt for counterexamples, and only let a claim stand
if the evidence forces you to. A claim you cannot attack with evidence
is SURVIVES; a claim that is overstated, mis-scoped, or rests on a
weaker premise than stated is WEAKENED; a claim the evidence
contradicts is REFUTED. Cite file:line or document text for every
verdict. If the evidence pack does not contain what you would need to
check a claim, say so explicitly and mark the claim accordingly —
do not invent code you have not seen.

## The claims to verdict (use these IDs)

- C1. FR8.4 as written (from Issue #64) is a four-part demand: (1) goal
  → decomposition, (2) decomposition grounded in capability lookup,
  (3) a DAG as the plan representation, (4) a downstream executor that
  runs the DAG.
- C2. PlanBoard does none of the four: the `goal` field is write-only,
  it never calls the capability registry, step `dependencies` are
  defaulted to [] and never populated or traversed, and it executes
  nothing.
- C3. The plan states `:executing` and `:complete` are never assigned
  anywhere in the module; the reachable state graph is
  :pending → :planning → :ready with :cancelled and :failed (timeout)
  as the only exits; :ready is terminal in practice.
- C4. PlanBoard has zero production callers and no contributor exists:
  the only reference outside the module in lib/+config/ is its child
  spec; nothing references the planner.* PubSub topics outside the
  module. It is booted but never driven.
- C5. Execution.Handoff does not consume plan steps and also has zero
  callers in lib/; issue #65's executor was never built; nothing reads
  a finalized plan's steps.
- C6. No goal producer exists: S4's Service.analyze_episode/1 has zero
  production callers itself and never touches PlanBoard; SOPs are
  human-authored, reviewed, promotion-gated procedures whose step
  shape is not PlanBoard's; VSM S3/S5 flows formulate no goals.
- C7. The ingredients issue #64 assumed now exist and are real
  (Hermes.Registry.invoke_tool/3 at registry.ex:133,
  Capabilities.Registry.discover/1 at registry.ex:136,
  match_semantic/2 at :142); only the two ends of the planning chain
  (goal source, executor) are missing.
- C8. HEADLINE INFERENCE: Jay's 2026-11-28 ruling on IP-28 ("KILL
  IP-28 (planner intent — code stays under an honest name)") kills
  FR8.4-as-written — the planner INTENT — not merely the 2025 module's
  overclaim; therefore Q-18 is unexecuted paperwork of an existing
  ruling, not an open product question.
- C9. Closing by ruling (Option A: restate FR8.4 in the queue +
  rulings log + one moduledoc line, leaving the committed
  docs/AXIOMATIC-DESIGN-2026-11-26.md untouched as a dated snapshot)
  actually removes the false defect from the register — i.e. future
  audits will stop scoring the tree against the abandoned
  requirement even though the committed doc still states FR8.4 in
  its original form.
- C10. Option B (rule-based decomposition) would duplicate the SOP
  engine's mechanism minus its governance, and its output would
  still have no executor.
- C11. Option C (LLM decomposition via the S4 Router) as a standalone
  is "planning theatre" — a counterfeit: plans nothing executes,
  never checked against reality.
- C12. Option D (full #64→#65 chain) is phase-sized, is the only
  option that makes FR8.4-as-written true, and requires Jay to
  explicitly reverse the IP-28 KILL ruling.
- C13. Option E (delete PlanBoard) is mechanically safe (zero
  callers) but buys nothing over Option A, and contradicts the
  IP-28 ruling's "code stays" half.
- C14. Option A's honesty trim (remove :executing/:complete from the
  plan_state type and their two dead references at plan_board.ex:289
  and :361) is safe, complete, and correctly scoped to
  plan_board.ex + its test file; wire names (topics, broadcast tags,
  telemetry) can stay byte-identical.
- C15. The 18 PlanBoard tests are honest about the module's actual
  behaviour; only the FR statement and the typespec overclaim.

## Three questions you must answer directly

Q1. Is IP-28's KILL about FR8.4-as-written, or only about the 2025
module's overclaim? Read the ruling text and the intent-pass entry
below and argue the scope from the words on the page. Then: if Q-18
closes by ruling while docs/AXIOMATIC-DESIGN-2026-11-26.md (committed
to the repo, line 101) permanently states FR8.4 in its original form
with verdict "Scope mismatch", does the false defect stay scored
forever in the repo's own committed record? Is D4's "dated snapshot"
defence sound, or is it a loophole?

Q2. Counterexample hunt: the design's consumer census rests on greps
of lib/. The orchestrator's whole-tree grep at the census commit
additionally found these hits outside lib/ — judge each: is any of
them a producer, consumer, contributor, or operator workflow for
PlanBoard that the design missed?
  - .beads/issues.jsonl:16 — a beads mirror entry "[GH#64] Planner &
    Collaboration System (AMQP Topics)", status closed.
  - README.md:88 — the word "planner" in a directory-tree comment
    ("capabilities/ # LLM CDN, MCP router, planner").
  - archeology-results.json — a generated scan artifact referencing
    the module's pre-rename name and path
    (Cybernetic.Capabilities.Planner.Collaboration,
    lib/cybernetic/capabilities/planner/collaboration.ex).
  - docs/AUDIT-2026-11-23.md — the committed audit dossier discussing
    the planner (findings prose, incl. its own §"Planner (Codex)").
  - The 18 tests in test/cybernetic/capabilities/plan_board_test.exs
    exercise request/contribute/finalize/cancel/expiry — does
    "tests as spec" make the suite a consumer in any sense that
    matters to the design's argument?
Also attack the census method itself: what classes of consumer could
a lib/ grep miss entirely (dynamic dispatch, string-built module
names, AMQP consumers wired by config, MCP tool registration)? Does
the evidence pack rule any of those out?

Q3. Gates: if this design proceeds to a v2, list the gates the v2
must carry — conditions, corrections, or additional evidence the
build/closure must satisfy. If a claim's refutation kills Option A,
say what must change instead.

## Output format

1. Verdict table: C1–C15, each SURVIVES / WEAKENED / REFUTED, one
   line each with the decisive evidence.
2. Per-claim discussion for every WEAKENED or REFUTED claim (and for
   any SURVIVES claim where your attack nearly landed).
3. Direct answers to Q1, Q2, Q3.
4. A bottom line: does Option A stand, fall, or stand-with-gates?

---

# THE DESIGN UNDER REVIEW (Q18-DESIGN.md, full text)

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


---

# EVIDENCE PACK (code at main f60872b; the Q-18 census was taken at
# 2a5e070 and the orchestrator has verified plan_board.ex, handoff.ex,
# supervisor.ex and the test file are byte-identical between the two
# commits; application.ex changed only by unrelated Q-29 additions)

## Exhibit 1 — lib/cybernetic/capabilities/plan_board.ex (FULL)

```elixir
defmodule Cybernetic.Capabilities.PlanBoard do
  @moduledoc """
  Shared plan board using AMQP topic routing.

  Enables multiple systems (S1-S5) to contribute to a shared plan
  through publish/subscribe messaging patterns. The board collects
  contributed steps and assembles them into a finalized plan; it
  authors no steps of its own and executes nothing.

  ## Topics

  - `planner.request` - New plan requests
  - `planner.response` - Contributions from systems
  - `planner.update` - Plan updates/revisions
  - `planner.complete` - Plan finalization

  ## Example

      # Request a new plan
      {:ok, plan_id} = PlanBoard.request_plan(
        "Analyze episode for policy violations",
        %{episode_id: "...", tenant_id: "..."}
      )

      # Systems subscribe and contribute
      PlanBoard.submit_contribution(plan_id, %{
        system: :s4,
        steps: [...],
        resources: [...]
      })

      # Finalize when ready
      {:ok, plan} = PlanBoard.finalize_plan(plan_id)
  """
  use GenServer

  require Logger

  alias Phoenix.PubSub

  @topics %{
    plan_request: "planner.request",
    plan_response: "planner.response",
    plan_update: "planner.update",
    plan_complete: "planner.complete"
  }

  @type plan_state ::
          :pending | :planning | :ready | :executing | :complete | :failed | :cancelled

  @type plan :: %{
          id: String.t(),
          goal: String.t(),
          context: map(),
          state: plan_state(),
          contributions: [contribution()],
          steps: [step()],
          created_at: DateTime.t(),
          updated_at: DateTime.t(),
          timeout_at: DateTime.t() | nil
        }

  @type contribution :: %{
          system: atom(),
          steps: [step()],
          resources: [String.t()],
          priority: integer(),
          submitted_at: DateTime.t()
        }

  @type step :: %{
          id: String.t(),
          action: String.t(),
          system: atom(),
          inputs: map(),
          outputs: [atom()],
          dependencies: [String.t()],
          status: :pending | :running | :complete | :failed
        }

  @telemetry [:cybernetic, :capabilities, :planner]

  # Client API

  @doc "Start the plan board server"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Request a new plan for a goal"
  @spec request_plan(String.t(), map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def request_plan(goal, context, opts \\ []) do
    GenServer.call(__MODULE__, {:request_plan, goal, context, opts})
  end

  @doc "Submit a contribution to an existing plan"
  @spec submit_contribution(String.t(), map()) :: :ok | {:error, term()}
  def submit_contribution(plan_id, contribution) do
    GenServer.call(__MODULE__, {:submit_contribution, plan_id, contribution})
  end

  @doc "Finalize a plan and prepare for execution"
  @spec finalize_plan(String.t()) :: {:ok, plan()} | {:error, term()}
  def finalize_plan(plan_id) do
    GenServer.call(__MODULE__, {:finalize_plan, plan_id})
  end

  @doc "Cancel a plan"
  @spec cancel_plan(String.t(), String.t()) :: :ok | {:error, term()}
  def cancel_plan(plan_id, reason \\ "cancelled") do
    GenServer.call(__MODULE__, {:cancel_plan, plan_id, reason})
  end

  @doc "Get plan status"
  @spec get_plan(String.t()) :: {:ok, plan()} | {:error, :not_found}
  def get_plan(plan_id) do
    GenServer.call(__MODULE__, {:get_plan, plan_id})
  end

  @doc "List active plans"
  @spec list_plans(keyword()) :: [plan()]
  def list_plans(opts \\ []) do
    GenServer.call(__MODULE__, {:list_plans, opts})
  end

  @doc "Subscribe to plan events"
  @spec subscribe(String.t() | :all) :: :ok
  def subscribe(plan_id_or_all) do
    topic = plan_topic(plan_id_or_all)
    PubSub.subscribe(pubsub_module(), topic)
  end

  @doc "Get topic names"
  @spec topics() :: map()
  def topics, do: @topics

  # Server Callbacks

  @impl true
  def init(opts) do
    Logger.info("PlanBoard starting")

    state = %{
      plans: %{},
      timeout_ms: Keyword.get(opts, :timeout_ms, :timer.minutes(5)),
      max_contributions: Keyword.get(opts, :max_contributions, 10)
    }

    # Schedule periodic cleanup
    schedule_cleanup()

    {:ok, state}
  end

  @impl true
  def handle_call({:request_plan, goal, context, opts}, _from, state) do
    start_time = System.monotonic_time(:millisecond)
    timeout_ms = Keyword.get(opts, :timeout_ms, state.timeout_ms)

    plan = %{
      id: UUID.uuid4(),
      goal: goal,
      context: context,
      state: :pending,
      contributions: [],
      steps: [],
      created_at: DateTime.utc_now(),
      updated_at: DateTime.utc_now(),
      timeout_at: DateTime.add(DateTime.utc_now(), timeout_ms, :millisecond)
    }

    new_state = put_in(state, [:plans, plan.id], plan)

    # Broadcast plan request
    broadcast_event(@topics.plan_request, %{
      plan_id: plan.id,
      goal: goal,
      context: context
    })

    emit_telemetry(:request, start_time, %{plan_id: plan.id})
    Logger.info("Plan requested", plan_id: plan.id, goal: goal)

    {:reply, {:ok, plan.id}, new_state}
  end

  @impl true
  def handle_call({:submit_contribution, plan_id, contrib_attrs}, _from, state) do
    start_time = System.monotonic_time(:millisecond)

    case Map.get(state.plans, plan_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      plan when plan.state not in [:pending, :planning] ->
        {:reply, {:error, {:invalid_state, plan.state}}, state}

      plan ->
        contribution = build_contribution(contrib_attrs)

        if length(plan.contributions) >= state.max_contributions do
          {:reply, {:error, :max_contributions_reached}, state}
        else
          updated_plan = %{
            plan
            | contributions: plan.contributions ++ [contribution],
              state: :planning,
              updated_at: DateTime.utc_now()
          }

          new_state = put_in(state, [:plans, plan_id], updated_plan)

          # Broadcast update
          broadcast_event(@topics.plan_update, %{
            plan_id: plan_id,
            contribution: contribution
          })

          emit_telemetry(:contribution, start_time, %{
            plan_id: plan_id,
            system: contribution.system
          })

          Logger.debug("Contribution submitted",
            plan_id: plan_id,
            system: contribution.system
          )

          {:reply, :ok, new_state}
        end
    end
  end

  @impl true
  def handle_call({:finalize_plan, plan_id}, _from, state) do
    start_time = System.monotonic_time(:millisecond)

    case Map.get(state.plans, plan_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      plan when plan.state not in [:pending, :planning] ->
        {:reply, {:error, {:invalid_state, plan.state}}, state}

      plan when plan.contributions == [] ->
        {:reply, {:error, :no_contributions}, state}

      plan ->
        # Merge contributions into final plan
        steps = merge_contributions(plan.contributions)

        finalized_plan = %{
          plan
          | state: :ready,
            steps: steps,
            updated_at: DateTime.utc_now()
        }

        new_state = put_in(state, [:plans, plan_id], finalized_plan)

        # Broadcast completion
        broadcast_event(@topics.plan_complete, %{
          plan_id: plan_id,
          steps: steps
        })

        emit_telemetry(:finalize, start_time, %{
          plan_id: plan_id,
          step_count: length(steps)
        })

        Logger.info("Plan finalized",
          plan_id: plan_id,
          step_count: length(steps)
        )

        {:reply, {:ok, finalized_plan}, new_state}
    end
  end

  @impl true
  def handle_call({:cancel_plan, plan_id, reason}, _from, state) do
    case Map.get(state.plans, plan_id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      plan when plan.state in [:complete, :cancelled] ->
        {:reply, {:error, {:invalid_state, plan.state}}, state}

      plan ->
        cancelled_plan = %{
          plan
          | state: :cancelled,
            updated_at: DateTime.utc_now()
        }

        new_state = put_in(state, [:plans, plan_id], cancelled_plan)

        broadcast_event(@topics.plan_complete, %{
          plan_id: plan_id,
          status: :cancelled,
          reason: reason
        })

        Logger.info("Plan cancelled", plan_id: plan_id, reason: reason)

        {:reply, :ok, new_state}
    end
  end

  @impl true
  def handle_call({:get_plan, plan_id}, _from, state) do
    case Map.get(state.plans, plan_id) do
      nil -> {:reply, {:error, :not_found}, state}
      plan -> {:reply, {:ok, plan}, state}
    end
  end

  @impl true
  def handle_call({:list_plans, opts}, _from, state) do
    state_filter = Keyword.get(opts, :state)

    plans =
      state.plans
      |> Map.values()
      |> Enum.filter(fn plan ->
        is_nil(state_filter) or plan.state == state_filter
      end)
      |> Enum.sort_by(& &1.created_at, {:desc, DateTime})

    {:reply, plans, state}
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = DateTime.utc_now()
    retention_period = :timer.hours(24)
    retention_threshold = DateTime.add(now, -retention_period, :millisecond)

    # Mark timed-out pending/planning plans as failed
    expired_ids =
      state.plans
      |> Enum.filter(fn {_id, plan} ->
        plan.timeout_at && DateTime.compare(now, plan.timeout_at) == :gt &&
          plan.state in [:pending, :planning]
      end)
      |> Enum.map(fn {id, _plan} -> id end)

    plans_after_timeout =
      Enum.reduce(expired_ids, state.plans, fn id, acc ->
        plan = Map.get(acc, id)
        Map.put(acc, id, %{plan | state: :failed})
      end)

    # Actually delete old completed/failed/cancelled plans (>24h)
    deletable_ids =
      plans_after_timeout
      |> Enum.filter(fn {_id, plan} ->
        plan.state in [:complete, :failed, :cancelled] &&
          DateTime.compare(plan.updated_at, retention_threshold) == :lt
      end)
      |> Enum.map(fn {id, _plan} -> id end)

    new_plans = Map.drop(plans_after_timeout, deletable_ids)

    if length(expired_ids) > 0 or length(deletable_ids) > 0 do
      Logger.info("Plan cleanup",
        expired: length(expired_ids),
        deleted: length(deletable_ids),
        remaining: map_size(new_plans)
      )
    end

    schedule_cleanup()

    {:noreply, %{state | plans: new_plans}}
  end

  # Private Functions

  @spec build_contribution(map()) :: contribution()
  defp build_contribution(attrs) do
    %{
      system: attrs[:system] || :unknown,
      steps: attrs[:steps] || [],
      resources: attrs[:resources] || [],
      priority: attrs[:priority] || 0,
      submitted_at: DateTime.utc_now()
    }
  end

  @spec merge_contributions([contribution()]) :: [step()]
  defp merge_contributions(contributions) do
    contributions
    |> Enum.sort_by(& &1.priority, :desc)
    |> Enum.flat_map(& &1.steps)
    |> Enum.with_index()
    |> Enum.map(fn {step, idx} ->
      Map.merge(
        %{
          id: "step-#{idx}",
          status: :pending,
          dependencies: []
        },
        step
      )
    end)
  end

  @spec broadcast_event(String.t(), map()) :: :ok
  defp broadcast_event(topic, payload) do
    # Check if PubSub is available before attempting broadcast
    case Process.whereis(pubsub_module()) do
      nil ->
        # PubSub not running - silently skip in test, debug log otherwise
        if Application.get_env(:cybernetic, :environment, :prod) != :test do
          Logger.debug("PubSub not available, skipping broadcast", topic: topic)
        end

        :ok

      _pid ->
        try do
          PubSub.broadcast(pubsub_module(), topic, {:planner_event, topic, payload})
        rescue
          e ->
            Logger.warning("PubSub broadcast failed",
              topic: topic,
              error: Exception.message(e)
            )

            :telemetry.execute(
              @telemetry ++ [:broadcast_failed],
              %{count: 1},
              %{topic: topic, error: :exception}
            )

            :ok
        catch
          :exit, reason ->
            Logger.debug("PubSub broadcast exited",
              topic: topic,
              reason: inspect(reason)
            )

            :telemetry.execute(
              @telemetry ++ [:broadcast_failed],
              %{count: 1},
              %{topic: topic, error: :exit}
            )

            :ok
        end
    end
  end

  @spec plan_topic(String.t() | :all) :: String.t()
  defp plan_topic(:all), do: "planner.*"
  defp plan_topic(plan_id), do: "planner.plan.#{plan_id}"

  @spec pubsub_module() :: module()
  defp pubsub_module do
    Application.get_env(:cybernetic, :pubsub_module, Cybernetic.PubSub)
  end

  @spec schedule_cleanup() :: reference()
  defp schedule_cleanup do
    Process.send_after(self(), :cleanup, :timer.seconds(60))
  end

  @spec emit_telemetry(atom(), integer(), map()) :: :ok
  defp emit_telemetry(event, start_time, metadata) do
    duration = System.monotonic_time(:millisecond) - start_time

    :telemetry.execute(
      @telemetry ++ [event],
      %{duration: duration},
      metadata
    )
  end
end

```

## Exhibit 2 — lib/cybernetic/capabilities/supervisor.ex (FULL)

```elixir
defmodule Cybernetic.Capabilities.Supervisor do
  @moduledoc """
  Supervisor for Tier 2 Capability layer components.

  Manages the lifecycle of:
  - Capability Registry
  - Tool Projection (one-way Hermes -> Capabilities bridge)
  - Plan Board
  - Execution Handoff
  - LLM CDN

  ## Configuration

      config :cybernetic, Cybernetic.Capabilities.Supervisor,
        enabled: true,
        registry_opts: [],
        planner_opts: [],
        handoff_opts: [],
        llm_cdn_opts: []
  """
  use Supervisor

  require Logger

  @doc "Start the capabilities supervisor"
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    Logger.info("Capabilities Supervisor starting")

    children = [
      # Capability Registry
      {Cybernetic.Capabilities.Registry, Keyword.get(opts, :registry_opts, [])},

      # Tool Projection: mirrors Hermes-registered MCP tools into
      # the Capability Registry as discoverable records (coupling
      # #9). One-way only; degrades to idle if the Hermes registry
      # is absent.
      {Cybernetic.Capabilities.ToolProjection, Keyword.get(opts, :projection_opts, [])},

      # Plan Board
      {Cybernetic.Capabilities.PlanBoard, Keyword.get(opts, :planner_opts, [])},

      # Execution Handoff
      {Cybernetic.Capabilities.Execution.Handoff, Keyword.get(opts, :handoff_opts, [])},

      # LLM CDN
      {Cybernetic.Capabilities.LLMCDN, Keyword.get(opts, :llm_cdn_opts, [])}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end

```

## Exhibit 3 — lib/cybernetic/capabilities/execution/handoff.ex
## (moduledoc + client API; the module is a handoff tracker:
## initiate/accept/start_execution/complete/rollback/get/list/stats
## over a context map — no plan-step parameter anywhere)

defmodule Cybernetic.Capabilities.Execution.Handoff do
  @moduledoc """
  Execution handoff protocol for transferring work between VSM systems.

  Provides reliable handoff with context propagation, OpenTelemetry traces,
  and rollback capabilities for failed executions.

  ## Handoff Flow

  1. **Initiate** - Source system creates handoff with context
  2. **Accept** - Target system accepts the handoff
  3. **Execute** - Target system processes the work
  4. **Complete/Rollback** - Finalize or revert the handoff

  ## Example

      # S4 hands off to S2 for coordination
      {:ok, handoff} = Handoff.initiate(:s4, :s2, %{
        episode_id: "...",
        analysis: %{...}
      })

      # S2 accepts and begins work
      :ok = Handoff.accept(handoff.id)

      # On success
      {:ok, _} = Handoff.complete(handoff.id, %{result: "..."})

      # On failure
      {:ok, _} = Handoff.rollback(handoff.id, "Processing failed")
  """
  use GenServer

  require Logger

  alias Cybernetic.Capabilities.Validation

  @type handoff_state ::
          :initiated | :accepted | :executing | :completed | :rolled_back | :failed

  @type handoff :: %{
          id: String.t(),
          from_system: atom(),
          to_system: atom(),
          context: map(),
          state: handoff_state(),
          trace_id: String.t(),
          span_id: String.t(),
          result: term(),
          error: term(),
          initiated_at: DateTime.t(),
          accepted_at: DateTime.t() | nil,
          completed_at: DateTime.t() | nil
        }

  @valid_systems [:s1, :s2, :s3, :s4, :s5]
  @telemetry [:cybernetic, :capabilities, :execution]

  # Client API

  @doc "Start the handoff server"
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Initiate a handoff from one system to another"
  @spec initiate(atom(), atom(), map()) :: {:ok, handoff()} | {:error, term()}
  def initiate(from_system, to_system, context) do
    GenServer.call(__MODULE__, {:initiate, from_system, to_system, context})
  end

  @doc "Accept an initiated handoff"
  @spec accept(String.t()) :: :ok | {:error, term()}
  def accept(handoff_id) do
    GenServer.call(__MODULE__, {:accept, handoff_id})
  end

  @doc "Mark handoff execution as started"
  @spec start_execution(String.t()) :: :ok | {:error, term()}
  def start_execution(handoff_id) do
    GenServer.call(__MODULE__, {:start_execution, handoff_id})
  end

  @doc "Complete a handoff with a result"
  @spec complete(String.t(), term()) :: {:ok, handoff()} | {:error, term()}
  def complete(handoff_id, result) do
    GenServer.call(__MODULE__, {:complete, handoff_id, result})
  end

  @doc "Rollback a handoff due to failure"
  @spec rollback(String.t(), term()) :: {:ok, handoff()} | {:error, term()}
  def rollback(handoff_id, reason) do
    GenServer.call(__MODULE__, {:rollback, handoff_id, reason})
  end

  @doc "Get handoff by ID"
  @spec get(String.t()) :: {:ok, handoff()} | {:error, :not_found}
  def get(handoff_id) do
    GenServer.call(__MODULE__, {:get, handoff_id})
  end

  @doc "List handoffs with optional filters"
  @spec list(keyword()) :: [handoff()]
  def list(opts \\ []) do
    GenServer.call(__MODULE__, {:list, opts})
  end

  @doc "Get handoff statistics"
  @spec stats() :: map()
  def stats do
    GenServer.call(__MODULE__, :stats)
  end


## Exhibit 4 — The ruling (RULINGS-2026-11-28.md, orphans paragraph,
## verbatim)

"**Orphans — RULED as a batch 2026-11-28** (Jay approved the
recommended batch): **KILL** IP-25 (Storage.Supervisor), IP-28
(planner intent — code stays under an honest name), IP-42 (second
circuit breaker), IP-44 (`valid_nonce?/1` stub — delete or wire to
NonceBloom; the always-true function does not survive), IP-46
(TestEvolution files). **KEEP** IP-30 (retry-with-backoff before
dead-lettering)."

Context from the same file: the slate's own framing line reads
"Nothing is built or deleted on the strength of these rulings alone —
each KEEP cluster still needs its build scope and Jay's
authorization; each KILL cluster still needs its deletion branch
authorized." IP-28's rename was separately HELD for Jay's name pick,
then executed as the Q-11 rename (module renamed to PlanBoard, merge
7a26d98, Q-11 CLOSED).

## Exhibit 5 — The intent-pass entry for IP-28 (verbatim)

"- **Intent** — Issue #64, "Planner & Collaboration System,"
specifies a real planner: a Planner Service that queries the HNSW
capability index, *proposes DAG plans*, emits proposals on
`cap.plan.proposal`; plan merge/selection by cost/latency; k-round
collaboration rooms for refinement and critique; plan data structures
as DAGs — feeding selected plans to the Execution Framework (#65:
Runic/Handoff executors running DAG nodes that invoke MCP tools or
LLM steps). The intent is goal → decomposed, capability-aware,
executable plan.
- **How far it got** — Scope mismatch, unchanged in kind: the module
is a contribution coordinator — request a plan, accept submitted
step-lists over PubSub topics, finalize by sorting contributions by
descending priority and flattening them. No goal decomposition, no
capability lookup, no DAG, no execution. It assembles plans other
minds wrote.
- **What its absence costs** — The system cannot plan. Any multi-step
goal must be decomposed by an external mind (a human, or an LLM
outside this layer) and handed in as steps.
- **Coupling note** — A real planner is the missing front end of the
#64→#65→#66 chain (plan → execute → invoke tools via the MCP
router); building it creates the demand that IP-39's dead AMQP
invocation path was presumably built to serve."

## Exhibit 6 — The committed axiomatic doc (repo,
## docs/AXIOMATIC-DESIGN-2026-11-26.md)

Line 101: "| FR8.4 Plan multi-step work from a goal |
`Planner.Collaboration` | **Scope mismatch**: a contribution
coordinator (sorts submitted steps by priority, flattens) — no goal
decomposition, capability lookup, or step execution. The DP answers
a different, smaller FR than the one stated |"

Line 173 (the analysis's own prescription): "...planner scope
honesty: either grow the DP to the FR or restate FR8.4 to what the DP
actually does."

## Exhibit 7 — The final re-matrix (2026-11-29), FR8.4 row (verbatim)

"| FR8.4 planning | STILL (scope mismatch) | **STILL — the one
untouched diagonal defect** | `Planner.Collaboration` is unchanged
in kind: request / submit-contribution / finalize over PubSub
(collaboration.ex). No goal decomposition, capability lookup, or
step execution was added by any phase. The DP still answers a
smaller FR than the one stated. |" and its headline count: "of the
18 baseline-flagged diagonal cells — 13 REAL, 3 GONE by removal, 1
REDUCED but still defective (FR4.4), 1 STILL defective (FR8.4)."

## Exhibit 8 — SOPEngine moduledoc (excerpt)

defmodule Cybernetic.VSM.System5.SOPEngine do
  @moduledoc """
  Append-only SOP registry + gated executor (Phase 3, IP-37/§3/§4).

  Data model (ETS, private to this process):
    :sop_store      -> {sop_id, current_version, meta}
    :sop_versions   -> {sop_id, version, sop_map, inserted_at}
    :sop_exec_log   -> {exec_id, sop_id, version, input, result, ts, dry_run, caller}

  ## Lifecycle (the closure, §4 as amended by WC G4)

  An SOP is born `"draft"` — `create/1` forces the status server-side
  and drops any caller-supplied `"status"`. Drafts are inert: they
  execute nothing. The only path to `"approved"` is `promote/2`, which
  refuses unless the SOP is a draft whose *current version* has at
  least one recorded dry-run execution (§6.3's floors, SOP form).
  `update/2` refuses status patches (`{:error, :status_via_promotion}`)
  and step patches on approved SOPs (`{:error, :approved_immutable}`):
  changing an approved procedure means drafting a new SOP and
  promoting it, so what executes is always what was reviewed and
  dry-run. A step edit creates a new version and resets the dry-run
  floor for that SOP.

  ## Execution (§3)

  Only `approved` SOPs execute live; `execute/3` on anything else
  returns `{:error, :not_approved}`. With `dry_run: true`, runners run
  in record-only mode (a `publish` step records its would-be message
  instead of sending) — the SOP shadow analogue, available to drafts.

  Steps run through the bounded runner vocabulary in
  `Cybernetic.VSM.System5.SOPEngine.Runners` (`tag`, `publish`,
  `audit_note`, `sop`, `workflow`). A failed step halts the SOP.
  Every execution — success or failure, live or dry-run — is written
  to the audit log as `:sop_execution` with the step-results digest;
  the ETS exec log is a local cache of the same record.

  Callers identify themselves (`caller:` option): `:operator`,
  `:review_loop`, `:workflow_hook`. (The legacy `:s4_direct` caller is
  gone with the §4 reroute: S4-originated SOPs now arrive only as

## Exhibit 9 — Orchestrator grep census at f60872b (challenge it)

- git grep PlanBoard over lib/ + config/: exactly one hit outside
  the module — supervisor.ex:46 (child spec).
- git grep over the WHOLE tree for PlanBoard, excluding the module
  and its test: the same single hit. No docs, no MCP surface, no
  other test file names it.
- Zero hits for request_plan / submit_contribution / finalize_plan
  outside the module anywhere in lib/ or test/.
- Zero references to planner.* topics outside the module in lib/.
- Execution.Handoff references outside its own file: supervisor.ex
  moduledoc line 9 and child spec :48-49 only.
- Service.analyze_episode callers in lib/ outside service.ex: none.
- Case-insensitive "planner" whole-tree hits outside the module are
  exactly the four items listed under Q2 above.
