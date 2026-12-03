# Slate Line 5 / Q-36 Design — Router `check_budget/2` rescues errors but not exits: a dead RateLimiter kills the Router's caller

**Queue:** Q-36 (`amcp-lysr`), OPEN. Seeded from `CLOSING-SLATE.md` line 5 (ruled QUEUE by Jay 2026-12-02, "as recommended"); source finding at `Q28-DESIGN-V2.md:20` ("adjacent exposure, noted by WC and not in this item's scope"), restated in the Q-28 build report as found-but-unscoped.
**Repo:** jmanhype/cybernetic-amcp @ `65b5c2d` (current main; census read via `git show`/`git grep` at that commit from `~/workspace/amcp-merge` — no checkout switched, no branch created, no code changed).
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.

**Headline:** the defect is exactly as charged, and it is the smallest defect on the slate. `Router.check_budget/2` (router.ex:417-427) wraps its `RateLimiter.request_tokens/3` call in a function-level `rescue` whose stated purpose is *"Fallback if RateLimiter not available"* → `:ok`. But `request_tokens/3` is a `GenServer.call` (rate_limiter.ex:93, 5,000 ms timeout), and a call to a dead, hung, or mid-call-dying GenServer does not **raise** — it **exits** the caller. Elixir `rescue` cannot see an exit. So the one failure mode the fallback was written for is the one mode it cannot catch: the exit propagates out of `check_budget/2`, out of `try_provider/5`, out of `route/2`, and terminates whichever process called the Router — before any provider in the chain is attempted. The in-tree proof that the intended shape is known and settled: the parallel S4 Service path already implements this exact fix, with a comment saying it is *"matching the Router's fallback in check_budget/2"* (service.ex:302-323, §3). Q-36 is making the Router match its own documented intent, the way its sibling already does.

---

## 0. Census — `check_budget/2` and its call path at `65b5c2d`

### 0.1 The defect site, verbatim

```elixir
# lib/cybernetic/vsm/system4/router.ex:417-427
def check_budget(provider, episode) do
  # TODO: Integrate with S3 RateLimiter
  # For now, always allow
  case Cybernetic.VSM.System3.RateLimiter.request_tokens(:s4_llm, provider, episode.priority) do
    :ok -> :ok
    {:error, :rate_limited} -> {:error, :budget_exhausted}
  end
rescue
  # Fallback if RateLimiter not available
  _ -> :ok
end
```

Facts established from the code:

