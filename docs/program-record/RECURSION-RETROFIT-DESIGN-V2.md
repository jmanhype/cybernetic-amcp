# Recursion Retrofit — Design V2 (Q-46)

**Queue item:** Q-46 (`amcp-8opz`), `gov:open`. **Status:** design v2 — no build is authorized by this document; the build is the next stage, under the same delegated authority recorded below.

**Supersedes:** `RECURSION-RETROFIT-DESIGN.md` (v1, md5 `b970104a95ca4c867bd36551b2b889c6`). V1's census stands as corrected in §2 of this document; v1's design spine does not — the WC pass refuted it as a spec-fidelity claim, and this v2 is a redesign of the authority mechanisms, not a revision of v1's prose.

**Authority:** Jay's delegated decision authority, 2026-12-03 03:10 CT (via Operations relay): Cosmo makes all program decisions for this item. Under that authority the 11 WC gates are **adopted in full** and this v2 is commissioned **without a tap**. The rulings this design serves remain Jay's own (2026-12-03, ~03:07–03:08 CT): (1) the recursion spec is adopted — *"System one embeds its own sub systems 3 4 5"*; (2) retrofit AMCP to it.

**WC record:** `RECURSION-RETROFIT-DESIGN-WC-REVIEW.md` — Codex seat (OpenAI, cross-family; the design authors are Claude-family), clean run, no substitution; raw output `wc-q46-probes/codex-raw-output.txt`. Verified tallies after local re-checking: census 10 SURVIVES / 5 WEAKENED / 1 REFUTED; decisions 1 SURVIVES / 5 WEAKENED / 7 REFUTED; bars 0 SURVIVES / 4 WEAKENED / 3 REFUTED; D12 price REFUTED; spec fidelity REFUTED. Gates G1–G11 are folded into this v2 as binding; §3 is organized by them.

**Base:** census base main `6279a25`. Main has since advanced to `dd0cb53` (Q-36 merged; the remainder of the six-merge sequence does not touch this subtree). The recursive subtree is **tree-identical** between `6279a25` and `dd0cb53`, re-verified for this v2: `lib/cybernetic/vsm/recursive/supervisor.ex` blob `f1a9ce9f`, `lib/cybernetic/application.ex` blob `b32a02ec`, at both commits. All file:line citations are to `supervisor.ex` at that blob unless another file is named. Read via `git show`/`git grep` at the named commits; nothing was switched in the shared clone.

**The one-sentence difference from v1:** v1 reassigned *ownership in prose*; v2 specifies, for every authority the child is said to hold, the mechanism that exercises it, the seam that enforces it, the refusal it can actually issue, and the instrumented test that proves it — and where no mechanism exists, v2 strikes the claim instead of renaming it. The largest strike is D4: **the embedded 4 is spec-unmet in this build** (§3.7, §7).

---

## 1. Authority-and-enforcement matrix

Every row names the decision-maker, who can refuse and on what criteria, the exact code seam that enforces the outcome, and the bar that proves it. A claim from v1 that cannot fill its row is struck; the struck claims are listed at the end of this section.

