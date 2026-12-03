# WC REFUTATION BRIEF — Telemetry-Contract Design (cybernetic-amcp @ 65b5c2d)

You are the cross-family refutation seat (OpenAI family). The design below was written by a Claude-family agent. You have NO repo access — everything you may rely on is in this brief. Do not invent code you cannot see; if an excerpt is insufficient to settle a claim, mark it UNSETTLED and say exactly what evidence is missing.

MANDATE — REFUTE FIRST:
- Attack every load-bearing claim in the design: the census (7 lib + 9 test span sites, 1 consumer), the §2 telemetry contract, Seam A dead attach, Seam B discards, the 15-of-23 baseline accounting, the §5.1 trace-correlation gap and D2 channel, the §5.2 stacktrace attribution heuristic, the A1 recommendation vs A2/A3, the exception-event recording shape, the attach-lifecycle riders (detach/whereis), the build bars, and decisions D1-D8.
- For EACH numbered claim you assess, give a verdict: SURVIVES / WEAKENED / REFUTED / UNSETTLED, with a concrete reason citing the excerpts (file + line/function where possible).
- Pay special attention to: whether stop-only recording loses anything the tests/export need (start timestamps, ordering, in-flight spans); whether timestamp derivation now-duration is sound; whether telemetry handlers run in the producer process and what that implies for the whereis/send guard and for get_caller_info; whether :telemetry.attach_many failure modes (already_exists on restart/duplicate attach) are priced; whether exception metadata handling is safe; whether D2's meta threading actually reaches S2 via the transport path described; whether the correlation test's assertions could pass another way; whether any baseline name is miscounted or misattributed; whether Seam B has any caller adapted to bare :ok.
- End with: (1) a verdict tally, (2) your strongest single objection verbatim-style, (3) a numbered gate list a v2 design must carry before build approval.
- Report your model name as you know it in your first line.

## THE DESIGN (full text)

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

## BASELINE — failures-baseline-23.txt (canonical 23 names, verbatim)

```
test S1→S2→S4 Path operational event flows from S1 through S2 to S4 (Cybernetic.Integration.VSMPathTest)
test VSM handler tracing traces System1 message handler (Cybernetic.Integration.DynamicTracingTest)
test VSM handler tracing traces all VSM system handlers (Cybernetic.Integration.DynamicTracingTest)
test export_traces/1 exports traces to JSON file (Cybernetic.Archeology.DynamicCollectorTest)
test get_traces/0 returns traces grouped by trace_id (Cybernetic.Archeology.DynamicCollectorTest)
test handle_message/3 handles operation messages (Cybernetic.VSM.System1.MessageHandlerTest)
test memory management evicts old traces when max_traces exceeded (Cybernetic.Archeology.DynamicCollectorTest)
test prepare_request/2 DNS resolution options allows unresolvable hosts in dev by default (Cybernetic.Security.SSRFTest)
test prepare_request/2 DNS resolution options blocks unresolvable hosts in prod by default (Cybernetic.Security.SSRFTest)
test prepare_request/2 DNS resolution options can force blocking unresolvable hosts in dev (Cybernetic.Security.SSRFTest)
test pull_state/2 pulls remote state and merges (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)
test push_state/2 accepts system filter option (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)
test push_state/2 pushes local state to remote (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)
test select_chain/2 routes code generation to openai and anthropic (Cybernetic.VSM.System4.RouterTest)
test select_chain/2 routes policy review to anthropic and ollama (Cybernetic.VSM.System4.RouterTest)
test select_chain/2 routes root cause analysis to anthropic and openai (Cybernetic.VSM.System4.RouterTest)
test span grouping groups spans by trace_id (Cybernetic.Integration.DynamicTracingTest)
test span structure spans have correct structure (Cybernetic.Archeology.DynamicCollectorTest)
test stop_and_export/1 stops collector and exports traces (Cybernetic.Archeology.DynamicCollectorTest)
test trace ID extraction extracts trace_id from OpenTelemetry context when available (Cybernetic.Archeology.DynamicCollectorTest)
test trace ID extraction generates fallback trace_id when OTEL context unavailable (Cybernetic.Archeology.DynamicCollectorTest)
test trace correlation across operations captures execution flow from handler to handler (Cybernetic.Integration.DynamicTracingTest)
test traffic generator generates AMQP telemetry events (Cybernetic.Integration.DynamicTracingTest)
```

## TRIAGE EXCERPTS — BASELINE-23-TRIAGE.md Seam A, Seam B, and archeology test-defect sections

### Seam A — DynamicCollector never receives a single span (4 names)

`Cybernetic.Archeology.DynamicCollector.attach_span_handlers/0` (lib/cybernetic/archeology/dynamic_collector.ex:267-277) attaches its handler to the bare event `[:cybernetic, :archeology, :span]`. But every producer emits via `:telemetry.span/3` (the five VSM message handlers, e.g. lib/cybernetic/vsm/system1/message_handler.ex:13-14; VSMBridge), and `:telemetry.span/3` emits only the suffixed events `[:cybernetic, :archeology, :span, :start | :stop | :exception]` — the bare event is never emitted by anything. The collector's own comment ("These are emitted by :telemetry.span/3 calls") states the false premise. Corroboration: the one DynamicTracingTest that passes — "generates HTTP telemetry events" — is the only one whose path uses a correctly named event (`[:cybernetic, :edge, :endpoint, :stop]`, which the collector also attaches to).

- **test VSM handler tracing traces System1 message handler (Cybernetic.Integration.DynamicTracingTest)** — isolation: `assert length(traces) > 0`, left: `0`. The S1 handler runs and spans correctly; the collector hears nothing.
- **test VSM handler tracing traces all VSM system handlers (Cybernetic.Integration.DynamicTracingTest)** — isolation: `length(traces) > 0`, left: `0`. Same seam, all five handlers.
- **test trace correlation across operations captures execution flow from handler to handler (Cybernetic.Integration.DynamicTracingTest)** — isolation: `assert length(multi_system_traces) > 0`, left: `0`. Same seam.
- **test traffic generator generates AMQP telemetry events (Cybernetic.Integration.DynamicTracingTest)** — isolation: `length(traces) > 0`, left: `0`. No broker is involved: `TrafficGenerator.generate_amqp_messages/0` calls the handlers directly, and their spans die at the same seam.

### Seam B — VSMBridge push/pull discard their own results (3 names)

`:telemetry.span/3` returns the wrapped function's **result only**. `VSMBridge.handle_call({:push_state, …})` (lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:179) and `handle_call({:pull_state, …})` (:213) destructure that return as `{result, _metadata}` — so the intended reply `{:ok, deltas}` is split into `result = :ok`, `_metadata = deltas`, and both calls reply bare `:ok`, silently discarding the payload. These are the only two such sites in `lib/` (tree-wide grep). A probe against the built tree confirmed all three call shapes reply `:ok`.

- **test push_state/2 pushes local state to remote (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)** — isolation: assertion `match?({:ok, _}, result) or is_list(result)` false; probe: reply is `:ok`.
- **test push_state/2 accepts system filter option (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)** — same mechanism, probe: `:ok`.
- **test pull_state/2 pulls remote state and merges (Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest)** — same mechanism at :213, probe: `:ok`.

### Seam C — S2 Coordinator synchronously calls itself and dies (1 name)

`Coordinator.handle_cast({:transport_message, message, opts})` (lib/cybernetic/vsm/system2/coordinator.ex:87) executes **inside the Coordinator process** and dispatches to `System2.MessageHandler.handle_message/3` (coordinator.ex:114). The handler's coordination path allocates lanes via `Coordinator.reserve_slot/1` (lib/cybernetic/vsm/system2/message_handler.ex:251-256), which is `GenServer.call(__MODULE__, {:reserve_slot, topic})` (coordinator.ex:37) — a synchronous call from the Coordinator to itself, which exits immediately and kills the Coordinator mid-coordination. (The AMQP consumer path, amqp_consumer.ex:124, runs the handler in the consumer process and is unaffected; the defect fires on the Coordinator's own transport dispatch, which is a real lib path — the in-memory transport delivers there.)

- **test S1→S2→S4 Path operational event flows from S1 through S2 to S4 (Cybernetic.Integration.VSMPathTest)** — isolation (both runs): `** (EXIT) exited in: GenServer.call(Cybernetic.VSM.System2.Coordinator, {:reserve_slot, "s1"}, 5000) — process attempted to call itself`. The S1 leg forwards via transport to the Coordinator's cast; the Coordinator dies at lane allocation, so the S4 leg never happens.

---

## TEST DEFECT — 11 names

### The archeology tests misuse `:telemetry.span/3` (8 names)

`:telemetry.span/3` requires the wrapped function to return `{result, metadata}`. Both archeology test files pass `fn -> :ok end`, so the call itself raises `TryClauseError: no try clause matching: :ok` (telemetry 1.4.3, telemetry.erl:377) before any assertion about the collector runs. All 7 DynamicCollectorTest failures and the DynamicTracingTest span-grouping failure show this exact error in isolation. Note the stacking: fixing the tests alone converts these into Seam-A failures (the collector still hears nothing); fixing the collector alone leaves them crashing in their own span call. Both sides must be repaired, the test side as part of the Seam-A work.

- **test get_traces/0 returns traces grouped by trace_id (Cybernetic.Archeology.DynamicCollectorTest)** — TryClauseError at dynamic_collector_test.exs:35.
- **test export_traces/1 exports traces to JSON file (Cybernetic.Archeology.DynamicCollectorTest)** — TryClauseError at :67.
- **test stop_and_export/1 stops collector and exports traces (Cybernetic.Archeology.DynamicCollectorTest)** — same misuse at :100.
- **test memory management evicts old traces when max_traces exceeded (Cybernetic.Archeology.DynamicCollectorTest)** — same misuse at :131.
- **test trace ID extraction extracts trace_id from OpenTelemetry context when available (Cybernetic.Archeology.DynamicCollectorTest)** — TryClauseError at :160.
- **test trace ID extraction generates fallback trace_id when OTEL context unavailable (Cybernetic.Archeology.DynamicCollectorTest)** — TryClauseError at :185.
- **test span structure spans have correct structure (Cybernetic.Archeology.DynamicCollectorTest)** — same misuse at :213.
- **test span grouping groups spans by trace_id (Cybernetic.Integration.DynamicTracingTest)** — TryClauseError from the test's own direct `:telemetry.span` calls (dynamic_tracing_test.exs:93, 106); the lib co-defect (Seam A) would block it next.


## CODE EXCERPT (full file) — lib/cybernetic/archeology/dynamic_collector.ex @ 65b5c2d

