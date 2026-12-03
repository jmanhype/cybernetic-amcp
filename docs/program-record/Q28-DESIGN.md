# Q-28 Design — S4 Router: provider network errors never fall back on the live traffic path

**Queue:** Q-28 (`amcp-yhu6`), OPEN. Seeded 2026-11-30 by the Q-27 census (§3) and confirmed by the Q-27 WC pass (W1/G4 caller census). Excluded from the Q-27 build per D3 (adopted 2026-11-30); Q-27 merged as `2a5e070` on 2026-12-01.
**Repo:** jmanhype/cybernetic-amcp @ `2a5e070`.
**Date:** 2026-12-01 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.

**Charter:** production episode traffic runs `Cybernetic.VSM.System4.Router.route/2`, and on that path a provider that fails with a network/transport error is declared "failed permanently" and the error is returned to the caller — the remaining healthy providers in the chain are never tried. The Q-27 census established the Router path never *crashes* on these errors; this item is the other half of that finding: it never *recovers* from them either.

**Headline:** the fallback whitelist at router.ex:134 matches almost nothing the providers actually emit. Of its four atoms, one (`:circuit_open`) has **no producer anywhere in `lib/`**, two (`:rate_limited`, `:timeout`) arrive only from the Router's own internal conversions, and one (`:invalid_response`) arrives from exactly one provider. Every error a provider *returns* — the transport tuple, the HTTP tuple, retry exhaustion — bypasses fallback. The chain machinery, the backoff, and the fallback telemetry all exist and work; they are simply unreachable for real provider failures.

---

## 0. Census — the Router's request flow at `2a5e070`

`Router.route/2` (router.ex:24) selects a chain by episode kind (`select_chain/2`, router.ex:66; `base_chain_by_kind/1`, router.ex:88-96 — 3–4 providers per kind, Anthropic first for every kind) and runs `try_chain/4` (router.ex:126). Per provider, `try_chain`:

1. Resolves the module via `get_provider_module/1` (router.ex:227) — the `:llm_stack` app env picks the unified ReqLLM provider (`:req_llm_pipeline`) or the legacy per-provider modules. **The shipped default is legacy**: `config/runtime.exs:275-282` defaults `LLM_STACK` to `"legacy_httpoison"`.
2. On a module-resolution error it skips to the next provider (router.ex:149-152) — the one fallback that works unconditionally today.
3. `try_provider/5` (router.ex:158) runs the S3 budget check first (`check_budget/2`, router.ex:265 — `RateLimiter.request_tokens(:s4_llm, provider, priority)`); a budget denial is converted to `{:error, :rate_limited}` (router.ex:170), which *does* fall back.
4. `do_try_provider/5` (router.ex:175) calls `module.analyze_episode(episode, provider_opts)` **in the caller's own process** — no GenServer, no task, no timeout wrapper — and rescues raised exceptions into atoms (router.ex:191-197): status 429 → `:rate_limited`, 408 → `:timeout`, ≥500 → `:server_error`, anything else → `:request_failed`.
5. The result hits the fallback decision (§1). A fallback sleeps `calculate_backoff(attempts)` (router.ex:139; 1 s base, doubling, 30 s cap, router.ex:283) **in the caller's process**, emits `[:cyb, :s4, :fallback]` telemetry (router.ex:141), and recurses. Chain exhaustion returns `{:error, :all_providers_failed}` (router.ex:121-124) — an honest error, already pinned by two tests (budget_choke_point_test.exs:78, span_seams_test.exs:139).

