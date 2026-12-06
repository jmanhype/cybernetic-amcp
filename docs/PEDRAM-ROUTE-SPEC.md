# PEDRAM-ROUTE REDESIGN — FUNCTIONAL SPEC (design only)

**Status: DESIGN ONLY — NOT BUILT, NOT QUEUED.** Drafted 2026-12-05 under
Jay's direction ruling of 2026-12-05 23:32 CT ("go the Pedram actual design
route"), approved to proceed 23:39 CT. This spec is the target architecture.
The shipped system still runs the settlement model (PR #104,
`Cybernetic.VSM.Node.Proposals`) until the migration steps in §10 land, one
PR at a time. Nothing in this document describes current code as if it were
already the new model; current-state statements are marked as such and were
read from `~/workspace/amcp-ci-fix` on 2026-12-05.

**What this supersedes.** The propose/settle constitution — Parent S4
proposes spawn/retire, `:parent_s3 | :parent_s5 | :operator` settles — was
Jay's amendment, adopted 2026-12-04 as a safety posture for a system writing
code under his name. The weaponized-curiosity refutation pass of 2026-12-05
(`RESEARCH-WC-REFUTATION-2026-12-05.md`) established that it is not Pedram's
requirement and cannot be cited as fidelity to him. Jay's ruling replaces it
as the target. The amendment is not deleted from history; it is retired as
the architecture, in the order §10 names, and the parts of it that were
verification rather than settlement are retained on their own merits (§9).

**Provenance and grading.** Every load-bearing claim in this spec carries a
grade, in the Child System 4 spec's discipline:

- **[Pedram]** — stated in Pedram Nimreezi's published litepaper or his DM
  thread with Jay (export read in full, `DEADZEN-DM-FULL-READ.md`); dated
  where the source is the DM.
- **[Beer]** — orthodox Viable System Model doctrine, sourced here through
  Jon Walker's *The Viable System Model Guide* 3e and the literature grades
  already established in `CHILD-SYSTEM-4-SPEC.md`.
- **[elaboration]** — this codebase's design choice where the record runs
  out. Labelled, never dressed as fidelity.
- **[Jay]** — Jay's retained rulings and program posture (2026-12-04 /
  2026-12-05), kept because Jay keeps them, not because Pedram requires
  them.

**Design discipline** (inherited): every element names its decision-maker,
its input feed, its enforcing seam, and its proving bar — or is explicitly
labelled a design choice.

---

## 1. The target in one paragraph

A node is a viable system, not a governed worker. It holds its own Systems
3, 4, and 5 **[Pedram — DM 2024-08-06: "every system 1 embeds its own system
3-4-5"]**, recursing the same pattern at every level **[Pedram — litepaper
abstract: "fractally organized"; §5: "a recursive organism"]** **[Beer —
Walker: viable systems nest "like a set of Russian dolls... all the systems
are fundamentally the same"]**. Its own System 5 decides its policy, evolves
its envelope, creates and retires its own sub-nodes, and applies its own
improvements. The level above does two things only: it holds cohesion (the
resource bargain and the identity bounds inside which autonomy is real), and
it intervenes on algedonic signals — pain, not paperwork **[Beer — cohesion
model: maximum lower-level autonomy; higher-level intervention exceptional
and algedonic]**. Everything the unit produces is still verified by machinery
it does not control (§9); what changes is who *decides*, not who *checks*.

## 2. What is actually wrong with the current build (the delta, scoped)

The ruling's rhetoric should not overstate the gap. Read from the code, the
current ChildS5 already holds real authority: it refuses its own founding
grant (`ChildS5.validate_grant/1`, start fails on refusal), adopts or refuses
amendments with named reasons, tightens its own envelope unilaterally, and
authorizes every admission on three legs. The specific deficits against the
Pedram model are exactly four:

1. **No self-initiated widening.** A child's envelope can only widen when an
   *external* caller invokes `Recursive.Supervisor.scale_child/2` — and no
   production caller exists in `lib/` today. When a child's settlement
   concludes `:request_amendment`, the SDLC workload writes an
   `:s4_amendment_proposal` audit record and an algedonic telemetry event,
   and nothing executes it. The request accumulates; Proposals rule R1 later
   reads the accumulation as a reason to propose a *sibling*. The child's own
   judgment about its own envelope has no seam.
2. **No depth.** `ChildVSM`'s moduledoc states it: "Depth 1 is structural: a
   ChildVSM exposes no spawn API." Spawning exists only on the parent path
   (`Recursive.Supervisor.spawn_child/2`, `Node.Supervisor.spawn_node/1`).
3. **Lifecycle is settled by others.** Spawn/retire of nodes runs through
   `Node.Proposals.settle/3` (parent path) or the operator kill causes
   (`:operator_kill | :policy_directive`). A unit cannot create, and cannot
   retire its own sub-units, because it cannot have sub-units (deficit 2).
4. **No applied self-improvement.** Forecasts calibrate (ChildS4 scores
   itself against a persistence baseline, `:s4_calibration`), but nothing in
   the unit *changes its own operation* in response to what it learns.
   Learning is recorded; it is never applied.

Everything else in this spec is the removal of these four deficits inside
the cohesion frame of §3, plus the redefinition of the parent that follows
from removing them (§7).

## 3. The cohesion frame — what the level above still holds

Autonomy in Beer is not the absence of the level above; it is autonomy
*inside a bargain*. A viable system's System 1 units are autonomous within
the resource bargain struck with System 3 of the level above, and within the
identity the level above's System 5 maintains **[Beer]**. This spec keeps
exactly two cohesion channels and abolishes the third thing the current
build added (routine settlement, §7).

### 3.1 Channel one: the resource bargain

- **Beer terms.** The level above allocates resources; the unit below
  accounts for them. The bargain is struck at founding and renegotiated
  through the amendment protocol — it is not a per-decision approval.
- **Codebase terms (current state).** The grant: `purpose`, bound `policies`,
  `limits` (workers / rate_limit / memory_mb, defaults 10 / 100 / 256), and
  the producing-S1 `worker_kinds` allowance, validated by the child's own
  ChildS5 against the constitutional ceilings (workers ≤ 100, memory_mb ≤
  2048, in `ChildS5`). The amendment protocol (`scale_child/2` →
  `ChildS5.amend/2` → push to ChildS3, acked, in force) is the renegotiation
  seam, and it survives this redesign unchanged in mechanics.
- **What changes.** The grant gains one field, `cohesion_ceiling`: the bounds
  inside which the child's own S5 may move its envelope *on its own
  authority* (§4). The ceiling is set by the level above at founding (and is
  itself amendable only from above). A grant with no `cohesion_ceiling`
  defaults it to the grant limits — self-widening room of zero, i.e. exactly
  today's behavior, so every existing child is unchanged until a grant says
  otherwise. **[elaboration — no source sets this field; it is the mechanism
  this spec chooses for Beer's bargain.]**

### 3.2 Channel two: identity and mission bounds

- **Beer terms.** System 5 of the level above holds the identity of the
  whole; a unit's purpose is its binding answer to what it is for, issued
  inside that identity.
- **Codebase terms (current state).** `purpose` is required in every grant
  and is the `resource` identity of every policy evaluation; bound `policies`
  are evaluated on the parent leg of `ChildS5.authorize/2` through
  `Cybernetic.Intelligence.Policy.Pipeline`, default-deny, fail-closed on a
  bound policy with no active version. Both survive unchanged. A child's S5
  may not amend its own `purpose` or its bound `policies` — those are the
  level above's words about what the unit is, and §6's improvement engine
  has no vocabulary for them.

### 3.3 What is NOT a cohesion channel

Forecasts, settlements, spawn decisions, retire decisions, and improvement
applications inside the unit are not reported upward for approval, and no
upward delivery is defined for them. (Child forecasts in particular remain
the unit's own — Child System 4 spec §7's no-aggregation invariant is
untouched.) The level above learns about the unit through the two channels
above and through the algedonic fabric (§7) — the same vertical fabric Beer
describes, and nothing else.

## 4. Child S5 authority model

Decision-maker for everything in this section: **the unit's own ChildS5**,
on information from its ChildS4 (forecast) and ChildS3 (measurement and
settlement), executed through the unit's existing seams. ChildS4's §7
boundaries are untouched: S4 informs; it does not decide, spawn, or settle
(see §5.4 for how spawning is placed).

### 4.1 What ChildS5 legitimately decides

1. **Its founding terms** — already built: grant validation and refusal.
2. **Its envelope's evolution, in both directions.** Tightening: already
   built (`ChildS5.tighten/2`, narrow-only, unilateral). Widening: **new** —
   `ChildS5` gains a self-amendment path (§4.2) by which it may widen its
   own envelope up to the grant's `cohesion_ceiling`, on its own authority,
   with no external proposer.
3. **Its sub-nodes' existence** (§5): whether to create a sub-node, under
   what derived grant, and whether to retire one. The decision is S5's
   (policy: whether this unit reproduces); the resource act is S3's (the
   subdivision check of §5.3); the information is S4's (forecast of demand
   the unit cannot serve alone).