```elixir
defmodule Cybernetic.Archeology.DynamicCollector do
  @moduledoc """
  Ephemeral dynamic trace collector for runtime execution flow analysis.

  This module captures execution traces using :telemetry events to identify
  dynamic dispatch patterns and dependencies that static analysis cannot detect.

  ## Overview

  The collector spans from HTTP/AMQP entry points through VSM message handlers
  and internal service bridges, correlating disjoint events via trace IDs.

  ## Architecture

  * **GenServer**: Manages trace collection lifecycle
  * **ETS Table**: In-memory span buffering (type: :bag for multiple spans per trace_id)
  * **Trace ID Correlation**: Groups spans by trace_id from OpenTelemetry context
  * **LRU Eviction**: Maintains max trace count to prevent memory exhaustion

  ## Usage

  Start the collector:

      {:ok, pid} = DynamicCollector.start_link()

  Collect traces:

      # Generate some traffic...
      DynamicCollector.get_traces()
      #=> [%{trace_id: "abc123", spans: [...], ...}]

  Stop and export:

      DynamicCollector.stop_and_export("dynamic-traces.json")

  ## Data Format

  Spans are stored with the following structure:

      %{
        trace_id: "trace_id_from_context_or_generated",
        span_id: "unique_span_id",
        parent_span_id: "parent_span_id_or_nil",
        module: "Elixir.Cybernetic.VSM.System1.MessageHandler",
        function: "handle_message",
        arity: 3,
        file: "lib/cybernetic/vsm/system1/message_handler.ex",
        line: 11,
        timestamp: System.system_time(:microsecond),
        duration_us: 1234,
        metadata: %{
          operation: "operation",
          system: :s1,
          entry_point_type: :amqp
        }
      }

  ## Memory Management

  * Max traces: 1000 (configurable via `:max_traces` option)
  * ETS table: In-memory only, ephemeral
  * Auto-eviction: LRU when limit reached

  ## Example

      # Start collector
      {:ok, pid} = DynamicCollector.start_link(max_traces: 500)

      # Generate synthetic traffic (HTTP + AMQP)
      Cybernetic.Archeology.TrafficGenerator.generate_http()
      Cybernetic.Archeology.TrafficGenerator.generate_amqp()

      # Export traces to JSON
      DynamicCollector.export_traces("dynamic-traces.json")

      # Stop collector
      DynamicCollector.stop()

  """
  use GenServer
  require Logger

  @default_max_traces 1000
  @table_name :dynamic_traces

  defstruct [:trace_table, :active_traces, :max_traces, :handlers]

  # Client API

  @doc """
  Start the DynamicCollector GenServer.

  ## Options

  * `:max_traces` - Maximum number of traces to store (default: 1000)
  * `:name` - Registered name for the GenServer (default: __MODULE__)

  ## Example

      {:ok, pid} = DynamicCollector.start_link(max_traces: 500)
  """
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Stop the collector.
  """
  def stop do
    GenServer.stop(__MODULE__)
  end

  @doc """
  Get all collected traces grouped by trace_id.

  ## Returns

  List of trace maps with grouped spans:

      [
        %{
          trace_id: "abc123",
          entry_point: %{type: :amqp, module: "...", function: "..."},
          spans: [%{span_id: "...", module: "...", function: "...", ...}],
          span_count: 5
        },
        ...
      ]

  """
  def get_traces do
    GenServer.call(__MODULE__, :get_traces)
  end

  @doc """
  Export traces to JSON file.

  ## Options

  * `:output` - Output file path (default: "dynamic-traces.json")

  ## Returns

  `:ok` on success, `{:error, reason}` on failure.

  """
  def export_traces(output \\ "dynamic-traces.json") do
    GenServer.call(__MODULE__, {:export, output})
  end

  @doc """
  Stop collector and export traces to JSON file.

  ## Options

  * `:output` - Output file path (default: "dynamic-traces.json")

  ## Returns

  `:ok` on success, `{:error, reason}` on failure.

  """
  def stop_and_export(output \\ "dynamic-traces.json") do
    GenServer.call(__MODULE__, {:stop_and_export, output}, :infinity)
  end

  @doc """
  Attach a custom telemetry event handler.

  ## Parameters

  * `event_name` - Telemetry event name (e.g., `[:cybernetic, :archeology, :span]`)
  * `handler_fun` - Function of arity 4: `(event_name, measurements, metadata, config) -> :ok`

  ## Example

      DynamicCollector.attach_handler(
        [:my_app, :custom_event],
        &MyModule.handle_event/4
      )
  """
  def attach_handler(event_name, handler_fun) when is_function(handler_fun, 4) do
    GenServer.call(__MODULE__, {:attach_handler, event_name, handler_fun})
  end

  # Server Callbacks

  @impl true
  def init(opts) do
    max_traces = Keyword.get(opts, :max_traces, @default_max_traces)

    # Create ETS table for span buffering (bag type allows multiple spans per trace_id)
    trace_table = :ets.new(@table_name, [:named_table, :public, :bag])

    # Attach to span telemetry events
    attach_span_handlers()

    state = %__MODULE__{
      trace_table: trace_table,
      active_traces: %{},
      max_traces: max_traces,
      handlers: %{}
    }

    Logger.info(
      "Dynamic trace collector started: max_traces=#{max_traces}, table=#{inspect(trace_table)}"
    )

    {:ok, state}
  end

  @impl true
  def handle_call(:get_traces, _from, state) do
    traces = build_trace_list(state)
    {:reply, traces, state}
  end

  @impl true
  def handle_call({:export, output}, _from, state) do
    result = do_export(state, output)
    {:reply, result, state}
  end

  @impl true
  def handle_call({:stop_and_export, output}, from, state) do
    # Export first
    result = do_export(state, output)

    # Then stop
    GenServer.reply(from, result)
    {:stop, :normal, state}
  end

  @impl true
  def handle_call({:attach_handler, event_name, handler_fun}, _from, state) do
    handler_id = {:custom, event_name}

    case :telemetry.attach(handler_id, event_name, handler_fun, nil) do
      :ok ->
        new_handlers = Map.put(state.handlers, handler_id, {event_name, handler_fun})
        {:reply, :ok, %{state | handlers: new_handlers}}

      {:error, reason} ->
        Logger.error("Failed to attach handler to #{inspect(event_name)}: #{inspect(reason)}")
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info({:span_event, span_data}, state) do
    # Store span in ETS table
    :ets.insert(state.trace_table, {span_data.trace_id, span_data})

    # Update active traces with LRU timestamp
    new_active_traces =
      Map.put(state.active_traces, span_data.trace_id, System.system_time(:millisecond))

    # Check if we need to evict old traces
    final_state = maybe_evict_traces(%{state | active_traces: new_active_traces})

    {:noreply, final_state}
  end

  # Private Functions

  defp attach_span_handlers do
    # Attach to :telemetry.span events
    # These are emitted by :telemetry.span/3 calls
    handler_id = {:dynamic_tracer, :span}

    :telemetry.attach(
      handler_id,
      [:cybernetic, :archeology, :span],
      &__MODULE__.handle_span_event/4,
      nil
    )

    # Also attach to existing telemetry events we want to capture
    # These will be converted to spans
    existing_events = [
      {[:cyb, :amqp, :publish], :amqp_publish},
      {[:cyb, :amqp, :consume], :amqp_consume},
      {[:cybernetic, :edge, :endpoint, :stop], :phoenix_request}
    ]

    Enum.each(existing_events, fn {event_name, type} ->
      :telemetry.attach(
        {:dynamic_tracer, type},
        event_name,
        &__MODULE__.handle_telemetry_event/4,
        type
      )
    end)

    Logger.debug("Attached dynamic tracer to telemetry events")
  end

  @doc false
  def handle_span_event(_event_name, measurements, metadata, _config) do
    # Extract span context from measurements/metadata
    trace_id = get_trace_id(metadata)
    parent_span_id = get_parent_span_id(metadata)
    span_id = generate_span_id()

    # Get caller information from stacktrace
    {module, function, arity, file, line} = get_caller_info(metadata)

    span = %{
      trace_id: trace_id,
      span_id: span_id,
      parent_span_id: parent_span_id,
      module: module,
      function: function,
      arity: arity,
      file: file,
      line: line,
      timestamp: Map.get(measurements, :start_time, System.system_time(:microsecond)),
      duration_us: Map.get(measurements, :duration, 0),
      metadata: metadata
    }

    # Send to collector
    send(__MODULE__, {:span_event, span})

    :ok
  end

  @doc false
  def handle_telemetry_event(event_name, measurements, metadata, type) do
    # Convert existing telemetry events to spans
    trace_id = get_trace_id(metadata)
    span_id = generate_span_id()

    # Extract relevant info based on event type
    {module, function, arity, file, line} = extract_event_info(event_name, metadata, type)

    span = %{
      trace_id: trace_id,
      span_id: span_id,
      parent_span_id: nil,
      module: module,
      function: function,
      arity: arity,
      file: file,
      line: line,
      timestamp: Map.get(metadata, :time, System.system_time(:microsecond)),
      duration_us: Map.get(measurements, :duration, 0),
      metadata: Map.put(metadata, :event_type, type)
    }

    # Send to collector
    send(__MODULE__, {:span_event, span})

    :ok
  end

  defp get_trace_id(metadata) do
    # Try to get trace_id from OpenTelemetry context
    case Cybernetic.Telemetry.OTEL.current_ids() do
      %{trace_id: trace_id} when is_binary(trace_id) and trace_id != "" ->
        trace_id

      _ ->
        # Fallback: generate trace_id from metadata or random
        Map.get(metadata, :trace_id) || generate_trace_id()
    end
  end

  defp get_parent_span_id(metadata) do
    # Try to get parent span_id from metadata first
    case Map.get(metadata, :parent_span_id) do
      parent_id when is_binary(parent_id) and parent_id != "" ->
        parent_id

      _ ->
        # Try to get current OTEL span ID as parent
        case Cybernetic.Telemetry.OTEL.current_ids() do
          %{span_id: span_id} when is_binary(span_id) and span_id != "" ->
            span_id

          _ ->
            nil
        end
    end
  end

  defp generate_trace_id do
    # Generate a unique trace ID (16 bytes, hex encoded)
    :crypto.strong_rand_bytes(16)
    |> Base.encode16(case: :lower)
  end

  defp generate_span_id do
    # Generate a unique span ID (8 bytes, hex encoded)
    :crypto.strong_rand_bytes(8)
    |> Base.encode16(case: :lower)
  end

  defp get_caller_info(metadata) do
    # Try to get caller info from metadata, or extract from stacktrace
    case Map.get(metadata, :caller_info) do
      {module, function, arity, file, line} ->
        {module, function, arity, file, line}

      _ ->
        # Fallback to stacktrace
        case Process.info(self(), :current_stacktrace) do
          {:current_stacktrace, stacktrace} when is_list(stacktrace) ->
            # Skip the first few frames (this function, GenServer, etc.)
            caller_frame =
              stacktrace
              |> Enum.drop(5)
              |> Enum.find(fn
                {m, _f, _a, _loc} when is_atom(m) -> not (m == __MODULE__ or m == GenServer)
                _ -> false
              end)

            case caller_frame do
              {module, function, arity, [file: file, line: line]} ->
                {inspect(module), Atom.to_string(function), arity, file, line}

              _ ->
                {"unknown", "unknown", 0, "unknown", 0}
            end

          _ ->
            {"unknown", "unknown", 0, "unknown", 0}
        end
    end
  end

  defp extract_event_info(_event_name, metadata, type) do
    case type do
      :amqp_publish ->
        module = Map.get(metadata, :module, "Elixir.Cybernetic.Core.Transport.AMQP")
        function = "publish"
        arity = 2
        file = "lib/cybernetic/core/transport/amqp.ex"
        line = 0
        {module, function, arity, file, line}

      :amqp_consume ->
        module = Map.get(metadata, :module, "Elixir.Cybernetic.VSM.AMQPConsumer")
        function = "handle_info"
        arity = 2
        file = "lib/cybernetic/vsm/amqp_consumer.ex"
        line = 0
        {module, function, arity, file, line}

      :phoenix_request ->
        # Extract from conn struct
        conn = Map.get(metadata, :conn)
        _route = Map.get(conn || %{}, :route_path, "/unknown")
        module = "Elixir.Cybernetic.Edge.Gateway.Endpoint"
        function = "call"
        arity = 2
        file = "lib/cybernetic/edge/gateway/endpoint.ex"
        line = 0
        {module, function, arity, file, line}

      _ ->
        {"unknown", "unknown", 0, "unknown", 0}
    end
  end

  defp build_trace_list(state) do
    # Group spans by trace_id
    :ets.tab2list(state.trace_table)
    |> Enum.group_by(fn {trace_id, _span} -> trace_id end, fn {_trace_id, span} -> span end)
    |> Enum.map(fn {trace_id, spans} ->
      # Sort spans by timestamp
      sorted_spans = Enum.sort_by(spans, & &1.timestamp)

      # Find entry point (first span with entry_point_type metadata)
      entry_point =
        Enum.find(sorted_spans, fn span ->
          Map.get(span.metadata, :entry_point_type)
        end)

      %{
        trace_id: trace_id,
        entry_point: extract_entry_point(entry_point),
        spans: sorted_spans,
        span_count: length(sorted_spans)
      }
    end)
    |> Enum.sort_by(& &1.trace_id)
  end

  defp extract_entry_point(nil), do: nil

  defp extract_entry_point(span) do
    %{
      type: Map.get(span.metadata, :entry_point_type, :unknown),
      module: span.module,
      function: span.function,
      arity: span.arity
    }
  end

  defp maybe_evict_traces(state) do
    trace_count = map_size(state.active_traces)

    if trace_count > state.max_traces do
      # Evict oldest traces (LRU)
      evict_count = trace_count - state.max_traces

      evicted =
        state.active_traces
        |> Enum.sort_by(fn {_trace_id, timestamp} -> timestamp end)
        |> Enum.take(evict_count)

      Enum.each(evicted, fn {trace_id, _timestamp} ->
        :ets.delete(state.trace_table, trace_id)
      end)

      new_active_traces =
        Enum.reduce(evicted, state.active_traces, fn {trace_id, _}, acc ->
          Map.delete(acc, trace_id)
        end)

      Logger.debug("Evicted #{evict_count} old traces (LRU)")

      %{state | active_traces: new_active_traces}
    else
      state
    end
  end

  defp do_export(state, output) do
    traces = build_trace_list(state)

    entry_points =
      traces
      |> Enum.map(fn t ->
        case t.entry_point do
          nil -> :unknown
          entry -> Map.get(entry, :type, :unknown)
        end
      end)
      |> Enum.uniq()

    output_data = %{
      summary: %{
        trace_count: length(traces),
        total_spans: Enum.sum(Enum.map(traces, & &1.span_count)),
        entry_points_covered: entry_points
      },
      traces: traces
    }

    case File.write(output, Jason.encode!(output_data, pretty: true)) do
      :ok ->
        Logger.info("Exported #{length(traces)} traces to #{output}")
        :ok

      {:error, reason} ->
        Logger.error("Failed to export traces: #{inspect(reason)}")
        {:error, reason}
    end
  end
end

```

