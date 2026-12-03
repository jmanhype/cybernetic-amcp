# Q-26 Design v2 — Health tree dies (and lies) when a checked subsystem is absent, hung, or misread

**Queue:** Q-26 (`amcp-16of`), OPEN. Observed by backlog branch 4 and deliberately not fixed there.
**Repo:** jmanhype/cybernetic-amcp @ `2a5e070`.
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions.
**Supersedes:** `Q26-DESIGN.md` (v1), md5 `fff3685689b932ebc59ab0b0d98e1721` — verified before this revision; v1 stays byte-unchanged.
**WC pass:** `Q26-DESIGN-WC-REVIEW.md` — Grok seat (xAI, genuinely different family from the Claude-family designer), 36 claims scored: **14 SURVIVES · 10 WEAKENED · 12 REFUTED**, plus orchestrator verification against the code and one orchestrator-added finding (the Health.Collector sites, §3 of the review). Jay overrode v1's D5 skip recommendation and ordered this WC himself.
**Gates adopted:** Jay adopted WC gates **G1–G15 in full on 2026-12-02**. This v2 folds all fifteen in as binding bars; each is marked where it lands.
**Charter:** v1's core survives the hostile pass — the defect, its mechanism chain, the boot census, and the S4 false-`:healthy` trace are all confirmed. What does **not** survive is v1's fix and its framing: the recommended helper cannot produce its central S4 claim (C22), the supervision story is wrong in both directions (C6/C8), the sibling sweep undercounted the defect class (C14, C19, C21), the `:down` rationale misreads the file's own accounting (C24), and "cover by construction" would have destroyed the os_mon probe (C25). This v2 is therefore a materially different — and, per the review's own bottom line, smaller and more honest — design: per-check fixes with exit-reason matching, an explicit predicate where the defect is a predicate, and a probe before any wrap.

---

## 0. Design principle (carried from v1, unchanged)

**A health monitor's one job is to report the state of things that may be down, absent, or hung. Absence is data, not an exception.** Every subsystem check must return a status value for every reachable state of its target — running, stopped, never started, or not answering — and the cycle must complete and reschedule no matter what any single check finds. The WC pass sharpened the corollary v1 missed: **a check is not safe because it has a `rescue`.** `rescue` catches raises; this defect class lives in exits, link signals, swallowed error values, and unguarded arithmetic — four different mechanisms, each needing its own named fix. There is no single wrapper that closes the class, and v2 does not pretend one does.

## 1. Problem statement — the corrected supervision story (G2)

v1 said a dead Monitor becomes "a ~1 s crash loop" under `Cybernetic.Health.Supervisor`. **That sentence is struck** (C6/C8 REFUTED). `health/supervisor.ex:19` sets no intensity options, so OTP defaults apply (3 restarts / 5 s), and the two triggers have opposite outcomes:

- **Absent target (noproc exit, crashes ~1 s apart):** the restart intensity is exhausted, **the Health.Supervisor itself dies — taking Health.Collector and the health WebSocket with it** — and the steady state is a dead supervisor tree. `Monitor.status/0`'s own catch then reports `:unknown` / "not running", a different (and quieter) failure than a live Monitor stuck at `:initializing`.
- **Hung target (timeout exit, crashes ~6 s apart — 1 s schedule + 5 s blocked call):** each crash falls outside the 5 s window, so the supervisor restarts the Monitor **indefinitely**. The health signal flaps forever and every cycle's other results are discarded on the same cadence.

Same hole, two failure shapes: tree death or eternal restart. Both are worse than v1 stated, and the bars in §7 test against this story, not v1's. A further correction (C9 WEAKENED): "the full tree is unaffected" is true only of startup order. In the full tree, a Memory crash at any point after boot kills the Monitor on the next cycle — **the production form of this defect is post-boot death**, and bar B9 (G13) tests exactly that.

## 2. Census — the verified defect set at `2a5e070`

Every row below survived the WC pass or was added by it and verified in code by the orchestrator. Citations are file:line at `2a5e070`.