4. **Its own improvement applications** (§6): which generated improvements
   to apply, within the closed change vocabulary, and their rollback.
5. **Its own end.** Already substantially built: the niche-ended path (Child
   System 4 spec §4 — S4's niche model informs, ChildS3 recommends,
   `Recursive.Lifecycle` executes) and ChildS3's violation-ladder self-stop.
   Under this spec the same path extends to a unit retiring *itself* on its
   S5's policy decision (recorded cause `:self_retired`), not only on
   resource violation or niche end. **[elaboration — Pedram does not
   specify self-retirement mechanics; the path reuses built seams.]**

### 4.2 Self-amendment (the widening seam)

- **Trigger.** The existing settlement outcome `:request_amendment`
  (ChildS3 settles a cycle with ChildS4's forecast; the settled trajectory
  needs envelope the child does not have). Today that outcome is recorded
  and dies. Under this spec the orchestrating caller (the workload, exactly
  where it today records `:s4_amendment_proposal`) instead invokes the
  self-amendment path.
- **Mechanism.** `Recursive.Supervisor.self_scale_child/2` — a sibling of
  `scale_child/2` sharing its completion machinery (adoption is *in force*:
  pushed to ChildS3 and acked before reply, restore-on-termination
  semantics identical). The difference is the decider: the proposal is
  presented to ChildS5 as the unit's *own* ask, and ChildS5 validates it
  against (a) the constitutional ceilings (unchanged), (b) the grant's
  `cohesion_ceiling` (new — widening past it is refused
  `:exceeds_cohesion_ceiling`), (c) the below-current-usage rule
  (unchanged), and (d) at depth ≥ 1, the subdivision commitments of §5.3
  (a widening that would break the sum of live sub-node commitments is
  refused `:subnode_commitments`).
- **Refusal symmetry is preserved.** ChildS5 may refuse its own S4's ask —
  the forecast is information, S5 is the decider, and a refusal is a
  recorded outcome (`:amendment_refused` with the reason), never a pathology
  signal. The ask cannot be retry-looped into acceptance: the settlement
  that produced it is consumed once, as today.
- **Record.** `:self_amendment_adopted` / the existing
  `:amendment_refused`, carrying before/after envelopes and the deciding
  cycle. The old `:s4_amendment_proposal` record type is retained for
  history; new settlements write the self-amendment records instead
  (migration step 1, §10).