## CODE EXCERPT (full file) — lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex @ 65b5c2d

```elixir
defmodule Cybernetic.Integrations.OhMyOpencode.VSMBridge do
  @moduledoc """
  VSM State Bridge for oh-my-opencode integration.

  Provides bidirectional state synchronization between Cybernetic's VSM
  systems (S1-S5) and oh-my-opencode's agent orchestration layer.

  ## Features

  - **State Sync**: Push/pull VSM state snapshots
  - **Delta Updates**: Efficient incremental state changes via CRDT
  - **Event Bridge**: PubSub relay for cross-platform events
  - **Context Sharing**: Shared knowledge graphs and context

  ## Architecture

  ```
  Cybernetic VSM          VSM Bridge              oh-my-opencode
  ┌─────────────┐        ┌──────────┐           ┌─────────────┐
  │ S5 Policy   │◄──────►│          │◄─────────►│ Policy/Auth │
  │ S4 Intel    │◄──────►│  State   │◄─────────►│ LLM Router  │
  │ S3 Control  │◄──────►│  Bridge  │◄─────────►│ Tool Ctrl   │
  │ S2 Coord    │◄──────►│          │◄─────────►│ Session Mgr │
  │ S1 Ops      │◄──────►│          │◄─────────►│ Operations  │
  └─────────────┘        └──────────┘           └─────────────┘
  ```

  ## Usage

      # Push current state to oh-my-opencode
      VSMBridge.push_state(tenant_id)

      # Subscribe to state changes from oh-my-opencode
      VSMBridge.subscribe(tenant_id)

      # Get merged state view
      {:ok, state} = VSMBridge.get_merged_state(tenant_id)
  """

  use GenServer
  require Logger

  # Note: this module deliberately keeps simple local delta
  # maps instead of the BeliefSet GenServer. BeliefSet exists,
  # is booted standalone in the application tree, and syncs
  # across nodes (Phase 5); the local maps here are a
  # deliberate simplification for bridge state, not a
  # substitute belief store.
  alias Cybernetic.Schemas.VSM.SystemState
  alias Cybernetic.Repo

  import Ecto.Query

  @pubsub Cybernetic.PubSub
  @state_topic "vsm_bridge:state"
  @event_topic "vsm_bridge:events"

  # Sync interval in milliseconds
  @default_sync_interval_ms 5_000
  # Reserved for staleness detection - stale states older than this are refreshed
  # @max_state_age_ms 30_000

  defstruct [
    :tenant_id,
    :sync_interval_ms,
    :local_states,
    :remote_states,
    :belief_set,
    :last_sync_at,
    :subscribers
  ]

  # Public API

  @doc """
  Start the VSM bridge for a tenant.
  """
  def start_link(opts \\ []) do
    tenant_id = Keyword.fetch!(opts, :tenant_id)
    name = Keyword.get(opts, :name, via_tuple(tenant_id))
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Push current VSM state to remote (oh-my-opencode).
  """
  def push_state(tenant_id, opts \\ []) do
    GenServer.call(via_tuple(tenant_id), {:push_state, opts})
  end

  @doc """
  Pull remote state and merge with local.
  """
  def pull_state(tenant_id, opts \\ []) do
    GenServer.call(via_tuple(tenant_id), {:pull_state, opts})
  end

  @doc """
  Get merged state view combining local and remote.
  """
  def get_merged_state(tenant_id) do
    GenServer.call(via_tuple(tenant_id), :get_merged_state)
  end

  @doc """
  Get state for a specific VSM system (1-5).
  """
  def get_system_state(tenant_id, system) when system in 1..5 do
    GenServer.call(via_tuple(tenant_id), {:get_system_state, system})
  end

  @doc """
  Update local state for a system.
  """
  def update_system_state(tenant_id, system, state_update) when system in 1..5 do
    GenServer.call(via_tuple(tenant_id), {:update_system_state, system, state_update})
  end

  @doc """
  Subscribe to state changes.
  """
  def subscribe(tenant_id) do
    Phoenix.PubSub.subscribe(@pubsub, "#{@state_topic}:#{tenant_id}")
  end

  @doc """
  Publish an event to be relayed to oh-my-opencode.
  """
  def publish_event(tenant_id, event_type, payload) do
    GenServer.cast(via_tuple(tenant_id), {:publish_event, event_type, payload})
  end

  @doc """
  Register as event listener for oh-my-opencode events.
  """
  def subscribe_events(tenant_id) do
    Phoenix.PubSub.subscribe(@pubsub, "#{@event_topic}:#{tenant_id}")
  end

  @doc """
  Get bridge status and statistics.
  """
  def status(tenant_id) do
    GenServer.call(via_tuple(tenant_id), :status)
  end

  # GenServer callbacks

  @impl true
  def init(opts) do
    tenant_id = Keyword.fetch!(opts, :tenant_id)
    sync_interval = Keyword.get(opts, :sync_interval_ms, @default_sync_interval_ms)

    state = %__MODULE__{
      tenant_id: tenant_id,
      sync_interval_ms: sync_interval,
      local_states: %{},
      remote_states: %{},
      belief_set: %{},
      last_sync_at: nil,
      subscribers: MapSet.new()
    }

    # Load initial local state from database
    state = load_local_states(state)

    # Schedule periodic sync
    if sync_interval > 0 do
      schedule_sync(sync_interval)
    end

    Logger.info("VSM Bridge started for tenant #{tenant_id}")
    {:ok, state}
  end

  @impl true
  def handle_call({:push_state, opts}, _from, state) do
    # Wrap in telemetry span for dynamic tracing
    {result, _metadata} =
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :vsm_bridge, operation: :push_state, tenant_id: state.tenant_id},
        fn ->
          force = Keyword.get(opts, :force, false)
          systems = Keyword.get(opts, :systems, 1..5 |> Enum.to_list())

          # push_system_state currently always succeeds (placeholder for remote API)
          deltas =
            Enum.map(systems, fn system ->
              {:ok, delta} = push_system_state(state, system, force)
              {system, delta}
            end)

          broadcast_state_change(state.tenant_id, :pushed, deltas)

          result = {:ok, deltas}

          metadata = %{
            systems_count: length(systems),
            tenant_id: state.tenant_id
          }

          {result, metadata}
        end
      )

    {:reply, result, %{state | last_sync_at: DateTime.utc_now()}}
  end

  @impl true
  def handle_call({:pull_state, opts}, _from, state) do
    # Wrap in telemetry span for dynamic tracing
    {result, _metadata} =
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :vsm_bridge, operation: :pull_state, tenant_id: state.tenant_id},
        fn ->
          systems = Keyword.get(opts, :systems, 1..5 |> Enum.to_list())

          # Simulate pulling from remote - in production this would call oh-my-opencode API
          remote_updates =
            Enum.map(systems, fn system ->
              {system, get_remote_state(state.tenant_id, system)}
            end)

          _new_remote_states =
            Enum.reduce(remote_updates, state.remote_states, fn {system, remote_state}, acc ->
              Map.put(acc, system, remote_state)
            end)

          broadcast_state_change(state.tenant_id, :pulled, remote_updates)

          result = {:ok, remote_updates}

          metadata = %{
            systems_count: length(systems),
            tenant_id: state.tenant_id
          }

          {result, metadata}
        end
      )

    new_state = %{state | last_sync_at: DateTime.utc_now()}

    {:reply, result, new_state}
  end

  @impl true
  def handle_call(:get_merged_state, _from, state) do
    merged =
      1..5
      |> Enum.map(fn system ->
        local = Map.get(state.local_states, system, %{})
        remote = Map.get(state.remote_states, system, %{})
        {system, merge_states(local, remote)}
      end)
      |> Map.new()

    {:reply, {:ok, merged}, state}
  end

  @impl true
  def handle_call({:get_system_state, system}, _from, state) do
    local = Map.get(state.local_states, system, %{})
    remote = Map.get(state.remote_states, system, %{})
    merged = merge_states(local, remote)

    {:reply, {:ok, %{local: local, remote: remote, merged: merged}}, state}
  end

  @impl true
  def handle_call({:update_system_state, system, update}, _from, state) do
    current = Map.get(state.local_states, system, %{})
    new_local = Map.merge(current, update)

    # Update belief set with delta
    delta = compute_delta(current, new_local)
    new_belief_set = apply_delta_to_belief_set(state.belief_set, system, delta)

    new_state = %{
      state
      | local_states: Map.put(state.local_states, system, new_local),
        belief_set: new_belief_set
    }

    # Persist to database
    persist_system_state(state.tenant_id, system, new_local)

    # Broadcast change
    broadcast_state_change(state.tenant_id, :updated, [{system, delta}])

    {:reply, {:ok, delta}, new_state}
  end

  @impl true
  def handle_call(:status, _from, state) do
    status = %{
      tenant_id: state.tenant_id,
      sync_interval_ms: state.sync_interval_ms,
      last_sync_at: state.last_sync_at,
      local_systems: Map.keys(state.local_states),
      remote_systems: Map.keys(state.remote_states),
      belief_set_size: map_size(state.belief_set),
      subscriber_count: MapSet.size(state.subscribers)
    }

    {:reply, {:ok, status}, state}
  end

  @impl true
  def handle_cast({:publish_event, event_type, payload}, state) do
    event = %{
      type: event_type,
      payload: payload,
      tenant_id: state.tenant_id,
      timestamp: DateTime.utc_now(),
      source: :cybernetic
    }

    # Broadcast locally
    Phoenix.PubSub.broadcast(@pubsub, "#{@event_topic}:#{state.tenant_id}", {:vsm_event, event})

    # In production, also send to oh-my-opencode via HTTP/WebSocket
    relay_event_to_remote(event)

    {:noreply, state}
  end

  @impl true
  def handle_cast({:receive_remote_event, event}, state) do
    # Handle event from oh-my-opencode
    Logger.debug("Received remote event: #{inspect(event)}")

    # Broadcast to local subscribers
    Phoenix.PubSub.broadcast(
      @pubsub,
      "#{@event_topic}:#{state.tenant_id}",
      {:remote_vsm_event, event}
    )

    {:noreply, state}
  end

  @impl true
  def handle_info(:sync, state) do
    # Periodic sync
    new_state =
      case sync_all(state) do
        {:ok, updated_state} -> updated_state
        {:error, _reason} -> state
      end

    schedule_sync(state.sync_interval_ms)
    {:noreply, new_state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  # Private helpers

  defp via_tuple(tenant_id) do
    {:via, Registry, {Cybernetic.Integrations.Registry, {__MODULE__, tenant_id}}}
  end

  defp schedule_sync(interval_ms) when interval_ms > 0 do
    Process.send_after(self(), :sync, interval_ms)
  end

  defp schedule_sync(_), do: :ok

  defp load_local_states(state) do
    states =
      SystemState
      |> where([s], s.tenant_id == ^state.tenant_id)
      |> Repo.all()
      |> Enum.map(fn system_state ->
        {system_state.system, system_state.state}
      end)
      |> Map.new()

    %{state | local_states: states}
  rescue
    _ -> state
  end

  defp persist_system_state(tenant_id, system, state_data) do
    attrs = %{
      tenant_id: tenant_id,
      system: system,
      state: state_data,
      metadata: %{updated_by: "vsm_bridge"}
    }

    case Repo.get_by(SystemState, tenant_id: tenant_id, system: system) do
      nil ->
        %SystemState{}
        |> SystemState.changeset(attrs)
        |> Repo.insert()

      existing ->
        existing
        |> SystemState.update_changeset(attrs)
        |> Repo.update()
    end
  rescue
    e ->
      Logger.warning("Failed to persist system state: #{inspect(e)}")
      {:error, e}
  end

  defp push_system_state(state, system, _force) do
    local = Map.get(state.local_states, system, %{})

    # In production, this would POST to oh-my-opencode API
    # For now, we just compute what would be sent
    delta = compute_delta(%{}, local)
    {:ok, delta}
  end

  defp get_remote_state(_tenant_id, _system) do
    # In production, this would GET from oh-my-opencode API
    # For now, return empty placeholder
    %{}
  end

  defp relay_event_to_remote(_event) do
    # In production, this would POST to oh-my-opencode webhook/WebSocket
    :ok
  end

  defp sync_all(state) do
    # Full bidirectional sync
    with {:ok, _} <- push_all_states(state),
         {:ok, remote_updates} <- pull_all_states(state) do
      new_remote_states =
        Enum.reduce(remote_updates, state.remote_states, fn {system, remote_state}, acc ->
          Map.put(acc, system, remote_state)
        end)

      {:ok, %{state | remote_states: new_remote_states, last_sync_at: DateTime.utc_now()}}
    end
  end

  defp push_all_states(state) do
    results =
      Enum.map(state.local_states, fn {system, _} ->
        push_system_state(state, system, false)
      end)

    if Enum.all?(results, &match?({:ok, _}, &1)) do
      {:ok, results}
    else
      {:error, :push_failed}
    end
  end

  defp pull_all_states(state) do
    remote_updates =
      Enum.map(1..5, fn system ->
        {system, get_remote_state(state.tenant_id, system)}
      end)

    {:ok, remote_updates}
  end

  defp merge_states(local, remote) when is_map(local) and is_map(remote) do
    # LWW merge - prefer local for conflicts (local is source of truth)
    Map.merge(remote, local)
  end

  defp merge_states(local, _remote), do: local

  defp compute_delta(old, new) when is_map(old) and is_map(new) do
    # Compute added/changed keys
    changed =
      new
      |> Enum.filter(fn {k, v} -> Map.get(old, k) != v end)
      |> Map.new()

    # Compute removed keys
    removed = Map.keys(old) -- Map.keys(new)

    %{
      changed: changed,
      removed: removed,
      timestamp: DateTime.utc_now()
    }
  end

  defp apply_delta_to_belief_set(belief_set, system, delta) do
    # Add each changed key to belief set (simple map-based delta tracking)
    Enum.reduce(delta.changed, belief_set, fn {key, value}, bs ->
      belief_key = "s#{system}:#{key}"
      Map.put(bs, belief_key, %{value: value, updated_at: DateTime.utc_now()})
    end)
  end

  defp broadcast_state_change(tenant_id, action, changes) do
    message =
      {:vsm_state_change, %{action: action, changes: changes, timestamp: DateTime.utc_now()}}

    try do
      Phoenix.PubSub.broadcast(@pubsub, "#{@state_topic}:#{tenant_id}", message)
    rescue
      _ -> :ok
    end
  end
end

```

