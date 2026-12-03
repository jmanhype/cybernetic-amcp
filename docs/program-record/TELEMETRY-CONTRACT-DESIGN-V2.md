# Q-32 + Q-33 Design v2 — the telemetry contract: DynamicCollector span ingestion (Seam A) and the VSMBridge span-return discards (Seam B)

Supersedes `TELEMETRY-CONTRACT-DESIGN.md` (v1, md5
`503494510421d275ccd048d973144869`). Queue items Q-32 (`amcp-672b`) +
Q-33 (`amcp-5f0e`), both OPEN, ruled as **one telemetry-contract
build** by Jay's closing-slate ruling (2026-12-02). Census commit:
main `65b5c2d`. Written 2026-12-02 after Jay adopted **all 8 gates**
from `TELEMETRY-CONTRACT-DESIGN-WC-REVIEW.md` (Codex seat,
gpt-6.1-terra: 4 SURVIVES / 11 WEAKENED / 7 REFUTED / 3 UNSETTLED)
by tap at 2026-12-02 21:40 CT. DESIGN ONLY — no code changed, no
branch created, no queue writes. Every file:line citation below was
re-verified against `65b5c2d` via `git show`/`git grep` in
`~/workspace/cybernetic-amcp` (no checkout switched), and the
contract claims in §2 were verified against the **pinned telemetry
1.4.3 source itself** (hex tarball, `telemetry.erl`), per Gate 8.

**This is a redesign of Seam A's mechanism, not a revision.** The
WC refuted v1's D3 contingency, its D7 lifecycle riders, its
exception-shape safety claim, its joint-sufficiency claim, and its
bars/forecast as an approval basis. Independent verification for
this v2 then refuted one more v1 claim the WC had only weakened —
the stop-metadata merge (§1.1) — and found that v1's D2 pricing
missed that the correlation test's S2 leg is inert in the test
environment (§1.2). What survives untouched: both defects, both
seams, the Seam B fix shape (D4), the §6 test repairs, the one-build
shape (D6), and A1's direction — attach to the events
`:telemetry.span/3` actually emits. What changes is *how* A1
records a span, because the pinned contract leaves it no other
sound way.

## 0. The surviving core, restated

