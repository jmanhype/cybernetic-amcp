# Slate Line 18 — Q-27 CI Read (Q-41 / `amcp-qet8`)

**Read:** 2026-12-02 (logs read via the `gh` CLI, logged in as `jmanhype`).
**Repo:** `jmanhype/cybernetic-amcp`. **Commit:** `2a5e070dacbdf9a2addf4d2cad3363deafd2ee0c` — "merge: fix/q27-breaker-throw-seam — breaker throw seam + stray-message catch-all (Q-27)", pushed 2026-12-01.
**Access note:** the `gh` CLI session worked on the first try for every call in this read (run views, `--log-failed`, per-job log, run lists). The 2026-12-01 401 on the PAT named 'muse' was a different route and did **not** block this read.

## Headline verdict

**Q-27's merge introduced none of the CI redness. Every failure in both runs is inherited, byte-for-byte in kind, from the pre-merge main.**

The first parent of `2a5e070` is `638441d70879864397e06a576aa3f7b9ce43fc39` ("merge: fix/q24-rate-limiter-medium — RateLimiter :medium clause (Q-24)", 2026-11-30). That commit's own two runs — CI `46446558064` and CI/CD Pipeline `46446558713` — **both failed**, with the *same* failing jobs, the *same* three failing test names, the *same* 47 unformatted files, and the *same* credo counts (292 → 397). Nothing about the failure signature changed across the Q-27 merge.

Second finding, equally important: **CI did not fail on the locally-accounted baseline names at all.** Neither workflow ever ran the full local suite. Run …100 died at its formatting gate before any test executed; run …105 ran a core subset (passed) and then a live-broker transport suite whose 3 failing names appear in **no** local failures file (`failures-baseline-23.txt`, `failures-q27-merge.txt`, `failures-baseline-28.txt`, `failures-merged-main.txt` — grepped, zero hits). CI's environment differs from this VM's exactly as expected: CI provides a RabbitMQ 3.13 service container (and the transport step runs with `AMQP_HOST=localhost`); this VM has no live broker, so these names were never part of local accounting in either direction — they are neither "baseline names CI confirmed" nor "new product failures Q-27 caused". They are a pre-existing, environment-specific live-broker failure family that only CI exercises.

---

## Run 46679260100 — CI/CD Pipeline

Triggered via push, 2026-12-01. Overall: **failure**.

| Job | Verdict | Detail |
|---|---|---|
| Security Scan (ID 142755729363) | ✓ **passed** (38s) | — |
| Test Suite (ID 142755730155) | ✗ **failed** (43s) | Failed at the **Check formatting** step — the first gate in the job. `Run Credo`, `Check compilation`, `Run tests`, and the coverage steps were **skipped, never executed**. Exit code 1. |
| Notify Status | ✓ passed | — |
| Build Docker Image / Integration Tests / Deploy to Staging / Deploy to Production / Create Release | skipped | downstream of the failed Test Suite |

**So this run contains no test evidence at all.** Its "Test Suite FAILED" label is a formatting failure: `mix format --check-formatted` reported **47 unformatted files** (full verbatim list under Run …105 → format, below — the list in this run is the identical set of 47).

## Run 46679260105 — CI

Triggered via push, 2026-12-01. Overall: **failure** — all three jobs failed.

### Job `test` (ID 142755731220, 4m12s) — FAILED at "Run Transport Tests"

Steps: Compile ✓ · Run Core Tests ✓ · **Run Transport Tests ✗ (exit code 2)** · Run Goldrush Tests / Run System Probe skipped.

The transport step (`MIX_ENV=test AMQP_HOST=localhost mix cyb.test.io`) finished **"39 tests, 3 failures"**. The three failing tests, verbatim from the log:

1. `test headers normalized and delivered exactly-once (Cybernetic.Transport.AMQPFlowTest)` — `test/cybernetic/transport/amqp_flow_test.exs:61`
   > `Expected truthy, got false` — `code: assert Map.has_key?(msg, "_nonce") or (Map.has_key?(msg, "headers") and Map.has_key?(msg["headers"], "_nonce"))` (assertion at line 81)
