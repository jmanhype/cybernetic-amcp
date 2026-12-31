# Buyer config schema (version 1)

One JSON file. Example: `vaos-fleet.example.json`. Validator:
`validate_config.py` (Python stdlib; `python3 validate_config.py
<config.json>`, exit 0/1). The validator checks shape only — it
contacts nothing and grants no authority.

## Configurable

| Key | Meaning | Rules |
|---|---|---|
| `schema_version` | `1` | Exact. |
| `owner.github_login` | The one human who owns the fleet | Plain login; no bot/app suffix. |
| `originators` | Who may originate work | Exactly `[owner.github_login]`. See invariants — this key names the owner, it does not widen admission. |
| `repos[]` | `full_name` (`owner/repo`), `producing` (bool), `categories[]` | No URLs, no duplicates. |
| `repos[].categories[]` | `kind` ∈ `triage, reviewer, tester, coder`; `mode` ∈ `off, observe, auto` | One entry per kind per repo. Default and starting mode is `observe`. `auto` requires `graduation_reference` (the owner's per-category ruling) **and** `budget_gate_proven: true`. There is no fleet-wide go-live. |
| `rules[]` | `id`, `version`, `repo_scope`, `allowed_kinds`, `kind_mode` (`hinted` or `fixed:<kind>`), `caps`, `communication` | Scope must be configured repos; a fixed kind must be allowed. A rule can narrow the envelope, never widen it. Rules are versioned; the matched rule + version is recorded on every mandate. |
| `budgets` | `daily_coder_tasks`, `daily_tokens`, `per_task_tokens` | Positive integers; per-task ≤ daily. **Install record only — not yet wired into the code.** `Cybernetic.VSM.Node.Accounting` (reserve/meter/settle, daily gate) currently uses code defaults: 10 coder tasks, 10,000,000 tokens/node/UTC day, and unmetered coder work settles the full 2,000,000 mandate cap — an effective 5 unmetered coder tasks/node/day on worst-case reservations, not actuals (`../fleet/docs/PRODUCTION-ADMISSION.md`). The config→env generator deliberately does not carry this block. |
| `digest` | `cadence` ∈ `daily, weekdays, weekly`; `channel` ∈ `file, email, whatsapp` | Install record only; no runtime reader. What ships is a manual local file (`bin/digest`, `../OBSERVE.md`) with no schedule and no sender — cadence/channel here wire nothing, and `email`/`whatsapp` stay schema-reserved until a sender exists and is proven. |
| `model` | `provider`, `model`, `api_key_env` | `api_key_env` is an environment variable **name**. Key values in config are rejected, as is any `api_key`/`token`/`secret`/`password`/`private_key`/`pat` key anywhere. Bring your own key; it lives in your secret store. |
| `admission.enabled` + `trust_loop.enabled` | Admission accounting + kernel/ledger trust loop | Both default `false`; the validator requires them together or both off, matching production construction (`VAOS_FLEET_ADMISSION_ENABLED` + `VAOS_FLEET_TRUST_LOOP_ENABLED`, one alone refuses boot). Off means off — no partial trust claims, and no consistency gate is running. Env contract: `../fleet/docs/PRODUCTION-ADMISSION.md`. |
| `github_mcp.enabled` | GitHub MCP read adapter | Default `false`; read-only closed map, not wired into the fleet feed; the proven REST path stays default. |
| `webhook.enabled` | GitHub App webhook endpoint | Default `false`; endpoint is observe-only and not deployed; polling intake needs no endpoint (`../OBSERVE.md`). |
| `observe.window_days` | Observe window | At least 14. |

Unknown top-level keys are rejected: a typo must fail loudly, not
silently do nothing.

**Shipped placeholders are rejected** (exact, case-insensitive, no
substring rule): logins `example-owner`, `your-login`, `owner-login`
(owner, originator, or a repo's owner segment), `model.provider`
`example-provider`, `model.model` `example-model`. The unedited
example therefore fails the validator, the env generator, and the
installer; production boot refuses the same logins hand-set in env,
plus reserved `example.com`/`.net`/`.org` kernel hosts
(`../RUN.md` section 1). A real owner's repo literally named
`example-repo` validates.

## Non-configurable invariants — rejected if present

These are constitution, not settings. The validator fails if a config
names any of them, **even with the safe value** — a key that exists
can be flipped, and a support answer must never be "just set it to…".

1. **Human-only promotion.** The fleet's deliverable is patch +
   evidence. A human opens every pull request and performs every merge.
2. **No auto-merge, no auto-PR** — no size threshold, no exception path.
3. **Append-only ratchet.** The fleet never edits its own gates;
   adding a failure class is human-reviewed code.
4. **Consistency gate.** No settling past a live contradiction
   (ledger, when the trust loop is on).
5. **Exact-or-refused restore.** State restores exactly or the run
   refuses; it never improvises a partial past.
6. **Global stop.** One owner stop halts every stream's authority to
   proceed to its next spend/send/submit step; only the owner lifts
   it. A mode edit is not a stop.
7. **Mandate revalidation.** Any resume revalidates envelope, enabling
   rule and remaining attempt budget first — explicit, inferred and
   admission bases alike. Nothing resumes on momentum.
8. **Sole human originator** (exclusions E4/E5): no bot-originated or
   senderless candidacy, no exceptions; other senders are recorded as
   filtered dispositions, never candidates.
9. **No executor-as-operator execution** (E1): nothing runs as the
   owner's OS user; execution stays in the sandboxed runner under
   read-only token scopes.

Changing any of these is not a configuration edit. In the reference
instance's discipline it is a new behavior that re-enters the
observe → auto ladder at observe, with its own batch review — and
several (2, 8) are excluded constitutionally, with no ladder at all.

## Intake vocabulary the config feeds

Trigger identity (canonical, byte-identical in fleet intake and the
webhook endpoint):
`fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}`.
A missing `updated_at` is refused at the endpoint, never synthesised.

## JSON config vs runtime env (honest seam)

This JSON is the validated install record. The fleet process reads
deployment environment (`fleet/config/runtime.exs`). **Primary path:**
`python3 config/generate_env.py <config>` — secret-free, observe-only,
refuses `auto`, enabled flags, and `producing: true` (see `../OBSERVE.md`
for why producing is not an observe setting). Database, audit-directory,
and `GITHUB_TOKEN` lines are added by the operator (`../RUN.md`); secrets
live only in the deployment secret store, never in either file.

Grammar reference (exactly what `runtime.exs` parses):

- `SDLC_FLEET_OWNER` — one GitHub login. Unset/blank: intake admits nobody.
- `SDLC_FLEET_REPOS` — comma-separated `owner/repo` list, whitespace
  trimmed. Unset: empty fleet, idles, observes nothing.
- `SDLC_FLEET_ACCEPT_MODES` — comma-separated `owner/repo#kind=mode`
  entries; kind in `triage, reviewer, tester, coder, tool`, mode in
  `observe, auto, off`. Malformed entries are silently dropped (another
  reason to use the generator); a missing category defaults to `observe`.
  These modes govern intake dispositions AND the cycle gate:
  observe/off admit nothing, triage included (`../OBSERVE.md`).
- `SDLC_FLEET_INTERVAL_MS` — poll interval in milliseconds; runtime
  default 60000 if absent, generator default 3600000, set at
  generation with `generate_env.py --interval-ms <positive integer>`
  (positive integer is the only validation) or by editing the env
  line later. Read once at boot — restart to change; first pass one
  interval after boot. Full operator recipe: `../RUN.md` section 1.
- `VAOS_FLEET_DIGEST_DIR` — operator-added, not generated (the generator
  does not know your absolute root, same as the audit dir). Absolute,
  required only when `bin/digest` runs; daemon boot never requires it.
- `VAOS_FLEET_CONTROL_SOCKET` + `VAOS_FLEET_CONTROL_SECRET_FILE` —
  operator-added absolute paths, not generated (same reason): the
  authenticated Unix-socket control pair (`../RUN.md`). Production
  boot requires both valid; the secret value lives only in the 0600
  file, never in env or config.
- Not for fresh instances: `SDLC_FLEET_PRODUCING_REPOS`,
  `SDLC_FLEET_TOOL_ACQUISITION_REPOS`, `SDLC_FLEET_CHECKOUT_DIR`,
  `SDLC_FLEET_EVIDENCE_DIR`, `SDLC_FLEET_WORKFLOW_REPO`,
  `FLEET_TRIGGER_EVENT`/`FLEET_TRIGGER_JSON`, `SDLC_NODE_BUS`,
  `AMQP_URL`, `RELEASE_DISTRIBUTION`/`RELEASE_COOKIE`/
  `VAOS_FLEET_REMOTE_DISTRIBUTION` (distribution defaults to none;
  the dangerous opt-in is never generated), admission/trust variables
  (`../fleet/docs/PRODUCTION-ADMISSION.md`). Full env list: `../RUN.md`.

Grammar illustration only — these are the refused placeholders
above, never a runnable env. With real values substituted,
`vaos-fleet.example.json` maps line by line to:

```sh
SDLC_FLEET_OWNER=example-owner
SDLC_FLEET_REPOS=example-owner/example-repo
SDLC_FLEET_ACCEPT_MODES='example-owner/example-repo#triage=observe,example-owner/example-repo#reviewer=observe,example-owner/example-repo#tester=observe,example-owner/example-repo#coder=observe'
SDLC_FLEET_INTERVAL_MS=3600000
```

**Not carried (no runtime reader in this kit):** `budgets` (install record;
code defaults govern), `rules[]` (the fleet loads its shipped
`fleet/priv/fleet/proactivity_rules.json`), `digest` cadence/channel
(the digest is the manual `bin/digest` local file; the operator adds
absolute `VAOS_FLEET_DIGEST_DIR` per `../RUN.md`, and no schedule or
sender ships), `model` (no LLM key is needed or live-tested for observe;
provider env names in `runtime.exs` are separate), `observe.window_days`
(operator discipline, `../OBSERVE.md`), `originators` beyond the owner
check, `producing` (refused when true), and the four `enabled` flags
(refused when true; off is the runtime default).

Every trigger gets exactly one disposition from the
closed set `accepted · would_accept · ignored_filtered ·
deferred_to_backstop · duplicate · unavailable`. There is no silent
drop anywhere in intake, and no config key to add one.