**Callers (the blast-radius census):** exactly three in `lib/` —
- `LLMBridge.handle_cast({:episode, …})` (llm_bridge.ex:45) — the aggregator-episode path; a GenServer, so Router latency is mailbox latency for every queued episode behind it. Its `{:error, _}` arm only emits telemetry (llm_bridge.ex:56-59): today a network error silently drops the episode's analysis.
- `GenerateController.route_to_s4/1` (generate_controller.ex:131) — synchronous inside an HTTP request; added fallback latency is user-visible request latency.
- `PolicyIntelligence.analyze_with_claude/3` (policy_intelligence.ex:269) — S5 policy analysis; its comment (policy_intelligence.ex:264-268) explicitly claims the Router route gains "fallback and budget enforcement" — the fallback half of that claim is what this item makes true.

For contrast, the tested path: `Service.analyze_episode/1` still has **zero callers in `lib/`** (Q-27 census, unchanged at `2a5e070`).

## 1. The fallback decision — the whitelist as it stands

`try_chain/4`'s decision is a single guard (router.ex:133-134):

```elixir
{:error, reason}
when reason in [:rate_limited, :timeout, :invalid_response, :circuit_open] ->
  # warn, backoff, fallback telemetry, recurse
```

Any other `{:error, reason}` hits the catch-all (router.ex:144-146): logged as "failed permanently", returned to the caller, chain abandoned. Provenance of the four whitelisted atoms:

