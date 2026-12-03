# Q-29 Design — Breaker call-timeout mismatch (slow-failure half of Q-27)

Census at main `2a5e070`. Queue item Q-29 (`amcp-q661`), found by the
Q-27 WC pass as finding M2 and executed there on the pristine tree.
ANALYSIS ONLY — this document changes no code. All file:line citations
verified against `2a5e070` via `git show`/`git grep` (the shared clone's
checkout sits on a side branch; nothing was switched).

## 0. The defect in one paragraph

`AdaptiveCircuitBreaker.call/3` defaults its `GenServer.call` timeout
to **5,000 ms** (`adaptive_circuit_breaker.ex:80-81`). Its only caller
in `lib/` — the S4 Service's provider-attempt loop — passes **no
explicit timeout** (`service.ex:319`), so every provider attempt is
capped at 5 s from the caller's side. The provider stack being wrapped
allows a single attempt to run for **~3 minutes** (§2). Any provider
that is slow rather than fast-failing therefore kills the caller at
5 s with a `{:timeout}` exit — inside the Service's own `handle_call`,
so the Service terminates — and because the breakers are `start_link`ed
from the Service's `init/1` (`service.ex:186-187`), the exit takes
**all four provider breakers down with it**, zeroing their accumulated
state. Q-27 fixed fast failures; this is the slow-failure half, and
the Q-27 test suite already knows it: the Service network-error test's
moduledoc states that an unscrubbed run "dies on the 5 s breaker call
timeout, which is Q-29's defect, not this one's."

## 1. Census — the timeout stack (four nested budgets, mutually incoherent)

| Layer | Value | Where |
|---|---|---|
| Breaker call (GenServer.call to the breaker) | **5,000 ms** (default, never overridden) | `adaptive_circuit_breaker.ex:80-81`; sole lib caller `service.ex:319` passes no timeout |
| Service public API call (`analyze_episode/1`, `route_episode/1`) | **30,000 ms** | `service.ex:13` (`@default_timeout`), used at :53 and :64 |
| One HTTPoison attempt | timeout 30,000 + recv_timeout 30,000 | `providers/anthropic.ex:363-364`; identical in `openai.ex:238-239`, `together.ex:246-247` |
| One provider's `analyze_episode` (with retries) | **up to ~194 s** (§2) | retry loop `anthropic.ex:376` (`make_request_with_retry(..., 3)`), same shape in openai/together |

Caller census re-verified at `2a5e070`: `git grep AdaptiveCircuitBreaker.call`
over `lib/` returns exactly one hit (`service.ex:319`). All other hits
are in `test/`. `Service.analyze_episode/1` itself has **zero callers
in `lib/`** (Q-27 caller census; unchanged) — the incoherence is
internal to the Service/breaker/provider stack, not imposed by an
outer caller with a budget of its own.

Two adjacent numbers that are NOT this defect: the breaker's own
`timeout_ms: 30_000` at `service.ex:185` is the Q-16 recovery-backoff
base, unrelated to the call timeout; `Ollama` uses 5 s/60 s HTTPoison
timeouts (`ollama.ex:104`, :242-243) but travels the same Service →
breaker path, so it inherits the same 5 s cap.

## 2. Census — the true worst-case attempt duration

Per provider (Anthropic/OpenAI/Together share the shape):

- `make_request_with_retry(..., 3)`: 3 attempts (retries_left 3→2→1,
  then the 0 clause returns `:max_retries_exceeded`).
- Per attempt worst case: connect/send `timeout` 30 s + `recv_timeout`
  30 s = **60 s** (a server that accepts, stalls, then dribbles).
  A pure receive-hang is 30 s per attempt.
- Retry sleeps between attempts: `exponential_backoff(4 - retries_left)`
  = 2 s, 4 s, 8 s (`anthropic.ex:441-447`, base 1 s capped 30 s) —
  ≤ 14 s total. The 429 path sleeps the server's `Retry-After`
  (default 1 s, **uncapped** if the server names a large value —
  noted as a risk in D5, not folded into the headline number).

**Worst case for one provider attempt: 3 × 60 s + 14 s ≈ 194 s
(~3.2 min); receive-hang-only case ≈ 104 s.** Against the 5 s breaker
call cap, the mismatch factor is **~21–39×**. The full chain is worse:
`attempt_providers` walks up to 4 providers (`service.ex` provider
rules, :16-22), so a chain of worst-case attempts is ~13 minutes —
while the Service's own public call already gives up at 30 s (§1).
Three of the four budgets cannot simultaneously be honoured; today
the smallest silently wins by killing processes.