| # | Site | Mechanism | Trigger | Consequence |
|---|---|---|---|---|
| 1 | `Monitor.check_memory_system/0` (monitor.ex:336-348) → `Memory.stats/0` bare `GenServer.call` (memory.ex:91-93) | `try/rescue` does not catch the `:noproc` **exit** | Memory absent | Monitor dies mid-cycle; the whole checks map is discarded, `last_check` never advances, reschedule (monitor.ex:138) never runs |
| 2 | Same site | `{:timeout, …}` exit through the same hole (default 5 s call timeout) | Memory hung | Monitor blocked 5 s, then dies; indefinite-restart shape (§1) |
| 3 | `Monitor.check_s4_service/0` (monitor.ex:322-334) | `Service.stats/0` catches `{:noproc, _}` **internally** (service.ex:82-85) and returns `%{error: "Service not running"}`; the check's predicate is `is_map(stats)` → **`:healthy` for an absent Service** | Service absent | Masked absence — the same cycle reports `vsm_layers.system4 == :down` and `s4_service == :healthy` for the same process (C15) |
| 4 | Same site | `Service.stats/0`'s catch is `{:noproc, _}` **only** — timeouts and other exits deliberately propagate (the module's own comment, service.ex on `analyze_episode`) | Service hung or dies mid-call | Exit escapes the check's `rescue`; Monitor dies — **the census-missed sibling (C14)** |
| 5 | `Monitor.check_redis/0` (monitor.ex:250-279) | Four stacked faults (C19): `Redix.start_link/1` **links** the connection to the Monitor (an abnormal Redix exit kills a non-trapping GenServer; `rescue` cannot see link signals); `Redix.command/2`'s timeout exit is unrescued; `GenServer.stop/1` defaults to `:infinity` (a stuck connection hangs the cycle forever) and exits noproc on a dead pid; **the password branch returns `:healthy` after `start_link` with no PING ever issued** | Redis down, hung, or password-configured | Monitor death, an unbounded cycle hang, or a second masked `:healthy` in the same file |
| 6 | `Monitor.breaker_names/0` (monitor.ex:183-191) + `classify_breaker/1` final clause (monitor.ex:213) | whereis→`Registry.select/2` race with no catch (C17); the emitter path runs outside any `try`; `classify_breaker(_)` maps **any** unclassified `get_state` return to `:healthy` | Registry dies between the two calls; a breaker returns an unrecognised shape | Monitor death on the emitter path, or a masked `:healthy` for an unreadable breaker |
| 7 | `Monitor.check_disk_space/0` / `check_memory_usage/0` (monitor.ex:350-380) | **No `try` at all** (C20 — stronger than v1 stated): bare calls to `:disksup` / `:memsup`; `:os_mon` is not in `extra_applications` (mix.exs:28) and nothing in lib/ starts it. Plus `check_memory_usage` divides `:erlang.memory(:total) / total` unguarded (monitor.ex:372) — `ArithmeticError` if `total` is 0 (C21/G9) | os_mon servers absent; zero-total sample | Presumed noproc exit → Monitor death (never reached today only because row 1 kills the cycle first); division raise |
| 8 | `Health.Collector` — `get_s4_request_count/0`, `get_memory_entry_count/0`, `count_active_episodes/0`, `get_provider_stats/0` (collector.ex:212-249) | Four bare `Service.stats()` / `Memory.stats()` calls, each wrapped in `try/rescue` only (orchestrator finding, WC review §3) | Memory or Service absent | **Identical kill mechanism in the Health tree's other long-lived process**: noproc exit through the rescue, Collector dies mid-collection |
| 9 | `Monitor.handle_call({:check_component, _})` → `perform_component_check/1` (monitor.ex:382-395) | Runs the same check functions server-side (C23); the client-side catch in `check_component/1` (monitor.ex:44-49) only hides the Monitor's death from that one caller | Any row above, via the on-demand path | Monitor dies identically; the caller sees a bland "not running" |