## CODE EXCERPT (full file) — test/cybernetic/archeology/dynamic_collector_test.exs @ 65b5c2d

```elixir
defmodule Cybernetic.Archeology.DynamicCollectorTest do
  use ExUnit.Case, async: false
  alias Cybernetic.Archeology.DynamicCollector

  doctest Cybernetic.Archeology.DynamicCollector

  describe "start_link/1" do
    test "starts the collector with default options" do
      assert {:ok, pid} = DynamicCollector.start_link([])
      assert is_pid(pid)
      assert Process.alive?(pid)
      DynamicCollector.stop()
    end

    test "starts the collector with custom max_traces" do
      assert {:ok, pid} = DynamicCollector.start_link(max_traces: 100)
      assert is_pid(pid)
      DynamicCollector.stop()
    end
  end

  describe "get_traces/0" do
    test "returns empty list when no traces collected" do
      {:ok, _pid} = DynamicCollector.start_link([])

      assert [] = DynamicCollector.get_traces()

      DynamicCollector.stop()
    end

    test "returns traces grouped by trace_id" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "test_operation"},
        fn ->
          :ok
        end
      )

      # Small delay to allow span to be processed
      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert is_list(traces)
      assert length(traces) > 0

      # Check trace structure
      trace = List.first(traces)
      assert Map.has_key?(trace, :trace_id)
      assert Map.has_key?(trace, :spans)
      assert Map.has_key?(trace, :span_count)
      assert is_list(trace.spans)
      assert trace.span_count == length(trace.spans)

      DynamicCollector.stop()
    end
  end

  describe "export_traces/1" do
    test "exports traces to JSON file" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s2, operation: "test_coordination"},
        fn ->
          :ok
        end
      )

      Process.sleep(50)

      output_file = "test-dynamic-traces.json"

      assert :ok = DynamicCollector.export_traces(output_file)
      assert File.exists?(output_file)

      # Verify JSON structure
      {:ok, json} = File.read(output_file)
      assert {:ok, data} = Jason.decode(json)

      assert Map.has_key?(data, "summary")
      assert Map.has_key?(data, "traces")
      assert is_list(data["traces"])

      # Cleanup
      File.rm!(output_file)
      DynamicCollector.stop()
    end
  end

  describe "stop_and_export/1" do
    test "stops collector and exports traces" do
      {:ok, pid} = DynamicCollector.start_link([])

      # Emit a test telemetry span
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s3, operation: "test_control"},
        fn ->
          :ok
        end
      )

      Process.sleep(50)

      output_file = "test-stop-export.json"

      assert :ok = DynamicCollector.stop_and_export(output_file)
      assert File.exists?(output_file)

      # Verify process is stopped
      refute Process.alive?(pid)

      # Cleanup
      File.rm!(output_file)
    end
  end

  describe "memory management" do
    test "evicts old traces when max_traces exceeded" do
      max_traces = 5
      {:ok, _pid} = DynamicCollector.start_link(max_traces: max_traces)

      # Generate more traces than max_traces
      Enum.each(1..(max_traces + 3), fn i ->
        :telemetry.span(
          [:cybernetic, :archeology, :span],
          %{system: :s1, operation: "operation_#{i}"},
          fn ->
            Process.sleep(1)
            :ok
          end
        )

        Process.sleep(10)
      end)

      # Wait for processing
      Process.sleep(100)

      traces = DynamicCollector.get_traces()

      # Should not exceed max_traces
      assert length(traces) <= max_traces

      DynamicCollector.stop()
    end
  end

  describe "trace ID extraction" do
    test "extracts trace_id from OpenTelemetry context when available" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit span with OTEL context
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "otel_test"},
        fn ->
          # OTEL trace_id should be extracted
          :ok
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert length(traces) > 0

      trace = List.first(traces)
      assert is_binary(trace.trace_id)
      assert String.length(trace.trace_id) == 32  # 16 bytes * 2 (hex)

      DynamicCollector.stop()
    end

    test "generates fallback trace_id when OTEL context unavailable" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit span without OTEL context (in test environment)
      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s2, operation: "fallback_test"},
        fn ->
          :ok
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert length(traces) > 0

      trace = List.first(traces)
      assert is_binary(trace.trace_id)

      DynamicCollector.stop()
    end
  end

  describe "span structure" do
    test "spans have correct structure" do
      {:ok, _pid} = DynamicCollector.start_link([])

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "structure_test"},
        fn ->
          :ok
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      trace = List.first(traces)
      span = List.first(trace.spans)

      # Required fields
      assert Map.has_key?(span, :trace_id)
      assert Map.has_key?(span, :span_id)
      assert Map.has_key?(span, :module)
      assert Map.has_key?(span, :function)
      assert Map.has_key?(span, :arity)
      assert Map.has_key?(span, :timestamp)
      assert Map.has_key?(span, :metadata)

      # Verify types
      assert is_binary(span.trace_id)
      assert is_binary(span.span_id)
      assert is_binary(span.module)
      assert is_binary(span.function)
      assert is_integer(span.arity)
      assert is_integer(span.timestamp)

      DynamicCollector.stop()
    end
  end
end

```