- `check_budget/2` is **public** (`def`, with a `@doc`) and has exactly one production caller: `try_provider/5` (router.ex:310-320), which runs it **before every provider leg** of every chain. A `:ok` proceeds to `do_try_provider/5`; `{:error, :budget_exhausted}` emits the budget-deny telemetry and converts to `{:error, :rate_limited}` (router.ex:316-318), which Q-28's classifier treats as `:fallback` — the chain advances.
- The callee: `RateLimiter.request_tokens(budget_key, resource_type, priority)` (rate_limiter.ex:79) delegates to `request_tokens(__MODULE__, …)` (rate_limiter.ex:91-94), whose body is a bare `GenServer.call(server, {:request_tokens, budget_key, resource_type, priority}, 5_000)`. It has **no `catch`** of its own (verified — the module's public API functions are all bare calls). The Router's call is therefore `GenServer.call(Cybernetic.VSM.System3.RateLimiter, {:request_tokens, :s4_llm, provider, priority}, 5_000)` in the Router caller's own process.
- The `rescue` is not dead code for everything: it does catch **raises** in the call expression — e.g. a `CaseClauseError` if `request_tokens` ever returned a shape other than `:ok` / `{:error, :rate_limited}` (the `case` has no catch-all), or an error raised inside the limiter's reply path. What it cannot catch is the exit family, which is the family's dominant failure mode (§1).
- Line-number note: the Q-28 design cited `check_budget` at router.ex:265. The Q-28 build (classifier, telemetry fixes) expanded the file; at `65b5c2d` the function sits at **417-427**. Same function, same body, same hole — the Q-28 build did not touch it, correctly, as it was out of that item's scope.

### 0.2 Why the existing test does not see it

`router_test.exs:80-87` has a `check_budget/2` describe whose single test comments *"Should pass or gracefully handle missing RateLimiter"* and asserts `result in [:ok, {:error, :budget_exhausted}]`. But the RateLimiter **is running** in the test tree — it is a child of the minimal test tree (application.ex:472, `{Cybernetic.VSM.System3.RateLimiter, []}`) — so the missing-limiter case the comment claims is never exercised. The test passes on the live-limiter path and would itself be killed by the exit if the limiter were actually absent. The graceful-handling claim is currently asserted, not earned — the same shape Q-26's census flagged in the Health tree.

## 1. Failure propagation — precisely

`GenServer.call/3` raises an **exit** in the calling process (it is not a link signal and not a raise; a non-trapping caller terminates with that exit reason). The three reachable exit shapes from this call:

| Trigger | Exit reason in the Router's caller | Latency before the exit |
|---|---|---|
| RateLimiter not running (never started, crashed and not yet restarted, stopped) | `{:noproc, {GenServer, :call, [Cybernetic.VSM.System3.RateLimiter, {:request_tokens, :s4_llm, provider, priority}, 5000]}}` | Immediate |
| RateLimiter alive but not answering (wedged, overloaded, suspended) | `{:timeout, {GenServer, :call, […same call term…], 5000}}` | 5,000 ms per leg attempted |
| RateLimiter dies mid-call | `{callee_termination_reason, {GenServer, :call, […same call term…]}}` | Immediate on death |

Propagation path, with no intervening `try`/`catch` anywhere on it (grep-verified over router.ex at `65b5c2d`): `check_budget/2` (rescue does not intercept) → `try_provider/5` (router.ex:310, no `try`) → `do_try_chain/4` (router.ex:148) → `try_chain/4` (router.ex:130) → `route/2` (router.ex:27, inside the OTEL `with_span` block, which does not catch exits) → **the caller's process terminates with the exit reason**. Consequences that follow from where the exit lands:

- **No provider is ever attempted.** The budget check is leg one's first step; the chain, the Q-28 classifier, the fallback telemetry, and chain exhaustion are all unreachable. A dead *budget* process takes down the whole S4 request path even when every provider is healthy — the budget check, an optimisation guard, becomes a single point of total failure.
- **No `{:error, _}` ever returns**, so none of the callers' error handling runs (§2) — no error telemetry, no controlled HTTP error, no fallback analysis.
- None of the three caller processes traps exits (grep-verified: no `trap_exit` in llm_bridge.ex, policy_intelligence.ex, or generate_controller.ex), so each terminates. Supervised GenServer callers are restarted by their supervisors with fresh state; the work in flight is lost either way.

## 2. Caller census — who calls the Router, and what the exit does to each

Exactly three production callers of `Router.route/2` in `lib/` (grep-established at `65b5c2d`, same census as Q28-DESIGN-V2 §0 — re-verified here; no captures or dynamic dispatch):

| Caller | Process kind | What the exit does today |
|---|---|---|
| `LLMBridge.handle_cast({:episode, …})` (llm_bridge.ex:40-58; `route` at :45) | GenServer (full tree, application.ex:234) | The LLMBridge **dies mid-cast**. The episode being analysed is lost; the `{:error, _}` arm (llm_bridge.ex:54-56, error telemetry) never runs; queued episodes wait out the supervisor restart. This is the production episode-traffic path — the highest-traffic victim. |
| `GenerateController.create/2` via `route_to_s4/1` (generate_controller.ex:130-132; `route` at :131) | Phoenix controller (HTTP request process) | The request process **dies abnormally**. The `with`/`else` error arms (generate_controller.ex:39-62) — including the controlled `{:error, reason}` → 500 JSON arm — are never reached; the client gets an abnormal request termination instead of the endpoint's own error shape. |
| `PolicyIntelligence.analyze_with_claude/3` (policy_intelligence.ex:259-276; `route` at :269) | GenServer `handle_call` internals (all four public analyses funnel here, policy_intelligence.ex:101-137) | PolicyIntelligence **dies mid-`handle_call`** — and because its death happens inside a `GenServer.call`, the exit **propagates a second time** into *its* caller, which never receives a reply. The server restarts with its in-memory policy/governance state reset to `init` defaults. Its own comment (policy_intelligence.ex:263-268) claims this route "gains fallback and budget enforcement" — today it also gains a kill channel from the budget process. |

Direct callers of `check_budget/2` itself: only `try_provider/5` in `lib/`, plus the one test noted in §0.2. The blast radius of the fix is therefore exactly the Router's budget seam; the blast radius of the *defect* is every S4 request.

## 3. Prior art in-repo — the fix shape already exists, twice over

- **The sibling on the parallel S4 path (the decisive precedent).** `Service.check_rate_limit/1` (service.ex:308-323) calls the **same** `RateLimiter.request_tokens(:s4_llm, …)` and wraps it in `try/catch`: `:exit, {:noproc, _}` → `:ok`, with a catch-all clause also returning `:ok`. Its comment (service.ex:302-307) states the policy in so many words: *"If the S3 limiter is not running, allow the request (matching the Router's fallback in check_budget/2)."* The Service path implemented the Router's documented fallback correctly; the Router itself never did. Q-36's fix is convergence on an in-tree, already-merged, already-tested shape — not a new invention.
- **The Q-26 pattern (the class precedent).** Q-26 closed this exact defect class across the Health tree by adding `catch :exit` at the call site and degrading to the site's documented fallback value, with the exit reason deciding the value where the reasons carry different facts (monitor.ex:377-404 at `65b5c2d`: noproc → the absent value, timeout → `:unhealthy`). Q-29/Service added the same lesson in the S4 tree (service.ex:85-126: `catch :exit, {:noproc, _}` → the honest absence return). Slate line 5's framing — "the one named survivor of the same class" — is verified accurate: this is the last named rescue-without-catch site on a live path where an exit producer is evidenced.
- **The documented fallback is `:ok`.** Both the Router's own rescue comment (*"Fallback if RateLimiter not available"* → `:ok`) and the Service comment above agree: when the limiter cannot be consulted, the budget check **allows** the request. The budget is a guard against overload, not a gate whose absence should fabricate a denial. Any fix that returned `{:error, :budget_exhausted}` on an exit would be inventing a budget decision the limiter never made — a counterfeit denial, and a behaviour change disguised as a crash fix (see Option B, §5).

## 4. Router audit — every `rescue`-without-`catch` site in the Router

Complete sweep of router.ex at `65b5c2d` (grep for `try`/`rescue`/`catch` over the whole file): exactly **two** `try` sites exist in the module.

| # | Site | Shape | Exit producer evidenced? | Disposition |
|---|---|---|---|---|
| 1 | `check_budget/2` (router.ex:417-427) | Function-level `rescue` only, no `catch` | **Yes** — `GenServer.call` to the RateLimiter (rate_limiter.ex:93): noproc / timeout / mid-call-death exits, §1 | **THE DEFECT.** In scope, fix per §5. |
| 2 | `do_try_provider/5` (router.ex:322-355; `try` at :332, `rescue` at :342-352) | `try/rescue` only, no `catch`, around `module.analyze_episode(episode, provider_opts)` | **No** — the legacy providers are in-process HTTPoison calls (no `GenServer.call` on the analysed path is evidenced), and no provider-exit failure is on any record. An exit *could* in principle escape a provider that internally called a dead process, but unlike site 1 there is no named call, no named exit reason, and no observed failure. | **Examined, NOT in scope.** Named here so the audit is complete; widening it without an evidenced producer would convert unknown exits into `{:error, :request_failed}` — masking, the failure mode this program exists to eliminate (Q-26 §2 applied the same discipline to `check_rabbitmq/0`/`check_prometheus/0`: unexamined ≠ safe, and unproven ≠ fixed). Put to Jay as D5: leave as a named residual, or queue a probe item. |

No other function in router.ex contains a `try`, `rescue`, or `catch` (verified by grep — `route/2`, `try_chain`/`do_try_chain`, `try_provider/5`, `classify_error/1`, telemetry emitters are all straight-line code). The audit is therefore exhaustive for the Router: **one defect site, one examined-and-cleared site.**

**Sibling finds on the same budget path, named separately per the brief (not scope creep, no fix proposed here):**

- `Service.check_rate_limit/1` (service.ex:308-323) — same callee, same budget key: **already correct** (§3). Not a find; the precedent.
- Other `RateLimiter.request_tokens` callers — the gateway rate-limiter plug (plugs/rate_limiter.ex:13), Telegram controller (telegram_controller.ex:94), and MCP provider (mcp_provider.ex:178) — are **not** on the Router path and were not audited for this item. They are named only so the record shows the fix's fence was drawn deliberately: a fix inside `RateLimiter.request_tokens` itself (Option C) would change all of their contracts at once, which is one reason it is rejected.

## 5. Options, priced

**Option A — `catch :exit` at the `check_budget/2` call site, degrade to the documented fallback `:ok` (RECOMMENDED).** Add a `catch` alongside the existing `rescue` in `check_budget/2` only:

```elixir
def check_budget(provider, episode) do
  case Cybernetic.VSM.System3.RateLimiter.request_tokens(:s4_llm, provider, episode.priority) do
    :ok -> :ok
    {:error, :rate_limited} -> {:error, :budget_exhausted}
  end
rescue
  # Fallback if RateLimiter not available
  _ -> :ok
catch
  # request_tokens/3 is a GenServer.call: a dead, hung, or mid-call-dying
  # RateLimiter EXITS the caller, and rescue cannot see an exit (Q-36;
  # the Service path's check_rate_limit/1 already catches exactly this).
  # The limiter made no budget decision, so the documented fallback
  # applies: allow the request.
  :exit, reason ->
    Logger.warning("S4 Router: RateLimiter unavailable (#{inspect(reason)}), allowing request")
    :ok
end
```

(The warning log is D3's sub-decision; the catch and the `:ok` are the option.) **Files:** `lib/cybernetic/vsm/system4/router.ex` only, ~8 lines. **Blast radius:** the budget seam and nothing else — providers, the classifier, the RateLimiter, the Service path, and all three callers are byte-identical. **Behaviour change, stated plainly:** a request that today *kills its caller* instead proceeds to its provider with the budget unenforced for that leg — which is precisely what the rescue already does for every *raise* the limiter path produces, and what the Service path does for this identical call today. Budget enforcement is degraded, visibly (D3), never counterfeited.

**Option B — Reason-matched catch (Q-26-style discrimination).** `catch :exit, {:noproc, _}` → `:ok` (limiter absent — the documented fallback), but `:exit, {:timeout, _}` and other exits → `{:error, :budget_exhausted}` (limiter present-but-failing treated as a denial). **Files:** router.ex only, ~12 lines. **Priced and not recommended.** It is the honest alternative and D2 puts it to Jay squarely, but it fails on its own terms: (i) a timeout is not a budget decision — the limiter never counted this request; returning `:budget_exhausted` fabricates a denial, converts in `try_provider` to `:rate_limited`, and sends the chain to the next leg, which pays another 5 s timeout to the same wedged limiter and is denied again — a wedged limiter becomes a full-chain stall followed by `{:error, :all_providers_failed}`, i.e. a total S4 outage caused by the *guard* process, strictly worse than the Service path's behaviour for the identical situation; (ii) it diverges the two S4 budget seams (Router denies, Service allows, same call, same key) — the divergence §3's precedent exists to prevent. The timeout fact is real and worth *visibility* (D3's log carries the reason); it does not earn a different *value*.

**Option C — Fix it in `RateLimiter.request_tokens/3` (catch at the callee).** Add the `catch` inside rate_limiter.ex so every caller degrades. **Files:** rate_limiter.ex only, ~8 lines. **Priced and rejected:** `request_tokens` has five call sites (§4) with different honest fallbacks — the gateway plug's fallback is a rejected request, the Router's is allow, the MCP provider's is its own — and a callee-side catch must pick one return shape for all of them, silently rewriting contracts this item has not censused. The Q-26/Q-29 lesson is that the catch belongs at the call site, where the fallback value lives. If Jay wants the other call sites audited, that is a new item, not this one.

**Option D — `whereis` guard before the call.** `if Process.whereis(RateLimiter), do: call, else: :ok`. **Priced and rejected** (the Q-26 D1/B lesson, reapplied): it closes only the noproc case, keeps the whereis→call race (the limiter can die between the check and the call), and does nothing for the timeout or mid-call-death exits. Strictly weaker than A at the same file cost.

## 6. Recommendation

**Option A** — one `catch :exit` clause in `check_budget/2`, degrading every exit shape to the documented fallback `:ok`, with an inspect-safe warning log (D3). It is the Q-26 pattern applied at the call site, it is byte-for-byte the policy the Service path already runs for the identical call, it changes no contract and no other file, and its entire risk surface is the one judgement D2 names: a *hung* limiter also fails open (after the caller has paid the 5 s call timeout per leg — D4). Estimated build: ~8 lib lines in one file + one new test file (§7).

## 7. Build bars (binding if approved)

1. **B1 — Reproduction-red first, direct, reason-matched.** On pristine `65b5c2d`, with no lib change: terminate the RateLimiter child under its supervisor (`Supervisor.terminate_child/2`, so OTP does not restart it mid-assertion; `restart_child` in `on_exit`) and drive `Router.check_budget(:anthropic, episode)` from a test process. Assert the caller **exits** with the reason matched — `{:noproc, {GenServer, :call, [Cybernetic.VSM.System3.RateLimiter, {:request_tokens, :s4_llm, :anthropic, _priority}, 5000]}}` (via `catch_exit`). A test that merely observes "did not return `:ok`" does not satisfy this bar.
2. **B2 — Reproduction-red at the Router path.** Same dead-limiter setup on pristine: `Router.route(episode, override_chain: [:null])` (the Null provider needs no network, key, or budget — providers/null.ex) **exits the caller** with the same noproc reason; the Null provider is never attempted. This is the bar that proves §1's propagation claim end-to-end, not just at the seam.
3. **B3 — Green at the seam.** With the fix: dead limiter → `check_budget/2` returns `:ok` and the caller is alive; a **hung** limiter (the real child terminated, a name-registered stub under `RateLimiter`'s name that accepts and never replies) → `check_budget/2` returns `:ok` after ~5 s and the caller is alive. Both shapes asserted — a noproc-only test does not close the timeout row of §1's table.
4. **B4 — Green at the path.** With the fix and a dead limiter: `Router.route(episode, override_chain: [:null])` returns `{:ok, _result, %{provider: :null, attempts: 1}}` and the calling process is alive afterwards. (A GenServer-shaped caller assertion — e.g. driving the route from a spawned process and asserting its survival — is the LLMBridge-form proof; the test-process form is acceptable if it asserts aliveness after return.)
5. **B5 — Positive controls (no behaviour change on the live paths).** Limiter alive and budget available → `check_budget/2` `:ok`, provider attempted (B4's shape with the limiter up). Limiter alive and budget exhausted → `{:error, :budget_exhausted}` from `check_budget/2`, `{:error, :rate_limited}` conversion in `try_provider/5`, and the existing budget-deny telemetry — all exactly as today. The existing `router_test.exs` check_budget test (§0.2) passes unedited, now joined by tests that actually exercise its comment's claim.
6. **B6 — Targeted suites.** `router_test.exs`, `router_fallback_test.exs`, `budget_choke_point_test.exs`, `span_seams_test.exs`, `event_producers_test.exs` (the `try_provider` surface), and the S4 Service suites (sibling-path regression) all pass. New tests live in one new file (suggested `test/cybernetic/vsm/system4/router_check_budget_exit_test.exs`, `async: false` — it kills a named singleton, so it must not run concurrently with other budget consumers), and every env/supervision mutation is restored in `on_exit`.
7. **B7 — Full-suite accounting.** Full suite against `failures-baseline-23.txt` (23 names): zero new names, no baseline name claimed fixed by this item (none of the 23 is a Router-budget name — verified against the file), extras handled under the standing flake-control protocol and disclosed by name. Failure lists saved per program pattern.
8. **B8 — BOOT_OK soak** (`boot_check.exs`, `mix run --no-start`) on branch and merged tree, per program pattern.
9. **B9 — Diff bar.** The lib diff is `lib/cybernetic/vsm/system4/router.ex` only, confined to `check_budget/2` (plus its comment). `rate_limiter.ex`, `service.ex`, the providers, and all three Router callers are byte-identical.

## 8. Must-NOT list

- **No fabricated denial.** An exit is never converted to `{:error, :budget_exhausted}` / `:rate_limited` under the recommended option — the limiter made no decision, and the record must not claim one (this is the counterfeit shape the slate exists to eliminate).
- **No masked success in the other direction either.** The provider leg still runs and can still fail on its own merits; `check_budget`'s `:ok` on an exit means "budget unconsulted", never "provider succeeded" — and with D3's log, it does not mean it silently.
- **No callee change.** `RateLimiter` is untouched (Option C stays rejected inside the build, not just in this design).
- **No widening to `do_try_provider/5`.** Site 2 of §4 is not touched without its own ruling (D5) — no drive-by catch.
- **No timeout work.** The 5,000 ms call timeout is not raised, lowered, or wrapped in a task; the hung-limiter stall (D4) is documented, not engineered around, in this item.
- **No test-tree special-casing.** The fix is not conditioned on environment, and no existing test is edited, tagged, or excluded to make a bar pass.

## 9. Decisions for Jay

- **D1 — Fix shape.** Option A (catch at the `check_budget/2` call site → documented fallback) over B (reason-matched values), C (catch in the RateLimiter), D (whereis guard), priced in §5. *Recommended: A.*
- **D2 — The hung-limiter value.** Under A, **every** exit shape — noproc, timeout, mid-call death — degrades to `:ok`. The alternative (B) denies on timeout/other. This is the one real policy judgement in the item: fail-open on a wedged guard, converged with the Service path — or fail-closed and accept a wedged limiter causing a full-chain stall and total S4 outage. *Recommended: fail-open (`:ok` for all exits), per §5's pricing.*
- **D3 — Visibility of the fail-open.** The existing `rescue` is silent. Add an inspect-safe `Logger.warning` (exit reason included) on the `catch` path, so a dead limiter is a logged event rather than invisible budget-off time — the Service path's noproc catches log likewise (service.ex:90, 104). *[reviser pick — flagged: the log is this design's addition, not in the slate line or the Q-28 note. It is severable: striking it leaves Option A byte-smaller and behaviourally identical.]* *Recommended: log.*
- **D4 — The residual stall.** Even fixed, a hung limiter costs the caller the full 5 s call timeout **per provider leg** before the leg proceeds (each leg re-consults the limiter). That stall is pre-existing (today it is paid once, then the caller dies), it is bounded, and bounding it properly is the Router-stall territory slate line 6 (Q-37) already queues. *Recommended: accept and document here; no timeout or async work in this item.*
- **D5 — `do_try_provider/5` (audit site 2, §4).** Leave its `rescue`-only shape as a **named residual** (no evidenced exit producer), or queue a separate probe item to establish whether any provider path can exit. *Recommended: named residual, no probe queued* — unlike site 1 there is no named call and no observed failure; if a provider exit is ever observed, it files then with evidence.
- **D6 — WC pass.** The queue item's stated next action is "census/design, then WC/build per program pattern." The mechanism here is small and the precedent in-tree, but D2 is a genuine fail-open/fail-closed policy call of exactly the kind a cross-family seat exists to attack. *Recommended: run the WC pass, scoped to D2/D3 (blanket-vs-matched catch and the log), before build.*

*No code changed by this design. Q-36 stays OPEN until Jay rules.*
