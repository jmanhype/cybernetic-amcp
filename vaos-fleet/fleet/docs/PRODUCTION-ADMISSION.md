# Production admission/trust configuration (default off)

Nothing here is enabled by shipping this code. With the two enable
flags unset or `false`, runtime config reads no other variable below,
no client is constructed, no ledger or kernel is contacted, and
observe behavior is unchanged. Enabling is an owner ruling per
deployment; a Category reaching `auto` remains the separate
`SDLC_FLEET_ACCEPT_MODES` ruling and is never implied by these flags.

## Environment

Required together when enabled (placeholders only):

| Variable | Rule |
|---|---|
| `VAOS_FLEET_ADMISSION_ENABLED` | exactly `true` |
| `VAOS_FLEET_TRUST_LOOP_ENABLED` | exactly `true` (one flag alone refuses boot) |
| `VAOS_KERNEL_BASE_URL` | `https://kernel.example.com` — remote HTTPS only; plaintext `http` only for exact `127.0.0.1`, `[::1]`, or `localhost`; no userinfo/query/fragment/path prefix |
| `VAOS_API_SECRET` | deployment secret, at least 32 bytes, no whitespace; same secret the kernel holds; never commit or log it |
| `VAOS_FLEET_LEDGER_STORE_PATH` | absolute normalized `.json` file path whose parent exists, e.g. `/var/lib/vaos/ledger.json` (distinct from build-time `VAOS_LEDGER_PATH`) |
| `VAOS_FLEET_OWNER` | sole originator login, e.g. `owner-login` |
| `VAOS_FLEET_AGENT_ID` | kernel agent id, e.g. `vaos-fleet` |

Optional: `VAOS_KERNEL_RECEIVE_TIMEOUT_MS` and
`VAOS_KERNEL_CONNECT_TIMEOUT_MS` (100–15000, default 5000 each);
`VAOS_FLEET_INITIALIZE_NODES` (below); the standing auto-raise
envelope `VAOS_FLEET_AUTO_CEILING_MAX_TOKENS` (hard daily cap,
1–100,000,000) + `VAOS_FLEET_AUTO_CEILING_REF` (standing
instruction ref), with optional `VAOS_FLEET_AUTO_CEILING_STEP_TOKENS`
(default 2,000,000, at most the max) — all-or-none, partial or
malformed refuses boot. Inside the envelope a ceiling-refused
check/reserve auto-raises once per attempt through the audited
transition (`auto: true` in the fleet audit); at the cap or on
an unknown ledger nothing widens. The standing auto-coder
envelope `VAOS_FLEET_AUTO_CODER_MAX` (hard daily cap, 1–50) +
`VAOS_FLEET_AUTO_CODER_REF` (bound exact to the signed amendment
hash) + `VAOS_FLEET_AUTO_CODER_ENVELOPE_FILE` (absolute path to
the signed envelope; widening re-verifies its hash, signature
fields, denials, expiry, and T4 triple each attempt), optional
`VAOS_FLEET_AUTO_CODER_STEP`
(default 10, at most the max) — all-or-none, partial or malformed
refuses boot — mirrors it for the coder-task cap: a coder-refused
check/reserve (not stopped, token headroom present) auto-raises
once per attempt through the audited `raise_coder_cap` transition
(fleet audit `s1_accounting_coder_cap_raised`). Unset — the posture
under a never-auto-widens signed envelope — coder refusals stand;
set it only at a newly signed bounded-widen envelope's deploy. The
daily UTC reset itself needs no tap: first check/reserve of a
new UTC day installs that day's budget and records
`s1_accounting_daily_reset`. On demand,
`bin/fleet-control check-budget [tokens-to-check]`
(default 2,000,000, the mandate cap) runs that same
check without a poll: it consumes/reserves nothing,
installs a new UTC day if needed, and auto-raises once
inside the envelope iff the checked amount does not fit
the remaining ceiling, reporting `auto_raised_delta`
(0 when no raise was needed or possible). There is no insecure-TLS,
proxy, dev-fallback, or default URL/path setting: Req/Finch verified
TLS defaults and no environment proxy are the transport policy. The
kernel must therefore be directly reachable, at the URL root.

## Startup order and failure modes

`config/runtime.exs` stores raw named values only when a flag is not
unset/`false` (release runtime config cannot rely on app modules).
`Cybernetic.Trust.ProductionConfig.install!/0` then runs first in
`Cybernetic.Application.start/2`, before children: it validates
everything, constructs the kernel and ledger client structs (no
network, no agent registration, no budget), installs `:admission`
and `:trust_loop` with the one ledger path/name supervision also
uses, and deletes the raw map. Partial or malformed enabled config
raises a secret-free `ArgumentError` naming the variable and reason,
and the application refuses to boot — deliberately, rather than
silently observing or running enabled-but-untrusted. A kernel that
is down at boot does not block boot; enabled trust runs fail closed
per disposition. Registration stays idempotent inside an enabled
trust run, never at boot.

## First budget initialization

Budgets are never fabricated. For a named first initialization set
`VAOS_FLEET_INITIALIZE_NODES=sdlc/<repo-name>` (comma-separated node
ids) for one boot: the Fleet's existing boot-intake/live-pass call to
`Admission.initialize/2` installs a missing ledger and persists
before returning; known is a no-op, corrupt/dark is refused, unnamed
unknown nodes stay unspendable. Remove the variable after that boot,
and check the record — an unknown node name is simply not matched.

## Accounting honesty

The default LLM path drops usage, so coder work is **unmetered**: the
full mandate cap (2,000,000 tokens) is reserved and settled in full
with `token_basis: "mandate_cap_unmetered"`, `actual_tokens: nil`,
`ceiling_basis: "worst_case_reservations_not_actuals"`. Against the
code defaults (10 coder tasks and a 10,000,000-token ceiling per node
per UTC day) that is an **effective 5 unmetered coder tasks per node
per UTC day**; the 10M ceiling is enforced on worst-case
reservations, not actuals. A complete-usage hook exists; partial
usage never meters; reviewer spend is unaccounted in v1. The buyer
JSON `budgets` block is an install record, not yet wired into these
code defaults (see `../../config/SCHEMA.md`).

## Remainder

Deployment secrets/hosting, a durable ledger volume, enabling the
flags, any Category to `auto`, named first initialization, the
effective-5 vs real-metering ruling, webhook/App, and any live
deployed-TLS kernel run are separate owner-gated steps. This file
owns the env contract; `../../SETUP.md` and `../../config/SCHEMA.md`
link here rather than restating it.