## CODE EXCERPT (full file) — test/integration/dynamic_tracing_test.exs @ 65b5c2d

```elixir
defmodule Cybernetic.Integration.DynamicTracingTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Archeology.DynamicCollector
  alias Cybernetic.Archeology.TrafficGenerator
  alias Cybernetic.VSM.System1.MessageHandler, as: S1Handler
  alias Cybernetic.VSM.System2.MessageHandler, as: S2Handler
  alias Cybernetic.VSM.System3.MessageHandler, as: S3Handler
  alias Cybernetic.VSM.System4.MessageHandler, as: S4Handler
  alias Cybernetic.VSM.System5.MessageHandler, as: S5Handler

  describe "VSM handler tracing" do
    test "traces System1 message handler" do
      {:ok, _pid} = DynamicCollector.start_link([])

      operation = "operation"
      payload = %{"data" => "test_data"}
      meta = %{source: :test}

      S1Handler.handle_message(operation, payload, meta)

      Process.sleep(50)

      traces = DynamicCollector.get_traces()
      assert length(traces) > 0

      # Find trace with S1 handler
      s1_trace =
        Enum.find(traces, fn trace ->
          Enum.any?(trace.spans, fn span ->
            span.module == "Elixir.Cybernetic.VSM.System1.MessageHandler" and
              span.function == "handle_message"
          end)
        end)

      assert s1_trace != nil
      assert s1_trace.span_count > 0

      DynamicCollector.stop()
    end

    test "traces all VSM system handlers" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Generate messages for all systems
      generate_s1_message()
      generate_s2_message()
      generate_s3_message()
      generate_s4_message()
      generate_s5_message()

      Process.sleep(100)

      traces = DynamicCollector.get_traces()
      assert length(traces) > 0

      # Check that all systems are represented
      modules_found =
        traces
        |> Enum.flat_map(fn trace -> trace.spans end)
        |> Enum.map(fn span -> span.module end)
        |> Enum.uniq()

      assert "Elixir.Cybernetic.VSM.System1.MessageHandler" in modules_found
      assert "Elixir.Cybernetic.VSM.System2.MessageHandler" in modules_found
      assert "Elixir.Cybernetic.VSM.System3.MessageHandler" in modules_found
      assert "Elixir.Cybernetic.VSM.System4.MessageHandler" in modules_found
      assert "Elixir.Cybernetic.VSM.System5.MessageHandler" in modules_found

      DynamicCollector.stop()
    end
  end

  describe "span grouping" do
    test "groups spans by trace_id" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Emit multiple spans in same trace context
      trace_id = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s1, operation: "op1", trace_id: trace_id},
        fn ->
          :ok
        end
      )

      Process.sleep(10)

      :telemetry.span(
        [:cybernetic, :archeology, :span],
        %{system: :s2, operation: "op2", trace_id: trace_id},
        fn ->
          :ok
        end
      )

      Process.sleep(50)

      traces = DynamicCollector.get_traces()

      # Find the trace with our trace_id
      trace = Enum.find(traces, fn t -> t.trace_id == trace_id end)

      assert trace != nil
      assert trace.span_count >= 2
      assert length(trace.spans) == trace.span_count

      # Verify all spans in the trace have the same trace_id
      assert Enum.all?(trace.spans, fn span -> span.trace_id == trace_id end)

      DynamicCollector.stop()
    end
  end

  describe "trace correlation across operations" do
    test "captures execution flow from handler to handler" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # S1 -> S2 -> S4 flow (coordination)
      generate_s1_message()

      Process.sleep(100)

      traces = DynamicCollector.get_traces()

      # Should have spans from multiple systems
      multi_system_traces =
        Enum.filter(traces, fn trace ->
          systems =
            trace.spans
            |> Enum.map(fn span -> Map.get(span.metadata, :system) end)
            |> Enum.uniq()

          length(systems) > 1
        end)

      # At least one trace should span multiple systems
      assert length(multi_system_traces) > 0

      DynamicCollector.stop()
    end
  end

  describe "traffic generator" do
    test "generates HTTP telemetry events" do
      {:ok, _pid} = DynamicCollector.start_link([])

      TrafficGenerator.generate_http_requests()

      Process.sleep(50)

      traces = DynamicCollector.get_traces()

      # Should have traces from HTTP events
      http_traces =
        Enum.filter(traces, fn trace ->
          Enum.any?(trace.spans, fn span ->
            Map.get(span.metadata, :event_type) == :phoenix_request
          end)
        end)

      assert length(http_traces) > 0

      DynamicCollector.stop()
    end

    test "generates AMQP telemetry events" do
      {:ok, _pid} = DynamicCollector.start_link([])

      TrafficGenerator.generate_amqp_messages()

      Process.sleep(200)

      traces = DynamicCollector.get_traces()

      # Should have traces from all VSM systems
      assert length(traces) > 0

      # Check for multiple operation types
      operations =
        traces
        |> Enum.flat_map(fn trace -> trace.spans end)
        |> Enum.map(fn span -> Map.get(span.metadata, :operation) end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      # Should have various operations from VSM handlers
      assert length(operations) > 5

      DynamicCollector.stop()
    end
  end

  describe "JSON output format" do
    test "outputs JSON compatible with static analysis format" do
      {:ok, _pid} = DynamicCollector.start_link([])

      # Generate some traces
      TrafficGenerator.generate_amqp_messages()

      Process.sleep(100)

      output_file = "test-format-compat.json"
      assert :ok = DynamicCollector.export_traces(output_file)

      # Read and verify format
      {:ok, json} = File.read(output_file)
      assert {:ok, data} = Jason.decode(json)

      # Verify summary structure
      assert Map.has_key?(data, "summary")
      summary = data["summary"]
      assert Map.has_key?(summary, "trace_count")
      assert Map.has_key?(summary, "total_spans")
      assert Map.has_key?(summary, "entry_points_covered")

      # Verify traces structure
      assert Map.has_key?(data, "traces")
      traces = data["traces"]
      assert is_list(traces)

      if length(traces) > 0 do
        trace = List.first(traces)

        # Trace fields
        assert Map.has_key?(trace, "trace_id")
        assert Map.has_key?(trace, "spans")
        assert Map.has_key?(trace, "span_count")

        # Span fields
        if Map.has_key?(trace, "entry_point") do
          entry_point = trace["entry_point"]
          assert Map.has_key?(entry_point, "type")
          assert Map.has_key?(entry_point, "module")
          assert Map.has_key?(entry_point, "function")
        end

        # Check individual span structure
        if length(trace["spans"]) > 0 do
          span = List.first(trace["spans"])

          assert Map.has_key?(span, "trace_id")
          assert Map.has_key?(span, "span_id")
          assert Map.has_key?(span, "module")
          assert Map.has_key?(span, "function")
          assert Map.has_key?(span, "arity")
          assert Map.has_key?(span, "timestamp")
          assert Map.has_key?(span, "metadata")
        end
      end

      # Cleanup
      File.rm!(output_file)
      DynamicCollector.stop()
    end
  end

  # Helper functions

  defp generate_s1_message do
    S1Handler.handle_message("operation", %{"data" => "test"}, %{})
  end

  defp generate_s2_message do
    S2Handler.handle_message("coordinate", %{"action" => "test"}, %{})
  end

  defp generate_s3_message do
    S3Handler.handle_message("control", %{"target" => "s1"}, %{})
  end

  defp generate_s4_message do
    S4Handler.handle_message("intelligence", %{"analysis" => "test"}, %{})
  end

  defp generate_s5_message do
    S5Handler.handle_message("policy_update", %{"policy" => "test"}, %{})
  end
end

```

## CODE EXCERPT — lib/cybernetic/vsm/system1/message_handler.ex @ 65b5c2d (head + key functions)

