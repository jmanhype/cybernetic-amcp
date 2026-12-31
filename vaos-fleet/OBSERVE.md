# OBSERVE — what the packaged code actually does, and the 14-day window

Matched to the code in this kit, not to the target shape in `README.md`.
Where this document and an aspiration disagree, this document and the
code govern.

## Intake truth (read before starting)

**Polling ships and runs. Event intake does not.** With
`SDLC_FLEET_REPOS` set, `Cybernetic.VSM.Node.Fleet` runs a pass on a timer
(`SDLC_FLEET_INTERVAL_MS`; runtime default 60 s, generated env 1 hour;
first pass one interval after boot, or immediately via
`bin/fleet-control run-once` in `RUN.md`). Each repo node polls GitHub REST,
read-only `GET`s only (`Cybernetic.Workloads.SDLC.GitHubFeed`):
`/repos/<owner>/<repo>/issues?state=open&per_page=50` Link-paginated
plus `/rate_limit`,
once per observe cycle (the forecaster's second scan runs only in a
cycle with eligible admissions — see gating below). Limits, plainly:

- **Open issues/PRs, paginated exact-or-refused** — 50 per page via
  GitHub's `Link rel="next"`, max 20 pages / 1,000 items per repo. A
  bound hit, malformed or cyclic link, duplicate across pages, or
  error/rate limit mid-pagination fails the whole cycle
  (`feed_unavailable`, reason in the audit and digest) rather than
  observing a truncated queue; cycle records carry `snapshot_items`
  and `feed_pages`. A repo with more than 1,000 open items therefore
  gets no cycles until it drops under the bound. Closed items, pushes,
  comments, and reviews are never seen. No webhook/App/cron is deployed or
  needed; `FLEET_TRIGGER_*` boot events exist in code but no sender ships.
- A token is optional for public repos (unauthenticated rate limit
  applies); private repos need the read-only `GITHUB_TOKEN` in `RUN.md`.
  Nothing in the feed path writes to GitHub.
- Each newly offered item version gets one intake trigger + disposition
  in the audit log (`Intake.discover/2`), fail-closed: a recording
  failure admits nothing that cycle. Non-owner authors are
  `ignored_filtered` (`sender_not_owner`); an unconfigured owner admits
  nobody. Unhinted owner issues and owner PRs on a non-producing repo
  match no shipped rule and land as `deferred_to_backstop`. An owner issue
  with a complete `<!-- s1-proof ... -->` hint block (work kind, scope
  paths, acceptance; exact syntax, one tested
  copy-paste example per kind, and the week-1 checklist are in
  `HINT-BLOCK.md`) lands as `would_accept` in observe — including kinds
  outside the node's envelope, via the hint path. `off` categories are
  `ignored_filtered` (`category_off`) in intake.
- Rules judged are the **shipped** `fleet/priv/fleet/proactivity_rules.json`
  (two generic rules), not the `rules[]` in your JSON config, which has no
  runtime reader. Review the shipped file before the window.

**Observe admits nothing — enforced in code, not just config.**
Polling is discovery, not a bypass. After dispositions are recorded,
the cycle gate (`SDLC.eligible_items/3`) admits an item only when ALL
of these hold: a positive (`would_accept`) disposition recorded in
that same pass (which already enforced the owner lock, repo,
SeenSet/duplicate, rules/hint, and stop checks), the disposition's
final repo × kind category configured `auto`, admission explicitly
enabled, and no standing global stop. In `observe` (the default) or
`off`, for non-owner, deferred/ineligible, duplicate, stopped, or
unrecorded items, nothing is dispatched: no worker of any kind
(deterministic triage included — triage is admitted work, so it does
not run in observe), no LLM/executor, no embeddings probe, no
forecast/settlement, plan, or improvement cycle. The only computation
is the intake classification needed to record the disposition, plus
audit/belief writes. Hand-setting `SDLC_FLEET_PRODUCING_REPOS`, worker
kinds, or other environment does not change this: producing shapes the
envelope and rules, never the accept mode. The generator still refuses
`producing: true` for fresh instances — defense in depth, and producing
remains an owner ruling. The admitted kind, when the explicitly enabled
auto path does run, is the disposition's final kind; coder work takes
the existing accounting backstop, event admission keeps its trust
locks, and promotion stays human-only. There is no direct-trigger or
other admission road, and no new way to enable `auto`. (Reference-spec
§3.4 preserved a live instance's pre-existing backstop autonomy; a
fresh product instance has no such grant, so this kit's backstop is
discovery plus the gated path above, nothing more.)

