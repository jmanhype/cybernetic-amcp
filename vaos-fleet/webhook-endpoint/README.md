# VAOS Fleet — GitHub App webhook endpoint (the doorbell)

A standalone, serverless-ready webhook endpoint for the VAOS Fleet GitHub
App. It **validates, gates, deduplicates and hands off. It never admits
work.**

Status: **local build, observe only, not deployed.** No GitHub App has
been created, nothing is hosted, no real secret has ever been near it.
Deployment steps are owner-gated (see `docs/GITHUB-APP-SETUP.md`).

## Stack, and why

Go, standard library only (`go.mod` has zero dependencies), module
targeting Go 1.23. Rationale: HMAC/constant-time compare, JSON and HTTP
are all stdlib; the result is one static binary or one `http.Handler`
that drops into a container, a VM, or a serverless Go runtime with no
dependency supply chain to audit — which matters for a product whose
pitch is the audit trail. It also matches the vaos-kernel's language.

## What it does, in order

`POST /webhook` (plus `GET /healthz`):

1. **Signature** — `X-Hub-Signature-256`, HMAC-SHA256 over the raw body,
   `hmac.Equal` constant-time. Bad/missing/tampered → 401, nothing parsed
   into trust, nothing recorded downstream.
2. **Shape** — delivery ID required; malformed JSON → 400; `ping` → pong.
3. **Routing** — `issues` (opened/edited/reopened) and `pull_request`
   (opened/edited/reopened/review_requested). Anything else is a recorded
   `ignored_filtered`, never a silent drop.
4. **Identity** — exactly the fleet's: `fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}`,
   byte-identical to
   `Cybernetic.Workloads.SDLC.Intake.trigger_from_event/2`. `item_id`
   mirrors the feed id (`issue-<n>` / `pr-<n>`). A missing `updated_at`
   is refused, not synthesised (see Deviations).
5. **Replay protection** — timestamp window (default 15 m) over
   `updated_at` *inside the signed body* (GitHub sends no signed
   timestamp header; an unsigned one could be refreshed by an attacker),
   plus delivery-ID dedupe (`X-GitHub-Delivery`).
6. **Global stop** — consulted before candidacy; unknown stop state fails
   closed with 503 (see below).
7. **Sender lock** — the configured owner is the sole originating sender.
   Non-owner, bot, `[bot]`-suffixed, self-originated (`github-actions[bot]`)
   and senderless events are recorded `ignored_filtered` and are **never**
   candidates.
8. **Repo allowlist** — empty allowlist is a config error, not "all".
9. **Trigger dedupe** — a Trigger identity already handed off is
   `duplicate`; a new version (an edit) is a new candidate.
10. **Handoff** — one JSON record per Trigger to the sink, one structured
    audit line (JSON, no bodies, no secrets) per outcome.

Handled decisions return 200 (GitHub must not retry a decision);
`unavailable` returns 503 and consumes no dedupe (GitHub's retry can
succeed). Installation ID/account and repository ID/full name are
extracted onto every record.

## The contract

Dispositions are the closed set from the proactivity spec §2:
`accepted`, `would_accept`, `ignored_filtered`, `deferred_to_backstop`,
`duplicate`, `unavailable`.

### Why a candidate has no disposition

This endpoint only produces the terminal-at-the-doorbell subset
(`ignored_filtered`, `duplicate`, `unavailable`). `accepted`,
`would_accept` and `deferred_to_backstop` are **fleet assessment
outcomes** — they need the standing Rules, per-Category accept modes,
the envelope and the SeenSet, none of which live here. Labelling a
gate-passing event `would_accept` at the doorbell would fabricate an
assessment that never ran, and would give one Trigger two dispositions.
So a candidate carries `"endpoint_disposition": null`,
`"candidacy": true`, `"fleet_assessment_required": true`,
`"accept_mode": "observe"`, and the **verbatim signed payload**, so the
fleet rebuilds the Trigger with its own `Intake.trigger_from_event/2`,
re-derives identity authoritatively, re-gates, and writes the Trigger's
exactly-one disposition in its own audit record. Filtered records omit
the payload (metadata only).

Candidate example (payload trimmed):

```json
{
  "schema": "vaos-fleet.webhook-handoff.v1",
  "trigger_id": "fleet:v1:owner-login/repo-a:issues:12:2026-12-09T21:29:00Z",
  "event_type": "issues",
  "action": "opened",
  "repo": "owner-login/repo-a",
  "repository_id": 42,
  "number": 12,
  "version": "2026-12-09T21:29:00Z",
  "item_id": "issue-12",
  "sender": "owner-login",
  "sender_type": "User",
  "transport": "github_app_webhook",
  "installation": {"id": 7, "account": "owner-login", "account_type": "User"},
  "delivery_id": "d-1",
  "received_at": "2026-12-09T21:30:00Z",
  "candidacy": true,
  "endpoint_disposition": null,
  "filter_reason": null,
  "accept_mode": "observe",
  "effective_mode": "observe",
  "fleet_assessment_required": true,
  "github_event": { "action": "opened", "issue": { "...": "verbatim signed payload" } }
}
```