`:telemetry.span/3` is a function-wrap, not an event. It emits
`<prefix> ++ [:start | :stop | :exception]` and returns only the
wrapped function's result element. DynamicCollector attaches to the
bare prefix `[:cybernetic, :archeology, :span]`
(`dynamic_collector.ex:267-277`), an event nothing ever emits, so
no span from any of the 7 lib producers (P1–P5, the five VSM
message handlers; P6/P7, VSMBridge's `handle_call`s) is ever
collected. VSMBridge destructures span's result-only return as
`{result, _metadata}` at `vsm_bridge.ex:179` and `:213`, splitting
`{:ok, deltas}` into `result = :ok`, payload discarded — its
`push_state`/`pull_state` reply bare `:ok`. 15 of the 23 baseline
names hang off these two seams (4 Seam A + 8 stacked archeology
test-defect + 3 Seam B). Census re-verified for this v2: tree-wide
`git grep "telemetry\.span"` at `65b5c2d` returns exactly the 7 lib
call sites, the 9 test call sites (dynamic_collector_test.exs
×7, dynamic_tracing_test.exs ×2), the collector's dead attach, and
zero consumers of the suffixed events anywhere in `lib/` or
`test/`.

## 1. Verification corrections — inherited claims that failed

### 1.1 REFUTED: v1 §2's stop-metadata merge (the load-bearing correction)

V1 §2.1 stated: "Stop metadata = start metadata merged with the
metadata map the wrapped fn returns." **False for the pinned
telemetry 1.4.3.** In `telemetry.erl`'s `span/3`, the stop event is
executed with `merge_ctx(StopMetadata, DefaultCtx)` — the wrapped
fn's returned metadata **only**. Start metadata is *not* merged in.
(Only the exception event merges: `StartMetadata#{kind => Class,
reason => Reason, stacktrace => Stacktrace}`.) P1–P5's wrapped fns
return `%{payload_size: _}` and nothing else, so a stop event for a
handler span carries **no `system`, no `operation`, no `trace_id`**.

Consequences, stated plainly:

- V1's A1 as specified — record on `:stop` with "metadata = the
  merged stop metadata (start metadata ∪ fn-returned metadata)" —
  would have produced spans with none of the fields the Seam A
  assertions read. Most of the 4 Seam A names and the span-grouping
  name would **still fail** under v1's own design. The WC's item 16
  (joint sufficiency REFUTED) had this second, deeper ground that
  neither the seat nor v1 saw; the seat's §2 verdict is upgraded
  from WEAKENED to **REFUTED on this point** by the pinned source.
- §6's test repairs (`fn -> {:ok, %{}} end`) are sufficient **only**
  under a collector that recovers start metadata — see §3. Under
  v1's stop-only A1 they were not.
- The remedy is the mechanism the library documents for exactly
  this: every span event's metadata carries `telemetry_span_context`
  (a per-call `make_ref()`), documented in 1.4.3 as the key "useful
  for tracing libraries to identify unique executions of span
  events … to match start, stop, and exception events." A1 v2 pairs
  on it (§3).

### 1.2 CORRECTED: v1 §5.1's D2 pricing missed the inert S2 leg

V1 said the correlation test's multi-system leg "exists — S1's
`handle_operation/2` forwards to S2 via `forward_to_coordination/2`
through the configured transport." The code path exists
(system1/message_handler.ex, `forward_to_coordination/2` →
`Cybernetic.Transport.Behaviour.publish("cyb.commands",
"s2.coordinate", msg, source: :system1, meta: meta)`), and the
receiving path is complete (§4, Gate 1). **But in the test
environment the leg is inert**: config/test.exs sets the InMemory
transport, whose delivery is `cast_if_running(Cybernetic.VSM.
System2.Coordinator, …)` (transport/in_memory.ex), and the minimal
test tree (`application.ex:453`, `minimal_test_children/0`) does
not start the Coordinator. With no Coordinator running, the cast is
silently dropped and **no S2 span is ever produced in that test**,
trace_id or not. D2 v2 therefore prices a test-setup change v1 did
not: the correlation test starts the Coordinator (§4, Gate 1; §6).
This also means v1's §5.1 claim "even with A1 perfect, this name
still fails — on a real contract gap" was right in conclusion and
incomplete in mechanism: there were *two* gaps (no correlation
channel; no live S2 leg), and both are priced here.

### 1.3 Verified as stated (no correction)

- The Seam B mechanism and fix (§5), the census counts (§0), the
  `TryClauseError` mechanism of the 8 stacked names, the 15-name
  attribution and the residual-8 name list (§7) — all re-verified
  verbatim at `65b5c2d`.
- The WC's seven REFUTEDs were independently re-verified by the
  review's §3 orchestrator pass and again in this v2's reading:
  `get_caller_info/1` returns a metadata `:caller_info` tuple
  **unchanged** (dynamic_collector.ex:400-404) while its stacktrace
  branch returns `{inspect(module), Atom.to_string(function), …}`
  (:425-426) and the tests assert strings (dynamic_tracing_test.exs
  :31-32; dynamic_collector_test.exs:235-236) — v1's atom-tuple D3
  would have failed its own purpose; `handle_span_event/4` stores
  `metadata: metadata` verbatim (:~318) and `do_export/2` calls
  `Jason.encode!/2` with no rescue (:553); `init/1` (:190-210)
  ignores every attach result, the file contains zero
  `detach`/`terminate`/`whereis`, both handlers `send(__MODULE__,
  …)` (:324, :353), and `start_link` honours a custom `:name`
  (:103-104) the client API ignores; `build_trace_list/1` always
  emits `entry_point:` with `extract_entry_point(nil) -> nil`
  (:483, :491) against dynamic_tracing_test.exs:233-235.
- One WC note sharpened by this v2's reading: the JSON-format test
  (dynamic_tracing_test.exs, "outputs JSON compatible with static
  analysis format") passes today **vacuously** — it drives
  `TrafficGenerator.generate_amqp_messages()`, whose handler calls
  produce no collected spans under the dead attach, so
  `length(traces) > 0` is false and the entry_point branch never
  executes. A1 makes ~26 handler traces appear; the first decoded
  trace's `"entry_point"` is `nil` (the key is always present after
  a JSON round-trip), `Map.has_key?(trace, "entry_point")` is true,
  and `Map.has_key?(nil, "type")` raises. §4 Gate 6 / §6 fix this
  inside the build's bars, as the tasking requires.
- Also verified: **no producer anywhere sets `entry_point_type`**
  (grep: the key appears only in the collector's moduledoc example
  and its extraction code). `entry_point` is nil for every trace
  this collector can currently produce; the JSON test's guard —
  not the collector's shape — is the defect (see RP5).

## 2. The corrected contract (Gate 8 — pinned telemetry 1.4.3 evidence)

From the 1.4.3 hex tarball's `src/telemetry.erl` (mix.lock at
`65b5c2d` pins `{:hex, :telemetry, "1.4.3"}`):

1. **Emission.** `span/3` (:368) emits exactly
   `EventPrefix ++ [:start]` then one of `++ [:stop]` /
   `++ [:exception]`. The bare prefix is never emitted. A process
   killed by an external exit signal mid-span may emit only the
   start event, or none.
2. **Start event.** Measurements `#{monotonic_time, system_time}`
   (both native units). Metadata = start metadata +
   `telemetry_span_context` (a fresh `make_ref()` per span call,
   unless the caller supplied one).
3. **Stop event.** Measurements `#{duration, monotonic_time}`
   (native units). Metadata = **the wrapped fn's returned stop
   metadata only** + `telemetry_span_context` (§1.1). The fn may
   also return a 3-tuple `{result, extra_measurements,
   stop_metadata}`; no in-tree producer does.
4. **Exception event.** Measurements as stop. Metadata = start
   metadata merged with `kind`, `reason`, `stacktrace` +
   `telemetry_span_context`. After emitting, `span/3` **re-raises**
   — producer outcomes (raise/throw/exit) are preserved by the
   library itself, which discharges that half of Gate 4 by
   construction.
