# Recursion Retrofit — Census & Design (Q-46)

**Queue item:** Q-46 (`amcp-8opz`), `gov:open`. **Status:** census/design only — no build is authorized by this document; WC, v2, build, and merge each wait for Jay's tap, per program practice.

**The rulings this design serves (Jay, 2026-12-03, ~03:07–03:08 CT, two taps):**
1. The recursion spec is **adopted**, in Jay's own words: *"System one embeds its own sub systems 3 4 5."*
2. **Retrofit AMCP** — queue the drift governed (done: Q-46) and start the census/design for the reshape (this document).

**Census base:** main `6279a25`. The six-merge sequence was in flight while this census ran; the two files in scope were verified **tree-identical** between `6279a25` and the sequence head when read (`lib/cybernetic/vsm/recursive/supervisor.ex` blob `f1a9ce9f`, `lib/cybernetic/application.ex` blob `b32a02ec` at both). All file:line citations are to `supervisor.ex` at `6279a25` unless another file is named. The shared clone's working checkout sits on an unrelated side branch; everything below was read at the named commit via `git show`/`git grep`, nothing was switched.

**Sources read:** `DEADZEN-DM-FULL-READ.md` §2 (the recursion passage and its restatement check); `PHASE-5-DESIGN-V2.md` §5 (D9–D12, bars) and its revision record; `INTENT-PASS-2026-11-27.md` IP-20; the code and the test file at the census base.

---

## 1. The adopted spec vs the shipped shape

**The spec** (DeadZen, Discord DM, Aug 6, 2024, 7:02–7:03 PM; said once in 3,949 messages, never restated, developed, or retracted — `DEADZEN-DM-FULL-READ.md` §2): every System 1 embeds its own **System 3** (control), **System 4** (intelligence), and **System 5** (policy). No embedded S1. No embedded S2. Recursion as decentralization — "theres not a cell in your body that knows a thing about you" — not replication of the whole model inside each part.

**The shipped shape** is the opposite construction: `Cybernetic.VSM.Recursive.Supervisor` spawns child **replicas** — each child carries MiniS1 through MiniS5 — governed from above by a ResourceGovernor that measures the child and terminates it. The drift's origin is documented: the replica framing is the litepaper / intent-pass IP-20 line ("sub-organizations that run their own complete S1–S5 loop inside a resource envelope the parent enforces"), built by Phase 5 (merged 2026-11-29) and booted by mop-up M6 (Jay's BOOT ruling). The embeds-3-4-5 version appears in no AMCP-side document before Q-46. The committed axiomatic register never mentions recursion at all (grep of `docs/AXIOMATIC-DESIGN-2026-11-26.md` at `6279a25`: zero hits), so no register supersession pointer is owed for this reshape; the record lives in the rulings log, Q-46, and this design.

**The sharpest statement of the drift, from the census below:** of the child's five minis, the three that do real work are S1, S2, and S5 — the two the spec does not embed, plus one it does — while the two the spec names first, embedded 3 and embedded 4, are respectively a state holder with no behaviour (MiniS3) and a labelled shell (MiniS4). And the one genuinely control-shaped component, the ResourceGovernor, sits in the child but acts **for the parent**: it enforces the parent's quotas and kills the child on the parent's behalf. Under the spec, that component is the child's own System 3 — same machinery, opposite allegiance. Most of this retrofit is therefore a **reassignment of ownership and authority**, not new machinery. That is what makes it priceable as one build (§6).

---

## 2. Census — the child anatomy today, verified

One file, `lib/cybernetic/vsm/recursive/supervisor.ex`, 755 lines, **8 modules**. The file's own moduledoc (:16–41) already keeps an enforced/measured/absent ledger; this census verifies it and extends it to stored-vs-read and called-vs-uncalled, in the closing audit's style.

### 2.1 Module by module

