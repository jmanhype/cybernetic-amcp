# SLATE-L3 (Q-34) WC Review — S2 Coordinator self-call design

Cross-family weaponized-curiosity refutation pass on `SLATE-L3-DESIGN.md`
(census at main `65b5c2d`; design md5 `d4f30700a338aaa3dcb4f26921e63147`),
run 2026-12-02 under Jay's ruling (2026-12-02 21:16 CT: "WC first" on
this design). The design was written by a Claude-family agent; this seat
is **xAI Grok** (Grok Build CLI 1.0.92, session
`01a239e8-cbac-7131-bb8b-0873eb5cbd22`, `current_model_id: grok-4.7` /
`primaryModelId: grok-4.7-build`, signed in as
straughterguthrie@gmail.com).

**Seat output, verbatim:** `wc-l3-probes/grok-raw-output.txt`
(18,218 bytes). Brief as sent: `wc-l3-probes/grok-brief.md`
(80,063 bytes — full design text plus the cited code at `65b5c2d`,
extracted via `git show`/`git grep`; the shared clone's checkout was
never switched). Run history, disclosed: **one run, one turn, one model
call** (session usage: turnCount 1, modelCalls 1). The brief carried an
explicit NO-TOOLS / answer-from-the-brief-only constraint and the seat
honored it — no tool-call churn, no re-run needed, no attempt-1 file
exists. No other family was substituted at any point.

**Headline:** the kill chain survives refutation intact; the
recommendation's *seam* survives but its *sketch* does not, and one
decision (D5) is refuted outright. **13 SURVIVES · 6 WEAKENED ·
1 REFUTED · 1 UNVERIFIABLE FROM BRIEF** of 21 claims. The seat's
one-paragraph summary, in its own words: *"Option A's seam is the right
one — allocate on Coordinator state inside that same cast, and leave
external `reserve_slot/1` as a cross-process call — but the sketch is
not sound to build: a lane-keyed grants map drops duplicate-lane
outcomes, grants are committed before the handler can fail and the cast
discards that result, and D5 would ship the fix while making a
self-target fan-out livelock reachable. That livelock never exits, so
the supervisor intensity fuse never blows."*

---

## 1. The Grok seat's verdicts (attributed; full text in the raw output)

### REFUTED

