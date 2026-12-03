# Addressing Census — Axiomatic Design Coupling #6

**Scope:** every publish site, consume/bind site, declared topology, and routing rule for
inter-system messages in `lib/` (plus the config files that feed them).
**Tree read:** `main` @ `0857b81c580eeffb088b0f92e14100f9da7461fd`, read-only via
`git grep` / `git show main:<path>`. Line numbers cite that tree.
**Method note:** `:telemetry.execute` has 162 call sites in `lib/`; telemetry is an
in-process metrics/signal bus, not a routed message transport, so telemetry sites are
enumerated only where they carry inter-system signals (§2.5). Everything that moves a
message between VSM systems over AMQP, the transport Behaviour, InMemory, or PubSub is
enumerated in full.

## 0. The schemes at a glance

| Scheme | Exchange | Routing-key shape | Used by |
|---|---|---|---|
| A. Behaviour keys | `cyb.commands` / `cyb.events` | `sN.<action>` (e.g. `s2.coordinate`) | S1/S2 MessageHandlers via `Transport.Behaviour.publish` |
| B. Direct Publisher, `vsm.systemN.*` | `cybernetic.exchange` | `vsm.system2.coordination`, `vsm.system4.intelligence` | S3 ControlSupervisor only |
| C. Goldrush keys | config events exchange (default `cyb.events`) | `vsm.sN.algedonic.…` | Goldrush TelemetryAlgedonic plugin |
| D. Telegram keys | `cyb.commands` | `sN.<action>` from a classifier | S1 TelegramAgent via Core Publisher directly |
| E. Retry keys | `cyb.events` (default) | `retry`, `retry.<delay_ms>` | Core Consumer retry path, RetryHelper |
| F. InMemory | ignored | exact-match on 5 literal keys | test transport |
| G. PubSub topics | n/a (in-process) | `events:*`, tenant topics | oh-my-opencode bridges (not VSM routing) |

Two different modules are both named "Connection": `Cybernetic.Transport.AMQP.Connection`
(the real one, `lib/cybernetic/transport/amqp/connection.ex`) and
`Cybernetic.Core.Transport.AMQP.Connection` (`lib/cybernetic/core/transport/amqp/connection.ex`),
which is only a delegating alias to the first (its lines 1–14).

---

## 1. Publish call sites

### 1.1 Via `Cybernetic.Transport.Behaviour.publish/4` (transport selected by config)

`Behaviour.current_transport/0` returns `Application.get_env(:cybernetic, :transport, Cybernetic.Transport.AMQP)`
and calls `.publish/4` on the result (`lib/cybernetic/transport/behaviour.ex:31-40`).
The AMQP adapter delegates to the Core Publisher (`lib/cybernetic/transport/amqp.ex:12`).

| # | Site | Exchange | Routing key |
|---|---|---|---|
| A1 | `VSM.System1.MessageHandler.forward_to_coordination` — `lib/cybernetic/vsm/system1/message_handler.ex:260` | `"cyb.commands"` (literal) | `"s2.coordinate"` (literal) |
| A2 | `VSM.System1.MessageHandler.emit_algedonic_signal` — `system1/message_handler.ex:354` | `"cyb.commands"` | `"s4.algedonic"` |
| A3 | `VSM.System2.MessageHandler.handle_sync` — `lib/cybernetic/vsm/system2/message_handler.ex:106` | `"cyb.events"` | `"s2.sync_response"` |
| A4 | `VSM.System2.MessageHandler.coordinate_systems` — `system2/message_handler.ex:169` | `"cyb.commands"` | `"#{system}.coordination"` — constructed by interpolation from the payload-supplied `systems`/`target_system` strings; the concrete system strings are caller-supplied and cannot be enumerated statically (**unclear from code** which spellings arrive, `s1`-style or `system1`-style) |
| A5 | `VSM.System2.MessageHandler.respond_with_status` — `system2/message_handler.ex:185` | `"cyb.events"` | `"s2.status_response"` |
| A6 | `VSM.System2.MessageHandler.forward_to_intelligence` — `system2/message_handler.ex:300` | `"cyb.commands"` | `"s4.intelligence"` |

### 1.2 Direct `Cybernetic.Core.Transport.AMQP.Publisher.publish/4` (always AMQP; bypasses the Behaviour)

Publisher signature: `publish(exchange, routing_key, payload, opts \\ [])`
(`lib/cybernetic/core/transport/amqp/publisher.ex:57-59`). When the Publisher process is
not running (AMQP disabled) it returns `{:error, :publisher_not_available}` (publisher.ex:60-66).