| Atom | Who actually produces it on this path |
|---|---|
| `:rate_limited` | The Router itself (budget conversion, router.ex:170) and its exception rescue (HTTP 429 raised, router.ex:194). No provider *returns* it. |
| `:timeout` | Only the exception rescue (HTTP 408 raised, router.ex:195). Provider-side timeouts return as tuples (below), not this atom. |
| `:invalid_response` | Ollama only (ollama.ex:111, a 200 with an undecodable body in `health_check`; the analyze path returns the tuple form). |
| `:circuit_open` | **Nothing.** `grep :circuit_open` across `lib/` finds only this guard. (The breaker's atom is `:circuit_breaker_open`, a different atom, produced only on the Service path.) A dead whitelist entry. |

## 2. What providers actually return — the shapes that never fall back

**Legacy stack (the default).** All four providers share one `make_request_with_retry/5` shape (anthropic.ex:379-416, openai.ex:~250-285, ollama.ex:~255-290, together.ex:~255-290) — 3 internal retries on 429 / 5xx / timeout, then:

| Returned shape | Meaning | Falls back today | Fallback desirable |
|---|---|---|---|
| `{:error, {:network_error, reason}}` (anthropic.ex:410, openai.ex:280, ollama.ex:287, together.ex:289) | Transport failure: DNS, connect refused, TLS failure, reset — **the Q-28 charter case** | **No** | **Yes** — provider-local by definition |
| `{:error, :max_retries_exceeded}` (anthropic.ex:415 and siblings) | The provider's own 3 retries exhausted (429, 5xx, or timeout funnel here) | **No** | **Yes** — provider-local exhaustion; note even *rate-limit* exhaustion lands here, not in `:rate_limited` |
| `{:error, {:http_error, status, body}}` (anthropic.ex:402 and siblings) | A non-retryable HTTP status returned directly: the 4xx family | **No** | **Split** — see below |
| `{:error, {:json_decode_error, _}}` (anthropic.ex:384 and siblings) | HTTP 200 with an undecodable body | **No** | Yes — provider-local |
| `{:error, {:unexpected_response_format, _}}` (anthropic.ex:520, 543) | 200, decodable, wrong shape | **No** | Yes — provider-local |
| `{:error, :missing_api_key}` (anthropic.ex:53, 137) | Provider-local configuration absence | **No** | Yes — A's missing key says nothing about B |
| `{:error, :server_unavailable}` (ollama.ex, `:econnrefused` arm) | Local Ollama down | **No** | Yes — matters most in dev, where `prefer_local_ollama_first?` puts Ollama first (router.ex:76-86) |
| `{:error, :server_error}` (router.ex:196, from a *raised* 5xx exception) | 5xx that arrived as an exception instead of a return | **No** | Yes — a returned 5xx funnels to `:max_retries_exceeded`; the raised twin should not be treated worse (D4) |
| `{:error, :request_failed}` (router.ex:197, any other raised exception) | Unclassified raise | **No** | Classifier's call — the raise's payload is lost, so this is a genuinely unknowable shape (D1 note) |

The `{:http_error, status, body}` split, which is the real policy question in this design:
- **401 / 403 (auth)** — credentials are per-provider (separate API keys, separate config keys, router.ex:243-247). A's dead key says nothing about B's. Fallback converts a hard failure into a degraded success. (D2)
- **404 (model/endpoint)** — likewise per-provider configuration. Same argument as auth.
- **400 / 422 (malformed request)** — the Router sends the same *episode* to every provider, but each provider builds its own payload from it, so a 400 can be A-specific (a model that rejects a parameter A alone sends). The counter-argument stands: if the episode data itself is the problem, every provider fails and fallback buys only latency and extra budget consumption. (D3)

**ReqLLM stack (opt-in, `LLM_STACK=req_llm_pipeline`).** Nothing falls back here either, for a dumber reason: the shapes are double-wrapped. The pipeline's Invoke step normalizes ReqLLM errors into 3-tuples — `{:error, :rate_limited | :provider_error | :authentication_error | :invalid_request | :timeout | :unknown_error, detail}` (invoke.ex:124-149; transport failures land in `:unknown_error`) — `Pipeline.run/1` halts with that tuple as the reason (pipeline.ex:60-62), and `ReqLLMProvider.run_pipeline/1` returns it untouched (req_llm_provider.ex:77-79). The Router therefore receives `{:error, {:error, tag, detail}}` — a tuple, never the bare atom the guard wants. The direct-Anthropic bypass in the same module returns `{:error, message}` with a **string** message (req_llm_provider.ex:263-267). Neither form can ever match the whitelist.

**Effect of Q-27's D4 here:** the `LLMProvider` callback now honestly specs `analyze_episode` as `{:error, term()}` (llm_provider.ex:46-47) — the contract already admits every shape above. Nothing in the contract pushes back on a Router-side classifier; the providers are not lying, the Router is just not listening.

## 3. The breaker question — the Router path has no breaker

`grep CircuitBreaker lib/cybernetic/vsm/system4/router.ex` → **0 matches.** The Router never touches `AdaptiveCircuitBreaker`; the machinery Q-27 repaired serves only the Service path. The Router's moduledoc nevertheless claims it "implements fallback chains and circuit breaking" (router.ex:4), and the whitelist's `:circuit_open` entry anticipates a breaker that was never wired in. The `:s4` config tells the same story: `circuit_breaker_threshold: 5` and `timeout_ms: 30_000` are set in `config/runtime.exs:263-272` and **read by nothing on the Router path**.

What resilience the Router path actually has, in full: the providers' internal retries (3 attempts on 429/5xx/timeout, §2), the inter-provider backoff sleep (router.ex:139), the budget pre-check (§0), and the fallback that this item repairs. There is no failure memory: a dead provider is tried first on every single request, pays its full internal-retry cost every time, and — until this fix — fails the request outright.

## 4. Blast radius of changing fallback behaviour

- **Latency.** Worst case multiplies: each provider leg can burn its internal retries before returning (legacy cloud legs: 30 s connect + 30 s recv per attempt, anthropic.ex:366-369, ×3 attempts plus retry sleeps — minutes per leg in the pathological case; transport failures of the refused/TLS class return in well under a second). Fallback adds the backoff sleep (1–3 s across a chain) plus the next leg. This lands on an HTTP request (GenerateController) and on the LLMBridge GenServer's mailbox. The fast-failure class — the charter case — costs almost nothing; the slow-leg class is the Q-29-adjacent exposure in §6, not created by this fix (today the *first* leg already stalls the caller identically before returning its error).
- **Cost.** A fallback attempt bills a second provider only if that attempt is actually served (a transport failure bills nothing; the failed first leg bills nothing on a transport error, and on a post-retry 5xx the provider's own accounting applies as it does today). Each attempt also consumes S3 rate-limiter budget via `check_budget/2` — per-provider keys, so fallback spends the *next* provider's budget, not more of the failed one's.
- **Duplicate side effects.** None found. `analyze_episode` is a pure completion call on every provider module (legacy and ReqLLM); all downstream effects (LLMBridge's SOP draft emission, PolicyIntelligence's use of the result) happen once, after `route/2` returns a final value. Fallback cannot double-emit them.
- **Behaviour change surface.** Callers see *fewer* errors and *more* successes with `provider_info.provider` naming a later chain member — `route/2`'s return contract (`{:ok, result, %{provider, attempts}}` / `{:error, reason}`) is unchanged, and chain exhaustion keeps today's exact shape, `{:error, :all_providers_failed}`. The Service path is untouched (must-NOT list).

## 5. Prior art in-repo

- **The Service path is the model.** Post-Q-27, `attempt_providers/4` (service.ex:315-343) iterates its whole order on *any* `{:error, reason}` from the breaker (service.ex:338-341) and returns the honest chain-exhausted error `{:error, "No providers available"}` (service.ex:311-313). No whitelist, no permanent-failure clause — the design the Router's moduledoc already claims to implement. Q-28 brings the Router to parity of *policy*, not of mechanism (no breaker — §3, Option D).
- **Config already expresses chain policy** in exactly one place: `base_chain_by_kind/1` (code) with the `:s4` `default_chain` fallback (runtime.exs:264-270) and the `override_chain` opt (router.ex:68-71). There is no config for fallback *policy* today; whether the classification belongs in code or config is D6.
- **Observability already exists.** Fallback emits `[:cyb, :s4, :fallback]` with provider + reason (router.ex:317-327), every attempt emits `[:cyb, :s4, :provider, :result]` and the Phase 2 usage seam (router.ex:329-401), and `route/2` emits `[:cyb, :s4, :route]` with the final result. The moment fallback starts firing for real errors, it is visible in exactly the telemetry the Phase 2 reflex layer already consumes. One requirement on the fix: telemetry and logs must carry the **original** reason, not a classification label, or the diagnostic payload (status, body, transport reason) is lost.

## 6. The Q-29 boundary — stated precisely

Q-29 (`amcp-q661`) is the **Service path's** defect: `AdaptiveCircuitBreaker.call/3`'s 5,000 ms GenServer.call default against a provider stack that legitimately runs 30 s + retries, so a slow provider kills the *Service* by `{:timeout}` exit. Disjoint from this item in mechanism, files, and failure mode:

- The Router path contains **no GenServer.call and no breaker** (§3). `do_try_provider/5` executes the provider function in the caller's process (router.ex:184). Nothing on this path kills a caller with a timeout exit.
- What bounds a Router-path attempt is only the providers' own HTTP options (legacy: 30 s connect / 30 s recv per attempt, 3 attempts; ReqLLM direct call: 60 s receive timeout, req_llm_provider.ex:241). The Router imposes no deadline of its own.
- The Router-side exposure that *does* exist — a slow or hung leg stalls the LLMBridge mailbox or an HTTP request for the duration — is a **stall**, not a kill, and it predates this fix (the first leg stalls today before returning). It is not Q-29 and is not folded into this design; D7 asks whether to queue it as its own item.

## 7. Environment-independent reproduction

Deterministic, no live network — the Q-27 build's closed-port seam, reused verbatim (`test/cybernetic/vsm/system4/service_network_error_test.exs:39-44`): point a provider's base URL at a closed local port via app env (anthropic.ex:330-333 reads `Application.get_env(:cybernetic, __MODULE__)[:base_url]`), with the proxy-env scrub the Q-27 WC pass established (G2 there: unscrubbed, hackney routes the loopback connect through the proxy and hangs; scrubbed, `:econnrefused` returns immediately).

The build's red bar: `Router.route(episode, override_chain: [:anthropic, :null])` with Anthropic pointed at the closed port.
- **Today (red):** returns `{:error, {:network_error, :econnrefused}}`; the Null provider is never attempted; no `[:cyb, :s4, :fallback]` event fires.
- **Fixed (green):** returns `{:ok, _result, %{provider: :null, attempts: 2}}`; exactly one fallback telemetry event carrying the original `{:network_error, :econnrefused}` reason.

The classification itself should be specified as a **pure function** (working name `classify_error/1` → `:fallback | :permanent`) so every row of the §2 table is unit-testable by feeding the literal reason term — no HTTP stub exists for the HTTPoison providers (Req.Test does not reach them), and none is needed if classification is pure. The two existing exhaustion pins (budget_choke_point_test.exs:78, span_seams_test.exs:139) stand as regression bars: exhaustion still returns `{:error, :all_providers_failed}`.

## 8. Options, priced

**Option A — Classify at the Router seam (RECOMMENDED).** Replace the bare-atom guard in `try_chain/4` with a call to a pure classifier over the full reason term: the §2 table becomes code in one place. Fallback branch keeps today's backoff + telemetry, fed the *original* reason. **Files:** `lib/cybernetic/vsm/system4/router.ex` only (~40–60 lines: classifier + guard change + moduledoc correction). **Blast radius:** the Router's decision point and nothing else; providers, Service, and callers untouched. **Cost:** the classification policy is now a maintained table — a new provider shape defaults to `:permanent` (fail-closed, today's behaviour) until classified.

**Option B — Normalize in the providers.** Make all five provider modules (and the pipeline's Invoke step) return whitelisted atoms. **Files:** 5 provider files + invoke.ex + the ReqLLM double-wrap. **Blast radius:** every consumer of every provider, including the Service path whose post-Q-27 fallback consumes the full tuples. **Fatal flaw, same as Q-27's Option C:** it destroys the diagnostic payload (HTTP status, body, transport reason) at the source to satisfy one consumer's guard. Priced and rejected.

**Option C — Invert to a blacklist.** Fall back on everything except a short no-fallback list (the malformed-request class). **Files:** router.ex only, fewer lines than A. **Blast radius:** any *future* error shape falls back by default — including shapes that cannot succeed anywhere (global auth failure, a malformed episode), converting certain failures into full-chain latency + budget spend before the same error returns. Fail-open where A fails closed. This is the honest policy alternative to A; D1 puts the choice to Jay rather than burying it.

**Option D — Route through the breaker machinery.** Wrap `try_provider` in `AdaptiveCircuitBreaker.call/3` per provider, Service-style. **Priced and rejected for this item:** the Router path has no breaker processes (the Service's set is private to its `init/1`), so this is a supervision/lifecycle build, not a classification fix; it imports Q-29's 5 s timeout mismatch into the live path; and it does not by itself change the fallback decision — `try_chain` would still whitelist the breaker's returns. Failure *memory* (§3) is a real gap, but it is a separate item if Jay wants it.

## 9. Test plan and bars for the build

1. **Reproduction-red first** (§7): the closed-port route test fails on pristine `2a5e070` with the exact recorded shape before any lib change.
2. **Classifier unit tests:** every row of the §2 table fed as a literal term — both stacks' shapes, the four legacy whitelist atoms, the raised-exception atoms (`:server_error`, `:request_failed`), and an unclassified tuple defaulting to `:permanent`.
3. **Chain tests:** fallback fires once per failed provider with the original reason in telemetry; exhaustion across a fully closed-port chain still returns `{:error, :all_providers_failed}`; a `:permanent`-classified error returns immediately with the remaining chain unattempted (assert via the Null provider never being reached / attempts count).
4. **Acceptance:** the §7 green bar; existing router_test.exs, budget_choke_point_test.exs, span_seams_test.exs all pass unedited.
5. **Suite bar:** full suite vs the current accounting (23 baseline names + documented flake families); zero new names; BOOT_OK soak (`boot_check.exs`, `mix run --no-start`).
6. **Diff bar:** the branch touches only router.ex (+ tests); the Service path, providers, and callers are byte-identical.

## 10. Decisions for Jay

- **D1 — Policy shape.** Adopt Option A's explicit classifier (fail-closed: unclassified shapes do not fall back), or Option C's blacklist (fail-open)? **Recommended: A.** The table is short, the shapes are known, and a new shape silently *not* falling back reproduces today's bug in miniature — visible and fixable — while C's failure mode spends money and latency silently.
- **D2 — Auth-class errors (401/403, `{:http_error, 401|403, _}`, ReqLLM `:authentication_error`).** Fall back? **Recommended: YES.** Credentials are per-provider; a dead key on A says nothing about B, and fallback converts a hard outage into degraded service — the Router's stated purpose.
- **D3 — Malformed-request class (400/422, ReqLLM `:invalid_request`).** Fall back? **Recommended: NO** — with the counter-argument on the record (§2: providers build their own payloads, so a 400 *can* be A-specific). If Jay weights the counter-argument higher, this class flips with a one-line table change; it is the cheapest decision in the design to reverse.
- **D4 — Raised-5xx consistency.** `:server_error` (raised 5xx) joins the fallback class, matching its returned twin (`:max_retries_exceeded`)? **Recommended: YES** — the distinction is an accident of how the provider surfaced the same failure.
- **D5 — ReqLLM stack scope.** Classify the double-wrapped `{:error, {:error, tag, _}}` shapes (by inner tag) and the direct-bypass string errors in the same classifier, or defer the opt-in stack? **Recommended: classify by inner tag in this build** — the classifier sees these terms anyway, and deferring leaves Q-28 alive behind a config flag. The double-wrap itself is *not* fixed here (it is a separate cosmetic defect in `ReqLLMProvider`/`Invoke`; note it for the queue if Jay wants it filed).
- **D6 — Policy home.** Classification table in code (router.ex, beside the chains), or in `:s4` config beside `default_chain`? **Recommended: code.** The table is a function of provider *return contracts*, which live in code and change with it; config would let a deployment silently diverge from the tested policy.
- **D7 — Router-side stall exposure (§6).** Queue it as its own item now, or leave it noted in this design? **Recommended: queue it** — it is the Router path's analogue of Q-29, it predates this fix, and the queue is where known exposures belong; scoping it is a separate census.
- **D8 — Backoff posture.** Fallback keeps today's in-process `calculate_backoff` sleep (1 s → 30 s cap) unchanged in this build? **Recommended: YES** — it is caller-visible latency policy, separable from the classification defect; changing both in one branch muddies the acceptance evidence.

## Must-NOT list

- **No masked success.** Chain exhaustion returns `{:error, :all_providers_failed}` exactly as today; no `{:ok, …}` is ever fabricated from a failure, and no provider's error is rewritten into a success shape.
- **No payload destruction.** Classification reads the reason; it never replaces it. Logs and the `[:cyb, :s4, :fallback]` event carry the original term.
- **No Service-path change.** service.ex and the breaker machinery are byte-identical; Q-27's settlement is not reopened.
- **No provider changes.** The fix lives at the seam that makes the decision (Option A); providers keep returning the full diagnostic tuples the D4-amended contract (`{:error, term()}`, llm_provider.ex:46-47) now honestly describes.
- **No timeout work.** Nothing in this build imposes, raises, or routes around any timeout — Q-29 and the §6 stall exposure keep their own boundaries.
- **No silent default-flip.** Any shape not in the classifier's table behaves exactly as today (`:permanent`) until a ruling or a table amendment says otherwise.