No model key is needed for observe, and **no LLM provider is live-tested
in this kit** — provider modules and env names exist, that is all.

**Widening is shadow in observe.** The GoldRush widening ledger runs in
the tree (durable kill fence re-asserted at boot; production requires
the absolute state path in `RUN.md`), but live widening dispatch is
producing behaviour: an `:active` rule match widens only when admission
**and** the trust loop are both enabled. In observe the same match
records `:would_widen` / `:would_refuse` audit evidence and changes no
envelope — `widening_adopted` records in an observe window are a defect
to stop and report, like `s1_task_accepted`. Sandbox checks likewise do
not run in observe: the default adapter fails closed, and the
owner-beta Podman adapter is operator-configured only (customer mode
refuses without a microVM).

## Where the record appears

- **Audit log (the record):** `$VAOS_FLEET_AUDIT_LOG_DIR/audit-YYYY-MM-DD.jsonl`,
  one hash-chained JSON entry per line (`seq`, `ts`, `type`, `payload`,
  `prev_hash`, `hash`). The clock is UTC (`DateTime.utc_now/0`): file
  dates and `ts` values are UTC, not host-local, and a completed UTC
  day ends with a `daily_anchor` entry. The same directory also holds
  `belief-state.bin`, the continuity snapshot — part of the state,
  not a human-readable record. Relevant types: `fleet_pass`,
  `fleet_trigger_received`, `fleet_trigger_disposition` (would-acts are
  `payload.disposition == "would_accept"`) and `sdlc_cycle` (with
  `eligible`/`gated` counts; observe cycles record
  `settlement: "no_eligible_admissions"`). `sdlc_triage`,
  `s1_task_accepted`/`s1_task_denied`, and `embeddings_status` appear
  only in cycles with eligible admissions — their presence in an
  observe window is a defect to stop and report. Also
  `fleet_global_stop`/`fleet_global_stop_lifted`.
- **Audit coordinates** (`Cybernetic.Audit.Coordinates`, the
  moduledoc is the record/field map): category/work records
  carry `accept_mode` (configured, final category),
  `effective_mode` (after clamping — never `auto` with
  admission disabled, a stop standing, or no intake admission
  road), and `tool_grants` from the node's live envelope
  (`magg_management` granted/none, `magg_backend`
  default-ceiling-unenumerated, `non_magg` outside the gate;
  `unknown` when no envelope is readable — there is no
  per-tool grant list to record, and an observed `tool` is
  never a grant). `sdlc_cycle` carries the per-kind
  `accept_modes` table plus `admission_enabled`.
  Improvement candidate records carry a deterministic
  `candidate_id` (`cand:v1:` + full SHA-256 of node/type/
  key/change; same candidate, same id, generated through
  scored) and `parent_candidate_id: "unknown"` — no
  candidate derives from another in this engine. Fleet,
  telemetry, supervision, and stop records are not stamped.
  Older records lack the fields; readers show nil/unknown,
  never an inference. Coordinates only: no candidate
  archive, search, selection, or lineage projection.