| # | Site | Exchange | Routing key |
|---|---|---|---|
| B1 | `VSM.System1.MessageHandler.respond_to_requester` — `system1/message_handler.ex:223` | `"cyb.events"` | `"s1.resource_response"` |
| B2 | `VSM.System1.Agents.TelegramAgent.handle_cast({:incoming_msg,…})` — `lib/cybernetic/vsm/system1/agents/telegram_agent.ex:116` | `"cyb.commands"` | value returned by `classify_and_route/3` (`telegram_agent.ex:275-300`), one of `"s3.policy"`, `"s5.identity"`, `"s4.reason"`, `"s2.coordinate"`, `"s1.echo"` |
| B3 | `VSM.System3.ControlSupervisor.send_to_s2` — `lib/cybernetic/vsm/system3/control_supervisor.ex:885` | `"cybernetic.exchange"` | `"vsm.system2.coordination"` |
| B4 | `VSM.System3.ControlSupervisor.send_to_s4` — `control_supervisor.ex:898` | `"cybernetic.exchange"` | `"vsm.system4.intelligence"` |
| C1–C7 | `Core.Goldrush.Plugins.TelemetryAlgedonic` — `lib/cybernetic/core/goldrush/plugins/telemetry_algedonic.ex:239, 244, 249, 292-293, 300, 301, 309` | `events_exchange` = `Application.get_env(:cybernetic, :amqp)[:exchanges][:events]`, fallback literal `"cyb.events"` (plugin lines 231-232, 285-286) | `"vsm.s5.algedonic.pain.critical"`, `"vsm.s3.algedonic.pain.severe"`, `"vsm.s4.algedonic.pain"`, `"vsm.s5.algedonic.pleasure.euphoric"`, `"vsm.s4.algedonic.pleasure.high"`, `"vsm.s5.algedonic.pleasure.high"`, `"vsm.s4.algedonic.pleasure"` |

**Call-shape defect at C1–C7 (fact, from the two signatures):** the plugin calls
`Publisher.publish(events_exchange, signal, routing_key: "<key>")` — three arguments.
Against `publish(exchange, routing_key, payload, opts)`, the *signal map* lands in the
`routing_key` position and the keyword list `[routing_key: "<key>"]` becomes the payload.
The intended key string is never passed as a routing key. Whether this raises inside the
Publisher GenServer at runtime (AMQP `Basic.publish` expects a binary routing key) is
**unclear from code** without executing it; what is certain from the code is that the
calls as written cannot deliver a message with the intended routing key.
The plugin also reports in-process to `ControlSupervisor.report_algedonic/3` after the
AMQP calls (plugin lines 267, 324) — that path is independent of AMQP.

### 1.3 Infrastructure publishers (generic; caller supplies exchange + key)

| Site | Notes |
|---|---|
| `Core.Transport.AMQP.PublisherPool.publish_async/4`, `publish_sync/4` — `lib/cybernetic/core/transport/amqp/publisher_pool.ex:60, 67`; actual `Basic.publish` at publisher_pool.ex:242 | Started in the supervision tree (`lib/cybernetic/application.ex:98`) but has **no callers anywhere in `lib/`** |
| `Core.Transport.AMQP.Tracing.publish` wrapper — `lib/cybernetic/core/transport/amqp/tracing.ex:46` delegates to Core Publisher | **No callers in `lib/`** |
| `Core.Transport.AMQP.Consumer.maybe_retry` — `lib/cybernetic/core/transport/amqp/consumer.ex:216` | `Basic.publish` to `state.retry_exchange` (init opt, default `"cyb.events"`, consumer.ex:44) with `state.retry_routing_key` (default `"retry"`, consumer.ex:45) |
| `Core.Transport.RetryHelper.republish_for_retry` — `lib/cybernetic/core/transport/retry_helper.ex:169` | `AMQP.Basic.publish` to `Keyword.get(opts, :exchange, "cyb.events")` with constructed key `"retry.#{delay_ms}"` (retry_helper.ex:158-159). **No callers in `lib/`** |

### 1.4 Mock / tooling publishers

