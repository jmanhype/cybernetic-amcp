# Q-26 WC Review — cross-family refutation of Q26-DESIGN.md

**Seat:** xAI Grok, via the Grok Build CLI (`grok` 1.0.92, build `b06756fd6256`, signed in). The CLI does not print an underlying model identifier in headless output; the seat is reported as the CLI reports itself. The designs under review were written by Claude-family agents; this seat is a genuinely different family, per Jay's 2026-12-02 ruling (WC first on all seven, this one included — overriding the design's own D5 skip recommendation).

**Runs:** Run 1 (`--max-turns 12`) exhausted its turns on tool calls and produced one opening sentence and no verdicts. Run 2 (same brief plus a no-tools constraint, `--max-turns 40`) completed with the full review. Both runs' stdout is preserved verbatim in `wc-q26-probes/grok-raw-output.txt` (delimited); the briefs are `wc-q26-probes/grok-brief.md` / `grok-brief-v2.md`.

**Verdict tally (seat's count, verified against its list): 36 claims — 14 SURVIVES · 10 WEAKENED · 12 REFUTED.**

**Depth note (orchestrator):** this is not a shallow pass. The seat traced expressions through the quoted code, separated the absent-target and hung-target supervision outcomes (a distinction the design collapsed), and caught that the recommended fix's stated mechanism cannot produce its claimed result on the S4 row. Where the seat's evidence ran out (files beyond its excerpts) it hedged and named the missing evidence rather than inventing code; §3 resolves its largest hedge by direct census.

---

## 1. The seat's verdicts (Grok, attributed)

### What survived — the defect itself is real
- **C1–C5, C7, C12 SURVIVES** — the mechanism chain end to end: `check_memory_system/0` rescues only raises; `Memory.stats/0` is a bare `GenServer.call/2`; a noproc exit kills the Monitor inside `handle_info(:perform_checks, …)`; the in-flight checks map, the state write, and the reschedule are all lost for that cycle; the five earlier checks (and the breaker emitter above the map) already ran, so their side effects happened and their results were still discarded. The hung-Memory variant (C7) also survives: a 5 s `{:timeout, …}` exit through the same hole, with the Monitor blocked for those 5 s first.
- **C15 SURVIVES** — the false-`:healthy` trace, exactly: noproc → `Service.stats/0` returns `%{error: "Service not running"}` → `is_map/1` is true → `:healthy`. The seat adds the sharpest framing in the review: the same cycle's `check_vsm_layers/0` records the *same process* (`Cybernetic.VSM.System4.Service`) as `:down`. One cycle can hold `vsm_layers.system4 == :down` and `s4_service == :healthy`.
- **C10, C13, C16, C20, C26, C27 SURVIVES** — the minimal-tree boot census; the S4 no-crash verdict *for absence only*; `check_vsm_layers` as genuinely safe; the os_mon pair as unverified (with the shape stronger than the design states — no `rescue` and no `catch` at all); Option B's weakness (whereis misses hung targets, keeps the race); Option A as an accurate description of the minimum.

### What was weakened
- **C9 WEAKENED** — "the full tree is unaffected": true only of startup order. A Memory crash at any point after boot kills the Monitor on the next cycle; the production form of the defect is post-boot death, which the design's bars never test (see G13).
- **C11 WEAKENED** — emit-first is visible in the code; the causal claim about branch 4's test intent is unverified from the evidence the seat was given. (Orchestrator note: the test file exists and does start the Monitor standalone in the minimal environment — the design's factual premise holds; the "why" remains the design's inference.)
- **C17 WEAKENED** — the emitter path is not as safe as the sweep's row claims: `breaker_stats/1` catches `:exit`, but `breaker_names/0` (whereis → `Registry.select/2`) has a noproc race, the emitter runs outside any `try`, and `classify_breaker/1`'s catch-all maps any unclassified `get_state` return to `:healthy`.
- **C18 WEAKENED** — RabbitMQ/Prometheus "safe" is asserted, not earned: both checks are `try/rescue` only — the defect's own pattern — and the libraries' exit behaviour is not in evidence.
- **C29–C32, C34, C35 WEAKENED** — the build bars under-specify their proofs: B1 doesn't require the exit *reason* (any of several killers can satisfy "not alive"); B2 has no timing budget for the 1 s + 5 s schedule and no positive control for a live S4 Service; B3's grep cannot see an `is_map/1` predicate bug; B4 never stops Memory after a good cycle; B6's fence freezes the very `Service.stats/0` behaviour that makes the S4 absence invisible (C22) and leaves the bare `Memory.stats/0` in place for all other callers; and the "the file already follows the principle" claim (C35) papers over three different in-file behaviours, to which the helper would add a fourth.

### What was refuted
- **C22 REFUTED — the headline.** *Option C as specified cannot fix the S4 false-`:healthy`.* The helper's stated mechanism is "calls and catches `:exit`". But `Service.stats/0` catches the noproc *internally* and returns a map — no exit ever reaches a wrapper around it, and `is_map/1` stays true. The helper would catch the timeout exit the census never named, and miss the absence failure it did name. Fixing absence requires changing the predicate in `check_s4_service/0` (reject `%{error: _}`, or require the live stats shape) — a change the design never specifies, in the one place B6's fence logic obscures. The design's own test-plan item 2 (`s4_service == :down` when absent) would fail under Option C as written.
- **C6 + C8 REFUTED — the "~1 s crash loop" is the wrong supervision story, in both directions.** `Health.Supervisor` sets no intensity options, so OTP defaults apply (3 restarts / 5 s). *Absent* Memory: crashes ~1 s apart exhaust the intensity, the **Health.Supervisor itself dies — taking Collector and WebSocket with it** — and the steady state is a dead supervisor, after which `status/0`'s own catch returns `:unknown`/"not running", a different report from a live Monitor stuck at `:initializing`. *Hung* Memory: crashes ~6 s apart fall outside the window, so the supervisor restarts the Monitor *indefinitely*. Same hole, opposite outcomes; the design's single sentence is wrong about both.
- **C14 REFUTED — the sweep's S4 row.** "No crash" classifies only the noproc case. `Service.stats/0`'s catch is `{:noproc, _}` only — the module's own comment (on `analyze_episode`) states timeouts and other exits are deliberately left propagating. A hung or mid-call-dead Service exits through `check_s4_service`'s `rescue` and kills the Monitor: the same defect, a trigger the census never named.
- **C19 REFUTED — `check_redis` is not safe.** From the quoted code: `Redix.start_link/1` *links* the connection to the Monitor (an abnormal Redix exit kills a non-trapping GenServer; `rescue` does not catch link signals); `Redix.command/2` is a call whose timeout exit is unrescued; `GenServer.stop/1` defaults to `:infinity` (a stuck connection hangs the cycle forever) and exits noproc on a dead pid; and the password branch returns `:healthy` after `start_link` **with no PING at all** — a second masked-success in the same file.
- **C21 REFUTED — the sibling count.** "1 confirmed crash, 1 masked absence, 2 unverified, everything else safe" does not survive: also crash-capable from the quoted code are S4 on any non-noproc exit (C14), Redis (C19), the `breaker_names/0` registry race (C17), and `check_memory_usage/0`'s unrescued division (`:erlang.memory(:total) / total` — `ArithmeticError` if `total` is 0). The sweep's working assumption — *rescue means safe* — is the defect's own pattern.
- **C23 REFUTED — "Option C closes the defect class."** A per-call exit catch does not cover: a noproc swallowed inside the callee (C22), link signals (C19), an `:infinity` stop (C19), the registry race (C17), a raise (C21), any future check the helper isn't wired around, any caller of `Memory.stats/0` outside the Monitor, and the on-demand path — `handle_call({:check_component, …})` runs the same check functions server-side and dies the same way; the client-side catch in `check_component/1` only hides that death from one caller.
- **C24 REFUTED — the `:down` rationale.** The accounting sub-claim is real (`update_failures/2` counts only `:unhealthy`, clears only `:healthy`; `:down` is inert there). The rest of the claim fails: (a) it does *not* match the vsm precedent's effect — a nested layer `:down` forces overall `:critical` on the first cycle via the `%{} = layer_checks` clause with no threshold, while a top-level `:down` does nothing; (b) `status/0` returns only `%{status, last_check}` — component `:down` values never appear in that report; (c) `:down` does not clear a sticky failure count, so a component that was `:unhealthy` ×3 and then goes absent keeps counting toward `:degraded`/`:warning`; (d) in the design's own showcase (the minimal tree) every vsm layer is already `:down`, so overall is `:critical` before Memory's atom matters — the claimed property is invisible exactly where the design demos it.
- **C25 + C33 REFUTED — "cover by construction" destroys the B5 probe.** Wrapping the os_mon pair in an exit catch converts every exit — including the very noproc/timeout B5 exists to detect — into `:down`. After the wrap, the minimal-tree test can only observe survival, not the exit. A swallowed exit is not a probe; the probe must run on unfixed code and record the outcome first. (`:unknown` is already the in-file value for "no usable sample.")
- **C28 REFUTED — D3's "implicit" hung-target coverage.** The catch would cover a timeout exit; the test plan never stalls a process. Items 1–2 are immediate noproc, item 3 is a live answering Memory. Nothing in the plan exercises a 5 s timeout.
- **C36 REFUTED — the D5 skip recommendation.** B1 does not prove cause (C29), does not touch the S4 predicate (C22), and does not see supervisor intensity (C6) or the Redis/os_mon paths (C19, C20). This review is the counterexample.

### The seat's MISSED list (condensed)
Hung/non-noproc S4 exits; the same-cycle `:down`/`:healthy` contradiction for one process; `Service.health_check/0` already returning `%{status: :down, …}` on noproc (10 s timeout, same non-noproc hole) while the Monitor never calls it; Redis link death / infinite stop / un-PINGed `:healthy`; the `breaker_names/0` race and `classify_breaker`'s `:healthy` catch-all; `status/0` omitting components; sticky failure counts; supervisor-intensity blast radius (Collector, WebSocket); the unpriced alternatives (A + S4 predicate; one cycle-level `try/catch :exit` around the whole checks map); other callers of `Memory.stats/0`; the `check_memory_usage` division; the `check_component` server-side crash; earlier checks' side effects preceding the fatal one; and the test-plan gaps (exit reason, stall test, live-S4 positive control, os_mon status atoms, stop-Memory-after-success, schedule timing).

---

## 2. Gates for v2 (seat's G1–G14, plus orchestrator's G15)

1. **G1** — B1 must start the Monitor unsupervised and match the crash reason `{:noproc, {GenServer, :call, [Cybernetic.VSM.System4.Memory, :stats, 5000]}}`.
2. **G2** — State the two supervision outcomes separately (absent → supervisor death at default intensity, Collector/WebSocket collateral; hung → indefinite restarts). Drop the "~1 s crash loop" sentence.
3. **G3** — Fix S4 absence in the predicate reading `Service.stats/0`'s return; an exit catch cannot see the swallowed noproc. Name the live stats shape; add a present-Service `:healthy` positive control.
4. **G4** — Classify hung S4 as a Monitor-killing exit; cover with a stall test. A noproc test does not cover D3.
5. **G5** — Re-census `check_redis/0` before calling the class closed: link, command timeout exit, `GenServer.stop` noproc + `:infinity`, password-branch `:healthy` without PING.
6. **G6** — Put the `breaker_names/0` whereis/`Registry.select` race on the defect list or explicitly defer it.
7. **G7** — Re-decide the absent atom after reading `status/0`, `update_failures/2`, `determine_overall_status/2` together: top-level `:down` is invisible to `status/0`, doesn't clear sticky counts, and doesn't do what nested `:down` does. State whether an absent Memory may leave overall `:healthy`.
8. **G8** — Probe `:disksup.get_disk_data/0` / `:memsup.get_memory_data/0` on *unfixed* code and record exit-vs-return before wrapping anything; if wrapped, assert the resulting status atoms. Prefer `:unknown` for "no sample" unless the probe shows noproc.
9. **G9** — Classify `check_memory_usage/0`'s division when `total` is 0.
10. **G10** — Census every caller of `Memory.stats/0` and `Service.stats/0` before B6 leaves the bare calls in place. *(Orchestrator census result in §3 — this gate is already answerable.)*
11. **G11** — Price against Option C, in lines: (1) `catch :exit` on the memory call + an S4 map predicate; (2) one `try/catch :exit` around the whole checks map. Keep os_mon out of both until G8.
12. **G12** — B2 must wait past 1 s + 5 s, assert `last_check` advanced, isolate any os_mon crash from the memory/S4 assertions, and assert `vsm_layers.system4` and `s4_service` agree for the same name.
13. **G13** — After a healthy full-tree cycle, stop Memory and require the next cycle to finish with `memory_system: :down` and the Monitor alive.
14. **G14** — `handle_call({:check_component, _})` must survive the same absence server-side; the client catch is not a fix.
15. **G15 (orchestrator-added)** — The v2 scope decision must explicitly include or explicitly queue the Health.Collector call sites found in §3 — four more rescue-wrapped bare stats calls with the identical kill mechanism, in the same supervisor tree the C6 blast radius already implicates.

---

## 3. Orchestrator verification (checked against the code at `2a5e070`, not taken on the seat's word)

**Verified as stated:**
- Supervisor intensity (C6/C8): `health/supervisor.ex:19` is `Supervisor.init(children, strategy: :one_for_one)` — no `max_restarts`/`max_seconds`; OTP defaults (3/5 s) apply, and Collector + WebSocket are the supervisor's other children. Both supervision outcomes follow from the code as the seat describes.
- Hung-S4 sibling (C14): `service.ex` `stats/0` catches only `:exit, {:noproc, _}`; `check_s4_service/0` (monitor.ex:322-334) is `try/rescue` only. A timeout exit propagates and kills the Monitor. **New sibling confirmed** — and independently spotted in orchestrator pre-verification before the seat's output arrived.
- Redis (C19): monitor.ex `check_redis/0` as quoted — `Redix.start_link` from inside the Monitor (link), the password branch returns `:healthy` after `start_link` + `GenServer.stop` with no command issued. **Confirmed, including the un-PINGed `:healthy`.**
- `breaker_names/0` race and `classify_breaker` catch-all (C17): monitor.ex — whereis-then-`Registry.select` with no catch; final `classify_breaker(_)` clause returns `:healthy`. Confirmed as code shape; the race itself is a race (not executed).
- os_mon pair (C20): `check_disk_space/0` / `check_memory_usage/0` have no `try` at all; the division `:erlang.memory(:total) / total * 100` is unguarded (monitor.ex:366-380). `:os_mon` appears nowhere in `lib/` as a start (one comment mention in `control_supervisor.ex:1606`) and is absent from `extra_applications` (mix.exs:28). Confirmed.
- C22's mechanism: `Service.stats/0` (service.ex:82-85) swallows `{:noproc, _}` and returns a plain map — no exit reaches any caller-side wrapper. The design's helper, *as the design specifies it* ("calls and catches `:exit`, returning a distinguished `:absent` result"), cannot see S4 absence. **The headline refutation stands.** (A helper that also inspected return values could — but that is a different, unspecified design, and it is exactly what G3/G11 force v2 to write down.)
- C24's accounting claims: `update_failures/2` (monitor.ex:402-412), `determine_overall_status/2` (the `%{} = layer_checks` clause has no threshold gate), `handle_call(:status)` returning only `%{status, last_check}` — all confirmed in the file.
- `Service.health_check/0`: returns `%{status: :down, providers: %{}}` on noproc with a 10_000 ms call (service.ex, shown in the brief excerpts); caller census shows **zero callers in `lib/`**. Confirmed.

**Hedge resolved (C9):** the seat marked Memory's name registration "inferred, not shown." Census: `memory.ex:56-58` — `GenServer.start_link(__MODULE__, opts, name: __MODULE__)`. Registration is explicit; C9's remaining leg (post-boot Memory death) stands on its own.

**G10 census (run by orchestrator):** callers of the bare stats functions beyond the Monitor —
- `lib/cybernetic/health/collector.ex:214,241` — `Service.stats()`; `:223,232` — `Memory.stats()`.
- `lib/cybernetic/vsm/system3/control_supervisor.ex:1199` — `Service.stats()` (context not exit-audited here).
- Tests: `memory_test.exs:125`, `embeddings_wiring_test.exs:118`.

**New sibling verified in code (beyond the seat's list):** the Collector's four call sites sit in `get_s4_request_count/0`, `get_memory_entry_count/0`, `count_active_episodes/0`, `get_provider_stats/0` (collector.ex:212-249), each wrapped in `try/rescue` only — the identical mechanism: absent Memory → noproc exit through the rescue → the Collector dies mid-collection. The defect class is not Monitor-only; it spans both long-lived processes in the Health tree. This is the factual basis for G15.

**Not executed:** no probes were run for this review; every verification above is a code read at `2a5e070`. The race in C17 and the `total == 0` case in C21/G9 are classified as code-shape findings, not executed reproductions — v2's bars should treat them accordingly.

---

## 4. Bottom line for the v2 author

The design's core defect, mechanism, and false-`:healthy` finding **survive** a hostile cross-family pass. Its sweep completeness, its supervision story, its `:down` rationale, and its recommended fix **do not**: Option C as specified cannot deliver its central S4 claim (C22), the sibling count is refuted with named additions (C14, C19, C21), and the os_mon "cover by construction" would destroy the very probe meant to verify it (C25). A v2 that carries G1–G15 — in particular the S4 predicate fix (G3), the re-priced alternatives (G11), and the Collector scope decision (G15) — is a materially different, and smaller, design than the one reviewed.

*No code changed by this review. Q-26 stays OPEN until Jay rules.*