2. `test message persistence and acknowledgment (Cybernetic.Transport.AMQPFlowTest)` — `test/cybernetic/transport/amqp_flow_test.exs:179`
   > `** (exit) exited in: :gen_server.call(..., {:"queue.declare", 0, "cyb.test.flow.queue", ...}, 70000)` — `** (EXIT) shutdown: {:server_initiated_close, 404, "NOT_FOUND - no queue 'cyb.test.flow.queue' in vhost '/'"}` — on `{:ok, %{message_count: count}} = AMQP.Queue.declare(chan, @test_queue, passive: true)` (line 210)
3. `test message routing through topic exchange (Cybernetic.Transport.AMQPFlowTest)` — `test/cybernetic/transport/amqp_flow_test.exs:129`
   > `** (exit) exited in: :gen_server.call(..., {:"queue.purge", 0, "cyb.test.flow.queue", false}, 70000)` — `** (EXIT) no process: the process is not alive …` — raised in `__ex_unit_setup_0` (line 57)

Plus the knock-on, verbatim: `Cybernetic.Transport.AMQPFlowTest: failure on setup_all callback, all tests have been invalidated` (`queue.delete` on the same queue, `on_exit` at line 43). The shape is a queue-lifecycle collapse against the live broker — the queue the earlier tests expect is gone — not three independent product defects.

**Baseline comparison:** none of these three names is in `failures-baseline-23.txt` (23 names) or `failures-q27-merge.txt` (25 names), nor in any other local `failures-*.txt`. They were also **not** "missed by local accounting" in the sense the slate feared: the local runs never had a live broker to run them against (closing-slate line 17's standing boundary). And they are **not new**: the parent commit's CI run `46446558064` failed this same step with the **same three names at the same file lines** (annotations: `amqp_flow_test.exs#61`, `#129`, `#179`).

### Job `credo` (ID 142755731725, 2m31s) — FAILED at "Credo Ratchet Check"

The job runs `./scripts/credo_ratchet.sh`, which counts `mix credo --strict --format=json` issues and compares against `.credo_baseline`. The complete failure output, verbatim:

```
Running Credo analysis...
Baseline: 292 issues
Current:  397 issues

FAIL: Credo issues increased from 292 to 397
New issues introduced. Fix them before committing.

Run 'mix credo --strict' to see all issues.
```
(exit code 1)

**The exact individual offences are not in the CI log — by construction.** The ratchet script pipes credo's JSON through `jq '.issues | length'` and discards everything except the count; no file, rule, or offence line was ever printed or uploaded. Anyone who wants the 397 enumerated must run `mix credo --strict` on the tree locally; that is a new action, not part of this read, and it was not done here.

**Introduced vs inherited:** inherited, provably. The parent commit's credo job (run `46446558064`) printed the identical lines — `Baseline: 292 issues / Current: 397 issues / FAIL: Credo issues increased from 292 to 397`. The count did not move across the Q-27 merge. This is pre-existing style debt measured against a stale baseline file (`.credo_baseline` at `2a5e070` reads "Current as of 2025-12-20: 292"), not debt Q-27 added. (Q-27's diff is 5 files, +280/−3; none of its files is implicated by anything in either log.)

### Job `format` (ID 142755731962, 12s) — FAILED at "Check formatting"

`mix format --check-formatted` (exit code 1) — **"The following files are not formatted:" — 47 files, verbatim:**

