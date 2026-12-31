# VAOS Fleet doorbell — Cloudflare Workers port

A behavior port of the Go endpoint in `../internal/webhook` to a
single Cloudflare Worker (`worker.js`, no dependencies), built
under the owner's hosting ruling (Cloudflare Workers, free tier).
The Go code remains the reference implementation and is untouched;
this directory is the hosted shape of the same contract. The
parent `../README.md` is the behavior contract — this file records
only what the port adds, decides, or cannot help doing
differently.

**Status: built and tested locally, NOT deployed.** No KV
namespace exists, no secret has been generated, the GitHub App's
webhook is still inactive with its placeholder URL. Deployment is
a separate leg (see the Leg CG receipt for the ordered steps).

## Layout

- `worker.js` — the Worker: the ported handler core
  (`createHandler`, a line-for-line port of `handler.go`), the KV
  implementations of the Go `DedupeStore` / `Sink` / `StopChecker`
  interfaces, and the route surface (`createApp`).
- `worker.test.js` — `node --test` suite: the Go test cases ported
  one for one, plus the port-only surfaces.
- `wrangler.toml` — placeholders only (account id and KV namespace
  id are filled in by the deployment leg; secrets never live in
  the file).

## Storage design (one KV namespace, binding `DOORBELL_KV`)

| Key | Value |
|---|---|
| `dedupe:delivery:<id>` | delivery's `received_at` |
| `dedupe:trigger:<id>` | trigger's `received_at` |
| `handoff:<seq12>:<delivery_id>` | the handoff record — the exact outbox-line bytes (no trailing newline) |
| `meta:head` | last allocated handoff seq |
| `stop:mirror` | `{"stopped":bool,"reason":str,"updated_at":str}` |

Handoff keys carry the delivery id as a suffix so a
seq-allocation race between isolates can never overwrite a stored
record: two records may share a seq, never a key.

**Losslessness comes from the drain, not the key order.** KV is
eventually consistent: a listing can miss a just-written record,
a `meta:head` read can be stale, and a seq allocated from that
stale head can sort below one already pulled. An ordered cursor
over such a store would silently skip records. So the pull
surface is a drain: a handoff record stays in KV until the fleet
poller acknowledges it (`POST /ack`) after appending it durably
to the local outbox. An unseen record is an un-acked record and
is offered again on the next pull; a lost ack costs a duplicate,
which the fleet's claim discipline settles. What the races can
cost is ordering exactness and duplicates — never a record. (A
`meta:head` write can also fail on KV's one-write-per-second
per-key limit under burst; the record write has already landed
by then, the delivery answers 503 with no dedupe recorded, and a
redelivery stores a second copy of the same Trigger, settled the
same way.)

**On "conditional writes":** Workers KV offers no
compare-and-swap. The discipline available, and implemented, is
the one the parent README prescribes for multi-instance hosting:
the `DedupeStore` interface is the seam, seen-checks run
immediately before record within one invocation, and transport
dedupe stays best-effort across isolates — losing it costs
duplicate handoffs, never double work, because the fleet's
SeenSet/claim fold re-deduplicates every candidate. Nothing here
pretends KV dedupe is atomic; the fleet is the authority.

## Port-only surface

The Go binary's sink is a local file; the hosted doorbell needs a
fetch path and a stop-mirror write path. Both are authenticated
with one bearer token (a Worker secret the deployment leg
generates; tests use an obviously fake one), compared in constant
time, never logged:

- `GET /pull?after=<key>` → `{"records":[{"key","record"}...],
  "head_key", "more"}` — undrained records after the key, in key
  order, **verbatim**: the `record` string is the exact stored
  bytes; the fleet poller appends it to the outbox unchanged.
  The list walk pages KV's per-call key cap internally, so a
  page is never silently truncated at the cap.
- `POST /ack` `{"keys":[...]}` → deletes the named `handoff:`
  records (names outside the prefix are ignored). The poller
  acks a page only after its appends are fsynced locally.
- `POST /stop` `{"stopped":bool,"reason":str}` → writes
  `stop:mirror`.
- `GET /stop` → the current mirror (404 while unset).

Pull pages at 100 records; the poller loops on `more`. The
`after` key is a within-drain paging cursor only — durability
lives in the ack, not in any cursor the fleet keeps. One bearer
token covers pull, ack and stop-write; its holder can force a
doorbell stop (a denial of service) but can never lift a fleet
stop, because intake re-derives stop from the audit chain.

## Decisions and named differences from the Go reference