```elixir
1: defmodule Cybernetic.VSM.System1.MessageHandler do
2:   @moduledoc """
3:   Message handler for VSM System 1 (Operational).
4:   Handles incoming messages from the transport layer and routes them to appropriate system components.
5:   """
6:   require Logger
7: 
8:   @doc """
9:   Handle incoming messages for System 1.
10:   """
11:   def handle_message(operation, payload, meta) do
12:     # Wrap in telemetry span for dynamic tracing
13:     :telemetry.span(
14:       [:cybernetic, :archeology, :span],
15:       %{system: :s1, operation: operation},
16:       fn ->
17:         Logger.debug("System1 received #{operation}: #{inspect(payload)}")
18: 
19:         result = do_handle_message(operation, payload, meta)
20: 
21:         {result, %{payload_size: byte_size(inspect(payload))}}
22:       end
23:     )
24:   end
25: 
26:   defp do_handle_message(operation, payload, meta) do
27:     case operation do
28:       "operation" ->
29:         handle_operation(payload, meta)
30: 
31:       "status_update" ->
32:         handle_status_update(payload, meta)
33: 
34:       "resource_request" ->
35:         handle_resource_request(payload, meta)
36: 
37:       "coordination" ->
38:         handle_coordination(payload, meta)
39: 
40:       "telemetry" ->
41:         handle_telemetry(payload, meta)
42: 
43:       "error" ->
44:         handle_error(payload, meta)
45: 
46:       "success" ->
47:         handle_success(payload, meta)
48: 
49:       "default" ->
50:         handle_default(payload, meta)
51: 
52:       _ ->
53:         Logger.warning("Unknown operation for System1: #{operation}")
54:         {:error, :unknown_operation}
55:     end
56:   rescue
57:     error ->
58:       Logger.error("Error in System1 message handler: #{inspect(error)}")
59:       {:error, error}
60:   end
61: 
62:   defp handle_operation(payload, meta) do
63:     # Handle operational tasks and workflows
64:     Logger.info("System1: Processing operation - #{inspect(payload)}")
65: 
66:     # Process the operation locally - just verify the supervisor is running
67:     operation_result =
68:       case Process.whereis(Cybernetic.VSM.System1.Operational) do
69:         nil ->
70:           Logger.warning("System1 operational supervisor not found")
71:           {:error, :supervisor_not_found}
72: 
73:         _pid ->
74:           # Operation processed successfully - no circular call needed
75:           :ok
76:       end
77: 
78:     # Forward to S2 for coordination if operation is significant
79:     forward_to_coordination(payload, meta)
80: 
81:     # Emit telemetry for the operation
82:     :telemetry.execute([:vsm, :s1, :operation], %{count: 1}, payload)
83: 
84:     operation_result
85:   end
86: 
87:   defp handle_status_update(_payload, meta) do
88:     # Handle status updates from other systems
89:     Logger.debug("System1: Status update from #{Map.get(meta, :source_node, "unknown")}")
90:     :ok
91:   end
92: 
93:   defp handle_resource_request(payload, meta) do
94:     # Handle resource allocation requests
95:     Logger.info("System1: Resource request - #{inspect(payload)}")
96: 
97:     # Process resource request and respond
98:     case allocate_resources(payload) do
99:       {:ok, allocation} ->
100:         respond_to_requester(allocation, meta)
101:         :ok
102: 
103:       {:error, reason} ->
104:         Logger.error("System1: Resource allocation failed - #{reason}")
105:         {:error, reason}
106:     end
107:   end
108: 
109:   defp handle_coordination(payload, meta) do
110:     # Handle coordination messages from System 2
111:     Logger.debug("System1: Coordination message - #{inspect(payload)}")
112: 
113:     # Process coordination instructions
114:     case Map.get(payload, "action") do
115:       "start" ->
116:         start_coordination_task(payload, meta)
117: 
118:       "stop" ->
119:         stop_coordination_task(payload, meta)
120: 
121:       "update" ->
122:         update_coordination_task(payload, meta)
123: 
124:       _ ->
125:         Logger.warning("Unknown coordination action")
126:         {:error, :unknown_coordination_action}
127:     end
128:   end
129: 
130:   defp handle_telemetry(payload, meta) do
```
Additional key-function windows:
```elixir
8:   @doc """
9:   Handle incoming messages for System 1.
10:   """
11:   def handle_message(operation, payload, meta) do
12:     # Wrap in telemetry span for dynamic tracing
13:     :telemetry.span(
14:       [:cybernetic, :archeology, :span],
15:       %{system: :s1, operation: operation},
16:       fn ->
17:         Logger.debug("System1 received #{operation}: #{inspect(payload)}")
18: 
19:         result = do_handle_message(operation, payload, meta)
20: 
21:         {result, %{payload_size: byte_size(inspect(payload))}}
22:       end
23:     )
24:   end
25: 
26:   defp do_handle_message(operation, payload, meta) do
27:     case operation do
28:       "operation" ->
29:         handle_operation(payload, meta)
30: 
31:       "status_update" ->
32:         handle_status_update(payload, meta)
33: 
34:       "resource_request" ->
35:         handle_resource_request(payload, meta)
---
26:   defp do_handle_message(operation, payload, meta) do
27:     case operation do
28:       "operation" ->
29:         handle_operation(payload, meta)
30: 
31:       "status_update" ->
32:         handle_status_update(payload, meta)
33: 
34:       "resource_request" ->
35:         handle_resource_request(payload, meta)
36: 
37:       "coordination" ->
38:         handle_coordination(payload, meta)
39: 
40:       "telemetry" ->
41:         handle_telemetry(payload, meta)
42: 
43:       "error" ->
44:         handle_error(payload, meta)
45: 
46:       "success" ->
47:         handle_success(payload, meta)
48: 
49:       "default" ->
50:         handle_default(payload, meta)
51: 
52:       _ ->
53:         Logger.warning("Unknown operation for System1: #{operation}")
---
59:       {:error, error}
60:   end
61: 
62:   defp handle_operation(payload, meta) do
63:     # Handle operational tasks and workflows
64:     Logger.info("System1: Processing operation - #{inspect(payload)}")
65: 
66:     # Process the operation locally - just verify the supervisor is running
67:     operation_result =
68:       case Process.whereis(Cybernetic.VSM.System1.Operational) do
69:         nil ->
70:           Logger.warning("System1 operational supervisor not found")
71:           {:error, :supervisor_not_found}
72: 
73:         _pid ->
74:           # Operation processed successfully - no circular call needed
75:           :ok
76:       end
77: 
78:     # Forward to S2 for coordination if operation is significant
79:     forward_to_coordination(payload, meta)
80: 
81:     # Emit telemetry for the operation
82:     :telemetry.execute([:vsm, :s1, :operation], %{count: 1}, payload)
83: 
84:     operation_result
85:   end
86: 
---
76:       end
77: 
78:     # Forward to S2 for coordination if operation is significant
79:     forward_to_coordination(payload, meta)
80: 
81:     # Emit telemetry for the operation
82:     :telemetry.execute([:vsm, :s1, :operation], %{count: 1}, payload)
83: 
84:     operation_result
85:   end
86: 
87:   defp handle_status_update(_payload, meta) do
88:     # Handle status updates from other systems
89:     Logger.debug("System1: Status update from #{Map.get(meta, :source_node, "unknown")}")
90:     :ok
91:   end
92: 
93:   defp handle_resource_request(payload, meta) do
94:     # Handle resource allocation requests
95:     Logger.info("System1: Resource request - #{inspect(payload)}")
96: 
97:     # Process resource request and respond
98:     case allocate_resources(payload) do
99:       {:ok, allocation} ->
100:         respond_to_requester(allocation, meta)
101:         :ok
102: 
103:       {:error, reason} ->
---
234:     :ok
235:   end
236: 
237:   defp forward_to_coordination(payload, meta) do
238:     # Create coordination message for S2
239:     coordination_msg = %{
240:       "type" => "vsm.s2.coordinate",
241:       "source_system" => "s1",
242:       "operation" => Map.get(payload, "operation", Map.get(payload, :operation, "unknown")),
243:       "coordination_id" => generate_coordination_id(),
244:       "original_payload" => payload,
245:       "timestamp" => DateTime.utc_now()
246:     }
247: 
248:     # Send via configured transport to S2
249:     case Cybernetic.Transport.Behaviour.publish(
250:            "cyb.commands",
251:            "s2.coordinate",
252:            coordination_msg,
253:            source: :system1,
254:            meta: meta
255:          ) do
256:       :ok ->
257:         Logger.debug("System1: Forwarded operation to S2 for coordination")
258:         :ok
259: 
260:       error ->
261:         Logger.warning("System1: Failed to forward to S2: #{inspect(error)}")
```

## CODE EXCERPT — lib/cybernetic/vsm/system2/message_handler.ex @ 65b5c2d (head + key functions)

```elixir
1: defmodule Cybernetic.VSM.System2.MessageHandler do
2:   @moduledoc """
3:   Message handler for VSM System 2 (Coordination).
4:   Handles coordination messages and inter-system communication.
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s2, operation: operation},
13:       fn ->
14:         Logger.debug("System2 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "coordination" ->
26:         handle_coordination(payload, meta)
27: 
28:       "coordinate" ->
29:         handle_coordinate(payload, meta)
30: 
31:       "coordination_complete" ->
32:         handle_coordination_complete(payload, meta)
33: 
34:       "sync" ->
35:         handle_sync(payload, meta)
36: 
37:       "status_request" ->
38:         handle_status_request(payload, meta)
39: 
40:       "priority_update" ->
41:         handle_priority_update(payload, meta)
42: 
43:       "default" ->
44:         handle_default(payload, meta)
45: 
46:       _ ->
47:         Logger.warning("Unknown operation for System2: #{operation}")
48:         {:error, :unknown_operation}
49:     end
50:   rescue
51:     error ->
52:       Logger.error("Error in System2 message handler: #{inspect(error)}")
53:       {:error, error}
54:   end
55: 
56:   defp handle_coordination(payload, meta) do
57:     # Check if action is present
58:     unless Map.has_key?(payload, "action") || Map.has_key?(payload, :action) do
59:       {:error, :missing_action}
60:     else
61:       action = Map.get(payload, "action") || Map.get(payload, :action)
62:       Logger.info("System2: Coordination with action=#{action}")
63: 
64:       # Process based on action type
65:       case action do
66:         "coordinate" -> coordinate_systems(Map.get(payload, :systems, []), payload, meta)
67:         _ -> :ok
68:       end
69: 
70:       :ok
71:     end
72:   end
73: 
74:   defp handle_coordinate(payload, meta) do
75:     Logger.info("System2: Coordinating systems - #{inspect(payload)}")
76: 
77:     # Process coordination and forward intelligence to S4
78:     coordination_result = coordinate_operation(payload, meta)
79: 
80:     # Create intelligence signal for S4
81:     forward_to_intelligence(payload, meta, coordination_result)
82: 
83:     # Emit telemetry
84:     :telemetry.execute([:vsm, :s2, :coordination], %{count: 1}, payload)
85: 
86:     # Send coordination messages to specified systems if any
87:     case Map.get(payload, "target_systems") do
88:       # No specific target systems needed for S1→S2→S4 flow
89:       nil ->
90:         :ok
91: 
92:       systems when is_list(systems) ->
93:         coordinate_systems(systems, payload, meta)
94:         :ok
95: 
96:       system ->
97:         coordinate_systems([system], payload, meta)
98:         :ok
99:     end
100:   end
101: 
102:   defp handle_sync(payload, meta) do
103:     Logger.debug("System2: Sync request - #{inspect(payload)}")
104: 
105:     # Broadcast sync to all systems
106:     Cybernetic.Transport.Behaviour.publish(
107:       "cyb.events",
108:       "s2.sync_response",
109:       %{"timestamp" => :os.system_time(:millisecond), "data" => payload},
110:       source: :system2,
111:       meta: meta
112:     )
113: 
114:     :ok
115:   end
116: 
117:   defp handle_status_request(_payload, meta) do
118:     Logger.debug("System2: Status request")
119: 
120:     # Collect status from all systems
121:     status = %{
122:       "system2" => "active",
123:       "coordination_active" => true,
124:       "timestamp" => :os.system_time(:millisecond)
125:     }
126: 
127:     respond_with_status(status, meta)
128:     :ok
129:   end
130: 
```
Additional key-function windows:
```elixir
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s2, operation: operation},
13:       fn ->
14:         Logger.debug("System2 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "coordination" ->
26:         handle_coordination(payload, meta)
27: 
28:       "coordinate" ->
29:         handle_coordinate(payload, meta)
30: 
31:       "coordination_complete" ->
32:         handle_coordination_complete(payload, meta)
---
253:     if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
254:       {allocated, denied} =
255:         Enum.split_with(lanes, fn lane ->
256:           Cybernetic.VSM.System2.Coordinator.reserve_slot(lane) == :ok
257:         end)
258: 
259:       {allocated, denied, true}
260:     else
261:       {[], lanes, false}
262:     end
263:   end
264: 
265:   # Release the slots a completed coordination was holding, so the
266:   # allocate -> complete cycle does not leak Coordinator capacity.
267:   defp release_lanes(payload) do
268:     if Process.whereis(Cybernetic.VSM.System2.Coordinator) do
269:       allocated =
270:         Map.get(payload, "resources_allocated") ||
271:           Map.get(payload, :resources_allocated) || []
272: 
273:       Enum.each(allocated, fn lane ->
274:         Cybernetic.VSM.System2.Coordinator.release_slot(to_string(lane))
275:       end)
276:     end
277: 
278:     :ok
279:   end
280: 
```

