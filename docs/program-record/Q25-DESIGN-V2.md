# Q-25 Design v2 — `OTEL.with_span/3` do-block form never spans

**Queue:** Q-25 (`amcp-v8a1`), OPEN. Found by backlog branch 5 (test-integrity): the Phase 1 tracing wrapper's do-block form evaluates its block in the caller, so the wrapped work never runs inside a span.
**Repo:** jmanhype/cybernetic-amcp @ `2a5e070`.
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Supersedes:** `Q25-DESIGN.md` (v1), md5 `703a9b15f4a8f4f61324e25bd0a1f0a2` — verified before this revision; v1 stays byte-unchanged.
**WC pass:** `Q25-DESIGN-WC-REVIEW.md` — Codex seat (OpenAI, a different family from the designer, per Jay's 2026-12-02 cross-family ruling), 36 claims scored: **6 SURVIVES · 16 WEAKENED · 14 REFUTED**. Verdict: **REJECT Option A as specified** — the macro direction remains viable after the private-helper, arity, caller-compilation, and fail-open-gate defects are resolved. The orchestrator's verification execution-proved both halves of the census correction on pristine `2a5e070` (§0).
**Gates adopted:** Jay adopted WC gates **G1–G11 in full on 2026-12-02**. This v2 folds all eleven in as binding bars; each is marked where it lands. D1–D6 are restated in §9, with changes from v1 flagged.
**Charter:** of 7 `with_span` call sites in `lib/`, exactly 2 use the broken do-block form — NonceBloom validation (`nonce_bloom.ex:99`) and the S2 Coordinator's slot reservation (`coordinator.ex:121`) — and they emit hollow, ~zero-duration spans carrying a `:result` attribute while their events and attributes land on no span. The other 5 sites use the fn form and span correctly today. One integration suite (5 tests) is gated off by a self-probing gate in `test_helper.exs` because of this defect.

**Headline:** the defect, its mechanism, its two broken sites, and the direction of the fix all survived a cross-family refutation, and the census correction is now backed by an executed probe on both halves. What WC killed is v1's *specification* of the fix: the macro cannot forward to a private helper (G1), the "gate lifts with zero test edits" bar contradicts the source (G2), the low-arity do-block form the design's own test uses is unspecified (G3), and one compatibility break (nil returns) was unnamed (G4). This v2 repairs the specification; the recommendation — Option A, macro conversion in the wrapper — is unchanged.

---

## 0. What WC settled (and what it did not touch)

Execution-verified by the WC orchestrator on pristine `2a5e070` (build route: `/var/tmp` copy, OTP 27.3.4 + Elixir 1.18.4, `MIX_ENV=test`), and carried into this v2 as proven fact, not argument:

- **The fn form spans.** `mix test test/cybernetic/telemetry/span_seams_test.exs` → 3 tests, 0 failures; the suite's pid-exporter Collector captures real span records through the wrapper's fn form, publish→consume→dispatch parenting intact.
- **The do-block form is hollow.** In the same boot, `test_helper.exs` printed its `:requires_otel_spans` exclusion, naming `:undefined` span context inside the block — the gate's own probe reproducing the defect live.
- **Exactly 7 wrapper sites in `lib/`** (grep-settled): `nonce_bloom.ex:99`, `coordinator.ex:121` (do-block); `publisher.ex:100`, `vsm/amqp_consumer.ex:204,209`, `vsm/system4/amqp_consumer.ex:243,248` (fn).
- **No dynamic invocation of `with_span` exists** — no captures (`&OTEL.with_span`), no `apply/3`, no `:with_span` atom dispatch anywhere in `lib/` or `test/` (grep-settled during this revision). The macro conversion therefore breaks no dynamic caller; §3.5 states the resulting constraint.

## 1. The defect (v1 §1, carried with two WC-forced phrasing corrections)

`lib/cybernetic/telemetry/otel.ex` at `2a5e070`: head at :132 is a plain `def with_span(name, attributes \\ %{}, fun_or_opts \\ [])`. The do-block clause (:135–145) matches a non-empty keyword `opts`, pulls `Keyword.get(opts, :do)`, and delegates with `fn -> block end` (:143). But for a plain function, `foo a, b do body end` passes `[do: <value of body>]` — the body is **evaluated in the caller before dispatch**, so `block` is the already-computed return value and `fn -> block end` wraps a constant. Only a macro receives the block as unevaluated AST. The fn clause (:148) is the real implementation: `Tracer.with_span` with `fun.()` inside, plus result tagging at :153–160.

Two corrections to v1's phrasing, both seat-forced and accepted:

1. **The hollow span is emitted only for normally-returning bodies.** A body that raises/throws/exits during evaluation never enters the wrapper, so no span is created at all. Both real broken bodies return tuples on all paths (§4.2), so the hollow-span account holds for the two sites that exist — stated now as a scoped claim, not a universal.
2. **Events/attributes inside the block do not always "land on nothing."** They miss the intended span; under an ambient span they *contaminate that span* instead, and nested spans can acquire the ambient parent. In the minimal tree there is usually no ambient span (the gate probe's `:undefined` reading); in a traced request path, contamination is the accurate word.

## 2. Census (carried; adjacent census corrected per G5)

Wrapper sites: the 7 in §0, unchanged from v1 §2 (2 broken do-block, 5 working fn). Test-side sites, unchanged: `span_seams_test.exs:87,124` (fn); `anthropic_integration_test.exs:269` (do-block, inside a nested `defmodule TracedProvider` — this matters in §5); the gated suite's 9 do-block sites (`otel_trace_propagation_test.exs` :37, :42, :63, :92, :96, :105, :127, :142, :153).

**Direct-SDK census — corrected (G5).** V1's list contained a phantom site and stale line numbers throughout; its count of 8 was coincidentally right. The verified list of `OpenTelemetry.Tracer.with_span` sites in `lib/` outside `otel.ex` is exactly **8**:

| Site | Lines |
|---|---|
| `vsm/system4/router.ex` | :28, **:173** (v1 said :159) |
| `vsm/system4/providers/ollama.ex` | :34 |
| `vsm/system4/providers/openai.ex` | :36 |
| `vsm/system4/providers/together.ex` | :35 |
| `vsm/system5/policy_intelligence.ex` | **:108, :119, :130** (v1 said :98, :109, :120) |

**`vsm/system5/sop_shim.ex` has no `with_span` call** — v1 listed it as a ninth enumeration entry under a headline of 8; its only Tracer reference is `current_span_ctx()` at :158. It is struck. The Anthropic provider's direct call remains commented out at `providers/anthropic.ex:91` — still out of scope (D5).

The SDK pipeline behind the wrapper is real (v1 §3, unrefuted): deps at `mix.exs:117–122`, production OTLP/batch config at `config/runtime.exs:328–347`, `OTEL.setup()` at boot (`application.ex:22–30`), test env `traces_exporter: :none` with per-test exporter installation. Fixing the wrapper is sufficient; §8 bounds what that proves.

## 3. The fix as specified — Option A, repaired (G1, G3)

### 3.1 Shape

In `lib/cybernetic/telemetry/otel.ex`:

- `with_span/3` (and its default-generated /1 and /2 heads) becomes a **`defmacro`**.
- The current fn clause (:148) becomes a **public runtime helper, `do_with_span/3`**, carrying the implementation verbatim: `Tracer.with_span` around `fun.()`, result tagging exactly as :153–160 (§4.3). It is marked `@doc false` and documented in the moduledoc as an internal entry point that exists because macro expansions execute in caller modules. The word "private" from v1 §6 does not survive: a `defp` is unreachable from expanded code in other modules — that was the seat's build-blocker, and it is the reason this helper is exported.

### 3.2 Why a public helper, not a fully inlined expansion [reviser pick RP1]

The alternative G1 allows — inlining the whole implementation into the macro expansion — was rejected for three reasons. (1) The tagging logic references `Tracer`/`Span` internals aliased inside OTEL; inlining forces fully-qualified SDK references into every caller's expansion and couples every caller to OTEL's internals. (2) One implementation in one place: tagging fixes land once, and stack traces name `OTEL.do_with_span/3` instead of anonymous expansion frames at every site. (3) The helper is *safe to call directly* — a caller invoking `do_with_span(name, attrs, fun)` gets exactly the old fn-form behaviour, correctly spanned — so the exported surface creates no new trap, unlike the do-block form it replaces. The name `do_with_span/3` is kept from v1 to minimise diff noise; only its visibility changed.

### 3.3 Dispatch — the supported forms (G3)

A do-block is always a literal keyword list at the call site (the compiler constructs it), so the macro dispatches on AST shape. Exactly three forms are supported:

| Form | Example | Expansion |
|---|---|---|
| fn, 3-arity | `with_span(name, attrs, fn -> … end)` | `do_with_span(name, attrs, fn_ast)` — forwarded unchanged |
| do-block, 3-arity | `with_span(name, attrs, do: block)` | `do_with_span(name, attrs, fn -> block end)` |
| do-block, 2-arity | `with_span(name, do: block)` | `do_with_span(name, %{}, fn -> block end)` — the keyword lands in the *attributes* position under the defaults head; the macro must detect `[do: _]` there explicitly |

The 2-arity do-block is the form the gate probe's sibling calls and v1's own §9 test 1 use; v1 never specified its dispatch. It is specified now.

**Unsupported forms, with their failure modes stated:** a bare 2-arity non-do call (`with_span(name, fun)` or `with_span(name, attrs)`) is **not** a supported form [reviser pick RP3] — no caller in the tree uses it, and today it raises `FunctionClauseError` (the defaults route `[]` into clauses that reject it). The macro raises a compile-time error naming the supported forms rather than guessing whether the second argument is attributes or a function — a variable in that position is genuinely ambiguous at expansion time, and a loud compile error beats a silent mis-binding. A non-literal last argument (a variable holding a fun) takes the fn path and forwards to the helper, whose runtime `is_function/1` guard preserves today's loud `FunctionClauseError` for junk — the same failure the current code gives for a trailing keyword without `:do` or an explicit `[]`.

### 3.4 Expansion semantics (hygiene, evaluation, bindings)

- The block AST is wrapped once, as `fn -> block end`, in the caller's context. It evaluates **exactly once**, inside the helper's `Tracer.with_span` — never in the caller.
- Caller variables bound before the call are captured by the closure, as at the 5 existing fn sites. Variables *assigned inside* a do-block no longer leak into the caller's scope (under the broken form they did, because the block ran in the caller). Both lib bodies were audited for this during this revision: site #1's block is a self-contained `with/else` whose value is the call's return; site #2 computes `new_state` inside and returns it inside the `{:reply, …}` tuple — nothing assigned inside either block is read after the call. Test bodies are compiler-checked at build: a leaked-binding assumption surfaces as a compile error or an unbound-variable warning, not a silent change, and the build bars (§11) treat either as a stop.
- Nested `with_span` calls (gated suite :37/:42, :92/:96/:105; consumers :204/:209, :243/:248) work under the caller's module-level `require` (§5); no per-call ceremony.

### 3.5 Constraint created

After this build, `with_span` exists **only** as a macro. Any future capture (`&OTEL.with_span/3`), `apply/3`, or behaviour-callback use will fail — loudly, at compile or call time — and the correct route for such a caller is `do_with_span/3` directly (§3.2, point 3). §0 verified no such caller exists today. The moduledoc states this so the constraint is discovered from the API, not from a crash.

## 4. Compatibility contract (G4)

V1's D3 promised tagging "preserved exactly." That phrase is struck. The contract is:

### 4.1 Return passthrough

The helper returns `fun.()`'s value verbatim — as the current fn clause does (:148–161 returns `result`). Callers keep receiving exactly what their block/function returns.

### 4.2 The nil change — named, deliberate, blast radius checked

Today, a do-block whose body returns `nil` yields **`:ok`** from the wrapper: the evaluated `nil` lands in the keyword list, `Keyword.get(opts, :do)` returns `nil`, and the clause routes to `fn -> :ok end` (:138–140). Under the macro, a nil-returning block yields **`nil`** — the value the work actually produced. The `:ok` was a fabricated return: the wrapper inventing a result. This is an intentional repair, not a compatibility guarantee, and it is the one caller-visible behaviour change at the two broken sites.

Blast radius, verified by reading both bodies at `2a5e070` during this revision:

- **Site #1** (`nonce_bloom.ex:99`): the block is a `with/else` over four checks; every path returns `{:ok, map}` or `{:error, atom}` (the function's own `@spec` is `{:ok, map()} | {:error, atom()}`). It cannot return `nil`.
- **Site #2** (`coordinator.ex:121`): the block returns `{:reply, :ok, new_state}` or `{:reply, :backpressure, new_state}` — the `handle_call` return itself. It cannot return `nil`.
- The gate probe's block returns a boolean; the gated suite's blocks return span contexts and tuples. No production or test body in the tree returns `nil` through the do-block form.

So the change is observable only by a hypothetical future nil-returning block, for which `nil` is the correct answer. No caller is adjusted.

### 4.3 Tagging — preserved for returning calls, with two named exceptions

The helper keeps :153–160 verbatim: `{:ok, _}` → `:result "success"`; `{:error, reason}` → `:result "error"` + `:error_reason inspect(reason)`; anything else → `:result "unknown"`. Two acknowledgements replace "exactly":

1. **Site #2's spans carry `:result "unknown"`.** Its block returns `{:reply, …}` tuples, which fall into the catch-all. That was true of the (hollow) spans before and remains true; renaming the Coordinator's tagging is a dashboard-semantics change outside this build.
2. **A preserved wart:** the `{:error, _}` arm sets attributes but never sets the span *status* to `:error`. The seat weakened v1's "handles results correctly" on exactly this. It is preserved as-is — changing status-setting would alter the spans of the 5 working fn sites, which the must-NOT list (§10) forbids. Named here so nobody reads preservation as endorsement.

### 4.4 Exceptions move inside the span — propagation unchanged

Today, a do-block body that raises raises in the caller *before any span exists* (§1, correction 1). After the fix, the raise happens inside `Tracer.with_span`: the SDK records the exception on the span, sets its error status, and re-raises. Caller-visible behaviour — the raise itself, its class/reason, and its consequence at both sites (NonceBloom does not rescue; a raise in the Coordinator's `handle_call` crashes the call either way) — is unchanged. No `:result` attribute is set on the raise path; tagging runs only after `fun.()` returns, exactly as in today's fn form, and the SDK's exception event is what carries the failure. This migration is a consequence of the fix, stated here so the build's tests assert propagation (same raise out) rather than rediscovering the span-side difference.

## 5. Caller compilation — the require census, and the test_helper contradiction resolved (G2)

A macro must be `require`d by every module that invokes it; `alias` alone does not suffice, and fully-qualified invocation does not exempt the caller. V1 counted up to 5 lib header touches and claimed the gated suite and `test_helper.exs` needed none. **That claim is dead.** Every file that invokes `with_span` and lacks a `require Cybernetic.Telemetry.OTEL` gets exactly one require line:

| # | File | Current state | Touch |
|---|---|---|---|
| 1 | `lib/cybernetic/core/security/nonce_bloom.ex` | `alias` at :9 | +1 require line |
| 2 | `lib/cybernetic/vsm/system2/coordinator.ex` | `alias` at :7 | +1 require line |
| 3 | `lib/cybernetic/core/transport/amqp/publisher.ex` | fully-qualified calls | +1 require line |
| 4 | `lib/cybernetic/vsm/amqp_consumer.ex` | fully-qualified calls | +1 require line |
| 5 | `lib/cybernetic/vsm/system4/amqp_consumer.ex` | fully-qualified calls | +1 require line |
| 6 | `test/test_helper.exs` | fully-qualified probe call at :93, **no require anywhere in the file** | +1 require line |
| 7 | `test/integration/otel_trace_propagation_test.exs` | `alias` at :3 | +1 require line |
| 8 | `test/cybernetic/telemetry/span_seams_test.exs` | `alias` at :22 | +1 require line |
| 9 | `test/cybernetic/vsm/system4/anthropic_integration_test.exs` | fully-qualified call at :269 **inside nested `defmodule TracedProvider`** | +1 require line **inside the nested module** — a require on the outer test module does not reach it |

Nine files, one line each, **zero call-site syntax changes** — that is the honest price of Option A, replacing v1's "zero call-site rewrites" (which conflated syntax with files touched). The compiler fails loud on any missed file, so the census is self-checking at build; the build report enumerates the final set.

**The G2 resolution, plainly:** v1 §5/§9.5's bar — "the suite un-gates with no test_helper edit" — is unachievable under Option A, because the probe's fully-qualified call cannot macro-expand without a require in scope; unconverted, `test_helper.exs` would raise at suite boot instead of printing the exclusion. This v2 takes horn (a) of G2: **`test_helper.exs` gains exactly one line, `require Cybernetic.Telemetry.OTEL`, and the acceptance bar is reworded** (§11) to "zero edits to the gated suite's tests; one require line in test_helper and one in the gated suite's header." This was not a free choice between equals: horn (b) — keeping the probe callable as-is — would require `with_span/3` to remain a runtime function alongside the macro, which one name/arity cannot be (and D2 rules out splitting the forms across two names). The require line is a *consequence* of D1+D2, recorded here rather than discovered mid-build. The probe's logic, the gate's tag, and the gated suite's assertions are all untouched.

## 6. Test plan — executed span-presence proof, no mocks (G6, G8, G9, G10)

Reuse the `SpanSeamsTest.Collector` pattern (pid exporter + `:opentelemetry` restart + restore on exit), in a new file `test/cybernetic/telemetry/otel_with_span_test.exs`, `async: false` like the seams suite (the harness mutates global exporter state). The tracer is never mocked; all assertions are on captured span records. **No duration assertion appears anywhere** — v1 §9.2's "non-trivial duration" is struck (G8): fast correct work can be brief and a hollow span can be delayed by scheduling; events, identity, and parenting are the evidence.

1. **Do-block context proof** — inside `OTEL.with_span "probe" do … end` (2-arity form, §3.3), `:otel_tracer.current_span_ctx()` is not `:undefined`; a nested do-block span is captured with the outer span as parent and the same trace id. A 3-arity do-block case runs alongside it.
2. **Site #1 proof** — call the real `NonceBloom.validate_message/1` on a valid message; a captured span named `nonce_bloom.validate` carries the `validation_success` **event on that span record**. (On the pristine tree this is red in the specific way v1 named: a hollow span may be captured, but the event is not on it.)
3. **Site #2 proof, with the process boundary stated (G10)** — drive the real `Coordinator.reserve_slot/1` through the GenServer; the captured `s2.reserve_slot` span carries the `coordinator.*` attributes and the `slot_reserved` event. **What is claimed:** the span exists, inside the server process, with its events and attributes. **What is not claimed:** parenting of that span to any caller-side span. `GenServer.call` carries no otel context and `reserve_slot/1` has no context parameter, so the server-side span is a root (or ambient) span; the gated suite's trace-id assertions all read the *test process's own* context and are satisfiable without cross-process parenting (verified by reading the suite at `2a5e070` during this revision). Wiring context across the Coordinator boundary — the inject/extract pattern the AMQP path uses — is a separate propagation build, out of scope here, and no bar below rests on it.
4. **Per-site fn proof, discriminating the two consumers (G6)** — the seams suite proves sites #3/#4/#5 (publisher + VSM consumer) unchanged. For sites #6/#7, name-matching cannot distinguish System4's `amqp.consume`/`vsm.dispatch` spans from the VSM consumer's identically-named pair (the seat's REFUTED, confirmed by the orchestrator's probe). The new test file therefore **drives `Cybernetic.VSM.System4.AMQPConsumer`'s message handler in its own test** with a crafted message and asserts the captured set contains its consume span with the dispatch span as its child — test isolation is the discriminator: in that drive, no other module's `amqp.consume` can be the captured one. All 7 lib sites are thereby proven spanned *by drive*, not by name.
5. **Fn-form regression** — `span_seams_test.exs` passes with its test logic byte-unchanged (its only edit is §5's require line); the macro must not break the 5 working sites or the Phase 1 parenting chain.
6. **Compatibility spot-checks (§4)** — a nil-returning do-block returns `nil` from `with_span` (pins §4.2 as intended behaviour, so a future "fix" back to `:ok` fails a test); a raising do-block re-raises the same error to the caller (§4.4).
7. **Acceptance / un-gating** — with the fix, the `test_helper` probe passes and `mix test --include integration test/integration/otel_trace_propagation_test.exs` runs all 5 tests green, the suite's assertions untouched. If any gated test goes red on a cross-process parenting assertion this design says it does not make (§6.3), the build **stops and reports** — it does not edit the assertion (see §10).
8. **Semantic mutation bar (G9)** — the mutation is a one-line expansion change in the build copy: the do-block clause expands to *evaluate the block eagerly and wrap the value* (`block_result = <block>; do_with_span(name, attrs, fn -> block_result end)`) — v1's semantics, reproduced inside the macro. This mutation **compiles** (the require census is unaffected), and under it tests 1–3 must fail on their event/context/parenting assertions and the gate probe must print the exclusion again. A mutation run that fails on compilation does not count as the bar tripping; the build report shows the assertion failures.
9. Full suite vs the 23-name environment baseline; BOOT_OK soak (`boot_check.exs`, `mix run --no-start`).

## 7. The gate, honestly (G7)

V1 rested acceptance on the self-lifting gate and called the gate a tripwire. Both framings are corrected. The gate's failure path *excludes* the suite and prints a line; nothing in the suite run fails. A regression would therefore disable the evidence rather than fail the build — the seat's REFUTED stands.

Resolution [reviser pick RP2]: **the acceptance bar rests on §6's Collector proofs alone.** The gate is demoted to a reported signal: the build report includes a full-suite boot log, and that log must show **no `:requires_otel_spans` exclusion line** — evidence the probe passes in the real suite environment, corroborating §6 without being load-bearing. Making CI fail when the exclusion string appears in test output is a workflow change outside this build's diff discipline; it is named here as the honest way to make the gate a real tripwire, and it is **not** in this build — it enters only on a separate ruling from Jay. D4 is restated accordingly (§9).

## 8. Production claims, bounded (G11)

What the build's proof establishes: spans are created around the wrapped work at all 7 sites and handed to the configured pipeline, under test configuration with a test-installed exporter. What it does not establish, and this design does not claim: production batch processing, sampling behaviour, OTLP export, or collector ingestion — the §6 harness replaces exporter config and restarts `:opentelemetry`, so it validates span creation, not the production export path. Whether a collector listens at `OTEL_EXPORTER_OTLP_ENDPOINT` in a given deployment remains an operations question (v1 §3's boundary, kept verbatim in substance).

## 9. Decisions for Jay (restated from v1 §10; changes flagged)

- **D1 — Fix shape.** Macro conversion (A) vs call-site migration (B) vs SDK-direct at the broken sites (C). **Recommend A — UNCHANGED**, but A *as respecified in §3*: public `@doc false` helper (G1), three-form dispatch (G3), nine one-line require touches (§5). WC refuted A's v1 specification, not its direction; B's and C's rejections in v1 §6 stand (the seat's "A is not the *only* option that fails loud" is accepted — exclusivity is no longer part of the argument; A is recommended because it makes the documented API true and kills the trap for future callers).
- **D2 — One public form. Recommend yes — UNCHANGED in substance, now enumerated:** the macro accepts exactly the three forms in §3.3 (fn 3-arity; do-block 3-arity and 2-arity). The bare 2-arity non-do form is unsupported and fails loudly (RP3).
- **D3 — Result tagging. CHANGED.** V1: "preserved exactly." V2: tagging preserved verbatim for returning calls (§4.3), with the nil-return repair (§4.2), the `{:reply, …}` → `"unknown"` outcome at site #2, the no-`:result`-on-raise path (§4.4), and the preserved no-error-status wart all named. **Recommend preserve as respecified.**
- **D4 — The test_helper gate. CHANGED.** V1: "leave untouched." V2: the gate's probe logic and tag stay, `test_helper.exs` gains exactly one require line (§5 — a forced consequence of D1+D2, per G2), and the gate is demoted from acceptance bar to reported signal (§7, per G7); making it a CI tripwire is a separate ruling, not this build. **Recommend as respecified.**
- **D5 — Anthropic provider's commented-out span** (`providers/anthropic.ex:91`) is **out of scope — UNCHANGED.** It is the SDK-direct idiom, not this wrapper.
- **D6 — Hollow historical spans. Recommend note-only — UNCHANGED**, with the seat's weakening recorded: that production emitted these spans is code-evidenced (the two sites run the clause on normally-returning calls), not observed — no production telemetry was inspected. This document, as corrected in §1, is the note; no backfill or correction is possible for ephemeral telemetry.

## 10. Must-NOT list

- No call site left silently unspanned: after the build, all 7 lib sites are proven spanned **by drive** (§6.2–6.4) — the 2 do-block sites by the new Collector proofs, the 5 fn sites by the unchanged seams suite plus the dedicated System4-consumer drive. Name-matching alone is not proof for sites #6/#7.
- No mocking the tracer, no asserting "the wrapper was invoked," **no duration assertions** (G8). The proof is captured span records with events/attributes/parenting on them.
- No un-gating by editing the gate's logic, the tag, or the gated suite's assertions. The permitted test-side edits are exactly §5's require lines (test_helper, gated suite header, seams header, anthropic nested module) and the new test file. The suite un-gates because the probe passes, or Q-25 is not closed.
- No behaviour change at the 5 working fn sites beyond §5's require lines: their span names, attributes, tagging (including the §4.3 wart), and parenting are pinned by the existing seams tests.
- No silent compatibility drift: the §4 contract is the whole list of caller-visible changes — nil returns, exception-into-span, nothing else. Anything else the build notices gets reported, not absorbed.
- No cross-process parenting claim for the Coordinator site (§6.3), and no scope creep into the direct-SDK sites (§2) or the Anthropic comment (D5).
- If a gated test fails on an assertion this design says the fix does not provide, the build stops and reports; it never weakens the assertion to go green.

## 11. Build bars (summary)

1. Reproduction-red on pristine `2a5e070`: §6 tests 1–3 fail (event/context/parenting assertions), gate probe excludes the propagation suite.
2. §6 tests 1–6 green on the branch; seams suite green with its logic byte-unchanged.
3. Acceptance (§6.7): all 5 propagation tests pass under `--include integration`, assertions untouched; test-side diff is exactly §5's four require lines plus the new test file.
4. Mutation bar (§6.8) trips as specified — the compiling eager-evaluation mutation fails tests 1–3 on assertions, and the probe prints the exclusion under mutation.
5. Gate signal (§7): the build report's full-suite boot log contains no `:requires_otel_spans` exclusion line.
6. Full suite: no names outside the 23-name environment baseline; BOOT_OK.
7. Diff audit: lib logic confined to `otel.ex`; every other touched file (lib or test) is a 1-line require header from §5's census, enumerated in the build report — any further touch is a stop-and-report.

## 12. Revision record (v1 → v2)

- **G1 folded (§3.1–3.2):** the helper is a public `@doc false` `do_with_span/3`; "private" is struck. Helper-vs-inline resolved as RP1.
- **G2 folded (§5):** the test_helper contradiction resolved on paper — one require line in `test_helper.exs`, the bar reworded, and the same correction extended to the gated suite and two further test files v1 missed. Recorded as a consequence of D1+D2, not a reviser pick.
- **G3 folded (§3.3):** three-form dispatch specified, including the 2-arity do-block whose keyword lands in the attributes position.
- **G4 folded (§4):** the compatibility contract replaces "preserved exactly" — nil repair named with its verified blast radius, exception migration stated, site #2's `"unknown"` tagging and the no-error-status wart acknowledged.
- **G5 folded (§2):** corrected direct-SDK census — 8 sites, Router :28/:173, PolicyIntelligence :108/:119/:130, sop_shim struck.
- **G6 folded (§6.4):** per-site proof by drive; the System4 consumer gets its own test because name-matching cannot distinguish it.
- **G7 folded (§7):** acceptance moved off the gate onto the Collector proofs; gate demoted to a reported signal; CI tripwire named as a separate ruling. Resolved as RP2.
- **G8 folded (§6):** the duration assertion is struck everywhere.
- **G9 folded (§6.8):** the mutation is a compiling one-line expansion change, not a source revert; compilation failure under mutation does not count.
- **G10 folded (§6.3):** process-boundary honesty — server-side span existence/events/attributes claimed; cross-process parenting explicitly not claimed and no bar rests on it.
- **G11 folded (§8):** production claims bounded to span creation and handoff under test configuration.
- Census correction, failure mechanism, SDK-pipeline findings, and Options B/C pricing carry over from v1 as they survived WC (with §1's two phrasing corrections). Below gate weight and not carried, per the WC review: macro compile-time cost and stacktrace shape (build-report observations), harness global-state warning (the seams pattern is already the suite's established practice; the new file inherits it and runs `async: false`).

**Reviser picks made in this v2** (each marked in place; none silent):

- **RP1 (§3.2):** public `@doc false` helper over fully inlined expansion — one implementation, caller insulation from SDK internals, a directly-callable safe fallback surface.
- **RP2 (§7):** G7 resolved by moving the acceptance bar off the gate (Collector proofs carry it; exclusion-absence is reported evidence) rather than wiring CI to fail on the exclusion string — the CI change sits outside this build's diff discipline and enters only on its own ruling.
- **RP3 (§3.3, §9 D2):** the bare 2-arity non-do call is declared unsupported with a loud compile-time error, rather than adding dispatch for a form with zero callers in the tree and an ambiguous variable case.