## 3. Census — what mechanically happens at the 5 s timeout

1. The wrapped fun executes **inside the breaker process**
   (`handle_call({:call, fun})` → `execute_and_handle_result/2`,
   `adaptive_circuit_breaker.ex:270ff`). For the attempt's whole
   duration the breaker is blocked in that callback: its mailbox
   queues, and `get_state/1` calls (used by the Service's own
   provider-ordering at `service.ex:~296`) stall behind it — they
   carry GenServer.call's own 5 s default and are rescued by the
   Service into a fake `%{state: :closed, health_score: 1.0}`, so
   ordering silently degrades during any long attempt.
2. At 5 s the **caller's** `GenServer.call` raises
   `{:timeout, {GenServer, :call, _}}` in the caller. The caller is
   the Service, mid-`handle_call({:analyze, …})` → the Service
   terminates with that exit.
3. The breakers were `start_link`ed from the Service's `init/1`
   (`service.ex:186-187`) and do not trap exits → the Service's exit
   signal kills all four breakers, including the one mid-attempt.
   The attempt dies with its breaker; **no result is ever recorded**
   (success/failure accounting runs only on the reply path), and the
   late HTTPoison response, if any, lands in a dead process's mailbox.
4. The supervisor restarts the Service; `init/1` re-creates the
   breakers with zeroed failure counts, health 1.0, state `:closed`.
   Net effect of one slow provider: Service restart + total loss of
   breaker memory — the exact opposite of the breaker's purpose.
   (Absent the link, OTP semantics would let the breaker finish the
   attempt, record the result, and discard the reply to the dead
   caller. The link forecloses that; WC executed the linked outcome
   on the pristine tree for Q-27's M2.)

## 4. Boundary with Q-28 (stated, not scoped in)

The Router path (`router.ex`) does **not** use `Breaker.call` at all —
`git grep` finds no `AdaptiveCircuitBreaker` reference and no
`GenServer.call` in `router.ex`; it calls
`module.analyze_episode(episode, provider_opts)` directly
(`router.ex:184`) in its caller's process. Q-29's fix therefore does
nothing for the Router path, and the Router's own timeout exposure
(whatever its callers impose) belongs to Q-28's census, not this one.

## 5. Options

**Option A — Raise the timeouts in place.** Service passes an
explicit breaker-call timeout sized to one attempt (~200 s), and
`analyze_episode/1`'s own call timeout rises to a chain budget.
Files: `service.ex` only (~6 lines + a module attribute). Latency
posture: callers block for minutes on a bad chain; the breaker
process stays blocked for each whole attempt (mailbox stall, §3.1,
unchanged); the numbers are still three hand-synced constants that
can drift apart again.

**Option B — One budget, derived and passed explicitly (RECOMMENDED).**
A single named per-attempt budget in config
(e.g. `:cybernetic, System4.Service, attempt_timeout_ms`, default
derived in code from the provider constants: attempts × (timeout +
recv_timeout) + backoff ≈ 200 s), which the Service passes to
`Breaker.call/3` explicitly; the Service's public-call timeout
becomes a named chain budget (attempt budget × max chain length,
config-overridable) instead of the bare 30 s. `call/3`'s 5 s default
stays for API compatibility but gains a moduledoc warning that
wrapping long work requires an explicit timeout. Files:
`service.ex`, `adaptive_circuit_breaker.ex` (docs only), config in
`config/config.exs` (~25 lines total). Latency posture: same
blocking shape as A (callers wait minutes in the worst case — that
is what a synchronous analyze means), but the budgets are coherent,
named, and tunable in one place; breaker mailbox stall during an
attempt remains (accepted, stated — it is Option C's territory).

**Option C — Decouple execution from the breaker process.** The
breaker spawns the wrapped fun in a supervised task, replies to the
caller when the task completes, and records the result from the
task's outcome; the breaker's mailbox never blocks, `get_state`
stays live during attempts, and the caller's timeout becomes a pure
policy choice (a caller that times out no longer kills anything;
the task can be left to complete and record, or be killed on caller
death — a stated sub-choice). Files: `adaptive_circuit_breaker.ex`
(substantial rework of `execute_and_handle_result/2` + task
supervision), `service.ex` (timeout pass-through), new tests.
Price: the largest of the three, and it re-opens the Q-27 seam —
the task must capture raise/exit/throw and report them
shape-identically, or Q-27's contract regresses. Latency posture:
the only option where a slow provider costs nothing but its own
attempt.

**Option D — Align provider timeouts down to fit 5 s. REJECTED.**
Real LLM calls routinely exceed 5 s; this would make every real
provider call fail by construction.

## 6. Recommendation

**Option B.** The defect is budget incoherence, and B fixes exactly
that with one named, derived, config-visible budget and explicit
pass-through — small, testable, and it leaves Q-27's seam untouched.
Option C is the better architecture and is priced honestly above;
if Jay wants the breaker responsive during attempts (and the
orphaned-attempt question answered structurally rather than by
budget), C is the pick — but it should be chosen knowingly, as it
re-opens a seam that was expensive to close. A is B with the drift
risk left in.

## 7. Decisions for Jay

- **D1 — Fix shape:** Option B (recommended) vs Option C
  (decoupled execution) vs Option A (constants in place).
- **D2 — Attempt budget:** default ≈200 s derived from the provider
  constants (recommended) vs a flat configured value (simpler,
  drifts when provider constants change).
- **D3 — The Service's outer 30 s:** raise to a named chain budget
  in the same build (recommended — otherwise the defect survives
  one level up: the API caller exits at 30 s while the Service
  works on) vs leave and queue separately.
- **D4 — `call/3`'s 5 s default:** keep + document (recommended;
  the only lib caller will pass explicitly) vs change the default
  itself (breaks the API's least-surprise for any future caller in
  the other direction).
- **D5 — 429 `Retry-After`:** accept the uncapped server-named
  sleep as inside the attempt budget's risk (recommended for this
  build; the budget is a caller-side cap, the sleep is provider-side
  behaviour) vs cap it at the remaining budget (extra plumbing in
  three provider modules).

