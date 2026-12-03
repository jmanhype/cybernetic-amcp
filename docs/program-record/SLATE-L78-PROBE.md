# Slate Lines 7+8 Probe — Q-38 (`amcp-430a`), the Q-26 Health residuals

**Date:** 2026-12-02 · **Code at:** main `65b5c2d1b78b827f6470d30a7fcc16e408f45596` · **Read-only: no code changed, no fixes, no branches.**

**Method.** Static census via `git show` at `65b5c2d` from `~/workspace/amcp-merge` (checkout never switched), then execution probes in an off-mount copy (`/var/tmp/l78-probe-build`, deps fetched fresh, `MIX_ENV=test`, OTP 27.3.4 / Elixir 1.18.4), run via `mix run --no-start` in the Q-26 probe pattern: each target called from a spawned **unsupervised** process, recording return vs raise vs exit with the exact reason. Probe scripts and full logs: `q38-probe-evidence/` beside this file. No probe needed Postgres (none of the three targets touches the DB; the Monitor ran standalone without it).

---

## Line 7, target A — `Health.Monitor.check_prometheus/0` (monitor.ex:314-324)

**Static.** `try/rescue`-only around `HTTPoison.get("http://localhost:9090/-/healthy")`; `{:ok, 200}` → `:healthy`, any other return → `:unhealthy`, any raise → `:unhealthy`. The open question was whether hackney **exits** (not raises/returns) when Prometheus is absent — rescue cannot catch an exit.

**Execution evidence** (`probe_health_libs.exs`, `:hackney` started, nothing listening on 9090):

- `D_httpoison_get_absent_prometheus=RETURNED_AFTER_MS=44 VALUE={:error, %HTTPoison.Error{reason: :econnrefused, id: nil}}` — the library **returns** an error tuple; it does not exit and does not raise.
- `E_check_prometheus_absent=RETURNED_AFTER_MS=1 VALUE=:unhealthy` — verbatim replica of the check body returns `:unhealthy`.
- Hung target (TCP listener on 9090 that accepts and never replies): `F_check_prometheus_hung_listener=RETURNED_AFTER_MS=5010 VALUE=:unhealthy` — hackney's receive timeout bounds the call at ~5 s; the check returns `:unhealthy`. No stall, no exit.
- In situ (`probe_monitor_insitu.exs`, real Monitor unsupervised, broker + Prometheus absent): Monitor alive after 22 s, **5 full cycles completed**, `prometheus: :unhealthy` in the checks map, `last_check` advancing.

**Verdict: CERTIFIED SAFE.** Absent and hung shapes both terminate as ordinary returns inside the existing rescue's coverage (in fact neither even raises). No exit path exists in either library behaviour probed. No fix warranted for this check.

---

## Line 7, target B — `Health.Monitor.check_rabbitmq/0` (monitor.ex:237-261)

**Static.** `try/rescue`-only. Two shapes: (1) no AMQP URL configured → returns `:unhealthy` **without calling the library at all** (the Q-14 no-fallback-URL shape); (2) URL configured → `AMQP.Connection.open(url)`, `{:ok, conn}` → close + `:healthy`, any other return → `:unhealthy`, raise → `:unhealthy`.

**Execution evidence** (`probe_health_libs.exs`, `:amqp` started):

