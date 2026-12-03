# Q-29 WC Review — Breaker call-timeout mismatch design

Cross-family weaponized-curiosity refutation pass on `Q29-DESIGN.md`
(census at main `2a5e070`), run 2026-12-02 under Jay's ruling: WC first
on all seven queue designs, each reviewed from a genuinely different
model family than the designer. The design was written by a
Claude-family agent; this seat is **xAI Grok** (Grok Build CLI 1.0.92,
session `current_model_id: grok-4.7` / `model_id: grok-4.7-build`,
signed in as straughterguthrie@gmail.com).

**Seat output, verbatim:** `wc-q29-probes/grok-raw-output.txt`
(16,830 bytes). Brief as sent: `wc-q29-probes/grok-brief.md`.
Run history, disclosed: the first invocation was killed by a runtime
restart ~12 min in, leaving only a 229-byte preamble (preserved as
`wc-q29-probes/grok-raw-output.attempt1-stub.txt`); the seat was
re-run with the identical brief and completed. No other family was
substituted at any point.

**Headline:** the design's kill chain survives refutation; its
arithmetic and its recommendation do not. **7 SURVIVES · 6 WEAKENED ·
4 REFUTED** of 17 claims. The seat's one-line summary: *"The 194 s
headline does not survive the retry clauses. The 5 s kill of the
Service and its linked breakers does. Option B lengthens that fuse
and leaves it armed."*

---

## 1. The Grok seat's verdicts (attributed; full text in the raw output)

### REFUTED

- **C2 — the worst-case arithmetic (~194 s; ~104 s receive-hang;
  ~21–39× mismatch).** The terms are not one path. The retry clauses
  partition outcomes: only `%HTTPoison.Error{reason: :timeout}`
  (receive expiry) retries, with **no sleep**; backoff sleeps attach
  **only** to the 5xx clause; a connect expiry returns
  `:connect_timeout`, which falls into the generic clause and is
  **not retried at all**. So: receive-hang is 3 × 30 s = **90 s, not
  104** (the design added 5xx backoff to a path that never sleeps);
  a connect blackhole is **30 s once**; 194 s is constructible only
  on the 5xx path (stacked arrival + 2+4+8 s backoff), not as the
  generic bound §2 presents; and because hackney's `recv_timeout`
  is a per-receive **inactivity** timeout, a dribbling peer makes
  the true worst case **unbounded** — no finite mismatch factor
  exists. Honest bounded ratios vs the 5 s cap: 6× / 18× / 36× /
  ~39× depending on path — the published 21–39× pair matches none
  of them.
- **C5 — the §3.1 get_state degradation claim.** Two independent
  kills. (a) Topology: the Service is one GenServer; ordering and
  the breaker call are the same `handle_call`, so the Service can
  never be inside `GenServer.call` to the breaker and also reach
  `get_state` — the next analyze sorts only after the attempt has
  returned. (b) Mechanism: `GenServer.call` timeout is an **exit**;
  the sort site's `try/rescue` catches exceptions only, so the
  `%{state: :closed, health_score: 1.0}` fallback is dead code for
  timeouts and `:noproc` — a real `get_state` timeout would kill
  the Service, not degrade the sort.
- **C12 — the recommendation (Option B over C).** B keeps `fun.()`
  inside the linked breaker's `handle_call` and passes a bigger
  integer; any overrun (uncapped Retry-After, dribble) re-fires the
  identical kill chain — B "lengthens the fuse and leaves it
  armed." Using the Q-27 catch contract as the reason to keep the
  kill is sunk cost: that contract is a regression lock, not a
  structural argument. The seat also refuses C as sketched: a task
  around `fun.()` alone does not save the Service (its own call
  still times out uncaught) nor unlink the breakers — C earns the
  pick only with the Service-side `catch :exit` and breaker
  parenting specified.
- **C14 — D5 (leave Retry-After uncapped).** The sleep runs inside
  `fun.()`, inside the capped call, on **every** 429 — including
  the third, before the `retries_left == 0` clause returns. A
  server-named sleep larger than the budget is the original bug
  wearing a provider's clothes; "caller-side cap vs provider-side
  behaviour" is a distinction without a mechanism.

### WEAKENED

- **C3 — the ~13 min chain / "three of four budgets" framing.** The
  13 min multiplies the refuted 194 s by four, and the fourth chain
  member is Ollama, whose shape the design itself excludes; three
  shared-shape receive-hangs are 270 s before Ollama is reached.
  Also latent, not live: today the first slow attempt aborts the
  walk, so the chain never runs.
- **C8 — "no result recorded" + the dead-mailbox sentence.** The
  recording claim holds (accounting runs only on the reply path).
  The mailbox sentence is false: a dead pid has no mailbox, and
  synchronous `HTTPoison.post` is the breaker process running
  hackney, not a late message to a corpse.
- **C9 — supervisor restart / "total loss."** The no-link
  counterfactual is correct OTP. But the design cites no child
  spec for the restart claim, and "total loss of breaker memory"
  overreaches: `Memory.store` runs inside the fun **before** the
  provider call and survives the kill.
