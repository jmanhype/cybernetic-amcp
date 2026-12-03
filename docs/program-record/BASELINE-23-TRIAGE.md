# Baseline-23 Triage — census of the 23 standing test failures

**Repo:** jmanhype/cybernetic-amcp @ `2a5e070` · **Date:** 2026-12-01 · **Status:** ANALYSIS ONLY — nothing built, branched, committed, or posted. Queue entries below are PROPOSALS for Jay's ruling under the governance rule; none were created in the vault.

**Population.** The 25 names in `failures-q27-merge.txt` minus the 2 known flake extras, excluded explicitly:

- `test governance seed is born in shadow — no boot bypass around the floors (Q-08) (Cybernetic.Intelligence.Policy.PolicyArtifactsTest)` — EXCLUDED: documented `on_exit` GenServer.stop shutdown race under load; isolation 8/8 at the Q-27 merge.
- `test Error Handling AMQP connection failure triggers reconnection (Cybernetic.Integration.VSMPathTest)` — EXCLUDED: the family's rotating member. Its only assertion is `function_exported?(AMQP.Connection, :reconnect, 0)`; `reconnect/0` IS exported (`lib/cybernetic/transport/amqp/connection.ex:36`, also `lib/cybernetic/core/transport/amqp/connection.ex:7`), but `function_exported?/3` does not load the module, so the result depends on what earlier tests happened to load — a load-order flake. It failed in both of this triage's isolation runs for exactly that reason and passes when the module is already loaded.

**Method.** Each test file was read against the code under test at `2a5e070`, then run in isolation in a pristine build copy of `2a5e070` (established route: precompiled OTP 27.3.4 / Elixir 1.18.4, `MIX_ENV=test`, minimal tree, no Postgres — connection-refused log noise only; none of the 23 outcomes turns on the DB). Every classification below rests on the isolation run's actual error text plus the cited code, not on the baseline's reputation. Isolation reproduced the baseline exactly for five of six files (DynamicCollectorTest 7/7, DynamicTracingTest 5/5, VSMBridgeTest 3/3, RouterTest 3/3, SSRFTest 3/3, MessageHandlerTest 1/1); VSMPathTest rotated its companion members between runs (2 failures, then 3) while the in-population name failed both times with the same mechanism.

**Headline.** The 23 are not 23 problems. They reduce to **3 real code seams (8 names)**, **2 broken test files' worth of test defects (11 names)**, and **4 names that fail only because of this VM (4 names)**. Zero unresolved.

---

## REAL DEFECT — 8 names, 3 seams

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

### Router chain expectations were born stale (3 names)

The tests assert chains the code has never returned in this repo's history: `base_chain_by_kind/1` (lib/cybernetic/vsm/system4/router.ex:88-96) has returned the current chains since the initial commit `698d43d`, where the test file already disagreed with it. The code's chains are the documented design ("Provider order is tuned for typical production quality/cost tradeoffs", router.ex:86-87) and are the chains the Q-28 census treats as standing. Isolation left/right pairs:

- **test select_chain/2 routes policy review to anthropic and ollama (Cybernetic.VSM.System4.RouterTest)** — left (actual): `[:anthropic, :openai, :ollama]`; right (asserted): `[:anthropic, :ollama]`.
- **test select_chain/2 routes code generation to openai and anthropic (Cybernetic.VSM.System4.RouterTest)** — actual: `[:anthropic, :openai, :together]`; asserted: `[:openai, :together, :anthropic]`.
- **test select_chain/2 routes root cause analysis to anthropic and openai (Cybernetic.VSM.System4.RouterTest)** — actual: `[:anthropic, :openai, :together]`; asserted: `[:anthropic, :together, :openai]`.

---

## ENVIRONMENT — 4 names

### Wildcard DNS on this VM (3 names)

All three tests share one premise: that `definitely-not-a-real-domain-12345.invalid` does not resolve. On this VM the cell resolver resolves **every** name — `getent hosts` returns `198.18.38.83` for the `.invalid` host — so `SSRF.resolve_all_ips/1` (lib/cybernetic/security/ssrf.ex:147) never returns `[]` and the `{:error, :dns_resolution_failed}` branch (ssrf.ex:113-114) is unreachable here. The code behaves per spec (defaults at ssrf.ex:91); isolation shows the three downstream shapes the wildcard produces instead (pinned-to-IP success, `{:ok, …}`, `{:error, :internal_host_blocked}`).

- **test prepare_request/2 DNS resolution options blocks unresolvable hosts in prod by default (Cybernetic.Security.SSRFTest)** — expected `{:error, :dns_resolution_failed}`; got a resolved result.
- **test prepare_request/2 DNS resolution options allows unresolvable hosts in dev by default (Cybernetic.Security.SSRFTest)** — expected the unpinned URI with host `definitely-not-a-real-domain-12345.invalid`; got host `198.18.38.83` (pinned).
- **test prepare_request/2 DNS resolution options can force blocking unresolvable hosts in dev (Cybernetic.Security.SSRFTest)** — expected `{:error, :dns_resolution_failed}`; got `{:error, :internal_host_blocked}` (the wildcard IP is in a reserved range).

