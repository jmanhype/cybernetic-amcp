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
