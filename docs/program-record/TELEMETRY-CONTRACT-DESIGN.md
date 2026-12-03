# Q-32 + Q-33 Design — the telemetry contract: DynamicCollector span ingestion (Seam A) and the VSMBridge span-return discards (Seam B)

**Queue:** Q-32 (`amcp-672b`) + Q-33 (`amcp-5f0e`), both OPEN. Created 2026-12-02 from closing-slate lines 1 and 2 (Jay's closing-slate ruling, 2026-12-02, "as recommended"); the slate and both queue items explicitly allow lines 1+2 to be ruled as **one telemetry-contract build**, and this design is written for that single build.
**Repo:** jmanhype/cybernetic-amcp @ `65b5c2d` (census commit = current main; read via `git show`/`git grep` at that commit in `~/workspace/amcp-merge` — no checkout was switched, no branch created, no code changed).
**Sources:** `CLOSING-SLATE.md` lines 1–2; `BASELINE-23-TRIAGE.md` Seam A, Seam B, and the archeology test-defect section; `failures-baseline-23.txt` (the canonical 23 names).
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 / Q-item pattern.
**Charter:** census every `:telemetry.span/3` producer and consumer in `lib/` and `test/` at `65b5c2d`; state the correct event names and return contract; price the ingestion shapes; fix the VSMBridge shape; enumerate the affected baseline names; give options + decisions with one recommendation; define build bars.

**Headline:** both reported defects are real and verified verbatim at `65b5c2d`, and they are the same misunderstanding twice: **`:telemetry.span/3` is a function-wrap, not an event.** It *emits* three suffixed events (`<prefix> ++ [:start | :stop | :exception]`) and it *returns* only the wrapped function's result element. The collector attaches to the bare prefix (an event nothing ever emits), and VSMBridge destructures the return as if span handed back the wrapped function's whole `{result, metadata}` tuple. **15 of the 23 baseline names** hang off these two seams (4 Seam A + 8 stacked test-defect + 3 Seam B). The census also surfaces **two latent blockers the triage did not price**, both inside Seam A's blast radius, both stated in §5: (i) the trace-correlation name cannot pass on attach repair alone — no producer threads a shared `trace_id` into span metadata, so independently-called handlers can never land in one trace; (ii) the tracing tests assert span `module`/`function` attribution that the collector derives from a drop-5 stacktrace heuristic whose behaviour on `:stop` events is unproven. Both are priced, with a recommendation for (i) and a narrowly pre-authorised contingency for (ii); neither expands the build beyond the named files.

---

## 1. Census — every `:telemetry.span/3` producer and consumer at `65b5c2d`

Tree-wide `git grep "telemetry\.span"` at `65b5c2d`: **7 call sites in `lib/`, 9 in `test/`, exactly 1 consumer.**

### 1.1 Producers (all use the same prefix `[:cybernetic, :archeology, :span]`)

| # | Site | Span call | Start metadata | Wrapped fn returns |
|---|---|---|---|---|
| P1 | `lib/cybernetic/vsm/system1/message_handler.ex:13` | `handle_message/3` | `%{system: :s1, operation: operation}` | `{result, %{payload_size: _}}` ✓ |
| P2 | `lib/cybernetic/vsm/system2/message_handler.ex:10` | `handle_message/3` | `%{system: :s2, operation: operation}` | `{result, %{payload_size: _}}` ✓ |
| P3 | `lib/cybernetic/vsm/system3/message_handler.ex:10` | `handle_message/3` | `%{system: :s3, operation: operation}` | `{result, %{payload_size: _}}` ✓ |
| P4 | `lib/cybernetic/vsm/system4/message_handler.ex:10` | `handle_message/3` | `%{system: :s4, operation: operation}` | `{result, %{payload_size: _}}` ✓ |
| P5 | `lib/cybernetic/vsm/system5/message_handler.ex:39` | `handle_message/3` | `%{system: :s5, operation: operation}` | `{result, %{payload_size: _}}` ✓ |
| P6 | `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:180` | `handle_call({:push_state, _})` (destructure at :179) | `%{system: :vsm_bridge, operation: :push_state, tenant_id: _}` | `{{:ok, deltas}, metadata}` ✓ (fn side correct) |
| P7 | `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:214` | `handle_call({:pull_state, _})` (destructure at :213) | `%{system: :vsm_bridge, operation: :pull_state, tenant_id: _}` | `{{:ok, remote_updates}, metadata}` ✓ (fn side correct) |

All seven wrapped functions are contract-correct on the *return-tuple* side. The five handlers use their span return correctly (it is `handle_message/3`'s own return value). Only P6/P7 misuse the return (§4). No other `:telemetry.span/3` call exists in `lib/`; in particular the OTEL helper (`Cybernetic.Telemetry.OTEL.with_span/3`, Q-25) is a different mechanism (real OpenTelemetry spans) and is **not** a producer for this collector.

### 1.2 Consumers

| # | Site | What it attaches to | Status |
|---|---|---|---|
| C1 | `DynamicCollector.attach_span_handlers/0`, `lib/cybernetic/archeology/dynamic_collector.ex:267-277` (called from `init/1`) | bare `[:cybernetic, :archeology, :span]` via `:telemetry.attach` (handler id `{:dynamic_tracer, :span}`, handler `&handle_span_event/4`) | **DEAD** — the bare event is never emitted (§2) |
| C2 | same function, :281-296 | `[:cyb, :amqp, :publish]`, `[:cyb, :amqp, :consume]`, `[:cybernetic, :edge, :endpoint, :stop]` via `handle_telemetry_event/4` | LIVE — these are real `:telemetry.execute/3` event names; this is why the one DynamicTracingTest name that passes ("generates HTTP telemetry events") passes |
| C3 | `DynamicCollector.attach_handler/2` (public API, dynamic_collector.ex:~173-190) | caller-supplied event name | Generic API, not a span consumer; its @doc example cites the bare span event as an example event name — doc text that teaches the false premise, corrected as a rider (§6) |

Tree-wide grep for any consumer of the *suffixed* events (`[:cybernetic, :archeology, :span, :start | :stop | :exception]`): **zero hits in `lib/` and `test/`**. Nothing anywhere in the tree listens to the events the producers actually emit. The only downstream consumer of collected spans is the `mix cyb.trace` task (`lib/mix/tasks/cyb.trace.ex:115,137`), which starts the collector and exports whatever it gathered — today, only C2's events.

### 1.3 Test-side span call sites (all contract-violating, §5 of the triage)

`test/cybernetic/archeology/dynamic_collector_test.exs`: 7 sites — lines 35, 67, 101, 131, 160, 185, 209 (each `fn -> :ok end`, one with a `Process.sleep(1)` before the `:ok`). `test/integration/dynamic_tracing_test.exs`: 2 sites — lines 81, 91 (the span-grouping test; both `fn -> :ok end`, start metadata carries an explicit `trace_id`).

---

## 2. The correct contract (telemetry 1.4.3, per `mix.lock` at `65b5c2d`)

`:telemetry.span/3(event_prefix, start_metadata, fun)`:

1. **Emission.** It emits exactly three possible events, all suffixed: `event_prefix ++ [:start]`, `++ [:stop]`, `++ [:exception]`. The bare `event_prefix` is **never** emitted. Start measurements carry `monotonic_time`; stop and exception measurements carry `duration` (native units) and `monotonic_time`. Stop metadata = start metadata merged with the metadata map the wrapped fn returns; exception metadata additionally carries `kind`, `reason`, `stacktrace`.
2. **Wrapped-fn contract.** `fun` **must** return `{result, stop_metadata_map}`. Any other return raises `TryClauseError` inside `span/3` itself (telemetry.erl) — this is the archeology tests' crash (§1.3), before any assertion runs.
3. **Return contract.** `span/3` returns **`result` only** — the first element of the wrapped fn's tuple. The metadata element is consumed by the stop event and is not returned to the caller.

Measured against this contract, the collector's own comment at dynamic_collector.ex:268-269 ("Attach to :telemetry.span events — These are emitted by :telemetry.span/3 calls") states the false premise in the code's own words, and `handle_span_event/4`'s field reads betray the same confusion: it reads `measurements.start_time` (a key no span event carries) and `measurements.duration` (present only on stop/exception) — i.e. the handler was written as if one bare event carried a completed span. On a stop event, every field it needs is present except a start timestamp, which is derivable (`system_time ≈ now − duration`, converting `duration` from `:native` to `:microsecond`).

---

## 3. Seam A — the ingestion shape (4 baseline names + the 8 stacked test names)

### Options

- **A1 — Attach to the real suffixed events (RECOMMENDED).** In `attach_span_handlers/0`, replace the single bare attach with one `:telemetry.attach_many/2`-style attach (in-tree precedents: `tool_projection.ex:113`, `central_aggregator.ex:99`, `goldrush/engine.ex:276`, `batched_collector.ex:209`) over the three real events, with the handler branching on the event suffix:
  - `:start` → ignore (return `:ok`, record nothing — a span is recorded once, when it completes);
  - `:stop` → record one span: `duration_us` from `measurements.duration` (native→µs), `timestamp` derived as now − duration, metadata = the merged stop metadata (start metadata ∪ fn-returned metadata, so `system`, `operation`, `payload_size`, and any `trace_id` are all present);
  - `:exception` → record one span flagged as an exception (metadata gains `error: true`, `kind`, `reason` — not the stacktrace, which is unbounded), same duration/timestamp derivation.
  
  Riders, same file, all forced by the same attach lifecycle: (a) the collector currently has **no `terminate/2` and never detaches** (census: zero `detach`/`terminate` in the file), so handlers leak past `stop/0` and a leaked `handle_span_event/4` would `send(__MODULE__, …)` to an unregistered name and raise inside a producer process — guard the send with a `Process.whereis(__MODULE__)` check and detach the span handlers in `terminate/2`; (b) correct the false-premise comment at :268-269 and the `attach_handler/2` @doc example (C3). *Cost:* 1 lib file (`dynamic_collector.ex`), ~40 lines changed. *Risk:* the two latent blockers in §5 — priced there, not hidden here. Producers P1–P7 need **no change** for A1 itself (their emission is already correct); the only producer-side change in this design is the §5.1 trace-id threading, decided separately as D2.
- **A2 — Producers emit explicit events; collector keeps a single attach.** Drop `:telemetry.span/3` at P1–P7 (or supplement it) and have each producer `:telemetry.execute([:cybernetic, :archeology, :span], measurements, metadata)` with a hand-built completed-span payload, which the existing bare attach then receives. *Rejected:* it throws away the one thing `span/3` exists for — guaranteed start/stop/exception pairing and duration measurement — and replaces it with seven hand-rolled emission sites that must each remember to measure duration and handle the exception path (none of the seven producers' wrapped bodies would emit anything on a raise, silently losing exactly the spans that matter most). It also rewrites 7 producer sites to fix 1 consumer, and it breaks the contract for any future `span/3` producer, who would emit correctly and still not be collected. The defect is in the consumer; the fix belongs in the consumer.
- **A3 — Attach to all three events and record on each.** *Rejected:* it records 2–3 rows per logical span (a duration-less start row, a stop row, possibly an exception row), corrupting `span_count`, the grouping assertions, and the export format the static-analysis tooling consumes. Recording exactly once, at completion, is the collector's existing data model (one ETS row per span); A3 changes the model to fix the attach.

### What A1 does to `handle_span_event/4`

The function stays the single span handler; it gains the suffix branch and the timestamp derivation, and `get_trace_id/1` / `get_parent_span_id/1` / `get_caller_info/1` are unchanged (their inputs — merged stop metadata and the OTEL context of the *emitting* process, which is where telemetry handlers run — are all present on stop events). The C2 existing-event attaches and `handle_telemetry_event/4` are untouched.

---

## 4. Seam B — the VSMBridge fix (3 baseline names)

There is exactly one correct shape; it is not an option, it is the contract (§2.3):

```elixir
# push_state, vsm_bridge.ex:179 — before
{result, _metadata} =
  :telemetry.span([:cybernetic, :archeology, :span], %{...}, fn -> ... {{:ok, deltas}, metadata} end)
{:reply, result, %{state | last_sync_at: DateTime.utc_now()}}

# after
result =
  :telemetry.span([:cybernetic, :archeology, :span], %{...}, fn -> ... {{:ok, deltas}, metadata} end)
{:reply, result, %{state | last_sync_at: DateTime.utc_now()}}
```

Identically at :213 for `pull_state` (`{:ok, remote_updates}`). The wrapped fns do not change at all — their `{result, metadata}` tuples are correct *for span's consumption*; only the callers' destructuring is wrong. After the fix, `push_state/2` replies `{:ok, deltas}` and `pull_state/2` replies `{:ok, remote_updates}`, which is what the module's client API (`push_state/2` at :87, `pull_state/2` at :94), the moduledoc usage, and the three failing tests all already expect. Census corroboration (triage, re-verified by grep): these are the **only two** result-destructuring span sites in `lib/`. No other caller, in `lib/` or `test/`, pattern-matches a span return as a tuple (the five handlers return it whole; the tests discard it).

*Cost:* 1 lib file, 2 sites, −2 pattern matches. *Risk:* minimal — any external caller that had adapted to the bare `:ok` reply would now receive the documented payload; the tree contains no such caller (grep for `{:push_state` / `{:pull_state` call sites: only the test file and the client API, which passes the reply through).

---

## 5. Census additions — two latent blockers inside Seam A the triage did not price

The triage proved the 4 Seam A names fail with `length(traces) == 0` and classified them on that mechanism. It did not — and in isolation could not — prove they *pass* once spans flow. Two of the four carry second-order requirements this census found by reading the assertions against the producers. Both are disclosed here so the build cannot discover them mid-flight and improvise.

### 5.1 Trace correlation requires a threaded `trace_id` (affects 1 of the 4 names)

"trace correlation across operations captures execution flow from handler to handler" (DynamicTracingTest) drives **one** S1 `handle_message("operation", …)` call and asserts some collected trace contains spans with **more than one distinct `:system`** in metadata. The multi-system leg exists — S1's `handle_operation/2` forwards to S2 via `forward_to_coordination/2` (system1/message_handler.ex) through the configured transport — but grouping is by `trace_id`, and `get_trace_id/1` resolves, in order: OTEL current context (absent in these tests — no OTEL span is open), then `metadata.trace_id`, then **a fresh random id per span**. No producer puts a `trace_id` in span metadata: P1–P5's start metadata is `%{system, operation}` only, and `handle_message/3`'s third argument (`meta`, the caller's correlation channel) is never merged in. So even with A1 perfect, sequential handler spans land in *separate* traces with one system each, and this name still fails — honestly, on a real contract gap: **the span contract has no correlation channel.**

*Priced repair (D2):* producers P1–P5 merge a caller-supplied trace id into span start metadata when present — `Map.merge(%{system: …, operation: …}, trace_meta(meta))` where `trace_meta` picks `:trace_id`/`"trace_id"` from `meta` when it is a non-empty binary, ~3 lines per handler, identical shape ×5 — and the correlation test passes one shared trace id through the `meta` of its generated messages (test-side, assertions untouched). This is the same channel the span-grouping test already uses when it puts `trace_id` directly in start metadata (§1.3), so the contract it establishes — *span start metadata carries `trace_id` when the caller supplies one* — is already the tests' own convention; the handlers are the only parties not honouring it. VSMBridge (P6/P7) is excluded: its calls are single-span operations with no cross-handler correlation claim. If Jay rules against D2, this one name must be **carved out of the build's green bar in advance** (bar 2 in §7 is written to make that carve-out explicit rather than discovered), not silently absorbed.

### 5.2 Span attribution (`module`/`function`) rests on an unproven stacktrace heuristic (affects 2 of the 4 names)

"traces System1 message handler" and "traces all VSM system handlers" assert collected spans carry `module == "Elixir.Cybernetic.VSM.SystemN.MessageHandler"` and `function == "handle_message"`. Producers supply neither in metadata; `handle_span_event/4` derives them from `get_caller_info/1`: metadata `:caller_info` (never supplied) or a fallback that takes the *emitting process's* current stacktrace, drops 5 frames, and takes the first non-collector/non-GenServer frame. On a `:stop` event the handler runs inside `:telemetry.span/3`'s emission, in the producer's process, with `handle_message/3` still on the stack — so the heuristic *can* land correctly, but the drop-5 constant was tuned (if ever) against the dead bare-event world, where it never executed at all. **This is unproven either way and cannot be settled by reading; the reproduction run (§7, bar 1) settles it.** If it lands wrong, the honest fix is producer-side and tiny: P1–P5 (and P6/P7 for consistency) add `caller_info: {__MODULE__, :handle_message, 3, __ENV__.file, __ENV__.line}`-shaped metadata — `get_caller_info/1` already reads exactly that key and 5-tuple first, before the stacktrace fallback. This design asks Jay to pre-authorise that contingency narrowly (D3): metadata-only additions at the already-named producer sites, triggered only by a named reproduction failure, reported as exercised-or-not in the build report. The alternative — build stops and re-queues on a 3-line metadata fix — is ceremony; the alternative of silently editing is worse.

---

## 6. Test-side repairs (the 8 stacked names — same build, per slate line 1)

Every site in §1.3 changes its wrapped fn from `fn -> :ok end` to `fn -> {:ok, %{}} end` (the eviction site keeps its `Process.sleep(1)`, returning `{:ok, %{}}` after it). Nothing else in those tests changes: no assertion is edited, added, or removed — the tests were written against a collector that hears spans, and with A1 + these fn repairs they test exactly what they always claimed to test. Files: `test/cybernetic/archeology/dynamic_collector_test.exs` (7 sites) and `test/integration/dynamic_tracing_test.exs` (2 sites, plus the §5.1 meta threading in its message helpers if D2 is approved). The §3 riders' doc corrections (`attach_handler/2` example) live in the lib file, not the tests.

**Stacking note (from the triage, load-bearing for the bars):** the two sides are independently necessary and jointly sufficient in mechanism — fixing only the tests converts the 8 crashes into Seam A failures (collector still hears nothing); fixing only the collector leaves the 8 crashing in their own span calls. The build must land both, and the reproduction bar (§7.1) must show both failure shapes at base.

---

## 7. Affected baseline names — 15 of 23

From `failures-baseline-23.txt` (canonical at `65b5c2d`), verbatim:

**Seam A — real defect (4):**
1. `test VSM handler tracing traces System1 message handler (Cybernetic.Integration.DynamicTracingTest)`
2. `test VSM handler tracing traces all VSM system handlers (Cybernetic.Integration.DynamicTracingTest)`
3. `test trace correlation across operations captures execution flow from handler to handler (Cybernetic.Integration.DynamicTracingTest)` — §5.1 applies
4. `test traffic generator generates AMQP telemetry events (Cybernetic.Integration.DynamicTracingTest)`

**Archeology span misuse — test defect, stacked on Seam A (8):**
5. `test get_traces/0 returns traces grouped by trace_id (Cybernetic.Archeology.DynamicCollectorTest)`
6. `test export_traces/1 exports traces to JSON file (Cybernetic.Archeology.DynamicCollectorTest)`
7. `test stop_and_export/1 stops collector and exports traces (Cybernetic.Archeology.DynamicCollectorTest)`
8. `test memory management evicts old traces when max_traces exceeded (Cybernetic.Archeology.DynamicCollectorTest)`
9. `test trace ID extraction extracts trace_id from OpenTelemetry context when available (Cybernetic.Archeology.DynamicCollectorTest)`
10. `test trace ID extraction generates fallback trace_id when OTEL context unavailable (Cybernetic.Archeology.DynamicCollectorTest)`
11. `test span structure spans have correct structure (Cybernetic.Archeology.DynamicCollectorTest)`
12. `test span grouping groups spans by trace_id (Cybernetic.Integration.DynamicTracingTest)`

**Seam B — real defect (3):**
13. `test push_state/2 pushes local state to remote (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)`
14. `test push_state/2 accepts system filter option (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)`
15. `test pull_state/2 pulls remote state and merges (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)`

**Not in this build (the other 8 of 23):** Seam C's VSMPathTest name (closing-slate line 3, its own item), the 3 stale RouterTest chain names and the 3 wildcard-DNS SSRFTest names and the 1 minimal-tree MessageHandlerTest name (closing-slate line 19's test-hygiene item). This build neither touches nor claims them; the post-build baseline is **23 → 8 names**, and those 8 are exactly the names owned by slate lines 3 and 19.

---

## 8. Recommendation

**A1 + the §4 Seam B fix + the §6 test repairs, as one build closing both Q-32 and Q-33, with D2 (trace-id threading) included and D3 (attribution contingency) pre-authorised.** One branch, one merge, both queue items closed by the same receipt. The diff surface is 4 files of substance — `lib/cybernetic/archeology/dynamic_collector.ex`, `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex`, the two archeology test files — plus, under D2/D3, metadata-only touches in the five VSM message handlers. Every element is either the contract's only correct shape (Seam B, the test fns), the consumer-side fix where the defect lives (A1), or a named, priced contingency (§5). A2 and A3 are rejected for the reasons in §3: A2 rewrites seven correct producers to spare one wrong consumer and loses exception spans; A3 corrupts the collector's one-row-per-span data model.

## 9. Build scope and bars (if approved)

**Files a build would touch:**

1. `lib/cybernetic/archeology/dynamic_collector.ex` — A1 attach + handler branch + riders (detach/whereis guard, false-premise comment, @doc example).
2. `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex` — §4, two sites.
3. `test/cybernetic/archeology/dynamic_collector_test.exs` — 7 wrapped-fn repairs.
4. `test/integration/dynamic_tracing_test.exs` — 2 wrapped-fn repairs (+ D2 meta threading in helpers).
5. Only under D2: `lib/cybernetic/vsm/system{1,2,3,4,5}/message_handler.ex` — start-metadata trace-id merge, ~3 lines each. Only under D3-if-triggered: `caller_info` metadata at P1–P7.

**Bars for the build:**

1. **Reproduction-red first.** Before any edit, on the pristine base (`65b5c2d`): the three targeted suites run and fail with the named mechanisms on the record — DynamicCollectorTest 7/7 `TryClauseError`, DynamicTracingTest's span names failing (4 with `length(traces) == 0`, grouping with `TryClauseError`), VSMBridgeTest 3/3 replying bare `:ok` (probe or assertion text). The §5.2 attribution question is answered by this same run the moment A1 exists in a scratch check *or* is explicitly carried as open into the build's first targeted run — it must be resolved by evidence inside this item, not by assertion in the report. Failure list saved as `failures-telemetry-base.txt` in the audit dir.
2. **Targeted suites green, twice.** `dynamic_collector_test.exs`, `dynamic_tracing_test.exs`, `vsm_bridge_test.exs` all pass, in isolation and in the ordinary full-suite run, two consecutive full-suite runs. All 15 names in §7 are gone. If D2 is ruled against, name 3 (trace correlation) is carved out *here, in advance*: the bar becomes 14/15 with that name carried into the post-build baseline explicitly named as D2-declined — not discovered, not flaked away.
3. **One span per span call.** No double-recording: the span-grouping name's `span_count >= 2` for two calls and the collector names' structure assertions hold without any start-event rows; a build that records on `:start` as well as `:stop` fails this bar even if the suites go green by accident of loose assertions. The build report states the recorded-span count for a single known span call (from the reproduction harness or the grouping test's exact counts).
4. **No assertion drift.** The full test diff is shown in the build report; the only test changes are the §6 wrapped-fn returns, the D2 helper meta, and nothing else. No assertion text changes anywhere in the three suites. If a further assertion turns out to be wrong at build time, the build stops and reports — it does not edit and proceed.
5. **Full-suite accounting against the 23-name baseline.** Post-build failure set ⊆ the 8 named survivors of §7 (Seam C ×1, Router ×3, SSRF ×3, MessageHandler ×1); any extra handled under the flake-control protocol (tree-identity + isolation proofs, disclosed by name). Failure lists saved as `failures-telemetry-branch.txt` / `failures-telemetry-merge.txt`; a new canonical `failures-baseline-8.txt` is written at merge. The two documented flake families (PolicyArtifactsTest seed race, VSMPathTest rotation) remain flakes, not baseline, per the triage's population rule.
6. **BOOT_OK soak** (`boot_check.exs`, `mix run --no-start`) on branch and merged tree, per program pattern.
7. **Scope guard.** `git diff --stat` for the branch shows only the §9 files (5-handler metadata touches only if D2 approved or D3 triggered, each reported as such). No changes to the C2 existing-event attaches, to `handle_telemetry_event/4`, to any wrapped fn's body in P1–P7, or to VSMBridge behaviour beyond the two reply values.

## 10. What the fix must NOT do

- **No masked green.** No `:skip`, no new tags or gates, no loosened assertions, no rescuing the `TryClauseError` in tests — the suites pass because producers, consumer, and tests all honour the one contract in §2.
- **No producer rewrite to spare the consumer** (A2) and no multi-row recording (A3), even if either looks shorter at build time.
- **No silent §5 improvisation.** The correlation name and the attribution question are decided by D2/D3 or by the bar-2 carve-out — a build that quietly restructures the correlation test's assertions, or hard-codes a trace id inside the collector, has failed this item regardless of colour.
- **No contract invention.** The collector records `:telemetry.span/3` spans and the three named C2 events. Extending it to other prefixes (e.g. OTEL `with_span` spans) is a different item.

## 11. Expected end state

All 15 names in §7 clear: the honest baseline goes **23 → 8 names**, and the 8 are exactly the property of closing-slate lines 3 and 19 — so when those two items close, the baseline reaches zero names plus the documented flake families, as the triage projected. The archeology surface stops being counterfeit: `mix cyb.trace` and `DynamicCollector.get_traces/0` return the VSM handler spans the moduledoc has always claimed they capture, and `VSMBridge.push_state/2` / `pull_state/2` return the payloads their moduledoc, client API, and tests have always claimed they return. Q-32 and Q-33 close at the single merge, with the receipt naming the baseline change (23 → 8) and whether the D3 contingency was exercised.

## 12. WC recommendation

**Run the cross-family WC pass on this design before build — do not skip it.** Unlike Q-30 (test-only, every repair a pattern already passing in-tree, WC recommended skip), this design makes lib-level contract claims a hostile seat can genuinely refute: that stop-event-only recording preserves everything the suites and the export format need, that the §5.1 correlation gap is real and D2's channel is the right one (rather than, say, an OTEL-context repair), and that the exception-event shape is worth recording at all. Those are exactly the claims WC exists to attack, and two of them (§5) are this census's own additions to the record — they have had no second reader. The Seam B half needs no WC (it is the contract's only shape), but it rides the same build and the same review at no extra cost.

## 13. Decisions for Jay

- **D1 — Seam A ingestion shape.** A1 (attach to the real `:start`/`:stop`/`:exception` events, record once at completion) over A2 (producers emit explicit events) and A3 (record on every event), priced in §3. *Recommended: A1.*
- **D2 — The correlation channel (§5.1).** Thread a caller-supplied `trace_id` from `handle_message/3`'s `meta` into span start metadata at P1–P5, and pass a shared trace id in the correlation test's helpers (assertions untouched). Alternatives: (i) decline and accept the bar-2 carve-out — 14/15 names, correlation name carried in the baseline-8 as a named, ruled residual; (ii) fold a broader correlation redesign (OTEL-context-first) into this build — not priced, not recommended. *Recommended: adopt D2 as priced.*
- **D3 — Attribution contingency (§5.2).** Pre-authorise, narrowly: if the reproduction/targeted run shows span `module`/`function` attribution failing on stop events, the build may add `caller_info` metadata at P1–P7 (metadata only, no logic change) and must report whether it was exercised. *Recommended: pre-authorise.*
- **D4 — Seam B fix shape.** Adopt §4 verbatim: `result = :telemetry.span(...)` at vsm_bridge.ex:179 and :213, wrapped fns untouched. *Recommended: adopt as stated* (it is the contract's only shape; this decision records that Jay ruled it).
- **D5 — Test repairs ride in the same build.** The 9 wrapped-fn repairs of §6 land with the lib fix (slate line 1's own terms: "must be repaired in the same build"), under bar 4's no-assertion-drift rule. *Recommended: yes.*
- **D6 — One build for Q-32 + Q-33.** Single branch, single merge, both items closed by one receipt naming the 23 → 8 baseline change. *Recommended: yes* (Jay's slate ruling already permits it; this records it as the build's shape).
- **D7 — Attach-lifecycle riders.** The §3 A1 riders (detach in `terminate/2`, `whereis` guard on the handler send, false-premise comment and @doc corrections) ride along. *Recommended: yes* — they are forced by making the attach real: a live handler that outlives its collector raises inside producer processes, which the dead attach never could.
- **D8 — WC.** Run the cross-family WC pass on this design before build, per §12. *Recommended: run it.*
