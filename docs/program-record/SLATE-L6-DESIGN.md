# SLATE-L6 — Census: Q-37 (`amcp-tl7n`) — Q-28 D7, the Router-side stall exposure

**Type:** read-only census + options + decisions. No build design beyond what this census supports; no code changed.
**Source:** CLOSING-SLATE.md line 6 (ruled QUEUE by Jay 2026-12-02, "as recommended"); `Q28-DESIGN-V2.md` §6 (:115) and decision D7 (:164).
**Verified at:** main `65b5c2d` in `~/workspace/amcp-merge`, read via `git show` / `git grep` at that commit only. Checkout never switched, no branch created, no WC run.
**Status of the item:** census delivered; `amcp-tl7n` stays **OPEN** pending Jay's decisions (§7).

---

## 0. Headline

The Router imposes **no deadline of its own at any layer**. On the default (legacy) stack the *bounded* worst case for one `route/2` call is **≈845 s (≈14.1 min)** — and the true worst case is **unbounded**, because three legacy providers sleep on a provider-supplied `Retry-After` value with **no cap**, and the ReqLLM pipeline legs carry **no timeout set anywhere in this repo**. That full duration is spent **inside the caller's process**: the singleton `LLMBridge` GenServer (every later episode queues behind it), the singleton `PolicyIntelligence` GenServer (whose own callers time out at 5 s while it keeps burning the chain), or a Phoenix request process on `POST /v1/generate`. Q-28 did not create the leg-1 stall; its shipped classifier widened the set of slow failures that consume **all four legs** instead of returning after leg 1.

---

## 1. The Router request path, end to end (verified)

`Router.route/2` (`lib/cybernetic/vsm/system4/router.ex:27-62`) is a plain function. It selects a chain, then `do_try_chain/5` (:148-186) walks it **synchronously, in the caller's process**: per leg, `try_provider/5` → `check_budget/2` → `do_try_provider/5` (:322-355), which calls `module.analyze_episode(episode, provider_opts)` inline (:336). There is **no `GenServer.call`, no task, no breaker, and no deadline anywhere in `router.ex`**. On a `:fallback`-classified error it sleeps `calculate_backoff(attempts)` in-process (:168; 1 s base × 2^attempts, jitter ≤ 50 %, capped 30 s; terminal sleep struck by Q-28's D8) and recurses to the next leg.

**Callers — exactly three, all synchronous:**

| Caller | Process it stalls | Shape |
|---|---|---|
| `LLMBridge.handle_cast({:episode, ep})` and `handle_info({:episode, ep})` (`llm_bridge.ex:40-66`) | The singleton LLMBridge GenServer's mailbox — **every** subsequent episode queues behind one stalled route; episodes arrive by telemetry `send`, so the mailbox also *grows* for the duration | cast/info: no caller exists to time out; the stall is silent |
| `PolicyIntelligence.analyze_with_claude/3` (`policy_intelligence.ex:259-276`), reached from all four `handle_call`s (:101-137) | The singleton PolicyIntelligence GenServer's mailbox for the full chain — while **its** public callers use bare `GenServer.call` (default **5,000 ms**, :57-66), so callers exit `{:timeout, …}` at 5 s and the server keeps burning the chain regardless | a stall server-side wearing a kill-shaped symptom at the caller |
| `GenerateController.create/2` → `route_to_s4/1` (`generate_controller.ex:130-132`) | The Phoenix request process for `POST /v1/generate`; **no endpoint or request timeout is configured anywhere in the repo** (grep of `config/` + gateway at `65b5c2d`) | the HTTP request hangs for the full duration |

**Chains** (`router.ex:87-95` + `config/runtime.exs:264-270`): up to **4 legs** — `[:anthropic, :openai, :together, :ollama]` for `:anomaly_detection`/`:optimization`/`:prediction`/`:classification`, and the configured `default_chain` `[:openai, :anthropic, :together, :ollama]` for unknown kinds; 3-leg chains for `:policy_review`/`:code_gen`/`:root_cause`/`:compliance_check`. Default stack is **legacy** (`LLM_STACK` defaults to `legacy_httpoison`, runtime.exs:275-282); under `:req_llm_pipeline`, *every* leg maps to `ReqLLMProvider` (router.ex:363-373).