| Module | Lines | What it actually is | Enforced / stored / labelled |
|---|---|---|---|
| `Recursive.Supervisor` | 1–326 | Plain Supervisor hosting a dedicated Registry + a DynamicSupervisor; owns the `:vsm_children` / `:vsm_quotas` ETS tables (:69–70); the public API (`spawn_child/2` :114, `kill_child/1` :152, `scale_child/2` :177, `list_children/0` :216, `get_child_metrics/1` :238, `via/2` :86, `whereis/2` :92) | Real API, **zero production callers** (§2.2) |
| `Recursive.ChildVSM` | 328–398 | Per-child supervisor, `:one_for_all` (:396), `restart: :temporary` in its spec (:317). Builds an AMQP namespace string `"vsm.#{child_id}"` (:354) and passes it to four minis | The namespace is **stored, never used** — no AMQP call exists anywhere in the file; each mini just holds the string in state |
| `Recursive.ResourceGovernor` | 400–570 | GenServer. Measures the child's own process subtree (walks `Supervisor.which_children` from the ChildVSM root, recursing only into `:supervisor`-type children, sums `Process.info(:memory)` :536–569) every `check_interval_ms` (default 5_000, first check at 1_000 :436). Counts **consecutive** violations; on the 4th (`@kill_after_violations` :419) records `:child_terminated` and calls `Supervisor.kill_child/1` on its own child (:491–505) | **Enforced** — the only enforcement with a kill path. Also exposes `check_quota/3` client calls (:456–462, :525) that **nothing calls** (§2.2) |
| `Recursive.MiniS1` | 574–598 | A Supervisor over one `Task.Supervisor` whose `max_children: quotas.workers` (:593) | **Enforced by the platform** — the worker quota is real because Task.Supervisor refuses beyond `max_children`. The module itself is a wrapper: it contributes no behaviour beyond the spec |
| `Recursive.MiniS2` | 600–662 | GenServer holding a 1 s sliding window of submission timestamps (`@window_ms` :610). `submit/2` (:621) **discards the work argument** (`_work`) — it counts and admits/refuses (`{:error, :rate_limited}` :647), it does not route or execute anything | **Enforced at the seam, for callers that use the seam** — and there are none in production (§2.2). A rate *counter with a refusal*, not a coordinator: nothing is coordinated |
| `Recursive.MiniS3` | 664–675 | GenServer whose entire behaviour is `init` returning `%{namespace: …}` (:672–674). No `handle_call`, no `handle_cast`, no `handle_info` | **Labelled, and less than MiniS4**: it does not even carry the placeholder warning MiniS4 has. Per PHASE-5-DESIGN-V2 §5.3 this is by design ("does not pretend MiniS3 is a control loop") — witnessing lives in the governor/supervisor path |
| `Recursive.MiniS4` | 677–697 | Identical shape to MiniS3, plus an honest moduledoc (:678–687): "it holds its namespace and does nothing else… must not be cited as an intelligence capability" | **Labelled shell** — by design and by label |
| `Recursive.MiniS5` | 699–755 | GenServer. `evaluate/2` (:732) resolves, **at evaluation time**, the Pipeline's active version two-step — `Pipeline.get_active_version/1` → `Pipeline.get_artifact(id, version)` (:748–750) — returning the artifact envelope; no active version ⇒ `{:error, :no_active_policy}` (fail-closed) | **Real read, real fail-closed.** But: `init` still stores the spawn-time `parent_policies` map in state (:741) and **nothing ever reads it** — stored-not-read residue the Phase 5 moduledoc (:703–705) says was removed as a concept but not as a field |

### 2.2 The API has no production callers — verified

`git grep` at `6279a25` over `lib/` and `test/`:

- `spawn_child/2` — **zero callers in `lib/`**. Its only callers are the tests (`recursive_vsm_test.exs` :86, :105, :108, :148, :165, :181).
- `kill_child/1`, `scale_child/2`, `list_children/0`, `get_child_metrics/1` — no callers in `lib/` outside `supervisor.ex` itself (the governor calls `kill_child/1` :502; `list_children` calls `get_child_metrics` :225).
- `MiniS2.submit/2`, `MiniS5.evaluate/2`, `ResourceGovernor.check_quota/3` — no callers anywhere outside the test file.
- The only reference to the whole subtree in `lib/` outside its own file is the boot line, `application.ex:216`.

So the recursive layer is **booted and entirely unexercised in production**: children exist only when a test (or a future caller) spawns them. This is the same "booted but never driven" shape Q-18 recorded for PlanBoard, and it disciplines the retrofit's price: **there is no production behaviour to migrate**, only an API surface, a test suite, and the honesty ledger.

### 2.3 Records: what is witnessed, and where

- **Audit log** (`Cybernetic.Audit.Log.record/2`) — exactly two record types, both from the governor: `:quota_violation` (:477, payload: child_id, memory_mb, quota_mb, consecutive count) and `:child_terminated` (:491, payload: child_id, reason `:memory_quota`, memory_mb, quota_mb, violations). Spawn, scale, and operator kill are **not** audit records.
- **Telemetry** — three events, all from `Recursive.Supervisor`: `[:cybernetic, :vsm, :recursive, :spawned]` (:129), `[:…, :terminated]` (:160), `[:…, :scaled]` (:192). **No consumer exists**: grep finds no attach or handler for these events anywhere in `lib/` or `test/` at the census base. Emitted into the void — measured by nobody.
- **Logger** — spawn/scale/kill/violation/termination all log at info/warning/error. The log lines are currently the only spawn-lifecycle record.

### 2.4 The governor's measurement and termination path, precisely