| Site | Notes |
|---|---|
| `Cybernetic.Archeology.MockPublisher` — `lib/cybernetic/archeology/mock_publisher.ex` (**mock**) | Registers itself under the real name `Cybernetic.Core.Transport.AMQP.Publisher` in dev/test only (mock_publisher.ex:52-60). Intercepts `{:publish, exchange, routing_key, payload, opts}` and routes **by routing-key prefix**: `"s1."`→`System1.MessageHandler`, `"s2."`→`System2.MessageHandler`, `"s3."`→`System3.MessageHandler`, `"s4."`→`System4.MessageHandler`, `"s5."`→`System5.MessageHandler` (mock_publisher.ex:104-175). Any other prefix → `{:error, :unknown_routing_key}` |
| `Mix.Tasks.Cyb.Probe` — `lib/mix/tasks/cyb.probe.ex:108-137` | Dev probe task: declares its own auto-delete test exchange/queue, binds `"#"`, consumes. Not application routing |

---

## 2. Consume / bind sites

### 2.1 AMQP consumers that are actually started

| # | Module | Queue | Exchange / binding | Declared where |
|---|---|---|---|---|
| 1 | `Cybernetic.VSM.System4.AMQPConsumer` — `lib/cybernetic/vsm/system4/amqp_consumer.ex:10, 28` | `"cyb.s4.llm"` (`@queue`, line 10); `Basic.consume` line 28 | Declares **no binding**; only a passive queue check (`amqp_consumer.ex:74-83`, comment: "Queue should already exist from topology setup"). The binding it relies on — `cyb.s4.llm` ← `cyb.commands` with `"s4.*"` — is created by the **Publisher's** setup (§3.3), not by Topology. Started only when AMQP is enabled (`lib/cybernetic/application.ex:73-79`) | Runtime (by Publisher init) |

Dispatch: operation is derived from the routing key — `"s4.reason"`→`"intelligence"`,
`"s4.analyze"`→`"analyze"`, `"s4.learn"`→`"learn"`, `"s4.predict"`→`"predict"`, otherwise
the payload's `"operation"` field (`amqp_consumer.ex:127-135`) — then
`System4.MessageHandler.handle_message/3` (amqp_consumer.ex:102).

### 2.2 AMQP consumer that exists but is never started

| Module | Queue | Exchange / binding |
|---|---|---|
| `Cybernetic.Core.Transport.AMQP.Consumer` — `lib/cybernetic/core/transport/amqp/consumer.ex:13-14, 57` | `"cyb.consumer"` (`@queue`) | `@exchange "cyb.events"`; its own `setup_queue/1` declares the exchange (:topic), declares the queue, and binds it with routing key `"#"` at connect time (consumer.ex:144-145) |

**Not started:** no supervisor or application child references this module anywhere in
`lib/` (the only other mention is a metadata string in
`lib/cybernetic/archeology/dynamic_collector.ex:444`).
**Its dispatch could not work anyway:** `process_by_type/2` (consumer.ex:168-190) matches
messages with `"type" => "vsm." <> system` for `system` in `"1".."5"` (whitelist,
consumer.ex:17-23) and calls `handle_message/2` on `Cybernetic.VSM.System1` …
`Cybernetic.VSM.System5`. **None of those five modules exist** (no `defmodule
Cybernetic.VSM.SystemN do` in `lib/`; only the `SystemN.*` submodules exist), so every
such message returns `{:error, :module_not_available}`.

### 2.3 ControlSupervisor's "subscription" — log-only, no binding exists

`Cybernetic.VSM.System3.ControlSupervisor.subscribe_to_channels/0`
(`lib/cybernetic/vsm/system3/control_supervisor.ex:755-769`) iterates the topic list

```
"vsm.system1.#", "vsm.system2.#", "vsm.system4.intelligence", "vsm.system5.policy", "vsm.algedonic.#"
```

and for each one only executes `Logger.debug("Subscribed to #{topic}")` under the comment
"In production, use AMQP consumer". **No queue is declared, no `Queue.bind` is called, no
`Basic.consume` is started.** There is no `"vsm.algedonic.#"` binding anywhere in the codebase.
Its `handle_info({:amqp_message, message}, state)` (control_supervisor.ex:177-181) forwards
to `process_vsm_message/2` (control_supervisor.ex:1106), which is a no-op catch-all
(`defp process_vsm_message(_message, state), do: state`); **no sender of
`{:amqp_message, _}` exists in `lib/`**.
ControlSupervisor's real algedonic input is in-process: `report_algedonic/3`
(control_supervisor.ex:107-108, a `GenServer.cast`), called by `System4.MessageHandler`
and by the Goldrush plugin (§1.2 note).

