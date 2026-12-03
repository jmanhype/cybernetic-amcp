# REFUTATION BRIEF — SLATE-L3 / Q-34 Design (S2 Coordinator self-call), cybernetic-amcp

## HARD CONSTRAINTS — READ FIRST, THEY OVERRIDE EVERYTHING ELSE

- **NO TOOLS. NONE.** Do not call any tool, do not attempt to read any file, do
  not run any command, do not search anything. You have NO repository access and
  none is needed: this brief is SELF-CONTAINED — the full design text and every
  code excerpt its claims rest on are pasted below, verbatim from the repository
  at commit `65b5c2d`.
- Answer from the brief text alone, in ONE response. If you believe a claim
  cannot be judged from the excerpts provided, say so explicitly for that claim
  (verdict: UNVERIFIABLE FROM BRIEF) instead of reaching for a tool.
- A previous seat in this program burned its entire turn budget on tool calls
  and produced one sentence. Do not repeat that. Your whole deliverable is the
  written review specified at the end of this brief.

## Your mandate

You are the adversarial reviewer in a weaponized-curiosity (WC) refutation pass.
Your mandate is to REFUTE the design document below, not to praise it. It was
written by a Claude-family agent; you are a different model family (xAI Grok),
seated precisely so you do not share its blind spots. Assume the design is wrong
until the code excerpts prove it right.

The design concerns an Elixir/OTP system. The claims turn on OTP semantics
(GenServer.call to self, exits vs errors, cast-to-self ordering, rest_for_one
restart scope, supervisor restart intensity), and on whether the recommended
restructure (Option A) actually preserves the properties the design says it
preserves.

## Claims to classify

Classify EACH of C1–C21 as SURVIVES / WEAKENED / REFUTED (or UNVERIFIABLE FROM
BRIEF), with code-cited reasons. Do not skip any.

- **C1** — `Coordinator.reserve_slot/1` (coordinator.ex:37-38) is a bare
  `GenServer.call(__MODULE__, {:reserve_slot, topic})`: no timeout argument
  (5 s default), no self-call guard, no catch.
- **C2** — `handle_cast({:transport_message, message, opts}, state)`
  (coordinator.ex:88-118) extracts the operation (type `"vsm.s2.coordinate"` →
  `"coordinate"` at :92-93, fallback to the `operation` field at :107-109) and
  at :115 calls `MessageHandler.handle_message/3` IN the Coordinator process,
  discards the result, and returns `{:noreply, state}` with the pre-dispatch
  state.
- **C3** — The handler's `rescue` catches errors only, not exits; a
  GenServer.call self-exit is an exit, so nothing in the handler (including the
  `:telemetry.span` wrapper) softens it.
- **C4** — The `"coordinate"` path reaches `allocate_lanes/1`
  (message_handler.ex:252-263), whose `Process.whereis(Coordinator)` guard at
  :253-256 is exactly what arms the self-call from inside the Coordinator (the
  guard protects only the no-Coordinator case).
- **C5** — There is EXACTLY ONE path by which `handle_message/3` executes
  inside the Coordinator (the transport cast). `Coordinator.handle_message/2`
  (coordinator.ex:213-238) is a plain function executing in its caller's
  process and has NO callers in `lib/`.
- **C6** — Operation reachability inside the cast: ONLY `"coordinate"` is
  fatal. `coordination_complete` contacts the Coordinator only via
  `release_slot/1`, a cast — safe from inside (enqueued, processed after the
  current cast returns, ordering/state correct). `coordination`, `sync`,
  `status_request`, `priority_update`, and unknown operations make no
  Coordinator contact that can kill it.
- **C7** — The complete self-call census of the handler chain: exactly one
  fatal call (`reserve_slot`), one safe self-cast (`release_slot`), zero other
  self-calls, and zero synchronous cycles back into the Coordinator through any
  intermediary. The publish chain's only synchronous hop lands on the AMQP
  Publisher (a different process that never calls the Coordinator); the
  in-memory publish chain is cast-only. `Coordinator.get_stats/0` is NOT
  reachable from the handler chain (its only lib caller is
  ControlSupervisor.audit_coordination/0, in that process).
- **C8** — The noted observation: `coordinate_systems/3` publishes
  `"#{system}.coordination"` per target; a payload naming `s2` as its own
  target would loop back into the Coordinator as `"coordinate"` again — a
  self-perpetuating allocation loop that today dies on its first iteration.
- **C9** — In `lib/`, `allocate_lanes/1` is the ONLY caller of `reserve_slot/1`;
  all other callers are tests calling from their own processes (legitimate
  external calls). The external contract (`:ok | :backpressure`, the
  `s2.reserve_slot` span, slot accounting via `get_stats`) is pinned by passing
  suites.
- **C10** — Blast radius: the Coordinator sits in a `rest_for_one` tree ordered
  S5 → S4 → S3 → S2 Coordinator → S1 Operational, `restart: :permanent`; a
  Coordinator exit therefore also restarts S1, and the restarted Coordinator's
  `init/1` resets `resource_slots`, `priorities`, `attention`, `wait_since` —
  every live lane allocation is forgotten and capacity is silently over-issued
  afterwards. A steady stream of `"coordinate"` transport messages can burn
  `max_restarts: 10, max_seconds: 60` and take the whole VSM supervisor down.
- **C11** — Siblings S3 Control, S4 Intelligence, S5 Policy run handlers
  in-process from identical `{:transport_message, …}` casts, but NONE of their
  handler chains calls its own front process: the pattern is a latent hazard
  class, not a live defect, anywhere else.
- **C12** — Exactly one of the 23 baseline failures is this defect:
  `test S1→S2→S4 Path operational event flows from S1 through S2 to S4
  (Cybernetic.Integration.VSMPathTest)`, by the mechanism: S1 forwards via
  in-memory transport → cast to Coordinator → Coordinator dies at lane
  allocation → S4 leg never happens. The honest baseline expectation after a
  correct fix is 23 → 22.
- **C13** — The §2 preservation properties: (1) allocation must read/mutate
  live Coordinator state (allocated slots stay allocated until
  `coordination_complete`); (2) the external contract must survive unchanged;
  (3) allocation is race-free BECAUSE one mailbox serializes both transport
  casts and external `reserve_slot` calls; (4) the handler's other entry points
  (AMQP consumer, direct calls) must stay behaviourally unchanged; (5) the cast
  currently returns the pre-dispatch state, which is correct ONLY because the
  handler was never supposed to mutate Coordinator state directly.
- **C14** — Option A (RECOMMENDED) is sound: extract
  `allocate_slot(state, topic) -> {:ok | :backpressure, new_state}` from
  `handle_call({:reserve_slot, …})`; the cast pre-computes lanes via a newly
  public `MessageHandler.coordination_lanes/1`, allocates in-process threading
  state, and invokes the handler with an injected allocator answering from a
  grants map; the default allocator is exactly today's `reserve_slot/1` call,
  so consumer/test paths are untouched. A lane missing from the grants map is
  claimed IMPOSSIBLE while both sides use the same `coordination_lanes/1`, and
  if it happened would answer `:backpressure` + log, never a self-call. The
  `s2.reserve_slot` span still fires, around the in-process allocation.
- **C15** — Option B's priced costs are real and decisive: worker/task dispatch
  loses operation ordering (a `coordination_complete` can overtake the
  `coordinate` it completes), makes handler errors invisible by default, needs
  a backpressure policy for spawn-per-message, and needs explicit OTEL context
  hand-off.
- **C16** — Option C's priced costs are real and decisive: splitting slot state
  into a LaneAllocator process breaks standalone-Coordinator test setups unless
  they change, changes `rest_for_one` boot order (BOOT_OK must re-prove), and
  makes `get_stats` a non-atomic two-process read.
- **C17** — Option D (ETS) is correctly rejected: it replaces mailbox
  serialization with hand-rolled ETS atomicity and dissolves the GenServer's
  state ownership — a bigger semantic change than the defect.
- **C18** — Option E (handler-side self-check returning
  `coordinator_unavailable`) is correctly rejected outright: it converts a
  death into a lie and silently breaks the S1→S2 leg while turning the
  baseline name green.
- **C19** — Decision D3 is right: do NOT add a defensive self-check in
  `reserve_slot/1` or `allocate_lanes/1` after Option A; a loud death plus the
  regression test is a better signal than a masked denial.
- **C20** — Decision D5's recommendation (record the C8 loop hazard as a named
  residual, don't fix it in this build) is right — including its premise that
  Option A makes the loop REACHABLE for the first time.
- **C21** — The §6 build bars are adequate: bar 1's reproduction test (drive a
  `"coordinate"` message through the cast; assert pid unchanged, slot really
  allocated, S4 forward published, backpressure at max_slots, release on
  completion; must fail red on pristine `65b5c2d` with the self-call exit)
  actually proves the fix; bar 4's grep-proof (no `GenServer.call` from the
  Coordinator to itself on any path; no rescue/catch of the self-call exit)
  closes the masked-green hole; bars 5–7 (baseline 23→22 accounting, BOOT_OK,
  two consecutive full runs) are sufficient.

## Specific attack orders

1. **Verify the kill mechanism from OTP first principles.** A GenServer
   process executing `GenServer.call` to its own registered name from inside
   `handle_cast`: what exactly happens, in what process, with what exit reason?
   Does the call "exit in the caller before any message is enqueued" as the
   design says? Does the 5 s default timeout play any role? Is there ANY way
   the Coordinator survives (e.g. does GenServer machinery catch callback
   exits)?
