# Q-25 Design — WC (Weaponized Curiosity) Refutation Review

Design under review: `Q25-DESIGN.md` (census at main `2a5e070`).
Review seat: **OpenAI, via the Codex CLI** (`codex` v0.159.2, `/home/hatch/.local/bin/codex`) — a genuinely different model family from the Claude-family designer, per Jay's 2026-12-02 ruling (WC first on all seven designs, cross-family seats).
Seat's raw output, verbatim: `wc-q25-probes/codex-raw-output.txt`. Brief: `wc-q25-probes/brief.md`.
Orchestrator verification: independent greps at `2a5e070` + an executed probe (span seams suite on a pristine build copy), reported in §3 in the orchestrator's own voice.

**Seat's overall verdict: "REJECT AS SPECIFIED; the macro approach remains viable after the private-helper, arity, caller-compilation, and fail-open gate defects are resolved."**
**Orchestrator's summary: the census correction at the heart of the design SURVIVES — both halves are now execution-verified (§3.3). What fails is Option A *as specified*: it contains one build-blocking impossibility (private helper), one self-contradiction (the "zero test edits" gate bar vs. the missing `require` in test_helper), and one unnamed compatibility break (nil returns). All three are repairable in a v2 without changing the recommendation's direction.**

---

## 1. The Codex seat's verdicts (attributed)

36 claims classified: **6 SURVIVES · 16 WEAKENED · 14 REFUTED.**

### 1.1 Census correction and failure mechanism (8 claims: 2 S / 4 W / 2 R)

| Claim | Seat verdict |
|---|---|
| The fn form spans the work | **SURVIVES** — `fun.()` is lexically inside `Tracer.with_span`; the shown code supports a real span scope around normal execution |
| The fn form handles results correctly | **WEAKENED** — `{:reply, :ok, state}` classifies as `"unknown"`; `{:error, _}` sets attributes but no error status; a raise bypasses all wrapper result tagging |
| The do-block evaluates before the wrapper starts its span | **SURVIVES** — a plain function receives the evaluated keyword argument; nothing downstream can recover the computation |
| `Keyword.get/2` might rescue the do-block | **REFUTED** — it retrieves the computed value; worse, a body returning `nil` takes the no-block fallback and the wrapper returns `:ok` instead of `nil` |
| Every do-block call emits a hollow span | **REFUTED** — a body that raises/throws/exits during argument evaluation never enters the wrapper, so no span is created at all; sampling/exporter config also gate emission |
| "~zero duration counterfeit span" is exact | **WEAKENED** — "span around the already-computed return value" is exact; duration includes wrapper/tagging work and scheduling can inflate it |
| Events and attributes inside the block are lost | **WEAKENED** — they miss the intended span, but under an ambient span they *contaminate that span* instead of disappearing; nested spans can acquire the ambient parent |
| Historical production emitted these hollow spans | **WEAKENED** — code shows what *would* happen on normally-returning recorded calls; no production observation establishes these paths ran, were sampled, or exported (bears on design decision D6) |

### 1.2 Call-site census (5 claims: 1 S / 2 W / 2 R)

| Claim | Seat verdict |
|---|---|
| Exactly seven wrapper sites exist in `lib/` | **WEAKENED** — the brief's excerpts establish 3 of them; the rest is asserted inventory without search output (see §3.1 — the orchestrator's grep settles this) |
| The two shown do-block sites are broken | **SURVIVES** — both perform telemetry operations during argument evaluation, before the intended span exists |
| All five fn sites are proven by the unchanged seam tests | **REFUTED** — two consumer implementations reuse the span names `amqp.consume`/`vsm.dispatch`; matching names cannot establish that *both* implementations executed |
| There are eight direct-SDK sites | **REFUTED** — the design's own enumeration sums to 9 once `sop_shim.ex` is counted (see §3.1 — the true census is more specific) |
| Exactly five gated tests / nine test call sites | **WEAKENED** — files not supplied in the brief; inventory, not inspectable evidence |

### 1.3 Option A, the defmacro recommendation (10 claims: 1 S / 4 W / 5 R)