`handle_info(:check_resources)` (:465): measure subtree → if above `quotas.memory_mb`, increment the consecutive counter, `Logger.warning`, audit `:quota_violation`; at 4 consecutive, `Logger.error`, audit `:child_terminated`, then `Supervisor.kill_child(child_id)` wrapped in `catch :exit` (the kill takes the governor down with the tree, :499–505). A clean check resets the counter to 0 (:510). `handle_info({:quota_update, …})` (:517) accepts a new quota map from `scale_child/2` and resets the counter. Termination is thus **parent-authority executed from inside the child**: the quotas arrive from the parent's ETS (`:vsm_quotas`, written by `register_child` :322–325 and `scale_child` :185), the governor is started with them as spawn arguments, and the kill is a call back into the parent's supervisor API. The child at no point holds, sets, or can refuse its own limits.

Quota validation (`validate_quotas/1` :284) is the parent's hard ceiling set: `workers > 100` ⇒ error, `memory_mb > 2048` ⇒ error, ≥10 live children ⇒ `{:error, :max_children_reached}`. Defaults (:50–55): workers 10, rate_limit 100/s, memory_mb 256. `cpu_share` is absent — struck in Phase 5 (D10) because it was validated, stored, and never enforced or measured; the moduledoc says so (:34–36).

### 2.5 MiniS5's policy read path, precisely

Spawn passes `parent_policies: Map.get(spec, :policies, %{})` (:392) → stored in state (:741) → never read. The live path is `evaluate/2` → `handle_call({:evaluate, policy_id})` (:746): `Pipeline.get_active_version(policy_id)`; `{:error, :not_found}` maps to `{:error, :no_active_policy}`; `{:ok, version}` → `Pipeline.get_artifact(policy_id, version)`, whose result (including its own `{:error, :not_found}` ⇒ surfaced as `:not_found`) is returned verbatim. Evaluation is **read-only and present-tense**: a promotion moves the child's next read; a shadow version is never served. The child has no policy state of its own — no local artifact, no local decision, no memory of past evaluations. It is, exactly, a window on the parent's S5 with a fail-closed shutter.

### 2.6 Supervision and boot placement