**The one bounded call on the path:** `check_budget/2` reaches `RateLimiter.request_tokens/3`, a `GenServer.call` with an explicit 5,000 ms timeout (rate_limiter.ex:93) — per leg. (Its rescue-but-not-catch exit exposure is slate line 5's item, not this one; boundary noted, not scoped here.)

## 2. Per-leg arithmetic — rebuilt from source

HTTPoison/hackney options are `timeout` (connect) + `recv_timeout` (response wait), so one attempt's no-progress worst case is their sum. Retry loops start at `retries_left = 3` (2 for Ollama) and the counter decrements *after* each attempt, so attempts = the starting value. Retry triggers: **429** (sleep = `Retry-After`), **5xx** (sleep = provider backoff), **HTTPoison `:timeout` error** (no sleep). The 5xx sleep fires even after the final attempt, before the `retries_left = 0` clause returns `:max_retries_exceeded` — wasted sleep, counted below because it is real elapsed time.

| Leg (legacy) | Per attempt | Attempts | Retry sleeps (5xx path) | Bounded leg worst |
|---|---|---|---|---|
| Anthropic (`anthropic.ex:364-367, 370, 397, 441-448`) | 30 s + 30 s = 60 s | 3 | backoff(1..3) = 2 + 4 + 8 = 14 s | **194 s** |
| OpenAI (`openai.ex:237-240, 243, 267, 481-487`) | 60 s | 3 | 14 s | **194 s** |
| Together (`together.ex:246-248, 252, 276, 470-476`) | 60 s | 3 | 14 s | **194 s** |
| Ollama (`ollama.ex:240-245, 248, 270, 439-445`) | 60 s + 60 s = 120 s | 2 | backoff(1..2) = 4 + 8 = 12 s | **252 s** |
| Null | in-process, no HTTP | — | — | ≈0 |

(Cross-check: the Anthropic 194 s and the Ollama ≈242–252 s shapes agree with the figures Q-29's §7 budget comment independently derived for the Service path, which shares these provider modules.)

**Inter-leg Router backoff** (router.ex:432-443, attempts = 0, 1, 2 across a 4-leg chain, no terminal sleep): ≤ 1.5 + 3 + 6 = **≤ 10.5 s**.

**Bounded chain worst case (legacy, no 429):**
194 + 194 + 194 + 252 + 10.5 = **≈ 845 s ≈ 14.1 min** for a 4-leg chain; ≈ 650 s for the 3-leg chains ending in Ollama, ≈ 592 s for `[:anthropic, :openai, :together]`.

## 3. What is actually unbounded — three findings the bounded number hides

1. **`Retry-After` is uncapped in all three hosted legacy providers.** `get_retry_delay/1` (anthropic.ex:418-430; identical in openai.ex and together.ex) returns `seconds * 1000` from the response header with **no ceiling** (default 1 s only when the header is absent/unparseable). The sleep runs after *each* of up to 3 attempts per leg. A provider answering 429 with `Retry-After: 3600` makes one leg cost 3 × 60 s + 3 × 3600 s ≈ **3 h 3 min**; the chain ceiling is `≈ 845 s + 3 × ΣR_leg` — provider-controlled, no repo-side bound.
2. **ReqLLM pipeline legs have no repo-set timeout at all.** The pipeline's Invoke step (`llm/pipeline/steps/invoke.ex:13-39, 89-106`) calls `ReqLLM.generate_text/3` with options built only from temperature/max_tokens/top_p/tools/response_format — no timeout key exists anywhere in the pipeline path (grep-verified), and the `timeout_ms` the provider extracts into policy (req_llm_provider.ex:140) is never applied by any step. Whatever bound exists on this stack is a library default, not a decision this repo made, so **no worst case can be quoted for `:req_llm_pipeline` legs from the code**. The one exception: the Anthropic bypass leg (`direct_anthropic_call`, req_llm_provider.ex:175-184, 231-244) is a single `Req.post` with `receive_timeout: 60_000`, no retries — ≈60 s plus connect.
3. **`recv_timeout` bounds silence, not total transfer.** It is a per-receive inactivity timeout (hackney semantics): a leg that keeps trickling bytes can hold an attempt open past the per-attempt figures in §2. The §2 numbers are the *no-progress* worst case, stated as such.

## 4. What Q-28's fallback did to the exposure

Pre-Q-28, the Router fell back only on a bare-atom whitelist; most structured slow failures returned after leg 1. The shipped classifier (router.ex:206-305) routes the *slowest* failure shapes to `:fallback` — 5xx statuses, transport tuples, `:max_retries_exceeded`, `:timeout`, the ReqLLM fallback tags — i.e. precisely the failures that occur **after** a leg has burned its full retry budget. A uniformly slow provider fleet therefore no longer costs one leg's ≈194–252 s; it costs the whole chain's ≈845 s (bounded case), in the caller's process, per §1. This is the amplification D7 recorded: accepted knowingly under Q-28 Gate 2's repriced numbers, as a queued risk — not as a permanent one.

## 5. What Q-29 already solved — and exactly what transfers

Q-29 (merged) rebuilt the **Service** path: attempts run as tasks under `Cybernetic.Core.Resilience.BreakerTaskSupervisor` (`Task.Supervisor.async_nolink`), the breaker replies later via stored `from`, and a single named deadline (`attempt_deadline_ms`, default 250,000 ms, config/config.exs) wraps the *whole* provider call — connect, receives, backoff sleeps, and `Retry-After` sleeps all run inside the task and are charged to the same clock; on expiry the task is terminated and the failure recorded as `:attempt_timeout`. The Service's chain likewise runs in a chain task. That supervisor **already exists in the tree** (application.ex:181).

**Transfers to the Router path:**
- The task shape itself: `async_nolink` under the existing `BreakerTaskSupervisor`, outcome normalization (returned/raised/exit/throw), `:DOWN` handling, caller-lost-interest semantics (an attempt, once started, completes or is deadline-killed regardless of its caller).
- The deadline discipline: one named policy constant with its arithmetic printed beside it, wrapping the *entire* leg — retries and all sleeps inside — which is what makes finding §3.1 (uncapped `Retry-After`) moot on any path the deadline covers, with **no provider-module changes**.
- Reply-later via stored `from`, *if* a GenServer caller is made async.

**Does not transfer:**
- The breaker's record-and-reply table, half-open/probe machinery, and single-flight rules — the Router has no breaker state to record into; there is nothing to port them to.
- Q-29's `request_timeout_ms` sizing (4 × deadline + 10 s): the Router's callers are heterogeneous — a cast with no caller, `GenServer.call`s already at the 5 s default, and an HTTP request — so there is no single caller-patience number to size.
- Q-29's 250 s deadline *value*: it was sized to cover the Service path's longest bounded leg. A Router per-leg deadline is a fresh ruling (§7, J3), because a value below Ollama's 252 s bounded leg truncates slow-but-legitimate successes — a behaviour change, not just a bound.
- The Service chain task as-is: `route/2` is a pure function with three unrelated caller types; making it async is a per-caller decision, not one transplant.

## 6. Options, priced

**Option A — Full Q-29 transplant: the Router path goes async per caller.**
`route/2`'s chain runs in a task under `BreakerTaskSupervisor`; LLMBridge and PolicyIntelligence become `{:noreply}` + reply-on-result; per-leg deadline as in B. GenerateController either stays synchronous-by-choice or becomes an async/202-style API (a contract change).
*Files:* router.ex, llm_bridge.ex, policy_intelligence.ex, application/config, tests. *Cost:* the largest build of the four — three caller contracts reworked, PI's caller-visible semantics change (its 5 s caller timeouts become real replies or a raised timeout), controller contract decision forced. *Buys:* mailboxes never stall at all; total latency bounded by the deadline. *Risk:* widest blast radius on the slate's request path; PI semantics change reaches S5 consumers.

**Option B — Per-leg deadline inside the Router; callers unchanged. (RECOMMENDED)**
Each leg's `analyze_episode` call runs in a task under the existing `BreakerTaskSupervisor`, wrapped by a per-leg deadline timer; on expiry the task is terminated and the leg returns `{:error, :attempt_timeout}` — a shape the classifier can route to `:fallback`, so the chain still advances. Callers stay synchronous and see the same return contract.
*Files:* router.ex only (+ config constant, + tests). *Cost:* one medium build, one file's internals. *Buys:* every leg on **both** stacks is bounded — including the uncapped `Retry-After` sleeps and the timeout-free ReqLLM legs (§3.1, §3.2) — with zero provider changes and zero caller-contract changes. *Conceded:* LLMBridge/PI mailboxes and the HTTP request still block for the now-*bounded* chain duration (deadline × legs + backoffs); this option caps the stall, it does not remove it.

**Option C — Shrink the exposure without new machinery.**
Cap `Retry-After` in the three providers (one line each, e.g. `min(seconds * 1000, 30_000)`), strike the wasted post-final-attempt 5xx sleep, and add an elapsed-time chain budget in `do_try_chain/5` that stops advancing the chain past a named cap.
*Files:* router.ex + anthropic.ex + openai.ex + together.ex (one-liners). *Cost:* the smallest build. *Buys:* the unbounded term (§3.1) dies; chain latency gets a hard cap. *Does not buy:* any bound on ReqLLM pipeline legs (§3.2 — no repo timeout exists to cap against), nor on trickle-extended attempts (§3.3); the mailbox stall remains at the capped figure, and the cap is enforced only between legs, never during one.

**Option D — Accept and document.**
Record the exposure as a named limitation in router.ex's moduledoc; no build.
*Cost:* $0, one docs edit. *Conceded plainly:* the worst case stays **unbounded and provider-controlled** (§3.1) — documenting a stall whose ceiling a third party sets by header is the weakest form of this option, and it leaves LLMBridge one slow fleet-day away from an indefinitely wedged mailbox. Priced and not recommended.

## 7. Recommendation and decisions for Jay

**Recommendation: a build is warranted; rule Option B.** It is the only option that bounds *every* leg on *both* stacks (the deadline wraps the whole leg, so the uncapped `Retry-After` and the timeout-free pipeline are both cut by the same mechanism, exactly as Q-29 §5 established on the Service path), it touches one file's internals, and it changes no caller contract. Option A remains available as a later, separately-ruled item if the bounded-but-present mailbox stall (J3's arithmetic) is judged too coarse; Option C is the fallback if B is judged too big — with §3.2 explicitly accepted in that ruling.

**Decisions:**
- **J1 — Build at all?** B (recommended) / C / D, or A. If D, the moduledoc limitation text is the whole deliverable.
- **J2 — Deadline scope confirmation:** the deadline wraps the entire leg (all retries + all sleeps inside the task), both stacks, no provider-module changes. (This is what makes the `Retry-After` cap a non-item; a leg-internal cap instead would re-open §3.2.)
- **J3 — Per-leg deadline value** (only if B or A): **260 s** covers the slowest bounded legit leg (Ollama, 252 s) and truncates nothing that succeeds today — chain ceiling becomes 4 × 260 + ≤ 10.5 s backoff ≈ **17.5 min**, worse than today's *bounded* 14.1 min but with the unbounded terms deleted. A lower value (e.g. 120 s → chain ≈ 8.2 min) buys a tighter ceiling at the price of truncating legitimately slow Ollama and multi-retry legs — a success-behaviour change Jay must own explicitly. **Recommended: 260 s** for this build; tightening is a one-constant change later, on evidence.
- **J4 — Chain-level budget on top of the per-leg deadline?** Recommended: **no** in this build — with J3 at 260 s the chain ceiling is already a stated number (17.5 min); a second cap is a second policy surface. Revisit if J3 is ruled below 260 s.
- **J5 — GenerateController posture:** leave synchronous (the HTTP caller waits, now bounded) — recommended — or rule the async/202 contract change into Option A territory.
- **J6 — Bars for the build** (proposed, for Jay's ruling): (i) hanging-stub bar — a leg pointed at a local stub that accepts and never responds returns the deadline error within deadline + margin, on both stacks; (ii) `Retry-After: 3600` stub bar — the leg is cut at the deadline, chain advances; (iii) mailbox bar — during a stalled leg, LLMBridge processes no route (by design under B) but the *total* episode latency is ≤ the J3 chain ceiling, asserted by test clock; (iv) existing router / budget-choke-point / span-seams tests pass unedited; full suite vs the 23-name baseline, zero new names; BOOT_OK soak. Diff bar: router.ex + config + tests only; providers, Service path, and all three callers byte-identical.

---

*Census method note: every figure above was rebuilt from source at `65b5c2d` (file:line cited inline); no design document's numbers were copied unverified — where Q-29's independently derived figures agree, that agreement is noted as a cross-check, not used as a source.*