**Out of the defect set, by evidence:** `check_vsm_layers/0` (whereis per layer, absent → `:down`) and `breaker_stats/1` (`catch :exit` per name) are genuinely safe and remain the in-file precedents. `check_rabbitmq/0` and `check_prometheus/0` are `try/rescue`-only (C18 WEAKENED — "safe" is asserted, not earned, for their libraries' exit behaviour); no exit path is evidenced for either, so v2 neither fixes nor certifies them — they are named here as *unexamined*, not *safe*, and the class-closed claim in §6 is worded to exclude them.

**Caller census (G10, from the review's orchestrator section):** beyond the Monitor, the bare stats functions are called by Health.Collector (row 8, in scope per §5) and by `lib/cybernetic/vsm/system3/control_supervisor.ex:1199` (`Service.stats()`, context not exit-audited). The ControlSupervisor site is **excluded from this build by name** — a different subsystem with a different owner; §6 names it as a residual for the queue rather than letting the scope fence silently freeze it (v1's B6 error, C32).

## 3. The fix — per-check, mechanism-matched

There is no helper. Each row of §2 gets the fix its mechanism actually requires, all inside the Health tree (§5 fence).

### 3.1 Memory check — exit catch with reason matching (rows 1–2)

`check_memory_system/0` gains `catch :exit` alongside its `rescue`, with the exit **reason** deciding the value (this is the exit-reason matching the gates require — noproc and timeout are different facts about the world):

- `:exit, {:noproc, _}` → the absent value (§4)
- `:exit, {:timeout, _}` → `:unhealthy` — the process exists and is not answering; that is a failure, and it enters the failure accounting as one
- any other `:exit` → `:unhealthy`
- `rescue` (raise) → `:unhealthy`, as today

*[reviser pick — flagged, listed in §9: hung → `:unhealthy` rather than the absent value. Rationale: a hung process is present-but-failing, and `:unhealthy` is the only value the existing accounting counts; conflating hung with absent would hide exactly the distinction §1's two supervision shapes turn on.]*

### 3.2 S4 check — the predicate change, specified (row 3; G3)

**This is the fix v1 never wrote.** No wrapper is involved; `Service.stats/0` is not modified. `check_s4_service/0` classifies the **return value by shape**:

- The live stats shape is the map `Service` initialises and replies from `handle_call(:stats)` (service.ex:35-40): `%{total_requests: integer, successful: integer, failed: integer, by_provider: map}`.
- The absence shape is exactly `%{error: "Service not running"}` — the only other return `stats/0` has.
- New predicate: the result is **live** iff it is a map **without** an `:error` key **and** with the `:total_requests` key present. Live → `:healthy`. A map with an `:error` key → the absent value (§4). Any other shape → `:unhealthy` (an unreadable reply is a failure, not a pass — the same anti-masking rule as §3.4).
- The check also gains the §3.1 exit handling (row 4): `:exit, {:timeout, _}` and any non-noproc exit → `:unhealthy`; `{:noproc, _}` cannot occur (the callee swallows it) but is mapped to the absent value defensively if the callee ever changes.

Bar B4 carries the **positive control** G3 demands: a present, answering Service must still report `:healthy` — a predicate that reads everything as absent fails it.

### 3.3 Redis check — de-link, bound, and actually PING (row 5; G5)

`check_redis/0` is rewritten in place:

1. After `Redix.start_link/1` succeeds, `Process.unlink(pid)` immediately — a connection's death must never again be the Monitor's death. (Redix is still stopped explicitly at the end of the check.)
2. **Both branches issue the PING.** The password branch passes the password via `Redix.start_link(password: …)` and then runs the same `Redix.command(pid, ["PING"])` as the no-password branch. `:healthy` is returned **only** on `{:ok, "PONG"}`; every other outcome is `:unhealthy`. The un-PINGed `:healthy` is deleted, not patched around.
3. `GenServer.stop(pid)` becomes `GenServer.stop(pid, :normal, 1_000)` wrapped to ignore exits (a pid that died mid-check is already the answer the check recorded).
4. The whole body gains `catch :exit, _ -> :unhealthy` for the `Redix.command/2` timeout exit.

### 3.4 Breaker emitter path — close the race, unmask the catch-all (row 6; G6)

- `breaker_names/0` gains `catch :exit, _ -> []` around the whereis→select sequence. The name list is best-effort per cycle (a breaker missed this cycle is counted next cycle); an empty list on registry death is honest, a dead Monitor is not.
- `classify_breaker/1`'s final clause changes from `:healthy` to `:unknown`. A breaker whose state cannot be classified is *unknown*, never healthy-by-default. (`classify_breaker(nil)` already returns `:unknown`; this makes the two unreadable cases agree.)

*[reviser pick — flagged, listed in §9: the `classify_breaker` change comes from C17, not from a numbered gate. It is three words, it removes a masked-`:healthy` of exactly the kind this item exists to kill, and bar B7 pins it. If Jay strikes it, the rest of the design is unaffected.]*

### 3.5 os_mon pair — probe first, then the minimum the probe earns (row 7; G8)

**Probe before wrap (C25/G8 — B5 restated as bar B8).** The build's first step, on *unfixed* code in the minimal environment, calls `:disksup.get_disk_data/0` and `:memsup.get_memory_data/0` with `:os_mon` not started and records, for each: exit (with reason) or return value. The probe output is saved with the build's evidence. **Only then** is the wrap written, and it is written to the probe's result:

- If a call exits noproc → `catch :exit` → **`:unknown`** for that check (G8's preference: `:unknown` is the in-file value for "no usable sample" — both functions already return `:unknown` on unusable data; an unstarted local sampler is not a "down subsystem" and must not wear the absent value).
- If a call returns normally without os_mon → no wrap is added for it, and the probe record says why.

Separately, and regardless of the probe (G9): `check_memory_usage/0` guards the division — a sample with `total <= 0` returns `:unknown` before any arithmetic. The `total == 0` case is classified in this design as a code-shape finding (per the review, it was not executed); the guard makes the classification moot at one line.

### 3.6 Health.Collector — same catches, its own semantics (row 8; G15)

The four Collector sites (collector.ex:214, 223, 232, 241) each gain `catch :exit, _ -> <the site's existing rescue default>` — `0` for the three counters, `%{}` for provider stats. Nothing else about the Collector changes: its defaults on *raise* are already those values, and for a metrics collector they are honest readings (an absent source contributes zero requests, zero entries, zero episodes — a count, not a status). What changes is only that absence stops killing the process that reports them. §5 defends this scope call; bar B10 pins it.

### 3.7 On-demand path (row 9; G14)

No separate fix exists or is needed: `perform_component_check/1` calls the same check functions, so §§3.1–3.5 fix the server side by construction. Bar B11 proves it rather than asserting it — `check_component(:memory_system)` with Memory absent must return the absent value with the Monitor alive afterwards. The client-side catch in `check_component/1` stays, now as a guard against the Monitor itself being down, which is the only job it can honestly do.

## 4. The absent value and its accounting — decided, with the arithmetic shown (G7)

v1 chose `:down` on a rationale C24 refuted in three places: a nested vsm-layer `:down` forces overall `:critical` on the first cycle (the `%{} = layer_checks` clause in `determine_overall_status/2`, monitor.ex:421-425, has no threshold), a top-level `:down` is **inert** (counted by nothing), `status/0` never shows components at all, and `:down` does not clear a sticky failure count. v2 keeps the atom and replaces the rationale — the value is now *wired*, not inert:

**Decision: the absent value for top-level in-tree components is `:down`, and `update_failures/2` is amended to count it.** Specifically:

- In the components map (`detailed_status`), an absent Memory reports `memory_system: :down` and an absent Service reports `s4_service: :down` — the same word `check_vsm_layers/0` uses for an absent layer, so one name means one thing in every report.
- `update_failures/2` (monitor.ex:402-412) treats `:down` exactly as it treats `:unhealthy`: it increments the component's failure count, and a later `:healthy` clears it. The sticky-count defect (C24c) dies with this change — absence now participates in the same accounting as failure instead of freezing yesterday's count in place.
- `determine_overall_status/2` is **not** changed. Its inputs are the failures map and the checks map; with `:down` counted, an absent component drives overall status through the existing threshold machinery — `:warning` at the first threshold crossing, `:degraded` when the count of threshold-crossing components exceeds 2 — identically to a failing one. It does **not** force `:critical`: the `:critical` path requires membership in `critical_components` (`[:rabbitmq, :vsm_layers]`) with `:unhealthy`, and neither `memory_system` nor `s4_service` is in that list. (The nested vsm-layer `:down` → immediate `:critical` behaviour is pre-existing, lives in a different clause, and is not touched or relied on.)
- **What `status/0` then reports, stated plainly (G7's demand):** `status/0` returns only `%{status: overall, last_check: …}` — it has never carried components, and v2 does not change its shape. With the accounting above, a post-boot Memory death moves `status/0`'s overall from `:healthy` to `:warning` (then `:degraded` if the threshold count grows) instead of leaving it `:healthy` forever; the component-level fact `memory_system: :down` is read from `detailed_status`, as it is today for every component. **Answer to G7's explicit question: no — under this design an absent Memory may not leave overall `:healthy`.** It leaves it `:warning`-bound on the same terms as any other counted failure, and no stronger, because Memory is not a critical component in this file's own list.
- In the minimal tree the showcase is restated honestly (C24d): every vsm layer is already `:down`, so overall is `:critical` from the layers clause before the memory value matters. The bars therefore assert the *component* values and Monitor survival in the minimal tree, and assert the *overall-status* accounting in a targeted unit test of `update_failures/2`/`determine_overall_status/2` semantics via a live-Service/live-Memory arrangement — not from the minimal-tree overall, which proves nothing about this change.

*[reviser pick — flagged, listed in §9: the `update_failures/2` amendment is the mechanism this section recommends; the decision put to Jay (D2) is the observable contract — absent counts toward `:warning`/`:degraded`, never `:critical`, clears on return. If Jay wants absent visible-but-inert instead, the amendment is struck and §4's contract is rewritten to say so; the rest of the design is unaffected.]*

## 5. Scope — the Collector is IN (G15), and the fence

**Collector scope call: INCLUDED.** G15 allows include-or-queue; v2 includes, for three reasons. (1) *The class claim would be false without it:* §1's corrected supervision story has the Health.Supervisor dying at default intensity — a Monitor-only fix leaves the same absence killing the Collector on its own cadence, inside the same tree, by the identical mechanism; "the Health tree survives absent subsystems" cannot be claimed for this build if row 8 stands. (2) *The price is mechanical:* four `catch` clauses mirroring each site's existing `rescue` default — no new semantics, no new values, one additional test surface (bar B10). (3) *Queueing it would strand it:* it is the same defect, in the same tree, found by the same review; a separate queue item would re-pay the full census cost to re-derive §2 row 8.

*[reviser pick — flagged, listed in §9: include-over-queue is this section's call, made under G15's explicit either/or.]*

**Scope fence (B6 restated):** `lib/cybernetic/health/monitor.ex` and `lib/cybernetic/health/collector.ex`, plus tests. **No change** to `Memory.stats/0`, `Service.stats/0` (the S4 fix is entirely in the Monitor's predicate, §3.2 — the fence no longer freezes the behaviour that hid the absence; it simply never needed to touch the callee), either supervisor (the §1 intensity story is context, not a fix target — changing Health.Supervisor's intensity is a separate decision this design does not smuggle in), or the application tree. **Named exclusion:** `control_supervisor.ex:1199`'s bare `Service.stats()` call is outside the Health tree and outside this fence; §6 carries it as a residual.

## 6. What "closed" means for this item

Q-26 may close when: every row of §2 has its §3 fix landed and its §7 bar green; the os_mon probe record exists and the wraps match it; and the class claim is stated exactly as — *the Health tree's two long-lived processes survive, and honestly report, absent or hung in-tree subsystems and the Redis/os_mon edges censused here.* The claim explicitly does **not** cover `check_rabbitmq/0` / `check_prometheus/0` library exit behaviour (unexamined, §2) or the ControlSupervisor stats call (excluded, §5) — both are named residuals for Jay to queue or strike at ruling time, not silent gaps.

## 7. Build bars (binding; gate references marked)

- **B1 — reproduction first, reason-matched (G1):** on pristine `2a5e070`, a test starts the Monitor **unsupervised** with Memory absent and asserts the Monitor's death **with the exit reason matched**: `{:noproc, {GenServer, :call, [Cybernetic.VSM.System4.Memory, :stats, 5000]}}`. A test that merely observes "not alive" does not satisfy this bar — several killers in §2 could produce that.
- **B2 — survival + honest report, timing-budgeted (G12):** with the fix, in the minimal environment (Memory and S4 Service absent), the Monitor survives **two full cycles** and stays alive; the test waits past the real schedule (first check at 1 s; a hung-target cycle can block 5 s — the wait budget is stated in the test, not left to a default timeout); `last_check` advances; `detailed_status` shows `memory_system: :down` and `s4_service: :down` (not `:healthy`, not missing); and **`vsm_layers.system4` and `s4_service` agree** for the same process. The existing emitter test file stays green.
- **B3 — stall tests (G4; C28's gap closed):** a process registered under Memory's name that accepts and never replies drives the timeout path: the Monitor survives, reports `memory_system: :unhealthy`, and completes the cycle. The same stall under Service's name covers row 4 (`s4_service: :unhealthy`). A noproc test does not substitute for either.
- **B4 — positive controls (G3):** with Memory booted, `memory_system == :healthy` against its real stats map; with Service booted and answering, `s4_service == :healthy` against the live stats shape (§3.2). These guard against fixes that report everything down or everything absent.
- **B5 — Redis honesty:** the password branch's `:healthy` is unreachable without a PING: a test against a minimal fake RESP listener (`:gen_tcp`, replying `+PONG` only to PING) shows password-configured checks returning `:healthy` only after a PING is received by the listener, and `:unhealthy` when the listener accepts the connection but never answers PING. A dead-Redis case (nothing listening) returns `:unhealthy` with the Monitor alive and the cycle's duration bounded (no `:infinity` stop can hang it).
- **B6 — no masking anywhere:** for every check in the cycle, an absent/unreadable target produces a value from the check's honest set — never `:healthy` by default, catch-all, or `is_map` shape-blindness. Asserted by the B2/B3/B4/B5 tests collectively plus a grep bar that `classify_breaker`'s final clause and `check_s4_service`'s predicate match §3 as written.
- **B7 — breaker path:** with the Registry killed between cycles (or absent), the emitter path completes, the Monitor survives, and an unclassifiable breaker state classifies `:unknown`, never `:healthy` (§3.4).
- **B8 — os_mon probe precedes wrap (G8; v1's B5 replaced):** the build log contains the §3.5 probe output recorded on unfixed code **before** the os_mon diff exists (commit order or saved evidence in the build report); the wraps present match the probe outcomes one-for-one; the resulting status atoms for the unstarted-sampler case are asserted in the B2 test run as a **separate** assertion block, isolated so an os_mon surprise cannot contaminate the memory/S4 assertions (G12).
- **B9 — stop-after-success (G13):** in the full tree (or a tree with Memory and Service booted), one healthy cycle completes (`memory_system: :healthy`); Memory is then stopped; the next cycle completes with `memory_system: :down` and the Monitor alive. This is the production form of the defect (§1) and no minimal-tree test substitutes for it.
- **B10 — Collector survival (G15):** with Memory and Service absent, a Collector collection cycle completes, the Collector stays alive, and the four affected readings return their defaults (`0` / `%{}`); with the sources present, the readings return real values.
- **B11 — on-demand path (G14):** `Monitor.check_component(:memory_system)` with Memory absent returns `:down` and the Monitor is alive afterwards; same for `:s4_service`.
- **B12 — full-tree regression:** full suite against the 23-name baseline accounting with the flake-control protocol for extras; BOOT_OK soak on the merged tree. Suite runs are staggered against any parallel branch work, per the standing VM-contention lesson.

## 8. Test plan

One new test file (`test/cybernetic/health/monitor_absent_subsystems_test.exs`, `async: false`, Monitor started standalone/unsupervised as the emitter test does) carrying B1 (pristine-only reproduction, kept as the regression test post-fix), B2, B3 (two stall cases, using name-registered sleeper stubs), B4, B7, B11; a Collector test (new file or the same file) carrying B10; a Redis test with the `:gen_tcp` fake-RESP listener carrying B5; B9 in the same Monitor file using explicit Memory start/stop. The §3.5 os_mon probe is a build-time script run, saved as evidence, not a test. Estimated new tests: ~10. No existing test is edited except if B2's emitter-file interaction requires it (disclose if so).

## 9. Decisions for Jay — restated from v1, changes flagged

- **D1 — Fix shape. ⚠ CHANGED.** v1 recommended Option C (a shared safe-call helper that "calls and catches `:exit`"); the WC pass **refuted that mechanism for the S4 row and as a class claim** (C22, C23). v2's options, re-priced per G11 (lines are monitor.ex + collector.ex, one mechanism at a time):
  - **A — v1's minimum:** catch `:exit` on the memory call only. ~3 lines. Leaves rows 3–9 standing, including a known masked `:healthy`. Priced for completeness; not recommended.
  - **A+predicate:** the memory catch **plus** the §3.2 S4 predicate. ~15 lines. Fixes rows 1–4; leaves Redis (row 5 — including an un-PINGed `:healthy`), the emitter race, os_mon, and the Collector standing. The honest *narrow* option.
  - **C2 — per-check, mechanism-matched (RECOMMENDED):** §§3.1–3.7 complete — reason-matched catches, the S4 predicate, the Redis rewrite, the emitter fixes, the probed os_mon wrap, the Collector catches, the §4 accounting amendment. ~120 lines across 2 lib files + ~10 tests. The only option under which §6's class claim can be made.
  - **Cycle-level catch (priced, rejected):** one `try/catch :exit` around the whole checks-map construction in `handle_info`. ~10 lines — the cheapest diff after A, and the review asked that it be priced (G11). It is rejected on the evidence: the first exiting check aborts the remaining checks *and* the map, so the cycle either reports nothing new (the §1 data loss, preserved) or reports fabricated defaults for checks that never ran (masking, the thing this item exists to kill); it cannot produce per-check honest values, cannot see row 3 at all (no exit occurs), and does nothing for rows 5 (link signal, `:infinity` hang), 7 (raise), or 8 (a different process). Cheap because it does less, in the ways that matter here.
  - **B — whereis-guards:** not re-offered; C20/C26 confirmed it misses hung targets and keeps the race. Struck, not merely unrecommended.
  Recommended: **C2**.
- **D2 — Absent value and accounting. ⚠ CHANGED in rationale and effect.** v1 chose `:down` as *inert-but-visible*; C24 refuted the inertness story and v1 never faced what `:down` does to overall status. v2's contract (§4): absent reports `:down` in the components map, **counts** in `update_failures/2` exactly like `:unhealthy` (clears on return), drives overall to `:warning`/`:degraded` through the existing thresholds, **never** forces `:critical`, and leaves `status/0`'s shape unchanged. Recommended: **adopt the §4 contract.** (The `update_failures/2` amendment is the flagged reviser-pick mechanism inside this recommendation.)
- **D3 — Hung-target coverage. Stands, strengthened.** In scope — but no longer "for free" or "implicit" (C28 refuted v1's wording): hung is a distinct value (`:unhealthy`), a distinct mechanism (timeout exit), and carries its own stall tests (B3). Recommended: **in, as specified in §§3.1–3.2.**
- **D4 — The os_mon pair. ⚠ CHANGED.** v1 recommended cover-by-construction; C25 refuted it (a wrap destroys the probe). v2: **probe on unfixed code first, record the outcome, wrap only what the probe earns, `:unknown` for an unstarted sampler** (§3.5, bar B8). Recommended: **probe-first.**
- **D5 — WC pass. Resolved by events.** v1 recommended skipping the WC; Jay overrode, the pass ran, and it refuted the recommendation it was spared from (C36) along with v1's fix. No decision remains; this v2 is the pass's product, and its gates are adopted in full above.

## 10. [reviser pick] calls made in this v2 — complete list

No silent picks. The four judgement calls the reviser made beyond the gates' letter, each flagged where it lands:

1. **Hung → `:unhealthy`, absent → `:down`** (§3.1) — the exit-reason discrimination the gates require, with the value assignment itself chosen by the reviser.
2. **The §4 accounting mechanism** — amending `update_failures/2` to count `:down` (inside D2's recommended contract; the observable contract is Jay's decision, the mechanism is the pick).
3. **`classify_breaker/1`'s final clause → `:unknown`** (§3.4) — from C17, not a numbered gate; severable without disturbing the rest.
4. **Collector INCLUDED in scope** (§5) — G15's explicit either/or, decided include with the defence stated.
5. **`control_supervisor.ex:1199` excluded by name** (§§2, 5) — left as a named residual for the queue rather than silently frozen by the fence or silently absorbed into scope.

*No code changed by this design. Q-26 stays OPEN until Jay rules.*