- **Digest: local file, manual only.** `bin/digest`
  (`Cybernetic.FleetDigest`; not `Cybernetic.Trust.Digest`, the pure
  trust-ledger projection) reads the audit JSONL only and writes
  Markdown + JSON to `VAOS_FLEET_DIGEST_DIR` — Needs owner now /
  Health / Activity, counts computed from the lists they summarize,
  would-acts with trigger identity and recorded reason, stop state
  as of the window end, corrupt lines counted and located (never
  echoed or silently dropped), allowlisted scalar fields only. No
  schedule, no sender (no email/WhatsApp/webhook/GitHub comment), no
  LLM summary, no network: cadence and channel for a live instance
  are the owner's open ruling, and this kit does not invent one as a
  default — the product default is manual, plus a digest for every
  batch review. `VAOS_FLEET_DIGEST_DIR` must be absolute when the
  command runs; the daemon never needs it. Dates are UTC, inclusive,
  either omittable; rerunning over the same records rewrites the
  same bytes (no wall-clock in content). The hash chain is not
  re-verified by the digest — run `bin/fleet-control verify-chain`
  for that (exit 0/1, daemon up or down; `RUN.md`). Reading
  while the daemon runs is safe, not transactional: audit casts are
  asynchronous, so a same-instant record may land after the read.

  All records:

  ```sh
  REL=fleet/_build/prod/rel/cybernetic
  $REL/bin/digest
  ```

  The other forms are alternatives, one command each with its
  dates or marks file substituted — not a sequence, and a
  placeholder left in is a failure, not a digest: one window,
  `$REL/bin/digest --from YYYY-MM-DD --to YYYY-MM-DD`; that
  window's batch-review packet, the same plus `--batch-review`;
  a batch review carrying your misclassification marks,
  `$REL/bin/digest --batch-review --marks
  state/misclassified.txt`.

  The raw audit is still the record, e.g.:

  ```sh
  # docs-lint: exit last
  grep -h '"fleet_trigger_disposition"' state/audit/audit-*.jsonl
  grep -h '"would_accept"' state/audit/audit-*.jsonl
  fleet/_build/prod/rel/cybernetic/bin/fleet-control status
  ```

  That block is exploratory reading, declared `exit last`: its
  exit code is the `status` command's only, and each `grep`
  speaks for itself — 1 is no matches yet, 2 is no audit file.
  Before the first pass no audit file may exist yet, so those greps
  failing with "no such file" (exit 2) is expected, not a fault.
  Do not script a verdict on it; `verify`/`verify-chain`
  (`RUN.md`) are the verdicts.
  Chain verification is its own command —
  `$REL/bin/fleet-control verify-chain` (full `verify --log PATH`
  operator checks in `RUN.md`) — and also rides in the status JSON: `"audit_chain":
  {"ok": true, "files": n, "entries": m, "anchors": k}` (`anchors`
  counts `daily_anchor` entries; an empty directory is files/entries/
  anchors 0). A broken chain reports `"ok": false` with the reason
  and sequence only.
- **Postgres:** belief snapshots only. **Evidence dir:** nothing in observe.

## The window

- **Day 0:** signed constitution kept with your config (manual record —
  no code reads or checks it; invariant edits are caught by the owner and
  agent reading it, or not at all). Build/start/verify per `RUN.md`;
  confirm the default-off `bin/fleet-control status` output; record start date, config, env
  (secret-free), and release build date in `state/observe-log.md` (your
  file; the fleet does not write it). Run one `bin/fleet-control run-once` pass and confirm
  audit records land. File the week-1
  complete-hinted issues per `HINT-BLOCK.md` — an unhinted queue can
  run the whole window with zero would-acts.
- **Day 1:** confirm timer passes are landing (`fleet_pass` entries at your
  interval), dispositions look sane, zero `s1_task_accepted`/`sdlc_triage`/`embeddings_status`,
  chain verifies.
- **Daily (minutes):** new dispositions and would-acts; any
  `feed_unavailable` cycles, denials, or interventions; chain verify;
  note anything the fleet would have done wrongly in `state/observe-log.md`.
  Do not edit modes, repos, or rules mid-window — a widened scope starts
  its own window.