- **What self-amendment may never do.** Exceed the constitutional ceilings;
  exceed the cohesion ceiling; alter `purpose`, bound `policies`, or the
  `worker_kinds` allowance beyond what the grant's cohesion terms carry
  (kind allowance widening rides the same ceiling rule: the grant may carry
  a `cohesion_kinds` superset inside which S5 may widen its own allowance;
  absent the field, the allowance is fixed as today). **[elaboration for
  the kinds superset; the ceiling pattern is §3.1's.]**

### 4.3 What remains cohesion-constrained (not S5's to decide)

The constitutional ceilings; the cohesion ceiling itself; `purpose` and
bound `policies`; the mandate ceilings of §9; the gate stack and evidence
rules of §9; and the algedonic intervention ladder of §7, which is the level
above's one remaining coercive instrument. A unit that finds its cohesion
bounds wrong has exactly one recourse, and it is Beer's: it accounts for
itself through the bargain channel. Past the cohesion ceiling, widening
requires the level above to amend the grant's ceiling — an act recorded as
`:cohesion_ceiling_amended` by the level above, requested by the unit
through the existing amendment fabric (the ask is recorded; the ceiling
change, if it comes, arrives as a new grant term, not as a verdict on any
single decision the unit made). That is a bargain renegotiation, not a
settlement of the unit's decisions — it changes the frame, not the choices
inside it. Frequency is expected to be rare; if it becomes routine, the
ceiling was set wrong, and that is a finding about the grant, recorded as
such.

## 5. Depth-2 spawning

### 5.1 The claim and its grade

That a unit may create subordinate units is **[Pedram]** in intent — DM
2025-03-30: module query planners that "can offspring modules with both
their patterns" (his words are future-tense, "bout to make": a stated
intent, never built by him) — and follows from the litepaper's fractal
recursion **[Pedram]**. It is **not** orthodox Beer: in Beer, the System 1
units of a recursion are constituted by the design of the level above, and
self-spawning is Pedram's extension past Beer. This spec follows Pedram,
and labels the machinery **[elaboration]** throughout: he specified no
mechanism.

### 5.2 API

New module `Cybernetic.VSM.Node.Spawner`, the only child-side spawn seam:

```elixir
@spec spawn_subnode(parent :: Config.t(), sub :: Config.t()) ::
        {:ok, pid(), String.t()}
        | {:error, :grant_refused, term()}
        | {:error, :not_parent}
        | {:error, :max_depth_reached}
        | {:error, :max_subnodes_reached}
        | {:error, :population_ceiling}
        | {:error, {:subdivision_exceeded, atom()}}
        | {:error, :already_exists}

@spec retire_subnode(parent :: Config.t(), sub_node_id :: String.t()) ::
        :ok
        | {:error, :not_found | :not_parent}
        | {:error, {:workers_in_flight, non_neg_integer()}}
        | {:error, {:subnodes_live, [String.t()]}}
```

- `sub.parent_id` must equal `parent.node_id` (`:not_parent` otherwise);
  identity is path-shaped — a sub-node's id is `"<parent_id>/<segment>"`,
  extending the precedent already in the tree (Proposals R1's sibling ids
  are `"<node_id>/sibling"`). Registry keys stay `{node_id, role}`; the
  flat `Cybernetic.VSM.Registry` needs no change.
- Hosting stays flat: sub-nodes are hosted by the same
  `Recursive.DynamicSup` under `Recursive.Lifecycle`'s single-writer
  directory. Depth is expressed by `parent_id` and the id path, not by
  nested supervisors. **[elaboration — chosen because Lifecycle's
  serialized directory and first-request-wins termination are load-bearing
  and proven; a nested-supervisor design would re-open both.]**
- The derived grant is assembled by the spawner from the sub-config and the
  parent's *current operative* state, then passes the identical
  `ChildS5.validate_grant/1` at the sub-node's start — a sub-node refuses
  its own founding terms on the same terms as any child. The parent's S5
  decides (§4.1.3); the spawner is the act, not the decider.

### 5.3 Limits — recursion is bounded by subdivision, never by minting

All numbers in this subsection are **[elaboration]** — design choices,
constitutional in form (they live in code constants, not in grants, so no
unit can amend them):

- **Max depth: 2.** Root fleet nodes are depth 1 (as today); their
  sub-nodes are depth 2; a depth-2 node's spawner calls answer
  `:max_depth_reached`. (Depth 0 is the fleet/parent level itself.) The
  litepaper's fractal claim is unbounded; this spec builds one new level
  and proves it before any third is discussed (§11).
- **Population:** Lifecycle's flat live-child ceiling (10) is replaced by
  three counts, all enforced inside Lifecycle's serialized admission:
  a per-parent sub-node cap (4), a per-subtree cap (16), and a global cap
  (40). Refusals are `:max_subnodes_reached` / `:population_ceiling`.
- **Budget subdivision.** A sub-node's grant limits are carved from the
  parent's *operative envelope* (grant as amended, not as founded): for
  each dimension (workers, memory_mb, rate_limit), the sum of the parent's
  live sub-nodes' envelope bounds plus the sub-node candidate's bounds must
  not exceed the parent's operative bound; the parent's own current usage
  (ChildS3's latest measurement, pushed to its S5 as today) is reserved
  first. A candidate that does not fit is refused
  `{:subdivision_exceeded, dimension}`. Symmetrically, a parent
  self-amendment that would shrink its envelope below live sub-node
  commitments is refused `:subnode_commitments` (§4.2d), and a parent
  tightening likewise. **No level mints budget:** every bound at depth 2
  traces to a subdivision of a depth-1 grant, which traces to the
  constitutional ceilings.
- **Mandates are not subdivided.** The per-task mandate ceilings
  (`Node.Mandate` caps: 40 turns / 2M tokens / 30 min / $1.00) are program
  safety ceilings, identical at every depth, enforced by `Mandate.new/1`
  construction as today. What subdivides is the *node-level posture*: the
  per-node daily caps (10 coder tasks, 10M tokens per node per day — Jay's
  program posture, 2026-12-05) become a family budget: a sub-node's daily
  consumption counts against its parent's, accounted from the
  `:s1_task_accepted` audit records by node-id path prefix. **[Jay for the
  caps; elaboration for the family accounting.]**

### 5.4 Placement inside the unit

Spawning is an act of the unit as a whole, placed as the Child System 4
spec's §7 requires: **ChildS4 has no spawning role** — nothing in the
literature gives System 4 the creation of units, and that finding stands.
The forecast informs (S4), S5 decides (policy: this unit reproduces, under
this derived purpose), S3's subdivision state constrains (resource), and
the workload orchestrates the call — the same caller-orchestrates pattern
the amendment protocol already uses to avoid the S5→S3 deadlock cycle.
Derived purpose: a sub-node's `purpose` is written by the parent's S5 at
spawn time and must be a narrowing of the parent's purpose (string
containment is not required; the derived purpose is recorded in the spawn
record next to the parent's, and the pairing is auditable — enforcement is
by record and review, not by string rule). **[elaboration.]**