| Claim | Seat verdict |
|---|---|
| Expansion can forward to a renamed **private** `do_with_span/3` | **REFUTED — the headline catch.** Expanded code executes in the caller module; a remote call cannot invoke a private function, and an unqualified call cannot reach OTEL's private implementation either. The design needs an exported runtime helper or the implementation inlined in the expansion |
| One macro name can support fn and do forms | **SURVIVES** — macro clauses can distinguish a literal keyword block from other AST; but runtime `is_function` guards cannot simply be transplanted onto unevaluated AST |
| Default arguments convert mechanically | **WEAKENED** — `with_span "probe" do … end` puts the keyword block in the *attributes* position of the generated 2-arity macro, leaving `fun_or_opts` as `[]`; explicit low-arity dispatch is required. The design's own §9 test 1 uses this form |
| Result tagging survives **exactly** | **REFUTED** — a correctly-executing nil-returning do-block returns `nil`; the current clause returns `:ok`. Exceptions also move from outside the wrapper to inside its scope. Intentional repairs must be distinguished from compatibility guarantees |
| Hygiene is the only easy part | **WEAKENED** — no expansion is shown; evaluation count, caller-variable access, `binding()`, and the anonymous-function lexical boundary (which changes binding behaviour vs. the eager block) are unaudited |
| Require-line changes are sufficient everywhere | **REFUTED** — sufficient for ordinary remote macro invocation; they do not preserve remote captures, `apply/3`, or callers expecting an exported runtime function |
| Nested calls are inherently problematic | **WEAKENED** — ordinary nesting under a module-level `require` is fine; calls emitted by *other* macros need separate auditing |
| "Zero call-site rewrites" accurately prices A | **REFUTED** — at best it means zero changes to invocation *syntax*; the design already requires caller-file header edits, and test_helper needs macro availability too — the one-file claim and the header-touch allowance contradict each other |
| Compile cost and stacktraces are settled | **WEAKENED** — requiring OTEL adds compile-time dependencies; helper visibility, closure frames, quote location metadata, and stacktraces are unspecified |
| A is the only option that prevents silent future misuse | **REFUTED** — option B also fails loud (late, unattractively); exclusivity does not establish correctness of this implementation |

### 1.4 The self-lifting gate as acceptance bar (6 claims: 1 S / 2 W / 3 R)

| Claim | Seat verdict |
|---|---|
| The probe measures the wrapper | **SURVIVES** — it calls the wrapper and evaluates a current-context predicate inside the block; a useful narrow reproduction of the eager-evaluation bug |
| A fresh task guarantees no inherited tracing context | **WEAKENED** — a fresh process clears its own dictionary, but tracing integrations can propagate task context; absence is not established by the shown code |
| Non-`:undefined` proves the intended span exists | **REFUTED** — the predicate checks neither span identity, recording status, name, parenting, export, nor restoration; any ambient context satisfies it |
| Macro conversion lifts the gate with zero helper edits | **REFUTED — the second headline catch.** The shown test_helper invokes the module remotely with no `require` in scope; after macro conversion the call cannot expand and fails as an undefined function instead of returning the probe boolean (see §3.2 — confirmed by inspection) |
| Leaving the gate is a regression tripwire | **REFUTED** — its failure path *excludes* the suite; unless CI separately fails on that exclusion, a regression disables the evidence instead of failing the build |
| Five green gated tests prove the production fix | **WEAKENED** — assertions not supplied; cross-process Coordinator parenting, exporter behaviour, and production configuration need separate evidence |

### 1.5 Collector proofs and mutation bar (7 claims: 1 S / 4 W / 2 R)