### 2.4 InMemory delivery (test transport)

`Cybernetic.Transport.InMemory.publish/4` (`lib/cybernetic/transport/in_memory.ex:16-37`)
ignores the exchange and exact-matches the routing key (§4). Delivery is a
`GenServer.cast(pid, {:transport_message, message, opts})` to the target system's front
GenServer — `System2.Coordinator`, `System3.Control`, `System4.Intelligence`,
`System5.Policy` (in_memory.ex:44-72) — which forward to their MessageHandlers
(`system2/coordinator.ex:89`, `system3/control.ex:18`, `system4/intelligence.ex:42`,
`system5/policy.ex:34`). There is **no System1 delivery path** in InMemory.
If a `:persistent_term` test collector is registered it also receives
`{:"<system>_message", message}` (in_memory.ex:40-42).

### 2.5 Telemetry consumers of inter-system signals (in-process, not routed)

| Consumer | Events attached | Site |
|---|---|---|
| `Core.Aggregator.CentralAggregator` | `[:cybernetic, :goldrush, :match]`, `[:cybernetic, :work, :finished]`, `[:cybernetic, :work, :failed]` | `lib/cybernetic/core/aggregator/central_aggregator.ex:88-98` |
| `VSM.System4.LLMBridge` | `[:cybernetic, :aggregator, :episode]` | `lib/cybernetic/vsm/system4/llm_bridge.ex:143-150`. **No publisher of this event exists in `lib/`** — the string appears only in this attach and in CentralAggregator's moduledoc (`central_aggregator.ex:13`) |
| `Core.Goldrush.Pipeline` | in: `[:cybernetic, :work, :finished]`; out: `:telemetry.execute([:cybernetic, :algedonic], …)` | `lib/cybernetic/core/goldrush/pipeline.ex:16, 39` |
| `Core.Goldrush.Bridge` | `[:cybernetic, :agent, :event]`, `[:cybernetic, :bus, :pressure]`, `[:cybernetic, :vsm, :signal]`, `[:cybernetic, :mcp, :tool, :invocation]` | `lib/cybernetic/core/goldrush/bridge.ex:36-44` |
| `Core.Goldrush.Plugins.TelemetryAlgedonic` | `:telemetry.attach_many` on `@telemetry_events` | `lib/cybernetic/core/goldrush/plugins/telemetry_algedonic.ex:77-83` |

### 2.6 Phoenix.PubSub (separate in-process bus; not VSM/AMQP routing)

`Integrations.OhMyOpencode.EventBridge` subscribes `Cybernetic.PubSub` topics
(`lib/cybernetic/integrations/oh_my_opencode/event_bridge.ex:135, 414`);
`Integrations.OhMyOpencode.VSMBridge` subscribes a per-tenant state topic
(`lib/cybernetic/integrations/oh_my_opencode/vsm_bridge.ex:118`). Recorded for
completeness; these carry integration/SSE traffic, not VSM inter-system messages.

---

## 3. Declared topology — three independent declaration sites

### 3.1 `Cybernetic.Core.Transport.AMQP.Topology` (GenServer)

`lib/cybernetic/core/transport/amqp/topology.ex`. Its `init/1` obtains a channel and calls
its own `setup/1` (topology.ex:146-165, 218-231); `declare/1` is a legacy alias for
`setup/1`. **No code outside this module calls `Topology.setup` or `Topology.declare`.**

`@queues` (topology.ex:28-105) — declared from the module attribute, *not* from config:

- VSM: `vsm.s1.operations`, `vsm.s2.coordination`, `vsm.s3.control`, `vsm.s4.intelligence`, `vsm.s5.policy` (all with DLX `vsm.dlx` arguments)
- `mcp.requests`, `mcp.responses`, `telemetry.metrics`, `telemetry.logs`, `events.stream`, `priority.alerts`, `dlq`, `cyb.events.retry`, `cyb.events.failed`

`@bindings` (topology.ex:107-133), as `{exchange, queue, routing_key}`:

