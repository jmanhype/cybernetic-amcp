# Q-26 Design — Health.Monitor dies when a checked subsystem is absent

Census + design at main `2a5e070` (2026-12-01). Queue item Q-26 (`amcp-16of`), observed by backlog branch 4 and deliberately not fixed there. Small item; this design is proportionate. All citations are file:line at `2a5e070`.

## 0. Design principle

**A health monitor's one job is to report the state of things that may be down, absent, or hung. Absence is data, not an exception.** Every subsystem check must return a status value for every reachable state of its target — running, stopped, never started, or not answering — and the cycle must complete and reschedule no matter what any single check finds. A check that can kill the cycle has inverted the dependency: the system loses its health signal at exactly the moment a subsystem is missing. This file already knows the principle — `check_vsm_layers/0` reports absent layers as `:down` (monitor.ex:306-308), `breaker_stats/1` catches `:exit` (monitor.ex:195-201), and the Monitor's own public API catches `:exit` on every call (monitor.ex:33-49). The fix extends the file's own established pattern to the one check that missed it; it invents nothing.

## 1. Census — the defect

**Call site.** `Cybernetic.Health.Monitor.check_memory_system/0` (monitor.ex:336-348) calls `Cybernetic.VSM.System4.Memory.stats/0`, which is a bare `GenServer.call(__MODULE__, :stats)` with no timeout argument and no exit handling (lib/cybernetic/vsm/system4/memory.ex:91-93). The check asks Memory for its stats map and reports `:healthy` iff the map has `:total_entries` (monitor.ex:340).

**Mechanism.** The check wraps the call in `try/rescue` (monitor.ex:337, 345-347). `rescue` catches raised errors only; a `GenServer.call` to an unregistered name **exits** with `{:noproc, …}`, which passes straight through. The exit propagates out of `handle_info(:perform_checks, …)` and terminates the Monitor. Three consequences, all worse than the crash itself:

1. The whole cycle's results are discarded — the checks map (monitor.ex:107-116) is built in one expression, so the five checks evaluated before `memory_system` are lost with it; `state.checks` and `last_check` never update and overall status stays `:initializing`.
2. The reschedule (`Process.send_after(self(), :perform_checks, @check_interval)`, monitor.ex:138) never runs — the Monitor cycles again only if a supervisor restarts it (under `Cybernetic.Health.Supervisor`, one_for_one, health/supervisor.ex:12-20, that means a ~1 s crash loop: first check fires 1 s after init, monitor.ex:63).
3. The same uncaught exit fires for a **hung** Memory, not just an absent one: the default 5 s call timeout exits `{:timeout, …}` through the same hole.

**Boot contexts.** Memory is a full-tree child (application.ex:240) and the Monitor boots after it via `health_children()` (application.ex:282, 388-401) — the full tree is unaffected, as charged. The minimal application tree (`minimal_test_children()`, application.ex:444-465) boots **neither** Memory **nor** the Monitor; the exposure is any context that starts the Monitor without the full tree — branch 4's emitter tests do exactly this (test/cybernetic/health/monitor_circuit_breaker_emitter_test.exs starts the Monitor in the minimal test environment), which is why branch 4 placed `emit_circuit_breaker_health()` first in the cycle (monitor.ex:99-104): the emission lands, then the cycle dies at the memory check.

## 2. Census — sibling sweep

Every check in the cycle (monitor.ex:107-116) plus the emitter path, classified by what happens when its target is absent:

| Check | Target call | Absent-target behaviour | Verdict |
|---|---|---|---|
| `check_memory_system` (:336) | `Memory.stats/0` — bare `GenServer.call` (memory.ex:92) | `:noproc` exit escapes `rescue`, Monitor dies | **THE DEFECT** |
| `check_s4_service` (:322) | `Service.stats/0` — catches `{:noproc, _}` itself (service.ex:82-85) and returns `%{error: "Service not running"}` | No crash — but the check tests `is_map(stats)` (:326), so an **absent S4 Service reports `:healthy`** | **Sibling, opposite symptom: masked absence** |
| `check_vsm_layers` (:292) | `Process.whereis/1` per layer | Absent → `:down` in the report | Safe — the in-file model |
| `emit_circuit_breaker_health` → `breaker_stats` (:195) | `AdaptiveCircuitBreaker.get_state/1` | `catch :exit` → excluded from counts | Safe — the in-file precedent |
| `check_rabbitmq` (:225), `check_redis` (:250), `check_prometheus` (:281) | External systems; failures return error tuples, raises rescued | `:unhealthy` | Safe — no in-tree named-process call, absence cannot exit |
| `check_disk_space` (:350), `check_memory_usage` (:366) | `:disksup.get_disk_data/0`, `:memsup.get_memory_data/0` — calls to `:os_mon` servers; `:os_mon` is **not** in `extra_applications` (mix.exs:28) and nothing in lib/ starts it | **Unverified** — same uncaught-call shape against servers whose presence the app does not guarantee. Never reached in the minimal tree (memory check dies first); not observed to fail in the full tree | **Unverified same-shape pair — the build must probe them (§5, bar B5)** |

**Sibling count: 1 confirmed crash (the defect itself), 1 masked-absence sibling (`check_s4_service`), 2 unverified same-shape calls (disk/memory-usage) that sit behind the defect in evaluation order.** Everything else in the cycle is safe, three of them by patterns this fix should reuse.

