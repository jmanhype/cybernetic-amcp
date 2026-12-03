# Q-34 Design v2 — S2 Coordinator kills itself on its own transport dispatch

Supersedes `SLATE-L3-DESIGN.md` (v1, md5 `d4f30700a338aaa3dcb4f26921e63147`,
matching the md5 recorded in the WC review). Queue item Q-34
(`amcp-tejw`), census at main `65b5c2d`
(`65b5c2d1b78b827f6470d30a7fcc16e408f45596`). Written 2026-12-02 after
Jay adopted **all 10 gates** from `SLATE-L3-DESIGN-WC-REVIEW.md`
(Grok 4.7 seat: 13 SURVIVES / 6 WEAKENED / 1 REFUTED, plus the
orchestrator's local verification) by tap at 21:40 CT.
ANALYSIS/DESIGN ONLY — this document changes no code, creates no
branch, and writes nothing to the queue. Every file:line citation
below was re-verified against `65b5c2d` via `git show`/`git grep`
from `~/workspace/amcp-merge`; the shared clone's checkout was never
switched. Where a v1 or WC claim did not verify, this v2 corrects it
and says so explicitly (§2).

**This is a redesign of the sketch, not of the seam.** The WC
confirmed Option A's seam — allocate on Coordinator state inside the
transport cast, external `reserve_slot/1` untouched — and refuted
the sketch that implemented it (a lane-keyed grants map, grants
committed before a discardable handler result, the span/telemetry
left behind in a callback the transport path never enters) and one
decision outright (D5). V2 keeps the seam and the verified census,
rebuilds the sketch per Gates 2–4 and the seat's Missed #10, and
replaces D5 with a construction that makes the self-target
republication loop **impossible**, not guarded (§5).

## 0. The defect in one paragraph (surviving core, restated per Gate 1)

`Coordinator.reserve_slot/1` is a bare
`GenServer.call(__MODULE__, {:reserve_slot, topic})`
(coordinator.ex:37-38 — no timeout argument, no catch, no guard;
contrast `get_stats/0`, which carries a `:noproc` catch). The
in-memory transport casts `{:transport_message, message, opts}` to
the Coordinator for any `s2.*` routing key (in_memory.ex `route/1` +
`send_to_system/3`, verified), and
`handle_cast({:transport_message, …})` (coordinator.ex:88-118)
extracts operation `"coordinate"` from type `"vsm.s2.coordinate"`
and calls `MessageHandler.handle_message/3` **in the Coordinator
process** at :115, discarding the result and returning the
pre-dispatch state. The handler's `rescue` (message_handler.ex, in
`do_handle_message/3`) binds **errors only**; a `GenServer.call`
self-call is an **exit**, raised in the Coordinator's own callback,
and it terminates the Coordinator. The 5 s call default is not a
recovery path and plays no role: on this runtime the self-call
fails fast; on a runtime without the check the same call would die
at timeout instead. Death either way (Gate 1). The exit fires at
exactly one site: `allocate_lanes/1`'s
`Coordinator.reserve_slot(lane)` (message_handler.ex:256), reached
only by operation `"coordinate"`. The `Process.whereis(Coordinator)`
guard in `allocate_lanes/1` is exactly what arms it — inside the
Coordinator, `whereis` returns the Coordinator's own pid (C4,
survives).

**Blast radius, corrected (Gate 10).** The Coordinator sits in
`Cybernetic.VSM.Supervisor` (supervisor.ex, verified): children
ordered S5 → S4 → S3 → S2 Coordinator → S1 Operational, all
`restart: :permanent`, strategy `rest_for_one`,
`max_restarts: 10, max_seconds: 60`. OTP counts **each child
restart** against the intensity, so one crashing `"coordinate"`
message costs **two** restarts (Coordinator + S1) and a steady
stream exhausts 10/60 in **~5 messages, not 10** — v1's framing
understated the per-message cost by 2×. And S1 Operational is
itself a supervisor (operational.ex: `use Supervisor`; children a
DynamicSupervisor + TelegramAgent, verified): its bounce restarts
its **whole subtree**, not one process. The restarted Coordinator's
`init/1` resets `resource_slots`, `priorities`, `attention`, and
`wait_since`, so every live lane allocation is forgotten and
capacity is silently over-issued afterwards.

## 1. What survives from v1 (verified again at `65b5c2d`)

- **Exactly one** path by which `handle_message/3` executes inside
  the Coordinator: the `{:transport_message, …}` cast (:115).
  `Coordinator.handle_message/2` (coordinator.ex:213-238) is a plain
  function that runs in its caller's process and has **no caller in
  `lib/`** (`git grep` at `65b5c2d`); the AMQP consumer's
  `dispatch(:system2, …)` runs in the consumer process (C5).
- **Exactly one** fatal operation (`"coordinate"`) and one fatal
  call (§0). `coordination_complete`'s Coordinator contact is
  `release_slot/1`, a **cast** to self (message_handler.ex,
  `release_lanes/1`) — queue-ordered after the current callback, so
  safe (C6). No other operation in the cast makes fatal contact.