2. **Attack the census (C5, C6, C7) for completeness.** Read every excerpt:
   are there other Coordinator contacts reachable from `handle_message/3` —
   through the publish chain, the S4 forward, `coordinate_systems`,
   `handle_sync`'s response publish (where does `s2.sync_response` route?),
   telemetry, or anything the design's table omits? Is the cast-to-self in
   `release_lanes` really order-safe when a `coordinate` and a
   `coordination_complete` arrive back to back? Does `handle_message/2`
   (coordinator.ex:213-238) really have no dangerous caller?
3. **Attack Option A (C14) hardest.** (a) The cast pre-allocates BEFORE the
   handler runs: trace `handle_coordinate`/`coordinate_operation` in the
   excerpt — is there validation or branching between entry and
   `allocate_lanes` such that pre-allocation could allocate slots for a
   message the handler would have rejected, or allocate and then the handler
   errors/raises, leaking slots that today would never have been allocated
   (today the crash at least resets state)? (b) The grants-map claim: the
   handler derives lanes from the payload inside `allocate_lanes` — is
   `coordination_lanes/1` really the single deterministic derivation both
   sides would use, with identical inputs available in the cast? (c) The span:
   today the `s2.reserve_slot` span fires inside `handle_call({:reserve_slot,
   …})` — under A, on the transport path, `handle_call` never runs; is the
   design's "span still fires" claim actually delivered by the sketch, or does
   it require work the design hasn't priced? (d) State threading: the cast
   currently DISCARDS the handler result and returns pre-dispatch state — under
   A, does anything else in the handler path mutate or depend on Coordinator
   state that the threaded `new_state` would miss (e.g. the `release_slot`
   self-cast enqueued during the same dispatch — when does it land relative to
   the threaded return)? (e) Serialization: does A really preserve C13(3)?
4. **Attack the blast-radius claims (C10).** `rest_for_one` semantics: given
   the child order in supervisor.ex, exactly which children restart when the
   Coordinator exits? Is S1 really after S2 in the child list? Does restart
   intensity accounting work as the design says (each Coordinator death =
   how many restarts counted against max_restarts 10/60 s — the Coordinator
   only, or Coordinator+S1)? Is "capacity silently over-issued" the right
   characterization of the state reset?
5. **Attack the option pricing (C15, C16, C17) and the rejections (C18, C19).**
   Is B's ordering objection decisive, or does slot accounting inside the
   Coordinator already make overtaking harmless? Is C really as expensive as
   priced — or is A actually the riskier change because it couples the
   Coordinator to handler internals? Is there an option the design never
   considered that dominates A?
6. **Attack the decisions D1–D7 and the build bars (C21).** Especially: bar 1
   drives the message through the cast — does the test as specified actually
   distinguish "fixed" from "masked" (Option E would pass (a) pid-unchanged;
   which assertions catch it)? Is D5's "record only" defensible given C20's
   premise that A makes the loop reachable? Is 23→22 the right expectation —
   could the VSMPathTest name be failing for more than this one mechanism?
7. **Hunt for what the design missed entirely** — any self-call, exit path,
   state-loss path, or interaction in the excerpts that the design does not
   mention.

## Output format (required)

- One-paragraph executive summary: does the kill chain survive? does the
  recommendation survive?
- A verdict table: C1–C21, each SURVIVES / WEAKENED / REFUTED / UNVERIFIABLE
  FROM BRIEF, one-to-three sentences of code-cited reasoning each.
- A section "What the design missed" (may be empty only if you genuinely found
  nothing — say so explicitly).
- A numbered gate list: conditions a v2 design must satisfy before a build.
- NO tool calls. NO preamble about your process. The review text IS the
  deliverable.

---

# THE DESIGN (full text)

# Q-34 Design — S2 Coordinator kills itself on its own transport dispatch

