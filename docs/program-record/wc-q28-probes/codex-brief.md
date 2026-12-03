# REFUTATION BRIEF — WC (weaponized-curiosity) review of Q28-DESIGN.md

You are an adversarial reviewer from a different model family than the design's authors (Claude). Your mandate: REFUTE this design. Do not be polite, do not summarize it back, do not rubber-stamp. Attack, in order:

1. **The census claims.** The whitelist analysis (router.ex:133-134 guard), the claim that `:circuit_open` has NO producer anywhere in lib/, the provenance table for the four whitelisted atoms, the claim that the Router path has no circuit breaker, the caller census (exactly three callers in lib/), the claim that Service.analyze_episode/1 has zero callers in lib/. Check each against the code excerpts below; where an excerpt doesn't settle a claim, say what grep/probe would.
2. **The error-shape classification table (§2).** Every row: is the shape real, is the cited source right, is the "fallback desirable" verdict right? Hunt for shapes the census MISSED (other {:error, ...} returns anywhere in the provider modules, the pipeline steps, the Null provider, budget/rate-limiter returns) and for shapes it mischaracterized.
3. **The blast-radius argument (§4).** Latency, cost, duplicate side effects, behaviour-change surface. Where is it hand-waving? Is analyze_episode really pure on every provider? Is chain exhaustion's shape really preserved under Option A?
4. **The recommendation (Option A — a pure classify_error/1 at the Router seam).** Argue the strongest case AGAINST it and FOR the rejected alternatives (B normalize-in-providers, C blacklist, D breaker) where one exists. Is fail-closed the right default for unclassified shapes, or does it just preserve the bug? Is a maintained classification table realistic, or will it rot exactly like the whitelist did?
5. **The decision list D1–D8.** Which recommended answers are wrong, under-argued, or smuggle in scope? Especially D2 (auth falls back), D3 (malformed does not), D5 (ReqLLM double-wrap classified by inner tag), D7 (queue the stall exposure).
6. **The reproduction (§7) and test bars (§9).** Would the closed-port test actually prove what it claims? What does it not prove? Are the bars gameable?

