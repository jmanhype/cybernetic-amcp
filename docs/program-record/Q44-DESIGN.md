# Q-44 — S2 coordination target-key disagreement: census & design

**Queue item:** Q-44 (`amcp-e7lm`) — residual R2 of `SLATE-L3-DESIGN-V2.md` §8.
**Census base:** main `f31241b` (the Q-42 merge; the six-merge sequence's final tree).
**Authority:** Jay's delegated decision authority (2026-12-03 03:10 CT) — census/design
commissioned and decided inside the program without per-step taps.
**Status:** census/design only. No code changed. Probe evidence:
`wc-q44-probes/q44-probe-output.txt` (6/6 cases, off-mount copy of `f31241b`).

---

## 1. The disagreement, stated exactly

Three sites in **one file** — `lib/cybernetic/vsm/system2/message_handler.ex` —
read a coordination request's target list, and no two of them read the same keys:

| # | Reader | Line | Keys read (in precedence order) | Feeds |
|---|--------|------|----------------------------------|-------|
| R1 | `coordination_lanes/1` (public) | 292–293 | `"target_systems"` → `:target_systems` → `"systems"` → `:systems`; fallback: `"topic"`/`:topic` → `"source_system"`/`:source_system` → `"default"` | Slot allocation (`coordinate_operation/3`), and the Coordinator's injected allocation path (`coordinator.ex:136`) |
| R2 | `handle_coordination/2` | 91 | **`:systems` (atom) alone** | The `"coordination"` operation's fan-out (`coordinate_systems/3`) |
| R3 | `handle_coordinate/3` | 112 | **`"target_systems"` (string) alone** | The `"coordinate"` operation's fan-out |

Every *other* payload-field read in the same file is dual-shape — `action`
(83–86), `coordination_id` (247, 377), `priority` (271), `topic`/`source_system`
(304–305), `resources_allocated` (363–364). R2 and R3 are the only single-shape
target reads in the handler, and each accepts exactly the shape the other
rejects. The v2 named R2-vs-R1; the census adds R3, which the v2 did not name:
the `"coordinate"` operation allocates by R1's four spellings but delivers by
R3's one, so three of the four spellings R1 accepts allocate slots for targets
that are never delivered to.

`coordinate_systems/3` itself (197–215) is shape-clean: it `to_string/1`s each
element for the self-address check and interpolates the routing key
`"#{system}.coordination"`. The defect is entirely in which list reaches it.

## 2. Who produces what shape

| Producer | Path | Shape emitted | Fate today |
|----------|------|---------------|------------|
| `Cybernetic.Archeology.TrafficGenerator.generate_s2_messages/0` (traffic_generator.ex:137–152) | Direct handler calls; invoked by `mix cyb.trace` (cyb.trace.ex:128) and the dynamic-tracing integration tests | String-keyed `%{"action" => "coordinate", "systems" => ["s1","s3","s4"], …}` for **both** operations | `"coordination"` op → R2 reads `:systems` → `[]` → **fans out to nobody**. `"coordinate"` op → R1 allocates lanes s1/s3/s4, R3 reads `"target_systems"` → nil → **delivers to nobody** |
| AMQP consumer (`amqp_consumer.ex:62–66, 125, 300`) | `Jason.decode/1` → `dispatch(:system2, …)` → handler, **no key normalization anywhere on the path** | Whatever JSON the producer sent (string keys by construction) | A JSON producer sending `"systems"` hits the identical two failures; `"target_systems"` works end to end |
| S1 Telegram agent (telegram_agent.ex:293) | Publishes `"s2.coordinate"`, payload has **no target keys** | — | Not a victim: R1 falls back to a lane, R3 finds nothing to fan out, which matches the payload's intent |
| Q-34 test suite (coordinator_transport_dispatch_test.exs:265–268, 292–295) | InMemory transport → Coordinator cast | **Mixed** maps: string `"type"`/`"action"` + atom `:systems` | Works — and makes the atom spelling load-bearing: the H2 bars deliberately drive the one shape R2 accepts |
| S2 Coordinator (coordinator.ex:88–121, 267–292) | Cast + test-interface `handle_message/2` | Passes payloads through **unmodified**; precomputes lanes via R1 for `"coordinate"` only | No normalization, no target production of its own |

Receiving handlers (S1's `handle_coordination`, system1/message_handler.ex:116)
read `"action"` from the fan-out payload; the fan-out is a terminal publication
and no downstream site re-reads target keys. Scope boundary: S5's
`policy_intelligence.ex:514` `:systems` is a policy field, a different domain —
excluded. The oh-my-opencode VSMBridge `:systems` is a system *count* — excluded.

## 3. Execution evidence (probe, off-mount copy of `f31241b`)

Probe suite `q44_probe_test.exs` (run in the census copy only, never in the
repo): production-shaped InMemory publish path + Coordinator, delivery counts
from the transport test collector; the Q-34 suite run in the same copy as an
environment control (10 tests, 1 failure — the known Q-45 order-dependent span
name, isolation-proven elsewhere; delivery machinery unaffected). **6/6 probe
cases pass**, i.e. each case's asserted outcome is the behaviour described:

- **P1** — `"coordination"` op, `"systems" => ["s3"]`: s3 deliveries **0**
  (the s2 count of 1 is the original publish itself). Silent drop.
- **P2** — `"coordination"` op, `:systems => ["s3"]` (control): s3 deliveries **1**.
- **P3** — `"coordinate"` op, `"systems" => ["s3"]`: S4 receives
  `coordination_data` with `"status" => "coordinated"`,
  `"resources_allocated" => ["s3"]`, `"resources_denied" => []`; the
  Coordinator's `resource_slots["s3"]` is **1** (slot held); s3 deliveries **0**.
- **P4** — `"coordinate"` op, `"target_systems" => ["s3"]` (control): s3 deliveries **1**.
- **P5** — direct `handle_message("coordination", %{"action" => "coordinate",
  "systems" => ["s3"]}, %{})` returns **`:ok`** with **0** deliveries. The
  silence is in the return contract: no error, no log above info, nothing.
- **P6** — one payload `%{"target_systems" => ["s1"], :systems => ["s3"]}`:
  `coordination_lanes/1` derives **["s1"]**; the `"coordination"` fan-out
  delivers to **s3 only** (s1 deliveries 0). Two readers, two different target
  sets, same payload — the disagreement is not hypothetical symmetry-breaking;
  it is observable on a single input.

## 4. Live-impact verdict

**REAL DEFECT, latent exposure — proven, not cosmetic.**

- *Real:* P3 is the masked-success shape this program has treated as a defect
  everywhere else (cf. mop-up's S4 Service charge): the system affirmatively
  reports a coordination as **coordinated**, with the slot allocated and held,
  to S4 — while the target system never receives anything, and the held slot
  is only released if a later `coordination_complete` happens to name it.
  P1/P5 are the quieter half: a well-formed request in the JSON-natural shape
  returns `:ok` and does nothing at all.
- *Latent, not a live incident:* the exposure fires today on the archeology
  tracing tooling (TrafficGenerator's S2 messages, whenever `mix cyb.trace` or
  the tracing tests run) and on any future AMQP producer that chooses
  `"systems"`. No live broker and no production deployment exist on this VM
  (closing-slate line 17's accepted proof boundary), so no production traffic
  is being dropped today. The livelock the disagreement once fronted is gone
  (Q-34); what remains is dishonesty, not danger.
- *Not cosmetic:* a naming/documentation fix cannot change P1, P3, or P5's
  outcomes; only the reads can.

## 5. Canonical form

The boundary shape is **string keys**: JSON decode produces them, every
in-tree wire producer emits them, and the handler's own convention reads
string first for dual-shape fields. The canonical *contract* going forward is
`"target_systems"` (string) — the spelling R1 already prefers and the only one
that works end-to-end today. But canonical does not mean exclusive: two
in-tree producers/tests rely on other spellings (TrafficGenerator's
`"systems"`, the Q-34 bars' `:systems`), so the reader keeps accepting all
four, under **one** derivation with R1's existing precedence
(`"target_systems"` → `:target_systems` → `"systems"` → `:systems`). No
producer changes; no currently-working shape changes meaning.

## 6. Options

- **A — One shared derivation (RECOMMENDED).** Extract
  `coordination_targets/1` (private) returning the target list from the four
  spellings in R1's precedence, with **no fallback** (absent ⇒ `[]`): list ⇒
  `Enum.map(&to_string/1)`; single binary ⇒ `[it]`; other single value ⇒
  `[value]` (preserving R3's current wrap-any-single behaviour). R1 becomes
  `targets ++ fallback` (its fallback logic unchanged); R2 and R3 both consume
  `coordination_targets/1`. This is the Q-34 design's own stated principle —
  "there is one derivation, shared by both sides, so the two cannot drift"
  (coordination_lanes @doc) — extended from two sides to three.
- **B — Dual-read inline at R2 and R3.** Smallest diff, but leaves three
  copies of the precedence chain in one file; the drift mechanism that
  created R2 is preserved. Rejected.
- **C — Normalize keys at ingress** (Coordinator cast + AMQP dispatch).
  Rejected: atomizing untrusted JSON keys is an atom-exhaustion hazard,
  stringifying touches every field's contract, and direct handler callers
  (TrafficGenerator, tests) bypass both seams anyway.
- **D — Strike the `"systems"` spellings** (declare `"target_systems"` the
  only contract). Rejected: silently re-breaks the in-tree TrafficGenerator
  (its payload would fall through to R1's topic fallback lane — worse than
  today's no-op) and discards shapes the Q-34 bars rely on, for no gain over A.

## 7. Decisions

- **D1** — One shared target derivation (Option A); R1's precedence is the
  precedence, preserved verbatim.
- **D2** — Canonical contract: `"target_systems"` string-keyed; all four
  spellings remain accepted indefinitely. No producer is edited.
- **D3** — Fan-out sites get **no** topic/source/`"default"` fallback: an
  absent target list stays fan-out-to-nobody at both operations — but it is
  then the *specified* behaviour of an empty list, identical for every
  spelling, instead of an accident of key shape. (R1's fallback continues to
  govern lane allocation only, exactly as today.)
- **D4** — `handle_coordination/2` still does not allocate lanes. That was
  H2's settled disposition in the Q-34 build; Q-44 is keys only.
- **D5** — TrafficGenerator is not modified: fixing the reader makes its
  existing payload effective; editing the producer instead would leave the
  AMQP exposure (P1/P3 shapes from any external producer) in place.
- **D6** — Build bars are the probe cases, converted: all four spellings ×
  both operations deliver identically; the P6 mixed payload yields one
  agreed target set (lanes set == fan-out set whenever targets are
  specified); P3's shape reports to S4 only what was actually delivered.
- **D7** — **No cross-family WC pass before build** (see §9).

## 8. Diff bar

- **Lib: exactly one file** — `lib/cybernetic/vsm/system2/message_handler.ex`
  (~+25/−10): extract `coordination_targets/1`, rewire R1/R2/R3 to it.
  Coordinator, transports, consumers, producers: untouched.
- **Tests:** extend `test/cybernetic/vsm/system2/message_handler_coordination_test.exs`
  with the spelling matrix for both operations (the existing tests pin only
  `"target_systems"`), plus the P6 agreement case; the Q-34 transport suite's
  existing bars must pass unedited (its atom-`:systems` H2 cases are the
  regression fence for R2's shape).
- **Accounting:** full suite against the canonical baseline
  (`failures-baseline-0.txt` — zero attributable names); BOOT_OK.
- **Stop condition:** if the build finds it must touch the Coordinator, a
  transport, or R1's fallback semantics, it stops — that is a different
  design and goes back through census (and WC, §9).

## 9. WC call

**WC skip recommended, plainly.** The defect mechanism is execution-proven
(§3), the fix is a single-function extraction inside one file, and the one
genuine design risk — R1's fallback leaking into the fan-out — is named and
fenced by D3/§8 rather than left to taste. This matches the Q-30 precedent
(skip conditional on staying inside the stated scope). The skip is
**conditional**: any breach of the §8 stop condition voids it and the build
returns for a WC round before proceeding.