- **External `reserve_slot/1` callers (C9, lib half verified; test
  half re-verified locally this pass):** in `lib/`, only
  `allocate_lanes/1`. In tests, direct calls from the test process
  in `coordinator_test.exs`, `coordinator_priority_test.exs`,
  `starvation_test.exs`, `otel_with_span_test.exs`, and
  `otel_trace_propagation_test.exs` (all confirmed by `git grep` at
  `65b5c2d`). Their contract — `:ok | :backpressure`, the
  `s2.reserve_slot` span, slot accounting in `get_stats` — is
  preserved byte-for-byte in behaviour (Gate 6).
- **`get_stats/0`'s only `lib/` caller** is
  `ControlSupervisor.audit_coordination/0`; it is not reachable
  from the handler chain (C7's handler half).
- **§2-of-v1 preservation properties (C13):** real allocation
  semantics (no fabricated results), the external contract,
  serialization by the one Coordinator mailbox, the handler's other
  entries unchanged, and state honesty in the cast (the
  post-allocation state must be threaded into `{:noreply,
  new_state}` — a fix that allocates in-process but returns the old
  state trades death for silent state loss).
- **Options B, C, D refused, E refused outright** (C15, C16, C17,
  C18 — the seat strengthened B's refusal: a `release_slot` cast
  landing before its reserve is silently discarded by
  `Map.update(slots, topic, 0, fn s -> max(s - 1, 0) end)`
  (coordinator.ex, `handle_cast({:release_slot, …})`, verified), so
  B's overtaking is not harmless; E's `coordinator_unavailable` lie
  is real and suffices to refuse it).
- **D3 (C19):** no defensive self-check in `reserve_slot/1` or
  `allocate_lanes/1`. After a correct in-process grant the transport
  path never calls `reserve_slot/1`; a masked denial would hide a
  future regression. The regression tests (§7) are the signal.

## 2. Corrections — inherited claims that failed verification

Each item names the claim, the verdict, and the correction this v2
carries. (These discharge Gate 8's honesty requirement and Gate
10's contradiction item.)

1. **V1 §1.4 vs D5 — CONTRADICTED, corrected.** V1 said in §1.4
   that Option A "neither worsens nor fixes" the self-target loop
   and in D5 that A's landing "makes it *reachable* for the first
   time." Both cannot be the build rule. The truth is D5's half:
   today `allocate_lanes/1` runs before the fan-out, so the process
   dies before any republication; A lets `handle_coordinate/2`
   finish, and the loop becomes reachable. §1.4's sentence is
   struck. This contradiction is the root of D5's refutation (C20)
   and is resolved by §5: the loop is closed in this build.
2. **V1's grants map — NOT EQUIVALENT, corrected (C14 i).**
   `coordination_lanes/1` is `Enum.map(list, &to_string/1)` over
   the target list with **no dedup** (verified): `["s1", "s1"]` is
   two allocation events with two separate `reserve_slot/1`
   outcomes, and `Enum.split_with` preserves both. One map entry
   keyed by lane cannot store both outcomes, and the handler's
   `resources_allocated` is what `release_lanes/1` later trusts —
   a collapsed answer leaks a slot or releases one never taken.
   The map is replaced by an ordered outcome list (§4, Gate 3).
3. **V1's "the `s2.reserve_slot` span still fires" — UNPRICED,
   corrected (C14 ii).** The span, both `:telemetry.execute`
   emits, and the `slot_reserved`/`backpressure` events all live
   inside `handle_call({:reserve_slot, topic}, …)`
   (coordinator.ex:120ff, verified). The transport path never
   enters that callback. The span fires on that path only if the
   whole block moves into the allocation core — now specified and
   priced in §4 (Gate 2).
4. **V1's "a new allocating operation becomes a logged denial" —
   WRONG, corrected (C14 iv in the seat's numbering; the sketch's
   fallback claim).** The grants-map fallback only covers lanes of
   the operation the cast special-cases. Any *other* operation
   keeps the default path, whose allocator is `reserve_slot/1` —
   which kills. V2's shape (§4) makes the injected path incapable
   of calling `reserve_slot/1` at all, and states the residual
   honestly: a future second allocating operation must be routed
   through the same injected entry by whoever adds it, and Bar 1's
   regression suite is the tripwire — there is no silent fallback
   to the fatal call anywhere in the new code.
5. **V1's commit-then-discard hole — REAL, corrected (seat Missed
   #2).** Under the v1 sketch, grants land in `new_state` before
   the handler runs; the handler's `rescue` can return
   `{:error, _}` after grants were written, and the cast discards
   the result — orphaned slots. (An *exit* is safe by OTP
   construction: a callback that exits never installs `new_state`.
   A rescued error is not.) V2 specifies rollback (§4, Gate 4).
6. **V1's "significant S1 operations" — OVERSTATED, corrected
   (seat Missed #7).** `System1.MessageHandler.handle_operation/2`
   calls `forward_to_coordination/2` on **every** operation
   (system1/message_handler.ex:79, verified); "if operation is
   significant" is a comment with no test behind it. Every S1
   operation is a `"coordinate"` cast to the Coordinator. This
   widens the defect's exposure, not its shape.
7. **V1 §1.3's "sync / status_request: publishes only, no
   contact" — INCOMPLETE, corrected (seat Missed #5).**
   `handle_sync/2` publishes `"s2.sync_response"` and
   `respond_with_status/2` publishes `"s2.status_response"` (when
   `meta.source_node` is set) (both verified). InMemory routes any
   `["s2", _ | _]` key back to `:system2`; both bodies carry no
   `type`/`operation`, so the follow-up cast extracts `"unknown"`
   and stops. Benign — one extra self-cast each — but they **are**
   self-deliveries, and §1.3's framing is corrected here so the
   census is exact.
8. **V1's "capacity" language — LOOSER THAN THE FORMULA,
   corrected (seat Missed #8).** `calculate_max_slots/2`
   (coordinator.ex, verified) ends in `max(1, round(slots))`
   computed **per topic** from the fair-share formula; the
   per-topic floor of 1 is not a global cap — two topics under
   `max_slots: 1` can each hold a slot. What survives: Bar 1's
   same-lane backpressure case (two grants against one lane at
   per-topic cap 1 → second is `:backpressure`) still holds,
   because it is a per-topic statement.
9. **Sibling audit — SCOPED (C11, Gate 8).** V1's §1.6 claim is
   restated at the scope actually audited: **no direct
   `GenServer.call` into its own front process in the S3, S4, or
   S5 handler modules** (the S5 `Policy` match in that grep is
   `Cybernetic.Intelligence.Policy`, a different module).
   Transitive calls through helper modules were not audited, and
   v2 does not claim them. Record-only stands (D4).
10. **WC seat aside "trap_exit is on" — WRONG, immaterial,
    corrected.** `git grep trap_exit` over coordinator.ex at
    `65b5c2d` returns nothing (re-verified this pass), and a
    GenServer does not trap exits unless it sets it. It would not
    matter if it were on: `trap_exit` governs exit signals from
    linked processes, not an exit raised in the process's own
    callback. C3's SURVIVES is unaffected.
11. **C7's open gap — CLOSED in v1's favor (orchestrator + this
    pass).** The full AMQP Publisher `handle_call({:publish, …})`
    continues to `NonceBloom.enrich_message/2`
    (lib/cybernetic/core/security/nonce_bloom.ex:74ff, verified),
    which is pure computation plus a `GenServer.cast` to
    NonceBloom's **own** server (`{:track_nonce, …}`); that file
    contains **zero** references to the Coordinator. V1's "zero
    synchronous cycles back into the Coordinator through any
    intermediary" therefore holds on the full source; the seat's
    WEAKENED on C7 was a brief-excerpt artifact.
12. **C12's baseline half — LOCALLY SUPPORTED (Gate 8 discharged
    as far as the record allows).** `failures-baseline-23.txt`
    line 1 is exactly `test S1→S2→S4 Path operational event flows
    from S1 through S2 to S4 (Cybernetic.Integration.VSMPathTest)`,
    and the mechanism v1 names for it is the code path verified in
    §0. The seat could not verify the test body from its brief;
    this v2 does not re-run it either (design-only charter). The
    forecast is therefore stated conditionally in §7 (Gate 8):
    the name retires **only if** the build's reproduction-red
    proves this exit on the pristine tree and the name goes green
    post-fix.

## 3. The two republication loops (one hazard class, two named hazards)

Both loops live in the handler's fan-out, `coordinate_systems/3`
(message_handler.ex:165-177, verified): for each target system it
publishes routing key `"#{system}.coordination"` with the payload
**unchanged except** `Map.put(payload, "coordinator", "system2")` —
in particular the payload's `"type"` survives intact. InMemory
routing is by first dot-segment, so any target whose first segment
is `s2` is delivered straight back to the Coordinator, whose cast
re-extracts the operation from the surviving `"type"`. The AMQP
leg has the same shape (topic binding `sN.#` on `cyb.commands`,
per in_memory.ex's moduledoc; the consumer's routing table maps
`"s2.coordination"` → `"coordination"`, verified in
amqp_consumer.ex). A fix at the publish site therefore covers both
transports; a fix in either transport would cover only one.

- **H1 — the `"coordinate"` fan-out loop (was v1's D5 observation;
  C8/C20).** `handle_coordinate/2` runs `coordinate_operation/2`
  (allocation) first, then — whenever `"target_systems"` is set,
  as a list or a single value, and **regardless of the allocation
  status string**, including `"backpressure"` — calls
  `coordinate_systems/3` (verified). A payload with
  `"target_systems"` containing an `s2`-first-segment target
  republishes itself: allocation, S4 forward, and fan-out repeat
  forever. The Coordinator never exits, so the supervisor
  intensity fuse (§0) **never trips**; the named lanes stay pinned
  at cap and S4 is spammed every iteration. **Today this loop is
  unreachable only because the §0 defect kills the first
  iteration.** Landing Option A without closing H1 is what ships
  the livelock — that is the C20 refutation, and it is why D5 is
  replaced, not amended (§6).
- **H2 — the `"coordination"` loop (seat Missed #4; the second
  loop the census missed entirely; re-verified this pass).**
  `handle_coordination/2` (message_handler.ex:56-72), on action
  `"coordinate"`, calls
  `coordinate_systems(Map.get(payload, :systems, []), payload, meta)`
  — **atom key only** — and **never calls `allocate_lanes/1`**
  anywhere on that path. A `"vsm.s2.coordination"` payload carrying
  `:systems` with an `s2`-first-segment entry therefore republishes
  forever **today, already live, unmasked by the defect** — no
  crash stands in front of it. Two aggravating facts, both
  verified: (i) lane derivation and fan-out already disagree about
  which key names the targets — `coordination_lanes/1` reads
  `"target_systems" | :target_systems | "systems" | :systems`,
  while `handle_coordination/2` reads `:systems` alone, so the
  string-keyed payloads the TrafficGenerator produces
  (`"systems" => ["s1", "s3", "s4"]`, verified) fan out to nobody
  from this operation; (ii) H2's producers are necessarily
  atom-keyed (internal Elixir callers / direct handler drivers),
  since JSON-decoded AMQP payloads arrive string-keyed — the loop
  is live code-path-wise, not a production-traffic claim.
  **Disposition: IN SCOPE for this build** (§5's construction sits
  on the one egress both loops share, so closing H1 while leaving
  H2 open would be bookkeeping fiction), named separately here per
  Gate 5, with its own reproduction (§7, Bar 2b). The underlying
  key-shape disagreement (atom-only `:systems` read) is **not**
  fixed in this build; it is residual R2 in §8, recommended as a
  separate queue item.

Also wider than v1 stated (seat Missed #3): the loop is not only
about the literal target `"s2"` — **any** target whose first
dot-segment is `s2` routes back (e.g. `"s2.anything"`), and every
*other* target in the same list is republished on every iteration
too. The construction in §5 is stated against the routing rule,
not against the literal string.

## 4. The redesign — Option A's seam, rebuilt sketch (Gates 2–4, 6, 9)

**The allocation core (Gate 2).** Extract the body of
`handle_call({:reserve_slot, topic}, …)` into one internal core on
the Coordinator, `allocate_slot(state, topic) -> {:ok |
:backpressure, new_state}`, which owns **everything** that body
does today: the `s2.reserve_slot` OTEL span with its attributes,
both `:telemetry.execute` emits (golden `[:cyb, :s2, :reserve]` and
legacy `[:cybernetic, :s2, :coordinator, :schedule]` /
`:pressure`), the `slot_reserved` / `backpressure` OTEL events,
the slot increment, and the `wait_since` updates of **both**
branches (granted and backpressure — Gate 4's tail). After the
extraction, `handle_call({:reserve_slot, …})` is a thin delegate:
call the core, reply with its outcome, return its state. External
callers see byte-identical behaviour (Gate 6).

**The cast's `"coordinate"` clause.** The transport cast
special-cases `"coordinate"` (as v1 sketched) and only that
operation:

1. Compute the lanes by calling the handler's own derivation —
   `MessageHandler.coordination_lanes/1`, made public (it is
   already the single deterministic derivation,
   message_handler.ex:231-250). Both sides call this one function
   on the same payload; there is no second derivation to drift.
2. Fold the lane list through `allocate_slot/2`, threading state,
   producing an **ordered outcome list** `[{lane, :ok |
   :backpressure}]` — one entry per lane element, duplicates
   preserved in order (Gate 3). No map keyed by lane anywhere in
   the design.
3. Invoke the handler through an injected entry (below) carrying
   that outcome list.
4. On the handler's return: if it is `{:error, _}`, **roll back**
   (below) before returning `{:noreply, rolled_back_state}`; on
   `:ok`, return `{:noreply, new_state}`. All other operations
   dispatch exactly as today — their only Coordinator contact is
   the safe `release_slot` cast and the benign self-casts of §2.7.

**The injected handler entry (seat Missed #10's smaller fix,
adopted).** `MessageHandler` gains an internal variant —
`handle_message/4` taking an `:allocations` option — whose
`allocate_lanes/1` replacement consumes the precomputed outcome
list **in order** (pop from the head per lane the handler derives;
the handler derives the identical list because it calls the same
`coordination_lanes/1` on the same payload) instead of calling
`Coordinator.reserve_slot/1`. Two hard properties, both
grep-provable in the build report (Gate 6): the injected path
contains **no call to `reserve_slot/1`** in any form, and if the
handler ever requests a lane beyond the list's end (impossible
while both sides share the one derivation on the same payload),
the outcome is `:backpressure` plus a `Logger.error` — a logged
denial, **never** a fallback to `reserve_slot/1`. The default
`handle_message/3` is untouched: the AMQP consumer path, the
TrafficGenerator, and direct test calls keep today's behaviour,
including calling `reserve_slot/1` from their own processes, where
it is a legitimate cross-process call.

**Rollback (Gate 4).** Grants are committed to the cast's working
state before the handler runs; a discarded handler result must not
leave them held. Rule: if the injected handler call returns
`{:error, _}`, the cast folds the granted outcomes back out —
for each `{lane, :ok}` in order, decrement that lane's count with
the same discipline `handle_cast({:release_slot, …})` uses
(`Map.update(slots, lane, 0, fn s -> max(s - 1, 0) end)`) —
before returning `{:noreply, state}`. This is exactly
reserve-then-release semantics: `wait_since` entries a grant wrote
remain, just as they do after an external reserve followed by a
release (release does not clear them today either). If the handler
*exits* rather than returning an error, no rollback code is needed
and none is written: the callback exits, `new_state` is never
installed, and OTP discards the grants with the incarnation —
stated here so nobody "fixes" it later with a catch (D3 forbids
the masked shape).

**Dispatch stays on the Coordinator mailbox (Gate 9).** Nothing is
spawned, no worker or task is introduced, no supervision changes.
Transport casts still serialize in the one mailbox; external
`reserve_slot` calls still serialize against the same state owner.
Option B's ordering/visibility/backpressure costs are not bought.

## 5. How the livelock is impossible by construction (Gate 5)

The claim is structural, and it is stated so the build report can
prove it by inspection plus one grep:

1. **One egress.** Within the S2 handler, `coordinate_systems/3`
   is the **only** function that publishes a `"*.coordination"`
   routing key (verified by `git grep` at `65b5c2d`: the handler's
   other three publish sites emit `"s2.sync_response"`,
   `"s2.status_response"`, and `"s4.intelligence"` — none of them
   re-enters a fan-out operation; the two `s2.*_response` keys
   arrive typeless and extract as `"unknown"`, §2.7). Every
   republication step of both H1 and H2 passes through this one
   function. There is no second door.
2. **Self-addressed keys are outside its codomain.** The build
   changes `coordinate_systems/3` so that a target is publishable
   only when the system its routing key addresses is **not**
   `:system2` — decided by the same first-dot-segment rule the
   transports route by (InMemory `route/1`, verified; AMQP
   `sN.#` binding). Targets failing the rule are dropped, each
   drop logged (`Logger.warning` naming the target). This is not
   a payload check that a differently-shaped payload can slip
   past: it is a property of the function's output — for **any**
   input list, on **any** payload, from **any** caller, the set
   of routing keys it emits contains no `s2.*` key.
3. **The recurrence has no step.** A self-perpetuating loop is a
   cycle: handler processing → publish → delivery to the
   Coordinator → handler processing. The cycle's only
   handler-internal edge is a `coordinate_systems/3` publish
   addressed to `s2`, and by (2) that edge does not exist in the
   rebuilt function's output set. Therefore no execution of the
   handler — through the cast, the consumer, or a direct call —
   can enqueue the follow-up message a second iteration would
   need. The loop is not guarded, throttled, or made unlikely;
   the graph edge it requires is absent by construction.
4. **The build must not grow a second door.** Bar 4 (§7)
   grep-proves the diff adds no new `"*.coordination"` publish
   site and no new publish of a caller-constructed routing key in
   the S2 handler. If a future change adds one, it re-opens this
   section's proof obligation — which is why the proof is stated
   as an invariant, not as a description of today's code.

**Denial semantics, defined (Gate 5's open half).** For
non-self targets, fan-out behaviour is **unchanged**: targets are
published on every allocation status — `"coordinated"`,
`"partially_coordinated"`, and `"backpressure"` alike — exactly as
`handle_coordinate/2` does today. Changing denial fan-out would
be a behaviour change beyond this item's defect and is not
smuggled in. The only targets ever dropped are self-addressed
ones, and coordinating S2 with itself is not a legitimate
operation being refused: S2 **is** the coordinator; a self-target
names no external system to coordinate. (On the cast path,
`"coordinator_unavailable"` cannot occur — `whereis` is the
Coordinator itself — so no denial-semantics question arises for
it there; on the consumer path it is unreachable as a fan-out
precursor for the same reason it is today: nothing about §5
changes when fan-out happens, only where it can be addressed.)

**Scope note on H2.** Because H2's republication passes through
the same single egress, §5's construction closes H2 with the same
change — one codomain rule, both loops dead. H2 is nonetheless
carried as its own named hazard (§3) with its own reproduction
(Bar 2b), per Gate 5: this build did not create it and the crash
never hid it, and the record must not pretend it was part of the
original census. What §5 does **not** fix is the atom/string key
disagreement that shapes H2's reachability (§3, residual R2).

## 6. The amended decision slate (every change from v1 flagged)

- **D1 — Restructure option: Option A. [SEAM UNCHANGED; SKETCH
  REPLACED.]** In-process allocation on Coordinator state inside
  the cast; external contract untouched. The v1 sketch (lane-keyed
  grants map, span left in `handle_call`, no rollback) is replaced
  by §4 in full. B/C/D/E refusals stand on the WC's strengthened
  reasons (§1).
- **D2 — Injection shape. [CHANGED.]** V1: grants map keyed by
  lane. V2: an **ordered outcome list** `[{lane, :ok |
  :backpressure}]` produced by folding the lanes through
  `allocate_slot/2`, consumed in order by an injected
  `handle_message/4` entry that cannot call `reserve_slot/1`
  (§4). Reason: C14(i) + Missed #1 — a lane-keyed map cannot
  represent duplicate-lane outcomes; Missed #10 — the seat's
  smaller shape (precomputed `{allocated, denied}` into a handler
  entry) is the same fix with less machinery. `coordination_lanes/1`
  becoming public is retained from v1.
- **D3 — No silent self-call guard. [UNCHANGED.]** Survives as
  C19. No self-check in `reserve_slot/1`/`allocate_lanes/1`; the
  regression suites are the signal. Extended by §4's rollback
  note: no exit-catch either — OTP's state discard is the exit
  path's rollback by construction.
- **D4 — Siblings stay untouched. [UNCHANGED in substance;
  CLAIM SCOPED.]** S3/S4/S5 change nothing. The audit claim is
  restated at its verified scope (§2.9): no direct self-call in
  the three handler modules; transitive callees unaudited and
  unclaimed (Gate 8).
- **D5 — The self-targeting payload. [REFUTED IN V1; REPLACED —
  the headline change.]** V1 recommended (i): record H1 as a named
  residual and land A anyway. The WC refuted it (C20): landing A
  is precisely what makes H1 reachable, and a livelock trips no
  supervisor fuse, so "record it on the receipt" is how it ships.
  V2: **H1 is closed in this build** by §5's construction;
  fan-out on denial is preserved for non-self targets (defined in
  §5); the §1.4/D5 contradiction is struck (§2.1). Options (ii)
  separate-item and (iii) fold-in-as-validation are both
  superseded: (iii)'s intent is adopted but its mechanism is
  replaced — not payload validation at the cast, but a codomain
  property of the sole fan-out egress, which is what makes the
  loop impossible rather than rejected case-by-case.
- **D6 — WC. [DONE.]** The cross-family pass ran (Grok seat,
  2026-12-02), Jay adopted all 10 gates 21:40 CT, and this v2 is
  written to them. Each gate is discharged at: G1 §0/Bar 1; G2 §4;
  G3 §4/Bar 3; G4 §4/Bar 3; G5 §5/Bar 2; G6 §4/Bars 4–5;
  G7 Bar 1; G8 §2.9/§2.12/Bar 6; G9 §4/Bar 5; G10 §0/§2.1.
- **D7 — Baseline expectation. [CHANGED from a flat forecast to a
  conditional one.]** V1: "23 → 22, adopt." V2 (Gate 8): the
  forecast is **23 → 22, conditional** — the VSMPathTest
  S1→S2→S4 name retires only if the build's reproduction-red
  proves the self-call exit on pristine `65b5c2d` and the name is
  green post-fix under the flake protocol (§7). If the
  reproduction shows a different failure for that name, the
  forecast is 23 → 23 and the name stays, reported plainly. No
  other baseline name is expected to move: §3's loop fixes touch
  no name in `failures-baseline-23.txt` (the 23 names were
  re-read this pass; none is a fan-out/loop failure), and the new
  suites add tests, not baseline names.
- **D8 — Second loop (H2) disposition. [NEW.]** In scope for this
  build, closed by §5's shared-egress construction, named
  separately, with its own reproduction bar (Bar 2b). Reason: it
  is already live today; the build's fix sits on the egress it
  shares with H1; queuing it separately while changing that exact
  function would leave a known livelock in code this build
  touches. The atom/string key disagreement beneath it is **not**
  fixed here (residual R2, §8).
- **D9 — Denial fan-out semantics. [NEW, forced by Gate 5.]**
  Fan-out to non-self targets happens on every allocation status,
  as today (§5). Only self-addressed targets are dropped, logged.
  Reason: Gate 5 requires the question answered before build;
  preserving current external behaviour is the conservative half
  of that answer, and §5 gives the reasoning.
- **D10 — Rollback semantics. [NEW, forced by Gate 4.]** On an
  injected-handler `{:error, _}` return, granted outcomes are
  folded back out with release discipline before the cast replies
  (§4); `wait_since` grant entries remain, matching
  reserve-then-release. On handler exit, no code — OTP discards
  the uninstalled state. Reason: Gate 4; a discarded result must
  not leave slots held.

## 7. Build bars (exact, in the established style)

**Exact diff bar.** The build touches exactly **two lib files**
plus **one new test file**, and nothing else:

1. `lib/cybernetic/vsm/system2/coordinator.ex` — extract
   `allocate_slot/2` (span, both telemetry emits, both branches'
   state updates) from `handle_call({:reserve_slot, …})`, which
   becomes a delegate; the transport cast gains the `"coordinate"`
   clause of §4 (lane derivation via the handler's public
   `coordination_lanes/1`, ordered outcome fold, injected handler
   call, rollback on `{:error, _}`, threaded `{:noreply,
   new_state}`). All other cast clauses byte-identical.
2. `lib/cybernetic/vsm/system2/message_handler.ex` —
   `coordination_lanes/1` made public; the injected
   `handle_message/4` variant whose allocation consumes the
   ordered outcome list and contains no `reserve_slot/1` call;
   `coordinate_systems/3` gains §5's codomain rule (self-addressed
   targets dropped + logged). No other behaviour change: default
   `handle_message/3`, `allocate_lanes/1`'s default path,
   `release_lanes/1`, and every other operation are untouched.
3. One **new** test file (Bar 1's suite). **No existing test file
   is edited**; no supervision, boot, config, or transport file
   changes; the AMQP consumer path and `Coordinator.handle_message/2`
   are out of scope, as are S3/S4/S5 (D4).

**Bar 1 — Reproduction-red first (Gates 1, 7).** Before any lib
change, a new suite (suggested:
`test/cybernetic/vsm/system2/coordinator_transport_dispatch_test.exs`)
drives a `"coordinate"` message **through the Coordinator's cast**
— via `Transport.InMemory.publish("cyb.commands", "s2.coordinate",
msg, …)` (the production-shaped path; if the build substitutes a
direct `GenServer.cast`, the report must say so and why) — with
the transport set to InMemory and the test process as collector.
It waits until the cast has run (bounded poll on observable
effects, not a bare sleep assertion), then asserts: **(a)** the
Coordinator pid captured before is unchanged and alive; **(b)**
via `get_stats/0`, the slot was really allocated (the lane at 1);
**(c)** via the collector, the `s4.intelligence` message arrived
carrying `coordination_data` with the allocation in
`resources_allocated`; **(d)** a second identical message at
per-topic cap (`max_slots: 1`, single lane — §2.8) reports
backpressure **as observed through `get_stats/0` (count stays 1)
and through the second message's collected `coordination_data`
(status `"backpressure"`, lane in `resources_denied`)** — a cast
returns `:ok` and drops the handler result, so these are the only
honest observation channels, and the test must use both (Gate 7);
**(e)** a following `coordination_complete` cast whose
`resources_allocated` equals the lanes actually granted releases
the slot (stats back to 0). Run against pristine `65b5c2d`, this
test **must fail because the Coordinator pid changes** (the
self-call exit of §0) **or because the collector never sees the
S4 message** (Gate 1); the red output is saved as build evidence.
Pid-unchanged **alone** must not be able to pass a no-allocation
stub — (b) and (c) are the load-bearing assertions (Gate 7). A
test that calls `handle_message/3` from the test process proves
nothing about this item and does not satisfy the bar.

**Bar 2 — Loop reproductions (Gate 5).** Two further cases in the
same new suite:
- **2a (H1).** A `"coordinate"` cast with `"target_systems" =>
  ["s2", "s3"]`. On pristine `65b5c2d` this dies at allocation
  (the §0 defect masks H1) — the case is red there for that
  reason, disclosed as such. Post-fix it must be green with
  bounded assertions: exactly one `s4.intelligence` collected;
  the `s3` fan-out delivered exactly once (collector
  `:system3_message` count == 1); **no** `:system2_message`
  self-delivery collected; the lane allocated exactly once
  (`get_stats` == 1); Coordinator pid unchanged. A second case
  with `"target_systems" => ["s2"]` alone asserts the same with
  zero fan-out deliveries.
- **2b (H2).** The already-live loop, reproduced as evidence
  before the fix: drive `handle_coordination`-shaped input — a
  `"vsm.s2.coordination"` message with `"action" => "coordinate"`
  and **atom-keyed** `:systems => ["s2"]` — through the cast in a
  **containment harness** (the drive runs under a supervisor the
  test can kill, or the assertion counts collector
  `:system2_message` deliveries within a bounded window and then
  terminates the loop by stopping the Coordinator). On pristine
  `65b5c2d` the expected red is **≥ 2 self-deliveries inside the
  window** (the loop, live) — captured as evidence, harness
  killed, disclosed unsoftened in the build report; this case
  must never be left running unbounded against any tree.
  Post-fix: exactly **0** self-deliveries, exactly one processing
  of the message, Coordinator pid unchanged, and a companion case
  `:systems => ["s2", "s3"]` delivers to `s3` exactly once.

**Bar 3 — Multiplicity and rollback (Gates 3, 4).** In the same
suite: (i) lanes `["s1", "s1"]` with per-topic capacity ≥ 2
allocate **two** slots (`get_stats` shows the lane at 2), the
collected `coordination_data.resources_allocated` is
`["s1", "s1"]`, and a `coordination_complete` carrying that exact
list releases both (stats to 0) — the map-collapse failure mode
is directly observable here; (ii) lanes `["s1", "s1"]` at
per-topic cap 1 yield outcomes `[:ok, :backpressure]` in order
(allocated `["s1"]`, denied `["s1"]`, via `coordination_data`);
(iii) **rollback:** a `"coordinate"` payload engineered so the
handler returns `{:error, _}` **after** a grant — the verified
deterministic shape is `"target_systems" => %{}` (a non-list,
non-binary value: lane derivation falls through to the topic
lane and grants it, then the fan-out's string interpolation of
the map raises `Protocol.UndefinedError`, which
`do_handle_message/3`'s rescue converts to `{:error, _}`) —
asserts `get_stats` returns to 0 granted slots afterwards and the
Coordinator pid is unchanged. If the build finds this shape
unreachable for a reason this design missed, it must substitute
another *post-grant rescued-error* shape and name it in the
report; a rollback asserted only by code inspection does not
satisfy the bar.

**Bar 4 — Structural proofs, scoped (Gate 6).** The build report
grep-proves, **scoped to the cast/injected path** (a repo-wide
`GenServer.call` grep will still see `reserve_slot/1`'s public
definition at coordinator.ex:38 — that hit **is** the preserved
contract, not a failure): the cast's coordinate clause calls
`allocate_slot/2` and the injected handler entry; the injected
allocation path contains no `reserve_slot/1` call; no
rescue/catch of the self-call exit anywhere in the diff; no
`:skip`, tags, or gating on the new suite or on VSMPathTest; and
(§5.4) the diff adds no new `"*.coordination"` publish site and
no caller-constructed routing-key publish in the S2 handler.

**Bar 5 — Targeted suites green + external contract (Gates 6,
9).** The new suite; `message_handler_coordination_test.exs`
(all 5 — external allocation, backpressure,
`coordinator_unavailable`, release cycle); `coordinator_test.exs`;
`coordinator_priority_test.exs`; `starvation_test.exs`;
`vsm_path_test.exs`; `otel_with_span_test.exs` +
`otel_trace_propagation_test.exs` (the `s2.reserve_slot` span now
fires on **both** the external path and the transport path, with
the same attributes/events — the transport-path span is asserted,
not assumed). The external backpressure and
`coordinator_unavailable` cases are re-run **from a process that
is not the Coordinator** (Gate 9) — they already are, by
construction of those suites, and the report says so explicitly.
`reserve_slot/1`, `release_slot/1`, `get_stats/0` signatures and
replies are unchanged; both telemetry emits still fire from
`handle_call({:reserve_slot, …})` via the core (proven by the
OTEL suites, not by inspection).

**Bar 6 — Full-suite accounting (Gate 8; flake-control
protocol).** Failure set ⊆ `failures-baseline-23.txt` **minus**
the VSMPathTest S1→S2→S4 name — the conditional forecast of D7:
**23 → 22 if** Bar 1's red proved this exit on the pristine tree
and the name is green here; otherwise the name stays and the
accounting is reported as 23 → 23 with the reason named. Any
extra name is handled under the flake-control protocol —
tree-identity proof plus isolation re-runs, disclosed by name,
unsoftened — with VSMPathTest's documented rotating flake family
explicitly distinguished from this item's name (§2.12). Failure
lists saved as `failures-q34-branch.txt` / `failures-q34-merge.txt`;
a new canonical `failures-baseline-22.txt` is written at merge
only if the conditional forecast lands. **Two consecutive
full-suite runs** with the same accounting, because the defect's
neighbourhood carries that flake family.

**Bar 7 — BOOT_OK soak.** `boot_check.exs` (`mix run --no-start`,
the audit workspace's script) on branch and merged tree, per
program pattern. The redesign changes no supervision and no boot
child; the soak is cheap proof of exactly that, and it must show
the Coordinator alive at soak end.

## 8. Reviser picks and residuals

**Reviser picks (mine, optional, never gates — rule on any of
them; the build proceeds without them if unruled):**

- **RP1 — Injected entry's name and shape:** `handle_message/4`
  with an `:allocations` keyword option, defaulting to today's
  behaviour when the option is absent. Alternative considered: a
  separately named public function (clearer at the call site,
  wider API surface). I pick the option-carrying variant because
  `do_handle_message/3`'s rescue and telemetry span stay shared
  by construction rather than by duplication.
- **RP2 — `allocate_slot/2` stays private** (`defp`) to the
  Coordinator: its only callers are the module's own `handle_call`
  delegate and cast clause. Making it public would invite a
  future external caller to bypass the mailbox discipline the
  design exists to preserve.
- **RP3 — Self-target drop signal:** `Logger.warning` naming the
  dropped target, once per dropped target per fan-out. No new
  telemetry event: the drop is a routing invariant firing, not an
  operational metric, and a telemetry name invented here would
  need its own contract review (this program has a telemetry
  queue item's worth of scar tissue on exactly that).
- **RP4 — Bar 2b's containment:** the reproduction harness counts
  collector deliveries in a bounded window and then stops the
  Coordinator to kill the loop, rather than running the loop in a
  spawned task — stopping the Coordinator is the more honest
  containment because the loop *is* the Coordinator's mailbox,
  and the report must show the pid change that stopping causes
  as harness action, not as defect evidence.

**Named residuals (not fixed in this build, not silently
dropped):**

- **R1 — Benign self-casts.** `s2.sync_response` /
  `s2.status_response` self-deliveries (§2.7): one extra cast
  each, extracting as `"unknown"` and stopping. Recorded on the
  Q-34 receipt; no action proposed.
- **R2 — The target-key disagreement.** `handle_coordination/2`
  reads `:systems` (atom) alone while `coordination_lanes/1`
  reads four key spellings (§3). Post-§5 this is a reachability
  wart, not a livelock — but string-keyed `"coordination"`
  payloads silently fan out to nobody, which is its own latent
  dishonesty. **Recommended: a separate queue item** (the
  coordinator annotates the queue; this design only names it).
- **R3 — Sibling pattern.** The S3/S4/S5 in-process dispatch
  shape at its audited scope (§2.9): a latent hazard class with
  no live self-call. Recorded; no change proposed (D4).

## 9. Expected end state

The Coordinator survives its own transport dispatch: an S1
operational event forwards to S2, allocates a real lane from live
Coordinator state through the same allocation core external
callers use, forwards intelligence to S4, and releases on
completion — pid, state, and the `rest_for_one` tree untouched.
Duplicate lanes allocate and release with their multiplicity
intact; a handler error after a grant leaves no slot held; and
no payload, from any entry point, can make the handler republish
a coordination message to its own system — the edge that loop
requires does not exist in the fan-out's output. The honest
baseline goes **23 → 22** if Bar 1's red and Bar 6's conditions
land as forecast. Q-34 closes at merge with the receipt naming
the baseline outcome, residuals R1–R3, and the sibling-audit
scope (§2.9).

## 10. Ruling slate — the approval asked for next

**One approval is asked: approve this v2 design (Option A's seam
as rebuilt in §§4–5, decisions D1–D10 as amended, Bars 1–7 as the
build's bars) and authorize the Q-34 build on it, as
recommended.** Reviser picks RP1–RP4 ride along unless Jay rules
any of them down; residual R2's separate queue item is created by
the coordinator on this approval, not by the build. Nothing else
is asked, and nothing is built before this approval lands.