## 3. Options

**Option A — catch the exit at the call site.** Add `catch :exit, _ -> <absent status>` to `check_memory_system/0` only, mirroring `breaker_stats/1` in the same file. ~3 lines, 1 file. Fixes the charged defect and the hung-Memory timeout variant. Leaves the s4 masked absence and the unverified pair untouched.

**Option B — whereis-guard before calling.** `Process.whereis(Cybernetic.VSM.System4.Memory)` first, mirroring `check_vsm_layers/0`; call only when present. ~5 lines, 1 file. Clean for absence, but the guard-then-call race remains (Memory can die between the two) and a **hung** Memory still exits through the hole — strictly weaker than A on the timeout variant.

**Option C — a shared safe-call helper for all subsystem checks (RECOMMENDED).** One private helper in monitor.ex (e.g. `safe_stats(module_fun)`) that calls and catches `:exit`, returning a distinguished `:absent` result; applied to `check_memory_system` **and** `check_s4_service` (whose absent case is currently masked as `:healthy` — the helper makes Service's own `%{error: …}` return read as absent, not healthy) **and** wrapped around the disksup/memsup calls so the unverified pair is covered whether or not it is live. ~20 lines, 1 file (monitor.ex only; Memory and Service modules untouched). Every in-tree check then embodies §0's principle through one mechanism, and the next check added to the cycle inherits it.

**Status value for absent (part of all options, decided at D2):** report `:down` — the value `check_vsm_layers` already uses for absent layers. Note the accounting consequence, which is a feature: `update_failures/2` only counts `:unhealthy` (monitor.ex:402-407), so an absent subsystem is *visible in every report* without driving the overall status toward `:critical`/`:degraded` the way a permanently-unhealthy minimal-tree Memory would. Absent ≠ failing; the report says which.

## 4. Recommendation

**Option C, absent reported as `:down`.** A is the honest minimum and is priced as the fallback if Jay wants the narrowest possible diff; C costs ~17 extra lines in one file and closes the whole defect *class* — including the s4 false-healthy, which is arguably the worse symptom (a health report that says healthy for a missing subsystem is the masked-success pattern this project has killed everywhere else). B is not recommended: it misses the hung-target case entirely.

## 5. Build bars (for the future build)

- **B1 — reproduction first:** on pristine `2a5e070`, a test that starts the Monitor with Memory absent reproduces the death (Monitor not alive / cycle never completes) before any fix.
- **B2 — survival + honest report:** with the fix, in the minimal environment (Memory and S4 Service absent), the Monitor survives **two full cycles**, stays alive, `last_check` advances, and `detailed_status` shows `memory_system: :down` and `s4_service: :down` (not `:healthy`, not missing). The existing emitter test file stays green.
- **B3 — no masking anywhere:** grep + test assert no check returns `:healthy` for an absent in-tree target; the chain of status values is exactly what the code returns — no fabricated maps.
- **B4 — full-tree regression:** with Memory booted, `check_memory_system` still reports `:healthy` against a real stats map; full suite vs the 23-name baseline accounting, flake-control protocol for extras; BOOT_OK soak.
- **B5 — the unverified pair is probed, not assumed:** the build's minimal-environment test exercises a full cycle end-to-end, which reaches `check_disk_space`/`check_memory_usage` for the first time with the memory check fixed; if either exits on `:os_mon` absence, it is already covered by the Option C helper (or, under Option A, it is filed as a new queue item with the executed evidence before merge — not silently absorbed).
- **B6 — scope fence:** monitor.ex only (plus tests). No change to `Memory.stats/0`, `Service.stats/0`, either supervisor, or the application tree.

## 6. Test plan

One new test file (test/cybernetic/health/monitor_absent_subsystems_test.exs), async: false, starting the Monitor standalone as the emitter test does:
1. **Absent Memory:** Monitor survives two `:perform_checks` cycles, alive throughout; `detailed_status().components.memory_system == :down`.
2. **Absent S4 Service:** `components.s4_service == :down` (fails on pristine as `:healthy` — the masked-absence proof).
3. **Present Memory:** start `Cybernetic.VSM.System4.Memory` first; `memory_system == :healthy` (guards against a fix that reports everything down).
4. Full-cycle completion in the minimal environment (covers B5's probe of the disk/memsup pair).

## 7. Decisions for Jay

- **D1 — Scope: Option C (helper, all in-tree checks) or Option A (memory call site only)?** Recommended: **C** — one file either way; C closes the class and the s4 false-healthy.
- **D2 — Absent status value: `:down`?** Recommended: **yes** — matches `check_vsm_layers`' existing `:down`, and keeps absence visible without inflating failure counts toward a false `:critical`.
- **D3 — Hung-target coverage: in scope?** The `:exit` catch covers the 5 s timeout exit as well as `:noproc` for free. Recommended: **in** — no extra mechanism, and the test plan's survival bar implicitly covers it.
- **D4 — The unverified disksup/memsup pair: cover by construction (C) or probe-and-queue (A)?** Recommended: **cover by construction under C**; under A, the B5 probe result decides and any live failure is queued with evidence before merge.
- **D5 — WC pass on this design?** Recommended: **skip** — one-file fix, in-file precedents for every mechanism, reproduction bar B1 carries the proof burden. (Jay's call, as always.)

*No code changed by this design. Q-26 stays OPEN until Jay rules.*
