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