- `cyb.events` → `vsm.s1.operations` `"vsm.s1.*"`, → `vsm.s2.coordination` `"vsm.s2.*"`, → `vsm.s3.control` `"vsm.s3.*"`, → `vsm.s4.intelligence` `"vsm.s4.*"`, → `vsm.s5.policy` `"vsm.s5.*"`
- `cyb.vsm.s1` → `vsm.s1.operations` `"s1.#"`, `cyb.vsm.s2` → `vsm.s2.coordination` `"s2.#"`, `cyb.vsm.s3` → `vsm.s3.control` `"s3.#"`, `cyb.vsm.s4` → `vsm.s4.intelligence` `"s4.#"`, `cyb.vsm.s5` → `vsm.s5.policy` `"s5.#"`
- `cyb.mcp.tools` → `mcp.requests` `"request"`, → `mcp.responses` `"response"`
- `cyb.telemetry` → `telemetry.metrics` `"metrics.#"`, → `telemetry.logs` `"logs.#"`
- `cyb.events` → `events.stream` `"#"`
- `vsm.dlx` → `dlq` `""`, `vsm.dlx` → `cyb.events.retry` `"retry"`

Exchanges are declared from the **config** `:amqp` `:exchanges` map
(`declare_exchanges/1`, topology.ex:232-249) with a hard-coded type map
(`telemetry: :fanout`, `events/commands/mcp_tools/s1/vsm/dlx: :topic`, default `:topic` —
note the type map has an `s1` entry but no `s2`–`s5` entries, so those fall through to the
`:topic` default), plus two hard-coded special exchanges declared afterwards:
`vsm.dlx` (:fanout) and **`cybernetic.exchange` (:topic)** (topology.ex:267-273).
`queue_for_system/1` (topology.ex:344-349) returns the `vsm.sN.*` queue names;
`routing_key_for_system/2` returns `"s#{n}.#{action}"`.

### 3.2 `Cybernetic.Transport.AMQP.Connection` (config-driven, on connect)

`lib/cybernetic/transport/amqp/connection.ex:100-113` (`setup_exchanges_and_queues/2`),
run every time the connection is established:

- Declares one exchange: `config[:exchange]`, default `"cybernetic.exchange"` if unset;
  `config/runtime.exs:68` sets it to `System.get_env("AMQP_EXCHANGE") || "cyb.commands"`.
- For each `{system, queue_name}` in `config[:queues]`: declares the queue and binds it
  to that exchange with routing key **`"vsm.#{system}.*"`** — with the runtime.exs queue
  list (below) `system` is the atom `:system1`…`:system5`, producing the literal keys
  `"vsm.system1.*"`, `"vsm.system2.*"`, `"vsm.system3.*"`, `"vsm.system4.*"`, `"vsm.system5.*"`.

`config/runtime.exs:70-87` `:amqp` config:

- `exchanges:` `%{events: "cyb.events", telemetry: "cyb.telemetry", commands: "cyb.commands", mcp_tools: "cyb.mcp.tools", s1: "cyb.vsm.s1", s2: "cyb.vsm.s2", s3: "cyb.vsm.s3", s4: "cyb.vsm.s4", s5: "cyb.vsm.s5"}`
- `queues:` `[system1: "vsm.system1.operations", system2: "vsm.system2.coordination", system3: "vsm.system3.control", system4: "vsm.system4.intelligence", system5: "vsm.system5.policy"]`

`config/config.exs:55-63` sets a separate `:amqp` keyword list (`url`, `prefetch_count`,
`consumers`) with no exchanges/queues; the two files' `:amqp` values are keyword-merged
by the config system.

### 3.3 `Cybernetic.Core.Transport.AMQP.Publisher` setup (on Publisher init)

`setup_exchanges/1` (`lib/cybernetic/core/transport/amqp/publisher.ex:128-157`), run when
the Publisher first obtains a channel:

- Declares 10 exchanges (publisher.ex:11-25): `cyb.events` :topic, `cyb.commands` :topic,
  `cyb.telemetry` :fanout, `cyb.vsm.s1`…`cyb.vsm.s5` :topic, `cyb.mcp.tools` :topic, `vsm.dlx` :fanout.
- Declares and binds 6 queues (publisher.ex:140-152): `cyb.s1.ops` ← commands-exchange `"s1.*"`,
  `cyb.s2.coord` ← `"s2.*"`, `cyb.s3.control` ← `"s3.*"`, `cyb.s4.llm` ← `"s4.*"`,
  `cyb.s5.policy` ← `"s5.*"`, `cyb.telemetry.q` ← telemetry-exchange `"#"`.
  The commands/telemetry exchange names are read from config `:exchanges` with fallbacks
  `"cyb.commands"` / `"cyb.telemetry"` (publisher.ex:136-138).

`PublisherPool` declares the same 10 exchanges and no queues/bindings
(`publisher_pool.ex:302-325`).

### 3.4 Name disagreements between the declaration sites