### 5.5 Lifecycle and termination

- A sub-node's life is ordinary: grant validation at start, ChildS3 ladder,
  self-stop, niche-ended retirement — all existing paths, unchanged.
- **Retiring a parent with live sub-nodes.** Deliberate retirement
  (`retire_subnode/2` from above, or the fleet/operator path) refuses with
  `{:error, {:subnodes_live, ids}}` — sub-nodes are retired first, leaves
  before roots, each through the existing drain-guarded `kill_child/2`
  (a retirement never lands on in-flight work; PR #118/#121 semantics
  unchanged). The one exception is the algedonic ladder's final rung (§7),
  which cascades forcibly and records the cascade per node.
- **Parent death by crash or ladder.** Lifecycle's monitor path already
  removes a dead child's directory row; under depth 2, a parent death
  orphans its sub-nodes' `parent_id`. Orphans are detected by Lifecycle at
  the parent's death record and are retired by the cascade rule (cause
  `:parent_died`), recorded per node — an orphan never silently becomes a
  root. **[elaboration.]**
- First-request-wins, termination-conflict recording, and survivor-written
  confirmations are unchanged at every depth.

## 6. The improvement engine

### 6.1 Pedram's shape, quoted before it is mapped

DM 2025-03-27, his code, `SubsystemsAi.Improvement.ImprovementEngine`:
`run_improvement_cycle/0` pulls
`SubsystemsAi.Metrics.PerformanceAnalyzer.analyze_performance()`, generates
per-system improvements of three types — `:efficiency` ("Optimize resource
allocation"), `:effectiveness` ("Improve output quality"), `:potentiality`
("Explore new capabilities") — each triggered below a **0.7** threshold, and
applies them via `VSMManager.apply_improvement/1`. The North Star metric was
"the goal regulator". Three elements of that shape transfer directly: the
analyze → generate-typed → apply loop **[Pedram]**, the three type names
and their glosses **[Pedram]**, and the 0.7 trigger threshold **[Pedram]**.
Three do not transfer and are labelled where this spec supplies them: his
metric basis (a single North Star scalar — this codebase has no per-node
North Star), his application discipline (none is described — no scoring
window, no rollback), and his manager (a central `VSMManager` — here the
applier is the unit's own S5/S3 seams, per §4).

### 6.2 The module and its cycle

New per-node organ `Cybernetic.VSM.Node.Improvement`, started with the node
organs (alongside ChildS4) when a config is present; legacy children never
see it (the ChildS4 kill-test posture: absent engine, Q-46 behavior). Its
cycle runs after a settlement completes, on the workload's orchestration —
the engine proposes nothing into the void; it is invoked per cycle, like
the forecast.

- **Analyze.** Inputs, all already recorded or measured — the engine reads,
  it does not instrument: ChildS4's calibration records (`:s4_calibration`:
  forecast error vs the persistence baseline), ChildS3's metrics
  (violations, gate state, occupancy vs bound, admissions), the audit
  record of gate outcomes for the node's coder tasks (`:s1_patch_gated`
  pass/fail by gate), mandate exhaustion records, and ChildS5's envelope
  and decision history. From these it computes three scores in [0, 1]:
  *efficiency* (served demand per unit envelope consumed), *effectiveness*
  (verified-outcome rate: gate-verified patches and correct settlements per
  admitted task), *potentiality* (headroom-adjusted unexplored capacity:
  granted-but-unused kinds, unused envelope headroom, unrepresented demand
  in the feed). The score formulas are **[elaboration]** — named here so a
  build must fix them in code review, not discover them in implementation.
- **Generate.** For each score below 0.7, generate candidate improvements
  of the matching type, drawn **only** from the closed vocabulary of §6.3.
  Generation is deterministic rule-mapping in v1 (score pattern → candidate
  change), not an LLM call: Pedram's engine is rule-shaped, and a
  deterministic generator is auditable in a way a prompted one is not.
  **[elaboration — his generator's internals are not in the record beyond
  the type/threshold shape.]**
- **Apply.** The unit's ChildS5 is the applier (the `VSMManager` analog,
  relocated to where this design puts policy): it validates the candidate
  against the never-change list (§6.4) and the cohesion frame (§3), applies
  it through the existing seams (self-amendment for envelope parameters;
  the parameter block of §6.3 for the rest), and records it. S5 may refuse
  a generated candidate — generation is information, application is policy.

### 6.3 The closed change vocabulary (what it may change)

An improvement is a change to exactly one of:

1. **Own envelope parameters** — workers / rate_limit / memory_mb bounds,
   moved via §4.2 self-amendment (therefore never past the cohesion
   ceiling, never below live usage or sub-node commitments).
2. **Own forecast parameters** — ChildS4's trend inputs: history window
   (within 2..16), the low-headroom threshold, the tighten/hold bias —
   persisted as the `"improvement:params"` belief under the node's
   namespace and read by ChildS4 pull-only, the same posture as
   `"s4:state"`. (ChildS4 gains a read, no new duties; if the belief is
   absent, shipped defaults apply.)
3. **Own kind mix** — which granted worker kinds the workload dispatches
   for which feed classes, within the envelope's existing allowance (or
   its cohesion superset, §4.2). Mix changes never widen the allowance
   itself past the grant's terms.
4. **Own cycle cadence** — the node's cycle/forecast cadence within
   [1 s, 1 h], and its feed-scan depth where the workload exposes one.
5. **(Post-step-2 only) Own structure, as a bounded trial** — a
   `:potentiality` improvement may spawn one sub-node as a *trial*: the
   derived grant carries a trial expiry (a cycle count), at which the
   sub-node is retired by the ordinary path unless the parent's S5, on
   scored evidence, adopts it permanently (recorded as a second decision).
   A trial that expires unadopted is a recorded outcome, not a failure of
   the engine.