For EVERY major claim, give a verdict: **SURVIVES** (you tried to break it and couldn't), **WEAKENED** (partly wrong, overstated, or under-evidenced — say exactly how), or **REFUTED** (wrong — give the counter-evidence). End with: (a) a numbered list of GATES a v2 of this design must carry before build approval; (b) anything the census missed entirely; (c) your single strongest objection, stated in one paragraph.

The design document follows in full, then the code excerpts (all at commit 2a5e070). Reason only from what is in front of you plus standard Elixir/OTP semantics; flag any claim you cannot settle from the excerpts as UNSETTLED rather than guessing.

---

# THE DESIGN (Q28-DESIGN.md, full text)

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

---
# CODE EXCERPTS AT 2a5e070

=== lib/cybernetic/vsm/system4/router.ex (FULL, at 2a5e070) ===
defmodule Cybernetic.VSM.System4.Router do
  @moduledoc """
  Intelligent routing for S4 LLM providers based on episode type, capabilities,
  and provider health. Implements fallback chains and circuit breaking.
  """

  require Logger
  require OpenTelemetry.Tracer
  alias Cybernetic.VSM.System4.Episode

  @telemetry_prefix [:cyb, :s4, :route]

  @doc """
  Route an episode to the best available provider chain.

  ## Parameters

  - episode: Episode struct
  - opts: Routing options

  ## Returns

  {:ok, result, provider_info} | {:error, reason}
  """
  def route(%Episode{} = episode, opts \\ []) do
    start_time = System.monotonic_time(:millisecond)

    OpenTelemetry.Tracer.with_span "s4.route", %{
      attributes: %{
        episode_id: episode.id,
        episode_kind: episode.kind,
        priority: episode.priority
      }
    } do
      chain = select_chain(episode, opts)
      attempts = 0

      result = try_chain(episode, chain, opts, attempts)

      # Phase 1 (IP-35): the pre-existing s4.route span gains the
      # provider that actually served the episode.
      case result do
        {:ok, _result, %{provider: provider}} ->
          OpenTelemetry.Span.set_attribute(
            OpenTelemetry.Tracer.current_span_ctx(),
            :provider,
            to_string(provider)
          )

        _other ->
          :ok
      end

      latency = System.monotonic_time(:millisecond) - start_time

      emit_route_telemetry(episode, chain, result, latency, attempts)

      result
    end
  end

  @doc """
  Select provider chain based on episode kind and routing policy.
  """
  def select_chain(%Episode{} = episode, opts) do
    # Check for override chain first
    case Keyword.get(opts, :override_chain) do
      nil -> select_chain_by_kind(episode.kind)
      override_chain -> override_chain
    end
  end

  defp select_chain_by_kind(kind) do
    chain = base_chain_by_kind(kind)

    if prefer_local_ollama_first?() do
      [:ollama | Enum.reject(chain, &(&1 == :ollama))]
    else
      chain
    end
  end

  # Provider order is tuned for typical production quality/cost tradeoffs.
  # When developing locally, `prefer_local_ollama_first?/0` can place Ollama first.
  defp base_chain_by_kind(:policy_review), do: [:anthropic, :openai, :ollama]
  defp base_chain_by_kind(:code_gen), do: [:anthropic, :openai, :together]
  defp base_chain_by_kind(:root_cause), do: [:anthropic, :openai, :together]
  defp base_chain_by_kind(:anomaly_detection), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:compliance_check), do: [:anthropic, :openai, :ollama]
  defp base_chain_by_kind(:optimization), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:prediction), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(:classification), do: [:anthropic, :openai, :together, :ollama]
  defp base_chain_by_kind(_), do: default_chain()

  defp prefer_local_ollama_first? do
    if System.get_env("PREFER_LOCAL_OLLAMA_FIRST") == "false" do
      false
    else
      env = Application.get_env(:cybernetic, :environment, :prod)

      Application.get_env(:cybernetic, :s4, [])
      |> Keyword.get(:prefer_local_ollama_first, env == :dev)
    end
  end

  @doc """
  Get default provider chain from configuration.
  """
  def default_chain do
    Application.get_env(:cybernetic, :s4, [])
    |> Keyword.get(:default_chain, [:ollama])
    |> Enum.map(fn
      {provider, _config} -> provider
      provider when is_atom(provider) -> provider
    end)
  end

  @doc """
  Try provider chain with exponential backoff and circuit breaking.
  """
  def try_chain(_episode, [], _opts, attempts) do
    Logger.error("S4 Router: All providers failed after #{attempts} attempts")
    {:error, :all_providers_failed}
  end

  def try_chain(episode, [provider | rest], opts, attempts) do
    case get_provider_module(provider) do
      {:ok, module} ->
        case try_provider(episode, module, provider, opts, attempts) do
          {:ok, result} ->
            {:ok, result, %{provider: provider, attempts: attempts + 1}}

          {:error, reason}
          when reason in [:rate_limited, :timeout, :invalid_response, :circuit_open] ->
            Logger.warning("S4 Router: Provider #{provider} failed: #{reason}, trying next")

            # Exponential backoff with jitter
            backoff_ms = calculate_backoff(attempts)
            Process.sleep(backoff_ms)

            emit_fallback_telemetry(episode, provider, reason)
            try_chain(episode, rest, opts, attempts + 1)

          {:error, reason} ->
            Logger.error("S4 Router: Provider #{provider} failed permanently: #{inspect(reason)}")
            {:error, reason}
        end

      {:error, reason} ->
        Logger.error("S4 Router: Provider #{provider} not available: #{inspect(reason)}")
        try_chain(episode, rest, opts, attempts)
    end
  end

  @doc """
  Try a specific provider with circuit breaking and budget checks.
  """
  def try_provider(episode, module, provider, opts, attempts) do
    # Check S3 rate limiter budget before proceeding
    case check_budget(provider, episode) do
      :ok ->
        do_try_provider(episode, module, provider, opts, attempts)

      {:error, :budget_exhausted} ->
        emit_budget_deny_telemetry(provider, episode)
        {:error, :rate_limited}
    end
  end

  defp do_try_provider(episode, module, provider, opts, _attempts) do
    start_time = System.monotonic_time(:millisecond)

    OpenTelemetry.Tracer.with_span "s4.request", %{
      attributes: %{
        provider: provider,
        episode_id: episode.id,
        episode_kind: episode.kind
      }
    } do
      try do
        provider_opts = get_provider_config(provider, opts)
        # Pass the provider through opts so req_llm knows which to use
        provider_opts = Keyword.put(provider_opts, :provider, provider)
        result = module.analyze_episode(episode, provider_opts)

        latency = System.monotonic_time(:millisecond) - start_time
        emit_provider_telemetry(provider, :success, latency, result)

        result
      rescue
        exception ->
          latency = System.monotonic_time(:millisecond) - start_time
          emit_provider_telemetry(provider, :error, latency, {:error, exception})

          case exception do
            %{status: 429} -> {:error, :rate_limited}
            %{status: 408} -> {:error, :timeout}
            %{status: status} when status >= 500 -> {:error, :server_error}
            _ -> {:error, :request_failed}
          end
      end
    end
  end

  @doc """
  Get provider module for a given provider atom.

  Checks the :llm_stack configuration to determine whether to use
  the legacy HTTPoison-based providers or the new req_llm pipeline.
  """
  def get_provider_module(provider) do
    # Check if we should use the new req_llm pipeline
    case Application.get_env(:cybernetic, :llm_stack, [])[:stack] do
      :req_llm_pipeline ->
        # Use unified req_llm provider for all providers
        {:ok, Cybernetic.VSM.System4.Providers.ReqLLMProvider}

      _ ->
        # Use legacy providers
        get_legacy_provider_module(provider)
    end
  end

  defp get_legacy_provider_module(:anthropic) do
    {:ok, Cybernetic.VSM.System4.Providers.Anthropic}
  end

  defp get_legacy_provider_module(:openai) do
    {:ok, Cybernetic.VSM.System4.Providers.OpenAI}
  end

  defp get_legacy_provider_module(:ollama) do
    {:ok, Cybernetic.VSM.System4.Providers.Ollama}
  end

  defp get_legacy_provider_module(:together) do
    {:ok, Cybernetic.VSM.System4.Providers.Together}
  end

  defp get_legacy_provider_module(:null) do
    {:ok, Cybernetic.VSM.System4.Providers.Null}
  end

  defp get_legacy_provider_module(provider) do
    {:error, {:unknown_provider, provider}}
  end

  @doc """
  Get provider-specific configuration.
  """
  def get_provider_config(provider, opts) do
    base_config = Application.get_env(:cybernetic, provider_config_key(provider), [])
    Keyword.merge(base_config, opts)
  end

  defp provider_config_key(:null), do: Cybernetic.VSM.System4.Providers.Null
  defp provider_config_key(:anthropic), do: Cybernetic.VSM.System4.Providers.Anthropic
  defp provider_config_key(:openai), do: Cybernetic.VSM.System4.Providers.OpenAI
  defp provider_config_key(:ollama), do: Cybernetic.VSM.System4.Providers.Ollama
  defp provider_config_key(:together), do: Cybernetic.VSM.System4.Providers.Together

  @doc """
  Check S3 rate limiter budget for provider.
  """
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

  @doc """
  Calculate exponential backoff with jitter.
  """
  def calculate_backoff(attempts) do
    # 1 second base
    base_delay = 1000
    # 30 seconds max
    max_delay = 30_000

    delay = min(base_delay * :math.pow(2, attempts), max_delay)
    jitter = :rand.uniform() * 0.5 * delay

    # Ensure final result doesn't exceed max_delay
    min(round(delay + jitter), max_delay)
  end

  # Telemetry emission functions

  defp emit_route_telemetry(episode, chain, result, latency, attempts) do
    measurements = %{latency_ms: latency, attempts: attempts}

    metadata = %{
      episode: %{id: episode.id, kind: episode.kind, priority: episode.priority},
      chain: chain,
      result: format_result(result)
    }

    :telemetry.execute(@telemetry_prefix, measurements, metadata)
  end

  defp emit_fallback_telemetry(episode, provider, reason) do
    :telemetry.execute(
      [:cyb, :s4, :fallback],
      %{},
      %{
        episode_id: episode.id,
        provider: provider,
        reason: reason
      }
    )
  end

  defp emit_provider_telemetry(provider, status, latency, result) do
    measurements = %{latency_ms: latency}

    # Phase 2 (§6) + amendment (WC G3): this is the reflex
    # layer's third producer seam (the Router), named as such -
    # D4's two consumer seams carry no cost data. The usage
    # event fires on ERROR paths too, not only on success: a
    # retry storm across providers is the most cost-anomalous
    # pattern there is, and a success-only seam is blind to it.
    # Error-path calls carry whatever tokens the result knows
    # (usually none: zeros), the call's status, and the
    # provider's finish_reason when one survived - refusals and
    # content filters are no longer erased upstream (the
    # provider map_finish_reason/map_stop_reason clauses keep
    # :content_filter / :refusal as themselves).
    #
    # Tokens, not dollars: the only prices in this repo are
    # stale hard-coded 2024 per-provider constants behind the
    # providers' cost_usd field; they are not used here and no
    # cost figure is computed or claimed at this seam.
    {tokens, finish_reason} =
      case result do
        {:ok, %{tokens: tokens} = res} -> {tokens, Map.get(res, :finish_reason)}
        {:error, %{tokens: tokens} = res} -> {tokens, Map.get(res, :finish_reason)}
        _ -> {nil, nil}
      end

    usage_meta =
      %{provider: provider, status: status}
      |> then(fn meta ->
        if finish_reason, do: Map.put(meta, :finish_reason, finish_reason), else: meta
      end)

    measurements =
      case tokens do
        nil ->
          :telemetry.execute(
            [:cybernetic, :s4, :usage],
            %{tokens_in: 0, tokens_out: 0},
            usage_meta
          )

          measurements

        tokens ->
          tokens_in = Map.get(tokens, :input, 0)
          tokens_out = Map.get(tokens, :output, 0)

          :telemetry.execute(
            [:cybernetic, :s4, :usage],
            %{tokens_in: tokens_in, tokens_out: tokens_out},
            usage_meta
          )

          Map.merge(measurements, %{
            tokens_in: tokens_in,
            tokens_out: tokens_out
          })
      end

    metadata = %{provider: provider, status: status}

    :telemetry.execute([:cyb, :s4, :provider, :result], measurements, metadata)
  end

  defp emit_budget_deny_telemetry(provider, episode) do
    :telemetry.execute(
      [:cyb, :s3, :budget, :deny],
      %{},
      %{
        provider: provider,
        episode_id: episode.id,
        reason: :s4_llm_budget_exhausted
      }
    )
  end

  defp format_result({:ok, _, _}), do: :success
  defp format_result({:ok, _}), do: :success
  defp format_result({:error, reason}), do: reason