| Thing | Topology (§3.1) | runtime.exs + Connection (§3.2) | Publisher setup (§3.3) |
|---|---|---|---|
| S1 queue | `vsm.s1.operations` | `vsm.system1.operations` | `cyb.s1.ops` |
| S2 queue | `vsm.s2.coordination` | `vsm.system2.coordination` | `cyb.s2.coord` |
| S3 queue | `vsm.s3.control` | `vsm.system3.control` | `cyb.s3.control` |
| S4 queue | `vsm.s4.intelligence` | `vsm.system4.intelligence` | `cyb.s4.llm` ← **the only queue with a consumer** |
| S5 queue | `vsm.s5.policy` | `vsm.system5.policy` | `cyb.s5.policy` |
| Binding keys onto those queues | `vsm.sN.*` (on `cyb.events`); `sN.#` (on `cyb.vsm.sN`) | `vsm.systemN.*` (on `cyb.commands` by default) | `sN.*` (on `cyb.commands`) |
| `cybernetic.exchange` | declared as a special exchange (topology.ex:267-273) | is the Connection's *default* exchange name when config is unset (connection.ex:101) — but runtime.exs sets `"cyb.commands"` | not declared |

Transport config shape also disagrees: `config/config.exs:51-54` sets
`config :cybernetic, :transport` to a **keyword list** (`adapter: Cybernetic.Transport.AMQP,
max_demand: 1000, …`), while `Behaviour.current_transport/0` returns the raw value and
calls `.publish/4` on it. `config/runtime.exs` (non-test only) replaces it with the bare
module `Cybernetic.Transport.AMQP`; `config/test.exs:14-16` sets it to
`Cybernetic.Transport.InMemory`.

---

## 4. The InMemory transport

`lib/cybernetic/transport/in_memory.ex:16-37`. Routing is an **exact string match on the
routing key only; the exchange argument is discarded** (`publish(_exchange, routing_key, …)`).
Recognised keys — the complete list:

| Routing key | Delivered to |
|---|---|
| `"s2.coordinate"` | System2 (`Coordinator`) |
| `"s4.intelligence"` | System4 (`Intelligence`) |
| `"s4.algedonic"` | System4 (`Intelligence`) |
| `"s3.control"` | System3 (`Control`) |
| `"s5.policy"` | System5 (`Policy`) |

Every other key returns `{:error, :unknown_routing_key}` with a warning log. Consequences
for the §1 publishers under the test transport: A4's constructed `"#{system}.coordination"`
keys never match; A3/A5's response keys (`s2.sync_response`, `s2.status_response`) never
match; B1 (`s1.resource_response`) and B3/B4 and C1–C7 don't use the Behaviour at all (they
call the AMQP Publisher directly), so InMemory never sees them.

---

## 5. Mismatch table

For each publisher scheme: which declared bindings route its messages, and who (if anyone)
receives them. "Declared bindings" = the union of §3.1–§3.3, all of which exist only when
AMQP is enabled and the respective processes have run their setup.