- **C13 — D3's "same defect one level up."** The public-30 s mode
  is a different failure, not the same defect: a client timeout is
  a monitor expiry, not a link — the Service keeps running, the
  breaker **does** record, the reply is discarded. What B-without-D3
  buys is a wedged single-mailbox Service and dying queued clients,
  not a state wipe. Still an outage; mislabelled in the design.
- **C15 — D4 (keep + document the 5 s default).** The default is
  the bug's delivery mechanism; the next caller that omits the
  timeout reintroduces C6–C7. A moduledoc warning changes nothing
  at `timeout \\ 5000`.
- **C16 — the §8 test plan.** The 6 s stub proves the kill but
  nothing about retries, backoff, 429, or the public 30 s (6 < 30),
  so the green test stays green if D3 is skipped; "receives the
  `{:timeout}` exit" pattern-matches the wrong shape for the
  external caller (see C6 below); "the Service is dead" races the
  supervisor restarting the registered name; and a stub that
  *closes* produces `:closed`, the non-retry clause — the green
  test never enters the retry loop the census is about.

### SURVIVES

- **C1** — `call/3` defaults to 5,000 ms; the sole `lib/` caller
  passes no timeout; every attempt is caller-capped at 5 s.
- **C4** — the wrapped fun executes inside the breaker process,
  blocking its mailbox for the attempt's whole duration.