1. **The stop mirror is required.** The Go `FileStop` treats a
   missing file as "no stop mirrored" (and `main` may run with no
   mirror at all, warning that the fleet re-checks). Here the
   mirror is the hosted doorbell's only stop input, so absent or
   malformed mirror state is *unknown* state, and unknown state
   fails closed: `/webhook` answers 503 `stop_state_unknown` and
   hands off nothing until the fleet poller has pushed the fleet's
   stop state at least once. First boot is therefore 503-by-design
   until the poller's first push — the deployment leg orders the
   poller before the App webhook is activated. As in the fleet,
   the mirror can never lift a fleet stop: intake re-derives stop
   from the audit record regardless. The mirror also has no
   staleness check of its own: if the poller dies, the last
   mirrored state stands at the doorbell — safe only because of
   that same intake re-derivation, and the reason a dead poller
   must surface as a fleet-side alarm in the deployment leg, not
   as a doorbell state.
2. **`github_event` is the exact received bytes** (for a valid
   UTF-8 body without a BOM — `TextDecoder` strips a BOM and
   replaces invalid UTF-8, the one place "exact" is bounded by
   the platform). Go's `json.Marshal` compacts the `RawMessage`
   payload and HTML-escapes strings inside it when writing the
   outbox line. The port splices the received body bytes into
   the record verbatim. Both decode to the identical JSON value,
   and Trigger identity is derived from decoded fields, so the
   records are interchangeable to the fleet; the port's carriage
   is the more literal reading of "verbatim signed payload".
   One refusal follows: JSON permits literal CR/LF whitespace
   between tokens, which Go's compaction would erase and the
   splice would carry into the middle of a one-line outbox
   record. A body containing a raw CR or LF is therefore refused
   as `malformed_json` (400) rather than re-serialized —
   re-serializing would diverge from Go's compaction for exotic
   number and key forms. GitHub sends compact single-line JSON;
   this refuses nothing GitHub sends.
3. **Metadata string escaping.** Go's encoder escapes `<`, `>`,
   `&` in metadata strings; `JSON.stringify` does not. Decode
   identical; no identity or disposition is affected.
4. **Payload type strictness is approximated.** Go's
   `json.Unmarshal` into the typed struct refuses wrong-typed
   fields as `malformed_json`. The port checks the same fields'
   types explicitly — including integer-ness for the int64
   fields (`number`, `repository.id`, `installation.id`,
   `sender.id`), which Go's unmarshal enforces — and takes the
   same exit (400, nothing recorded); exotic shapes Go would
   reject inside ignored sub-objects may parse here — they
   cannot become candidates, because every field the handler
   trusts is type-checked.
5. **Config failure surface.** The Go binary refuses to start on
   bad config. A Worker has no boot, so a misconfigured Worker
   refuses every request with 503 until its config is valid —
   the same fail-closed posture at the only surface available.
6. **Audit lines** keep the Go shape and go to `console.log`
   (Workers Logs) instead of a file.
7. **No cross-request serialisation.** The Go handler's mutex has
   no Workers analogue across isolates; see the conditional-write
   note above.

## Free-tier fit (Workers Free / KV Free, verified 2026-12-21)

Per handled delivery the Worker writes at most: 2 dedupe keys +
1 handoff record + 1 head-counter update = **4 KV writes**, and
the drain later spends **1 delete** per record (deletes draw on
the same 1,000/day free-tier operations budget). The poller adds
**1 KV write per run** (the stop push; it pushes every run) and
one or two KV list calls per run (lists have their own 1,000/day
allowance). At the pilot's volume — owner-filed issues/PRs on
one repo, tens of deliveries a day at the outside — that is
~250 write/delete operations/day for deliveries, plus 288/day
of stop pushes if the poller runs every 5 minutes: **under 600
of the 1,000/day budget**, ~300–600 list calls/day against their
1,000, with the 100,000 requests/day Worker allowance nowhere in
sight. The binding constraint is the KV write budget, so the
poller cadence should stay at 5 minutes or slower; a 1-minute
cadence (1,440 pushes/day) would breach it on the stop pushes
alone.

## Tests

```sh
node --test worker.test.js
```

Fake KV, fake pull token, signed fixtures, no network. The case
list is the Go suite's, plus: KV store round-trip, stop-mirror
absent/malformed fail-closed, first-boot 503, stop-write auth and
honoring, pull auth/verbatim/cursor, pull paging past the KV
list cap, ack drain semantics (auth, handoff-prefix-only,
post-ack pull), the CR/LF body refusal, non-integer field
refusal, and a byte-exactness test proving a candidate's stored
record embeds the received payload bytes unchanged.