| Publisher scheme | Lands in (queues) | Consumed by |
|---|---|---|
| A. Behaviour `cyb.commands` + `s1.*` (B2's `s1.echo`) | `cyb.s1.ops` (§3.3 `"s1.*"`) | **nobody** — no consumer for `cyb.s1.ops` in `lib/` |
| A. Behaviour `cyb.commands` + `s2.*` (A1 `s2.coordinate`, B2 `s2.coordinate`) | `cyb.s2.coord` (§3.3) | **nobody** |
| A. Behaviour `cyb.commands` + `s3.*` (B2 `s3.policy`) | `cyb.s3.control` (§3.3) | **nobody** |
| A. Behaviour `cyb.commands` + `s4.*` (A2 `s4.algedonic`, A6 `s4.intelligence`, B2 `s4.reason`) | `cyb.s4.llm` (§3.3) | **S4 AMQPConsumer** (§2.1) — the one closed AMQP loop in the system. Note its operation dispatch only special-cases `s4.reason/analyze/learn/predict`; `s4.intelligence` and `s4.algedonic` fall through to the payload's `"operation"` field |
| A. Behaviour `cyb.commands` + `s5.*` (B2 `s5.identity`) | `cyb.s5.policy` (§3.3) | **nobody** |
| A. Behaviour `cyb.commands` + A4 `"#{system}.coordination"` | Matches a §3.3 binding only if the interpolated prefix is literally `s1`…`s5` (→ that system's `cyb.*` queue, unconsumed except S4's); if the prefix is `system1`-style or anything else, **no binding matches — message dropped by the topic exchange** | as above / nobody |
| A/B. `cyb.events` + `sN.*` responses (A3 `s2.sync_response`, A5 `s2.status_response`, B1 `s1.resource_response`) | `events.stream` only (§3.1 `"#"` binding). Topology's `cyb.events` bindings require `vsm.sN.*` keys; §3.3's `sN.*` bindings are on `cyb.commands`, not `cyb.events` | **nobody** consumes `events.stream` in `lib/` |
| B. S3 ControlSupervisor `cybernetic.exchange` + `vsm.system2.coordination` / `vsm.system4.intelligence` (B3, B4) | **Nowhere.** `cybernetic.exchange` is declared (Topology special, §3.1) but **no binding in any declaration site references it**, so the topic exchange routes its messages to zero queues | nobody |
| C. Goldrush `cyb.events` + `vsm.sN.algedonic.*` (C1–C7) | *As intended:* `vsm.s3.algedonic.pain.severe` matches §3.1 `cyb.events`→`vsm.s3.control` `"vsm.s3.*"`; `vsm.s5.*` → `vsm.s5.policy`; `vsm.s4.*` → `vsm.s4.intelligence`; all also → `events.stream` (`"#"`). *As written:* the calls are arity-mismatched (§1.2), so the intended key is never used as a routing key | **nobody** consumes `vsm.s3.control`, `vsm.s4.intelligence`, `vsm.s5.policy`, or `events.stream` in `lib/` |
| E. Core Consumer retry: `cyb.events` + `"retry"` | `events.stream` only (`"#"`). The queue named for retries, `cyb.events.retry`, is bound to **`vsm.dlx`** with key `"retry"` (§3.1), not to `cyb.events` | nobody (and the Consumer itself is never started, §2.2) |
| E. RetryHelper: `cyb.events` + `"retry.<delay_ms>"` | `events.stream` only | nobody (RetryHelper has no callers) |
| Topology's `cyb.vsm.sN` exchanges + `sN.#` bindings (§3.1) | — | **No publisher in `lib/` publishes to any `cyb.vsm.sN` exchange**; these bindings are unreachable from in-repo producers |
| Connection's `vsm.systemN.*` bindings on `cyb.commands` (§3.2) | queues `vsm.systemN.*` | **No publisher in `lib/` emits `vsm.systemN.*` keys on `cyb.commands`** (S3's `vsm.systemN.*` keys go to `cybernetic.exchange` instead); no consumer for those queues |

### 5.1 The four specific questions

**(a) Exchange `"cyb.commands"`, keys `"sN.*"` — where do they land?**
In the Publisher-setup queues `cyb.s1.ops`, `cyb.s2.coord`, `cyb.s3.control`, `cyb.s4.llm`,
`cyb.s5.policy` (§3.3 bindings `"s1.*"`…`"s5.*"` on `cyb.commands`). Of these, only
`cyb.s4.llm` has a consumer (S4 AMQPConsumer). They do **not** reach Topology's
`vsm.sN.*` queues (those bind `vsm.sN.*` keys on `cyb.events` and `sN.#` keys on the
`cyb.vsm.sN` exchanges) and do **not** reach the Connection's `vsm.systemN.*` queues
(bound with `vsm.systemN.*` keys, which `sN.*` keys do not match).

**(b) Goldrush algedonic keys `"vsm.s3.algedonic.*"` etc. — which exchange, does any binding match?**
The plugin publishes through the Core Publisher to the config events exchange —
`config :cybernetic, :amqp, exchanges: %{events: "cyb.events", …}` (runtime.exs:70-79),
with a literal `"cyb.events"` fallback in the plugin. On `cyb.events`, Topology's bindings
`"vsm.s3.*"` → `vsm.s3.control`, `"vsm.s4.*"` → `vsm.s4.intelligence`, `"vsm.s5.*"` →
`vsm.s5.policy` **do match** those keys, and `events.stream` (`"#"`) matches everything —
so as *intended*, the messages would land in the Topology VSM queues. Two independent
breaks: (i) the plugin's publish calls are arity-mismatched against `Publisher.publish/4`,
so the intended key is never used as a routing key (§1.2); (ii) none of those queues has a
consumer in `lib/`. The algedonic loop that actually closes today is the plugin's
in-process `report_algedonic/3` call to ControlSupervisor.