### 6.4 What it may never change

The 5-gate stack and its verdict rules; the evidence record's shape,
hash-binding, or staleness rules; the mandate ceilings; the constitutional
ceilings; the cohesion ceiling; `purpose` or bound `policies`; the
algedonic thresholds of §7; its own change vocabulary; and the audit
record itself. These are excluded **by construction**: the vocabulary of
§6.3 is a closed key set in code, and an improvement naming any other key
is not refused — it is *inexpressible*, the same construction the Beliefs
seam uses for inter-node access. A test proves the closure (§6.6).

### 6.5 Record and scoring — applied means accountable

Every application writes, to the audit log:

- `:improvement_generated` — score, type, candidate, deciding cycle.
- `:improvement_applied` — before-image and after-image of the changed
  parameter(s), the S5 decision, the score that triggered it.
- `:improvement_scored` — after the scoring window (the next **3** settled
  cycles — **[elaboration]**), the target score recomputed and compared
  against the pre-application baseline.
- `:improvement_rolled_back` or `:improvement_failed` — on a scored
  decline, the before-image is restored through the same seam that applied
  it (the envelope restore precedent is `ChildS5.restore/3`; parameter
  changes restore from the recorded before-image in the belief) and the
  improvement is recorded failed. A scored improvement that is neutral or
  positive is kept and recorded `:improvement_kept`. A change whose window
  never closes (incarnation ends first) is recorded
  `:improvement_unscored` at shutdown where a shutdown record exists — an
  unscored improvement is never silently a success (§8's honesty rule).

### 6.6 Proving bar (for the step that builds it)

- **Correction:** in test, a node with deliberately degraded forecast
  parameters (planted miscalibration) is corrected by the engine with a
  *measured* score improvement across the scoring window — not merely an
  application record.
- **Rollback:** a planted harmful candidate (one whose measured effect
  declines) is rolled back to its before-image within one scoring window,
  and the rollback record exists.
- **Vocabulary closure:** a generated candidate naming a §6.4 key cannot
  be constructed through the engine's API (test at the construction seam).
- **Refusal symmetry:** ChildS5 refusals of generated candidates are
  exercised and hold; the engine cannot retry-loop a refusal (one
  generation per score per cycle, recorded).
- **Kill test:** with the engine absent or crashed, the node is the
  post-step-1 node — behavior identical, by the pull-only/defaults
  construction of §6.3.2.

## 7. The parent, redefined

### 7.1 What the parent does now

Cohesion (§3) and algedonic intervention (this section). That is the whole
job. The parent's System 4 keeps its environmental scan of the fleet's
outside (provider economics, target-repo conditions — its existing E1); it
no longer holds a lifecycle practice over the children.

### 7.2 The algedonic signal set

The pain fabric already exists: telemetry `[:cybernetic, :algedonic]`,
emitted by ChildS3 (intensity 3 at gate-close on first violation, 9 at
self-stop), by the SDLC workload (5 at amendment proposal), consumed by the
Goldrush algedonic path and witnessed by the parent's
`Cybernetic.VSM.System5.AlgedonicWitness`. This spec defines the node-level
signal set over that fabric — each signal names its emitter and threshold
(**[elaboration]** for thresholds; the fabric and the witness are built):

| Signal | Emitter / source | Condition | Intensity |
|---|---|---|---|
| `:spend_runaway` | Fleet/node accounting over `:s1_task_accepted` | node family burns > 50% of its daily posture in < 25% of the day | 7 |
| `:loop_unclosed` | workload drain records (PR #118) | ≥ 2 drain failures for one node in 1 hour | 6 |
| `:gate_stuck` | ChildS3 metrics via parent poll | admission gate closed across ≥ 12 consecutive checks with no self-stop | 6 |
| `:crash_loop` | Lifecycle `:child_died` records | ≥ 3 deaths of one node id in 1 hour | 8 |
| `:memory_loss` | Beliefs seam errors | belief store unavailable across ≥ 3 consecutive cycles | 5 |
| `:self_stop` | ChildS3 ladder (built) | 4th consecutive violation | 9 |

### 7.3 The intervention ladder

Intervention is the level above's only coercive instrument, and it is a
ladder, not a switch. Each rung requires the signal to persist or escalate
past the rung below; each rung is audit-recorded as
`:algedonic_intervention` with rung, signal, and deciding evidence; each
rung de-escalates on a recorded all-clear (signal absent across a full
window) as `:algedonic_cleared`.

- **L0 — Witness.** Record and surface (AlgedonicWitness, as built). No
  action on the unit. Most signals should live and die here.
- **L1 — Attenuate.** The parent pushes a tightening through the existing
  `scale_child/2` amendment protocol — reframed: this is no longer a
  routine governance act but an intervention, and ChildS5's built refusal
  rights apply to it exactly as to any proposal (a refused attenuation is
  recorded; the ladder does not silently escalate on a refusal — it
  escalates on the *signal's persistence*, with the refusal in evidence).
- **L2 — Suspend.** New seam: `Recursive.Lifecycle.set_hold/2` places a
  hold on the node; ChildS3's valve checks the hold and refuses admissions
  (`{:error, :suspended}`) while it stands. The node lives — it measures,
  forecasts, settles — but admits no new work. Holds are placed and lifted
  only by the ladder, both recorded.
- **L3 — Retire.** `kill_child/2` gains the enumerated cause
  `:algedonic_intervention`. At depth, L3 cascades: sub-nodes are retired
  first (forcibly — the drain guard is overridden at this rung only, and
  the override is recorded per node with the in-flight count it
  interrupted). L3 is the algedonic channel's whole point: rare, total,
  and never quiet.

### 7.4 The disposition of `Node.Proposals`

Routine settlement **ends**. Concretely:

- `Proposals.evaluate/0` and its rules R1/R2 are **retired**. R1's input
  signal (repeated amendment proposals) ceases to exist as a queue — under
  §4.2 those asks are decided inside the unit; the *pattern* of repeated
  refused self-amendments is a cohesion datum visible in the audit record,
  not a spawn trigger. R2's condition (persistent zero demand) is decided
  by the unit itself through the niche-ended path (§4.1.5).
- `propose_spawn/3`, `propose_retire/3`, and `settle/3` are **deprecated**
  at migration step 4: they remain callable during migration steps 1–3 for
  compatibility, marked deprecated in the moduledoc, and the Fleet's pass
  stops calling `evaluate/0` at step 4. After step 4, the module is
  **removed** unless a fleet-composition consumer (§7.5) has been built
  and named — removal is the default, retention requires the consumer.
- **Unsettled proposals at cutover:** there is nothing to migrate.
  Proposals state is in-memory in the GenServer; open proposals have never
  survived a restart, and in Stage 1 they have never survived a run. The
  audit records (`:s4_spawn_proposal`, `:s4_retire_proposal`,
  `:s4_proposal_settled`) remain as history. This is stated plainly because
  "the fleet's unsettled-proposal accumulation" was a real operational
  picture under Stage 1 — it was an accumulation *within* a run's artifact,
  of decisions nobody was ever going to settle, and abolishing the queue
  abolishes the picture.
- The Plan Board artifacts proposals created are unaffected (the board is
  an artifact surface; it executes nothing, under either model).

### 7.5 What legitimately remains above the organism

Fleet *composition* — which repositories get nodes at all — is not an
organism-internal decision: it is the operator's and the fleet level's,
expressed as configuration (the Fleet's node list), exactly as today.
Cross-repo resource contention, if it ever becomes real, is a fleet-level
cohesion question for a future spec; this spec does not build a market
between nodes, and no inter-node channel is created by anything here
(Beliefs namespaces remain inexpressible across nodes; Child System 4
spec §7's no-S4-to-S4 rule is untouched at every depth).

## 8. Persistence — what continuity requires, and what Stage 1 honestly is

The litepaper pictures a *recursive organism* **[Pedram]** and §3.1's
"continuous adaptability" **[Pedram]**; no explicit memory or persistence
doctrine was located in Pedram's sources (refutation pass, claim 4 — the
persistence requirement below is therefore graded **[inference]**, resting
on the organism framing plus an operational fact this spec creates: the
improvement engine's scoring windows (§6.5) and ChildS4's calibration are
only meaningful across cycles, and cycles only accumulate if the unit
persists or its state does).

**What continuity requires (the spec's requirements, whoever builds them):**

1. **Belief state that survives the unit's restart.** Today the BeliefSet
   is an app-level in-memory CRDT store; a node's beliefs live exactly as
   long as the VM. A long-lived daemon (Stage 2, §8.1) satisfies this by
   process lifetime; disk durability (a DETS/SQLite-backed store adapter)
   is **not** required by this spec and is named only as a future option.
2. **Evolved state restored at start, with failure spoken.** Under the new
   model the unit's envelope evolution (§4.2) and improvement parameters
   (§6.3.2) are part of what the unit *is*. Today's known limit — amendments
   are in-memory, a whole-unit restart reverts to the grant envelope —
   becomes a defect under this spec. Required: at start, the unit restores
   its last recorded envelope and parameter block from its belief namespace
   (`"s5:envelope"`, `"improvement:params"`, written through the existing
   seams at every change); a restore that fails or finds nothing starts
   the unit at its grant and writes `:envelope_restore_failed` or
   `:envelope_restored` to the audit record. A silent revert is the one
   unacceptable outcome — it would make the unit's own history false.
3. **The audit record durable.** Already true where it matters: the audit
   log is the canonical record and survives as run artifacts (Stage 1) or
   on disk (Stage 2). Beliefs remain working memory, never the record —
   the step-2.5 rule is unchanged.

**8.1 Stage 2 is a dependency of the full model, not an upgrade.** The
daemon deployment (Mac mini, long-lived VM — `FLEET-DEPLOYMENT-SPEC.md`
Stage 2) is what makes requirements 1–2 cheap: same processes, same
namespaces, day after day. Migration step 5 (§10) is the step that proves
continuity; steps 1–4 are designed to be provable without it, within one
incarnation, and their proving bars say so.

**8.2 Stage 1 interim behavior — honest degradation.** Until step 5 lands,
Stage 1's episodic runs behave under the new model as follows, and none of
it is presented as continuity:

- Within a run, everything works as specified: self-amendment, depth-2
  sub-nodes, improvement application — with scoring windows that must
  close *inside the incarnation*. A window still open at run end is
  recorded `:improvement_unscored` in the run's artifact where the
  shutdown path writes one; where it does not, the application record
  stands with no score, and any report on the run must say so.
- Sub-nodes are episode-scoped: they are spawned, work, and are retired
  inside the run; nothing about them carries over, and the fleet pass
  record says how many lived and died in the episode.
- Calibration and belief hydration behave exactly as today (within-run
  accrual; cross-run reset), and reports on Stage 1 runs must keep saying
  that. Replaying the audit log to *simulate* a memory the unit does not
  have is explicitly not a Stage 1 behavior — the unit's beliefs are its
  own or they are nothing.

## 9. What does NOT change — verification is not settlement

The following are untouched by this redesign, by Jay's ruling itself
("verification machinery ... is not settlement and is untouched") **[Jay]**:

- **The 5-gate stack** (reproduction, regression, CI commands, diff
  hygiene, security scan) and its verdict rules, run in the workload
  outside the worker's control.
- **Hash-bound evidence and staleness** — the EOS adapter's claim/evidence
  binding, `epic.py stale --strict` surfacing into the gate/evidence
  record, the rule that a stale verdict is never bypassed.
- **Mandate budget ceilings as recorded facts** — `Node.Mandate`'s caps
  (40 turns / 2M tokens / 30 min / $1.00), defaults *and* maximums by
  construction.
- **Human-only promotion** of a verified patch to a pull request. No
  auto-PRs, at any depth, including sub-nodes and trial sub-nodes.

**Why these are compatible with Pedram's design.** Settlement is the
question *who decides what the unit does and becomes*. Verification is the
question *whether a produced artifact is what it claims to be*. Pedram's
design answers the first question with radical unit autonomy; it does not
answer the second with trust. His own built systems ran on feedback and
assessment loops — his chat hierarchy's top level *is* feedback
(assessments), and the ImprovementEngine is itself an assessment loop that
only acts on measured performance. A gate stack is an assessment loop
pointed at artifacts instead of parameters. The unit decides; the gates
measure; the human promotes — three different verbs, and only the first
was ever the settlement constitution's business. (One honest asymmetry,
recorded rather than smoothed: the gates are held *outside* the unit's
control by deliberate construction, which is Jay's retained posture
**[Jay]**, not a Pedram text. Pedram's design does not forbid it; it also
does not contain it. It stays because Jay keeps it.)

## 10. Migration order

Each step is its own PR (or small PR set), CI-verified before merge, in the
house pattern of the earlier build order. Each step names its proving bar
in the Child System 4 spec §6 style and its kill criteria — the conditions
under which the step is reverted or halted rather than patched forward.
Steps are ordered so that authority moves before structure, and structure
before the parent lets go.

**Step 0 — This spec, ratified.** The spec lands in the audit workspace
and, on Jay's go for the build, in the repo as `docs/PEDRAM-ROUTE-SPEC.md`
beside the Child System 4 spec. `Node.Proposals`' moduledoc gains a
deprecation pointer to it. No behavior change. *Kill criteria: none — a
document.*

**Step 1 — Self-amendment within the cohesion ceiling.**
Grant gains `cohesion_ceiling` (default: the grant limits — zero
self-widening room, legacy behavior bit-for-bit). `self_scale_child/2`
lands beside `scale_child/2`; the SDLC settlement's `:request_amendment`
outcome routes to it instead of dying in the record; `:self_amendment_*`
records written. No topology change, no new processes.
*Proving bar:* (a) a child whose forecast asks widening inside its ceiling
gets it, in force, with before/after in the record, with no external
caller; (b) an ask past the cohesion ceiling is refused
`:exceeds_cohesion_ceiling` and the envelope is unchanged; (c) a grant
without the field behaves exactly as today across the existing suite
(kill-test posture); (d) refusal symmetry — ChildS5 refuses a self-ask
below current usage and the refusal holds.
*Kill criteria:* any test or live run in which a child exceeds its cohesion
ceiling, or in which a legacy child's behavior differs from today's —
revert the step; the ceiling construction is wrong, not tunable.
**This is the cheapest first proof:** one seam, existing machinery, the
entire authority question answered in miniature.

**Step 2 — Depth-2 spawning.** `Node.Spawner`, Lifecycle's three-count
population accounting, subdivision checks at spawn and at parent
amendment/tightening, path-shaped ids, orphan cascade on parent death,
`retire_subnode/2` with the leaves-first rule. Max depth 2 enforced.
*Proving bar:* (a) a node spawns a sub-node whose grant validates and whose
work flows through its own ChildS3 valve and gates; (b) subdivision — the
sum invariant of §5.3 holds under concurrent spawn attempts (Lifecycle
serializes; the test races it); (c) a parent cannot shrink below live
sub-node commitments (`:subnode_commitments`); (d) parent death retires
orphans by cascade, each recorded, none silently promoted to root;
(e) depth-3 spawn answers `:max_depth_reached`; (f) kill test — the
depth-1 fleet's behavior is unchanged across the existing suite.
*Kill criteria:* any orphan left live after a parent death in test; any
subdivision over-commit; any change to depth-1 termination semantics.
**This is the highest-risk step** (§10.1).

**Step 3 — The improvement engine.** `Node.Improvement` organ, the three
scores, the closed vocabulary, apply-through-S5, the scoring window and
rollback, the `"improvement:params"` belief. Trial sub-nodes (§6.3.5) are
enabled only if step 2 has landed; otherwise the vocabulary ships with
items 1–4.
*Proving bar:* §6.6 in full — correction with measured effect, rollback
within one window, vocabulary closure at the construction seam, refusal
symmetry, kill test.
*Kill criteria:* an applied improvement that cannot be scored, or a
rollback that fails to restore the before-image — the engine reverts to
generate-and-record (propose-only) and the step is re-specified; an engine
that applies unaccountably is worse than the settlement model it replaces.

**Step 4 — The parent lets go.** Fleet passes stop calling
`Proposals.evaluate/0`; R1/R2 retired; the algedonic signal accounting
(§7.2) and the ladder L0–L3 land, including `Lifecycle.set_hold/2` and the
`:algedonic_intervention` kill cause; `Node.Proposals` is removed (or, only
if a named fleet-composition consumer has been built, reduced to it — the
step's PR must name the consumer or delete the module).
*Proving bar:* (a) a planted runaway (a test node burning posture at the
§7.2 rate) is witnessed, attenuated, suspended, and — on persistence —
retired, each rung recorded, with no human call in the loop; (b) a healthy
node under ordinary load draws zero interventions across the suite's fleet
tests; (c) a refused L1 attenuation does not escalate by itself — the
ladder escalates on signal persistence in a test that separates the two;
(d) the fleet runs a full pass with `Node.Proposals` absent.
*Kill criteria:* the ladder misses the planted runaway, or fires on the
healthy node — settlement is **not** retired until the ladder catches what
settlement caught; the step halts at its last green state.

**Step 5 — Continuity (Stage 2).** The daemon deployment per
`FLEET-DEPLOYMENT-SPEC.md` Stage 2, plus envelope/parameter restoration
(§8 requirement 2). 
*Proving bar:* (a) a node is stopped mid-window and restarted; its
envelope, improvement parameters, calibration history, and one open
scoring window all resume — the window closes with a score, not an
`:improvement_unscored`; (b) a restore failure is recorded and the unit
starts at grant (never a silent revert); (c) cross-restart calibration
beats the persistence baseline over a recorded multi-day window, or the
record says it does not.
*Kill criteria:* belief-state corruption on restart, or restoration that
silently widens a unit past its last recorded envelope — the daemon stops,
the fleet falls back to Stage 1 episodic behavior (§8.2), and the failure
is in the record.

### 10.1 Risk note

Step 2 is the highest-risk step: it generalizes the three most
load-bearing invariants in the tree at once — Lifecycle's flat
single-writer directory, the subdivision accounting that must hold under
concurrency, and the termination cascade that must never orphan a live
unit. Step 4 is the highest-*consequence* step (it removes the old safety
posture) but is mechanically smaller, and its kill criteria keep the old
posture alive until the ladder proves itself. The cheapest first proof is
step 1: it answers the ruling's central question — can a unit be trusted
with its own envelope inside a frame? — for the price of one seam.

## 11. Boundaries — what this spec does not build

- **No depth beyond 2.** The fractal claim is honored by building the
  recursion *mechanism* once, correctly, at one new level. Depth 3+ is a
  future ruling, not a roadmap item smuggled into this spec.
- **No S4-to-S4 channel at any depth** (Child System 4 spec §7, retained):
  sub-nodes' forecasts are their own; a parent node reads its sub-nodes'
  *measurements and records* (the audit fabric, S3 metrics), never their
  forecasts as inputs to its own.
- **No inter-node market or messaging.** Sub-nodes coordinate through
  their parent unit's S2 function — coordination is a between-units
  function of the level above the units coordinated (the Q-46 placement,
  retained) — not through peer channels this spec would have to invent.
- **No LLM in the improvement generator** (§6.2) and no LLM anywhere in
  the algedonic ladder. Both are deterministic by design; judgment enters
  through forecasts and gates, which already have their seams.
- **No change to EOS, the fleet's repo composition, or the SDLC
  workload's worker kinds** beyond the dispatch-mix parameter of §6.3.3.

## 12. Open questions the record leaves (recorded, not solved)

- **The North Star problem.** Pedram's engine regulated against a single
  North Star metric; this spec substitutes three scores. Whether a
  per-node North Star exists for the SDLC class (verified patches per day?
  per token?) is Jay's call at step 3's build request, not this spec's to
  invent.
- **Cohesion ceiling calibration.** §3.1's ceiling is a frame with no
  numbers sourced anywhere. First grants under the new model should set it
  conservatively (grant limits × 1.0–1.5) and let the record argue.
- **Whether the parent leg of `authorize/2` should thin.** Bound-policy
  evaluation on every admission is the strongest remaining routine
  vertical constraint. It is identity (§3.2), not settlement, and this
  spec keeps it — but if step 1–4 evidence shows it dominating the unit's
  decisions, that is a fidelity question for a later pass, recorded here
  so it is not lost.

---

## Fidelity ledger

| # | Design decision | Source | Grade |
|---|---|---|---|
| 1 | Every unit embeds its own 3-4-5 | DM 2024-08-06, "every system 1 embeds its own system 3-4-5" (said once, never developed — §12 of the DM full read) | **[Pedram]**, thin in DM |
| 2 | Recursion: same pattern at every level, "fractally organized", "a recursive organism" | Litepaper abstract, §3.1, §5 (IP-20: CONFIRMS) | **[Pedram]**, strong |
| 3 | Every level is a full viable system with its own S5 | Walker VSM Guide 3e, recursion appendix (Russian dolls) | **[Beer]** |
| 4 | Child S5 holds real policy authority (grant refusal, envelope, authorization) | Follows from 1+3; partially built already (Q-46) | **[Pedram]/[Beer]**; mechanics built |
| 5 | Parent = cohesion + algedonic intervention only | Beer cohesion model via Walker; refutation pass claim 2 | **[Beer]** |
| 6 | Resource bargain as the cohesion channel (grant + amendment protocol) | Beer (S3↔S1 bargain); grant/`scale_child` mechanics are this codebase's | **[Beer]** + built mechanics |
| 7 | `cohesion_ceiling` field; self-amendment inside it | No source — the mechanism this spec chooses for 5+6 | **[elaboration]** |
| 8 | Units may spawn subordinate units ("offspring modules") | DM 2025-03-30, future-tense intent, never built by him; **not** orthodox Beer (levels constitute their S1s) | **[Pedram]** intent; anti-Beer, recorded |
| 9 | Depth cap 2; population caps 4/16/40; budget subdivision | No source | **[elaboration]** |
| 10 | Improvement loop: analyze → generate typed improvements → apply | DM 2025-03-27, `SubsystemsAi.Improvement.ImprovementEngine` in full | **[Pedram]**, direct |
| 11 | Improvement types `:efficiency/:effectiveness/:potentiality`; 0.7 trigger | DM 2025-03-27, same passage | **[Pedram]**, direct |
| 12 | Score formulas; closed change vocabulary; scoring window; rollback | No source — his engine describes none of these | **[elaboration]** |
| 13 | North Star metric as goal regulator | DM 2025-03-27 ("the goal regulator") — **not adopted** (no per-node North Star exists); see §12 | **[Pedram]**, declined with reason |
| 14 | Algedonic signal set and intervention ladder L0–L3 | Fabric and witness are built code; signals/thresholds/rungs are new | **[elaboration]** over built seams |
| 15 | `Node.Proposals` retired inside the organism | Consequence of Jay's 2026-12-05 ruling applied to 5 | **[Jay]** ruling + **[Beer]** |
| 16 | 5-gate stack, hash-bound evidence + staleness, mandate ceilings, human-only PR promotion — retained | Jay's program posture 2026-12-05; Pedram's feedback/assessment loops as partial anchor (§9) | **[Jay]**, retained |
| 17 | Persistence / Stage 2 as a requirement | Inference from litepaper organism framing + §6.5's operational need; **no explicit Pedram persistence doctrine was found** | **[inference]**, labelled |
| 18 | ChildS4 keeps no spawning role; spawning is S5-decides/S3-constrains | Child System 4 spec §7 (literature-verified finding), retained | Built ruling + **[Beer]** |
| 19 | Self-retirement on S5's policy decision (`:self_retired`) | Extension of the built niche-ended path; no source names it | **[elaboration]** |
| 20 | Flat hosting of sub-nodes under Lifecycle (depth by id path, not nested supervisors) | No source — chosen to preserve proven invariants | **[elaboration]** |