| Claim | Seat verdict |
|---|---|
| Captured SDK records are meaningful evidence | **SURVIVES** — events/attributes/IDs/parent IDs on real records are substantially stronger than asserting the wrapper was invoked |
| Captured records prove production pipeline correctness | **REFUTED** — the harness replaces exporter config and restarts `:opentelemetry`; it does not validate production batch processing, sampling, OTLP export, or collector ingestion (the design's §3 already bounds this claim; the seat holds the *test plan* to the same bound) |
| The proposed site tests prove parenting | **WEAKENED** — the listed site tests assert events/attributes; calling the Coordinator crosses a GenServer process boundary, and lexical nesting at the caller does not establish propagation into the server |
| "Non-trivial duration" is a useful acceptance assertion | **REFUTED** — no threshold is defined; fast correct work can be brief and a hollow span can be delayed by scheduling. Events and span identity are the stronger evidence |
| Restart-and-restore harness can be reused verbatim | **WEAKENED** — exporter/application changes are global state; serialization, reliable cleanup, and deterministic flush handling are required before it coexists safely with other tests |
| Reverting the macro proves the tests measure the wrapper | **WEAKENED** — only if the reverted code compiles and fails on the intended assertions; a revert can instead fail on macro imports/compilation, which establishes API incompatibility, not behavioural sensitivity |
| Fixing the wrapper is sufficient for the claimed scope | **WEAKENED** — it fixes lexical span scope for these bodies; process-boundary propagation and production export remain unestablished |

The seat also filed **11 gates** (reproduced into §4, merged with the orchestrator's).

---

## 2. Depth assessment (orchestrator)

The seat's output is **not shallow**. It found one build-blocking language-level impossibility the design missed (private-helper forwarding), one direct self-contradiction between the design's §5/§9.5 acceptance bar and the actual test_helper source (no `require`), and one precise semantic break hiding in the current clause's `nil` fallback. Its weaker hits are presentational rather than wrong: several WEAKENEDs amount to "the brief didn't include the evidence" (census counts, gated-test inventory) — those are settled by the orchestrator's greps in §3 rather than by argument. One seat overreach to note: "Every do-block call emits a hollow span — REFUTED" refutes a universal the design asserts only for normally-returning calls in substance (§1 of the design describes the emitted hollow span for the two real sites, whose bodies return tuples); the raise-during-evaluation case is real but neither of the two broken sites can raise before producing their telemetry calls in a way that changes the design's fix. The verdict stands against the design's unqualified phrasing, not against its substance.

---

## 3. Orchestrator verification (own voice — greps and executed probe at `2a5e070`)

### 3.1 Census counts, settled by grep

- **Wrapper sites in `lib/`: exactly 7 — the design's count is CORRECT.** `git grep` at `2a5e070`: `nonce_bloom.ex:99` (do-block), `coordinator.ex:121` (do-block), `publisher.ex:100` (fn), `vsm/amqp_consumer.ex:204,209` (fn), `vsm/system4/amqp_consumer.ex:243,248` (fn). The seat's WEAKENED on this claim was an evidence-presentation point; the fact holds.
- **Direct-SDK sites: the seat's REFUTED stands against the design's enumeration, with a correction to both.** Grep for `Tracer.with_span` in `lib/` (excluding `otel.ex` itself) finds exactly **8** real sites — but not the 8 the design lists: Router `router.ex:28` and **`:173`** (design says :159), providers `ollama.ex:34`, `openai.ex:36`, `together.ex:35`, PolicyIntelligence `policy_intelligence.ex:` **108, 119, 130** (design says 98, 109, 120). **`sop_shim.ex` has no `with_span` call at all** — its only Tracer reference is `current_span_ctx()` at :158. So the design's headline count (8) is coincidentally right while its enumeration contains a phantom site and stale line numbers throughout. A v2 must print the corrected list.

### 3.2 The test_helper `require` — seat's REFUTED confirmed by inspection

`test/test_helper.exs` at `2a5e070` contains **no `require` of `Cybernetic.Telemetry.OTEL` anywhere** (full-file grep: the only OTEL mentions are comments and the probe call at :93, made as a fully-qualified remote call). Under Option A as specified, that call cannot macro-expand; the file would raise `UndefinedFunctionError` at suite boot rather than print the exclusion. **The design's §9.5 acceptance bar — "gate lifts with zero test-helper/gated-suite edits" — is therefore unachievable as written.** Either test_helper gains a `require` line (a test-helper edit, honestly counted) or the wrapper keeps a runtime entry point. This must be resolved in v2, not discovered mid-build.

Two further seat claims confirmed from the source already in evidence: the **private-helper impossibility** (Elixir macro expansion executes in the caller's context; a `defp` in OTEL is unreachable from expanded code in other modules — the design's §6 wording "renamed private (`do_with_span/3`)" cannot be built as written; the helper must be public, e.g. `@doc false` exported, or the implementation inlined), and the **nil-return break** (`otel.ex` do-block clause: `Keyword.get(opts, :do)` returning `nil` routes to `fn -> :ok end`, so a nil-returning block currently yields `:ok` from the wrapper; any correct macro yields `nil`).

### 3.3 Executed probe — both halves of the census correction verified

The fn-form-spans claim was the load-bearing half of the census correction, so it was executed, not argued. Pristine `git archive 2a5e070` in `/var/tmp/amcp-q25probe`, established build route (OTP 27.3.4 + Elixir 1.18.4 under `~/workspace/tools/`, `MIX_ENV=test`):

- `mix test test/cybernetic/telemetry/span_seams_test.exs` → **3 tests, 0 failures.** The suite installs the pid-exporter Collector and captures real span records through the wrapper's fn form (publish→consume→dispatch parenting) — the fn form spans, by execution.
- In the **same boot**, test_helper printed: `test gate: :requires_otel_spans excluded — Cybernetic.Telemetry.OTEL.with_span/3 does not wrap its block in a span in this build (:otel_tracer.current_span_ctx/0 is :undefined inside the block)` — the do-block hollowness, reproduced live by the gate's own probe.
- (Postgrex connection-refused noise in the run is the known no-Postgres environment artifact of this VM; the app tolerates it in minimal mode and the tests passed.)

The seat's related REFUTED — "all five fn sites *proven* by the seams tests" — also stands after this probe: the seams suite exercises the publisher and the VSM consumer paths; nothing in it distinguishes the System4 consumer's identically-named `amqp.consume`/`vsm.dispatch` spans as having executed. Proof for site #6/#7 needs a per-site assertion (e.g. the `%{system: :system4}` attribute on the dispatch span), which the current suite's name-matching cannot provide.

---

## 4. Gates a v2 must carry (merged: seat's 11 + orchestrator's verification)

- **G1 — Exported helper.** The macro forwards to a *public* runtime helper (`@doc false` is fine) or inlines the implementation. The word "private" must not survive into v2's build shape. (Seat gate 1; orchestrator-confirmed, §3.2.)
- **G2 — test_helper contradiction resolved on paper.** V2 states explicitly which of these it is: (a) one `require Cybernetic.Telemetry.OTEL` line added to test_helper, with the acceptance bar reworded to "zero edits to the gated suite; one require line in test_helper", or (b) a design that keeps the probe callable as-is. "Zero test edits" as currently worded is dead. (Seat gates 3 + §3.2.)
- **G3 — Low-arity do-block dispatch specified.** The macro design must show its clause handling for `with_span name do … end` (keyword lands in the attributes position under a defaults head) and `with_span name, attrs do … end` — the two forms actually used by the gate probe and the design's own §9 test 1. (Seat gate 1.)
- **G4 — Compatibility contract stated.** Nil-return behaviour change (`:ok` → `nil`) named and accepted as an intentional repair or preserved deliberately; exception migration (block exceptions move inside span scope) stated; `{:reply, …}` → `:result "unknown"` tagging for the Coordinator site acknowledged under D3 rather than implied "preserved exactly". (Seat gate 4.)
- **G5 — Corrected adjacent census.** V2 prints the verified direct-SDK list: 8 sites, Router :28/:173, PolicyIntelligence :108/:119/:130, no sop_shim entry. (Seat gate 5; orchestrator's §3.1.)
- **G6 — Per-site execution proof.** The build's span-presence bars must distinguish the two consumer implementations despite shared span names — assert on a discriminating attribute (e.g. `system: :system4`) or drive each consumer in its own test. Name-matching is not proof for sites #6/#7. (Seat gates 5–6.)
- **G7 — Gate-as-tripwire made real, or the bar moved.** Either CI fails when the `:requires_otel_spans` exclusion prints, or the acceptance bar stops resting on the gate and rests on the §9 Collector proofs alone. A silently-excluding probe is not a tripwire. (Seat gate 8.)
- **G8 — Duration assertion struck.** §9.2's "non-trivial duration" is removed; the bars assert event presence, span identity, and parenting — never duration. (Seat gate 9.)
- **G9 — Semantic mutation bar.** The reverted-wrapper mutation must compile and fail the new tests on their event/context assertions; a compilation failure under mutation does not count as the bar tripping. (Seat gate 10.)
- **G10 — Process-boundary honesty.** The Coordinator site proof (§9.3) drives `reserve_slot` through the GenServer; v2 states what context propagation across that boundary is and is not claimed, and asserts accordingly. (Seat gate 7.)
- **G11 — Production claims bounded.** As the design's §3 already does and v2 must keep: proof covers span creation and handoff to the configured pipeline under test configuration; collector liveness at the OTLP endpoint remains an ops question, unclaimed. (Seat gate 11.)

Not carried as gates (seat-raised, orchestrator-judged below gate weight): macro compile-time cost (real but second-order for a 7-site wrapper; the build report can note it), stacktrace-shape specification (worth a build-report observation, not an approval gate), and the harness global-state warning (the seams harness already runs this way in the suite today; the new test file inherits its established pattern).

---

## 5. Bottom line for the ruling

The defect, its mechanism, its two broken sites, and the direction of the fix all **survive** a cross-family refutation, and the census correction is now backed by an executed probe on both halves. Option A should not be approved **as specified**: v2 must repair the private-helper impossibility (G1), the test_helper contradiction (G2), the low-arity dispatch gap (G3), and the compatibility contract (G4), and carry G5–G11 into its bars. None of these require re-censusing or a different option — they are specification repairs to a recommendation whose direction the refutation did not overturn.