`Recursive.Supervisor` is a `:permanent` root child of the application tree (`application.ex:216`, comment :209–215 recording the mop-up M6 BOOT ruling and its accepted blast radius: a crash of this supervisor terminates live child VSMs). Inside it: Registry + `Recursive.DynamicSup`, `:one_for_one` (:72–77). Each ChildVSM is `:temporary` under the DynamicSupervisor (:317) — a dead child is not restarted; its ETS rows are removed only by `kill_child/1`, so a child that dies by governor-kill is cleaned by the kill path itself, and a child that crashes out under `:one_for_all` leaves stale ETS rows (a pre-existing wart this census notes but the reshape does not need to fix — see D8's residual note). Children are named exclusively by `{:via, Registry, {Recursive.Registry, {child_id, role}}}` tuples (:86–88); roles today: `:root | :governor | :s1 | :s2 | :s3 | :s4 | :s5 | :task_sup` (:82–83). No atoms are minted from child ids (`generate_child_id/0` :280 returns a string). Depth 1 is structural: ChildVSM exposes no spawn API (its moduledoc :330–333).

### 2.7 The test bars today — what they pin

`test/cybernetic/vsm/recursive/recursive_vsm_test.exs` (236 lines; the Phase 5 §6 bars, the file's first tests):

- **Bar (a) :85** — spawn returns `{:ok, pid, child_id}`; all eight roles registered and alive; `list_children` contains the child; `kill_child` removes it. *Pins: the replica's full S1–S5 addressability.*
- **Bar (b) :103** — a child driven past a 32 MB subtree quota (heap allocated inside its own Task.Supervisor) is terminated on consecutive violations (≥4 `:quota_violation` entries + a `:child_terminated` entry in the audit log); a 256 MB sibling is untouched. *Pins: governor measurement target, consecutive counting, the kill, sibling isolation.*
- **Bar (c) :147** — metrics are real (three `submit/2` calls ⇒ `submissions_in_window == 3`; `workers_active == 0`; memory a non-negative float; violations 0; uptime ≥ 0) and the rate seam refuses a third submission at `rate_limit: 2`. *Pins: metrics provenance (no random source) and seam enforcement.*
- **Bar (d) :173** — MiniS5 reads the active version at evaluation time: no policy ⇒ `:no_active_policy`; v1 promoted ⇒ reads v1; v2 born shadow ⇒ still reads v1; v2 promoted ⇒ reads v2. *Pins: the two-step read, promotion visibility, shadow invisibility, fail-closed.*

### 2.8 Census corrections to the brief's summary

The tasking summary was accurate in substance. Four refinements the design must carry:

1. **MiniS3 is weaker than "passive by design" suggests** — it is a GenServer with an `init` and nothing else; it lacks even MiniS4's honesty label. The §5.3 design intent (witnessing lives in the governor path) is real, but the module as shipped is an unlabelled shell.
2. **MiniS2's seam does not merely rate-limit work — it discards it.** `submit/2` ignores its work argument entirely (:621). There is no path by which submitted work reaches the child's Task.Supervisor. The child today cannot actually *do* anything through its own seams: work enters a child only if an external caller drives its Task.Supervisor directly via the `:task_sup` via-name (the bar-(b) test does exactly this).
3. **Two stored-not-read residues**: MiniS5's `parent_policies` state (:741) and ChildVSM's `parent: self()` spec field (:312 — `ChildVSM.init` never reads `:parent`), plus the AMQP namespace string stored by four minis and used by none.
4. **`ResourceGovernor.check_quota/3` is a dead API** (:525; the `:workers`/`:rate` handle_calls :456–462) — a pre-emptive quota-check surface nothing calls, presumably built for the MiniS1/MiniS2 that never wired to it.

---

## 3. What the spec demands, piece by piece

The reshape is a mapping, decided piece by piece in §4:

| Today | Under the adopted spec |
|---|---|
| ChildVSM root + Task.Supervisor ("MiniS1") | **The child unit itself — it IS System 1.** Its Task.Supervisor is its operational capacity, a component of the unit, not a sub-system inside it |
| MiniS2 rate seam | **Not a system.** Coordination (S2) belongs to the level where units sit side by side — the parent. The seam's mechanism (admission counting with refusal) is a *control* instrument and belongs to the child's embedded 3 |
| ResourceGovernor enforcing parent quotas, killing the child | **The child's embedded 3** — the same measurement and escalation machinery, re-owned: limits held as the child's own policy (received, not imposed), escalation exercised by the child on itself, witnessed to the parent |
| MiniS3 (empty state holder) | **Dissolved.** Its intended content — control — is what the governor becomes; a second control-shaped box is the replica habit again |
| MiniS4 (labelled shell) | **Embedded 4 with a narrow real job** (D4) or an honest absence — the one place this design refuses to repeat the replica's mistake of keeping a shape for completeness |
| MiniS5 (window on parent Pipeline) | **The child's embedded 5** — a real policy function of the child's own: it holds the child's policy envelope (its limits, its purpose bindings) and evaluates parent policy as law above that envelope, instead of merely relaying the parent's active artifact |
| Recursive.Supervisor + Registry + DynamicSupervisor | **Unchanged in shape** — the parent's spawning substrate. Spawning a unit is not governing it; the drift is in what the child contains and who holds authority inside it, not in the existence of a spawner |
| Parent ETS `:vsm_quotas` (parent-owned limits) | Limits move into the child (held by its embedded 5, enforced by its embedded 3). The parent keeps a **directory** (id → pid, purpose) and its constitutional ceilings at spawn validation |

What the parent legitimately keeps, under decentralization: the spawn/kill substrate, hard ceilings no child may exceed (the `validate_quotas` bounds), the policy artifact pipeline and promotion authority (the parent's own S5 function — a child's embedded 5 operates *under* it, the way a unit's policy operates under the metasystem's), the audit log and telemetry substrates, and an algedonic kill override (D3). What it must stop doing: owning the child's operating limits as its own state, and terminating children as a routine act of quota administration.

---

## 4. Decisions

Each decision: options, then the recommendation. Decision count: **13 (D1–D13)**.

### D1 — The embedded 3: identity and seat

What an embedded 3 concretely is for an AMCP child: **the child's self-governance of its own operational capacity** — it measures the unit's resource use (subtree memory today; the measurement machinery already exists and is proven), holds the unit's operating limits, admits or refuses work against them, and escalates when the unit cannot govern itself back inside them.

- **A. The ResourceGovernor becomes the child's S3.** Rename/re-seat it as the child's control system (module `Recursive.ChildS3`, via-role `:s3`); it keeps subtree measurement, consecutive-violation counting, and audit witnessing, and gains the admission gate (D7). MiniS3 is deleted — there is one control function, not a governor plus an empty box named control.
- **B. Keep the governor as a separate non-system component and make MiniS3 real.** Two control-shaped processes per child, with a protocol between them — the replica's shape preserved by splitting control in half. Rejected: it exists only to keep the S3 nameplate where Phase 5 put it.
- **C. A new control GenServer subsuming governor + MiniS3 state.** Same destination as A with a rewrite instead of a re-seat; the governor's measurement code is the proven part and should survive verbatim.

**Recommendation: A.** The governor's machinery is the child's control system already; the retrofit changes its allegiance and its name, and deletes the empty MiniS3.

### D2 — Limits: imposed quotas vs received policy

Today limits are the parent's: written into parent ETS at spawn, passed as spawn args, changeable by the parent's `scale_child/2` at will, enforced by termination.

- **A. Limits become the child's own policy envelope.** At spawn, the parent *grants* an envelope (workers / rate / memory bounds) which the child's embedded 5 holds as its founding policy; the embedded 3 enforces the envelope it is given by its own 5. `scale_child/2` becomes a **policy amendment**: the parent proposes, the child's 5 adopts it into the envelope (and the event is audit-recorded by the child). The parent's `validate_quotas` ceilings (100 workers / 2048 MB / 10 children) remain as constitutional bounds no grant may exceed.
- **B. Limits stay parent-owned; only the kill moves (D3-B alone).** Half a retrofit: the child would self-terminate over limits it does not hold. Rejected — self-governance over someone else's numbers is the drift with better manners.
- **C. No limits at all inside the child; the parent meters externally.** Rejected: removes the one enforcement the layer has proven (bar (b)) and contradicts the spec — control is *embedded* or it is not control.

**Recommendation: A.** This is the decision the whole retrofit turns on: an embedded 3 enforcing limits its own 5 holds is a viable unit; anything less is a replica with renamed parts.

### D3 — Termination authority

- **A. Parent keeps the kill (status quo).** The governor reports; the parent terminates. Rejected as the primary path: it is the drift's core mechanism.
- **B. The child terminates itself; the parent keeps an algedonic override.** Escalation ladder, all inside the child: violations 1–3 ⇒ the embedded 3 closes the admission gate (refuses new work — it can do this the moment D7 lands) and records each violation; 4th consecutive ⇒ the embedded 3 records `:child_terminated` (reason `:memory_quota`, as today) and stops the ChildVSM itself. The parent's `kill_child/1` survives as an **override for cause** (operator action, or the parent's S5 directing it), and every parent-exercised kill is audit-recorded as `:child_terminated` with `reason: :parent_override` — distinguishable from self-termination forever.
- **C. No termination anywhere; shedding only.** A child over its memory envelope that cannot be stopped is a node-level hazard, not autonomy. Rejected.

**Recommendation: B.** Self-termination on its own control's verdict is what "embeds its own 3" means when the unit cannot recover; the override keeps the parent able to act on a genuinely rogue unit without making termination a parental routine.

### D4 — The embedded 4: the honest scope

What signals exist in this codebase for a child's own intelligence function to consume? Verified inventory: the child's own subtree memory series (the governor already samples it — last value and violation count are state, :438–448); the admission window and refusal counts (MiniS2 state); Task.Supervisor active counts; the child's own audit slice (`Audit.Log.entries_between/2` is a public read, `audit/log.ex:112`); the child's telemetry (currently unconsumed, §2.3). What does **not** exist: any per-child episode/task outcome flow — no work is routed through the child (§2.8.2), so there are no outcomes to learn from, no environment to scan beyond the unit's own vital signs, and no consumer for a child's forecast.

- **A. Narrow real job: the child's own trend-and-report function.** Embedded 4 (`Recursive.ChildS4`) samples what its own 3 measures (memory trend, admission refusals, worker occupancy) and periodically records a **child health digest** to the audit log (`:child_digest`: trend direction, refusal rate, headroom) — the unit's read of *itself in its environment*, advisory only: it acts on nothing; its own 3 and 5 may read it (D5's envelope review; the digest is also what the parent reads instead of reaching in). It replaces the shell with a function whose inputs, outputs, and consumer are all named.
- **B. Route child work through the parent's S4 (Service/Router) so the child "has intelligence".** That is the parent's 4 serving the child — the opposite of embedding. Rejected.
- **C. Keep a labelled shell until a real task flow exists.** Honest, and the Phase 5 precedent — but the spec Jay adopted names 4 as embedded, and option A shows a real, if narrow, job exists today. Keeping the shell would leave the retrofit's most visible claim unbuilt.

**Recommendation: A**, with the narrowness stated in the moduledoc in the established style: this is self-observation and reporting, not prediction, not learning, not environment scanning beyond the unit's own signals — and the design names its revival condition (when work actually flows through children, D4 is revisited with real outcomes to consume).

### D5 — The embedded 5: from window to policy function

MiniS5 today relays the parent's active artifact and holds nothing. An embedded 5 is the child's **own policy function**: where the unit's identity and closure live — what this unit is for, what it may do, under what limits.

- **A. Two-layer policy: parent law, child bylaws.** Embedded 5 (`Recursive.ChildS5`) holds (i) the child's **envelope** — the granted limits of D2 and its purpose binding — as local policy state it owns, and (ii) the evaluation function: `evaluate/2` keeps the two-step active-version read of the parent's Pipeline (parent policy is law; promotion still moves the read; shadow still never served; no active version still fails closed) and returns it **joined with the envelope verdict** — a grant requires the parent's active artifact to permit *and* the action to sit inside the child's own envelope. The dead `parent_policies` state field is deleted; the envelope replaces it as state that is actually read.
- **B. Rename only: MiniS5 keeps relaying, now called "embedded".** Rejected in one line: a window renamed is the counterfeit-DP pattern this program has killed everywhere else.
- **C. A full local policy store with its own lifecycle** (child registers/promotes its own artifacts). Rejected: it forks Phase 3 governance, creates an unpromoted-local-policy hazard, and no consumer exists to justify it.

**Recommendation: A.** The child gains a policy function that is genuinely its own (it can refuse on its own envelope even when parent policy permits — that refusal *is* embedded 5 working) without seceding from the parent's policy authority.

### D6 — The fate of MiniS1

Under the spec the child unit **is** System 1; a "MiniS1" inside it is the category error the spec exists to correct.

- **A. Dissolve the name; keep the machinery.** The `Task.Supervisor` becomes a direct child of ChildVSM (its operational capacity), via-role `:task_sup` retained; the `:s1` role and the MiniS1 wrapper module are retired. `max_children` still enforces the worker bound — now read from the envelope via the embedded 3/5 rather than passed as a bare spawn arg.
- **B. Keep MiniS1 as a named component for shape symmetry.** Rejected: symmetry with a spec that explicitly has no embedded S1 is the drift persisting as nomenclature.

**Recommendation: A.**

### D7 — The fate of the MiniS2 rate seam

The seam's *name* claims coordination; its *mechanism* is admission control. The spec assigns coordination to the parent level and control to the child.

- **A. Delete the seam.** Loses bar (c)'s proven enforcement and the only admission instrument the embedded 3 would have. Rejected.
- **B. Reclassify the seam as the embedded 3's admission valve.** The sliding-window counter moves into (or under) ChildS3: `submit/2`'s replacement is an admission call the 3 answers from the envelope (`:ok | {:error, :rate_limited} | {:error, :gate_closed}` — the third shape is D3's escalation made visible). The window count remains a metrics source. Coordination *between* children (fairness across units, global admission) is named as parent-S2 work and a **non-goal** until a multi-child caller exists — the parent's real S2 Coordinator is an AMQP transport coordinator, and wiring child admissions synchronously through it would couple every child to the parent's bus for a problem nobody has yet.
- **C. Move rate governance up to the parent's S2 Coordinator.** Real S2 work in the abstract; rejected for this build — it makes every child admission a parent round-trip (centralization wearing the spec's vocabulary) and the Coordinator's seams are transport-shaped, not admission-shaped.

**Recommendation: B.**

### D8 — Supervision shape, naming, registry

- **A. Keep the shape, change the cast.** `Recursive.Supervisor`, the dedicated Registry, and the DynamicSupervisor are unchanged; ChildVSM stays `:one_for_all` (a child's systems live and die together — under the spec this is now *more* right, not less: the embedded 3/4/5 are organs of one unit). Roles become `:root | :s3 | :s4 | :s5 | :task_sup`; `:governor`, `:s1`, `:s2` are retired outright (no external users exist to break — §2.2). Modules: `Recursive.ChildS3` (ex-governor), `Recursive.ChildS4`, `Recursive.ChildS5`; MiniS1/MiniS2/MiniS3/MiniS4/MiniS5 modules are deleted. File stays `lib/cybernetic/vsm/recursive/supervisor.ex`; `application.ex` needs no change beyond its comment.
- **B. Split into per-module files.** Nicer hygiene; rejected for this build — the one-file shape is the file's established form (all 8 modules), and the reshape is already a large diff; file-splitting is a separable chore.

**Recommendation: A.** Residual noted, not fixed: a child that crashes out under `:one_for_all` can leave stale directory rows (§2.6) — the reshape keeps `kill_child`-path cleanup and names the wart in the moduledoc; a reaper is out of scope.

### D9 — The spawn API surface

- **A. Same signatures, new semantics.** `spawn_child(spec, limits)` keeps its shape for the one caller class that exists (tests, future operators); `limits` is reinterpreted as the **grant** that becomes the child's envelope (D2), and `spec` gains an optional `:policies` reading that finally means something — the policy ids the child's 5 binds to (the spawn doc's existing `:policies` option, :104, stops being a lie). `scale_child/2` becomes the policy-amendment path of D2. `list_children/0` reads the parent directory plus child-reported state. `get_child_metrics/1` keeps its fields, with `submissions_in_window` renamed to `admissions_in_window` (it now reads the embedded 3's window) and a new `digest` field carrying the embedded 4's last digest (nil until the first lands — real or absent, per the ledger rule).
- **B. New API (`spawn_unit/2` etc.).** Rejected: renaming the surface buys nothing and breaks the test-bar lineage for vocabulary.

**Recommendation: A.**

### D10 — The parent contract: what flows down, what flows up, what stops

- **Down (parent → child):** the spawn grant (envelope + policy bindings); policy amendments (`scale_child` path); parent policy artifacts, read by the child's 5 at evaluation time (unchanged mechanism); the algedonic override (D3-B).
- **Up (child → parent):** audit records (violations, self-termination, digests — the child *reports*; the parent's audit log remains the substrate); telemetry (the existing three events, plus digest emission — and this design notes the standing fact that the three existing events have **no consumer**; building one is not in this retrofit's scope, but the moduledoc must stop implying an audience); metrics on request (`get_child_metrics`).
- **Stops:** parent ETS no longer holds the child's operating limits (`:vsm_quotas` is deleted; `:vsm_children` shrinks to a directory: id, pid, purpose); the parent no longer terminates children as quota administration; the parent's S2/S3/S4 gain **no** new coupling to children (the parent's S3 does not absorb child control; the parent's S4 may read digests from the audit log like any other reader — no dedicated channel).

**Recommendation: adopt as stated.** This contract is the decentralization clause made concrete; every item in "Stops" is a drift mechanism removed, not a feature cut.

### D11 — Test bars for the reshape

Adopt the bar set in §5 as the build's acceptance criteria (reproduction-first where a bar replaces a behaviour: the new bars (b′) and (e) must fail against the shipped replica for the stated reason before the reshape lands).

### D12 — Migration shape

One build, one branch — priced in §6. The staged alternative (authority first, 4 later) is the fallback if the WC pass enlarges D4 or D5; the design's own judgement is that the pieces are too interlocked (envelope lives in 5, is enforced by 3, is reported by 4) to stage without an intermediate tree that is neither replica nor spec.

### D13 — Cross-family WC before v2

**Yes — recommended plainly.** Every design of this size in this program (Phases 1–5, mop-up, backlog, Q-27, the telemetry/L3/L4 slate designs) took a cross-family refutation pass before its v2, and the two that reshaped supervision semantics (Q-29, L3) were materially changed by it. This design reassigns termination authority and redefines three systems; it is exactly the class WC exists for. Seats must be genuinely different families from the (Claude-family) author, per Jay's 2026-11-24 ruling; disagreements preserved, not averaged.

---

## 5. Test bars for the reshape (D11)

The existing bars (a)–(d) are replaced, not extended — each new bar states what it replaces and why. Style follows the program's: every claim execution-proven, enforced/stored/labelled distinguished, no bar that passes against the wrong implementation.

- **Bar (a′) — shape.** *Replaces (a).* Spawn returns `{:ok, pid, child_id}`; the registered roles are exactly `:root | :s3 | :s4 | :s5 | :task_sup`, all alive; **no `:s1`, `:s2`, or `:governor` role is registered** (negative assertion — the replica's addressability must be *gone*, not merely unused); `list_children` contains the child; parent-override kill removes it. This bar fails against the shipped tree on the role set alone.
- **Bar (b′) — self-governance.** *Replaces (b).* A child driven past its granted memory envelope is terminated **by its own embedded 3**: the audit trail shows the violation ladder (≥4 `:quota_violation` entries recorded by the child), a `:child_terminated` entry with reason `:memory_quota` and **no** `:parent_override` marker, and — the decisive assertion — the termination occurs with the parent's `kill_child/1` never invoked (proven by the absence of the override record and by the child dying while a test-held trap on the parent API path stays silent, or an equivalent mechanism the builder defends). During violations 1–3 the admission gate is closed (`{:error, :gate_closed}`) while the child still lives. Sibling untouched, as before.
- **Bar (c′) — metrics and admission.** *Extends (c).* Metrics provenance unchanged (real sources, no random); `admissions_in_window` counts admissions through the embedded 3's valve; the valve refuses the (limit+1)-th admission inside the window with `{:error, :rate_limited}`; worker occupancy reads the unit's Task.Supervisor directly.
- **Bar (d′) — policy, two layers.** *Extends (d).* All of bar (d)'s pins survive (two-step read, promotion moves the read, shadow never served, no active version fails closed) **plus** the envelope leg: an evaluation the parent's active artifact would permit is **refused on the child's own envelope** when the action sits outside it, and the refusal names the envelope as its ground; a `scale_child` amendment adopted by the child's 5 widens the envelope and the same evaluation then grants — with the amendment visible in the audit log as a child-recorded event.
- **Bar (e) — the digest is real.** The embedded 4 emits a `:child_digest` audit record on its cadence containing measured values (memory trend over its own samples, admission refusals in window, worker occupancy) that match the child's independently-read metrics at the same moment; with the child idle and inside its envelope, the digest reports headroom, not violations. A digest field in `get_child_metrics` is nil before the first digest and equals the last recorded digest after — never a fabricated value.
- **Bar (f) — the ledger bar.** The reshaped file's moduledoc keeps the enforced/measured/absent ledger, and a grep-bar pins the absences: no module named `MiniS*` exists in the tree; no `:vsm_quotas` table is created; `cpu_share` remains absent. What the ledger claims, the bars above prove; what no bar proves, the ledger must call labelled or absent.
- **Bar (g) — boot.** BOOT_OK soak on the merged tree, with the Recursive.Supervisor a live root child and a spawn→digest→self-govern cycle executable against the booted tree (the Q-29-style tree check, applied here).

---

## 6. Migration shape and price (D12)

**One branch, one build, one merge on Jay's tap** — `refactor/recursion-embeds-345` (name indicative; the builder's call under the program's branch conventions).

**What changes:**
- `lib/cybernetic/vsm/recursive/supervisor.ex` — the only lib file. Effectively a rewrite of the child half: governor re-seated as ChildS3 with the admission valve and the self-termination ladder (~the existing 170 governor lines, mostly carried); ChildS4 new (~80–120 lines); ChildS5 gains the envelope (~40 changed lines); MiniS1/S2/S3/S4/S5 deleted (~200 lines out); `Recursive.Supervisor` API semantics per D9 with the ETS shrink (~40 changed lines). Net estimate: **350–500 changed lines in a 755-line file.**
- `lib/cybernetic/application.ex` — comment only (the M6 comment at :209–215 gains one sentence recording the reshape); no structural change.
- `test/cybernetic/vsm/recursive/recursive_vsm_test.exs` — bars (a)–(d) rewritten to (a′)–(g); estimate 300–380 lines.
- Moduledoc honesty ledger rewritten in place (part of the lib diff).

**What breaks:** nothing in production — §2.2 is the proof (no production callers of any surface being renamed, retired, or re-semanticked). The only consumers of the old shape are the old tests, replaced in the same build. The via-role retirements (`:s1`, `:s2`, `:governor`) break no external address because no external address exists.

**What does not change:** the Registry/DynamicSupervisor substrate; child ids; the audit log and its two existing record types (payload-compatible, plus the `:parent_override` reason value and the new `:child_digest` type); the Pipeline and everything Phase 3 built; the parent's S1–S5; depth-1 structural limit (a child still exposes no spawn API — under the spec this is now a *stated consequence*, not an apology: the unit's viability is inward, and recursion depth is a separate future ruling if it is ever wanted).

**Sequencing inside the program:** Q-46 is a program-close survivor — it finishes before Q-43 executes, and #86 does not close until it merges. It does not block the six-merge sequence currently in flight (disjoint files: nothing in that sequence touches `vsm/recursive/` or the recursive test file — verified at census time by tree identity).

---

## 7. Phase 5's rulings under the reshape

- **D9 (spawn via Registry via-tuples, no minted atoms)** — survives verbatim; it is substrate, not shape.
- **D10 (subtree measurement, consecutive counting, kill on the 4th, `cpu_share` struck)** — the *measurement and counting* survive verbatim inside ChildS3; the *kill's ownership* is exactly what D3 of this design reverses (Phase 5's D10 put the trigger in the governor's hands acting for the parent; the adopted spec puts it in the child's own control acting for the child — same code path, different principal, plus the gate-closing ladder the replica never had). **`cpu_share` stays struck** — the reshape does not resurrect a stored-never-enforced quota; if anything the spec strengthens the strike (an embedded 3 that claims a control it cannot exercise is the counterfeit pattern again).
- **D11 (depth 1; MiniS5 two-step read, fail-closed; MiniS3 witnessing in the governor path; MiniS4 labelled placeholder)** — depth 1 survives. The two-step read and fail-closed survive and become one leg of D5's two-layer evaluation. The MiniS3-witnessing clause is **discharged by absorption**: witnessing now lives in the child's 3 and 4, which is where §5.3 always said the events were seen. The MiniS4-placeholder clause is **superseded by D4**: the placeholder is replaced by the narrow real job, with its limits labelled in the moduledoc — the honesty §5.3 demanded is preserved by the label moving, not by the shell staying.
- **D12 (governor metrics are real or absent)** — survives and extends: bar (e) holds the new digest to the same rule.
- **Mop-up M6 (BOOT the Recursive Supervisor)** — survives; the reshaped supervisor boots in the same place (bar (g)).
- **BeliefSet / Zombie Detector (Phase 5 D1–D8)** — untouched; they were Cluster 3 siblings, not part of the child anatomy. (Census note: children are not registered with the Zombie Detector today and this design does not propose registering them — a self-governing child's own 3/4 are its zombie detection at this scale; named here so the absence is a decision, not an oversight.)

---

## 8. What this design does not do

- **No build, no WC, no v2** — this is the census/design stage. D13 recommends the cross-family WC next, on Jay's tap.
- **No depth-2 recursion.** The spec's "fully recursive" is honoured as decentralization of authority at depth 1; whether a child unit may itself contain units is a separate ruling this design deliberately does not smuggle in.
- **No work-routing.** The child's seams still do not route real work to its Task.Supervisor (census §2.8.2); the admission valve governs admission *calls*, exactly as the old seam did, and the moduledoc must say so. Giving children real work is a consumer-side project that does not exist yet — when it arrives, D4's revival condition and D7's parent-S2 non-goal are the two places it will reopen this design.
- **No telemetry consumer.** The three recursive telemetry events remain unconsumed (§2.3); the reshape adds digest records to the audit log (which has readers) rather than to telemetry (which, here, does not).

*Census and design prepared 2026-12-03 for Q-46 (`amcp-8opz`). All code claims verified at main `6279a25` (recursive/ and application.ex tree-identical at the in-flight merge sequence's head when read).*