| Act | Decision-maker | Who can refuse, and on what criteria | Enforcing boundary (the seam) | Proving bar |
|---|---|---|---|---|
| **Grant** (spawn: envelope + purpose binding + policy bindings) | Parent proposes (spawn caller); **child's S5 accepts** | ChildS5 refuses a grant that exceeds a constitutional ceiling, is non-positive or wrong-typed in any bound (incl. `rate_limit` — closing census C12's gap), or carries no purpose binding: `spawn_child/2` returns `{:error, :grant_refused, reason}` and no child starts. Lifecycle refuses at the live-child ceiling (serialized count, §3.2) | `ChildS5` grant validation inside the spawn path, before the ChildVSM is started; `Recursive.Lifecycle` admission count | (a′), (h) |
| **Amendment — widening** (parent proposes larger bounds) | Parent proposes via `scale_child/2`; **child's S5 adopts or refuses** | ChildS5 refuses: any bound above ceiling → `:exceeds_ceiling`; child in terminating state → `:child_terminating`. Refusal is a returned verdict, the envelope is unchanged, and the refusal is audit-recorded by the child | Synchronous `scale_child/2` → `ChildS5 {:amend, bounds}` call; S5 is the envelope's single writer; on adoption S5 pushes operative bounds to ChildS3 by call and ChildS3 acks before the reply is sent | (d′) |
| **Amendment — tightening by parent** (smaller bounds) | Parent proposes; **child's S5 adopts or refuses** | ChildS5 refuses a memory bound below the child's *current measured subtree usage* → `:below_current_usage` (a lethal amendment the child need not accept). Other tightenings adopt; a worker bound reduced below occupancy takes effect as admission refusal, never as task kills (§3.5) | Same seam as widening; the usage figure is ChildS3's latest corrected measurement (§3.4) | (c′), (d′) |
| **Local tightening** (child narrows its own envelope) | **Child's S5 alone** | Nobody — this is the child's own authority, exercisable without parent approval, bounded above by its grant (it may only narrow). Audit-recorded by the child | `ChildS5.tighten/2`, applied through the same S5→S3 operative-bounds push as an adopted amendment | (d′) |
| **Admission of work** | **Child's S3** (the valve) | ChildS3 refuses: gate closed (violation ladder, §3.6) → `{:error, :gate_closed}`; window exhausted → `{:error, :rate_limited}`; live occupancy at the operative worker bound → `{:error, :worker_limit}`; ChildS5 authorization denied → the denial is returned verbatim (row below) | `ChildS3.admit/2` is the **only** in-tree path that starts work in a child: authorize (S5 call) → valve checks → task start, all inside ChildS3. The `:task_sup` via-name is retired; the Task.Supervisor is reached by pid through the ChildVSM root, not by a registered name (§3.5) | (c′), (d′), (f) |
| **Policy decision** (may this unit do this action) | **Child's S5**, joining two legs | Parent leg: `Pipeline.evaluate/3` on the child's bound policy returns `:deny` → denied as `:parent_policy`; `{:error, _}` (incl. `:policy_not_found` for a bound policy with no active version) → denied as `:policy_error`, fail-closed. Envelope leg: action outside the operative envelope → denied as `:envelope`. Grant requires **both** legs to allow; no bound policy ⇒ envelope leg only, and the decision is recorded as `:envelope_only` | `ChildS5.authorize/2` (§3.3), called by ChildS3 inside `admit/2` **before** any task start; a denial means no task exists — proven by occupancy, not by the evaluator's say-so | (d′) |
| **Self-termination** (child ends itself on its own 3's verdict) | **Child's S3** (4th consecutive violation of the corrected measurement) | The parent cannot veto a self-stop already requested; a concurrent parent request loses and is recorded as the conflict loser (§3.6) | ChildS3 sends an asynchronous `{:self_stop, child_id, :memory_quota}` to `Recursive.Lifecycle` and **never blocks on the tree's death** — no synchronous call into any supervisor from inside the tree. Lifecycle (outside the tree) executes `DynamicSupervisor.terminate_child/2`, deletes the directory row, and writes the post-death confirmation record | (b′) |
| **Parent override termination** | Parent (operator, or parent's S5 directive) | Causes are **enumerated**: `:operator_kill`, `:policy_directive`. There is no quota-driven parent kill path after this build — the governor's kill is deleted, so routine parental termination is removed by construction, not by policy. A child already terminating wins; the override is recorded as the conflict loser | `kill_child/1` (defaults to `:operator_kill`) / `kill_child/2` with explicit cause, routed through the same Lifecycle termination path as self-stop; first request to Lifecycle wins, serialized in Lifecycle | (b2) |
| **Directory cleanup** (every death path) | **Lifecycle**, as the directory's single writer | — | Lifecycle monitors every ChildVSM root pid. Self-stop, override, operator kill, and abnormal crash all end the same way: monitor DOWN (or the completed termination call) → row deleted → outcome recorded (`:child_terminated_confirmed` / `:child_died`). No cleanup code runs inside the dying tree | (b′), (b2), (h) |

**V1 claims struck because no row could be filled for them:**

1. **The digest as embedded 4** (v1 D4) — no consumer, no decision; struck, §3.7.
2. **The envelope as authority by storage location** (v1 D2) — replaced by the refusal/amendment/tightening mechanisms above.
3. **(b′)'s proof by absence of a `:parent_override` audit record** — unsound over a fire-and-forget cast; replaced by instrumented call observation (§5).
4. **"Present-tense" as a linearizable read** (census C13) — restated as per-read present-tense, §2.
5. **"Measurement survives verbatim" from Phase 5 D10** (v1 §7) — false; corrected, §2 (G11).
6. **"A governor-killed child is cleaned by the kill path itself"** (v1 §2.6) — false as a guarantee; corrected, §2 (G11), and cleanup is re-mechanized in §3.6.
7. **V1's price** (§6 of v1) — withdrawn; repriced in §6 of this v2 (G10).

---

## 2. Census corrections (G11, G9) — the record, corrected

V2's census is v1's census **as corrected here**. These corrections supersede v1 §2.4, §2.6, and §7 on the points named.

### 2.1 C4 corrected (G11): the governor's measurement double-counts

V1 §2.4 said the governor "sums `Process.info(:memory)`" over the child's subtree. It does not. `subtree_pids/1` (supervisor.ex :551–569) reduces `Supervisor.which_children/1` into `{direct, supervisors}` — a `:supervisor`-type child is placed in **both** lists — and then returns:

```elixir
[pid] ++ direct ++ Enum.flat_map(supervisors, &subtree_pids/1)
```

The recursive call's own result begins with that same supervisor's pid (`[pid] ++ …`). **Every nested supervisor in the tree is therefore counted twice** — once as a member of `direct`, once as the head of its recursive result. A child's tree always contains nested supervisors (the Task.Supervisor under the unit root; today also MiniS1's supervisor), so bar (b)'s enforcement has always fired on an inflated number, and the inflation grows with tree depth. Consequences carried into this v2:

- **Phase 5 D10's measurement does NOT survive verbatim** into ChildS3. V1 §7's claim to the contrary is struck. The measurement is *corrected* in this build (§3.4); consecutive counting and the 4-violation ladder survive, the quantity they count over changes.
- Any historical reading of bar (b)'s numbers (32 MB envelope in the test) was a reading of the inflated figure. The test's *behavioural* pins (termination happens, sibling untouched) stand; its quantitative meaning does not.

### 2.2 C14 corrected (G11): governor-path ETS cleanup is racy, not assured

V1 §2.6 stated that a child dying by governor-kill "is cleaned by the kill path itself." As a guarantee, that is refuted by the code's own shape. `kill_child/1` (:152–168) deletes the `:vsm_children` / `:vsm_quotas` rows only **after** `DynamicSupervisor.terminate_child/2` returns. The governor invokes `kill_child/1` from *inside the tree being terminated*, wrapped in `catch :exit` precisely because — per the code's own comment at :499–501 — "the call may exit mid-flight." If the exit lands before the `:ets.delete` lines execute, the rows are stale and nothing ever removes them. Cleanup on the governor path is **racy, not assured**. This v2 does not patch the race; it removes the shape — cleanup moves to a process outside the tree that survives every death (§3.6).

### 2.3 C12 sharpened: the "constitutional bounds" are thinner than v1 said

`validate_quotas/1` (:284) checks exactly three things: `workers > 100`, `memory_mb > 2048`, and `:ets.info(:vsm_children, :size) >= 10`. It does **not** validate `rate_limit`, positivity, or types — a grant with `rate_limit: -5` or `memory_mb: "a lot"` passes parent validation today. Two further defects: because `scale_child/2` runs the same validation, **scaling any child fails with `:max_children_reached` once 10 children exist** (the child counts itself); and the size read precedes the insert in `spawn_child/2`, so concurrent spawns race the ceiling. V2 closes all three: child-side grant validation covers every bound (§3.1), the amendment path does not consult the spawn ceiling (§3.2), and the ceiling count is serialized inside Lifecycle (§3.6).

### 2.4 C9 / C13 restated

- **C9:** MiniS5's "fail-closed" is a property of a *read* (no active version ⇒ an error tuple), not of any governed action — nothing in the file consumes the result to permit or deny anything. V2's policy decision is a new function (§3.3); the old read is demoted to an inspection read and the "fail-closed" phrase is not used of it again.
- **C13:** the two-step read (`get_active_version/1` then `get_artifact/2`, two separate calls inside one `handle_call`) is present-tense **per read**, not linearizable: a promotion landing between the steps returns the formerly active artifact. V2 states it that way and does not build on the stronger claim. (The authorization path in §3.3 uses `Pipeline.evaluate/3`, a single ETS-resident evaluation of the active version, and does not inherit the two-step race for its decision.)

### 2.5 Caller evidence, on the record (G9)

The no-migration-needed claim carries its proof here, with its limits stated.

Commands run at main `dd0cb53` (identical result at `6279a25`; the subtree is tree-identical):

```
$ git grep -n "get_child_metrics\|spawn_child\|Recursive\.Supervisor\|Recursive\.Registry" main -- lib/ | grep -v "vsm/recursive/supervisor.ex"
main:lib/cybernetic/application.ex:216:               {Cybernetic.VSM.Recursive.Supervisor, []},

$ git grep -n "Recursive" main -- lib/cybernetic/intelligence/ lib/cybernetic/health/ lib/cybernetic/vsm/system4/
(no hits)
```

So: the only reference to the recursive subtree in `lib/` outside its own file is the boot line. Every API surface this build renames, retires, or re-semanticks has **zero in-tree production callers**; its callers are the tests in `test/cybernetic/vsm/recursive/recursive_vsm_test.exs`.

**The limit of that evidence, stated plainly:** a source grep cannot exclude dynamic invocation (`apply/3` on a computed module, string-driven dispatch) or consumers outside this repository of the booted supervisor's public API. The booted supervisor and its API are observable behaviour even with zero in-tree callers. The claim v2 therefore makes is the scoped one: **no in-tree production behaviour migrates**; the API-shape decisions in D9 are made under the recorded caveat that an external consumer, if one exists, is not visible to this census.

### 2.6 Gate 7 evidence: the consumer search

Searched for any existing decision that takes a per-child signal as input — the thing an embedded 4's output would have to feed:

- The child API's callers: none in production (§2.5) — so no decision anywhere consumes `get_child_metrics/1`, the governor's samples, or any child-produced value.
- The audit log's readers in `lib/` are the parent's own organs over the **whole** log: System3's ControlSupervisor audit cycle (`control_supervisor.ex:1161`, `:1179` — `entries_between/2` + `verify_chain/0`) and System5's ReviewCycle. Neither takes a per-child signal as a decision input for or about that child.
- `lib/cybernetic/intelligence/`, `lib/cybernetic/health/`, and `lib/cybernetic/vsm/system4/` contain **zero** references to the recursive subtree (grep above). The parent's S4 (Service/Router) routes the parent's episodes; children are not registered with the Zombie Detector (v1 census §7 note, re-verified by the same grep: no reference in `intelligence/`).
- No work flows through children (v1 §2.8.2, unrebutted), so no per-child outcome stream exists for an intelligence function to consume even in principle.

Conclusion in §3.7.

---

## 3. The contracts — mechanisms, gate by gate

### 3.1 The grant (G1)

A spawn grant is `%{purpose: term, policies: [policy_id], limits: %{workers: pos_integer, rate_limit: pos_integer, memory_mb: pos_integer}}`.

- **Parent-side validation** (`validate_quotas/1`, corrected): every bound is type- and positivity-checked, `rate_limit` included; ceilings remain `workers ≤ 100`, `memory_mb ≤ 2048`; the child-count ceiling is **not** checked here (it moves to Lifecycle, §3.6, where it can be serialized).
- **Child-side validation**: the grant is validated again by the child's own S5 at start, against the same ceilings and shape rules. A grant the parent's validation let through (a future parent-side bug, a direct ChildVSM start) is refused by the child itself: the ChildVSM fails to start and `spawn_child/2` surfaces `{:error, :grant_refused, reason}`. The child's refusal right over its own founding terms is the first piece of authority that is mechanized rather than asserted.
- **Purpose is required.** A grant with no `:purpose` is refused (`:purpose_required`). The purpose is stored in the directory row and in ChildS5's state — it is the unit's binding answer to "what is this unit for," and it is the `resource` identity in every policy evaluation (§3.3).

### 3.2 The amendment protocol (G1)

`scale_child(child_id, new_bounds)` becomes a synchronous, verdict-carrying protocol:

1. The API resolves the child's S5 and issues `GenServer.call(s5, {:amend, new_bounds})`.
2. ChildS5 decides, in order: any bound above ceiling → `{:refuse, :exceeds_ceiling}`; memory bound below ChildS3's latest measured usage → `{:refuse, :below_current_usage}`; child terminating (S5 has been told, or the directory shows it) → `{:refuse, :child_terminating}`; otherwise `{:adopt, envelope'}`.
3. On adoption, ChildS5 **pushes the operative bounds to ChildS3** (`GenServer.call(s3, {:set_bounds, bounds'})`) and replies only after ChildS3 acks. The reply to the parent is `{:ok, envelope'}` — so a successful `scale_child` means the new bounds are *in force*, not merely stored.
4. On refusal, the reply is `{:error, :amendment_refused, reason}`, the envelope is byte-identical to before, and ChildS5 audit-records the refusal (`:amendment_refused`, with the proposed bounds and the reason). Adoptions are recorded likewise (`:amendment_adopted`).
5. The amendment path never consults the spawn ceiling — the C12 scale-at-10-children bug is closed by construction.
6. An amendment racing a self-stop is serialized by Lifecycle (§3.6): whichever reaches Lifecycle's termination path first wins; an amendment that arrives after termination began is answered `{:error, :child_terminating}` by the directory check, and the conflict is observable in the records (the losing act is recorded, not silently dropped).

**Local tightening** rides the same rails without the parent: `ChildS5.tighten/2` narrows any bound (never widens past the grant), pushes to ChildS3 with the same ack discipline, and audit-records `:envelope_tightened`. This is authority the child exercises alone — small, real, and barred in (d′).

### 3.3 Action and policy semantics (G2)

The governed action in a child is **work admission** — the only action that exists. The schema is the Pipeline's own evaluation contract, not a new invention:

- **Action representation.** An admission request carries an opaque `work_ref` (the caller's term for the work). ChildS5 builds a `Cybernetic.Intelligence.Policy.Runtime.eval_context()`:
  - `action: :admit_work`
  - `resource: %{child_id: child_id, purpose: purpose}`
  - `environment: %{}` (the child asserts nothing about its environment it cannot know)
  - `context: %{principal: "vsm_child:" <> child_id, authenticated: false, source: :recursive_child}` — the honest fill: an internal, unauthenticated caller. A parent policy that conditions on authenticated principals will deny children; that is fail-closed working as designed, not a defect, and the build must not "fix" it by claiming an identity the child does not have. **Stop-condition:** if the builder finds the Runtime's context contract cannot be filled honestly in this shape, the build stops on that seam and reports, rather than fabricating context fields.
- **Parent leg.** For each bound policy id, `Pipeline.evaluate(policy_id, eval_context)` — a single ETS-resident evaluation of the **active** version, returning `:allow | :deny | {:error, term}` (runtime.ex:44), default-deny inside the Runtime (`evaluate_rules([], _) → :deny`, runtime.ex:118). `:deny` → the decision is `{:deny, :parent_policy}`. `{:error, _}` — including `{:error, :policy_not_found}` for a bound policy with no active version (pipeline.ex, `evaluate/3` doc) → `{:deny, :policy_error, reason}`. Multiple bound policies: any deny denies (the Runtime's own `evaluate_all` discipline).
- **Envelope leg.** ChildS5 checks the action against the operative envelope: admitting must not breach the worker bound (occupancy read from ChildS3), the rate window, or memory headroom (latest measured usage vs the memory bound). Breach → `{:deny, :envelope, bound}`.
- **Join.** `:allow` requires both legs. No bound policies ⇒ the parent leg is vacuous and the decision is the envelope leg's, recorded with `basis: :envelope_only` so a reader can always tell whether parent law was consulted.
- **Missing-policy behaviour, stated once:** bound-but-no-active-version is a **deny** (`:policy_error`); unbound is an envelope-only decision, never an implicit parent allow.
- **Enforcement boundary.** `ChildS5.authorize/2` is only ever called from inside `ChildS3.admit/2`, before the task start (§3.5). A denial is returned to the admission caller and **no task is started** — the boundary is the admission seam itself, and bar (d′) proves enforcement by occupancy (no new task exists after a denial), not by trusting the evaluator.
- **The old read, demoted.** MiniS5's `evaluate/2` (artifact fetch) survives as `ChildS5.read_active/1` — an *inspection* read returning the active artifact envelope, present-tense per read (§2.4). It decides nothing, and neither its docs nor the ledger may call it fail-closed.

### 3.4 Measurement, corrected (G5)

`subtree_pids/1` is rewritten to accumulate a **set**:

```elixir
defp subtree_pids(root), do: walk(root, MapSet.new()) |> MapSet.to_list()
# walk adds each pid once; supervisor children are recursed into,
# never also added as plain members.
```

- **Coverage, defined:** every process reachable by recursive `Supervisor.which_children/1` from the ChildVSM root at the sample instant — the unit root, ChildS3, ChildS5, the Task.Supervisor, and all tasks under it. Processes a task spawns *unlinked* are outside the supervision tree and outside coverage; that is a stated limit of the measurement, recorded in the ledger.
- **Sampling semantics:** a point-in-time sum of `Process.info(pid, :memory)` over the unique set at each check tick; a pid that dies mid-walk contributes 0 (the existing `nil → skip` behaviour). Consecutive-violation counting and the reset-on-clean-sample are unchanged — over the corrected quantity.
- **The claim, scoped to the mechanism:** the child's memory envelope is enforced against *the supervision subtree's* memory, counted once per process. Bar (e′) proves the accounting against an independently computed set.

### 3.5 The admission valve and the worker bound (G3, G6)

**The worker bound, mechanized (G6).** `Task.Supervisor`'s `max_children` is init-fixed — no API changes it on a running supervisor, and v1's envelope silently assumed one. V2 therefore moves the operative bound out of the supervisor:

- The Task.Supervisor is started with `max_children` set to the **constitutional ceiling** (100). That is a backstop, not the operative bound, and the ledger says so.
- The **operative** worker bound lives in ChildS3 and is enforced at admission against **live occupancy**: `admit/2` reads the Task.Supervisor's active count and refuses with `{:error, :worker_limit}` when `active >= operative_bound`. An adopted amendment updates ChildS3's operative number through the §3.2 push — effective immediately, no restart, ChildS3's pid unchanged across the amendment (bar (c′) asserts exactly that).
- **Reduction below occupancy:** no running task is killed, ever, by an amendment. Admissions refuse until occupancy drains below the bound, then resume. Metrics expose `bound` and `active` side by side so the state is observable, not inferred.

**The valve's honesty (G3).** V1's seam could be bypassed by construction (the bar-(b) test itself starts tasks through the `:task_sup` via-name). V2 closes the in-tree bypass and scopes the claim to what is mechanized:

1. **Sole in-tree entry.** The only code in `lib/` that starts a task on a child's Task.Supervisor is ChildS3's own start helper, called only from `admit/2` after authorization and valve checks. Bar (f) greps for it.
2. **The name is retired.** The `:task_sup` role is **not registered** in the child's Registry entries. ChildS3 and the metrics path reach the Task.Supervisor **by pid**, resolved through the ChildVSM root's `which_children` (the root keeps its `:root` via-name; the governor already receives `root_pid` today, :440). There is no registered name by which another part of the tree can address a child's task supervisor.
3. **Bypass consequences are measured anyway.** The memory envelope (§3.4) covers *every* process in the subtree regardless of how it got there. Work started around the valve still counts against the child's memory, still climbs the violation ladder, and can still end the child. The valve governs admission; the measurement governs existence.
4. **The stated limit.** Inside one BEAM VM there is no capability security: a process determined to discover a child pid (via the DynamicSupervisor's `which_children`) can call it. V2's claim is therefore exactly: *no named or supported path around the valve exists in the tree, and the resource consequences of any bypass are measured and enforced.* The word "control" is claimed for admission-through-the-API and for memory — the two things mechanized — and for nothing else.

### 3.6 Self-stop and the Lifecycle (G4)

The deadlock v1 concealed: a process inside the ChildVSM tree synchronously stopping the ChildVSM waits for a shutdown that waits for it. V2's protocol never does that.

**New module: `Cybernetic.VSM.Recursive.Lifecycle`** — a GenServer started by `Recursive.Supervisor` alongside the Registry and the DynamicSupervisor. It is outside every child's tree and survives every child death. It is the **single writer** of the `:vsm_children` directory; the `:vsm_quotas` table is deleted outright (limits live in the child now; the parent keeps no copy).

- **Spawn handshake.** `spawn_child/2`: parent-side validation → `Lifecycle.admit_spawn()` (a call; Lifecycle counts live registrations and answers `:ok | {:error, :max_children_reached}` — the ceiling check and the count are inside one process, closing the C12 race) → start the ChildVSM under the DynamicSupervisor (child-side grant validation runs here; on refusal the start fails) → `Lifecycle.register(child_id, root_pid, purpose)` (a call: inserts the row, `Process.monitor(root_pid)`). If the start fails, `spawn_child` calls `Lifecycle.release(child_id)` and returns the error. *Named residual:* a crash of the *caller* between `admit_spawn` and `register` can leak one ceiling slot until Lifecycle restarts; bounded, disclosed, and reconciled by Lifecycle's monitor sweep (a row whose pid is dead is dropped on the next DOWN or on register of the same id).
- **Self-stop.** On the 4th consecutive violation ChildS3: (a) keeps the gate closed; (b) audit-records its *intent* (`:child_terminated`, reason `:memory_quota` — labelled best-effort, §3.8); (c) sends `Lifecycle` a **cast**, `{:self_stop, child_id, :memory_quota}`, and returns to its loop. It makes no synchronous call into any supervisor. Lifecycle handles the cast by calling `DynamicSupervisor.terminate_child(Recursive.DynamicSup, root_pid)` **synchronously from outside the tree** — the call completes because Lifecycle is not inside what is being terminated — then deletes the directory row, then audit-records `:child_terminated_confirmed` with `cause: :self_stop`. The load-bearing record is written by a survivor, after the death, not by the dying tree before it. Lifecycle's monitor on the root pid cross-checks: the DOWN arrives with the termination Lifecycle itself performed, and is reconciled silently.
- **Override.** `kill_child/1` (cause `:operator_kill`) and `kill_child/2` (explicit cause, `:operator_kill | :policy_directive`) route through Lifecycle's identical path; the confirmation record carries the cause. **First request wins:** Lifecycle serializes self-stop and override; the loser is answered/recorded as a termination conflict (`:termination_conflict` with winner and loser named) — the conflict outcome is observable, per G1, not a silent no-op.
- **Crash path.** A monitor DOWN that Lifecycle did not initiate (abnormal child death) → row deleted, `:child_died` recorded with the DOWN reason. **Every** death path — self-stop, override, operator kill, crash — ends with the directory row gone, proven path by path in bars (b′), (b2), (h).
- **Gate reopening, specified** (v1 left it open): the gate closes at the **1st** consecutive violation; it reopens at the **first clean sample** (the same sample that resets the violation counter to 0). Gate state is part of ChildS3's metrics, so reopening is observable, and bar (b′) asserts both transitions.

### 3.7 The embedded 4 — SPEC-UNMET (G7)

The gate's fork: give embedded 4 a concrete intelligence output with a **required consumer**, or mark intelligence absent. The evidence is in §2.6: there is no consumer — no production caller of any child surface, no decision anywhere that takes a per-child signal as input, no outcome stream (no work flows through children at all), and the parent's S4 consumes no child signal. The only candidate the codebase offers is the v1 digest, which the seat correctly named measurement-and-reporting; inventing a consumer inside the same build to justify the nameplate would be the replica's habit in its purest form — a shape kept because the spec has a slot for it.

**V2 therefore declares: the embedded 4 is ABSENT, and the adopted spec is NOT fully met by this build.** Concretely:

- No `ChildS4` module is built; no `:s4` role is registered; bar (a′) asserts the absence.
- The honesty ledger records embedded 4 as **absent / spec-unmet**, with the reason (no consumer, no outcome flow) and the revival condition: when work actually flows through children and a per-child outcome stream exists, a later design gives 4 its job — the first candidate, named now so the revival has a target, is forecasting envelope breach from the child's own trend *for a named consumer that must act on the forecast* (ChildS3's gate posture or ChildS5's amendment posture). Until a consumer exists that is **required** to act, a trend series ChildS3 keeps for its ladder remains what it is: a control input, named as control.
- The build scope is what is mechanizable and proven in §3.1–3.6: authority, enforcement, the valve, self-stop, measurement. This section is the design's refusal to repeat the drift it was commissioned to fix: a labelled shell named S4 was the original sin's smallest instance.

### 3.8 Reporting durability (G10 of the contract, from WC D10)

`Audit.Log.record/2` is a fire-and-forget cast (log.ex :97–104): it returns `:ok` even when the log process is not running. V2's contract acknowledges this in its shapes:

- Child-written records (`:quota_violation`, `:amendment_refused`, `:amendment_adopted`, `:envelope_tightened`, the self-stop *intent*) are **witnessing, not proof** — best-effort by construction, and no bar in §5 rests a negative claim on their absence.
- The records the program's claims rest on — termination confirmations — are written by **Lifecycle**, a survivor process, after the death it executed or observed (§3.6).
- Presence claims in bars are made sound by reading through the synchronous path (`Audit.Log.entries_between/2` is a `GenServer.call`, log.ex :112) with a bounded poll — a cast-written record that *appears* is proof it was written; a record that never appears proves nothing, and no bar asks it to.

---

## 4. Decisions D1–D13, carried forward

Flags are against v1's recommendations. **Changed: D1, D2, D3, D5, D6, D7, D8, D9, D10, D11, D12. Reversed: D4. Unchanged: D13.**

### D1 — The embedded 3: identity and seat — **CHANGED**

V1's re-seat stands (the governor's machinery becomes `Recursive.ChildS3`; MiniS3 is deleted — one control function, not a governor plus an empty box). What changes is everything the re-seat was claimed to mean: the measurement ChildS3 inherits is **corrected** (§3.4 — it does not survive verbatim); ChildS3 gains the admission valve and the authorize call (§3.3, §3.5); and its "allegiance" is no longer a prose property — it is the observable consequence of §3.1–3.3 (it enforces bounds its own S5 holds, against a grant its own S5 could have refused). The seat's weakening (allegiance not established by a re-seat) is answered by mechanisms, not by argument.

### D2 — Limits: imposed quotas vs received policy — **CHANGED**

The destination stands (limits are the child's envelope, held by its S5; parent ceilings remain constitutional). The v1 mechanism — *store the numbers in the child* — is struck as no transfer of authority at all. In its place, §3.1–3.2: child-side grant validation with a refusal that stops the spawn; an amendment protocol with named refusal criteria (`:exceeds_ceiling`, `:below_current_usage`, `:child_terminating`), verdicts returned to the proposer, and adoption defined as *in force* (S3 ack before reply); and unilateral local tightening. The WC's third ground — no mechanism to change a running Task.Supervisor's bound — is answered in D6, not here: the envelope's worker bound is no longer the supervisor's `max_children`.

### D3 — Termination authority — **CHANGED**

The destination stands (self-termination on the child's own verdict; parent override for enumerated cause). The mechanism is wholly replaced: v1's "the embedded 3 stops the ChildVSM itself" concealed a synchronous self-stop deadlock shape and specified no cleanup. V2's protocol is §3.6: asynchronous self-stop request, out-of-tree execution by Lifecycle, post-death confirmation written by the survivor, first-request-wins serialization with recorded conflicts, monitor-based cleanup for **every** death path, and gate reopening specified (closes at violation 1, reopens at the first clean sample). Override causes are enumerated (`:operator_kill`, `:policy_directive`); the quota-driven parent kill is deleted, so the drift cannot re-enter through an undefined "for cause."

### D4 — The embedded 4 — **REVERSED**

V1 recommended the trend-and-report digest as a narrow real job. The seat refuted it as an intelligence function, and §2.6's consumer search confirms the refutation's premise: no consumer exists, no outcome flow exists, and a digest nobody is required to act on is reporting. **V2 reverses D4: no ChildS4 is built; embedded 4 is recorded as absent / spec-unmet**, with the reason and revival condition in §3.7. This is the design's largest concession and it is made in the body of the design, not a footnote: **this build does not fully implement the adopted spec.**

### D5 — The embedded 5: from window to policy function — **CHANGED**

The two-layer destination stands; v1's join was unbuildable because neither layer had semantics. V2 specifies both (§3.3): the parent leg is a real decision (`Pipeline.evaluate/3` over the Runtime's `eval_context`, `:allow | :deny | {:error, _}`, default-deny, single-evaluation of the active version); the envelope leg is ChildS5's own bounds check; the join is conjunctive with named denial grounds (`:parent_policy`, `:policy_error`, `:envelope`) and a recorded `basis: :envelope_only` when no policy is bound. The enforcement boundary is the admission seam (ChildS3 calls `authorize/2` before any start; denial ⇒ no task). The artifact read is demoted to `read_active/1`, an inspection read that decides nothing. Purpose binding becomes load-bearing: it is required at grant (§3.1) and is the `resource` identity of every evaluation.

### D6 — The fate of MiniS1 — **CHANGED**

The dissolution stands (the unit IS System 1; the Task.Supervisor is its operational capacity; the MiniS1 wrapper and the `:s1` role are retired). The mechanism changes per G6: the Task.Supervisor starts with `max_children` at the constitutional ceiling as a **backstop**, and the operative worker bound is enforced by ChildS3 at admission against live occupancy (§3.5) — so an adopted amendment moves the bound on a running child, and a reduction below occupancy refuses admissions without killing running tasks. V1's "bound read from the envelope" (an init-time read of a number the supervisor then freezes) is struck.

### D7 — The fate of the MiniS2 rate seam — **CHANGED**

The reclassification stands (the seam's mechanism is admission control, a ChildS3 instrument; cross-child coordination remains parent-S2 work and a non-goal). What changes is the claim and its closure: the valve now sits on the **sole in-tree work entry** (§3.5) — authorization and valve checks precede the only task-start call in the tree, the `:task_sup` via-name is retired, and bypass consequences fall under the subtree measurement regardless of entry path. The claim is scoped to exactly that (§3.5.4). The window counter remains ChildS3 state and a metrics source.

### D8 — Supervision shape, naming, registry — **CHANGED**

The cast change stands with one deletion and one addition. Roles become `:root | :s3 | :s5`; `:governor`, `:s1`, `:s2` are retired as in v1 — and **`:s4` is not created** (D4 reversed). Modules: `Recursive.ChildS3`, `Recursive.ChildS5`; MiniS1–MiniS5 are deleted. **Added:** `Recursive.Lifecycle`, a sibling child of `Recursive.Supervisor` (alongside the Registry and DynamicSupervisor), single writer of the directory, owner of spawn admission, termination execution, and death cleanup (§3.6). `:vsm_quotas` is deleted; `:vsm_children` survives as Lifecycle's directory (id → pid, purpose). Lifecycle semantics under `:one_for_all` are stated for the new cast: a child's organs live and die together — the death of any of ChildS3/ChildS5/Task.Supervisor restarts the whole unit, which under the spec is the unit failing as a unit; the self-stop path is unaffected (termination is whole-tree by definition). V1's "stale rows" residual is not carried as a wart: it is mechanized away by Lifecycle's monitor (§3.6) and barred in (h). The file stays `lib/cybernetic/vsm/recursive/supervisor.ex` with Lifecycle as a module in it (v1's one-file decision stands); `application.ex` needs no structural change.

### D9 — The spawn API surface — **CHANGED**

Signatures mostly stay; the semantics hung on them are now specified (§3.1–3.3), and three v1 positions change:

- **The metrics field rename is withdrawn.** `submissions_in_window` keeps its name (it now counts admissions through the valve; the moduledoc says so). V1's rename was a silent API break against any external reader for vocabulary purity; the G9 evidence (§2.5) cannot exclude such a reader, so the break is not taken.
- **No `digest` field.** V1's D9 added one; D4's reversal removes it. Metrics fields: the governor's real fields (memory, violations, uptime), admissions in window, gate state, operative bounds vs live occupancy, envelope summary from ChildS5. Real or absent — nothing fabricated, nothing renamed.
- **`kill_child/2` is added** (explicit cause), with `kill_child/1` retained and defined as `kill_child(child_id, :operator_kill)`. `spawn_child/2` gains the `{:error, :grant_refused, reason}` return (§3.1); `scale_child/2` gains the amendment verdicts (§3.2). These are specified breaks of *return shape* on surfaces with zero in-tree production callers, recorded here rather than discovered later.

### D10 — The parent contract — **CHANGED**

The "Stops" list stands (parent ETS no longer holds operating limits — now by deletion of `:vsm_quotas`, not relocation; no routine parental termination — now by deletion of the quota kill path; no new coupling from the parent's S2/S3/S4 to children). Two v1 claims are corrected: decentralization is no longer claimed from storage — it is claimed, in the scoped form the matrix in §1 supports, from the refusal/amendment/tightening/termination mechanisms; and child→parent reporting is labelled with its actual durability (§3.8): audit casts are best-effort witnessing, and the one record class the program rests claims on — termination confirmation — is written by a survivor process after the death.

### D11 — Test bars — **CHANGED**

The bar set is rewritten in §5: every bar is provable by the mechanism it cites; negative claims rest on instrumented call observation with a positive control, never on audit-record absence; the digest bar is replaced by a measurement-correctness bar; new bars cover the override positive control, the crash-cleanup path, and the spawn ceiling.

### D12 — Migration shape — **CHANGED** (repriced in §6)

One branch, one build, one merge remains the recommendation — the interlock argument (envelope in S5, enforced by S3, terminated by Lifecycle) still holds. Two changes: the price is re-derived from the specified contracts (§6), roughly double v1's figure; and the WC's weakening is adopted — if the build must stage, it may, provided every intermediate tree is labelled **non-compliant** in its receipts (the prohibition is on claiming compliance mid-flight, not on staging).

### D13 — Cross-family WC before v2 — **UNCHANGED, discharged by events**

Recommended by v1, executed under Jay's delegated authority (2026-12-03 03:10 CT), and this v2 is its product: all 11 gates adopted, disagreements preserved in the review rather than averaged. No further WC is required before the build on this design's account; a build that hits the §3.3 stop-condition (eval-context fill) reopens design, not just implementation.

### Phase 5's rulings under this reshape (v1 §7, corrected)

- **D9 (Registry via-tuples, no minted atoms)** — survives; the `:task_sup` via is retired as a *registration*, which strengthens rather than breaks it.
- **D10 (subtree measurement, consecutive counting, kill on the 4th, `cpu_share` struck)** — counting and ladder survive; **measurement does not survive verbatim** (corrected per G11, §2.1); the kill's ownership is reversed by D3 and its mechanism replaced by §3.6; `cpu_share` stays struck.
- **D11 (depth 1; two-step read; MiniS3 witnessing; MiniS4 placeholder)** — depth 1 survives. The two-step read survives only as the demoted inspection read (§3.3). MiniS3-witnessing is discharged by absorption into ChildS3. The MiniS4-placeholder clause is **not** superseded by a narrow job (v1's claim withdrawn with D4): the placeholder is deleted and the absence recorded as spec-unmet.
- **D12 (metrics real or absent)** — survives and extends to gate state, bounds-vs-occupancy, and the confirmation records.
- **Mop-up M6 (BOOT)** — survives; bar (g).
- **BeliefSet / Zombie Detector** — untouched, as in v1; children remain unregistered with the Zombie Detector, now recorded against §2.6's evidence rather than as an aside.

---

## 5. Test bars for the reshape (D11, rewritten per G8)

Every bar is provable by the mechanism it cites. Two global rules, from G8: **(i)** no bar proves a negative from the absence of an audit record — negatives are proven by instrumented call observation (`:erlang.trace` / `:erlang.trace_pattern` on the named function, tracer = the test process) with a **positive control** in the companion bar; **(ii)** presence claims about audit records are made through the synchronous `entries_between/2` read with a bounded poll, and assert only what appeared. Reproduction-first where a bar replaces a behaviour: (b′), (c′), (e′) must fail against the shipped replica for the stated reason before the reshape lands.

- **Bar (a′) — shape.** *Replaces (a).* Spawn returns `{:ok, pid, child_id}`; the registered roles for the child are exactly `:root | :s3 | :s5`, all alive; the directory row exists and carries the purpose. **Negative assertions:** no `:s1`, `:s2`, `:governor`, or `:s4` role is registered for the child; no `MiniS*` module exists in the tree (grep bar (f)). A grant with no purpose, a non-positive bound, or an over-ceiling bound returns `{:error, :grant_refused, _}` and starts nothing.
- **Bar (b′) — self-governance, soundly proven.** *Replaces (b).* Setup traces calls to `Cybernetic.VSM.Recursive.Supervisor.kill_child/{1,2}` (`:erlang.trace_pattern` with `:local`, tracer = test pid). A child driven past its granted memory envelope (heap allocated inside its own Task.Supervisor, as in the old bar (b)): during violations 1–3 the child **lives** and `admit/2` returns `{:error, :gate_closed}`; at the 4th consecutive violation the child dies — witnessed independently by the test's own monitor on the root pid (DOWN received) — the directory row is gone, a `:child_terminated_confirmed` record with `cause: :self_stop` appears via the synchronous read, **and the trace shows no `kill_child` call in the entire window**. A sibling child is untouched. Separately: after a violation followed by a clean sample, the gate is observed open again (an admission succeeds) — reopening is asserted, not assumed. This bar fails against the shipped tree twice over: the replica's governor kills through `kill_child/1` (the trace fires), and its measured quantity is the double-counted one.
- **Bar (b2) — override, the positive control.** `kill_child(child_id, :policy_directive)` on a healthy child: the trace **fires** (proving the (b′) instrumentation can see the call it must not see there), the child dies, the row is gone, and the confirmation record carries `cause: :policy_directive`. A second termination request against the same id returns the recorded-conflict outcome, not a crash and not silence.
- **Bar (c′) — metrics, admission, and the dynamic worker bound.** *Extends (c).* Metrics provenance as before (real sources only). Admissions through the valve are counted in `submissions_in_window`; the (limit+1)-th admission inside the window is refused `{:error, :rate_limited}`; after the window expires, admission succeeds again. Worker bound: with operative bound 2, two admitted long-running tasks occupy the unit; a third admission is refused `{:error, :worker_limit}`. An amendment raising the bound to 3 is adopted and the third admission then succeeds — **with ChildS3's pid unchanged across the amendment** (the dynamic mechanism, proven). An amendment lowering the bound below live occupancy kills no task: admissions refuse until a task finishes, then resume.
- **Bar (d′) — policy, two layers, enforced at the boundary.** *Replaces (d).* All of the old bar (d)'s read pins survive on `read_active/1` (promotion moves the read, shadow never served). The new pins are on `admit/2`: (1) a bound policy whose active artifact **denies** `action: :admit_work` for the child's resource → admission returns `{:deny, :parent_policy}` and the Task.Supervisor's active count is unchanged — enforcement proven by occupancy, not by the evaluator's return; an allowing artifact → the task starts. (2) Parent allows but the envelope leg refuses → `{:deny, :envelope}`. (3) Bound policy with **no active version** → `{:deny, :policy_error, _}` (fail-closed). (4) No bound policy → envelope-only decision, recorded `basis: :envelope_only`. (5) Amendment refusal: an over-ceiling amendment returns `{:error, :amendment_refused, :exceeds_ceiling}` and the envelope is provably unchanged (metrics + a repeated admission behave as before); a memory amendment below current measured usage returns `:below_current_usage`. (6) Local tightening: after `ChildS5.tighten/2`, an admission the grant would have allowed is refused on the tightened bound — authority exercised by the child alone, no parent call in the trace window.
- **Bar (e′) — measurement correctness.** *Replaces (e) (the digest bar is deleted with D4).* A child is spawned; the test independently computes the expected subtree set by its own `which_children` walk with set semantics and sums `Process.info(:memory)` over it. The child's reported measurement agrees within a stated tolerance (the builder defends the band; the design's floor is ±20% or ±2 MB, whichever is larger, against scheduler noise). Regression pin: the comparison is constructed so the **old double-count formula** — computed by the test over the same tree — falls outside the tolerance on the supervisor-heavy child tree, i.e. this bar would have caught C4.
- **Bar (f) — the ledger bar.** The reshaped file's moduledoc keeps the enforced/measured/absent ledger, now including **embedded 4: absent (spec-unmet)**. Grep pins: no `MiniS*` module; no `:vsm_quotas` table created; `cpu_share` absent; and the positive grep — the only task-start call on a child's Task.Supervisor in `lib/` is inside ChildS3. The ledger's semantic claims rest on (a′)–(e′); the greps guard the named absences, as before, and the bar says so.
- **Bar (g) — boot, with criteria.** BOOT_OK soak on the merged tree, plus a scripted cycle against the booted tree (the Q-29-style tree check): Recursive.Supervisor and Lifecycle alive as root children; spawn 3 children; run one full cycle of each class — (i) admit → work runs → completes; (ii) violation ladder → self-stop → directory empty of that child; (iii) override kill → directory empty — and end with the directory empty, Lifecycle alive, and a confirmation record present for each terminated child. The soak passes only if **all** enumerated outcomes are observed; a boot that merely starts is not this bar.
- **Bar (h) — cleanup and ceiling, the remaining death paths.** *New.* (1) Crash path: a child's root is killed abnormally (exit `:kill` on the ChildVSM root, or ChildS3 crashed past its restart boundary) → the directory row is removed and `:child_died` is recorded; no stale rows. (2) Ceiling: 10 live children → the 11th spawn is refused `{:error, :max_children_reached}`; one child dies → a new spawn succeeds (the count is of live registrations). (3) The C12 regression pin: with 10 children live, `scale_child` on one of them **succeeds** — the amendment path does not consult the spawn ceiling.

---

## 6. Migration shape and price (D12, repriced per G10)

**One branch, one build, one merge** — `refactor/recursion-embeds-345` (name indicative). The estimate below is derived from the contracts in §3, which did not exist when v1 priced the work; that is why it is roughly double v1's figure, and why v1's figure is withdrawn rather than adjusted.

**Files:**

| File | Change | Estimate |
|---|---|---|
| `lib/cybernetic/vsm/recursive/supervisor.ex` | The build. `Recursive.Lifecycle` new (~130 lines: spawn admission, register/monitor, termination execution, conflict serialization, directory writes). `Recursive.ChildS3` — governor carried and corrected: set-based measurement (§3.4), violation ladder with gate (§3.6), admission valve with occupancy enforcement and the sole task-start helper (§3.5), metrics (~260 lines). `Recursive.ChildS5` — envelope state, grant validation, amendment protocol with S3 push/ack, `authorize/2` on the Pipeline contract, `tighten/2`, `read_active/1` (~200 lines). `Recursive.Supervisor` API reworked (grant/amendment/override verdicts, directory delegation to Lifecycle, `:vsm_quotas` deleted) (~120 lines changed). ChildVSM cast change (~40 lines). **Deletions:** MiniS1–MiniS5 and the old governor shape (~330 lines out) | file grows 755 → ~950–1,050 lines; **~800–950 changed lines** |
| `lib/cybernetic/application.ex` | Comment only (the M6 comment gains the reshape record); no structural change | ~5 lines |
| `test/cybernetic/vsm/recursive/recursive_vsm_test.exs` | Bars (a)–(d) replaced by (a′), (b′), (b2), **(c′)**, (d′), (e′), (f), (g), (h) — incl. the trace instrumentation, the independent measurement walk, and the boundary-occupancy assertions | **~18–22 tests, ~500–600 lines** |
| Other lib files | **None.** `Pipeline.evaluate/3`, `Runtime`, `Audit.Log.record/2` / `entries_between/2` are consumed exactly as they exist (verified at the base: pipeline.ex `evaluate/3`, runtime.ex:37–44, log.ex :97–112). If the §3.3 eval-context stop-condition triggers, the build stops and the design reopens — no fourth file is silently absorbed | 0 |

**Total: ~1,300–1,550 changed lines across 3 files.** The band is wider than this program usually prices, honestly: the two named uncertainties are the eval-context fill (§3.3 stop-condition) and the Lifecycle spawn handshake (§3.6 residual). Both are bounded and both have a specified failure behaviour (stop-and-report; bounded slot leak), which is what makes the band a price rather than a guess.

**What breaks:** nothing in-tree in production — §2.5 is the proof and its caveat. The old tests are replaced in the same build. The return-shape changes in D9 are specified breaks on zero-caller surfaces.

**What does not change:** the Registry/DynamicSupervisor substrate; child ids (strings, no minted atoms); the Pipeline and Phase 3 governance; the parent's S1–S5; the audit log's existing record types (payload-compatible additions: `:amendment_refused`, `:amendment_adopted`, `:envelope_tightened`, `:child_terminated_confirmed`, `:child_died`, `:termination_conflict`); depth 1.

**Sequencing:** unchanged from v1 — Q-46 is a program-close survivor; it finishes before Q-43 executes; #86 does not close until it merges. It does not block the six-merge sequence (disjoint files, verified by tree identity at the base).

---

## 7. What v2 still does NOT achieve against the adopted spec

Stated in the body, per the design's own rule — these are residuals of the *design*, not implementation risks:

1. **The embedded 4 is absent.** The adopted spec names three embedded systems; this build implements two and records the third as **spec-unmet** (§3.7). After this retrofit merges, AMCP's recursion will be *closer* to the spec and *honest* about the distance — it will not be the spec, whole. Closing that gap needs a consumer and an outcome flow that do not exist yet; both are downstream of giving children real work, which is a separate project nobody has commissioned.
2. **Child authority is chartered, not sovereign.** The parent still grants the envelope, sets the ceilings, promotes the policy the child's parent-leg evaluates, and holds the override. What changed is that each of those is now refusable or observable at a named seam (§1) — the child can say no to a lethal or over-ceiling amendment, can tighten itself without asking, and can end itself without the parent's hand. It cannot originate its own grant, loosen past it, or secede from parent policy. Under decentralization-as-DeadZen-stated-it ("theres not a cell in your body that knows a thing about you") this is a unit with real local authority inside a metasystem — which is the strongest reading the codebase supports, and it is not full decentralization.
3. **Children still do no real work.** There is no production caller and no routed workload; the valve governs admission calls made by tests and future operators. The retrofit makes the unit governable and honest; it does not give it a job. §3.7's revival condition and D7's parent-S2 non-goal both reopen here, when a consumer arrives.
4. **Depth remains 1.** The spec's "fully recursive" is honoured as decentralization of authority at depth 1, exactly as v1 scoped it; a child containing units is a separate ruling this design does not smuggle in.
5. **Reporting is witnessing, not proof, except where Lifecycle writes it.** Child-side audit records are best-effort casts (§3.8); telemetry events remain unconsumed, as they were. The moduledoc must not imply an audience for either.
6. **The valve's claim is scoped, not absolute.** §3.5.4: no named in-tree bypass, measured consequences for any bypass, no capability security inside one VM. Anyone citing this build as "children cannot exceed their envelopes" is overstating the memory leg's complement: memory is enforced by measurement; admission is enforced at the API.

---

## 8. What this design does not do

- **No build.** This is the design stage. The build follows under the standing delegated authority, on this v2, with the §3.3 stop-condition armed.
- **No second WC on v2 by default** (D13): the gates are adopted as specified; a build-time stop on the eval-context seam reopens the design and would re-trigger review of the affected contract only.
- **No depth-2 recursion, no work-routing, no telemetry consumer** — as v1 §8, unchanged, and now also recorded as spec residuals in §7 rather than only as scope notes.

*Design v2 prepared 2026-12-03 for Q-46 (`amcp-8opz`), under Jay's delegated decision authority of 2026-12-03 03:10 CT. All code claims verified at main `6279a25` / `dd0cb53` (recursive subtree tree-identical, blobs `f1a9ce9f` / `b32a02ec`).*