## CODE EXCERPT — lib/cybernetic/vsm/system3/message_handler.ex @ 65b5c2d (head + key functions)

```elixir
1: defmodule Cybernetic.VSM.System3.MessageHandler do
2:   @moduledoc """
3:   Message handler for VSM System 3 (Control).
4:   Handles control and monitoring messages.
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s3, operation: operation},
13:       fn ->
14:         Logger.debug("System3 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "control" ->
26:         handle_control(payload, meta)
27: 
28:       "monitor" ->
29:         handle_monitor(payload, meta)
30: 
31:       "alert" ->
32:         handle_alert(payload, meta)
33: 
34:       "default" ->
35:         handle_default(payload, meta)
36: 
37:       _ ->
38:         Logger.warning("Unknown operation for System3: #{operation}")
39:         {:error, :unknown_operation}
40:     end
41:   rescue
42:     error ->
43:       Logger.error("Error in System3 message handler: #{inspect(error)}")
44:       {:error, error}
45:   end
46: 
47:   defp handle_control(payload, _meta) do
48:     Logger.info("System3: Control action - #{inspect(payload)}")
49:     :ok
50:   end
51: 
52:   defp handle_monitor(payload, _meta) do
53:     Logger.debug("System3: Monitor update - #{inspect(payload)}")
54:     :ok
55:   end
56: 
57:   defp handle_alert(payload, _meta) do
58:     Logger.warning("System3: Alert received - #{inspect(payload)}")
59:     :ok
60:   end
61: 
62:   defp handle_default(payload, _meta) do
63:     Logger.debug("System3: Default handler - #{inspect(payload)}")
64:     :ok
65:   end
66: end
```
Additional key-function windows:
```elixir
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s3, operation: operation},
13:       fn ->
14:         Logger.debug("System3 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "control" ->
26:         handle_control(payload, meta)
27: 
28:       "monitor" ->
29:         handle_monitor(payload, meta)
30: 
31:       "alert" ->
32:         handle_alert(payload, meta)
```

## CODE EXCERPT — lib/cybernetic/vsm/system4/message_handler.ex @ 65b5c2d (head + key functions)

```elixir
1: defmodule Cybernetic.VSM.System4.MessageHandler do
2:   @moduledoc """
3:   Message handler for VSM System 4 (Intelligence).
4:   Handles intelligence and analytics messages.
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s4, operation: operation},
13:       fn ->
14:         Logger.debug("System4 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "intelligence" ->
26:         handle_intelligence(payload, meta)
27: 
28:       "analyze" ->
29:         handle_analyze(payload, meta)
30: 
31:       "learn" ->
32:         handle_learn(payload, meta)
33: 
34:       "predict" ->
35:         handle_predict(payload, meta)
36: 
37:       "intelligence_update" ->
38:         handle_intelligence_update(payload, meta)
39: 
40:       "algedonic" ->
41:         handle_algedonic(payload, meta)
42: 
43:       "default" ->
44:         handle_default(payload, meta)
45: 
46:       _ ->
47:         Logger.warning("Unknown operation for System4: #{operation}")
48:         {:error, :unknown_operation}
49:     end
50:   rescue
51:     error ->
52:       Logger.error("Error in System4 message handler: #{inspect(error)}")
53:       {:error, error}
54:   end
55: 
56:   defp handle_intelligence(payload, meta) do
57:     # Validate analysis type if present
58:     analysis_type = Map.get(payload, :analysis) || Map.get(payload, "analysis")
59: 
60:     if analysis_type && analysis_type == "invalid_type" do
61:       {:error, :invalid_analysis_type}
62:     else
63:       Logger.info("System4: Processing intelligence - #{inspect(payload)}")
64: 
65:       # Process the intelligence and emit telemetry
66:       process_intelligence_analysis(payload, meta)
67: 
68:       # Emit telemetry for S4 intelligence processing
69:       :telemetry.execute([:vsm, :s4, :intelligence], %{count: 1}, payload)
70: 
71:       :ok
72:     end
73:   end
74: 
75:   defp handle_analyze(payload, _meta) do
76:     Logger.info("System4: Analyzing data - #{inspect(payload)}")
77:     :ok
78:   end
79: 
80:   defp handle_learn(payload, _meta) do
81:     Logger.debug("System4: Learning from data - #{inspect(payload)}")
82:     :ok
83:   end
84: 
85:   defp handle_predict(payload, _meta) do
86:     Logger.info("System4: Making prediction - #{inspect(payload)}")
87:     :ok
88:   end
89: 
90:   defp handle_intelligence_update(payload, _meta) do
91:     Logger.debug("System4: Intelligence update - #{inspect(payload)}")
92:     :ok
93:   end
94: 
95:   defp handle_algedonic(payload, meta) do
96:     # Handle algedonic (pain/pleasure) signals from S1
97:     signal_type = Map.get(payload, "type")
98:     Logger.info("System4: Processing algedonic signal - #{signal_type}")
99: 
100:     case signal_type do
101:       "algedonic.pain" ->
102:         handle_pain_signal(payload, meta)
103: 
104:       "algedonic.pleasure" ->
105:         handle_pleasure_signal(payload, meta)
106: 
107:       _ ->
108:         Logger.warning("System4: Unknown algedonic signal type - #{signal_type}")
109:         {:error, :unknown_algedonic_type}
110:     end
111:   end
112: 
113:   defp handle_default(payload, _meta) do
114:     Logger.debug("System4: Default handler - #{inspect(payload)}")
115:     :ok
116:   end
117: 
118:   defp handle_pain_signal(payload, _meta) do
119:     # Process pain signal and generate intervention
120:     data = Map.get(payload, "data", %{})
121:     severity = Map.get(data, :severity, :moderate)
122: 
123:     Logger.warning("System4: Pain signal received - severity: #{severity}")
124: 
125:     # Determine intervention strategy based on severity
126:     action =
127:       case severity do
128:         :critical -> "alert_s5"
129:         :severe -> "scale_resources"
130:         _ -> "throttle_operations"
```
Additional key-function windows:
```elixir
5:   """
6:   require Logger
7: 
8:   def handle_message(operation, payload, meta) do
9:     # Wrap in telemetry span for dynamic tracing
10:     :telemetry.span(
11:       [:cybernetic, :archeology, :span],
12:       %{system: :s4, operation: operation},
13:       fn ->
14:         Logger.debug("System4 received #{operation}: #{inspect(payload)}")
15: 
16:         result = do_handle_message(operation, payload, meta)
17: 
18:         {result, %{payload_size: byte_size(inspect(payload))}}
19:       end
20:     )
21:   end
22: 
23:   defp do_handle_message(operation, payload, meta) do
24:     case operation do
25:       "intelligence" ->
26:         handle_intelligence(payload, meta)
27: 
28:       "analyze" ->
29:         handle_analyze(payload, meta)
30: 
31:       "learn" ->
32:         handle_learn(payload, meta)
```

## CODE EXCERPT — lib/cybernetic/vsm/system5/message_handler.ex @ 65b5c2d (head + key functions)

