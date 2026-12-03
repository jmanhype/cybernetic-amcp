# Backlog Phase Design — The #86 P1/P2 Backlog (Q-14–Q-17)

**Numbering, stated once:** this is the **backlog phase** — it has no cluster number and no place in the original build order. Its charter is the four checkboxes Issue #86 still carries open, seeded into the governed queue 2026-11-29 as Q-14 (`amcp-9e6s`), Q-15 (`amcp-o10z`), Q-16 (`amcp-u2dq`), Q-17 (`amcp-u2nw`). The remediation (Phases 0–5), the mop-up, and the ruled slate are complete; this phase exists because #86's deployment, security, resilience, and test-integrity items were never scoped by any phase, and the closing audit verified the two it re-checked (C21, C22) still present at `07d0c17`.

**Repo:** jmanhype/cybernetic-amcp @ `7a26d98` (tree `8609a626`, verified in the `amcp-merge` worktree before census — the shared clone's checkout was not used)
**Date:** 2026-11-30 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Charter:** Issue #86 P1 item "#78 deployment fixes" + P2 items "AuthManager hardening", "Give alerts a sink", "Fix weak tests" (fetched fresh from GitHub 2026-11-30; the four open checkboxes are exactly these). Every item below was re-verified against the code at `7a26d98` for this design. **Headline: no item is already closed — but two charges are wider than their #86 text (Q-16's multi-provider alert path is dead code, not just sinkless; Q-17's weak-test census finds more instances than the charge names), and one charge is narrower (Q-14 is four concrete fixes, not #78's full deployment spec — see §0.5).**

---

## 0. What is actually there at `7a26d98` (the ground this design stands on)

### 0.1 Q-14 — Deployment: all four charged defects verified present, word for word

The #86 charge names four defects. All four are still there:

1. **Postgres image is not the pgvector pg17 #78 claims.** `docker/docker-compose.yml:25` runs `pgvector/pgvector:pg16`. (The pgvector extension itself is created by migration `priv/repo/migrations/20251217000008_enable_pgvector.exs`, not by `docker/postgres/init.sql`, which creates only `uuid-ossp`/`pgcrypto` — so the image tag governs the bundled pgvector version and the Postgres major, nothing else.)
2. **The docker `.env.example` cannot boot production.** `docker/.env.example` — the file that sits beside the compose files a deployer actually uses — omits `JWT_SECRET` and `PASSWORD_SALT` entirely, ships `SECRET_KEY_BASE=` empty, and `CYBERNETIC_HMAC_SECRET=<redacted> Production boot validation (`lib/cybernetic/application.ex`, `validate_production_secrets`-path, ~:319-380) refuses to start unless `JWT_SECRET` is ≥ 32 characters and `PASSWORD_SALT` ≥ 16 in prod. A deployment configured by copying `docker/.env.example` fails its own validation. The **root** `.env.example` does carry both variables with generation guidance — so the tree has two divergent examples, and the wrong one is the one positioned for deployment.
3. **The README points at a compose path that does not exist.** `README.md:51` instructs `docker-compose -f config/docker/docker-compose.yml up -d`; there is no `config/docker/` directory. The real file is `docker/docker-compose.yml`. The `Makefile` `up` target (~:64-65) runs bare `docker-compose up -d` in the repo root, where no compose file exists either.
4. **Redis requires a password its health check doesn't use.** `docker/docker-compose.yml:49` starts Redis with `--requirepass ${REDIS_PASSWORD:-[REDACTED — Q-40 scrubbed default]}`; the healthcheck (:54-59) is `redis-cli ping` with no `-a` flag — against a password-protected server that returns `NOAUTH`, so the service never reports healthy and anything `depends_on: condition: service_healthy` never starts. The prod override (`docker-compose.prod.yml:62`) makes the password mandatory but does not repair the healthcheck. The base file's `:-[REDACTED — Q-40 scrubbed default]` default is a second, quieter defect in the same lines: the base compose silently runs with a known password when the variable is unset.

What is **not** defective: `docker/Dockerfile` builds `elixir:1.18.3-otp-26-alpine`, matching `mix.exs` (`~> 1.18`); the prod override's `${VAR:?required}` discipline for `POSTGRES_PASSWORD`/`REDIS_PASSWORD`/`RABBITMQ_PASSWORD`/`RELEASE_COOKIE` is the right shape and the base file should match it.

### 0.2 Q-15 — AuthManager: all four C21 sub-charges verified present; the flake families are a different thing

`lib/cybernetic/security/auth_manager.ex` (646 lines) at `7a26d98`:

1. **Timing leak — present.** `verify_credentials/3` (:495-507): an unknown username returns `{:error, :user_not_found}` immediately; a known username pays a full Argon2 verification (`Passwords.verify/2`, `passwords.ex:31-34` — real Argon2, t_cost 3 / m_cost 16). Response bodies do **not** leak: both reasons collapse to `{:error, :invalid_credentials}` at the reply (:275). The leak is purely timing — response time enumerates valid usernames. The standard countermeasure already exists in the dependency: `Argon2.no_user_verify/0` is called **nowhere** in `lib/` (grep-verified).
2. **Lockout is in-memory only — present.** Failed attempts live in the GenServer's own state map (`failed_attempts`, init :99-100; `track_failed_attempt/2` :565-571; threshold 5 per 300 s window, :44-45). A restart zeroes every lockout; each node counts independently. Adjacent debris: `handle_info(:cleanup_sessions)` blanket-resets a `rate_limits` state field (:452) that nothing ever populates.
3. **Audit integration disabled — present, literally.** :251: `# Audit log (disabled for now)` above a `Logger.info`. The file contains zero references to `Cybernetic.Audit`. Login success, login failure, rate-limit trips, and authorization denials emit `:telemetry` events and log lines only — none reach the Phase 1 hash-chained audit log (`Cybernetic.Audit.Log.record/2`, `audit/log.ex:97`), which 47 other call sites use. The moduledoc still advertises "Audit logging integration" (:10).
4. **Plaintext env passwords hashed at startup — present.** `get_configured_users/0` (:604-645) parses `CYBERNETIC_USER_<NAME>=<plaintext password>:<role,...>` from the environment and hashes at boot. The plaintext sits in the process environment (visible via `/proc/<pid>/environ`, container inspect, crash dumps) for the life of the deployment.

**Census extras — real, adjacent, and NOT in the charge** (priced as options in §2, not silently folded in):

- **Sessions and refresh tokens are ETS-only** (`lib/cybernetic/security/sessions.ex:45-47`, three ETS tables). Every restart invalidates all sessions — the code already half-acknowledges this (:310-311: HS256 tokens "don't survive restart"). Refresh tokens are stored as plaintext ETS keys.
- **Refresh mints a viewer for a dead user.** `handle_call({:refresh_token, …})` (:330-336): if the refresh token's `user_id` is absent from `users_by_id`, it synthesizes `%{roles: [:viewer]}` and issues a fresh session — a refresh token that outlives its user definition still authenticates, at viewer grade.
- **The flake distinction, stated plainly:** `AuthManagerTest` (23 tests) and `AuthConcurrencyTest` sit in the 27-name environment-baseline failure list as documented load flakes (process-start/ETS races under full-suite load; both pass in isolation — the Phase 4/5 pattern). **No test asserts anything about timing, lockout persistence, or audit emission** — the four charged defects are *untested*, not *test-flaky*. Conflating the two would mis-scope this item in both directions.

### 0.3 Q-16 — Alerts: the sink is missing, and half the alerting brain is dead code

`lib/cybernetic/core/resilience/circuit_breaker_alerts.ex` (339 lines) at `7a26d98`:

1. **No sink — present, as charged.** The module is booted (`application.ex:389`) and exposes `register_alert_handler/1` (:36-38). **Zero production callers register a handler** (grep-verified over `lib/`). The only handler that ever runs is `default_alert_handler/2` (:309-331): a `Logger` call by severity plus a re-emitted telemetry event `[:cybernetic, :alerts, :circuit_breaker]` — which nothing in `lib/` consumes. No webhook, Slack, PagerDuty, Telegram, audit-log, or PubSub handler exists. Alerts terminate in the log file.
2. **Wider than charged: the multi-provider path can never fire.** The module's correlated-failure logic (`process_health_update/1` — "2+ breakers critical ⇒ critical alert", recovery notices) consumes telemetry event `[:cybernetic, :health, :circuit_breakers]`. **Nothing in `lib/` emits that event** (grep-verified; the only other reference is `telemetry/prometheus.ex:140-152`, which defines metrics *expecting* it). The single-breaker path is wired — `AdaptiveCircuitBreaker` emits `[:cyb, :circuit_breaker, :opened]` (`adaptive_circuit_breaker.ex:515`) — so one breaker opening logs an alert; the "the fleet is degrading" alert, the one that pages humans, is dead code.
3. **Half-open-early — present, mechanism named.** `transition_to_open/1` schedules `:attempt_recovery` at `calculate_backoff/2` — exponential, `timeout_ms × 2^(failures−1)`, capped 300 s, ±10% jitter (the jitter alone can fire up to 10% early). But the call path ignores the schedule: in `handle_call({:call, fun})` (:122-146), any call arriving while `:open` half-opens the breaker as soon as `should_attempt_recovery?/1` (:360-369) sees `elapsed >= timeout_ms` — the *base* timeout, not the backoff. Under traffic, the backoff is decorative: the breaker probes at `timeout_ms` no matter how many consecutive failures pushed the nominal backoff to minutes.

**Attach points that already exist** (the design spends no new infrastructure): `Cybernetic.Audit.Log.record/2` (durable, hash-chained); a generic HTTP POST through the stack's existing HTTP client; the Telegram app's `send_message` (`lib/cybernetic/apps/telegram/client.ex:36`) with its dispatcher worker; `Phoenix.PubSub` (`Cybernetic.PubSub`, booted at `application.ex:152`). The queue entry for Q-16 records that **Jay picks the sink when scoped** — §3 recommends, Jay rules.

### 0.4 Q-17 — Weak tests: the named list (charge instances verified, plus siblings the hunt found)

The #86 charge names three shapes. The census verified each and hunted the siblings. **This list is the item** — a test-integrity phase scoped to anything vaguer would drift.

- **T1 — Goldrush smoke tests assert nothing.** `test/cybernetic/core/goldrush/smoke_test.exs:59, 83, 121`: three tests ending in `assert true` ("the test passes if no errors occur during processing"). Charged verbatim; still present.
- **T2 — Overlay task tests, same shape.** `test/mix/tasks/cyb_overlay_test.exs:83, 103, 111`: three tests whose only assertion is `assert true` after running the mix task. Not in the charge text; same defect.
- **T3 — A test that passes on both branches.** `test/cybernetic/core/security/nonce_bloom_ttl_test.exs:65-76`: the success branch asserts `true`; the failure branch asserts the reason is one of two expected atoms. The test certifies nothing about which branch ran — in an environment where validation always fails, it passes forever without the success path ever executing.
- **T4 — The zero-assertion skip pattern: 37 tests in 4 files.** `test/cybernetic/vsm/system2/coordinator_test.exs` (7 tests, 7 skip-guards), `coordinator_priority_test.exs` (3/3), `starvation_test.exs` (3/3), `test/cybernetic/vsm/system3/control_supervisor_test.exs` (24/24). Pattern: `setup` returns `{:ok, skip: true}` when `Process.whereis/1` finds no process; every test body is `if Map.get(context, :skip), do: :ok, else: <real assertions>`. Charged verbatim ("suites pass with zero assertions when their processes are absent"). In today's test environment the application usually starts these processes, so the tests do run — the defect is that any boot change silently converts 37 tests into passes, and nothing would notice.
- **T5 — Pipeline golden tests are permanently skipped.** `test/cybernetic/vsm/system4/llm/pipeline_golden_test.exs`: `@moduletag :skip_if_no_api_keys` at the top, and hard `@tag :skip` on all four parity tests (:66, :95, :115, :143). Even with API keys present, the `@tag :skip`s keep them off. Charged verbatim ("the pipeline golden tests are skipped"); still present.
- **T6 — AMQP flow tests: the availability gate is dead code.** `test/cybernetic/transport/amqp_flow_test.exs:5-6` stacks `@moduletag :amqp_required` and `@moduletag :skip`; the unconditional `:skip` means the file never runs, so its own `setup_all` broker-availability check (:21) — the honest gating shape — never executes. On a machine *with* a broker, these tests still don't run.
- **T7 — Missing dedicated test files, two families.** (a) **CMS connectors:** seven connector modules (`lib/cybernetic/content/connectors/{contentful,drupal,ghost,google_drive,sanity,strapi,wordpress}.ex`) have no per-connector test files; the only coverage is `test/cybernetic/content/connector_registry_test.exs` (registry behaviour, not connector behaviour). Charged verbatim. (b) **Circuit breakers:** `AdaptiveCircuitBreaker` and `CircuitBreakerAlerts` have **no test files at all** — the only breaker test in the tree is the gateway plug's (`test/cybernetic/edge/gateway/circuit_breaker_plug_test.exs`). Not in the charge text; now load-bearing, because Q-16 cannot be built honestly without breaker tests (see §5 branch order).
- **T8 — The type-only pattern beyond the named instances: uncounted, method specified.** The mop-up's sibling hunt (its T-analogue) found `database_tool_test.exs` certifying fabricated values by type; that instance was fixed by the mop-up itself. A grep for `assert is_map` / `assert is_list` at `7a26d98` hits 12+ test files, but presence is not proof — many such assertions accompany value assertions. This census does **not** claim a count it did not execute. §4 commissions the count as an in-branch mechanical scan with a stated method, and the branch's bar is written against whatever the scan finds.

**What Q-17 is not:** the suite's 27-name environment baseline (documented load flakes on a brokerless, shared VM) is not weakness of assertion — it is environment. This item is about tests that cannot fail when the behaviour breaks, not tests that fail when the machine is loaded. The baseline is out of scope (§6).

### 0.5 Where this census differs from the charges (stated, per instructions)

1. **Q-14 is narrower than #78.** Issue #78's full text asks for a from-scratch deployment story (root `compose.yaml`, root `Dockerfile`, nginx, MinIO, `setup.sh`, `backup.sh`, `docs/deployment.md`). Much of that world already exists in `docker/` in different shapes. #86 — the governing charter — charged only the four defects in §0.1. This design scopes the four fixes plus the two same-lines riders (the `:-[REDACTED — Q-40 scrubbed default]` default, the Makefile path). **#78's greenfield spec is not silently adopted**; if Jay wants it, it is a separate ruling (§6).
2. **Q-16 is wider than charged** (§0.3.2): the correlated-failure alert path has no event source. Fixing "the sink" alone would leave the fleet-degradation alert dead.
3. **Q-17 is wider than charged** (T2, T3, T6, T7b): the charge named three shapes; the hunt found seven concrete instances/classes. All are named with file/line above — nothing enters this phase as a vibe.
4. **Nothing is already closed.** Unlike the mop-up (where the design shrank two items), every charged defect in all four items re-verified present at `7a26d98`. Partial credit where due: Q-17's queue entry notes the arc already deleted 41 stub-certifying tests with their stubs and grew the suite 1,144 → 1,281 — the remaining list above is what survives that.

---

## 1. Design decisions — Q-14 deployment (B1–B3)

**B1 — One env example, at the deployment root.**
*Recommended:* `docker/.env.example` becomes the single deployment example: add `JWT_SECRET` and `PASSWORD_SALT` (with generation commands in comments, mirroring the root file's guidance), give `SECRET_KEY_BASE` a generation instruction instead of an empty value, and replace the HMAC placeholder with the same treatment. The root `.env.example` stays for local `mix` development but gains a header line pointing deployers at `docker/.env.example` (and vice versa) — the divergence becomes a signpost instead of a trap.
*Alternative:* delete the root file and keep only docker's — rejected: local non-docker development (this VM's whole workflow) reads the root file.

**B2 — pg17, healthcheck with auth, no silent password default.**
*Recommended:* bump the image to `pgvector/pgvector:pg17` (the version #78 claims and the roadmap repeats); fix the Redis healthcheck to authenticate (`redis-cli -a "$REDIS_PASSWORD" ping` in `CMD-SHELL` form, with the password read from the container's own environment); drop `:-[REDACTED — Q-40 scrubbed default]` from the base compose so `REDIS_PASSWORD` is `${REDIS_PASSWORD:?...}` everywhere, matching the prod override's existing discipline for the other secrets.
*Alternative:* stay on pg16 and correct the claim in #78/#86 instead — legitimate if Jay prefers not to move the database major in a hardening phase; the dishonesty is the mismatch, and either side can move. The design recommends moving the image (nothing in the tree pins pg16 behaviour; migrations are version-agnostic), but this is a genuine two-answer call, flagged for Jay.

**B3 — README and Makefile point at the real compose file.**
*Recommended:* README setup uses `docker compose -f docker/docker-compose.yml up -d` (and the modern `docker compose` spacing); the Makefile gains a `COMPOSE_FILE := docker/docker-compose.yml` variable its service targets use. No new files, no moved files.
*Alternative:* add a root-level `compose.yaml` that `include:`s the docker one — one more file to keep honest; rejected as machinery for a path problem.

## 2. Design decisions — Q-15 AuthManager (B4–B7)

**B4 — Constant-work credential verification.**
*Recommended:* in `verify_credentials/3`, the unknown-user branch performs `Argon2.no_user_verify/0` before returning, so both branches pay the same Argon2 cost. The internal reason atoms stay distinct for telemetry; the external reply already collapses them.
*Alternative:* verify against a precomputed dummy hash via `Passwords.verify/2` — equivalent cost, but `no_user_verify/0` is the library's purpose-built primitive and keeps the pepper handling identical by construction. Rejected as the second-best spelling of the same fix.

**B5 — Lockout state leaves the GenServer's memory: ETS with an owner, or the audit-grade store.**
*Recommended:* move `failed_attempts` into a dedicated ETS table owned by AuthManager (created in `init/1`, same lifecycle as the Sessions tables), keyed by username with the timestamp list as today. This survives AuthManager restarts (ETS owned by a small dedicated holder process under the Security supervisor — or, simpler and within OTP norms here, created by the supervisor-owned `Sessions`-style initializer the codebase already uses) and keeps the 5-per-300 s semantics byte-identical. Cross-node persistence (Repo-backed) is the alternative; rejected for this phase: the deployment is single-node in every compose file in the tree, and a Repo table for lockouts buys multi-node semantics nothing else in the auth layer has (sessions are ETS too). The phase names the limit honestly: lockout survives process restart, not node loss — the same durability class as sessions.
*Also in B5:* delete the dead `rate_limits` field and its blanket reset.

**B6 — Audit integration: record the four security events.**
*Recommended:* `Cybernetic.Audit.Log.record/2` calls for `:login_succeeded`, `:login_failed`, `:rate_limited` (lockout trip), and `:authorization_denied`, with payloads in the established shape (actor, subject, reason atoms — never passwords, never token material). Fire-and-forget as `record/2` already is (cast); an audit-log outage must not block authentication — the same posture as every other call site. The `# Audit log (disabled for now)` comment and the moduledoc line become true or go.
*Alternative:* route through telemetry with an audit-attaching handler — indirection the codebase doesn't use anywhere else; every other subsystem calls `record/2` directly. Rejected.

**B7 — Env users: accept pre-hashed credentials, keep plaintext with a warning shot.**
*Recommended:* `get_configured_users/0` accepts a second format, `CYBERNETIC_USER_<NAME>_HASH=<argon2 hash>:<roles>`, preferred when present; the plaintext format keeps working (dev ergonomics, this VM's own test flow) but logs a startup warning naming the exposure when a plaintext-format user is loaded in `:prod`. Compose examples (§1) switch to the hash form with a `mix` one-liner for generating the hash.
*Alternative:* remove the plaintext format outright — the honest-maximal option; rejected as the recommendation because it breaks every existing deployment's env file in a hardening phase, but flagged: if Jay rules removal, the branch gets simpler, not harder. Genuine two-answer call.
*Out of B7's scope (named, not folded in):* the §0.2 census extras — ETS-only sessions and the refresh-mints-viewer fallback. The refresh fallback is a one-clause fix (unknown user ⇒ `{:error, :invalid_refresh_token}`) and §5 prices it as a rider on this branch **only if Jay adopts it**; session persistence is a design problem of its own and is out (§6).

## 3. Design decisions — Q-16 alert sink (B8–B10)

**B8 — Two built-in handlers, registered at boot, config-gated: audit log + generic webhook.**
*Recommended:* (a) an **audit handler** — every alert (all severities) is `Audit.Log.record(:circuit_breaker_alert, …)`-ed: durable, hash-chained, already the system's memory; registered unconditionally. (b) a **webhook handler** — POSTs the alert as JSON to a configured URL (`ALERT_WEBHOOK_URL`; optional `ALERT_WEBHOOK_MIN_SEVERITY`, default `:warning`), registered only when the URL is set; delivery failures log and drop (an alerting path must never crash or block the alerter; the audit handler is the durability floor). Both are plain functions matching the existing `register_alert_handler/1` contract — no new framework, no new process.
*Alternatives:* Telegram (exists in-tree; couples operational alerting to a chat bot's token and chat-id configuration — a fine *additional* handler later, a poor *only* sink); Slack/PagerDuty-specific handlers (vendor-shaped; the generic webhook reaches both via their incoming-webhook endpoints). The queue records the sink choice as Jay's — B8 is the recommendation, and the webhook leg is the strippable part if Jay picks otherwise.

**B9 — Give the health path its missing emitter.**
*Recommended:* `Cybernetic.Health.Monitor` (or the Collector — implementer's pick at build time, named in the branch) emits `[:cybernetic, :health, :circuit_breakers]` with the exact measurement/metadata keys `process_health_update/1` and `prometheus.ex` already expect (`critical_count`, `degraded_count`, `total_count`, `overall_status`, `individual_status`) whenever it computes breaker health. No consumer changes: both consumers were written against this event; the phase supplies the missing producer.
*Alternative:* delete `process_health_update/1` and the Prometheus metric definitions as dead code — honest, but throws away the correlated-failure alert, which is the alert that matters most. Rejected.

**B10 — Half-open discipline: one clock, the backoff clock.**
*Recommended:* the call path's `should_attempt_recovery?/1` check uses the same deadline the recovery timer was scheduled with: store the recovery deadline (monotonic) at `transition_to_open/1` and gate both the timer and call-path probing on it. Jitter is computed once, at scheduling, so both paths share the identical instant. Semantics preserved: first call after the deadline probes (the `transition_ref` claim machinery is untouched); calls before it get `:circuit_breaker_open`.
*Alternative:* remove call-path probing entirely and let only the timer half-open — simpler, but changes recovery latency characteristics under load and discards a deliberate-looking design (the transition-claim machinery exists for the call path). Rejected.

## 4. Design decisions — Q-17 test integrity (B11–B13)

**B11 — The skip-guard pattern becomes fail-loud.**
*Recommended:* in T4's four files (and T6's AMQP file), `setup` no longer returns `{:ok, skip: true}`: if the process the suite tests is absent, the suite **starts it** (the Goldrush smoke test's setup already demonstrates the start-if-absent shape in-tree) or fails. The per-test `if Map.get(context, :skip)` wrappers are deleted, not re-pointed. For T6, drop `@moduletag :skip`, keep `:amqp_required`, and let the existing `setup_all` availability check do its job — the suite runs where a broker exists and skips *visibly, by name* where none does.
*Alternative:* convert the guards to `@tag :skip`-style ExUnit skips — still silent in a green run. Rejected: the defect is silence.

**B12 — Assertion repairs are per-instance, minimal, and named.**
*Recommended:* T1's three smoke tests assert the observable the setup already produces (algedonic `:pain`/`:pleasure` signals emitted — subscribe/assert-receive, or assert the plugin's emitted telemetry), or are renamed and re-scoped as crash-only smoke tests **excluded from the default suite** — implementer's evidence at build time decides which; a smoke test that stays must not masquerade as a behaviour test. T2's three tests assert on the overlay task's actual output (the JSON-decoding sibling test in the same file is the pattern). T3 is rewritten so the success branch is the assertion (arrange inputs that validate; the failure branch becomes its own test). T5's golden tests: remove the hard `@tag :skip`s; the `:skip_if_no_api_keys` moduletag stays as the only gate, so the tests run wherever keys exist.
*Alternative for T5:* delete the golden tests as abandoned — rejected as the recommendation (parity between the two LLM stacks is a live architectural claim; if Jay rules the claim dead, deletion follows the ruling, not convenience). Flagged as a two-answer call.

**B13 — New test files for the untested, and the T8 scan as a branch deliverable.**
*Recommended:* new dedicated test files: per-connector tests for the seven CMS connectors (T7a — against each connector's own contract, using the registry test's fixtures as the starting shape; HTTP through the codebase's existing test doubles, no live services), `adaptive_circuit_breaker_test.exs` and `circuit_breaker_alerts_test.exs` (T7b — state machine, backoff/deadline behaviour, handler dispatch, cooldown; these are also Q-16's branch bars, see §5). For T8: the branch lands a scripted sole-assertion scan (parse each test block; flag blocks whose assertions are exclusively type/shape checks — `is_map`/`is_list`/`is_binary`/`!= nil`/match-on-`{:ok, _}` with no value assertion) as a script under `scripts/` plus its findings list; every flagged block is either repaired or explicitly adjudicated in the branch report. The scan's count is a build-time fact, not a design-time claim.

---

## 5. Branch grouping and merge order

Grouped by blast radius, in the established style (branches off the then-current main, built in dedicated worktrees, merged one at a time on Jay's tap):

1. **`backlog/deployment-fixes`** (Q-14: B1–B3) — config/docs only; touches `docker/`, `README.md`, `Makefile`, `.env.example`. Zero code. Merges first: it is the only branch whose verification needs no build environment, and its env-example changes are referenced by B7's compose guidance.
2. **`backlog/auth-hardening`** (Q-15: B4–B7, plus the refresh-fallback rider **only if Jay adopts it**) — `lib/cybernetic/security/` + its tests. Blast radius: every authentication in the system; merges second, alone.
3. **`backlog/breaker-tests-first`** (Q-17 T7b only: B13's breaker test files) — new test files only, zero production code. Lands before the alert branch so Q-16's changes arrive to a suite that can catch them.
4. **`backlog/alert-sink`** (Q-16: B8–B10) — `circuit_breaker_alerts.ex`, `adaptive_circuit_breaker.ex`, the health emitter, boot registration. Depends on branch 3's tests existing.
5. **`backlog/test-integrity`** (Q-17 remainder: B11, B12, B13's connector tests + T8 scan) — test files and one script; zero production code. Merges last: it is the widest branch by file count and the least risky by content, and landing it last means its suite runs against the phase's final production tree.

Merge order rationale: risk ascends then resolves — config, then the security-critical code, then tests-for-what's-next, then resilience code, then the test sweep that re-verifies the whole tree the phase leaves behind.

## 6. Bars (per branch, in the established style)

**Branch 1 — deployment-fixes:**
(a) `grep` bar: `config/docker` appears nowhere in `README.md`/`Makefile`; `pg16` appears nowhere in `docker/`; `[REDACTED — Q-40 scrubbed default]` appears nowhere in `docker/` or either env example as a live default. (b) Static validation: `docker compose -f docker/docker-compose.yml config` parses with a filled-from-example env (this VM cannot run Docker — the bar is parse-level plus a line-by-line env cross-check: every `${VAR}` the compose files and prod boot validation require is present in `docker/.env.example`; the cross-check table is a branch deliverable). (c) The Redis healthcheck command, executed against a password-protected Redis where available (the VM's own Redis if present, else parse-level + the NOAUTH reasoning stated), returns `PONG`. (d) No other files change.

**Branch 2 — auth-hardening:**
(a) Timing bar: a test measures `authenticate/2` latency for unknown-user vs known-user-wrong-password over N attempts and asserts the unknown-user path performs Argon2 work (assert on `:timer.tc` of `verify_credentials` or an instrumented count of `Argon2.verify_pass`/`no_user_verify` invocations — the mechanism is the implementer's, the bar is that the test exists and passes). (b) Lockout bar: lock a user out, restart the AuthManager process (not the node), assert the lockout still holds. (c) Audit bar: successful login, failed login, lockout trip, and denied authorization each produce the corresponding `Audit.Log` entry, verifiable via the log's own read path, with no password/token material in any payload (grep the written lines). (d) Env-user bar: a `_HASH`-format user authenticates; a plaintext-format user in `:prod` boots with the warning logged. (e) Suite bar: full suite vs the 27-name environment baseline under the flake-control protocol; the auth test files pass in isolation repeatedly (they are baseline flake families — the branch must not add its name to that list).

**Branch 3 — breaker-tests-first:**
(a) The two new test files pass in isolation and in the full suite. (b) Mutation spot-check: the branch report demonstrates at least one test in each file failing against a deliberately broken behaviour (e.g. cooldown disabled, deadline ignored) — proof the tests can fail. (c) Zero production files change.

**Branch 4 — alert-sink:**
(a) Sink bar: with `ALERT_WEBHOOK_URL` pointed at a local capture endpoint, opening a breaker delivers one JSON POST with the alert payload within the cooldown rules, and a second opening inside the cooldown delivers none. (b) Audit bar: the same opening writes a `:circuit_breaker_alert` audit entry. (c) Emitter bar: a test drives the health path — two breakers critical ⇒ exactly one `:multiple_critical_providers` alert through the registered handlers (this bar fails on today's tree by construction: no emitter exists). (d) Deadline bar: with a long backoff configured, calls before the deadline return `:circuit_breaker_open` and the breaker stays `:open`; the first call after it probes. (e) Failure-isolation bar: a webhook endpoint that errors/times out leaves the alerter alive and the audit entry written. (f) Suite bar as branch 2(e).

**Branch 5 — test-integrity:**
(a) Silence bar: `grep` over `test/` finds zero `assert true`, zero `{:ok, skip: true}` setup returns, zero per-test `Map.get(context, :skip)` guards, zero hard `@tag :skip` outside environment-gated moduletags. (b) The 37 T4 tests run their real assertions in the standard suite (test count and assertion count both rise; the branch report shows before/after counts from the suite output). (c) T8 scan script runs and its findings list is fully adjudicated in the branch report (repaired or named-accepted per instance). (d) Connector test files exist for all seven connectors and pass. (e) Suite bar: total failure names ⊆ the 27-name environment baseline under the flake-control protocol — with the explicit expectation that this branch *reduces* ambient doubt, not the baseline count.

## 7. Out of scope (explicit)

- **#78's greenfield deployment spec** (root compose.yaml, nginx, MinIO, setup/backup scripts) — not charged by #86; needs its own ruling if wanted.
- **Session persistence** (Repo/DETS-backed sessions and refresh tokens) — named in §0.2 as a census extra; a design problem of its own.
- **The 27-name environment failure baseline** — load flakes on this VM, governed by the flake-control protocol; not a Q-17 target.
- **Telegram/Slack/PagerDuty-specific alert handlers** — B8's generic webhook reaches the vendors; vendor-shaped handlers are later additions, not this phase.
- **Multi-node lockout** — B5 is explicit: process-restart durability, the same class as sessions.
- **Q-09, Q-18, Q-19** — the queue's other open items (finding→draft-policy path, FR8.4 scope, residual phantoms) are not in this phase's charter.
- **Issue #86 closure itself** — the phase's merges earn the four checkboxes; ticking them is a receipts act at phase end, as with the P0 items, not a design act.

## 8. Decisions Jay rules on at approval

| # | Decision | Recommendation |
|---|---|---|
| B2 | Postgres: move the image to pg17, or correct the claim instead | Move the image |
| B7 | Plaintext env-user format: keep with prod warning, or remove outright | Keep + warning (removal is the simpler branch if ruled) |
| B7 rider | Refresh-token dead-user fallback: strike it in branch 2, or leave for its own item | Strike it (one clause, security-shaped) |
| B8 | The sink: audit + generic webhook, config-gated | Adopt (the queue records the pick as Jay's) |
| B12/T5 | Golden tests: un-skip behind the API-key gate, or delete as abandoned | Un-skip |

*Design ends. Companion acts done with it: comments on Q-14–Q-17 in the governed queue pointing at this document (states remain OPEN, per governance — an item leaves OPEN on a ruling or a receipt, and this design is neither until Jay approves it).*
