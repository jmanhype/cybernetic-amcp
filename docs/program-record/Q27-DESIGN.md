# Q-27 Design — S4 Service: a provider error kills the caller (and the breaker, and the Service) instead of degrading to fallback

**Queue:** Q-27 (`amcp-m9w6`), OPEN. Seeded 2026-11-30 by the Q-24 merge: un-gating the two S4 analysis tests exposed this defect, which the RateLimiter `:medium` crash (Q-24) had been masking — the `:medium` CaseClauseError fired before any provider call returned.
**Repo:** jmanhype/cybernetic-amcp @ `638441d` (verified in the `amcp-merge` worktree before census — the shared clone's checkout was not used).
**Date:** 2026-11-30 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Charter:** the two un-gated tests — `test/integration/s4_multi_provider_test.exs:208` ("end-to-end episode analysis with provider fallback") and `:334` ("telemetry events are emitted during analysis") — fail with `bad return value: {:error, {:network_error, {:tls_alert, {:unknown_ca, …}}}}` exiting at `service.ex:67`. Both tests are written to accept an honest failure: the first wraps the call in a `case` that logs any `{:error, reason}` as acceptable (:248-251), the second ignores the return value and asserts only that telemetry arrived (:361). **The defect is not that analysis fails in this environment — it is that the caller receives an exit instead of a value, and two processes die.**

**Headline:** the root cause is a one-clause contract mismatch at the Service↔breaker seam, and it is **not** network-specific and **not** TLS-specific: *every* provider error return through the Service path takes it. The observed TLS payload is only this VM's instance.

---

## 0. Census — the full call chain at `638441d`

`Service.analyze_episode/2` (`lib/cybernetic/vsm/system4/service.ex:66-67`) is a `GenServer.call` to `handle_call({:analyze, …})` (:122), which runs `do_analyze/3` (:345) → `route_to_provider/3` (:217) → `attempt_providers/4` (:315). The Service is supervised (`lib/cybernetic/application.ex:232`) and its provider order comes from `@provider_rules` (:14-20) — for a `:policy_review` episode (the fallback test's kind), task type `:reasoning`, order `[:anthropic, :openai]`.

`attempt_providers/4` wraps each provider call in `AdaptiveCircuitBreaker.call/3` (service.ex:319). The wrapped fun (service.ex:319-333):

```elixir
fn ->
  Memory.store(episode.id, :system, "Routing to #{provider}", %{provider: provider})

  case module.analyze_episode(episode, budget: budget) do
    {:ok, result} -> Map.put(result, :provider, provider)
    error -> throw(error)        # service.ex:329
  end
end
```

On `{:ok, _}` from the breaker, or on `{:error, :circuit_breaker_open}` / `{:error, reason}`, `attempt_providers` recurses into the next provider (service.ex:335-341) — **the fallback logic exists and is written correctly**. It is simply never reached on a provider error, for the reason in §1.

The provider leg (Anthropic, first in the chain): `analyze_episode/2` → `do_analyze_episode/2` (anthropic.ex:152) → `make_anthropic_request/1` (:355) → `make_request_with_retry/5` (:379), where an HTTPoison transport failure lands in the catch-all clause and becomes `{:error, {:network_error, reason}}` (anthropic.ex:408-410). `do_analyze_episode` returns that tuple as an ordinary value. Nothing raises; nothing is malformed — up to this hop the error is a well-formed `{:error, _}` return, exactly what the fallback code expects.

## 1. Root cause — the throw that nobody catches

`AdaptiveCircuitBreaker.execute_and_handle_result/2` (`lib/cybernetic/core/resilience/adaptive_circuit_breaker.ex:270-308`) is the breaker's only execution path (called from `handle_call({:call, fun}, …)` at :127, including the half-open recovery path). Its error handling is:

- normal return → `handle_success/1`, reply `{:ok, result}`
- `rescue` (raised error) → `handle_failure/1`, reply `{:error, error}`
- `catch :exit, reason` (:302-307) → `handle_failure/1`, reply `{:error, {:exit, reason}}`

**There is no `catch :throw` clause.** The Service's fun signals provider failure by *throwing* the error tuple (service.ex:329), and a throw matches neither `rescue` nor `catch :exit`. This was verified by execution, not inference (standalone replica, OTP 27.3.4 / Elixir 1.18.4, this VM): `throw({:error, {:network_error, :stub}})` inside the verbatim try/rescue/catch-`:exit` structure propagates uncaught.

What OTP then does with it is the recorded failure, verbatim: a value thrown out of a `handle_call` callback is treated by `gen_server` as the callback's return value. `{:error, {:network_error, _}}` is not a legal `handle_call` return, so **the breaker process terminates with `{:bad_return_value, {:error, {:network_error, _}}}`** — the exact "bad return value" text in the suite record. The Service's `GenServer.call` to the dead breaker raises that exit inside `Service.handle_call({:analyze, …})`, so **the S4 Service terminates with the same reason**, and the original caller of `analyze_episode/1` receives the exit at service.ex:67. Executed end-to-end in a two-GenServer structural replica of the two callbacks (no links): caller exit `{{{:bad_return_value, {:error, {:network_error, :stubbed}}}, {GenServer, :call, [:sim_breaker, …]}}, {GenServer, :call, [:sim_service, {:analyze}, 5000]}}`; **breaker alive = false, Service alive = false**.

Collateral facts, all consequences of the same clause:

1. **The breaker's failure accounting never runs.** `handle_failure/1` (adaptive_circuit_breaker.ex:340) is only reached via the rescue/`:exit` paths. A thrown provider error records nothing — no failure count, no health decay, no telemetry — before the process dies. On this path the breaker *cannot ever open*: it dies on the first provider error, at any `failure_threshold` (the Service configures 3, service.ex:187-193).
2. **The blast radius is the whole S4 Service, not one call.** The breakers are started with `AdaptiveCircuitBreaker.start_link` from `Service.init/1` (service.ex:187) — linked, unsupervised children of the Service. A breaker death and a Service death each imply the other (call-exit one way, link the other). Supervision restarts the Service (application.ex:232) and `init` re-creates all four breakers with zeroed state — so one provider's network error resets *every* provider's breaker history, and every in-flight analyze caller exits.
3. **The throw was a deliberate signal, not an accident.** The fun's `{:ok, result}` arm returns a bare result map, and the breaker's contract wraps normal returns as `{:ok, result}` — so the author used `throw` to route errors *around* the success wrapper, evidently expecting the breaker to convert a thrown `{:error, _}` into a failure reply (which `attempt_providers`' `{:error, reason}` clause is written to consume). The breaker honours that expectation for raises and exits, but not for throws. The mismatch is one clause wide.

## 2. Exposure — every provider, every error shape

- **All four HTTPoison providers produce the identical shape:** `{:error, {:network_error, reason}}` at anthropic.ex:410, openai.ex:280, together.ex:289, ollama.ex:287. Anthropic is merely first in most chains. The `ReqLLMProvider` stack (router-selected only when `:llm_stack` is `:req_llm_pipeline`) does not pass through the Service's provider map at all and is out of this item's scope.
- **Every error shape takes the throw path**, not just network errors: `{:error, {:http_error, status, body}}`, `{:error, {:json_decode_error, _}}`, `{:error, :max_retries_exceeded}`, `{:error, {:unexpected_response_format, _}}` — all are non-`{:ok, _}` returns, all hit service.ex:329. On a machine with perfect TLS but no valid API key, the same crash occurs with an `{:http_error, 401, _}` payload. The TLS `unknown_ca` in the suite record is this VM's payload, not the defect's boundary.
- **The declared contract already disagrees with reality:** the `LLMProvider` behaviour specifies `analyze_episode` returns `{:ok, map()} | {:error, atom()}` (`lib/cybernetic/vsm/system4/llm_provider.ex:46-47`), but every provider returns tuple reasons. (Decision D4.)
- **Breaker blast radius is one caller.** `AdaptiveCircuitBreaker.call/3` has exactly one call site in `lib/` — service.ex:319 (grep-verified). The breaker's other entry points (`record_success/1`, `record_failure/2`, `get_state/1`, used by health/alerts code) do not pass through `execute_and_handle_result/2`'s fun contract.

## 3. The adjacent Router path — same family, different defect, not charged

Production episode flow (`Cybernetic.VSM.System4.LLMBridge`, `llm_bridge.ex:45-59`) goes through `Router.route/2`, not the Service. That path never crashes: `Router.do_try_provider/5` (router.ex:170-199) calls the provider directly, returns its `{:error, _}` as a value, and rescues exceptions into classified atoms. But `Router.try_chain/4` only falls back for reasons in `[:rate_limited, :timeout, :invalid_response, :circuit_open]` (router.ex:134); a `{:network_error, _}` tuple hits the catch-all clause (router.ex:145-148) and is returned as a *permanent* failure — **no fallback on network errors, ever, on the Router path either**, just without the crash. This design flags it; whether it joins this build is Jay's (D3). It is a different consumer, a different contract, and "which reasons deserve fallback" is a policy question this census does not presume to answer for it.

Prior art for the honest-error shape, all in-repo: the Service's own client functions already convert a dead Service into `{:error, :service_unavailable}` with a deliberately narrow `:noproc` catch (service.ex:52-75, mop-up M3); the mop-up M2 fix made `route_episode/1` report outages instead of fabricating `{:ok, %{provider: nil, …}}`. The fix for Q-27 must land in that same register: a real fallback attempt, or an honest `{:error, _}` — never a fabricated success.

## 4. Environment boundary

- **Environment-independent (proven):** the entire seam mechanics — throw escape, `bad_return_value` termination, both processes dying, fallback pre-empted — reproduced with a stubbed `{:error, {:network_error, :stubbed}}` in a standalone replica (see §1). No network, no TLS, no API key involved.
- **Environment-independent (in-tree reproduction available):** each provider's `base_url` is an Application-env config seam (`Anthropic.get_base_url/0`, anthropic.ex:339-342; OpenAI's at openai.ex:417-420). Pointing it at a closed local port (`https://127.0.0.1:<closed>`) yields `{:error, {:network_error, :econnrefused}}` deterministically, with zero external network. (The connectors' Req.Test seam from backlog branch 5 does not apply here — these providers call HTTPoison directly, so the closed-port stub is the honest equivalent.)
- **Environment-dependent:** only the observed payload. This VM's egress is TLS-intercepted and stock Erlang SSL does not trust the proxy CA, so a real call to api.anthropic.com fails as `{:tls_alert, {:unknown_ca, …}}`. Nothing in the fix or its verification may depend on that payload, on live egress, or on API keys.

## 5. Fix options, priced

**Option A — Service-side: raise instead of throw.** Replace `throw(error)` at service.ex:329 with raising an exception carrying the reason; the breaker's existing rescue path records the failure and replies `{:error, exception}`, and `attempt_providers`' fallback clauses work unchanged (the chain-exhausted return is still `{:error, "No providers available"}`, service.ex:311-313, so the exception shape never reaches callers). *Cost:* 1 file (service.ex), ~5 lines plus an exception definition. *Price in semantics:* converts a value-level signal into exception flow; the breaker's telemetry records an exception type instead of the provider's reason; and the latent hazard remains — any future breaker caller that throws still kills the breaker. The seam stays broken; one caller stops poking it.

**Option B — Breaker-side: catch the throw (RECOMMENDED).** Add a `catch :throw` clause to `execute_and_handle_result/2` (adaptive_circuit_breaker.ex:270-308): a thrown `{:error, reason}` is recorded via `handle_failure/1`, emits the same failure telemetry as the rescue path, and replies `{:error, reason}` — the exact shape the sole caller already matches on. Any other thrown value is likewise recorded as a failure and replied as `{:error, {:throw, value}}` (value preserved, never mistaken for a provider error, never a success). The half-open recovery path in `handle_call({:call, fun})` calls the same function, so it gains the clause without separate work. *Cost:* 1 lib file, ~12 lines; new tests in the existing breaker test file. *Blast radius:* the wrapped-fun contract of a function with exactly one caller (§2); success and raise/exit behaviour byte-identical. *What it buys beyond the crash:* failures finally accumulate, so the breaker can reach its threshold and open — behaviour that is currently impossible on this path (§1.1) — and the Service's already-written fallback (service.ex:335-341) starts executing as designed.

**Option C — Provider-side normalization.** Make all four providers raise on transport failure, or flatten tuple reasons to atoms. *Cost:* 4 provider files + the behaviour spec. *Rejected as primary:* it does not repair the seam (any future `{:error, tuple}` from any provider re-arms the crash), and atom-flattening destroys the diagnostic payload (the TLS reason, the HTTP status) that the audit/telemetry layer exists to keep.

**Option D — Service-side: catch the exit around the breaker call.** Wrap `AdaptiveCircuitBreaker.call` in `attempt_providers` with a catch and move on to the next provider. *Rejected:* by the time the exit reaches the Service, the breaker is already dead and its state unrecoverable; the Service cannot restart it (it holds no pid — breakers are addressed by Registry via-name and owned by `init`), and widening catches inside `handle_call` contradicts the deliberate narrow-catch discipline recorded at service.ex:54-75. It treats the symptom in the wrong process and leaves a dead breaker behind.

**Option E — Return the error as a plain value from the fun.** Drop the throw; let the fun return `{:error, _}` and unwrap in `attempt_providers`. *Rejected on semantics:* the breaker treats every normal return as a success (`handle_success/1` — health *improves*, success count grows), so provider failures would make the breaker healthier and it would never open. Strictly worse than the status quo's honesty, despite looking like the smallest diff.

## 6. Recommendation

**Option B**, with the D2 throw contract. The mismatch lives at the breaker seam: the sole caller signals failure by throwing an `{:error, _}` tuple, the breaker's author handled the other two signal kinds (raise, exit) and missed this one, and OTP converts the miss into a process-killing `bad_return_value`. Fixing it there (a) repairs the contract for the caller that exists and any that follows, (b) restores the breaker's own purpose on this path — recording failures and opening at threshold, (c) activates fallback code that is already written and correct, and (d) touches one lib file whose wrapped-fun entry point has exactly one call site. Options A and B differ mainly in which side of the seam absorbs the mismatch; B is the side where the contract is defined.

## 7. Build scope and test plan (if approved)

**Files a build would touch:**

1. `lib/cybernetic/core/resilience/adaptive_circuit_breaker.ex` — the `catch :throw` clause in `execute_and_handle_result/2` only.
2. `test/cybernetic/core/resilience/adaptive_circuit_breaker_test.exs` — new throw-contract tests (below).
3. `test/cybernetic/vsm/system4/service_network_error_test.exs` — **new file**, the deterministic Service-level tests (below). The two acceptance tests in `test/integration/s4_multi_provider_test.exs` need no edits.
4. Only if D4 is ruled in: `lib/cybernetic/vsm/system4/llm_provider.ex:46-47` — callback spec `{:error, atom()}` → `{:error, term()}` (spec-only; no runtime change).

**Test plan:**

- **Acceptance (existing):** the two Q-27 tests (s4_multi_provider_test.exs:208, :334) pass. On this VM the expected post-fix flow is: Anthropic attempt → `{:network_error, {:tls_alert, …}}` recorded as a breaker failure → fallback to OpenAI → same → chain exhausted → `{:error, "No providers available"}` returned as a value; request telemetry fires before each HTTP attempt, satisfying :334.
- **New unit tests (breaker):** (i) a fun that throws `{:error, {:network_error, :stubbed}}` → `AdaptiveCircuitBreaker.call` returns `{:error, {:network_error, :stubbed}}`, the breaker is alive, and `get_state` shows `failure_count` incremented; (ii) a fun that throws a non-`{:error, _}` value → reply `{:error, {:throw, value}}`, failure recorded, breaker alive; (iii) threshold: with `failure_threshold: 3`, three consecutive thrown failures open the breaker and a fourth call returns `{:error, :circuit_breaker_open}` *without executing the fun*.
- **New unit tests (Service, deterministic):** start the Service with `providers: [:anthropic, :openai]` and both providers' `base_url` config pointed at a closed local port (§4). Assert: `analyze_episode/1` returns `{:error, "No providers available"}` (a value — no exit); the Service is alive; **both** breakers are alive with `failure_count ≥ 1` (proves the chain advanced past the first failure instead of dying on it — the fallback bar).

**Bars for the build:**

1. **Reproduction first (TDD, per repo AGENTS.md):** the new breaker throw test, run against pristine `638441d` before any lib change, fails with the `bad_return_value` exit — shown in the build report, not asserted.
2. Targeted: breaker test file fully green; the two acceptance tests pass; the new Service test file passes — all with no live network dependency (closed-port stubs + this VM's own TLS failure are both acceptable triggers; the assertions are on shapes and liveness, never on payloads).
3. Full suite: the 2 Q-27 names gone; failure set ⊆ the 23 baseline names in `failures-q24-merge.txt`; any extra handled under the flake-control protocol (tree-identity + isolation proofs, disclosed by name). Failure list saved as `failures-q27-branch.txt` / `failures-q27-merge.txt`.
4. BOOT_OK soak (`boot_check.exs`, `mix run --no-start`).
5. Honesty bar: on total provider failure the Service returns `{:error, _}` and nothing else — no `{:ok, _}` may be constructed on a failure path (grep-audited in the diff; pinned by the Service test's exact-shape assertion).

## 8. What the fix must NOT do

- **No masked success.** No `{:ok, %{provider: nil, content: …}}`-style fabrication anywhere (mop-up M2 rule). Total failure is `{:error, "No providers available"}`, as already written at service.ex:311-313.
- **No silent swallowing.** A caught throw must be recorded as a breaker failure and its value preserved in the reply (D2 shape) — not converted to a success, not replaced by a bare `:error` atom that erases it, not logged-and-forgotten.
- **No contract changes for other signal kinds.** Success returns, raises, and exits through `execute_and_handle_result/2` behave byte-identically to today; `record_success/1` / `record_failure/2` / `get_state/1` are untouched.
- **No widening of the Service's client catches.** The `:noproc`-only catches at service.ex:52-75 stay as they are (mop-up M3 discipline).
- **No Router changes** unless D3 is ruled in — and if it is, it lands as its own commit with its own tests, not folded into the breaker diff.

## 9. Decisions for Jay

- **D1 — Fix seam.** Option B (breaker catches throws) as recommended in §6 — over A (Service raises), C (provider normalization), D (Service catches the exit), E (plain-value return), each priced and rejected in §5. *Recommended: B.*
- **D2 — Throw contract.** A thrown `{:error, reason}` is unwrapped and replied verbatim as `{:error, reason}`; any other thrown value is recorded as a failure and replied as `{:error, {:throw, value}}`. *Recommended: adopt as stated* (the alternative — re-throwing non-`{:error, _}` values — reintroduces a kill path for a signal kind no current caller uses).
- **D3 — Router scope.** The Router path's no-fallback-on-network-error gap (§3) is **excluded** from this build and queued as its own item (Q-28) for a separate ruling. *Recommended: exclude + queue.*
- **D4 — Behaviour spec.** Amend the `LLMProvider.analyze_episode` callback from `{:error, atom()}` to `{:error, term()}` in the same branch (spec-only, aligning the declared contract with all four providers' actual returns). *Recommended: include.*
- **D5 — Chain-exhausted error shape.** Keep `{:error, "No providers available"}` (service.ex:311-313) unchanged in this build; preserving the last provider's reason in the final error is a separate honesty improvement, not bundled here. *Recommended: keep.*