- Absent broker (URL configured, nothing on 5672): `A_amqp_open_absent_broker=RETURNED_AFTER_MS=19 VALUE={:error, :econnrefused}` — **returns**, no exit. Replica check: `B_check_rabbitmq_absent_broker=RETURNED_AFTER_MS=0 VALUE=:unhealthy`.
- No URL: `C_check_rabbitmq_no_url=RETURNED_AFTER_MS=0 VALUE=:unhealthy`.
- In situ (absent broker): Monitor survived 5 cycles reporting `rabbitmq: :unhealthy` (same run as target A above).
- **Silent broker** (TCP listener on 5672 that accepts and never speaks AMQP): `G_check_rabbitmq_silent_listener=STILL_BLOCKED_AFTER_MS=45000` — `AMQP.Connection.open/1` was **still blocked when the caller was killed at 45 s**. No error, no exit, no return: the AMQP handshake wait has no bound the check can see (45 s = 9× the Monitor's 5 s check interval; any internal amqp_client bound, if one exists, exceeds the probe window).
- **In-situ stall** (`probe_monitor_stall.exs`, real Monitor, silent listener): after 12 s the Monitor was alive but **wedged inside its first check cycle** — `message_queue_len: 0` (blocked executing `handle_info(:perform_checks)`, not queued), and a `detailed_status` call **timed out after 3 s** (`{:exit, {:timeout, {GenServer, :call, [Cybernetic.Health.Monitor, :detailed_status, 3000]}}}` from the *probe's* call). No cycle ever completes: `last_check` never advances, the reschedule at monitor.ex:138 never runs, every other check's data stops with it.

**Verdict: FIX NEEDED — on the stall mechanism, not the Q-26 exit mechanism.** The exit question Q-26 left open is answered: with the broker **absent**, `AMQP.Connection.open/1` returns `{:error, :econnrefused}` and the check is safe (certified for the absent shape). But a broker that accepts TCP and never completes the handshake **stalls the Monitor indefinitely** — the same operational consequence Q-26 row 5 fixed for Redis (unbounded hang freezing the cycle) and the same data loss as row 1 (no cycle completes), reached by blocking instead of exiting. A health check whose target can freeze the whole Health cycle has not earned "survives absent subsystems" for the degraded-present shape. Fix shape (not built, per probe-only scope): bound the connection attempt — e.g. run the open in a task with a timeout, or pass a bounded connection/handshake timeout if the AMQP client exposes one — and return `:unhealthy` on expiry.

---

## Line 8 — `ControlSupervisor`'s bare `Service.stats()` call (control_supervisor.ex:1199)

**Static census.** The call sits in `build_audit_report/3` (cs:1160-1215), building the report's `s4_service:` field. Two call paths, both **inside the ControlSupervisor process**: `handle_info(:audit_cycle)` (every 60 s) → `perform_system_audit/1` → `build_audit_report/3`, and `handle_call({:get_audit_report, _, _})` → `generate_audit_report/3` → `build_audit_report/3`. Grep census: **no `try`/`rescue`/`catch` encloses the call** in any of those four functions or the two callbacks, and the ControlSupervisor **does not trap exits** (no `trap_exit` in the file).

The callee, `Cybernetic.VSM.System4.Service.stats/0` (service.ex:112-117), is a bare `GenServer.call(__MODULE__, :stats)` (default 5 s timeout) with an internal catch for **`:exit, {:noproc, _}` only** → returns `%{error: "Service not running"}`. Its sibling functions carry the deliberate comment (service.ex, on `route_episode/1`): *"The catch is deliberately NOT widened — timeouts and other exits keep propagating, exactly as before."* This is Q-26 §2 row 4's mechanism, verbatim, at the site Q-26 excluded by name.

**Execution evidence** (`probe_service_stats.exs` — the **real** `Service.stats/0`, called from spawned unsupervised processes in the ControlSupervisor's caller shape):

- **Absent** (nothing registered): `A_stats_service_absent=RETURNED_AFTER_MS=0 VALUE=%{error: "Service not running"}` — the internal noproc catch covers absence. The report's `s4_service:` field gets the error map; nobody dies.
- **Hung** (sleeper registered under the Service name): `B_stats_service_hung=CALLER_EXITED_AFTER_MS=5001 REASON={:timeout, {GenServer, :call, [Cybernetic.VSM.System4.Service, :stats, 5000]}}` — the caller **exits** at the 5 s call timeout.
- **Dies mid-call** (stub GenServer under the Service name raising on `:stats`): `C_stats_service_crashes_mid_call=CALLER_EXITED_AFTER_MS=9 REASON={{%RuntimeError{message: "simulated mid-call crash"}, [...]}, {GenServer, :call, [Cybernetic.VSM.System4.Service, :stats, 5000]}}` — the caller **exits** with the callee's crash wrapped in the call tuple.

In the real tree, the "caller" in cases B and C is the ControlSupervisor itself: non-trapping, no catch anywhere in the chain. Either exit **kills the ControlSupervisor mid-audit** (its supervisor restarts it; the audit cycle or the `get_audit_report` reply is lost, and the caller of `get_audit_report/2` exits too when the server dies mid-call).

**Verdict: FIX NEEDED (exit path demonstrated).** Absence is safe — that much of the residual was over-worried. Hung and mid-call-death are not: both propagate a bare exit into the ControlSupervisor through exactly the kill mechanism Q-26 eliminated across the Health tree. Fix shape (not built): a `catch :exit` at the cs:1199 call site (reason-matched: noproc already handled inside `stats/0`; timeout/other → an honest `s4_service` value such as `%{error: "Service not responding"}`), mirroring the Q-26 per-check pattern. The ControlSupervisor itself was not booted for a live in-situ run (its init pulls the audit-log ETS and policy state); the demonstration is the real callee + exact caller shape + the static chain, the same evidence pattern as the Q-26 probes.

---

## Summary

| Target | Absent | Hung / degraded-present | Verdict |
|---|---|---|---|
| `check_prometheus/0` | returns `{:error, :econnrefused}` → `:unhealthy` | bounded ~5 s → `:unhealthy` | **CERTIFIED SAFE** |
| `check_rabbitmq/0` | returns `{:error, :econnrefused}` → `:unhealthy`; no-URL short-circuits | silent broker: caller blocked ≥45 s; Monitor wedged in cycle 1, unresponsive | **FIX NEEDED (stall)** |
| `ControlSupervisor` → `Service.stats()` (cs:1199) | returns `%{error: "Service not running"}` | timeout exit at 5,001 ms; mid-call-crash exit — both bare into a non-trapping, catch-free caller | **FIX NEEDED (exit)** |

**A fix build is warranted** — one small build carrying two call-site fixes (bound the RabbitMQ connection attempt; catch `:exit` at cs:1199). `check_prometheus/0` needs nothing and should be struck from the residual list as certified. Q-38 stays OPEN pending that build.