- **C20 — D5 (record the self-target loop hazard as a named residual;
  don't fix it in this build).** The premise is true and the
  recommendation riding on it is not. Today `allocate_lanes/1` runs
  before `coordinate_systems/3`, so the self-target republish never
  starts. Option A lets `handle_coordinate/2` finish, and that function
  fans out whenever `"target_systems"` is set — including on a
  `"backpressure"` status. One such payload then livelocks the mailbox,
  pins the named lanes at cap, and spams S4 — and the process never
  exits, so `max_restarts` never trips. The design's §1.4 ("Option A
  neither worsens nor fixes it") contradicts its own D5 ("A's landing
  makes it *reachable* for the first time"). Recording it on a receipt
  while landing A is how the livelock ships.

### WEAKENED

- **C7 — the self-call census ("zero synchronous cycles through any
  intermediary").** The handler file itself checks out (one fatal call,
  one self-cast, no `get_stats`; `get_stats`'s only lib caller is
  ControlSupervisor). But the brief's Publisher excerpt stops inside
  `handle_call` at `inject_context()`, before `NonceBloom.enrich_message/2`
  and the reply — so "the Publisher never calls back" is stronger than
  the excerpts close. *(Orchestrator note: closed locally in the
  design's favor — §2 below.)*
- **C9 — external callers of `reserve_slot/1`.** The lib half verifies
  (only `allocate_lanes/1`). The test half — named suites, calls from
  the test process, contract pinned by passing suites — was not in the
  brief's excerpts.
- **C11 — sibling audit.** Direct-reference half verifies (no
  `GenServer.call` in the S3/S4/S5 handler modules; no reference to
  `Control`/`Intelligence`; S5's `Policy` match is
  `Cybernetic.Intelligence.Policy`, a different module). Transitive
  calls through helpers, and S4's own cast clause, were not in the
  excerpts — the claim should be scoped to what was audited.
- **C14 — Option A as sketched.** The seam is right (grant inside the
  cast, on Coordinator state, one mailbox, no self-call;
  `handle_coordinate/2` has no reject before `allocate_lanes/1`, so
  pre-allocation grants nothing the handler would have refused first).
  Four defects in the sketch: (i) **a lane-keyed grants map is not
  equivalent to `Enum.split_with`** — `coordination_lanes/1` can return
  `["s1", "s1"]`, two separate `reserve_slot/1` outcomes, and one map
  entry cannot store both; (ii) **the `s2.reserve_slot` span and both
  telemetry emits live inside `handle_call({:reserve_slot, …})`, which
  the transport path will not enter** — they fire on that path only if
  they move into `allocate_slot/2`, work the design asserts but does
  not price; (iii) **the "new allocating operation becomes a logged
  denial" line is wrong** for any operation the cast does not
  special-case: that path keeps today's default, which is
  `reserve_slot/1`, which kills; (iv) **commit-then-discard** — a
  handler `rescue` returning `{:error, _}` after grants were written
  orphans them, because the cast drops the handler result and the
  sketch has no rollback.
- **C18 — Option E rejection.** The lie is real and suffices to refuse
  E (self-check returns `coordinator_unavailable`, allocates nothing,
  and `forward_to_intelligence/3` still runs on the empty result).
  Weakened only because "the baseline name goes green" is unverifiable
  from the brief — the VSMPathTest body wasn't in it.
- **C21 — the §6 build bars.** Bar 1's assertions (b) slot-allocated
  and (c) S4-forward, read via `get_stats` and the collector's
  `coordination_data`, do reject Option E; (a) pid-unchanged alone does
  not, and a cast cannot "report backpressure" (it returns `:ok` and
  the cast drops the handler result) — bar 1(d)'s observation channel
  is unspecified. Bar 4's grep-proof cannot mean what it says:
  `reserve_slot/1` must keep `GenServer.call(__MODULE__, …)` for
  external clients, so a hit on that line is the preserved contract,
  not a failed fix — the proof must be scoped to the cast path. Bars
  5–7 rest on the 23→22 accounting (C12, unverifiable from the brief)
  and cover none of: duplicate lanes, rollback, the self-target
  livelock.

### UNVERIFIABLE FROM BRIEF

- **C12 — the baseline name / 23→22.** The mechanism half verifies
  from the excerpts (S1 forwards type `"vsm.s2.coordinate"`, InMemory
  casts to the Coordinator, death in `allocate_lanes/1`,
  `forward_to_intelligence/3` sits after that call so the S4 publish
  never happens). The test module, its assertions, the 23-name list,
  and the flake-family split were not in the brief. *(Orchestrator
  note: the name is line 1 of `failures-baseline-23.txt` — §2.)*

### SURVIVES

- **C1** — `reserve_slot/1` is exactly the bare self-named
  `GenServer.call` (no timeout arg, no catch, no guard — unlike
  `get_stats/0`, which has a `:noproc` catch). The 5 s default plays no
  role in the fast-fail form; on an OTP without the self-call check the
  same call would die at timeout instead — a death either way.
- **C2** — the cast extracts the operation as described, calls the
  handler in-process at :115, discards the result, returns the
  pre-dispatch state.
- **C3** — `rescue` binds errors only; the self-call exit leaves
  `do_handle_message/3`; `:telemetry.span/3` re-raises; the gen_server
  callback catch ends in terminate. *(One seat aside corrected in §2:
  "trap_exit is on" — it is not, and it wouldn't matter.)*
- **C4** — the `whereis` guard arms the self-call exactly as the
  design says.
- **C5** — exactly one in-process handler entry (the cast);
  `Coordinator.handle_message/2` runs in its caller and has no `lib/`
  caller; the consumer dispatch runs in the consumer process.
- **C6** — only `"coordinate"` is fatal; `coordination_complete`'s
  self-cast is queue-ordered after the current callback, so a queued
  `coordinate` still runs first and the release applies to the returned
  state. Other operations make no fatal contact (sync/status enqueue
  further casts — benign, see Missed #5).
- **C8** — the self-target observation: `coordinate_systems/3` leaves
  `"type"` intact (`Map.put` adds only `"coordinator"`), `"s2.…"`
  routes back to the Coordinator, the cast re-reads it as
  `"coordinate"`, and today allocation precedes the fan-out so the
  process dies first. Any target whose first dot-segment is `s2`
  routes back; S1's `forward_to_coordination/2` does not set that key.
- **C10** — blast radius: child order S5→S4→S3→S2→S1, `rest_for_one`,
  all `:permanent`, 10/60; a Coordinator exit restarts Coordinator +
  S1 only; `init/1` resets all four state fields; surviving processes
  (e.g. the AMQP consumer, not a child of this supervisor) keep working
  against forgotten grants, and the new Coordinator re-issues a fresh
  quota. Two qualifications the seat adds: the intensity-credit count
  per crash (Coordinator alone vs Coordinator + S1 restart) is not
  derivable from the excerpts, and **S1 Operational is itself a
  supervisor — its whole subtree restarts**, not one process.
- **C13** — the §2 preservation properties, including serialization by
  the one mailbox and the cast's state-honesty constraint.
- **C15** — Option B's costs, with a mechanism the design didn't cite:
  `handle_cast({:release_slot, …})` does `Map.update(slots, topic, 0,
  fn s -> max(s - 1, 0) end)` — a release landing before its reserve
  stores `0` and is silently discarded, so B's overtaking is not
  harmless. Plus unawaited-task error invisibility, spawn cap, OTEL
  parenting. Enough to refuse B for a one-call defect.
- **C16** — Option C's costs: boot-set change forces a `rest_for_one`
  re-proof (allocator placement decides whether it survives or joins a
  Coordinator crash), `get_stats` becomes a tearable two-mailbox read,
  standalone-Coordinator test setups break until they start the
  allocator too.
- **C17** — Option D rejection: `calculate_max_slots/2` reads
  priorities, `wait_since`, aging fields, and slots together, with
  writers on reserve/release/set_priority — ETS counter-plus-rollback
  replaces single-owner serialization with a discipline every future
  writer must keep. Right refusal.
- **C19** — D3 (no defensive self-check): after a correct in-process
  grant the transport path never calls `reserve_slot/1`; a check that
  returns "unavailable"/`:backpressure` would hide a future regression,
  and one that re-exits duplicates the runtime. Bar 1's slot + S4
  assertions are the signal that matters.

### What the design missed (seat's list; verification in §2)

1. **Grants multiplicity** — duplicate lanes (`["s1", "s1"]`) are two
   allocation events; a lane-keyed map collapses them, and the
   handler's `resources_allocated` is what `release_lanes/1` later
   trusts, so a collapsed answer leaks a slot or releases one never
   taken.
2. **Commit-then-discard** — under A, grants land in `new_state`
   before the handler runs; a rescued `{:error, _}` leaves them held.
   Today that rescued error is unreachable on the cast (the process
   dies first); an exit still rolls back (a callback that exits never
   installs `new_state`), a rescued error does not.
3. **The loop is wider than "s2" and doesn't stop at capacity** —
   `handle_coordinate/2` republishes to every `"target_systems"` entry
   after allocation, success or denial; InMemory routes any key whose
   first segment is `s2` back; other targets in the list are
   republished every iteration too.
4. **A second loop is already reachable today** — `handle_coordination/2`
   on action `"coordinate"` calls `coordinate_systems/3` with
   `Map.get(payload, :systems, [])` (atom key only) and never calls
   `allocate_lanes/1`. A `"vsm.s2.coordination"` payload whose
   `:systems` includes `"s2"` republishes forever *today*; the crash
   does not mask it. Lane derivation (`coordination_lanes/1` reads
   `"systems"`/`:target_systems`) and fan-out already disagree about
   which key names the targets.
5. **Benign self-casts the census calls "none"** — `handle_sync/2`
   publishes `"s2.sync_response"` and `respond_with_status/2` publishes
   `"s2.status_response"` (when `meta.source_node` is set); both route
   back to `:system2`, arrive typeless, extract as `"unknown"`, and
   stop. One extra cast each — not a kill, but §1.3's "publishes only /
   no contact" framing omits that they are self-deliveries.
6. **§1.4 vs D5 contradiction** — "neither worsens nor fixes" and
   "makes it reachable for the first time" cannot both be the build
   rule.
7. **S1 forwards on every operation** — `handle_operation/2` calls
   `forward_to_coordination/2` with no significance test; the code
   comment ("if operation is significant") and the design's
   "significant S1 operations" overstate the filter. Every S1 operation
   is a `"coordinate"` cast.
8. **`calculate_max_slots/2` already exceeds a global cap** — it ends
   in `max(1, round(slots))` *per topic*; two topics under
   `max_slots: 1` can each hold a slot. "Capacity" in the design is
   tighter than the formula. (Bar 1's same-message backpressure case
   still holds.)
9. **Intensity and subtree** — per-crash credit count unproven from
   the excerpts; at one credit per restarted child the 10/60 fuse is
   ~5 crashing messages, not 10. S1's bounce is its subtree.
10. **A smaller fix than the grants map** — compute lanes, run
    `allocate_slot/2`, and call a handler entry that already receives
    `{allocated, denied}` and never calls `reserve_slot/1`; external
    `handle_message/3` keeps the default call. One derivation, one
    mailbox, no map that cannot represent duplicates.

---

## 2. Orchestrator verification (my own checks, separate voice)

Every grep-able factual claim in the seat's review was re-checked
against the code at `65b5c2d` (`git show`/`git grep`, no checkout
switch). Results:

- **C7's open gap — CLOSED in the design's favor.** The full
  `publisher.ex` `handle_call({:publish, …})` continues past the
  brief's truncation to `NonceBloom.enrich_message/2`, and that
  function (nonce_bloom.ex:74ff) is pure computation plus a
  `GenServer.cast` to NonceBloom's *own* server (`{:track_nonce, …}`).
  `nonce_bloom.ex` contains **zero** references to the Coordinator.
  The design's "zero synchronous cycles back into the Coordinator"
  therefore holds on the full source; the seat's WEAKENED stands as a
  brief-excerpt-completeness note, not a design error. (My excerpt cut
  the file at line 110 — disclosed.)
- **C3 aside — CORRECTED.** The seat wrote "trap_exit is on." It is
  not: `grep trap_exit` over coordinator.ex returns nothing, and a
  GenServer does not trap exits unless it sets it. Immaterial to the
  verdict — `trap_exit` governs exit *signals from linked processes*,
  not an exit raised in the process's own callback, which terminates
  the process either way. C3's SURVIVES is unaffected.
- **The second loop (Missed #4) — CONFIRMED from source.**
  `handle_coordination/2` (message_handler.ex) reads
  `Map.get(payload, :systems, [])` — atom key only — and calls
  `coordinate_systems/3` with no allocation anywhere on that path;
  `coordinate_systems/3` republishes the payload with `"type"` intact.
  A `"vsm.s2.coordination"` message carrying `:systems` with `"s2"`
  loops today, unmasked by the defect. This is a genuine design miss,
  and it sharpens C20: the hazard class is live *now*, not only
  post-A.
- **Fan-out after allocation (C8/C20) — CONFIRMED.**
  `handle_coordinate/2` calls `coordinate_operation/2` first, then
  `coordinate_systems/3` whenever `"target_systems"` is set (list or
  single), regardless of the allocation status string.
- **Duplicate lanes (Missed #1) — CONFIRMED.** `coordination_lanes/1`
  is `Enum.map(list, &to_string/1)` over the target list — no dedup;
  `allocate_lanes/1` reserves once per element via `Enum.split_with`.
- **`calculate_max_slots/2` (Missed #8) — CONFIRMED.** The function
  ends `max(1, round(slots))` computed per topic from the fair-share
  formula; the per-topic floor of 1 is not a global cap.
- **S1 forwards unconditionally (Missed #7) — CONFIRMED.**
  `handle_operation/2` in system1/message_handler.ex calls
  `forward_to_coordination(payload, meta)` on every operation; the
  "if operation is significant" text is a comment with no test behind
  it.
- **S1 Operational is a supervisor (C10) — CONFIRMED.**
  `operational.ex` is `use Supervisor` (children: a DynamicSupervisor
  + TelegramAgent). A Coordinator crash bounces that subtree.
- **Release-before-reserve discard (C15) — CONFIRMED.**
  `handle_cast({:release_slot, topic}, state)` is
  `Map.update(state.resource_slots, topic, 0, fn s -> max(s - 1, 0) end)`
  — a release for an unallocated lane records 0 and vanishes.
- **Benign self-casts (Missed #5) — CONFIRMED.** `handle_sync/2`
  publishes `"s2.sync_response"`; `respond_with_status/2` publishes
  `"s2.status_response"` when `meta.source_node` is set; InMemory's
  parser routes any `["s2", _ | _]` key to `:system2`; both published
  bodies carry no `type`/`operation`, so the follow-up cast extracts
  `"unknown"` and stops.
- **Span/telemetry placement (C14 ii) — CONFIRMED.** The
  `s2.reserve_slot` OTEL span, both `:telemetry.execute` emits, and the
  `slot_reserved`/`backpressure` events all live inside
  `handle_call({:reserve_slot, topic}, …)` (coordinator.ex:120ff).
  Under Option A the transport path never enters that callback, so the
  design's "the span still fires (around the in-process allocation)"
  is delivered only by moving that block into `allocate_slot/2` —
  real, unpriced work in the sketch.
- **Bar 4 scoping (C21) — CONFIRMED.** coordinator.ex:38's
  `GenServer.call(__MODULE__, {:reserve_slot, topic})` *is* the
  external contract the design orders preserved; any grep-proof must
  be scoped to the cast's code path, as the seat's Gate 6 states.
- **C12's baseline half — LOCALLY SUPPORTED.** The seat could not
  verify it from the brief (the test body was not pasted — my brief's
  scope choice, disclosed). Locally: `failures-baseline-23.txt` line 1
  is exactly `test S1→S2→S4 Path operational event flows from S1
  through S2 to S4 (Cybernetic.Integration.VSMPathTest)`, and the
  mechanism the design names is the code path verified above. The
  23→22 expectation rests on the triage's reproduced mechanism, not on
  anything this pass re-ran.
- **Intensity arithmetic (C10/Missed #9) — RESOLVED by OTP
  semantics.** OTP's supervisor counts *each child restart* against
  `max_restarts`; a `rest_for_one` restart of Coordinator + S1 is two
  restarts per crashing message, so a steady stream exhausts 10/60 in
  ~5 messages, not 10. The design's "can burn max_restarts" claim
  survives; its implicit per-message cost is understated by 2×. The
  seat flagged the uncertainty rather than asserting — correctly,
  since `supervisor.erl` was not in the brief.
- **C1's OTP aside — UNVERIFIABLE from the brief, immaterial.** The
  claim about OTP versions lacking the fast self-call check is a
  runtime-history assertion no excerpt can settle; both branches end
  in the Coordinator's death, so no verdict turns on it.
- **Seat quality:** not shallow. It re-derived the kill chain from
  OTP first principles, found one live hazard the census missed
  entirely (Missed #4), caught a representational defect in the
  recommendation's core data structure (the grants map vs duplicate
  lanes), and refuted a decision (D5) by contradicting the design
  against itself (§1.4 vs D5). Three of its six weakenings (C9, C11,
  C12-adjacent) are brief-scope artifacts of my excerpt choices, each
  disclosed above; the other three (C7's form, C14, C21) are
  substantive, and C7's substance closed in the design's favor on
  local check.

---

## 3. Gates for a v2 (the seat's list, adopted as the review's output)

A SLATE-L3-DESIGN v2 must satisfy all of the following before a build
is put to Jay. (Seat's numbering preserved; bracketed notes are my
verification status, not amendments.)

1. Keep the death model explicit for this runtime: self-`GenServer.call`
   from `handle_cast` terminates the Coordinator; the handler `rescue`
   does not own that exit; the 5 s default is not a recovery path. The
   reproduction must fail on pristine `65b5c2d` because the Coordinator
   pid changes (or the collector never sees the S4 message), and it
   must wait until the cast has run.
2. Grant inside the cast through one `allocate_slot/2` that owns the
   `s2.reserve_slot` span and both telemetry emits. `handle_call({:reserve_slot, …})`
   only delegates. The transport path must not call `reserve_slot/1`.
   *[Span/telemetry placement confirmed at coordinator.ex:120ff — §2.]*
3. Preserve list multiplicity. Pass an ordered list of
   `{lane, :ok | :backpressure}` into the handler, or pop from a queue.
   A map keyed only by lane is not acceptable. Both sides call
   `coordination_lanes/1` on the same payload. *[No-dedup derivation
   confirmed — §2.]*
4. If the handler returns `{:error, _}` or raises after a grant, roll
   those grants back before `{:noreply, new_state}`. A discarded
   handler result must not leave slots held. `wait_since` updates from
   the backpressure branch stay in the same core so external callers
   and the cast share them.
5. Do not land A while the string `"target_systems"` fan-out can route
   back to S2. Stop self-delivery (and define whether denial still
   publishes). Treat the already-live `coordination` + atom `:systems`
   publish loop as a named, separate hazard in the same note, since
   this build does not create it and the crash does not hide it.
   *[Both loops confirmed from source — §2. This gate supersedes D5's
   "record only" for the `"coordinate"` fan-out; the `:systems` loop
   is the separate named hazard.]*
6. Leave `reserve_slot/1`, `release_slot/1`, and `get_stats/0`'s
   replies as they are for other processes. Prove the cast path by
   structure: the coordinate clause calls `allocate_slot/2` and the
   injected handler does not call `reserve_slot/1`. A repo-wide grep
   for `GenServer.call` will still see the public function; that hit
   is not a failure.
7. Bar 1 observes (b) and (d) through `get_stats/0` and through
   `coordination_data` on the collected `s4.intelligence` message, and
   (e) sends `resources_allocated` equal to the lanes actually
   granted. (a) alone must not be able to pass a no-allocation stub.
8. Hold the baseline number open until the VSMPathTest body is in the
   record. Retire that name only if its failure is this exit. Scope
   the sibling claim to "no direct call in these three handler
   modules," or audit the callees.
9. Keep dispatch on the Coordinator mailbox. Re-run the external
   backpressure and `coordinator_unavailable` cases from a process
   that is not the Coordinator.
10. State the intensity arithmetic for this OTP (credits per
    Coordinator crash, given S1 restarts with it) and that S1's
    subtree restarts with Operational. Resolve the §1.4 / D5
    contradiction in the design text before anyone writes code.
    *[Arithmetic resolved in §2: two restarts per crash, ~5 messages
    to exhaust 10/60.]*

**Net effect on the queue item:** Q-34's defect is confirmed exactly
as censused — one path, one operation, one fatal call — and Option A's
seam (in-process allocation on Coordinator state, external contract
untouched) is confirmed as the right restructure. But the design as
written is not buildable: the grants map must become an ordered
multiplicity-preserving structure with rollback (Gates 3–4), the span
and telemetry must move into the allocation core (Gate 2), and D5 is
refuted — the `"target_systems"` self-delivery must be closed in the
same build, because A is what makes it reachable (Gate 5). The v2
design task is Option A rebuilt to these gates, with the
already-live `:systems` coordination loop recorded as its own named
hazard.