## 8. Test plan (deterministic, seconds not minutes)

The numbers scale through the seams that already exist: provider
`base_url` config (the Q-27 network-error test's route) plus, under
B, the attempt budget from config; under A/C, the passed timeout.

1. **Slow-provider stub:** a `:gen_tcp` listener in the test that
   accepts, sleeps a configured delay (single-digit seconds), then
   closes/responds — pointed at by one provider's `base_url`, proxy
   env scrubbed per the G2 condition the Q-27 test established.
2. **Reproduction-red on pristine `2a5e070`:** stub delay 6 s >
   5 s breaker cap → `analyze_episode/1` caller receives the
   `{:timeout}` exit, the Service is dead, the breakers are dead
   (assert all three, mirroring WC's M2 execution).
3. **Green under the fix:** same 6 s stub with an aligned budget
   (test-configured small: e.g. budget 10 s, or under C the default
   policy) → the call returns a value, every process lives, and the
   attempt's outcome is recorded on the breaker (failure_count or
   success_count moves — the §3.3 "never recorded" gap closed).
4. **Chain case:** first provider slow-fails, second answers fast →
   fallback still advances (Q-27 behaviour preserved under the new
   budget).
5. Suite accounting vs the current 23-name baseline; BOOT_OK soak.

## 9. Build bars (for the future build)

- Reproduction-red (§8.2) executed on pristine `2a5e070` before any
  lib change, under the G2 scrubbed-env condition.
- Both Q-27 acceptance tests pass unedited; Q-27 throw/exit/raise
  semantics byte-identical in behaviour (the resilience test files
  green without modification).
- The §8.3 recording assertion passes: a slow attempt's outcome is
  on the breaker's counters afterwards.
- No timeout anywhere in the changed path remains an unnamed
  literal (grep bar on the touched files).

## 10. Must-NOT list

- **No `:infinity` as a silent default** — an unbounded GenServer.call
  converts a slow provider into a permanently wedged caller and a
  permanently blocked breaker mailbox, with no signal anywhere; if
  any layer is ever set unbounded it must be a named, deliberate
  config choice, not a default.
- No change to Q-27's throw/exit/raise semantics or reply shapes.
- No Router-path changes (Q-28's territory, §4).
- No masked success: a chain that exhausts still returns
  `{:error, "No providers available"}`.
- No provider-timeout reductions to fit the breaker (Option D's
  rejected direction).
