# REFUTATION BRIEF — Q-19 Design (cybernetic-amcp, Elixir, at commit 2a5e070)

You are an adversarial reviewer from a different model family than the design's author.
Your mandate is to REFUTE the design below — attack it, do not summarize it politely.
For EACH major claim (numbered C1–C10 below), return exactly one verdict —
SURVIVES, WEAKENED, or REFUTED — with your reasons grounded in the evidence supplied.
Where the evidence supplied is insufficient to settle a claim, say what is missing.
Finally, propose GATES: conditions a revised (v2) design must carry before a build
is approved. Be specific and hostile to vagueness. Do not invent code you have not
been shown; flag any place where the design asserts something the evidence does not show.

## The claims to judge

- C1. Item A (StatusManager) is a phantom *reference* and Item B (Handler.process/1)
  is a phantom *surface*; they are unlike things needing different dispositions.
- C2. StatusManager never existed: the reference arrived in the initial commit and
  no commit ever added the module.
- C3. Item A is on a LIVE path and FAIL-SAFE: every S1 status update executes the
  `whereis`, gets nil, debug-logs; no crash is possible; cost is a dead feature leg.
- C4. Nothing downstream consumes S1 status broadcasts; the only would-be consumer
  was StatusManager itself. Deleting the reference (A1) loses nothing.
- C5. A2 (point the reference at a real module) is "not honestly available" and A3
  (implement StatusManager) is unjustified — no need for S1 status aggregation exists.
- C6. Item B has zero production callers in lib/; it is exercised only by tests.
- C7. Item B is an orphan by deliberate deletion, not decay: its only caller, the
  generic AMQP Consumer, was deleted in a3fee05 because it was never started and its
  other dispatch targets didn't exist; the handler was kept and kept tested.