```
lib/cybernetic/edge/gateway/lifecycle_page.ex
lib/cybernetic/content/connectors/sync_support.ex
lib/cybernetic/edge/gateway/endpoint.ex
lib/cybernetic/schemas/content/ingest_result.ex
lib/cybernetic/edge/gateway/views/layout_view.ex
lib/cybernetic/storage/blob_registry.ex
lib/cybernetic/vsm/system4/providers/req_llm_provider.ex
lib/cybernetic/edge/gateway/controllers/health_controller.ex
lib/cybernetic/content/connectors/ghost.ex
lib/cybernetic/content/connectors/strapi.ex
lib/mix/tasks/cyb.doctor.ex
test/cybernetic/archeology/mock_publisher_test.exs
lib/cybernetic/schemas/capability/manifest.ex
lib/cybernetic/archeology/mock_publisher.ex
lib/cybernetic/archeology/analyzer.ex
lib/cybernetic/edge/gateway/controllers/telegram_controller.ex
lib/cybernetic/content/pipeline/ingest.ex
lib/mix/tasks/cyb.overlay.ex
lib/mix/tasks/cyb.trace.ex
lib/cybernetic/edge/gateway/controllers/events_controller.ex
lib/cybernetic/content/pipeline/runner.ex
lib/cybernetic/archeology/tracer.ex
lib/cybernetic/content/connectors/drupal.ex
test/cybernetic/content/pipeline/ingest_oban_test.exs
lib/cybernetic/edge/gateway/plugs/tenant_isolation.ex
lib/cybernetic/content/connectors/google_drive.ex
lib/cybernetic/edge/gateway/router.ex
lib/cybernetic/vsm/system1/agents/telegram_agent.ex
lib/cybernetic/archeology/catalog.ex
lib/cybernetic/vsm/system4/llm/pipeline/steps/router.ex
lib/cybernetic/schemas/content/semantic_container.ex
lib/cybernetic/edge/gateway/home_live.ex
lib/cybernetic/archeology/orphans.ex
test/cybernetic/integrations/oh_my_opencode/vsm_bridge_test.exs
lib/mix/tasks/cyb.evolve.ex
test/cybernetic/integrations/oh_my_opencode/context_graph_test.exs
test/cybernetic/edge/gateway/sse_tenant_isolation_test.exs
lib/cybernetic/vsm/system4/llm/pipeline/steps/prompt_template.ex
test/cybernetic/archeology/dynamic_collector_test.exs
lib/cybernetic/edge/gateway/plugs/oidc.ex
lib/cybernetic/archeology/entry_points.ex
test/cybernetic/archeology/overlay_test.exs
test/cybernetic/content/delta_sync_test.exs
lib/cybernetic/content/connectors/contentful.ex
lib/cybernetic/security/sessions.ex
lib/cybernetic/content/connectors/sanity.ex
lib/cybernetic/archeology/overlay.ex
```

**Introduced vs inherited:** inherited. The parent commit's format failure (runs `46446558064` / `46446558713`) lists the **same set of 47 files** (order differs, set identical — diffed). **None** of the five files Q-27 changed is on the list; Q-27's changed files were:

```
lib/cybernetic/core/resilience/adaptive_circuit_breaker.ex
lib/cybernetic/vsm/system4/llm_provider.ex
test/cybernetic/core/resilience/adaptive_circuit_breaker_test.exs
test/cybernetic/vsm/system4/service_network_error_test.exs
test/integration/s4_multi_provider_test.exs
```

---

## Parent-commit comparison (the introduced-vs-inherited test)

| | Parent `638441d` (Q-24 merge, 2026-11-30) | `2a5e070` (Q-27 merge, 2026-12-01) |
|---|---|---|
| CI/CD Pipeline | run `46446558713` — **failure** (Test Suite died at Check formatting; Security Scan passed) | run `46679260100` — **failure**, identical shape |
| CI | run `46446558064` — **failure** (test ✗ Transport, credo ✗, format ✗) | run `46679260105` — **failure**, identical shape |
| Transport failures | same 3 `AMQPFlowTest` names, same lines | same 3 names, same lines |
| Credo | 292 → **397** | 292 → **397** |
| Unformatted files | **47** (same set) | **47** (same set) |

CI was already red on every one of these gates before Q-27 merged. (For context, the run list shows the same two workflows failing on the merges before and after as well — this redness is the standing state of these gates, not an event.)

## Answer to the standing question

1. **Did CI fail on exactly the locally-accounted baseline names?** No — it never got the chance. Run …100 ran zero tests (format gate first). Run …105's only test failures are the 3 live-broker `AMQPFlowTest` names, which are in no local baseline file because local runs have no broker. The 23 baseline names were neither confirmed nor contradicted by these runs.
2. **Are the credo/format failures Q-27-introduced?** No. Both are pre-existing style debt, identical in count (credo 397 vs a stale 292 baseline) and in file set (47) on the pre-merge parent commit. Q-27 contributed nothing to either.
3. **Did Q-27's merge introduce any CI redness?** No. Every red gate at `2a5e070` was already red, in the same way, at `638441d`.

**Limits of this read:** the credo offence-level detail does not exist in CI output (the ratchet discards it) — only the 292→397 count is evidenced. No CI was re-run and no code was changed for this read.
