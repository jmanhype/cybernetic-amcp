# GitHub App setup — VAOS Fleet doorbell (docs only)

**Nothing here has been done.** No App exists, no endpoint is hosted, no
secret has been generated. Every step below that creates, deploys, or
spends is an owner-gated step requiring the owner's explicit ruling first —
and, per the blueprint, the product's observe receipts come before any
launch motion.

## The App is a doorbell, not hands

Least privilege, read-only, and deliberately boring:

| Permission | Level | Why |
|---|---|---|
| Metadata | read | Mandatory for every GitHub App |
| Issues | read | `issues` webhook events |
| Pull requests | read | `pull_request` webhook events |

No `contents`, no write of any kind, no administration, no actions, no
user permissions. This App **cannot** merge, push, comment, or open a
pull request even if the endpoint were compromised — human-only
promotion is enforced by the permission set, not just by code. If a
future unified App wants `contents: read` for fleet execution tokens,
that is a separate, named owner ruling and a permission-change
re-approval for every installation; do not bundle it in quietly.

Events: `issues`, `pull_request` only. (GitHub sends `ping` on setup;
the endpoint answers it. `installation` events are not subscribed in
v1 — installation ID/account ride on every event payload, and repo
selection changes are reconciled against the configured allowlist,
which fails closed.)

Repository access: GitHub's native picker at install ("all" or
"selected"). The endpoint's `VAOS_FLEET_REPOS` allowlist must still name
the fleet repos explicitly — installation is not authorisation.

A manifest with exactly this shape is at `../github-app-manifest.json`
(placeholders only; the webhook URL and secret do not exist yet).

## Owner-gated setup steps, in order

1. **Rule on hosting** (owner): pick the serverless/container target and
   accept its cost — the blueprint names endpoint hosting as the first
   non-zero recurring cost. Decide the candidate transport (queue,
   dispatch, outbox poll), the shared dedupe store, and who writes the
   stop mirror.
2. **Deploy the endpoint** (owner's go): build the Go binary, set
   `VAOS_FLEET_OWNER` / `VAOS_FLEET_REPOS`, inject the webhook secret
   from the platform secret store (never a file, never chat), verify
   `GET /healthz`.
3. **Create the GitHub App** (owner's go, owner's account): from the manifest
   or by hand with the table above; webhook URL = the deployed
   `/webhook`, webhook secret = the same secret-store value, private
   (not public) until a launch ruling says otherwise. The App's private
   key is not needed by this endpoint at all — do not distribute it to
   the webhook host.
4. **Install on one repo first** (owner's go): selected-repositories,
   the smallest blast radius available; confirm the `ping` delivery,
   then one owner-filed issue end to end into the fleet in **observe**.
5. **Observe window**: every Category stays observe; would-acts
   accumulate; go-live is per-Category, by the owner's ruling at batch review,
   exactly as the proactivity spec §5/§11 requires. Widening (new repo,
   `review_requested` fleet-side, new permission) re-enters the ladder
   at observe.
6. **Only then** consider public listing / hosted tier — separate
   rulings, separate receipts.

## Secret handling

The webhook secret exists in exactly two places: GitHub's App settings
and the host's secret store. Rotation = set the new value in both,
redeploy, confirm a signed delivery; the endpoint reads it from the
environment at startup and never logs it. Test fixtures use an
obviously fake secret generated in the test file.

## Failure behaviour an operator should expect

- Endpoint down / 503: GitHub retries; dedupe is not consumed by
  `unavailable`, and the fleet cron backstop re-offers items regardless.
  The doorbell is a latency improvement, never a single point of truth.
- Old manual redelivery: `stale_timestamp` by design (15 m window over
  the signed `updated_at`). Edit the issue for a new version instead.
- Non-owner or bot activity: recorded `ignored_filtered`, visible in the
  audit lines and outbox, never a candidate, no notification.
- Global stop: the fleet's audit record is authoritative; the endpoint
  mirror only makes the doorbell stop handing off sooner.