- **Stop drill (once, mid-window):** a stop is an audit record,
  issued only over the authenticated Unix socket (`RUN.md`); the
  fleet re-derives it every pass, and a stopped pass cycles nothing
  but still records `fleet_pass` with `global_stop: true`. The record
  lands synchronously through the daemon's own hash-chained log, so
  the JSON reply (with `audit_seq`) is the confirmation:

  ```sh
  REL=fleet/_build/prod/rel/cybernetic
  $REL/bin/fleet-control stop drill-1 mid-window drill &&   # "stopped": true
    $REL/bin/fleet-control status &&                         # "stopped": true
    $REL/bin/fleet-control run-once &&                       # "global_stop": true, "cycles": {}
    $REL/bin/fleet-control lift drill-1 &&                   # "stopped": false
    $REL/bin/fleet-control status                            # "stopped": false
  ```

  The chain is deliberate: a stop that failed must not be
  followed by a `run-once`, and no later `status` may mask an
  earlier failure — if the chain stops mid-drill, read which
  command failed, and check `status` by hand before assuming
  the fleet is stopped or lifted. Both records are fleet-wide and say so (`scope: "fleet"` on the
  stop and the lift; there is no per-repo stop). A stop recorded by
  an earlier version, before stops carried the field, still stands
  exactly the same — readers key on the record type, never the
  scope, and the digest leaves its scope empty (`-` in Markdown,
  null in JSON) rather than inferring one.

  Honest limits: a stop is checked before every pass and at
  admission, but a pass already in flight is not instantly cancelled
  — it finishes or times out under its own bounds. Whoever can read
  the 0600 control secret can stop or lift; host root, the fleet's
  OS user, and anyone with write access to the state filesystem are
  outside that scope by construction (`RUN.md`, security section).
  There is no RPC or env road around it: distribution defaults to
  none and the old `FLEET_CONTROL` boot op was removed.
- **Day 14+ batch review:** run `bin/digest --from <start> --to <end>
  --batch-review` (above), verify the chain, and read it beside your
  observe-log notes. The packet adds, per repo × kind: would-act
  count, matched rules/versions as recorded, eligibility evidence
  against the reference spec's **proposed** threshold (≥5 would-acts
  with zero gate misclassifications found in review — a proposal, not
  a ruling this kit makes), and the kill-criteria checks the audit can
  answer (triggers without a disposition, admissions in window,
  double-worked versions, corrupt lines). Misclassifications are
  `unknown` unless you supply `--marks` (one misclassified trigger id
  per line; an empty file asserts you reviewed and found none) — only
  a human review can find one. Honest unknowns stay unknown:
  newer cycle records hold the per-kind mode table, but records
  written before audit coordinates do not, so a window of old
  records cannot by itself prove it was all-observe, and no
  would-act ledger ships to check parity
  against. Nothing auto-graduates; the packet is evidence for your
  ruling, still behind a proven budget gate.

## Graduation record (format; the ruling is the owner's)

Cycle gating is enforced (above), but nothing should be graduated on
observe evidence alone: `auto` additionally needs the
admission/trust construction and a proven budget gate per category
(`SETUP.md`, `fleet/docs/PRODUCTION-ADMISSION.md`). When an owner does
rule, record one entry per category in `state/graduations.md` and cite it
as the config `graduation_reference`:

```text
date / owner / repo x kind / window dates / dispositions reviewed (n,
would_accept n) / wrong would-acts / stop drill ref / budget-gate proof
reference / ruling (stay observe | auto) / conditions
```

## What observe cannot do here

See events in real time; see beyond 1,000 open items per repo; send a
digest anywhere (the digest is a manual local file); prove reviewer/tester/coder quality (they never run); prove
budgets, trust, or admission (all off); or certify that `auto` is safe.
It proves polling, dispositions, zero observe admissions, the audit chain, restart
persistence, and the stop — nothing more.