5. **Wrapped-fn contract.** Any return other than the tuple forms
   raises `TryClauseError` inside `span/3` (the 8 stacked names).
   `span/3` returns the result element only (Seam B's ground).
6. **Handler execution.** Handlers run **synchronously in the
   emitting process** (`do_execute/4`). A raising handler is
   **detached and logged** (`[:telemetry, :handler, :failure]`
   emitted); the error does **not** propagate into the producer.
   This settles WC item 15 by evidence: a collector handler bug
   costs the handler, never the producer process — but a detached
   handler silently stops collecting, which is why Gate 3's
   lifecycle and Gate 4's no-raise recording path are bars, not
   niceties. Corollary: `attach_many/4` detaches the handler from
   **all** its events on any one failure.
7. **`attach_many/4`** is the real signature (handler_id, events,
   fun, config) → `:ok | {:error, :already_exists}`; v1's
   "attach_many/2-style" phrasing is struck. In-tree precedents
   verified: tool_projection.ex:113, central_aggregator.ex:99,
   goldrush/engine.ex:276, batched_collector.ex:209.

## 3. Seam A v2 — A1 with start/stop pairing (Gate 1–5 shape)

**A1+P.** In `DynamicCollector`:

- **Attach.** Replace the single bare `:telemetry.attach` with one
  `:telemetry.attach_many/4` (id `{:dynamic_tracer, :span}`) over
  the three real events — `[:cybernetic, :archeology, :span,
  :start | :stop | :exception]` — handled by `handle_span_event/4`
  branching on the event suffix. The false-premise comment at
  :268-269 is corrected. The three C2 attaches keep their event
  names, handler, and conversion semantics exactly; they join the
  lifecycle contract (§4, Gate 3) and nothing else about them
  changes.
- **`:start` → open a pending span.** The handler runs in the
  producer process, where the OTEL context and the caller's stack
  live, so it resolves *there*: `trace_id` via the existing
  `get_trace_id/1` order (OTEL current context → `metadata.
  trace_id` → fresh random — precedence unchanged), `parent_span_id`
  via `get_parent_span_id/1`, and caller attribution via
  `get_caller_info/1` (stack shape at the start event:
  `get_caller_info ← handle_span_event ← :telemetry.execute ←
  :telemetry.span ← handle_message` — the drop-5 fallback is
  exercised against this shape; §4 Gate 2 carries the contingency
  if evidence says it lands wrong). It sends the collector
  `{:span_start, ctx, start_record}` where `ctx` is the event's
  `telemetry_span_context` and `start_record` carries the resolved
  ids, attribution, the start metadata, and `timestamp_us` =
  `System.convert_time_unit(measurements.system_time, :native,
  :microsecond)` — the start event's true wall-clock start, exact
  (Gate 5). The collector holds it in a `pending` map in GenServer
  state, keyed by `ctx`. Nothing is recorded in ETS yet: a span is
  recorded **once, at completion** (the collector's existing
  one-row-per-span data model; A3 stays rejected).
- **`:stop` / `:exception` → record once.** The handler sends
  `{:span_complete, ctx, kind, measurements, event_metadata}`. The
  collector pops the pending entry and records one span:
  metadata = pending start metadata **merged under** the event
  metadata (event wins on conflict; for `:exception` the event
  metadata already contains the start metadata plus
  `kind`/`reason`/`stacktrace`, so the merge is lossless either
  way), sanitised per Gate 4 before storage; `duration_us` =
  `System.convert_time_unit(measurements.duration, :native,
  :microsecond)` (v1's handler stored the raw native value in a
  field named `duration_us` — that unit bug is corrected here, not
  carried); `timestamp` = the pending entry's `timestamp_us`;
  attribution/ids from the pending entry. Per-sender mailbox order
  guarantees a span's start message precedes its completion message
  (same producer process sends both).
- **Degraded path.** A completion arriving with no pending entry
  (pending dropped under the cap, or the collector restarted
  mid-span) still records a span from the event alone — ids and
  attribution resolved from the event metadata with `"unknown"`
  attribution — rather than dropping the span. Degradation is
  stated, counted in the build report if exercised, and never
  silent in the code (a `Logger.debug` names it).

**Options priced against the corrected contract:**

- **A1 stop-only (v1's form).** STRUCK — refuted by §1.1; it cannot
  see `system`/`operation`/`trace_id` on the common path.
- **A1+E (producer echo).** Every wrapped fn returns its start
  fields inside its stop metadata (the library docs recommend the
  echo for stop-only handlers), and the §6 test fns return
  `%{trace_id: trace_id}` where grouping matters. Viable and
  smaller in the collector, but: it edits all 7 producers' fn
  bodies plus more test sites, it makes every *future* producer's
  correctness depend on remembering the echo, and it leaves the
  collector unable to collect a correctly-written third-party
  `span/3` call — the collector is the tracing library here, and
  pairing on `telemetry_span_context` is the mechanism 1.4.3
  documents for tracing libraries. **Declined** (the choice is
  Jay's via D1; the recommendation is A1+P).
- **A2 (producers emit explicit events)** and **A3 (record on every
  event)** remain rejected for v1's reasons, which the corrected
  contract does not disturb: A2 rewrites 7 correct producers to
  spare 1 wrong consumer and loses exception pairing; A3 records
  2 rows per span and corrupts the one-row model (the WC's
  correction — 2 rows, not v1's "2–3" — is accepted and changes
  nothing).

## 4. The eight WC gates, discharged as binding design elements

**Gate 1 — Transport proof for D2.** The end-to-end path is now
shown from source, not asserted: S1 `forward_to_coordination/2`
publishes with `meta: meta` in the publish opts → test-configured
`Cybernetic.Transport.InMemory.publish/4` routes `s2.coordinate`
to `:system2` and casts `{:transport_message, message, opts}` to
the Coordinator **when it is running** → Coordinator
`handle_cast({:transport_message, message, opts})` (coordinator.ex)
extracts `meta = Keyword.get(opts, :meta, %{})` and calls
`System2.MessageHandler.handle_message("coordinate", message,
meta)` → S2's span. InMemory passes the opts keyword through
unserialised, so an atom-keyed `trace_id` in S1's `meta` arrives in
S2's `meta` intact. D2's build elements, all binding:
(a) P1–P5 merge a caller-supplied trace id into span **start**
metadata — `trace_meta(meta)` picks `:trace_id`, else `"trace_id"`,
when the value is a non-empty binary, and nothing otherwise;
pairing (§3) carries it into the recorded span, so no stop-side
echo is needed; (b) precedence is the collector's existing order —
an active OTEL context wins over metadata, metadata wins over the
random fallback (`get_trace_id/1` unchanged); under an active OTEL
context the threaded id is therefore inert, stated not hidden;
(c) the correlation test's setup starts the Coordinator
(`start_supervised!`, the Q-29 pattern) and its `generate_s1_message`
helper passes one explicit shared `trace_id` in `meta` — setup and
helper changes only, assertions untouched (§6); (d) the
deterministic proof *is* that test, and the build report must state
the recorded S1 and S2 spans' shared trace_id value's equality with
the explicit id the test supplied. **Nil-counting, ruled:** the
correlation filter maps `Map.get(span.metadata, :system)` with no
nil rejection (dynamic_tracing_test.exs:131-136, verified), but
under (a)+(c) the shared trace_id is unique to that test's S1→S2
chain — a system-less span can join the trace only by carrying that
exact id, and nothing in the test emits one; both recorded spans
carry `:s1`/`:s2` from their producers' start metadata. The
assertion therefore stands unedited, on that stated ground.
**Seam C coexistence, stated:** with the Coordinator running, S2's
`"coordinate"` path reaches `allocate_lanes/1` →
`Coordinator.reserve_slot("s1")` — the Coordinator calling itself
(Seam C, slate line 3's own item, **not** fixed by this build).
The exit propagates through S2's span (its `rescue` does not catch
exits), `span/3` emits the `:exception` event — which carries the
start metadata, hence `:s2` and the threaded trace_id — and
re-raises; the Coordinator dies *after* the S2 span is recorded.
The correlation name passes on the recorded spans; the build
report must disclose the Coordinator's death in that run as a
known Seam C effect, and the test asserts nothing about
Coordinator survival. **AMQP scope limit, stated:** the production
AMQP Publisher's `build_headers/1` (publisher.ex:154-160) reads
only `:causal`, `:correlation_id`, `:source` — `opts[:meta]` is
dropped on the AMQP path today. D2 establishes the correlation
contract on the handler → transport → dispatch path as proven in
the test environment; AMQP header carriage of `meta` is a named
residual outside this build, not a silent gap.

**Gate 2 — Attribution contract.** The recorded `module`/`function`
for every producer, in the exact string form the tests assert
(matching `get_caller_info/1`'s fallback branch output):

| Producer | `module` | `function` | arity |
|---|---|---|---|
| P1–P5 | `"Elixir.Cybernetic.VSM.SystemN.MessageHandler"` | `"handle_message"` | 3 |
| P6/P7 | `"Elixir.Cybernetic.Integrations.OhMyOpencode.VSMBridge"` | `"handle_call"` | 3 |

D3 v2 (replacing the refuted atom form): if — and only if — the
reproduction/first targeted run shows the drop-5 fallback landing
wrong on start events, the build may add `caller_info` metadata at
P1–P7 **in the string form the fallback itself produces** —
`{inspect(__MODULE__), Atom.to_string(:handle_message), 3,
__ENV__.file, __ENV__.line}` (P6/P7: `:handle_call`) — because
`get_caller_info/1` returns a metadata tuple **unchanged**, the
supplied tuple must already be strings. Metadata-only, no logic
change, exercised-or-not reported. Both paths are tested: the
handler suites exercise the fallback path; a new focused test
emits a span carrying string-form `caller_info` and asserts the
recorded attribution equals it (§6).

**Gate 3 — Lifecycle contract** (replaces D7's riders wholesale).
Handlers are owned by the collector's **registered name**, not by
a pid incarnation:
- `init/1` handles every attach result. `{:error, :already_exists}`
  from a handler id is **benign-by-design and logged at debug**:
  telemetry handlers are global and survive a killed collector, and
  a persisted handler with the same fun and config already delivers
  to the (same-named) new incarnation. Any other attach error is
  logged at error and the collector starts degraded, stated in the
  build report if exercised — never silently treated as success
  (v1's `init/1` ignored all results; that ends).
- Handler config carries the registered **name** the collector was
  started under (from `init` opts, default `__MODULE__`). Both
  span and C2 handlers deliver via `pid = Process.whereis(name);
  if pid, do: send(pid, msg)` — send-to-captured-pid, drop-if-nil.
  This removes the `whereis`→`send(__MODULE__)` race and the
  raise-inside-a-producer path in one move: no send to an
  unregistered atom ever happens, and a message to a pid that dies
  mid-flight is dropped by the VM, not raised. (Per §2.6 a raise
  would only detach the handler, but a design that relies on
  detachment-as-error-handling is not acceptable here.)
- `terminate/2` detaches **every** handler id the collector owns:
  the span `attach_many` id, the three C2 ids, and every custom
  `attach_handler/2` id in `state.handlers`. `stop/0` and
  `stop_and_export/1` therefore leave no live handlers. A killed
  collector runs no `terminate/2`; its handlers persist and are
  adopted by the next incarnation under the same name per the
  already-exists rule above. That is the abnormal-restart
  behaviour, defined rather than discovered.
- **Custom `:name` ruling:** handlers bind to the name passed to
  `start_link`; the zero-arity client API (`stop/0`, `get_traces/0`,
  `export_traces/1`, `attach_handler/2`) continues to address
  `__MODULE__` — a pre-existing API limitation this build
  **documents** in the `start_link` @doc rather than silently
  inheriting. All existing tests use the default name. Fixing the
  client API to be name-parameterised is a different item.
- Bar 7's scope guard is amended accordingly (§10): the C2
  attaches may move into this lifecycle management; their event
  names, handler fun, and conversion semantics are frozen.
- Focused tests (§6): stop → `:telemetry.list_handlers([:cybernetic,
  :archeology, :span])` is empty and C2 handlers are gone; restart
  under the same name → spans recorded again with no attach
  failure; a span emitted while no collector is registered is
  dropped without raising in the emitter.

**Gate 4 — Exception/export contract.** Stored span metadata is
sanitised at record time, on **all** recorded spans (stop and
exception alike — the exposure was never exception-only):
- `:stacktrace` is **dropped** (unbounded, tuple-bearing).
- `:telemetry_span_context` is **dropped** (it is the pairing key,
  consumed by the collector; its value is a `make_ref()` and Jason
  cannot encode a reference — verbatim storage would crash export
  on *every* span, not just exceptions).
- `:reason` (exception events) is replaced by a bounded string:
  `inspect(reason)` truncated to 200 bytes [RP1].
- Every remaining value passes a `json_safe/1` walk: maps and
  lists recurse; binaries, numbers, booleans, atoms, and nil pass;
  any other term (tuple, pid, ref, port, function) is replaced by
  its bounded `inspect/1` string. The policy is a named private
  function in the collector with its own focused tests.
- Producer outcomes are preserved by the library (§2.4) — the
  collector only observes. Focused test (§6): a span whose fn
  raises is recorded as an exception span, the raise still
  propagates to the caller, and `export_traces/1` on a trace set
  containing that span returns `:ok` with decodable JSON.

**Gate 5 — Timing and visibility contract.** Ruled:
- **Timestamps are exact, not approximated.** The v1
  `now − duration` derivation is struck. A recorded span's
  `timestamp` is its start event's `system_time` measurement
  converted native→µs; the only error is integer conversion
  truncation, < 1 µs. `duration_us` is the stop/exception
  `duration` converted native→µs by the same function.
- **In-flight spans are not required.** No named consumer reads
  them: `get_traces/0`'s documented span shape includes
  `duration_us`, which an in-flight span cannot have, and
  `mix cyb.trace` exports completed traces. Pending starts are
  mechanism, not product: they are never returned by
  `get_traces/0`. Recorded-at-completion stands.
- **Ordering.** `build_trace_list/1` sorts spans by `timestamp`
  (µs); with exact start timestamps, a nested span's timestamp is
  ≥ its parent's. Focused tests (§6): a span wrapping a known
  ~5 ms sleep records `duration_us` in a stated band
  (4_000 ≤ d < 50_000); nested spans sort parent-before-child.
- **Pending orphans.** A pending entry whose producer died between
  start and completion (the §2.1 kill case) is never completed.
  Orphans live only in collector state, die with the collector,
  and the pending map is capped at `max_traces` entries with
  oldest-first drop [RP2]; a completion that then finds no pending
  entry takes the §3 degraded path.

**Gate 6 — Test and scope reconciliation.** The nil-`entry_point`
landmine (§1.3) is fixed **inside this build's bars**: the
JSON-format test's guard at dynamic_tracing_test.exs:233 is
corrected from key-presence to value-presence —
`if entry_point = trace["entry_point"]` — because the guard's
intent ("if an entry point is present, it must be well-formed")
is defeated by a key that is always present with a nil value, and
because no producer sets `entry_point_type` (§1.3), so the
collector's `entry_point: nil` shape is the honest representation
and is **not** changed [RP5]. Bar 4 is reworded (§10) to permit
exactly the named test changes in §6 — the §6 fn repairs, the
Gate 1 setup/helper changes, this guard correction, and the
focused new tests Gates 1–5 require — and nothing else. Bar 1's
reproduction text is corrected to the triage's actual shapes
(§10): the correlation name fails as
`length(multi_system_traces) == 0`, not `length(traces) == 0`.

**Gate 7 — Measured accounting.** §7 derives both forecasts and
labels them targets. The build receipt reports the **measured**
post-build failure set against `failures-baseline-23.txt`; no
document in this build's chain states a residual count as fact
before it is measured. Bridge caller compatibility is stated from
the verified in-tree census (§5): no in-tree caller adapted to the
bare `:ok`; external consumers are unknowable and the caveat is
recorded, not blocking.

**Gate 8 — Dependency evidence.** Discharged in §2 from the pinned
1.4.3 source: suffixed event shapes and measurements, the
stop-metadata non-merge, synchronous in-producer handler
execution, handler-failure = detach-and-log (never propagate),
`attach_many/4` signature and `{:error, :already_exists}` return.
The build's preflight re-confirms the pin (`mix.lock` telemetry
1.4.3) before any edit; a different pin stops the build.

## 5. Seam B — the VSMBridge fix (unchanged from v1; D4 SURVIVES)

Exactly one correct shape, the contract's (§2.5):

```elixir
# vsm_bridge.ex:179 (push_state) and :213 (pull_state) — before
{result, _metadata} = :telemetry.span([:cybernetic, :archeology, :span], %{...}, fn -> ... end)
# after
result = :telemetry.span([:cybernetic, :archeology, :span], %{...}, fn -> ... end)
```

The wrapped fns do not change — their `{result, metadata}` tuples
are correct *for span's consumption*; only the destructuring is
wrong. After the fix, `push_state` replies `{:ok, deltas}` and
`pull_state` replies `{:ok, remote_updates}`. Caller census
re-verified for this v2: `{:push_state` / `{:pull_state` /
`VSMBridge.push_state` / `pull_state` hits exist only in
vsm_bridge.ex itself (moduledoc, client API :88/:95, handle_calls)
and vsm_bridge_test.exs — no in-tree caller adapted to bare `:ok`;
external consumers remain unknowable (Gate 7 caveat). One seat note
carried honestly: the three bridge tests assert `match?({:ok, _},
result) or …` shapes — they accept the payload but do not verify
its contents; this build does not strengthen them (bar 4 permits
no such edit), and the receipt must not claim payload-content
verification the tests don't perform.

## 6. Test-side repairs and the permitted test-change list

**Repairs (v1 §6, unchanged — and now actually sufficient, because
pairing recovers start metadata):** every site in the census
changes its wrapped fn from `fn -> :ok end` to `fn -> {:ok, %{}}
end` (the eviction site keeps its `Process.sleep(1)`):
dynamic_collector_test.exs ×7, dynamic_tracing_test.exs ×2
(the span-grouping pair). No assertion in those tests is edited.

**The complete permitted test-change list (bar 4's replacement
text — anything beyond this list stops the build):**

1. The 9 wrapped-fn repairs above.
2. Gate 1: correlation-test setup starts the S2 Coordinator;
   `generate_s1_message` passes one explicit shared `trace_id` in
   `meta`. (Setup/helper only; the correlation assertions are
   untouched.)
3. Gate 6: the JSON-format guard correction at
   dynamic_tracing_test.exs:233 (key-presence → value-presence).
   No assertion text changes.
4. New focused tests required by Gates 1–5, added to the two
   existing archeology test files (no new test files): attribution
   via string-form `caller_info` (Gate 2); stop-detaches-all +
   restart-adopts + emit-while-unregistered-drops (Gate 3);
   exception-span recording + raise propagation + export success
   (Gate 4); duration-conversion band + nested ordering (Gate 5).

## 7. Affected baseline names and the honest accounting (Gate 7)

The 15 names are v1 §7's list, re-verified against
`failures-baseline-23.txt` verbatim: Seam A ×4 (DynamicTracingTest:
System1 handler, all VSM handlers, trace correlation, AMQP traffic
generator), archeology span misuse ×8 (DynamicCollectorTest ×7 +
DynamicTracingTest span grouping), Seam B ×3 (VSMBridgeTest
push ×2, pull ×1). The other 8 of the 23 are not this build's:
Seam C ×1 (VSMPathTest), RouterTest ×3, SSRFTest ×3,
MessageHandlerTest ×1 — owned by closing-slate lines 3 and 19.

**Forecast, derived and labelled a target (not a headline, not a
fact):**

| Ruling | Names cleared | Residual |
|---|---|---|
| D2 adopted **and** its Gate 1 proof passes | 15 | **8** — exactly the non-build names above |
| D2 declined (bar-2 carve-out) | 14 | **9** — the 8 above + the correlation name, carried as a named, ruled residual |

The D2-declined figure is **23 → 9** wherever that variant is
named; v1's unqualified "23 → 8" headline is struck. Under the
recommended ruling (D2 adopted), 23 → 8 is the *target*, and the
merge receipt reports the measured set — if the measured set is
not the target, the receipt says so and names the difference. The
JSON-format name is not in the 23 (it passes today, vacuously);
the Gate 6 fix is in scope precisely so it does not become a 16th
name the build *adds* to the failure set — the post-build set must
not contain it.

## 8. Decisions for Jay — the amended slate (every change from v1 flagged)

- **D1 — Seam A ingestion shape. REVISED.** V1's A1 (attach to the
  suffixed events, record on stop from "merged" metadata) is
  struck: its merge premise is refuted by the pinned source
  (§1.1). The choice now: **A1+P** — attach via `attach_many/4` to
  `:start`/`:stop`/`:exception`, pair start→completion on
  `telemetry_span_context`, record once at completion (§3) — over
  A1+E (producer echo, priced and declined in §3), A2, and A3
  (both still rejected). *Recommended: A1+P.*
- **D2 — The correlation channel. REVISED.** As v1 (thread a
  caller-supplied `trace_id` from `handle_message/3`'s `meta` into
  span start metadata at P1–P5; normalisation and precedence per
  Gate 1) **plus** the element v1's pricing missed: the correlation
  test starts the S2 Coordinator, without which the S2 leg never
  runs in the test environment (§1.2). The decline alternative is
  unchanged in shape and now correctly priced: bar-2 carve-out,
  residual **23 → 9** (§7). The broader OTEL-context redesign
  remains unpriced and unrecommended; the AMQP `meta`-drop is a
  named residual, not folded in (Gate 1). *Recommended: adopt D2
  as revised.*
- **D3 — Attribution contingency. REPLACED.** V1's atom-tuple form
  is REFUTED (it fails the string assertions it exists to save,
  §1/WC item 12). Replacement: the same narrow pre-authorisation
  with the **string form** — `caller_info` supplied as
  `{inspect(module), Atom.to_string(function), arity, file, line}`
  at P1–P7 (P6/P7: `"handle_call"`), metadata-only, triggered only
  by a named reproduction/targeted failure of the fallback on
  start events, exercised-or-not reported (Gate 2). *Recommended:
  pre-authorise as replaced.*
- **D4 — Seam B fix shape. UNCHANGED (SURVIVES).** §5 verbatim:
  `result = :telemetry.span(...)` at vsm_bridge.ex:179 and :213,
  wrapped fns untouched. *Recommended: adopt as stated.*
- **D5 — Test repairs ride in the same build. REVISED in its bar,
  not its substance.** The 9 fn repairs ride along as v1 said, but
  v1's blanket no-assertion-drift bar 4 is struck — it forbade the
  Gate 6 correction this build requires — and replaced by §6's
  enumerated permitted-change list (fn repairs, Gate 1 setup/
  helper, Gate 6 guard, Gates 1–5 focused tests; anything beyond
  stops the build). *Recommended: yes, under the §6 list.*
- **D6 — One build for Q-32 + Q-33. UNCHANGED in shape, REVISED
  in its receipt.** Single branch, single merge, both items closed
  by one receipt — but the receipt reports the **measured**
  post-build failure set (Gate 7); it does not restate a forecast
  as the outcome. *Recommended: yes.*
- **D7 — Attach-lifecycle riders. REPLACED.** V1's three riders
  (detach in `terminate/2`, `whereis` guard, comment/@doc fixes)
  are REFUTED as sufficient (WC item 14). Replacement: the Gate 3
  lifecycle contract in full — attach results handled with
  already-exists adoption, name-owned handlers, send-to-captured-
  pid delivery, detach-everything in `terminate/2`, the custom
  `:name` mismatch ruled and documented, and the C2 attaches
  joining lifecycle management with their semantics frozen. The
  comment and @doc corrections survive inside it. *Recommended:
  adopt the Gate 3 contract.*
- **D8 — WC. SURVIVES, discharged.** The cross-family pass ran
  (Codex seat, 2026-12-02); this v2 is its product, with all 8
  gates adopted by Jay's tap. No second WC on v2 is proposed —
  the gates are now binding bars, and the build's receipts are
  where they are proven.

## 9. Reviser picks (mine, separately labelled — rule on any of them; none is a gate)

- **RP1 — `:reason` bound:** `inspect(reason)` truncated to 200
  bytes in stored exception metadata. The *policy* (bounded string)
  is Gate 4; the number is mine.
- **RP2 — Pending cap:** the pending-span map is capped at
  `max_traces` entries (the collector's existing configured bound),
  oldest-first drop, with the §3 degraded path absorbing the
  consequence. Reusing the existing knob avoids a second config
  surface.
- **RP3 — Attribution resolved at the `:start` event** (ids and
  caller info computed in the producer process when the span
  opens, carried in the pending record) rather than at completion,
  where the OTEL context may already have changed. Forced in
  direction by §2.6 (context and stack live in the producer
  process); the start-event choice over a stop-event resolution
  in the same process is mine.
- **RP4 — Pairing over producer echo** is presented inside D1 as
  the recommendation; if Jay prefers A1+E's smaller collector, D1
  is where to rule it — §3 prices both.
- **RP5 — The Gate 6 fix lands on the test side** (guard
  correction) rather than the collector side (omitting
  `entry_point` when nil). Gate 6 permits either; the test's guard
  is the defect (§1.3), and changing `get_traces/0`'s public shape
  to spare it would move a test bug into the API.

## 10. Build scope and bars (if approved)

**Exact diff bar — files a build may touch, and only these:**

1. `lib/cybernetic/archeology/dynamic_collector.ex` — A1+P attach
   (`attach_many/4`, suffix branch, pairing, pending map), Gate 3
   lifecycle (attach-result handling, name-config delivery,
   `terminate/2` detach-all), Gate 4 metadata policy, false-premise
   comment and `attach_handler/2` / `start_link` @doc corrections.
2. `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex` —
   §5, two sites, nothing else.
3. `lib/cybernetic/vsm/system{1,2,3,4,5}/message_handler.ex` —
   D2 start-metadata trace merge only (~3 lines each); plus, only
   if D3 triggers, `caller_info` start metadata (Gate 2 string
   form; P6/P7's site is file 2, same trigger).
4. `test/cybernetic/archeology/dynamic_collector_test.exs` —
   7 fn repairs + the Gate 2/3/4/5 focused tests assigned there.
5. `test/integration/dynamic_tracing_test.exs` — 2 fn repairs,
   Gate 1 setup/helper, Gate 6 guard correction, remaining
   focused tests.

No other files. In particular: no change to any wrapped fn's body
or return in P1–P7 (D2/D3 touch start metadata only), no change to
the C2 event names or `handle_telemetry_event/4` semantics, no
Seam C fix, no AMQP header work, no OTEL-helper change.

**Bars for the build:**

1. **Reproduction-red first.** Before any edit, on pristine
   `65b5c2d`, the three targeted suites run and fail with these
   named mechanisms, saved as `failures-telemetry-base.txt` in the
   audit dir: DynamicCollectorTest 7/7 `TryClauseError`;
   DynamicTracingTest — System1, all-handlers, and AMQP-traffic
   names with `length(traces) == 0`, the correlation name with
   `length(multi_system_traces) == 0` (corrected shape, Gate 6),
   span grouping with `TryClauseError`; VSMBridgeTest 3/3 replying
   bare `:ok`. The §3/Gate 2 attribution question (does the drop-5
   fallback land on `handle_message` at start events?) is answered
   by evidence inside this item — a scratch pairing check or the
   build's first targeted run — never by assertion in the report;
   its answer is what triggers or retires D3.
2. **Targeted suites green, twice.** `dynamic_collector_test.exs`,
   `dynamic_tracing_test.exs`, `vsm_bridge_test.exs` all pass in
   isolation and in the ordinary full-suite run, two consecutive
   full-suite runs. All 15 §7 names gone. If D2 is ruled against,
   this bar is 14/15 with the correlation name carried into the
   post-build baseline as the named D2-declined residual (§7) —
   decided here, in advance, not discovered.
3. **Exactly one span per span call (strengthened).** A probe in
   the build report records: one known span call → **exactly 1**
   recorded span; the grouping test's two calls → that trace's
   `span_count` is **exactly 2** (the assertion is `>= 2`; the bar
   is the exact count). A build that records on `:start` as well
   as at completion fails this bar even if the suites pass.
4. **No test drift beyond §6.** The full test diff is shown in the
   build report and contains only §6's enumerated changes. No
   assertion text changes anywhere except the Gate 6 guard
   correction, which changes a condition, not an assertion. If a
   further test change turns out to be needed, the build stops and
   reports — it does not edit and proceed.
5. **Gate bars.** Gate 1: the build report states the S1 and S2
   spans' shared trace_id equals the correlation test's explicit
   id, and discloses the Coordinator's Seam C death in that run.
   Gate 3: the stop/restart/emit-unregistered focused tests pass;
   after `stop/0`, `:telemetry.list_handlers/1` shows no collector
   handlers. Gate 4: the exception/export focused test passes —
   exception span recorded, raise propagated, export `:ok` and
   decodable. Gate 5: the duration-band and nested-ordering tests
   pass. Gate 8: the preflight re-confirms telemetry 1.4.3 in
   `mix.lock`; a different pin stops the build.
6. **Full-suite accounting against the 23-name baseline.**
   Post-build failure set ⊆ the §7 residual names for the ruling
   in force (8 under D2-adopted, 9 under D2-declined) and does not
   contain the JSON-format name; any extra is handled under the
   flake-control protocol — tree-identity proof plus isolation
   re-runs, disclosed by name, unsoftened. The two documented
   flake families (PolicyArtifactsTest seed race, VSMPathTest
   rotation) remain flakes, not baseline. Failure lists saved as
   `failures-telemetry-branch.txt` / `failures-telemetry-merge.txt`;
   a new canonical baseline file (`failures-baseline-8.txt`, or
   `failures-baseline-9.txt` if D2 is declined) is written at merge
   from the measured set.
7. **BOOT_OK soak** (`boot_check.exs` in the audit workspace,
   `mix run --no-start`) on branch and merged tree, per program
   pattern.
8. **Scope guard.** `git diff --stat` for the branch shows only
   the §10 files, with the 5-handler touches present only under
   D2 (or D3-if-triggered), each reported as such.

## 11. What the fix must NOT do

- **No stop-only recording.** A collector that reads spans from
  `:stop` events without pairing (or an equivalent start-metadata
  channel) reinstates the §1.1 refutation, whatever the suites say.
- **No verbatim metadata storage.** `:stacktrace` and
  `:telemetry_span_context` never reach ETS; nothing reaches
  `Jason.encode!/2` that has not passed the Gate 4 policy.
- **No masked green.** No `:skip`, no new tags or gates, no
  loosened assertions, no rescuing the `TryClauseError` in tests.
- **No silent §5/Gate improvisation.** Correlation, attribution,
  and lifecycle are decided by D2/D3/Gate 3 or by the named
  carve-outs — a build that quietly restructures an assertion,
  hard-codes a trace id in the collector, or swallows an attach
  error has failed this item regardless of colour.
- **No scope creep into the neighbours.** Seam C (the Coordinator
  self-call) is disclosed where this build's proof touches it and
  fixed nowhere; AMQP `meta` carriage and OTEL-context redesign
  are named residuals, not riders.
- **No contract invention.** The collector records
  `:telemetry.span/3` spans on the one prefix and the three named
  C2 events. Other prefixes (e.g. OTEL `with_span`) are a
  different item.

## 12. Expected end state

Measured, not promised: the 15 §7 names clear under the
recommended ruling, the honest baseline moves to the 8 names owned
by closing-slate lines 3 and 19 (target §7; the receipt reports
what was measured), the JSON-format test passes on real traces for
the first time, and `mix cyb.trace` / `get_traces/0` return the VSM
handler spans — with correct systems, operations, trace grouping,
µs durations, and exact start timestamps — that the moduledoc has
always claimed they capture. `VSMBridge.push_state/2` /
`pull_state/2` return the payloads their moduledoc, client API,
and tests have always claimed. Q-32 and Q-33 close at the single
merge, the receipt naming the measured baseline change and whether
the D3 contingency was exercised.

## 13. Ruling slate — the single approval asked

**Approve TELEMETRY-CONTRACT-DESIGN-V2 as written — A1+P (§3) +
the Seam B fix (§5) + the §6 test repairs, with D2 adopted as
revised, D3 pre-authorised in its replaced string form, and the
Gate 3 lifecycle contract replacing D7 — and authorise the one
build (one branch, one merge, closing Q-32 + Q-33) under the §10
diff bar and bars.** That is the only approval this document asks
for. Ruling against any single decision (most plausibly D2, whose
decline is fully priced at §7: 14/15 names, residual 23 → 9)
amends the build by that decision's own terms and needs no new
design.