- **C6** — at 5 s the Service terminates mid-`handle_call` with the
  timeout exit. (Seat's correction, accepted: "raises" is the wrong
  verb, and the **external** caller sees the nested shape
  `{{:timeout, {GenServer, :call, _}}, {GenServer, :call, _}}`,
  which the design's §8.2 assertion does not state.)
- **C7** — the fate chain: breakers `start_link`ed from the
  Service's `init/1`, neither module traps exits, the Service's
  exit kills all four breakers including the one mid-attempt; **the
  attempt dies with its breaker.**
- **C10** — `timeout_ms: 30_000` at breaker start is not the call
  timeout; Ollama inherits the same 5 s cap via the same path.
- **C11** — the Router path uses no breaker; this fix does not
  cover it (Q-28's boundary stands).
- **C17** — Option D stays rejected; no `:infinity` default. Both
  constraints stand.

### The seat on B vs C, in its own words (condensed)

"Reject B." Under B with the public timeout deferred, the failure
mode changes shape (client exits at 30 s, Service survives, queued
callers die on their own timers) but remains an outage; with the
chain budget raised, one slow chain occupies the only Service
process for minutes, and any overrun past the derived guess kills
Service + breakers exactly as today. C is "the right direction and
the sketch does not yet earn it": v2 may pick C only if task
supervision, the Service's `catch :exit` on the breaker call, and
the breaker parent are specified so a timeout records the outcome
and leaves the other breakers' counters in place. A and B are "one
design: same kill, different literal," and D2's "derived so it
cannot drift" is false while providers keep their own constants.

---

## 2. Orchestrator verification (my own checks, separate voice)

I re-derived or grep-verified every load-bearing factual claim in
the seat's review. Results:

- **Retry-clause table — CONFIRMED from source.** At `2a5e070`,
  `anthropic.ex` `make_request_with_retry/5`: the `:timeout` clause
  recurses with **no** `:timer.sleep`; the ≥500 clause sleeps
  `exponential_backoff(4 - retries_left)` (2 s, 4 s, 8 s = 14 s,
  5xx only); the 429 clause sleeps `get_retry_delay/1` **before**
  recursing, including the recursion that lands on the
  `retries_left == 0` clause (three sleeps for three tries); every
  other `HTTPoison.Error` returns `{:error, {:network_error, _}}`
  immediately. The design's §2 presentation of backoff as a generic
  per-retry cost is wrong as written.
- **`:connect_timeout` atom — CONFIRMED in the locked dependency.**
  amcp's `mix.lock` pins hackney **1.25.0** / httpoison **2.2.3**;
  hackney 1.25.0 source (`hackney_connect.erl:236,279`,
  `hackney_happy.erl:63,85,97`) returns `{error, connect_timeout}`
  on connect expiry — an atom the provider's `:timeout` clause does
  not match. A connect blackhole is therefore one ~30 s attempt,
  never three. (Checked against a same-version hackney checkout on
  this VM; the atom is version-stable hackney behaviour.)
- **Receive-hang = 90 s, not 104 s — CONFIRMED arithmetically**
  from the clauses above (3 × 30 s, zero sleeps on that path).
- **`recv_timeout` is per-receive inactivity — CONFIRMED**
  (hackney 1.25.0 `hackney_response.erl`: each `recv` is given the
  full `recv_timeout`). The dribble consequence follows: the true
  worst case is unbounded, which strengthens the defect's severity
  while destroying the design's finite factor.
- **C5 refutation — CONFIRMED on both legs.** `service.ex:296`
  wraps `get_state` in `try/rescue` only; Elixir `rescue` does not
  catch exits, and a `GenServer.call` timeout is an exit. The
  serialization leg also holds for the Service's own ordering.
  **My addition, which narrows the refutation's blast radius:**
  external `get_state` callers do exist — `Health.Monitor`
  (`monitor.ex:196`, via a `catch :exit` wrapper per the Q-26
  census) and the edge gateway plug
  (`edge/gateway/plugs/circuit_breaker.ex:58`), plus a second
  Service site (`service.ex:155`). A blocked breaker therefore does
  stall real second processes; what is refuted is the design's
  stated mechanism (Service ordering silently degrading through
  `rescue`), not the existence of any stall exposure. This is the
  seat's Gate 5, and it is correctly aimed.
- **Fate of the attempt — NOT disputed, so no new probe was run.**
  The seat attacked the chain link by link and let C4/C6/C7 stand,
  including "the attempt dies with its breaker." My mandate was to
  run the delay-stub probe if that claim were disputed; it was
  not. (The Q-27 WC pass had already executed the linked outcome
  on the pristine tree, as design §3.4 records.) I additionally
  re-verified the two grep-able premises myself: neither
  `adaptive_circuit_breaker.ex` nor `service.ex` contains
  `trap_exit`, and `git grep AdaptiveCircuitBreaker.call` over
  `lib/` at `2a5e070` returns exactly one hit (`service.ex:319`).
- **Caller/Router census — CONFIRMED.** `router.ex` at `2a5e070`
  contains no `AdaptiveCircuitBreaker` reference and no
  `GenServer.call`; it calls `module.analyze_episode/2` directly
  in its caller's process.
- **One qualification of the seat:** its C3 aside calls Ollama
  "5 s / 60 s" — `ollama.ex` in fact carries two option pairs
  (5_000/5_000 at :104 and 60_000/60_000 at :242-243), as the
  design cited. The seat's substantive point (do not multiply the
  Anthropic shape by chain length) is unaffected.
- **Seat quality:** not shallow. The review is code-cited
  throughout, its arithmetic re-derivation is clause-level, and
  three of its refutations (C2, C5, C14) turned on facts I
  independently confirmed from source after the fact. Its C12
  attack cuts both ways — it rejects B *and* refuses C as
  sketched — which is the shape of a real refutation, not a
  rubber stamp for the alternative.

---

## 3. Gates for v2 (the seat's list, adopted as the review's output)

A Q29-DESIGN v2 must satisfy all of the following before a build is
put to Jay. (Seat's numbering preserved; bracketed notes are my
verification status, not amendments.)

1. Recompute every duration from the clauses: connect expiry is
   one shot; receive expiry retries with no sleep; backoff is
   5xx-only (2+4+8 s); 429 is three uncapped sleeps; `recv_timeout`
   is inactivity. Publish no single "worst case" that mixes paths.
   *[Verified as the correct clause model — §2 above.]*
2. Put a real deadline around the provider call — covering
   connect, receive, 5xx backoff, and Retry-After, charged against
   time already spent. Confirm the reason atoms on the locked
   HTTPoison/hackney versions. *[Atoms confirmed for hackney
   1.25.0 — §2.]*
3. Include Ollama's timeouts and its actual retry function in the
   same table; do not multiply the Anthropic shape by
   `@provider_rules` length.
4. No `rescue` may be used to absorb a `GenServer.call`. Any
   fallback around `get_state` or `call` must be `catch :exit`.
5. State who calls `get_state` while a fun is in flight (the
   Service cannot); drop the silent-degrade claim or name a real
   second process. *[Candidates exist — Monitor, gateway plug —
   v2 must name and analyse them.]*
6. The approved design must keep the Service and the other
   breakers alive when one attempt overruns, and must record that
   attempt. A larger timeout inside the linked breaker does not
   pass. If the design is C: name the task supervisor, catch the
   Service's call exit, and stop implying a task alone unlinks
   the breakers. Preserve Q-27 reply shapes under test — without
   using that as a reason to skip the structural fix.
7. Treat the public 30 s as its own failure mode (client dies,
   Service continues, counters update, `route_episode` queues
   behind the same process), not as "Q-29 one level up."
8. One source of truth for the time budget; do not reuse the
   existing `budget:` option already passed into
   `module.analyze_episode/2`.
9. Tests or no build: the red case on pristine `2a5e070` must
   match the nested external exit shape and monitor specific pids
   (a supervisor restart must not be able to flake "process is
   dead"); the green case must exceed the **public** timeout, not
   merely 6 s against 5 s, and show the Service pid and all
   breaker pids alive with a counter moved; a separate case must
   exceed the proposed budget via Retry-After or a stall and
   still not wipe the other breakers. A closing stub exercises
   `:closed`, which does not retry — it is not evidence about the
   retry loop.
10. Cite the Service child spec before claiming a restart zeroes
    state; account for `Memory.store` having already run. Standing
    constraints unchanged: no `:infinity` default, no shrinking
    provider timeouts to 5 s, no Router edits, no change to the
    exhausted-chain error.

**Net effect on the queue item:** Q-29's defect is confirmed and,
on the unbounded paths, worse than the design stated — but the
design's recommendation (Option B) is refuted, and its Option C is
not yet buildable as sketched. The v2 design task is a structural
fix per Gate 6, with the arithmetic rebuilt per Gates 1–3.