end

=== lib/cybernetic/vsm/system4/service.ex (attempt_providers + surrounding, lines 290-360) ===
    |> Enum.filter(fn p -> Map.has_key?(state.providers, p) end)
    |> Enum.sort_by(fn p ->
      circuit_breaker_name = :"s4_provider_#{p}"

      breaker_state =
        try do
          AdaptiveCircuitBreaker.get_state(circuit_breaker_name)
        rescue
          _ -> %{state: :closed, health_score: 1.0}
        end

      # Sort by circuit breaker state and health score
      case breaker_state.state do
        # Prefer closed with high health
        :closed -> {0, 1.0 - breaker_state.health_score}
        :half_open -> {1, 1.0 - breaker_state.health_score}
        :open -> {2, 1.0 - breaker_state.health_score}
      end
    end)
  end

  defp attempt_providers(_episode, [], _budget, _state) do
    {:error, "No providers available"}
  end

  defp attempt_providers(episode, [provider | rest], budget, state) do
    module = Map.get(state.providers, provider)
    circuit_breaker_name = :"s4_provider_#{provider}"

    case AdaptiveCircuitBreaker.call(circuit_breaker_name, fn ->
           # Store context before calling provider
           Memory.store(episode.id, :system, "Routing to #{provider}", %{provider: provider})

           # Call the provider
           case module.analyze_episode(episode, budget: budget) do
             {:ok, result} ->
               Map.put(result, :provider, provider)

             error ->
               throw(error)
           end
         end) do
      {:ok, result} ->
        {:ok, result}

      {:error, :circuit_breaker_open} ->
        Logger.warning("Circuit breaker open for #{provider}, trying next")
        attempt_providers(episode, rest, budget, state)

      {:error, reason} ->
        Logger.warning("Provider #{provider} failed: #{inspect(reason)}, trying next")
        attempt_providers(episode, rest, budget, state)
    end
  end

  defp do_analyze(episode, opts, state) do
    # Store the episode in memory
    Memory.store(episode.id, :user, episode.data || "", %{})

    # Route to appropriate provider
    route_to_provider(episode, Keyword.get(opts, :budget, %{}), state)
  end

  defp update_stats(state, result) do
    stats = state.stats

    new_stats =
      case result do
        {:ok, %{provider: provider}} ->
          %{
            stats

=== lib/cybernetic/vsm/system4/llm_provider.ex (callback spec) ===
defmodule Cybernetic.VSM.System4.LLMProvider do
  @moduledoc """
  Behaviour for LLM providers in the S4 Intelligence system.

  Each provider implements standardized capabilities, analysis, and generation
  functions to enable intelligent routing and fallback across different models.
  """

  @doc """
  Returns provider capabilities for routing decisions.

  ## Returns

  %{
    modes: [:chat | :tool_use | :json | :reasoning],
    strengths: [:reasoning | :code | :privacy | :speed | :cost],
    max_tokens: integer(),
    context_window: integer()
  }
  """
  @callback capabilities() :: %{
              modes: [atom()],
              strengths: [atom()],
              max_tokens: integer(),
              context_window: integer()
            }

  @doc """
  Analyze an episode for intelligence insights.

  ## Parameters

  - episode: Episode struct with context and data
  - opts: Provider-specific options (model, temperature, etc.)

  ## Returns

  {:ok, %{
    text: String.t(),
    tokens: %{input: integer(), output: integer()},
    usage: %{cost_usd: float(), latency_ms: integer()},
    citations: [String.t()],
    confidence: float()
  }} | {:error, atom()}
  """
  @callback analyze_episode(episode :: map(), opts :: keyword()) ::
              {:ok, map()} | {:error, term()}

  @doc """
  Generate text completion for a prompt.

  ## Parameters

  - prompt: Text prompt or structured conversation
  - opts: Generation options

  ## Returns

  {:ok, %{
    text: String.t(),
    tokens: %{input: integer(), output: integer()},
    usage: %{cost_usd: float(), latency_ms: integer()},
    tool_calls: [map()],
    finish_reason: :stop | :length | :tool_calls | :content_filter | :refusal
  }} | {:error, atom()}
  """
  @callback generate(prompt :: String.t() | list(), opts :: keyword()) ::
              {:ok, map()} | {:error, atom()}

  @doc """
  Generate embeddings for text.

  ## Parameters

  - text: Input text to embed
  - opts: Embedding options

  ## Returns

  {:ok, %{

=== providers/anthropic.ex — make_request_with_retry + error shapes (grep context) ===
48:  @spec new(keyword()) :: {:ok, t()} | {:error, term()}
53:      {:error, :missing_api_key}
122:      {:error, reason} ->
123:        {:error, reason}
130:    {:error, :embeddings_not_supported}
137:        {:error, :missing_api_key}
147:          {:error, reason} -> {:error, reason}
176:      {:error, reason} = error ->
373:      {:error, reason} ->
375:        {:error, reason}
379:  defp make_request_with_retry(url, json, headers, options, retries_left) when retries_left > 0 do
384:          {:error, reason} -> {:error, {:json_decode_error, reason}}
402:        {:error, {:http_error, status, parse_error_body(body)}}
404:      {:error, %HTTPoison.Error{reason: :timeout}} ->
408:      {:error, %HTTPoison.Error{reason: reason}} ->
410:        {:error, {:network_error, reason}}
414:  defp make_request_with_retry(_url, _json, _headers, _options, 0) do
415:    {:error, :max_retries_exceeded}
455:      {:error, _} -> body
486:          {:error, _} ->
520:        {:error, {:unexpected_response_format, response}}
543:        {:error, {:unexpected_response_format, response}}

=== providers/anthropic.ex lines 360-420 ===
      {"x-api-key", get_api_key()},
      {"anthropic-version", "2023-06-01"}
    ]

    options = [
      timeout: 30_000,
      recv_timeout: 30_000
    ]

    with {:ok, json} <- Jason.encode(payload),
         {:ok, response} <- make_request_with_retry(url, json, headers, options, 3) do
      {:ok, response}
    else
      {:error, reason} ->
        Logger.error("Anthropic API request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp make_request_with_retry(url, json, headers, options, retries_left) when retries_left > 0 do
    case HTTPoison.post(url, json, headers, options) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, response} -> {:ok, response}
          {:error, reason} -> {:error, {:json_decode_error, reason}}
        end

      {:ok, %{status_code: 429} = response} ->
        Logger.warning(
          "Rate limited by Anthropic API, retrying in #{get_retry_delay(response)} ms"
        )

        :timer.sleep(get_retry_delay(response))
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:ok, %{status_code: status, body: _body}} when status >= 500 ->
        Logger.warning("Server error #{status}, retrying... (#{retries_left} retries left)")
        :timer.sleep(exponential_backoff(4 - retries_left))
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:ok, %{status_code: status, body: body}} ->
        Logger.error("Anthropic API error: #{status} - #{body}")
        {:error, {:http_error, status, parse_error_body(body)}}

      {:error, %HTTPoison.Error{reason: :timeout}} ->
        Logger.warning("Request timeout, retrying... (#{retries_left} retries left)")
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:error, %HTTPoison.Error{reason: reason}} ->
        Logger.error("HTTP request failed: #{inspect(reason)}")
        {:error, {:network_error, reason}}
    end
  end

  defp make_request_with_retry(_url, _json, _headers, _options, 0) do
    {:error, :max_retries_exceeded}
  end

  defp get_retry_delay(response) do
    case get_header(response.headers, "retry-after") do
      # Default 1 second

=== providers/ollama.ex error shapes ===
71:      {:error, reason} ->
72:        {:error, reason}
96:      {:error, reason} ->
97:        {:error, reason}
110:          {:ok, _} -> {:error, :no_models_available}
111:          {:error, _} -> {:error, :invalid_response}
115:        {:error, :server_unavailable}
117:      {:error, %HTTPoison.Error{reason: :econnrefused}} ->
118:        {:error, :server_unavailable}
120:      {:error, _} ->
121:        {:error, :server_unavailable}
150:      {:error, reason} = error ->
251:      {:error, reason} ->
253:        {:error, reason}
262:          {:error, reason} -> {:error, {:json_decode_error, reason}}
275:        {:error, {:http_error, status, body}}
277:      {:error, %HTTPoison.Error{reason: :timeout}} ->
281:      {:error, %HTTPoison.Error{reason: :econnrefused}} ->
283:        {:error, :server_unavailable}
285:      {:error, %HTTPoison.Error{reason: reason}} ->
287:        {:error, {:network_error, reason}}
292:    {:error, :max_retries_exceeded}
323:          {:error, _} ->
346:        {:error, {:unexpected_response_format, response}}
369:        {:error, {:unexpected_response_format, response}}
391:        {:error, {:unexpected_response_format, response}}

=== providers/openai.ex + together.ex network/max_retries shapes ===
257:          {:error, reason} -> {:error, {:json_decode_error, reason}}
272:        {:error, {:http_error, status, parse_error_body(body)}}
280:        {:error, {:network_error, reason}}
285:    {:error, :max_retries_exceeded}
266:          {:error, reason} -> {:error, {:json_decode_error, reason}}
281:        {:error, {:http_error, status, parse_error_body(body)}}
289:        {:error, {:network_error, reason}}
294:    {:error, :max_retries_exceeded}

=== providers/req_llm_provider.ex lines 60-90 and 230-275 ===

    # Direct bypass for Anthropic/Z.AI
    if policy[:force_provider] == :anthropic or opts[:provider] == :anthropic do
      messages = [%{role: "user", content: prompt}]
      direct_anthropic_call(messages, opts)
    else
      ctx = build_generate_context(prompt, opts)
      run_pipeline(ctx)
    end
  end

  defp run_pipeline(ctx) do
    case Pipeline.run(ctx) do
      {:ok, result} ->
        # Result format depends on op, but for now we unify
        format_generate_response(result)

      {:error, reason} ->
        Logger.error("ReqLLMProvider pipeline failed: #{inspect(reason)}")
        {:error, reason}

      stream when is_struct(stream, Stream) or is_function(stream, 2) ->
        stream
    end
  end

  # ===========================================================================
  # Direct Z.AI/Anthropic Implementation (Bypassing ReqLLM/ReqAnthropic)
  # ===========================================================================

  @impl true

  defp http_request(base_url, headers, payload, model) do
    url = "#{base_url}/v1/messages"

    case Req.post(url, headers: headers, json: payload, receive_timeout: 60_000) do
      {:ok, %{status: 200, body: body}} ->
        handle_success_response(body, model)

      {:ok, %{status: status, body: body}} ->
        log_and_return_error("Z.AI Error #{status}: #{inspect(body)}")

      {:error, reason} ->
        log_and_return_error("Z.AI Request Failed: #{inspect(reason)}")
    end
  end

  defp handle_success_response(body, model) do
    text =
      case body["content"] do
        [%{"text" => t} | _] -> t
        _ -> ""
      end

    usage = body["usage"] || %{}

    {:ok,
     %{
       text: text,
       usage: usage,
       finish_reason: body["stop_reason"],
       provider: :anthropic,
       model: model
     }}
  end

  defp log_and_return_error(message) do
    Logger.error(message)
    {:error, message}
  end
end
=== llm/pipeline.ex lines 40-75 ===
  ## Returns

    * `{:ok, result}` - Successful completion with result
    * `{:error, reason}` - Error with reason
    * `Stream.t()` - For streaming responses
  """
  @spec run(ctx()) :: result()
  def run(ctx) do
    Logger.debug("Pipeline starting with operation: #{ctx[:op]}")

    result =
      Enum.reduce_while(@steps, ctx, fn step, acc ->
        Logger.debug("Executing pipeline step: #{step}")

        case step.run(acc) do
          {:ok, updated_ctx} ->
            {:cont, updated_ctx}

          {:halt, result} ->
            # Step wants to short-circuit (e.g., guardrail failure)
            {:halt, result}

          {:error, err} ->
            Logger.error("Pipeline step #{step} failed: #{inspect(err)}")
            {:halt, {:error, err}}

          stream when is_struct(stream, Stream) or is_function(stream, 2) ->
            # Streaming response path
            {:halt, stream}
        end
      end)

    # Transform final context to result if we completed all steps
    case result do
      %{} = final_ctx ->
        {:ok, final_ctx[:result] || final_ctx[:response]}

=== llm/pipeline/invoke.ex lines 100-160 ===
=== llm/pipeline/steps/invoke.ex lines 100-160 ===
        do: [{:response_format, params[:response_format]} | opts],
        else: opts

    if params[:extra], do: Keyword.merge(opts, params[:extra]), else: opts
  end

  defp build_req_llm_options(_), do: []

  # Streaming response translation (streams bypass Postprocess step)
  defp translate_stream_chunk(chunk) do
    # Translate streaming chunk to our format
    %{
      delta: get_chunk_delta(chunk),
      finish_reason: get_in(chunk, [:finish_reason]),
      raw: chunk
    }
  end

  defp get_chunk_delta(chunk) do
    get_in(chunk, [:delta]) ||
      get_in(chunk, [:choices, Access.at(0), :delta]) ||
      %{}
  end

  defp normalize_error({:error, %{status: 429} = error}) do
    {:error, :rate_limited, error}
  end

  defp normalize_error({:error, %{status: status} = error}) when status >= 500 do
    {:error, :provider_error, error}
  end

  defp normalize_error({:error, %{status: 401} = error}) do
    {:error, :authentication_error, error}
  end

  defp normalize_error({:error, %{status: 400} = error}) do
    {:error, :invalid_request, error}
  end

  defp normalize_error({:error, :timeout} = error) do
    {:error, :timeout, error}
  end

  defp normalize_error(error) do
    {:error, :unknown_error, error}
  end
end
