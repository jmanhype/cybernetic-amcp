# Q-29 Design v2 — Breaker call-timeout mismatch: the structural fix

Supersedes `Q29-DESIGN.md` (v1, md5 `c2ade880ca1a0bfbb8d5055095a720a2a`,
242 lines). Queue item Q-29 (`amcp-q661`), census at main `2a5e070`.
Written 2026-12-02 after Jay adopted all 10 gates from
`Q29-DESIGN-WC-REVIEW.md` (Grok 4.7 seat + orchestrator verification).
ANALYSIS/DESIGN ONLY — this document changes no code. All file:line
citations verified against `2a5e070` via `git show`/`git grep`.

**This is a redesign, not a revision.** The WC refuted v1's
arithmetic (C2), its get_state claim (C5), its Retry-After decision
(C14), and its recommendation (C12: Option B "lengthens the fuse and
leaves it armed"). What survived is the defect itself and the full
fate chain (C1, C4, C6, C7), the Q-28 Router boundary (C11), and the
standing constraints (C17: Option D rejected, no `:infinity`
default). V2 keeps exactly those, rebuilds the numbers per Gates
1–3, and specifies the structural fix Gate 6 demands: **on an
overrun, the Service and the other breakers stay alive and the
attempt's outcome is recorded.**

## 0. The defect in one paragraph (surviving core, restated)

`AdaptiveCircuitBreaker.call/3` defaults its `GenServer.call`
timeout to **5,000 ms** (`adaptive_circuit_breaker.ex:80-81`). Its
only caller in `lib/` — the S4 Service's provider-attempt loop —
passes **no explicit timeout** (`service.ex:319`), so every provider
attempt is caller-capped at 5 s. Any provider that is slow rather
than fast-failing kills the caller at 5 s with a `{:timeout}` exit
inside the Service's own `handle_call`; the Service terminates; and
because the breakers are `start_link`ed from the Service's `init/1`
(`service.ex:186-187`), the exit takes **all four provider breakers
down with it**, zeroing their accumulated state. Q-27 fixed fast
failures; this is the slow-failure half.

## 1. Corrected arithmetic (Gates 1 and 3 — no mixed "worst case")

V1's "~194 s / ~104 s / 21–39×" is struck. The retry clauses
partition outcomes; each path has its own bound. Per-provider table,
verified against source at `2a5e070` (Anthropic/OpenAI/Together share
one shape; Ollama differs and is tabled separately, per Gate 3):

**Anthropic / OpenAI / Together** — `make_request_with_retry(..., 3)`,
per-attempt HTTPoison `timeout` 30 s + `recv_timeout` 30 s
(`anthropic.ex:363-364`; `openai.ex:238-239`; `together.ex:246-247`):

| Path | Retried? | Sleeps | Bounded duration |
|---|---|---|---|
| Connect expiry | **No** — hackney returns `:connect_timeout` (confirmed in locked hackney 1.25.0), which matches no retry clause | none | **30 s, once** |
| Receive expiry (`:timeout`) | Yes, up to 3 attempts | **none** | **3 × 30 s = 90 s** |
| 5xx | Yes, up to 3 attempts | backoff 2+4+8 = 14 s (5xx only) | **3 × 60 s + 14 s = 194 s** |
| 429 | Yes, up to 3 attempts | server-named `Retry-After` (default 1 s), **uncapped**, slept on *every* 429 including the last | **unbounded** |
| Dribbling peer | n/a | n/a — `recv_timeout` is per-receive **inactivity** (hackney 1.25.0 `hackney_response.erl`: each `recv` gets the full timeout) | **unbounded** |

**Ollama** — `make_request_with_retry(..., 2)` (`ollama.ex:248`),
request options `timeout` 60 s + `recv_timeout` 60 s
(`ollama.ex:242-243`; the 5 s/5 s pair at :104 is `health_check`
only). Its `:timeout` clause retries with no sleep (:277-279); its
5xx clause sleeps `exponential_backoff(3 - retries_left)` (:270).
Bounded worst: **2 × 120 s + one backoff sleep ≈ 242 s** — *longer*
than the Anthropic shape's 194 s. Any budget sized from the
Anthropic shape alone (as v1's was) under-covers Ollama.

Against the 5 s cap, the honest bounded ratios are path-dependent
(6× connect / 18× receive-hang / ~39× 5xx / ~48× Ollama), and on the
429 and dribble paths **no finite mismatch factor exists**. The
full-chain figure is likewise per-path (three shared-shape
receive-hangs are 270 s before Ollama is reached); v1's "~13 min"
is struck with the rest of §2.

## 2. The fate chain (survives, with the WC's corrections folded)

1. The wrapped fun executes **inside the breaker process**
   (`handle_call({:call, fun})` → `execute_and_handle_result/2`,
   `adaptive_circuit_breaker.ex:270ff`). For the attempt's whole
   duration the breaker is blocked in that callback; its mailbox
   queues behind it.
2. At 5 s the caller's `GenServer.call` exits with
   `{:timeout, {GenServer, :call, _}}` in the caller. The caller is
   the Service, mid-`handle_call({:analyze, …})` → the Service
   terminates. (The **external** caller of `analyze_episode/1` sees
   the nested shape `{{:timeout, {GenServer, :call, _}},
   {GenServer, :call, _}}` — Gate 9's red case asserts this shape,
   not v1's flattened one.)
3. The breakers were `start_link`ed from the Service's `init/1`
   and neither module traps exits → the Service's exit signal kills
   all four breakers, including the one mid-attempt. **The attempt
   dies with its breaker; no result is ever recorded** (accounting
   runs only on the reply path).
4. Restart, cited per Gate 10: the Service is a direct child of
   the root `Cybernetic.Supervisor` (`application.ex:232`, default
   `:permanent` child spec). The supervisor restarts the Service
   alone; its `init/1` re-creates the breakers with zeroed failure
   counts, health 1.0, state `:closed`. What is lost is breaker
   counters/health/history — **not** everything: `Memory.store`
   runs inside the fun *before* the provider call (C9's correction)
   and survives the kill. V1's "total loss of breaker memory" is
   narrowed accordingly: total loss of *breaker* state.
5. **Struck (C5, refuted on both legs):** v1 §3.1's claim that the
   Service's own provider-ordering silently degrades during an
   attempt. The Service is one GenServer; ordering and the breaker
   call are the same `handle_call`, so it can never reach
   `get_state` while its own attempt is outstanding. And the sort
   site's `try/rescue` (`service.ex:296`) cannot catch a
   `GenServer.call` exit in any case — `rescue` catches raises,
   not exits (Gate 4). **The verified narrowing that survives:**
   real *second processes* do call `get_state` while a fun is in
   flight and stall behind the blocked breaker — `Health.Monitor`
   (`monitor.ex:196`, behind a `catch :exit` wrapper) and the edge
   gateway plug (`edge/gateway/plugs/circuit_breaker.ex:58`), plus
   the Service's own `health_check` site (`service.ex:155`, a
   separate `handle_call`). §5 discharges this exposure by
   construction and §6 fixes the two `rescue` sites per Gate 4.

## 3. Why A and B are dead, and why C-as-sketched does not earn it

- **Option A** (raise the constants in place) and **Option B** (one
  derived budget passed explicitly) are, in the seat's words, "one
  design: same kill, different literal." Both keep `fun.()` inside
  the linked breaker's `handle_call`; any overrun past the chosen
  number — an uncapped `Retry-After`, a dribbling peer — re-fires
  the identical kill chain. B's "derived so it cannot drift" is
  also false while providers keep their own constants.
- **Option C as sketched in v1** (breaker spawns the fun in a task)
  is the right direction but insufficient: a task alone does not
  save the Service (its own `GenServer.call` to the breaker still
  times out uncaught) and does not unlink the breakers (they still
  die with the Service and take their state with them).
- **The redesign below is C completed**: task execution *plus* the
  Service-side async shape *plus* breaker reparenting *plus* a
  breaker-enforced deadline. Each piece is load-bearing for Gate 6;
  removing any one re-opens a kill path the WC traced.

## 4. The redesign — breaker side: attempts run in tasks

**Execution.** `AdaptiveCircuitBreaker` no longer executes the
wrapped fun. On `handle_call({:call, fun}, from, state)`:

- `:open`, recovery not due → immediate
  `{:reply, {:error, :circuit_breaker_open}, state}` (unchanged).
- Otherwise the breaker starts the attempt as a task under
  **`Cybernetic.Core.Resilience.BreakerTaskSupervisor`** [RP1] via
  `Task.Supervisor.async_nolink/2`, records
  `in_flight[task_ref] = %{from: from, task_pid: pid, started_mono:
  monotonic_ms, probe: transition_id | nil}`, arms a deadline
  timer (§7), and returns `{:noreply, state}`. The breaker's
  mailbox never blocks on an attempt again; `get_state` stays live
  for the whole attempt (Gate 5 discharged by construction).

**The task wrapper** runs `fun.()` inside the *same*
try/rescue/catch structure as today's `execute_and_handle_result/2`
and returns a normalized outcome term as its result:

```
{:returned, result, duration_us}        — fun.() returned
{:raised, error, duration_us}           — rescue
{:exit, reason, duration_us}            — catch :exit
{:thrown_error, reason, duration_us}    — catch :throw, {:error, reason}
{:thrown, value, duration_us}           — catch :throw, other values
```

**Recording.** On `handle_info({task_ref, outcome}, state)` the
breaker pops `in_flight`, cancels the deadline timer, and maps the
outcome through the *identical* record-and-reply table
`execute_and_handle_result/2` implements today — `handle_success/1`
/ `handle_failure/2`, the same telemetry events with the same
duration/error fields, the same half-open `transition_ref` rules —
then `GenServer.reply(from, reply)`:

| Outcome | Record | Reply (Q-27 shapes, byte-identical) |
|---|---|---|
| `{:returned, result, _}` | success | `{:ok, result}` |
| `{:raised, error, _}` | failure (error) | `{:error, error}` |
| `{:exit, reason, _}` | failure (reason) | `{:error, {:exit, reason}}` |
| `{:thrown_error, reason, _}` | failure (`{:error, reason}`) | `{:error, reason}` |
| `{:thrown, value, _}` | failure (`{:throw, value}`) | `{:error, {:throw, value}}` |

On `handle_info({:DOWN, task_ref, :process, _pid, reason}, state)`
with an `in_flight` entry still present (the wrapper died without
returning — possible only via an external kill, since the wrapper
catches everything): record failure with `reason`, reply
`{:error, {:exit, reason}}`, clear probe bookkeeping. A `:DOWN`
arriving after the outcome was processed is ignored. Unknown-ref
outcome messages are logged and dropped (the Q-27 catch-all
`handle_info` stays, *below* the new clauses, for genuinely unknown
messages).

**Half-open interaction.** Any attempt started while the breaker
is `:half_open` is a probe: the claim sets `transition_ref`
exactly as today, the in-flight entry carries it, and completion
applies today's clearing rules in the outcome handler (success:
the half-open partial-success rule; failure: `handle_failure/2`
clears it). **Single-flight:** while a probe is in flight, further
`{:call}` messages reply `{:error, :circuit_breaker_open}` — the
same shape as today's transition-in-progress reply. In `:closed`,
attempts may overlap [RP6]: recording order becomes completion
order, and an outcome that completes *after* the circuit has
opened still records — counts and health move, but a success
recorded while `:open` does **not** close the circuit; closing
stays with the recovery/probe path (D8).

**Caller lost interest.** Nothing in the attempt path is linked
to the caller. If the caller dies or its call times out while an
attempt runs, the task completes anyway, the breaker records the
outcome, and `GenServer.reply/2` to the dead `from` is a no-op.
Stated plainly: **an attempt, once started, always completes and
is recorded, regardless of its caller** — unless the breaker
process itself dies mid-attempt, in which case the outcome is
lost with the incarnation that owned it (the task's result is
addressed to the dead pid). After §6's reparenting, a breaker
death is no longer causable by an attempt, a caller, or the
Service; the residual is a breaker crash from an unrelated cause,
whose restart zeroes that one breaker's state in any design.

## 5. The redesign — the deadline (Gate 2)

One named budget, enforced by the breaker, charged from attempt
start: config key `attempt_deadline_ms` (§7). At attempt start the
breaker records `System.monotonic_time(:millisecond)` and arms
`Process.send_after(self(), {:attempt_deadline, task_ref},
deadline)`. The deadline wraps the **whole** provider call —
connect, receives, 5xx backoff sleeps, and `Retry-After` sleeps
all run inside the task, so all of them are charged against the
same elapsed clock. On `{:attempt_deadline, task_ref}` with the
entry still in flight: the breaker terminates the task
(`Task.Supervisor.terminate_child/2`), records a failure with
reason `:attempt_timeout` [RP5], replies
`{:error, :attempt_timeout}`, and clears probe bookkeeping. The
killed task's `:DOWN` then finds no entry and is ignored; if the
outcome message was already queued ahead of the deadline message,
it is processed first and the deadline no-ops — the breaker is a
single process serializing its mailbox, so the race has exactly
one winner and both orders are specified.

This is also the whole answer to **D5 / Retry-After**: v1's
"accept the uncapped sleep" is refuted and stays refuted — but the
sleep no longer runs inside a capped `GenServer.call` in the
breaker process. It runs inside a task under an enforced deadline.
A server naming `Retry-After: 3600` buys exactly one sleep, cut at
the deadline, recorded as a failure, chain advances. No provider
module changes. (The providers' wasted final-429 sleep — sleeping
before the `retries_left == 0` clause returns — is inside the
deadline and bounded by it; removing it is a provider-side nicety,
explicitly out of scope.)

The client side of `call/3`: `GenServer.call(via, {:call, fun},
deadline + @reply_margin_ms)` with `@reply_margin_ms` a named
module constant of 5,000 [RP4]. In healthy operation the reply
arrives at or before the deadline (the breaker replies in the same
instant it records); the margin is scheduling slack only, and its
expiry means the breaker itself is wedged or dead — an exit the
Service's chain task catches (§6).

## 6. The redesign — Service side: the chain goes async

Gate 6 names the Service explicitly, and Gate 7 forbids treating
its public 30 s as the same defect one level up. The Service
therefore stops running the provider chain inside `handle_call`:

- `handle_call({:analyze, episode, opts}, from, state)` and
  `handle_call({:route_episode, episode_map}, from, state)` each
  start a **chain task** under the same `BreakerTaskSupervisor`
  [RP1] running today's `do_analyze/2` / `route_to_provider/3`
  logic unchanged (episode conversion, `Memory.store`, rate-limit
  check, provider ordering, `attempt_providers/4`) against a
  snapshot of `state.providers`, stash `pending[task_ref] = from`,
  and return `{:noreply, state}`.
- Each `Breaker.call/3` inside the chain is wrapped in
  `catch :exit` → the exit is converted to the breaker's own exit
  reply shape, `{:error, {:exit, reason}}`, so `attempt_providers`'
  existing `{:error, reason}` clause advances the chain uniformly.
  This catch is a backstop: the breaker's deadline (§5) is
  expected to fire first and return a value; the catch exists for
  a dead/wedged breaker, so its timeout can never kill the chain —
  and the chain task is in any case expendable and linked to
  nothing.
- On the chain task's result message, the Service runs
  `update_stats/2` (unchanged) and `GenServer.reply(from, result)`.
  On a chain-task `:DOWN` with no result (the chain died outside
  its catches — e.g. `Memory.store` exiting), the Service replies
  `{:error, {:chain_task_exit, reason}}` [RP5] and records a
  failed request in stats. A caller that already gave up is a
  no-op reply, exactly as on the breaker side.
- `stats/0` and `health_check/0` stay synchronous and now answer
  *during* attempts — the single-mailbox wedge Gate 7 named is
  gone for internal consumers (`Health.Collector`,
  `ControlSupervisor`). Stats semantics note: counters now move
  at chain completion, not submission.
- **Gate 4 fixes**, independent of the async shape: the two
  `try/rescue` wrappers around `GenServer.call` —
  `get_provider_order`'s `get_state` (`service.ex:296`) and
  `health_check`'s `get_state` (`service.ex:155`) — become
  `catch :exit` with the same fallback values. No `rescue` may
  absorb a `GenServer.call` anywhere in the touched files.

## 7. Parenting (Gate 6's unlink, specified) and the budget

**Breakers.** New module **`Cybernetic.VSM.System4.BreakerSupervisor`**
[RP2]: a plain `Supervisor`, `one_for_one`, whose children are the
four provider breakers as static specs with the exact opts
`init_circuit_breakers/1` uses today (`failure_threshold: 3`,
`success_threshold: 2`, `timeout_ms: 30_000`), each
`:permanent`. It is a direct child of `Cybernetic.Supervisor` in
`application.ex`, immediately **before** `{Cybernetic.VSM.System4.Service, []}`
(currently :232) and after the breaker Registry (:176-177).
`Service.init/1` no longer starts breakers; `init_circuit_breakers/1`
is deleted. Consequences, stated: a Service death restarts the
Service alone and breaker state survives it; one breaker's death
zeroes only its own state; a `Breaker.call` to a provider with no
breaker under the supervisor exits `{:noproc}` in the chain task,
is caught, and that provider is skipped as failed (the app tree
and the supervisor use the same default provider list, so this is
a test-setup/misconfiguration path, not a production one). The
minimal test tree is untouched — it boots neither the Service nor
the breakers today (verified in `minimal_test_children/0`), and
tests start both under `start_supervised!` as they already start
the Registry, `RateLimiter`, and `Memory`.

**Task supervisor.** `{Task.Supervisor, name:
Cybernetic.Core.Resilience.BreakerTaskSupervisor}` [RP1] as a
direct child of `Cybernetic.Supervisor` beside the breaker
Registry — the in-repo precedent is `AlertDeliverySupervisor`
(`application.ex:395`). It hosts breaker attempt tasks and Service
chain tasks: one supervisor for the whole attempt path.

**The budget (Gates 2 and 8).** One source of truth, in
`config/config.exs` under `:cybernetic, Cybernetic.VSM.System4.Service`
— and *not* the pre-existing `budget:` option passed into
`module.analyze_episode/2`, which is the S3 token budget, a
different DP (Gate 8):

- `attempt_deadline_ms`, default **250_000** [RP3]. Sizing, from
  §1's table: the longest *bounded* provider path is Ollama's
  ≈242 s; the Anthropic shape's is 194 s. 250 s covers every
  bounded path with margin and is the only bound on the unbounded
  ones. The number is a policy constant with its arithmetic
  printed beside it — **not** code-derived from provider
  constants; v1 D2's no-drift claim was false and is not revived.
  If provider timeouts are raised, this constant must be raised
  by hand; the config comment says so.
- `request_timeout_ms` (the public `analyze_episode/1` /
  `route_episode/1` call timeout, replacing the bare
  `@default_timeout 30_000`), default **4 × attempt_deadline +
  10_000 = 1_010_000** at the defaults [RP3]. Gate 7's treatment:
  this is a *caller-patience* bound, not a processing bound. A
  caller whose patience expires exits with the nested timeout
  shape and nothing else happens — the Service continues, the
  chain completes, counters and breaker state update. The default
  is sized so a caller who simply waits *can* receive a
  full-length slow chain's result; operators may configure it
  shorter with exactly the Gate 7 semantics.

## 8. Boundary with Q-28 (unchanged, survives as C11)

The Router path (`router.ex`) does not use `Breaker.call` at all —
no `AdaptiveCircuitBreaker` reference, no `GenServer.call`; it
calls `module.analyze_episode(episode, provider_opts)` directly
(`router.ex:184`) in its caller's process. This design does
nothing for that path. **One boundary item is queued, not folded
in:** the Router's own slow-leg exposure (its attempts run in the
caller's process bounded only by provider HTTP timeouts — a
stall, not a kill) is Q-28's D7 item, to be created when Jay
rules Q-28's v2. Nothing in this build touches `router.ex`.

## 9. Decisions for Jay (v1's list, revised where the WC killed its premises)

- **D1 — Fix shape (REVISED).** V1's B-vs-C choice is void: B is
  refuted, C-as-sketched is insufficient. The choice now: **the
  structural redesign (§§4–7)** — the only option before you that
  passes Gate 6 — vs closing Q-29 as won't-fix with the kill
  chain documented. *Recommended: the redesign.*
- **D2 — The budget (REVISED).** One named attempt deadline,
  default 250_000 ms sized from the true maximum bounded path
  (Ollama ≈242 s), arithmetic printed beside the constant,
  explicitly *not* code-derived. *Recommended.* (V1's
  ≈200 s / derived-in-code version is dead with its arithmetic.)
- **D3 — The public 30 s (REVISED).** Raise it to the named
  chain budget (`request_timeout_ms`, §7) in the same build —
  now safe because the Service is async and cannot be wedged by
  its own chain — with Gate 7's caller-patience semantics stated
  either way. *Recommended: raise in this build.* Leaving it at
  30 s is survivable post-redesign (client dies, work completes)
  but means the synchronous API can never return a slow success.
- **D4 — `call/3`'s 5 s default (REVISED).** The WC weakened
  keep-and-document (C15: the default *is* the bug's delivery
  mechanism). V2: **remove the default** — `call/3` takes the
  deadline as a required argument and `call/2` ceases to exist,
  so omission is a compile-time absence, not a runtime surprise.
  Priced cost: ~20 call sites in
  `adaptive_circuit_breaker_test.exs` and
  `adaptive_circuit_breaker_backoff_test.exs` that use `call/2`
  today gain an explicit deadline argument (mechanical; the Q-27
  behaviour assertions are untouched). *Recommended: remove.*
- **D5 — 429 `Retry-After` (REVISED).** V1's "accept uncapped"
  is refuted and withdrawn. The v2 mechanism bounds it by
  relocation: the sleep runs inside the attempt task under the
  breaker-enforced deadline, charged from attempt start; no
  provider changes. *Recommended.* The alternative — also
  patching the four providers to skip the post-final-attempt
  sleep — is priced (4 modules, small) and *not* recommended for
  this build; the deadline already bounds the harm.
- **D6 — Service execution shape (NEW).** Async chain (§6) vs a
  synchronous chain with caught breaker-call exits. The
  synchronous variant passes Gate 6 narrowly (nothing dies,
  outcomes record) but leaves the Service's single mailbox wedged
  for every long attempt — `stats/0` and `health_check/0` callers
  keep timing out behind it — and makes D3's raise unsafe.
  *Recommended: async chain.*
- **D7 — Breaker parenting (NEW).** The static
  `BreakerSupervisor` of §7 vs a `DynamicSupervisor`. The
  provider set is fixed at boot, so static specs are auditable
  and sufficient; dynamic buys nothing here. *Recommended:
  static `BreakerSupervisor`.*
- **D8 — Recording while open (NEW, forced by async completion).**
  An attempt that completes after its circuit opened still
  records its outcome; a success recorded while `:open` moves
  counts/health but does not close the circuit. The alternative —
  discarding late outcomes — would violate Gate 6's "record that
  attempt." *Recommended: record, don't close.*
- **D9 — Deadline outcome shape (NEW).** A distinct shape —
  reply `{:error, :attempt_timeout}`, failure recorded under
  `:attempt_timeout` — vs reusing an existing reason (e.g. the
  providers' `:timeout` family), which would make breaker
  deadlines indistinguishable from provider receive-expiry in
  logs, telemetry, and the Q-28 classification table.
  *Recommended: distinct.*

## 10. Reviser picks (all mine, all visible — rule on any of them)

- **RP1 — Task supervisor:** one new
  `Cybernetic.Core.Resilience.BreakerTaskSupervisor`, root child
  beside the breaker Registry, hosting *both* breaker attempt
  tasks and Service chain tasks (one supervisor for the attempt
  path; the per-purpose alternative would add a second supervisor
  for chain tasks alone).
- **RP2 — Breaker supervisor:** name
  `Cybernetic.VSM.System4.BreakerSupervisor`, static child specs,
  root child immediately before the Service.
- **RP3 — Budget numbers:** `attempt_deadline_ms` default
  250_000; `request_timeout_ms` default = 4 × deadline + 10_000
  (1_010_000 at defaults). The *shapes* are D2/D3; the exact
  round numbers are mine.
- **RP4 — Reply margin:** client wait = deadline + 5_000 ms,
  a module constant in the breaker.
- **RP5 — New atoms/shapes:** `:attempt_timeout` (deadline
  outcome) and `{:error, {:chain_task_exit, reason}}` (chain
  task death). The *distinctness* of the first is D9; the
  spellings are mine.
- **RP6 — Closed-state concurrency:** uncapped in-flight attempts
  per breaker in `:closed` (single-flight only for half-open
  probes). Justification: the production path issues attempts
  serially from one chain at a time per provider; a cap would be
  a queue, and a queue is a mailbox by another name.
- **RP7 — Test-plan concrete numbers** in §11 (stub delays,
  configured deadline/timeout values) — chosen for determinism
  and bounded suite time, not derived from the design.
- **RP8 — Config placement:** both keys under
  `:cybernetic, Cybernetic.VSM.System4.Service` in
  `config/config.exs`, read by the Service and passed explicitly
  to `Breaker.call/3` (the breaker itself stays config-free).

## 11. Test plan (Gate 9; fast reproduction kept and extended)

Seams: provider `base_url` config (the Q-27 route), proxy env
scrubbed per the Q-27 G2 condition, `async: false`. All
assertions on process survival monitor **specific pids** captured
before the attempt (Service pid; all four breaker pids via the
Registry) — a supervisor restart can never satisfy them. Added
suite time is bounded (~60 s, RP7).

1. **Reproduction-red on pristine `2a5e070`:** delay-stub
   (accepts, sleeps 6 s, then responds) behind one provider's
   `base_url`. Assert: the external caller of `analyze_episode/1`
   receives the **nested** exit shape
   `{{:timeout, {GenServer, :call, _}}, {GenServer, :call, _}}`;
   the Service pid is dead; the breaker pids are dead. (Mirrors
   WC's M2 execution, with Gate 9's shape and pid corrections.)
2. **Green — slow success inside the deadline:** stub delay 8 s;
   test config `attempt_deadline_ms` 20_000,
   `request_timeout_ms` 30_000. Assert: the caller receives the
   provider's value; Service pid and all four breaker pids are
   the *same pids*, alive; the attempt is recorded (the used
   breaker's `success_count` moved).
3. **Green — exceeding the public timeout (Gate 9's case):**
   same stub; `request_timeout_ms` configured to 5_000, deadline
   still 20_000. Assert: the caller exits with the nested timeout
   shape at ~5 s; the Service pid and all breaker pids stay
   alive; the attempt still completes and records (poll
   `get_state` until `success_count` moves); a subsequent fast
   `analyze_episode/1` succeeds against the same pids.
4. **Green — overrun past the deadline (Gate 6's case):** 429
   stub answering `Retry-After: 120`; `attempt_deadline_ms`
   configured to 3_000. Assert: the chain returns (advance or
   honest exhaustion) in deadline-scale time, not 120 s; Service
   pid and **all four** breaker pids alive and identical; the
   overrunning breaker's `failure_count` moved with the deadline
   outcome recorded; the three sibling breakers' counters are
   untouched.
5. **Retry-clause evidence:** a 500-stub exercises the 5xx
   backoff path (the retry loop a closing stub never enters —
   `:closed` is the non-retry clause and proves nothing about
   retries); with the deadline configured below the full backoff
   sequence, the attempt is cut mid-backoff and recorded as the
   deadline outcome.
6. **Q-27 regression battery:** both Q-27 acceptance tests pass
   with assertions unedited (their *setups* gain the
   `BreakerSupervisor` start, §12); the throw/half-open/stray-
   message breaker tests pass, with `call/2` call sites updated
   per D4 and no assertion changed.
7. Suite accounting vs the current 23-name baseline; BOOT_OK
   soak.

## 12. Build bars (for the future build)

- Reproduction-red (§11.1) executed on pristine `2a5e070` before
  any lib change, under the G2 scrubbed-env condition, asserting
  the nested exit shape and pid deaths.
- Gate 6's green bar (§11.4) passes: overrun → Service alive,
  sibling breakers alive, attempt recorded on the overrunning
  breaker's counters.
- Q-27 reply shapes byte-identical in behaviour across all five
  outcome kinds (§4's table), including the half-open throw case
  (WC gate G5's test, carried from Q-27).
- **Restated honestly:** v1's bar "both Q-27 acceptance tests
  pass unedited" cannot survive reparenting — their setups start
  the Service and rely on `init/1` starting the breakers. The v2
  bar is: setups gain exactly one `start_supervised!` line for
  `BreakerSupervisor` (same pattern in
  `service_network_error_test.exs`,
  `budget_choke_point_test.exs`, `s4_multi_provider_test.exs`);
  every assertion in those files is unedited.
- No `rescue` wraps a `GenServer.call` in the touched files
  (grep bar); no timeout in the changed path remains an unnamed
  literal (grep bar); `call/2` has zero remaining call sites if
  D4 is adopted.

## 13. Must-NOT list

- **No `:infinity` anywhere** — not as a call timeout, not as a
  deadline, not as a default. An unbounded wait converts a slow
  provider into a permanently wedged caller with no signal; any
  layer ever set unbounded must be a named, deliberate config
  choice, never a default. (Survives from v1, C17.)
- No change to Q-27's throw/exit/raise semantics or reply shapes
  (§4's table is the contract).
- No Router-path changes (Q-28's territory, §8).
- No masked success: a chain that exhausts still returns
  `{:error, "No providers available"}`; a deadline outcome is a
  recorded failure, never a fabricated result.
- No provider-timeout reductions to fit the breaker (Option D's
  rejected direction, C17).
- No silent discarding of late outcomes (D8) and no closing of
  an open circuit from a late success.
- No reuse of the `budget:` option name for the time budget
  (Gate 8).