**(c) ControlSupervisor's `"vsm.algedonic.#"` binding — which exchange/queue, and does any publisher match it?**
There is no such binding. `subscribe_to_channels/0` (control_supervisor.ex:755-769) only
logs the topic strings — no exchange, no queue, no `Queue.bind`, no `Basic.consume`.
Independently: no publisher in `lib/` emits a routing key beginning `vsm.algedonic.`
(publishers use `s4.algedonic` on `cyb.commands`, or `vsm.sN.algedonic.*` on `cyb.events`),
so even a real `vsm.algedonic.#` binding on either exchange would match nothing published
in-repo (`vsm.algedonic.#` ≠ `vsm.s3.algedonic.…` — the second word differs).

**(d) runtime.exs `"vsm.systemN.*"` queues vs Topology's `"vsm.sN.*"` — which set is actually declared at runtime, and by whom?**
**Both sets are declared**, by two different processes, when AMQP is enabled:
Topology (application child, §6) declares its `@queues` attribute verbatim —
`vsm.s1.operations` … `vsm.s5.policy` — ignoring the config queue list entirely; and
`Cybernetic.Transport.AMQP.Connection` (also an application child, started before
Topology) declares the config queues — `vsm.system1.operations` …
`vsm.system5.policy` — on every (re)connect, binding them to the config exchange
(`"cyb.commands"` by default) with keys `"vsm.systemN.*"`. A third set (`cyb.s1.ops` …
`cyb.s5.policy`, §3.3) is declared by the Publisher. None of the Topology or Connection
queues has a consumer in `lib/`; the only consumed queue, `cyb.s4.llm`, belongs to the
third set.

---

## 6. Who sets up topology at boot

`lib/cybernetic/application.ex:35` computes `amqp_enabled?` from config. When enabled,
the full (non-minimal) tree starts, in order (application.ex:88-100):

1. `Cybernetic.Transport.AMQP.Connection` — on connect, declares the config exchange +
   config queues/bindings (§3.2).
2. `{Cybernetic.Core.Transport.AMQP.Topology, []}` (application.ex:95) — its `init/1`
   calls its own `setup/1`: config exchanges + special exchanges, `@queues`, `@bindings` (§3.1).
3. `Cybernetic.Core.Transport.AMQP.Publisher` — on first channel, declares its 10
   exchanges + 6 queue bindings (§3.3).
4. `{Cybernetic.Core.Transport.AMQP.PublisherPool, []}` (application.ex:98) — declares
   the same 10 exchanges (§3.3).

Plus `Cybernetic.VSM.System4.AMQPConsumer` via `s4_amqp_consumer_children`
(application.ex:73-79). When AMQP is disabled, **none** of these start and no topology is
declared at all. The Core AMQP Consumer (§2.2) is not in the tree in either mode.
No other code calls `Topology.setup/1` or `Topology.declare/1`.

---

## 7. Counts

- **Message-bus publish call sites in application code:** 6 via the Behaviour (§1.1) +
  11 direct Core Publisher sites (§1.2: B1, B2, B3, B4, and 7 Goldrush calls) = **17**,
  plus 5 generic infrastructure publish functions with no in-repo callers except the
  Consumer's own retry (§1.3), 1 mock publisher (§1.4), and 162 `:telemetry.execute`
  sites (in-process bus, §2.5 covers the inter-system ones).
- **Publishers by scheme:** A (Behaviour `sN.*`): 6 sites · B (`vsm.systemN.*` on
  `cybernetic.exchange`): 2 sites · C (Goldrush `vsm.sN.algedonic.*`): 7 sites ·
  D (Telegram `sN.*` via direct Publisher): 1 site (5 possible keys) · E (retry): 2 sites.
- **AMQP consumers:** 2 modules exist; **1 is started** (S4 AMQPConsumer, queue
  `cyb.s4.llm`); 1 is never started (Core Consumer, queue `cyb.consumer`). ControlSupervisor
  consumes nothing over AMQP (log-only subscription, §2.3). InMemory delivers to 4 of 5
  systems in-process (§2.4).
- **Topology declaration sites:** 3 (Topology GenServer, Transport Connection,
  Publisher setup) + PublisherPool's exchange-only declarations.
- **Queues declared across all sites:** 15 (Topology) + 5 (Connection/config) + 6
  (Publisher) + 1 (Core Consumer, if it ever ran) = **27 queue names, of which exactly 1
  (`cyb.s4.llm`) has a consumer.**