```elixir
1: defmodule Cybernetic.VSM.System5.MessageHandler do
2:   @moduledoc """
3:   Message handler for VSM System 5 (Policy/Identity).
4:   Handles policy enforcement and identity management messages.
5: 
6:   Phase 3 (§6.4.2): `permission_request` and `compliance_check`
7:   are shadow seams. Each request is evaluated against every
8:   `:shadow` `:access` artifact (via `Pipeline.evaluate_version/4`)
9:   and, for comparison, against the `:active` version (via
10:   `Pipeline.evaluate/3`); each would-be verdict is recorded as a
11:   `:policy_shadow_verdict`, and the handler **still returns `:ok`**
12:   — enforcement at the S5 message surface is not turned on in this
13:   phase. This gives the DSL chain its first real input stream and
14:   its shadow evidence, without pretending an authorization surface
15:   exists that the rest of the system consults.
16: 
17:   The evaluation context is built from the string-keyed message
18:   through a fixed field mapping (§6.4.1 ¶5): principal/user fields
19:   → `context.user_id`; `roles` and `action` are mapped through the
20:   DSL's atom allowlist, and a role or action outside the allowlist
21:   makes the evaluation `:unevaluable` — recorded as a verdict with
22:   the reason — rather than minting atoms from wire data.
23: 
24:   Mop-up (M7): algedonic arrivals are recognised at classification —
25:   a pre-case on the payload's `"type"` before operation dispatch —
26:   and witnessed through `Cybernetic.VSM.System5.AlgedonicWitness`
27:   into the same `:algedonic_signal` audit stream S3 writes, so
28:   ReviewCycle's storm derivation sees S5-addressed signals too.
29:   Recognition never intervenes and never touches policy state.
30:   """
31:   require Logger
32: 
33:   alias Cybernetic.Audit.Log
34:   alias Cybernetic.Intelligence.Policy.{DSL, Pipeline}
35:   alias Cybernetic.VSM.System5.AlgedonicWitness
36: 
37:   def handle_message(operation, payload, meta) do
38:     # Wrap in telemetry span for dynamic tracing
39:     :telemetry.span(
40:       [:cybernetic, :archeology, :span],
41:       %{system: :s5, operation: operation},
42:       fn ->
43:         Logger.debug("System5 received #{operation}: #{inspect(payload)}")
44: 
45:         result = do_handle_message(operation, payload, meta)
46: 
47:         {result, %{payload_size: byte_size(inspect(payload))}}
48:       end
49:     )
50:   end
51: 
52:   defp do_handle_message(operation, payload, meta) do
53:     case algedonic_arrival(operation, payload, meta) do
54:       {:ok, signal_type, intensity, source, signal_id} ->
55:         AlgedonicWitness.witness(signal_type, intensity, source, signal_id)
56: 
57:       :not_algedonic ->
58:         dispatch_operation(operation, payload, meta)
59:     end
60:   rescue
61:     error ->
62:       Logger.error("Error in System5 message handler: #{inspect(error)}")
63:       {:error, error}
64:   end
65: 
66:   defp dispatch_operation(operation, payload, meta) do
67:     case operation do
68:       "policy_update" ->
69:         handle_policy_update(payload, meta)
70: 
71:       "identity_check" ->
72:         handle_identity_check(payload, meta)
73: 
74:       "permission_request" ->
75:         handle_permission_request(payload, meta)
76: 
77:       "compliance_check" ->
78:         handle_compliance_check(payload, meta)
79: 
80:       "default" ->
81:         handle_default(payload, meta)
82: 
83:       _ ->
84:         Logger.warning("Unknown operation for System5: #{operation}")
85:         {:error, :unknown_operation}
86:     end
87:   end
88: 
89:   defp handle_policy_update(payload, _meta) do
90:     Logger.info("System5: Policy update - #{inspect(payload)}")
91:     :ok
92:   end
93: 
94:   defp handle_identity_check(payload, _meta) do
95:     Logger.debug("System5: Identity check - #{inspect(payload)}")
96:     :ok
97:   end
98: 
99:   defp handle_permission_request(payload, _meta) do
100:     Logger.info("System5: Permission request - #{inspect(payload)}")
101:     shadow_evaluate("s5_permission_request", payload)
102:     :ok
103:   end
104: 
105:   defp handle_compliance_check(payload, _meta) do
106:     Logger.debug("System5: Compliance check - #{inspect(payload)}")
107:     shadow_evaluate("s5_compliance_check", payload)
108:     :ok
109:   end
110: 
111:   defp handle_default(payload, _meta) do
112:     Logger.debug("System5: Default handler - #{inspect(payload)}")
113:     :ok
114:   end
115: 
116:   # Algedonic recognition at classification (mop-up M7, gate G8): a
117:   # pre-case on the payload's "type" BEFORE operation dispatch,
118:   # because both delivery paths funnel through handle_message/3 with
119:   # the payload intact and the algedonic identity survives only
120:   # there — on the AMQP consumer path the extracted operation for a
121:   # type-carrying message is "default"; on the System5.Policy path it
122:   # is "unknown". A clause in the operation case alone could never
123:   # fire on the broker path. An "algedonic" operation is also
124:   # recognised, for the in-process shape that carries it as one.
125:   #
126:   # Field extraction mirrors S3's dispatch discipline
127:   # (ControlSupervisor): the kind is named by the payload type, a
128:   # payload's signal_id is preserved, intensity is the explicit
129:   # number or the shared severity-level scale, and provenance is the
130:   # source_system whitelist. Recognition witnesses ONLY, through
```
Additional key-function windows:
```elixir
34:   alias Cybernetic.Intelligence.Policy.{DSL, Pipeline}
35:   alias Cybernetic.VSM.System5.AlgedonicWitness
36: 
37:   def handle_message(operation, payload, meta) do
38:     # Wrap in telemetry span for dynamic tracing
39:     :telemetry.span(
40:       [:cybernetic, :archeology, :span],
41:       %{system: :s5, operation: operation},
42:       fn ->
43:         Logger.debug("System5 received #{operation}: #{inspect(payload)}")
44: 
45:         result = do_handle_message(operation, payload, meta)
46: 
47:         {result, %{payload_size: byte_size(inspect(payload))}}
48:       end
49:     )
50:   end
51: 
52:   defp do_handle_message(operation, payload, meta) do
53:     case algedonic_arrival(operation, payload, meta) do
54:       {:ok, signal_type, intensity, source, signal_id} ->
55:         AlgedonicWitness.witness(signal_type, intensity, source, signal_id)
56: 
57:       :not_algedonic ->
58:         dispatch_operation(operation, payload, meta)
59:     end
60:   rescue
61:     error ->
```

## CODE EXCERPT — vsm_bridge_test.exs @ 65b5c2d

```elixir
defmodule Cybernetic.Integrations.OhMyOpencode.VSMBridgeTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Integrations.OhMyOpencode.VSMBridge

  @tenant_id "test_tenant_#{:erlang.unique_integer([:positive])}"

  setup do
    # Start the bridge with a unique name for isolation
    name = :"vsm_bridge_test_#{:erlang.unique_integer([:positive])}"
    {:ok, pid} = VSMBridge.start_link(tenant_id: @tenant_id, name: name)

    on_exit(fn ->
      if Process.alive?(pid), do: GenServer.stop(pid, :normal, 100)
    end)

    %{pid: pid, name: name}
  end

  describe "start_link/1" do
    test "starts with required tenant_id" do
      tenant = "start_link_test_#{:erlang.unique_integer([:positive])}"
      name = :"vsm_bridge_start_#{:erlang.unique_integer([:positive])}"

      assert {:ok, pid} = VSMBridge.start_link(tenant_id: tenant, name: name)
      assert Process.alive?(pid)

      GenServer.stop(pid, :normal, 100)
    end

    test "fails without tenant_id" do
      assert_raise KeyError, fn ->
        VSMBridge.start_link([])
      end
    end
  end

  describe "push_state/2" do
    test "pushes local state to remote", %{name: name} do
      # Should return {:ok, deltas} for each system pushed
      result = GenServer.call(name, {:push_state, []})

      assert match?({:ok, _}, result) or is_list(result)
    end

    test "accepts system filter option", %{name: name} do
      result = GenServer.call(name, {:push_state, [systems: [:s4_intelligence]]})

      assert match?({:ok, _}, result) or is_list(result)
    end
  end

  describe "pull_state/2" do
    test "pulls remote state and merges", %{name: name} do
      result = GenServer.call(name, {:pull_state, []})

      # Should return {:ok, merged_state}
      assert match?({:ok, _}, result) or is_map(result) or is_list(result)
    end
  end

  describe "get_merged_state/1" do
    test "returns merged local and remote state", %{name: name} do
      {:ok, state} = GenServer.call(name, :get_merged_state)

      assert is_map(state)
      assert Map.has_key?(state, :local) or map_size(state) >= 0
    end
  end

  describe "update_system_state/3" do
    test "updates specific system state", %{name: name} do
      new_state = %{key: "value", timestamp: DateTime.utc_now()}

      result = GenServer.call(name, {:update_system_state, :s3_control, new_state})

      assert match?({:ok, _}, result) or match?(:ok, result) or is_map(result)
    end
  end

  describe "get_system_state/2" do
    test "gets specific system state", %{name: name} do
      # First update a system state
      GenServer.call(name, {:update_system_state, :s1_operations, %{data: "test"}})

      # Then retrieve it
      result = GenServer.call(name, {:get_system_state, :s1_operations})

      assert match?({:ok, _}, result) or is_map(result)
    end
  end

  describe "status/1" do
    test "returns current status", %{name: name} do
      result = GenServer.call(name, :status)

      # Status may be {:ok, map} or just a map
      status = case result do
        {:ok, s} -> s
        s when is_map(s) -> s
      end

      assert is_map(status)
      assert Map.has_key?(status, :tenant_id)
    end
  end

  describe "state isolation" do
    test "different tenants have isolated state" do
      tenant1 = "isolation_test_1_#{:erlang.unique_integer([:positive])}"
      tenant2 = "isolation_test_2_#{:erlang.unique_integer([:positive])}"

      name1 = :"vsm_bridge_iso1_#{:erlang.unique_integer([:positive])}"
      name2 = :"vsm_bridge_iso2_#{:erlang.unique_integer([:positive])}"

      {:ok, pid1} = VSMBridge.start_link(tenant_id: tenant1, name: name1)
      {:ok, pid2} = VSMBridge.start_link(tenant_id: tenant2, name: name2)

      # Update state for tenant1 only
      GenServer.call(name1, {:update_system_state, :s1_operations, %{data: "tenant1"}})

      # Get status from both
      {:ok, status1} = GenServer.call(name1, :status)
      {:ok, status2} = GenServer.call(name2, :status)

      assert status1.tenant_id == tenant1
      assert status2.tenant_id == tenant2

      GenServer.stop(pid1, :normal, 100)
      GenServer.stop(pid2, :normal, 100)
    end
  end

  describe "sync behavior" do
    test "handles sync interval configuration" do
      tenant = "sync_config_#{:erlang.unique_integer([:positive])}"
      name = :"vsm_bridge_sync_#{:erlang.unique_integer([:positive])}"

      {:ok, pid} = VSMBridge.start_link(
        tenant_id: tenant,
        name: name,
        sync_interval_ms: 10_000
      )

      {:ok, status} = GenServer.call(name, :status)
      assert status.sync_interval_ms == 10_000

      GenServer.stop(pid, :normal, 100)
    end
  end
end

```

## GREP EVIDENCE @ 65b5c2d

- `git grep telemetry.span`: 7 lib sites (dynamic_collector comment x2 lines 268-269 counts as comment hits in collector; producers: vsm_bridge:180,214; system1:13; system2:10; system3:10; system4:10; system5:39) and 9 test sites (dynamic_collector_test.exs:35,67,101,131,160,185,209; dynamic_tracing_test.exs:81,91).
- attach_many precedents in lib include tool_projection.ex:113, central_aggregator.ex:99, goldrush/engine.ex:276, batched_collector.ex:209.
- dynamic_collector.ex contains zero occurrences of detach / terminate / whereis (grep-verified).
- mix.lock pins telemetry 1.4.3.