A non-owner event produces the same shape with `"candidacy": false`,
`"endpoint_disposition": "ignored_filtered"`,
`"filter_reason": "sender_not_owner"`, and no `github_event`.

## Invariants, and where they are enforced

| Invariant | Here |
|---|---|
| Human-only promotion, no auto-merge/auto-PR | Structural: no GitHub API client, no write permission in the App manifest, no `accepted` code path at all |
| Owner sole originator; no bot/senderless work | Sender lock before candidacy; exact login match |
| Observe default | The only mode this code knows; per-Category modes stay fleet policy |
| Global stop | `StopChecker` consulted after transport checks, before the sender lock and any candidacy; error ⇒ 503, no handoff |
| No silent drop | Every parsed Trigger gets a handoff record + audit line; rejections get audit lines |
| Exact-or-refused | Corrupt/wrong-shaped dedupe file is an error, never silently emptied |

**Global stop, precisely.** In the fleet, stop state is derived from the
audit record (latest `:fleet_global_stop` / `:fleet_global_stop_lifted`
wins), never from a side file. The endpoint's `StopChecker` is therefore
only a *mirror* of that record (`FileStop` reads `{"stopped": bool}`
written by whatever syncs the record), consulted so the doorbell stops
handing off candidates promptly. It can never lift a fleet stop: the
fleet re-checks its own record at intake and at the valve regardless of
what this endpoint believed. A stale mirror can at worst hand off a
candidate the fleet then filters with `global_stop`, or filter one the
backstop later re-offers.

**Dedupe is transport-only.** `DedupeStore` (in-memory + atomic JSON
file) records delivery IDs and handed-off Trigger identities. It is not
a second SeenSet: attempt counts, terminal and dead-letter state live
only in the fleet, which re-deduplicates every candidate. Losing this
store costs duplicate handoffs, never double work. Multi-instance
hosting needs a KV/table implementation with conditional writes; the
interface is the seam, and the fleet SeenSet is the backstop either way.

**Sink.** Local implementations: in-memory (tests) and append-only JSONL
outbox. No network sink ships — how candidates reach the fleet (queue,
`repository_dispatch`, poll of the outbox) is a deployment decision, and
whatever carries them must preserve the record verbatim.

## Deviations from the fleet instance, named

1. `pull_request review_requested` is routed here per the product brief;
   the ratified spec §3.1 / current workflow triggers name only
   opened/edited/reopened. It is a widening of the event road: observe
   first, and fleet-side adoption is an owner ruling.
2. Missing `updated_at` is refused (400). The fleet's fallback version is
   SHA-256 over Erlang `term_to_binary` of salient item fields; a Go
   reimplementation could silently mint a different identity. GitHub
   issue/PR objects carry `updated_at`; the cron backstop is the recovery
   road for anything refused here.
3. Filter reason `sender_not_owner` matches the fleet's
   generic string; `bot_sender` / `senderless` / `stale_timestamp` /
   `replay_delivery` / `out_of_scope_*` are doorbell-level reasons the
   fleet gate does not need (its transport is GitHub Actions). Fleet
   strings `global_stop`, `self_originated`, `repo_not_in_fleet`,
   `trigger_recorded` are reused verbatim.
4. Transport string `github_app_webhook` is new (fleet: `github_event`,
   `poll_discovery`).
5. The timestamp window means a manual redelivery of an old event lands
   as `stale_timestamp` by design; old items return via the backstop or
   an edit (new version), not via replay.

## Run locally

```sh
export VAOS_GITHUB_WEBHOOK_SECRET=...   # from your secret store; never commit
export VAOS_FLEET_OWNER=your-login
export VAOS_FLEET_REPOS=your-login/repo-a,your-login/repo-b
# optional: VAOS_ADDR=:8080 VAOS_DEDUPE_FILE=./vaos-dedupe.json
#           VAOS_OUTBOX_FILE=./vaos-outbox.jsonl VAOS_STOP_FILE=./stop.json
#           VAOS_TIMESTAMP_WINDOW=15m
go run ./cmd/webhook
```

## Tests

```sh
go vet ./... && go test ./... -count=1
```

Signed fixtures only, obviously-fake test secret, no network calls
(`httptest` recorders): valid issue/PR candidates and every routed
action, bad/missing/tampered signature, replay (same delivery),
duplicate (same Trigger, new delivery), new-version redrive, non-owner /
bot / app-bot / self / senderless, unsupported event and action,
malformed JSON and malformed event, stale timestamp, global stop and
unknown-stop fail-closed, repo not in fleet, sink-failure retry, ping,
health, fail-closed config, file store persistence and exact-or-refused,
file sink and stop mirror.
