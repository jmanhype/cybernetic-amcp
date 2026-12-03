# Q-19 Design — WC Review (cross-family seat: Google Gemini)

Design under review: `Q19-DESIGN.md` (census at main `2a5e070`). Jay ruled 2026-12-02:
WC first on all seven queue designs, each reviewed from a genuinely different model family
than the designer (the designs were written by Claude-family agents). This item's seat:
**Google Gemini, via the gemini-api CLI** (`~/.local/bin/gemini-api` v0.5.0).

## 0. Seat outcome — NO VERDICT (seat unavailable)

**The Gemini seat produced no review.** Every generation attempt failed with the same
provider-side error before any content was returned:

```
Error (server_error): <model> is currently experiencing high demand, spikes in demand
are usually temporary. Please try again later.  HTTP status: 503  code: service_unavailable
```

Attempt record (2026-12-02, ~07:13–07:55 CT): the full brief
(`wc-q19-probes/gemini-brief.md`, 17,374 bytes) was submitted to **gemini-4-hydrogen**
(the CLI's flagship thinking model, its reported default) seven times — three immediate
attempts, a four-attempt loop at 2-minute spacing, and one final confirmation — plus once
through the CLI's `analyze` surface. Minimal-prompt probes also returned the identical 503
for gemini-3.1-pro-preview, gemini-3.1-pro-preview-customtools, gemini-3.5-flash,
gemini-3.8-flash, gemini-pro-latest, gemini-flash-latest, and gemma-4-31b-it.
(gemini-2.5-pro returned a different error — 404, model withdrawn for new users — and was
not used.) This is not an auth failure (no exit code 3) and not a stated quota error; it
is a provider availability failure across the whole generate surface for the full window.

Verbatim captures: `wc-q19-probes/gemini-raw-output.txt` (failure record — it contains
**no reviewer output**, because none exists). Per the seat rule, no other model family was
substituted. **SURVIVES / WEAKENED / REFUTED counts for the Gemini seat: 0 / 0 / 0 — the
WC pass for Q-19 is still owed** and must be re-run when the seat recovers (gate G5 below).
Nothing in §2 of this document is a cross-family verdict; it is the orchestrator's factual
verification, kept in a separate voice precisely so it cannot be mistaken for one.

## 1. What the seat was asked

The brief (preserved at `wc-q19-probes/gemini-brief.md`) carried the full design text, an
evidence pack (E1–E7: the S1 handler source and dispatch chain, the MCP handler source,
the `a3fee05` commit body and pre-deletion consumer line, the `git log -S` history, the
re-matrix excerpts), and ten numbered claims (C1–C10) covering: the split disposition
(delete the StatusManager reference vs keep `Handler.process/1` with an honest moduledoc),
whether the StatusManager leg is really fail-safe and consumer-less, whether keeping
`process/1` is honest retention or dead-code keeping, and whether the census's
defined-vs-referenced sweep really found everything of this class.

## 2. Orchestrator verification (Claude-family — factual checks only, NOT WC verdicts)

Each design claim that turns on a grep-able or history fact was re-checked independently
against the tree at `2a5e070` (via `git show` / `git grep` on the commit, since the shared
clone's checkout sits elsewhere).

- **C2 (StatusManager never existed) — VERIFIED.** `git log -S StatusManager --oneline
  --all` returns exactly `698d43d` (initial commit) and `8a8054a` (the commit adding the
  DOSSIER text that records the target as "(absent)"). No commit ever adds a `defmodule`
  for it. Tree-wide grep at `2a5e070` finds the name in `lib/` only at
  message_handler.ex:193-194. (Two further mentions exist outside `lib/`: the committed
  audit doc `docs/AUDIT-2026-11-23.md:73` and a committed run log `test_output.txt:2040` —
  the design's "only two mentions in the tree" is exact for code, loose for the whole tree.)
- **C3 (live path, fail-safe) — VERIFIED, with one sharpening.** The dispatch chain is
  real: `Operational.handle_message/2` maps `"vsm.s1.status"` → `"status_update"`, the
  AMQP consumer's `dispatch/4` routes to `MessageHandler.handle_message/3`, and a test
  exercises the operation (`test/vsm/system1_message_handler_test.exs:26`); the committed
  `test_output.txt:2040` shows the `StatusManager not found` debug line actually firing.
  The nil-guard is total and the handler returns `:ok` regardless — no crash is possible
  on this shape. Sharpening: **no production producer of S1 status updates exists in
  `lib/`** — the only in-tree enumerator of the `"status_update"` operation is the
  archeology `TrafficGenerator`. "Live path" is accurate as *reachable on S1's real entry
  point*; how often production traffic exercises it is unproven (and unprovable on this
  VM, which has no broker). A v2 should use the design's own standard and say so.
- **C4 (consumer-less) — VERIFIED.** `git grep ":status_update" 2a5e070 -- lib/` returns
  exactly one hit: the send site itself. No `handle_info` anywhere matches
  `{:status_update, _, _}`; nothing registers a process under the StatusManager name.
- **C5 (A2/A3 dispositions) — CONSISTENT with the evidence.** The verification sweep
  found no module that consumes `{:status_update, _, _}` and no S1 status-aggregation
  consumer of any kind; telemetry events on neighbouring paths exist as the design states.
  (Whether that settles the *judgment* is the seat's question, still open.)
- **C6 (Item B: zero production callers) — VERIFIED.** `git grep "MCP.Handler" 2a5e070
  -- lib/` returns exactly one hit: the `defmodule` line. The test callers are at
  `test/core/mcp_result_path_test.exs:65,84`, as cited.
- **C7 (orphan by deliberate deletion) — VERIFIED, with one sharpening.** Pre-deletion
  source confirms the caller: `a3fee05^:lib/cybernetic/core/transport/amqp/consumer.ex:199`
  is `Cybernetic.Core.MCP.Handler.process(message)`, and `a3fee05`'s body confirms the
  deletion rationale and the archeology leftovers. Sharpening the design should carry:
  the same commit body states the deleted consumer was itself **"never started by any
  supervisor"** — so the AMQP leg Item B served was never live even before the deletion.
  "Orphan by deliberate deletion" survives; "the transport it served was retired" is
  generous wording for a transport that never ran.
- **C9 (sweep completeness) — SCOPED CLAIM VERIFIED; TREE-WIDE FRAMING DOES NOT
  SURVIVE verification.** The sweep was re-run independently at `2a5e070`
  (uppercase-segment module references over `lib/**/*.ex`): **254 referenced names —
  exactly the design's number** — and 28 unmatched (design: 29; the difference is method
  variance, as is defined-count 226 vs 246, from nested `defmodule` extraction). Within
  the charged areas the design is right: StatusManager is the only undefined-module
  reference in `lib/cybernetic/vsm/system1/` and `lib/cybernetic/core/mcp/`. But
  classifying all 28 unmatched names one by one turns up **two code-position references
  to nonexistent modules outside the charged areas that the design does not name**, and
  neither fits its listed false-positive kinds:
  1. **`Cybernetic.Telemetry.PromEx`** — `lib/cybernetic/edge/gateway/router.ex:94`,
     the Phoenix LiveDashboard `metrics:` option. The real module is `Cybernetic.PromEx`
     (`lib/cybernetic/prom_ex.ex:1`); no `Cybernetic.Telemetry.PromEx` is defined
     anywhere. This is Item A's class — a reference to a module that does not exist —
     and it is **unguarded**: nothing nil-checks it; it would fail when the dashboard
     metrics page resolves the module.
  2. **`Cybernetic.VSM.System5.PolicyEngine`** — `lib/cybernetic/workers/
     telegram_dispatcher.ex:329`, assigned and probed via `Code.ensure_loaded?/1` +
     `function_exported?/3`, falling back to `{:error, :not_available}`. No such module
     exists (`Cybernetic.VSM.System5.Policy` does). Same guarded-probe shape as
     StatusManager — fail-safe — but it is a second instance of the class, unnamed in
     the design.
  The remaining 25 unmatched all classify into the design's named kinds (registered
  process names: ClusterSupervisor, Cybernetic.Supervisor, Integrations.Registry,
  AlertDeliverySupervisor, AdaptiveCircuitBreaker.Registry, Recursive.DynamicSup,
  Recursive.Registry, AMQPConsumer.S1/S2/S3/S5, System1.AgentSupervisor; namespace
  prefixes: System1/2/4/5, Core.Transport.AMQP, System4.Providers, Intelligence.Policy,
  Edge.Gateway; nested struct Hermes.Registry.Tool; PubSub/PostgrexTypes; the §3.1
  archeology Consumer strings; and a commented-out child spec,
  Edge.Gateway.ConnectionTracker at sse_supervisor.ex:40). So the sweep's *method* is
  sound and its *scoped* conclusion holds — but "almost all false positives of known
  kinds" papers over two real instances, one of them unguarded. The census did not, in
  fact, find everything of this class tree-wide; it found everything in the two areas
  it charged.
- **C1, C8, C10 — NOT FACT-CHECKABLE by grep; no verification verdict.** The split
  taxonomy (C1) is consistent with the verified code facts. Whether B1 is honest
  retention or dead-code keeping (C8), and whether the bars suffice (C10), are exactly
  the judgments the cross-family seat exists to make. One factual input to C10 from
  verification: the build's grep bar is scoped to the string "StatusManager", so as
  written it would pass a merged tree still containing both references named under C9.

## 3. Gates a v2 must carry (orchestrator-proposed; the seat's gates are still owed)

- **G1 — Enumerate the unmatched set.** V2 must list every unmatched name from the
  defined-vs-referenced sweep with a per-name disposition, replacing the "known kinds"
  summary. A sweep whose leftovers aren't enumerated is how the PromEx reference
  survived this census.
- **G2 — Disposition the two extra instances.** `Cybernetic.Telemetry.PromEx`
  (unguarded, router.ex:94) and `Cybernetic.VSM.System5.PolicyEngine` (guarded probe,
  telegram_dispatcher.ex:329) each get an explicit ruling: fold into Q-19's build,
  file as their own queue items, or scope out by name with the reason recorded. Silence
  is not a disposition.
- **G3 — Carry the never-live sharpening for Item B.** V2's B1 moduledoc text and the
  design narrative must state that the deleted consumer was itself never started, so
  the AMQP leg was never live — the honest-labelling standard B1 claims to meet applies
  to the design's own wording first.
- **G4 — Widen the build's grep bar to the class.** The merged-tree bar must cover
  references to undefined modules generally (a re-run of the sweep with the unmatched
  list diffed against G1's enumerated dispositions), not only the string
  "StatusManager".
- **G5 — The WC seat is still owed.** This document does not satisfy Jay's WC-first
  ruling for Q-19: the cross-family review must be re-run (Gemini seat, when it
  recovers) and its verdicts folded into v2 before any build is approved. The
  verification in §2 narrows what the seat must re-check; it does not replace it.

## 4. Bottom line

Design's code facts: verified at every grep-able point, with two wording sharpenings
(C3's producer gap, C7's never-live leg) and one substantive miss (C9: two further
same-class references tree-wide, one unguarded). Design's judgments (C1/C8/C10 and the
A1/B1 recommendations): **unreviewed** — the cross-family seat never answered. Q-19
should not proceed to a build on this document alone.

## 5. Gemini seat — run 2 (2026-12-02, `gemini-3-flash-preview`): verdicts

**The seat has now answered.** Run 1 (this morning) failed on provider-wide 503s (§0 —
that record stands). Run 2 was dispatched the same day on **`gemini-3-flash-preview`**
— the one model that got through for a sibling task that morning — via the gemini-api
CLI, first attempt, exit 0, completed 2026-12-02T13:44:53Z. The brief was run 1's
preserved brief plus an addendum carrying the two references the run-1 orchestrator
verification found (E8: `Cybernetic.Telemetry.PromEx`, router.ex:94, unguarded; E9:
`Cybernetic.VSM.System5.PolicyEngine`, telegram_dispatcher.ex:329, guarded), judged as
claims C11 and C12 (`wc-q19-probes/gemini-brief-run2.md`). Raw output verbatim:
`wc-q19-probes/gemini-raw-output-run2.txt`. **Gate G5 is discharged by this run.**

The seat's verdicts, in its own voice (full reasoning in the raw output):

| Claim | Seat verdict | Seat's stated basis (summary) |
|---|---|---|
| C1 split disposition (reference vs surface) | **SURVIVES** | The whereis-nil failure mode and the uncalled-but-compiled function are different architectural failures. |
| C2 StatusManager never existed | **SURVIVES** | E6: born dead in the initial commit, never given a `defmodule`. |
| C3 Item A live path, fail-safe | **SURVIVES** | E1/E2: total nil-guard; path reachable via the AMQP consumer. (Reasoning overstates the producer point — see §6.) |
| C4 consumer-less broadcast | **SURVIVES** | E3: tree-wide grep finds no consumer of the tuple. |
| C5 A2/A3 unjustified | **SURVIVES** | Telemetry already covers the S1 status path; a new aggregator is unjustified overhead. |
| C6 Item B zero production callers | **SURVIVES** | E4 grep evidence. |
| C7 orphan by deliberate deletion | **SURVIVES** | E5: `a3fee05` removed the only caller; the replacement diverged deliberately. |
| C8 B1 is honest retention, not dead-code keeping | **WEAKENED** | The HNSW precedent is real, but "not just keeping dead code" is semantic deflection: a caller-less surface kept for possible future use *is* dead code; labelling satisfies the doc standard, not the utility question. |
| C9 sweep found everything of this class | **REFUTED** | E8/E9 contradict completeness. (Reasoning misstates the design's scoped claim — see §6; the verdict stands against the tree-wide framing, which §2 already refuted independently.) |
| C10 build bars adequate | **REFUTED** | A "StatusManager" grep bar detects nothing of the class (C11 sails past it); "no xref/compile bar exists" is a failure of imagination — a load-all-referenced-modules test helper is buildable. |
| C11 PromEx is a live, more severe defect of the class | **SURVIVES** | E8: unguarded reference in router.ex; would crash the metrics dashboard. (Blast radius overstated — see §6.) |
| C12 PolicyEngine is Item A's class and disposition family | **SURVIVES** | E9: functional duplicate of Item A's guarded-probe failure mode. |

**Seat counts: 9 SURVIVES / 1 WEAKENED / 2 REFUTED.** The seat's overall line: the
design is "critically flawed" as a census — its identifications of Items A and B are
correct, but its completeness claim and its bars do not survive contact with E8/E9.
That aligns in substance with the orchestrator's independent §2 findings (the C9
scoped/tree-wide split, the G1–G4 gates) — the two voices converge on the same two
defects from different directions, which is what the cross-family seat is for.

### Seat gates (numbered G6–G10, extending §3; cross-references are the orchestrator's)

- **G6 — Correct the scope** (seat gate 1). V2 must be expanded to include the PromEx
  reference and the PolicyEngine probe as named items. *(Extends G2, which required
  explicit dispositions; the seat goes further and puts both inside Q-19's scope.)*
- **G7 — Fix the PromEx reference** (seat gate 2). The router.ex reference must be
  corrected to point at the real module `Cybernetic.PromEx`, and v2 must verify
  whether `Cybernetic.PromEx` satisfies the LiveDashboard `metrics:` contract (the
  E8 caveat). *(A specific disposition where G2 left the ruling open. Sequencing flaw
  noted in §6: the gate directs the repoint before its own contract check settles
  whether the repoint is correct.)*
- **G8 — Unified disposition for guarded phantoms** (seat gate 3). Items A
  (StatusManager) and the PolicyEngine probe must both be deleted — dead-leg probes
  with no architectural value. *(For Item A this matches the design's A1; for
  PolicyEngine it takes the deletion position G2 left open.)*
- **G9 — Automated validation, not grep** (seat gate 4). V2 must include a script or
  `test/support` helper that extracts `Cybernetic.*` atoms and asserts
  `Code.ensure_loaded?/1` for each; grep bars are rejected as insufficient.
  *(Strengthens G4 — but as literally specified it false-positives on the verified
  false-positive kinds; see §6. A v2 adopting G9 must reconcile it with G1's
  enumerated dispositions, e.g. assert against the referenced-module set minus the
  enumerated non-module names.)*
- **G10 — Audit the false positives** (seat gate 5). V2 must list the sweep's
  unmatched names and justify the v1 classifications. *(Overlaps G1. Premise
  correction in §6: the two references were in the sweep's unmatched output, not
  absent from it — what v1 failed to do was disposition them individually.)*

## 6. Orchestrator verification of the seat's run-2 claims (factual checks only)

The seat's verdicts are judgments and stand as the seat's. Its *reasoning*, however,
makes four factual or scoping claims that do not survive checking against the tree at
`2a5e070`, and one overstatement. Recorded here so none of them enters v2 as verified
fact:

- **C3 reasoning overstates production execution.** The seat says the Item A logic
  "executes in production." E2 itself states the opposite for producers: no production
  publisher of S1 status updates exists in `lib/` — the only in-tree enumerator of the
  `"status_update"` operation is the archeology `TrafficGenerator`, and this VM has no
  broker. The verdict (reachable on a live entry point, fail-safe) survives; the
  production-frequency claim is unsupported, exactly the sharpening §2 already
  recorded. The seat adopted the design's looser wording where its own evidence pack
  contained the correction.
- **C9 reasoning and Unsupported Assertion #1 misstate the design's scoped claim.**
  The seat says the design claims StatusManager is "the only undefined-module
  reference in the S1 area" and that E9 "proves this is false." E9's PolicyEngine
  reference sits in `lib/cybernetic/workers/telegram_dispatcher.ex` — not in
  `lib/cybernetic/vsm/system1/` and not in `lib/cybernetic/core/mcp/`. The design's
  scoped claim (§3.2 of the design) is, as §2 verified, *true*. What E8/E9 refute is
  the tree-wide completeness framing — and on that the seat's REFUTED verdict concurs
  with §2. The verdict stands; the stated reason conflates the two claims and should
  not be quoted without this correction.
- **G10's premise is wrong about the sweep.** The seat asks v2 to justify why PromEx
  and PolicyEngine "were not on that list" of unmatched names. Per §2's independent
  re-run, both names *were* in the unmatched output (28 names vs the design's 29);
  v1's failure was classifying the leftovers by "known kinds" without per-name
  dispositions — which is what G1 already requires fixing. G10 stands as a gate; its
  premise is corrected here.
- **G9 as literally specified would false-positive.** A blanket
  `Code.ensure_loaded?/1` assertion over extracted `Cybernetic.*` atoms fails on
  names that are not modules at all — registered process names
  (`Cybernetic.VSM.AMQPConsumer.S1`, `System1.AgentSupervisor`) and namespace
  prefixes (`Cybernetic.VSM.System1`) — the verified false-positive kinds from §2.
  The gate's intent (a class-wide automated bar replacing the single-string grep) is
  sound and extends G4; its mechanism needs G1's enumerated set as the allowlist
  before it can run green on a correct tree.
- **C11's blast radius is overstated.** "Fatal" / "will cause a runtime crash": the
  router reference is an atom in a keyword list — nothing resolves it at compile time
  or at boot (static verification: the name occurs once, as the `metrics:` value).
  Resolution happens when the LiveDashboard metrics page is mounted, so the failure
  is confined to that page's request, not the application. Unguarded and real — the
  design's miss stands — but page-scoped, and the exact failure mode has not been
  execution-proven on this VM. G7's contract check inherits this: whether
  `Cybernetic.PromEx` (a PromEx application module with no `def metrics` in
  prom_ex.ex) satisfies the dashboard's `metrics:` contract is an open question the
  seat's own gate both presumes (repoint to it) and asks to verify.

**Depth assessment (orchestrator):** the review is complete in coverage — all twelve
claims judged, five gates, an unsupported-assertions list — and its two REFUTEDs land
on the same substance the orchestrator found independently. It is not deep where the
brief did not hand it evidence: it probed nothing beyond the pack, engaged the
addendum (which the orchestrator supplied) more than the design's own subtleties
(D3's archeology fold-in and D4's closure shape go unexamined), and its reasoning
contains the scope conflation and overstatements corrected above. Usable as the
cross-family verdict of record for Q-19, with §6's corrections attached.

## 7. Revised bottom line (supersedes §4)

The WC pass for Q-19 is now complete: the cross-family seat has answered, and its
verdicts are folded in above with the orchestrator's corrections. **Design direction
survives** (split disposition, A1 for Item A, B1 for Item B — the last WEAKENED on its
honesty framing, not reversed). **The design is not buildable as written**: C9 and
C10 are REFUTED by both voices, and v2 must carry gates G1–G4 and G6–G10 — enumerate
and disposition the full unmatched set (including PromEx and PolicyEngine by name),
widen the build bar to the class, and carry the two wording sharpenings (C3's
producer gap, C7's never-live leg). §4's "should not proceed on this document alone"
is discharged; what replaces it is: **no build until a v2 carrying those gates is
adopted.**