- C8. Keeping Handler.process/1 with an honest moduledoc (B1) is honest retention
  (mirroring this project's HNSW/Recursive "retained by ruling" pattern), not just
  keeping dead code; deleting it (B2) loses a working, tested seam.
- C9. The tree-wide defined-vs-referenced sweep (246 defined / 254 referenced / 29
  unmatched) plus targeted area greps found everything of this class: the unmatched
  names are almost all false positives of known kinds (registered process names,
  namespace prefixes, nested structs, Phoenix/Postgrex definitions); StatusManager
  is the only undefined-module reference in the S1 and MCP areas; the only other
  in-class finding is inert archeology metadata strings naming the deleted consumer.
- C10. The build bars are adequate: diff confined to two files, a zero-hit
  StatusManager grep on the merged tree as the acceptance bar (no xref/compile bar
  exists for a whereis phantom), suite accounting, and a boot soak.

## The design under review (full text)

# Q-19 Design — Residual Phantom References

Census at main `2a5e070` (2026-12-01). Queue item Q-19 (`amcp-gj9l`). Analysis only; no code changed.
Sources: tree grep at `2a5e070` (in `~/workspace/amcp-merge`), git history, CLOSING-AUDIT-2026-11-29.md,
COMPONENT-INVENTORY-FINAL-2026-11-29.md, AXIOMATIC-DESIGN-REMATRIX-FINAL-2026-11-29.md, DOSSIER.md.

Q-19 bundles two unlike things under one word. They need different dispositions:

- **Item A is a phantom *reference*** — code pointing at a module that does not exist (StatusManager).
- **Item B is a phantom *surface*** — a real, working, tested function that nothing in production calls
  (`Handler.process/1`). Nothing about B is broken; it is unassembled.

## 1. Census — Item A: `Cybernetic.VSM.System1.StatusManager`

**Location (the only two mentions in the tree):**
`lib/cybernetic/vsm/system1/message_handler.ex:193-196` —

```elixir
defp broadcast_status_internally(status, meta) do
  case Process.whereis(Cybernetic.VSM.System1.StatusManager) do
    nil -> Logger.debug("System1: StatusManager not found")
    pid -> send(pid, {:status_update, status, meta})
  end
end
```

No `defmodule` for it exists anywhere (tree-wide grep; also absent from the defined-module set in the
§3 sweep: 246 defined vs 254 referenced `Cybernetic.*` names, this the only in-area miss). Nothing
registers a process under that name; no supervisor spec, test, doc, or config mentions it.

**What it was supposed to be:** an S1-internal status aggregator that would receive
`{:status_update, status, meta}` messages from S1's handler. It was never built: `git log -S
StatusManager` shows the reference arriving in the initial commit (`698d43d`) and no commit ever adding
the module. The DOSSIER (2026-11-23) already recorded the target as "(absent)".

**Reachability — LIVE PATH, FAIL-SAFE:** `broadcast_status_internally/2` is called from
`handle_status_update/2` (message_handler.ex:87-94), dispatched from `do_handle_message/3` on the
`"status_update"` operation (:31-32), reachable from `handle_message/3` — S1's real entry point, driven
in production by the VSM AMQP consumer. Every status update therefore executes the `whereis`, gets
`nil`, logs at debug, and the internal broadcast **silently does not happen**. No crash is possible
(the nil-guard is total); the cost is a dead feature leg, not an error path. Nothing downstream consumes
S1 status broadcasts — the only would-be consumer was StatusManager itself.

**Re-matrix status:** explicitly *below counterfeit grade* — recorded in the final re-matrix as a
phantom reference, **not** counted as a phantom DP edge (REMATRIX-FINAL §, message_handler.ex:193-194
cited there).

## 2. Census — Item B: `Cybernetic.Core.MCP.Handler.process/1`

**Location:** `lib/cybernetic/core/mcp/handler.ex:13-27` (four clauses: `tool_request`,
`tool_response`, `discovery`, catch-all). The module is real and functional — `tool_request` routes to
`Cybernetic.Core.MCP.Hermes.Registry.invoke_tool/3` (handler.ex:29-56), the same registry the live
in-process and Anubis paths use. It is exercised by `test/core/mcp_result_path_test.exs:65,84`.

**Callers:** zero in `lib/` (grep: only its own definition). Tests are the only callers.

**What it was supposed to be:** the entry point for MCP tool invocation *over the AMQP transport* —
a consumer would decode a broker message and hand it to `Handler.process/1`. That caller existed: the
generic `Cybernetic.Core.Transport.AMQP.Consumer` called it (git history, pre-deletion source). The
consumer was **deleted in `a3fee05` (2026-11-27, coupling #6 stage 2)** because it was never started by
any supervisor and its other dispatch targets didn't exist; the replacement
`Cybernetic.VSM.AMQPConsumer` routes to the systems' `MessageHandler.handle_message/3`, not to
MCP.Handler. So B is an orphan by a deliberate deletion, not by decay: the transport it served was
retired, the handler was kept (and kept tested, via the P0 result-path fix `1b19328`).

**Reachability:** unreachable from any production path today. Invocation is real through
`Registry.invoke_tool/3` (in-process) and the Anubis catalog (external clients); only the AMQP leg is
unassembled.

**Re-matrix status:** this one **is** a matrix term — FR8.3's DP, recorded in the final re-matrix as a
phantom/unassembled surface ("exercised only by tests… No phase touched it, and none claimed to").

## 3. Sweep — other phantoms of the same class

Tree-wide defined-vs-referenced sweep over `lib/` (246 defined modules, 254 referenced
`Cybernetic.*` names, 29 unmatched) plus targeted greps of the S1 and MCP areas. Unmatched names are
almost all false positives of known kinds: registered process names (`Cybernetic.VSM.AMQPConsumer.S1`,
`System1.AgentSupervisor` — a DynamicSupervisor name at operational.ex:13), namespace prefixes
(`Cybernetic.VSM.System1` in apps/vsm/query.ex), nested structs, and Phoenix/Postgrex definitions the
regex can't see (`Cybernetic.PubSub`, `Cybernetic.PostgrexTypes`).

In-scope findings beyond the two charged items:

1. **Archeology metadata strings naming the deleted AMQP Consumer** —
   `lib/cybernetic/archeology/dynamic_collector.ex:436,444` (metadata default strings
   `"Elixir.Cybernetic.Core.Transport.AMQP[.Consumer]"`) and a comment at
   `lib/cybernetic/archeology/entry_points.ex:149`. Same class as A (text pointing at a module deleted
   in `a3fee05`), fully inert (defaults/comments in the honestly-labelled archeology toolkit), and
   already disclosed in `a3fee05`'s commit body. Noted for completeness; **not** folded into this
   design's build scope (recommendation: accept as known, or sweep into the same commit at Jay's word —
   it's a two-string edit).
2. No other undefined-module references in `lib/cybernetic/vsm/system1/` or
   `lib/cybernetic/core/mcp/` — StatusManager is the only one.

## 4. Design — dispositions, priced

### Item A (StatusManager reference)

| Option | Content | Price |
|---|---|---|
| **A1 DELETE the reference** (recommended) | Remove `broadcast_status_internally/2` and its call in `handle_status_update/2`; the handler keeps its debug log line. Nothing consumes the broadcast; the target never existed. | 1 file, ~8 lines removed |
| A2 Point it at a real module | No real module wants `{:status_update, _, _}` messages — no candidate exists. Would require inventing a consumer. | Not honestly available |
| A3 Implement StatusManager | Build a new supervised GenServer to receive broadcasts nobody reads. No evidence anything needs S1 status aggregation (telemetry already emits `[:vsm, :s1, …]` events on the neighbouring paths). | New module + supervision + tests for an unread mailbox — rejected absent a need |

### Item B (Handler.process/1 surface)

| Option | Content | Price |
|---|---|---|
| **B1 KEEP, honestly labelled** (recommended) | One moduledoc paragraph: transport surface, no production caller since `a3fee05` deleted its consumer; live paths are Registry (in-process) and Anubis. Tests stay. Mirrors the HNSW/Recursive "retained by ruling" pattern. | 1 file, docs only |
| B2 DELETE Handler | Removes a working, tested protocol handler and its regression tests; loses the ready-made seam if AMQP MCP invocation is ever wanted. The P0 result-path fix's handler tests die with it. | 1 file + 1 test file deleted; re-creation cost if ever needed |
| B3 WIRE it | Build an AMQP consumer routing MCP messages to `Handler.process/1`. A real feature (queue, topology, ack semantics, boot gating) with zero current demand — no caller, client, or issue asks for MCP-over-AMQP. | Multi-file feature; needs its own design — rejected for this cleanup |

## 5. Build bars (for the future build, if ruled)

- Diff confined to `lib/cybernetic/vsm/system1/message_handler.ex` (A1) and
  `lib/cybernetic/core/mcp/handler.ex` moduledoc (B1); archeology strings only if Jay folds §3.1 in.
- Grep bar on the merged tree: `grep -rn "StatusManager" lib/ test/` returns **zero** hits.
- Suite accounting vs the then-current baseline names: zero new failures; the S1 handler and MCP
  result-path tests pass (targeted run named in the receipt).
- BOOT_OK soak (established `boot_check.exs`, `mix run --no-start`).
- No xref/compile-warning bar is available for A: a `whereis` on a nonexistent module compiles
  silently (it's a runtime name lookup) — which is exactly how the phantom survived. The grep bar is
  the honest substitute; optionally the build adds the same grep as a one-off receipt artifact, not a
  CI gate (out of scope).

## 6. Decisions for Jay

1. **D1 — Item A disposition:** A1 delete the reference (recommended) / A3 implement StatusManager.
2. **D2 — Item B disposition:** B1 keep + honest moduledoc (recommended) / B2 delete Handler + its
   tests / B3 scope wiring as its own item.
3. **D3 — Archeology strings (§3.1):** fold the two metadata strings into the same commit
   (recommended — same deletion, same class) / leave as known-accepted.
4. **D4 — Closure shape:** Q-19 closes on the merge receipt for A (+B1's doc note) — recommended;
   B has no code defect, so its "closure" is the labelling, mirroring the HNSW retention precedent.

## Evidence pack (all at commit 2a5e070 unless noted)

### E1. message_handler.ex (S1) — dispatch and status path
- `handle_message/3` wraps `do_handle_message/3` in a `:telemetry.span`.
- `do_handle_message` case includes: `"status_update" -> handle_status_update(payload, meta)`.
- `handle_status_update/2` (lines 87-94): logs debug, calls `broadcast_status_internally(payload, meta)`, returns `:ok`.
- `broadcast_status_internally/2` (lines 192-197): the `Process.whereis(Cybernetic.VSM.System1.StatusManager)` case shown in the design.
- The same file's `handle_operation/2` uses the identical whereis-nil pattern against
  `Cybernetic.VSM.System1.Operational` — a module that DOES exist (the operational supervisor).

### E2. Who can drive "status_update" into S1
- `Cybernetic.VSM.System1.Operational.handle_message/2` maps message type `"vsm.s1.status"` to
  operation `"status_update"` and calls `MessageHandler.handle_message/3`.
- `Cybernetic.VSM.AMQPConsumer.dispatch/4` routes decoded broker messages to
  `System1.MessageHandler.handle_message/3` (operation from routing-key map, payload
  `"operation"` field, or `"default"`). The four VSM consumers are started in application.ex
  under an AMQP-enabled gate (no broker on the dev VM; dispatch-level tests are the evidence base).
- The only in-`lib/` producer enumerating `"status_update"` as an operation is
  `lib/cybernetic/archeology/traffic_generator.ex` (the archeology toolkit's traffic generator).
  No production publisher module in `lib/` sends S1 status updates; such messages would arrive
  from other VSM systems over the broker.
- A test exercises the path: `test/vsm/system1_message_handler_test.exs:26` "handles status_update
  messages" calls `MessageHandler.handle_message("status_update", payload, %{source_node: "test_node"})`.
  A committed run log (`test_output.txt:2040`) contains the line
  `[debug] System1: StatusManager not found`.

### E3. The tuple has no other home
Tree-wide grep at 2a5e070 for `:status_update` in `lib/`: exactly one hit — the send site itself
(message_handler.ex:195). No `handle_info` anywhere matches `{:status_update, _, _}`.

### E4. handler.ex (MCP) — full behaviour
`process/1` has four clauses on `%{"type" => ...}`: `tool_request` → `handle_tool_request/1` →
`Registry.invoke_tool(tool_name, params, context)`, returning a `"tool_response"` map with
`"status" => "success"` or `"error"`; `tool_response` → telemetry + `{:ok, :processed}`;
`discovery` → `Registry.list_tools/0` mapped to JSON-ish maps; catch-all → logs warning,
`{:error, :unknown_message_type}`.
Grep for `MCP.Handler` / `Handler.process` in `lib/` at 2a5e070: exactly one hit — the
`defmodule` line itself.
The test file `test/core/mcp_result_path_test.exs` calls `Handler.process(message)` at lines 65
and 84 (assertions on the tool_response shape and error shape).

### E5. Deletion commit a3fee05 (2026-11-27, "coupling #6 stage 2")
- Pre-deletion source: `lib/cybernetic/core/transport/amqp/consumer.ex:199` contained
  `Cybernetic.Core.MCP.Handler.process(message)` — the generic Consumer WAS a caller of process/1.
- The commit message states the deleted generic Consumer was "never started by any supervisor,
  and its dispatch targeted Cybernetic.VSM.System1-System5 modules that do not exist", and notes:
  "Only remaining mentions are a metadata default string in archeology/dynamic_collector.ex and a
  comment in archeology/entry_points.ex — neither starts or calls it."
- The same commit added `Cybernetic.VSM.AMQPConsumer`, routing to the systems'
  `MessageHandler.handle_message/3` — not to MCP.Handler.

### E6. History of the StatusManager reference
`git log -S StatusManager --oneline --all` returns exactly two commits: `698d43d` "feat: initial
commit of resurrected cybernetic organism" and `8a8054a` "docs: add 2026-11-23 Craft Anything
audit dossier" (the commit that added the DOSSIER text recording the target as "(absent)").
No commit ever contains a `defmodule` for StatusManager.

### E7. Re-matrix excerpts (AXIOMATIC-DESIGN-REMATRIX-FINAL-2026-11-29.md)
- Line 117: "Also recorded, below counterfeit grade: S1's MessageHandler still calls
  `Cybernetic.VSM.System1.StatusManager` — a module that **does not exist** — behind a
  `Process.whereis` nil-guard that degrades to a debug log (system1/message_handler.ex:193-194).
  A phantom *reference*, fail-safe, unchanged since the DOSSIER noted the module 'absent' in 2026-11-23."
- Line 111: "FR8.3's transport surface unassembled — STILL. `Cybernetic.Core.MCP.Handler.process/1`
  still has zero production callers in `lib/` (grep over the final tree: only its own definition).
  Tool invocation is real for in-process callers (`Registry.invoke_tool/3`) and for external clients
  via the Anubis catalog; invocation over the AMQP transport — the path the baseline recorded as
  live — remains a phantom surface, exercised only by tests. No phase touched it, and none claimed to."

## Output format required

For each claim C1–C10: verdict + reasons (cite evidence IDs where relevant).
Then: GATES for a v2 (numbered).
Then: anything the design asserts that the evidence pack does not support (list, or "none").
Keep it structured and complete; length is fine.

---

## ADDENDUM (run 2, 2026-12-02) — two further references the seat must also judge

After the first seat attempt failed (provider 503s, no verdict produced), the orchestrator's
independent re-run of the defined-vs-referenced sweep found two further same-class references
to nonexistent modules that the design does NOT name. Judge them as two additional claims,
each with a verdict (SURVIVES / WEAKENED / REFUTED) on the proposition stated, plus a
disposition recommendation (fold into Q-19's build / file as its own queue item / scope out
by name) that your GATES section must reflect explicitly.

- C11. `Cybernetic.Telemetry.PromEx` (router.ex:94) is a reference to a module that does not
  exist, of Item A's class, and it is UNGUARDED — nothing nil-checks or probes it; it would
  fail when the LiveDashboard metrics page resolves the module. Proposition: this is a live
  defect of the same class, more severe than Item A (which is fail-safe), and the design's
  silence on it materially weakens its completeness claim (C9) and its build bars (C10).
- C12. `Cybernetic.VSM.System5.PolicyEngine` (telegram_dispatcher.ex:329) is a second
  instance of Item A's guarded-probe shape — fail-safe, falling back to
  `{:error, :not_available}` — so the dispatcher's policy listing is a permanently dead leg.
  Proposition: it belongs to the same class and disposition family as Item A, and the
  design's census missed it.

### Evidence E8 — PromEx (verified by the orchestrator at 2a5e070)

- `lib/cybernetic/edge/gateway/router.ex:93-94`:
  `live_dashboard "/dashboard", metrics: Cybernetic.Telemetry.PromEx, additional_pages: [lifecycle: Cybernetic.Edge.Gateway.LifecyclePage]`
  — inside a browser-pipeline scope. No guard, probe, or fallback anywhere around it.
- Tree-wide grep at 2a5e070: `Cybernetic.Telemetry.PromEx` appears exactly once (that line).
  The real module is `Cybernetic.PromEx` (`lib/cybernetic/prom_ex.ex:1` — "PromEx
  configuration for Prometheus metrics"). No `defmodule Cybernetic.Telemetry.PromEx`
  exists anywhere in the tree.
- Caveat the evidence does NOT settle: `Cybernetic.PromEx` has no `def metrics` in
  prom_ex.ex, and whether it satisfies the Phoenix LiveDashboard `metrics:` contract is
  not established by this pack. Flag it if it matters to your disposition.

### Evidence E9 — PolicyEngine (verified by the orchestrator at 2a5e070)

- `lib/cybernetic/workers/telegram_dispatcher.ex:328-338` (dispatcher-local `list_policies/0`):
  assigns `policy_engine = Cybernetic.VSM.System5.PolicyEngine`, then
  `if Code.ensure_loaded?(policy_engine) and function_exported?(policy_engine, :list_policies, 0)`
  → `apply(policy_engine, :list_policies, [])`, else `{:error, :not_available}`, all wrapped
  in a rescue returning `{:error, e}`.
- No `defmodule Cybernetic.VSM.System5.PolicyEngine` exists. `Cybernetic.VSM.System5.Policy`
  exists (`lib/cybernetic/vsm/system5/policy.ex:1`) but does NOT export `list_policies/0`;
  the only `def list_policies` in `lib/` is at `lib/cybernetic/intelligence/policy/pipeline.ex:373`.
  So the probe cannot be satisfied by simply repointing the name at System5.Policy.
- Consequence: the dispatcher's `list_policies/0` returns `{:error, :not_available}` on
  every call today — a fail-safe dead leg, structurally Item A's pattern via
  ensure_loaded?/function_exported? instead of whereis.

### Output format — extension

Return verdicts for C11 and C12 in the same format as C1–C10, after C10. Your GATES must
disposition both additional references by name. The unsupported-assertions list must cover
the addendum evidence as well.