### The minimal test tree does not boot the full VSM supervision tree (1 name)

- **test handle_message/3 handles operation messages (Cybernetic.VSM.System1.MessageHandlerTest)** — isolation: `assert result == :ok`, left: `{:error, :supervisor_not_found}`. `handle_operation/2` (lib/cybernetic/vsm/system1/message_handler.ex:62-85) honestly returns that error when `Cybernetic.VSM.System1.Operational` is not running, and the minimal test tree (application.ex:144-146, `minimal_test_children/0`) does not boot it. The handler's behaviour is correct; the test presumes the full tree. Mechanism of exposure: the file's moduledoc claims its `:integration` tag excludes it from minimal mode, but the Q-17 gate system in test_helper.exs consumes named gates (`:requires_vsm_supervisor`, `:amqp_required`, …) — `:integration` is not one of them, so the file runs unguarded. Its 17 sibling tests pass because no other operation checks `whereis(Operational)`.

---

## FLAKE — 0 names in the population

Both documented flake names in the Q-27 accounting were the excluded extras (see Population). The in-population VSMPathTest name shares a file with the rotating family, but its own mechanism (Seam C) reproduced identically in both isolation runs; it is classified on that evidence, not the family's reputation.

## UNRESOLVED — 0 names

---

## Counts

| Class | Names |
|---|---|
| REAL DEFECT | 8 (Seam A ×4, Seam B ×3, Seam C ×1) |
| TEST DEFECT | 11 (archeology span misuse ×8, Router stale chains ×3) |
| ENVIRONMENT | 4 (wildcard DNS ×3, minimal tree ×1) |
| FLAKE | 0 |
| UNRESOLVED | 0 |
| **Total** | **23** |

## Proposed new queue items (for Jay's ruling — NOT created)

1. **DynamicCollector span ingestion is dead — the collector attaches to `[:cybernetic, :archeology, :span]`, an event `:telemetry.span/3` never emits (it emits `:start`/`:stop`/`:exception`-suffixed events), so no span from any producer is ever collected.** Suspected seam: `lib/cybernetic/archeology/dynamic_collector.ex` `attach_span_handlers/0` (:267). The same build must repair the archeology tests' own `:telemetry.span` misuse (wrapped fn must return `{result, metadata}`; 8 test names) or the fixed collector still has failing tests.
2. **VSMBridge `push_state`/`pull_state` reply bare `:ok` and discard their payloads — both `handle_call`s destructure `:telemetry.span/3`'s result-only return as `{result, metadata}`, splitting `{:ok, deltas}` into `result = :ok`, `metadata = deltas`.** Suspected seams: `lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:179` and `:213` (the only two such sites in `lib/`).
3. **S2 Coordinator kills itself on its own transport dispatch — `handle_cast({:transport_message, …})` runs `MessageHandler.handle_message/3` in the Coordinator process, whose lane allocation synchronously `GenServer.call`s `Coordinator.reserve_slot/1`: a self-call EXIT that kills the Coordinator mid-coordination.** Suspected seams: `lib/cybernetic/vsm/system2/coordinator.ex:87-114` (in-process dispatch) × `lib/cybernetic/vsm/system2/message_handler.ex:251-256` (reserve_slot call) × `coordinator.ex:37`.
4. **(Test-side only) Test-gate and expectation hygiene: the three RouterTest `select_chain/2` expectations have disagreed with the shipped chains since the initial commit, and System1.MessageHandlerTest's `:integration` tag is inert under the Q-17 named-gate system (its full-tree dependency should carry `:requires_vsm_supervisor`).** No lib change implied; proposed so the repairs enter under the same governance as item 1's test work.

## Which names the project can honestly stop calling "baseline"

- **All 11 TEST DEFECT names** — they measure broken tests, not broken product. Carrying them as "baseline" prices them as accepted code debt; they are a test-repair list (items 1 and 4 above).
- **All 4 ENVIRONMENT names** — they are baseline only relative to this VM's wildcard resolver and minimal test tree. On a normally provisioned runner (real DNS, full tree) they should pass; they belong behind the Q-17 environment gates, not in a failure constant.
- **The 8 REAL DEFECT names are the only true baseline** — known-broken product behaviour — and they are really **3 seams**, not 8 failures. Once items 1–3 are ruled and built, the honest baseline for this suite is zero names plus the documented flake families (VSMPathTest rotation, PolicyArtifactsTest seed race, and the other load flakes on record).