**Queue:** Q-34 (`amcp-tejw`), OPEN. Created from the closing slate (Jay's ruling, 2026-12-02: line 3 ruled QUEUE "as recommended"); source finding is `BASELINE-23-TRIAGE.md` Seam C (proposed item 3, never ruled before the slate).
**Repo:** jmanhype/cybernetic-amcp @ `65b5c2d` (census commit = current main; read via `git show`/`git grep` at that commit from `~/workspace/amcp-merge` — the shared clone's checkout was not switched, no branch created, no code changed).
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 / Q-item pattern.
**Charter:** verify the Seam C defect at `65b5c2d`; trace **every** path by which `System2.MessageHandler.handle_message/3` executes inside the Coordinator process; enumerate **every** self-call reachable from it (not just `reserve_slot`); establish which callers legitimately call `reserve_slot/1` from **outside**; price the dispatch-restructure options; recommend one.

**Headline:** the slate's claim verifies exactly, and the full census narrows it to a sharper shape than the triage stated. There is **exactly one** path by which the handler executes inside the Coordinator (the `{:transport_message, …}` cast, coordinator.ex:88–118), **exactly one** operation that reaches the fatal call (`"coordinate"`), and **exactly one** fatal self-call in the entire handler chain (`Coordinator.reserve_slot/1`, a synchronous `GenServer.call` to itself). Every other Coordinator contact in the chain is either a cast (safe from inside) or a call to a *different* process (safe). The defect is therefore fixable by restructuring one dispatch leg, not by redesigning the handler — and the cheapest honest restructure (Option A, §4) keeps allocation synchronous, serialized, and in the Coordinator's own state, with no new process and no supervision change.

**Why "kills itself" understates the blast radius.** The Coordinator sits under `Cybernetic.VSM.Supervisor` (`lib/cybernetic/vsm/supervisor.ex`) with `restart: :permanent` in a **`rest_for_one`** tree, ordered S5 → S4 → S3 → **S2 Coordinator** → S1 Operational. A Coordinator exit therefore also restarts S1 Operational, and the Coordinator's replacement starts from `init/1` — `resource_slots`, `priorities`, `attention`, and `wait_since` are all reset, so every live lane allocation is forgotten (capacity is silently over-issued afterwards, the inverse of a leak). One transport-delivered `"coordinate"` message costs the tree one Coordinator + one S1 restart and all coordination state; a steady stream of them (the normal S1→S2 flow — see §1.3) can burn the supervisor's `max_restarts: 10, max_seconds: 60` and take the whole VSM supervisor down.

---

## 1. Verified census at `65b5c2d`

### 1.1 The defect, line by line

| Site | Code (verified) |
|---|---|
| `lib/cybernetic/vsm/system2/coordinator.ex:37-38` | `def reserve_slot(topic), do: GenServer.call(__MODULE__, {:reserve_slot, topic})` — no timeout argument (5 s default), no self-call guard, no `catch` |
| `coordinator.ex:88-118` | `handle_cast({:transport_message, message, opts}, state)` extracts the operation from the message `type` (mapping `"vsm.s2.coordinate"` → `"coordinate"` at :92-93, with fallback to the `operation` field at :107-109) and at **:115** calls `Cybernetic.VSM.System2.MessageHandler.handle_message(operation, message, meta)` **in the Coordinator process**, discarding the result and returning `{:noreply, state}` (state unchanged — see §1.4) |
| `lib/cybernetic/vsm/system2/message_handler.ex:8-21` | `handle_message/3` wraps `do_handle_message/3` in a `:telemetry.span`; its `rescue` (message_handler.ex, in `do_handle_message`) catches **errors only — not exits**. A `GenServer.call` self-exit is an exit, so nothing in the handler softens it |
| `message_handler.ex:195-227` | `"coordinate"` → `handle_coordinate/2` → `coordinate_operation/2` → `allocate_lanes/1` |
| `message_handler.ex:252-263` | `allocate_lanes/1`: if `Process.whereis(Coordinator)` is non-nil, `Enum.split_with(lanes, fn lane -> Coordinator.reserve_slot(lane) == :ok end)` at **:256**. Inside the Coordinator, `whereis` returns the Coordinator's **own pid** — the guard that protects the no-Coordinator case is exactly what arms the self-call in this case |
| `coordinator.ex:120ff` | `handle_call({:reserve_slot, topic}, _from, state)` — the handler that can never be reached from this path, because the call exits in the caller (`** (EXIT) … process attempted to call itself`) before any message is enqueued |

The triage's isolation evidence stands as the execution proof: `GenServer.call(Cybernetic.VSM.System2.Coordinator, {:reserve_slot, "s1"}, 5000) — process attempted to call itself`, reproduced in both isolation runs (`BASELINE-23-TRIAGE.md`, Seam C). This census did not re-run it (design-only charter); the build's first bar (§6) re-proves it red on the pristine tree.

### 1.2 Every path by which `handle_message/3` executes inside the Coordinator process

**Exactly one.**

1. **`Coordinator.handle_cast({:transport_message, message, opts})` (coordinator.ex:115)** — the in-memory transport leg. `Cybernetic.Transport.InMemory.publish/4` (in_memory.ex:77) casts `{:transport_message, message, opts}` to the addressed system's front GenServer; for `:system2` that is the Coordinator (in_memory.ex, `send_to_system`). Any publisher can reach it: most importantly `System1.MessageHandler.forward_to_coordination/2` publishes `"s2.coordinate"` with type `"vsm.s2.coordinate"` for significant S1 operations — the ordinary S1→S2 production-shaped flow, not an exotic corner.

And the near-miss that is **not** a path:

2. **`Coordinator.handle_message/2` (coordinator.ex:213-238, "Test interface")** also calls `MessageHandler.handle_message/3` (:237) — but it is a plain function: it executes in **its caller's** process, not the Coordinator's. `git grep` at `65b5c2d` finds **no caller of it anywhere in `lib/`**; its callers are tests and external drivers, all running in their own processes, where `reserve_slot/1` is a normal cross-process call. It becomes dangerous only if code *inside* the Coordinator ever calls it — nothing does today. The build must not introduce such a call, and §6's bars keep this entry point's contract unchanged.

All other handler entries run outside the Coordinator and are safe (§1.5): the AMQP consumer's `dispatch(:system2, …)` (amqp_consumer.ex:124-131, consumer process), the archeology `TrafficGenerator` / `MockPublisher` (caller's process), and direct calls from tests.

### 1.3 Operation-by-operation reachability (inside the cast)

The cast can deliver any operation the type/operation extraction yields. Traced through `do_handle_message/3`:

| Operation | Handler path | Coordinator contact | From inside the Coordinator |
|---|---|---|---|
| **`coordinate`** | `handle_coordinate` → `coordinate_operation` → `allocate_lanes` | **`reserve_slot/1` — `GenServer.call` to self** | **FATAL — the defect** |
| `coordination_complete` | `handle_coordination_complete` → `release_lanes` (message_handler.ex:267-279) + S4 forward | `release_slot/1` — `GenServer.cast` to self (message_handler.ex:274) | Safe: a cast to self enqueues and is processed after the current cast returns; ordering and state threading are correct |
| `coordination` | `handle_coordination` → (action `"coordinate"` only) `coordinate_systems` | none — publishes only | Safe |
| `sync` | `handle_sync` | none — publishes `s2.sync_response` | Safe |
| `status_request` | `handle_status_request` → `respond_with_status` | none — publishes or no-ops | Safe |
| `priority_update` | `handle_priority_update` | none | Safe |
| `default` / unknown | log / `{:error, :unknown_operation}` | none | Safe |

So the fatal surface is one operation wide — but it is the operation the whole S1→S2 leg exists to deliver (type `"vsm.s2.coordinate"`, produced by S1's `forward_to_coordination`).

### 1.4 Complete self-call audit of the handler chain

Every `GenServer.call` reachable from `MessageHandler.handle_message/3`, classified:

| # | Call | Target process | Self-call from Coordinator? |
|---|---|---|---|
| 1 | `Coordinator.reserve_slot/1` (message_handler.ex:256) | Coordinator | **YES — fatal** (§1.1) |
| 2 | `Coordinator.release_slot/1` (message_handler.ex:274) | Coordinator — but a **cast** | No (async, queued) |
| 3 | `Transport.Behaviour.publish/4` → `Transport.AMQP.publish/4` → `Core.Transport.AMQP.Publisher.publish/4` = `GenServer.call(Publisher, {:publish, …}, 5000)` (publisher.ex:52ff), with a `:noproc` catch returning `{:error, :publisher_not_available}` | AMQP Publisher | No — different process; its `handle_call` enriches via NonceBloom and publishes on a channel; nothing in it calls the Coordinator |
| 4 | `Transport.Behaviour.publish/4` → `Transport.InMemory.publish/4` | No process call — a plain function in the caller's process; it `send`s to the test collector (if any) and **casts** `{:transport_message, …}` to front GenServers | No — but note the shape: publishing to an `s2.*` key from inside the Coordinator enqueues a *new* cast to itself (async, safe). See the observation below |
| 5 | `Coordinator.get_stats/0` (`GenServer.call(Coordinator, :get_stats)`, coordinator.ex, with `:noproc` catch) | Coordinator | **Not reachable from the handler chain.** Its only `lib/` caller is `System3.ControlSupervisor.audit_coordination/0` (control_supervisor.ex:1267), running in the ControlSupervisor process — a legitimate external call |

No other `GenServer.call` exists in `message_handler.ex` or in anything it calls. **The self-call census is: one fatal call, one safe self-cast, zero other self-calls, zero synchronous cycles back into the Coordinator through any intermediary** (the publish chain's only synchronous hop lands on the AMQP Publisher, which never calls the Coordinator; the in-memory chain is cast-only).

**Noted, not charged (one observation for the record):** `coordinate_systems/3` publishes `"#{system}.coordination"` for each target system in the payload. If a payload ever named `s2` as its own target, the in-memory transport would cast the message back to the Coordinator, whose type extraction would map the unchanged `vsm.s2.coordinate` type to `"coordinate"` again — a self-perpetuating allocation loop (today it dies on the first iteration instead). This is a payload-validation question, not this item's defect; Option A neither worsens nor fixes it, and §7 D5 asks whether Jay wants it recorded as a named residual. The build must not silently "fix" or ignore it beyond that ruling.

### 1.5 Who legitimately calls `reserve_slot/1` from outside

- **In `lib/`: nobody, except the handler itself.** `allocate_lanes/1` (message_handler.ex:256) is the only lib call site — and it is legitimate in every process *except* the Coordinator: from the AMQP consumer, the traffic generator, and test processes it is exactly the real-allocation behaviour `MessageHandlerCoordinationTest` pins (allocates requested lanes, reports backpressure at capacity, reports `coordinator_unavailable` when the Coordinator is down, releases on `coordination_complete`).
- **In tests:** `coordinator_test.exs`, `coordinator_priority_test.exs`, `starvation_test.exs`, `otel_with_span_test.exs`, and `otel_trace_propagation_test.exs` all call `Coordinator.reserve_slot/1` directly from the test process — legitimate external calls whose contract (`:ok | :backpressure`, the `s2.reserve_slot` span, slot accounting in `get_stats`) any fix must preserve byte-for-byte in behaviour.
- **`release_slot/1` external callers:** only the handler's `release_lanes/2` path and tests, via cast — no constraint.
- **`get_stats/0`:** ControlSupervisor's audit probe (§1.4 #5) — its `{:ok, stats} | {:error, :not_running}` contract must survive any restructure.

### 1.6 Sibling front processes — same shape, no defect (audit only)

S3 `Control`, S4 `Intelligence`, and S5 `Policy` all run their handlers in-process from identical `{:transport_message, …}` casts. Their handler chains were audited for the same shape: **none calls its own front process** (the S3/S4 handler modules contain no `GenServer.call` into `Control`/`Intelligence`; S5's handler does not call `Policy`). The pattern is a latent hazard class, not a live defect, anywhere else. This design recommends no sibling change (D4) — but the reproduction test in §6 is written so the S2 fix is proven, not assumed, and the build report should state the sibling audit result once, on the record.

### 1.7 The baseline name

Exactly one of the 23: **`test S1→S2→S4 Path operational event flows from S1 through S2 to S4 (Cybernetic.Integration.VSMPathTest)`**. Its mechanism in the suite: S1's handler forwards via the in-memory transport → cast to the Coordinator → Coordinator dies at lane allocation → the S4 leg never happens. (The file's rotating flake family is a separate, documented matter — the triage classified this name on its own reproduced mechanism, and the build's accounting in §6 must keep that distinction.)

---

## 2. What a fix must preserve

1. **Real allocation semantics.** Lane allocation reads live Coordinator state (priorities, aging, `max_slots`) and mutates it — allocated slots stay allocated until `coordination_complete` releases them. Any option that fabricates, defers, or approximates the allocation result re-opens the counterfeit shape `MessageHandlerCoordinationTest` was written to kill.
2. **The external contract.** `Coordinator.reserve_slot/1` (`:ok | :backpressure`), `release_slot/1`, `get_stats/0`, the `s2.reserve_slot` OTEL span with its attributes/events, and both telemetry emits in `handle_call({:reserve_slot, …})` — all pinned by passing suites (§1.5).
3. **Serialization.** Today, transport casts are processed one at a time in the Coordinator's mailbox, and external `reserve_slot` calls are serialized by the same mailbox. Allocation decisions are race-free *because* there is one mailbox. An option that parallelizes dispatch must re-prove the backpressure tests under concurrency, not just in sequence.
4. **The handler's other entries unchanged.** The AMQP consumer path and the direct-call path (tests, TrafficGenerator) already work; a fix that changes `handle_message/3`'s default behaviour for them is scope creep with regression surface.
5. **State honesty in the cast.** Today the cast returns `{:noreply, state}` with the *pre-dispatch* state — correct only because the handler was never supposed to mutate Coordinator state directly (it mutates it via the call). Any in-process option must thread the post-allocation state into that return, or the fix trades death for silent state loss (allocated slots forgotten — the same failure as the restart, without the crash to announce it).

---

## 3. Options

### Option A — In-process allocation on Coordinator state (allocator injection) — RECOMMENDED

Extract the body of `handle_call({:reserve_slot, topic}, …)` into one internal allocation core on the Coordinator — `allocate_slot(state, topic) -> {:ok | :backpressure, new_state}` — used by both the existing `handle_call` (external callers, unchanged contract, span/telemetry preserved) and the transport cast. Make the handler's lane source and allocator injectable with today's behaviour as the default:

- `MessageHandler.coordination_lanes/1` becomes public (it is already the single deterministic lane derivation, message_handler.ex:231-250).
- `handle_message/3` gains an internal variant (e.g. `handle_message/4` with an `:allocator` option) that `allocate_lanes/1` consults instead of calling `Coordinator.reserve_slot/1`; the default is exactly today's call, so the consumer/test paths are untouched.
- `Coordinator.handle_cast({:transport_message, …})`: for operation `"coordinate"`, it computes the lanes via `coordination_lanes/1`, allocates each **in-process** via `allocate_slot/2` (threading state), builds a grants map, and invokes the handler with an allocator that answers from that map (a lane not in the map — impossible while both sides use the same `coordination_lanes/1` — answers `:backpressure` and logs, **never** a self-call). It returns `{:noreply, new_state}`. All other operations dispatch exactly as today (their only Coordinator contact is the safe `release_slot` cast).

*Cost:* 2 lib files (coordinator.ex, message_handler.ex), ~70–100 lines changed/added; no new module, no new process, no supervision or boot change; standalone-started Coordinators (the test pattern) work unchanged. *Preserves:* §2.1 (the same allocation core decides), §2.2 (external path untouched), §2.3 (cast mailbox still serializes transport dispatch; external calls still serialize on the same state owner), §2.5 (state threaded explicitly). *Price, honestly:* the Coordinator now knows *which* operation allocates and must pre-compute its lanes — a real, named coupling between coordinator.ex and message_handler.ex's lane derivation, mitigated by both sides calling the one public `coordination_lanes/1`. Allocation also happens immediately before the handler runs rather than inside its telemetry span; the `s2.reserve_slot` span still fires (around the in-process allocation, in the Coordinator's own context — arguably *better* parented than today's never-reached call). If the handler's dispatch ever grows a second allocating operation, the cast must learn it too — the grants-map fallback makes that failure mode a logged denial, not a death.

### Option B — Route transport dispatch through a worker/task

`handle_cast({:transport_message, …})` no longer calls the handler; it hands `{operation, message, meta}` to a supervised worker (a new `Task.Supervisor` in the VSM tree, on the Q-29 BreakerTaskSupervisor precedent, or a small dedicated dispatch GenServer) and returns immediately. The handler then always runs in a worker process, where `reserve_slot/1` is an ordinary external call.

*Cost:* 1–2 lib files plus a supervision change (new child in `VSM.Supervisor` or `application.ex`; the minimal test tree and standalone-Coordinator setups need a fallback or the child — VSMPathTest starts the Coordinator by hand), ~60–120 lines. *Preserves:* the handler and the Coordinator's call API completely unchanged — the smallest *handler* diff of any option. *Price, honestly:* (i) **ordering** — concurrent workers race; two `"coordinate"` casts can interleave with other operations (e.g. a `coordination_complete` overtaking the `coordinate` it completes, releasing slots not yet allocated — today impossible under mailbox serialization; slot *accounting* stays safe because `reserve_slot` still serializes inside the Coordinator, but operation *ordering* does not); (ii) **errors become invisible by default** — a crashing handler dies in a task nobody awaits; the result the cast already discards becomes a result nobody can ever see, and delivery needs a monitoring/logging decision; (iii) **backpressure** — unbounded spawn-per-message unless the supervisor is capped (`max_children`), at which point dispatch can *fail* under load and needs its own policy; (iv) OTEL span parenting crosses a spawn and needs explicit context hand-off to match what the consumer path does today. It fixes the defect by moving the room, not by removing the hazard: any future in-Coordinator caller of the handler re-arms it.

### Option C — Split the handler: extract a LaneAllocator process

Move slot accounting (`resource_slots`, `priorities`, `wait_since`, aging) out of the Coordinator into a new sibling GenServer (e.g. `System2.LaneAllocator`) under `VSM.Supervisor`; `Coordinator.reserve_slot/1` becomes a facade delegating to it, `set_priority` forwards, `get_stats` merges both processes' state. The handler is unchanged — it still calls `Coordinator.reserve_slot/1`, which now lands on a process that is never the caller, in *any* dispatch path.

*Cost:* 1 new module (~150 lines moved, not written), coordinator.ex substantially rewritten, supervisor.ex gains a child, ~200 lines total across 3–4 files — the largest diff here. *Preserves:* handler untouched; the hazard is removed structurally, for every present and future in-process caller, not just this cast. *Price, honestly:* (i) standalone-Coordinator tests (`start_supervised!(Coordinator)`, `Coordinator.start_link` in four suites) break unless the Coordinator starts its allocator itself or the suites learn the new child — either is a test-tree change with its own accounting; (ii) `rest_for_one` ordering and the boot tree change (BOOT_OK must re-prove; the allocator must precede the Coordinator); (iii) `get_stats` becomes a two-process read (non-atomic snapshot — the audit probe reads slightly torn state); (iv) priorities set on the Coordinator and slots held in the Allocator split one conceptual state across two mailboxes — the aging calculation, today a pure function of one state map, becomes a cross-process read or moves wholesale (this design prices it as moving wholesale, which is why the diff is large).

### Option D — ETS-backed slot accounting

Coordinator owns an ETS table holding slots/priorities/wait state; `reserve_slot/1` becomes a plain function over the table (atomic counter for the slot increment with an over-cap rollback), callable from any process including the Coordinator itself. `handle_call({:reserve_slot, …})` disappears or delegates.

*Cost:* coordinator.ex rewritten around the table, ~150–200 lines; get_stats reads the table. *Price, honestly:* it replaces mailbox serialization — the property that makes allocation race-free today (§2.3) — with hand-rolled ETS atomicity: the increment-then-maybe-rollback dance is correct only if every writer (including `release_slot` and the aging/`wait_since` updates) follows the same discipline forever, and the fair-share calculation reads multiple keys non-atomically. It solves this defect by dissolving the GenServer's state ownership — a much bigger semantic change than the defect, priced accordingly. **Not recommended.**

### Option E — Handler-side self-check (rejected outright, priced for the record)

`allocate_lanes/1` returns `{[], lanes, false}` ("coordinator_unavailable") when `self() == Process.whereis(Coordinator)`. ~3 lines. **Rejected:** it converts a death into a lie — the Coordinator *is* available, and every transport-delivered coordination would report `coordinator_unavailable` and allocate nothing, silently breaking the S1→S2 leg while the baseline name goes green. That is the counterfeit shape this program exists to eliminate; it is listed only so the record shows it was considered and refused.

---

## 4. Recommendation

**Option A — in-process allocation via allocator injection.** It is the only option that fixes the defect at its actual seam (one operation, one call, one process) while preserving every property in §2: allocation stays synchronous, serialized by the same mailbox, decided by the same code over the same state, and externally indistinguishable. B buys handler-untouched purity with ordering, visibility, and backpressure costs the defect doesn't justify; C is the architecturally cleanest long-term shape and should be named as the follow-up if S2's state ever needs splitting for other reasons — but its blast radius (supervision, boot, four test suites' setup pattern) is disproportionate to a one-operation defect; D trades away the serialization the allocation's correctness rests on; E is a masked green.

---

## 5. Scope of the recommended build (if approved)

**Files a build would touch:**

1. `lib/cybernetic/vsm/system2/coordinator.ex` — extract `allocate_slot/2` from `handle_call({:reserve_slot, …})` (the call handler delegates to it); transport cast: in-process pre-allocation + grants-map allocator for `"coordinate"`, threaded `{:noreply, new_state}`; all other operations byte-identical dispatch.
2. `lib/cybernetic/vsm/system2/message_handler.ex` — `coordination_lanes/1` made public; allocator injection with today's `Coordinator.reserve_slot/1` as the default; no other behaviour change.
3. One **new test file** (§6 bar 1) — the reproduction/regression suite. No existing test file is edited.

**Explicitly out of scope:** the AMQP consumer path; `Coordinator.handle_message/2`; S3/S4/S5 front processes (§1.6); the §1.4 self-targeting-payload observation (D5); any change to `reserve_slot/1`'s public contract, span, or telemetry.

---

## 6. Build bars (if approved)

1. **Reproduction-red first.** Before any lib change, a new test (suggested: `test/cybernetic/vsm/system2/coordinator_transport_dispatch_test.exs`) that: starts a Coordinator under the test supervisor; sets the transport to InMemory with the test process as collector; drives a `"coordinate"` transport message **through the Coordinator's cast** (via `Transport.InMemory.publish("cyb.commands", "s2.coordinate", msg, …)` or a direct `GenServer.cast(Coordinator, {:transport_message, msg, []})` — the build report must say which, and the publish route is preferred as the production-shaped path); and asserts (a) the Coordinator's pid is **unchanged and alive** afterwards, (b) the slot was really allocated (`get_stats` shows the lane at 1), (c) the S4 intelligence forward was published (collector receives the `s4` message with the allocation in `coordination_data`), (d) a second identical message at `max_slots: 1` reports backpressure rather than dying or over-allocating, and (e) a following `coordination_complete` cast releases the slot (stats back to 0). Run against pristine `65b5c2d`, this test **must fail with the self-call exit** (`process attempted to call itself` / Coordinator pid change); the red output is saved as build evidence, per program pattern. A test that only calls `MessageHandler.handle_message/3` from the test process proves nothing about this item and does not satisfy the bar.
2. **Targeted suites green:** the new suite; `message_handler_coordination_test.exs` (all 5 — the external-allocation contract, incl. backpressure and `coordinator_unavailable`); `coordinator_test.exs`; `coordinator_priority_test.exs`; `starvation_test.exs`; `vsm_path_test.exs`; `otel_with_span_test.exs` + `otel_trace_propagation_test.exs` (the `s2.reserve_slot` span still emitted, now also on the transport path); `dynamic_tracing_test.exs` handler-tracing names unaffected beyond baseline accounting.
3. **External contract byte-preserved:** `reserve_slot/1`, `release_slot/1`, `get_stats/0` signatures and replies unchanged; `handle_call({:reserve_slot, …})` still emits the `s2.reserve_slot` span and both telemetry events (proven by the OTEL suites in bar 2, not by inspection).
4. **No masked green:** no rescue/catch of the self-call exit anywhere in the diff; no `:skip`, tags, or gating on the new test or on VSMPathTest; the grants-map fallback (unknown lane → denied + log) is the only new failure shape, and the build report must grep-prove the diff contains no `GenServer.call` from the Coordinator to itself on any path (the cast's code path audited in the report).
5. **Full-suite accounting:** failure set ⊆ `failures-baseline-23.txt` **minus** the VSMPathTest S1→S2→S4 name — i.e. the honest baseline goes **23 → 22**; any extra name handled under the flake-control protocol (tree-identity + isolation proofs, disclosed by name — VSMPathTest's rotating family in particular must be distinguished from this item's name, per §1.7). Failure lists saved as `failures-q34-branch.txt` / `failures-q34-merge.txt`; a new canonical `failures-baseline-22.txt` is written at merge.
6. **BOOT_OK soak** (`boot_check.exs`, `mix run --no-start`) on branch and merged tree, per program pattern — Option A changes no supervision, and the soak is cheap proof of exactly that.
7. **Two consecutive full-suite runs** with the same accounting (bar 5), because the defect's neighbourhood (VSMPathTest) carries a documented rotating flake family.

---

## 7. Decisions for Jay

- **D1 — Restructure option.** A (in-process allocation, allocator injection) over B (worker/task dispatch), C (LaneAllocator split), D (ETS accounting); E refused outright. Priced in §3. *Recommended: A.*
- **D2 — Injection shape.** The handler gains an allocator-injectable internal variant with today's `reserve_slot` call as the default, and `coordination_lanes/1` becomes public API of the handler. Alternatives within A: Coordinator-side lane duplication (rejected in-design — two derivations drift). *Recommended: adopt as stated.*
- **D3 — No silent self-call guard.** Do **not** add a defensive self-check in `reserve_slot/1` or `allocate_lanes/1` (Option E's shape) as belt-and-braces: after A it is unreachable, and if a future path re-arms the defect, a loud death plus bar 1's regression test is a better signal than a masked denial. *Recommended: no guard; rely on the regression test.*
- **D4 — Siblings stay untouched.** S3/S4/S5's identical in-process dispatch pattern carries no live self-call (§1.6); record the audit, change nothing. *Recommended: record only.*
- **D5 — The self-targeting payload observation.** §1.4's noted loop hazard (a coordination payload naming `s2` as its own target): (i) record as a named residual on this item's receipt; (ii) open a separate queue item; (iii) fold a target-validation fix into this build (widens scope; not priced above). *Recommended: (i)* — it is unreachable as a loop today only because the defect kills the first iteration, and A's landing makes it *reachable* for the first time; recording it on the receipt keeps that honest without widening this build. If Jay prefers the hazard closed before it becomes reachable, (iii) must be re-priced before the build starts, not amended mid-build.
- **D6 — WC.** Run the cross-family WC pass on this design before build. Unlike Q-30 (test-only, execution-proven, WC skipped), this design restructures a live lib dispatch path and makes concurrency/serialization claims (§2.3, §3) that a hostile seat can genuinely test — the Q-27/Q-29 precedent applies. *Recommended: WC yes.*
- **D7 — Baseline expectation.** The build is judged against **23 → 22** (only the VSMPathTest name retires; §1.7, §6 bar 5). *Recommended: adopt.*

---

## 8. Expected end state

The Coordinator survives its own transport dispatch: an S1 operational event forwards to S2, allocates a real lane from live Coordinator state, forwards intelligence to S4, and releases on completion — the full S1→S2→S4 path the baseline name describes — with the Coordinator's pid, state, and the `rest_for_one` tree untouched throughout. The honest baseline goes **23 → 22 names**. Q-34 closes at merge with the receipt naming the baseline change, the §1.4 residual (per D5), and the sibling-audit result (§1.6).

---

# CODE EXCERPTS (verbatim, commit `65b5c2d`, jmanhype/cybernetic-amcp)

## Excerpt 1 — lib/cybernetic/vsm/system2/coordinator.ex (FULL FILE, 239 lines)

```elixir
defmodule Cybernetic.VSM.System2.Coordinator do
  use GenServer

  @moduledoc """
  S2: Attention/coordination engine (Layer 6B analog).
  """
  alias Cybernetic.Telemetry.OTEL
  require Cybernetic.Telemetry.OTEL

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def init(opts) do
    state = %{
      attention: %{},
      priorities: %{},
      resource_slots: %{},
      max_slots: Keyword.get(opts, :max_slots, 8),
      wait_since: %{},
      aging_ms: Keyword.get(opts, :aging_ms, 2_000),
      aging_boost: Keyword.get(opts, :aging_boost, 0.5),
      aging_cap: Keyword.get(opts, :aging_cap, 3.0)
    }

    {:ok, state}
  end

  @doc "Focus attention on a task"
  @spec focus(term()) :: :ok
  def focus(task_id), do: GenServer.cast(__MODULE__, {:focus, task_id})

  @doc "Set priority weight for a topic (higher = more resources)"
  @spec set_priority(term(), number()) :: :ok
  def set_priority(topic, weight), do: GenServer.cast(__MODULE__, {:set_priority, topic, weight})

  @doc "Reserve a processing slot (returns :ok | :backpressure)"
  @spec reserve_slot(term()) :: :ok | :backpressure
  def reserve_slot(topic), do: GenServer.call(__MODULE__, {:reserve_slot, topic})

  @doc "Release a processing slot"
  @spec release_slot(term()) :: :ok
  def release_slot(topic), do: GenServer.cast(__MODULE__, {:release_slot, topic})

  @doc """
  Read-only snapshot of coordination state, for audit probes
  (Phase 1, IP-27: the S3* audit reads the Coordinator's real slot
  and priority state instead of estimating coordination health).
  Returns `{:error, :not_running}` when the Coordinator is down.
  """
  @spec get_stats() :: {:ok, map()} | {:error, :not_running}
  def get_stats do
    GenServer.call(__MODULE__, :get_stats)
  catch
    :exit, {:noproc, _} -> {:error, :not_running}
  end

  def handle_call(:get_stats, _from, state) do
    stats = %{
      slots_in_use: state.resource_slots |> Map.values() |> Enum.sum(),
      max_slots: state.max_slots,
      resource_slots: state.resource_slots,
      priorities: state.priorities,
      topics_tracked: map_size(state.resource_slots)
    }

    {:reply, {:ok, stats}, state}
  end

  def handle_cast({:focus, task_id}, state) do
    att =
      Map.update(state.attention, task_id, %{weight: 1.1, last: System.monotonic_time()}, fn a ->
        %{a | weight: a.weight * 1.05, last: System.monotonic_time()}
      end)

    {:noreply, %{state | attention: att}}
  end

  def handle_cast({:set_priority, topic, weight}, state) do
    {:noreply, put_in(state.priorities[topic], weight)}
  end

  def handle_cast({:release_slot, topic}, state) do
    slots = Map.update(state.resource_slots, topic, 0, fn s -> max(s - 1, 0) end)
    {:noreply, %{state | resource_slots: slots}}
  end

  # Handle transport messages from in-memory transport
  def handle_cast({:transport_message, message, opts}, state) do
    # Extract operation from type field first (for routing keys), then fallback to operation field
    operation =
      case Map.get(message, :type) || Map.get(message, "type") do
        "vsm.s2.coordinate" ->
          "coordinate"

        "vsm.s2.coordination" ->
          "coordination"

        "vsm.s2.coordination_complete" ->
          "coordination_complete"

        "vsm.s2.sync" ->
          "sync"

        "vsm.s2.status_request" ->
          "status_request"

        _ ->
          # Fallback to operation field
          Map.get(message, :operation, Map.get(message, "operation", "unknown"))
      end

    meta = Keyword.get(opts, :meta, %{})

    # Process the message through the message handler
    Cybernetic.VSM.System2.MessageHandler.handle_message(operation, message, meta)

    {:noreply, state}
  end

  def handle_call({:reserve_slot, topic}, _from, state) do
    # Start OTEL span for reserve operation
    OTEL.with_span "s2.reserve_slot", %{"coordinator.topic" => topic} do
      start_time = System.monotonic_time(:nanosecond)
      max_slots = calculate_max_slots(topic, state)
      current = Map.get(state.resource_slots, topic, 0)

      OTEL.set_attributes(%{
        "coordinator.max_slots" => max_slots,
        "coordinator.current_slots" => current,
        "coordinator.available" => max_slots - current
      })

      if current < max_slots do
        new_state =
          state
          |> put_in([:resource_slots, topic], current + 1)
          |> put_in([:wait_since, topic], System.monotonic_time(:millisecond))

        duration_ns = System.monotonic_time(:nanosecond) - start_time

        # Golden telemetry emit
        :telemetry.execute(
          [:cyb, :s2, :reserve],
          %{duration: duration_ns, reserved: 1, requested: 1, current: current + 1},
          %{lane: to_string(topic), granted: true, max_slots: max_slots}
        )

        # Legacy telemetry for compatibility
        :telemetry.execute(
          [:cybernetic, :s2, :coordinator, :schedule],
          %{reserved: 1, requested: 1, current: current + 1},
          %{topic: topic, max_slots: max_slots}
        )

        OTEL.add_event("slot_reserved", %{"topic" => topic, "slot" => current + 1})
        {:reply, :ok, new_state}
      else
        # Update wait time if not already waiting
        new_state =
          Map.update(state, :wait_since, %{topic => System.monotonic_time(:millisecond)}, fn ws ->
            Map.put_new(ws, topic, System.monotonic_time(:millisecond))
          end)

        duration_ns = System.monotonic_time(:nanosecond) - start_time

        # Golden telemetry emit
        :telemetry.execute(
          [:cyb, :s2, :reserve],
          %{duration: duration_ns, current: current, max_slots: max_slots},
          %{lane: to_string(topic), granted: false}
        )

        # Legacy telemetry
        :telemetry.execute(
          [:cybernetic, :s2, :coordinator, :pressure],
          %{current: current, max_slots: max_slots},
          %{topic: topic}
        )

        OTEL.add_event("backpressure", %{"topic" => topic, "reason" => "max_slots_reached"})
        {:reply, :backpressure, new_state}
      end
    end
  end

  # Fair share calculation with aging to prevent starvation
  defp calculate_max_slots(topic, state) do
    # Base weight
    priority = Map.get(state.priorities, topic, 1.0)

    total_priority =
      state.priorities
      |> Map.values()
      |> Enum.sum()
      |> max(1.0)

    # Aging boost for waiting topics
    now = System.monotonic_time(:millisecond)
    waited_ms = now - Map.get(state.wait_since, topic, now)
    aging_boost = state.aging_boost * min(waited_ms / state.aging_ms, state.aging_cap)

    # Effective priority with aging
    effective_priority = max(priority + aging_boost, 0.0)
    share = effective_priority / (total_priority + state.aging_boost * map_size(state.priorities))
    slots = share * state.max_slots

    # Guarantee at least 1 slot to prevent total starvation
    max(1, round(slots))
  end

  @doc "Test interface - routes messages through the message handler"
  @spec handle_message(map(), map()) :: :ok | {:error, term()}
  def handle_message(message, meta \\ %{}) do
    # Extract operation from type field or operation field
    operation =
      case Map.get(message, :type) || Map.get(message, "type") do
        "vsm.s2.coordination" ->
          "coordination"

        "vsm.s2.coordination_complete" ->
          "coordination_complete"

        "vsm.s2.coordinate" ->
          "coordinate"

        "vsm.s2.sync" ->
          "sync"

        "vsm.s2.status_request" ->
          "status_request"

        _ ->
          # Fallback to operation field
          Map.get(message, :operation, Map.get(message, "operation", "unknown"))
      end

    Cybernetic.VSM.System2.MessageHandler.handle_message(operation, message, meta)
  end
end
```

## Excerpt 2 — lib/cybernetic/vsm/system2/message_handler.ex (FULL FILE, 320 lines)

```elixir
defmodule Cybernetic.VSM.System2.MessageHandler do
  @moduledoc """
  Message handler for VSM System 2 (Coordination).
  Handles coordination messages and inter-system communication.
  """
  require Logger

  def handle_message(operation, payload, meta) do
    # Wrap in telemetry span for dynamic tracing
    :telemetry.span(
      [:cybernetic, :archeology, :span],
      %{system: :s2, operation: operation},
      fn ->
        Logger.debug("System2 received #{operation}: #{inspect(payload)}")

        result = do_handle_message(operation, payload, meta)

        {result, %{payload_size: byte_size(inspect(payload))}}
      end
    )
  end

  defp do_handle_message(operation, payload, meta) do
    case operation do
      "coordination" ->
        handle_coordination(payload, meta)

      "coordinate" ->
        handle_coordinate(payload, meta)

      "coordination_complete" ->
        handle_coordination_complete(payload, meta)

      "sync" ->
        handle_sync(payload, meta)

      "status_request" ->
        handle_status_request(payload, meta)

      "priority_update" ->
        handle_priority_update(payload, meta)

      "default" ->
        handle_default(payload, meta)

      _ ->
        Logger.warning("Unknown operation for System2: #{operation}")
        {:error, :unknown_operation}
    end
  rescue
    error ->
      Logger.error("Error in System2 message handler: #{inspect(error)}")
      {:error, error}
  end

  defp handle_coordination(payload, meta) do
    # Check if action is present
    unless Map.has_key?(payload, "action") || Map.has_key?(payload, :action) do
      {:error, :missing_action}
    else
      action = Map.get(payload, "action") || Map.get(payload, :action)
      Logger.info("System2: Coordination with action=#{action}")

      # Process based on action type
      case action do
        "coordinate" -> coordinate_systems(Map.get(payload, :systems, []), payload, meta)
        _ -> :ok
      end

      :ok
    end
  end

  defp handle_coordinate(payload, meta) do
    Logger.info("System2: Coordinating systems - #{inspect(payload)}")

    # Process coordination and forward intelligence to S4
    coordination_result = coordinate_operation(payload, meta)

    # Create intelligence signal for S4
    forward_to_intelligence(payload, meta, coordination_result)

    # Emit telemetry
    :telemetry.execute([:vsm, :s2, :coordination], %{count: 1}, payload)

    # Send coordination messages to specified systems if any
    case Map.get(payload, "target_systems") do
      # No specific target systems needed for S1→S2→S4 flow
      nil ->
        :ok

      systems when is_list(systems) ->
        coordinate_systems(systems, payload, meta)
        :ok

      system ->
        coordinate_systems([system], payload, meta)
        :ok
    end
  end

  defp handle_sync(payload, meta) do
    Logger.debug("System2: Sync request - #{inspect(payload)}")

    # Broadcast sync to all systems
    Cybernetic.Transport.Behaviour.publish(
      "cyb.events",
      "s2.sync_response",
      %{"timestamp" => :os.system_time(:millisecond), "data" => payload},
      source: :system2,
      meta: meta
    )

    :ok
  end

  defp handle_status_request(_payload, meta) do
    Logger.debug("System2: Status request")

    # Collect status from all systems
    status = %{
      "system2" => "active",
      "coordination_active" => true,
      "timestamp" => :os.system_time(:millisecond)
    }

    respond_with_status(status, meta)
    :ok
  end

  defp handle_priority_update(payload, _meta) do
    Logger.info("System2: Priority update - #{inspect(payload)}")
    :ok
  end

  defp handle_coordination_complete(payload, meta) do
    Logger.info("System2: Coordination complete - #{inspect(payload)}")

    # Return the completed coordination's slots to the Coordinator
    release_lanes(payload)

    # Create intelligence signal for S4 based on the coordination result
    intelligence_payload = %{
      "type" => "vsm.s4.intelligence",
      "source_system" => "s2",
      "coordination_id" => Map.get(payload, "coordination_id"),
      "original_operation" => Map.get(payload, "original_operation"),
      "resources_allocated" => Map.get(payload, "resources_allocated", []),
      "priority" => Map.get(payload, "priority", "normal"),
      "analysis_request" => "coordination_analysis",
      "timestamp" => DateTime.utc_now()
    }

    # Send intelligence to S4
    forward_to_intelligence(intelligence_payload, meta, payload)

    :ok
  end

  defp handle_default(payload, _meta) do
    Logger.debug("System2: Default handler - #{inspect(payload)}")
    :ok
  end

  defp coordinate_systems(systems, payload, meta) do
    _action = Map.get(payload, "action", "coordinate")

    Enum.each(systems, fn system ->
      Cybernetic.Transport.Behaviour.publish(
        "cyb.commands",
        "#{system}.coordination",
        Map.put(payload, "coordinator", "system2"),
        source: :system2,
        meta: meta
      )
    end)
  end

  defp respond_with_status(status, meta) do
    case Map.get(meta, :source_node) do
      nil ->
        Logger.debug("System2: No source node for status response")

      _source_node ->
        Cybernetic.Transport.Behaviour.publish(
          "cyb.events",
          "s2.status_response",
          status,
          source: :system2,
          meta: meta
        )
    end
  end

  defp coordinate_operation(payload, _meta) do
    # Real coordination: reserve an actual processing slot per target
    # lane from the System2 Coordinator (which owns slot accounting,
    # priorities and aging). The result is derived from the payload
    # and the Coordinator's live allocation state - a lane that is at
    # capacity comes back denied instead of a fabricated allocation.
    coordination_id =
      Map.get(payload, "coordination_id") || Map.get(payload, :coordination_id) ||
        generate_coordination_id()

    lanes = coordination_lanes(payload)
    {allocated, denied, coordinator_available?} = allocate_lanes(lanes)

    status =
      cond do
        not coordinator_available? -> "coordinator_unavailable"
        denied == [] -> "coordinated"
        allocated == [] -> "backpressure"
        true -> "partially_coordinated"
      end

    result = %{
      "coordination_id" => coordination_id,
      "status" => status,
      "resources_allocated" => allocated,
      "resources_denied" => denied,
      "priority" => Map.get(payload, "priority") || Map.get(payload, :priority) || "normal",
      "timestamp" => DateTime.utc_now()
    }

    Logger.debug("System2: Coordination complete - #{coordination_id} (#{status})")
    result
  end

  # The lanes a coordination request applies to: its target systems,
  # or a single lane named by topic/source when none are specified.
  defp coordination_lanes(payload) do
    systems =
      Map.get(payload, "target_systems") || Map.get(payload, :target_systems) ||
        Map.get(payload, "systems") || Map.get(payload, :systems)

    case systems do
      list when is_list(list) and list != [] ->
        Enum.map(list, &to_string/1)

      single when is_binary(single) ->
        [single]

      _ ->
        [
          Map.get(payload, "topic") || Map.get(payload, :topic) ||
            Map.get(payload, "source_system") || Map.get(payload, :source_system) ||
            "default"
        ]
    end
  end

  defp allocate_lanes(lanes) do
    if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
      {allocated, denied} =
        Enum.split_with(lanes, fn lane ->
          Cybernetic.VSM.System2.Coordinator.reserve_slot(lane) == :ok
        end)

      {allocated, denied, true}
    else
      {[], lanes, false}
    end
  end

  # Release the slots a completed coordination was holding, so the
  # allocate -> complete cycle does not leak Coordinator capacity.
  defp release_lanes(payload) do
    if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
      allocated =
        Map.get(payload, "resources_allocated") ||
          Map.get(payload, :resources_allocated) || []

      Enum.each(allocated, fn lane ->
        Cybernetic.VSM.System2.Coordinator.release_slot(to_string(lane))
      end)
    end

    :ok
  end

  defp forward_to_intelligence(payload, meta, coordination_result) do
    # Extract coordination_id from the payload first, then from coordination_result
    coordination_id =
      Map.get(payload, "coordination_id") ||
        Map.get(payload, :coordination_id) ||
        Map.get(coordination_result, "coordination_id")

    # Create intelligence message for S4
    intelligence_msg = %{
      "type" => "vsm.s4.intelligence",
      "source_system" => "s2",
      "coordination_id" => coordination_id,
      "operation" => "intelligence",
      "coordination_data" => coordination_result,
      "analysis_request" => "pattern_detection",
      "timestamp" => DateTime.utc_now()
    }

    # Send via AMQP to S4
    case Cybernetic.Transport.Behaviour.publish(
           "cyb.commands",
           "s4.intelligence",
           intelligence_msg,
           source: :system2,
           meta: meta
         ) do
      :ok ->
        Logger.debug("System2: Forwarded intelligence to S4")
        :ok

      error ->
        Logger.warning("System2: Failed to forward to S4: #{inspect(error)}")
        error
    end
  end

  defp generate_coordination_id do
    "coord_#{:os.system_time(:millisecond)}_#{:rand.uniform(1000)}"
  end
end
```

## Excerpt 3 — lib/cybernetic/vsm/supervisor.ex (FULL FILE — the rest_for_one evidence)

```elixir
defmodule Cybernetic.VSM.Supervisor do
  @moduledoc """
  Root VSM supervisor: S5→S1.
  """
  use Supervisor

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  def init(_opts) do
    children = [
      # S5 Policy/Identity
      {Cybernetic.VSM.System5.Policy, restart: :permanent},
      # S4 Intelligence
      {Cybernetic.VSM.System4.Intelligence, restart: :permanent},
      # S3 Control
      {Cybernetic.VSM.System3.Control, restart: :permanent},
      # S2 Coordination
      {Cybernetic.VSM.System2.Coordinator, restart: :permanent},
      # S1 Operations
      {Cybernetic.VSM.System1.Operational, restart: :permanent}
    ]

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 10, max_seconds: 60)
  end
end
```

## Excerpt 4 — lib/cybernetic/transport/in_memory.ex (FULL FILE — publish + send_to_system)

```elixir
defmodule Cybernetic.Transport.InMemory do
  @moduledoc """
  In-memory transport implementation for tests.
  Routes messages directly to VSM system GenServers without AMQP.

  Routing follows the canonical addressing scheme (coupling #6):
  a routing key addresses a VSM system by its `sN` prefix, and any
  `sN.<channel>` key is delivered to that system - the in-process
  equivalent of the AMQP `sN.#` topic binding on `cyb.commands`.
  This covers coordination keys constructed at runtime (e.g.
  `"s1.coordination"`), response keys (e.g. `"s2.sync_response"`),
  and multi-segment keys (e.g. `"s3.algedonic.pain.severe"`). The
  exchange argument is ignored, as before. Keys outside the
  canonical scheme return `{:error, :unknown_routing_key}`.

  Delivery notifies the registered test collector (if any) with
  `{:<system>_message, message}` and casts
  `{:transport_message, message, opts}` to the addressed system's
  front GenServer when it is running. System1 has no front
  GenServer (its Operational module is a supervisor and its
  MessageHandler is stateless), so S1 delivery is collector-only.
  """

  @behaviour Cybernetic.Transport.Behaviour
  require Logger

  @impl true
  def publish(_exchange, routing_key, message, opts) do
    Logger.debug("InMemory transport: #{routing_key} -> #{inspect(message)}")

    case route(routing_key) do
      {:ok, system} ->
        send_to_system(system, message, opts)

      :error ->
        Logger.warning("InMemory transport: Unknown routing key #{routing_key}")
        {:error, :unknown_routing_key}
    end
  end

  # Canonical scheme: the first dot-segment names the system
  # (s1..s5); at least one channel segment must follow.
  defp route(routing_key) when is_binary(routing_key) do
    case String.split(routing_key, ".") do
      ["s1", _channel | _rest] -> {:ok, :system1}
      ["s2", _channel | _rest] -> {:ok, :system2}
      ["s3", _channel | _rest] -> {:ok, :system3}
      ["s4", _channel | _rest] -> {:ok, :system4}
      ["s5", _channel | _rest] -> {:ok, :system5}
      _ -> :error
    end
  end

  defp route(_routing_key), do: :error

  defp send_to_system(system, message, opts) do
    # For tests, send message to test collector if present
    if test_collector = :persistent_term.get({:test_collector, __MODULE__}, nil) do
      send(test_collector, {:"#{system}_message", message})
    end

    # Also try to send to the actual system if it's running.
    # System1 has no front GenServer to cast to (see moduledoc).
    case system do
      :system2 -> cast_if_running(Cybernetic.VSM.System2.Coordinator, message, opts)
      :system3 -> cast_if_running(Cybernetic.VSM.System3.Control, message, opts)
      :system4 -> cast_if_running(Cybernetic.VSM.System4.Intelligence, message, opts)
      :system5 -> cast_if_running(Cybernetic.VSM.System5.Policy, message, opts)
      _ -> :ok
    end

    :ok
  end

  defp cast_if_running(name, message, opts) do
    if pid = Process.whereis(name) do
      GenServer.cast(pid, {:transport_message, message, opts})
    end

    :ok
  end

  @doc """
  Set the test collector process for receiving messages during tests.
  """
  def set_test_collector(collector_pid) when is_pid(collector_pid) do
    :persistent_term.put({:test_collector, __MODULE__}, collector_pid)
  end

  def set_test_collector(nil) do
    :persistent_term.erase({:test_collector, __MODULE__})
  catch
    # Key doesn't exist
    :error, :badarg -> :ok
  end
end
```

## Excerpt 5 — lib/cybernetic/vsm/system1/message_handler.ex (spans: the S1→S2 forward)

```elixir
  end

  defp handle_operation(payload, meta) do
    # Handle operational tasks and workflows
    Logger.info("System1: Processing operation - #{inspect(payload)}")

    # Process the operation locally - just verify the supervisor is running
    operation_result =
      case Process.whereis(Cybernetic.VSM.System1.Operational) do
        nil ->
          Logger.warning("System1 operational supervisor not found")
          {:error, :supervisor_not_found}

        _pid ->
          # Operation processed successfully - no circular call needed
          :ok
      end

    # Forward to S2 for coordination if operation is significant
    forward_to_coordination(payload, meta)

    # Emit telemetry for the operation
    :telemetry.execute([:vsm, :s1, :operation], %{count: 1}, payload)

    operation_result
  end

  defp handle_status_update(_payload, meta) do
    # Handle status updates from other systems
    Logger.debug("System1: Status update from #{Map.get(meta, :source_node, "unknown")}")
    :ok
  end

  defp handle_resource_request(payload, meta) do
    # Handle resource allocation requests
    Logger.info("System1: Resource request - #{inspect(payload)}")

    # Process resource request and respond
    case allocate_resources(payload) do
      {:ok, allocation} ->
        respond_to_requester(allocation, meta)
  end

  defp update_coordination_task(payload, _meta) do
    Logger.info("System1: Updating coordination task - #{Map.get(payload, "task_id", "unknown")}")
    :ok
  end

  defp forward_to_coordination(payload, meta) do
    # Create coordination message for S2
    coordination_msg = %{
      "type" => "vsm.s2.coordinate",
      "source_system" => "s1",
      "operation" => Map.get(payload, "operation", Map.get(payload, :operation, "unknown")),
      "coordination_id" => generate_coordination_id(),
      "original_payload" => payload,
      "timestamp" => DateTime.utc_now()
    }

    # Send via configured transport to S2
    case Cybernetic.Transport.Behaviour.publish(
           "cyb.commands",
           "s2.coordinate",
           coordination_msg,
           source: :system1,
           meta: meta
         ) do
      :ok ->
        Logger.debug("System1: Forwarded operation to S2 for coordination")
        :ok

      error ->
        Logger.warning("System1: Failed to forward to S2: #{inspect(error)}")
        error
    end
  end

  defp generate_coordination_id do
    "coord_#{:os.system_time(:millisecond)}_#{:rand.uniform(1000)}"
  end

  defp record_algedonic_event(type, payload, _meta) do
    # Skip algedonic recording during tests to prevent feedback loops
    if Application.get_env(:cybernetic, :test_mode, false) do
      :ok
    else
      # Record algedonic events and generate signals when thresholds are met
```

## Excerpt 6 — lib/cybernetic/transport/behaviour.ex (publish dispatch span)

```elixir
         function_exported?(transport, :publish, 4) do
      transport
    else
      raise ArgumentError,
            "invalid :transport configuration: expected a module implementing " <>
              "Cybernetic.Transport.Behaviour (publish/4), got: #{inspect(transport)}. " <>
              "Set `config :cybernetic, :transport, <Module>` with a bare module - " <>
              "keyword-list transport config is not supported."
    end
  end

  @doc """
  Publish a message using the current configured transport.
  """
  def publish(exchange, routing_key, message, opts \\ []) do
    current_transport().publish(exchange, routing_key, message, opts)
  end
end
```

## Excerpt 7 — lib/cybernetic/core/transport/amqp/publisher.ex (publish span, :40-110)

```elixir
        {:noreply, state}
    end
  end

  def handle_info(:retry_setup, state) do
    handle_continue(:setup, state)
  end

  @doc """
  Publish with confirms and causal headers
  """
  @spec publish(String.t(), String.t(), map(), keyword()) :: :ok | {:error, term()}
  def publish(exchange, routing_key, payload, opts \\ []) do
    GenServer.call(__MODULE__, {:publish, exchange, routing_key, payload, opts}, 5000)
  catch
    # The Publisher is only started when AMQP is enabled (see
    # Cybernetic.Application). Callers - e.g. System3
    # ControlSupervisor's periodic health publish - must not crash
    # in AMQP-disabled environments.
    :exit, {:noproc, _} -> {:error, :publisher_not_available}
  end

  def handle_call(
        {:publish, exchange, routing_key, payload, opts},
        _from,
        %{channel: nil} = state
      ) do
    # Try to get channel again
    case Cybernetic.Transport.AMQP.Connection.get_channel() do
      {:ok, channel} ->
        setup_exchanges(channel)
        Confirm.select(channel)
        new_state = %{state | channel: channel}
        handle_call({:publish, exchange, routing_key, payload, opts}, nil, new_state)

      {:error, _} ->
        {:reply, {:error, :no_channel}, state}
    end
  end

  def handle_call(
        {:publish, exchange, routing_key, payload, opts},
        _from,
        %{channel: channel} = state
      ) do
    headers = build_headers(opts)

    base_message = %{
      "headers" => headers,
      "payload" => payload
    }

    # Add security envelope using NonceBloom
    secured_message = NonceBloom.enrich_message(base_message, site: node())

    case Jason.encode(secured_message) do
      {:ok, json} ->
        # Phase 1 (IP-35): the publish is an OTEL span via the
        # existing Cybernetic.Telemetry.OTEL, and the span's
        # context is injected into the AMQP headers so consumers
        # can parent their spans to it.
        Cybernetic.Telemetry.OTEL.with_span(
          "amqp.publish",
          %{exchange: exchange, routing_key: routing_key},
          fn ->
            headers =
              []
              # Phase 1 (IP-31): every publish is stamped with the
              # node's Lamport tick at this single choke point.
              |> Cybernetic.Transport.AMQP.Causality.put_headers()
              |> Cybernetic.Telemetry.OTEL.inject_context()
```

## Excerpt 8 — lib/cybernetic/vsm/amqp_consumer.ex (dispatch span, :100-150 — the consumer-process entry)

```elixir
  The handlers for System1, System2 and System5 take an operation
  name derived from the routing key or the payload (see
  `extract_operation/3`); System3 messages go to
  `Cybernetic.VSM.System3.ControlSupervisor.process_vsm_message/2`,
  which classifies them itself. Returns whatever the system's
  handler returns, or `{:error, :invalid_message}` for payloads
  that did not decode to a map.
  """
  @spec dispatch(:system1 | :system2 | :system3 | :system5, term(), String.t(), map()) ::
          term()
  def dispatch(system, message, routing_key, meta \\ %{})

  def dispatch(:system1, message, routing_key, meta) when is_map(message) do
    {operation, payload} = extract_operation(:system1, routing_key, message)

    Cybernetic.VSM.System1.MessageHandler.handle_message(
      operation,
      payload,
      handler_meta(message, routing_key, meta)
    )
  end

  def dispatch(:system2, message, routing_key, meta) when is_map(message) do
    {operation, payload} = extract_operation(:system2, routing_key, message)

    Cybernetic.VSM.System2.MessageHandler.handle_message(
      operation,
      payload,
      handler_meta(message, routing_key, meta)
    )
  end

  def dispatch(:system3, message, routing_key, _meta) when is_map(message) do
    ControlSupervisor.process_vsm_message(message, routing_key)
  end

  def dispatch(:system5, message, routing_key, meta) when is_map(message) do
    {operation, payload} = extract_operation(:system5, routing_key, message)

    Cybernetic.VSM.System5.MessageHandler.handle_message(
      operation,
      payload,
      handler_meta(message, routing_key, meta)
    )
  end

  def dispatch(_system, _message, _routing_key, _meta), do: {:error, :invalid_message}

  @doc """
  Dispatches a decoded delivery under the bounded retry policy
  (IP-30) and reports how the caller should settle the delivery.
```

## Excerpt 9 — lib/cybernetic/vsm/system3/control_supervisor.ex (span around :1267 — the get_stats caller)

```elixir
  end

  # Live probes: each reads the state of the process that owns it.
  # A probe whose owner is not running reports that plainly instead
  # of estimating.
  defp audit_budgets do
    Cybernetic.VSM.System3.RateLimiter.all_budgets()
  catch
    :exit, {:noproc, _} -> %{status: :not_running}
  end

  defp audit_coordination do
    case Cybernetic.VSM.System2.Coordinator.get_stats() do
      {:ok, stats} -> stats
      {:error, _} -> %{status: :not_running}
    end
  end

  # ========== PRIVATE FUNCTIONS - HELPERS ==========

  defp init_metrics do
    %{
      interventions_total: 0,
      interventions_success: 0,
      circuit_breaker_trips: 0,
      policy_violations: 0,
      audit_cycles: 0,
      algedonic_signals: 0
    }
  end

  defp update_health_metrics(metrics, monitors) do
    # Update telemetry metrics
    :telemetry.execute(
      [:cybernetic, :system3, :health],
      %{
```

## Excerpt 10 — sibling evidence

`git grep "GenServer.call"` over the S3/S4/S5 handler modules at `65b5c2d`:

```
== lib/cybernetic/vsm/system3/message_handler.ex
(no GenServer.call)
== lib/cybernetic/vsm/system4/message_handler.ex
(no GenServer.call)
== lib/cybernetic/vsm/system5/message_handler.ex
(no GenServer.call)
```

References from those handler modules to their own front-process modules:

```
== system3/message_handler.ex references to Control:
== system4/message_handler.ex references to Intelligence:
== system5/message_handler.ex references to Policy:
34:  alias Cybernetic.Intelligence.Policy.{DSL, Pipeline}
```

For contrast, the S3 front process's own in-process dispatch (control.ex:1-40)
and the S5 front process's handler dispatch (policy.ex:55-90):

```elixir
defmodule Cybernetic.VSM.System3.Control do
  use GenServer

  @moduledoc """
  S3: Resource mgmt, policy enforcement hooks, algedonic signals.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def init(state), do: {:ok, Map.merge(%{metrics: %{}, policies: %{}}, state)}

  # Handle transport messages from in-memory transport
  def handle_cast({:transport_message, message, opts}, state) do
    # Route message to the appropriate message handler
    operation = Map.get(message, "operation", "unknown")
    meta = Keyword.get(opts, :meta, %{})

    # Process the message through the message handler
    Cybernetic.VSM.System3.MessageHandler.handle_message(operation, message, meta)

    {:noreply, state}
  end

  @doc "Test interface - routes messages through the message handler"
  @spec handle_message(map(), map()) :: :ok | {:error, term()}
  def handle_message(message, meta \\ %{}) do
    operation = Map.get(message, :operation, "unknown")
    Cybernetic.VSM.System3.MessageHandler.handle_message(operation, message, meta)
  end
end

      {:error, _reason} ->
        {:error, :policy_store_unavailable}
    end
  catch
    :exit, _ -> {:error, :policy_store_unavailable}
  end

  # Handle transport messages from in-memory transport
  def handle_cast({:transport_message, message, opts}, state) do
    # Route message to the appropriate message handler
    operation = Map.get(message, "operation", "unknown")
    meta = Keyword.get(opts, :meta, %{})

    # Process the message through the message handler
    Cybernetic.VSM.System5.MessageHandler.handle_message(operation, message, meta)

    {:noreply, state}
  end

  # Test interface - routes messages through the message handler
  def handle_message(message, meta \\ %{}) do
    operation = Map.get(message, :operation, "unknown")
    Cybernetic.VSM.System5.MessageHandler.handle_message(operation, message, meta)
  end

  def handle_call({:put_policy, id, policy}, _from, state) do
    result =
      Pipeline.register_artifact(id, %{
        kind: :corpus,
        source: Pipeline.canonical_json(policy),
        compiled: policy,
        author: "system5_policy",
        provenance: %{via: "put_policy"}
      })

```

## Excerpt 11 — reserve_slot / handle_message call-site census (git grep at `65b5c2d`)

```
lib/ callers of Coordinator.reserve_slot/1: message_handler.ex:256 ONLY
  (plus the definition at coordinator.ex:37-38 and handle_call at :120).
lib/ callers of System2 MessageHandler.handle_message/3:
  coordinator.ex:115 (the cast), coordinator.ex:237 (handle_message/2 test
  interface), amqp_consumer.ex:125 (dispatch :system2, consumer process).
Coordinator.get_stats/0 lib callers: control_supervisor.ex:1267 ONLY.
Coordinator.handle_message/2 callers in lib/: NONE (grep returns no call site).
```

END OF BRIEF. Reminder: NO TOOLS. Write the review now, from this text alone.
